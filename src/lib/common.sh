# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
# shellcheck disable=SC2034
if [ -n "${_UPM_LIB_COMMON_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_COMMON_LOADED=1

# --- 1. Configuration and Paths ---
readonly FILE_PATH_CONF="${UPM_CONF_FILE:-/etc/upm/upm.conf}"
readonly FILE_PATH_VERSION="${UPM_VERSION_FILE:-/opt/upm/upm.version}"
readonly SERVICE_POWER="upm_power_key_monitor.service"
readonly SERVICE_BATT="upm_batt_monitor.service"
readonly SERVICE_TRAY="upm-tray.service"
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
readonly FILE_PATH_PROFILES="${UPM_PROFILES_FILE:-/etc/upm/profiles.conf}"
readonly FILE_PATH_ACTIVE_MODE="${DIR_PATH_UPM_STATE}/active_mode"
readonly FILE_PATH_EXT_SLEEP="${DIR_PATH_RUN}/ext_display_sleep"
readonly FILE_PATH_RUNTIME_STATE="${DIR_PATH_RUN}/runtime_state"
readonly FILE_PATH_MODE_RELOAD="${DIR_PATH_RUN}/mode_reload"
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
BATT_RUN_INOTIFY_PID=""
BATT_FIFO_PATH=""

SYS_PATH_BACKLIGHT=""
SYS_PATH_FB0=""
SYS_PATH_BATT=""

UPM_ENABLE_DEBUG="${UPM_ENABLE_DEBUG:-false}"
UPM_LONG_PRESS_SEC="${UPM_LONG_PRESS_SEC:-10}"
UPM_BATT_STATE_DEBOUNCE_SEC="${UPM_BATT_STATE_DEBOUNCE_SEC:-5}"
UPM_ENABLE_KERNEL_MON="${UPM_ENABLE_KERNEL_MON:-auto}"
UPM_BATT_CAP_LOW="${UPM_BATT_CAP_LOW:-30}"
UPM_ULTRA_ENTER_DISCHARGE_PCT="${UPM_ULTRA_ENTER_DISCHARGE_PCT:-10}"
UPM_ULTRA_ENTER_CHARGE_PCT="${UPM_ULTRA_ENTER_CHARGE_PCT:-4}"
UPM_ULTRA_EXIT_CHARGE_PCT="${UPM_ULTRA_EXIT_CHARGE_PCT:-6}"
UPM_ULTRA_CORES="${UPM_ULTRA_CORES:-1}"
UPM_ULTRA_FREQ="${UPM_ULTRA_FREQ:-1500000}"
UPM_ULTRA_BRIGHT="${UPM_ULTRA_BRIGHT:-2}"
UPM_UI_LANG="${UPM_UI_LANG:-auto}"
UPM_MON_ACTIVE="false"
KMON_STATE_MARKED_RUNNING="false"
LAST_UPM_MON_ALERTS="0"
BATT_CLEAN_EXIT="false"
BATT_IS_DRY_RUN="false"
LAST_BATT_LEVEL=""
LAST_IS_CHARGING=""
LAST_BL_POWER=""
LAST_LAYER2_LOW_NOTIFIED="false"
HW_BL_POWER="0"
HW_HAS_EXT="false"
HW_BATT_CAP="100"
HW_IS_CHARGING="false"
HW_ULTRA_ACTIVE="false"
HW_LOCKED_MODE="auto"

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
# _upm_find_active_user
#
# Prints the username of the first active non-root logind session.
#
# Globals:
#   UPM_DISABLE_LOGINCTL
# Arguments:
#   None
# Outputs:
#   Writes active username to stdout if found.
# Returns:
#   0 on success.
# ==============================================================================
_upm_find_active_user() {
  [ "${UPM_DISABLE_LOGINCTL:-false}" = "true" ] && return 0
  command -v loginctl >/dev/null 2>&1 || return 0
  local sid sstate suser
  while read -r sid _ suser _; do
    [ -z "${sid:-}" ] && continue
    [ -z "${suser:-}" ] || [ "$suser" = "root" ] && continue
    sstate=$(loginctl show-session "$sid" -p State --value \
      2>/dev/null || true)
    if [ "$sstate" = "active" ]; then
      printf '%s\n' "$suser"
      return 0
    fi
  done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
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
  user=$(_upm_find_active_user || true)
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
  local dir tmp
  dir="$(dirname "$file")"
  mkdir -p "$dir" 2>/dev/null || true
  tmp="${file}.tmp.${BASHPID:-$$}"
  if ! { printf '%s\n' "$value" > "$tmp" \
    && chmod 0644 "$tmp" \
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
