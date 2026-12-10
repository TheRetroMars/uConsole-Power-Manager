#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

if ! command -v gcc >/dev/null 2>&1; then
  printf 'SKIP: gcc not installed; skipping C tray unit tests.\n'
  test_summary
  exit 0
fi

bin="$SANDBOX/test_upm_tray"
gcc -O2 -Wall -Wextra \
  -I"$REPO_ROOT/ui/upm_tray" \
  "$REPO_ROOT/ui/upm_tray/upm_tray_core.c" \
  "$REPO_ROOT/ui/upm_tray/test_upm_tray.c" \
  -o "$bin"

rc=0
"$bin" "$SANDBOX" "$REPO_ROOT/src/i18n" || rc=$?
assert_rc 0 "$rc" "T-C-01..07 upm_tray_core C unit tests pass"

if command -v make >/dev/null 2>&1 \
   && command -v pkg-config >/dev/null 2>&1 \
   && pkg-config --exists ayatana-appindicator3-0.1 gtk+-3.0; then
  build_rc=0
  make -C "$REPO_ROOT/ui/upm_tray" \
    OUT="$SANDBOX/upm-tray-check" >/dev/null || build_rc=$?
  assert_rc 0 "$build_rc" "T-C-08 upm-tray GTK3 binary builds cleanly"
  assert_file_exists "$SANDBOX/upm-tray-check" \
    "T-C-08 upm-tray-check binary produced in sandbox"
else
  printf 'SKIP: GTK3/AppIndicator dev missing; skip binary build.\n'
fi

test_summary
