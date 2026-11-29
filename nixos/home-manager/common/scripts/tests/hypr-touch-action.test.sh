#!/usr/bin/env bash
set -euo pipefail

script=$(dirname "$0")/../hypr-touch-action
scratch="$HOME/ai/artifacts/nixos-configs/fullscreen-2026-11-29"
mkdir -p "$scratch"
export FIXTURE
FIXTURE=$(mktemp -d "$scratch/touch-action.XXXXXX")
trap 'rm -rf "$FIXTURE"' EXIT
export PATH="$FIXTURE:$PATH"

cat > "$FIXTURE/vicinae" <<'EOF'
#!/usr/bin/env bash
cat "$FIXTURE/choice"
EOF
cat > "$FIXTURE/hypr-expand-float" <<'EOF'
#!/usr/bin/env bash
printf 'called\n' > "$FIXTURE/expanded"
EOF
cat > "$FIXTURE/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    'activewindow -j'|'-j activewindow') cat "$FIXTURE/window.json" ;;
    dispatch\ *) shift; printf '%s\n' "$*" >> "$FIXTURE/dispatch" ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$FIXTURE/vicinae" "$FIXTURE/hyprctl" "$FIXTURE/hypr-expand-float"

window() { printf '%s\n' "$1" > "$FIXTURE/window.json"; }
run() { rm -f "$FIXTURE/dispatch"; printf '%s\n' "$1" > "$FIXTURE/choice"; bash "$script"; }
dispatches() { cat "$FIXTURE/dispatch" 2>/dev/null || true; }
check() {
    local from=$1 expected=$2
    window "$from"
    run Fullscreen
    [[ $(dispatches) == "$expected" ]] ||
        { echo "$from: got $(dispatches)" >&2; exit 1; }
}

check '{"address":"0xabc","fullscreen":0,"fullscreenClient":0,"fullscreenHandler":"default"}' \
    'hl.dsp.window.fullscreen_state({internal = 2, client = 2, layout_aware = false})'
check '{"address":"0xabc","fullscreen":1,"fullscreenClient":1,"fullscreenHandler":"default"}' \
    'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})'
check '{"address":"0xabc","fullscreen":2,"fullscreenClient":2,"fullscreenHandler":"default"}' \
    'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})'
check '{"address":"0xabc","fullscreen":0,"fullscreenClient":1,"fullscreenHandler":"default"}' \
    'hl.dsp.window.fullscreen_state({internal = 0, client = 0, layout_aware = false})'
check '{"address":"0xabc","fullscreen":0,"fullscreenClient":0,"fullscreenHandler":"scrolling"}' \
    'hl.dsp.window.fullscreen_state({internal = 2, client = 2, layout_aware = true})'

window '{"address":"0xabc","fullscreen":0,"fullscreenClient":0,"fullscreenHandler":"default"}'
rm -f "$FIXTURE/expanded"
run 'Expand screens'
[[ -f "$FIXTURE/expanded" ]]

window 'Invalid'
run Fullscreen
[[ -z $(dispatches) ]]

echo 'hypr-touch-action: all cases passed'
