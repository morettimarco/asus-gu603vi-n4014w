#!/usr/bin/env bash
# Plan a rebuild without applying it.
#   plan.sh check  — evaluate + dry run: untracked files, local builds
#   plan.sh build  — build the system, diff it (nvd if installed), and decide boot vs switch
# Exit codes: 0 ok, 1 eval/build failed, 3 CachyOS kernel would build locally.
set -uo pipefail

mode=${1:-check}
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || exit 1
cd "$repo" || exit 1
sys='.#nixosConfigurations.zephyrus'
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Package-level diff: nvd if installed, else Nix's built-in closure diff.
closure_diff() {
  if command -v nvd >/dev/null; then nvd diff "$1" "$2" 2>/dev/null | sed -n '3,$p'
  else nix store diff-closures "$1" "$2" 2>/dev/null; fi
}
# How to apply: nh if installed (never under sudo), else nixos-rebuild.
apply() { if command -v nh >/dev/null; then echo "nh os $1"; else echo "sudo nixos-rebuild $1 --flake .#zephyrus"; fi; }

echo "== Working tree =="
git status --short | sed 's/^/  /'
untracked=$(git ls-files -o --exclude-standard -- flake.nix modules home hosts assets lib pkgs overlays)
if [ -n "$untracked" ]; then
  echo "  UNTRACKED (the flake can't see these; git add them first):"
  sed 's/^/    /' <<<"$untracked"
fi

echo
echo "== Evaluate =="
if ! drv=$(nix eval --raw "$sys.config.system.build.toplevel.drvPath" 2>"$tmp/eval.err"); then
  echo "  Evaluation FAILED:"; tail -30 "$tmp/eval.err" | sed 's/^/  /'; exit 1
fi
echo "  OK"

nix build --dry-run --no-link "$drv^*" >"$tmp/dry.txt" 2>&1
built=$(sed -n '/will be built/,/will be fetched/p' "$tmp/dry.txt" | grep -oE '/[a-z0-9]{32}-[^/]+\.drv$' | sed -E 's|^/[a-z0-9]{32}-||; s|\.drv$||')
grep -E '^(these|this) ' "$tmp/dry.txt" | sed 's/^/  /'
[ -z "$(grep -E '^(these|this) ' "$tmp/dry.txt")" ] && echo "  Everything is already built."
if grep -qE '^linux-cachyos-[a-z]+-[0-9.]+$' <<<"$built"; then
  echo "  STOP: the CachyOS kernel would be built locally (~30 min). Hold nix-cachyos-kernel back."
  exit 3
fi
heavy=$(grep -E -- '-[0-9]' <<<"$built" | grep -vE '^(unit-|initrd-|etc|nixos-system|.*\.(conf|json|toml|service|target|pc|tar\.gz)$)|-modules(-shrunk)?$|^dbus-1$' | sort -u)
[ -n "$heavy" ] && { echo "  Packages built locally:"; sed 's/^/    /' <<<"$heavy"; }

[ "$mode" = check ] && exit 0

echo
echo "== Build =="
if ! out=$(nix build --no-link --print-out-paths "$drv^*" 2>"$tmp/build.err"); then
  echo "  Build FAILED:"; grep -E 'error|failed' "$tmp/build.err" | tail -20 | sed 's/^/  /'
  echo "  Full log: nix log <drv> for the failing derivation named above."
  exit 1
fi
cur=$(readlink -f /run/current-system)
echo "  $out"
if [ "$out" = "$cur" ]; then
  echo "  Identical to the running system: nothing to apply."
  exit 0
fi

echo
echo "== Diff vs running system =="
closure_diff "$cur" "$out" | sed "s/^/  /"

echo
echo "== Boot or switch and steps after applying =="
reasons=()
val() { if [ -L "$1" ]; then readlink -f "$1"; elif [ -f "$1" ]; then cat "$1"; fi; }
for c in kernel initrd kernel-modules kernel-params; do
  [ "$(val "$cur/$c")" != "$(val "$out/$c")" ] && reasons+=("$c changed")
done
closure_diff "$cur" "$out" | grep -qiE 'nvidia|linux-cachyos|systemd-boot|cryptsetup|plymouth' \
  && reasons+=("diff touches nvidia/kernel/bootloader/LUKS/plymouth packages")
# Uncommitted or unapplied edits to the risky files.
risky=$(git diff HEAD --name-only -- 'hosts/*/hardware.nix' 'hosts/*/default.nix' modules/laptop/nvidia.nix modules/laptop/rog.nix modules/laptop/kernel-tweaks.nix)
[ -n "$risky" ] && reasons+=("uncommitted edits in $(echo $risky)")

if [ ${#reasons[@]} -gt 0 ]; then
  echo "  RECOMMEND: $(apply boot), then reboot. Reasons:"
  printf '    - %s\n' "${reasons[@]}"
else
  echo "  RECOMMEND: $(apply switch) (no kernel/initrd/driver/bootloader change)."
fi

# actkbd keeps its old bindings across a switch (CLAUDE.md).
ak() { grep -ho 'ExecStart=.*' "$1"/etc/systemd/system/actkbd@.service 2>/dev/null; }
[ "$(ak "$cur")" != "$(ak "$out")" ] && echo "  AFTER: actkbd bindings changed → sudo systemctl restart 'actkbd@*' (or reboot)."

# Groups only apply to new logins.
want=$(nix eval --json "$sys.config.users.users.$(id -un).extraGroups" 2>/dev/null | jq -r '.[]' | sort)
have=$(id -Gn | tr ' ' '\n' | sort)
missing=$(comm -23 <(echo "$want") <(echo "$have") | tr '\n' ' ')
[ -n "${missing// /}" ] && echo "  AFTER: log out and back in. The session lacks groups: $missing"

echo "OUT=$out"
