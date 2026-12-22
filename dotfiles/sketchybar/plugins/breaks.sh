#!/bin/bash
# SketchyBar item for the Hammerspoon breaks module.

if [ "$SENDER" != "breaks_update" ]; then exit 0; fi
if [ -z "$NAME" ] || [ -z "$STATE" ] || [ -z "$ICON" ] || [ -z "$LABEL" ]; then exit 0; fi

if [ -n "$CONFIG_DIR" ] && [ -r "$CONFIG_DIR/colors.sh" ]; then
  source "$CONFIG_DIR/colors.sh"
fi
[ -n "$WARNING_COLOR" ] || WARNING_COLOR=0xffe0af68
[ -n "$ACCENT_SECONDARY" ] || ACCENT_SECONDARY=0xff9ece6a
[ -n "$INACTIVE_COLOR" ] || INACTIVE_COLOR=0xff565f89

case "$STATE" in
  pending) color="$WARNING_COLOR" ;;
  break) color="$ACCENT_SECONDARY" ;;
  paused|presenting|snoozed|observe) color="$INACTIVE_COLOR" ;;
  *) color="$ACCENT_SECONDARY" ;;
esac

sketchybar --set "$NAME" drawing=on icon="$ICON" icon.color="$color" label="$LABEL" label.color="$color"
