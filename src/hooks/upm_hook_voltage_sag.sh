#!/bin/bash
# Hook executed when upm_mon.ko reports a voltage-sag throttle event.
# Runs with a 30-second timeout; do not manipulate fb0/blank here.
set -euo pipefail

LOG_TAG="upm_hook_voltage_sag"
if command -v logger >/dev/null 2>&1; then
  logger -t "$LOG_TAG" "Voltage-sag event handled by hook." || true
fi

exit 0
