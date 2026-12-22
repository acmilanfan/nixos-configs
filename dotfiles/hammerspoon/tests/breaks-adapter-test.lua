-- Run: hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/breaks-adapter-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local real_hs = hs
local real_config = assert(loadfile(root .. "/breaks/config.lua"))()

local function deepcopy(v)
    if type(v) ~= "table" then return v end
    local c = {}
    for k, x in pairs(v) do c[k] = deepcopy(x) end
    return c
end

local temp_dir = (os.getenv("TMPDIR") or "/private/var/folders/h8/rl_qrmz112z3k6b_s610n72w0000gn/T"):gsub("/+$", "")
local next_id = 0
local temp_files = {}
local function temp_path()
    next_id = next_id + 1
    local p = temp_dir .. "/breaks-adapter-test-" .. tostring(next_id) .. ".json"
    temp_files[#temp_files + 1] = p
    return p
end

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, label)
    if got ~= want then
        error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function near(got, want, tol, label)
    if type(got) ~= "number" or math.abs(got - want) > tol then
        error(label .. ": expected ~" .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function truthy(v, label)
    if not v then error(label .. ": expected truthy, got " .. tostring(v), 2) end
end
local function quiet(fn)
    local old = print
    print = function() end
    local ok, err = pcall(fn)
    print = old
    if not ok then error(err, 0) end
end

local function new_fake_scheduler()
    local fs = {
        tick_calls = {}, dispatch_calls = {}, restore_calls = {}, new_calls = {}, status_calls = {},
        state = { marker = "state" },
        default_status = { observe = false, paused = false, presenting = false, snoozed = false,
            active_break = nil, pending = nil, next_type = "eye", next_remaining = 100 },
    }
    function fs.new(config, ctx)
        fs.new_calls[#fs.new_calls + 1] = { config = config, ctx = ctx }
        return fs.state
    end
    function fs.restore(config, saved, ctx)
        fs.restore_calls[#fs.restore_calls + 1] = { config = config, saved = saved, ctx = ctx }
        if fs.restore_state then return fs.restore_state end
        return fs.state
    end
    function fs.tick(state, config, ctx)
        fs.tick_calls[#fs.tick_calls + 1] = { state = state, config = config, ctx = ctx }
        if fs.tick_actions_fn then return fs.tick_actions_fn(ctx) or {} end
        return {}
    end
    function fs.dispatch(state, config, ctx, event)
        fs.dispatch_calls[#fs.dispatch_calls + 1] = { state = state, config = config, ctx = ctx, event = event }
        if fs.dispatch_fn then return fs.dispatch_fn(event, ctx) or {} end
        return {}
    end
    function fs.status(state, config, ctx)
        fs.status_calls[#fs.status_calls + 1] = { state = state, config = config, ctx = ctx }
        if fs.status_fn then return fs.status_fn(state, config, ctx) end
        return fs.default_status
    end
    return fs
end

local function new_fake_ui()
    local fu = {
        calls = {}, show_results = true, rebuild_results = true, destroy_count = 0,
    }
    function fu.format_indicator(status, config)
        fu.last_status_for_indicator = status
        return { mode = "normal", icon = "x", label = "1m" }
    end
    function fu.new(opts)
        fu.opts = opts
        local obj = {}
        function obj:show_break(spec)
            fu.calls[#fu.calls + 1] = { "show_break", spec }
            if not fu.show_results then return nil, "show failed" end
            return true
        end
        function obj:rebuild_break(spec)
            fu.calls[#fu.calls + 1] = { "rebuild_break", spec }
            if not fu.rebuild_results then return nil, "rebuild failed" end
            return true
        end
        function obj:update_countdown(remaining)
            fu.calls[#fu.calls + 1] = { "update_countdown", remaining }
        end
        function obj:close_break()
            fu.calls[#fu.calls + 1] = { "close_break" }
        end
        function obj:update_indicator(indicator)
            fu.calls[#fu.calls + 1] = { "update_indicator", indicator }
        end
        function obj:show_menu(choices, placeholder, on_choice)
            fu.calls[#fu.calls + 1] = { "show_menu", choices, placeholder }
            return true
        end
        function obj:close_menu()
            fu.calls[#fu.calls + 1] = { "close_menu" }
        end
        function obj:destroy()
            fu.destroy_count = fu.destroy_count + 1
            fu.calls[#fu.calls + 1] = { "destroy" }
        end
        fu.obj = obj
        return obj
    end
    return fu
end

local function new_harness(opts)
    opts = opts or {}
    local f = {
        mono = 0,
        wall = 1000,
        timers = {},
        tasks = {},
        alerts = {},
        url_handlers = {},
        idleRaw = 0,
        idleError = false,
        sessionProps = { CGSSessionScreenIsLocked = false, kCGSSessionOnConsoleKey = true },
        cameraInUse = false,
        cameraMode = nil,
        cameraAllError = false,
        frontBundle = nil,
        frontPid = nil,
        frontError = false,
        frontBundleError = false,
        frontPidError = false,
        assertions = {},
        assertionsError = false,
        prev_shutdown = 0,
    }
    local config = deepcopy(real_config)
    config.state_path = opts.state_path or temp_path()
    for k, v in pairs(opts.config_overrides or {}) do config[k] = v end
    if opts.state_content then
        local wf = assert(io.open(config.state_path, "wb"))
        wf:write(opts.state_content)
        wf:close()
    end

    local fakeHs = { json = real_hs.json }
    fakeHs.timer = {
        absoluteTime = function() return f.mono * 1e9 end,
        secondsSinceEpoch = function() return f.wall end,
        doEvery = function(interval, fn)
            -- Real hs.timer.doEvery starts the timer immediately (new(...):start()).
            local t = { interval = interval, fn = fn, started = true, stopped = false, start_calls = 0, stop_calls = 0 }
            function t:start() self.started = true; self.stopped = false; self.start_calls = self.start_calls + 1 end
            function t:stop() self.started = false; self.stopped = true; self.stop_calls = self.stop_calls + 1 end
            f.timers[#f.timers + 1] = t
            return t
        end,
        doAfter = function(_, fn)
            local t = { fn = fn, started = false, stopped = false }
            function t:start() self.started = true end
            function t:stop() self.stopped = true end
            f.timers[#f.timers + 1] = t
            return t
        end,
    }
    fakeHs.caffeinate = {
        watcher = {
            systemWillSleep = "systemWillSleep",
            systemDidWake = "systemDidWake",
            screensDidSleep = "screensDidSleep",
            screensDidWake = "screensDidWake",
            screensDidLock = "screensDidLock",
            screensDidUnlock = "screensDidUnlock",
            sessionDidResignActive = "sessionDidResignActive",
            sessionDidBecomeActive = "sessionDidBecomeActive",
            new = function(cb)
                local w = { callback = cb, started = false, stopped = false }
                function w:start() self.started = true end
                function w:stop() self.started = false; self.stopped = true end
                f.caffeinateWatcher = w
                return w
            end,
        },
        sessionProperties = function()
            if f.propsError then error("props boom") end
            return f.sessionProps
        end,
        currentAssertions = function()
            if f.assertionsError then error("assertions boom") end
            return f.assertions
        end,
    }
    fakeHs.host = {
        idleTime = function()
            if f.idleError then error("idle boom") end
            return f.idleRaw
        end,
    }
    fakeHs.camera = {
        allCameras = function()
            if f.cameraAllError then error("camera boom") end
            if f.cameraMode == "error" then
                return { { isInUse = function() error("caminuse boom") end } }
            end
            return { { isInUse = function() return f.cameraInUse == true end } }
        end,
    }
    fakeHs.application = {
        frontmostApplication = function()
            if f.frontError then error("front boom") end
            if f.frontBundle == nil and f.frontPid == nil then return nil end
            return {
                bundleID = function()
                    if f.frontBundleError then error("bundle boom") end
                    return f.frontBundle
                end,
                pid = function()
                    if f.frontPidError then error("pid boom") end
                    return f.frontPid
                end,
            }
        end,
    }
    fakeHs.window = { focusedWindow = function() return nil end }
    fakeHs.screen = {
        watcher = {
            new = function(cb)
                local w = { callback = cb, started = false, stopped = false }
                function w:start() self.started = true end
                function w:stop() self.started = false; self.stopped = true end
                f.screenWatcher = w
                return w
            end,
        },
    }
    fakeHs.task = {
        new = function(bin, cb, args)
            local t = { bin = bin, cb = cb, args = args, started = false }
            function t:start() self.started = true end
            table.insert(f.tasks, t)
            return t
        end,
    }
    fakeHs.urlevent = {
        bind = function(event, cb) f.url_handlers[event] = cb end,
    }
    fakeHs.alert = {
        show = function(msg, secs) f.alerts[#f.alerts + 1] = { msg = msg, secs = secs } end,
    }
    fakeHs.processInfo = { processID = 4242 }
    fakeHs.shutdownCallback = function() f.prev_shutdown = f.prev_shutdown + 1 end

    local sched = new_fake_scheduler()
    local ui = new_fake_ui()
    local env = setmetatable({
        hs = fakeHs,
        require = function(name)
            if name == "breaks.config" then return config end
            if name == "breaks.scheduler" then return sched end
            if name == "breaks.ui" then return ui end
            error("unexpected require: " .. tostring(name))
        end,
    }, { __index = _G })
    local init = assert(loadfile(root .. "/breaks/init.lua", "t", env))()
    f.hs = fakeHs
    f.config = config
    f.fs = sched
    f.ui = ui
    f.init = init
    f.env = env
    f.instance = init.setup()
    for _, t in ipairs(f.timers) do
        if t.interval == config.idle.tick and not f.main_timer then f.main_timer = t end
        if t.interval == 1 and not f.ui_timer then f.ui_timer = t end
    end
    function f:advance(dt)
        dt = dt or 5
        self.mono = self.mono + dt
        self.wall = self.wall + dt
    end
    return f
end

test("_normalize_idle scales HS1 units and rejects invalid input", function()
    local f = new_harness()
    near(f.init._normalize_idle(120), 128.84901888, 1e-6, "120 scaled")
    eq(f.init._normalize_idle(0), 0, "zero")
    eq(f.init._normalize_idle(nil), nil, "nil")
    eq(f.init._normalize_idle("x"), nil, "string")
    eq(f.init._normalize_idle(-5), nil, "negative")
    f.instance:destroy()
end)

test("setup restores saved state, starts timers and watchers, and ticks once", function()
    local f = new_harness({ state_content = real_hs.json.encode({ saved = true }) })
    eq(#f.fs.restore_calls, 1, "restore called")
    eq(f.fs.restore_calls[1].saved.saved, true, "decoded saved state passed")
    eq(#f.fs.new_calls, 0, "new not called when saved")
    truthy(f.caffeinateWatcher ~= nil and f.caffeinateWatcher.started, "caffeinate watcher started")
    truthy(f.screenWatcher ~= nil and f.screenWatcher.started, "screen watcher started")
    truthy(f.main_timer ~= nil and f.main_timer.started, "main timer started")
    eq(f.main_timer.interval, f.config.idle.tick, "main timer interval")
    truthy(f.ui_timer ~= nil and f.ui_timer.interval == 1, "ui timer created")
    eq(f.ui_timer.started, false, "ui timer not started without active break")
    eq(#f.fs.tick_calls, 1, "initial tick once")
    eq(f.fs.tick_calls[1].ctx.dt, 0, "initial dt zero")
    eq(f.fs.tick_calls[1].ctx.mono, 0, "initial mono")
    truthy(f.fs.status_calls[1] ~= nil, "status called for indicator")
    local st = f.instance:status()
    eq(st, f.fs.default_status, "instance status returns scheduler status")
    f.instance:destroy()
end)

test("availability reconciles session properties and watcher flags", function()
    local f = new_harness()
    eq(f.fs.tick_calls[1].ctx.snapshot.availability, "available", "initial available")
    local function tick_with(props)
        f.sessionProps = props
        f:advance(5)
        f.main_timer.fn()
        return f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability
    end
    eq(tick_with({ CGSSessionScreenIsLocked = true, kCGSSessionOnConsoleKey = true }), "unavailable", "locked unavailable")
    eq(tick_with({ CGSSessionScreenIsLocked = false, kCGSSessionOnConsoleKey = false }), "unavailable", "off console unavailable")
    eq(tick_with({ CGSSessionScreenIsLocked = false, kCGSSessionOnConsoleKey = true }), "available", "unlocked available")
    eq(tick_with(nil), "unknown", "nil props unknown")
    eq(tick_with({ CGSSessionScreenIsLocked = false }), "unknown", "missing property unknown")
    f.sessionProps = { CGSSessionScreenIsLocked = false, kCGSSessionOnConsoleKey = true }
    local const = f.hs.caffeinate.watcher
    f.caffeinateWatcher.callback(const.screensDidSleep)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "unavailable", "display sleep unavailable")
    f.sessionProps = nil
    f.caffeinateWatcher.callback(const.screensDidWake)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "unknown", "wake with nil props unknown")
    f.sessionProps = { CGSSessionScreenIsLocked = true, kCGSSessionOnConsoleKey = true }
    f.caffeinateWatcher.callback(const.screensDidWake)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "unavailable", "wake before unlock stays unavailable")
    f.sessionProps = { CGSSessionScreenIsLocked = false, kCGSSessionOnConsoleKey = true }
    f.caffeinateWatcher.callback(const.screensDidUnlock)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "available", "unlock available")
    f.caffeinateWatcher.callback(const.systemWillSleep)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "unavailable", "system sleep unavailable")
    f.caffeinateWatcher.callback(const.systemDidWake)
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.availability, "available", "system wake available")
    f.instance:destroy()
end)

test("idle read failure is isolated and idle values are normalized", function()
    local f = new_harness()
    eq(f.fs.tick_calls[1].ctx.snapshot.idle_seconds, 0, "initial idle 0")
    f.idleRaw = 120
    f:advance(5)
    f.main_timer.fn()
    near(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.idle_seconds, 128.84901888, 1e-6, "idle normalized")
    f.idleError = true
    f:advance(5)
    local ok = pcall(f.main_timer.fn)
    eq(ok, true, "tick survives idle error")
    local snap = f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot
    eq(snap.idle_seconds, nil, "idle nil on error")
    f.idleError = false
    f.idleRaw = 0
    f:advance(5)
    f.main_timer.fn()
    eq(f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot.idle_seconds, 0, "idle recovers")
    f.instance:destroy()
end)

test("call and passive sensors are guarded", function()
    local f = new_harness()
    local function snap()
        f:advance(5)
        f.main_timer.fn()
        return f.fs.tick_calls[#f.fs.tick_calls].ctx.snapshot
    end
    f.cameraInUse = true
    eq(snap().call_active, true, "camera in use is call")
    f.cameraInUse = false
    f.cameraMode = "error"
    eq(snap().call_active, false, "camera error false")
    f.cameraMode = nil
    f.frontBundle = "us.zoom.xos"
    eq(snap().call_active, true, "call app foreground")
    f.frontBundle = "com.example.other"
    eq(snap().call_active, false, "non-call app")
    f.frontError = true
    eq(snap().call_active, false, "frontmost error false")
    f.frontError = false

    f.frontBundle = "com.example.media"
    f.frontPid = 123
    f.assertions = { [123] = { { AssertType = "PreventUserIdleDisplaySleep" } } }
    eq(snap().passive_assertion, true, "display assertion passive")
    f.assertions = { [999] = { { AssertName = "PreventUserIdleDisplaySleep" } } }
    eq(snap().passive_assertion, false, "other pid assertion false")
    f.assertions = { ["123"] = { { AssertName = "NoDisplaySleep" } } }
    eq(snap().passive_assertion, true, "string pid and AssertName")
    f.assertionsError = true
    eq(snap().passive_assertion, false, "assertion error false")
    f.assertionsError = false
    f.frontPid = 4242
    f.assertions = { [4242] = { { AssertType = "PreventUserIdleDisplaySleep" } } }
    eq(snap().passive_assertion, false, "own Hammerspoon pid excluded")
    f.frontPidError = true
    eq(snap().passive_assertion, false, "pid error false")
    f.frontPidError = false
    f.frontBundleError = true
    f.frontPid = 123
    f.assertions = { [123] = { { AssertType = "PreventUserIdleDisplaySleep" } } }
    eq(snap().call_active, false, "bundle error call false")
    eq(snap().passive_assertion, true, "bundle error still allows passive via pid")
    f.instance:destroy()
end)

test("scheduler actions drive UI and display failure is fed back", function()
    local f = new_harness()
    f.fs.default_status = { observe = false, paused = false, presenting = false, snoozed = false,
        active_break = { id = 1, break_type = "eye", remaining = 10 }, pending = nil,
        next_type = "eye", next_remaining = 10 }
    f.fs.tick_actions_fn = function()
        return { { type = "show_break", break_id = 1, break_type = "eye", text = "Look", remaining = 10 } }
    end
    f:advance(5)
    f.main_timer.fn()
    local show = nil
    for _, c in ipairs(f.ui.calls) do if c[1] == "show_break" then show = c[2] end end
    truthy(show ~= nil, "show_break called")
    eq(show.id, 1, "spec id")
    eq(show.break_type, "eye", "spec type")
    eq(show.text, "Look", "spec text")
    eq(show.duration, f.config.durations.eye, "spec duration")
    eq(show.remaining, 10, "spec remaining")
    eq(f.ui_timer.started, true, "ui countdown timer started for active break")
    local countdown_seen = false
    for _, c in ipairs(f.ui.calls) do if c[1] == "update_countdown" and c[2] == 10 then countdown_seen = true end end
    truthy(countdown_seen, "update_countdown called")
    truthy(f.ui.last_status_for_indicator ~= nil, "format_indicator called")
    local indicator_seen = false
    for _, c in ipairs(f.ui.calls) do
        if c[1] == "update_indicator" and c[2].mode == "normal" and c[2].label == "1m" then indicator_seen = true end
    end
    truthy(indicator_seen, "update_indicator called")

    -- UI show failure dispatches display_failed and applies close action.
    f.fs.default_status = { observe = false, paused = false, presenting = false, snoozed = false,
        active_break = nil, pending = nil, next_type = "eye", next_remaining = 100 }
    f.ui.show_results = false
    f.fs.tick_actions_fn = function()
        return { { type = "show_break", break_id = 2, break_type = "stretch", text = "Stretch", remaining = 60 } }
    end
    f.fs.dispatch_fn = function(event)
        if event.kind == "display_failed" then return { { type = "close_break", break_id = 2, reason = "display_failed" } } end
        return {}
    end
    local dispatch_before = #f.fs.dispatch_calls
    local close_before = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "close_break" then close_before = close_before + 1 end end
    f:advance(5)
    quiet(function() f.main_timer.fn() end)
    eq(#f.fs.dispatch_calls, dispatch_before + 1, "display_failed dispatched")
    eq(f.fs.dispatch_calls[#f.fs.dispatch_calls].event.kind, "display_failed", "dispatch event kind")
    local close_after = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "close_break" then close_after = close_after + 1 end end
    eq(close_after, close_before + 1, "close_break applied after failed show")

    -- UI timer stops and close_break action calls UI close.
    f.ui.show_results = true
    f.fs.dispatch_fn = nil
    f.fs.tick_actions_fn = function() return { { type = "close_break", break_id = 2, reason = "completed" } } end
    f:advance(5)
    f.main_timer.fn()
    eq(f.ui_timer.started, false, "ui countdown timer stopped when no active break")
    local close_final = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "close_break" then close_final = close_final + 1 end end
    eq(close_final, close_after + 1, "close_break action invokes ui close")
    f.instance:destroy()
end)

test("UI button actions dispatch break events with dt zero", function()
    local f = new_harness()
    truthy(f.ui.opts ~= nil and type(f.ui.opts.on_action) == "function", "on_action passed to UI")
    f.ui.opts.on_action(42, "postpone")
    eq(#f.fs.dispatch_calls, 1, "dispatch called")
    local call = f.fs.dispatch_calls[1]
    eq(call.state, f.fs.state, "state passed")
    eq(call.config, f.config, "config passed")
    eq(call.ctx.dt, 0, "dispatch ctx dt zero")
    eq(call.event.kind, "postpone", "event kind")
    eq(call.event.break_id, 42, "event break id")
    f.ui.opts.on_action(43, "rested")
    eq(f.fs.dispatch_calls[2].event.kind, "rested", "rested event kind")
    eq(f.fs.dispatch_calls[2].event.break_id, 43, "rested break id")
    f.instance:destroy()
end)

test("persistence loads, saves atomically on destroy, and tolerates corrupt or unwritable files", function()
    local f = new_harness({ state_content = real_hs.json.encode({ saved = 1 }) })
    eq(f.fs.restore_calls[1].saved.saved, 1, "saved loaded")
    f.fs.state.marker = "after"
    f.hs.shutdownCallback()
    local rf = assert(io.open(f.config.state_path, "rb"))
    local data = rf:read("*a")
    rf:close()
    local decoded = real_hs.json.decode(data)
    eq(decoded.marker, "after", "state saved on shutdown")

    local f2 = new_harness({ state_content = "{broken json" })
    eq(#f2.fs.new_calls, 1, "corrupt state falls back to new")
    eq(#f2.fs.restore_calls, 0, "corrupt state no restore")
    f2.instance:destroy()

    local bad_path = temp_dir .. "/breaks-nonexistent-dir-" .. tostring(next_id + 1000) .. "/state.json"
    local f3
    quiet(function()
        f3 = new_harness({ state_path = bad_path })
        f3.instance:destroy()
    end)
    eq(#f3.fs.new_calls, 1, "unwritable path still starts")
end)

test("destroy is idempotent and shutdown chains the previous callback", function()
    local f = new_harness()
    f.fs.state.marker = "saved"
    f.hs.shutdownCallback()
    f.instance:destroy()
    eq(f.ui.destroy_count, 1, "ui destroy once")
    eq(f.prev_shutdown, 1, "previous shutdown once")
    eq(f.main_timer.stopped, true, "main timer stopped")
    eq(f.ui_timer.stopped, true, "ui timer stopped")
    eq(f.caffeinateWatcher.stopped, true, "caffeinate watcher stopped")
    eq(f.screenWatcher.stopped, true, "screen watcher stopped")
    local rf = assert(io.open(f.config.state_path, "rb"))
    local data = rf:read("*a")
    rf:close()
    eq(real_hs.json.decode(data).marker, "saved", "state saved before destroy")
end)

test("screen change rebuilds active overlay and handles rebuild failure", function()
    local f = new_harness()
    f.fs.default_status = { observe = false, paused = false, presenting = false, snoozed = false,
        active_break = { id = 5, break_type = "eye", remaining = 10 }, pending = nil,
        next_type = "eye", next_remaining = 10 }
    f.fs.tick_actions_fn = function()
        return { { type = "show_break", break_id = 5, break_type = "eye", text = "Look", remaining = 10 } }
    end
    f:advance(5)
    f.main_timer.fn()
    local before_rebuild = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "rebuild_break" then before_rebuild = before_rebuild + 1 end end
    f.fs.default_status.active_break.remaining = 7
    f.fs.tick_actions_fn = nil
    f.screenWatcher.callback()
    local rebuild = nil
    for _, c in ipairs(f.ui.calls) do if c[1] == "rebuild_break" then rebuild = c[2] end end
    truthy(rebuild ~= nil, "rebuild_break called")
    eq(rebuild.id, 5, "rebuild same id")
    eq(rebuild.break_type, "eye", "rebuild type")
    eq(rebuild.text, "Look", "rebuild text")
    eq(rebuild.remaining, 7, "rebuild current remaining")
    local rebuild_count = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "rebuild_break" then rebuild_count = rebuild_count + 1 end end
    eq(rebuild_count, before_rebuild + 1, "one successful rebuild")

    f.ui.rebuild_results = false
    f.fs.dispatch_fn = function(event)
        if event.kind == "display_failed" then return { { type = "close_break", break_id = 5, reason = "display_failed" } } end
        return {}
    end
    local disp_before = #f.fs.dispatch_calls
    local close_before = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "close_break" then close_before = close_before + 1 end end
    quiet(function() f.screenWatcher.callback() end)
    eq(#f.fs.dispatch_calls, disp_before + 1, "display_failed dispatched")
    eq(f.fs.dispatch_calls[#f.fs.dispatch_calls].event.kind, "display_failed", "display_failed event")
    local close_after = 0
    for _, c in ipairs(f.ui.calls) do if c[1] == "close_break" then close_after = close_after + 1 end end
    eq(close_after, close_before + 1, "close applied on rebuild failure")
    f.instance:destroy()
end)

test("UI countdown timer triggers immediate tick at zero remaining", function()
    local f = new_harness()
    local active_status = { observe = false, paused = false, presenting = false, snoozed = false,
        active_break = { id = 1, break_type = "eye", remaining = 0 }, pending = nil,
        next_type = "eye", next_remaining = 0 }
    local idle_status = { observe = false, paused = false, presenting = false, snoozed = false,
        active_break = nil, pending = nil, next_type = "eye", next_remaining = 100 }
    local status_calls = 0
    f.fs.status_fn = function()
        status_calls = status_calls + 1
        if status_calls == 1 then return active_status end
        return idle_status
    end
    f.ui_timer.fn()
    truthy(#f.fs.tick_calls >= 2, "zero remaining triggers tick")
    eq(f.ui_timer.started, false, "ui timer stops when no active break after tick")
    f.instance:destroy()
end)

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
for _, p in ipairs(temp_files) do
    os.remove(p)
    os.remove(p .. ".tmp")
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " breaks adapter tests passed"
