#!/usr/bin/env bash
# Preview bumping some flake inputs WITHOUT touching flake.lock.
#   preview.sh [--version <path>]... [input...]
# --version takes a path under nixosConfigurations.zephyrus, e.g.
#   pkgs.firefox.version
#   config.boot.kernelPackages.kernel.version
#   config.programs.noctalia-shell.package.version
# No inputs = all inputs. Exit 3 if the CachyOS kernel would build locally.
set -uo pipefail

repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || exit 1
cd "$repo" || exit 1
sys='.#nixosConfigurations.zephyrus'
versions=(); inputs=()
while [ $# -gt 0 ]; do
  case "$1" in
    --version) versions+=("$2"); shift 2 ;;
    *) inputs+=("$1"); shift ;;
  esac
done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if ! nix flake update "${inputs[@]}" --output-lock-file "$tmp/new.lock" >/dev/null 2>"$tmp/upd.err"; then
  echo "Preview failed:"; cat "$tmp/upd.err"; exit 1
fi

echo "== Inputs =="
jq -r --slurpfile new "$tmp/new.lock" '
  def node($l; $n): $l.nodes[$l.nodes.root.inputs[$n]];
  def day: if . then strftime("%Y-%m-%d") else "?" end;
  . as $old | .nodes.root.inputs | keys[] as $k
  | node($old; $k).locked as $o | node($new[0]; $k).locked as $n
  | select(($o.rev // $o.narHash) != ($n.rev // $n.narHash))
  | "  \($k): \($o.lastModified | day) -> \($n.lastModified | day)"' flake.lock
cmp -s <(jq -S .nodes flake.lock) <(jq -S .nodes "$tmp/new.lock") && { echo "  Nothing to bump: already at the latest revision."; exit 0; }

if [ ${#versions[@]} -gt 0 ]; then
  echo
  echo "== Versions (current lock -> bumped) =="
  for v in "${versions[@]}"; do
    old=$(nix eval --raw "$sys.$v" 2>/dev/null || echo "eval failed")
    new=$(nix eval --raw "$sys.$v" --reference-lock-file "$tmp/new.lock" 2>/dev/null || echo "eval failed")
    flag=""; [ "$old" = "$new" ] && flag="  (no change: this bump would not help)"
    echo "  $v: $old -> $new$flag"
  done
fi

echo
echo "== Build cost =="
if ! drv=$(nix eval --raw "$sys.config.system.build.toplevel.drvPath" --reference-lock-file "$tmp/new.lock" 2>"$tmp/eval.err"); then
  echo "  The bumped config FAILS to evaluate:"; tail -20 "$tmp/eval.err" | sed 's/^/  /'; exit 1
fi
nix build --dry-run --no-link "$drv^*" >"$tmp/dry.txt" 2>&1
grep -E '^(these|this) ' "$tmp/dry.txt" | sed 's/^/  /'
built=$(sed -n '/will be built/,/will be fetched/p' "$tmp/dry.txt" | grep -oE '/[a-z0-9]{32}-[^/]+\.drv$' | sed -E 's|^/[a-z0-9]{32}-||; s|\.drv$||')
if grep -qE '^linux-cachyos-[a-z]+-[0-9.]+$' <<<"$built"; then
  echo "  STOP: the CachyOS kernel would be built locally (~30 min). Leave nix-cachyos-kernel out of the bump."
  exit 3
fi
echo "  CachyOS kernel: from the binary cache or unchanged."
