#!/bin/bash
# Manual Test MT2: Cross-check upm_mon sysfs against cpufreq/I2C/battery.
set -euo pipefail

readonly SYS_MON="/sys/class/upm_mon/upm_mon0"
readonly SYS_CPU="/sys/devices/system/cpu/cpufreq/policy0"
readonly SYS_BATT="/sys/class/power_supply/axp20x-battery"
readonly BATT_SVC="upm_batt_monitor.service"
LOG_TS=$(date '+%Y%m%d_%H%M%S')
readonly LOG_FILE="./upm_mon_mt2_${LOG_TS}.log"
PASS_CNT=0
FAIL_CNT=0
SKIP_CNT=0
CURRENT_STEP="init"
ABORT_SIG=""
CLEANUP_DONE="false"
LOG_READY="false"
KO_PATH=""
SVC_WAS_ACTIVE="false"
MOD_LOADED_BY_TEST="false"
ORIG_PCT=""

log_line() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" | tee -a "$LOG_FILE"
}
flush_log() { sync "$LOG_FILE" 2>/dev/null || sync || true; }

cleanup_log() {
  if [ "${LOG_READY:-false}" = "true" ]; then
    log_line "$1" || true
  else
    printf '%s\n' "$1" >&2
  fi
}

load_mod() {
  if [ -n "${KO_PATH:-}" ]; then
    insmod "$KO_PATH"
  else
    modprobe upm_mon
  fi
}

unload_mod() {
  if [ -n "${KO_PATH:-}" ]; then
    rmmod upm_mon
  else
    modprobe -r upm_mon
  fi
}

cleanup() {
  set +e
  [ "${CLEANUP_DONE:-false}" = "true" ] && return
  CLEANUP_DONE="true"
  trap '' SIGINT SIGTERM SIGHUP
  if [ -n "${ORIG_PCT:-}" ] && [ -w "${SYS_MON}/low_pwr_level_pct" ]; then
    { printf '%s\n' "$ORIG_PCT" > "${SYS_MON}/low_pwr_level_pct"; } \
      2>/dev/null || true
  fi
  if [ "${MOD_LOADED_BY_TEST:-false}" = "true" ] \
    && [ -d /sys/module/upm_mon ]; then
    if unload_mod 2>/dev/null; then
      cleanup_log "Cleanup: unloaded upm_mon"
    else
      ref=$(cat /sys/module/upm_mon/refcnt 2>/dev/null || echo "?")
      cleanup_log "Cleanup WARN: failed to unload upm_mon (refcnt=${ref})"
    fi
  fi
  if [ "${SVC_WAS_ACTIVE:-false}" = "true" ]; then
    if systemctl start "$BATT_SVC" 2>/dev/null; then
      cleanup_log "Cleanup: restarted ${BATT_SVC}"
    else
      cleanup_log "Cleanup WARN: failed to restart ${BATT_SVC}"
    fi
  fi
  if [ "${LOG_READY:-false}" = "true" ]; then
    if [ -n "${ABORT_SIG:-}" ]; then
      log_line "=== [ABORTED] ${CURRENT_STEP} (signal=${ABORT_SIG}) ==="
      flush_log
    fi
    log_line \
      "=== SUMMARY: PASS=${PASS_CNT} FAIL=${FAIL_CNT} SKIP=${SKIP_CNT} ==="
    log_line "Log saved: ${LOG_FILE}"
    flush_log
  fi
}
trap 'ABORT_SIG="SIGINT"; cleanup; exit 130' SIGINT
trap 'ABORT_SIG="SIGTERM"; cleanup; exit 143' SIGTERM
trap 'ABORT_SIG="SIGHUP"; cleanup; exit 129' SIGHUP
trap 'cleanup' EXIT

step_gate() {
  local step="$1" desc="$2" ans=""
  CURRENT_STEP="$step"
  printf '\n--- %s: %s ---\n' "$step" "$desc"
  if ! read -r -p "[Enter] run / [s] skip / [q] abort: " ans; then
    ABORT_SIG="EOF"; exit 1
  fi
  case "$ans" in
    s|S) SKIP_CNT=$((SKIP_CNT + 1)); log_line "=== [SKIP] ${step} ==="
         flush_log; return 1 ;;
    q|Q) ABORT_SIG="USER_QUIT"; exit 0 ;;
  esac
  log_line "=== [START] ${step} ==="; flush_log; return 0
}

step_end() {
  local step="$1" res="$2"
  if [ "$res" = "PASS" ]; then
    PASS_CNT=$((PASS_CNT + 1))
  else
    FAIL_CNT=$((FAIL_CNT + 1))
  fi
  log_line "=== [END] ${step} => ${res} ==="; flush_log
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ko)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "ERROR: --ko requires a non-empty path."
        exit 1
      fi
      KO_PATH="$2"
      shift 2
      ;;
    *)
      echo "Usage: sudo bash $0 [--ko /path/to/upm_mon.ko]"
      exit 1
      ;;
  esac
done

[ "$EUID" -eq 0 ] || { echo "Run as root (sudo bash $0)"; exit 1; }
grep -q "Compute Module 5" /proc/device-tree/model 2>/dev/null || {
  echo "ERROR: Compute Module 5 required."; exit 1
}
command -v i2cget >/dev/null 2>&1 || { echo "ERROR: i2cget missing."; exit 1; }
if [ -n "$KO_PATH" ]; then
  [ -f "$KO_PATH" ] || { echo "ERROR: ${KO_PATH} not found."; exit 1; }
  if ! command -v modinfo >/dev/null 2>&1; then
    echo "ERROR: modinfo missing."
    exit 1
  fi
  ko_name=$(modinfo -F name "$KO_PATH" 2>/dev/null || true)
  if [ "$ko_name" != "upm_mon" ]; then
    echo "ERROR: ${KO_PATH} is not upm_mon (name=${ko_name:-?})."
    exit 1
  fi
  ko_vm=$(modinfo -F vermagic "$KO_PATH" 2>/dev/null || true)
  case "$ko_vm" in
    "$(uname -r) "*) ;;
    *)
      echo "ERROR: vermagic mismatch (need $(uname -r))."
      exit 1
      ;;
  esac
  if ! command -v readelf >/dev/null 2>&1; then
    echo "ERROR: readelf missing."
    exit 1
  fi
  if ! readelf -r "$KO_PATH" | grep -A 5 'this_module' \
    | grep -E '^0+4a8[[:space:]].*[[:space:]]cleanup_module([[:space:]]|$)' \
    >/dev/null; then
    echo "ERROR: cleanup_module offset != 0x4a8; refusing insmod."
    exit 1
  fi
elif [ ! -d /sys/module/upm_mon ]; then
  if ! command -v modinfo >/dev/null 2>&1 \
    || ! modinfo upm_mon >/dev/null 2>&1; then
    echo "ERROR: upm_mon.ko is not installed."
    exit 1
  fi
fi

: > "$LOG_FILE" || { echo "ERROR: Cannot write ${LOG_FILE}"; exit 1; }
LOG_READY="true"

if systemctl is-active --quiet "$BATT_SVC" 2>/dev/null; then
  SVC_WAS_ACTIVE="true"
  log_line "Stopping ${BATT_SVC} for test (will restore on exit)..."
  systemctl stop "$BATT_SVC"
fi

if [ -n "$KO_PATH" ]; then
  if [ -d /sys/module/upm_mon ]; then
    log_line "Unloading existing upm_mon before loading ${KO_PATH}..."
    if ! rmmod upm_mon 2>/dev/null; then
      ref=$(cat /sys/module/upm_mon/refcnt 2>/dev/null || echo "?")
      log_line "FAIL: upm_mon busy (refcnt=${ref}); aborting."
      exit 1
    fi
  fi
  load_mod
  MOD_LOADED_BY_TEST="true"
elif [ ! -d /sys/module/upm_mon ]; then
  load_mod
  MOD_LOADED_BY_TEST="true"
fi

if [ ! -d "$SYS_MON" ]; then
  log_line "ERROR: ${SYS_MON} missing after module load."
  exit 1
fi
ORIG_PCT=$(cat "${SYS_MON}/low_pwr_level_pct" 2>/dev/null || true)
log_line "MT2 started (orig low_pwr_level_pct=${ORIG_PCT})"

if step_gate "Step 1/4" "Cross-check throttle_freq_khz vs cpufreq policy0"; then
  cmin=$(cat "${SYS_CPU}/cpuinfo_min_freq")
  cmax=$(cat "${SYS_CPU}/cpuinfo_max_freq")
  tf=$(cat "${SYS_MON}/throttle_freq_khz")
  log_line "cpufreq=[${cmin}..${cmax}] throttle_freq_khz=${tf}"
  if [ "$tf" -ge "$cmin" ] && [ "$tf" -le "$cmax" ]; then
    step_end "Step 1/4" "PASS"
  else
    step_end "Step 1/4" "FAIL"
  fi
fi

if step_gate "Step 2/4" "Verify 0xE6 update and 0x31/0x36 untouched"; then
  r31_a=$(i2cget -f -y 3 0x34 0x31)
  r36_a=$(i2cget -f -y 3 0x34 0x36)
  re6_a=$(i2cget -f -y 3 0x34 0xe6)
  target_pct=12
  if [ "$ORIG_PCT" = "12" ]; then
    target_pct=15
  fi
  printf '%s\n' "$target_pct" > "${SYS_MON}/low_pwr_level_pct"
  r31_b=$(i2cget -f -y 3 0x34 0x31)
  r36_b=$(i2cget -f -y 3 0x34 0x36)
  re6_b=$(i2cget -f -y 3 0x34 0xe6)
  log_line "0x31:${r31_a}->${r31_b} 0x36:${r36_a}->${r36_b}"
  log_line "0xE6:${re6_a}->${re6_b}"
  if [ "$r31_a" = "$r31_b" ] && [ "$r36_a" = "$r36_b" ] \
    && [ "$re6_a" != "$re6_b" ]; then
    step_end "Step 2/4" "PASS"
  else
    step_end "Step 2/4" "FAIL"
  fi
fi

if step_gate "Step 3/4" "Cross-check status, /proc/interrupts, battery"; then
  st=$(cat "${SYS_MON}/status")
  cap=$(cat "${SYS_BATT}/capacity" 2>/dev/null || echo "ERR")
  volt=$(cat "${SYS_BATT}/voltage_now" 2>/dev/null || echo "ERR")
  irqs=$(grep -i axp /proc/interrupts || true)
  log_line "status=[${st}] batt_cap=${cap}% batt_uv=${volt}"
  log_line "irqs=${irqs}"
  if [[ "$st" == *"state="* ]] && [[ "$cap" =~ ^[0-9]+$ ]]; then
    step_end "Step 3/4" "PASS"
  else
    step_end "Step 3/4" "FAIL"
  fi
fi

if step_gate "Step 4/4" "Verify invalid inputs return error (-EINVAL)"; then
  ok="true"
  if { printf 'abc\n' > "${SYS_MON}/enable"; } 2>/dev/null; then ok="false"; fi
  if { printf '0\n' > "${SYS_MON}/hold_ms"; } 2>/dev/null; then ok="false"; fi
  if [ "$ok" = "true" ]; then
    step_end "Step 4/4" "PASS"
  else
    step_end "Step 4/4" "FAIL"
  fi
fi
