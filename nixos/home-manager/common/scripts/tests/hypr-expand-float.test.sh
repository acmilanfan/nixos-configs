#!/usr/bin/env bash
set -euo pipefail

script=$(dirname "$0")/../hypr-expand-float
scratch="$HOME/ai/artifacts/nixos-configs/fullscreen-2026-11-29"
mkdir -p "$scratch"
export FIXTURE
FIXTURE=$(mktemp -d "$scratch/expand-float.XXXXXX")
export XDG_RUNTIME_DIR="$FIXTURE/runtime"
export HOME="$FIXTURE/home"
mkdir -p "$HOME/.local/state"
trap 'rm -rf "$FIXTURE"' EXIT
export PATH="$FIXTURE:$PATH"

cat > "$FIXTURE/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    'activewindow -j'|'-j activewindow') cat "$FIXTURE/window.json" ;;
    'monitors -j'|'-j monitors') cat "$FIXTURE/monitors.json" ;;
    dispatch\ *) shift; printf '%s\n' "$*" >> "$FIXTURE/dispatch" ;;
    eval\ *) shift; printf '%s\n' "$*" >> "$FIXTURE/eval" ;;
    *) exit 2 ;;
esac
EOF
cat > "$FIXTURE/hypr-bar-toggle" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FIXTURE/bars"
EOF
chmod +x "$FIXTURE/hyprctl" "$FIXTURE/hypr-bar-toggle"

window() { printf '%s\n' "$1" > "$FIXTURE/window.json"; }
monitors() { printf '%s\n' "$1" > "$FIXTURE/monitors.json"; }
bars_state() {
    printf '{"top":%s,"bottom":%s,"external":true}\n' "${1:-true}" "${2:-true}" \
        > "$HOME/.local/state/quickshell-bars.json"
}
state() { mkdir -p "$XDG_RUNTIME_DIR/hypr-expand-float"; printf '{"hidden_bar":"bottom"}\n' > "$XDG_RUNTIME_DIR/hypr-expand-float/stable-a"; }
clear_state() { rm -rf "$XDG_RUNTIME_DIR/hypr-expand-float"; }
run() { rm -f "$FIXTURE/dispatch" "$FIXTURE/eval" "$FIXTURE/bars"; bash "$script"; }
dispatches() { cat "$FIXTURE/dispatch" 2>/dev/null || true; }
evals() { cat "$FIXTURE/eval" 2>/dev/null || true; }
bars() { cat "$FIXTURE/bars" 2>/dev/null || true; }
state_file="$XDG_RUNTIME_DIR/hypr-expand-float/stable-a"

single='[
  {"name":"eDP-1","x":0,"y":0,"width":2880,"height":1800,"scale":1.6,"reserved":[0,34,0,0],"disabled":false,"activeWorkspace":{"name":"11"}},
  {"name":"eDP-2","x":0,"y":1130,"width":2880,"height":1800,"scale":1.6,"reserved":[0,34,0,0],"disabled":false,"activeWorkspace":{"name":"yb-pad"}}
]'
dual='[
  {"name":"eDP-1","x":0,"y":0,"width":2880,"height":1800,"scale":1.6,"reserved":[0,34,0,0],"disabled":false,"activeWorkspace":{"name":"11"}},
  {"name":"eDP-2","x":0,"y":1130,"width":2880,"height":1800,"scale":1.6,"reserved":[0,34,0,0],"disabled":false,"activeWorkspace":{"name":"1"}}
]'
dual_notop='[
  {"name":"eDP-1","x":0,"y":0,"width":2880,"height":1800,"scale":1.6,"reserved":[0,0,0,0],"disabled":false,"activeWorkspace":{"name":"11"}},
  {"name":"eDP-2","x":0,"y":1130,"width":2880,"height":1800,"scale":1.6,"reserved":[0,34,0,0],"disabled":false,"activeWorkspace":{"name":"1"}}
]'
window_base='"address":"0xabc","stableId":"stable-a","fullscreenHandler":"default"'
clear_state
bars_state

# One visible screen: maximize below the panel, never float, no bar toggle.
monitors "$single"
window "{$window_base,\"fullscreen\":0,\"fullscreenClient\":0}"
run
[[ $(dispatches) == 'hl.dsp.window.fullscreen_state({internal = 1, client = 1, layout_aware = false})' ]]
[[ -z $(evals)$(bars) ]]
window "{$window_base,\"fullscreen\":1,\"fullscreenClient\":1}"
run
[[ $(dispatches) == 'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})' ]]
[[ -z $(evals)$(bars) ]]

# An existing span collapses even after switching to a single-screen mode,
# including restoring a hidden bottom bar.
state
bars_state true false
monitors "$single"
window "{$window_base,\"fullscreen\":0,\"fullscreenClient\":0}"
run
[[ $(dispatches) == $'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})\nhl.dsp.window.float({action = \'disable\'})' ]]
[[ $(evals) == 'hl.dsp.window.set_prop({prop = "noborder", value = 0})' ]]
[[ $(bars) == bottom ]]
[[ ! -e "$state_file" ]]
clear_state

# Scrolling layout keeps its handler.
monitors "$single"
window "{\"address\":\"0xabc\",\"stableId\":\"stable-a\",\"fullscreenHandler\":\"scrolling\",\"fullscreen\":0,\"fullscreenClient\":0}"
run
[[ $(dispatches) == 'hl.dsp.window.fullscreen_state({internal = 1, client = 1, layout_aware = true})' ]]

# Two visible screens: start below the top bar's reserved area, hide the
# stacked bottom bar, and span to the bottom of the lower screen.
clear_state
bars_state true true
monitors "$dual"
window "{$window_base,\"fullscreen\":0,\"fullscreenClient\":0}"
run
[[ $(dispatches) == $'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})\nhl.dsp.window.float({action = \'enable\'})\nhl.dsp.window.resize({x = 1800, y = 2221})\nhl.dsp.window.move({x = 0, y = 34, relative = false})' ]]
[[ $(evals) == 'hl.dsp.window.set_prop({prop = "noborder", value = 1})' ]]
[[ $(bars) == bottom ]]
[[ $(jq -r .hidden_bar "$state_file") == bottom ]]

# Collapsing restores the bottom bar (after Quickshell marks it hidden).
bars_state true false
run
[[ $(dispatches) == $'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})\nhl.dsp.window.float({action = \'disable\'})' ]]
[[ $(evals) == 'hl.dsp.window.set_prop({prop = "noborder", value = 0})' ]]
[[ $(bars) == bottom ]]
[[ ! -e "$state_file" ]]

# If the bottom bar was already hidden, do not toggle it on collapse.
clear_state
bars_state true false
monitors "$dual"
run
[[ $(dispatches) == $'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})\nhl.dsp.window.float({action = \'enable\'})\nhl.dsp.window.resize({x = 1800, y = 2221})\nhl.dsp.window.move({x = 0, y = 34, relative = false})' ]]
[[ -z $(bars) ]]
[[ $(jq -r .hidden_bar "$state_file") == '' ]]
run
[[ -z $(bars) ]]

# If the top bar is hidden, reserved top is 0 and the span is full-screen.
clear_state
bars_state false true
monitors "$dual_notop"
run
grep -qx 'hl.dsp.window.resize({x = 1800, y = 2255})' <<<"$(dispatches)"
grep -qx 'hl.dsp.window.move({x = 0, y = 0, relative = false})' <<<"$(dispatches)"
[[ $(bars) == bottom ]]

# Maximized/fullscreen windows are cleared before the span.
clear_state
bars_state true true
monitors "$dual"
window "{$window_base,\"fullscreen\":2,\"fullscreenClient\":2}"
run
grep -qx 'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})' <<<"$(dispatches)"
grep -qx 'hl.dsp.window.float({action = '\''enable'\''})' <<<"$(dispatches)"
grep -qx 'hl.dsp.window.resize({x = 1800, y = 2221})' <<<"$(dispatches)"

# Invalid/no active window is a no-op.
clear_state
window 'Invalid'
run
[[ -z $(dispatches)$(evals)$(bars) ]]

echo 'hypr-expand-float: all cases passed'
