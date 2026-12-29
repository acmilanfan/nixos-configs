#!/usr/bin/env bash
# Render both desktop branches against fake helpers so the same transition
# exercises Linux and macOS without contacting either desktop.
set -euo pipefail
module=$(cd "$(dirname "$0")/../.." && pwd)/tmux.nix
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" PATH="$work:$PATH" TMUX_PANE=%1 AGENT_STATE_OFF=0
# shellcheck disable=SC2016 # Substitute literal Nix expressions.
sed -n "/writeShellScriptBin \"agent-state\" ''$/,/^  '';/p" "$module" |
  sed -e '1d;$d' -e "s/''\\\${/\${/g" -e '/lib.optionalString/d' -e "/^    ''}/d" \
      -e 's|${tmux-agent-indicator}/share/tmux-plugins/agent-indicator/scripts/agent-state.sh|indicator|' \
      -e 's|${pkgs.jq}/bin/jq|jq|' -e 's|/usr/bin/open|fake-open|' \
      -e 's|${pkgs.libnotify}/bin/notify-send|fake-notify|' > "$work/agent-state"
test -s "$work/agent-state"
if grep -q '/usr/bin/open' "$work/agent-state"; then exit 1; fi
cat > "$work/tmux" <<'SH'
#!/usr/bin/env bash
case "$1" in
  show) cat "$HOME/state" ;;
  set) [[ $5 == @agent_state ]] && echo "$6" > "$HOME/state" ;;
  display) echo 0 ;;
esac
SH
for command in fake-open fake-notify indicator; do
  # shellcheck disable=SC2016 # The shim expands these variables.
  printf '#!/usr/bin/env bash\necho "$*" >> "$HOME/%s.log"\n' "$command" > "$work/$command"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/pgrep"
chmod +x "$work"/{tmux,fake-open,fake-notify,indicator,pgrep}
echo running > "$work/state"
run() { bash "$work/agent-state" "$@" --agent opencode --state needs-input; }
run --quiet
[[ $(cat "$work/state") == needs-input && -s $work/indicator.log ]]
[[ ! -e $work/fake-open.log && ! -e $work/fake-notify.log ]] || { echo "FAIL: quiet transition alerted"; exit 1; }
run --notify
run
for desktop in fake-open fake-notify; do
  [[ $(wc -l < "$work/$desktop.log") -eq 1 ]] || { echo "FAIL: $desktop missing/duplicate alert"; exit 1; }
done
