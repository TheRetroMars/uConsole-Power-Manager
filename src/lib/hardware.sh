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
  for drm_status in "${DIR_PATH_SYS}"/class/drm/card*-HDMI-*/status; do
    if [ -f "$drm_status" ]; then
      if grep -q "^connected$" "$drm_status" 2>/dev/null; then
        HW_HAS_EXT="true"
        break
      fi
    fi
  done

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
