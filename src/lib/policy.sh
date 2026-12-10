# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
if [ -n "${_UPM_LIB_POLICY_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_POLICY_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"

# ==============================================================================
# upm_decide_target_state
#
# Decides the target power profile mode via 3-layer priority and hysteresis.
#
# Globals:
#   UPM_BATT_CAP_FULL, UPM_BATT_CAP_LOW, UPM_BL_POWER_OFF
#   UPM_ULTRA_ENTER_DISCHARGE_PCT, UPM_ULTRA_ENTER_CHARGE_PCT
#   UPM_ULTRA_EXIT_CHARGE_PCT
# Arguments:
#   bl_power_val: The current backlight power value.
#   has_ext: True if an active external monitor is connected.
#   batt_cap: The current battery capacity percentage.
#   is_charging: True if the battery is charging or full.
#   ultra_active: Optional (default "false"); true if already in ultra mode.
#   locked_mode: Optional (default "auto"); Layer 2 "auto|powersave|custom".
# Outputs:
#   Writes target mode ("ultra", "custom", "ac", "normal", or "powersave").
# Returns:
#   0 on success.
# ==============================================================================
upm_decide_target_state() {
  local bl_power_val="$1"
  local has_ext="$2"
  local batt_cap="$3"
  local is_charging="$4"
  local ultra_active="${5:-false}"
  local locked_mode="${6:-auto}"

  if [[ ! "$batt_cap" =~ ^[0-9]+$ ]]; then
    batt_cap="$UPM_BATT_CAP_FULL"
  else
    batt_cap=$((10#$batt_cap))
  fi

  # Layer 3: Ultra hysteresis (<10% dischg; <4% chg; >=6% exit)
  if [[ "$is_charging" == "false" \
     && "$batt_cap" -lt "$UPM_ULTRA_ENTER_DISCHARGE_PCT" ]]; then
    echo "ultra"
    return 0
  fi
  if [[ "$is_charging" == "true" ]]; then
    if [[ "$batt_cap" -lt "$UPM_ULTRA_ENTER_CHARGE_PCT" ]] \
       || [[ "$ultra_active" == "true" \
          && "$batt_cap" -lt "$UPM_ULTRA_EXIT_CHARGE_PCT" ]]; then
      echo "ultra"
      return 0
    fi
  fi

  # Layer 2: Locked mode (whitelist powersave|custom) overrides Layer 1
  case "$locked_mode" in
    powersave|custom)
      echo "$locked_mode"
      return 0
      ;;
  esac

  # Layer 1: Built-in auto (ac / normal / powersave)
  if [[ "$bl_power_val" == "$UPM_BL_POWER_OFF" \
     && "$has_ext" == "false" ]]; then
    echo "powersave"
    return 0
  fi
  if [[ "$is_charging" == "true" ]]; then
    echo "ac"
    return 0
  fi
  if [[ "$batt_cap" -le "$UPM_BATT_CAP_LOW" ]]; then
    echo "powersave"
    return 0
  fi
  echo "normal"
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
    "$HW_BL_POWER" "$HW_HAS_EXT" "$HW_BATT_CAP" "$HW_IS_CHARGING" \
    "$HW_ULTRA_ACTIVE" "$HW_LOCKED_MODE")

  if [[ "$calc_tgt" != "none" && "$calc_tgt" != "$curr_tgt" ]]; then
    echo "$calc_tgt"
  else
    echo "none"
  fi
}
