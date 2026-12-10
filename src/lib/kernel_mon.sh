# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
# shellcheck disable=SC2034
if [ -n "${_UPM_LIB_KERNEL_MON_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_KERNEL_MON_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"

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
