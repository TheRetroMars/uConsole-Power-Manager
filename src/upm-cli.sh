#!/bin/bash
# CLI tool and core logic for UPM features.
set -euo pipefail

# --- 1. Configuration and Paths ---
readonly FILE_PATH_CONF="${UPM_CONF_FILE:-/etc/upm/upm.conf}"
readonly FILE_PATH_VERSION="${UPM_VERSION_FILE:-/opt/upm/upm.version}"
readonly SERVICE_POWER="upm_power_key_monitor.service"
readonly SERVICE_BATT="upm_batt_monitor.service"
readonly DIR_PATH_RUN="${UPM_RUN_DIR:-/run/upm}"
readonly FILE_PATH_POWER_KEY_LOCK="${DIR_PATH_RUN}/upm_power_key.lock"
readonly FILE_PATH_BATTERY_LOCK="${DIR_PATH_RUN}/upm_battery.lock"
readonly DIR_PATH_SYS="${UPM_SYS_DIR:-/sys}"
readonly DIR_PATH_CPU_POLICY=\
"${DIR_PATH_SYS}/devices/system/cpu/cpufreq/policy0"
readonly DIR_PATH_UPM_MON="${DIR_PATH_SYS}/class/upm_mon/upm_mon0"
readonly UPM_MON_SUPPORTED_API_MAJOR="1"
readonly DIR_PATH_RUN_USER="${UPM_RUN_USER_DIR:-/run/user}"
readonly FILE_PATH_DEVICE_MODEL=\
"${UPM_DEVICE_MODEL_FILE:-/proc/device-tree/model}"
readonly DIR_PATH_INPUT_BY_PATH="${UPM_INPUT_DIR:-/dev/input/by-path}"

# --- 2. Hook Paths ---
readonly DIR_PATH_HOOKS="${UPM_HOOKS_DIR:-/opt/upm/hooks}"
readonly HOOK_SHORT_PRESS="${DIR_PATH_HOOKS}/upm_hook_short_press.sh"
readonly HOOK_HOLD_2S="${DIR_PATH_HOOKS}/upm_hook_hold_2s.sh"
readonly HOOK_HOLD_5S="${DIR_PATH_HOOKS}/upm_hook_hold_5s.sh"
readonly HOOK_HOLD_10S="${DIR_PATH_HOOKS}/upm_hook_hold_10s.sh"
readonly HOOK_FREQ_POWERSAVE="${DIR_PATH_HOOKS}/upm_hook_freq_powersave.sh"
readonly HOOK_FREQ_RESTORE="${DIR_PATH_HOOKS}/upm_hook_freq_restore.sh"
readonly HOOK_VOLTAGE_SAG="${DIR_PATH_HOOKS}/upm_hook_voltage_sag.sh"

# --- 3. Timing & Modes ---

# Interval for the 5-second power key warning backlight flash
readonly BACKLIGHT_FLASH_INTERVAL_SEC=\
"${UPM_BACKLIGHT_FLASH_INTERVAL_SEC:-0.5}"
readonly UPM_HOLD_2S_SEC="${UPM_HOLD_2S_SEC:-2}"
readonly UPM_HOLD_5S_DELTA_SEC="${UPM_HOLD_5S_DELTA_SEC:-3}"
readonly UPM_HOLD_10S_DELTA_SEC="${UPM_HOLD_10S_DELTA_SEC:-}"

readonly BATT_FREQ_MODE_NORMAL="normal"
readonly BATT_FREQ_MODE_POWER_SAVE="powersave"

readonly DIR_PATH_UPM_STATE="${UPM_STATE_DIR:-/var/lib/upm}"
readonly FILE_PATH_POWER_MANUAL_OVERRIDE=\
"${DIR_PATH_UPM_STATE}/power_manual_override"
readonly FILE_PATH_BRIGHT_MANUAL_OVERRIDE=\
"${DIR_PATH_UPM_STATE}/bright_manual_override"
readonly FILE_PATH_LOW_BATT_BREAKTHROUGH=\
"${DIR_PATH_UPM_STATE}/low_battery_breakthrough"
readonly FILE_PATH_KMON_STATE=\
"${DIR_PATH_UPM_STATE}/kernel_mon.state"

readonly UPM_MODE_POWERSAVE="powersave"
readonly UPM_MODE_BALANCE="balance"
readonly UPM_GOV_ONDEMAND="ondemand"

readonly UPM_CPU_FREQ_POWERSAVE="1500000"
readonly UPM_CPU_FREQ_MAX="2400000"

readonly UPM_BRIGHTNESS_DEFAULT="5"
readonly UPM_BRIGHTNESS_LOW_BATT="2"
readonly UPM_BL_POWER_OFF="4"

readonly UPM_BATT_CAP_FULL="100"
readonly UPM_BATT_CAP_LOW="30"
readonly UPM_BATT_STATE_CHARGING="Charging"
readonly UPM_BATT_STATE_FULL="Full"
readonly UPM_BATT_STATE_DISCHARGING="Discharging"

readonly UPM_INVOKE_MANUAL="manual"
readonly UPM_INVOKE_AUTO="auto"

# --- 4. Mutable Globals & Init ---

# Global variables for cleanup
ORIG_I2C_VAL=""
TIMER_PID=""
IS_CM5=false
POWER_KEY_EVTEST_PID=""
POWER_KEY_FIFO_PATH=""
BATT_UDEV_PID=""
BATT_INOTIFY_PID=""
BATT_FIFO_PATH=""

SYS_PATH_BACKLIGHT=""
SYS_PATH_FB0=""
SYS_PATH_BATT=""

UPM_ENABLE_DEBUG="${UPM_ENABLE_DEBUG:-false}"
UPM_LONG_PRESS_SEC="${UPM_LONG_PRESS_SEC:-10}"
UPM_BATT_STATE_DEBOUNCE_SEC="${UPM_BATT_STATE_DEBOUNCE_SEC:-5}"
UPM_ENABLE_KERNEL_MON="${UPM_ENABLE_KERNEL_MON:-auto}"
UPM_MON_ACTIVE="false"
KMON_STATE_MARKED_RUNNING="false"
LAST_UPM_MON_ALERTS="0"
BATT_CLEAN_EXIT="false"
BATT_IS_DRY_RUN="false"
LAST_BATT_LEVEL=""
LAST_IS_CHARGING=""
HW_BL_POWER="0"
HW_HAS_EXT="false"
HW_BATT_CAP="100"
HW_IS_CHARGING="false"


################################################################################
# 1. Basic Utilities
################################################################################


# ==============================================================================
# upm_decide_target_state
#
# Decides the target battery frequency mode based on system state.
#
# Globals:
#   BATT_FREQ_MODE_POWER_SAVE
#   BATT_FREQ_MODE_NORMAL
# Arguments:
#   bl_power_val: The current backlight power value.
#   has_ext: True if an external monitor is connected.
#   batt_cap: The current battery capacity percentage.
#   is_charging: True if the battery is charging.
# Outputs:
#   Writes the target mode to stdout ("powersave", "normal", or "none").
# Returns:
#   0 on success.
# ==============================================================================
upm_decide_target_state() {
  local bl_power_val="$1"
  local has_ext="$2"
  local batt_cap="$3"
  local is_charging="$4"

  if [[ ! "$batt_cap" =~ ^[0-9]+$ ]]; then
    batt_cap="$UPM_BATT_CAP_FULL"
  fi
  local is_break="false"
  if [[ -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH" ]]; then
    is_break="true"
  fi

  local cond_powersave="false"
  if [[ "$is_charging" == "false" ]]; then
    if [[ "$bl_power_val" == "$UPM_BL_POWER_OFF" \
       && "$has_ext" == "false" ]]; then
      cond_powersave="true"
    elif [[ "$batt_cap" -le "$UPM_BATT_CAP_LOW" \
         && "$is_break" == "false" ]]; then
      cond_powersave="true"
    fi
  fi

  local cond_restore="false"
  if [[ "$cond_powersave" == "false" ]]; then
    if [[ ( "$bl_power_val" != "$UPM_BL_POWER_OFF" || "$has_ext" == "true" ) \
       && ( "$batt_cap" -ge "$UPM_BATT_CAP_LOW" || "$is_break" == "true" ) ]] \
       || [[ "$is_charging" == "true" ]]; then
      cond_restore="true"
    fi
  fi

  if [[ "$cond_powersave" == "true" ]]; then
    echo "$BATT_FREQ_MODE_POWER_SAVE"
  elif [[ "$cond_restore" == "true" ]]; then
    echo "$BATT_FREQ_MODE_NORMAL"
  else
    echo "none"
  fi
}

# ==============================================================================
# log_msg
#
# Logs a message to stdout with timestamp and type.
#
# Globals:
#   UPM_ENABLE_DEBUG
# Arguments:
#   type: The log level (e.g., INFO, WARN, ERROR, DEBUG).
#   msg: The message to log.
# Outputs:
#   Writes the formatted log message to stdout.
# Returns:
#   0 on success.
# ==============================================================================
log_msg() {
  local type="$1"
  local msg="$2"
  if [ "$type" = "DEBUG" ] && [ "${UPM_ENABLE_DEBUG:-false}" != "true" ]; then
    return
  fi
  echo "$(date '+%Y-%m-%d %H:%M:%S') [UPM] [$type] $msg"
}

# ==============================================================================
# check_root
#
# Verifies if the script is running with root privileges.
#
# Globals:
#   EUID
# Arguments:
#   None
# Outputs:
#   Writes an error message to stdout if not root.
# Returns:
#   Exits with 1 if not root, otherwise returns 0.
# ==============================================================================
check_root() {
  if [ "$EUID" -ne 0 ]; then
    log_msg "ERROR" "This command requires root privileges. Please use sudo."
    exit 1
  fi
}


# ==============================================================================
# upm_kill_timer_safely
#
# Securely kills the timer subshell, avoiding reused PID targets.
#
# Globals:
#   TIMER_PID
# Arguments:
#   None
# Outputs:
#   Writes debug messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_kill_timer_safely() {
  if [ -n "${TIMER_PID:-}" ]; then
    # Verify PID is our direct child to prevent reused PID kills (CWE-829)
    local ppid
    ppid=$(ps -o ppid= -p "$TIMER_PID" 2>/dev/null | tr -d ' ' || true)
    if [ "$ppid" = "$$" ]; then
      log_msg "DEBUG" "Killing active timer subshell (PID: $TIMER_PID)"
      kill "$TIMER_PID" 2>/dev/null || true
      wait "$TIMER_PID" 2>/dev/null || true
    fi
    TIMER_PID=""
  fi
}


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
# upm_notify_user
#
# Sends a desktop notification to the current active user.
#
# Globals:
#   None
# Arguments:
#   msg: The notification message.
# Outputs:
#   Writes errors to stderr if dbus or notify-send fails.
# Returns:
#   0 on success.
# ==============================================================================
upm_notify_user() {
  local msg="$1"
  local user=""
  if [ "${UPM_DISABLE_LOGINCTL:-false}" != "true" ] && \
     command -v loginctl >/dev/null 2>&1; then
    local sid sstate suser
    while read -r sid _ suser _; do
      [ -z "${sid:-}" ] && continue
      [ -z "${suser:-}" ] || [ "$suser" = "root" ] && continue
      sstate=$(loginctl show-session "$sid" -p State --value \
        2>/dev/null || true)
      if [ "$sstate" = "active" ]; then
        user="$suser"
        break
      fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  fi
  if [ -z "$user" ]; then
    user=$(who | awk 'NR==1 {print $1}' || true)
  fi
  [ -z "$user" ] && return 0
  local uid
  uid=$(id -u "$user" 2>/dev/null || true)
  [ -z "$uid" ] && return 0
  [ "$uid" = "0" ] && return 0

  local dbus_addr="unix:path=${DIR_PATH_RUN_USER}/$uid/bus"
  if [ -S "${DIR_PATH_RUN_USER}/$uid/bus" ]; then
    sudo -u "$user" DBUS_SESSION_BUS_ADDRESS="$dbus_addr" \
      notify-send -a "uConsole" "System Performance" "$msg" 2>/dev/null &
  fi
}


################################################################################
# 2. Service Management
################################################################################


# ==============================================================================
# upm_enable
#
# Enables systemd services for automatic startup on boot.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_enable() {
  sudo systemctl enable "$SERVICE_POWER" "$SERVICE_BATT" >/dev/null 2>&1
  log_msg "INFO" "Services enabled for auto-start."
  log_msg "INFO" "Note: It is NOT started yet. Run 'upm start' to run it."
}

# ==============================================================================
# upm_disable
#
# Disables and stops the systemd services.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_disable() {
  sudo systemctl stop "$SERVICE_POWER" "$SERVICE_BATT" >/dev/null 2>&1 || true
  sudo systemctl disable "$SERVICE_POWER" "$SERVICE_BATT" \
    >/dev/null 2>&1 || true
  log_msg "INFO" "Services disabled and stopped."
}

# ==============================================================================
# upm_start
#
# Starts the systemd services.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_start() {
  sudo systemctl start "$SERVICE_POWER" "$SERVICE_BATT"
  log_msg "INFO" "Services started."
}

# ==============================================================================
# upm_stop
#
# Stops the systemd services.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_stop() {
  sudo systemctl stop "$SERVICE_POWER" "$SERVICE_BATT"
  log_msg "INFO" "Services stopped."
}

# ==============================================================================
# upm_restart
#
# Restarts the systemd services.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_restart() {
  sudo systemctl restart "$SERVICE_POWER" "$SERVICE_BATT"
  log_msg "INFO" "Services restarted."
}

# ==============================================================================
# upm_enable_debug_msg
#
# Enables debug messages in the configuration file.
#
# Globals:
#   FILE_PATH_CONF
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_enable_debug_msg() {
  sudo sed -i 's/^UPM_ENABLE_DEBUG=.*/UPM_ENABLE_DEBUG="true"/' \
    "$FILE_PATH_CONF"
  log_msg "INFO" "Debug messages enabled."
}

# ==============================================================================
# upm_disable_debug_msg
#
# Disables debug messages in the configuration file.
#
# Globals:
#   FILE_PATH_CONF
# Arguments:
#   None
# Outputs:
#   Writes info messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_disable_debug_msg() {
  sudo sed -i 's/^UPM_ENABLE_DEBUG=.*/UPM_ENABLE_DEBUG="false"/' \
    "$FILE_PATH_CONF"
  log_msg "INFO" "Debug messages disabled."
}


################################################################################
# 3. Configuration Commands
################################################################################


# ==============================================================================
# upm_set_time
#
# Sets the long press duration in the configuration file.
#
# Globals:
#   FILE_PATH_CONF
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   new_time: The new duration in seconds (10 to 30).
# Outputs:
#   Writes info or error messages to stdout.
# Returns:
#   Exits with 1 on invalid format, otherwise returns 0.
# ==============================================================================
upm_set_time() {
  local new_time="$1"
  if ! [[ "$new_time" =~ ^[0-9]+$ ]]; then
    log_msg "ERROR" "Invalid time format. Must be a number."
    exit 1
  fi
  if [ "$new_time" -lt 10 ]; then
    log_msg "WARN" "Minimum time is 10 seconds. Setting to 10."
    new_time=10
  elif [ "$new_time" -gt 30 ]; then
    log_msg "WARN" "Maximum time is 30 seconds. Setting to 30."
    new_time=30
  fi
  sudo sed -i "s/^UPM_LONG_PRESS_SEC=.*/UPM_LONG_PRESS_SEC=$new_time/" \
    "$FILE_PATH_CONF"
  log_msg "INFO" "Long press time set to $new_time seconds."

  if sudo systemctl is-active --quiet "$SERVICE_POWER" || \
     sudo systemctl is-active --quiet "$SERVICE_BATT"; then
    sudo systemctl restart "$SERVICE_POWER" "$SERVICE_BATT"
    log_msg "INFO" "Services restarted to apply new time."
  fi
}

# ==============================================================================
# upm_status
#
# Displays current configuration and systemd service status.
#
# Globals:
#   FILE_PATH_CONF
#   SERVICE_POWER
#   SERVICE_BATT
# Arguments:
#   None
# Outputs:
#   Writes configuration and service status to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_status() {
  log_msg "INFO" "Current Configuration ($FILE_PATH_CONF):"
  while read -r line; do log_msg "INFO" "  $line"; done < "$FILE_PATH_CONF"
  echo ""
  log_msg "INFO" "Kernel Monitor (upm_mon.ko):"
  log_msg "INFO" "  Mode: $UPM_ENABLE_KERNEL_MON"
  local kstate="missing"
  if [ -r "$FILE_PATH_KMON_STATE" ]; then
    kstate=$(cat "$FILE_PATH_KMON_STATE" 2>/dev/null || echo "unreadable")
  fi
  log_msg "INFO" "  State File ($FILE_PATH_KMON_STATE): $kstate"
  if [ -r "$DIR_PATH_UPM_MON/api_version" ]; then
    local kver kstat
    kver=$(cat "$DIR_PATH_UPM_MON/api_version" 2>/dev/null || echo "unknown")
    kstat=$(cat "$DIR_PATH_UPM_MON/status" 2>/dev/null || echo "unknown")
    log_msg "INFO" "  Module: Loaded (api_version=$kver)"
    log_msg "INFO" "  Status: $kstat"
  else
    log_msg "INFO" "  Module: Not Loaded"
  fi
  echo ""
  log_msg "INFO" "Systemd Service Status:"
  sudo systemctl status "$SERVICE_POWER" "$SERVICE_BATT" --no-pager || true
}

# ==============================================================================
# upm_version
#
# Prints the version of the uConsole Power Manager.
#
# Globals:
#   FILE_PATH_VERSION
# Arguments:
#   None
# Outputs:
#   Writes version information to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_version() {
  if [ -f "$FILE_PATH_VERSION" ]; then
    local ver
    ver=$(cat "$FILE_PATH_VERSION")
    echo "uConsole-PowerManager version $ver"
  else
    echo "uConsole-PowerManager version (unknown)"
  fi
}


################################################################################
# 4. Device Control
################################################################################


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


################################################################################
# 5. Cleanup & Traps
################################################################################


# ==============================================================================
# upm_power_key_cleanup
#
# Cleans up resources when the power key monitor exits or receives a signal.
#
# Globals:
#   TIMER_PID
#   IS_CM5
#   ORIG_I2C_VAL
#   FILE_PATH_POWER_KEY_LOCK
#   POWER_KEY_EVTEST_PID
#   POWER_KEY_FIFO_PATH
# Arguments:
#   None
# Outputs:
#   Writes info and debug messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_power_key_cleanup() {
  set +e
  log_msg "INFO" "Caught exit signal, running power key monitor cleanup..."
  upm_kill_timer_safely
  if [ -n "${POWER_KEY_EVTEST_PID:-}" ]; then
    log_msg "DEBUG" "Killing evtest (PID: $POWER_KEY_EVTEST_PID)"
    kill "$POWER_KEY_EVTEST_PID" 2>/dev/null || true
  fi
  if [ "${IS_CM5:-false}" = true ] && [ -n "${ORIG_I2C_VAL:-}" ]; then
    log_msg "INFO" "Restoring AXP228 register 0x36 to: $ORIG_I2C_VAL"
    i2cset -f -y 3 0x34 0x36 "$ORIG_I2C_VAL" || true
  fi
  rm -f "$FILE_PATH_POWER_KEY_LOCK" || true
  if [ -n "${POWER_KEY_FIFO_PATH:-}" ]; then
    rm -f "$POWER_KEY_FIFO_PATH" || true
  fi
  log_msg "INFO" "Power key monitor cleanup complete."
}

# ==============================================================================
# upm_batt_cleanup
#
# Cleans up resources when the battery monitor exits or receives a signal.
#
# Globals:
#   TIMER_PID
#   BATT_UDEV_PID
#   BATT_INOTIFY_PID
#   FILE_PATH_BATTERY_LOCK
#   BATT_FIFO_PATH
# Arguments:
#   None
# Outputs:
#   Writes info and debug messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
upm_batt_cleanup() {
  set +e
  log_msg "INFO" "Caught exit signal, running battery monitor cleanup..."
  if [ "${BATT_CLEAN_EXIT:-false}" = "true" ] && \
     [ "${KMON_STATE_MARKED_RUNNING:-false}" = "true" ] && \
     [ "${BATT_IS_DRY_RUN:-false}" != "true" ]; then
    _upm_write_kmon_state "clean_ok" || true
  fi
  upm_kill_timer_safely
  if [ -n "${BATT_UDEV_PID:-}" ]; then
    kill "$BATT_UDEV_PID" 2>/dev/null || true
  fi
  if [ -n "${BATT_INOTIFY_PID:-}" ]; then
    kill "$BATT_INOTIFY_PID" 2>/dev/null || true
  fi
  rm -f "$FILE_PATH_BATTERY_LOCK" || true
  if [ -n "${BATT_FIFO_PATH:-}" ]; then
    rm -f "$BATT_FIFO_PATH" || true
  fi
  log_msg "INFO" "Battery monitor cleanup complete."
}


################################################################################
# 6. Event Monitors
################################################################################


# ==============================================================================
# upm_monitor_power_key
#
# Monitors the power key for short, hold, and long press events.
#
# Globals:
#   FILE_PATH_POWER_KEY_LOCK
#   UPM_ENABLE_DEBUG
#   IS_CM5
#   ORIG_I2C_VAL
#   UPM_LONG_PRESS_SEC
#   TIMER_PID
# Arguments:
#   IS_DRY_RUN: True to simulate events without shutting down.
# Outputs:
#   Writes log messages to stdout.
# Returns:
#   Exits with 1 on errors, otherwise runs continuously.
# ==============================================================================
upm_monitor_power_key() {
  local is_dry_run="${1:-false}"

  mkdir -p "$DIR_PATH_RUN" 2>/dev/null || true
  chmod 755 "$DIR_PATH_RUN" 2>/dev/null || true

  if [ -f "$FILE_PATH_POWER_KEY_LOCK" ]; then
    local lock_pid
    lock_pid=$(cat "$FILE_PATH_POWER_KEY_LOCK" 2>/dev/null || true)
    if [ -n "$lock_pid" ] && kill -0 "$lock_pid" 2>/dev/null; then
      log_msg "ERROR" "Monitor is already running (PID: $lock_pid)."
      log_msg "ERROR" "Please stop the background service first (upm stop)."
      exit 1
    fi
  fi
  echo $$ > "$FILE_PATH_POWER_KEY_LOCK"

  if [ "$is_dry_run" = true ]; then
    UPM_ENABLE_DEBUG="true"
    log_msg "WARN" "=== DRY RUN MODE ENABLED ==="
    log_msg "WARN" "System will NOT actually shut down."
  else
    log_msg "INFO" "Starting monitor..."
  fi

  trap 'upm_power_key_cleanup' EXIT
  trap 'exit 0' SIGINT SIGTERM

  local model_path="$FILE_PATH_DEVICE_MODEL"
  if [ -f "$model_path" ]; then
    local model_name
    model_name=$(tr -d '\0' < "$model_path")
    log_msg "INFO" "Detected Hardware: $model_name"
    if [[ "$model_name" == *"Compute Module 5"* ]]; then
      IS_CM5=true
      log_msg "INFO" "CM5 detected. Disabling AXP228 hardware power-off..."
      ORIG_I2C_VAL=$(i2cget -f -y 3 0x34 0x36)
      log_msg "DEBUG" "Original REG 0x36 value backed up: $ORIG_I2C_VAL"
      i2cset -f -y 3 0x34 0x36 0x53
      log_msg "INFO" "AXP228 hardware power-off disabled."
    else
      log_msg "ERROR" "This tool is exclusively for CM5! Exiting."
      exit 1
    fi
  else
    log_msg "WARN" "Cannot read device tree model."
  fi

  local ev_dev=""
  for dev in "${DIR_PATH_INPUT_BY_PATH}"/*; do
    if [[ "$dev" == *"axp221-pek"* ]]; then
      ev_dev="$dev"
      break
    fi
  done

  if [ -z "$ev_dev" ]; then
    log_msg "ERROR" "Could not find axp221-pek event device."
    exit 1
  fi

  local out
  out=$(timeout 0.1 evtest --grab "$ev_dev" 2>&1 || true)
  if [[ "$out" == *"grabbed by another process"* ]]; then
    log_msg "ERROR" "Input device is locked by another program (EVIOCGRAB)."
    exit 1
  fi

  log_msg "INFO" "Listening to events on $ev_dev"

  local last_down=0
  local last_short_press=0

  POWER_KEY_FIFO_PATH="${DIR_PATH_RUN}/power_events_$$.fifo"
  rm -f "$POWER_KEY_FIFO_PATH" 2>/dev/null || true
  if ! mkfifo "$POWER_KEY_FIFO_PATH"; then
    log_msg "ERROR" "Failed to create FIFO at $POWER_KEY_FIFO_PATH"
    exit 1
  fi

  evtest --grab "$ev_dev" > "$POWER_KEY_FIFO_PATH" 2>/dev/null &
  POWER_KEY_EVTEST_PID=$!

  while read -r line; do
    if [[ "$line" == *"type 1 (EV_KEY), code 116 (KEY_POWER), value 1"* ]]; then
      log_msg "DEBUG" "Power key DOWN detected."
      upm_kill_timer_safely
      last_down=$(date +%s.%N)

      (
        log_msg "DEBUG" "[Timer] Waiting 2s for HOOK_HOLD_2S..."
        sleep "$UPM_HOLD_2S_SEC"
        log_msg "DEBUG" "[Timer] 2s reached! Executing 2s hook."
        if [ "$is_dry_run" = true ]; then
          log_msg "WARN" "(DRY RUN) 2s hold hook triggered."
        else
          _run_hook "$HOOK_HOLD_2S"
        fi

        log_msg "DEBUG" "[Timer] Waiting 3s for HOOK_HOLD_5S..."
        sleep "$UPM_HOLD_5S_DELTA_SEC"
        log_msg "DEBUG" "[Timer] 5s reached! Executing 5s hook."
        if [ "$is_dry_run" = true ]; then
          log_msg "WARN" "(DRY RUN) 5s hold hook triggered."
        else
          _run_hook "$HOOK_HOLD_5S"
        fi

        local remaining=$((UPM_LONG_PRESS_SEC - 5))
        if [ -n "$UPM_HOLD_10S_DELTA_SEC" ]; then
          remaining="$UPM_HOLD_10S_DELTA_SEC"
        fi
        log_msg "INFO" "[Timer] Waiting remaining $remaining seconds..."
        sleep "$remaining"

        log_msg "DEBUG" "[Timer] ${UPM_LONG_PRESS_SEC}s reached!"
        if [ "$is_dry_run" = true ]; then
          log_msg "WARN" "(DRY RUN) Mocking shutdown!"
        else
          log_msg "WARN" "Triggering software shutdown hook!"
          _run_hook "$HOOK_HOLD_10S"
        fi
      ) &
      TIMER_PID=$!
      log_msg "DEBUG" "Started timer subshell (PID: $TIMER_PID)."

    elif [[ "$line" == *"type 1 (EV_KEY), code 116 (KEY_POWER), value 0"* ]]
    then
      local now
      now=$(date +%s.%N)
      log_msg "DEBUG" "Power key UP detected."
      upm_kill_timer_safely

      if [ "$last_down" = "0" ]; then
        log_msg "DEBUG" "Stray power key UP ignored."
        continue
      fi

      local duration
      duration=$(awk "BEGIN {print $now - $last_down}")
      last_down=0

      if ( awk "BEGIN {exit !($duration > 0.05 && $duration < 0.7)}" ); then
        local cd_time
        cd_time=$(awk "BEGIN {print $now - $last_short_press}")
        if ( awk "BEGIN {exit !($cd_time > 1.0)}" ); then
          if [ "$is_dry_run" = true ]; then
            log_msg "WARN" "(DRY RUN) Short press hook triggered."
          else
            log_msg "INFO" "Short press detected. Triggering hook."
            _run_hook "$HOOK_SHORT_PRESS"
          fi
          last_short_press=$now
        else
          log_msg "DEBUG" "Short press ignored (Cooldown)."
        fi
      fi
    fi
  done < "$POWER_KEY_FIFO_PATH"

  log_msg "ERROR" "evtest monitor loop unexpectedly closed (EOF). Exiting..."
  exit 1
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

# ==============================================================================
# upm_check_and_fire_battery_hooks
#
# Fires battery threshold hooks when battery level crosses defined limits.
#
# Globals:
#   HW_BATT_CAP
#   LAST_BATT_LEVEL
#   HW_IS_CHARGING
#   LAST_IS_CHARGING
# Arguments:
#   None
# Outputs:
#   None
# Side Effects:
#   Mutates LAST_IS_CHARGING and LAST_BATT_LEVEL to current hardware state.
#   Spawns background processes for battery hooks.
# Returns:
#   0 on success.
# ==============================================================================
upm_check_and_fire_battery_hooks() {
  local is_dry_run="${1:-false}"
  local cur_b hook_script

  if [[ "$HW_IS_CHARGING" == "true" \
     && -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH" ]]; then
    if [[ "$is_dry_run" == true ]]; then
      log_msg "WARN" "(DRY RUN) Would remove low_battery_breakthrough flag."
    elif ! rm -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH" 2>/dev/null; then
      log_msg "ERROR" "Failed to remove low_battery_breakthrough flag"
    fi
  fi

  if [[ -n "$LAST_IS_CHARGING" \
     && "$HW_IS_CHARGING" != "$LAST_IS_CHARGING" ]]; then
    log_msg "DEBUG" \
      "[Eval] Charging changed: $LAST_IS_CHARGING -> $HW_IS_CHARGING"
    if [[ "$HW_IS_CHARGING" == "true" ]]; then
      cur_b=$(_get_current_brightness)
      if [[ "$cur_b" -lt "$UPM_BRIGHTNESS_DEFAULT" ]]; then
        log_msg "INFO" \
          "Charging detected, bumping brightness to $UPM_BRIGHTNESS_DEFAULT."
        if [[ "$is_dry_run" == true ]]; then
          log_msg "WARN" "(DRY RUN) Would bump brightness."
        else
          upm_cmd_bright "$UPM_BRIGHTNESS_DEFAULT" "$UPM_INVOKE_AUTO" || true
        fi
      fi
    fi
  fi
  LAST_IS_CHARGING="$HW_IS_CHARGING"

  if [[ "$HW_BATT_CAP" -le "$UPM_BATT_CAP_LOW" \
     && "$HW_IS_CHARGING" == "false" \
     && ! -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH" ]]; then
    cur_b=$(_get_current_brightness)
    if [[ "$cur_b" -gt "$UPM_BRIGHTNESS_LOW_BATT" ]]; then
      log_msg "WARN" \
        "Low battery limit. Forcing brightness to $UPM_BRIGHTNESS_LOW_BATT."
      if [[ "$is_dry_run" == true ]]; then
        log_msg "WARN" "(DRY RUN) Would dim brightness."
      else
        upm_cmd_bright "$UPM_BRIGHTNESS_LOW_BATT" "$UPM_INVOKE_AUTO" || true
      fi
    fi
  fi

  if [[ -n "$LAST_BATT_LEVEL" && "$HW_BATT_CAP" -ne "$LAST_BATT_LEVEL" ]]; then
    log_msg "DEBUG" "[Eval] Batt changed: $LAST_BATT_LEVEL -> $HW_BATT_CAP"
    for th in 50 20 10 5; do
      if [[ "$LAST_BATT_LEVEL" -gt "$th" \
         && "$HW_BATT_CAP" -le "$th" ]]; then
        hook_script="${DIR_PATH_HOOKS}/upm_hook_batt_below_${th}.sh"
        log_msg "INFO" "Triggering hook: batt_below_${th}"
        if [[ "$is_dry_run" == true ]]; then
          log_msg "WARN" "(DRY RUN) Would run batt_below_${th}"
        else
          _run_hook "$hook_script"
        fi
      elif [[ "$LAST_BATT_LEVEL" -le "$th" \
           && "$HW_BATT_CAP" -gt "$th" ]]; then
        hook_script="${DIR_PATH_HOOKS}/upm_hook_batt_above_${th}.sh"
        log_msg "INFO" "Triggering hook: batt_above_${th}"
        if [[ "$is_dry_run" == true ]]; then
          log_msg "WARN" "(DRY RUN) Would run batt_above_${th}"
        else
          _run_hook "$hook_script"
        fi
      fi
    done
  fi
  LAST_BATT_LEVEL="$HW_BATT_CAP"
}

# ==============================================================================
# upm_evaluate_system_state
#
# Evaluates if target state has changed based on hardware sensors.
#
# Globals:
#   HW_BL_POWER
#   HW_HAS_EXT
#   HW_BATT_CAP
#   HW_IS_CHARGING
# Arguments:
#   $1 - current_target: The current applied CPU frequency mode.
# Outputs:
#   Writes the new target state to stdout if changed, otherwise "none".
# Returns:
#   0 on success.
# ==============================================================================
upm_evaluate_system_state() {
  local curr_tgt="$1"
  local calc_tgt
  calc_tgt=$(upm_decide_target_state \
    "$HW_BL_POWER" "$HW_HAS_EXT" "$HW_BATT_CAP" "$HW_IS_CHARGING")

  if [[ "$calc_tgt" != "none" && "$calc_tgt" != "$curr_tgt" ]]; then
    echo "$calc_tgt"
  else
    echo "none"
  fi
}



# ==============================================================================
# upm_apply_system_state
#
# Applies the target system state in a delayed background process.
#
# Globals:
#   TIMER_PID
#   BATT_FREQ_MODE_POWER_SAVE
#   BATT_FREQ_MODE_NORMAL
# Arguments:
#   $1 - target: The target state to apply.
#   $2 - is_dry_run: If true, skips hardware modification.
# Outputs:
#   None
# Returns:
#   0 on success.
# ==============================================================================
upm_apply_system_state() {
  local target="$1"
  local is_dry_run="$2"
  local monitor_pid="$$"

  upm_kill_timer_safely

  (
    local sleep_pid=""
    trap '
      if [ -n "${sleep_pid:-}" ]; then
        kill "$sleep_pid" 2>/dev/null || true
      fi
      exit 0
    ' SIGTERM SIGINT
    # Debounce: Wait before applying to prevent thrashing from rapid
    # state changes (e.g. plugging/unplugging).
    local d_sec="$UPM_BATT_STATE_DEBOUNCE_SEC"
    log_msg "INFO" \
      "[Debounce] Delaying state ($target) for ${d_sec}s..."
    sleep "$d_sec" &
    sleep_pid=$!
    wait "$sleep_pid" 2>/dev/null || true
    # Verify parent is still alive to prevent orphan execution
    if ! kill -0 "$monitor_pid" 2>/dev/null; then
      log_msg "DEBUG" "[Debounce] Parent gone. Aborting."
      exit 0
    fi
    log_msg "DEBUG" "[Debounce] Delay completed. Applying state."

    if [[ "$is_dry_run" == true ]]; then
      log_msg "WARN" "(DRY RUN) Applying CPU state: $target"
      if [[ "$target" == "$BATT_FREQ_MODE_POWER_SAVE" ]]; then
        upm_notify_user "(DRY RUN) Powersave mode (CPU minimum freq)"
      elif [[ "$target" == "$BATT_FREQ_MODE_NORMAL" ]]; then
        upm_notify_user "(DRY RUN) Normal mode (CPU dynamic freq)"
      fi
      exit 0
    fi

    if [[ "$target" == "$BATT_FREQ_MODE_POWER_SAVE" ]]; then
      upm_cmd_power "$UPM_MODE_POWERSAVE" "$UPM_INVOKE_AUTO" || true
    elif [[ "$target" == "$BATT_FREQ_MODE_NORMAL" ]]; then
      upm_cmd_power "$UPM_MODE_BALANCE" "$UPM_INVOKE_AUTO" || true
    fi
  ) &
  TIMER_PID=$!
}

# ==============================================================================
# _upm_write_kmon_state
#
# Atomically writes kernel monitor state and flushes it to persistent storage.
# ==============================================================================
_upm_write_kmon_state() {
  local val="$1"
  local tmp="${FILE_PATH_KMON_STATE}.tmp.$$"
  if ! mkdir -p "$DIR_PATH_UPM_STATE" 2>/dev/null; then
    log_msg "ERROR" "Failed to create state dir: $DIR_PATH_UPM_STATE"
    return 1
  fi
  if ! { printf '%s\n' "$val" > "$tmp" \
    && mv -f "$tmp" "$FILE_PATH_KMON_STATE"; }; then
    log_msg "ERROR" "Failed to write kernel_mon state: $val"
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  sync "$FILE_PATH_KMON_STATE" "$DIR_PATH_UPM_STATE" 2>/dev/null \
    || sync || true
  return 0
}

# ==============================================================================
# upm_reset_kernel_mon
#
# Manually resets the kernel monitor closed-loop state back to clean_ok.
# ==============================================================================
upm_reset_kernel_mon() {
  if ! _upm_write_kmon_state "clean_ok"; then
    log_msg "ERROR" "Failed to reset $FILE_PATH_KMON_STATE."
    exit 1
  fi
  log_msg "INFO" "Reset $FILE_PATH_KMON_STATE to clean_ok."
}

# ==============================================================================
# _upm_probe_kernel_mon
#
# Handles 3-state closed-loop loading, API version negotiation, and fallback.
# ==============================================================================
_upm_probe_kernel_mon() {
  local is_dry_run="${1:-false}"
  UPM_MON_ACTIVE="false"
  KMON_STATE_MARKED_RUNNING="false"

  if [ "$UPM_ENABLE_KERNEL_MON" = "false" ]; then
    log_msg "INFO" "Kernel monitor disabled by configuration."
    return 0
  fi

  if ! modinfo upm_mon >/dev/null 2>&1; then
    if [ "$UPM_ENABLE_KERNEL_MON" = "true" ]; then
      log_msg "WARN" "upm_mon.ko not installed; falling back to userspace."
    else
      log_msg "INFO" "upm_mon.ko not installed; running in userspace mode."
    fi
    return 0
  fi

  local cur_state=""
  if [ -r "$FILE_PATH_KMON_STATE" ]; then
    cur_state=$(cat "$FILE_PATH_KMON_STATE" 2>/dev/null || true)
  fi

  if [ "$is_dry_run" != true ]; then
    if [ -r "$DIR_PATH_UPM_MON/api_version" ]; then
      if ! _upm_write_kmon_state "running"; then
        log_msg "ERROR" "Cannot persist running state; skipping upm_mon."
        return 0
      fi
      KMON_STATE_MARKED_RUNNING="true"
    else
      if [ "$cur_state" != "clean_ok" ]; then
        log_msg "ERROR" \
          "Refusing to load upm_mon.ko (state='${cur_state:-missing}')."
        log_msg "ERROR" \
          "Inspect logs and run 'sudo upm reset_kernel_mon' to re-enable."
        return 0
      fi
      if ! _upm_write_kmon_state "loading"; then
        log_msg "ERROR" "Failed to persist loading state; aborting modprobe."
        return 0
      fi
      if ! modprobe -b upm_mon 2>/dev/null; then
        log_msg "ERROR" "modprobe -b upm_mon failed; falling back to userspace."
        return 0
      fi
      if [ ! -r "$DIR_PATH_UPM_MON/api_version" ]; then
        log_msg "ERROR" "upm_mon loaded but sysfs missing; falling back."
        return 0
      fi
      if ! _upm_write_kmon_state "running"; then
        log_msg "ERROR" "Cannot persist running state; skipping upm_mon."
        return 0
      fi
      KMON_STATE_MARKED_RUNNING="true"
    fi
  fi

  if [ ! -r "$DIR_PATH_UPM_MON/api_version" ]; then
    if [ "$UPM_ENABLE_KERNEL_MON" = "true" ]; then
      log_msg "WARN" "upm_mon sysfs unavailable; falling back to userspace."
    else
      log_msg "INFO" "upm_mon sysfs unavailable; running in userspace mode."
    fi
    return 0
  fi

  local api_ver major_ver
  api_ver=$(cat "$DIR_PATH_UPM_MON/api_version" 2>/dev/null || true)
  major_ver="${api_ver%%.*}"
  if [ "$major_ver" != "$UPM_MON_SUPPORTED_API_MAJOR" ]; then
    log_msg "WARN" "Unsupported upm_mon api_version='$api_ver'; fallback."
    return 0
  fi

  local kstat="" alerts="0"
  if [ -r "$DIR_PATH_UPM_MON/status" ]; then
    IFS= read -r kstat < "$DIR_PATH_UPM_MON/status" || true
    if [[ "$kstat" =~ alerts=([0-9]+) ]]; then
      alerts="${BASH_REMATCH[1]}"
    fi
  fi
  LAST_UPM_MON_ALERTS="$alerts"

  if [ "$is_dry_run" = true ]; then
    log_msg "INFO" \
      "(DRY RUN) upm_mon state=${cur_state:-missing} api=$api_ver [$kstat]"
    UPM_MON_ACTIVE="true"
    return 0
  fi

  if ! { printf '1\n' > "$DIR_PATH_UPM_MON/enable"; } 2>/dev/null; then
    log_msg "ERROR" "Failed to enable upm_mon at $DIR_PATH_UPM_MON/enable."
    return 0
  fi
  UPM_MON_ACTIVE="true"
  log_msg "INFO" "Kernel monitor active (api_version=$api_ver)."
}

# ==============================================================================
# upm_handle_voltage_sag_alert
#
# Handles kernel voltage-sag uevent fast path with alert_count deduplication.
# ==============================================================================
upm_handle_voltage_sag_alert() {
  local is_dry_run="${1:-false}"
  [ "${UPM_MON_ACTIVE:-false}" = "true" ] || return 0
  if [ ! -r "$DIR_PATH_UPM_MON/status" ]; then
    log_msg "WARN" "upm_mon sysfs vanished; degrading to userspace."
    UPM_MON_ACTIVE="false"
    return 0
  fi
  local kstat="" alerts="0"
  IFS= read -r kstat < "$DIR_PATH_UPM_MON/status" || true
  if [[ "$kstat" =~ alerts=([0-9]+) ]]; then
    alerts="${BASH_REMATCH[1]}"
  fi
  if [ "$alerts" -le "${LAST_UPM_MON_ALERTS:-0}" ]; then
    return 0
  fi
  LAST_UPM_MON_ALERTS="$alerts"
  if [ "$is_dry_run" = true ]; then
    log_msg "WARN" "(DRY RUN) Voltage sag alert (alerts=$alerts, $kstat)"
    return 0
  fi
  log_msg "WARN" "Kernel voltage-sag throttle triggered ($kstat)"
  upm_notify_user "Voltage sag detected: CPU frequency throttled."
  _run_hook "$HOOK_VOLTAGE_SAG"
}

# ==============================================================================
# upm_monitor_battery
#
# Monitors battery state and adjusts CPU frequency.
#
# Globals:
#   BATT_FREQ_MODE_NORMAL
#   UPM_ENABLE_DEBUG
#   FILE_PATH_BATTERY_LOCK
#   LAST_BATT_LEVEL, HW_BL_POWER, HW_HAS_EXT, HW_BATT_CAP, HW_IS_CHARGING
#   BATT_FIFO_PATH
# Arguments:
#   $1 - is_dry_run: True to simulate CPU frequency adjustments.
# Outputs:
#   Writes log messages to stdout.
# Returns:
#   Exits with 1 on errors, otherwise runs continuously.
# ==============================================================================
upm_monitor_battery() {
  local is_dry_run="${1:-false}"
  local p_ov b_ov lock_pid current_target
  BATT_CLEAN_EXIT="false"
  BATT_IS_DRY_RUN="$is_dry_run"
  KMON_STATE_MARKED_RUNNING="false"

  # Best effort runtime dir creation.
  mkdir -p "$DIR_PATH_RUN" 2>/dev/null || true
  chmod 755 "$DIR_PATH_RUN" 2>/dev/null || true

  if [[ -f "$FILE_PATH_BATTERY_LOCK" ]]; then
    lock_pid=$(cat "$FILE_PATH_BATTERY_LOCK" 2>/dev/null || true)
    if [[ -n "$lock_pid" ]] && kill -0 "$lock_pid" 2>/dev/null; then
      log_msg "ERROR" "Battery monitor is already running (PID: $lock_pid)."
      exit 1
    fi
  fi
  printf '%s\n' "$$" > "$FILE_PATH_BATTERY_LOCK"

  if [[ "$is_dry_run" == true ]]; then
    UPM_ENABLE_DEBUG="true"
    log_msg "WARN" "=== DRY RUN MODE ENABLED (Battery Monitor) ==="
  else
    log_msg "INFO" "Starting battery monitor..."
  fi

  current_target="$BATT_FREQ_MODE_NORMAL"
  BATT_FIFO_PATH="${DIR_PATH_RUN}/upm_events_$$.fifo"

  LAST_BATT_LEVEL=""
  LAST_IS_CHARGING=""
  HW_BL_POWER="0"
  HW_HAS_EXT="false"
  HW_BATT_CAP="100"
  HW_IS_CHARGING="false"

  rm -f "$BATT_FIFO_PATH" 2>/dev/null || true
  if ! mkfifo "$BATT_FIFO_PATH"; then
    log_msg "ERROR" "Failed to create FIFO at $BATT_FIFO_PATH"
    exit 1
  fi

  trap 'upm_batt_cleanup' EXIT
  trap 'BATT_CLEAN_EXIT="true"; exit 0' SIGINT SIGTERM

  _upm_probe_kernel_mon "$is_dry_run"
  upm_read_hardware_sensors
  upm_check_and_fire_battery_hooks "$is_dry_run"

  # Boot Pre-flight and persistence recovery
  if [[ "$is_dry_run" != true ]]; then
    if [[ "$HW_BATT_CAP" -le "$UPM_BATT_CAP_LOW" \
       && "$HW_IS_CHARGING" == "false" \
       && ! -f "$FILE_PATH_LOW_BATT_BREAKTHROUGH" ]]; then
      log_msg "WARN" \
        "Low battery on boot. Forcing powersave and low brightness."
      upm_cmd_power "$UPM_MODE_POWERSAVE" "$UPM_INVOKE_AUTO" || true
      upm_cmd_bright "$UPM_BRIGHTNESS_LOW_BATT" "$UPM_INVOKE_AUTO" || true
      current_target="$BATT_FREQ_MODE_POWER_SAVE"
    else
      if [[ -f "$FILE_PATH_POWER_MANUAL_OVERRIDE" ]]; then
        p_ov=$(cat "$FILE_PATH_POWER_MANUAL_OVERRIDE" 2>/dev/null || true)
        if [[ -n "$p_ov" ]]; then
          upm_cmd_power "$p_ov" "$UPM_INVOKE_AUTO" || true
        fi
      fi
      if [[ -f "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE" ]]; then
        b_ov=$(cat "$FILE_PATH_BRIGHT_MANUAL_OVERRIDE" 2>/dev/null || true)
        if [[ -n "$b_ov" ]]; then
          upm_cmd_bright "$b_ov" "$UPM_INVOKE_AUTO" || true
        fi
      fi
    fi
  fi

  local init_target
  init_target=$(upm_evaluate_system_state "$current_target")
  if [ "$init_target" != "none" ]; then
    upm_apply_system_state "$init_target" "$is_dry_run"
    current_target="$init_target"
  fi

  local bl_path
  _get_backlight_path
  bl_path="$SYS_PATH_BACKLIGHT"
  if [ -n "$bl_path" ] && command -v inotifywait >/dev/null 2>&1; then
    inotifywait -m -e modify "$bl_path/bl_power" \
      > "$BATT_FIFO_PATH" 2>/dev/null &
    BATT_INOTIFY_PID=$!
  fi

  local udev_args=(monitor --kernel --subsystem-match=power_supply
    --subsystem-match=drm)
  if [ "$UPM_ENABLE_KERNEL_MON" != "false" ]; then
    udev_args+=(--subsystem-match=upm_mon)
  fi
  (
    udev_child=""
    trap 'kill "$udev_child" 2>/dev/null || true; exit 0' SIGTERM SIGINT
    stdbuf -oL udevadm "${udev_args[@]}" > "$BATT_FIFO_PATH" 2>/dev/null &
    udev_child=$!
    wait "$udev_child" 2>/dev/null || true
    if [ -n "${BATT_INOTIFY_PID:-}" ]; then
      kill "$BATT_INOTIFY_PID" 2>/dev/null || true
    fi
  ) &
  BATT_UDEV_PID=$!

  while read -r line; do
    if [[ "$line" == *"(upm_mon)"* ]]; then
      if [[ "$line" == *" change "* ]]; then
        upm_handle_voltage_sag_alert "$is_dry_run"
      elif [[ "$line" == *" remove "* ]]; then
        log_msg "WARN" "upm_mon removed; degrading to userspace."
        UPM_MON_ACTIVE="false"
      elif [[ "$line" == *" add "* ]]; then
        log_msg "INFO" "upm_mon hot-added; run 'upm restart' to attach."
      fi
      continue
    fi

    upm_read_hardware_sensors
    upm_check_and_fire_battery_hooks "$is_dry_run"

    local new_target
    new_target=$(upm_evaluate_system_state "$current_target")

    if [ "$new_target" != "none" ]; then
      upm_apply_system_state "$new_target" "$is_dry_run"
      current_target="$new_target"
    fi
  done < "$BATT_FIFO_PATH"

  log_msg "ERROR" "Battery monitor loop unexpectedly closed (EOF). Exiting..."
  exit 1
}


################################################################################
# 7. CLI & Main Entrypoint
################################################################################


# ==============================================================================
# _atomic_write_flag
#
# Atomically writes a value to a flag file using write+rename.
#
# Arguments:
#   $1 - file: Target file path.
#   $2 - value: Value to write.
# Outputs:
#   Logs error if the write fails.
# Returns:
#   0 on success.
# ==============================================================================
_atomic_write_flag() {
  local file="$1"
  local value="$2"
  local tmp="${file}.tmp.$$"
  if ! { printf '%s\n' "$value" > "$tmp" \
    && mv -f "$tmp" "$file"; }; then
    log_msg "ERROR" "Failed to write flag: $file"
    rm -f "$tmp" 2>/dev/null || true
  fi
}

# ==============================================================================
# _run_hook
#
# Executes a hook script with safety checks and timeout.
#
# Arguments:
#   $1 - hook_path: Path to the hook script.
# Outputs:
#   Logs debug/warn messages for missing or non-executable hooks.
# Returns:
#   0 on success.
# ==============================================================================
_run_hook() {
  local hook_path="$1"
  if [[ ! -f "$hook_path" ]]; then
    log_msg "DEBUG" "Hook not found, skipping: $hook_path"
    return 0
  fi
  if [[ ! -x "$hook_path" ]]; then
    log_msg "WARN" "Hook not executable: $hook_path"
    return 0
  fi
  timeout 30 bash "$hook_path" &
}

# ==============================================================================
# _ensure_upm_state_dir
#
# Ensures that the UPM state directory exists.
#
# Globals:
#   None
# Arguments:
#   None
# Outputs:
#   None
# Returns:
#   0 on success.
# ==============================================================================
_ensure_upm_state_dir() {
  # Intent: Best-effort dir creation; continue even if read-only.
  if ! mkdir -p "$DIR_PATH_UPM_STATE" 2>/dev/null; then
    log_msg "ERROR" "Failed to create state directory: $DIR_PATH_UPM_STATE"
  fi
}

# ==============================================================================
# _upm_handle_manual_override
#
# Checks if an action is manual and handles low battery breakthrough.
#
# Globals:
#   SYS_PATH_BATT
# Arguments:
#   $1 - is_auto: "auto" or "manual"
#   $2 - cmd_type: "power" or "bright"
# Outputs:
#   Logs warning if breakthrough occurs.
# Returns:
#   0 on success.
# ==============================================================================
_upm_handle_manual_override() {
  local is_auto="$1"
  local cmd_type="$2"
  if [[ "$is_auto" == "$UPM_INVOKE_MANUAL" ]]; then
    local batt_cap is_charging status batt_path
    _get_batt_path
    batt_path="$SYS_PATH_BATT"
    if [[ -n "$batt_path" && -f "$batt_path/capacity" ]]; then
      batt_cap=$(cat "$batt_path/capacity" 2>/dev/null || true)
      [[ "$batt_cap" =~ ^[0-9]+$ ]] || batt_cap="$UPM_BATT_CAP_FULL"
      status=$(cat "$batt_path/status" 2>/dev/null || true)
      [ -n "$status" ] || status="$UPM_BATT_STATE_DISCHARGING"
    else
      batt_cap="$UPM_BATT_CAP_FULL"
      status="$UPM_BATT_STATE_DISCHARGING"
    fi
    is_charging="false"
    if [[ "$status" == "$UPM_BATT_STATE_CHARGING" \
       || "$status" == "$UPM_BATT_STATE_FULL" ]]; then
      is_charging="true"
    fi
    if [[ "$batt_cap" -le "$UPM_BATT_CAP_LOW" \
       && "$is_charging" == "false" ]]; then
      log_msg "WARN" "Emergency breakthrough: manual $cmd_type override."
      _ensure_upm_state_dir
      if ! touch "$FILE_PATH_LOW_BATT_BREAKTHROUGH" 2>/dev/null; then
        log_msg "ERROR" "Failed to create low_battery_breakthrough flag"
      fi
    fi
  fi
}

# ==============================================================================
# upm_cmd_power
#
# Sets CPU power mode (powersave or balance).
#
# Globals:
#   DIR_PATH_CPU_POLICY
#   HOOK_FREQ_POWERSAVE, HOOK_FREQ_RESTORE
# Arguments:
#   $1 - target: 'powersave' or 'balance'.
#   $2 - is_auto: 'auto' or 'manual' (default: 'manual').
# Outputs:
#   None
# Returns:
#   0 on success.
# ==============================================================================
upm_cmd_power() {
  local target="${1:-}"
  local is_auto="${2:-$UPM_INVOKE_MANUAL}"
  local flag_file="$FILE_PATH_POWER_MANUAL_OVERRIDE"
  local hw_max
  if [[ "$target" == "$UPM_MODE_POWERSAVE" ]]; then
    _ensure_upm_state_dir
    log_msg "INFO" "Setting CPU power mode to powersave (1.5GHz)"
    # Best effort sysfs writes.
    if ! { printf '%s\n' "$UPM_CPU_FREQ_POWERSAVE" \
      > "$DIR_PATH_CPU_POLICY/scaling_max_freq"; } 2>/dev/null; then
      log_msg "ERROR" "Failed to set powersave scaling_max_freq"
    fi
    if [[ "$is_auto" == "$UPM_INVOKE_MANUAL" ]]; then
      _atomic_write_flag "$flag_file" "$UPM_MODE_POWERSAVE"
    fi
    _run_hook "$HOOK_FREQ_POWERSAVE"
  elif [[ "$target" == "$UPM_MODE_BALANCE" ]]; then
    _upm_handle_manual_override "$is_auto" "power"
    _ensure_upm_state_dir
    log_msg "INFO" "Setting CPU power mode to balance (2.4GHz)"
    hw_max=$(cat "$DIR_PATH_CPU_POLICY/cpuinfo_max_freq" 2>/dev/null) || true
    [[ -n "$hw_max" ]] || hw_max="$UPM_CPU_FREQ_MAX"
    # Best effort sysfs writes.
    if ! { printf '%s\n' "$hw_max" \
      > "$DIR_PATH_CPU_POLICY/scaling_max_freq"; } 2>/dev/null; then
      log_msg "ERROR" "Failed to set balance scaling_max_freq"
    fi
    if ! { printf '%s\n' "$UPM_GOV_ONDEMAND" \
      > "$DIR_PATH_CPU_POLICY/scaling_governor"; } 2>/dev/null; then
      log_msg "ERROR" "Failed to set scaling_governor to ondemand"
    fi
    if [[ "$is_auto" == "$UPM_INVOKE_MANUAL" ]]; then
      _atomic_write_flag "$flag_file" "$UPM_MODE_BALANCE"
    fi
    _run_hook "$HOOK_FREQ_RESTORE"
  else
    log_msg "ERROR" "Invalid power mode: $target. Use 'powersave' or 'balance'."
    return 1
  fi
}

# ==============================================================================
# upm_cmd_bright
#
# Sets screen brightness.
#
# Globals:
#   SYS_PATH_BACKLIGHT
# Arguments:
#   $1 - target: 1-9, up, or down.
#   $2 - is_auto: 'auto' or 'manual' (default: 'manual').
# Outputs:
#   None
# Returns:
#   0 on success.
# ==============================================================================
upm_cmd_bright() {
  local target="${1:-}"
  local is_auto="${2:-$UPM_INVOKE_MANUAL}"
  local flag_file="$FILE_PATH_BRIGHT_MANUAL_OVERRIDE"
  local bl_path max_b cur_b new_b
  _get_backlight_path
  bl_path="$SYS_PATH_BACKLIGHT"
  if [[ -z "$bl_path" ]]; then
    log_msg "ERROR" "Backlight path not found."
    return 1
  fi
  max_b=$(cat "$bl_path/max_brightness" 2>/dev/null || true)
  [ -n "$max_b" ] || max_b="9"
  cur_b=$(_get_current_brightness)
  new_b="$cur_b"

  if [[ "$target" == "up" ]]; then
    new_b=$((cur_b + 1))
  elif [[ "$target" == "down" ]]; then
    new_b=$((cur_b - 1))
  elif [[ "$target" =~ ^[1-9]$ ]]; then
    new_b="$target"
  else
    log_msg "ERROR" "Invalid brightness: $target. Use 1-9, up, or down."
    return 1
  fi

  if [[ "$new_b" -gt "$max_b" ]]; then
    new_b="$max_b"
    log_msg "INFO" "Brightness clamped to maximum ($max_b)"
  elif [[ "$new_b" -lt 1 ]]; then
    new_b=1
    log_msg "INFO" "Brightness clamped to minimum (1)"
  fi

  if [[ "$new_b" -gt "$UPM_BRIGHTNESS_LOW_BATT" ]]; then
    _upm_handle_manual_override "$is_auto" "bright"
  fi
  _ensure_upm_state_dir

  log_msg "INFO" "Setting brightness to $new_b"
  # Best effort sysfs writes.
  if ! { printf '%s\n' "$new_b" > "$bl_path/brightness"; } 2>/dev/null; then
    log_msg "ERROR" "Failed to apply brightness to $bl_path/brightness"
  fi
  if [[ "$is_auto" == "$UPM_INVOKE_MANUAL" ]]; then
    _atomic_write_flag "$flag_file" "$new_b"
  fi
}

# ==============================================================================
# print_help
#
# Prints the help message showing usage and available commands.
#
# Globals:
#   None
# Arguments:
#   None
# Outputs:
#   Writes help text to stdout.
# Returns:
#   0 on success.
# ==============================================================================
print_help() {

  upm_version
  echo ""
  echo "Usage: upm <command> [args]"
  echo ""
  echo "Service Management Commands:"
  echo "  enable                  Enable auto-start on boot."
  echo "  disable                 Stop and disable auto-start."
  echo "  start                   Start background monitoring."
  echo "  stop                    Stop background monitoring."
  echo "  restart                 Restart background monitoring."
  echo "  power [powersave|balance] Set CPU power mode."
  echo "  bright [1-9|up|down]      Adjust screen brightness."
  echo ""
  echo "Device Control Commands:"
  echo "  device_sleep_or_resume  Toggle deep sleep state (FB and Backlight)."
  echo "  backlight_flash         Flash backlight for warning."
  echo ""
  echo "Configuration Commands:"
  echo "  time <seconds>          Set long-press trigger time."
  echo "  enable_debug_msg        Enable debug output in logs."
  echo "  disable_debug_msg       Disable debug output in logs."
  echo "  reset_kernel_mon        Reset upm_mon closed-loop state."
  echo "  status                  Display configuration and status."
  echo "  version                 Print version."
  echo ""
  echo "Testing Commands:"
  echo "  monitor_power_key       Run power key monitor in foreground."
  echo "  dry_run_monitor_power_key Run safely without shutdown."
  echo "  monitor_battery         Run battery monitor in foreground."
  echo "  dry_run_monitor_battery Run safely without shutdown."
  echo "  flash_test              Flash backlight for warning."
  echo ""
}

# ==============================================================================
# main
#
# Main entry point for the script.
#
# Globals:
#   FILE_PATH_CONF
#   UPM_LONG_PRESS_SEC
# Arguments:
#   $@ - All arguments passed to the script.
# Outputs:
#   Depends on the command executed.
# Returns:
#   0 on success.
# ==============================================================================
main() {
  # Load Configuration
  UPM_LONG_PRESS_SEC=10
  UPM_BATT_STATE_DEBOUNCE_SEC=5
  UPM_ENABLE_KERNEL_MON="auto"
  if [ -f "$FILE_PATH_CONF" ]; then
    # shellcheck disable=SC1090
    source "$FILE_PATH_CONF"

    # Backward compatibility for old configs
    UPM_ENABLE_DEBUG="${UPM_ENABLE_DEBUG:-${ENABLE_DEBUG:-}}"
    UPM_LONG_PRESS_SEC="${UPM_LONG_PRESS_SEC:-${LONG_PRESS_SEC:-}}"
    local old_db="${BATT_STATE_DEBOUNCE_SEC:-}"
    UPM_BATT_STATE_DEBOUNCE_SEC="${UPM_BATT_STATE_DEBOUNCE_SEC:-$old_db}"
  fi

  if ! [[ "$UPM_LONG_PRESS_SEC" =~ ^[0-9]+$ ]]; then
    UPM_LONG_PRESS_SEC=10
  elif [ "$UPM_LONG_PRESS_SEC" -lt 10 ]; then
    UPM_LONG_PRESS_SEC=10
  elif [ "$UPM_LONG_PRESS_SEC" -gt 30 ]; then
    UPM_LONG_PRESS_SEC=30
  fi

  if ! [[ "$UPM_BATT_STATE_DEBOUNCE_SEC" =~ ^[0-9]+$ ]]; then
    UPM_BATT_STATE_DEBOUNCE_SEC=5
  elif [ "$UPM_BATT_STATE_DEBOUNCE_SEC" -lt 1 ] || \
       [ "$UPM_BATT_STATE_DEBOUNCE_SEC" -gt 60 ]; then
    UPM_BATT_STATE_DEBOUNCE_SEC=5
  fi

  case "$UPM_ENABLE_KERNEL_MON" in
    auto|true|false) ;;
    *) UPM_ENABLE_KERNEL_MON="auto" ;;
  esac

  case "${1:-}" in
    enable) check_root; upm_enable ;;
    disable) check_root; upm_disable ;;
    start) check_root; upm_start ;;
    stop) check_root; upm_stop ;;
    restart) check_root; upm_restart ;;
    device_sleep_or_resume) check_root; upm_device_sleep_or_resume ;;
    backlight_flash) check_root; upm_backlight_flash ;;
    flash_test) check_root; upm_backlight_flash ;;
    enable_debug_msg) check_root; upm_enable_debug_msg ;;
    disable_debug_msg) check_root; upm_disable_debug_msg ;;
    reset_kernel_mon) check_root; upm_reset_kernel_mon ;;
    time)
      check_root
      if [ -z "${2:-}" ]; then
        log_msg "ERROR" "Missing time parameter. Usage: upm time <seconds>"
      else
        upm_set_time "$2"
      fi
      ;;
    status) upm_status ;;
    version) upm_version ;;
    monitor_power_key) check_root; upm_monitor_power_key false ;;
    dry_run_monitor_power_key) check_root; upm_monitor_power_key true ;;
    monitor_battery) check_root; upm_monitor_battery false ;;
    dry_run_monitor_battery) check_root; upm_monitor_battery true ;;
    power) check_root; upm_cmd_power "${2:-}" ;;
    bright) check_root; upm_cmd_bright "${2:-}" ;;
    test_logic)
      if [ -z "${5:-}" ]; then
        echo "Usage: upm test_logic <bl_power> <has_ext> <batt_cap>" \
          "<is_charging>"
        exit 1
      fi
      upm_decide_target_state "$2" "$3" "$4" "$5"
      ;;
    *) print_help ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
