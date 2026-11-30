#!/usr/bin/env bash
# Tests for the @agent-title window-status expression in before-plugins.conf.
#
# Contract under test:
#   - a tracked agent's decorated title is cleaned ("✳ Fix" -> "Fix")
#   - an OpenCode title is shown, truncated to 30 columns
#   - empty, hostname and decoration-only titles fall back to the window name
#   - the OpenCode fallback still works when @agent_state is missing
#   - an untracked, non-OpenCode title falls back to the window name
#   - the option is evaluated per window, so two windows can differ
#
# Uses a private tmux server on an explicit socket; the user's server is
# untouched. The test is run by the flake's macOS script-tests and can be run
# by hand on Linux.
#
# Usage: bash nixos/home-manager/common/scripts/tests/tmux-status-format.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CONF="$SCRIPT_DIR/../tmux/before-plugins.conf"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/tmux-status-format-test.XXXXXX")
SOCKET="$WORK/tmux.sock"

cleanup() { tmux -S "$SOCKET" kill-server 2>/dev/null || true; }
trap cleanup EXIT

command -v tmux >/dev/null 2>&1 || {
  printf 'tmux not found\n' >&2
  exit 1
}

cat > "$WORK/tmux-test.conf" <<'EOF'
set -g base-index 1
set -g pane-base-index 1
setw -g automatic-rename off
EOF

tmux -S "$SOCKET" -f "$WORK/tmux-test.conf" new-session -d -s test -n win 'sleep 60'
tmux -S "$SOCKET" new-window -d -t test -n win2 'sleep 60'
tmux -S "$SOCKET" source-file "$CONF"

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  fail=$((fail + 1))
}

check() {
  local name=$1 expected=$2 actual=$3
  if [[ "$actual" == "$expected" ]]; then
    ok "$name"
  else
    bad "$name" "expected [$expected], got [$actual]"
  fi
}

title_expr=$(tmux -S "$SOCKET" show -gv @agent-title)
if [[ -z "$title_expr" ]]; then
  bad "config defines @agent-title" "empty option"
  printf '\n%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi

for opt in window-status-format window-status-current-format; do
  value=$(tmux -S "$SOCKET" show -gv "$opt")
  if [[ "$value" == *'#{E:@agent-title}'* ]]; then
    ok "$opt uses @agent-title"
  else
    bad "$opt uses @agent-title" "$value"
  fi
done

host=$(tmux -S "$SOCKET" display -p '#{host}')
host_short=$(tmux -S "$SOCKET" display -p '#{host_short}')

set_state() {
  local state=$1 pane=$2
  if [[ -n $state ]]; then
    tmux -S "$SOCKET" set -p -t "$pane" @agent_state "$state"
  else
    tmux -S "$SOCKET" set -p -u -t "$pane" @agent_state
  fi
}

set_title() {
  tmux -S "$SOCKET" select-pane -t "$2" -T "$1"
}

evaluate() {
  tmux -S "$SOCKET" display -p -t "$1" "$title_expr"
}

# Window 1: tracked agent titles.
set_state running test:1.1
set_title '✳ Fix the bug' test:1.1
check "decorated tracked title is cleaned" 'Fix the bug' "$(evaluate test:1.1)"

set_title 'OC | Check linux-desktop-review.md' test:1.1
check "tracked OpenCode title is truncated to 30" \
  'OC | Check linux-desktop-revie' "$(evaluate test:1.1)"

set_title '' test:1.1
check "empty title falls back to window name" 'win' "$(evaluate test:1.1)"

set_title "$host" test:1.1
check "host title falls back to window name" 'win' "$(evaluate test:1.1)"

set_title "$host_short" test:1.1
check "short host title falls back to window name" 'win' "$(evaluate test:1.1)"

set_title '✳ ' test:1.1
check "decoration-only title falls back to window name" 'win' "$(evaluate test:1.1)"

# OpenCode keeps its title without a hook state; other agents do not.
set_state '' test:1.1
set_title 'OC | Check linux-desktop-review.md' test:1.1
check "OpenCode title works without @agent_state" \
  'OC | Check linux-desktop-revie' "$(evaluate test:1.1)"

set_title '✳ Fix the bug' test:1.1
check "untracked non-OpenCode title falls back" 'win' "$(evaluate test:1.1)"

# Finished/seen agents keep their title.
set_state idle test:1.1
set_title 'Fix the bug' test:1.1
check "idle tracked title is shown" 'Fix the bug' "$(evaluate test:1.1)"

# Width cap.
set_state running test:1.1
set_title 'A very long session title that should be truncated' test:1.1
long=$(
  evaluate test:1.1)
check "long title is capped at 30 columns" \
  'A very long session title that' "$long"
check "capped title length is 30" 30 "${#long}"

# Window 2 uses its own pane state/title.
set_state running test:2.1
set_title '✳ Second window' test:2.1
check "second window has its own title" 'Second window' "$(evaluate test:2.1)"
set_state '' test:2.1
check "second window falls back after state is cleared" 'win2' "$(evaluate test:2.1)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
