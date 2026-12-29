#!/usr/bin/env bash
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/agent-send
export WORK
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export PATH="$WORK:$PATH"
cat > "$WORK/tmux" <<'SH'
#!/usr/bin/env bash
set -eu
row() {
  local fmt=$1 pane=$2 cmd=$3 id=$4 win=$5
  fmt=${fmt//'#{session_id}'/\$2}
  fmt=${fmt//'#{window_id}'/$win}
  fmt=${fmt//'#{window_activity}'/100}
  fmt=${fmt//'#{pane_id}'/$pane}
  fmt=${fmt//'#{pane_pid}'/123}
  fmt=${fmt//'#{pane_current_command}'/$cmd}
  fmt=${fmt//'#{pane_in_mode}'/0}
  fmt=${fmt//'#{@agent_state}'/idle}
  echo "${fmt//'#{@opencode-session}'/$id}"
}
case $1 in
  list-panes)
    if [[ $CHANGE == stale ]]; then row "${!#}" %2 zsh ses_old @1; fi
    row "${!#}" %3 "$CMD" ses_A @2 ;;
  display)
    if [[ $4 == %1 ]]; then row "${!#}" %1 zsh '' @1; exit; fi
    id=ses_A
    if [[ -e "$WORK/text" ]]; then
      case "$CHANGE" in
        session) id=ses_B ;;
        shell) CMD=zsh ;;
        gone) exit 1 ;;
      esac
    fi
    row "${!#}" %3 "$CMD" "$id" @2 ;;
  load-buffer) cat > "$WORK/text" ;;
  paste-buffer|select-pane|select-window|send-keys) echo "$*" >> "$WORK/actions" ;;
  delete-buffer) touch "$WORK/deleted" ;;
  display-message) ;;
  *) exit 1 ;;
esac
SH
cat > "$WORK/ps" <<'SH'
#!/usr/bin/env bash
if [[ $CHANGE == process && -e $WORK/text ]]; then echo 789; else echo 456; fi
SH
chmod +x "$WORK"/{tmux,ps}
send() {
  : > "$WORK/actions"
  rm -f "$WORK/text" "$WORK/deleted"
  CMD=$1 CHANGE=$2 bash "$script" %1 <<< 'example'
}
failed=0
for cmd in opencode2 .opencode2-wrap .opencode-wrapp .claude-wrapped agy antigravity; do
  if send "$cmd" stale && grep -q '^paste-buffer -p .* -t %3$' "$WORK/actions" &&
     grep -q '^select-pane -t %3$' "$WORK/actions" && ! grep -q send-keys "$WORK/actions"; then
    echo "PASS: $cmd chosen over a marked shell"
  else
    echo "FAIL: $cmd" >&2; cat "$WORK/actions"; failed=1
  fi
done
for change in session shell gone process; do
  send opencode2 "$change" || true
  if [[ -s $WORK/text && ! -s $WORK/actions && -e $WORK/deleted ]]; then
    echo "PASS: $change before paste discards the buffer without focusing"
  else
    echo "FAIL: $change before paste" >&2; cat "$WORK/actions"; failed=1
  fi
done
exit "$failed"
