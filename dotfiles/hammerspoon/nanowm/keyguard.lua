-- =============================================================================
-- NanoWM keystroke guard
-- =============================================================================
-- When macOS hands focus to a window on another tag that nobody asked for (Show Desktop
-- activating the next app, an app activating itself), the resolver in watchers.lua waits
-- DECISION_DELAY before it pulls focus back. Keys typed meanwhile went into the hidden window:
-- the end of a fast-typed word landed in a parked Slack message box.
--
-- While armed, the guard holds key events instead of delivering them. When the resolver has
-- decided, release() replays them into whatever window then has focus (the pulled-back one, or
-- the followed one). Nothing is dropped: a hard cap flushes the buffer even if no decision
-- comes, so a guard armed in error costs at most MAX_HOLD of latency.
--
-- Pure apart from the deps below, so tests/nanowm-keyguard-test.lua can drive it with fakes.

local M = {}

M.MAX_HOLD = 0.6
-- Marks replayed events (eventSourceUserData) so the input tap lets them through.
M.MARK = 0x4E574B47 -- "NWKG"

local deps = {
    doAfter = function(s, fn) return hs.timer.doAfter(s, fn) end,
    keyDown = function() return hs.eventtap.event.types.keyDown end,
    keyUp = function() return hs.eventtap.event.types.keyUp end,
    userDataProp = function() return hs.eventtap.event.properties.eventSourceUserData end,
}

local guard = nil -- { buf = {events}, held = {keycode = true}, cap = timer, why = string }

local function flush()
    local g = guard
    guard = nil
    if not g then return 0 end
    if g.cap then g.cap:stop() end
    local prop = deps.userDataProp()
    for _, ev in ipairs(g.buf) do
        ev:setProperty(prop, M.MARK)
        ev:post()
    end
    return #g.buf
end

-- Start holding keys. Re-arming an armed guard keeps its buffer (and its cap).
function M.arm(why)
    if guard then return end
    guard = { buf = {}, held = {}, why = why }
    guard.cap = deps.doAfter(M.MAX_HOLD, function()
        local n = flush()
        if n > 0 then print("[NanoWM] Key guard (" .. tostring(why) .. ") timed out, replayed " .. n .. " keys") end
    end)
end

function M.armed() return guard ~= nil end

-- The resolver decided. Replay after `delay` seconds so a focus change it just requested can
-- land first. Keys typed during that delay are still held, so order is kept.
function M.release(delay)
    if not guard then return end
    if not delay or delay <= 0 then
        flush()
        return
    end
    local g = guard
    deps.doAfter(delay, function()
        if guard == g then flush() end
    end)
end

-- Called from the input tap for keyDown/keyUp. Returns true when the event was taken (the tap
-- must then delete it). A keyUp whose keyDown went through before arming is passed on, so no
-- key is left stuck down in the window that saw its press.
function M.filter(e)
    if not guard then return false end
    if e:getProperty(deps.userDataProp()) == M.MARK then return false end
    local t = e:getType()
    local code = e:getKeyCode()
    if t == deps.keyDown() then
        guard.held[code] = true
    elseif t == deps.keyUp() then
        if not guard.held[code] then return false end
    else
        return false
    end
    table.insert(guard.buf, e:copy())
    return true
end

-- Tests only.
function M._setDeps(d)
    local old = deps
    deps = d
    guard = nil
    return old
end

return M
