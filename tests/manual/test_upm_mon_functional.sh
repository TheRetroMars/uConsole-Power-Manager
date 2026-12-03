#!/bin/bash
# Manual Test MT3: upm_mon.ko throttle, auto-recovery, and uevent E2E test.
set -euo pipefail

readonly SYS_MON="/sys/class/upm_mon/upm_mon0"
readonly SYS_CPU="/sys/devices/system/cpu/cpufreq/policy0"
readonly BATT_SVC="upm_batt_monitor.service"
LOG_TS=$(date '+%Y%m%d_%H%M%S')
readonly LOG_FILE="./upm_mon_mt3_${LOG_TS}.log"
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
UDEV_PID=""
UDEV_TMP=""
ORIG_EN=""
ORIG_FREQ=""
ORIG_HOLD=""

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
  if [ -n "${UDEV_PID:-}" ]; then
    kill -TERM "$UDEV_PID" 2>/dev/null || true
    wait "$UDEV_PID" 2>/dev/null || true
  fi
  if [ -n "${UDEV_TMP:-}" ]; then
    rm -f "$UDEV_TMP" 2>/dev/null || true
  fi
  if [ -n "${ORIG_FREQ:-}" ] && [ -w "${SYS_MON}/throttle_freq_khz" ]; then
    { printf '%s\n' "$ORIG_FREQ" > "${SYS_MON}/throttle_freq_khz"; } \
      2>/dev/null || true
  fi
  if [ -n "${ORIG_HOLD:-}" ] && [ -w "${SYS_MON}/hold_ms" ]; then
    { printf '%s\n' "$ORIG_HOLD" > "${SYS_MON}/hold_ms"; } 2>/dev/null || true
  fi
  if [ -n "${ORIG_EN:-}" ] && [ -w "${SYS_MON}/enable" ]; then
    { printf '%s\n' "$ORIG_EN" > "${SYS_MON}/enable"; } 2>/dev/null || true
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
if ! command -v udevadm >/dev/null 2>&1; then
  echo "ERROR: udevadm missing."
  exit 1
fi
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
ORIG_EN=$(cat "${SYS_MON}/enable")
ORIG_FREQ=$(cat "${SYS_MON}/throttle_freq_khz")
ORIG_HOLD=$(cat "${SYS_MON}/hold_ms")
log_line "MT3 started (orig en=${ORIG_EN} freq=${ORIG_FREQ} hold=${ORIG_HOLD})"

if step_gate "Step 1/2" "Verify enable=0 rejects inject_test (-EPERM)"; then
  printf '0\n' > "${SYS_MON}/enable"
  if { printf '1\n' > "${SYS_MON}/inject_test"; } 2>/dev/null; then
    step_end "Step 1/2" "FAIL"
  else
    step_end "Step 1/2" "PASS"
  fi
fi

if step_gate "Step 2/2" "Trigger inject_test: throttle, uevent & recover"; then
  cmin=$(cat "${SYS_CPU}/cpuinfo_min_freq")
  f_pre=$(cat "${SYS_CPU}/scaling_max_freq")
  st_pre=$(cat "${SYS_MON}/status")
  a_pre=0
  if [[ "$st_pre" =~ alerts=([0-9]+) ]]; then
    a_pre="${BASH_REMATCH[1]}"
  fi
  printf '%s\n' "$cmin" > "${SYS_MON}/throttle_freq_khz"
  printf '3000\n' > "${SYS_MON}/hold_ms"
  printf '1\n' > "${SYS_MON}/enable"
  UDEV_TMP=$(mktemp)
  stdbuf -oL udevadm monitor --kernel --subsystem-match=upm_mon \
    > "$UDEV_TMP" 2>/dev/null &
  UDEV_PID=$!
  sleep 0.3
  dmesg_pre=$(dmesg | wc -l)
  printf '1\n' > "${SYS_MON}/inject_test"
  sleep 0.2
  f_mid=$(cat "${SYS_CPU}/scaling_max_freq")
  st_mid=$(cat "${SYS_MON}/status")
  sleep 3.5
  f_post=$(cat "${SYS_CPU}/scaling_max_freq")
  st_post=$(cat "${SYS_MON}/status")
  kill -TERM "$UDEV_PID" 2>/dev/null || true
  wait "$UDEV_PID" 2>/dev/null || true
  UDEV_PID=""
  uev=$(grep -c " change .*(upm_mon)" "$UDEV_TMP" || true)
  dmesg_ev=$(dmesg | tail -n +"$((dmesg_pre + 1))" \
    | grep "upm_mon: throttle" || true)
  if [ -n "$dmesg_ev" ]; then
    while IFS= read -r line; do
      log_line "dmesg: ${line}"
    done <<< "$dmesg_ev"
  else
    log_line "dmesg: (no 'upm_mon: throttle' entries)"
  fi
  log_line "freq: pre=${f_pre} mid=${f_mid} post=${f_post} uevent_cnt=${uev}"
  log_line "status mid=[${st_mid}] post=[${st_post}]"
  a_post=0
  if [[ "$st_post" =~ alerts=([0-9]+) ]]; then
    a_post="${BASH_REMATCH[1]}"
  fi
  if [ "$f_mid" -le "$cmin" ] && [ "$f_post" -eq "$f_pre" ] \
    && [ "$a_post" -eq $((a_pre + 1)) ] && [ "$uev" -ge 1 ]; then
    step_end "Step 2/2" "PASS"
  else
    step_end "Step 2/2" "FAIL"
  fi
fi

if [ "$MOD_LOADED_BY_TEST" = "false" ]; then
  log_line "Optional UPM check: open another terminal and run:"
  log_line "  sudo upm dry_run_monitor_battery"
  log_line "Then trigger: echo 1 | sudo tee ${SYS_MON}/inject_test"
fi
