#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

LOCK_FILE="$UPM_RUN_DIR/upm_power_key.lock"
PROBE_FILE="$SANDBOX/evtest.probe"
SCENARIO_FILE="$SANDBOX/evtest.scenario"
EV_DOWN="Event: time 1.0, type 1 (EV_KEY), code 116 (KEY_POWER), value 1"
EV_UP="Event: time 1.0, type 1 (EV_KEY), code 116 (KEY_POWER), value 0"

reset_pk_state() {
  : > "$UPM_MOCK_LOG"
  printf 'Raspberry Pi Compute Module 5\n' > "$UPM_DEVICE_MODEL_FILE"
  rm -f "$LOCK_FILE" "$PROBE_FILE" "$SCENARIO_FILE"
  rm -f "$UPM_RUN_DIR"/power_events_*.fifo
  export UPM_MOCK_I2CGET_VAL="0x5b"
  export UPM_MOCK_EVTEST_LOCKED="false"
  export UPM_MOCK_EVTEST_PROBE_FILE="$PROBE_FILE"
  export UPM_MOCK_EVTEST_SCENARIO="$SCENARIO_FILE"
  export UPM_MOCK_EVTEST_EOF_EXIT="true"
}

count_pattern() {
  local file="$1"
  local pat="$2"
  local cnt
  cnt=$(grep -c "$pat" "$file" 2>/dev/null || true)
  printf '%s\n' "${cnt:-0}"
}

test_non_cm5_and_lock_conflict() {
  # Non-CM5 hardware rejected without touching I2C
  reset_pk_state
  printf 'Raspberry Pi 4 Model B\n' > "$UPM_DEVICE_MODEL_FILE"
  local rc=0
  (
    source_upm
    upm_monitor_power_key false
  ) >/dev/null 2>&1 || rc=$?
  assert_rc "1" "$rc" "non-CM5 model exits with 1"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "i2cset" \
    "non-CM5 does not write I2C"

  # evtest EVIOCGRAB lock conflict exits 1 and restores I2C 0x36
  reset_pk_state
  export UPM_MOCK_EVTEST_LOCKED="true"
  rc=0
  (
    source_upm
    upm_monitor_power_key false
  ) >/dev/null 2>&1 || rc=$?
  assert_rc "1" "$rc" "locked evtest exits with 1"
  local log_data
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x53" \
    "lock conflict disables 0x36 first"
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x5b" \
    "lock conflict restores 0x36 on EXIT"
}

test_i2c_restore_sigterm_and_eof() {
  # Restore on SIGTERM
  reset_pk_state
  : > "$SCENARIO_FILE"
  export UPM_MOCK_EVTEST_EOF_EXIT="false"
  (
    source_upm
    upm_monitor_power_key false
  ) >/dev/null 2>&1 &
  local mon_pid=$!

  local tries=0
  while [[ ! -f "$LOCK_FILE" && "$tries" -lt 40 ]]; do
    sleep 0.05
    tries=$((tries + 1))
  done
  sleep 0.2

  kill -TERM "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true

  local log_data
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x53" \
    "SIGTERM test writes 0x53"
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x5b" \
    "SIGTERM trap restores 0x5b"
  assert_file_not_exists "$LOCK_FILE" "SIGTERM trap removes lock file"

  # Restore on evtest EOF
  reset_pk_state
  : > "$SCENARIO_FILE"
  export UPM_MOCK_EVTEST_EOF_EXIT="true"
  local rc=0
  (
    source_upm
    upm_monitor_power_key false
  ) >/dev/null 2>&1 || rc=$?

  assert_rc "1" "$rc" "evtest EOF exits with 1"
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x53" \
    "EOF test writes 0x53"
  assert_contains "$log_data" "i2cset -f -y 3 0x34 0x36 0x5b" \
    "EOF EXIT trap restores 0x5b"
  assert_file_not_exists "$LOCK_FILE" "EOF EXIT trap removes lock file"
}

run_pk_monitor() {
  local hold_2s="${1:-$UPM_HOLD_2S_SEC}"
  UPM_HOLD_2S_SEC="$hold_2s" bash -c '
    source "$1"
    upm_monitor_power_key false
  ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1
}

test_short_press_bounce_cooldown_deadzone() {
  # Bounce (<=0.05s) ignored + stray value 0 ignored
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.01\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.15\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.1\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor "0.5" || true
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "short_press" \
    "bounce and stray UP do not fire short_press"

  # Valid short press + double-tap within 1.0s cooldown ignored
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.12\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.15\n'
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.12\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.15\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor "0.5" || true
  local sp_cnt
  sp_cnt=$(count_pattern "$UPM_MOCK_LOG" "short_press")
  assert_eq "1" "$sp_cnt" "valid short press fires once, cooldown blocks 2nd"

  # Dead zone (0.7s..UPM_HOLD_2S_SEC): neither short_press nor hold_2s fires
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.8\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.1\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor "1.2" || true
  local log_data
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_not_contains "$log_data" "short_press" "dead zone skips short_press"
  assert_not_contains "$log_data" "hold_2s" "dead zone skips hold_2s"
}

test_hold_boundaries_and_duplicate_down() {
  # Hold past 2s, release before 5s
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.22\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.35\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor || true
  local log_data
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "hold_2s" "hold 2s boundary fires hold_2s"
  assert_not_contains "$log_data" "hold_5s" "release before 5s cancels 5s"
  assert_not_contains "$log_data" "hold_10s" "release before 5s cancels 10s"

  # Hold past 5s, release before 10s
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.38\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.25\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor || true
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "hold_2s" "hold 5s fires hold_2s"
  assert_contains "$log_data" "hold_5s" "hold 5s fires hold_5s"
  assert_not_contains "$log_data" "hold_10s" "release before 10s cancels 10s"

  # Hold past 10s fires all three hooks
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.60\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.10\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor || true
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "hold_2s" "hold 10s fires hold_2s"
  assert_contains "$log_data" "hold_5s" "hold 10s fires hold_5s"
  assert_contains "$log_data" "hold_10s" "hold 10s fires hold_10s"

  # Duplicate KEY_POWER value 1 must not leak orphan shutdown timer
  reset_pk_state
  {
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.08\n'
    printf '%s\n' "$EV_DOWN"
    printf 'SLEEP 0.05\n'
    printf '%s\n' "$EV_UP"
    printf 'SLEEP 0.55\n'
  } > "$SCENARIO_FILE"
  run_pk_monitor || true
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_not_contains "$log_data" "hold_2s" \
    "duplicate DOWN does not leak 2s timer"
  assert_not_contains "$log_data" "hold_5s" \
    "duplicate DOWN does not leak 5s timer"
  assert_not_contains "$log_data" "hold_10s" \
    "duplicate DOWN does not leak 10s timer"
}

test_non_cm5_and_lock_conflict
test_i2c_restore_sigterm_and_eof
test_short_press_bounce_cooldown_deadzone
test_hold_boundaries_and_duplicate_down

test_summary
