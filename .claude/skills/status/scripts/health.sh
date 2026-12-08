#!/usr/bin/env bash
# System health snapshot. Runs without root: the journal is readable via the
# wheel ACL and NVMe SMART comes from udisks2 over D-Bus (no smartmontools).
set -uo pipefail

hdr() { echo; echo "== $* =="; }

hdr "System"
echo "  Host $(hostname), NixOS $(nixos-version 2>/dev/null), up $(uptime -p | sed 's/^up //')"
gen=$(readlink /nix/var/nix/profiles/system | grep -oE '[0-9]+')
echo "  Generation $gen; $(ls -d /nix/var/nix/profiles/system-*-link | wc -l) system generations kept"
booted=$(readlink -f /run/booted-system/kernel); current=$(readlink -f /run/current-system/kernel)
if [ "$booted" != "$current" ] || [ "$(readlink -f /run/booted-system/initrd)" != "$(readlink -f /run/current-system/initrd)" ]; then
  echo "  REBOOT PENDING: the active generation has a different kernel/initrd than the one booted ($(uname -r) running)."
else
  echo "  Kernel $(uname -r): booted = current, no reboot needed"
fi

hdr "Failed units"
sys=$(systemctl --failed --no-legend --plain | awk '{print $1}')
usr=$(systemctl --user --failed --no-legend --plain | awk '{print $1}')
[ -z "$sys$usr" ] && echo "  None"
for u in $sys; do echo "  system: $u — $(journalctl -u "$u" -b -n1 -o cat --no-pager 2>/dev/null | cut -c1-140)"; done
for u in $usr; do echo "  user:   $u — $(journalctl --user -u "$u" -b -n1 -o cat --no-pager 2>/dev/null | cut -c1-140)"; done

hdr "Kernel errors (this boot: $(journalctl -k -b -p err -q --no-pager | wc -l), previous boot: $(journalctl -k -b -1 -p err -q --no-pager 2>/dev/null | wc -l))"
journalctl -k -b -p err -o cat -q --no-pager \
  | sed -E 's/[0-9a-f]{4,}/N/g; s/[0-9]+/N/g' | sort | uniq -c | sort -rn | head -10 | sed 's/^/  /'

hdr "Hardware error patterns in the kernel log, last 7 days"
klog=$(journalctl -k --since -7d -o cat -q --no-pager)
for p in \
  "Machine check (MCE)|mce: \[Hardware Error\]|Machine check" \
  "PCIe AER|AER: " \
  "NVMe errors/timeouts|nvme.*(timeout|reset|I/O error|controller is down)" \
  "Block I/O errors|I/O error, dev|Buffer I/O error" \
  "Filesystem errors|EXT4-fs (error|warning)|FAT-fs.*error" \
  "NVIDIA Xid / GPU faults|NVRM: Xid|GPU has fallen off|i915.*(GPU HANG|reset)" \
  "OOM kills|Out of memory|oom-kill" \
  "Thermal throttling|throttled|thermal.*critical" \
  "Segfaults|segfault at" ; do
  name=${p%%|*}; re=${p#*|}
  n=$(grep -cE "$re" <<<"$klog")
  if [ "$n" -gt 0 ]; then
    echo "  $name: $n — e.g. $(grep -E "$re" <<<"$klog" | tail -1 | cut -c1-140)"
  fi
done
echo "  (patterns with zero hits are not listed)"

hdr "Userspace errors this boot (top sources)"
echo "  Total: $(journalctl -b -p err -q --no-pager | wc -l)"
journalctl -b -p err -o json -q --no-pager 2>/dev/null \
  | jq -r '.SYSLOG_IDENTIFIER // ._COMM // "?"' | sort | uniq -c | sort -rn | head -8 | sed 's/^/  /'

hdr "Crashes (coredumps, last 7 days)"
cd=$(coredumpctl list --since -7d --json=short --no-pager 2>/dev/null | jq -r ".[].exe" | xargs -rn1 basename)
if [ -z "$cd" ]; then echo "  None"; else
  echo "  $(wc -l <<<"$cd") coredump(s), by program:"; cat <<<"$cd" | sort | uniq -c | sort -rn | head -8 | sed 's/^/  /'
fi
echo "  Coredump storage: $(du -sh /var/lib/systemd/coredump 2>/dev/null | cut -f1 || echo '? (needs root)')"

hdr "Disks (SMART via udisks2)"
for d in $(busctl tree org.freedesktop.UDisks2 --list 2>/dev/null | grep '/drives/'); do
  model=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.Drive Model 2>/dev/null | cut -d' ' -f2- | tr -d '"')
  if busctl introspect org.freedesktop.UDisks2 "$d" 2>/dev/null | grep -q 'NVMe.Controller'; then
    a=$(timeout 15 gdbus call --system -d org.freedesktop.UDisks2 -o "$d" -m org.freedesktop.UDisks2.NVMe.Controller.SmartGetAttributes {} 2>&1)
    g() { grep -oE "'$1': <[a-z0-9]+ [0-9a-fx]+>" <<<"$a" | awk '{print $NF}' | tr -d '>' | xargs printf '%d'; }
    cw=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.NVMe.Controller SmartCriticalWarning | cut -d' ' -f2-)
    hours=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.NVMe.Controller SmartPowerOnHours | awk '{print $2}')
    tk=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.NVMe.Controller SmartTemperature | awk '{print $2}')
    test=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.NVMe.Controller SmartSelftestStatus | cut -d' ' -f2- | tr -d '"')
    written=$(grep -oE "'total_data_written': <uint64 [0-9]+>" <<<"$a" | grep -oE '[0-9]+>' | tr -d '>')
    echo "  $model (NVMe)"
    echo "    critical warnings: ${cw}   wear used: $(g percent_used)%   spare: $(g avail_spare)% (threshold $(g spare_thresh)%)"
    echo "    media errors: $(g media_errors)   error-log entries: $(g num_err_log_entries)   unsafe shutdowns: $(g unsafe_shutdowns) of $(g power_cycles) power cycles"
    echo "    power-on: ${hours} h   temp: $((tk - 273)) °C   written: $(( ${written:-0} / 1000000000000 )) TB   last self-test: $test"
  elif busctl introspect org.freedesktop.UDisks2 "$d" 2>/dev/null | grep -q 'Drive.Ata'; then
    fail=$(busctl get-property org.freedesktop.UDisks2 "$d" org.freedesktop.UDisks2.Drive.Ata SmartFailing 2>/dev/null | awk '{print $2}')
    echo "  $model (ATA): SMART failing = ${fail:-unknown}"
  fi
done

hdr "Filesystems"
df -h --output=target,size,used,avail,pcent / /boot 2>/dev/null | sed 's/^/  /'
for t in fstrim nix-gc nix-optimise; do
  echo "  $t.timer: $(systemctl is-enabled $t.timer 2>/dev/null), last run $(systemctl show $t.timer -p LastTriggerUSec --value), last result $(systemctl show $t.service -p Result --value)"
done
prof=$(nix profile list 2>/dev/null | grep -c '^Name:')
[ "${prof:-0}" -gt 0 ] && echo "  Imperative ~/.nix-profile entries: $prof ($(nix profile list 2>/dev/null | awk '/^Name:/{print $2}' | tr '\n' ' '))"

hdr "Memory"
free -h | sed 's/^/  /'
zramctl --output NAME,DISKSIZE,DATA,COMPR,ALGORITHM 2>/dev/null | sed 's/^/  /'

hdr "Temperatures"
sensors -j 2>/dev/null | jq -r 'to_entries[] | .key as $c | .value | to_entries[]
  | select(.value|type=="object") | select(.key|test("^Core ")|not) | .key as $f | .value | to_entries[]
  | select(.key|test("^temp[0-9]+_input$")) | "  \($c|sub("-(isa|pci|acpi|virtual|hid).*";"")) \($f): \(.value|round) °C"'
echo "  (NVIDIA GPU not shown: it is powered down in hybrid mode unless in use)"

hdr "Battery"
b=/sys/class/power_supply/BAT0
if [ -d "$b" ]; then
  full=$(cat $b/energy_full 2>/dev/null || cat $b/charge_full); design=$(cat $b/energy_full_design 2>/dev/null || cat $b/charge_full_design)
  echo "  Health: $(( full * 100 / design ))% of design ($((full/1000)) / $((design/1000)) mWh)   cycles: $(cat $b/cycle_count 2>/dev/null)"
  echo "  Now: $(cat $b/capacity)% $(cat $b/status), charge limit $(cat $b/charge_control_end_threshold 2>/dev/null)%"
fi

hdr "Firmware security (HSI)"
timeout 20 fwupdmgr security --force 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^Host Security ID' | sed 's/^/  /' || true
