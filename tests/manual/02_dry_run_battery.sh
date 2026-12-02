#!/bin/bash
# Manual CM5 test 02: step-by-step dry-run battery monitor verification.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
LOG_FILE="$(pwd)/upm_02_battery_$(date '+%Y%m%d_%H%M%S').log"
readonly LOG_FILE
readonly SVC_BATT="upm_batt_monitor.service"
readonly CPU_FREQ_FILE=\
"/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"

WAS_BATT_ACTIVE="false"
MON_PID=""

# shellcheck disable=SC2317
cleanup() {
  set +e
  if [ -n "${MON_PID:-}" ] && kill -0 "$MON_PID" 2>/dev/null; then
    kill -TERM "$MON_PID" 2>/dev/null || true
    wait "$MON_PID" 2>/dev/null || true
  fi
  if [ "$WAS_BATT_ACTIVE" = "true" ]; then
    systemctl start "$SVC_BATT" >/dev/null 2>&1 || true
  fi
  printf '\n[02] Service restore complete. Log saved at: %s\n' "$LOG_FILE"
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

if systemctl is-active --quiet "$SVC_BATT" 2>/dev/null; then
  WAS_BATT_ACTIVE="true"
fi

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf '=== [02] Stopping %s (keeping power key service) ===\n' "$SVC_BATT"
systemctl stop "$SVC_BATT" >/dev/null 2>&1 || true

bl_dir=$(find /sys/class/backlight -maxdepth 1 -mindepth 1 \
  2>/dev/null | head -n 1 || true)
before_freq=$(cat "$CPU_FREQ_FILE" 2>/dev/null || true)
before_bright=""
if [ -n "$bl_dir" ] && [ -f "$bl_dir/brightness" ]; then
  before_bright=$(cat "$bl_dir/brightness" 2>/dev/null || true)
fi

: > "$LOG_FILE"
printf '=== [02] Starting dry_run_monitor_battery ===\n'
UPM_ENABLE_DEBUG=true bash "$REPO_ROOT/src/upm-cli.sh" \
  dry_run_monitor_battery > "$LOG_FILE" 2>&1 &
MON_PID=$!

wait_for_log 0 "DRY RUN MODE ENABLED (Battery Monitor)"
printf 'Monitor ready. Log: %s\n' "$LOG_FILE"
printf 'Precondition: battery > 30%% and no HDMI connected.\n'

run_step "1/3" \
  "Plug or unplug the USB charger to trigger a charging change." \
  "[Eval] Charging changed:"

run_step "2/3" \
  "Unplug charger and turn off screen (wait for debounce start)." \
  "[Debounce] Delaying state (powersave)"

run_step "3/3" \
  "Within 5s, plug charger back in or turn screen on (cancel debounce)." \
  "Killing active timer subshell"

printf '\n=== [02] Stopping monitor & verifying cleanup / no mutation ===\n'
kill -TERM "$MON_PID" 2>/dev/null || true
wait "$MON_PID" 2>/dev/null || true
MON_PID=""

after_freq=$(cat "$CPU_FREQ_FILE" 2>/dev/null || true)
after_bright=""
if [ -n "$bl_dir" ] && [ -f "$bl_dir/brightness" ]; then
  after_bright=$(cat "$bl_dir/brightness" 2>/dev/null || true)
fi

rc=0
if grep -Fq "Battery monitor cleanup complete." "$LOG_FILE"; then
  printf 'PASS: Battery monitor cleanup logged.\n'
else
  printf 'FAIL: Missing cleanup completion log!\n'
  rc=1
fi
if [ "$before_freq" = "$after_freq" ]; then
  printf 'PASS: CPU scaling_max_freq unchanged (%s).\n' "${after_freq:-n/a}"
else
  printf 'FAIL: CPU freq mutated (%s -> %s)!\n' "$before_freq" "$after_freq"
  rc=1
fi
if [ "$before_bright" = "$after_bright" ]; then
  printf 'PASS: Backlight brightness unchanged (%s).\n' "${after_bright:-n/a}"
else
  printf 'FAIL: Brightness mutated (%s -> %s)!\n' \
    "$before_bright" "$after_bright"
  rc=1
fi
exit "$rc"
