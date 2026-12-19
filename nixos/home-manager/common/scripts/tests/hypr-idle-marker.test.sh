#!/usr/bin/env bash
# Tests for the managed hypridle input-idle marker helper.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hypr-idle-marker.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MARKER="$SCRIPT_DIR/hypr-idle-marker"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hypr-idle-marker-test.XXXXXX")" && pwd -P)
RUNTIME="$WORK/run"
mkdir -p "$RUNTIME"
trap 'rm -rf "$WORK"' EXIT

FAIL=0
check() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n' "$label"
    FAIL=1
  fi
}

if [ ! -f "$MARKER" ]; then
  printf 'FAIL helper missing: %s\n' "$MARKER"
  exit 1
fi

run_marker() {
  XDG_RUNTIME_DIR="$RUNTIME" bash "$MARKER" "$@" >/dev/null 2>&1
}

# --- runtime directory required -------------------------------------------
for args in "mark hypridle-idle-2s" "unmark hypridle-idle-2s" "clear"; do
  # shellcheck disable=SC2086
  if env -u XDG_RUNTIME_DIR bash "$MARKER" $args >/dev/null 2>&1; then
    check "unset XDG_RUNTIME_DIR rejects: $args" false
  else
    check "unset XDG_RUNTIME_DIR rejects: $args" true
  fi
  # shellcheck disable=SC2086
  if XDG_RUNTIME_DIR="" bash "$MARKER" $args >/dev/null 2>&1; then
    check "empty XDG_RUNTIME_DIR rejects: $args" false
  else
    check "empty XDG_RUNTIME_DIR rejects: $args" true
  fi
done

if XDG_RUNTIME_DIR="$WORK/no-such-dir" bash "$MARKER" mark hypridle-idle-2s >/dev/null 2>&1; then
  check "missing XDG_RUNTIME_DIR directory rejected" false
else
  check "missing XDG_RUNTIME_DIR directory rejected" true
fi
check "missing XDG_RUNTIME_DIR directory not created" test ! -e "$WORK/no-such-dir"
check "no marker created under /tmp fallback" test ! -e /tmp/hypridle-idle-2s -a ! -e /tmp/hyprlock-absence-idle

# --- mark / unmark / clear --------------------------------------------------
run_marker mark hypridle-idle-2s
rc1=$?
check "mark short marker" test "$rc1" -eq 0 -a -f "$RUNTIME/hypridle-idle-2s"
run_marker mark hyprlock-absence-idle
rc2=$?
check "mark absence marker" test "$rc2" -eq 0 -a -f "$RUNTIME/hyprlock-absence-idle"
run_marker mark hypridle-idle-2s
check "repeat mark succeeds" test "$?" -eq 0

printf 'keep\n' > "$RUNTIME/other"
run_marker unmark hypridle-idle-2s
check "unmark removes short marker" test "$?" -eq 0 -a ! -e "$RUNTIME/hypridle-idle-2s"
run_marker unmark hypridle-idle-2s
check "unmark missing succeeds" test "$?" -eq 0

run_marker mark hypridle-idle-2s
run_marker clear
check "clear removes both managed markers" \
  test "$?" -eq 0 -a ! -e "$RUNTIME/hypridle-idle-2s" -a ! -e "$RUNTIME/hyprlock-absence-idle"
check "clear preserves unrelated files" test -f "$RUNTIME/other"
run_marker clear
check "clear with no markers succeeds" test "$?" -eq 0

# --- strict validation ------------------------------------------------------
for bad_name in foo '../escape' 'a/b' '.' '..' ''; do
  if run_marker mark "$bad_name"; then
    check "mark rejects unmanaged name '$bad_name'" false
  else
    check "mark rejects unmanaged name '$bad_name'" true
  fi
  if run_marker unmark "$bad_name"; then
    check "unmark rejects unmanaged name '$bad_name'" false
  else
    check "unmark rejects unmanaged name '$bad_name'" true
  fi
done
check "path-like name cannot escape runtime dir" test ! -e "$WORK/escape"

if run_marker mark; then
  check "mark missing name rejected" false
else
  check "mark missing name rejected" true
fi
if run_marker mark hypridle-idle-2s extra; then
  check "mark extra argument rejected" false
else
  check "mark extra argument rejected" true
fi
if run_marker unmark; then
  check "unmark missing name rejected" false
else
  check "unmark missing name rejected" true
fi
if run_marker unmark hypridle-idle-2s extra; then
  check "unmark extra argument rejected" false
else
  check "unmark extra argument rejected" true
fi
if run_marker clear extra; then
  check "clear extra argument rejected" false
else
  check "clear extra argument rejected" true
fi
if run_marker; then
  check "missing subcommand rejected" false
else
  check "missing subcommand rejected" true
fi
if run_marker bogus hypridle-idle-2s; then
  check "unknown subcommand rejected" false
else
  check "unknown subcommand rejected" true
fi

if [ "$FAIL" -ne 0 ]; then
  echo "hypr-idle-marker tests failed"
  exit 1
fi
echo "hypr-idle-marker tests passed"
