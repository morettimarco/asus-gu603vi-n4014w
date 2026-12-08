#!/usr/bin/env bash
# Preview what `nix flake update` would change, WITHOUT touching flake.lock
# The updated lock goes to a temp file and is evaluated with
# --reference-lock-file. Also lists Flatpak updates and firmware updates.
# Takes ~1 min (two evaluations + a dry-run substituter query).
set -uo pipefail

repo=${1:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}
cd "$repo" || exit 1
attr='.#nixosConfigurations.zephyrus.config.system.build.toplevel'
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "== Flake inputs (current lock -> latest) =="
nix flake update --output-lock-file "$tmp/new.lock" >/dev/null 2>"$tmp/upd.err" \
  || { echo "flake update preview failed:"; cat "$tmp/upd.err"; exit 1; }
jq -r --slurpfile new "$tmp/new.lock" '
  def node($lock; $name): $lock.nodes[$lock.nodes.root.inputs[$name]];
  def day: if . then (. | strftime("%Y-%m-%d")) else "?" end;
  . as $old
  | .nodes.root.inputs | keys[] as $k
  | node($old; $k).locked as $o | node($new[0]; $k).locked as $n
  | if ($o.rev // $o.narHash) == ($n.rev // $n.narHash)
    then "  \($k): up to date (\($o.lastModified | day))"
    else "  \($k): \($o.lastModified | day) -> \($n.lastModified | day)  (\((($n.lastModified - $o.lastModified) / 86400) | floor) days newer)"
    end' flake.lock

if cmp -s <(jq -S .nodes flake.lock) <(jq -S .nodes "$tmp/new.lock"); then
  echo "  Everything is already at the latest revision."
  newdrv=""
else
  newdrv=$(nix eval --raw "$attr.drvPath" --reference-lock-file "$tmp/new.lock" 2>"$tmp/eval.err") \
    || { echo "Evaluating the updated config FAILED (an update would break the build):"; tail -20 "$tmp/eval.err"; }
fi

echo
echo "== Running system vs this repo =="
cur=$(readlink -f /run/current-system)
want=$(nix eval --raw "$attr.outPath" 2>/dev/null || echo "eval-failed")
if [ "$cur" = "$want" ]; then
  echo "  Running system matches the repo (current lock)."
else
  echo "  Running system differs from what the repo builds: there are unapplied changes (or the repo is on another commit)."
fi
git status --porcelain | grep -q . && echo "  Repo has uncommitted changes: $(git status --porcelain | wc -l) file(s)."

if [ -n "$newdrv" ]; then
  echo
  echo "== Package changes an update would bring (runtime packages of the running system) =="
  nix build --dry-run --no-link "$newdrv^*" >"$tmp/dry.txt" 2>&1
  grep -E '^(these|this) ' "$tmp/dry.txt" | sed 's/^/  /'
  # Names of everything that would be built or fetched.
  grep -E '^\s+/nix/store/' "$tmp/dry.txt" | sed -E 's|.*/nix/store/[a-z0-9]{32}-||; s|\.drv$||' | sort -u >"$tmp/new.names"
  nix-store -qR "$cur" | sed -E 's|/nix/store/[a-z0-9]{32}-||' | sort -u >"$tmp/old.names"
  # Split "pname-version[-output]" at the first "-<digit>"; drop output suffixes.
  split='{
    n=$0
    while (sub(/-(bin|dev|lib|man|doc|info|out|data|static|debug|modules|shrunk|contrib|devdoc)$/, "", n)) {}
    if (match(n, /-[0-9]/)) print substr(n,1,RSTART-1) "\t" substr(n,RSTART+1)
  }'
  awk "$split" "$tmp/old.names" | sort -u >"$tmp/old.pv"
  awk "$split" "$tmp/new.names" | sort -u >"$tmp/new.pv"
  awk -F'\t' '
    NR==FNR { old[$1] = (old[$1] ? old[$1] ", " : "") $2; have[$1 "\t" $2]=1; next }
    ($1 in old) && !(($1 "\t" $2) in have) { up[$1] = (up[$1] ? up[$1] ", " : "") $2 }
    END { for (p in up) printf "  %-32s %s -> %s\n", p, old[p], up[p] }
  ' "$tmp/old.pv" "$tmp/new.pv" | sort >"$tmp/upgrades"
  echo "  Version upgrades: $(wc -l <"$tmp/upgrades")"
  cat "$tmp/upgrades"
  echo
  echo "  Kernel: running $(uname -r); updated config has $(grep -oE '^linux-cachyos-[a-z]+-[0-9.]+$' "$tmp/new.names" | head -1 || echo 'the same kernel')"
  built=$(sed -n '/will be built/,/will be fetched/p' "$tmp/dry.txt" | grep -oE '/[a-z0-9]{32}-[^/]+\.drv$' | sed -E 's|^/[a-z0-9]{32}-||; s|\.drv$||')
  if grep -qE '^linux-cachyos-[a-z]+-[0-9.]+$' <<<"$built"; then
    echo "  WARNING: the CachyOS kernel would be BUILT LOCALLY (~30 min). Hold nix-cachyos-kernel back."
  else
    echo "  CachyOS kernel comes from the binary cache (or is unchanged)."
  fi
  echo "  Local builds: $(grep -oE '[0-9]+ derivations? will be built' "$tmp/dry.txt" || echo 0) (mostly small config files); versioned packages among them:"
  grep -E -- '-[0-9]' <<<"$built" | grep -vE '^(unit-|initrd-|etc|nixos-system|.*\.(conf|json|toml|service|target|pc|tar\.gz|drv)$)|-modules(-shrunk)?$|^dbus-1$' | sort -u \
    | sed 's/^/    /'
  echo "  Note: version upgrades are matched by name; a build-only tool (e.g. a compiler used by the kernel input's own nixpkgs) can show up as a false positive."
fi

echo
echo "== Flatpak =="
if command -v flatpak >/dev/null; then
  fp=$(timeout 60 flatpak remote-ls --updates --columns=application,version 2>/dev/null)
  if [ -n "$fp" ]; then echo "  $(wc -l <<<"$fp") update(s):"; sed 's/^/    /' <<<"$fp"; else echo "  No updates (or remote unreachable)."; fi
fi

echo
echo "== Firmware (fwupd, cached metadata) =="
fw=$(timeout 30 fwupdmgr get-updates --no-unreported-check --no-metadata-check 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
if grep -q 'No updatable devices\|No updates available' <<<"$fw"; then
  echo "  No firmware updates (metadata as of the last \`fwupdmgr refresh\`)."
else
  grep -vE '^\s*$|^\s+•|Idle|Devices with no available|WARNING' <<<"$fw" | head -20 | sed 's/^/  /'
fi
