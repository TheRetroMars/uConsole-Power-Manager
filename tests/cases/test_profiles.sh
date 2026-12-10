#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

BL_DIR="$UPM_SYS_DIR/class/backlight/backlight"
DRM_FILE="$UPM_SYS_DIR/class/drm/card0-HDMI-A-1/status"

# T-PRF-01: Load factory default conf/profiles.conf
cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
_upm_load_profiles
assert_eq "4" "$UPM_PROFILE_AC_CORES" "T-PRF-01 ac cores"
assert_eq "2400000" "$UPM_PROFILE_AC_FREQ" "T-PRF-01 ac freq"
assert_eq "5" "$UPM_PROFILE_AC_BRIGHT" "T-PRF-01 ac bright"
assert_eq "4" "$UPM_PROFILE_NORMAL_CORES" "T-PRF-01 normal cores"
assert_eq "2400000" "$UPM_PROFILE_NORMAL_FREQ" "T-PRF-01 normal freq"
assert_eq "5" "$UPM_PROFILE_NORMAL_BRIGHT" "T-PRF-01 normal bright"
assert_eq "2" "$UPM_PROFILE_POWERSAVE_CORES" "T-PRF-01 powersave cores"
assert_eq "1500000" "$UPM_PROFILE_POWERSAVE_FREQ" "T-PRF-01 powersave freq"
assert_eq "2" "$UPM_PROFILE_POWERSAVE_BRIGHT" "T-PRF-01 powersave bright"
assert_eq "4" "$UPM_PROFILE_CUSTOM_CORES" "T-PRF-01 custom cores"
assert_eq "2400000" "$UPM_PROFILE_CUSTOM_FREQ" "T-PRF-01 custom freq"
assert_eq "5" "$UPM_PROFILE_CUSTOM_BRIGHT" "T-PRF-01 custom bright"

# T-PRF-02: Injection defense (profiles.conf must never be sourced)
cat > "$UPM_PROFILES_FILE" << EOF
UPM_PROFILE_AC_BRIGHT=\$(touch "$SANDBOX/upm_pwn_test")
UPM_PROFILE_NORMAL_CORES=2; id
EOF
_upm_load_profiles
assert_file_not_exists "$SANDBOX/upm_pwn_test" "T-PRF-02 no command exec"
assert_eq "5" "$UPM_PROFILE_AC_BRIGHT" "T-PRF-02 fallback default bright 5"
assert_eq "4" "$UPM_PROFILE_NORMAL_CORES" "T-PRF-02 fallback default cores 4"

# T-PRF-03: Hotkey brightness values 3/4/6/8 accepted by [1-9] whitelist
cat > "$UPM_PROFILES_FILE" << 'EOF'
UPM_PROFILE_AC_BRIGHT=3
UPM_PROFILE_NORMAL_BRIGHT=4
UPM_PROFILE_POWERSAVE_BRIGHT=6
UPM_PROFILE_CUSTOM_BRIGHT=8
EOF
_upm_load_profiles
assert_eq "3" "$UPM_PROFILE_AC_BRIGHT" "T-PRF-03 accept bright 3"
assert_eq "4" "$UPM_PROFILE_NORMAL_BRIGHT" "T-PRF-03 accept bright 4"
assert_eq "6" "$UPM_PROFILE_POWERSAVE_BRIGHT" "T-PRF-03 accept bright 6"
assert_eq "8" "$UPM_PROFILE_CUSTOM_BRIGHT" "T-PRF-03 accept bright 8"

# T-PRF-04: Manual bright in normal syncs UPM_PROFILE_NORMAL_BRIGHT
cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
rm -f "$UPM_STATE_DIR/active_mode" "$UPM_RUN_DIR/runtime_state"
rm -f "$UPM_RUN_DIR/upm_battery.lock"
printf '5\n' > "$BL_DIR/brightness"
printf '80\n' > "$UPM_SYS_DIR/class/power_supply/axp20x-battery/capacity"
printf 'Discharging\n' \
  > "$UPM_SYS_DIR/class/power_supply/axp20x-battery/status"
upm_cmd_bright "6" >/dev/null
assert_eq "6" "$(cat "$BL_DIR/brightness")" "T-PRF-04 bright writes 6"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=6" \
  "T-PRF-04 syncs UPM_PROFILE_NORMAL_BRIGHT=6"

# T-PRF-05: Layer 3 ultra rejects bright 8 and keeps profiles.conf unchanged
cp "$REPO_ROOT/conf/profiles.conf" "$UPM_PROFILES_FILE"
printf '2\n' > "$BL_DIR/brightness"
printf '%s\n' "$$" > "$UPM_RUN_DIR/upm_battery.lock"
printf 'EFFECTIVE_MODE=ultra\nULTRA_ACTIVE=true\n' \
  > "$UPM_RUN_DIR/runtime_state"
rc=0
upm_cmd_bright "8" >/dev/null || rc=$?
assert_rc 1 "$rc" "T-PRF-05 ultra rejects bright 8"
assert_eq "2" "$(cat "$BL_DIR/brightness")" "T-PRF-05 keeps brightness 2"
assert_contains "$(cat "$UPM_PROFILES_FILE")" "UPM_PROFILE_NORMAL_BRIGHT=5" \
  "T-PRF-05 leaves profiles.conf unchanged"
rm -f "$UPM_RUN_DIR/upm_battery.lock" "$UPM_RUN_DIR/runtime_state"

# T-PRF-06: Legacy upm.conf missing UPM_ULTRA_* and UPM_UI_LANG
cat > "$SANDBOX/etc/upm/upm_legacy.conf" << 'EOF'
UPM_ENABLE_DEBUG="false"
UPM_LONG_PRESS_SEC=10
UPM_BATT_STATE_DEBOUNCE_SEC=5
EOF
out=$(UPM_CONF_FILE="$SANDBOX/etc/upm/upm_legacy.conf" \
  bash "$REPO_ROOT/src/upm-cli.sh" test_logic 0 false 9 false false auto)
assert_eq "ultra" "$out" "T-PRF-06 legacy upm.conf defaults apply cleanly"

# T-PRF-07: upm.conf overriding UPM_BATT_CAP_LOW=25 (no readonly crash)
printf 'UPM_BATT_CAP_LOW=25\n' > "$SANDBOX/etc/upm/upm_cap25.conf"
out=$(UPM_CONF_FILE="$SANDBOX/etc/upm/upm_cap25.conf" \
  bash "$REPO_ROOT/src/upm-cli.sh" test_logic 0 false 28 false false auto)
assert_eq "normal" "$out" "T-PRF-07 UPM_BATT_CAP_LOW=25 (28% -> normal)"

# T-PRF-08: dry_run upm_batt_cleanup does not touch cpuset via systemctl
: > "$UPM_MOCK_LOG"
(
  # shellcheck disable=SC2034
  BATT_IS_DRY_RUN="true"
  # shellcheck disable=SC2034
  BATT_UDEV_PID=""
  # shellcheck disable=SC2034
  BATT_INOTIFY_PID=""
  # shellcheck disable=SC2034
  BATT_RUN_INOTIFY_PID=""
  # shellcheck disable=SC2034
  BATT_FIFO_PATH=""
  upm_batt_cleanup >/dev/null 2>&1
)
assert_not_contains "$(cat "$UPM_MOCK_LOG")" "AllowedCPUs" \
  "T-PRF-08 dry_run cleanup skips cpuset restore"

# T-PRF-09: Normal upm_batt_cleanup restores cpuset 0-3 and kills dual watchers
: > "$UPM_MOCK_LOG"
sleep 30 &
p_bl=$!
sleep 30 &
p_run=$!
(
  # shellcheck disable=SC2034
  BATT_IS_DRY_RUN="false"
  # shellcheck disable=SC2034
  BATT_UDEV_PID=""
  # shellcheck disable=SC2034
  BATT_INOTIFY_PID="$p_bl"
  # shellcheck disable=SC2034
  BATT_RUN_INOTIFY_PID="$p_run"
  # shellcheck disable=SC2034
  BATT_FIFO_PATH=""
  upm_batt_cleanup >/dev/null 2>&1
)
wait "$p_bl" 2>/dev/null || true
wait "$p_run" 2>/dev/null || true
assert_contains "$(cat "$UPM_MOCK_LOG")" \
  "systemctl set-property --runtime user.slice AllowedCPUs=0-3" \
  "T-PRF-09 cleanup restores user.slice AllowedCPUs=0-3"
p_bl_alive=0
kill -0 "$p_bl" 2>/dev/null || p_bl_alive=1
assert_eq "1" "$p_bl_alive" "T-PRF-09 cleanup kills BATT_INOTIFY_PID"
p_run_alive=0
kill -0 "$p_run" 2>/dev/null || p_run_alive=1
assert_eq "1" "$p_run_alive" "T-PRF-09 cleanup kills BATT_RUN_INOTIFY_PID"

# T-PRF-10: upm_read_hardware_sensors with ext_display_sleep & DRM status
printf 'connected\n' > "$DRM_FILE"
printf '1\n' > "$UPM_RUN_DIR/ext_display_sleep"
upm_read_hardware_sensors
assert_eq "false" "$HW_HAS_EXT" "T-PRF-10 connected + sleep=1 -> false"

printf '0\n' > "$UPM_RUN_DIR/ext_display_sleep"
upm_read_hardware_sensors
assert_eq "true" "$HW_HAS_EXT" "T-PRF-10 connected + sleep=0 -> true"

printf 'disconnected\n' > "$DRM_FILE"
printf '0\n' > "$UPM_RUN_DIR/ext_display_sleep"
upm_read_hardware_sensors
assert_eq "false" "$HW_HAS_EXT" "T-PRF-10 disconnected + sleep=0 -> false"

printf 'connected\n' > "$DRM_FILE"
rm -f "$UPM_RUN_DIR/ext_display_sleep"
upm_read_hardware_sensors
assert_eq "true" "$HW_HAS_EXT" "T-PRF-10 missing sleep falls back to DRM"

test_summary
