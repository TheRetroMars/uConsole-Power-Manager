#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

check_logic() {
  local id="$1" exp="$2"
  shift 2
  local got
  got=$(bash "$REPO_ROOT/src/upm-cli.sh" test_logic "$@")
  assert_eq "$exp" "$got" "$id: test_logic $*"
}

# T-LOG-01..18: 3-layer priority & 4%/6%/10%/30% hysteresis matrix
check_logic T-LOG-01 ultra     0 false 9   false false custom
check_logic T-LOG-02 ultra     0 false 9   false false powersave
check_logic T-LOG-03 powersave 0 false 10  false true  auto
check_logic T-LOG-04 ultra     0 false 3   true  false custom
check_logic T-LOG-05 ultra     0 false 4   true  true  auto
check_logic T-LOG-06 ultra     0 false 5   true  true  custom
check_logic T-LOG-07 ac        0 false 4   true  false auto
check_logic T-LOG-08 custom    0 false 6   true  true  custom
check_logic T-LOG-09 ac        0 false 6   true  true  auto
check_logic T-LOG-10 ac        0 false 8   true  true  auto
check_logic T-LOG-11 custom    0 false 25  false false custom
check_logic T-LOG-12 powersave 0 false 25  false false auto
check_logic T-LOG-13 normal    0 false 50  false false auto
check_logic T-LOG-14 custom    4 false 80  false false custom
check_logic T-LOG-15 custom    4 false 80  true  false custom
check_logic T-LOG-16 powersave 4 false 80  true  false auto
check_logic T-LOG-17 normal    4 true  50  false false auto
check_logic T-LOG-18 normal    0 false abc false false auto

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
