local mod = "ALT"
local terminal = "alacritty"
local browser = "firefox"
local bluetooth_menu = [[bzmenu -l custom --launcher-command 'vicinae dmenu -p "{hint}"']]
local wifi_menu = [[iwmenu -l custom --launcher-command 'vicinae dmenu -p "{hint}"']]
local audio_menu = [[pwmenu -l custom --launcher-command 'vicinae dmenu -p "{hint}"']]

-- --- ENVIRONMENT ---
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("XCURSOR_SIZE", "28")
hl.env("HYPRCURSOR_SIZE", "28")
-- macOS-style stem darkening for FreeType
hl.env("FREETYPE_PROPERTIES", "cff:no-stem-darkening=0 autofitter:no-stem-darkening=0 type1:no-stem-darkening=0 t1cid:no-stem-darkening=0")

-- --- MONITORS ---
-- Not predefined: auto-detect on startup, then hypr-profile restore applies the saved layout.
-- Scripts manage monitors via hyprctl eval hl.monitor().

-- --- DEVICE CONFIG ---
hl.device({
  name = "ingenic-gadget-serial-and-keyboard-touchscreen-top",
  output = "eDP-1",
})

hl.device({
  name = "ingenic-gadget-serial-and-keyboard-stylus-top",
  output = "eDP-1",
})

hl.device({
  name = "ingenic-gadget-serial-and-keyboard-touchscreen-bottom",
  output = "eDP-2",
})

hl.device({
  name = "ingenic-gadget-serial-and-keyboard-stylus-bottom",
  output = "eDP-2",
})

hl.device({
  name = "bastard-keyboards-charybdis-nano-(3x5)-splinky",
  repeat_delay = 200,
  repeat_rate = 45,
})

hl.device({
  name = "aurora-sweep-keyboard",
  repeat_delay = 200,
  repeat_rate = 45,
})

-- Yoga Book 9i Bluetooth keyboard. kanata grabs the physical device and
-- re-emits through its virtual keyboard, so the repeat rule must match
-- "kanata" for the seat to use it. The physical name covers kanata being down.
-- Keep repeat_delay comfortably above kanata's 200ms tap-hold decision:
-- a smaller value makes the client auto-repeat a letter that kanata is still
-- holding while it resolves the next tap-hold (duplicate letters).
hl.device({
  name = "kanata",
  repeat_delay = 400,
  repeat_rate = 45,
})

hl.device({
  name = "yoga-book-9-14-bluetooth-kb-keyboard",
  repeat_delay = 400,
  repeat_rate = 45,
})

-- --- CONFIG ---
hl.config({
  input = {
    kb_layout = "us,de,ru",
    follow_mouse = 1,
    kb_options = "grp:rctrl_rshift_toggle",
    touchpad = {
      natural_scroll = true,
    },
  },

  cursor = {
    inactive_timeout = 5,
    hide_on_key_press = true,
    no_hardware_cursors = 1,
  },

  -- misc = {
  --   vrr = 1,
  -- },

  general = {
    gaps_in = 3,
    gaps_out = 5,
    border_size = 2,
    ["col.active_border"] = "#734899",
    ["col.inactive_border"] = "rgba(0,0,0,0.667)",
    layout = "master",
    allow_tearing = false,
  },

  master = {
    mfact = 0.5,
    new_status = "master",
  },

  scrolling = {
    column_width = 0.7,
    explicit_column_widths = "0.5, 0.7, 1.0",
    focus_fit_method = 1,
  },

  decoration = {
    rounding = 6,
    blur = {
      enabled = false,
    },
  },

  animations = {
    enabled = true,
  },
})

-- Animation curves
hl.curve("ease", { type = "bezier", points = { {0.4, 0.02}, {0.21, 1} } })

-- Animation presets (all use the built-in "default" bezier)
hl.animation({ leaf = "windows", enabled = true, speed = 1, bezier = "default" })
hl.animation({ leaf = "fade", enabled = true, speed = 1, bezier = "default" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 1, bezier = "default" })
hl.animation({ leaf = "zoomFactor", enabled = true, speed = 4, bezier = "default" })

hl.config({
  binds = {
    pass_mouse_when_bound = false,
  },
})

-- --- AUTOSTART ---
hl.on("hyprland.start", function()
  -- awww replaced swww (no `init` subcommand, and no wallpaper asset is
  -- shipped). Start the daemon, then use default.jpg if one was added;
  -- otherwise fall back to the Tokyo Night background color.
  hl.exec_cmd("sh -c 'awww-daemon >/dev/null 2>&1 & for i in 1 2 3 4 5 6 7 8 9 10; do awww query >/dev/null 2>&1 && break; sleep 0.2; done; if [ -f \"$HOME/.config/hypr/wallpapers/default.jpg\" ]; then awww img \"$HOME/.config/hypr/wallpapers/default.jpg\"; else awww clear 1a1b26; fi'")
  -- The Yoga Book runs the shell from a user service; other hosts use Waybar.
  hl.exec_cmd("sh -c 'command -v hypr-quickshell-shell >/dev/null || hypr-waybar-toggle on'")
  hl.exec_cmd("nm-applet")
  hl.exec_cmd("hyprctl setcursor breeze_cursors 28")
  hl.exec_cmd("hypr-profile restore")
  hl.exec_cmd("bash -c 'sleep 3 && sync-volume'")
  hl.exec_cmd("ln -sf /run/user/1000/ssh-agent ~/.ssh/ssh_auth_sock")
  hl.exec_cmd("sh -c 'command -v nwg-dock-hyprland >/dev/null && hypr-dock start'")
  hl.exec_cmd("ssh-add-login")
end)

-- --- WORKSPACE RULES: Bottom screen (eDP-2) ---
for i = 1, 10 do
  hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-2" })
end

-- --- WORKSPACE RULES: Top screen (eDP-1) ---
for i = 11, 20 do
  hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-1" })
end

-- ================================================================================
-- --- EMBEDDED TOGGLE FUNCTIONS (replaces shell scripts for keybind paths) ---
-- ================================================================================

-- toggle_powersave: no subprocess for "on", reload for "off"
local _powersave = false
function _toggle_powersave()
  if _powersave then
    hl.exec_cmd("hyprctl reload")
    hl.exec_cmd('hyprctl notify 1 5000 "rgb(d20f39)" "Powersave mode [OFF]"')
    _powersave = false
  else
    hl.config({
      animations = { enabled = false },
      decoration = {
        shadow = { enabled = false },
        blur = { enabled = false },
        fullscreen_opacity = 1,
        rounding = 0,
      },
      general = {
        gaps_in = 0,
        gaps_out = 0,
        border_size = 1,
      },
    })
    hl.exec_cmd('hyprctl notify 1 5000 "rgb(40a02b)" "Powersave mode [ON]"')
    _powersave = true
  end
end

-- toggle_animations: hl.config() for "off", reload for "on"
local _anims_off = false
function _toggle_animations()
  if _anims_off then
    hl.exec_cmd("hyprctl reload")
    hl.exec_cmd('hyprctl notify 1 5000 "rgb(d20f39)" "Animations ON"')
    _anims_off = false
  else
    hl.config({ animations = { enabled = false } })
    hl.exec_cmd('hyprctl notify 1 5000 "rgb(40a02b)" "Animations OFF"')
    _anims_off = true
  end
end

-- ================================================================================
-- --- KEYBINDS ---
-- ================================================================================

-- Launch apps
hl.bind(mod .. " + Return", hl.dsp.exec_cmd(terminal))
hl.bind(mod .. " + B", hl.dsp.exec_cmd(browser))
hl.bind(mod .. " + D", hl.dsp.exec_cmd("vicinae toggle"))
hl.bind(mod .. " + CTRL + D", hl.dsp.exec_cmd("vicinae vicinae://launch/clipboard/history?toggle=true"))
hl.bind(mod .. " + SHIFT + T", hl.dsp.exec_cmd("rofi -show top -modi top"))
hl.bind(mod .. " + SHIFT + P", hl.dsp.exec_cmd("hypr-pass"))
hl.bind(mod .. " + SHIFT + Escape", hl.dsp.exec_cmd("wlogout"))
hl.bind(mod .. " + SHIFT + B", hl.dsp.exec_cmd(bluetooth_menu))
hl.bind(mod .. " + CTRL + B", hl.dsp.exec_cmd(wifi_menu))
hl.bind(mod .. " + CTRL + S", hl.dsp.exec_cmd("rofi-systemd"))
hl.bind(mod .. " + SHIFT + I", hl.dsp.exec_cmd(audio_menu))
hl.bind(mod .. " + I", hl.dsp.exec_cmd("hypr-focus-window"))
hl.bind(mod .. " + A", hl.dsp.exec_cmd("hypr-ai-agents --menu"))
hl.bind("CTRL + SHIFT + I", hl.dsp.exec_cmd('BEMOJI_PICKER_CMD="vicinae dmenu -p Emoji:" bemoji'))
hl.bind(mod .. " + SUPER + C", hl.dsp.exec_cmd("rofi -show calc -modi calc -no-show-match -no-sort"))
hl.bind(mod .. " + SHIFT + V", hl.dsp.exec_cmd("vicinae vicinae://launch/clipboard/history?toggle=true"))

hl.bind(mod .. " + SHIFT + CTRL + SUPER + L", hl.dsp.exec_cmd("hyprlock-session start"))

hl.bind("CTRL + SHIFT + S", hl.dsp.exec_cmd("hypr-profile"))
hl.bind("SUPER + X", hl.dsp.exec_cmd("hypr-bar-toggle top"))
hl.bind("SUPER + SHIFT + X", hl.dsp.exec_cmd("hypr-bar-toggle bottom"))
hl.bind("SUPER + CTRL + X", hl.dsp.exec_cmd("hypr-bar-toggle external"))
hl.bind("SUPER + SHIFT + CTRL + X", hl.dsp.exec_cmd("hypr-bar-toggle all"))

-- Orgmode/terminal
hl.bind(mod .. " + SHIFT + O", function()
  hl.dispatch(hl.dsp.exec_cmd([=[hypr-focus-or-spawn --size 0.6 orgindex AGENDA "alacritty -o 'window.dimensions.lines=20' -o 'window.dimensions.columns=100' --class orgindex --title ORGINDEX-AGENDA -e zsh -c 'nvim --cmd \"cd ~/org/life\" -c \"lua require(\\\"orgmode.api.agenda\\\").agenda({span = 1})\" -c \"autocmd VimEnter * ++once lua vim.defer_fn(function() for _, buf in ipairs(vim.api.nvim_list_bufs()) do if vim.api.nvim_buf_get_option(buf, \\\"filetype\\\") ~= \\\"orgagenda\\\" then vim.api.nvim_buf_delete(buf, {force = true}) end end end, 200)\"'"]=]))
end)

hl.bind(mod .. " + SHIFT + W", function()
  hl.dispatch(hl.dsp.exec_cmd([=[hypr-focus-or-spawn --size 0.6 orgindex WORK "alacritty -o 'window.dimensions.lines=20' -o 'window.dimensions.columns=100' --class orgindex --title ORGINDEX-WORK -e zsh -c 'cd ~/org/life && vim ~/org/life/work/work.org'"]=]))
end)

hl.bind(mod .. " + SHIFT + D", function()
  hl.dispatch(hl.dsp.exec_cmd([=[hypr-focus-or-spawn --size 0.6 orgindex DUMP "alacritty -o 'window.dimensions.lines=20' -o 'window.dimensions.columns=100' --class orgindex --title ORGINDEX-DUMP -e zsh -c 'cd ~/org/life && vim ~/org/life/dump.org'"]=]))
end)

hl.bind(mod .. " + SHIFT + Y", function()
  hl.dispatch(hl.dsp.exec_cmd([=[hypr-focus-or-spawn --size 0.6 orgindex YOUTUBE "alacritty -o 'window.dimensions.lines=20' -o 'window.dimensions.columns=100' --class orgindex --title ORGINDEX-YOUTUBE -e zsh -c 'cd ~/org/consume && vim ~/org/consume/youtube/youtube1.org'"]=]))
end)

-- PWA
hl.bind(mod .. " + SHIFT + Z", function()
  hl.dispatch(hl.dsp.exec_cmd([[hypr-focus-or-spawn --size 0.8 firefox weekenduo "firefox --new-window 'https://weekenduo.app'"]]))
end)

-- Draw notes
hl.bind("SUPER + SHIFT + D", hl.dsp.exec_cmd("xournalpp"))

-- Scratchpad: same behaviour as the macOS nvim scratchpad
hl.bind("SUPER + ALT + CTRL + S", hl.dsp.exec_cmd("hypr-scratchpad"))

-- Yazi file manager: reuse its floating window, or spawn it in a terminal.
hl.bind(mod .. " + Y", hl.dsp.exec_cmd(
  [[hypr-focus-or-spawn --size 0.8 yazi YAZI "alacritty --class yazi --title YAZI -e yazi"]]))

-- Window management
hl.bind(mod .. " + SHIFT + Q", hl.dsp.window.close())

-- Clear every compositor/client fullscreen or maximize state. `fullscreen()`
-- only toggles mode 2, so a maximized (1/1) window or a client-only maximize
-- would otherwise require several presses or never exit.
local function toggle_fullscreen()
  local w = hl.get_active_window()
  if not w then return end

  local active = (w.fullscreen or 0) ~= 0 or (w.fullscreen_client or 0) ~= 0
  hl.dispatch(hl.dsp.window.fullscreen_state({
    internal = active and 0 or 2,
    client = active and 0 or 2,
    layout_aware = w.fullscreen_handler == "scrolling",
    window = "address:" .. w.address,
  }))
end

local function toggle_maximized()
  local w = hl.get_active_window()
  if not w then return end

  local maximized = (w.fullscreen or 0) == 1 and (w.fullscreen_client or 0) == 1
  hl.dispatch(hl.dsp.window.fullscreen_state({
    internal = maximized and 0 or 1,
    client = maximized and 0 or 1,
    layout_aware = w.fullscreen_handler == "scrolling",
    window = "address:" .. w.address,
  }))
end

hl.bind(mod .. " + F", toggle_fullscreen)
hl.bind(mod .. " + SUPER + F", toggle_maximized)
hl.bind(mod .. " + SHIFT + F", hl.dsp.exec_cmd("hypr-expand-float"))
hl.bind(mod .. " + SHIFT + CTRL + F", function()
  hl.dispatch(hl.dsp.window.set_prop({ prop = "noborder", value = 0 }))
  hl.dispatch(hl.dsp.window.float({ action = "toggle" }))
end)
hl.bind(mod .. " + P", hl.dsp.exec_cmd("hypr-commands"))
hl.bind(mod .. " + S", hl.dsp.workspace.toggle_special())
hl.bind(mod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special", follow = false }))
hl.bind(mod .. " + U", hl.dsp.focus({ urgent_or_last = true }))

hl.bind(mod .. " + C", hl.dsp.window.center())
hl.bind(mod .. " + SHIFT + C", function()
  local w = hl.get_active_window()
  if not w or not w.monitor then return end
  local m = w.monitor
  local scale = m.scale or 1
  hl.dispatch(hl.dsp.window.float({ action = "enable" }))
  hl.dispatch(hl.dsp.window.resize({
    x = math.floor(m.width / scale * 0.6),
    y = math.floor(m.height / scale * 0.7),
  }))
  hl.dispatch(hl.dsp.window.center())
end)
hl.bind("SUPER + P", hl.dsp.exec_cmd("sh -c 'command -v hypr-quickshell-shell >/dev/null && hypr-quickshell-shell control'"))

hl.bind(mod .. " + CTRL + C", function()
  hl.dispatch(hl.dsp.window.float({ action = "toggle" }))
  hl.dispatch(hl.dsp.window.center())
end)

-- Restore the workspace layout for the current Yoga Book mode (Reset Layout)
hl.bind(mod .. " + CTRL + A", hl.dsp.exec_cmd("yb-mode layout"))

-- Workspaces (tags)
for i = 1, 10 do
  local key = i % 10
  hl.bind(mod .. " + " .. key, hl.dsp.focus({ workspace = tostring(i) }))
end
for i = 11, 20 do
  local key = (i - 10) % 10
  hl.bind(mod .. " + CTRL + " .. key, hl.dsp.focus({ workspace = tostring(i) }))
end
for i = 1, 10 do
  local key = i % 10
  hl.bind(mod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = tostring(i) }))
end
for i = 1, 10 do
  local key = i % 10
  hl.bind(mod .. " + SUPER + SHIFT + " .. key, hl.dsp.window.move({ workspace = tostring(i) .. " silent" }))
end
for i = 11, 20 do
  local key = (i - 10) % 10
  hl.bind(mod .. " + SHIFT + CTRL + " .. key, hl.dsp.window.move({ workspace = tostring(i) }))
end
for i = 11, 20 do
  local key = (i - 10) % 10
  hl.bind(mod .. " + SUPER + SHIFT + CTRL + " .. key, hl.dsp.window.move({ workspace = tostring(i) .. " silent" }))
end

hl.bind(mod .. " + Escape", hl.dsp.exec_cmd("hypr-previous-workspace"))
hl.bind(mod .. " + V", hl.dsp.focus({ window = "title:^(Picture-in-Picture)$" }))

-- warpd pointer control (matches the macOS bindings)
hl.bind(mod .. " + X", hl.dsp.exec_cmd("warpd --hint --oneshot"))
hl.bind(mod .. " + SHIFT + X", hl.dsp.exec_cmd("warpd --normal --oneshot"))
hl.bind(mod .. " + SUPER + X", hl.dsp.exec_cmd("warpd --grid --oneshot"))

-- Notifications
hl.bind(mod .. " + N", hl.dsp.exec_cmd("swaync-client -t -sw"))
hl.bind(mod .. " + SHIFT + N", hl.dsp.exec_cmd("swaync-client -C"))
hl.bind(mod .. " + CTRL + N", hl.dsp.exec_cmd("swaync-client -d"))
hl.bind(mod .. " + BackSpace", hl.dsp.exec_cmd("swaync-client --close-latest"))

hl.bind(mod .. " + O", hl.dsp.exec_cmd("hypr-focus-other-monitor"))
hl.bind(mod .. " + CTRL + O", hl.dsp.exec_cmd("hypr-send-to-other-monitor"))

-- Sticky on all workspaces
hl.bind(mod .. " + SHIFT + CTRL + S", hl.dsp.window.pin({ action = "toggle" }))

-- Move focus
-- Cycle focus like NanoWM: if the focused window is fullscreen, keep the
-- fullscreen view when focus moves to the next window on the workspace.
-- While a tiled window is fullscreen/maximized, only tiled windows
-- participate: focusing a floating window deliberately leaves the tiled
-- fullscreen window underneath, and applying the same state to the floating
-- window leaves two "fullscreen" windows at once.
local function cycle_focus(next)
  local w = hl.get_active_window()
  local ws = hl.get_active_workspace()
  if not w or not ws then return end

  local preserving = (not w.floating) and (w.fullscreen or 0) ~= 0
  local windows = {}
  for _, win in ipairs(hl.get_windows()) do
    if win.mapped and win.workspace and win.workspace.id == ws.id and (not preserving or not win.floating) then
      table.insert(windows, win)
    end
  end
  if #windows == 0 then return end

  local index = nil
  for i, win in ipairs(windows) do
    if win.address == w.address then
      index = i
      break
    end
  end

  local target
  if index then
    if #windows < 2 then return end
    target = next and windows[index % #windows + 1]
      or windows[(index - 2) % #windows + 1]
  else
    -- The active window is floating: move back into the tiled set.
    target = next and windows[1] or windows[#windows]
  end
  if not target or target.address == w.address then return end

  -- Copy one consistent mode. Copying fullscreen_client independently
  -- propagates client-only maximize states (0/1) and leaves windows unable to
  -- exit; layout_aware must follow the layout that owns the fullscreen.
  local internal = (not w.floating) and (w.fullscreen or 0) or 0
  hl.dispatch(hl.dsp.focus({ window = "address:" .. target.address }))
  if internal ~= 0 then
    hl.dispatch(hl.dsp.window.fullscreen_state({
      internal = internal,
      client = internal,
      layout_aware = w.fullscreen_handler == "scrolling",
      window = "address:" .. target.address,
    }))
  end
end
hl.bind(mod .. " + J", function() cycle_focus(true) end)
hl.bind(mod .. " + K", function() cycle_focus(false) end)

-- Change layout orientation / stack
hl.bind(mod .. " + CTRL + L", hl.dsp.layout("orientationleft"))
hl.bind(mod .. " + CTRL + H", hl.dsp.layout("orientationright"))
hl.bind(mod .. " + CTRL + Return", hl.dsp.layout("swapwithmaster master"))
hl.bind(mod .. " + CTRL + Space", function()
  hl.dispatch(hl.dsp.window.float({ action = "toggle" }))
  hl.dispatch(hl.dsp.layout("orientationnext"))
end)
hl.bind(mod .. " + SHIFT + Space", hl.dsp.window.float({ action = "toggle" }))

hl.bind(mod .. " + F5", _toggle_animations)

-- Toggle Auto-Rotation
hl.bind(mod .. " + SHIFT + R", hl.dsp.exec_cmd("hypr-iio-toggle"))
hl.bind(mod .. " + Space", hl.dsp.exec_cmd("hypr-touch-menu"))

-- Resize helpers (Hyprland 0.57.2 supports absolute and relative window resize)
-- Master layout: the layout message changes the ratio and recalculates at once;
-- setting master:mfact only updates the config value and leaves the windows
-- where they are. Dwindle uses hl.dsp.window.resize with relative = true.

-- Cycle the scrolling layout column through 50/70/100%; no-op elsewhere.
hl.bind(mod .. " + R", hl.dsp.layout("colresize +conf"))

-- Resize binds (master layout). mfact is the master width, so a focused slave
-- grows when mfact shrinks; invert to keep H narrower and L wider per window.
local function adjust_mfact(delta)
  local w = hl.get_active_window()
  if w and w.layout and w.layout.is_master == false then
    delta = -delta
  end
  hl.dispatch(hl.dsp.layout("mfact " .. (delta > 0 and "+0.02" or "-0.02")))
end
hl.bind(mod .. " + H", function() adjust_mfact(-0.02) end, { repeating = true })
hl.bind(mod .. " + L", function() adjust_mfact(0.02) end, { repeating = true })
hl.bind(mod .. " + CTRL + K", hl.dsp.layout("orientationleft"))
hl.bind(mod .. " + CTRL + J", hl.dsp.layout("orientationright"))

-- Mouse drag/resize (bindm equivalent)
hl.bind(mod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind(mod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Floating: resize in place. Tiled: reorder. (NanoWM-compatible shift+hjkl.)
local adapt_steps = {
  h = { x = -40, y = 0 },
  l = { x = 40, y = 0 },
  k = { x = 0, y = -40 },
  j = { x = 0, y = 40 },
}
local function adapt_window(key)
  local w = hl.get_active_window()
  if w and w.floating then
    local step = adapt_steps[key]
    hl.dispatch(hl.dsp.window.resize({ x = step.x, y = step.y, relative = true }))
  elseif key == "l" or key == "j" then
    hl.dispatch(hl.dsp.window.swap({ next = true }))
  else
    hl.dispatch(hl.dsp.window.swap({ prev = true }))
  end
end
for _, key in ipairs({ "h", "l", "k", "j" }) do
  hl.bind(mod .. " + SHIFT + " .. key:upper(), function() adapt_window(key) end)
end

-- Floating move (10px steps, repeating)
hl.bind(mod .. " + SHIFT + CTRL + J", hl.dsp.window.move({ x = 0, y = 10, relative = true }), { repeating = true })
hl.bind(mod .. " + SHIFT + CTRL + K", hl.dsp.window.move({ x = 0, y = -10, relative = true }), { repeating = true })
hl.bind(mod .. " + SHIFT + CTRL + H", hl.dsp.window.move({ x = -10, y = 0, relative = true }), { repeating = true })
hl.bind(mod .. " + SHIFT + CTRL + L", hl.dsp.window.move({ x = 10, y = 0, relative = true }), { repeating = true })

-- Screenshot
hl.bind("Print", hl.dsp.exec_cmd('grim -g "$(slurp)" - | wl-copy'))
hl.bind("CTRL + Print", hl.dsp.exec_cmd('grim -g "$(slurp)" - | satty -f -'))
hl.bind("SHIFT + Print", hl.dsp.exec_cmd("gnome-screenshot -i"))

-- Zoom (cursor:zoom_factor is no longer a keyword under the Lua config)
local function zoom(value)
  return hl.dsp.exec_cmd(
    "hyprctl eval \"hl.config({ cursor = { zoom_factor = " .. value .. " } })\"")
end

-- Zoom (mouse wheel)
hl.bind(mod .. " + mouse_down", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '.float * 1.1')"))
hl.bind(mod .. " + mouse_up", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '(.float * 0.9) | if . < 1 then 1 else . end')"))

-- Zoom (keyboard, repeating: binde equivalent)
hl.bind(mod .. " + equal", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '.float * 1.1')"), { repeating = true })
hl.bind(mod .. " + minus", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '(.float * 0.9) | if . < 1 then 1 else . end')"), { repeating = true })
hl.bind(mod .. " + KP_Add", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '.float * 1.1')"), { repeating = true })
hl.bind(mod .. " + KP_Subtract", zoom("$(hyprctl getoption cursor:zoom_factor -j | jq '(.float * 0.9) | if . < 1 then 1 else . end')"), { repeating = true })

-- Reset zoom
hl.bind(mod .. " + SHIFT + mouse_up", zoom("1"))
hl.bind(mod .. " + SHIFT + mouse_down", zoom("1"))
hl.bind(mod .. " + SHIFT + minus", zoom("1"))
hl.bind(mod .. " + SHIFT + KP_Subtract", zoom("1"))

-- Volume and brightness (locked = works when screens locked: bindl equivalent)
for _, entry in ipairs({
  { "XF86AudioRaiseVolume", "change-volume +5" },
  { "XF86AudioLowerVolume", "change-volume -5" },
  { "XF86AudioMute", "pamixer -t && sync-volume" },
  { "XF86AudioMicMute", "pamixer --default-source -t" },
  { "XF86AudioPlay", "playerctl play-pause" },
  { "XF86AudioNext", "playerctl next" },
  { "XF86AudioPrev", "playerctl previous" },
  { "XF86MonBrightnessUp", "brightness-ctl up 5" },
  { "XF86MonBrightnessDown", "brightness-ctl down 5" },
}) do
  hl.bind(entry[1], hl.dsp.exec_cmd(entry[2]), { locked = true })
end

hl.bind(mod .. " + slash", hl.dsp.exec_cmd("hypr-commands"))

-- --- KEY HINTS ---
local function hint(text)
  hl.dispatch(hl.dsp.exec_cmd('notify-send -t 5000 -a Hyprland "Keys" "' .. text .. '"'))
end

-- --- LEADER KEY SUBMAP ---
hl.bind(mod .. " + comma", function()
  hint("t terminal | b browser | c controls | v vim | k agents | r reload | Alt+T timer")
  hl.dispatch(hl.dsp.submap("leader"))
end)

hl.define_submap("leader", function()
  hl.bind("c", function()
    hint("w Wi-Fi | b Bluetooth | m Audio | q back")
    hl.dispatch(hl.dsp.submap("leader-controls"))
  end)
  hl.bind("t", function()
    hl.dispatch(hl.dsp.exec_cmd(terminal))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("b", function()
    hl.dispatch(hl.dsp.exec_cmd(browser))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("v", function()
    hl.dispatch(hl.dsp.submap("vim-mode"))
    hl.dispatch(hl.dsp.exec_cmd('notify-send -t 1000 "ENTER VIM MODE"'))
  end)
  hl.bind("r", function()
    hl.dispatch(hl.dsp.exec_cmd("hyprctl reload"))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("k", function()
    hl.dispatch(hl.dsp.exec_cmd("hypr-ai-agents --menu"))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("escape", hl.dsp.submap("reset"))
  hl.bind("q", hl.dsp.submap("reset"))
end)

-- --- TIMER SUBMAP ---
hl.bind(mod .. " + T", function()
  hint("1 5m | 2 10m | 3 1h | 4 2h | n custom | r remaining | c cancel")
  hl.dispatch(hl.dsp.submap("timer"))
end)

hl.define_submap("timer", function()
  local function start(minutes)
    return function()
      hl.dispatch(hl.dsp.exec_cmd("hypr-timer start " .. minutes))
      hl.dispatch(hl.dsp.submap("reset"))
    end
  end
  hl.bind("1", start(5))
  hl.bind("2", start(10))
  hl.bind("3", start(60))
  hl.bind("4", start(120))
  hl.bind("n", function()
    hl.dispatch(hl.dsp.exec_cmd("hypr-timer prompt"))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("r", function()
    hl.dispatch(hl.dsp.exec_cmd("hypr-timer notify"))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("c", function()
    hl.dispatch(hl.dsp.exec_cmd("hypr-timer stop"))
    hl.dispatch(hl.dsp.submap("reset"))
  end)
  hl.bind("escape", hl.dsp.submap("reset"))
  hl.bind("q", hl.dsp.submap("reset"))
  hl.bind("catchall", hl.dsp.submap("reset"), { non_consuming = true, ignore_mods = true })
end)

hl.define_submap("leader-controls", function()
  local function open_control(cmd)
    return function()
      hl.dispatch(hl.dsp.submap("reset"))
      hl.dispatch(hl.dsp.exec_cmd(cmd))
    end
  end
  hl.bind("w", open_control(wifi_menu))
  hl.bind("b", open_control(bluetooth_menu))
  hl.bind("m", open_control(audio_menu))
  hl.bind("escape", hl.dsp.submap("reset"))
  hl.bind("q", hl.dsp.submap("reset"))
end)

-- --- FIREFOX TAB MODE ---
-- Ctrl+Alt+Z is Firefox's own sidebar toggle on Linux. Enter the mode only
-- while Firefox is focused; elsewhere the key passes through untouched.
local firefox = "firefox"
local function firefox_tabs(action)
  local mods, key = "CTRL", "Tab"
  if action == "prev" then
    mods = "CTRL SHIFT"
  elseif action == "toggle" then
    mods, key = "CTRL ALT", "z"
  end
  -- send_shortcut writes to the seat directly, so the synthetic chord cannot
  -- re-trigger this bind or any other keybind.
  hl.dispatch(hl.dsp.send_shortcut({ mods = mods, key = key, window = "activewindow" }))
end

hl.bind("CTRL + ALT + Z", function()
  local w = hl.get_active_window()
  if not w or w.class ~= firefox then return { ok = false } end
  firefox_tabs("toggle")
  hl.dispatch(hl.dsp.submap("firefox-tabs"))
end, { auto_consuming = true })

hl.define_submap("firefox-tabs", function()
  for _, key in ipairs({ "j", "down" }) do
    hl.bind(key, function() firefox_tabs("next") end, { repeating = true })
  end
  for _, key in ipairs({ "k", "up" }) do
    hl.bind(key, function() firefox_tabs("prev") end, { repeating = true })
  end
  local function leave()
    firefox_tabs("toggle")
    hl.dispatch(hl.dsp.submap("reset"))
  end
  hl.bind("return", leave)
  hl.bind("escape", leave)
  hl.bind("CTRL + ALT + Z", leave)
  hl.bind("catchall", hl.dsp.submap("reset"), { non_consuming = true, ignore_mods = true })
end)

hl.on("window.active", function(w)
  if hl.get_current_submap() ~= "firefox-tabs" then return end
  if not w or w.class ~= firefox then
    hl.dispatch(hl.dsp.submap("reset"))
  end
end)

-- --- VIM-MODE SUBMAP ---
hl.define_submap("vim-mode", function()
  hl.bind("h", hl.dsp.exec_cmd("wtype -P Left"), { repeating = true })
  hl.bind("j", hl.dsp.exec_cmd("wtype -P Down"), { repeating = true })
  hl.bind("k", hl.dsp.exec_cmd("wtype -P Up"), { repeating = true })
  hl.bind("l", hl.dsp.exec_cmd("wtype -P Right"), { repeating = true })
  hl.bind("SHIFT + h", hl.dsp.exec_cmd("wtype -M alt -P Left"), { repeating = true })
  hl.bind("SHIFT + l", hl.dsp.exec_cmd("wtype -M alt -P Right"), { repeating = true })
  hl.bind("w", hl.dsp.exec_cmd("wtype -M control -P Right"), { repeating = true })
  hl.bind("b", hl.dsp.exec_cmd("wtype -M control -P Left"), { repeating = true })
  hl.bind("i", function()
    hl.dispatch(hl.dsp.submap("reset"))
    hl.dispatch(hl.dsp.exec_cmd('notify-send -t 1000 "EXIT VIM MODE"'))
  end)
  hl.bind("escape", function()
    hl.dispatch(hl.dsp.submap("reset"))
    hl.dispatch(hl.dsp.exec_cmd('notify-send -t 1000 "EXIT VIM MODE"'))
  end)
end)

-- ================================================================================
-- --- WINDOW RULES ---
-- ================================================================================

-- weekenduo
hl.window_rule({ match = { title = ".*weekenduo.*" }, float = true })
hl.window_rule({ match = { title = ".*weekenduo.*" }, center = true })

-- orgindex
hl.window_rule({ match = { class = "orgindex" }, float = true })
hl.window_rule({ match = { class = "orgindex" }, size = { 1100, 680 } })
hl.window_rule({ match = { class = "orgindex" }, center = true })

-- JetBrains Toolbox
hl.window_rule({ match = { class = "JetBrains Toolbox" }, float = true })
hl.window_rule({ match = { title = "Event Tester" }, float = true })

-- Firefox PiP
hl.window_rule({ match = { title = "Picture-in-Picture" }, float = true })
hl.window_rule({ match = { title = "Picture-in-Picture" }, pin = true })
hl.window_rule({ match = { title = "Picture-in-Picture" }, size = { "30%", "30%" } })
hl.window_rule({ match = { title = "Picture-in-Picture" }, move = { "65%", "5%" } })

-- Disable gaps/borders when only one window is open
hl.workspace_rule({ workspace = "w[tv1]", gaps_out = 0, gaps_in = 0 })
hl.window_rule({ match = { float = false, workspace = "w[tv1]" }, border_size = 0 })
hl.window_rule({ match = { float = false, workspace = "w[tv1]" }, rounding = 0 })

-- Disable gaps/borders when a window is fullscreen/maximized
hl.workspace_rule({ workspace = "f[1]", gaps_out = 0, gaps_in = 0 })
hl.window_rule({ match = { float = false, workspace = "f[1]" }, border_size = 0 })
hl.window_rule({ match = { float = false, workspace = "f[1]" }, rounding = 0 })

-- --- LAYER RULES ---
hl.layer_rule({ match = { namespace = "wvkbd" }, above_lock = 2 })
hl.layer_rule({ match = { namespace = "wvkbd-mobintl" }, above_lock = 2 })

-- ================================================================================
-- --- PLUGIN: TOUCH GESTURES (TODO: fix API for this Hyprland version) ---
-- ================================================================================
-- The plugin config format below is NOT compatible with this version.
-- hl.gesture() supports simple swipe gestures (see example config).
-- Complex edge swipes/taps may need hyprgrass plugin or different API.

-- hl.config({
--   plugin = {
--     touch_gestures = {
--       sensitivity = 4.0,
--       edge_margin = 100,
--
--       workspace_swipe = true,
--       workspace_swipe_cancel_ratio = 0.15,
--
--       -- Edge swipes
--       ["hyprgrass-bind"] = {
--         "edge:u:d, exec, nwg-drawer",
--         "edge:d:u, togglespecialworkspace",
--         "edge:r:l, workspace, +1",
--         "edge:l:r, workspace, -1",
--         "edge:l:u, exec, change-volume +4",
--         "edge:l:d, exec, change-volume -4",
--         "edge:r:u, exec, brightness-ctl up 5",
--         "edge:r:d, exec, brightness-ctl down 5",
--         -- Taps
--         "tap:3, exec, hypr-touch-action",
--         "tap:4, exec, hypr-touch-menu",
--         "tap:5, exec, hypr-toggle-kb",
--         -- Swipes
--         "swipe:3:d, exec," .. browser,
--         "swipe:4:d, exec, hypr-iio-toggle",
--         "swipe:5:d, exec, hypr-profile",
--         "swipe:5:u, exec, wlogout",
--         -- Long presses (non-mouse)
--         "longpress:5, exec, wlogout",
--       },
--       -- Longpress mouse binds
--       ["hyprgrass-bindm"] = {
--         "longpress:2, movewindow",
--         "longpress:3, resizewindow",
--       },
--     },
--   },
-- })

-- Commented out: hyprexpo plugin
-- hl.config({
--   plugin = {
--     hyprexpo = {
--       columns = 3,
--       gap_size = 5,
--       bg_col = "#111111",
--       workspace_method = "center current",
--       enable_gesture = true,
--       gesture_fingers = 3,
--       gesture_distance = 300,
--       gesture_positive = true,
--     },
--   },
-- })
