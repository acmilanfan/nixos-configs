#!/usr/bin/env bash
# Tests for ../resurrect-inline-strategy.sh, the override appended to
# tmux-resurrect's process_restore_helpers.sh.
#
# Contract under test:
#   - only the executable (first token) is matched, so an argument containing
#     another agent/tool name cannot trigger a second mapping
#   - the match must end at the token end, so nvim does not match nvimdiff
#   - exactly one restore command is printed; a newline would make tmux send
#     a second command
#   - arguments are everything after the first token, including paths that
#     contain the tool name
#
# Usage: bash nixos/home-manager/common/scripts/tests/resurrect-inline.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/resurrect-inline-strategy.sh"

inline_strategy_token="->"
inline_strategy_arguments_token="*"

_restore_list() {
  printf '%s\n' \
    '"~nvim->nvim *"' \
    '"~opencode2->agent-resume opencode *"' \
    '"~opencode->agent-resume opencode *"' \
    '"~claude->agent-resume claude *"' \
    '"~agy->agent-resume agy *"'
}
_get_proc_match_element() { printf '%s' "${1%%->*}"; }
_get_proc_restore_element() { printf '%s' "${1#*->}"; }

# shellcheck source=../resurrect-inline-strategy.sh
source "$SCRIPT"

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  fail=$((fail + 1))
}

run() {
  OUT=$(_get_inline_strategy "$1")
  RUN_EXIT=$?
}

check_restore() {
  local name=$1 cmd=$2 expected=$3
  run "$cmd"
  if [[ $RUN_EXIT -eq 0 && "$OUT" == "$expected" ]]; then
    ok "$name"
  else
    bad "$name" "exit=$RUN_EXIT expected [$expected] got [$OUT]"
  fi
  if [[ "$OUT" == *$'\n'* ]]; then
    bad "$name: one command only" "output contains a newline: [$OUT]"
  else
    ok "$name: one command only"
  fi
}

check_no_match() {
  local name=$1 cmd=$2
  run "$cmd"
  if [[ $RUN_EXIT -ne 0 && -z "$OUT" ]]; then
    ok "$name"
  else
    bad "$name" "exit=$RUN_EXIT output [$OUT]"
  fi
}

check_restore "nvim on opencode.nix is nvim only" \
  '/nix/store/x-neovim/bin/nvim nixos/home-manager/common/opencode.nix' \
  'nvim nixos/home-manager/common/opencode.nix'

check_restore "nvim argument containing nvim is preserved" \
  '/nix/store/x-neovim/bin/nvim dotfiles/nvim/init.lua' \
  'nvim dotfiles/nvim/init.lua'

check_restore "opencode2 keeps its session argument" \
  '/nix/store/x-opencode2/bin/opencode2 -s ses_123' \
  'agent-resume opencode -s ses_123'

check_restore "claude argument containing nvim stays with claude" \
  '/nix/store/x-claude/bin/claude "fix nvim"' \
  'agent-resume claude "fix nvim"'

check_restore "claude argument containing opencode stays with claude" \
  '/nix/store/x-claude/bin/claude fix opencode.nix' \
  'agent-resume claude fix opencode.nix'

check_restore "agy keeps its conversation argument" \
  '/nix/store/x-agy/bin/agy --conversation 1234-abcd' \
  'agent-resume agy --conversation 1234-abcd'

check_restore "opencode2 argument containing nvim stays with opencode" \
  '/nix/store/x-opencode2/bin/opencode2 -s ses_123 nvim' \
  'agent-resume opencode -s ses_123 nvim'

check_no_match "nvimdiff is not treated as nvim" \
  '/nix/store/x-neovim/bin/nvimdiff a b'

check_no_match "nvim in an argument does not select nvim" \
  'rg nvim'

check_no_match "nvim in an argument of another command does not select nvim" \
  'bash -c "nvim"'

run '/nix/store/x-neovim/bin/nvim'
if [[ $RUN_EXIT -eq 0 && "$OUT" == "nvim "* ]]; then
  ok "nvim without arguments restores nvim"
else
  bad "nvim without arguments restores nvim" "exit=$RUN_EXIT output [$OUT]"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
