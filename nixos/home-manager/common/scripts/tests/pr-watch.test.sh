#!/usr/bin/env bash
# Regression tests for ../pr-watch: comment wakes, and which panes it types into.
#
# A failed read of the inline review comments (REST) on the first cycle used
# to leave them out of the "already seen" set, so a comment from before the
# watch started was announced as new once the read worked again.
#
# gh and tmux are stubs; a counter file drives the cycles:
#   1: inline comments fail, rc1 (from before the watch) exists
#   2: inline comments work: rc1 must stay quiet
#   3: rc2 arrives: it must be announced
#   4: the PR is closed, which ends the watch
#
# The pane cases replay the same cycles with another foreground process and
# @agent_state marker: a marker outlives a killed agent, so on its own it must
# never get text and Enter typed into the shell that is left.
#
# Usage: bash nixos/home-manager/common/scripts/tests/pr-watch.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/pr-watch-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
mkdir -p "$SHIM"
export WORK
unset OPENCODE_SESSION_ID

cat > "$SHIM/gh" <<'SH'
#!/usr/bin/env bash
cycle=$(cat "$WORK/cycle" 2>/dev/null || echo 0)
case "$*" in
  "pr view "*"--json number,url,headRepositoryOwner,headRepository")
    [[ ${CHANGE:-} == resolve ]] && touch "$WORK/switched"
    echo '{"number":7,"url":"https://github.com/o/r/pull/7"}' ;;
  "pr view https://github.com/o/r/pull/7 --json"*)
    cycle=$((cycle + 1)); echo "$cycle" > "$WORK/cycle"
    end=4; [[ ${CHANGE:-} == stale-gap || ${CHANGE:-} == held ]] && end=5
    state=OPEN; [ "$cycle" -ge "$end" ] && state=CLOSED
    printf '{"state":"%s","mergeable":"MERGEABLE","headRefOid":"abc1234","statusCheckRollup":[],"comments":[],"reviews":[]}\n' "$state" ;;
  "api user --jq .login") echo me ;;
  "api repos/o/r/pulls/7/comments --paginate")
    case "$cycle" in
      1) exit 1 ;;
      2) echo '[{"id":1,"user":{"login":"bob"}}]' ;;
      *) echo '[{"id":1,"user":{"login":"bob"}},{"id":2,"user":{"login":"bob"}}]' ;;
    esac ;;
  "api repos/o/r/pulls/7/comments/"*)
    [[ ${CHANGE:-} == before-text ]] && touch "$WORK/switched"
    echo '{"id":2,"user":{"login":"bob"},"author_association":"MEMBER","body":"please fix"}' ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
SH
cat > "$SHIM/tmux" <<'SH'
#!/usr/bin/env bash
cmd=${PANE_CMD-claude} id=ses_A state=${PANE_STATE-done} mode=0
[[ $cmd == *opencode* ]] || id=""
if [[ -f $WORK/switched ]]; then
  case ${CHANGE:-} in
    process) ;;
    shell) cmd=zsh ;;
    busy) state=needs-input ;;
    mode) mode=1 ;;
    *) id=ses_B ;;
  esac
fi
if [[ ${CHANGE:-} == held && -e $WORK/cycle && $(cat "$WORK/cycle") == 3 ]]; then
  state=needs-input
fi
if [[ ${CHANGE:-} == stale-gap && -e $WORK/cycle ]]; then
  case $(cat "$WORK/cycle") in
    3) cmd=zsh ;;
    4) cmd=opencode2 id=ses_B ;;
  esac
fi
case "$1" in
  display)
    fmt=${!#}
    fmt=${fmt//'#{pid}'/987}
    fmt=${fmt//'#{pane_id}'/%1}
    fmt=${fmt//'#{pane_pid}'/123}
    fmt=${fmt//'#{pane_current_command}'/$cmd}
    fmt=${fmt//'#{pane_in_mode}'/$mode}
    fmt=${fmt//'#{@agent_state}'/$state}
    echo "${fmt//'#{@opencode-session}'/$id}" ;;
  show) echo "$state" ;;
  send-keys)
    shift; printf '%s\n' "$*" >> "$WORK/typed"
    cat "$WORK/cycle" >> "$WORK/when"
    case ${CHANGE:-} in before-enter|shell|busy|mode|process) touch "$WORK/switched" ;; esac ;;
  run-shell)
    [[ ${CHANGE:-} == detach ]] && touch "$WORK/switched"
    bash -c "$3" ;;
esac
SH
cat > "$SHIM/sleep" <<'SH'
#!/usr/bin/env bash
# Simulate a TUI sample after the request. The ordinary tmux marker deliberately
# remains ses_A, even if the user switched immediately after the previous tick.
[[ $1 == 0.05 ]] || exit 0
for request in "$XDG_STATE_HOME/pr-watch/routes-987-%1/"????????; do
  [[ -d "$request" ]] || continue
  echo "${request##*/}" >> "$WORK/requests"
  route=ses_A
  case ${CHANGE:-} in
    no-ack) exit 0 ;;
    stale-text) route=ses_B ;;
    stale-enter) [[ -e "$WORK/typed" ]] && route=ses_B ;;
    lost-ack) [[ -e "$WORK/typed" ]] && exit 0 ;;
  esac
  printf '%s:done\n' "$route" > "$request/ack"
done
exit 0
SH
cat > "$SHIM/ps" <<'SH'
#!/usr/bin/env bash
if [[ ${CHANGE:-} == process && -e $WORK/switched ]]; then echo 789; else echo 456; fi
SH
chmod +x "$SHIM"/*

XDG_STATE_HOME="$WORK/state" PATH="$SHIM:$PATH" \
  bash "$SCRIPT_DIR/pr-watch" --pane %1 --interval 0 --foreground > "$WORK/log" 2>&1
code=$?

pass=0 fail=0
check() { # check <name> <condition...>
  local name=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"; pass=$((pass + 1))
  else
    printf 'FAIL  %s\n' "$name"; fail=$((fail + 1))
  fi
}
typed() { grep -c -- "$1" "$WORK/typed" 2>/dev/null || true; }

check "watch ends when the PR closes" test "$code" -eq 0
check "failed inline read is logged" grep -q 'comments skipped this cycle' "$WORK/log"
check "exactly one comment wake" test "$(typed 'new comment from')" -eq 1
check "the new comment is the one announced" grep -q 'new comment from bob: please fix' "$WORK/typed"

# pane_case <dir> <pane_current_command> <@agent_state>
pane_case() {
  local dir="$WORK/$1"
  mkdir -p "$dir"
  WORK="$dir" PANE_CMD="$2" PANE_STATE="$3" XDG_STATE_HOME="$dir/state" PATH="$SHIM:$PATH" \
    bash "$SCRIPT_DIR/pr-watch" --pane %1 --interval 0 --foreground > "$dir/log" 2>&1
}
not_typed() { [ ! -e "$WORK/$1/typed" ]; }
woken() { grep -q 'new comment from bob' "$WORK/$1/typed" 2>/dev/null; }

pane_case stale-shell zsh idle
check "a stale marker does not get text typed into a shell" not_typed stale-shell
check "a marked shell cannot start a watch" grep -q 'no longer runs an agent, stopping' "$WORK/stale-shell/log"

pane_case plain-shell zsh ""
check "an unmarked shell gets nothing typed" not_typed plain-shell
check "an unmarked shell ends the watch" grep -q 'no longer runs an agent, stopping' "$WORK/plain-shell/log"

# macOS tmux cuts the names to 15 characters
i=0
for cmd in claude .claude-wrapped opencode .opencode-wrapped .opencode-wrapp \
  opencode2 .opencode2-wrapped .opencode2-wrap agy antigravity; do
  i=$((i + 1))
  pane_case "agent-$i" "$cmd" ""
  check "an unmarked $cmd pane is woken" woken "agent-$i"
done

OPENCODE_SESSION_ID=ses_other pane_case caller opencode2 "done"
check "caller is already in a different session" not_typed caller
OPENCODE_SESSION_ID=ses_A pane_case wrong-agent claude "done"
check "OpenCode cannot initiate a watch on another agent" test "$?" -ne 0
check "wrong agent receives nothing" not_typed wrong-agent
for change in stale-text no-ack; do
  CHANGE=$change pane_case "$change" opencode2 "done"
  check "$change: stale marker cannot authorize typing" not_typed "$change"
done
for change in stale-enter lost-ack; do
  CHANGE=$change pane_case "$change" opencode2 "done"
  check "$change: confirmed text is left unsubmitted" test "$(wc -l < "$WORK/$change/typed")" -eq 1
done
OPENCODE_SESSION_ID=ses_A pane_case acknowledged opencode2 "done"
check "two independent samples allow delivery" test "$(sort -u "$WORK/acknowledged/requests" | wc -l)" -eq 2
check "confirmed session receives Enter" grep -qxF -- '-t %1 Enter' "$WORK/acknowledged/typed"
routes="$WORK/acknowledged/state/pr-watch/routes-987-%1"
check "another watcher can allocate a request after its peer finishes" test -d "$routes"
check "completed requests leave no acknowledgements" test -z "$(find "$routes" -mindepth 1 -print 2>/dev/null)"
CHANGE=held pane_case held opencode2 "done"
check "a pending question holds text and Enter until this session is idle" \
  test "$(cat "$WORK/held/when")" = $'4\n4'
for change in resolve before-text stale-gap; do
  CHANGE=$change pane_case "$change" opencode2 "done"
  check "$change: never type into the replacement session" not_typed "$change"
done
for change in before-enter shell busy mode process; do
  CHANGE=$change pane_case "$change" opencode2 "done"
  check "$change: sent text to the original session" woken "$change"
  check "$change: no submission or retry after target changed" test "$(wc -l < "$WORK/$change/typed")" -eq 1
done

# The detached worker must inherit the original target, even if a different
# conversation is open by the time run-shell starts the worker.
for change in detach unchanged; do
  dir="$WORK/$change"
  mkdir "$dir"
  cp "$SCRIPT_DIR/pr-watch" "$dir/pr-watch"
  chmod +x "$dir/pr-watch"
  XDG_STATE_HOME="$dir/state" WORK="$dir" CHANGE=$change PATH="$SHIM:$PATH" PANE_CMD=opencode2 \
    "$dir/pr-watch" --pane %1 --interval 0 > "$dir/log" 2>&1
done
check "an unchanged detached worker delivers" woken unchanged
check "the fake detached worker ran" test -e "$WORK/detach/switched"
check "the detached worker cannot adopt the replacement" not_typed detach

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'log:\n'; cat "$WORK/log"; printf 'typed:\n'; cat "$WORK/typed" 2>/dev/null
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
rm -rf "$WORK"
