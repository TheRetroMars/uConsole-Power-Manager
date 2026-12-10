# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
if [ -n "${_UPM_LIB_HARDWARE_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_HARDWARE_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"
# shellcheck source=profiles.sh
source "${UPM_LIB_DIR}/profiles.sh"

# ==============================================================================
# _get_backlight_path
#
# Retrieves and caches the path to the backlight device.
#
# Globals:
#   SYS_PATH_BACKLIGHT
# Arguments:
#   None
# Outputs:
#   None (updates global SYS_PATH_BACKLIGHT)
# Returns:
#   0 on success.
# ==============================================================================
_get_backlight_path() {
  if [ -z "$SYS_PATH_BACKLIGHT" ] || [ ! -d "$SYS_PATH_BACKLIGHT" ]; then
    SYS_PATH_BACKLIGHT=$(find "${DIR_PATH_SYS}/class/backlight" -maxdepth 1 \
      -mindepth 1 2>/dev/null | head -n 1 || true)
  fi
}

# ==============================================================================
# _get_fb_path
#
# Retrieves and caches the path to the framebuffer device.
#
# Globals:
#   SYS_PATH_FB0
# Arguments:
#   None
# Outputs:
#   None (updates global SYS_PATH_FB0)
# Returns:
#   0 on success.
# ==============================================================================
_get_fb_path() {
  if [ -z "$SYS_PATH_FB0" ] || [ ! -d "$SYS_PATH_FB0" ]; then
    SYS_PATH_FB0=$(find "${DIR_PATH_SYS}/class/graphics" -name "fb0" \
      2>/dev/null | head -n 1 || true)
  fi
}

# ==============================================================================
# _get_batt_path
#
# Retrieves and caches the path to the battery power supply device.
#
# Globals:
#   SYS_PATH_BATT
# Arguments:
#   None
# Outputs:
#   None (updates global SYS_PATH_BATT)
# Returns:
#   0 on success.
# ==============================================================================
_get_batt_path() {
  if [ -z "$SYS_PATH_BATT" ] || [ ! -d "$SYS_PATH_BATT" ]; then
    SYS_PATH_BATT="${DIR_PATH_SYS}/class/power_supply/axp20x-battery"
    if [ ! -d "$SYS_PATH_BATT" ]; then
      SYS_PATH_BATT=$(find "${DIR_PATH_SYS}/class/power_supply" -name "BAT*" \
        2>/dev/null | head -n 1 || true)
    fi
  fi
}

# ==============================================================================
# upm_device_sleep_or_resume
#
# Toggles the deep sleep state of the framebuffer and backlight.
#
# Globals:
#   None
# Arguments:
#   None
# Outputs:
#   Writes status info or warnings to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_device_sleep_or_resume() {
  local FB_PATH
  local BL_PATH
  _get_fb_path
  FB_PATH="$SYS_PATH_FB0"
  _get_backlight_path
  BL_PATH="$SYS_PATH_BACKLIGHT"

  if [ -n "$BL_PATH" ] && [ -n "$FB_PATH" ]; then
    local STATE
    STATE=$(cat "$BL_PATH/bl_power" 2>/dev/null || true)
    if [ "$STATE" = "4" ]; then
      echo "0" > "$FB_PATH/blank" 2>/dev/null || true
      echo "0" > "$BL_PATH/bl_power" 2>/dev/null || true
      log_msg "INFO" "Screen turned on."
    else
      echo "1" > "$FB_PATH/blank" 2>/dev/null || true
      echo "4" > "$BL_PATH/bl_power" 2>/dev/null || true
      log_msg "INFO" "Screen turned off."
    fi
  else
    log_msg "WARN" "Cannot find backlight or framebuffer paths."
  fi
}

# ==============================================================================
# upm_backlight_flash
#
# Flashes the screen backlight 3 times for a visual warning.
#
# Globals:
#   BACKLIGHT_FLASH_INTERVAL_SEC
# Arguments:
#   None
# Outputs:
#   Writes debug, info, and warning messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_backlight_flash() {
  local FB_PATH
  local BL_PATH
  _get_fb_path
  FB_PATH="$SYS_PATH_FB0"
  _get_backlight_path
  BL_PATH="$SYS_PATH_BACKLIGHT"

  if [ -z "$BL_PATH" ] || [ -z "$FB_PATH" ]; then
    log_msg "WARN" "Cannot find backlight or framebuffer paths for flash."
    return
  fi

  local orig_bl
  local orig_fb
  orig_bl=$(cat "$BL_PATH/bl_power" 2>/dev/null || true)
  [ -n "$orig_bl" ] || orig_bl="0"
  orig_fb=$(cat "$FB_PATH/blank" 2>/dev/null || true)
  [ -n "$orig_fb" ] || orig_fb="0"
  log_msg "DEBUG" "Read original state: fb0=$orig_fb, bl_power=$orig_bl"

  trap '
    set +e
    log_msg "DEBUG" "Trap triggered, restoring: fb0=$orig_fb, bl_power=$orig_bl"
    echo "$orig_fb" > "$FB_PATH/blank" 2>/dev/null || true
    echo "$orig_bl" > "$BL_PATH/bl_power" 2>/dev/null || true
    exit 0
  ' SIGTERM SIGINT

  log_msg "INFO" "Flashing backlight via blank & bl_power..."
  for _ in {1..3}; do
    log_msg "DEBUG" "Writing 1 to blank, 4 to bl_power"
    echo 1 > "$FB_PATH/blank" 2>/dev/null || true
    echo 4 > "$BL_PATH/bl_power" 2>/dev/null || true
    sleep "$BACKLIGHT_FLASH_INTERVAL_SEC"

    log_msg "DEBUG" "Writing 0 to blank, 0 to bl_power"
    echo 0 > "$FB_PATH/blank" 2>/dev/null || true
    echo 0 > "$BL_PATH/bl_power" 2>/dev/null || true
    sleep "$BACKLIGHT_FLASH_INTERVAL_SEC"
  done

  log_msg "DEBUG" "Restoring: fb0=$orig_fb, bl_power=$orig_bl"
  echo "$orig_fb" > "$FB_PATH/blank" 2>/dev/null || true
  echo "$orig_bl" > "$BL_PATH/bl_power" 2>/dev/null || true
}

# ==============================================================================
# upm_read_hardware_sensors
#
# Reads hardware states and updates global HW_* variables.
#
# Globals:
#   HW_BL_POWER
#   HW_HAS_EXT
#   HW_BATT_CAP
#   HW_IS_CHARGING
#   SYS_PATH_BACKLIGHT
#   SYS_PATH_BATT
# Arguments:
#   None
# Outputs:
#   None
# Returns:
#   0 on success.
# ==============================================================================
upm_read_hardware_sensors() {
  HW_BL_POWER="0"
  local bl_path
  _get_backlight_path
  bl_path="$SYS_PATH_BACKLIGHT"
  if [ -n "$bl_path" ] && [ -f "$bl_path/bl_power" ]; then
    HW_BL_POWER=$(cat "$bl_path/bl_power" 2>/dev/null || true)
    [ -n "$HW_BL_POWER" ] || HW_BL_POWER="0"
  fi

  HW_HAS_EXT="false"
  local drm_conn="false"
  for drm_status in "${DIR_PATH_SYS}"/class/drm/card*-HDMI-*/status; do
    if [ -f "$drm_status" ] \
       && grep -q "^connected$" "$drm_status" 2>/dev/null; then
      drm_conn="true"
      break
    fi
  done
  if [[ -r "$FILE_PATH_EXT_SLEEP" ]]; then
    local ext_s
    ext_s=$(cat "$FILE_PATH_EXT_SLEEP" 2>/dev/null || true)
    if [[ "$ext_s" == "1" ]]; then
      HW_HAS_EXT="false"
    else
      HW_HAS_EXT="$drm_conn"
    fi
  else
    HW_HAS_EXT="$drm_conn"
  fi

  HW_BATT_CAP="100"
  local batt_status="Discharging"
  local batt_path
  _get_batt_path
  batt_path="$SYS_PATH_BATT"
  if [ -n "$batt_path" ] && [ -f "$batt_path/capacity" ]; then
    HW_BATT_CAP=$(cat "$batt_path/capacity" 2>/dev/null || true)
    [[ "$HW_BATT_CAP" =~ ^[0-9]+$ ]] || HW_BATT_CAP="100"
    batt_status=$(cat "$batt_path/status" 2>/dev/null || true)
    [ -n "$batt_status" ] || batt_status="Discharging"
  fi

  HW_IS_CHARGING="false"
  if [ "$batt_status" = "$UPM_BATT_STATE_CHARGING" ] \
     || [ "$batt_status" = "$UPM_BATT_STATE_FULL" ]; then
    HW_IS_CHARGING="true"
  fi

  local d_msg="[Eval] BL=$HW_BL_POWER, Ext=$HW_HAS_EXT, "
  d_msg="${d_msg}Batt=${HW_BATT_CAP}%, Chg=$HW_IS_CHARGING"
  log_msg "DEBUG" "$d_msg"
}

# ==============================================================================
# _get_current_brightness
#
# Retrieves current backlight brightness safely with fallback.
#
# Globals:
#   SYS_PATH_BACKLIGHT
# Arguments:
#   None
# Outputs:
#   Writes brightness level to stdout.
# Returns:
#   0 on success.
# ==============================================================================
_get_current_brightness() {
  local val=""
  if [[ -n "$SYS_PATH_BACKLIGHT" \
     && -f "$SYS_PATH_BACKLIGHT/brightness" ]]; then
    val=$(cat "$SYS_PATH_BACKLIGHT/brightness" 2>/dev/null || true)
  fi
  if [[ -n "$val" ]]; then
    printf '%s\n' "$val"
  else
    printf '%s\n' "$UPM_BRIGHTNESS_DEFAULT"
  fi
}

# ==============================================================================
# _upm_write_brightness
#
# Clamps and writes backlight brightness directly to sysfs.
# ==============================================================================
_upm_write_brightness() {
  local new_b="$1"
  local bl_path max_b
  _get_backlight_path
  bl_path="$SYS_PATH_BACKLIGHT"
  if [[ -z "$bl_path" ]]; then
    log_msg "ERROR" "Backlight path not found."
    return 1
  fi
  max_b=$(cat "$bl_path/max_brightness" 2>/dev/null || true)
  [ -n "$max_b" ] || max_b="9"
  if [[ "$new_b" -gt "$max_b" ]]; then
    new_b="$max_b"
    log_msg "INFO" "Brightness clamped to maximum ($max_b)"
  elif [[ "$new_b" -lt 2 ]]; then
    new_b=2
    log_msg "INFO" "Brightness clamped to minimum (2)"
  fi
  log_msg "INFO" "Setting brightness to $new_b"
  if ! { printf '%s\n' "$new_b" > "$bl_path/brightness"; } 2>/dev/null; then
    log_msg "ERROR" "Failed to apply brightness to $bl_path/brightness"
    return 1
  fi
  return 0
}

# ==============================================================================
# _upm_apply_cpuset
#
# Applies CPU core quota to user.slice via cgroup v2 AllowedCPUs.
# ==============================================================================
_upm_apply_cpuset() {
  local cores="$1"
  local mask="0-3"
  case "$cores" in
    1) mask="0" ;;
    2) mask="0-1" ;;
    4) mask="0-3" ;;
    *) mask="0-3" ;;
  esac
  if ! systemctl set-property --runtime user.slice \
     "AllowedCPUs=$mask" 2>/dev/null; then
    log_msg "WARN" "cpuset AllowedCPUs=$mask failed; keeping default cores."
  fi
  return 0
}

# ==============================================================================
# _upm_apply_profile
#
# Applies cores, CPU frequency, frequency hooks, brightness, and runtime_state.
# ==============================================================================
_upm_apply_profile() {
  local mode="$1"
  _upm_load_profiles

  local cores freq bright is_ultra="false"
  case "$mode" in
    ac)
      cores="$UPM_PROFILE_AC_CORES"
      freq="$UPM_PROFILE_AC_FREQ"
      bright="$UPM_PROFILE_AC_BRIGHT"
      ;;
    normal)
      cores="$UPM_PROFILE_NORMAL_CORES"
      freq="$UPM_PROFILE_NORMAL_FREQ"
      bright="$UPM_PROFILE_NORMAL_BRIGHT"
      ;;
    powersave)
      cores="$UPM_PROFILE_POWERSAVE_CORES"
      freq="$UPM_PROFILE_POWERSAVE_FREQ"
      bright="$UPM_PROFILE_POWERSAVE_BRIGHT"
      ;;
    custom)
      cores="$UPM_PROFILE_CUSTOM_CORES"
      freq="$UPM_PROFILE_CUSTOM_FREQ"
      bright="$UPM_PROFILE_CUSTOM_BRIGHT"
      ;;
    ultra)
      cores="$UPM_ULTRA_CORES"
      freq="$UPM_ULTRA_FREQ"
      bright="$UPM_ULTRA_BRIGHT"
      is_ultra="true"
      ;;
    *)
      log_msg "ERROR" "Unknown profile mode: $mode"
      return 1
      ;;
  esac

  log_msg "INFO" \
    "Applying profile '$mode' (${cores}c, ${freq}kHz, bright=${bright})"
  _upm_apply_cpuset "$cores"

  local hw_max
  hw_max=$(cat "$DIR_PATH_CPU_POLICY/cpuinfo_max_freq" 2>/dev/null || true)
  if [[ "$hw_max" =~ ^[0-9]+$ ]] && [[ "$freq" -gt "$hw_max" ]]; then
    freq="$hw_max"
  fi
  if ! { printf '%s\n' "$UPM_GOV_ONDEMAND" \
    > "$DIR_PATH_CPU_POLICY/scaling_governor"; } 2>/dev/null; then
    log_msg "ERROR" "Failed to set scaling_governor to ondemand"
  fi
  if ! { printf '%s\n' "$freq" \
    > "$DIR_PATH_CPU_POLICY/scaling_max_freq"; } 2>/dev/null; then
    log_msg "ERROR" "Failed to set scaling_max_freq to $freq"
  fi

  case "$mode" in
    powersave|ultra) _run_hook "$HOOK_FREQ_POWERSAVE" ;;
    ac|normal|custom) _run_hook "$HOOK_FREQ_RESTORE" ;;
  esac

  local cur_bl_power="$HW_BL_POWER"
  _get_backlight_path
  if [[ -n "$SYS_PATH_BACKLIGHT" \
     && -f "$SYS_PATH_BACKLIGHT/bl_power" ]]; then
    local fresh_bl
    fresh_bl=$(cat "$SYS_PATH_BACKLIGHT/bl_power" 2>/dev/null || true)
    [ -n "$fresh_bl" ] && cur_bl_power="$fresh_bl"
  fi
  if [[ "$cur_bl_power" != "$UPM_BL_POWER_OFF" ]]; then
    _upm_write_brightness "$bright" || true
  fi

  local state_body
  state_body=$(printf 'EFFECTIVE_MODE=%s\nULTRA_ACTIVE=%s' \
    "$mode" "$is_ultra")
  _atomic_write_flag "$FILE_PATH_RUNTIME_STATE" "$state_body"
}
