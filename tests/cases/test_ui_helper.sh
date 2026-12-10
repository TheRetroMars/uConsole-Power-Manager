#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/test_helper.sh
source "$SCRIPT_DIR/../lib/test_helper.sh"

setup_sandbox

HELPER="$REPO_ROOT/src/upm-ui-helper.sh"
cat > "$SANDBOX/bin/mock-upm" << EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$SANDBOX/upm_calls.log"
EOF
chmod 0755 "$SANDBOX/bin/mock-upm"
export UPM_TEST_BIN="$SANDBOX/bin/mock-upm"

run_helper_rc() {
  local rc=0
  bash "$HELPER" "$@" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}

# T-HLP-01: Valid mode whitelist
: > "$SANDBOX/upm_calls.log"
for m in auto powersave custom; do
  assert_eq "0" "$(run_helper_rc mode "$m")" "T-HLP-01 mode $m"
done

# T-HLP-02: Valid set-profile whitelist
assert_eq "0" "$(run_helper_rc set-profile ac cores 4)" \
  "T-HLP-02 set-profile ac cores 4"
assert_eq "0" "$(run_helper_rc set-profile powersave freq 1500000)" \
  "T-HLP-02 set-profile powersave freq 1500000"
assert_eq "0" "$(run_helper_rc set-profile custom bright 9)" \
  "T-HLP-02 set-profile custom bright 9"

# T-HLP-03: Valid reset-profile whitelist
for p in ac normal powersave custom; do
  assert_eq "0" "$(run_helper_rc reset-profile "$p")" \
    "T-HLP-03 reset-profile $p"
done

calls=$(cat "$SANDBOX/upm_calls.log")
assert_contains "$calls" "mode auto" "T-HLP-01 forwarded mode auto"
assert_contains "$calls" "mode powersave" "T-HLP-01 forwarded mode powersave"
assert_contains "$calls" "mode custom" "T-HLP-01 forwarded mode custom"
assert_contains "$calls" "set-profile ac cores 4" "T-HLP-02 forwarded cores"
assert_contains "$calls" "set-profile powersave freq 1500000" \
  "T-HLP-02 forwarded freq"
assert_contains "$calls" "set-profile custom bright 9" \
  "T-HLP-02 forwarded bright"
assert_contains "$calls" "reset-profile powersave" \
  "T-HLP-03 forwarded reset-profile"

# T-HLP-04..06: Reject ultra, invalid values, injection & unauthorized cmds
: > "$SANDBOX/upm_calls.log"
assert_eq "2" "$(run_helper_rc mode ultra)" "T-HLP-04 reject mode ultra"
assert_eq "2" "$(run_helper_rc set-profile ultra cores 4)" \
  "T-HLP-04 reject edit ultra"
assert_eq "2" "$(run_helper_rc reset-profile ultra)" \
  "T-HLP-04 reject reset ultra"
assert_eq "2" "$(run_helper_rc set-profile ac cores 3)" \
  "T-HLP-05 reject cores 3"
assert_eq "2" "$(run_helper_rc set-profile ac freq 1600000)" \
  "T-HLP-05 reject freq 1600000"
assert_eq "2" "$(run_helper_rc set-profile ac bright 1)" \
  "T-HLP-05 reject bright 1"
assert_eq "2" "$(run_helper_rc set-profile ac bright 4)" \
  "T-HLP-05 reject bright 4"
assert_eq "2" "$(run_helper_rc mode 'auto; id')" \
  "T-HLP-06 reject semicolon injection"
assert_eq "2" "$(run_helper_rc set-profile ac cores "1\$(whoami)")" \
  "T-HLP-06 reject cmdsub injection"
assert_eq "2" "$(run_helper_rc mode auto extra)" \
  "T-HLP-06 reject extra arg"
assert_eq "2" "$(run_helper_rc disable)" \
  "T-HLP-06 reject unknown subcmd"
assert_eq "" "$(cat "$SANDBOX/upm_calls.log")" \
  "T-HLP-04..06 never invoked UPM_BIN"

test_summary
