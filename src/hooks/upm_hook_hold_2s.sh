#!/bin/bash
set -euo pipefail
# UPM Hook: upm_hook_hold_2s
# Add your custom scripts below.
{
  echo "$(date '+%Y-%m-%d %H:%M:%S') [UPM-HOOK] 2s hold triggered." \
    >> /var/log/upm.log
} 2>/dev/null || true

if pgrep -x "pishutdown" > /dev/null; then
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  {
    echo "$ts [UPM-HOOK] pishutdown is already running. Ignoring." \
      >> /var/log/upm.log
  } 2>/dev/null || true
else
    DESKTOP_USER=$(who \
      | awk '$2 ~ /tty|:[0-9]/ && $1 != "root" && !u {u = $1} END {print u}')
    if [ -n "$DESKTOP_USER" ]; then
      if ! USER_UID=$(id -u "$DESKTOP_USER" 2>/dev/null); then
        ts=$(date '+%Y-%m-%d %H:%M:%S')
        {
          echo "$ts [UPM-HOOK] Error: Failed to get UID." >> /var/log/upm.log
        } 2>/dev/null || true
        exit 1
      fi
      USER_HOME=$(getent passwd "$DESKTOP_USER" | cut -d: -f6)
      WAYLAND_DISPLAY_SOCKET=$(find "/run/user/$USER_UID" -maxdepth 1 \
        -name "wayland-*" ! -name "*.lock" -exec basename {} \; \
        2>/dev/null | head -n 1 || true)
      sudo -u "$DESKTOP_USER" env PATH="$USER_HOME/.local/fakebin:$PATH" \
        WAYLAND_DISPLAY="${WAYLAND_DISPLAY_SOCKET:-wayland-0}" \
        XDG_RUNTIME_DIR="/run/user/$USER_UID" \
        pishutdown &
    else
      ts=$(date '+%Y-%m-%d %H:%M:%S')
      {
        echo "$ts [UPM-HOOK] Error: Desktop user not found." \
          >> /var/log/upm.log
      } 2>/dev/null || true
    fi
fi
