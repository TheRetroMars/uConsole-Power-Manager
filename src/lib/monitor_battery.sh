# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
if [ -n "${_UPM_LIB_MONITOR_BATTERY_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_MONITOR_BATTERY_LOADED=1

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
# shellcheck source=kernel_mon.sh
source "${UPM_LIB_DIR}/kernel_mon.sh"
# shellcheck source=commands.sh
source "${UPM_LIB_DIR}/commands.sh"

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
  if [ -n "${BATT_RUN_INOTIFY_PID:-}" ]; then
    kill "$BATT_RUN_INOTIFY_PID" 2>/dev/null || true
  fi
  if [ "${BATT_IS_DRY_RUN:-false}" != "true" ]; then
    systemctl set-property --runtime user.slice \
      AllowedCPUs=0-3 2>/dev/null || true
  fi
  rm -f "$FILE_PATH_BATTERY_LOCK" || true
  if [ -n "${BATT_FIFO_PATH:-}" ]; then
    rm -f "$BATT_FIFO_PATH" || true
  fi
  log_msg "INFO" "Battery monitor cleanup complete."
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
  local hook_script

  if [[ -n "$LAST_IS_CHARGING" \
     && "$HW_IS_CHARGING" != "$LAST_IS_CHARGING" ]]; then
    log_msg "DEBUG" \
      "[Eval] Charging changed: $LAST_IS_CHARGING -> $HW_IS_CHARGING"
  fi
  LAST_IS_CHARGING="$HW_IS_CHARGING"

  if [[ "$HW_IS_CHARGING" == "true" \
     || "$HW_BATT_CAP" -gt "$UPM_BATT_CAP_LOW" \
     || "$HW_LOCKED_MODE" == "auto" ]]; then
    LAST_LAYER2_LOW_NOTIFIED="false"
  elif [[ "$HW_BATT_CAP" -ge "$UPM_ULTRA_ENTER_DISCHARGE_PCT" \
     && "$LAST_LAYER2_LOW_NOTIFIED" != "true" ]]; then
    LAST_LAYER2_LOW_NOTIFIED="true"
    if [[ "$is_dry_run" == true ]]; then
      log_msg "WARN" "(DRY RUN) Layer 2 low-battery notice ($HW_LOCKED_MODE)."
    else
      upm_notify_user \
        "Low battery (${HW_BATT_CAP}%): manual mode ($HW_LOCKED_MODE) active."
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
# _upm_sync_monitor_state
#
# Refreshes HW_LOCKED_MODE from active_mode and (non-dry-run) HW_ULTRA_ACTIVE
# from runtime_state.
# ==============================================================================
_upm_sync_monitor_state() {
  local is_dry_run="${1:-false}"
  HW_LOCKED_MODE=$(_upm_read_active_mode)

  if [[ "$is_dry_run" != true ]]; then
    HW_ULTRA_ACTIVE="false"
    if [ -r "$FILE_PATH_RUNTIME_STATE" ]; then
      local line
      while IFS= read -r line || [ -n "${line:-}" ]; do
        _upm_read_kv_line "$line" || continue
        if [ "$UPM_KV_KEY" = "ULTRA_ACTIVE" ] \
           && [ "$UPM_KV_VAL" = "true" ]; then
          HW_ULTRA_ACTIVE="true"
        fi
      done < "$FILE_PATH_RUNTIME_STATE"
    fi
  fi
}

# ==============================================================================
# upm_apply_system_state
#
# Applies target profile either synchronously (0s) or via debounced subshell.
# ==============================================================================
upm_apply_system_state() {
  local target="$1"
  local is_dry_run="$2"
  local immediate="${3:-false}"
  local monitor_pid="$$"

  upm_kill_timer_safely

  if [[ "$target" == "ultra" || "$immediate" == "true" ]]; then
    if [[ "$is_dry_run" == true ]]; then
      log_msg "WARN" "(DRY RUN) Applying state immediately: $target"
      if [[ "$target" == "ultra" ]]; then
        HW_ULTRA_ACTIVE="true"
      else
        HW_ULTRA_ACTIVE="false"
      fi
      return 0
    fi
    _upm_apply_profile "$target" || true
    if [[ "$target" == "ultra" ]]; then
      HW_ULTRA_ACTIVE="true"
    else
      HW_ULTRA_ACTIVE="false"
    fi
    return 0
  fi

  (
    local sleep_pid=""
    trap '
      if [ -n "${sleep_pid:-}" ]; then
        kill "$sleep_pid" 2>/dev/null || true
      fi
      exit 0
    ' SIGTERM SIGINT
    local d_sec="$UPM_BATT_STATE_DEBOUNCE_SEC"
    log_msg "INFO" \
      "[Debounce] Delaying state ($target) for ${d_sec}s..."
    sleep "$d_sec" &
    sleep_pid=$!
    wait "$sleep_pid" 2>/dev/null || true
    if ! kill -0 "$monitor_pid" 2>/dev/null; then
      log_msg "DEBUG" "[Debounce] Parent gone. Aborting."
      exit 0
    fi
    log_msg "DEBUG" "[Debounce] Delay completed. Applying state."

    if [[ "$is_dry_run" == true ]]; then
      log_msg "WARN" "(DRY RUN) Applying profile state: $target"
      upm_notify_user "(DRY RUN) Profile mode: $target"
      exit 0
    fi

    _upm_apply_profile "$target" || true
  ) &
  TIMER_PID=$!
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
  local lock_pid current_target
  BATT_CLEAN_EXIT="false"
  BATT_IS_DRY_RUN="$is_dry_run"
  KMON_STATE_MARKED_RUNNING="false"
  BATT_RUN_INOTIFY_PID=""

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

  current_target=""
  BATT_FIFO_PATH="${DIR_PATH_RUN}/upm_events_$$.fifo"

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

  rm -f "$BATT_FIFO_PATH" 2>/dev/null || true
  if ! mkfifo "$BATT_FIFO_PATH"; then
    log_msg "ERROR" "Failed to create FIFO at $BATT_FIFO_PATH"
    exit 1
  fi

  trap 'upm_batt_cleanup' EXIT
  trap 'BATT_CLEAN_EXIT="true"; exit 0' SIGINT SIGTERM

  _upm_probe_kernel_mon "$is_dry_run"
  upm_read_hardware_sensors
  LAST_BL_POWER="$HW_BL_POWER"
  _upm_sync_monitor_state "$is_dry_run"
  upm_check_and_fire_battery_hooks "$is_dry_run"

  local init_target
  init_target=$(upm_evaluate_system_state "$current_target")
  if [ "$init_target" != "none" ]; then
    upm_apply_system_state "$init_target" "$is_dry_run" "true"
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

  if command -v inotifywait >/dev/null 2>&1; then
    stdbuf -oL inotifywait -m -e close_write,moved_to,delete \
      --include '/(ext_display_sleep|mode_reload)$' \
      --format '%f' "$DIR_PATH_RUN" > "$BATT_FIFO_PATH" 2>/dev/null &
    BATT_RUN_INOTIFY_PID=$!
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
    if [ -n "${BATT_RUN_INOTIFY_PID:-}" ]; then
      kill "$BATT_RUN_INOTIFY_PID" 2>/dev/null || true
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

    local is_reload="false"
    if [[ "$line" == "mode_reload" ]]; then
      is_reload="true"
    fi

    upm_read_hardware_sensors
    _upm_sync_monitor_state "$is_dry_run"
    upm_check_and_fire_battery_hooks "$is_dry_run"

    local is_wake="false"
    if [[ "$LAST_BL_POWER" == "$UPM_BL_POWER_OFF" \
       && "$HW_BL_POWER" != "$UPM_BL_POWER_OFF" ]]; then
      is_wake="true"
    fi

    local calc_tgt
    calc_tgt=$(upm_decide_target_state \
      "$HW_BL_POWER" "$HW_HAS_EXT" "$HW_BATT_CAP" "$HW_IS_CHARGING" \
      "$HW_ULTRA_ACTIVE" "$HW_LOCKED_MODE")

    if [[ "$is_reload" == "true" || "$is_wake" == "true" ]]; then
      upm_apply_system_state "$calc_tgt" "$is_dry_run" "true"
      current_target="$calc_tgt"
    elif [[ "$calc_tgt" != "none" && "$calc_tgt" != "$current_target" ]]; then
      upm_apply_system_state "$calc_tgt" "$is_dry_run" "false"
      current_target="$calc_tgt"
    fi

    LAST_BL_POWER="$HW_BL_POWER"
  done < "$BATT_FIFO_PATH"

  log_msg "ERROR" "Battery monitor loop unexpectedly closed (EOF). Exiting..."
  exit 1
}
