#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

check_decide() {
  local expected="$1"
  local bl="$2"
  local ext="$3"
  local cap="$4"
  local chg="$5"
  local label="$6"
  local actual
  actual=$(upm_decide_target_state "$bl" "$ext" "$cap" "$chg")
  assert_eq "$expected" "$actual" "$label"
}

rm -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH"

# Low-battery boundary & invalid/empty capacity values
check_decide "powersave" 0 false 30 false "cap=30 discharging -> powersave"
check_decide "normal" 0 false 31 false "cap=31 discharging -> normal"
check_decide "powersave" 0 false 0 false "cap=0 discharging -> powersave"
check_decide "normal" 0 false 100 false "cap=100 discharging -> normal"
check_decide "normal" 0 false "" false "cap='' defaults full -> normal"
check_decide "normal" 0 false "abc" false "cap='abc' defaults full -> normal"

# bl_power (0, 1, 4) x has_ext (false, true)
check_decide "normal" 0 false 80 false "bl=0 ext=false -> normal"
check_decide "normal" 0 true 80 false "bl=0 ext=true -> normal"
check_decide "normal" 1 false 80 false "bl=1 ext=false -> normal"
check_decide "normal" 1 true 80 false "bl=1 ext=true -> normal"
check_decide "powersave" 4 false 80 false "bl=4 ext=false -> powersave"
check_decide "normal" 4 true 80 false "bl=4 ext=true cap=80 -> normal"
check_decide "powersave" 4 true 30 false "bl=4 ext=true cap=30 -> powersave"
check_decide "normal" 4 true 31 false "bl=4 ext=true cap=31 -> normal"

# is_charging overrides screen off and low battery
check_decide "normal" 4 false 5 true "charging overrides bl=4 batt=5"
check_decide "normal" 4 false 0 true "charging overrides bl=4 batt=0"
check_decide "normal" 0 false 10 true "charging overrides batt=10"
check_decide "normal" 4 true 5 true "charging overrides bl=4 ext=true batt=5"

# low_battery_breakthrough flag behavior
touch "$FILE_PATH_LOW_BATT_BREAKTHROUGH"
check_decide "normal" 0 false 30 false "breakthrough + cap=30 -> normal"
check_decide "normal" 0 false 0 false "breakthrough + cap=0 -> normal"
check_decide "powersave" 4 false 80 false "breakthrough + bl=4 -> powersave"
check_decide "powersave" 4 false 30 false \
  "breakthrough + bl=4 cap=30 -> powersave"
check_decide "normal" 4 true 30 false \
  "breakthrough + bl=4 ext=true cap=30 -> normal"
check_decide "normal" 4 true 10 false \
  "breakthrough + bl=4 ext=true cap=10 -> normal"
rm -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH"

# upm_read_hardware_sensors charging status & sensor parsing
BATT_DIR="$SANDBOX/sys/class/power_supply/axp20x-battery"
DRM_FILE="$SANDBOX/sys/class/drm/card0-HDMI-A-1/status"
BL_FILE="$SANDBOX/sys/class/backlight/backlight/bl_power"

printf '50\n' > "$BATT_DIR/capacity"
printf 'Charging\n' > "$BATT_DIR/status"
printf '0\n' > "$BL_FILE"
printf 'disconnected\n' > "$DRM_FILE"
upm_read_hardware_sensors
assert_eq "true" "$HW_IS_CHARGING" "Charging -> HW_IS_CHARGING=true"
assert_eq "50" "$HW_BATT_CAP" "capacity=50 parsed"
assert_eq "false" "$HW_HAS_EXT" "HDMI disconnected -> HW_HAS_EXT=false"

printf 'Full\n' > "$BATT_DIR/status"
upm_read_hardware_sensors
assert_eq "true" "$HW_IS_CHARGING" "Full -> HW_IS_CHARGING=true"

printf 'Discharging\n' > "$BATT_DIR/status"
upm_read_hardware_sensors
assert_eq "false" "$HW_IS_CHARGING" "Discharging -> HW_IS_CHARGING=false"

printf 'Not charging\n' > "$BATT_DIR/status"
upm_read_hardware_sensors
assert_eq "false" "$HW_IS_CHARGING" "Not charging -> HW_IS_CHARGING=false"

# Empty / non-numeric sysfs files fall back safely
: > "$BATT_DIR/capacity"
: > "$BL_FILE"
printf 'connected\n' > "$DRM_FILE"
upm_read_hardware_sensors
assert_eq "100" "$HW_BATT_CAP" "empty capacity falls back to 100"
assert_eq "0" "$HW_BL_POWER" "empty bl_power falls back to 0"
assert_eq "true" "$HW_HAS_EXT" "HDMI connected -> HW_HAS_EXT=true"

printf 'bad\n' > "$BATT_DIR/capacity"
upm_read_hardware_sensors
assert_eq "100" "$HW_BATT_CAP" "non-numeric capacity falls back to 100"

test_summary
