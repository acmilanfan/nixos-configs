#!/usr/bin/env bash
set -euo pipefail
script=$(dirname "$0")/../hypr-power-watts
export FIXTURE; FIXTURE=$(mktemp -d "$HOME/ai/artifacts/nixos-configs/quickshell-shell/power.XXXXXX" 2>/dev/null || mktemp -d)
trap 'rm -rf "$FIXTURE"' EXIT
export HYPR_BAT_PATH="$FIXTURE/bat"
mkdir -p "$HYPR_BAT_PATH"

# Legacy fallback: no status file still reports battery draw as usage.
printf '16664000\n' > "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󱐋 16.7W" and .class == "medium"' >/dev/null

printf 'Discharging\n' > "$HYPR_BAT_PATH/status"
printf '42000000\n' > "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󱐋 42.0W" and .class == "high" and (.tooltip | startswith("Usage:"))' >/dev/null

# While charging, report charge power, not system usage.
printf 'Charging\n' > "$HYPR_BAT_PATH/status"
printf '43875000\n' > "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󰂄 43.9W charge" and .class == "charging" and (.tooltip | startswith("Charging:"))' >/dev/null

# Some ECs report charge power with a negative sign.
printf -- '-43875000\n' > "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󰂄 43.9W charge" and .class == "charging"' >/dev/null

printf 'Full\n' > "$HYPR_BAT_PATH/status"
printf '0\n' > "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󱐋 AC" and .class == "none"' >/dev/null

# Charging at the threshold end still means AC, not a 0 W charge.
printf 'Charging\n' > "$HYPR_BAT_PATH/status"
bash "$script" | jq -e '.text == "󱐋 AC" and .class == "none"' >/dev/null

rm "$HYPR_BAT_PATH/power_now"
bash "$script" | jq -e '.text == "󱐋 --W" and .class == "none"' >/dev/null
echo 'hypr-power-watts: all cases passed'
