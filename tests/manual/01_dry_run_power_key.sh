#!/bin/bash
# Manual CM5 test 01: step-by-step dry-run power key monitor verification.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
LOG_FILE="$(pwd)/upm_01_power_key_$(date '+%Y%m%d_%H%M%S').log"
readonly LOG_FILE
readonly SVC_POWER="upm_power_key_monitor.service"
readonly SVC_BATT="upm_batt_monitor.service"

WAS_POWER_ACTIVE="false"
WAS_BATT_ACTIVE="false"
MON_PID=""

# shellcheck disable=SC2317
cleanup() {
  set +e
  if [ -n "${MON_PID:-}" ] && kill -0 "$MON_PID" 2>/dev/null; then
    kill -TERM "$MON_PID" 2>/dev/null || true
    wait "$MON_PID" 2>/dev/null || true
  fi
  if [ "$WAS_POWER_ACTIVE" = "true" ]; then
    systemctl start "$SVC_POWER" >/dev/null 2>&1 || true
  fi
  if [ "$WAS_BATT_ACTIVE" = "true" ]; then
    systemctl start "$SVC_BATT" >/dev/null 2>&1 || true
  fi
  printf '\n[01] Service restore complete. Log saved at: %s\n' "$LOG_FILE"
}

wait_for_log() {
  local start_line="$1"
  local pattern="$2"
  while true; do
    if tail -n +"$((start_line + 1))" "$LOG_FILE" 2>/dev/null \
      | grep -F "$pattern" >/dev/null; then
      return 0
    fi
    if ! kill -0 "$MON_PID" 2>/dev/null; then
      printf 'FAIL: Monitor exited unexpectedly. Check %s\n' "$LOG_FILE"
      return 1
    fi
    sleep 0.1
  done
}

run_step() {
  local step_num="$1"
  local prompt="$2"
  local pattern="$3"
  local start_line
  start_line=$(wc -l < "$LOG_FILE")
  printf '\n[Step %s] %s\n' "$step_num" "$prompt"
  printf '  Waiting for log: %s ...\n' "$pattern"
  if wait_for_log "$start_line" "$pattern"; then
    printf '  PASS [Step %s]\n' "$step_num"
  else
    return 1
  fi
}

if [ "$EUID" -ne 0 ]; then
  printf 'ERROR: Run as root: sudo bash %s\n' "$0" >&2
  exit 1
fi

if systemctl is-active --quiet "$SVC_POWER" 2>/dev/null; then
  WAS_POWER_ACTIVE="true"
fi
if systemctl is-active --quiet "$SVC_BATT" 2>/dev/null; then
  WAS_BATT_ACTIVE="true"
fi

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf '=== [01] Stopping active UPM services ===\n'
systemctl stop "$SVC_POWER" "$SVC_BATT" >/dev/null 2>&1 || true

: > "$LOG_FILE"
printf '=== [01] Starting dry_run_monitor_power_key ===\n'
UPM_ENABLE_DEBUG=true bash "$REPO_ROOT/src/upm-cli.sh" \
  dry_run_monitor_power_key > "$LOG_FILE" 2>&1 &
MON_PID=$!

wait_for_log 0 "Listening to events on"
printf 'Monitor ready. Log: %s\n' "$LOG_FILE"

run_step "1/4" \
  "Press and release the power button once (short press)." \
  "(DRY RUN) Short press hook triggered."

run_step "2/4" \
  "Double-tap the power button quickly (within 1s)." \
  "Short press ignored (Cooldown)."

run_step "3/4" \
  "Hold the power button for 2 seconds, then release." \
  "(DRY RUN) 2s hold hook triggered."

run_step "4/4" \
  "Hold the power button for 5 seconds, then release." \
  "(DRY RUN) 5s hold hook triggered."

printf '\n=== [01] Stopping monitor & verifying AXP228 0x36 restore ===\n'
kill -TERM "$MON_PID" 2>/dev/null || true
wait "$MON_PID" 2>/dev/null || true
MON_PID=""

rc=0
if grep -Fq "Restoring AXP228 register 0x36 to:" "$LOG_FILE"; then
  printf 'PASS: AXP228 0x36 restore logged.\n'
else
  printf 'FAIL: Missing AXP228 0x36 restore log!\n'
  rc=1
fi
if grep -Fq "Power key monitor cleanup complete." "$LOG_FILE"; then
  printf 'PASS: Power key monitor cleanup logged.\n'
else
  printf 'FAIL: Missing cleanup completion log!\n'
  rc=1
fi
exit "$rc"
