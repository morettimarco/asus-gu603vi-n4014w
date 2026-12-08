---
name: update
description: Update a package or the whole system safely for this flake — check whether the current lock already has the version, bump only the input that provides it, check the CachyOS kernel stays in the binary cache, then hand over to /rebuild and commit the lock. Use when the user says "update X", "upgrade", "get the new version of X", or "update the system".
argument-hint: "[package or input name | all]"
allowed-tools: Bash(bash ${CLAUDE_SKILL_DIR}/scripts/preview.sh *), Bash(nix eval *), mcp__nixos__nix, mcp__nixos__nix_versions
---

# /update $ARGUMENTS

Flake inputs: `nixpkgs` (nixos-unstable), `home-manager` (follows nixpkgs),
`nixos-hardware`, and `nix-cachyos-kernel`, which must **never** follow
nixpkgs or the kernel stops matching its binary cache.

A needless nixpkgs bump can mean a 30-minute kernel build, so check first.

## A. One package ("update firefox")

1. **Find what provides it.** Almost everything: `pkgs.<attr>` from
   `nixpkgs`. The kernel: `config.boot.kernelPackages.kernel.version` from
   `nix-cachyos-kernel`. NVIDIA follows the kernel and nixpkgs.
2. **Current version:**
   `nix eval --raw .#nixosConfigurations.zephyrus.pkgs.<attr>.version`.
   Use `mcp__nixos__nix_versions` / `mcp__nixos__nix` to see what unstable
   ships now. If the lock already has the wanted version, **stop**: no bump
   needed. The running system may just be behind the repo, so suggest
   `/rebuild` or `/status`.
3. **Preview the minimal bump** (flake.lock is untouched):
   `bash ${CLAUDE_SKILL_DIR}/scripts/preview.sh --version <path> <input>`
   - `(no change: this bump would not help)`: the input doesn't have it
     yet either. Say so and stop.
   - Exit 3 / **STOP**: the kernel would build locally. Leave
     `nix-cachyos-kernel` out, or wait for the cache.
   - Mention the local build count and the download size.
4. **Bump:** `nix flake update <input>`. A hook asks the user to confirm.
   State in one line what the preview showed.
5. Continue with **/rebuild**.
6. Once it works and the user agrees, commit:
   `flake.lock: update <input> (<pkg> A -> B)`.

## B. Everything ("update the system")

1. `bash ${CLAUDE_SKILL_DIR}/scripts/preview.sh` previews all inputs. For a
   per-package list of upgrades, run `.claude/skills/status/scripts/updates.sh`.
2. If the kernel would build locally, bump the other inputs only:
   `nix flake update nixpkgs home-manager nixos-hardware`. Otherwise
   `nix flake update`.
3. /rebuild. A kernel or NVIDIA change means boot, not switch.
4. Commit `flake.lock: update inputs`, naming the notable upgrades.

## Never

- Bump an input without previewing it first.
- Hand-edit `flake.lock`, or add `inputs.nixpkgs.follows` to
  `nix-cachyos-kernel`.
- Push without the user's explicit OK.
