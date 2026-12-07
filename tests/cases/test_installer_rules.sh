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

test_summary
