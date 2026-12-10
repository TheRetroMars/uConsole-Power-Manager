# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
if [ -n "${_UPM_LIB_MONITOR_POWER_KEY_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_MONITOR_POWER_KEY_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"
# shellcheck source=hardware.sh
source "${UPM_LIB_DIR}/hardware.sh"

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
