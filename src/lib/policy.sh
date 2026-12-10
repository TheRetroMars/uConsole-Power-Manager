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
