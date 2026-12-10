#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

INSTALL_SH="$REPO_ROOT/install.sh"
INSTALL_USM_SH="$REPO_ROOT/install_usm.sh"
SVC_POWER="$REPO_ROOT/systemd/upm_power_key_monitor.service"
SVC_BATT="$REPO_ROOT/systemd/upm_batt_monitor.service"

assert_file_exists "$INSTALL_SH" "install.sh exists"
assert_file_exists "$INSTALL_USM_SH" "install_usm.sh exists"
assert_file_exists "$SVC_POWER" "upm_power_key_monitor.service exists"
assert_file_exists "$SVC_BATT" "upm_batt_monitor.service exists"

install_content=$(cat "$INSTALL_SH")

# 1. Config preservation (.new) and hook diff prompt
assert_contains "$install_content" "/etc/upm/upm.conf.new" \
  "install.sh saves new default config to upm.conf.new"
assert_contains "$install_content" "diff -q" \
  "install.sh compares existing hook with diff -q"
assert_contains "$install_content" "diff --color=auto" \
  "install.sh shows diff before overwriting hook"
assert_contains "$install_content" "Overwrite with new version?" \
  "install.sh prompts before overwriting modified hook"

# 2. generate_uninstaller() completeness
uninst_body=$(awk '/^generate_uninstaller\(\)/,/^}/' "$INSTALL_SH")
for target in \
  "/etc/upm" \
  "/opt/upm" \
  "/var/lib/upm" \
  "/run/upm" \
  "/var/log/upm.log" \
  "/usr/local/bin/upm" \
  "/usr/local/bin/upm-uninstall" \
  "/etc/polkit-1/rules.d/99-upm-pishutdown.rules" \
  "/etc/systemd/system/upm_power_key_monitor.service" \
  "/etc/systemd/system/upm_batt_monitor.service" \
  ".local/fakebin/grep" \
  "modprobe -r upm_mon" \
  "/lib/modules/*/extra/upm_mon.ko*" \
  "depmod -a"
do
  assert_contains "$uninst_body" "$target" \
    "generate_uninstaller removes $target"
done

# 3. systemd unit crash-loop protection & restart policy
for svc in "$SVC_POWER" "$SVC_BATT"; do
  svc_name=$(basename "$svc")
  svc_content=$(cat "$svc")
  assert_contains "$svc_content" "StartLimitIntervalSec=300" \
    "$svc_name defines StartLimitIntervalSec=300"
  assert_contains "$svc_content" "StartLimitBurst=5" \
    "$svc_name defines StartLimitBurst=5"
  assert_contains "$svc_content" "Restart=always" \
    "$svc_name defines Restart=always"
  assert_contains "$svc_content" "RestartSec=5" \
    "$svc_name defines RestartSec=5"
done

# 4. Repository permission invariant: no +x files in src/ or tests/
exec_files=$(find "$REPO_ROOT/src" "$REPO_ROOT/tests" \
  -type f -perm /111 2>/dev/null || true)
assert_eq "" "$exec_files" "no +x files in src/ or tests/"

# 5. Plan 04 installer security, Polkit, permissions, and 1:1 uninstall
assert_not_contains "$install_content" "/etc/sudoers.d/" \
  "T-INS-01 never installs sudoers"
assert_not_contains "$install_content" "visudo" \
  "T-INS-01 never invokes visudo"
assert_not_contains "$install_content" "groupadd" \
  "T-INS-01 never creates custom group"
assert_contains "$install_content" 'SUDO_USER" != "root"' \
  "T-INS-02 excludes SUDO_USER=root"
assert_contains "$install_content" "org.uconsole.upm.ui-helper" \
  "T-INS-02 adds Polkit ui-helper rule"
assert_contains "$install_content" "subject.local == true" \
  "T-INS-02 requires local session for ui-helper"
assert_contains "$install_content" "subject.active == true" \
  "T-INS-02 requires active session for ui-helper"
# shellcheck disable=SC2016
assert_contains "$install_content" 'chown root:root "$dest"' \
  "T-INS-03 locks hook ownership even when skipped"
assert_contains "$install_content" \
  "chmod 0644 /etc/upm/upm.conf /etc/upm/profiles.conf" \
  "T-INS-03 locks /etc/upm configs 0644"

install_code_only=$(printf '%s\n' "$install_content" \
  | grep -v '^[[:space:]]*#')
labwc_writes=$(printf '%s\n' "$install_code_only" \
  | grep -E '(>|cp|mv|install|tee|sed).*(rc|menu)\.xml' || true)
assert_eq "" "$labwc_writes" \
  "T-TRY-02 never writes user labwc rc.xml or menu.xml"

for target in \
  "/opt/upm/lib" \
  "/opt/upm/i18n" \
  "/opt/upm/upm-tray" \
  "upm-tray.service" \
  "/usr/local/libexec/upm-ui-helper" \
  "/usr/share/polkit-1/actions/org.uconsole.upm.policy"
do
  assert_contains "$uninst_body" "$target" \
    "T-TRY-04 generate_uninstaller removes $target"
done

assert_file_exists "$REPO_ROOT/ui/upm_tray/upm_tray_core.h" \
  "T-TRY-01 upm_tray_core.h exists"
assert_file_exists "$REPO_ROOT/ui/upm_tray/upm_tray_core.c" \
  "T-TRY-01 upm_tray_core.c exists"
assert_file_exists "$REPO_ROOT/ui/upm_tray/upm_tray.c" \
  "T-TRY-01 upm_tray.c exists"
assert_file_exists "$REPO_ROOT/ui/upm_tray/test_upm_tray.c" \
  "T-TRY-01 test_upm_tray.c exists"
assert_file_exists "$REPO_ROOT/ui/upm_tray/Makefile" \
  "T-TRY-01 upm_tray Makefile exists"
assert_file_exists "$REPO_ROOT/systemd/upm-tray.service" \
  "T-TRY-01 upm-tray.service exists"
assert_contains "$install_content" "/opt/upm/upm-tray" \
  "T-TRY-03 install.sh deploys /opt/upm/upm-tray"
assert_contains "$install_content" "upm-tray.service" \
  "T-TRY-03 install.sh deploys upm-tray.service"

run_tests_content=$(cat "$REPO_ROOT/tests/run_tests.sh")
for path_pat in 'src/lib/*.sh' 'src/i18n/*.sh' 'conf/profiles.conf'; do
  assert_contains "$run_tests_content" "$path_pat" \
    "T-INS-05 run_tests.sh tracks $path_pat"
done

test_summary
