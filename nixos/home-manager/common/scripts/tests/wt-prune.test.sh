#!/usr/bin/env bash
# Regression tests for ../wt-prune (weekly worktree cleanup).
#
# Uses disposable repositories with local bare origins, stubbed tmux and a
# stubbed agent-checkpoint, so no real worktrees, tmux processes or checkpoint
# stores are touched.
#
# Usage: bash nixos/home-manager/common/scripts/tests/wt-prune.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/wt-prune"
REAL_GIT=$(command -v git)
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/wt-prune-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
mkdir -p "$SHIM"

export HOME="$WORK/home"
mkdir -p "$HOME"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export TMUX_PANES_FILE="$WORK/tmux-panes"
: > "$TMUX_PANES_FILE"
export CHECKPOINT_LOG="$WORK/checkpoint-log"

# tmux stand-in: list-panes returns the paths in $TMUX_PANES_FILE, nothing else.
cat > "$SHIM/tmux" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = list-panes ] && [ -n "${TMUX_PANES_FILE:-}" ] && [ -f "$TMUX_PANES_FILE" ]; then
  cat "$TMUX_PANES_FILE"
  if [[ -n "${NEXT_PANE:-}" ]]; then
    printf '%s\n' "$NEXT_PANE" > "$TMUX_PANES_FILE"
  fi
fi
exit 0
SH
# agent-checkpoint stand-in: never touch real checkpoint data.
cat > "$SHIM/agent-checkpoint" <<'SH'
#!/usr/bin/env bash
if [ -n "${CHECKPOINT_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$CHECKPOINT_LOG"
fi
exit 0
SH
chmod +x "$SHIM/tmux" "$SHIM/agent-checkpoint"

OLD_DATE="2020-01-01T00:00:00Z"
PATH_PREFIX=""

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      exit: %s\n      stdout: %s\n      stderr: %s\n' \
    "$1" "${RUN_EXIT:-?}" "$(printf '%s' "${RUN_OUT:-}" | tr '\n' ';')" \
    "$(printf '%s' "${RUN_ERR:-}" | tr '\n' ';')"
  fail=$((fail + 1))
}

fixture() {
  local base="$WORK/$1"
  mkdir -p "$base"
  ORIGIN="$base/origin.git"
  REPO="$base/repo"
  git init -q --bare "$ORIGIN"
  git init -q -b main "$REPO"
  printf 'base\n' > "$REPO/file.txt"
  printf 'def f():\n    print("base")\n' > "$REPO/a.py"
  git -C "$REPO" add file.txt a.py
  GIT_AUTHOR_DATE="$OLD_DATE" GIT_COMMITTER_DATE="$OLD_DATE" \
    git -C "$REPO" commit -qm base
  git -C "$REPO" remote add origin "$ORIGIN"
  git -C "$REPO" push -q -u origin main
  git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
  git -C "$REPO" fetch -q origin
  : > "$TMUX_PANES_FILE"
}

add_wt() { # <branch> <path> [start]
  git -C "$REPO" worktree add -q -b "$1" "$2" "${3:-origin/main}"
}

commit_old() { # <wt> <file> <content>
  printf '%s' "$3" > "$1/$2"
  git -C "$1" add "$2"
  GIT_AUTHOR_DATE="$OLD_DATE" GIT_COMMITTER_DATE="$OLD_DATE" \
    git -C "$1" commit -qm "change $2"
}

publish_branch() { # fast-forward origin/main to the branch tip
  git -C "$REPO" merge -q --ff-only "$1"
  git -C "$REPO" push -q origin main
  git -C "$REPO" fetch -q origin
}

commit_main_a_py() { # commit content to main and push it
  printf '%s' "$1" > "$REPO/a.py"
  git -C "$REPO" commit -qam squash
  git -C "$REPO" push -q origin main
  git -C "$REPO" fetch -q origin
}

info_exclude() { # add a pattern to the shared info/exclude
  local common
  common=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)
  mkdir -p "$common/info"
  printf '%s\n' "$1" >> "$common/info/exclude"
}

managed_link() { # <wt> <rel>: link a main-checkout local file like wt-setup
  local wt="$1" rel="$2"
  mkdir -p "$(dirname "$wt/$rel")" "$(dirname "$REPO/$rel")"
  if [ ! -e "$REPO/$rel" ]; then
    printf 'main-%s\n' "$rel" > "$REPO/$rel"
  fi
  ln -sfn "$REPO/$rel" "$wt/$rel"
  info_exclude "/$rel"
}

generated_envrc() {
  printf 'use_tech\n' > "$1/.envrc"
  info_exclude "/.envrc"
}

run_prune() {
  local out="$WORK/out" err="$WORK/err"
  (
    PATH="${PATH_PREFIX:+$PATH_PREFIX:}$SHIM:$PATH" \
      bash "$SCRIPT" "$@"
  ) > "$out" 2> "$err"
  RUN_EXIT=$?
  RUN_OUT=$(cat "$out")
  RUN_ERR=$(cat "$err")
}

out_has() { [[ "$RUN_OUT" == *"$1"* ]]; }
branch_exists() { git -C "$REPO" show-ref --verify --quiet "refs/heads/$1"; }
listed_path() {
  git -C "$REPO" worktree list --porcelain | grep -qxF "worktree $1"
}
backups() {
  git -C "$REPO" for-each-ref --format='%(objectname)' refs/wt-prune-backup 2>/dev/null
}
retained() {
  [[ $RUN_EXIT == 0 && -d "$WT" ]] && listed_path "$WT" && branch_exists feat &&
    [[ -z "$(backups)" ]] && ! out_has "would remove"
}

case_whitespace_distinct_squash() {
  echo "== whitespace-distinct squash is not matched =="
  fixture whitespace
  WT="$WORK/whitespace/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" a.py $'def f():\n    print("helloworld")\n'
  commit_main_a_py $'def f():\n    print("hello world")\n'
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat; then
    ok "whitespace-distinct branch and worktree are retained"
  else
    bad "whitespace-distinct branch and worktree are retained" "tree removed"
  fi
  if ! out_has "squash"; then
    ok "whitespace-distinct branch is not reported as squash-merged"
  else
    bad "whitespace-distinct branch is not reported as squash-merged" "output: $RUN_OUT"
  fi
  if [ -z "$(backups)" ]; then
    ok "no backup ref is made for a retained tree"
  else
    bad "no backup ref is made for a retained tree" "backups: $(backups)"
  fi
}

case_idle_squash_removed_with_backup() {
  echo "== idle exact squash is removed with a recoverable backup ref =="
  fixture squash
  WT="$WORK/squash/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" a.py $'def f():\n    print("hello world")\n'
  commit_main_a_py $'def f():\n    print("hello world")\n'
  commit_old "$REPO" unrelated.txt 'other work'
  git -C "$REPO" push -q origin main
  tip=$(git -C "$REPO" rev-parse refs/heads/feat)

  run_prune --apply "$REPO"
  if listed_path "$WT" && branch_exists feat && out_has "3d"; then
    ok "a fresh squash-merged worktree is kept under the default idle policy"
  else
    bad "a fresh squash-merged worktree is kept under the default idle policy"
  fi

  run_prune --idle-days 0 "$REPO"
  if out_has "would remove" && out_has "squash" && listed_path "$WT" &&
    branch_exists feat && [ -z "$(backups)" ]; then
    ok "dry run reports an idle squash without deleting it"
  else
    bad "dry run reports an idle squash without deleting it"
  fi

  run_prune --apply --idle-days 0 "$REPO"
  if ! listed_path "$WT" && [ ! -d "$WT" ] && ! branch_exists feat; then
    ok "apply removes an idle squash-merged worktree and branch"
  else
    bad "apply removes an idle squash-merged worktree and branch"
  fi
  if [ "$(backups)" = "$tip" ]; then
    ok "the squashed branch tip is kept in a backup ref"
  else
    bad "the squashed branch tip is kept in a backup ref"
  fi
}

case_reverted_squash_kept() {
  echo "== a squash that was reverted upstream is kept =="
  fixture reverted
  WT="$WORK/reverted/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" a.py $'def f():\n    print("hello world")\n'
  commit_main_a_py $'def f():\n    print("hello world")\n'
  git -C "$REPO" revert --no-edit HEAD >/dev/null
  git -C "$REPO" push -q origin main
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat && [ -z "$(backups)" ]; then
    ok "a reverted squash keeps the worktree and branch"
  else
    bad "a reverted squash keeps the worktree and branch"
  fi
}

case_changed_squash() {
  local change
  for change in partial mode; do
    fixture "$change"
    WT="$WORK/$change/repo-feat"
    add_wt feat "$WT"
    commit_old "$WT" a.py $'def g():\n    print("new")\n'
    commit_main_a_py $'def g():\n    print("new")\n'
    if [[ "$change" == partial ]]; then
      commit_main_a_py $'def f():\n    print("new")\n'
    else
      git -C "$REPO" update-index --chmod=+x a.py || exit 1
      git -C "$REPO" commit -qm chmod
      git -C "$REPO" push -q origin main
    fi
    run_prune --idle-days 0 "$REPO"
    if retained && out_has "kept"; then
      ok "preview retains squash after $change change to the same file"
    else
      bad "preview retains squash after $change change to the same file"
    fi
    run_prune --apply --idle-days 0 "$REPO"
    if retained; then
      ok "apply keeps tree and branch without backup after $change change"
    else
      bad "apply keeps tree and branch without backup after $change change"
    fi
  done
}

case_missing_checkout() {
  fixture missing-checkout
  WT="$WORK/missing-checkout/repo-feat"
  add_wt feat "$WT" || exit 1
  local checkpoint ref=refs/worktree/agent/recent
  checkpoint=$(git -C "$WT" commit-tree 'HEAD^{tree}' -m recent) || exit 1
  git -C "$WT" update-ref "$ref" "$checkpoint" || exit 1
  mv "$WT" "$WT.offline" || exit 1
  run_prune --idle-days 0 "$REPO"
  if listed_path "$WT" && out_has "kept $WT"; then
    ok "preview retains unavailable worktree"
  else
    bad "preview retains unavailable worktree" "$RUN_OUT"
  fi
  run_prune --apply --idle-days 0 "$REPO"
  mv "$WT.offline" "$WT" || exit 1
  if retained && [[ $(git -C "$WT" rev-parse "$ref") == "$checkpoint" ]]; then
    ok "temporarily unavailable checkout retains registration and recent checkpoint"
  else
    bad "temporarily unavailable checkout retains registration and recent checkpoint" "$RUN_OUT"
  fi
}

case_checkpoint() {
  local ref gitdir checkpoint now
  for ref in refs/worktree/agent/session refs/worktree/agent-undo; do
    fixture "${ref##*/}"
    WT="$WORK/${ref##*/}/repo-feat"
    add_wt feat "$WT"
    gitdir=$(git -C "$WT" rev-parse --absolute-git-dir)
    now=$(date +%s)
    python3 - "$((now - 4 * 86400))" "$gitdir/index" "$gitdir/logs/HEAD" <<'PY' || exit 1
import os, sys
for path in sys.argv[2:]:
    os.utime(path, (int(sys.argv[1]),) * 2)
PY
    checkpoint=$(GIT_COMMITTER_DATE="@$((now - 86400)) +0000" \
      git -C "$WT" commit-tree 'HEAD^{tree}' -m snapshot) || exit 1
    git -C "$WT" update-ref "$ref" "$checkpoint" || exit 1
    run_prune "$REPO"
    if retained && out_has checkpoint; then
      ok "preview protects a one-day-old $ref in a four-day-idle tree"
    else
      bad "preview protects a one-day-old $ref in a four-day-idle tree"
    fi
    run_prune --apply "$REPO"
    if retained && [[ "$(git -C "$WT" rev-parse "$ref")" == "$checkpoint" ]]; then
      ok "apply preserves the unexpired $ref and worktree"
    else
      bad "apply preserves the unexpired $ref and worktree"
      continue
    fi
    run_prune --apply --checkpoint-days 0 "$REPO"
    if [[ ! -d "$WT" && -n "$(backups)" ]] && ! listed_path "$WT" && ! branch_exists feat; then
      ok "an expired $ref allows removal under the configured retention"
    else
      bad "an expired $ref allows removal under the configured retention"
    fi
  done
}

case_tmux_recheck() {
  fixture recheck
  WT="$WORK/recheck/repo-feat"
  add_wt feat "$WT"
  NEXT_PANE="$WT/subdir" run_prune --apply --idle-days 0 "$REPO"
  if retained && out_has "tmux"; then
    ok "a pane entering on recheck prevents both removal and backup"
  else
    bad "a pane entering on recheck prevents both removal and backup"
  fi
}

case_checkpoint_recheck() {
  fixture late
  WT="$WORK/late/repo-feat"
  add_wt feat "$WT"
  local checkpoint
  checkpoint=$(git -C "$WT" commit-tree 'HEAD^{tree}' -m late) || exit 1
  PATH_PREFIX="$WORK/late/shim"
  mkdir -p "$PATH_PREFIX"
  cat > "$PATH_PREFIX/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" ls-remote "*) "$REAL_GIT" -C "$WT" update-ref refs/worktree/agent/late "$checkpoint" || exit 1 ;;
esac
exec "$REAL_GIT" "\$@"
SH
  chmod +x "$PATH_PREFIX/git"
  run_prune --apply --idle-days 0 "$REPO"
  PATH_PREFIX=""
  if retained && [[ "$(git -C "$WT" rev-parse refs/worktree/agent/late)" == "$checkpoint" ]]; then
    ok "a checkpoint arriving during remote verification prevents removal and backup"
  else
    bad "a checkpoint arriving during remote verification prevents removal and backup"
  fi
}

case_maven_target() {
  echo "== Maven target/ is disposable only next to a tracked pom.xml =="
  fixture maven
  printf 'target\n' > "$REPO/.gitignore"
  mkdir -p "$REPO/module"
  printf '<project/>\n' | tee "$REPO/pom.xml" > "$REPO/module/pom.xml"
  git -C "$REPO" add .
  GIT_AUTHOR_DATE="$OLD_DATE" GIT_COMMITTER_DATE="$OLD_DATE" git -C "$REPO" commit -qm maven
  git -C "$REPO" push -q origin main
  git -C "$REPO" fetch -q origin

  local built="$WORK/maven/repo-built" stray="$WORK/maven/repo-stray" linked="$WORK/maven/repo-linked"
  add_wt built "$built"
  mkdir -p "$built/target/classes" "$built/module/target"
  touch "$built/target/classes/A.class" "$built/module/target/x.jar"
  add_wt stray "$stray"
  mkdir -p "$stray/notes/target"
  printf 'mine\n' > "$stray/notes/target/notes.txt"
  add_wt linked "$linked"
  mkdir -p "$WORK/maven/elsewhere"
  ln -s "$WORK/maven/elsewhere" "$linked/target"

  run_prune --apply --idle-days 0 "$REPO"
  if ! listed_path "$built" && [ ! -d "$built" ]; then
    ok "root and module target/ folders do not block removal"
  else
    bad "root and module target/ folders do not block removal"
  fi
  if listed_path "$stray" && [ -f "$stray/notes/target/notes.txt" ]; then
    ok "a target/ folder without a tracked pom.xml is kept"
  else
    bad "a target/ folder without a tracked pom.xml is kept"
  fi
  if listed_path "$linked" && [ -L "$linked/target" ]; then
    ok "a target symlink is kept"
  else
    bad "a target symlink is kept"
  fi
}

case_merged_idle_removed_with_backup() {
  echo "== clean idle ancestor is removed with a recoverable backup ref =="
  fixture merged
  WT="$WORK/merged/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'feature\n'
  publish_branch feat
  printf 'SECRET=main\n' > "$REPO/.env"
  managed_link "$WT" .env
  generated_envrc "$WT"
  tip=$(git -C "$REPO" rev-parse refs/heads/feat)

  run_prune --idle-days 0 "$REPO"
  if out_has "would remove" && listed_path "$WT" && [ -d "$WT" ] &&
    branch_exists feat; then
    ok "dry run reports an idle ancestor without deleting it"
  else
    bad "dry run reports an idle ancestor without deleting it" "stdout: $RUN_OUT"
  fi
  if [ -z "$(backups)" ]; then
    ok "dry run creates no backup ref"
  else
    bad "dry run creates no backup ref" "backups: $(backups)"
  fi

  run_prune --apply --idle-days 0 "$REPO"
  if ! listed_path "$WT" && [ ! -d "$WT" ] && ! branch_exists feat; then
    ok "apply removes the clean idle ancestor worktree and branch"
  else
    bad "apply removes the clean idle ancestor worktree and branch" \
      "listed=$(listed_path "$WT" && echo yes || echo no) dir=$([ -d "$WT" ] && echo yes || echo no) branch=$(branch_exists feat && echo yes || echo no)"
  fi
  if [ "$(backups)" = "$tip" ]; then
    ok "the original tip is kept in a recoverable backup ref"
  else
    bad "the original tip is kept in a recoverable backup ref" \
      "tip=$tip backups=$(backups)"
  fi
  if [ -f "$REPO/.env" ] && grep -q '^SECRET=main$' "$REPO/.env"; then
    ok "the main checkout's linked .env survives removal"
  else
    bad "the main checkout's linked .env survives removal" "main .env missing"
  fi
}

case_fresh_merged_retained_by_default_idle() {
  echo "== default 3-day idle keeps a freshly merged tree =="
  fixture fresh
  WT="$WORK/fresh/repo-feat"
  add_wt feat "$WT"
  publish_branch feat
  run_prune --apply "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat && out_has "kept" &&
    out_has "3d"; then
    ok "fresh merged worktree is kept under the default idle policy"
  else
    bad "fresh merged worktree is kept under the default idle policy" \
      "stdout: $RUN_OUT"
  fi
}

case_failed_fetch() {
  echo "== failed fetch keeps the worktree =="
  fixture fetch
  WT="$WORK/fetch/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'feature\n'
  publish_branch feat
  git -C "$REPO" remote set-url origin "$WORK/does-not-exist.git"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat; then
    ok "a failed fetch does not remove the worktree or branch"
  else
    bad "a failed fetch does not remove the worktree or branch" "tree removed"
  fi
  if out_has "fetch failed"; then
    ok "a failed fetch is reported"
  else
    bad "a failed fetch is reported" "stdout: $RUN_OUT"
  fi
}

case_failed_status() {
  echo "== failed status keeps the worktree =="
  fixture status
  WT="$WORK/status/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'feature\n'
  publish_branch feat
  mkdir -p "$WORK/shim-status"
  cat > "$WORK/shim-status/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" status --porcelain "*) echo "fatal: simulated status failure" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
SH
  chmod +x "$WORK/shim-status/git"
  PATH_PREFIX="$WORK/shim-status"
  run_prune --apply --idle-days 0 "$REPO"
  PATH_PREFIX=""
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat; then
    ok "a failed status does not remove the worktree or branch"
  else
    bad "a failed status does not remove the worktree or branch" "tree removed"
  fi
  if out_has "status failed" || out_has "could not inspect"; then
    ok "a failed status is reported as such"
  else
    bad "a failed status is reported as such" "stdout: $RUN_OUT"
  fi
  cat > "$WORK/shim-status/git" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" status --porcelain "*) echo "warning: unreadable directory" >&2 ;;
esac
exec "$REAL_GIT" "\$@"
SH
  PATH_PREFIX="$WORK/shim-status" run_prune --apply --idle-days 0 "$REPO"
  if retained && out_has "status failed"; then
    ok "a warning with clean status is an inspection failure"
  else
    bad "a warning with clean status is an inspection failure" "$RUN_OUT"
  fi
}

case_replaced_link_and_second_worktree() {
  echo "== replaced .env link is kept; another worktree's verified link is removed =="
  fixture links
  printf 'SECRET=main\n' > "$REPO/.env"
  info_exclude "/.env"
  WT_REAL="$WORK/links/repo-real"
  WT_LINK="$WORK/links/repo-link"
  add_wt real "$WT_REAL"
  add_wt link "$WT_LINK"
  printf 'LOCAL=user\n' > "$WT_REAL/.env"
  ln -sfn "$REPO/.env" "$WT_LINK/.env"

  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT_REAL" && [ -d "$WT_REAL" ] && branch_exists real &&
    grep -q '^LOCAL=user$' "$WT_REAL/.env"; then
    ok "a real replacement file is kept even when the shared exclude ignores it"
  else
    bad "a real replacement file is kept even when the shared exclude ignores it" \
      "stdout: $RUN_OUT"
  fi
  if ! listed_path "$WT_LINK" && [ ! -d "$WT_LINK" ] && ! branch_exists link; then
    ok "a verified disposable link in another worktree is still removed"
  else
    bad "a verified disposable link in another worktree is still removed" \
      "stdout: $RUN_OUT"
  fi
}

case_wrong_link_target() {
  echo "== ignored symlink to an unmanaged target is kept =="
  fixture wronglink
  WT="$WORK/wronglink/repo-feat"
  add_wt feat "$WT"
  printf 'SECRET=main\n' > "$REPO/.env"
  printf 'OUTSIDE=1\n' > "$WORK/elsewhere.env"
  ln -sfn "$WORK/elsewhere.env" "$WT/.env"
  info_exclude "/.env"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat &&
    [ "$(readlink "$WT/.env")" = "$WORK/elsewhere.env" ]; then
    ok "an ignored symlink whose target is not the main file is kept"
  else
    bad "an ignored symlink whose target is not the main file is kept" \
      "stdout: $RUN_OUT"
  fi
}

case_edited_envrc() {
  echo "== edited .envrc is kept =="
  fixture envrc
  WT="$WORK/envrc/repo-feat"
  add_wt feat "$WT"
  printf 'use flake\n' > "$WT/.envrc"
  info_exclude "/.envrc"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat &&
    grep -q '^use flake$' "$WT/.envrc"; then
    ok "an edited ignored .envrc is kept with its content"
  else
    bad "an edited ignored .envrc is kept with its content" "stdout: $RUN_OUT"
  fi
}

case_ignored_local_data() {
  echo "== ignored local data is kept =="
  fixture ignored
  WT="$WORK/ignored/repo-feat"
  add_wt feat "$WT"
  printf 'my notes\n' > "$WT/notes.txt"
  info_exclude "/notes.txt"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat &&
    grep -q '^my notes$' "$WT/notes.txt"; then
    ok "unknown ignored local data is kept"
  else
    bad "unknown ignored local data is kept" "stdout: $RUN_OUT"
  fi
}

case_locked_and_tmux_busy() {
  echo "== locked and tmux-busy trees are kept =="
  fixture locked
  WT_LOCKED="$WORK/locked/repo-locked"
  WT_TMUX="$WORK/locked/repo-tmux"
  add_wt locked "$WT_LOCKED"
  add_wt tmuxbusy "$WT_TMUX"
  git -C "$REPO" worktree lock --reason "test lock" "$WT_LOCKED"
  printf '%s\n' "$WT_TMUX/subdir" > "$TMUX_PANES_FILE"

  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT_LOCKED" && [ -d "$WT_LOCKED" ] && branch_exists locked &&
    out_has "locked"; then
    ok "a locked worktree is kept and reported"
  else
    bad "a locked worktree is kept and reported" "stdout: $RUN_OUT"
  fi
  if listed_path "$WT_TMUX" && [ -d "$WT_TMUX" ] && branch_exists tmuxbusy &&
    out_has "tmux pane inside"; then
    ok "a worktree with a tmux pane inside is kept and reported"
  else
    bad "a worktree with a tmux pane inside is kept and reported" "stdout: $RUN_OUT"
  fi
}

case_local_only_merge() {
  echo "== local-only merge is not remote ancestry =="
  fixture localmerge
  WT="$WORK/localmerge/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'feature\n'
  git -C "$REPO" merge -q --ff-only feat
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && [ -d "$WT" ] && branch_exists feat && out_has "kept"; then
    ok "a branch merged only into local main is kept"
  else
    bad "a branch merged only into local main is kept" "stdout: $RUN_OUT"
  fi
}

case_ambiguous_remote() {
  echo "== local refs cannot stand in for remote ancestry =="
  fixture ambiguous
  WT="$WORK/ambiguous/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'local only\n'
  git -C "$REPO" tag origin/main feat
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && branch_exists feat; then
    ok "a tag named origin/main cannot authorize deletion"
  else
    bad "a tag named origin/main cannot authorize deletion"
  fi

  fixture narrow
  WT="$WORK/narrow/repo-feat"
  add_wt feat "$WT"
  commit_old "$WT" feat.txt $'local only\n'
  git -C "$REPO" update-ref refs/remotes/origin/develop "$(git -C "$WT" rev-parse HEAD)"
  git -C "$REPO" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && branch_exists feat; then
    ok "a stale ref outside the fetch refspec cannot authorize deletion"
  else
    bad "a stale ref outside the fetch refspec cannot authorize deletion"
  fi
}

case_hidden_changes() {
  fixture hidden
  WT="$WORK/hidden/repo-feat"
  add_wt feat "$WT"
  local tracked
  tracked="$(git -C "$WT" ls-files | head -1)"
  git -C "$WT" update-index --assume-unchanged "$tracked" || exit 1
  printf 'local change\n' >> "$WT/$tracked"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && grep -q 'local change' "$WT/$tracked"; then
    ok "hidden edits on assume-unchanged paths survive"
  else
    bad "hidden edits on assume-unchanged paths survive"
  fi
}

case_failed_inspection() {
  fixture inspection
  WT="$WORK/inspection/repo-feat"
  add_wt feat "$WT"
  PATH_PREFIX="$WORK/broken-tools"
  mkdir -p "$PATH_PREFIX"
  printf '#!/usr/bin/env bash\necho "server connection lost" >&2\nexit 1\n' > "$PATH_PREFIX/tmux"
  chmod +x "$PATH_PREFIX/tmux"
  run_prune --apply --idle-days 0 "$REPO"
  if listed_path "$WT" && out_has "tmux"; then
    ok "unexpected tmux inspection error keeps the worktree"
  else
    bad "unexpected tmux inspection error keeps the worktree"
  fi
  rm "$PATH_PREFIX/tmux"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$PATH_PREFIX/stat"
  chmod +x "$PATH_PREFIX/stat"
  run_prune --apply --idle-days 0 "$REPO"
  PATH_PREFIX=""
  if listed_path "$WT" && out_has "activity"; then
    ok "unreadable activity timestamps keep the worktree"
  else
    bad "unreadable activity timestamps keep the worktree"
  fi
}

case_backup_expiry() {
  echo "== old backup refs expire after the grace period =="
  fixture expire
  head=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" update-ref refs/wt-prune-backup/1/main "$head"
  fresh=$(date +%s)
  git -C "$REPO" update-ref "refs/wt-prune-backup/$fresh/main" "$head"
  run_prune --apply "$REPO"
  if ! git -C "$REPO" show-ref --verify --quiet refs/wt-prune-backup/1/main; then
    ok "a backup ref older than 14 days is removed"
  else
    bad "a backup ref older than 14 days is removed" "old ref still exists"
  fi
  if git -C "$REPO" show-ref --verify --quiet "refs/wt-prune-backup/$fresh/main"; then
    ok "a recent backup ref is retained"
  else
    bad "a recent backup ref is retained" "fresh ref missing"
  fi
}

case_whitespace_distinct_squash
case_idle_squash_removed_with_backup
case_reverted_squash_kept
case_changed_squash
case_missing_checkout
case_checkpoint
case_checkpoint_recheck
case_tmux_recheck
case_maven_target
case_merged_idle_removed_with_backup
case_fresh_merged_retained_by_default_idle
case_failed_fetch
case_failed_status
case_replaced_link_and_second_worktree
case_wrong_link_target
case_edited_envrc
case_ignored_local_data
case_locked_and_tmux_busy
case_local_only_merge
case_ambiguous_remote
case_failed_inspection
case_hidden_changes
case_backup_expiry

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
rm -rf "$WORK"
