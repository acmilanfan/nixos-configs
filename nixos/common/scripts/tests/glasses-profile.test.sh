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
PATH="$SHIM:$(dirname "$JQ"):$PATH:/usr/bin:/bin"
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
rc=${ARRANGE_RC:-0}
[[ $rc == 0 ]] || echo "display-arrange: stub exit $rc" >&2
exit "$rc"
SH

cat > "$SHIM/crispctl" <<'SH'
#!/usr/bin/env bash
printf 'crispctl %s\n' "$*" >> "$LOG"

# Like crispctl 1.8+, print JSON only with --json; otherwise a text table.
json=0
args=()
for a in "$@"; do
  if [[ $a == --json ]]; then json=1; else args+=("$a"); fi
done
set -- "${args[@]}"

if [[ -f $STATE/down && ! -f $STATE/up ]]; then
  echo '{"ok":false,"error":"Crisp unreachable"}'
  exit 1
fi

case "${1:-} ${2:-}" in
  'display list')
    if [[ $json == 1 ]]; then
      cat "$STATE/display.json"
    else
      echo 'ID  NAME           BRIGHTNESS  RESOLUTION            BACKEND  UUID'
      jq -r '.displays[] | "\(.id)  \(.name)  50%  text  unknown  \(.uuid)"' "$STATE/display.json"
    fi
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
  'display disconnect' | 'display connect')
    if [[ ${2} == connect && ${CONNECT_RC:-0} != 0 ]]; then
      exit "$CONNECT_RC"
    fi
    if [[ ${2} == disconnect && ${DISCONNECT_RC:-0} != 0 ]]; then
      echo '{"ok":false,"error":"stub disconnect failure"}'
      exit "$DISCONNECT_RC"
    fi
    uuid=${3:-}
    jq -e --arg u "$uuid" '.displays[] | select(.uuid == $u)' "$STATE/display.json" >/dev/null ||
      { echo '{"ok":false,"error":"display not found"}'; exit 3; }
    connected=false
    [[ ${1} == display && ${2} == connect ]] && connected=true
    tmp=$(mktemp)
    jq --arg u "$uuid" --argjson c "$connected" \
      '(.displays[] | select(.uuid == $u) | .connected) = $c' \
      "$STATE/display.json" >"$tmp" && mv "$tmp" "$STATE/display.json"
    echo '{"ok":true}'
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

reset_onepro() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":3,"name":"XREAL One Pro","uuid":"2171E000-B413-452E-B27A-0C6BBB2B6560","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1280,"logicalHeight":720,"pixelWidth":2560,"pixelHeight":1440,"isHiDPI":true,"refreshRate":120}},{"id":1,"name":"Built-in Display","uuid":"37D8832A-2D66-02CA-B9F7-8F30A301B230","connected":true,"isBuiltin":true,"resolution":{"logicalWidth":1512,"logicalHeight":982,"pixelWidth":3024,"pixelHeight":1964,"isHiDPI":true,"refreshRate":120}}]}
JSON
}

reset_other() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":4,"name":"XREAL Other","uuid":"00000000-0000-0000-0000-000000000000","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1280,"logicalHeight":720,"pixelWidth":2560,"pixelHeight":1440,"isHiDPI":true,"refreshRate":120}},{"id":1,"name":"Built-in Display","uuid":"37D8832A-2D66-02CA-B9F7-8F30A301B230","connected":true,"isBuiltin":true,"resolution":{"logicalWidth":1512,"logicalHeight":982,"pixelWidth":3024,"pixelHeight":1964,"isHiDPI":true,"refreshRate":120}}]}
JSON
}

reset_no_xreal() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":1,"name":"Built-in Display","uuid":"37D8832A-2D66-02CA-B9F7-8F30A301B230","connected":true,"isBuiltin":true,"resolution":{"logicalWidth":1512,"logicalHeight":982,"pixelWidth":3024,"pixelHeight":1964,"isHiDPI":true,"refreshRate":120}},{"id":2,"name":"External Monitor","uuid":"11111111-2222-3333-4444-555555555555","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1920,"logicalHeight":1080,"pixelWidth":1920,"pixelHeight":1080,"isHiDPI":false,"refreshRate":60}}]}
JSON
}

reset_no_builtin() {
  rm -rf "$STATE" "$PROFILE_STATE" "$PRESETS" "$LOG" "$OUT"
  mkdir -p "$STATE" "$PROFILE_STATE"
  cat >"$STATE/display.json" <<'JSON'
{"ok":true,"displays":[{"id":3,"name":"XREAL One Pro","uuid":"2171E000-B413-452E-B27A-0C6BBB2B6560","connected":true,"isBuiltin":false,"resolution":{"logicalWidth":1280,"logicalHeight":720,"pixelWidth":2560,"pixelHeight":1440,"isHiDPI":true,"refreshRate":120}}]}
JSON
}

# 1. Native HiDPI apply generates the preset, applies it and verifies.
reset_onepro
run_ok apply op-native-hidpi
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1080 and .isHiDPI == true and .pixelWidth == 3840 and .pixelHeight == 2160 and .refreshRate == 120' "$STATE/display.json"
assert_jq '.[] | select(.name == "op-native-hidpi") | .displays[0] | .width == 1920 and .height == 1080 and .isHiDPI == true and .refreshRate == 120 and .color.profile.path == "/System/Library/ColorSync/Profiles/sRGB Profile.icc"' "$PRESETS"
grep -q '^arrange above$' "$LOG" || fail 'display-arrange above was not called'
[[ $(cat "$PROFILE_STATE/last-onepro") == op-native-hidpi ]] || fail 'last-onepro not written'
assert_jq '.logicalWidth == 1280 and .logicalHeight == 720' "$PROFILE_STATE/previous-onepro.json"

# 2. LoDPI apply.
reset_onepro
run_ok apply op-native
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1080 and .isHiDPI == false and .pixelWidth == 1920 and .pixelHeight == 1080' "$STATE/display.json"

# 3. Reading host timing (the OSD image mode is manual).
reset_onepro
run_ok apply op-reading
assert_jq '.displays[0].resolution | .logicalWidth == 1920 and .logicalHeight == 1080 and .isHiDPI == false and .refreshRate == 90' "$STATE/display.json"

# 4. Unsupported model is refused.
reset_other
run_fail apply op-native-hidpi
grep -q 'unsupported XREAL model: XREAL Other' "$OUT" || fail 'unsupported-model error missing'

# 5. auto restores the saved host profile.
reset_onepro
printf 'op-native\n' >"$PROFILE_STATE/last-onepro"
run_ok auto
assert_jq '.displays[0].resolution | .isHiDPI == false and .logicalWidth == 1920' "$STATE/display.json"
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
[[ -f $PROFILE_STATE/internal-off ]] || fail 'auto did not arm the built-in mode'

# 5b. A fresh machine defaults auto to the 3 m work profile.
reset_onepro
run_ok auto
assert_jq '.displays[0].resolution | .logicalWidth == 1600 and .logicalHeight == 900 and .isHiDPI == true' "$STATE/display.json"

# 6. revert returns to the mode before the first apply.
reset_onepro
run_ok apply op-native-hidpi
run_ok revert
assert_jq '.displays[0].resolution | .logicalWidth == 1280 and .logicalHeight == 720 and .isHiDPI == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/previous-onepro.json ]] || fail 'previous-onepro.json was not removed'

# 6b. A truncated saved mode fails revert without touching the user's presets.
reset_onepro
cat >"$PRESETS" <<'JSON'
[{"id":"99999999-8888-7777-6666-555555555555","name":"MyPreset","icon":"display","displays":[]}]
JSON
: >"$PROFILE_STATE/previous-onepro.json"
run_fail revert
assert_jq 'length == 1 and .[0].name == "MyPreset"' "$PRESETS"
grep -q 'left unchanged' "$OUT" || fail 'bad-preset error missing'
rm -f "$PROFILE_STATE/previous-onepro.json"

# 7. Verification failure when Crisp does not change the mode.
reset_onepro
export IGNORE_APPLY=1
run_fail apply op-native-hidpi
unset IGNORE_APPLY
grep -q 'did not reach' "$OUT" || fail 'verification failure message missing'

# 8. 90 Hz (Reading mode) fails instead of claiming success.
reset_onepro
export APPLY_HZ=90
run_fail apply op-native-hidpi
unset APPLY_HZ
grep -q 'did not reach' "$OUT" || fail '90 Hz failure message missing'

# 9. User presets survive the managed merge.
reset_onepro
cat >"$PRESETS" <<'JSON'
[{"id":"99999999-8888-7777-6666-555555555555","name":"MyPreset","icon":"display","displays":[]}]
JSON
run_ok apply op-native-hidpi
assert_jq '.[] | select(.name == "MyPreset")' "$PRESETS"
assert_jq '.[] | select(.name == "op-native-hidpi")' "$PRESETS"

# 10. Crisp down: apply starts it and succeeds.
reset_onepro
touch "$STATE/down"
run_ok apply op-native-hidpi
grep -q '^open -a Crisp' "$LOG" || fail 'Crisp was not started'

# 11. list reports the connected model and rejects an unsupported one.
reset_onepro
run_ok list
grep -q 'op-native-hidpi' "$OUT" || fail 'One Pro profile missing from list'
grep -q 'connected: XREAL One Pro (onepro)' "$OUT" || fail 'connected One Pro missing from list'
reset_other
run_ok list
grep -q 'wrong model' "$OUT" || fail 'wrong-model row missing from list'

# 12. With the lid closed there is no built-in screen to arrange against
# (display-arrange exits 3): apply stays quiet. Other arrange errors warn.
reset_onepro
ARRANGE_RC=3 run_ok apply op-native-hidpi
grep -q 'could not arrange' "$OUT" && fail 'apply warned with no built-in screen'
reset_onepro
ARRANGE_RC=1 run_ok apply op-native-hidpi
grep -q 'could not arrange' "$OUT" || fail 'apply hid a real arrange failure'

# 13. internal off disconnects the built-in and arms the marker.
reset_onepro
run_ok internal off
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
[[ -f $PROFILE_STATE/internal-off ]] || fail 'internal off did not arm the marker'
grep -q '^crispctl display disconnect 37D8832A-2D66-02CA-B9F7-8F30A301B230 --json$' "$LOG" ||
  fail 'internal off did not call display disconnect'

# 14. internal on reconnects and clears the marker.
run_ok internal on
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'internal on did not clear the marker'
grep -q '^crispctl display connect 37D8832A-2D66-02CA-B9F7-8F30A301B230 --json$' "$LOG" ||
  fail 'internal on did not call display connect'

# 15. internal off refuses without an XREAL.
reset_no_xreal
run_fail internal off
grep -q 'no XREAL connected' "$OUT" || fail 'internal off accepted a missing XREAL'
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'internal off armed without an XREAL'

# 16. Lid closed (no built-in entry): off succeeds without arming.
reset_no_builtin
run_ok internal off
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'internal off armed with no built-in entry'

# 17. Crisp down: internal off starts it.
reset_onepro
touch "$STATE/down"
run_ok internal off
grep -q '^open -a Crisp' "$LOG" || fail 'internal off did not start Crisp'

# 18. internal status reports the built-in and armed state.
run_ok internal status
grep -q 'built-in:  disconnected' "$OUT" || fail 'internal status missed disconnected built-in'
grep -q 'armed:     yes' "$OUT" || fail 'internal status missed the armed marker'

# 19. auto without an XREAL restores the built-in only when armed.
reset_no_xreal
jq '(.displays[] | select(.isBuiltin) | .connected) = false' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
: >"$PROFILE_STATE/internal-off"
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
assert_jq '.displays[] | select(.name == "External Monitor") | .connected == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'auto did not clear the marker after restoring'
grep -q '^crispctl display connect 37D8832A-2D66-02CA-B9F7-8F30A301B230 --json$' "$LOG" ||
  fail 'auto did not reconnect the built-in'

# 20. auto without an XREAL leaves an unarmed built-in alone.
reset_no_xreal
jq '(.displays[] | select(.isBuiltin) | .connected) = false' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
! grep -q '^crispctl display connect' "$LOG" || fail 'auto touched a manually disconnected built-in'

# 21. Repeated auto while connected remains armed and does not fail.
reset_onepro
run_ok auto
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
[[ -f $PROFILE_STATE/internal-off ]] || fail 'repeated auto lost the marker'

# 22. A built-in manually disconnected before the glasses connect is not adopted.
reset_no_xreal
jq '(.displays[] | select(.isBuiltin) | .connected) = false' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
jq '.displays = [{
  id: 3,
  name: "XREAL One Pro",
  uuid: "2171E000-B413-452E-B27A-0C6BBB2B6560",
  connected: true,
  isBuiltin: false,
  resolution: {logicalWidth: 1280, logicalHeight: 720, pixelWidth: 2560, pixelHeight: 1440, isHiDPI: true, refreshRate: 120}
}] + .displays' "$STATE/display.json" >"$STATE/display.tmp" &&
  mv "$STATE/display.tmp" "$STATE/display.json"
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'auto adopted a manual built-in disconnect'
! grep -q '^crispctl display disconnect' "$LOG" || fail 'auto disconnected an already-off built-in'
jq 'del(.displays[] | select(.name == "XREAL One Pro"))' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
! grep -q '^crispctl display connect' "$LOG" || fail 'auto undid a manual disconnect on unplug'

# 23. auto does not hide the built-in when the saved host profile fails.
reset_onepro
printf 'bogus\n' >"$PROFILE_STATE/last-onepro"
run_fail auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'auto armed after a profile failure'
! grep -q '^crispctl display disconnect' "$LOG" || fail 'auto disconnected after a profile failure'
grep -q 'unknown profile' "$OUT" || fail 'profile failure not reported'

# Helpers for the cases below: plug/unplug the glasses and open/close the lid
# while keeping the built-in's Crisp state.
unplug_xreal() {
  jq 'del(.displays[] | select(.name == "XREAL One Pro"))' \
    "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
}
plug_xreal() {
  jq '.displays = [{
    id: 3,
    name: "XREAL One Pro",
    uuid: "2171E000-B413-452E-B27A-0C6BBB2B6560",
    connected: true,
    isBuiltin: false,
    resolution: {logicalWidth: 1280, logicalHeight: 720, pixelWidth: 2560, pixelHeight: 1440, isHiDPI: true, refreshRate: 120}
  }] + .displays' "$STATE/display.json" >"$STATE/display.tmp" &&
    mv "$STATE/display.tmp" "$STATE/display.json"
}
close_lid() {
  jq '.closed = [.displays[] | select(.isBuiltin)] | del(.displays[] | select(.isBuiltin))' \
    "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
}
open_lid() {
  jq '.displays += .closed | del(.closed)' \
    "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
}

# A failed manual reconnect is retried on the next auto event.
reset_onepro
run_ok auto
CONNECT_RC=1 run_fail internal on
[[ -f $PROFILE_STATE/internal-off && -f $PROFILE_STATE/internal-keep ]] || fail 'lost pending reconnect'
run_ok auto
[[ ! -e $PROFILE_STATE/internal-off && -f $PROFILE_STATE/internal-keep ]] || fail 'auto did not finish pending reconnect'
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"

# 24. internal on while the glasses are connected survives the auto run that
# the resulting screen change triggers.
reset_onepro
run_ok auto
run_ok internal on
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
[[ -f $PROFILE_STATE/internal-keep ]] || fail 'internal on with glasses did not set keep-on'
: >"$LOG"
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
! grep -q '^crispctl display disconnect' "$LOG" || fail 'auto overrode internal on'
grep -q 'kept on' "$OUT" || fail 'auto did not report the kept-on built-in'
run_ok internal status
grep -q 'kept on:   yes' "$OUT" || fail 'internal status missed keep-on'

# 25. Unplugging ends keep-on; the next connection disconnects the built-in again.
unplug_xreal
run_ok auto
[[ ! -e $PROFILE_STATE/internal-keep ]] || fail 'unplug did not clear keep-on'
plug_xreal
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"

# 26. internal off cancels keep-on.
reset_onepro
run_ok internal on
[[ -f $PROFILE_STATE/internal-keep ]] || fail 'internal on did not set keep-on'
run_ok internal off
[[ ! -e $PROFILE_STATE/internal-keep ]] || fail 'internal off left keep-on'
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"

# 27. internal on without glasses does not set keep-on.
reset_no_xreal
run_ok internal on
[[ ! -e $PROFILE_STATE/internal-keep ]] || fail 'internal on without glasses set keep-on'

# 28. Unplugging with the lid closed keeps the marker; opening the lid restores
# the built-in.
reset_onepro
run_ok auto
close_lid
unplug_xreal
run_ok auto
[[ -f $PROFILE_STATE/internal-off ]] || fail 'auto dropped the marker with the lid closed'
open_lid
run_ok auto
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'auto did not clear the marker after the lid opened'

# 29. A failed disconnect does not leave a fresh marker behind.
reset_onepro
DISCONNECT_RC=4 run_fail internal off
grep -q 'could not disconnect' "$OUT" || fail 'disconnect failure not reported'
[[ ! -e $PROFILE_STATE/internal-off ]] || fail 'failed disconnect left the marker'

# 30. ...but keeps a marker an earlier glasses session already owns.
reset_onepro
: >"$PROFILE_STATE/internal-off"
DISCONNECT_RC=4 run_fail internal off
[[ -f $PROFILE_STATE/internal-off ]] || fail 'failed disconnect removed an existing marker'

# 31. Marker creation failure prevents disconnecting the built-in display.
reset_onepro
: >"$WORK/blocked-state"
GLASSES_PROFILE_STATE="$WORK/blocked-state/state" run_fail internal off
grep -q 'marker\|state' "$OUT" || fail 'marker creation failure not reported'
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
! grep -q '^crispctl display disconnect' "$LOG" ||
  fail 'internal off disconnected without a durable restore marker'

# 32. An existing marker path that is not a regular file is also refused.
reset_onepro
mkdir -p "$PROFILE_STATE/internal-off"
run_fail internal off
grep -q 'marker\|state' "$OUT" || fail 'non-file marker failure not reported'
assert_jq '.displays[] | select(.isBuiltin) | .connected == true' "$STATE/display.json"
! grep -q '^crispctl display disconnect' "$LOG" ||
  fail 'internal off disconnected over a non-file marker'

# 33. Failed keep-on marker creation prevents internal on from acting.
reset_onepro
jq '(.displays[] | select(.isBuiltin) | .connected) = false' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
: >"$WORK/blocked-state-keep"
GLASSES_PROFILE_STATE="$WORK/blocked-state-keep/state" run_fail internal on
grep -q 'marker\|state' "$OUT" || fail 'keep-on marker creation failure not reported'
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
! grep -q '^crispctl display connect' "$LOG" ||
  fail 'internal on reconnected without a durable keep-on marker'

# 34. A directory at the keep-on marker path is likewise refused.
reset_onepro
jq '(.displays[] | select(.isBuiltin) | .connected) = false' \
  "$STATE/display.json" >"$STATE/display.tmp" && mv "$STATE/display.tmp" "$STATE/display.json"
mkdir -p "$PROFILE_STATE/internal-keep"
run_fail internal on
grep -q 'marker\|state' "$OUT" || fail 'non-file keep marker failure not reported'
assert_jq '.displays[] | select(.isBuiltin) | .connected == false' "$STATE/display.json"
! grep -q '^crispctl display connect' "$LOG" ||
  fail 'internal on reconnected over a non-file keep marker'

echo 'glasses-profile tests passed'
