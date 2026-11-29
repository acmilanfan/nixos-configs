#!/usr/bin/env bash
set -euo pipefail

script=$(cd "$(dirname "$0")/.." && pwd)/hypr-dock
fixture=$(mktemp -d "${TMPDIR:-/tmp}/hypr-dock.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin"

cat > "$fixture/bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
cat <<'JSON'
[{"name":"eDP-2","disabled":false},{"name":"eDP-1","disabled":false}]
JSON
EOF

cat > "$fixture/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF

cat > "$fixture/bin/pkill" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$fixture/bin/setsid" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FIXTURE/dock.log"
EOF

chmod +x "$fixture/bin/"*

export PATH="$fixture/bin:$PATH" FIXTURE="$fixture"

wait_log() {
  for _ in $(seq 50); do
    [[ -s "$FIXTURE/dock.log" ]] && return 0
    sleep 0.02
  done
  return 1
}

"$script" start
wait_log || { echo "dock did not start" >&2; exit 1; }
args=$(cat "$FIXTURE/dock.log")
[[ "$args" == *"-hd 0"* ]] || { echo "missing -hd 0: $args" >&2; exit 1; }
[[ "$args" == *"-i 40"* ]] || { echo "missing -i 40: $args" >&2; exit 1; }
[[ "$args" == *"-ml 8"* ]] || { echo "missing -ml 8: $args" >&2; exit 1; }
[[ "$args" == *"-o eDP-1"* ]] || { echo "missing -o eDP-1: $args" >&2; exit 1; }

# If the internal panel is absent, let nwg-dock use the focused output.
cat > "$fixture/bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
cat <<'JSON'
[{"name":"HDMI-A-1","disabled":false}]
JSON
EOF
chmod +x "$fixture/bin/hyprctl"
rm -f "$FIXTURE/dock.log"
"$script" start
wait_log || { echo "dock did not start without eDP-1" >&2; exit 1; }
args=$(cat "$FIXTURE/dock.log")
[[ "$args" != *"-o "* ]] || { echo "unexpected -o without eDP-1: $args" >&2; exit 1; }

echo 'hypr-dock: all cases passed'
