#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-assert_eq}"
  if [ "$expected" = "$actual" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (expected=%q, actual=%q)\n' \
      "$msg" "$expected" "$actual" >&2
  fi
}

assert_ne() {
  local unexpected="$1"
  local actual="$2"
  local msg="${3:-assert_ne}"
  if [ "$unexpected" != "$actual" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (unexpected=%q, actual=%q)\n' \
      "$msg" "$unexpected" "$actual" >&2
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="${3:-assert_contains}"
  if [[ "$haystack" == *"$needle"* ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (missing %q)\n' "$msg" "$needle" >&2
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="${3:-assert_not_contains}"
  if [[ "$haystack" != *"$needle"* ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (found unexpected %q)\n' "$msg" "$needle" >&2
  fi
}

assert_file_exists() {
  local path="$1"
  local msg="${2:-assert_file_exists}"
  if [ -e "$path" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (missing file %s)\n' "$msg" "$path" >&2
  fi
}

assert_file_not_exists() {
  local path="$1"
  local msg="${2:-assert_file_not_exists}"
  if [ ! -e "$path" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (unexpected file %s)\n' "$msg" "$path" >&2
  fi
}

assert_rc() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-assert_rc}"
  if [ "$expected" -eq "$actual" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$msg"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (expected rc=%s, actual rc=%s)\n' \
      "$msg" "$expected" "$actual" >&2
  fi
}

test_summary() {
  printf 'Summary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
  if [ "$FAIL_COUNT" -gt 0 ]; then
    return 1
  fi
  return 0
}

setup_sandbox() {
  SANDBOX=$(mktemp -d)
  trap 'rm -rf "${SANDBOX:-}"' EXIT

  mkdir -p \
    "$SANDBOX/bin" \
    "$SANDBOX/etc/upm" \
    "$SANDBOX/opt/upm/hooks" \
    "$SANDBOX/var/lib/upm" \
    "$SANDBOX/run/upm" \
    "$SANDBOX/run/user/1000" \
    "$SANDBOX/proc/device-tree" \
    "$SANDBOX/dev/input/by-path" \
    "$SANDBOX/sys/devices/system/cpu/cpufreq/policy0" \
    "$SANDBOX/sys/class/backlight/backlight" \
    "$SANDBOX/sys/class/graphics/fb0" \
    "$SANDBOX/sys/class/power_supply/axp20x-battery" \
    "$SANDBOX/sys/class/drm/card0-HDMI-A-1"

  cp "$REPO_ROOT"/tests/mocks/* "$SANDBOX/bin/"
  chmod +x "$SANDBOX"/bin/*
  PATH="$SANDBOX/bin:$PATH"

  cat > "$SANDBOX/etc/upm/upm.conf" <<'EOF'
UPM_ENABLE_DEBUG=false
UPM_LONG_PRESS_SEC=10
UPM_BATT_STATE_DEBOUNCE_SEC=0.1
EOF

  printf '0.8.3.0\n' > "$SANDBOX/opt/upm/upm.version"

  local hook_names=(
    short_press hold_2s hold_5s hold_10s
    freq_powersave freq_restore
    batt_above_50 batt_below_50
    batt_above_20 batt_below_20
    batt_above_10 batt_below_10
    batt_above_5 batt_below_5
  )
  local name hook_file
  for name in "${hook_names[@]}"; do
    hook_file="$SANDBOX/opt/upm/hooks/upm_hook_${name}.sh"
    cat > "$hook_file" <<EOF
#!/bin/bash
printf 'hook:%s\n' "$name" >> "\${UPM_MOCK_LOG:-/dev/null}"
EOF
    chmod +x "$hook_file"
  done

  printf 'Raspberry Pi Compute Module 5' \
    > "$SANDBOX/proc/device-tree/model"
  : > "$SANDBOX/dev/input/by-path/platform-axp221-pek-event"

  local cpu_dir="$SANDBOX/sys/devices/system/cpu/cpufreq/policy0"
  printf '2400000\n' > "$cpu_dir/scaling_max_freq"
  printf '2400000\n' > "$cpu_dir/cpuinfo_max_freq"

  local bl_dir="$SANDBOX/sys/class/backlight/backlight"
  printf '5\n' > "$bl_dir/brightness"
  printf '9\n' > "$bl_dir/max_brightness"
  printf '0\n' > "$bl_dir/bl_power"

  printf '0\n' > "$SANDBOX/sys/class/graphics/fb0/blank"

  local batt_dir="$SANDBOX/sys/class/power_supply/axp20x-battery"
  printf '80\n' > "$batt_dir/capacity"
  printf 'Discharging\n' > "$batt_dir/status"

  printf 'disconnected\n' \
    > "$SANDBOX/sys/class/drm/card0-HDMI-A-1/status"

  : > "$SANDBOX/mock.log"

  export SANDBOX
  export PATH
  export UPM_MOCK_LOG="$SANDBOX/mock.log"
  export UPM_CONF_FILE="$SANDBOX/etc/upm/upm.conf"
  export UPM_PROFILES_FILE="$SANDBOX/etc/upm/profiles.conf"
  export UPM_VERSION_FILE="$SANDBOX/opt/upm/upm.version"
  export UPM_RUN_DIR="$SANDBOX/run/upm"
  export UPM_SYS_DIR="$SANDBOX/sys"
  export UPM_HOOKS_DIR="$SANDBOX/opt/upm/hooks"
  export UPM_STATE_DIR="$SANDBOX/var/lib/upm"
  export UPM_RUN_USER_DIR="$SANDBOX/run/user"
  export UPM_DEVICE_MODEL_FILE="$SANDBOX/proc/device-tree/model"
  export UPM_INPUT_DIR="$SANDBOX/dev/input/by-path"
  export UPM_BACKLIGHT_FLASH_INTERVAL_SEC="0.05"
  export UPM_HOLD_2S_SEC="0.15"
  export UPM_HOLD_5S_DELTA_SEC="0.15"
  export UPM_HOLD_10S_DELTA_SEC="0.15"
}

source_upm() {
  # shellcheck source=../../src/upm-cli.sh
  source "$REPO_ROOT/src/upm-cli.sh"
}
