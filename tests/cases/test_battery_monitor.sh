#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

BATT_DIR="$UPM_SYS_DIR/class/power_supply/axp20x-battery"
BL_DIR="$UPM_SYS_DIR/class/backlight/backlight"
CPU_DIR="$UPM_SYS_DIR/devices/system/cpu/cpufreq/policy0"
ACTIVE_MODE_FILE="$UPM_STATE_DIR/active_mode"
RUNTIME_STATE_FILE="$UPM_RUN_DIR/runtime_state"
LOCK_FILE="$UPM_RUN_DIR/upm_battery.lock"

reset_state() {
  : > "$UPM_MOCK_LOG"
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf '5\n' > "$BL_DIR/brightness"
  printf '9\n' > "$BL_DIR/max_brightness"
  printf '0\n' > "$BL_DIR/bl_power"
  printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
  printf '2400000\n' > "$CPU_DIR/cpuinfo_max_freq"
  rm -f "$LOCK_FILE" "$ACTIVE_MODE_FILE" "$RUNTIME_STATE_FILE"
  rm -f "$UPM_RUN_DIR/mode_reload" "$UPM_RUN_DIR/ext_display_sleep"
  rm -f "$UPM_PROFILES_FILE"
  cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
  rm -f "$UPM_RUN_DIR"/upm_events_*.fifo
  rm -f "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
}

wait_for_monitor() {
  local tries=0
  while [[ ! -f "$LOCK_FILE" && "$tries" -lt 40 ]]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  sleep 0.15
}

count_pattern() {
  local file="$1"
  local pat="$2"
  local cnt
  cnt=$(grep -c "$pat" "$file" 2>/dev/null || true)
  printf '%s\n' "${cnt:-0}"
}

start_batt_monitor() {
  local debounce="$1"
  local dry="$2"
  UPM_BATT_STATE_DEBOUNCE_SEC="$debounce" bash -c '
    source "$1"
    upm_monitor_battery "$2"
  ' _ "$REPO_ROOT/src/upm-cli.sh" "$dry" >/dev/null 2>&1 &
  MON_PID=$!
}

test_threshold_crossings_and_jumps() {
  reset_state
  printf '51\n' > "$BATT_DIR/capacity"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.1" false
  local mon_pid="$MON_PID"
  wait_for_monitor

  # Single-step crossings: 51->50, 21->20, 11->10, 6->5, 50->51
  printf '50\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.12
  printf '21\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.08
  printf '20\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.12
  printf '11\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.08
  printf '10\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.12
  printf '6\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.08
  printf '5\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.12

  local log_data
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "batt_below_50" "51->50 fires batt_below_50"
  assert_contains "$log_data" "batt_below_20" "21->20 fires batt_below_20"
  assert_contains "$log_data" "batt_below_10" "11->10 fires batt_below_10"
  assert_contains "$log_data" "batt_below_5" "6->5 fires batt_below_5"

  # Multi-threshold jump upward: 4 -> 55
  : > "$UPM_MOCK_LOG"
  printf '4\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.08
  printf '55\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.15

  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "batt_above_5" "4->55 fires batt_above_5"
  assert_contains "$log_data" "batt_above_10" "4->55 fires batt_above_10"
  assert_contains "$log_data" "batt_above_20" "4->55 fires batt_above_20"
  assert_contains "$log_data" "batt_above_50" "4->55 fires batt_above_50"

  # Multi-threshold jump downward: 55 -> 8
  : > "$UPM_MOCK_LOG"
  printf '8\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.15

  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "batt_below_50" "55->8 fires batt_below_50"
  assert_contains "$log_data" "batt_below_20" "55->8 fires batt_below_20"
  assert_contains "$log_data" "batt_below_10" "55->8 fires batt_below_10"
  local b5_cnt
  b5_cnt=$(grep -Fx -c "hook:batt_below_5" "$UPM_MOCK_LOG" 2>/dev/null || true)
  assert_eq "0" "${b5_cnt:-0}" "55->8 skips batt_below_5"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

test_threshold_jitter() {
  reset_state
  printf '51\n' > "$BATT_DIR/capacity"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.3" false
  local mon_pid="$MON_PID"
  wait_for_monitor

  # Jitter 50 <-> 51
  printf '50\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.1
  printf '51\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.1
  printf '50\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.15

  local below_cnt above_cnt
  below_cnt=$(count_pattern "$UPM_MOCK_LOG" "batt_below_50")
  above_cnt=$(count_pattern "$UPM_MOCK_LOG" "batt_above_50")
  assert_eq "2" "$below_cnt" "50<->51 fires batt_below_50 twice"
  assert_eq "1" "$above_cnt" "50<->51 fires batt_above_50 once"

  # Jitter 31 -> 30 -> 31 within debounce keeps CPU at normal
  : > "$UPM_MOCK_LOG"
  printf '31\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.1
  printf '30\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.08
  printf '31\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.45

  local cur_freq
  cur_freq=$(cat "$CPU_DIR/scaling_max_freq")
  assert_eq "2400000" "$cur_freq" "31->30->31 jitter settles on normal freq"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

test_rapid_charger_plug_unplug() {
  reset_state
  printf '25\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf '5\n' > "$BL_DIR/brightness"
  printf 'custom\n' > "$ACTIVE_MODE_FILE"

  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.1" false
  local mon_pid="$MON_PID"
  wait_for_monitor

  assert_eq "custom" "$(cat "$ACTIVE_MODE_FILE")" \
    "Layer 2 custom kept while discharging at 25%"
  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "Layer 2 custom keeps 2.4GHz at 25%"

  # Switch to auto and plug charger: enters ac profile (2.4GHz, bright 5)
  printf 'auto\n' > "$ACTIVE_MODE_FILE"
  printf 'Charging\n' > "$BATT_DIR/status"
  printf 'UDEV\n' >&3
  sleep 0.25
  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "charging in auto applies ac freq"
  assert_contains "$(cat "$RUNTIME_STATE_FILE")" "EFFECTIVE_MODE=ac" \
    "charging in auto records EFFECTIVE_MODE=ac"

  # Unplug charger at 25%: enters powersave profile (1.5GHz, bright 2)
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf 'UDEV\n' >&3
  sleep 0.25
  assert_eq "2" "$(cat "$BL_DIR/brightness")" "unplug at 25% dims to 2"
  assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "unplug at 25% enters powersave"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

test_boot_charging_and_dry_run() {
  # Boot while charging in auto applies ac profile immediately
  reset_state
  printf '25\n' > "$BATT_DIR/capacity"
  printf 'Charging\n' > "$BATT_DIR/status"
  printf 'auto\n' > "$ACTIVE_MODE_FILE"

  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.1" false
  local mon_pid="$MON_PID"
  wait_for_monitor

  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "boot charging applies ac freq"
  assert_contains "$(cat "$RUNTIME_STATE_FILE")" "EFFECTIVE_MODE=ac" \
    "boot charging writes EFFECTIVE_MODE=ac"
  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-

  # Dry run performs zero sysfs/flag/hook mutations
  reset_state
  printf '20\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf '7\n' > "$BL_DIR/brightness"
  printf '2400000\n' > "$CPU_DIR/scaling_max_freq"

  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.1" true
  mon_pid="$MON_PID"
  wait_for_monitor

  printf '10\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.25

  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "dry_run does not mutate scaling_max_freq"
  assert_eq "7" "$(cat "$BL_DIR/brightness")" \
    "dry_run does not mutate brightness"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "batt_below_10" \
    "dry_run does not execute battery hooks"
  assert_file_not_exists "$RUNTIME_STATE_FILE" \
    "dry_run does not write runtime_state"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-

  # Dry run preserves active_mode and writes no runtime_state
  reset_state
  printf '25\n' > "$BATT_DIR/capacity"
  printf 'Charging\n' > "$BATT_DIR/status"
  printf 'custom\n' > "$ACTIVE_MODE_FILE"

  (
    source_upm
    upm_read_hardware_sensors
    upm_check_and_fire_battery_hooks true
  ) >/dev/null 2>&1
  assert_eq "custom" "$(cat "$ACTIVE_MODE_FILE")" \
    "dry_run preserves active_mode"
}

test_bl_power_debounce_and_cleanup() {
  reset_state
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf '0\n' > "$BL_DIR/bl_power"

  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_batt_monitor "0.35" false
  local mon_pid="$MON_PID"
  wait_for_monitor

  local fifo_path
  fifo_path=$(find "$UPM_RUN_DIR" -name 'upm_events_*.fifo' | head -n 1)
  assert_file_exists "$LOCK_FILE" "battery lock exists while running"
  assert_file_exists "$fifo_path" "battery FIFO exists while running"

  # Rapid bl_power 0 -> 4 -> 0 within debounce cancels powersave
  printf '4\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.1
  printf '0\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.5

  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "bl_power 0->4->0 settles on normal freq"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "freq_powersave" \
    "bl_power 0->4->0 cancels powersave hook"

  # SIGTERM triggers upm_batt_cleanup removing lock and FIFO
  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-

  assert_file_not_exists "$LOCK_FILE" "cleanup removes battery lock"
  assert_file_not_exists "$fifo_path" "cleanup removes battery FIFO"
}

test_threshold_crossings_and_jumps
test_threshold_jitter
test_rapid_charger_plug_unplug
test_boot_charging_and_dry_run
test_bl_power_debounce_and_cleanup

test_summary
