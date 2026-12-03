#!/bin/bash
# Manual Test MT1: upm_mon.ko load/unload, Safe-Start, and cycle stability.
set -euo pipefail

readonly SYS_MON="/sys/class/upm_mon/upm_mon0"
readonly BATT_SVC="upm_batt_monitor.service"
LOG_TS=$(date '+%Y%m%d_%H%M%S')
readonly LOG_FILE="./upm_mon_mt1_${LOG_TS}.log"
PASS_CNT=0
FAIL_CNT=0
SKIP_CNT=0
CURRENT_STEP="init"
ABORT_SIG=""
CLEANUP_DONE="false"
LOG_READY="false"
KO_PATH=""
SVC_WAS_ACTIVE="false"
TEST_STARTED="false"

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
  if [ "${TEST_STARTED:-false}" = "true" ] && [ -d /sys/module/upm_mon ]; then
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
    ABORT_SIG="EOF"
    exit 1
  fi
  case "$ans" in
    s|S)
      SKIP_CNT=$((SKIP_CNT + 1))
      log_line "=== [SKIP] ${step} ==="
      flush_log
      return 1
      ;;
    q|Q)
      ABORT_SIG="USER_QUIT"
      exit 0
      ;;
  esac
  log_line "=== [START] ${step} ==="
  flush_log
  return 0
}

step_end() {
  local step="$1" res="$2"
  if [ "$res" = "PASS" ]; then
    PASS_CNT=$((PASS_CNT + 1))
  else
    FAIL_CNT=$((FAIL_CNT + 1))
  fi
  log_line "=== [END] ${step} => ${res} ==="
  flush_log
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
if ! command -v modinfo >/dev/null 2>&1; then
  echo "ERROR: modinfo missing."
  exit 1
fi
if [ -n "$KO_PATH" ]; then
  [ -f "$KO_PATH" ] || { echo "ERROR: ${KO_PATH} not found."; exit 1; }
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
elif ! modinfo upm_mon >/dev/null 2>&1; then
  echo "ERROR: upm_mon.ko is not installed."
  exit 1
fi
: > "$LOG_FILE" || { echo "ERROR: Cannot write ${LOG_FILE}"; exit 1; }
LOG_READY="true"
if [ -n "$KO_PATH" ]; then
  log_line "MT1 started on $(uname -r) (mode=ko:${KO_PATH})"
else
  log_line "MT1 started on $(uname -r) (mode=modprobe)"
fi

if systemctl is-active --quiet "$BATT_SVC" 2>/dev/null; then
  SVC_WAS_ACTIVE="true"
  log_line "Stopping ${BATT_SVC} for test (will restore on exit)..."
  systemctl stop "$BATT_SVC"
fi
TEST_STARTED="true"

if [ -d /sys/module/upm_mon ]; then
  log_line "Pre-clean: unloading existing upm_mon..."
  if ! unload_mod 2>/dev/null; then
    ref=$(cat /sys/module/upm_mon/refcnt 2>/dev/null || echo "?")
    log_line "FAIL: upm_mon busy (refcnt=${ref}); aborting."
    exit 1
  fi
fi

DMESG_BASE=$(dmesg | wc -l)
REG_E6_PRE=$(i2cget -f -y 3 0x34 0xe6 2>/dev/null || echo "N/A")
log_line "Baseline: dmesg_lines=${DMESG_BASE} reg_0xe6=${REG_E6_PRE}"

if step_gate "Step 1/3" "Load upm_mon and verify api_version & enable=0"; then
  if load_mod && [ -r "${SYS_MON}/api_version" ] \
    && [ "$(cat "${SYS_MON}/enable" 2>/dev/null || true)" = "0" ]; then
    log_line "api_version=$(cat "${SYS_MON}/api_version") enable=0"
    step_end "Step 1/3" "PASS"
  else
    step_end "Step 1/3" "FAIL"
  fi
fi

if step_gate "Step 2/3" "Unload upm_mon and verify teardown & 0xE6"; then
  if unload_mod && [ ! -d "$SYS_MON" ]; then
    REG_E6_POST=$(i2cget -f -y 3 0x34 0xe6 2>/dev/null || echo "N/A")
    log_line "Post-unload reg_0xe6=${REG_E6_POST}"
    if [ "$REG_E6_PRE" = "$REG_E6_POST" ]; then
      step_end "Step 2/3" "PASS"
    else
      step_end "Step 2/3" "FAIL"
    fi
  else
    ref=$(cat /sys/module/upm_mon/refcnt 2>/dev/null || echo "?")
    log_line "Unload failed (refcnt=${ref})"
    step_end "Step 2/3" "FAIL"
  fi
fi

if step_gate "Step 3/3" "Run 10x load/unload stress cycle & dmesg check"; then
  ok="true"
  for i in $(seq 1 10); do
    log_line "Cycle ${i}/10..."
    if ! { load_mod && [ -r "${SYS_MON}/api_version" ] \
      && unload_mod; }; then
      ok="false"
      break
    fi
  done
  NEW_ERR=$(dmesg | tail -n +"$((DMESG_BASE + 1))" \
    | grep -E "BUG:|WARNING:|Call Trace|taint" \
    | grep -v "out-of-tree module taints kernel" || true)
  if [ -n "$NEW_ERR" ]; then
    log_line "dmesg errors: ${NEW_ERR}"
    ok="false"
  fi
  if [ "$ok" = "true" ]; then
    step_end "Step 3/3" "PASS"
  else
    step_end "Step 3/3" "FAIL"
  fi
fi
