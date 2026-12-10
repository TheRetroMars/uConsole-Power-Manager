#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
shopt -s nullglob

shell_files=()
for f in \
  "$REPO_ROOT/install.sh" \
  "$REPO_ROOT/install_usm.sh" \
  "$REPO_ROOT/install_kernel_mon.sh" \
  "$REPO_ROOT"/src/*.sh \
  "$REPO_ROOT"/src/lib/*.sh \
  "$REPO_ROOT"/src/i18n/*.sh \
  "$REPO_ROOT"/src/hooks/*.sh \
  "$REPO_ROOT"/tests/*.sh \
  "$REPO_ROOT"/tests/lib/*.sh \
  "$REPO_ROOT"/tests/cases/*.sh \
  "$REPO_ROOT"/tests/manual/*.sh \
  "$REPO_ROOT"/tests/mocks/*; do
  if [ -f "$f" ]; then
    shell_files+=("$f")
  fi
done

length_files=("${shell_files[@]}")
if [ -f "$REPO_ROOT/conf/upm.conf" ]; then
  length_files+=("$REPO_ROOT/conf/upm.conf")
fi
if [ -f "$REPO_ROOT/conf/profiles.conf" ]; then
  length_files+=("$REPO_ROOT/conf/profiles.conf")
fi
for uif in "$REPO_ROOT"/ui/upm_tray/*.c \
           "$REPO_ROOT"/ui/upm_tray/*.h \
           "$REPO_ROOT/ui/upm_tray/Makefile"; do
  if [ -f "$uif" ]; then
    length_files+=("$uif")
  fi
done
for doc in "$REPO_ROOT/README.md" "$REPO_ROOT/DESIGN.md"; do
  if [ -f "$doc" ]; then
    length_files+=("$doc")
  fi
done

overall_rc=0

printf '=== 1. Syntax check (bash -n) ===\n'
for f in "${shell_files[@]}"; do
  if ! bash -n "$f"; then
    printf 'FAIL [bash -n]: %s\n' "$f"
    overall_rc=1
  fi
done

printf '=== 2. Static analysis (shellcheck) ===\n'
if ! command -v shellcheck >/dev/null 2>&1; then
  printf 'FAIL: shellcheck is not installed.\n'
  overall_rc=1
else
  if ! shellcheck -x -P SCRIPTDIR "${shell_files[@]}"; then
    printf 'FAIL [shellcheck]\n'
    overall_rc=1
  fi
fi

printf '=== 3. Line length check (<= 80 chars) ===\n'
for f in "${length_files[@]}"; do
  lineno=0
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    if [[ "$line" =~ https?:// ]]; then
      continue
    fi
    if [ "${#line}" -gt 80 ]; then
      printf 'FAIL [>80 chars] %s:%d (%d chars)\n' \
        "$f" "$lineno" "${#line}"
      overall_rc=1
    fi
  done < "$f"
done

printf '=== 4. Repository permission check (no +x) ===\n'
perm_dirs=("$REPO_ROOT/src" "$REPO_ROOT/tests")
if [ -d "$REPO_ROOT/kernel" ]; then
  perm_dirs+=("$REPO_ROOT/kernel")
fi
if [ -d "$REPO_ROOT/ui" ]; then
  perm_dirs+=("$REPO_ROOT/ui")
fi
exec_files=$(find "${perm_dirs[@]}" -type f -perm /111)
if [ -n "$exec_files" ]; then
  printf 'FAIL [exec bit set]:\n%s\n' "$exec_files"
  overall_rc=1
fi

printf '=== 5. Test cases ===\n'
passed_cases=0
failed_cases=0
for tc in "$REPO_ROOT"/tests/cases/test_*.sh; do
  printf -- '--- Running %s ---\n' "${tc#"$REPO_ROOT/"}"
  if bash "$tc"; then
    passed_cases=$((passed_cases + 1))
  else
    failed_cases=$((failed_cases + 1))
    overall_rc=1
  fi
done

printf '=== Overall: %d cases passed, %d cases failed ===\n' \
  "$passed_cases" "$failed_cases"
exit "$overall_rc"
