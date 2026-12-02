#!/bin/bash
set -euo pipefail
# UPM Hook: upm_hook_hold_10s
# Add your custom scripts below.
# Software shutdown fallback for CM5.

{
  echo "$(date '+%Y-%m-%d %H:%M:%S') [UPM-HOOK] 10s hold! Shutting down." \
    >> /var/log/upm.log
} 2>/dev/null || true
shutdown --halt --poweroff now
