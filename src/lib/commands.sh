# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
if [ -n "${_UPM_LIB_COMMANDS_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_COMMANDS_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"
# shellcheck source=hardware.sh
source "${UPM_LIB_DIR}/hardware.sh"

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
