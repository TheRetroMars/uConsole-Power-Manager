#!/bin/bash
# Offline mock tests for optional upm_mon.ko userspace integration (TC1-TC6).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

MON_DIR="$UPM_SYS_DIR/class/upm_mon/upm_mon0"
KMON_STATE="$UPM_STATE_DIR/kernel_mon.state"
LOCK_FILE="$UPM_RUN_DIR/upm_battery.lock"
TC4_MON_PID=""
PROBE_OUT=""

cleanup() {
  set +e
  if [ -n "${TC4_MON_PID:-}" ]; then
    kill -TERM "$TC4_MON_PID" 2>/dev/null || true
    wait "$TC4_MON_PID" 2>/dev/null || true
  fi
  exec 3>&- 4>&- 2>/dev/null || true
  chmod 0755 "${UPM_STATE_DIR:-}" 2>/dev/null || true
  rm -rf "${SANDBOX:-}"
}
trap 'cleanup' EXIT

install_kmon_mocks() {
  cat > "$SANDBOX/bin/modinfo" <<'EOF'
#!/bin/bash
printf 'modinfo %s\n' "$*" >> "${UPM_MOCK_LOG:-/dev/null}"
exit "${UPM_MOCK_MODINFO_RC:-0}"
EOF
  cat > "$SANDBOX/bin/modprobe" <<'EOF'
#!/bin/bash
st_file="${UPM_STATE_DIR}/kernel_mon.state"
st_val=$(cat "$st_file" 2>/dev/null || echo "missing")
printf 'modprobe %s state=%s\n' "$*" "$st_val" >> "${UPM_MOCK_LOG:-/dev/null}"
if [ "${UPM_MOCK_MODPROBE_RC:-0}" -ne 0 ]; then
  exit "${UPM_MOCK_MODPROBE_RC}"
fi
if [ "${UPM_MOCK_MODPROBE_CREATE_SYSFS:-false}" = "true" ]; then
  d="${UPM_SYS_DIR}/class/upm_mon/upm_mon0"
  mkdir -p "$d"
  printf '1.0\n' > "$d/api_version"
  printf '0\n' > "$d/enable"
  printf 'state=normal alerts=0 last_ts_ms=0 last_reason=none\n' \
    > "$d/status"
fi
exit 0
EOF
  cat > "$SANDBOX/bin/loginctl" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat > "$UPM_HOOKS_DIR/upm_hook_voltage_sag.sh" <<'EOF'
#!/bin/bash
printf 'hook:voltage_sag\n' >> "${UPM_MOCK_LOG:-/dev/null}"
EOF
  chmod +x "$SANDBOX/bin/modinfo" "$SANDBOX/bin/modprobe" \
    "$SANDBOX/bin/loginctl" "$UPM_HOOKS_DIR/upm_hook_voltage_sag.sh"
}

create_mock_sysfs() {
  local ver="$1" alerts="${2:-0}"
  mkdir -p "$MON_DIR"
  printf '%s\n' "$ver" > "$MON_DIR/api_version"
  printf '0\n' > "$MON_DIR/enable"
  printf 'state=normal alerts=%s last_ts_ms=0 last_reason=none\n' \
    "$alerts" > "$MON_DIR/status"
}

reset_kmon() {
  chmod 0755 "$UPM_STATE_DIR" 2>/dev/null || true
  : > "$UPM_MOCK_LOG"
  rm -rf "$MON_DIR"
  rm -f "$KMON_STATE" "$LOCK_FILE" "$SANDBOX/tc4.log" "$SANDBOX/probe.out"
  rm -f "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  rm -f "$UPM_RUN_DIR"/upm_events_*.fifo
  PROBE_OUT=""
  UPM_MON_ACTIVE="false"
  KMON_STATE_MARKED_RUNNING="false"
  LAST_UPM_MON_ALERTS="0"
  export UPM_MOCK_MODINFO_RC=0
  export UPM_MOCK_MODPROBE_RC=0
  export UPM_MOCK_MODPROBE_CREATE_SYSFS="false"
  export UPM_ENABLE_KERNEL_MON="auto"
}

run_probe() {
  local dry="${1:-false}"
  _upm_probe_kernel_mon "$dry" > "$SANDBOX/probe.out" 2>&1
  PROBE_OUT=$(cat "$SANDBOX/probe.out")
}

wait_log_pattern() {
  local file="$1" pat="$2" tries=0
  while [ "$tries" -lt 60 ]; do
    if [ -f "$file" ] && grep -q "$pat" "$file" 2>/dev/null; then
      return 0
    fi
    sleep 0.05
    tries=$((tries + 1))
  done
  return 1
}

install_kmon_mocks
source_upm

# TC1: Module not installed degrades cleanly without reading state file.
test_tc1_uninstalled_fallback() {
  reset_kmon
  export UPM_MOCK_MODINFO_RC=1
  printf 'loading\n' > "$KMON_STATE"

  export UPM_ENABLE_KERNEL_MON="auto"
  UPM_MON_ACTIVE="true"
  run_probe false
  assert_contains "$PROBE_OUT" "[INFO]" "TC1 auto logs INFO"
  assert_not_contains "$PROBE_OUT" "Refusing to load" "TC1 auto ignores state"
  assert_not_contains "$PROBE_OUT" "[ERROR]" "TC1 auto no ERROR"
  assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC1 auto inactive"
  assert_eq "loading" "$(cat "$KMON_STATE")" "TC1 auto state untouched"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "modprobe" "TC1 no modprobe"

  export UPM_ENABLE_KERNEL_MON="true"
  UPM_MON_ACTIVE="true"
  run_probe false
  assert_contains "$PROBE_OUT" "[WARN]" "TC1 true logs WARN"
  assert_not_contains "$PROBE_OUT" "Refusing to load" "TC1 true ignores state"
  assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC1 true inactive"
}

# TC2: Unsupported API major version degrades and never writes enable=1.
test_tc2_api_version_mismatch() {
  reset_kmon
  create_mock_sysfs "2.0" "0"
  printf 'clean_ok\n' > "$KMON_STATE"

  UPM_MON_ACTIVE="true"
  run_probe false
  assert_contains "$PROBE_OUT" "[WARN]" "TC2 logs WARN"
  assert_contains "$PROBE_OUT" "Unsupported upm_mon api_version" \
    "TC2 mismatch msg"
  assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC2 inactive"
  assert_eq "0" "$(cat "$MON_DIR/enable")" "TC2 enable remains 0"
}

# TC3: Baseline alerts snapshot deduplicates same count and fires on increment.
test_tc3_change_alert_dedup() {
  reset_kmon
  create_mock_sysfs "1.0" "1"
  printf 'clean_ok\n' > "$KMON_STATE"

  _upm_probe_kernel_mon false >/dev/null 2>&1
  assert_eq "true" "${UPM_MON_ACTIVE:-}" "TC3 active"
  assert_eq "1" "$(cat "$MON_DIR/enable")" "TC3 enable=1"
  # shellcheck disable=SC2154
  assert_eq "1" "${LAST_UPM_MON_ALERTS:-}" "TC3 baseline alerts=1"

  : > "$UPM_MOCK_LOG"
  upm_handle_voltage_sag_alert false >/dev/null 2>&1
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:voltage_sag" \
    "TC3 dedup skips hook"
  assert_eq "1" "${LAST_UPM_MON_ALERTS:-}" "TC3 alerts unchanged"

  printf 'state=throttled alerts=2 last_ts_ms=9 last_reason=inject_test\n' \
    > "$MON_DIR/status"
  upm_handle_voltage_sag_alert false >/dev/null 2>&1
  wait_log_pattern "$UPM_MOCK_LOG" "hook:voltage_sag" || true
  assert_contains "$(cat "$UPM_MOCK_LOG")" "hook:voltage_sag" \
    "TC3 increment fires hook"
  assert_eq "2" "${LAST_UPM_MON_ALERTS:-}" "TC3 alerts updated to 2"
}

# TC4: Monitor loop handles (upm_mon) remove (degrade) and add (info only).
test_tc4_remove_and_add_events() {
  reset_kmon
  create_mock_sysfs "1.0" "1"
  printf 'clean_ok\n' > "$KMON_STATE"
  mkfifo "$SANDBOX/udev.in" "$SANDBOX/inotify.in"
  exec 3<>"$SANDBOX/udev.in"
  exec 4<>"$SANDBOX/inotify.in"

  UPM_BATT_STATE_DEBOUNCE_SEC="0.1" \
    UPM_MOCK_UDEV_PIPE="$SANDBOX/udev.in" \
    UPM_MOCK_INOTIFY_PIPE="$SANDBOX/inotify.in" \
    bash -c '
      source "$1"
      upm_monitor_battery false
    ' _ "$REPO_ROOT/src/upm-cli.sh" > "$SANDBOX/tc4.log" 2>&1 &
  TC4_MON_PID=$!

  wait_log_pattern "$SANDBOX/tc4.log" "Kernel monitor active" || true
  assert_eq "1" "$(cat "$MON_DIR/enable")" "TC4 enabled on startup"

  : > "$UPM_MOCK_LOG"
  printf 'KERNEL[1.0] remove /devices/virtual/upm_mon/upm_mon0 (upm_mon)\n' >&3
  wait_log_pattern "$SANDBOX/tc4.log" "upm_mon removed" || true

  printf 'state=throttled alerts=2 last_ts_ms=9 last_reason=inject_test\n' \
    > "$MON_DIR/status"
  printf 'KERNEL[1.5] change /devices/virtual/upm_mon/upm_mon0 (upm_mon)\n' >&3
  sleep 0.15

  printf '0\n' > "$MON_DIR/enable"
  printf 'KERNEL[2.0] add /devices/virtual/upm_mon/upm_mon0 (upm_mon)\n' >&3
  wait_log_pattern "$SANDBOX/tc4.log" "upm_mon hot-added" || true

  kill -TERM "$TC4_MON_PID" 2>/dev/null || true
  wait "$TC4_MON_PID" 2>/dev/null || true
  TC4_MON_PID=""
  exec 3>&- 4>&-

  local log_out
  log_out=$(cat "$SANDBOX/tc4.log")
  assert_contains "$log_out" "upm_mon removed; degrading to userspace." \
    "TC4 remove logs WARN"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "hook:voltage_sag" \
    "TC4 change after remove ignored"
  assert_contains "$log_out" "upm_mon hot-added" "TC4 add logs INFO"
  assert_eq "0" "$(cat "$MON_DIR/enable")" "TC4 add does not write enable=1"
}

# TC5: 3-state closed-loop loading, refusal, Case A, and manual reset.
test_tc5_closed_loop_state_machine() {
  # Case B: clean_ok -> loading -> modprobe -b -> running.
  reset_kmon
  printf 'clean_ok\n' > "$KMON_STATE"
  export UPM_MOCK_MODPROBE_CREATE_SYSFS="true"
  _upm_probe_kernel_mon false >/dev/null 2>&1
  assert_contains "$(cat "$UPM_MOCK_LOG")" "modprobe -b upm_mon state=loading" \
    "TC5 Case B writes loading before modprobe -b"
  assert_eq "running" "$(cat "$KMON_STATE")" "TC5 Case B final running"
  # shellcheck disable=SC2154
  assert_eq "true" "${KMON_STATE_MARKED_RUNNING:-}" "TC5 marked running"
  assert_eq "true" "${UPM_MON_ACTIVE:-}" "TC5 Case B active"

  # Case B blocked: modprobe -b exits 0 without sysfs or exits non-zero.
  local mrc
  for mrc in 0 1; do
    reset_kmon
    printf 'clean_ok\n' > "$KMON_STATE"
    export UPM_MOCK_MODPROBE_RC="$mrc"
    export UPM_MOCK_MODPROBE_CREATE_SYSFS="false"
    UPM_MON_ACTIVE="true"
    run_probe false
    assert_contains "$PROBE_OUT" "[ERROR]" "TC5 blocked (rc=$mrc) ERROR"
    assert_eq "loading" "$(cat "$KMON_STATE")" "TC5 blocked (rc=$mrc) state"
    assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC5 blocked (rc=$mrc) inactive"
    assert_eq "false" "${KMON_STATE_MARKED_RUNNING:-}" \
      "TC5 blocked (rc=$mrc) unmarked"
  done

  # Refusal on loading, running, or missing state file.
  local bad_st
  for bad_st in loading running missing; do
    reset_kmon
    if [ "$bad_st" != "missing" ]; then
      printf '%s\n' "$bad_st" > "$KMON_STATE"
    fi
    UPM_MON_ACTIVE="true"
    run_probe false
    assert_contains "$PROBE_OUT" "[ERROR]" "TC5 refuse ($bad_st) logs ERROR"
    assert_contains "$PROBE_OUT" "Refusing to load" "TC5 refuse ($bad_st) msg"
    assert_not_contains "$(cat "$UPM_MOCK_LOG")" "modprobe" \
      "TC5 refuse ($bad_st) no modprobe"
    assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC5 refuse ($bad_st) inactive"
  done

  # Refusal when writing loading fails (non-root read-only state dir).
  if [ "$EUID" -ne 0 ]; then
    reset_kmon
    printf 'clean_ok\n' > "$KMON_STATE"
    chmod 0555 "$UPM_STATE_DIR"
    UPM_MON_ACTIVE="true"
    run_probe false
    chmod 0755 "$UPM_STATE_DIR"
    assert_contains "$PROBE_OUT" "[ERROR]" "TC5 ro dir logs ERROR"
    assert_not_contains "$(cat "$UPM_MOCK_LOG")" "modprobe" \
      "TC5 ro dir aborts modprobe"
    assert_eq "false" "${UPM_MON_ACTIVE:-}" "TC5 ro dir inactive"
  fi

  # Case A: sysfs already present still writes running.
  reset_kmon
  create_mock_sysfs "1.0" "0"
  printf 'loading\n' > "$KMON_STATE"
  _upm_probe_kernel_mon false >/dev/null 2>&1
  assert_eq "running" "$(cat "$KMON_STATE")" "TC5 Case A writes running"
  assert_eq "true" "${UPM_MON_ACTIVE:-}" "TC5 Case A active"

  # Direct upm_reset_kernel_mon resets state to clean_ok.
  upm_reset_kernel_mon >/dev/null 2>&1
  assert_eq "clean_ok" "$(cat "$KMON_STATE")" "TC5 reset writes clean_ok"
}

# TC6: Cleanup only writes clean_ok on normal SIGINT/SIGTERM non-dry-run exit.
test_tc6_cleanup_and_dry_run_guards() {
  local spec ce dr mr exp label
  for spec in \
    "false:false:true:running:abnormal EXIT keeps running" \
    "true:true:true:running:dry_run keeps running" \
    "true:false:false:running:unmarked keeps running" \
    "true:false:true:clean_ok:clean exit writes clean_ok"; do
    IFS=: read -r ce dr mr exp label <<< "$spec"
    reset_kmon
    printf 'running\n' > "$KMON_STATE"
    (
      # shellcheck disable=SC2034
      BATT_UDEV_PID=""
      # shellcheck disable=SC2034
      BATT_INOTIFY_PID=""
      # shellcheck disable=SC2034
      BATT_FIFO_PATH=""
      # shellcheck disable=SC2034
      BATT_CLEAN_EXIT="$ce"
      # shellcheck disable=SC2034
      BATT_IS_DRY_RUN="$dr"
      # shellcheck disable=SC2034
      KMON_STATE_MARKED_RUNNING="$mr"
      upm_batt_cleanup >/dev/null 2>&1
    )
    assert_eq "$exp" "$(cat "$KMON_STATE")" "TC6 $label"
  done
}

test_tc1_uninstalled_fallback
test_tc2_api_version_mismatch
test_tc3_change_alert_dedup
test_tc4_remove_and_add_events
test_tc5_closed_loop_state_machine
test_tc6_cleanup_and_dry_run_guards

test_summary
