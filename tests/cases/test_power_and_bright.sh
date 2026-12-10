#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

CPU_DIR="$SANDBOX/sys/devices/system/cpu/cpufreq/policy0"
BL_DIR="$SANDBOX/sys/class/backlight/backlight"
BATT_DIR="$SANDBOX/sys/class/power_supply/axp20x-battery"

reset_state() {
  rm -f \
    "$UPM_STATE_DIR/active_mode" \
    "$UPM_RUN_DIR/runtime_state" \
    "$UPM_RUN_DIR/mode_reload" \
    "$UPM_RUN_DIR/ext_display_sleep" \
    "$UPM_RUN_DIR/upm_battery.lock"
  cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
  : > "$UPM_MOCK_LOG"
  printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
  printf '2400000\n' > "$CPU_DIR/cpuinfo_max_freq"
  printf '5\n' > "$BL_DIR/brightness"
  printf '9\n' > "$BL_DIR/max_brightness"
  printf '0\n' > "$BL_DIR/bl_power"
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
}

# --- upm_cmd_power: backward-compat redirect to active_mode ---
reset_state
upm_cmd_power "powersave" >/dev/null
wait
assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "powersave sets scaling_max_freq=1500000"
assert_eq "powersave" "$(cat "$UPM_STATE_DIR/active_mode")" \
  "powersave writes active_mode=powersave"
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_powersave" \
  "powersave runs freq_powersave hook"

reset_state
printf '1500000\n' > "$CPU_DIR/scaling_max_freq"
upm_cmd_power "balance" >/dev/null
wait
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "balance sets scaling_max_freq=2400000"
assert_eq "ondemand" "$(cat "$CPU_DIR/scaling_governor")" \
  "balance sets scaling_governor=ondemand"
assert_eq "auto" "$(cat "$UPM_STATE_DIR/active_mode")" \
  "balance redirects to active_mode=auto"
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_restore" \
  "balance runs freq_restore hook"

reset_state
printf '1500000\n' > "$CPU_DIR/scaling_max_freq"
upm_cmd_power "normal" >/dev/null
wait
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "normal sets scaling_max_freq=2400000"
assert_eq "auto" "$(cat "$UPM_STATE_DIR/active_mode")" \
  "normal redirects to active_mode=auto"

# --- upm_cmd_power: invalid arguments ---
for bad_arg in "" "max" "bad"; do
  reset_state
  rc=0
  upm_cmd_power "$bad_arg" >/dev/null || rc=$?
  assert_rc 1 "$rc" "upm_cmd_power '$bad_arg' returns 1"
  assert_file_not_exists "$UPM_STATE_DIR/active_mode" \
    "invalid power '$bad_arg' writes no active_mode"
done

# --- upm_cmd_bright: numeric, up/down, clamping, profiles.conf sync ---
reset_state
upm_cmd_bright "7" >/dev/null
assert_eq "7" "$(cat "$BL_DIR/brightness")" "bright 7 sets sysfs=7"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=7" \
  "bright 7 syncs UPM_PROFILE_NORMAL_BRIGHT=7"

upm_cmd_bright "up" >/dev/null
assert_eq "8" "$(cat "$BL_DIR/brightness")" "bright up increments 7->8"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=8" \
  "bright up syncs UPM_PROFILE_NORMAL_BRIGHT=8"

upm_cmd_bright "down" >/dev/null
assert_eq "7" "$(cat "$BL_DIR/brightness")" "bright down decrements 8->7"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=7" \
  "bright down syncs UPM_PROFILE_NORMAL_BRIGHT=7"

# Clamp at min 2
reset_state
printf '2\n' > "$BL_DIR/brightness"
upm_cmd_bright "down" >/dev/null
assert_eq "2" "$(cat "$BL_DIR/brightness")" "bright down clamps at 2"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=2" \
  "clamped min bright syncs 2 to profiles.conf"

# Clamp at max_brightness=5
reset_state
printf '5\n' > "$BL_DIR/max_brightness"
printf '4\n' > "$BL_DIR/brightness"
upm_cmd_bright "9" >/dev/null
assert_eq "5" "$(cat "$BL_DIR/brightness")" "bright 9 clamps at max=5"
upm_cmd_bright "up" >/dev/null
assert_eq "5" "$(cat "$BL_DIR/brightness")" "bright up clamps at max=5"

# Invalid brightness values
for bad_b in "0" "1" "-1" "10" "abc" ""; do
  reset_state
  rc=0
  upm_cmd_bright "$bad_b" >/dev/null || rc=$?
  assert_rc 1 "$rc" "upm_cmd_bright '$bad_b' returns 1"
  assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=5" \
    "invalid bright '$bad_b' leaves profiles.conf unchanged"
done

# Ultra lock rejects manual brightness changes
reset_state
printf '2\n' > "$BL_DIR/brightness"
printf '%s\n' "$$" > "$UPM_RUN_DIR/upm_battery.lock"
printf 'EFFECTIVE_MODE=ultra\nULTRA_ACTIVE=true\n' \
  > "$UPM_RUN_DIR/runtime_state"
rc=0
upm_cmd_bright "8" >/dev/null || rc=$?
assert_rc 1 "$rc" "ultra mode rejects upm_cmd_bright"
assert_eq "2" "$(cat "$BL_DIR/brightness")" "ultra keeps brightness at 2"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=5" \
  "ultra bright reject leaves profiles.conf unchanged"

test_summary
