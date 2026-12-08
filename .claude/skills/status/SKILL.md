---
name: status
description: System status report for this ASUS Zephyrus G16 (GU603VI) — how many packages a flake update would bring (without touching flake.lock), Flatpak and firmware updates, and system health (NVMe SMART, kernel and hardware errors, failed units, coredumps, disk space, temperatures, battery, pending reboot). Use when the user asks for /status, "how's the system", "anything to update", or a health check.
allowed-tools: Bash(bash .claude/skills/status/scripts/*), Bash(journalctl *), Bash(coredumpctl list *), Bash(coredumpctl info *), Bash(systemctl status *)
---

# /status

Read-only. Never update, rebuild, delete coredumps, or change anything here;
recommend actions and let the user decide.

## 1. Collect

From the repo root, run both scripts **in parallel** (two Bash calls in one
message; `updates.sh` takes ~30–60 s, give it a 600000 ms timeout):

- `bash .claude/skills/status/scripts/updates.sh`: previews `nix flake update`
  into a temp lock (flake.lock is untouched), lists version upgrades,
  checks the CachyOS kernel comes from the binary cache, and lists
  Flatpak and firmware updates.
- `bash .claude/skills/status/scripts/health.sh`: health snapshot, no root needed.

If something looks off, dig in with `journalctl` / `coredumpctl info` before
reporting. Don't guess.

## 2. Report

Start with one line: overall verdict (✅ healthy / ⚠️ needs attention / ❌ problem).
Then a table with one row per area and a status icon:

| Area | Status | Detail |
|---|---|---|
| Updates | | N version upgrades (name the notable ones: kernel, nvidia, desktop), inputs N days behind, kernel cached or not |
| Flatpak / firmware | | |
| Pending reboot / unapplied config | | |
| Disk (SMART) | | |
| Filesystems | | |
| Kernel / hardware errors | | |
| Services & crashes | | |
| Thermals | | |
| Battery | | |

Then a short "Suggested actions" list, most important first. For updates
suggest `nix flake update` → dry build → `sudo nixos-rebuild boot --flake .#zephyrus` (kernel/nvidia changed)
or `switch`. If the user has installed `nh`, use `nh os boot|switch` without sudo.

## Thresholds

| Check | ⚠️ | ❌ |
|---|---|---|
| NVMe critical warning | | any non-zero |
| NVMe wear (`percent_used`) | > 70 % | > 90 % |
| NVMe spare | < 50 % | ≤ threshold |
| NVMe media errors / error-log entries | > 0 (new since last report) | growing |
| Unsafe shutdowns | rising quickly vs power cycles | |
| `/boot` (ESP) use | > 75 % (kernels won't fit) | > 90 % |
| `/` use | > 85 % | > 95 % |
| Failed units | any | a core one (sddm, NetworkManager, asusd) |
| CPU package temp at idle | > 80 °C | > 95 °C |
| NVMe temp | > 70 °C | > 80 °C |
| Battery health (full / design) | < 75 % | < 60 % |
| Coredumps | repeated crashes of one program | crashes of a system service |
| Hardware patterns (MCE, AER, NVMe, Xid) | any | repeated |

## Known noise: list it but don't flag it

- **ACPI BIOS Error / AE_ALREADY_EXISTS** (`_UPC`, `_PLD` on XHCI/TXHC):
  duplicate USB port objects in ASUS firmware. Present on every boot, harmless.
- **`hid-steam … steam_send_report_id: error -32`**: Steam Controller
  rejecting a feature report. Harmless.
- **`NVRM: … nvAssertFailedNoLog … gpu_vaspace.c`**: NVIDIA open driver
  assertions at GPU power-up. Flag only with Xid errors or a GPU hang.
- **`usb … cannot get freq at ep`**: USB audio/webcam quirk.
- **dbus-broker-launch "Ignoring duplicate name"** (kwalletd, gnome-keyring,
  secrets): the same D-Bus service shipped twice; noisy, harmless. Most of
  the userspace error count comes from this.
- **pam_howdy / `pam_unix(polkit-1:auth)` failures** (only with the optional Howdy module): face auth timeouts
  that fell through to the password. Normal.
- **Coredumps of `bwrap`, `wine64-preloader`, `.gamescope-wrapped`**: games
  and Steam sandboxes exiting badly. Mention the count. Point out that
  `/var/lib/systemd/coredump` is large only if it is over ~2 GB.
- **`Buffer I/O error on dev sda*`**: a USB stick pulled without unmounting
  (`sda` is usually a removable drive). Flag only if it names `nvme`.
- **HSI:0!**: low fwupd security level because Secure Boot is off (systemd-boot
  without lanzaboote). Informational.
- **Battery `cycles: 0`**: the ASUS firmware doesn't report a cycle count.

If a new kind of benign noise shows up repeatedly, offer to add it here.

