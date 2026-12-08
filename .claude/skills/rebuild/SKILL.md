---
name: rebuild
description: Build and apply this NixOS config safely — check untracked files, evaluate, verify the CachyOS kernel comes from the binary cache, build, show the package diff, pick boot vs switch, and list the steps needed after applying (re-login, actkbd restart, reboot). Use when the user asks to rebuild, apply, switch, or "make it live", and after any config change that should be applied.
allowed-tools: Bash(bash ${CLAUDE_SKILL_DIR}/scripts/plan.sh *), Bash(git add *)
---

# /rebuild

## 1. Check (fast, ~15 s)

`bash ${CLAUDE_SKILL_DIR}/scripts/plan.sh check`

- **UNTRACKED** files: flakes only see git-tracked files. `git add` the ones
  you wrote and rerun. Ask about the others.
- **Evaluation FAILED**: fix it first. Check option and package names with
  the `nixos` MCP tools (`mcp__nixos__nix`); don't guess.
- **Exit 3 / STOP**: the CachyOS kernel would be built locally (~30 min).
  Don't build. Tell the user: either the binary cache doesn't have this
  kernel yet (wait a day, or `git restore flake.lock`), or
  `nix-cachyos-kernel` was made to follow nixpkgs (undo that).
- **"Packages built locally"**: name them. Mention anything large.

## 2. Build and plan

`bash ${CLAUDE_SKILL_DIR}/scripts/plan.sh build` with a 600000 ms
timeout. Use `run_in_background` if the check listed heavy local builds.

It prints the build result, a package diff against the running system
(`nvd` if installed, else `nix store diff-closures`), a **RECOMMEND** line
(boot or switch, with reasons), and **AFTER** lines for follow-up steps.
"Identical to the running system" means there is nothing to apply.

Boot is recommended when the kernel, initrd, kernel modules or kernel
parameters change, or when NVIDIA, bootloader, LUKS or `hardware.nix`
changes are involved. Anything else can switch.

## 3. Apply

Summarise the notable changes, the recommendation and the AFTER steps, then
apply with the command from the RECOMMEND line:
`sudo nixos-rebuild switch --flake .#zephyrus` or `... boot ...`. It reuses the
build, so it's quick. With `nh` installed, use `nh os switch|boot`
**without** sudo; nh escalates itself.

Claude's shell has no terminal, so sudo usually can't prompt for a
password. If it fails, ask the user to run the command themselves with
the `!` prefix, e.g. `! sudo nixos-rebuild switch --flake .#zephyrus`.

Show the diff and ask first if it contains surprises: packages the user
didn't ask for, or removals.

## 4. After applying

- Turn the AFTER lines into a checklist: re-login for new groups,
  `sudo systemctl restart 'actkbd@*'` for new key bindings, reboot after a
  boot-mode apply.
- If activation failed: `sudo nixos-rebuild switch --rollback`, or pick the
  previous generation in the boot menu.
- Update `CLAUDE.md` / `README.md` if behaviour changed. Commit only if the
  user asked.
