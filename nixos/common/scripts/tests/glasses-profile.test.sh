#!/usr/bin/env bash
# Tests for ../glasses-profile: Crisp preset generation/apply, verification,
# auto restore, revert, wrong-model refusal and 90 Hz failure.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/glasses-profile"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/glasses-profile-test.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

SHIM="$WORK/shim"
STATE="$WORK/state"
PROFILE_STATE="$WORK/profiles"
PRESETS="$WORK/presets.json"
LOG="$WORK/log"
OUT="$WORK/out"
mkdir -p "$SHIM" "$STATE" "$PROFILE_STATE"
export STATE LOG PRESETS PROFILE_STATE

JQ=$(command -v jq) || {
  echo 'jq is required' >&2
  exit 1
}
PATH="$SHIM:$(dirname "$JQ"):/usr/bin:/bin"
export PATH
export CRISPCTL="$SHIM/crispctl"
export SYSTEM_PROFILER="$SHIM/system_profiler"
export DISPLAY_ARRANGE="$SHIM/display-arrange"
export OPEN="$SHIM/open"
export OSASCRIPT="$SHIM/osascript"
export PGREP="$SHIM/pgrep"
export CRISP_PROCESS="__test_crisp__"
export GLASSES_PROFILE_STATE="$PROFILE_STATE"
export CRISP_PRESETS_FILE="$PRESETS"
export GLASSES_PROFILE_WAIT_ITERS=5
export GLASSES_PROFILE_WAIT_SLEEP=0.01

cat > "$SHIM/pgrep" <<'SH'
#!/usr/bin/env bash
exit 1
SH

cat > "$SHIM/osascript" <<'SH'
#!/usr/bin/env bash
printf 'osascript %s\n' "$*" >> "$LOG"
exit 0
SH

cat > "$SHIM/open" <<'SH'
#!/usr/bin/env bash
printf 'open %s\n' "$*" >> "$LOG"
[[ " $* " == *" -a Crisp "* ]] && touch "$STATE/up"
exit 0
SH

cat > "$SHIM/display-arrange" <<'SH'
#!/usr/bin/env bash
printf 'arrange %s\n' "$*" >> "$LOG"
exit 0
SH

cat > "$SHIM/crispctl" <<'SH'
#!/usr/bin/env bash
printf 'crispctl %s\n' "$*" >> "$LOG"

if [[ -f $STATE/down && ! -f $STATE/up ]]; then
  echo '{"ok":false,"error":"Crisp unreachable"}'
  exit 1
fi

case "${1:-} ${2:-}" in
  'display list')
    cat "$STATE/display.json"
    ;;
  'preset apply')
    name=${3:-}
    [[ -f $PRESETS ]] || { echo '{"ok":false,"error":"missing presets"}'; exit 3; }
    preset=$(jq -c --arg n "$name" '.[] | select(.name == $n)' "$PRESETS")
    [[ -n $preset ]] || { echo '{"ok":false,"error":"unknown preset"}'; exit 3; }
    [[ ${IGNORE_APPLY:-0} == 1 ]] && { echo '{"ok":true}'; exit 0; }

    entry=$(jq -c '.displays[0]' <<<"$preset")
    w=$(jq -r '.width' <<<"$entry")
    h=$(jq -r '.height' <<<"$entry")
    hidpi=$(jq -c '.isHiDPI' <<<"$entry")
    hz=$(jq -r '.refreshRate' <<<"$entry")
    [[ -n ${APPLY_HZ:-} ]] && hz=$APPLY_HZ
    if [[ $hidpi == true ]]; then
      pw=$((w * 2)); ph=$((h * 2))
    else
      pw=$w; ph=$h
    fi
    tmp=$(mktemp)
    jq --argjson w "$w" --argjson h "$h" --argjson pw "$pw" --argjson ph "$ph" \
      --argjson hidpi "$hidpi" --argjson hz "$hz" \
      '.displays[0].resolution = {
         logicalWidth: $w, logicalHeight: $h,
         pixelWidth: $pw, pixelHeight: $ph,
         isHiDPI: $hidpi, refreshRate: $hz
       }' "$STATE/display.json" >"$tmp" && mv "$tmp" "$STATE/display.json"
    echo '{"ok":true}'
    ;;
  'preset list')
    if [[ -f $PRESETS ]]; then
      jq -c '{ok:true,presets:[.[] | {name:.name,id:.id,captures:["resolution"]}]}' "$PRESETS"
    else
      echo '{"ok":true,"presets":[]}'
    fi
    ;;
  *)
    echo '{"ok":false,"error":"unexpected command"}'
    exit 2
    ;;
esac
SH

cat > "$SHIM/system_profiler" <<'SH'
#!/usr/bin/env bash
printf 'system_profiler %s\n' "$*" >> "$LOG"
name=$(jq -r '.displays[0].name' "$STATE/display.json")
if [[ " $* " == *" -json "* ]]; then
  lw=$(jq -r '.displays[0].resolution.logicalWidth' "$STATE/display.json")
  lh=$(jq -r '.displays[0].resolution.logicalHeight' "$STATE/display.json")
  pw=$(jq -r '.displays[0].resolution.pixelWidth' "$STATE/display.json")
  ph=$(jq -r '.displays[0].resolution.pixelHeight' "$STATE/display.json")
  hz=$(jq -r '.displays[0].resolution.refreshRate' "$STATE/display.json")
  jq -n --arg name "$name" --arg pixels "$pw x $ph" \
    --arg logical "$lw x $lh @ $(printf '%.2f' "$hz")Hz" \
    --arg mirror spdisplays_off \
    '{SPDisplaysDataType:[{spdisplays_ndrvs:[{
      _name:$name, _spdisplays_pixels:$pixels,
      _spdisplays_resolution:$logical, spdisplays_mirror:$mirror
    }]}]}'
else
  printf 'Graphics/Displays:\n    %s:\n      Resolution: test\n' "$name"
fi
SH

chmod +x "$SHIM"/*

fail() {
  echo "FAIL: $*" >&2
  [[ -f $OUT ]] && cat "$OUT" >&2
  exit 1
}

run_ok() {
  if ! bash "$SCRIPT" "$@" >"$OUT" 2>&1; then
    fail "expected success: $*"
  fi
}

run_fail() {
  if bash "$SCRIPT" "$@" >"$OUT" 2>&1; then
    fail "expected failure: $*"
  fi
}

assert_jq() {
  local filter=$1 file=$2
  jq -e "$filter" "$file" >/dev/null || fail "jq assertion failed: $filter ($file)"
}

reset_1s() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":2,"name":"XREAL 1S","uuid":"1885BEE2-AC71-4A8E-9C05-AFB2DFB7FFD4","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1280,"logicalHeight":800,"pixelWidth":2560,"pixelHeight":1600,"isHiDPI":true,"refreshRate":120}}]}
JSON
}

reset_onepro() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":3,"name":"XREAL One Pro","uuid":"2171E000-B413-452E-B27A-0C6BBB2B6560","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1280,"logicalHeight":720,"pixelWidth":2560,"pixelHeight":1440,"isHiDPI":true,"refreshRate":120}}]}
JSON
}

# 1. Native HiDPI apply generates the preset, applies it and verifies.
reset_1s
run_ok apply 1s-native-hidpi
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1200 and .isHiDPI == true and .pixelWidth == 3840 and .pixelHeight == 2400 and .refreshRate == 120' "$STATE/display.json"
assert_jq '.[] | select(.name == "1s-native-hidpi") | .displays[0] | .width == 1920 and .height == 1200 and .isHiDPI == true and .refreshRate == 120 and .color.profile.path == "/System/Library/ColorSync/Profiles/sRGB Profile.icc"' "$PRESETS"
grep -q '^arrange above$' "$LOG" || fail 'display-arrange above was not called'
[[ $(cat "$PROFILE_STATE/last-1s") == 1s-native-hidpi ]] || fail 'last-1s not written'
assert_jq '.logicalWidth == 1280 and .logicalHeight == 800' "$PROFILE_STATE/previous-1s.json"

# 2. LoDPI apply.
reset_1s
run_ok apply 1s-native
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1200 and .isHiDPI == false and .pixelWidth == 1920 and .pixelHeight == 1200' "$STATE/display.json"

# 3. One Pro apply.
reset_onepro
run_ok apply op-native-hidpi
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1080 and .isHiDPI == true and .pixelWidth == 3840 and .pixelHeight == 2160' "$STATE/display.json"

# 3b. One Pro Reading host timing (the OSD image mode is manual).
reset_onepro
run_ok apply op-reading
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1080 and .isHiDPI == false and .refreshRate == 90' "$STATE/display.json"

# 4. Wrong model is refused.
reset_1s
run_fail apply op-native-hidpi
grep -q 'for onepro' "$OUT" || fail 'wrong-model error missing'

# 5. auto restores the saved host profile.
reset_1s
printf '1s-native\n' >"$PROFILE_STATE/last-1s"
run_ok auto
assert_jq '.displays[0].resolution | .isHiDPI == false and .logicalWidth == 1920' "$STATE/display.json"

# 5b. A fresh machine defaults auto to the 3 m work host profiles.
reset_1s
run_ok auto
assert_jq '.displays[0].resolution | .logicalWidth == 1344 and .logicalHeight == 840 and .isHiDPI == true' "$STATE/display.json"
reset_onepro
run_ok auto
assert_jq '.displays[0].resolution | .logicalWidth == 1600 and .logicalHeight == 900 and .isHiDPI == true' "$STATE/display.json"

# 6. revert returns to the mode before the first apply.
reset_1s
run_ok apply 1s-native-hidpi
run_ok revert
assert_jq '.displays[0].resolution | .logicalWidth == 1280 and .logicalHeight == 800 and .isHiDPI == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/previous-1s.json ]] || fail 'previous-1s.json was not removed'

# 7. Verification failure when Crisp does not change the mode.
reset_1s
export IGNORE_APPLY=1
run_fail apply 1s-native-hidpi
unset IGNORE_APPLY
grep -q 'did not reach' "$OUT" || fail 'verification failure message missing'

# 8. 90 Hz (Reading mode) fails instead of claiming success.
reset_1s
export APPLY_HZ=90
run_fail apply 1s-native-hidpi
unset APPLY_HZ
grep -q 'did not reach' "$OUT" || fail '90 Hz failure message missing'

# 9. User presets survive the managed merge.
reset_1s
cat >"$PRESETS" <<'JSON'
[{"id":"99999999-8888-7777-6666-555555555555","name":"MyPreset","icon":"display","displays":[]}]
JSON
run_ok apply 1s-native-hidpi
assert_jq '.[] | select(.name == "MyPreset")' "$PRESETS"
assert_jq '.[] | select(.name == "1s-native-hidpi")' "$PRESETS"

# 10. Crisp down: apply starts it and succeeds.
reset_1s
touch "$STATE/down"
run_ok apply 1s-native-hidpi
grep -q '^open -a Crisp' "$LOG" || fail 'Crisp was not started'

# 11. list reports the connected model and wrong-model rows.
reset_1s
run_ok list
grep -q '1s-native-hidpi' "$OUT" || fail '1S profile missing from list'
grep -q 'wrong model' "$OUT" || fail 'wrong-model row missing from list'

echo 'glasses-profile tests passed'
