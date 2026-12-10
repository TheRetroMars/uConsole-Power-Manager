#!/bin/bash
set -euo pipefail
SAFE_PATH="/usr/local/sbin:/usr/local/bin"
SAFE_PATH="${SAFE_PATH}:/usr/sbin:/usr/bin:/sbin:/bin"
readonly SAFE_PATH
export PATH="$SAFE_PATH"
if [ "$EUID" -ne 0 ] && [ -n "${UPM_TEST_BIN:-}" ]; then
  readonly UPM_BIN="$UPM_TEST_BIN"
else
  readonly UPM_BIN="/usr/local/bin/upm"
fi

_exec_upm() {
  if [ "$EUID" -eq 0 ]; then
    exec env -i PATH="$SAFE_PATH" "$UPM_BIN" "$@"
  fi
  exec "$UPM_BIN" "$@"
}

case "${1:-}" in
  mode)
    [ "$#" -eq 2 ] || exit 2
    case "$2" in
      auto|powersave|custom) _exec_upm mode "$2" ;;
      *) exit 2 ;;
    esac
    ;;
  set-profile)
    [ "$#" -eq 4 ] || exit 2
    case "$2" in ac|normal|powersave|custom) ;; *) exit 2 ;; esac
    case "$3:$4" in
      cores:1|cores:2|cores:4) ;;
      freq:1500000|freq:1700000|freq:2000000|freq:2200000|freq:2400000) ;;
      bright:2|bright:3|bright:5|bright:7|bright:9) ;;
      *) exit 2 ;;
    esac
    _exec_upm set-profile "$2" "$3" "$4"
    ;;
  reset-profile)
    [ "$#" -eq 2 ] || exit 2
    case "$2" in
      ac|normal|powersave|custom) _exec_upm reset-profile "$2" ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
