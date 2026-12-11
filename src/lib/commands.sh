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
# shellcheck source=profiles.sh
source "${UPM_LIB_DIR}/profiles.sh"
# shellcheck source=hardware.sh
source "${UPM_LIB_DIR}/hardware.sh"
# shellcheck source=policy.sh
source "${UPM_LIB_DIR}/policy.sh"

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
# _upm_restart_tray_service
#
# Restarts the active desktop user's UPM tray service if installed.
#
# Globals:
#   SERVICE_TRAY
#   DIR_PATH_RUN_USER
# Arguments:
#   None
# Outputs:
#   Writes info or warning messages to stdout.
# Returns:
#   0 on success.
# ==============================================================================
_upm_restart_tray_service() {
  local user="" uid user_home
  user=$(_upm_find_active_user || true)
  [ -n "$user" ] || return 0
  uid=$(id -u "$user" 2>/dev/null || true)
  user_home=$(getent passwd "$user" | cut -d: -f6 || true)
  [ -n "$uid" ] && [ "$uid" != "0" ] || return 0
  [ -n "$user_home" ] \
    && [ -f "$user_home/.config/systemd/user/${SERVICE_TRAY}" ] || return 0
  [ -S "${DIR_PATH_RUN_USER}/${uid}/bus" ] || return 0
  if sudo -u "$user" \
    XDG_RUNTIME_DIR="${DIR_PATH_RUN_USER}/${uid}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=${DIR_PATH_RUN_USER}/${uid}/bus" \
    systemctl --user restart "$SERVICE_TRAY" >/dev/null 2>&1; then
    log_msg "INFO" "Tray service restarted ($user)."
  else
    log_msg "WARN" "Failed to restart $SERVICE_TRAY for $user."
  fi
}

# ==============================================================================
# upm_restart
#
# Restarts the systemd services and the optional user tray service.
#
# Globals:
#   SERVICE_POWER
#   SERVICE_BATT
#   SERVICE_TRAY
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
  _upm_restart_tray_service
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
# _upm_is_batt_daemon_alive
#
# Returns 0 if the battery monitor daemon PID in lock file is alive.
# ==============================================================================
_upm_is_batt_daemon_alive() {
  local pid=""
  if [ -r "$FILE_PATH_BATTERY_LOCK" ]; then
    pid=$(cat "$FILE_PATH_BATTERY_LOCK" 2>/dev/null || true)
  fi
  [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

# ==============================================================================
# _upm_read_active_mode
#
# Reads persisted Layer 2 mode (powersave|custom) or falls back to auto.
# ==============================================================================
_upm_read_active_mode() {
  local val=""
  if [ -r "$FILE_PATH_ACTIVE_MODE" ]; then
    val=$(cat "$FILE_PATH_ACTIVE_MODE" 2>/dev/null || true)
  fi
  case "$val" in
    powersave|custom) printf '%s\n' "$val" ;;
    *) printf 'auto\n' ;;
  esac
}

# ==============================================================================
# _upm_get_effective_mode
#
# Resolves the currently active profile mode (trusting runtime_state only when
# the battery daemon is alive and runtime_state is readable).
# ==============================================================================
_upm_get_effective_mode() {
  if _upm_is_batt_daemon_alive && [ -r "$FILE_PATH_RUNTIME_STATE" ]; then
    local line eff=""
    while IFS= read -r line || [ -n "${line:-}" ]; do
      _upm_read_kv_line "$line" || continue
      if [ "$UPM_KV_KEY" = "EFFECTIVE_MODE" ]; then
        eff="$UPM_KV_VAL"
        break
      fi
    done < "$FILE_PATH_RUNTIME_STATE"
    case "$eff" in
      ac|normal|powersave|custom|ultra)
        printf '%s\n' "$eff"
        return 0
        ;;
    esac
  fi

  upm_read_hardware_sensors
  local locked
  locked=$(_upm_read_active_mode)
  upm_decide_target_state "$HW_BL_POWER" "$HW_HAS_EXT" \
    "$HW_BATT_CAP" "$HW_IS_CHARGING" "false" "$locked"
}

# ==============================================================================
# _upm_notify_or_apply_mode
#
# Single-writer protocol: signals live daemon via atomic mode_reload flag, or
# computes and applies directly when daemon is stopped.
# ==============================================================================
_upm_notify_or_apply_mode() {
  local filter_profile="${1:-}"
  if _upm_is_batt_daemon_alive; then
    _atomic_write_flag "$FILE_PATH_MODE_RELOAD" "1"
    return 0
  fi

  upm_read_hardware_sensors
  local locked eff
  locked=$(_upm_read_active_mode)
  eff=$(upm_decide_target_state "$HW_BL_POWER" "$HW_HAS_EXT" \
    "$HW_BATT_CAP" "$HW_IS_CHARGING" "false" "$locked")
  if [ -z "$filter_profile" ] || [ "$eff" = "$filter_profile" ]; then
    _upm_apply_profile "$eff"
  fi
}

# ==============================================================================
# _upm_update_active_profile_bright
#
# Syncs a manual/hotkey brightness value into the active profile in
# profiles.conf.
# ==============================================================================
_upm_update_active_profile_bright() {
  local mode="$1"
  local new_b="$2"
  _upm_load_profiles
  case "$mode" in
    ac) UPM_PROFILE_AC_BRIGHT="$new_b" ;;
    normal) UPM_PROFILE_NORMAL_BRIGHT="$new_b" ;;
    powersave) UPM_PROFILE_POWERSAVE_BRIGHT="$new_b" ;;
    custom) UPM_PROFILE_CUSTOM_BRIGHT="$new_b" ;;
    *) return 0 ;;
  esac
  _upm_save_profiles
}

# ==============================================================================
# upm_cmd_mode
#
# Sets Layer 2 operating mode (auto, powersave, or custom).
# ==============================================================================
upm_cmd_mode() {
  local target="${1:-}"
  case "$target" in
    auto|powersave|custom) ;;
    *)
      log_msg "ERROR" "Invalid mode: $target. Use auto, powersave, or custom."
      return 1
      ;;
  esac
  _ensure_upm_state_dir
  _atomic_write_flag "$FILE_PATH_ACTIVE_MODE" "$target"
  log_msg "INFO" "Active mode set to $target"
  _upm_notify_or_apply_mode ""
}

# ==============================================================================
# upm_cmd_set_profile
#
# Updates one key (cores|freq|bright) of an editable profile and reloads.
# ==============================================================================
upm_cmd_set_profile() {
  local profile="${1:-}"
  local key="${2:-}"
  local val="${3:-}"

  case "$profile" in
    ac|normal|powersave|custom) ;;
    *)
      log_msg "ERROR" "Invalid profile: $profile"
      return 1
      ;;
  esac
  case "$key:$val" in
    cores:1|cores:2|cores:4) ;;
    freq:1500000|freq:1700000|freq:2000000|freq:2200000|freq:2400000) ;;
    bright:[2-9]) ;;
    *)
      log_msg "ERROR" "Invalid profile setting: $key=$val"
      return 1
      ;;
  esac

  _upm_load_profiles
  case "${profile}:${key}" in
    ac:cores) UPM_PROFILE_AC_CORES="$val" ;;
    ac:freq) UPM_PROFILE_AC_FREQ="$val" ;;
    ac:bright) UPM_PROFILE_AC_BRIGHT="$val" ;;
    normal:cores) UPM_PROFILE_NORMAL_CORES="$val" ;;
    normal:freq) UPM_PROFILE_NORMAL_FREQ="$val" ;;
    normal:bright) UPM_PROFILE_NORMAL_BRIGHT="$val" ;;
    powersave:cores) UPM_PROFILE_POWERSAVE_CORES="$val" ;;
    powersave:freq) UPM_PROFILE_POWERSAVE_FREQ="$val" ;;
    powersave:bright) UPM_PROFILE_POWERSAVE_BRIGHT="$val" ;;
    custom:cores) UPM_PROFILE_CUSTOM_CORES="$val" ;;
    custom:freq) UPM_PROFILE_CUSTOM_FREQ="$val" ;;
    custom:bright) UPM_PROFILE_CUSTOM_BRIGHT="$val" ;;
  esac
  _upm_save_profiles || return 1
  log_msg "INFO" "Updated profile $profile: $key=$val"
  _upm_notify_or_apply_mode "$profile"
}

# ==============================================================================
# upm_cmd_reset_profile
#
# Resets one editable profile to factory defaults and reloads.
# ==============================================================================
upm_cmd_reset_profile() {
  local profile="${1:-}"
  case "$profile" in
    ac|normal|powersave|custom) ;;
    *)
      log_msg "ERROR" "Invalid profile: $profile"
      return 1
      ;;
  esac
  _upm_load_profiles
  _upm_reset_profile_defaults "$profile"
  _upm_save_profiles || return 1
  log_msg "INFO" "Reset profile $profile to factory defaults"
  _upm_notify_or_apply_mode "$profile"
}

# ==============================================================================
# upm_cmd_power
#
# Backward-compatible power command redirecting to upm_cmd_mode.
# ==============================================================================
upm_cmd_power() {
  local target="${1:-}"
  case "$target" in
    powersave)
      upm_cmd_mode "powersave"
      ;;
    balance|normal)
      upm_cmd_mode "auto"
      ;;
    *)
      log_msg "ERROR" \
        "Invalid power mode: $target. Use powersave, balance, or normal."
      return 1
      ;;
  esac
}

# ==============================================================================
# upm_cmd_bright
#
# Sets screen brightness manually and syncs into the active profile.
# Rejects writes when Layer 3 ultra-powersave is active.
# ==============================================================================
upm_cmd_bright() {
  local target="${1:-}"
  local eff_mode
  eff_mode=$(_upm_get_effective_mode)
  if [[ "$eff_mode" == "ultra" ]]; then
    log_msg "WARN" "Brightness locked in ultra-powersave mode."
    return 1
  fi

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
  elif [[ "$target" =~ ^[2-9]$ ]]; then
    new_b="$target"
  else
    log_msg "ERROR" "Invalid brightness: $target. Use 2-9, up, or down."
    return 1
  fi

  if [[ "$new_b" -gt "$max_b" ]]; then
    new_b="$max_b"
    log_msg "INFO" "Brightness clamped to maximum ($max_b)"
  elif [[ "$new_b" -lt 2 ]]; then
    new_b=2
    log_msg "INFO" "Brightness clamped to minimum (2)"
  fi

  _upm_write_brightness "$new_b" || true
  _upm_update_active_profile_bright "$eff_mode" "$new_b" || true
}
