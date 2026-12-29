-- Run: hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/breaks-ui-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local config = assert(loadfile(root .. "/breaks/config.lua"))()

local function deepcopy(v)
    if type(v) ~= "table" then return v end
    local c = {}
    for k, x in pairs(v) do c[k] = deepcopy(x) end
    return c
end

local function new_harness(opts)
    opts = opts or {}
    local f = {
        canvases = {},
        tasks = {},
        choosers = {},
        failCanvasAt = nil,
        failTask = false,
        failTaskStart = false,
        now = 100,
    }
    local canvas_mt = {
        __eq = function(a, b)
            return type(a) == "table" and type(b) == "table"
                and a._native_id ~= nil and a._native_id == b._native_id
        end,
    }
    local function make_canvas(rect)
        local idx = #f.canvases + 1
        if f.failCanvasAt and idx == f.failCanvasAt then
            return nil, "simulated canvas failure"
        end
        local c = setmetatable({ _native_id = idx, rect = rect, deleted = false, shown = false, elements = nil, attrs = {}, options = {} }, canvas_mt)
        function c:level(v) self.options.level = v; return self end
        function c:behaviorAsLabels(v) self.options.behavior = v; return self end
        function c:clickActivating(v) self.options.clickActivating = v; return self end
        function c:canvasMouseEvents(...) self.options.mouseEvents = table.pack(...); return self end
        function c:mouseCallback(fn) self.mouseCallback = fn; return self end
        function c:replaceElements(elements) self.elements = elements; return self end
        function c:elementAttribute(i, key, value)
            if value ~= nil then
                self.attrs[i] = self.attrs[i] or {}
                self.attrs[i][key] = value
                return self
            end
            return self.attrs[i] and self.attrs[i][key]
        end
        function c:show() self.shown = true; return self end
        function c:delete() self.deleted = true; self.shown = false; return self end
        table.insert(f.canvases, c)
        return c
    end
    local screens = opts.screens or {
        { id = 1, frame = { x = 0, y = 0, w = 1000, h = 700 } },
        { id = 2, frame = { x = 1000, y = 0, w = 1200, h = 800 } },
    }
    for _, s in ipairs(screens) do
        s.fullFrame = function(self) return self.frame end
        s.frameFn = s.frame
    end
    local fakeHs = {
        timer = { secondsSinceEpoch = function() return f.now end },
        screen = { allScreens = function() return screens end },
        canvas = {
            windowLevels = { overlay = 7 },
            new = function(rect) return make_canvas(rect) end,
        },
        task = {
            new = function(bin, cb, args)
                if f.failTask then error("simulated task failure") end
                local t = { bin = bin, cb = cb, args = args, started = false }
                function t:start()
                    if f.failTaskStart then error("simulated task start failure") end
                    if f.rejectStart then return false end
                    self.started = true
                    return self
                end
                function t:finish(code) if cb then cb(code, "", "") end end
                table.insert(f.tasks, t)
                return t
            end,
        },
        chooser = {
            new = function(cb)
                local ch = { callback = cb, visible = false, deleted = false, choices_set = nil, placeholder = nil }
                function ch:choices(v) self.choices_set = v; return self end
                function ch:placeholderText(v) self.placeholder = v; return self end
                function ch:show() self.visible = true; return self end
                function ch:delete() self.deleted = true; self.visible = false; return self end
                table.insert(f.choosers, ch)
                return ch
            end,
        },
    }
    local env = setmetatable({ hs = fakeHs }, { __index = _G })
    f.hs = fakeHs
    f.ui = assert(loadfile(root .. "/breaks/ui.lua", "t", env))()
    local calls = {}
    f.calls = calls
    f.inst = f.ui.new({
        config = config,
        sketchybar_bin = "/stub/sketchybar",
        on_action = function(id, action) calls[#calls + 1] = { id = id, action = action } end,
    })
    return f
end

local function el_by_id(canvas, id)
    for idx, el in ipairs(canvas.elements or {}) do
        if el.id == id then return el, idx end
    end
end

local function assert_cleanup(f, label)
    for i, c in ipairs(f.canvases) do
        assert(c.deleted and not c.shown, label .. ": canvas " .. i .. " not cleaned up")
    end
end

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, label)
    if got ~= want then
        error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function truthy(v, label)
    if not v then error(label .. ": expected truthy, got " .. tostring(v), 2) end
end

local function normal_status(over)
    local s = {
        observe = false, paused = false, presenting = false, snoozed = false,
        active_break = nil, pending = nil, next_type = "eye", next_remaining = 754,
    }
    for k, v in pairs(over or {}) do s[k] = v end
    return s
end

test("format_indicator covers mode priority and labels", function()
    local ui = new_harness().ui
    local ind = ui.format_indicator(normal_status({ active_break = { id = 1, break_type = "eye", remaining = 18 } }), config)
    eq(ind.mode, "break", "break mode")
    eq(ind.icon, ui.ICONS.eye, "break eye icon")
    eq(ind.label, "0:18", "break label 18")
    ind = ui.format_indicator(normal_status({ active_break = { id = 1, break_type = "long", remaining = 299.2 } }), config)
    eq(ind.icon, ui.ICONS.long, "long icon")
    eq(ind.label, "5:00", "ceil seconds")

    ind = ui.format_indicator(normal_status({ next_remaining = 754 }), config)
    eq(ind.mode, "normal", "normal mode")
    eq(ind.icon, ui.ICONS.eye, "normal icon")
    eq(ind.label, "13m", "ceil minutes")
    ind = ui.format_indicator(normal_status({ next_remaining = 45 }), config)
    eq(ind.label, "45s", "seconds label")
    ind = ui.format_indicator(normal_status({ next_type = "stretch", next_remaining = 0 }), config)
    eq(ind.icon, ui.ICONS.stretch, "normal stretch icon")
    eq(ind.label, "0s", "zero label")

    ind = ui.format_indicator(normal_status({ pending = { break_type = "stretch", reason = "call" } }), config)
    eq(ind.mode, "pending", "pending mode")
    eq(ind.icon, ui.ICONS.stretch, "pending icon")
    eq(ind.label, "due call", "pending call")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "typing" } }), config).label, "due type", "typing")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "fullscreen" } }), config).label, "due full", "fullscreen")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "agent" } }), config).label, "due agent", "agent")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "idle" } }), config).label, "due idle", "idle")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "unavailable" } }), config).label, "due off", "unavailable")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "ready" } }), config).label, "due", "ready")
    eq(ui.format_indicator(normal_status({ pending = { break_type = "eye", reason = "pause" } }), config).label, "due pause", "pause reason")

    local pending = { break_type = "eye", reason = "call" }
    ind = ui.format_indicator(normal_status({ paused = true, presenting = true, snoozed = true, observe = true, pending = pending }), config)
    eq(ind.mode, "paused", "paused priority")
    eq(ind.icon, ui.ICONS.paused, "paused icon")
    eq(ind.label, "paused", "paused label")
    ind = ui.format_indicator(normal_status({ presenting = true, snoozed = true, observe = true, pending = pending }), config)
    eq(ind.mode, "presenting", "presenting over snoozed")
    eq(ind.label, "presenting", "presenting label")
    ind = ui.format_indicator(normal_status({ snoozed = true, observe = true, pending = pending }), config)
    eq(ind.mode, "snoozed", "snoozed over observe")
    eq(ind.label, "snoozed", "snoozed label")
    ind = ui.format_indicator(normal_status({ observe = true, pending = pending }), config)
    eq(ind.mode, "observe", "observe over pending")
    eq(ind.icon, ui.ICONS.observe, "observe icon")
    eq(ind.label, "observe due call", "observe exposes underlying blocker")
    eq(ui.format_indicator(normal_status({ observe = true, pending = { break_type = "eye", reason = "ready" } }), config).label,
        "observe due", "observe exposes ready")
    eq(ui.format_indicator(normal_status({ observe = true }), config).label,
        "observe 13m", "observe without pending shows next")
    ind = ui.format_indicator(normal_status({ active_break = { id = 2, break_type = "eye", remaining = 5 }, paused = true }), config)
    eq(ind.mode, "break", "break beats paused")
end)

test("show_break builds a canvas per screen with buttons and required options", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 7, break_type = "eye", text = "Look far", duration = 20, remaining = 20 })
    assert(ok, err)
    eq(#f.canvases, 2, "one canvas per screen")
    for i, c in ipairs(f.canvases) do
        truthy(c.shown, "shown " .. i)
        eq(c.options.level, 7, "overlay level " .. i)
        eq(type(c.options.behavior), "table", "behavior table " .. i)
        eq(c.options.behavior[1], "canJoinAllSpaces", "join spaces " .. i)
        eq(c.options.behavior[2], "stationary", "stationary " .. i)
        eq(c.options.clickActivating, false, "clickActivating false " .. i)
        eq(table.unpack(c.options.mouseEvents), false, "canvasMouseEvents first arg " .. i)
        eq(c.options.mouseEvents[4], false, "canvasMouseEvents four args " .. i)
        truthy(type(c.mouseCallback) == "function", "mouse callback " .. i)
        local postpone = el_by_id(c, "postpone")
        local rested = el_by_id(c, "rested")
        truthy(postpone ~= nil, "postpone element " .. i)
        truthy(rested ~= nil, "rested element " .. i)
        eq(postpone.trackMouseDown, true, "postpone tracks mouse " .. i)
        eq(rested.trackMouseDown, true, "rested tracks mouse " .. i)
        truthy(el_by_id(c, "title") ~= nil, "title " .. i)
        truthy(el_by_id(c, "instruction") ~= nil, "instruction " .. i)
        local countdown, idx = el_by_id(c, "countdown")
        truthy(countdown ~= nil, "countdown " .. i)
        eq(countdown.text, "0:20", "countdown initial text")
        c.countdown_index = idx
    end
end)

test("button clicks call on_action once with current break id and ignore stale generations", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 7, break_type = "eye", text = "Look far", duration = 20, remaining = 20 })
    assert(ok, err)
    local old_canvas = f.canvases[1]
    local old_cb = old_canvas.mouseCallback
    old_cb(old_canvas, "mouseDown", "title", 1, 1)
    eq(#f.calls, 0, "non-button ignored")
    old_cb(old_canvas, "mouseUp", "postpone", 1, 1)
    eq(#f.calls, 0, "non-mouseDown ignored")
    old_cb(old_canvas, "mouseDown", "postpone", 1, 1)
    eq(#f.calls, 1, "postpone called")
    eq(f.calls[1].id, 7, "break id")
    eq(f.calls[1].action, "postpone", "postpone action")
    old_cb(old_canvas, "mouseDown", "rested", 1, 1)
    eq(#f.calls, 1, "second click ignored after action")

    local new_spec = { id = 8, break_type = "stretch", text = "Stretch", duration = 60, remaining = 60 }
    ok, err = f.inst:rebuild_break(new_spec)
    assert(ok, err)
    eq(old_canvas.deleted, true, "old canvas deleted on rebuild")
    old_cb(old_canvas, "mouseDown", "rested", 1, 1)
    eq(#f.calls, 1, "old generation callback ignored")
    local new_canvas = f.canvases[#f.canvases]
    new_canvas.mouseCallback(new_canvas, "mouseDown", "rested", 1, 1)
    eq(#f.calls, 2, "new callback works")
    eq(f.calls[2].id, 8, "new break id")
    eq(f.calls[2].action, "rested", "rested action")

    ok, err = f.inst:show_break({ id = 9, break_type = "long", text = "Walk", duration = 300, remaining = 300 })
    assert(ok, err)
    local c9 = f.canvases[#f.canvases]
    local cb9 = c9.mouseCallback
    f.inst:close_break()
    cb9(c9, "mouseDown", "postpone", 1, 1)
    eq(#f.calls, 2, "closed break callback ignored")
    eq(c9.deleted, true, "closed canvas deleted")
end)

test("canvas callbacks accept equivalent wrappers and reject foreign or rebuilt canvases", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 7, break_type = "eye", text = "Look far", duration = 20, remaining = 20 })
    assert(ok, err)
    local c = f.canvases[1]
    local wrapper = setmetatable({ _native_id = c._native_id }, getmetatable(c))
    truthy(wrapper == c, "wrapper compares equal to canvas")
    truthy(not rawequal(wrapper, c), "wrapper is a distinct Lua table")
    c.mouseCallback(wrapper, "mouseDown", "postpone", 1, 1)
    eq(#f.calls, 1, "equivalent wrapper dispatches")
    eq(f.calls[1].id, 7, "wrapper break id")
    eq(f.calls[1].action, "postpone", "wrapper action")

    local f2 = new_harness()
    ok, err = f2.inst:show_break({ id = 7, break_type = "eye", text = "Look far", duration = 20, remaining = 20 })
    assert(ok, err)
    local old = f2.canvases[1]
    local old_cb = old.mouseCallback
    local foreign = setmetatable({ _native_id = 99999 }, getmetatable(old))
    old_cb(foreign, "mouseDown", "postpone", 1, 1)
    eq(#f2.calls, 0, "foreign wrapper ignored")

    ok, err = f2.inst:rebuild_break({ id = 7, break_type = "eye", text = "again", duration = 20, remaining = 20 })
    assert(ok, err)
    local old_wrapper = setmetatable({ _native_id = old._native_id }, getmetatable(old))
    old_cb(old_wrapper, "mouseDown", "rested", 1, 1)
    eq(#f2.calls, 0, "old wrapper ignored after same-id rebuild")
    local new_canvas = f2.canvases[#f2.canvases]
    local new_wrapper = setmetatable({ _native_id = new_canvas._native_id }, getmetatable(new_canvas))
    new_canvas.mouseCallback(new_wrapper, "mouseDown", "rested", 1, 1)
    eq(#f2.calls, 1, "new wrapper dispatches")
    eq(f2.calls[1].id, 7, "same break id after rebuild")
    eq(f2.calls[1].action, "rested", "new wrapper action")
end)

test("rebuild and show failures clean up every canvas", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 1, break_type = "eye", text = "x", duration = 20, remaining = 20 })
    assert(ok, err)
    local old_canvases = { f.canvases[1], f.canvases[2] }
    local old_cb = old_canvases[1].mouseCallback
    f.failCanvasAt = 4 -- 2 existing + first new created + second new fails
    ok, err = f.inst:rebuild_break({ id = 2, break_type = "eye", text = "y", duration = 20, remaining = 20 })
    eq(ok, nil, "rebuild fails")
    truthy(err ~= nil, "error returned")
    for i, c in ipairs(old_canvases) do eq(c.deleted, true, "old canvas deleted " .. i) end
    for i, c in ipairs(f.canvases) do eq(c.deleted, true, "no live canvas after failure " .. i) end
    old_cb(old_canvases[1], "mouseDown", "postpone", 1, 1)
    eq(#f.calls, 0, "old callback ignored after failed rebuild")

    f = new_harness()
    f.failCanvasAt = 2
    ok, err = f.inst:show_break({ id = 1, break_type = "eye", text = "x", duration = 20, remaining = 20 })
    eq(ok, nil, "initial show fails")
    truthy(err ~= nil, "initial error returned")
    assert_cleanup(f, "show failure")
    eq(#f.canvases, 1, "only first attempted canvas exists")
end)

test("update_countdown updates every live canvas countdown text", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 7, break_type = "eye", text = "x", duration = 20, remaining = 20 })
    assert(ok, err)
    local idxs = {}
    for i, c in ipairs(f.canvases) do
        local el, idx = el_by_id(c, "countdown")
        idxs[i] = idx
        eq(el.text, "0:20", "initial countdown " .. i)
    end
    f.inst:update_countdown(300)
    for i, c in ipairs(f.canvases) do
        eq(c.attrs[idxs[i]].text, "5:00", "updated countdown " .. i)
    end
    f.inst:update_countdown(59.2)
    for i, c in ipairs(f.canvases) do
        eq(c.attrs[idxs[i]].text, "1:00", "ceil countdown " .. i)
    end
end)

test("close, destroy, and menu wrappers clean up canvases and choosers", function()
    local f = new_harness()
    local ok, err = f.inst:show_break({ id = 1, break_type = "eye", text = "x", duration = 20, remaining = 20 })
    assert(ok, err)
    local got_choice
    ok, err = f.inst:show_menu({ { uuid = "a", text = "A" } }, "placeholder", function(c) got_choice = c end)
    assert(ok, err)
    eq(#f.choosers, 1, "chooser created")
    local ch1 = f.choosers[1]
    eq(ch1.choices_set[1].uuid, "a", "choices passed")
    eq(ch1.placeholder, "placeholder", "placeholder passed")
    eq(ch1.visible, true, "shown")
    ch1.callback({ uuid = "a", text = "A" })
    eq(got_choice.uuid, "a", "selection passed")
    ok, err = f.inst:show_menu({ { uuid = "b", text = "B" } }, "second", nil)
    assert(ok, err)
    eq(ch1.deleted, true, "reopening deletes old chooser")
    local ch2 = f.choosers[2]
    eq(ch2.visible, true, "second shown")
    f.inst:destroy()
    assert_cleanup(f, "destroy")
    eq(ch2.deleted, true, "destroy deletes chooser")
    f.inst:destroy()
    assert_cleanup(f, "destroy idempotent")
end)

test("update_indicator starts async SketchyBar trigger with exact env args and survives failures", function()
    local f = new_harness()
    f.inst:update_indicator({ mode = "pending", icon = "◉", label = "due type" })
    eq(#f.tasks, 1, "task created")
    local t = f.tasks[1]
    eq(t.bin, "/stub/sketchybar", "bin path")
    eq(t.started, true, "task started")
    eq(table.concat(t.args, "|"), "--trigger|breaks_update|STATE=pending|ICON=◉|LABEL=due type", "trigger args")
    f.failTaskStart = true
    local ok = pcall(function() f.inst:update_indicator({ mode = "normal", icon = "x", label = "1m" }) end)
    eq(ok, true, "task start failure does not throw")
    f.failTaskStart = false
    f.failTask = true
    ok = pcall(function() f.inst:update_indicator({ mode = "normal", icon = "x", label = "1m" }) end)
    eq(ok, true, "task creation failure does not throw")
end)

test("unchanged successful payloads refresh periodically, changes send immediately", function()
    local f = new_harness()
    local function send(mode, icon, label)
        local before = #f.tasks
        f.inst:update_indicator({ mode = mode, icon = icon, label = label })
        if #f.tasks > before then f.tasks[#f.tasks]:finish(0) end
    end
    send("normal", "x", "5m")
    for _ = 1, 11 do
        f.now = f.now + 5
        send("normal", "x", "5m")
    end
    eq(#f.tasks, 1, "idle sends")
    f.now = f.now + 5
    send("normal", "x", "5m")
    eq(#f.tasks, 2, "refresh after one minute")
    send("normal", "x", "4m")
    send("normal", "y", "4m")
    send("pending", "y", "4m")
    eq(#f.tasks, 5, "label, icon and state changes")
end)

test("failed sends retry and only successful completion suppresses repeats", function()
    local f = new_harness()
    local function send() f.inst:update_indicator({ label = "5m" }) end
    f.failTask = true
    send()
    f.failTask = false
    f.rejectStart = true
    send()
    f.rejectStart = false
    send()
    eq(#f.tasks, 2, "retry after start rejected")
    f.tasks[2]:finish(1)
    send()
    eq(#f.tasks, 3, "retry after exit failure")
    f.tasks[3]:finish(0)
    send()
    eq(#f.tasks, 3, "successful retry cached")
    f.now = f.now + 61
    send()
    f.tasks[4]:finish(1)
    send()
    eq(#f.tasks, 5, "failed periodic refresh retried")
end)

test("an older completion cannot cache over newer output", function()
    local f = new_harness()
    f.inst:update_indicator({ label = "5m" })
    f.inst:update_indicator({ label = "4m" })
    f.tasks[2]:finish(0)
    f.tasks[1]:finish(0)
    f.inst:update_indicator({ label = "5m" })
    eq(#f.tasks, 3, "return to earlier label sent")
end)

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " breaks ui tests passed"
