#!/usr/bin/env bash
# Thermal stress test: CPU only, GPU only, then both, with cool-downs between.
# Takes about 28 minutes. Run on AC, Performance profile, on a hard surface.
#
#   scripts/thermal-test.sh [out_dir]         run the test (default ~/thermal-tests/<date>)
#   scripts/thermal-test.sh --summary log.csv summarize an existing log
#
# Compare the summary with scripts/thermal-baseline.txt.
set -u

PHASE_S=420
COOL_S=120
BASELINE="$(dirname "$(readlink -f "$0")")/thermal-baseline.txt"

summary() {
  awk -F, '
    NR > 1 { n++; t[n]=$1; ph[n]=$2; pkg[n]=$3; mhz[n]=$5; gc[n]=$9; gw[n]=$10; gm[n]=$11 }
    END {
      split("cpu gpu both", order, " ")
      printf "%-5s %8s %9s %9s %8s %8s %8s %13s\n", "phase", "pkg_max", "pkg_end", "cpu_mhz", "gpu_max", "gpu_w", "gpu_mhz", "pkg_drop_30s"
      for (o = 1; o <= 3; o++) {
        p = order[o]; first = 0; last = 0
        for (i = 1; i <= n; i++) if (ph[i] == p) { if (!first) first = i; last = i }
        if (!first) continue
        # Steady state: the last 60 s of the load phase
        pmax = 0; gmax = 0; c = 0; sp = 0; sm = 0; sgw = 0; sgm = 0
        for (i = first; i <= last; i++) {
          if (pkg[i] > pmax) pmax = pkg[i]
          if (gc[i] > gmax) gmax = gc[i]
          if (t[i] >= t[last] - 60) { c++; sp += pkg[i]; sm += mhz[i]; sgw += gw[i]; sgm += gm[i] }
        }
        # Cool-down speed: package temp 30 s after the load stopped
        drop = "-"
        for (i = last + 1; i <= n; i++) if (t[i] >= t[last] + 30) { drop = sprintf("%.0f->%.0f C", pkg[last], pkg[i]); break }
        printf "%-5s %7.0fC %8.1fC %9.0f %7.0fC %7.1fW %8.0f %13s\n", p, pmax, sp/c, sm/c, gmax, sgw/c, sgm/c, drop
      }
    }' "$1"
}

if [ "${1:-}" = "--summary" ]; then
  summary "$2"
  exit
fi

OUT=${1:-$HOME/thermal-tests/$(date +%Y-%m-%d-%H%M)}
mkdir -p "$OUT"
LOG=$OUT/log.csv

[ "$(cat /sys/class/power_supply/ADP0/online 2>/dev/null)" = 1 ] || echo "WARNING: not on AC power, results won't match the baseline"
asusctl profile get 2>/dev/null | grep -q 'Active profile: Performance' || echo "WARNING: profile is not Performance, results won't match the baseline"

echo "Fetching stress-ng and FurMark..."
STRESS=$(nix build --no-link --print-out-paths nixpkgs#stress-ng) || exit 1
FURMARK=$(NIXPKGS_ALLOW_UNFREE=1 nix build --impure --no-link --print-out-paths nixpkgs#furmark) || exit 1

PHASE=$OUT/.phase
echo idle > "$PHASE"

throttle_sum() { cat /sys/devices/system/cpu/cpu*/thermal_throttle/"$1" | awk '{s+=$1} END{print s}'; }

logger() {
  echo "t,phase,pkg_c,core_max_c,mhz_avg,mhz_pcore_max,cpu_fan,gpu_fan,gpu_c,gpu_w,gpu_mhz,gpu_throttle,pkg_thr,core_thr,nvme_c" > "$LOG"
  local t0=$(date +%s)
  while :; do
    local pkg core cfan gfan nvme mhz pmax g
    pkg=$(sensors coretemp-isa-0000 -u | awk '/Package id 0/{f=1} f&&/temp1_input/{print $2;exit}')
    core=$(sensors coretemp-isa-0000 -u | awk '/_input/{if($2>m)m=$2} END{print m}')
    cfan=$(sensors asus-isa-000a -u | awk '/fan1_input/{print $2}')
    gfan=$(sensors asus-isa-000a -u | awk '/fan2_input/{print $2}')
    nvme=$(sensors nvme-pci-e100 -u | awk '/temp1_input/{print $2;exit}')
    mhz=$(awk '/cpu MHz/{s+=$4;n++} END{printf "%.0f", s/n}' /proc/cpuinfo)
    pmax=$(awk '/cpu MHz/{if($4>m)m=$4} END{printf "%.0f", m}' /proc/cpuinfo)
    g=$(nvidia-smi --query-gpu=temperature.gpu,power.draw,clocks.gr,clocks_throttle_reasons.active --format=csv,noheader,nounits 2>/dev/null | tr -d ' ')
    [ -z "$g" ] && g=",,,"
    echo "$(( $(date +%s) - t0 )),$(cat "$PHASE"),$pkg,$core,$mhz,$pmax,$cfan,$gfan,$g,$(throttle_sum package_throttle_count),$(throttle_sum core_throttle_count),$nvme" >> "$LOG"
    sleep 2
  done
}

cpu_load() { "$STRESS/bin/stress-ng" --cpu 0 --cpu-method matrixprod --timeout ${PHASE_S}s >/dev/null 2>&1; }

# FurMark segfaults on exit once --max-time is reached; the load itself is unaffected
gpu_load() {
  ( DISPLAY=${DISPLAY:-:0} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-1} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} \
    nvidia-offload "$FURMARK/bin/furmark" --demo furmark-gl --width 1280 --height 720 \
    --max-time $PHASE_S --no-score-box --disable-traces || true ) >/dev/null 2>&1
}

logger &
LPID=$!
trap 'kill $LPID 2>/dev/null; pkill -f "$STRESS/bin/stress-ng"; pkill -f "$FURMARK/"; rm -f "$PHASE"' EXIT

phase() { echo "$1" > "$PHASE"; echo "$(date +%H:%M:%S) $1"; }

phase idle;  sleep 30
phase cpu;   cpu_load
phase cool1; sleep $COOL_S
phase gpu;   gpu_load
phase cool2; sleep $COOL_S
phase both
gpu_load &
GPID=$!
cpu_load
wait $GPID
phase cool3; sleep 60

echo
echo "Results ($LOG):"
summary "$LOG"
if [ -f "$BASELINE" ]; then
  echo
  echo "Baseline ($BASELINE):"
  cat "$BASELINE"
fi
