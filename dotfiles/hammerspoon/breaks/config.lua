-- Break reminder configuration. All values are real seconds.
return {
  observe = false,
  thresholds = { eye = 20 * 60, stretch = 45 * 60, long = 90 * 60 },
  durations = { eye = 20, stretch = 60, long = 5 * 60 },
  idle = {
    reading_grace = 120,
    clean_rest = 300,
    away_eye = 30,
    away_long = 300,
    typing_lull = 8,
    tick = 5,
  },
  snooze_seconds = 5 * 60,
  presenting_max_seconds = 4 * 60 * 60,
  agent_grace_seconds = 60,
  retain_days = 14,
  state_path = (os.getenv("HOME") or ".") .. "/.hammerspoon/breaks_state.json",
  sketchybar_bin = "/etc/profiles/per-user/" .. (os.getenv("USER") or "") .. "/bin/sketchybar",
  call_apps = {
    ["com.apple.FaceTime"] = true,
    ["us.zoom.xos"] = true,
    ["com.microsoft.teams2"] = true,
    ["com.microsoft.teams"] = true,
    ["com.webex.meetingmanager"] = true,
  },
  protected_fullscreen_apps = {
    ["com.apple.Safari"] = true, ["com.google.Chrome"] = true,
    ["org.mozilla.firefox"] = true, ["com.brave.Browser"] = true,
    ["com.microsoft.edgemac"] = true, ["com.apple.QuickTimePlayerX"] = true,
    ["com.colliderli.iina"] = true, ["org.videolan.vlc"] = true,
    ["io.mpv"] = true, ["com.apple.iWork.Keynote"] = true,
    ["com.microsoft.Powerpoint"] = true, ["com.apple.FaceTime"] = true,
    ["us.zoom.xos"] = true, ["com.microsoft.teams2"] = true,
    ["com.microsoft.teams"] = true, ["com.webex.meetingmanager"] = true,
  },
  prompts = {
    eye = {
      "Look 20 feet away and blink slowly.",
      "Look across the room; let your eyes focus far away.",
      "Blink a few times and soften your gaze.",
    },
    stretch = {
      "Roll your shoulders back and stretch your neck.",
      "Stand up, reach overhead, and uncurl your wrists.",
      "Open your chest, roll your wrists, and take a slow breath.",
    },
    long = {
      "Step away from the screen and walk for a few minutes.",
      "Get some water, stretch, and look out a window.",
      "Rest your eyes, move your body, and come back refreshed.",
    },
  },
}
