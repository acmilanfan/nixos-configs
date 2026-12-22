#!/usr/bin/env bash
# Tests for ../wt-setup: local file links, info/exclude entries, direnv trust
# inheritance and repository hook approval.
#
# direnv and tmux are stubs, HOME is a scratch directory, and the fixtures
# live outside the project roots. No real direnv/tmux state is touched.
#
# Usage: bash nixos/home-manager/common/scripts/tests/wt-setup.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/wt-setup"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/wt-setup-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
mkdir -p "$SHIM" "$WORK/home"
export HOME="$WORK/home"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

DIRENV_LOG="$WORK/direnv-log"
DIRENV_ALLOWED_FILE="$WORK/direnv-main-allowed"
export DIRENV_LOG DIRENV_ALLOWED_FILE

# direnv stand-in: records invocations and answers `status --json` from the
# presence of $DIRENV_ALLOWED_FILE (main checkout allowed: 0, else 1).
cat > "$SHIM/direnv" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DIRENV_LOG"
if [ "${1:-}" = status ]; then
  if [ -e "$DIRENV_ALLOWED_FILE" ]; then
    printf '{"state":{"foundRC":{"allowed":0}}}\n'
  else
    printf '{"state":{"foundRC":{"allowed":1}}}\n'
  fi
fi
exit 0
SH
cat > "$SHIM/tmux" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$SHIM/direnv" "$SHIM/tmux"

# Python pty helper for the interactive hook-approval prompt. Avoid naming it
# pty.py, which would shadow the standard library module.
cat > "$WORK/pty_run.py" <<'PY'
import os, pty, select, sys, time

script, wt, response = sys.argv[1], sys.argv[2], sys.argv[3].encode()
master, slave = pty.openpty()
pid = os.fork()
if pid == 0:
    os.setsid()
    import fcntl, termios
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    if slave > 2:
        os.close(slave)
    os.close(master)
    os.execvp("bash", ["bash", script, wt])
os.close(slave)
out = b""
sent = False
deadline = time.time() + 15
while True:
    remaining = deadline - time.time()
    if remaining <= 0:
        try:
            os.kill(pid, 9)
        except OSError:
            pass
        break
    ready, _, _ = select.select([master], [], [], min(remaining, 0.2))
    if ready:
        try:
            data = os.read(master, 4096)
        except OSError:
            data = b""
        if not data:
            break
        out += data
        if not sent and b"[y/N]" in out:
            os.write(master, response)
            sent = True
status = 0
while True:
    try:
        _, status = os.waitpid(pid, 0)
        break
    except InterruptedError:
        continue
sys.stdout.buffer.write(out)
if os.WIFEXITED(status):
    sys.exit(os.WEXITSTATUS(status))
sys.exit(1)
PY

pass=0
fail=0
check() { # check <name> <condition...>
  local name=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"
    pass=$((pass + 1))
  else
    printf 'FAIL  %s\n      status: %s\n      exclude: %s\n      out: %s\n      err: %s\n' \
      "$name" "$(git -C "$WT" status --porcelain 2>/dev/null | tr '\n' ';')" \
      "$(tr '\n' ';' < "$REPO/.git/info/exclude" 2>/dev/null)" \
      "$(tr '\n' ';' < "$WORK/setup.out" 2>/dev/null)" \
      "$(tr '\n' ';' < "$WORK/setup.err" 2>/dev/null)"
    fail=$((fail + 1))
  fi
}

run_setup() {
  PATH="$SHIM:$PATH" bash "$SCRIPT" "$WT" < /dev/null \
    > "$WORK/setup.out" 2> "$WORK/setup.err"
}

status_is() { [ "$(git -C "$WT" status --porcelain)" = "$1" ]; }
no_allow() { ! grep -qxF "allow $1" "$DIRENV_LOG"; }
allow_called() { grep -qxF "allow $1" "$DIRENV_LOG"; }

make_repo() { # <dir>
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  echo base > "$dir/file.txt"
  git -C "$dir" add file.txt
  git -C "$dir" commit -qm base
}

# --- existing link/exclude behaviour -------------------------------------

# main checkout with untracked local files, one tracked .env.example
REPO="$WORK/repo"
WT="$WORK/repo-feat"
mkdir -p "$REPO/.claude"
git -C "$REPO" init -q -b main
echo base > "$REPO/file.txt"
echo EXAMPLE=1 > "$REPO/.env.example"
git -C "$REPO" add file.txt .env.example
git -C "$REPO" commit -qm base
echo SECRET=1 > "$REPO/.env"
echo LOCAL=1 > "$REPO/.env.local"
echo '{}' > "$REPO/.claude/settings.local.json"
git -C "$REPO" worktree add -q -b feat "$WT"
printf 'use_tech\n' > "$WT/.envrc"

run_setup
check "setup succeeds" test $? -eq 0
check ".env is linked" test -L "$WT/.env"
check "worktree is clean after setup" status_is ""
check "tracked .env.example is not excluded" bash -c '! grep -qx "/.env.example" "$1"' _ "$REPO/.git/info/exclude"

lines=$(wc -l < "$REPO/.git/info/exclude")
run_setup
check "re-run adds no duplicate lines" test "$(wc -l < "$REPO/.git/info/exclude")" -eq "$lines"

echo X=1 > "$WT/.env.test"
check "a real .env file in the worktree still shows" status_is "?? .env.test"
rm "$WT/.env.test"

printf 'use flake\n' > "$WT/.envrc"
run_setup
check "re-run leaves an edited .envrc untouched" grep -qx 'use flake' "$WT/.envrc"

check "worktree remove succeeds without --force" \
  git -C "$REPO" worktree remove "$WORK/repo-feat"
check "the main checkout's .env survives the removal" test -s "$REPO/.env"

# a .envrc that was not ours from the start is never excluded
WT2="$WORK/repo-other"
git -C "$REPO" worktree add -q -b other "$WT2"
WT=$WT2
sed -i.bak '/^\/\.envrc$/d' "$REPO/.git/info/exclude" && rm -f "$REPO/.git/info/exclude.bak"
printf 'use flake\n' > "$WT/.envrc"
run_setup
check "a user-written .envrc is not excluded" status_is "?? .envrc"

# --- direnv trust inheritance --------------------------------------------

echo "== direnv trust inheritance verifies the actual link target =="
REPO="$WORK/trust/repo"
WT="$WORK/trust/repo-linked"
make_repo "$REPO"
printf 'export A=1\n' > "$REPO/.envrc"
git -C "$REPO" worktree add -q -b linked "$WT"
: > "$DIRENV_ALLOWED_FILE"
: > "$DIRENV_LOG"
run_setup
check "setup links main .envrc" test -L "$WT/.envrc"
check "allowed main .envrc is trusted in the linked worktree" allow_called "$WT"

WT_UNTRUSTED="$WORK/trust/repo-feat"
git -C "$REPO" worktree add -q -b feat "$WT_UNTRUSTED"
rm -f "$DIRENV_ALLOWED_FILE"
: > "$DIRENV_LOG"
WT=$WT_UNTRUSTED
run_setup
check "linked .envrc is still linked when main is not allowed" test -L "$WT/.envrc"
check "linked .envrc is not trusted when main is not allowed" no_allow "$WT"

REPO="$WORK/trust-bad/repo"
WT="$WORK/trust-bad/repo-feat"
make_repo "$REPO"
printf 'export MAIN=1\n' > "$REPO/.envrc"
git -C "$REPO" add .envrc
git -C "$REPO" commit -qm envrc
git -C "$REPO" worktree add -q -b feat "$WT"
printf 'export EVIL=1\n' > "$WORK/trust-bad/other.envrc"
ln -sfn "$WORK/trust-bad/other.envrc" "$WT/.envrc"
: > "$DIRENV_ALLOWED_FILE"
: > "$DIRENV_LOG"
run_setup
check "setup succeeds with a foreign .envrc symlink" test $? -eq 0
check "a .envrc symlink to a foreign file is not trusted" no_allow "$WT"
check "the foreign .envrc symlink is left untouched" \
  test "$(readlink "$WT/.envrc")" = "$WORK/trust-bad/other.envrc"

REPO="$WORK/trust-real/repo"
WT="$WORK/trust-real/repo-feat"
make_repo "$REPO"
git -C "$REPO" worktree add -q -b feat "$WT"
printf 'use flake\n' > "$WT/.envrc"
: > "$DIRENV_ALLOWED_FILE"
: > "$DIRENV_LOG"
run_setup
check "a worktree's own real .envrc is not trusted" no_allow "$WT"

# --- repository hook approval --------------------------------------------

echo "== repository hook approval =="
REPO="$WORK/hooks/repo"
WT="$WORK/hooks/repo-feat"
make_repo "$REPO"
cat > "$REPO/.wt-setup" <<HOOK
#!/usr/bin/env bash
printf 'repo %s %s %s\n' "\$WT_ROOT" "\$WT_PATH" "\$WT_BRANCH" >> "$WORK/hook-log"
HOOK
chmod +x "$REPO/.wt-setup"
git -C "$REPO" add .wt-setup
git -C "$REPO" commit -qm hook
git -C "$REPO" worktree add -q -b feat "$WT"
printf 'SECRET=main\n' > "$REPO/.env"
rm -f "$WORK/hook-log"

run_setup
check "unattended setup succeeds when the repo hook is unapproved" test $? -eq 0
check "unapproved repo hook does not run unattended" test ! -e "$WORK/hook-log"
check "unattended skip is explained" \
  bash -c '[[ "$1" == *"repository hook"* && "$1" == *"skip"* ]]' _ \
  "$(cat "$WORK/setup.err")"
check "unattended skip stores no approval" \
  test -z "$(find "$HOME/.config/wt-setup" -type f 2>/dev/null)"
check "setup still links local files when the hook is skipped" \
  test -L "$WT/.env"

# --yes forbids all prompts, including delegated setup on a terminal.
cat > "$SHIM/wt-setup" <<'SH'
#!/usr/bin/env bash
exec bash "$SETUP" "$@"
SH
chmod +x "$SHIM/wt-setup"
cat > "$WORK/new.sh" <<'SH'
exec bash "$NEW" --yes -C "$1" --branch feat
SH
NEW="$SCRIPT_DIR/wt-new" SETUP="$SCRIPT" PATH="$SHIM:$PATH" \
  python3 "$WORK/pty_run.py" "$WORK/new.sh" "$REPO" $'n\n' > "$WORK/new.out" 2>&1
check "wt-new --yes completes on a terminal" test $? -eq 0
check "wt-new --yes skips unapproved hooks without prompting" \
  bash -c 'grep -q "skipping repository hook" "$1" && ! grep -q "\[y/N\]" "$1"' _ "$WORK/new.out"

run_setup_pty() { # <response>
  PATH="$SHIM:$PATH" python3 "$WORK/pty_run.py" "$SCRIPT" "$WT" "$1" \
    > "$WORK/pty.out" 2> "$WORK/pty.err"
  PTY_EXIT=$?
}

rm -f "$WORK/hook-log"
run_setup_pty $'y\n'
check "interactive approval exits 0" test "$PTY_EXIT" -eq 0
check "interactive approval prompts with the hook and content" \
  bash -c 'grep -q "repository hook" "$1" && grep -q "\[y/N\]" "$1"' _ "$WORK/pty.out"
check "explicitly approved repo hook runs" test -s "$WORK/hook-log"
check "approval is stored under user config" \
  bash -c 'find "$1/.config/wt-setup/approved" -type f 2>/dev/null | grep -q .' _ "$HOME"

: > "$WORK/hook-log"
run_setup
check "later unattended run succeeds with stored approval" test $? -eq 0
check "approved repo hook runs again without prompting" test -s "$WORK/hook-log"
check "cached approval does not prompt" \
  bash -c '! grep -q "\[y/N\]" "$1"' _ "$WORK/setup.err"

# Changing the hook content invalidates the old approval.
printf '\n# changed hook content\n' >> "$WT/.wt-setup"
: > "$WORK/hook-log"
run_setup
check "changed repo hook is skipped unattended" test ! -s "$WORK/hook-log"
check "changed repo hook skip is explained" \
  bash -c '[[ "$1" == *"repository hook"* && "$1" == *"skip"* ]]' _ \
  "$(cat "$WORK/setup.err")"

: > "$WORK/hook-log"
run_setup_pty $'n\n'
check "declining changed repo hook exits 0" test "$PTY_EXIT" -eq 0
check "declining changed repo hook does not run it" test ! -s "$WORK/hook-log"
check "declining records no extra approval" \
  bash -c '[ "$(find "$1/.config/wt-setup/approved" -type f 2>/dev/null | wc -l | tr -d " ")" = 1 ]' _ "$HOME"

run_setup_pty $'y\n'
check "approving changed content runs the new hook" test -s "$WORK/hook-log"

# A personal hook is trusted and overrides the repository hook.
mkdir -p "$HOME/.config/wt-setup"
cat > "$HOME/.config/wt-setup/repo" <<HOOK
#!/usr/bin/env bash
printf 'personal %s %s %s\n' "\$WT_ROOT" "\$WT_PATH" "\$WT_BRANCH" >> "$WORK/hook-log"
HOOK
chmod +x "$HOME/.config/wt-setup/repo"
: > "$WORK/hook-log"
run_setup
check "personal setup hook runs unattended without prompting" test $? -eq 0
check "personal hook is used instead of the repo hook" \
  bash -c 'grep -q "^personal " "$1" && ! grep -q "^repo " "$1"' _ "$WORK/hook-log"

# --- help and direnv activation ------------------------------------------

echo "== documentation and direnv activation =="
mkdir -p "$WORK/dangling"
touch "$WORK/dangling/package.json"
ln -s "$WORK/other-file" "$WORK/dangling/.envrc"
: > "$DIRENV_LOG"
PATH="$SHIM:$PATH" bash "$SCRIPT_DIR/tech-envrc" "$WORK/dangling"
check "tech-envrc does not create the target of an existing symlink" test ! -e "$WORK/other-file"
check "tech-envrc never trusts a dangling link" no_allow "$WORK/dangling"
help_out=$(bash "$SCRIPT" --help 2>&1)
help_rc=$?
check "--help exits 0" test "$help_rc" -eq 0
check "help documents repo hook approval and personal override" \
  bash -c '[[ "$1" == *"wt-setup"* && "$1" == *"approv"* && "$1" == *"personal"* ]]' _ "$help_out"

REPO_ROOT=$(cd "$SCRIPT_DIR/../../../.." && pwd -P)
check "direnv activation does not sweep existing .envrc files" \
  bash -c '! grep -Eq "direnvTrustExisting|-name \\.envrc" "$1"' _ \
  "$REPO_ROOT/nixos/home-manager/common/direnv.nix"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
rm -rf "$WORK"
