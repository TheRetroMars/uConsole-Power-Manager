#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

BATT_DIR="$UPM_SYS_DIR/class/power_supply/axp20x-battery"
BL_DIR="$UPM_SYS_DIR/class/backlight/backlight"
CPU_DIR="$UPM_SYS_DIR/devices/system/cpu/cpufreq/policy0"
DRM_FILE="$UPM_SYS_DIR/class/drm/card0-HDMI-A-1/status"
LOCK_FILE="$UPM_RUN_DIR/upm_battery.lock"
ACTIVE_MODE_FILE="$UPM_STATE_DIR/active_mode"
RUNTIME_STATE_FILE="$UPM_RUN_DIR/runtime_state"

reset_edge_state() {
  : > "$UPM_MOCK_LOG"
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  printf '5\n' > "$BL_DIR/brightness"
  printf '9\n' > "$BL_DIR/max_brightness"
  printf '0\n' > "$BL_DIR/bl_power"
  printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
  printf '2400000\n' > "$CPU_DIR/cpuinfo_max_freq"
  printf 'disconnected\n' > "$DRM_FILE"
  rm -f "$LOCK_FILE" "$ACTIVE_MODE_FILE" "$RUNTIME_STATE_FILE"
  rm -f "$UPM_RUN_DIR/ext_display_sleep" "$UPM_RUN_DIR/mode_reload"
  rm -f "$UPM_RUN_DIR"/upm_events_*.fifo
  rm -f "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
}

wait_for_mon() {
  local tries=0
  while [[ ! -f "$LOCK_FILE" && "$tries" -lt 40 ]]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  sleep 0.15
}

start_mon() {
  local debounce="$1"
  UPM_BATT_STATE_DEBOUNCE_SEC="$debounce" bash -c '
    source "$1"
    upm_monitor_battery false
  ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 &
  MON_PID=$!
}

# T-EDG-01: Rapid screen-off -> screen-on cancels debounce timer
test_edg_01_rapid_screen_toggle() {
  reset_edge_state
  printf '50\n' > "$BATT_DIR/capacity"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_mon "0.35"
  local mon_pid="$MON_PID"
  wait_for_mon
  : > "$UPM_MOCK_LOG"

  printf '4\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.1
  printf '0\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.45

  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "T-EDG-01 rapid toggle stays normal 2.4GHz"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_powersave" \
    "T-EDG-01 rapid toggle never fires freq_powersave"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

# T-EDG-02: Charging screen-off -> powersave, screen-on -> ac
test_edg_02_charging_screen_cycle() {
  reset_edge_state
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Charging\n' > "$BATT_DIR/status"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_mon "0.1"
  local mon_pid="$MON_PID"
  wait_for_mon

  printf '4\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.25
  assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "T-EDG-02 charging screen-off enters powersave"

  printf '0\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.15
  assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "T-EDG-02 charging screen-on restores ac 2.4GHz"
  assert_eq "5" "$(cat "$BL_DIR/brightness")" \
    "T-EDG-02 charging screen-on restores ac bright 5"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

# T-EDG-03: Ultra locked across screen-off -> screen-on
test_edg_03_ultra_screen_cycle() {
  reset_edge_state
  printf '8\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_mon "0.1"
  local mon_pid="$MON_PID"
  wait_for_mon

  printf '4\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.15
  printf '0\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.15

  assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
    "T-EDG-03 ultra stays 1.5GHz after screen-on"
  assert_eq "2" "$(cat "$BL_DIR/brightness")" \
    "T-EDG-03 ultra stays bright 2 after screen-on"
  assert_contains "$(cat "$RUNTIME_STATE_FILE")" "EFFECTIVE_MODE=ultra" \
    "T-EDG-03 ultra remains locked"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

# T-EDG-04..12: Layer 2, HDMI/USM ext_display_sleep, Suspend/Resume
test_edg_04_to_12_matrix() {
  reset_edge_state

  # T-EDG-04: Layer 2 custom locked across screen-off/on (dischg & chg)
  local got
  got=$(upm_decide_target_state 4 false 80 false false custom)
  assert_eq "custom" "$got" "T-EDG-04 dischg screen-off keeps custom"
  got=$(upm_decide_target_state 4 false 80 true false custom)
  assert_eq "custom" "$got" "T-EDG-04 chg screen-off keeps custom"

  # T-EDG-05: Built-in screen off + HDMI connected -> HW_HAS_EXT=true -> normal
  printf 'connected\n' > "$DRM_FILE"
  rm -f "$UPM_RUN_DIR/ext_display_sleep"
  upm_read_hardware_sensors
  assert_eq "true" "$HW_HAS_EXT" "T-EDG-05 HDMI connected -> HW_HAS_EXT=true"
  got=$(upm_decide_target_state 4 "$HW_HAS_EXT" 60 false false auto)
  assert_eq "normal" "$got" "T-EDG-05 screen-off + HDMI -> normal"

  # T-EDG-06: USM ext_display_sleep=1 overrides connected -> powersave
  printf '1\n' > "$UPM_RUN_DIR/ext_display_sleep"
  upm_read_hardware_sensors
  assert_eq "false" "$HW_HAS_EXT" "T-EDG-06 ext_display_sleep=1 -> false"
  got=$(upm_decide_target_state 4 "$HW_HAS_EXT" 60 false false auto)
  assert_eq "powersave" "$got" "T-EDG-06 dual sleep -> powersave"

  # T-EDG-07: USM ext_display_sleep=0 wakes external -> normal / ac
  printf '0\n' > "$UPM_RUN_DIR/ext_display_sleep"
  upm_read_hardware_sensors
  assert_eq "true" "$HW_HAS_EXT" "T-EDG-07 ext_display_sleep=0 -> true"
  got=$(upm_decide_target_state 4 "$HW_HAS_EXT" 60 false false auto)
  assert_eq "normal" "$got" "T-EDG-07 ext wake dischg -> normal"
  got=$(upm_decide_target_state 4 "$HW_HAS_EXT" 60 true false auto)
  assert_eq "ac" "$got" "T-EDG-07 ext wake chg -> ac"

  # T-EDG-08: Unplug HDMI while built-in screen off -> powersave
  printf 'disconnected\n' > "$DRM_FILE"
  rm -f "$UPM_RUN_DIR/ext_display_sleep"
  upm_read_hardware_sensors
  assert_eq "false" "$HW_HAS_EXT" "T-EDG-08 HDMI unplugged -> false"
  got=$(upm_decide_target_state 4 "$HW_HAS_EXT" 60 false false auto)
  assert_eq "powersave" "$got" "T-EDG-08 screen-off + unplug -> powersave"

  # T-EDG-09: HDMI plug during ultra cannot break ultra lock
  got=$(upm_decide_target_state 0 true 7 false true auto)
  assert_eq "ultra" "$got" "T-EDG-09 HDMI plug keeps ultra"

  # T-EDG-10: Suspend drop <10% enters ultra and preserves active_mode=custom
  printf 'custom\n' > "$ACTIVE_MODE_FILE"
  got=$(upm_decide_target_state 0 false 8 false false custom)
  assert_eq "ultra" "$got" "T-EDG-10 resume 8% dischg -> ultra"
  assert_eq "custom" "$(cat "$ACTIVE_MODE_FILE")" \
    "T-EDG-10 active_mode=custom preserved"

  # T-EDG-11: Suspend charge >=6% exits ultra and restores custom
  got=$(upm_decide_target_state 0 false 12 true true custom)
  assert_eq "custom" "$got" "T-EDG-11 resume 12% chg -> restore custom"

  # T-EDG-12: Suspend charge <4% stays in ultra
  got=$(upm_decide_target_state 0 false 3 true true custom)
  assert_eq "ultra" "$got" "T-EDG-12 resume 3% chg -> stays ultra"
}

# T-EDG-13: Debounce countdown preempted immediately by ultra (0s)
test_edg_13_debounce_preempted_by_ultra() {
  reset_edge_state
  printf '50\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"
  export UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in"
  export UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in"

  start_mon "0.5"
  local mon_pid="$MON_PID"
  wait_for_mon

  # Start 0.5s debounce for screen-off powersave
  printf '4\n' > "$BL_DIR/bl_power"
  printf 'MODIFY\n' >&4
  sleep 0.1

  # Drop battery to 9% mid-debounce -> immediate ultra
  printf '9\n' > "$BATT_DIR/capacity"
  printf 'UDEV\n' >&3
  sleep 0.15
  assert_contains "$(cat "$RUNTIME_STATE_FILE")" "EFFECTIVE_MODE=ultra" \
    "T-EDG-13 ultra preempts debounce immediately"
  local has_1core="false"
  if grep -qE 'AllowedCPUs=0([[:space:]]|$)' "$UPM_MOCK_LOG"; then
    has_1core="true"
  fi
  assert_eq "true" "$has_1core" \
    "T-EDG-13 ultra applies 1-core cpuset immediately"

  # Wait past original 0.5s debounce window: must remain ultra
  sleep 0.55
  assert_contains "$(cat "$RUNTIME_STATE_FILE")" "EFFECTIVE_MODE=ultra" \
    "T-EDG-13 stale debounce does not overwrite ultra"

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true
  exec 3>&- 4>&-
}

# T-EDG-14: Missing or empty profiles.conf falls back to factory defaults
test_edg_14_missing_or_empty_profiles() {
  reset_edge_state
  rm -f "$UPM_PROFILES_FILE"
  _upm_load_profiles
  assert_eq "5" "$UPM_PROFILE_AC_BRIGHT" "T-EDG-14 missing file AC bright=5"
  assert_eq "2" "$UPM_PROFILE_POWERSAVE_CORES" \
    "T-EDG-14 missing file powersave cores=2"

  : > "$UPM_PROFILES_FILE"
  _upm_load_profiles
  assert_eq "5" "$UPM_PROFILE_NORMAL_BRIGHT" \
    "T-EDG-14 empty file normal bright=5"
  assert_eq "1500000" "$UPM_PROFILE_POWERSAVE_FREQ" \
    "T-EDG-14 empty file powersave freq=1500000"
}

test_edg_01_rapid_screen_toggle
test_edg_02_charging_screen_cycle
test_edg_03_ultra_screen_cycle
test_edg_04_to_12_matrix
test_edg_13_debounce_preempted_by_ultra
test_edg_14_missing_or_empty_profiles

test_summary
