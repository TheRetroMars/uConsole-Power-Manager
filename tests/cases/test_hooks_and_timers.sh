#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox
source_upm

CPU_DIR="$SANDBOX/sys/devices/system/cpu/cpufreq/policy0"
BL_DIR="$SANDBOX/sys/class/backlight/backlight"
FB_DIR="$SANDBOX/sys/class/graphics/fb0"

# --- 1. _run_hook: missing, non-executable, valid ---
: > "$UPM_MOCK_LOG"
rc=0
_run_hook "$SANDBOX/opt/upm/hooks/nonexistent_hook.sh" >/dev/null || rc=$?
assert_rc 0 "$rc" "_run_hook missing file returns 0"
assert_eq "" "$(cat "$UPM_MOCK_LOG")" "missing hook logs nothing"

NOEXEC_HOOK="$SANDBOX/opt/upm/hooks/noexec_hook.sh"
cat > "$NOEXEC_HOOK" <<'EOF'
#!/bin/bash
printf 'hook:noexec\n' >> "$UPM_MOCK_LOG"
EOF
chmod 0644 "$NOEXEC_HOOK"
out=$(_run_hook "$NOEXEC_HOOK")
assert_contains "$out" "not executable" "non-exec hook logs warning"
assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:noexec" \
  "non-exec hook does not execute"

: > "$UPM_MOCK_LOG"
_run_hook "$HOOK_SHORT_PRESS" >/dev/null
wait
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:short_press" \
  "valid executable hook runs and logs"

# --- 2. upm_kill_timer_safely: child kill & CWE-829 non-child ignore ---
sleep 10 &
child_pid=$!
TIMER_PID="$child_pid"
upm_kill_timer_safely >/dev/null
assert_eq "" "$TIMER_PID" "upm_kill_timer_safely clears TIMER_PID"
child_alive=0
if kill -0 "$child_pid" 2>/dev/null; then
  child_alive=1
fi
assert_eq "0" "$child_alive" "active child timer is killed"

ext_pid_file="$SANDBOX/ext_timer.pid"
bash -c 'sleep 10 & echo "$!" > "$1"; wait' _ "$ext_pid_file" &
holder_pid=$!
for _ in $(seq 1 30); do
  if [ -s "$ext_pid_file" ]; then
    break
  fi
  sleep 0.02
done
ext_pid=$(cat "$ext_pid_file")
TIMER_PID="$ext_pid"
upm_kill_timer_safely >/dev/null
ext_alive=0
if kill -0 "$ext_pid" 2>/dev/null; then
  ext_alive=1
fi
assert_eq "1" "$ext_alive" "non-child PID is NOT killed (CWE-829)"
kill "$ext_pid" "$holder_pid" 2>/dev/null || true
wait "$holder_pid" 2>/dev/null || true

# --- 3. upm_apply_system_state: fast cancel, re-arm, dead monitor_pid ---
: > "$UPM_MOCK_LOG"
printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
UPM_BATT_STATE_DEBOUNCE_SEC="0.5"
upm_apply_system_state "powersave" "false" >/dev/null
sleep 0.05
t0=$(date +%s%3N)
upm_kill_timer_safely >/dev/null
t1=$(date +%s%3N)
elapsed=$((t1 - t0))
fast_cancel="false"
if [ "$elapsed" -lt 300 ]; then
  fast_cancel="true"
fi
assert_eq "true" "$fast_cancel" \
  "debounce cancel finishes in <300ms (actual=${elapsed}ms)"
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "cancelled debounce does not apply powersave"

# Re-arming settles on final target
: > "$UPM_MOCK_LOG"
printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
UPM_BATT_STATE_DEBOUNCE_SEC="0.2"
upm_apply_system_state "powersave" "false" >/dev/null
sleep 0.05
upm_apply_system_state "normal" "false" >/dev/null
wait "$TIMER_PID" 2>/dev/null || true
sleep 0.05
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "re-armed debounce settles on normal (2400000)"
assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_restore" \
  "re-armed debounce fires freq_restore"
assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_powersave" \
  "cancelled powersave does not fire freq_powersave"

# Dead monitor_pid prevents orphan execution
: > "$UPM_MOCK_LOG"
printf '2400000\n' > "$CPU_DIR/scaling_max_freq"
bash -c '
  set -euo pipefail
  source "$1"
  UPM_BATT_STATE_DEBOUNCE_SEC="0.2"
  upm_apply_system_state "powersave" "false" >/dev/null
' _ "$REPO_ROOT/src/upm-cli.sh"
sleep 0.35
assert_eq "2400000" "$(cat "$CPU_DIR/scaling_max_freq")" \
  "dead monitor_pid aborts orphan debounce apply"
assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:freq_powersave" \
  "dead monitor_pid does not run powersave hook"

# --- 4. upm_backlight_flash: SIGTERM trap restores fb0/blank & bl_power ---
printf '1\n' > "$FB_DIR/blank"
printf '4\n' > "$BL_DIR/bl_power"
UPM_BACKLIGHT_FLASH_INTERVAL_SEC="0.25" bash -c '
  set -euo pipefail
  source "$1"
  upm_backlight_flash >/dev/null
' _ "$REPO_ROOT/src/upm-cli.sh" &
flash_pid=$!
sleep 0.08
kill -TERM "$flash_pid" 2>/dev/null || true
wait "$flash_pid" 2>/dev/null || true
assert_eq "1" "$(cat "$FB_DIR/blank")" \
  "SIGTERM restores original fb0/blank=1"
assert_eq "4" "$(cat "$BL_DIR/bl_power")" \
  "SIGTERM restores original bl_power=4"

test_summary
