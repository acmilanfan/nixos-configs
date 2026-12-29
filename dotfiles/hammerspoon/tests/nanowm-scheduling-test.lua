-- lua dotfiles/hammerspoon/tests/nanowm-scheduling-test.lua dotfiles/hammerspoon
local root = assert(...)
local function noop() end
local function yes() return true end

local function fixture()
    local f = { now = 100, probes = 0, probeDelay = 0, scanDelay = 0, ac = true, tiles = 0, bars = 0,
        refreshOnTile = true, events = {}, resizes = 0 }
    local timers = {}
    local function timer(delay, fn, repeating)
        local t = { delay = delay, fn = fn, repeating = repeating }
        timers[#timers + 1] = t
        function t:start(d) self.at = f.now + (d or self.delay); return self end
        function t:stop() self.at = nil; return self end
        function t:nextTrigger() return self.at and self.at - f.now end
        function t:setDelay(d)
            self.delay = d
            if self.at then self:start() end
            return self
        end
        return t
    end
    function f.advance(dt)
        local target = f.now + dt
        while true do
            local nextTimer
            for _, t in ipairs(timers) do
                if t.at and t.at <= target and (not nextTimer or t.at < nextTimer.at) then
                    nextTimer = t
                end
            end
            if not nextTimer then break end
            f.now = math.max(f.now, nextTimer.at)
            if nextTimer.repeating then nextTimer:start() else nextTimer:stop() end
            nextTimer.fn()
        end
        f.now = math.max(f.now, target)
    end

    local function read() f.reads = f.reads + 1 end
    local win = {
        id = function() read(); return 1 end, isStandard = yes, isMinimized = function() return false end,
        title = function() return "" end,
    }
    f.win = win
    local function app(name)
        return {
            name = function() return name end, kind = function() return 1 end,
            allWindows = function()
                f.scans = f.scans + 1
                f.now = f.now + f.scanDelay
                return { win }
            end,
        }
    end
    win.application = function() return app("Safari") end
    local listener = { start = noop, isEnabled = yes }
    local fakeHs = {
        timer = {
            secondsSinceEpoch = function() return f.now end,
            delayed = { new = timer },
            new = function(d, fn) return timer(d, fn, true) end,
            doAfter = function(d, fn) return timer(d, fn):start() end,
        },
        battery = { powerSource = function() return f.ac and "AC Power" or "Battery Power" end },
        axuielement = { systemWideElement = function()
            return { attributeValue = function()
                f.probes = f.probes + 1
                f.now = f.now + f.probeDelay
                return nil, f.probeError
            end }
        end },
        screen = { allScreens = function() return {} end, mainScreen = noop,
            watcher = { new = function() return listener end } },
        caffeinate = {
            sessionProperties = function() return { CGSSessionScreenIsLocked = f.locked } end,
            watcher = { systemDidWake = "wake", systemWillSleep = "sleep", screensDidUnlock = "unlock",
                new = function(fn) f.powerEvent = fn; return listener end },
        },
        application = {
            get = noop, frontmostApplication = noop,
            runningApplications = function() return { app("Safari") } end,
            watcher = { launched = "launch", activated = "activate", new = function(fn)
                f.appEvent = function(name, event) fn(name, event, app(name)) end
                return listener
            end },
        },
        window = { focusedWindow = read, filter = {
            windowFocused = "focus", windowCreated = "create", windowMoved = "move",
            new = function(name)
                return { allowApp = noop, subscribe = function(_, event, fn)
                    if not name and event then f.events[event] = fn end
                end }
            end,
        } },
        keycodes = { map = {} }, eventtap = { event = { types = {} }, new = function() return listener end },
        task = { new = function(_, _, args)
            assert(args[2] == "nanowm_update")
            return { start = function() f.bars = f.bars + 1 end }
        end },
    }
    local state = {
        acPower = true, sketchybarEnabled = true, tags = { 1 }, activeTags = { 1 }, currentTag = 1,
        urgentTags = {}, special = { tag = "special" }, windowState = {}, getScreenForTag = noop,
        getLayout = function() return "vertical" end, tagLastFocused = {}, tagFullscreenState = {},
        isTagFree = function() return false end, floatingOverrides = {},
    }
    function state.perfProfile()
        if state.acPower then return { tileDelay = 0.05, sbarDelay = 0.15, edgePoll = 0.5 } end
        return { tileDelay = 0.1, sbarDelay = 0.3, edgePoll = 1 }
    end
    local modules = {
        ["nanowm.config"] = {}, ["nanowm.state"] = state, ["nanowm.tags"] = {}, ["nanowm.overlay"] = {},
        ["nanowm.keyguard"] = { armed = yes, release = noop },
        ["nanowm.profiler"] = { log = noop, resetHeartbeat = noop, wrap = function(_, fn) return fn end },
        ["nanowm.core"] = {
            classifyWindow = yes, isFloating = function() read(); return f.staleFloat end,
            invalidateFloatingCache = function(id) assert(id == 1); f.staleFloat = false end,
            claimPendingTerminalFloat = noop, registerWindow = noop,
            getTiledWindows = function() read(); f.resizes = f.resizes + 1; return {} end,
        },
    }
    local env = setmetatable({ hs = fakeHs, print = noop }, { __index = _G })
    function env.require(name) return assert(modules[name], name) end
    for _, name in ipairs({ "layout", "integrations", "watchers" }) do
        f[name] = assert(loadfile(root .. "/nanowm/" .. name .. ".lua", "t", env))()
        modules["nanowm." .. name] = f[name]
    end
    f.layout.onTileComplete = function()
        f.tiles = f.tiles + 1
        if f.refreshOnTile then f.integrations.updateSketchybar() end
    end
    f.scans, f.reads = 0, 0
    f.watchers.setup()
    f.scans, f.reads = 0, 0
    return f
end

local spec = assert(loadfile(root .. "/nanowm/spec.lua", "t", {
    assert = assert, require = function() return {} end,
}))()
local failures, count = {}, 0
spec.testScheduling(function(name, fn)
    count = count + 1
    local ok, err = pcall(fn, fixture())
    if not ok then failures[#failures + 1] = name .. ": " .. tostring(err) end
end)
assert(#failures == 0, table.concat(failures, "\n"))
print(count .. " NanoWM scheduling tests passed")
