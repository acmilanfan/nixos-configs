-- Run with nvim --headless -u NONE -l <this file> from the repo root.
local binds, calls, scope = {}, {}, ""
local state = { window = nil, submap = "", workspace = { id = 1 } }
local workspace_windows = {}
local handlers = {}
local function noop() end
local function dispatcher(path)
  return setmetatable({}, {
    __index = function(_, key) return dispatcher(path .. key .. ".") end,
    __call = function(_, args) return { name = path:sub(1, -2), args = args } end,
  })
end

hl = setmetatable({
  dsp = dispatcher(""),
  bind = function(key, action, flags)
    key = scope .. ":" .. key:lower()
    binds[key] = binds[key] or {}
    table.insert(binds[key], { action = action, flags = flags or {} })
  end,
  define_submap = function(name, fn)
    local previous = scope
    scope = name
    fn()
    scope = previous
  end,
  dispatch = function(action) table.insert(calls, action) end,
  exec_cmd = function(cmd) table.insert(calls, { name = "exec_cmd", args = cmd }) end,
  get_active_window = function() return state.window end,
  get_active_workspace = function() return state.workspace end,
  get_windows = function() return workspace_windows end,
  get_current_submap = function() return state.submap end,
  on = function(name, fn) handlers[name] = fn end,
}, { __index = function() return noop end })

dofile("dotfiles/hypr/hyprland.lua")
dofile("dotfiles/hypr/touch-gestures.lua")

local function get(key)
  local list = binds[key] or {}
  assert(#list == 1, key .. ": expected one bind, got " .. #list)
  return list[1].action
end
local function flags(key)
  local list = binds[key] or {}
  assert(#list == 1, key .. ": expected one bind, got " .. #list)
  return list[1].flags
end
local function equal(actual, expected, key)
  assert(vim.deep_equal(actual, expected), key .. ": got " .. vim.inspect(actual))
end
local function check(key, name, args)
  equal(get(key), { name = name, args = args }, key)
end
local function invoke(key)
  calls = {}
  local action = get(key)
  if type(action) == "function" then action() else hl.dispatch(action) end
  return calls
end

local function invoke_window(key, window)
  calls = {}
  state.window = window
  local action = get(key)
  assert(type(action) == "function", key .. " should be a function")
  action()
  return calls
end

local function invoke_cycle(key, active, windows, workspace)
  calls = {}
  state.window = active
  state.workspace = workspace or { id = 1 }
  workspace_windows = windows
  local action = get(key)
  assert(type(action) == "function", key .. " should be a function")
  action()
  return calls
end
check(":alt + shift + space", "window.float", { action = "toggle" })
check(":alt + shift + 0", "window.move", { workspace = "10" })
check(":alt + shift + minus", "exec_cmd", "hyprctl eval \"hl.config({ cursor = { zoom_factor = 1 } })\"")
equal(invoke_window(":alt + h", { layout = { is_master = true } }),
  { { name = "layout", args = "mfact -0.02" } }, "master h")
equal(invoke_window(":alt + l", { layout = { is_master = true } }),
  { { name = "layout", args = "mfact +0.02" } }, "master l")
equal(invoke_window(":alt + h", { layout = { is_master = false } }),
  { { name = "layout", args = "mfact +0.02" } }, "slave h")
equal(invoke_window(":alt + l", { layout = { is_master = false } }),
  { { name = "layout", args = "mfact -0.02" } }, "slave l")
check(":alt + r", "layout", "colresize +conf")
check(":super + x", "exec_cmd", "hypr-bar-toggle top")
check(":super + shift + x", "exec_cmd", "hypr-bar-toggle bottom")
check(":super + ctrl + x", "exec_cmd", "hypr-bar-toggle external")
check(":super + shift + ctrl + x", "exec_cmd", "hypr-bar-toggle all")
check(":alt + x", "exec_cmd", "warpd --hint --oneshot")
check(":alt + shift + x", "exec_cmd", "warpd --normal --oneshot")
check(":alt + super + x", "exec_cmd", "warpd --grid --oneshot")
check(":alt + shift + p", "exec_cmd", "hypr-pass")
check(":alt + shift + escape", "exec_cmd", "wlogout")
check(":super + shift + d", "exec_cmd", "xournalpp")
assert(get(":super + p").args:find("hypr-quickshell-shell control", 1, true))
check(":super + alt + ctrl + s", "exec_cmd", "hypr-scratchpad")
check(":alt + ctrl + h", "layout", "orientationright")
check(":alt + ctrl + l", "layout", "orientationleft")
check(":alt + ctrl + j", "layout", "orientationright")
check(":alt + ctrl + k", "layout", "orientationleft")
assert(flags(":alt + h").repeating and flags(":alt + l").repeating)
for key, step in pairs({ h = { -40, 0 }, l = { 40, 0 }, k = { 0, -40 }, j = { 0, 40 } }) do
  equal(invoke_window(":alt + shift + " .. key, { floating = true }), {
    { name = "window.resize", args = { x = step[1], y = step[2], relative = true } },
  }, "floating " .. key)
end
calls = {}
state.window = { floating = false, monitor = { width = 2880, height = 1800, scale = 1.6 } }
get(":alt + shift + c")()
equal(calls, {
  { name = "window.float", args = { action = "enable" } },
  { name = "window.resize", args = { x = 1080, y = 787 } },
  { name = "window.center", args = nil },
}, "float 60x70")

for key, nxt in pairs({ h = false, k = false, l = true, j = true }) do
  equal(invoke_window(":alt + shift + " .. key, { floating = false }), {
    { name = "window.swap", args = nxt and { next = true } or { prev = true } },
  }, "tiled " .. key)
end
equal(invoke_window(":alt + shift + c", {
  floating = true,
  monitor = { width = 1000, height = 800, scale = 1 },
}), {
  { name = "window.float", args = { action = "enable" } },
  { name = "window.resize", args = { x = 600, y = 560 } },
  { name = "window.center", args = nil },
}, "absolute resize")
-- Fullscreen cycling only considers tiled windows and copies one consistent
-- mode. A floating window must never receive the tiled window's fullscreen
-- state (that leaves both windows "fullscreen" and the exit key stuck).
local function win(address, floating, internal, client, handler)
  return {
    address = address,
    mapped = true,
    floating = floating,
    workspace = { id = 1 },
    fullscreen = internal,
    fullscreen_client = client,
    fullscreen_handler = handler or "default",
  }
end
local tiled_a = win("0xa", false, 1, 1)
local tiled_b = win("0xb", false, 0, 0)
local floating = win("0xf", true, 0, 0)
local max_state = function(address, layout_aware)
  return {
    name = "window.fullscreen_state",
    args = {
      internal = 1,
      client = 1,
      layout_aware = layout_aware or false,
      window = "address:" .. address,
    },
  }
end
equal(invoke_cycle(":alt + j", tiled_a, { tiled_a, tiled_b, floating }), {
  { name = "focus", args = { window = "address:0xb" } },
  max_state("0xb"),
}, "j preserves maximize with a consistent mode")
equal(invoke_cycle(":alt + j", win("0xb", false, 1, 1), { tiled_a, tiled_b, floating }), {
  { name = "focus", args = { window = "address:0xa" } },
  max_state("0xa"),
}, "j wraps past a floating window")
equal(invoke_cycle(":alt + k", win("0xb", false, 1, 1), { tiled_a, tiled_b, floating }), {
  { name = "focus", args = { window = "address:0xa" } },
  max_state("0xa"),
}, "k skips floating and preserves maximize")
equal(invoke_cycle(":alt + j", win("0xa", false, 0, 0), { tiled_a, tiled_b, floating }), {
  { name = "focus", args = { window = "address:0xb" } },
}, "j without fullscreen only changes focus")
local tiled_idle = win("0xa", false, 0, 0)
equal(invoke_cycle(":alt + j", tiled_idle, { tiled_idle, floating }), {
  { name = "focus", args = { window = "address:0xf" } },
}, "non-fullscreen cycle still reaches floating windows")
equal(invoke_cycle(":alt + j", win("0xf", true, 1, 1), { tiled_a, tiled_b, win("0xf", true, 1, 1) }), {
  { name = "focus", args = { window = "address:0xa" } },
}, "floating source does not transfer fullscreen")

local mismatched = win("0xa", false, 2, 1)
equal(invoke_cycle(":alt + j", mismatched, { mismatched, tiled_b, floating }), {
  { name = "focus", args = { window = "address:0xb" } },
  {
    name = "window.fullscreen_state",
    args = { internal = 2, client = 2, layout_aware = false, window = "address:0xb" },
  },
}, "mismatched client mode is normalized")

local only_tiled = win("0xa", false, 1, 1)
local only_float = win("0xf", true, 0, 0)
equal(invoke_cycle(":alt + j", only_tiled, { only_tiled, only_float }), {},
  "one tiled window does not cycle into a floating window")
equal(invoke_cycle(":alt + j", only_float, { only_tiled, only_float }), {
  { name = "focus", args = { window = "address:0xa" } },
}, "floating focus returns to the tiled window")

local scrolling = win("0xa", false, 2, 2, "scrolling")
equal(invoke_cycle(":alt + j", scrolling, { scrolling, win("0xb", false, 0, 0, "scrolling") }), {
  { name = "focus", args = { window = "address:0xb" } },
  {
    name = "window.fullscreen_state",
    args = { internal = 2, client = 2, layout_aware = true, window = "address:0xb" },
  },
}, "scrolling layout keeps its handler")

-- The exit keys clear any fullscreen/maximize/client state instead of only
-- toggling mode 2 or doing nothing on a set-only 1/1 state.
local clear = function(address, layout_aware)
  return {
    name = "window.fullscreen_state",
    args = {
      internal = 0,
      client = 0,
      layout_aware = layout_aware or false,
      window = "address:" .. address,
    },
  }
end
local set_true_fs = function(address, layout_aware)
  return {
    name = "window.fullscreen_state",
    args = {
      internal = 2,
      client = 2,
      layout_aware = layout_aware or false,
      window = "address:" .. address,
    },
  }
end
equal(invoke_window(":alt + f", win("0xa", false, 2, 2)), { clear("0xa") }, "exit 2/2")
equal(invoke_window(":alt + f", win("0xa", false, 1, 1)), { clear("0xa") }, "exit 1/1")
equal(invoke_window(":alt + f", win("0xa", false, 0, 1)), { clear("0xa") }, "exit client-only maximize")
equal(invoke_window(":alt + f", win("0xa", false, 0, 0)), { set_true_fs("0xa") }, "enter fullscreen")
equal(invoke_window(":alt + f", win("0xa", false, 0, 0, "scrolling")), { set_true_fs("0xa", true) },
  "enter fullscreen on scrolling layout")

equal(invoke_window(":alt + super + f", win("0xa", false, 1, 1)), { clear("0xa") }, "exit maximize")
equal(invoke_window(":alt + super + f", win("0xa", false, 2, 2)), { max_state("0xa") },
  "fullscreen becomes maximize")
equal(invoke_window(":alt + super + f", win("0xa", false, 0, 0)), { max_state("0xa") }, "enter maximize")
equal(invoke_window(":alt + super + f", win("0xa", false, 0, 1)), { max_state("0xa") },
  "normalize client-only maximize")

check(":alt + shift + f", "exec_cmd", "hypr-expand-float")
check(":alt + p", "exec_cmd", "hypr-commands")
check(":alt + slash", "exec_cmd", "hypr-commands")
check(":alt + i", "exec_cmd", "hypr-focus-window")
check(":alt + a", "exec_cmd", "hypr-ai-agents --menu")
check(":alt + y", "exec_cmd",
  [[hypr-focus-or-spawn --size 0.8 yazi YAZI "alacritty --class yazi --title YAZI -e yazi"]])
check(":alt + ctrl + a", "exec_cmd", "yb-mode layout")
check(":alt + space", "exec_cmd", "hypr-touch-menu")
check(":alt + n", "exec_cmd", "swaync-client -t -sw")
check(":super + t", "exec_cmd", "yb-touchpad window")
check(":super + m", "exec_cmd", "yb-mode cycle")
assert(not binds[":alt + tab"] and not binds[":super + space"])
for n = 1, 10 do
  local key = n % 10
  check(":alt + " .. key, "focus", { workspace = tostring(n) })
  check(":alt + ctrl + " .. key, "focus", { workspace = tostring(n + 10) })
end

local leader_entry = invoke(":alt + comma")
assert(leader_entry[1].name == "exec_cmd" and leader_entry[1].args:find("notify%-send"))
equal(leader_entry[2], { name = "submap", args = "leader" }, ":alt + comma")
local controls_entry = invoke("leader:c")
assert(controls_entry[1].name == "exec_cmd" and controls_entry[1].args:find("notify%-send"))
equal(controls_entry[2], { name = "submap", args = "leader-controls" }, "leader:c")

-- Timer mode
local timer_entry = invoke(":alt + t")
assert(timer_entry[1].name == "exec_cmd" and timer_entry[1].args:find("notify%-send"))
equal(timer_entry[2], { name = "submap", args = "timer" }, ":alt + t")
for key, minutes in pairs({ ["1"] = 5, ["2"] = 10, ["3"] = 60, ["4"] = 120 }) do
  equal(invoke("timer:" .. key), {
    { name = "exec_cmd", args = "hypr-timer start " .. minutes },
    { name = "submap", args = "reset" },
  }, "timer:" .. key)
end
equal(invoke("timer:n"), {
  { name = "exec_cmd", args = "hypr-timer prompt" },
  { name = "submap", args = "reset" },
}, "timer:n")
equal(invoke("timer:r"), {
  { name = "exec_cmd", args = "hypr-timer notify" },
  { name = "submap", args = "reset" },
}, "timer:r")
equal(invoke("timer:c"), {
  { name = "exec_cmd", args = "hypr-timer stop" },
  { name = "submap", args = "reset" },
}, "timer:c")
for _, key in ipairs({ "escape", "q" }) do
  check("timer:" .. key, "submap", "reset")
end
check("timer:catchall", "submap", "reset")
assert(flags("timer:catchall").non_consuming and flags("timer:catchall").ignore_mods)
for key, original in pairs({ w = ":alt + ctrl + b", b = ":alt + shift + b", m = ":alt + shift + i" }) do
  equal(invoke("leader-controls:" .. key), {
    { name = "submap", args = "reset" }, get(original),
  }, "leader-controls:" .. key)
end
for _, key in ipairs({ "escape", "q" }) do
  check("leader:" .. key, "submap", "reset")
  equal(invoke("leader-controls:" .. key), { { name = "submap", args = "reset" } }, key)
end
for key, cmd in pairs({t = "alacritty", b = "firefox", r = "hyprctl reload", k = "hypr-ai-agents --menu"}) do
  equal(invoke("leader:" .. key), {
    { name = "exec_cmd", args = cmd }, { name = "submap", args = "reset" },
  }, "leader:" .. key)
end
equal(invoke("leader:v")[1], { name = "submap", args = "vim-mode" }, "leader:v")

-- Firefox tab mode
assert(flags(":ctrl + alt + z").auto_consuming)
assert(type(get(":ctrl + alt + z")) == "function")
local function firefox_toggle(window)
  calls = {}
  state.window = window
  local result = get(":ctrl + alt + z")()
  return calls, result
end
local ff_calls, ff_result = firefox_toggle({ class = "firefox" })
equal(ff_calls, {
  { name = "send_shortcut", args = { mods = "CTRL ALT", key = "z", window = "activewindow" } },
  { name = "submap", args = "firefox-tabs" },
}, "firefox toggle")
assert(ff_result == nil)
local other_calls, other_result = firefox_toggle({ class = "Alacritty" })
equal(other_calls, {}, "non-firefox pass-through")
equal(other_result, { ok = false }, "non-firefox result")

for _, key in ipairs({ "j", "down" }) do
  equal(invoke("firefox-tabs:" .. key), {
    { name = "send_shortcut", args = { mods = "CTRL", key = "Tab", window = "activewindow" } },
  }, "firefox-tabs:" .. key)
  assert(flags("firefox-tabs:" .. key).repeating)
end
for _, key in ipairs({ "k", "up" }) do
  equal(invoke("firefox-tabs:" .. key), {
    { name = "send_shortcut", args = { mods = "CTRL SHIFT", key = "Tab", window = "activewindow" } },
  }, "firefox-tabs:" .. key)
  assert(flags("firefox-tabs:" .. key).repeating)
end
for _, key in ipairs({ "return", "escape", "ctrl + alt + z" }) do
  equal(invoke("firefox-tabs:" .. key), {
    { name = "send_shortcut", args = { mods = "CTRL ALT", key = "z", window = "activewindow" } },
    { name = "submap", args = "reset" },
  }, "firefox-tabs:" .. key)
end
check("firefox-tabs:catchall", "submap", "reset")
assert(flags("firefox-tabs:catchall").non_consuming and flags("firefox-tabs:catchall").ignore_mods)

local function focus_away(window, submap)
  calls = {}
  state.submap = submap
  handlers["window.active"](window)
  return calls
end
equal(focus_away({ class = "Alacritty" }, "firefox-tabs"), { { name = "submap", args = "reset" } }, "focus away")
equal(focus_away({ class = "firefox" }, "firefox-tabs"), {}, "firefox keeps mode")
equal(focus_away({ class = "Alacritty" }, "vim-mode"), {}, "leave other submap")

print("hypr-keybinds: all cases passed")
