#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

install_extra_mocks() {
  cat > "$SANDBOX/bin/shutdown" <<'EOF'
#!/bin/bash
printf 'shutdown %s\n' "$*" >> "${UPM_MOCK_LOG:-/dev/null}"
exit 0
EOF
  chmod +x "$SANDBOX/bin/shutdown"

  cat > "$SANDBOX/bin/pgrep" <<'EOF'
#!/bin/bash
printf 'pgrep %s\n' "$*" >> "${UPM_MOCK_LOG:-/dev/null}"
exit "${UPM_MOCK_PGREP_RC:-1}"
EOF
  chmod +x "$SANDBOX/bin/pgrep"
}

test_cli_dispatch() {
  local out rc

  # No-arg upm prints help with rc 0
  rc=0
  out=$(bash "$REPO_ROOT/src/upm-cli.sh" 2>&1) || rc=$?
  assert_rc "0" "$rc" "no-arg upm exits 0"
  assert_contains "$out" "Usage: upm" "no-arg upm prints usage help"

  # upm test_logic missing args exits 1
  rc=0
  out=$(bash "$REPO_ROOT/src/upm-cli.sh" test_logic 0 false 2>&1) || rc=$?
  assert_rc "1" "$rc" "test_logic missing args exits 1"
  assert_contains "$out" "Usage: upm test_logic" \
    "test_logic missing args prints usage"

  # upm status succeeds even when systemctl status exits 3
  : > "$UPM_MOCK_LOG"
  rc=0
  out=$(UPM_MOCK_SYSTEMCTL_RC="3" \
    bash "$REPO_ROOT/src/upm-cli.sh" status 2>&1) || rc=$?
  assert_rc "0" "$rc" "upm status succeeds when systemctl exits 3"
  assert_contains "$out" "Systemd Service Status" \
    "upm status outputs status header"

  # upm time missing arg logs error safely under set -u
  rc=0
  out=$(bash -c '
    source "$1"
    check_root() { return 0; }
    main time
  ' _ "$REPO_ROOT/src/upm-cli.sh" 2>&1) || rc=$?
  assert_rc "0" "$rc" "upm time missing arg exits cleanly"
  assert_contains "$out" "Missing time parameter" \
    "upm time missing arg logs error"

  # upm enable / disable / time 15 via mocks
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_SYSTEMCTL_ACTIVE_RC="0" UPM_MOCK_SYSTEMCTL_RC="0" bash -c '
    source "$1"
    check_root() { return 0; }
    main enable
    main disable
    main time 15
  ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "enable/disable/time 15 succeed"

  local log_data conf_data
  log_data=$(cat "$UPM_MOCK_LOG")
  conf_data=$(cat "$UPM_CONF_FILE")
  assert_contains "$log_data" "systemctl enable" "upm enable calls systemctl"
  assert_contains "$log_data" "systemctl disable" "upm disable calls systemctl"
  assert_contains "$log_data" "systemctl restart" "upm time restarts active"
  assert_contains "$conf_data" "UPM_LONG_PRESS_SEC=15" \
    "upm time 15 updates upm.conf"
}

test_notify_user() {
  local rc

  # Empty who returns 0 safely
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_WHO_EMPTY="true" bash -c '
    source "$1"
    upm_notify_user "test empty who"
  ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "upm_notify_user with empty who returns 0"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "notify-send" \
    "empty who skips notify-send"

  # id -u failure returns 0 safely
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_WHO_EMPTY="false" UPM_MOCK_WHO="ghostuser tty1" \
    UPM_MOCK_UID="" UPM_MOCK_ID_RC="1" bash -c '
      source "$1"
      upm_notify_user "test id fail"
    ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "upm_notify_user with id -u failure returns 0"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "notify-send" \
    "id -u failure skips notify-send"

  # loginctl root session and uid=0 are rejected safely
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_LOGINCTL_SESSIONS="1 0 root seat0" \
    UPM_MOCK_WHO_EMPTY="false" UPM_MOCK_WHO="root tty1" \
    UPM_MOCK_UID="0" UPM_MOCK_ID_RC="0" bash -c '
      source "$1"
      upm_notify_user "test root reject"
    ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "upm_notify_user rejects root uid=0 safely"
  assert_not_contains "$(cat "$UPM_MOCK_LOG")" "notify-send" \
    "root uid=0 skips notify-send"

  # loginctl active non-root session resolves cleanly without fallback
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_LOGINCTL_SESSIONS="2 1000 pi seat0" \
    UPM_MOCK_LOGINCTL_STATE="active" \
    UPM_MOCK_WHO_EMPTY="true" UPM_MOCK_UID="1000" bash -c '
      source "$1"
      upm_notify_user "test loginctl active"
    ' _ "$REPO_ROOT/src/upm-cli.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "upm_notify_user active loginctl session returns 0"
}

test_high_risk_hooks() {
  install_extra_mocks
  local rc log_data

  # upm_hook_hold_10s.sh still invokes shutdown when /var/log/upm.log unwritable
  : > "$UPM_MOCK_LOG"
  rc=0
  bash "$REPO_ROOT/src/hooks/upm_hook_hold_10s.sh" >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "hold_10s hook exits 0 on unwritable log"
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "shutdown --halt --poweroff now" \
    "hold_10s hook invokes shutdown"

  # upm_hook_short_press.sh without USM falls back to notify-send cleanly
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_WHO_EMPTY="false" UPM_MOCK_WHO="testuser tty1" \
    UPM_MOCK_UID="1000" UPM_MOCK_ID_RC="0" \
    bash "$REPO_ROOT/src/hooks/upm_hook_short_press.sh" \
    >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "short_press hook without USM exits 0"
  log_data=$(cat "$UPM_MOCK_LOG")
  assert_contains "$log_data" "notify-send" \
    "short_press fallback invokes notify-send"

  # upm_hook_short_press.sh with empty who exits 0 cleanly
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_WHO_EMPTY="true" \
    bash "$REPO_ROOT/src/hooks/upm_hook_short_press.sh" \
    >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "short_press hook with empty who exits 0"

  # upm_hook_hold_2s.sh with no desktop user exits 0 cleanly
  : > "$UPM_MOCK_LOG"
  rc=0
  UPM_MOCK_PGREP_RC="1" UPM_MOCK_WHO_EMPTY="true" \
    bash "$REPO_ROOT/src/hooks/upm_hook_hold_2s.sh" \
    >/dev/null 2>&1 || rc=$?
  assert_rc "0" "$rc" "hold_2s hook with no desktop user exits 0"
}

test_cli_dispatch
test_notify_user
test_high_risk_hooks

test_summary
