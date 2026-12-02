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
    "$FILE_PATH_POWER_MANUAL_OVERRIDE" \
    "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE" \
    "$FILE_PATH_LOW_BATT_BREAKTHROUGH"
  : > "$UPM_MOCK_LOG"
  printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
  printf '2400000\n' > "$CPU_DIR/cpuinfo_max_freq"
  printf '5\n' > "$BL_DIR/brightness"
  printf '9\n' > "$BL_DIR/max_brightness"
  printf '80\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
}

# --- upm_cmd_power: manual vs auto & sysfs/hooks ---
reset_state
upm_cmd_power "powersave" "manual" >/dev/null
wait
assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "powersave sets scaling_max_freq=1500000"
assert_file_exists "$FILE_PATH_POWER_MANUAL_OVERRIDE" \
  "manual powersave writes override flag"
assert_eq "powersave" "$(cat "$FILE_PATH_POWER_MANUAL_OVERRIDE")" \
  "override flag contains powersave"
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_powersave" \
  "powersave runs freq_powersave hook"

reset_state
upm_cmd_power "powersave" "auto" >/dev/null
wait
assert_eq "1500000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "auto powersave sets scaling_max_freq"
assert_file_not_exists "$FILE_PATH_POWER_MANUAL_OVERRIDE" \
  "auto powersave does not write override flag"

reset_state
printf '1500000\n' > "$CPU_DIR/scaling_max_freq"
upm_cmd_power "balance" "manual" >/dev/null
wait
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "balance sets scaling_max_freq=2400000"
assert_eq "ondemand" "$(cat "$CPU_DIR/scaling_governor")" \
  "balance sets scaling_governor=ondemand"
assert_eq "balance" "$(cat "$FILE_PATH_POWER_MANUAL_OVERRIDE")" \
  "manual balance writes override flag"
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_restore" \
  "balance runs freq_restore hook"

reset_state
upm_cmd_power "balance" "auto" >/dev/null
wait
assert_file_not_exists "$FILE_PATH_POWER_MANUAL_OVERRIDE" \
  "auto balance does not write override flag"

# --- upm_cmd_power: invalid arguments ---
for bad_arg in "" "max" "bad"; do
  reset_state
  printf '30\n' > "$BATT_DIR/capacity"
  rc=0
  upm_cmd_power "$bad_arg" "manual" >/dev/null || rc=$?
  assert_rc 1 "$rc" "upm_cmd_power '$bad_arg' returns 1"
  assert_file_not_exists "$FILE_PATH_POWER_MANUAL_OVERRIDE" \
    "invalid power '$bad_arg' writes no override"
  assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
    "invalid power '$bad_arg' creates no breakthrough"
done

# --- upm_cmd_power: low_battery_breakthrough boundaries ---
reset_state
printf '30\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_power "balance" "manual" >/dev/null
wait
assert_file_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "30% discharging balance manual creates breakthrough"

reset_state
printf '31\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_power "balance" "manual" >/dev/null
wait
assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "31% discharging balance manual creates no breakthrough"

reset_state
printf '30\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_power "powersave" "manual" >/dev/null
wait
assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "30% discharging powersave manual creates no breakthrough"

reset_state
printf '30\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_power "balance" "auto" >/dev/null
wait
assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "30% discharging balance auto creates no breakthrough"

for chg_status in "Charging" "Full"; do
  reset_state
  printf '30\n' > "$BATT_DIR/capacity"
  printf '%s\n' "$chg_status" > "$BATT_DIR/status"
  upm_cmd_power "balance" "manual" >/dev/null
  wait
  assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
    "30% $chg_status balance manual creates no breakthrough"
done

# --- upm_cmd_bright: numeric, up/down, clamping, invalid ---
reset_state
upm_cmd_bright "7" "manual" >/dev/null
assert_eq "7" "$(cat "$BL_DIR/brightness")" "bright 7 sets sysfs=7"
assert_eq "7" "$(cat "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE")" \
  "manual bright 7 writes override flag"

upm_cmd_bright "up" "manual" >/dev/null
assert_eq "8" "$(cat "$BL_DIR/brightness")" "bright up increments 7->8"

upm_cmd_bright "down" "auto" >/dev/null
assert_eq "7" "$(cat "$BL_DIR/brightness")" "bright down decrements 8->7"
assert_eq "8" "$(cat "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE")" \
  "auto bright does not overwrite manual override flag"

# Clamp at min 1
reset_state
printf '1\n' > "$BL_DIR/brightness"
upm_cmd_bright "down" "manual" >/dev/null
assert_eq "1" "$(cat "$BL_DIR/brightness")" "bright down clamps at 1"
assert_eq "1" "$(cat "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE")" \
  "clamped min bright writes 1 to override"

# Clamp at max_brightness=5
reset_state
printf '5\n' > "$BL_DIR/max_brightness"
printf '4\n' > "$BL_DIR/brightness"
upm_cmd_bright "9" "manual" >/dev/null
assert_eq "5" "$(cat "$BL_DIR/brightness")" "bright 9 clamps at max=5"
upm_cmd_bright "up" "manual" >/dev/null
assert_eq "5" "$(cat "$BL_DIR/brightness")" "bright up clamps at max=5"

# Invalid brightness values
for bad_b in "0" "-1" "10" "abc" ""; do
  reset_state
  printf '30\n' > "$BATT_DIR/capacity"
  rc=0
  upm_cmd_bright "$bad_b" "manual" >/dev/null || rc=$?
  assert_rc 1 "$rc" "upm_cmd_bright '$bad_b' returns 1"
  assert_file_not_exists "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE" \
    "invalid bright '$bad_b' writes no override"
  assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
    "invalid bright '$bad_b' creates no breakthrough"
done

# --- upm_cmd_bright: low_battery_breakthrough boundaries ---
reset_state
printf '30\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_bright "3" "manual" >/dev/null
assert_file_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "30% discharging bright 3 manual creates breakthrough"

for low_b in "1" "2"; do
  reset_state
  printf '30\n' > "$BATT_DIR/capacity"
  printf 'Discharging\n' > "$BATT_DIR/status"
  upm_cmd_bright "$low_b" "manual" >/dev/null
  assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
    "30% discharging bright $low_b manual creates no breakthrough"
done

reset_state
printf '31\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_bright "5" "manual" >/dev/null
assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "31% discharging bright 5 manual creates no breakthrough"

reset_state
printf '30\n' > "$BATT_DIR/capacity"
printf 'Discharging\n' > "$BATT_DIR/status"
upm_cmd_bright "5" "auto" >/dev/null
assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
  "30% discharging bright 5 auto creates no breakthrough"

for chg_status in "Charging" "Full"; do
  reset_state
  printf '30\n' > "$BATT_DIR/capacity"
  printf '%s\n' "$chg_status" > "$BATT_DIR/status"
  upm_cmd_bright "5" "manual" >/dev/null
  assert_file_not_exists "$FILE_PATH_LOW_BATT_BREAKTHROUGH" \
    "30% $chg_status bright 5 manual creates no breakthrough"
done

test_summary
