#!/usr/bin/env bash
# Tests for ../tmux-sessionizer.
#
# Contract under test:
#   - inside tmux: create a missing session detached, then switch-client
#   - outside tmux: create a missing session detached, then attach-session
#     (never switch-client, which has no client to act on)
#   - an existing session is never recreated
#   - paths with spaces reach tmux as one -c argument
#   - dots in the basename become underscores in the session name
#   - hidden directories are not offered by the picker
#   - tech-envrc is called for project roots, not for ~/configs
#
# tmux, find, fzf, pgrep and tech-envrc are stubs, so no live multiplexer or
# project tree is needed. The hidden-directory case uses the real find.
#
# Usage: bash nixos/home-manager/common/scripts/tests/tmux-sessionizer.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/tmux-sessionizer"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/tmux-sessionizer-test.XXXXXX")
SHIM="$WORK/shim"
HOME_DIR="$WORK/home"
TMUX_LOG="$WORK/tmux.log"
TECH_LOG="$WORK/tech.log"
FZF_INPUT_LOG="$WORK/fzf-input.log"
mkdir -p "$SHIM" "$HOME_DIR/Projects" "$HOME_DIR/IdeaProjects" \
  "$HOME_DIR/configs" "$HOME_DIR/Work/IdeaProjects"
REAL_FIND=$(type -P find)

cat > "$SHIM/tmux" <<'SH'
#!/usr/bin/env bash
{
  printf 'tmux'
  printf ' [%s]' "$@"
  printf '\n'
} >> "$TMUX_LOG"
case "${1:-}" in
  has-session) exit "${HAS_SESSION:-1}" ;;
  new-session) exit 0 ;;
  switch-client) exit "${SWITCH_EXIT:-0}" ;;
  attach-session) exit "${ATTACH_EXIT:-0}" ;;
esac
exit 0
SH

cat > "$SHIM/pgrep" <<'SH'
#!/usr/bin/env bash
[ "${SERVER_RUNNING:-0}" = 1 ] || exit 1
printf '1234\n'
SH

cat > "$SHIM/find" <<'SH'
#!/usr/bin/env bash
if [ "${FIND_REAL:-0}" = 1 ]; then
  exec "$REAL_FIND" "$@"
fi
printf '%s\n' "${FIND_OUTPUT:-}"
SH

cat > "$SHIM/fzf" <<'SH'
#!/usr/bin/env bash
cat > "$FZF_INPUT_LOG"
[ -n "${FZF_SELECTION:-}" ] || exit 1
printf '%s\n' "$FZF_SELECTION"
SH

cat > "$SHIM/tech-envrc" <<'SH'
#!/usr/bin/env bash
{
  printf 'tech-envrc'
  printf ' [%s]' "$@"
  printf '\n'
} >> "$TECH_LOG"
SH

chmod +x "$SHIM"/*

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  fail=$((fail + 1))
}

has() { grep -qxF -- "$1" "$TMUX_LOG"; }
hasnt() { ! grep -qF -- "$1" "$TMUX_LOG"; }

check() {
  local name=$1 expected=$2 actual=$3
  if [[ "$actual" == "$expected" ]]; then
    ok "$name"
  else
    bad "$name" "expected [$expected], got [$actual]"
  fi
}

# run_sessionizer [args...]: resets logs, sets RUN_EXIT.
run_sessionizer() {
  : > "$TMUX_LOG"
  : > "$TECH_LOG"
  : > "$FZF_INPUT_LOG"
  (
    PATH="$SHIM:$PATH" \
    HOME="$HOME_DIR" \
    REAL_FIND="$REAL_FIND" \
    TMUX="${TMUX_SET:-}" \
    SERVER_RUNNING="${SERVER_RUNNING:-0}" \
    HAS_SESSION="${HAS_SESSION:-1}" \
    SWITCH_EXIT="${SWITCH_EXIT:-0}" \
    ATTACH_EXIT="${ATTACH_EXIT:-0}" \
    FZF_SELECTION="${FZF_SELECTION:-}" \
    FIND_OUTPUT="${FIND_OUTPUT:-}" \
    FIND_REAL="${FIND_REAL:-0}" \
    TMUX_LOG="$TMUX_LOG" \
    TECH_LOG="$TECH_LOG" \
    FZF_INPUT_LOG="$FZF_INPUT_LOG" \
    bash "$SCRIPT" "$@"
  ) > "$WORK/out" 2> "$WORK/err"
  RUN_EXIT=$?
}

reset_case() {
  TMUX_SET=""
  SERVER_RUNNING=0
  HAS_SESSION=1
  SWITCH_EXIT=0
  ATTACH_EXIT=0
  FZF_SELECTION=""
  FIND_OUTPUT=""
  FIND_REAL=0
}

PROJ="$HOME_DIR/Projects/proj"
mkdir -p "$PROJ" "$HOME_DIR/configs/cfg"

# --- inside tmux: missing session -------------------------------------------
reset_case
TMUX_SET=1
SERVER_RUNNING=1
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
check "inside missing: exits 0" 0 "$RUN_EXIT"
has "tmux [new-session] [-d] [-s] [proj] [-c] [$PROJ]" \
  && ok "inside missing: creates the session detached in the picked directory" \
  || bad "inside missing: creates the session detached in the picked directory" \
    "$(tr '\n' ';' < "$TMUX_LOG")"
has "tmux [switch-client] [-t] [proj]" \
  && ok "inside missing: switches the current client" \
  || bad "inside missing: switches the current client" "$(tr '\n' ';' < "$TMUX_LOG")"
hasnt "attach-session" \
  && ok "inside missing: does not attach" \
  || bad "inside missing: does not attach" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- inside tmux: existing session ------------------------------------------
reset_case
TMUX_SET=1
SERVER_RUNNING=1
HAS_SESSION=0
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
check "inside existing: exits 0" 0 "$RUN_EXIT"
hasnt "new-session" \
  && ok "inside existing: does not recreate the session" \
  || bad "inside existing: does not recreate the session" "$(tr '\n' ';' < "$TMUX_LOG")"
has "tmux [switch-client] [-t] [proj]" \
  && ok "inside existing: switches the current client" \
  || bad "inside existing: switches the current client" "$(tr '\n' ';' < "$TMUX_LOG")"
hasnt "attach-session" \
  && ok "inside existing: does not attach" \
  || bad "inside existing: does not attach" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- outside tmux: missing session, server running --------------------------
reset_case
SERVER_RUNNING=1
SWITCH_EXIT=1
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
check "outside missing: exits 0" 0 "$RUN_EXIT"
has "tmux [new-session] [-d] [-s] [proj] [-c] [$PROJ]" \
  && ok "outside missing: creates the session detached" \
  || bad "outside missing: creates the session detached" "$(tr '\n' ';' < "$TMUX_LOG")"
has "tmux [attach-session] [-t] [proj]" \
  && ok "outside missing: attaches the session" \
  || bad "outside missing: attaches the session" "$(tr '\n' ';' < "$TMUX_LOG")"
hasnt "switch-client" \
  && ok "outside missing: never calls switch-client" \
  || bad "outside missing: never calls switch-client" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- outside tmux: existing session -----------------------------------------
reset_case
SERVER_RUNNING=1
HAS_SESSION=0
SWITCH_EXIT=1
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
check "outside existing: exits 0" 0 "$RUN_EXIT"
hasnt "new-session" \
  && ok "outside existing: does not recreate the session" \
  || bad "outside existing: does not recreate the session" "$(tr '\n' ';' < "$TMUX_LOG")"
has "tmux [attach-session] [-t] [proj]" \
  && ok "outside existing: attaches the session" \
  || bad "outside existing: attaches the session" "$(tr '\n' ';' < "$TMUX_LOG")"
hasnt "switch-client" \
  && ok "outside existing: never calls switch-client" \
  || bad "outside existing: never calls switch-client" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- outside tmux: no server yet --------------------------------------------
reset_case
SERVER_RUNNING=0
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
check "outside no server: exits 0" 0 "$RUN_EXIT"
has "tmux [new-session] [-d] [-s] [proj] [-c] [$PROJ]" \
  && ok "outside no server: starts a detached session" \
  || bad "outside no server: starts a detached session" "$(tr '\n' ';' < "$TMUX_LOG")"
has "tmux [attach-session] [-t] [proj]" \
  && ok "outside no server: attaches the new session" \
  || bad "outside no server: attaches the new session" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- path with spaces -------------------------------------------------------
reset_case
SERVER_RUNNING=1
SWITCH_EXIT=1
SPACED="$HOME_DIR/Projects/my project/proj"
mkdir -p "$SPACED"
FZF_SELECTION="$SPACED"
FIND_OUTPUT="$SPACED"
run_sessionizer
check "spaced path: exits 0" 0 "$RUN_EXIT"
has "tmux [new-session] [-d] [-s] [proj] [-c] [$SPACED]" \
  && ok "spaced path: -c receives one argument" \
  || bad "spaced path: -c receives one argument" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- dot in the basename ----------------------------------------------------
reset_case
TMUX_SET=1
SERVER_RUNNING=1
DOTTED="$HOME_DIR/Projects/my.project"
mkdir -p "$DOTTED"
FZF_SELECTION="$DOTTED"
FIND_OUTPUT="$DOTTED"
run_sessionizer
check "dotted basename: exits 0" 0 "$RUN_EXIT"
has "tmux [switch-client] [-t] [my_project]" \
  && ok "dotted basename: dot becomes underscore" \
  || bad "dotted basename: dot becomes underscore" "$(tr '\n' ';' < "$TMUX_LOG")"

# --- hidden directories -----------------------------------------------------
reset_case
SERVER_RUNNING=1
HAS_SESSION=0
FIND_REAL=1
FZF_SELECTION="$PROJ"
mkdir -p "$HOME_DIR/Projects/.hidden"
run_sessionizer
check "hidden dirs: exits 0" 0 "$RUN_EXIT"
if grep -qxF -- "$HOME_DIR/Projects/.hidden" "$FZF_INPUT_LOG"; then
  bad "hidden dirs: picker omits .hidden" "found .hidden in picker input"
else
  ok "hidden dirs: picker omits .hidden"
fi
if grep -qxF -- "$PROJ" "$FZF_INPUT_LOG"; then
  ok "hidden dirs: picker keeps the visible project"
else
  bad "hidden dirs: picker keeps the visible project" "missing $PROJ"
fi

# --- tech-envrc only under project roots ------------------------------------
reset_case
TMUX_SET=1
SERVER_RUNNING=1
HAS_SESSION=0
FZF_SELECTION="$PROJ"
FIND_OUTPUT="$PROJ"
run_sessionizer
if grep -qxF -- "tech-envrc [$PROJ]" "$TECH_LOG"; then
  ok "tech-envrc: called for a project"
else
  bad "tech-envrc: called for a project" "$(tr '\n' ';' < "$TECH_LOG")"
fi

reset_case
TMUX_SET=1
SERVER_RUNNING=1
HAS_SESSION=0
CFG="$HOME_DIR/configs/cfg"
FZF_SELECTION="$CFG"
FIND_OUTPUT="$CFG"
run_sessionizer
if [[ -s "$TECH_LOG" ]]; then
  bad "tech-envrc: not called for ~/configs" "$(tr '\n' ';' < "$TECH_LOG")"
else
  ok "tech-envrc: not called for ~/configs"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
