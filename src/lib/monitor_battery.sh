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
