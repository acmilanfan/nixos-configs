#!/usr/bin/env bash
# Regression tests for ../worktree-remove (fuzzy worktree removal).
#
# Bugs covered (found 2026-10-15):
#  1. Untracked-only worktrees were not treated as dirty: the check used
#     `git diff` / `git diff --cached`, which ignore untracked files. git then
#     refused `worktree remove` without --force, so the worktree stayed.
#  2. git's exit status was ignored, so the script printed "Removed: <path>"
#     and exited 0 even when nothing was removed.
#  3. The worktree list was parsed with awk '{print $2}', which cut paths at
#     the first space, so such a worktree was never offered.
#  4. The force retry passed one --force, but a locked worktree needs two.
#  5. Removal killed nvim processes in the worktree before git accepted removal.
#  6. A failed `git status` inspection could look clean and lead to removal.
#
# Notes on the harness:
#  - fzf and tmux are stubbed, since selection/session handling is interactive;
#    no real tmux server is queried or killed.
#  - Interactive answers use a pseudo-terminal; piped input must never consent.
#  - The scratch root is resolved with `pwd -P`, because git canonicalizes
#    macOS /var/folders/... paths to /private/var/folders/... in its output.
#
# Usage: bash nixos/home-manager/common/scripts/tests/worktree-remove.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/worktree-remove"
REAL_GIT=$(command -v git)

WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/worktree-remove-test.XXXXXX")" && pwd -P)
ARGS_LOG="$WORK/git-remove-args"
SHIM="$WORK/shim"
GIT_SHIM="$WORK/shim-git"
mkdir -p "$SHIM" "$GIT_SHIM" "$WORK/home"

export HOME="$WORK/home"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file

# fzf stand-in: print the path the test selected, but only if it was among
# the candidates (as with the real fzf), so list parsing is covered too.
cat > "$SHIM/fzf" <<'SH'
#!/usr/bin/env bash
grep -qxF -- "$SELECTED" && printf '%s\n' "$SELECTED"
exit 0
SH

# git stand-in: records `worktree remove` calls and fails them, so the
# "removal failed" paths can be exercised without harming a real checkout.
# Every other call goes to the real git.
cat > "$GIT_SHIM/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" worktree remove "*)
    printf '%s\n' "\$*" >> "$ARGS_LOG"
    echo "fatal: simulated removal failure" >&2
    exit 128
    ;;
esac
exec "$REAL_GIT" "\$@"
SH
cat > "$SHIM/tmux" <<'SH'
#!/usr/bin/env bash
[[ -n "${SESSION_LOG:-}" ]] || exit 1
case "$1" in
  has-session) exit 0 ;;
  kill-session) echo "$*" >> "$SESSION_LOG" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$SHIM/fzf" "$SHIM/tmux" "$GIT_SHIM/git"

cat > "$WORK/tty-run.py" <<'PY'
import os, pty, subprocess, sys

master, slave = pty.openpty()
os.write(master, sys.stdin.buffer.read())
sys.exit(subprocess.run(sys.argv[1:], stdin=slave, timeout=15).returncode)
PY

KILL_LOG="$WORK/kill-log"
BASH_ENV_FILE="$WORK/bash-env"
# `kill` is a shell builtin, so a PATH stub only wins once the builtin is
# disabled in the script's own shell.
printf 'enable -n kill\n' > "$BASH_ENV_FILE"

# pgrep/lsof/kill stand-ins: two fake nvim PIDs (verified unused before the
# case runs), 999991 with its cwd inside $WT and 999992 elsewhere, and any
# signal recorded instead of sent. The lsof stub mirrors the real formats:
# `-a -p PID -d cwd -F n` prints only the cwd record, while `-p PID -F n`
# lists every open file.
write_proc_shims() {
  local dir=$1
  mkdir -p "$dir"
  cat > "$dir/pgrep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 999991 999992
SH
  cat > "$dir/lsof" <<SH
#!/usr/bin/env bash
pid=""; want_cwd=0
while (( \$# )); do
  case \$1 in
    -p) pid=\$2; shift 2 ;;
    -d) [[ \${2:-} == cwd ]] && want_cwd=1; shift 2 ;;
    *) shift ;;
  esac
done
case \$pid in
  999991) cwd=$WT ;;
  999992) cwd=/somewhere/else ;;
  *) exit 1 ;;
esac
if (( want_cwd )); then
  printf 'p%s\nfcwd\nn%s\n' "\$pid" "\$cwd"
else
  printf 'p%s\nfcwd\nn%s\nftxt\nn/nix/store/example/bin/nvim\nf2\nn/dev/null\n' "\$pid" "\$cwd"
fi
SH
  cat > "$dir/kill" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "$KILL_LOG"
SH
  chmod +x "$dir/pgrep" "$dir/lsof" "$dir/kill"
}

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  fail=$((fail + 1))
}

# fixture <name>: main worktree plus one linked worktree, both clean.
fixture() {
  MAIN="$WORK/$1/main"
  WT="$WORK/$1/wt-$1"
  mkdir -p "$MAIN"
  git -C "$MAIN" init -q
  echo base > "$MAIN/file.txt"
  git -C "$MAIN" add file.txt
  git -C "$MAIN" commit -qm base
  git -C "$MAIN" worktree add -q "$WT" -b "feat-${1// /-}"
}

# run_script <stdin> [fake-git] [extra-shim-dir] [args...] — runs from inside
# the selected worktree. Sets RUN_EXIT, RUN_OUT (stdout) and RUN_ERR (stderr).
run_script() {
  local input=$1 fakegit=${2:-} extra=${3:-}
  local path="$SHIM:$SCRIPT_DIR:$PATH"
  local -a runner=(bash "$SCRIPT" "${@:4}")
  if [[ "${USE_TTY:-}" == 1 ]]; then
    runner=(python3 "$WORK/tty-run.py" "${runner[@]}")
  fi
  local -a envs=(SELECTED="$WT")
  [[ -n "$fakegit" ]] && path="$GIT_SHIM:$path"
  if [[ -n "$extra" ]]; then
    path="$extra:$path"
    envs+=(BASH_ENV="$BASH_ENV_FILE")
  fi
  envs+=(PATH="$path")
  ( cd "$WT" && printf '%b' "$input" | env "${envs[@]}" "${runner[@]}" ) \
    > "$WORK/out" 2> "$WORK/err"
  RUN_EXIT=$?
  RUN_OUT=$(cat "$WORK/out")
  RUN_ERR=$(cat "$WORK/err")
}
run_tty() { USE_TTY=1 run_script "$@"; }

listed() { git -C "$MAIN" worktree list | grep -qF "$WT"; }
attempts() {
  [[ -f "$ARGS_LOG" ]] && wc -l < "$ARGS_LOG" | tr -d ' ' || echo 0
}
attempt() { sed -n "${1}p" "$ARGS_LOG" 2>/dev/null; }

case_untracked_decline() {
  echo "== untracked-only worktree, decline removal =="
  fixture untracked-decline
  echo scratch > "$WT/scratch.txt"
  rm -f "$ARGS_LOG"
  run_tty 'n\n' fake-git
  [[ "$(attempts)" == 0 ]] &&
    ok "untracked-only worktree is treated as dirty (no removal attempted)" ||
    bad "untracked-only worktree is treated as dirty (no removal attempted)" \
        "git was asked to remove anyway: $(attempt 1)"
  [[ "$RUN_OUT" != *"Removed:"* ]] &&
    ok "declined removal is not reported as removed" ||
    bad "declined removal is not reported as removed" "stdout: $RUN_OUT"
  listed && [[ -f "$WT/scratch.txt" ]] &&
    ok "declined worktree and its untracked file are untouched" ||
    bad "declined worktree and its untracked file are untouched" \
        "listed=$(listed && echo yes || echo no) scratch=$([[ -f "$WT/scratch.txt" ]] && echo yes || echo no)"
  [[ $RUN_EXIT -eq 0 ]] &&
    ok "declining exits 0" ||
    bad "declining exits 0" "exit $RUN_EXIT"
}

case_untracked_accept() {
  echo "== untracked-only worktree, accept removal =="
  fixture untracked-accept
  echo scratch > "$WT/scratch.txt"
  run_tty 'y\n'
  [[ "$RUN_OUT" == *"Removed:"* ]] &&
    ok "accepted removal is reported" ||
    bad "accepted removal is reported" "stdout: $RUN_OUT stderr: $RUN_ERR"
  ! listed && [[ ! -d "$WT" ]] &&
    ok "accepted worktree is actually gone" ||
    bad "accepted worktree is actually gone" \
        "listed=$(listed && echo yes || echo no) dir=$([[ -d "$WT" ]] && echo yes || echo no)"
  [[ $RUN_EXIT -eq 0 ]] &&
    ok "successful removal exits 0" ||
    bad "successful removal exits 0" "exit $RUN_EXIT stderr: $RUN_ERR"
}

case_tracked_decline() {
  echo "== tracked modification, decline removal (existing behaviour) =="
  fixture tracked-decline
  echo changed >> "$WT/file.txt"
  rm -f "$ARGS_LOG"
  run_tty 'n\n' fake-git
  [[ "$(attempts)" == 0 ]] &&
    ok "tracked changes still count as dirty" ||
    bad "tracked changes still count as dirty" "git was asked to remove anyway: $(attempt 1)"
  [[ "$RUN_OUT" != *"Removed:"* ]] &&
    ok "declined tracked worktree is not reported as removed" ||
    bad "declined tracked worktree is not reported as removed" "stdout: $RUN_OUT"
  listed &&
    ok "declined tracked worktree is left in place" ||
    bad "declined tracked worktree is left in place" "worktree is gone"
}

case_remove_failure_eof() {
  echo "== removal fails, no answer given =="
  fixture remove-failure-eof
  rm -f "$ARGS_LOG"
  run_script '' fake-git
  [[ "$RUN_OUT" != *"Removed:"* ]] &&
    ok "failed removal is not reported as removed" ||
    bad "failed removal is not reported as removed" "stdout: $RUN_OUT"
  [[ $RUN_EXIT -ne 0 ]] &&
    ok "failed removal exits non-zero" ||
    bad "failed removal exits non-zero" "exit $RUN_EXIT"
  [[ "$RUN_ERR" == *"Failed to remove"* ]] &&
    ok "failed removal is reported on stderr" ||
    bad "failed removal is reported on stderr" "stderr: $RUN_ERR"
  listed &&
    ok "failed removal leaves the worktree registered" ||
    bad "failed removal leaves the worktree registered" "worktree is gone"
  [[ "$(attempts)" == 1 && "$(attempt 1)" != *--force* ]] &&
    ok "unanswered failure does not force" ||
    bad "unanswered failure does not force" "attempts: $(attempts); first: $(attempt 1)"
}

case_remove_failure_force() {
  echo "== removal fails, force retry accepted =="
  fixture remove-failure-force
  rm -f "$ARGS_LOG"
  run_tty 'y\n' fake-git
  [[ "$RUN_OUT" != *"Removed:"* ]] &&
    ok "failed forced removal is not reported as removed" ||
    bad "failed forced removal is not reported as removed" "stdout: $RUN_OUT"
  [[ $RUN_EXIT -ne 0 ]] &&
    ok "failed forced removal exits non-zero" ||
    bad "failed forced removal exits non-zero" "exit $RUN_EXIT"
  [[ "$(attempts)" == 2 && "$(attempt 2)" == *--force* ]] &&
    ok "force retry passes --force" ||
    bad "force retry passes --force" "attempts: $(attempts); second: $(attempt 2)"
  listed &&
    ok "failed forced removal leaves the worktree registered" ||
    bad "failed forced removal leaves the worktree registered" "worktree is gone"
}

case_space_in_path() {
  echo "== worktree path with a space =="
  fixture "with space"
  run_script ''
  [[ "$RUN_OUT" == *"Removed: $WT"* ]] &&
    ok "a path with a space is offered and removed" ||
    bad "a path with a space is offered and removed" "stdout: $RUN_OUT stderr: $RUN_ERR"
  ! listed && [[ ! -d "$WT" ]] &&
    ok "worktree with a space is actually gone" ||
    bad "worktree with a space is actually gone" "listed=$(listed && echo yes || echo no)"
}

case_locked_force() {
  echo "== locked worktree, force retry accepted =="
  fixture locked-force
  git -C "$MAIN" worktree lock --reason "on a usb disk" "$WT"
  run_tty 'y\n'
  [[ "$RUN_ERR" == *"locked: on a usb disk"* ]] &&
    ok "the lock and its reason are reported" ||
    bad "the lock and its reason are reported" "stderr: $RUN_ERR"
  [[ "$RUN_OUT" == *"Removed:"* && $RUN_EXIT -eq 0 ]] && ! listed && [[ ! -d "$WT" ]] &&
    ok "locked worktree is removed after confirming" ||
    bad "locked worktree is removed after confirming" \
        "exit $RUN_EXIT listed=$(listed && echo yes || echo no) stdout: $RUN_OUT stderr: $RUN_ERR"
}

case_locked_decline() {
  echo "== locked worktree, force retry declined =="
  fixture locked-decline
  git -C "$MAIN" worktree lock "$WT"
  run_tty 'n\n'
  listed && [[ -d "$WT" && $RUN_EXIT -ne 0 && "$RUN_OUT" != *"Removed:"* ]] &&
    ok "declined locked worktree stays" ||
    bad "declined locked worktree stays" "exit $RUN_EXIT stdout: $RUN_OUT"
}

case_locked_args() {
  echo "== locked worktree, failing git records the retry =="
  fixture locked-args
  git -C "$MAIN" worktree lock "$WT"
  rm -f "$ARGS_LOG"
  run_tty 'y\n' fake-git
  [[ "$(attempt 2)" == *"--force --force"* ]] &&
    ok "locked retry passes --force twice" ||
    bad "locked retry passes --force twice" "second: $(attempt 2)"
}

case_no_editor_signals() {
  echo "== removal does not signal editor processes =="
  local pid
  for pid in 999991 999992; do
    if kill -0 "$pid" 2>/dev/null; then
      bad "fake editor PIDs are free" "PID $pid exists; refusing to exercise the process shims"
      return
    fi
  done
  fixture no-editor-signals
  rm -f "$KILL_LOG"
  write_proc_shims "$WORK/shim-proc"
  run_script 'y\n' '' "$WORK/shim-proc"
  local kills
  kills=$(cat "$KILL_LOG" 2>/dev/null || true)
  [[ -z "$kills" ]] &&
    ok "no editor process is signalled during removal" ||
    bad "no editor process is signalled during removal" "signals: $kills"
  ! listed && [[ ! -d "$WT" ]] &&
    ok "removal still succeeds without signalling editors" ||
    bad "removal still succeeds without signalling editors" \
      "listed=$(listed && echo yes || echo no) dir=$([[ -d "$WT" ]] && echo yes || echo no)"
}

case_locked_decline_no_signal() {
  echo "== declined locked removal does not signal editors =="
  local pid
  for pid in 999991 999992; do
    if kill -0 "$pid" 2>/dev/null; then
      bad "fake editor PIDs are free" "PID $pid exists; refusing to exercise the process shims"
      return
    fi
  done
  fixture locked-no-signal
  git -C "$MAIN" worktree lock "$WT"
  rm -f "$KILL_LOG"
  write_proc_shims "$WORK/shim-proc"
  run_script 'n\n' '' "$WORK/shim-proc"
  local kills
  kills=$(cat "$KILL_LOG" 2>/dev/null || true)
  [[ -z "$kills" ]] &&
    ok "declining a locked worktree signals no editor" ||
    bad "declining a locked worktree signals no editor" "signals: $kills"
  listed && [[ -d "$WT" ]] && [[ $RUN_EXIT -ne 0 ]] &&
    ok "declined locked worktree stays in place" ||
    bad "declined locked worktree stays in place" "exit $RUN_EXIT stdout: $RUN_OUT"
}

case_status_failure() {
  echo "== failed git status keeps the worktree =="
  fixture status-failure
  mkdir -p "$WORK/shim-status"
  cat > "$WORK/shim-status/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" status --porcelain "*) echo "fatal: simulated status failure" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
SH
  chmod +x "$WORK/shim-status/git"
  rm -f "$ARGS_LOG"
  run_script '' '' "$WORK/shim-status"
  [[ "$RUN_OUT" != *"Removed:"* ]] &&
    ok "failed status is not reported as removed" ||
    bad "failed status is not reported as removed" "stdout: $RUN_OUT"
  [[ $RUN_EXIT -ne 0 ]] &&
    ok "failed status exits non-zero" ||
    bad "failed status exits non-zero" "exit $RUN_EXIT"
  [[ "$RUN_ERR" == *"status"* || "$RUN_ERR" == *"inspect"* ]] &&
    ok "failed status is reported" ||
    bad "failed status is reported" "stderr: $RUN_ERR"
  listed && [[ -d "$WT" ]] &&
    ok "failed status leaves the worktree in place" ||
    bad "failed status leaves the worktree in place" "worktree is gone"
  [[ "$(attempts)" == 0 ]] &&
    ok "failed status does not attempt removal" ||
    bad "failed status does not attempt removal" "attempts: $(attempts)"

  git -C "$WT" update-index --assume-unchanged file.txt || exit 1
  run_script '' '' "$WORK/shim-status" --force "$WT"
  if retained && [[ $RUN_EXIT -ne 0 ]]; then
    ok "hidden entries cannot mask a failed status under --force"
  else
    bad "hidden entries cannot mask a failed status under --force" "$RUN_OUT $RUN_ERR"
  fi

  fixture index-failure
  cat > "$WORK/shim-status/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" ls-files "*) exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
SH
  run_script '' '' "$WORK/shim-status" --force "$WT"
  if retained && [[ $RUN_EXIT -ne 0 ]]; then
    ok "even --force keeps a tree when reading the index fails"
  else
    bad "even --force keeps a tree when reading the index fails" "$RUN_OUT $RUN_ERR"
  fi

  local command
  for command in status ls-files; do
    fixture "$command-warning"
    printf 'edited\n' >> "$WT/file.txt"
    cat > "$WORK/shim-status/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" $command "*) echo "warning: could not open directory" >&2 ;;
esac
exec "$REAL_GIT" "\$@"
SH
    run_script '' '' "$WORK/shim-status" --force "$WT"
    if retained && [[ $RUN_EXIT -ne 0 && "$RUN_ERR" == *inspect* ]] && grep -qx edited "$WT/file.txt"; then
      ok "successful $command with warnings blocks even forced removal of dirty tree"
    else
      bad "successful $command with warnings blocks even forced removal of dirty tree" "$RUN_OUT $RUN_ERR"
    fi
  done
}

retained() {
  listed && [[ -d "$WT" && "$RUN_OUT" != *"Removed:"* ]] &&
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/feat-${WT##*/wt-}" &&
    [[ -z "$(git -C "$MAIN" for-each-ref refs/wt-prune-backup)" ]]
}

case_hidden_data() {
  local flag
  for flag in assume-unchanged skip-worktree; do
    fixture "$flag"
    git -C "$WT" update-index "--$flag" file.txt || exit 1
    echo edited > "$WT/file.txt"
    run_script '' '' '' "$WT"
    if retained && grep -qx edited "$WT/file.txt"; then
      ok "manual removal keeps edits hidden by $flag"
    else
      bad "manual removal keeps edits hidden by $flag" "$RUN_OUT $RUN_ERR"
    fi
  done

  fixture replaced
  echo /.env >> "$MAIN/.git/info/exclude"
  echo main > "$MAIN/.env"
  echo replacement > "$WT/.env"
  run_script '' '' '' "$WT"
  if retained && grep -qx replacement "$WT/.env"; then
    ok "manual removal keeps an ignored replacement .env"
    run_script '' '' '' --force "$WT"
    if ! listed && [[ ! -d "$WT" ]] && grep -qx main "$MAIN/.env"; then
      ok "explicit force allows discarding an ignored replacement"
    else
      bad "explicit force allows discarding an ignored replacement" "$RUN_OUT $RUN_ERR"
    fi
  else
    bad "manual removal keeps an ignored replacement .env" "$RUN_OUT $RUN_ERR"
  fi

  fixture managed
  echo /.env >> "$MAIN/.git/info/exclude"
  echo main > "$MAIN/.env"
  ln -s "$MAIN/.env" "$WT/.env"
  run_script '' '' '' "$WT"
  if ! listed && [[ ! -d "$WT" ]] && grep -qx main "$MAIN/.env"; then
    ok "verified links allow normal removal and leave the main file intact"
  else
    bad "verified links allow normal removal and leave the main file intact" "$RUN_OUT $RUN_ERR"
  fi
}

case_consent() {
  export SESSION_LOG="$WORK/session-log"
  fixture piped
  echo scratch > "$WT/scratch"
  run_script 'y\ny\n' '' '' "$WT"
  if retained && [[ -f "$WT/scratch" && ! -s "$SESSION_LOG" ]]; then
    ok "piped approvals cannot discard changes or kill a session"
  else
    bad "piped approvals cannot discard changes or kill a session" "$RUN_OUT $RUN_ERR"
  fi

  fixture retry
  git -C "$MAIN" worktree lock "$WT"
  : > "$SESSION_LOG"
  run_script 'y\ny\n' '' '' "$WT"
  if retained && [[ ! -s "$SESSION_LOG" ]]; then
    ok "piped approval cannot force a retry on a locked worktree"
  else
    bad "piped approval cannot force a retry on a locked worktree" "$RUN_OUT $RUN_ERR"
  fi

  fixture forced
  echo scratch > "$WT/scratch"
  : > "$SESSION_LOG"
  run_script 'y\n' '' '' --force "$WT"
  if ! listed && [[ ! -d "$WT" && ! -s "$SESSION_LOG" ]]; then
    ok "--force alone never accepts piped session approval"
  else
    bad "--force alone never accepts piped session approval" "$RUN_OUT $RUN_ERR"
  fi

  fixture flags
  echo scratch > "$WT/scratch"
  : > "$SESSION_LOG"
  run_script '' '' '' --force --kill-session "$WT"
  if ! listed && [[ ! -d "$WT" && -s "$SESSION_LOG" ]]; then
    ok "explicit flags allow both actions off-terminal"
  else
    bad "explicit flags allow both actions off-terminal" "$RUN_OUT $RUN_ERR"
  fi

  fixture interactive
  echo scratch > "$WT/scratch"
  : > "$SESSION_LOG"
  run_tty 'y\ny\n' '' '' "$WT"
  if ! listed && [[ ! -d "$WT" && -s "$SESSION_LOG" ]]; then
    ok "terminal consent allows both actions"
  else
    bad "terminal consent allows both actions" "$RUN_OUT $RUN_ERR"
  fi
  unset SESSION_LOG
}

case_hidden_data
case_consent
case_untracked_decline
case_untracked_accept
case_tracked_decline
case_no_editor_signals
case_locked_decline_no_signal
case_status_failure
case_remove_failure_eof
case_remove_failure_force
case_space_in_path
case_locked_force
case_locked_decline
case_locked_args

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
rm -rf "$WORK"
