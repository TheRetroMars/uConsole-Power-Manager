# shellcheck shell=bash
# shellcheck source-path=SCRIPTDIR
# shellcheck disable=SC2034
if [ -n "${_UPM_LIB_PROFILES_LOADED:-}" ]; then
  return 0
fi
readonly _UPM_LIB_PROFILES_LOADED=1

if [ -z "${UPM_LIB_DIR:-}" ]; then
  _UPM_LIB_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
  UPM_LIB_DIR="$(cd "$(dirname "$_UPM_LIB_SELF")" && pwd)"
fi
# shellcheck source=common.sh
source "${UPM_LIB_DIR}/common.sh"

readonly UPM_VALID_CORES="1 2 4"
readonly UPM_VALID_FREQS="1500000 1700000 2000000 2200000 2400000"

UPM_KV_KEY=""
UPM_KV_VAL=""

UPM_PROFILE_AC_CORES="4"
UPM_PROFILE_AC_FREQ="2400000"
UPM_PROFILE_AC_BRIGHT="5"
UPM_PROFILE_NORMAL_CORES="4"
UPM_PROFILE_NORMAL_FREQ="2400000"
UPM_PROFILE_NORMAL_BRIGHT="5"
UPM_PROFILE_POWERSAVE_CORES="2"
UPM_PROFILE_POWERSAVE_FREQ="1500000"
UPM_PROFILE_POWERSAVE_BRIGHT="2"
UPM_PROFILE_CUSTOM_CORES="4"
UPM_PROFILE_CUSTOM_FREQ="2400000"
UPM_PROFILE_CUSTOM_BRIGHT="5"

# ==============================================================================
# _upm_read_kv_line
#
# Parses a pure key=value line without sourcing or executing shell syntax.
# ==============================================================================
_upm_read_kv_line() {
  local raw="$1"
  UPM_KV_KEY=""
  UPM_KV_VAL=""

  raw="${raw%$'\r'}"
  raw="${raw%%#*}"
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  [ -n "$raw" ] || return 1
  [[ "$raw" == *=* ]] || return 1

  local key="${raw%%=*}"
  local val="${raw#*=}"
  key="${key%"${key##*[![:space:]]}"}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"

  if [[ "$val" == \"*\" && ${#val} -ge 2 ]]; then
    val="${val:1:${#val}-2}"
  elif [[ "$val" == \'*\' && ${#val} -ge 2 ]]; then
    val="${val:1:${#val}-2}"
  fi

  [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  UPM_KV_KEY="$key"
  UPM_KV_VAL="$val"
  return 0
}

# ==============================================================================
# _upm_reset_profile_defaults
#
# Resets all or one profile's in-memory settings to factory defaults.
# ==============================================================================
_upm_reset_profile_defaults() {
  local target="${1:-all}"
  case "$target" in
    all|ac)
      UPM_PROFILE_AC_CORES="4"
      UPM_PROFILE_AC_FREQ="2400000"
      UPM_PROFILE_AC_BRIGHT="5"
      ;;
  esac
  case "$target" in
    all|normal)
      UPM_PROFILE_NORMAL_CORES="4"
      UPM_PROFILE_NORMAL_FREQ="2400000"
      UPM_PROFILE_NORMAL_BRIGHT="5"
      ;;
  esac
  case "$target" in
    all|powersave)
      UPM_PROFILE_POWERSAVE_CORES="2"
      UPM_PROFILE_POWERSAVE_FREQ="1500000"
      UPM_PROFILE_POWERSAVE_BRIGHT="2"
      ;;
  esac
  case "$target" in
    all|custom)
      UPM_PROFILE_CUSTOM_CORES="4"
      UPM_PROFILE_CUSTOM_FREQ="2400000"
      UPM_PROFILE_CUSTOM_BRIGHT="5"
      ;;
  esac
}

# ==============================================================================
# _upm_load_profiles
#
# Safely loads /etc/upm/profiles.conf via pure key=value whitelist parsing.
# Produces zero stdout output so upm-menu.sh XML is never polluted.
# ==============================================================================
_upm_load_profiles() {
  _upm_reset_profile_defaults "all"
  [ -r "$FILE_PATH_PROFILES" ] || return 0

  local line
  while IFS= read -r line || [ -n "${line:-}" ]; do
    _upm_read_kv_line "$line" || continue
    case "$UPM_KV_KEY" in
      UPM_PROFILE_AC_CORES)
        case "$UPM_KV_VAL" in 1|2|4) UPM_PROFILE_AC_CORES="$UPM_KV_VAL" ;; esac
        ;;
      UPM_PROFILE_NORMAL_CORES)
        case "$UPM_KV_VAL" in
          1|2|4) UPM_PROFILE_NORMAL_CORES="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_POWERSAVE_CORES)
        case "$UPM_KV_VAL" in
          1|2|4) UPM_PROFILE_POWERSAVE_CORES="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_CUSTOM_CORES)
        case "$UPM_KV_VAL" in
          1|2|4) UPM_PROFILE_CUSTOM_CORES="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_AC_FREQ)
        case "$UPM_KV_VAL" in
          1500000|1700000|2000000|2200000|2400000)
            UPM_PROFILE_AC_FREQ="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_NORMAL_FREQ)
        case "$UPM_KV_VAL" in
          1500000|1700000|2000000|2200000|2400000)
            UPM_PROFILE_NORMAL_FREQ="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_POWERSAVE_FREQ)
        case "$UPM_KV_VAL" in
          1500000|1700000|2000000|2200000|2400000)
            UPM_PROFILE_POWERSAVE_FREQ="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_CUSTOM_FREQ)
        case "$UPM_KV_VAL" in
          1500000|1700000|2000000|2200000|2400000)
            UPM_PROFILE_CUSTOM_FREQ="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_AC_BRIGHT)
        case "$UPM_KV_VAL" in
          [2-9]) UPM_PROFILE_AC_BRIGHT="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_NORMAL_BRIGHT)
        case "$UPM_KV_VAL" in
          [2-9]) UPM_PROFILE_NORMAL_BRIGHT="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_POWERSAVE_BRIGHT)
        case "$UPM_KV_VAL" in
          [2-9]) UPM_PROFILE_POWERSAVE_BRIGHT="$UPM_KV_VAL" ;;
        esac
        ;;
      UPM_PROFILE_CUSTOM_BRIGHT)
        case "$UPM_KV_VAL" in
          [2-9]) UPM_PROFILE_CUSTOM_BRIGHT="$UPM_KV_VAL" ;;
        esac
        ;;
    esac
  done < "$FILE_PATH_PROFILES"
}

# ==============================================================================
# _upm_save_profiles
#
# Atomically writes all 12 profile keys to FILE_PATH_PROFILES (mode 0644).
# ==============================================================================
_upm_save_profiles() {
  local dir tmp
  dir="$(dirname "$FILE_PATH_PROFILES")"
  if ! mkdir -p "$dir" 2>/dev/null; then
    log_msg "ERROR" "Failed to create profile dir: $dir"
    return 1
  fi
  tmp="${FILE_PATH_PROFILES}.tmp.${BASHPID:-$$}"
  if ! {
    cat > "$tmp" << EOF
UPM_PROFILE_AC_CORES=${UPM_PROFILE_AC_CORES}
UPM_PROFILE_AC_FREQ=${UPM_PROFILE_AC_FREQ}
UPM_PROFILE_AC_BRIGHT=${UPM_PROFILE_AC_BRIGHT}
UPM_PROFILE_NORMAL_CORES=${UPM_PROFILE_NORMAL_CORES}
UPM_PROFILE_NORMAL_FREQ=${UPM_PROFILE_NORMAL_FREQ}
UPM_PROFILE_NORMAL_BRIGHT=${UPM_PROFILE_NORMAL_BRIGHT}
UPM_PROFILE_POWERSAVE_CORES=${UPM_PROFILE_POWERSAVE_CORES}
UPM_PROFILE_POWERSAVE_FREQ=${UPM_PROFILE_POWERSAVE_FREQ}
UPM_PROFILE_POWERSAVE_BRIGHT=${UPM_PROFILE_POWERSAVE_BRIGHT}
UPM_PROFILE_CUSTOM_CORES=${UPM_PROFILE_CUSTOM_CORES}
UPM_PROFILE_CUSTOM_FREQ=${UPM_PROFILE_CUSTOM_FREQ}
UPM_PROFILE_CUSTOM_BRIGHT=${UPM_PROFILE_CUSTOM_BRIGHT}
EOF
    chmod 0644 "$tmp" && mv -f "$tmp" "$FILE_PATH_PROFILES"
  }; then
    log_msg "ERROR" "Failed to save profiles: $FILE_PATH_PROFILES"
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  return 0
}
