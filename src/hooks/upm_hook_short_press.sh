#!/bin/bash
set -euo pipefail
# UPM Hook: upm_hook_short_press
# Add your custom scripts below.

DESKTOP_USER=""
if command -v loginctl >/dev/null 2>&1; then
  while read -r sid _ suser _; do
    [ -z "${sid:-}" ] && continue
    [ -z "${suser:-}" ] || [ "$suser" = "root" ] && continue
    sstate=$(loginctl show-session "$sid" -p State --value \
      2>/dev/null || true)
    if [ "$sstate" = "active" ]; then
      DESKTOP_USER="$suser"
      break
    fi
  done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
fi
if [ -z "$DESKTOP_USER" ]; then
  DESKTOP_USER=$(who | awk 'NR == 1 {u = $1} END {print u}' || true)
fi
[ -n "$DESKTOP_USER" ] || exit 0
USER_UID=$(id -u "$DESKTOP_USER" 2>/dev/null || true)
if [ -z "$USER_UID" ] || [ "$USER_UID" = "0" ]; then
  exit 0
fi
USM_BIN="/home/$DESKTOP_USER/.local/bin/usm-cli.sh"
HAS_USM="false"
if [ -x "$USM_BIN" ]; then
  HAS_USM="true"
fi

XDG_DIR="/run/user/$USER_UID"
WD=$(sudo -u "$DESKTOP_USER" find "$XDG_DIR" -maxdepth 1 -name "wayland-*" \
  ! -name "*.lock" -exec basename {} \; 2>/dev/null | head -n 1 || true)
WD="${WD:-wayland-0}"

if [ "$HAS_USM" = "true" ]; then
  sudo -u "$DESKTOP_USER" XDG_RUNTIME_DIR="$XDG_DIR" WAYLAND_DISPLAY="$WD" \
    "$USM_BIN" screen-switch
else
  sudo -u "$DESKTOP_USER" XDG_RUNTIME_DIR="$XDG_DIR" WAYLAND_DISPLAY="$WD" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_DIR/bus" \
    notify-send "USM is not installed. Please run install_usm.sh."
fi
