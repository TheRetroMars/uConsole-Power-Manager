#!/bin/bash
# CLI tool and core logic for UPM features.
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

_upm_resolve_lib_dir() {
  local cand self_path self_dir
  if [ "$EUID" -ne 0 ] && [ -n "${UPM_LIB_DIR:-}" ] \
     && [ -f "${UPM_LIB_DIR}/common.sh" ]; then
    printf '%s\n' "$UPM_LIB_DIR"
    return 0
  fi
  self_path="$(readlink -f "${BASH_SOURCE[0]}")"
  self_dir="$(cd "$(dirname "$self_path")" && pwd)"
  for cand in "${self_dir}/lib" "/opt/upm/lib"; do
    if [ -f "${cand}/common.sh" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  printf 'ERROR: UPM library directory not found.\n' >&2
  return 1
}

UPM_LIB_DIR="$(_upm_resolve_lib_dir)"
# shellcheck source=lib/common.sh
source "${UPM_LIB_DIR}/common.sh"
# shellcheck source=lib/profiles.sh
source "${UPM_LIB_DIR}/profiles.sh"
# shellcheck source=lib/hardware.sh
source "${UPM_LIB_DIR}/hardware.sh"
# shellcheck source=lib/policy.sh
source "${UPM_LIB_DIR}/policy.sh"
# shellcheck source=lib/kernel_mon.sh
source "${UPM_LIB_DIR}/kernel_mon.sh"
# shellcheck source=lib/commands.sh
source "${UPM_LIB_DIR}/commands.sh"
# shellcheck source=lib/monitor_power_key.sh
source "${UPM_LIB_DIR}/monitor_power_key.sh"
# shellcheck source=lib/monitor_battery.sh
source "${UPM_LIB_DIR}/monitor_battery.sh"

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
  echo "  mode [auto|powersave|custom] Set Layer 2 operating mode."
  echo "  set-profile <p> <k> <v>   Update profile setting."
  echo "  reset-profile <p>         Reset profile to factory defaults."
  echo "  bright [2-9|up|down]      Adjust screen brightness."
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

  if [[ "$UPM_BATT_CAP_LOW" =~ ^[0-9]+$ ]]; then
    UPM_BATT_CAP_LOW=$((10#$UPM_BATT_CAP_LOW))
  else
    UPM_BATT_CAP_LOW=30
  fi
  if [[ "$UPM_ULTRA_ENTER_DISCHARGE_PCT" =~ ^[0-9]+$ ]]; then
    UPM_ULTRA_ENTER_DISCHARGE_PCT=$((10#$UPM_ULTRA_ENTER_DISCHARGE_PCT))
  else
    UPM_ULTRA_ENTER_DISCHARGE_PCT=10
  fi
  if [[ "$UPM_ULTRA_ENTER_CHARGE_PCT" =~ ^[0-9]+$ ]]; then
    UPM_ULTRA_ENTER_CHARGE_PCT=$((10#$UPM_ULTRA_ENTER_CHARGE_PCT))
  else
    UPM_ULTRA_ENTER_CHARGE_PCT=4
  fi
  if [[ "$UPM_ULTRA_EXIT_CHARGE_PCT" =~ ^[0-9]+$ ]]; then
    UPM_ULTRA_EXIT_CHARGE_PCT=$((10#$UPM_ULTRA_EXIT_CHARGE_PCT))
  else
    UPM_ULTRA_EXIT_CHARGE_PCT=6
  fi
  if [ "$UPM_ULTRA_ENTER_CHARGE_PCT" -ge "$UPM_ULTRA_EXIT_CHARGE_PCT" ]; then
    UPM_ULTRA_ENTER_CHARGE_PCT=4
    UPM_ULTRA_EXIT_CHARGE_PCT=6
  fi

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
    mode) check_root; upm_cmd_mode "${2:-}" ;;
    set-profile)
      check_root
      upm_cmd_set_profile "${2:-}" "${3:-}" "${4:-}"
      ;;
    reset-profile) check_root; upm_cmd_reset_profile "${2:-}" ;;
    bright) check_root; upm_cmd_bright "${2:-}" ;;
    test_logic)
      if [ -z "${5:-}" ]; then
        echo "Usage: upm test_logic <bl_power> <has_ext> <batt_cap>" \
          "<is_charging> [ultra_active] [locked_mode]"
        exit 1
      fi
      upm_decide_target_state \
        "$2" "$3" "$4" "$5" "${6:-false}" "${7:-auto}"
      ;;
    *) print_help ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
