-- Run: hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/breaks-scheduler-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local config = assert(loadfile(root .. "/breaks/config.lua"))()
local scheduler = assert(loadfile(root .. "/breaks/scheduler.lua"))()

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, label)
    if got ~= want then
        error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function near(got, want, tol, label)
    if math.abs(got - want) > tol then
        error(label .. ": expected ~" .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function deepcopy(v)
    if type(v) ~= "table" then return v end
    local c = {}
    for k, x in pairs(v) do c[k] = deepcopy(x) end
    return c
end
local function merge(dst, src)
    for k, v in pairs(src or {}) do
        if type(v) == "table" and type(dst[k]) == "table" then
            merge(dst[k], v)
        else
            dst[k] = deepcopy(v)
        end
    end
    return dst
end
local function C(over)
    return merge(deepcopy(config), over or {})
end
local function snap(over)
    local s = {
        availability = "available",
        idle_seconds = 0,
        call_active = false,
        protected_fullscreen = false,
        passive_assertion = false,
        agent_grace_active = false,
    }
    for k, v in pairs(over or {}) do s[k] = v end
    return s
end
local function ctx(mono, dt, snapshot, wall, date)
    return {
        mono = mono,
        wall = wall or (1000 + mono),
        date = date or "2026-12-22",
        dt = dt,
        snapshot = snapshot or snap(),
    }
end
local function tick(state, c, mono, dt, snapshot, wall, date)
    return scheduler.tick(state, c, ctx(mono, dt, snapshot, wall, date))
end
local function advance(state, c, seconds, snapshot, start_mono, wall0, date)
    local m, w = start_mono or 0, wall0 or 1000
    local step = c.idle.tick
    for _ = 1, math.floor(seconds / step) do
        m = m + step
        w = w + step
        tick(state, c, m, step, snapshot, w, date)
    end
    return m, w
end
local function status(state, c, ctx_over)
    local cx = ctx(0, 0, snap(), 0, "2026-12-22")
    for k, v in pairs(ctx_over or {}) do cx[k] = v end
    return scheduler.status(state, c, cx)
end

local function actions_sig(actions)
    local out = {}
    for _, a in ipairs(actions or {}) do
        if a.type == "show_break" then
            out[#out + 1] = "show_break:" .. tostring(a.break_type)
        elseif a.type == "close_break" then
            out[#out + 1] = "close_break:" .. tostring(a.reason)
        else
            out[#out + 1] = tostring(a.type)
        end
    end
    return table.concat(out, ",")
end

local function sig_eq(actions, want, label)
    local want_s = table.concat(want or {}, ",")
    local got_s = actions_sig(actions)
    if got_s ~= want_s then
        error(label .. ": expected actions [" .. want_s .. "], got [" .. got_s .. "]", 2)
    end
end

local function driver(c)
    local d = {
        c = c,
        s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE)),
        m = 0,
        w = 1000,
        date = DATE,
    }
    function d:tick(dt, sn)
        self.m = self.m + dt
        self.w = self.w + dt
        return scheduler.tick(self.s, self.c, ctx(self.m, dt, sn or snap(), self.w, self.date))
    end
    function d:dispatch(event, sn, dt)
        return scheduler.dispatch(self.s, self.c, ctx(self.m, dt or 0, sn or snap(), self.w, self.date), event)
    end
    function d:status(sn)
        return scheduler.status(self.s, self.c, ctx(self.m, 0, sn or snap(), self.w, self.date))
    end
    function d:expose(seconds, sn)
        local n = math.floor(seconds / self.c.idle.tick)
        for _ = 1, n do self:tick(self.c.idle.tick, sn or snap({ idle_seconds = 0 })) end
    end
    return d
end

local function start_eye(d, sn, dt)
    local a = d:dispatch({ kind = "start", break_type = "eye" }, sn, dt)
    sig_eq(a, { "show_break:eye" }, "manual start eye")
    local id = d:status(sn).active_break.id
    return id, a
end

local function show_action(actions)
    for _, a in ipairs(actions or {}) do
        if a.type == "show_break" then return a end
    end
end

local DATE = "2026-12-22"

test("defaults match the approved schedule", function()
    eq(config.observe, false, "observe")
    eq(config.thresholds.eye, 1200, "eye threshold")
    eq(config.thresholds.stretch, 2700, "stretch threshold")
    eq(config.thresholds.long, 5400, "long threshold")
    eq(config.durations.eye, 20, "eye duration")
    eq(config.durations.stretch, 60, "stretch duration")
    eq(config.durations.long, 300, "long duration")
    eq(config.idle.reading_grace, 120, "reading grace")
    eq(config.idle.clean_rest, 300, "clean rest")
    eq(config.idle.away_eye, 30, "away eye")
    eq(config.idle.away_long, 300, "away long")
    eq(config.idle.typing_lull, 8, "typing lull")
    eq(config.idle.tick, 5, "tick")
    eq(config.snooze_seconds, 300, "snooze")
    eq(config.presenting_max_seconds, 14400, "presenting max")
    eq(config.agent_grace_seconds, 60, "agent grace")
    eq(config.retain_days, 14, "retain days")
    for _, kind in ipairs({ "eye", "stretch", "long" }) do
        assert(type(config.prompts[kind]) == "table" and #config.prompts[kind] > 0, kind .. " prompts")
    end
end)

test("exposure accumulates and counters track elapsed exposure", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap({ idle_seconds = 0 }), 1000, DATE))
    advance(s, c, 1200, snap({ idle_seconds = 0 }), 0, 1000, DATE)
    local st = status(s, c)
    eq(st.counters.eye, 1200, "eye")
    eq(st.counters.stretch, 1200, "stretch")
    eq(st.counters.long, 1200, "long")
    eq(st.today.exposure, 1200, "exposure")
    advance(s, c, 5, snap({ idle_seconds = 0 }), 1200, 2200, DATE)
    eq(status(s, c).today.exposure, 1205, "exposure after extra 5 s")
end)

test("protected fullscreen alone does not explain idle", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    advance(s, c, 1200, snap({ idle_seconds = 0 }), 0, 1000, DATE)
    advance(s, c, 10, snap({ idle_seconds = 130, protected_fullscreen = true }), 1200, 2200, DATE)
    eq(status(s, c).today.exposure, 1200, "fullscreen does not extend exposure")
    eq(status(s, c).counters.eye, 1200, "eye stays frozen")

    local s2 = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s2, c, 5, 5, snap({ idle_seconds = 130, call_active = true }), 1005, DATE)
    tick(s2, c, 10, 5, snap({ idle_seconds = 135, call_active = true }), 1010, DATE)
    eq(status(s2, c).today.exposure, 10, "call explains idle")
    eq(status(s2, c).counters.eye, 10, "call counts exposure")

    local s3 = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s3, c, 5, 5, snap({ idle_seconds = 130, passive_assertion = true }), 1005, DATE)
    tick(s3, c, 10, 5, snap({ idle_seconds = 135, passive_assertion = true }), 1010, DATE)
    eq(status(s3, c).today.exposure, 10, "passive explains idle")
end)

test("availability unknown and unavailable freeze exposure; known away credits rest", function()
    local c = C()
    local function exposed()
        local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
        advance(s, c, 1200, snap({ idle_seconds = 0 }), 0, 1000, DATE)
        return s
    end

    local s = exposed()
    advance(s, c, 600, snap({ availability = "unknown", idle_seconds = 130 }), 1200, 2200, DATE)
    eq(status(s, c).today.exposure, 1200, "unknown freezes exposure")
    eq(status(s, c).today.natural, 0, "unknown no natural")
    eq(status(s, c).counters.long, 1200, "unknown no reset")

    s = exposed()
    advance(s, c, 10, snap({ availability = "unavailable" }), 1200, 2200, DATE)
    advance(s, c, 5, snap({ idle_seconds = 0 }), 1210, 2210, DATE)
    eq(status(s, c).today.natural, 0, "short away no credit")
    eq(status(s, c).today.exposure, 1205, "return tick counts 5 s")
    eq(status(s, c).counters.eye, 1205, "short away preserves eye")

    s = exposed()
    advance(s, c, 30, snap({ availability = "unavailable" }), 1200, 2200, DATE)
    advance(s, c, 5, snap({ idle_seconds = 0 }), 1230, 2230, DATE)
    eq(status(s, c).today.natural, 1, "30 s away credits eye/stretch")
    eq(status(s, c).counters.eye, 5, "eye reset then 5 s exposure")
    eq(status(s, c).counters.stretch, 5, "stretch reset then 5 s exposure")
    eq(status(s, c).counters.long, 1205, "long preserved on 30 s away")

    s = exposed()
    advance(s, c, 300, snap({ availability = "unavailable" }), 1200, 2200, DATE)
    advance(s, c, 5, snap({ idle_seconds = 0 }), 1500, 2500, DATE)
    eq(status(s, c).today.natural, 1, "5 min away credits all")
    eq(status(s, c).counters.eye, 5, "eye reset then 5 s exposure")
    eq(status(s, c).counters.stretch, 5, "stretch reset then 5 s exposure")
    eq(status(s, c).counters.long, 5, "long reset then 5 s exposure")
end)

test("clean idle rest requires a fresh clean interval and credits all on input return", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    local m, w = 0, 1000
    local function t(dt, sn)
        m = m + dt
        w = w + dt
        return tick(s, c, m, dt, sn, w, DATE)
    end
    t(5, snap({ idle_seconds = 0 }))
    for i = 1, 61 do t(5, snap({ idle_seconds = i * 5 })) end
    eq(status(s, c).today.natural, 0, "no credit until input returns")
    eq(status(s, c).today.exposure, 120, "exposure stops at 120 s idle")
    eq(status(s, c).counters.eye, 120, "eye frozen during clean idle")
    t(0, snap({ idle_seconds = 0 }))
    local st = status(s, c)
    eq(st.today.natural, 1, "clean idle credits on return")
    eq(st.counters.eye, 0, "all counters reset eye")
    eq(st.counters.stretch, 0, "all counters reset stretch")
    eq(st.counters.long, 0, "all counters reset long")
    eq(st.today.exposure, 120, "no extra exposure on dt=0 return")

    -- Call-tainted idle: a long passive call followed by no new input must not reset.
    s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    t = function(dt, sn)
        m = m + dt
        w = w + dt
        return tick(s, c, m, dt, sn, w, DATE)
    end
    m, w = 0, 1000
    t(5, snap({ idle_seconds = 0 })) -- observe input first so have_input is true
    t(5, snap({ idle_seconds = 5, call_active = true }))
    for _ = 1, 60 do t(5, snap({ idle_seconds = 305, call_active = true })) end
    eq(status(s, c).today.exposure, 310, "call exposure accumulates through idle")
    t(5, snap({ idle_seconds = 310 }))
    t(0, snap({ idle_seconds = 0 }))
    st = status(s, c)
    eq(st.today.natural, 0, "call-tainted idle does not reset")
    eq(st.counters.eye, 310, "call-tainted counters preserved")

    -- Short passive assertion during an idle interval taints the whole interval.
    s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    m, w = 0, 1000
    t = function(dt, sn)
        m = m + dt
        w = w + dt
        return tick(s, c, m, dt, sn, w, DATE)
    end
    t(5, snap({ idle_seconds = 0 }))
    t(5, snap({ idle_seconds = 5, passive_assertion = true }))
    for i = 2, 61 do t(5, snap({ idle_seconds = i * 5 })) end
    t(0, snap({ idle_seconds = 0 }))
    eq(status(s, c).today.natural, 0, "short passive taints interval")
    eq(status(s, c).counters.eye > 0, true, "counters not reset")

    -- Failed idle read invalidates the candidate; a fresh input-started interval works.
    s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    m, w = 0, 1000
    t = function(dt, sn)
        m = m + dt
        w = w + dt
        return tick(s, c, m, dt, sn, w, DATE)
    end
    t(5, snap({ idle_seconds = 0 }))
    for i = 1, 12 do t(5, snap({ idle_seconds = i * 5 })) end
    local unknown_idle = snap()
    unknown_idle.idle_seconds = nil
    t(5, unknown_idle)
    for i = 13, 73 do t(5, snap({ idle_seconds = i * 5 })) end
    t(0, snap({ idle_seconds = 0 }))
    eq(status(s, c).today.natural, 0, "failed idle read invalidates candidate")
    eq(status(s, c).counters.eye > 0, true, "failure exposure counted, not reset")
    t(5, snap({ idle_seconds = 0 }))
    for i = 1, 61 do t(5, snap({ idle_seconds = i * 5 })) end
    t(0, snap({ idle_seconds = 0 }))
    eq(status(s, c).today.natural, 1, "fresh clean idle after input works")

    -- Unknown availability invalidates the candidate too.
    s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    m, w = 0, 1000
    t = function(dt, sn)
        m = m + dt
        w = w + dt
        return tick(s, c, m, dt, sn, w, DATE)
    end
    t(5, snap({ idle_seconds = 0 }))
    for i = 1, 12 do t(5, snap({ idle_seconds = i * 5 })) end
    t(5, snap({ availability = "unknown", idle_seconds = 60 }))
    for i = 13, 73 do t(5, snap({ idle_seconds = i * 5 })) end
    t(0, snap({ idle_seconds = 0 }))
    eq(status(s, c).today.natural, 0, "unknown availability invalidates candidate")
    t(5, snap({ idle_seconds = 0 }))
    for i = 1, 61 do t(5, snap({ idle_seconds = i * 5 })) end
    t(0, snap({ idle_seconds = 0 }))
    eq(status(s, c).today.natural, 1, "fresh clean idle after unknown works")
end)

test("day rollover resets today's bucket and keeps counters", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s, c, 5, 5, snap({ idle_seconds = 0 }), 1005, DATE)
    tick(s, c, 10, 5, snap({ idle_seconds = 0 }), 1010, DATE)
    tick(s, c, 15, 5, snap({ idle_seconds = 0 }), 1015, DATE)
    eq(status(s, c).today.exposure, 15, "day one exposure")
    tick(s, c, 20, 5, snap({ idle_seconds = 0 }), 1020, "2026-12-23")
    local st = status(s, c, { date = "2026-12-23" })
    eq(st.today.date, "2026-12-23", "new day date")
    eq(st.today.exposure, 5, "new day exposure only")
    eq(st.counters.eye, 20, "counters continue across days")
    assert(st.history[DATE] ~= nil, "old day preserved in history")
    eq(st.history[DATE].exposure, 15, "old day exposure kept")
end)

test("good moment waits for a typing lull and completion credits and resets", function()
    local c = C({ thresholds = { eye = 20, stretch = 100, long = 200 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local d = driver(c)
    d:expose(20)
    eq(d:status().pending.break_type, "eye", "pending type")
    eq(d:status().pending.reason, "typing", "pending typing")
    sig_eq(d:tick(5, snap({ idle_seconds = 7 })), {}, "idle 7 still typing")
    eq(d:status(snap({ idle_seconds = 7 })).pending.reason, "typing", "typing reason at 7")
    local a = d:tick(5, snap({ idle_seconds = 12 }))
    sig_eq(a, { "show_break:eye" }, "idle 12 starts break")
    local show = show_action(a)
    eq(show.break_id, 1, "break id")
    eq(show.text, c.prompts.eye[1], "first eye prompt")
    eq(show.remaining, 10, "remaining in action")
    local st = d:status(snap({ idle_seconds = 12 }))
    eq(st.active_break.id, 1, "active id")
    eq(st.active_break.remaining, 10, "active remaining")
    eq(st.pending, nil, "no pending while active")
    local counters_before = st.counters.eye
    sig_eq(d:tick(3, snap({ idle_seconds = 15 })), {}, "countdown tick")
    eq(d:status().counters.eye, counters_before, "exposure frozen while active")
    eq(d:status().active_break.remaining, 7, "remaining counts down")
    sig_eq(d:tick(7, snap({ idle_seconds = 22 })), { "close_break:completed" }, "completion at deadline")
    st = d:status(snap({ idle_seconds = 22 }))
    eq(st.active_break, nil, "cleared after completion")
    eq(st.today.completed.eye, 1, "eye completed count")
    eq(st.counters.eye, 0, "eye reset")
    eq(st.counters.stretch, 30, "stretch unchanged")
end)

test("priority chooses the longest due break and completion resets shorter counters", function()
    local c = C({ thresholds = { eye = 10, stretch = 20, long = 30 }, durations = { eye = 5, stretch = 10, long = 15 } })
    local function fresh()
        local d = driver(c)
        return d
    end
    -- eye only
    local d = fresh()
    d:expose(10)
    sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:eye" }, "eye due")
    sig_eq(d:tick(5, snap({ idle_seconds = 9 })), { "close_break:completed" }, "eye completes")
    local st = d:status()
    eq(st.today.completed.eye, 1, "eye count")
    eq(st.counters.eye, 0, "eye reset only eye")
    eq(st.counters.stretch, 15, "stretch preserved")
    eq(st.counters.long, 15, "long preserved")

    -- eye + stretch due -> stretch, completion resets eye+stretch
    d = fresh()
    d:expose(20)
    sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:stretch" }, "stretch beats eye")
    sig_eq(d:tick(5, snap({ idle_seconds = 9 })), {}, "still active mid-break")
    sig_eq(d:tick(5, snap({ idle_seconds = 14 })), { "close_break:completed" }, "stretch completes")
    st = d:status()
    eq(st.today.completed.stretch, 1, "stretch count")
    eq(st.counters.eye, 0, "eye reset by stretch")
    eq(st.counters.stretch, 0, "stretch reset")
    eq(st.counters.long, 25, "long preserved")

    -- long + stretch + eye due -> long, completion resets all
    d = fresh()
    d:expose(30)
    sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:long" }, "long wins")
    sig_eq(d:tick(5, snap({ idle_seconds = 9 })), {}, "active long no second break")
    sig_eq(d:tick(10, snap({ idle_seconds = 19 })), { "close_break:completed" }, "long completes")
    st = d:status()
    eq(st.today.completed.long, 1, "long count")
    eq(st.today.completed.eye, 0, "eye not incremented")
    eq(st.today.completed.stretch, 0, "stretch not incremented")
    eq(st.counters.eye, 0, "eye reset")
    eq(st.counters.stretch, 0, "stretch reset")
    eq(st.counters.long, 0, "long reset")
end)

test("postpone and already rested handling with stale ids", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local d = driver(c)
    d:expose(10)
    sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:eye" }, "break starts")
    local id = d:status(snap({ idle_seconds = 8 })).active_break.id
    local counters_before = d:status().counters.eye

    sig_eq(d:dispatch({ kind = "postpone", break_id = id + 99 }), {}, "stale postpone ignored")
    assert(d:status().active_break ~= nil, "still active after stale postpone")
    sig_eq(d:dispatch({ kind = "postpone", break_id = id }), { "close_break:postponed" }, "matching postpone")
    local st = d:status()
    eq(st.active_break, nil, "cleared by postpone")
    eq(st.today.postpones, 1, "postpone counted")
    eq(st.counters.eye, counters_before, "postpone does not reset")
    eq(d.s.control.snooze_until, d.w + c.snooze_seconds, "snooze absolute expiry")
    eq(scheduler.status(d.s, d.c, ctx(d.m, 0, snap(), d.w + c.snooze_seconds - 1, DATE)).snoozed, true, "snoozed just before expiry")
    eq(scheduler.status(d.s, d.c, ctx(d.m, 0, snap(), d.w + c.snooze_seconds, DATE)).snoozed, false, "not snoozed at expiry")

    sig_eq(d:tick(300, snap({ idle_seconds = 8 })), { "show_break:eye" }, "retries after snooze expiry")
    local id2 = d:status(snap({ idle_seconds = 8 })).active_break.id
    assert(id2 ~= id, "new break id")
    sig_eq(d:dispatch({ kind = "postpone", break_id = id }), {}, "old id ignored after new break")
    sig_eq(d:dispatch({ kind = "rested", break_id = id }), {}, "old id rested ignored")
    sig_eq(d:dispatch({ kind = "rested", break_id = id2 }), { "close_break:rested" }, "matching rested")
    st = d:status()
    eq(st.active_break, nil, "cleared by rested")
    eq(st.counters.eye, 0, "rested resets eye")
    eq(st.counters.stretch, 0, "rested resets stretch")
    eq(st.counters.long, 0, "rested resets long")
    eq(st.today.manual_rest, 1, "manual rest counted")
    eq(st.today.completed.eye, 0, "rested is not a completed break")
    eq(d.s.control.snooze_until, 0, "snooze cleared")

    -- Menu/URL rested with no active break.
    sig_eq(d:dispatch({ kind = "rested" }), {}, "menu rested no actions")
    eq(d:status().today.manual_rest, 2, "menu rested counted")
    -- New break then menu postpone with nil id.
    sig_eq(d:dispatch({ kind = "start", break_type = "eye" }), { "show_break:eye" }, "manual start")
    sig_eq(d:dispatch({ kind = "postpone" }), { "close_break:postponed" }, "menu postpone closes active")
    eq(d:status().today.postpones, 2, "menu postpone counted")
end)

test("cancellation conditions are applied before deadline completion", function()
    local base = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local function start_auto(c, sn)
        local d = driver(c or base)
        d:expose(10)
        sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:eye" }, "auto start")
        local id = d:status(sn or snap({ idle_seconds = 8 })).active_break.id
        return d, id
    end

    local d = start_auto()
    sig_eq(d:tick(10, snap({ idle_seconds = 9, call_active = true })), { "close_break:canceled" }, "call at deadline cancels")
    local st = d:status(snap({ idle_seconds = 9, call_active = true }))
    eq(st.active_break, nil, "canceled active nil")
    eq(st.today.completed.eye, 0, "no completion on canceled break")
    eq(st.pending.reason, "call", "pending call reason")

    d = start_auto()
    sig_eq(d:tick(10, snap({ idle_seconds = 9, protected_fullscreen = true })), { "close_break:canceled" }, "fullscreen at deadline cancels")
    eq(d:status(snap({ idle_seconds = 9, protected_fullscreen = true })).today.completed.eye, 0, "no completion after fullscreen")

    d = start_auto()
    sig_eq(d:tick(10, snap({ availability = "unavailable", idle_seconds = 0 })), { "close_break:canceled" }, "lock cancels before credit")
    eq(d:status(snap({ availability = "unavailable" })).today.completed.eye, 0, "no completion when unavailable")
    eq(d:status(snap({ availability = "unavailable" })).pending.reason, "unavailable", "pending unavailable")

    d = start_auto()
    sig_eq(d:tick(10, snap({ idle_seconds = 9, agent_grace_active = true })), { "close_break:completed" }, "agent grace does not cancel active break")
    eq(d:status().today.completed.eye, 1, "agent grace active break completes")

    d = start_auto()
    sig_eq(d:dispatch({ kind = "pause" }), { "close_break:canceled" }, "pause cancels active")
    d = start_auto()
    sig_eq(d:dispatch({ kind = "presenting", on = true }), { "close_break:canceled" }, "presenting cancels active")
    d = start_auto()
    sig_eq(d:dispatch({ kind = "observe", on = true }), { "close_break:canceled" }, "observe cancels active")
    d = start_auto()
    sig_eq(d:dispatch({ kind = "display_failed" }), { "close_break:display_failed" }, "display_failed cancels active")

    -- Manual start while Presenting bypasses Presenting; newly arising call cancels.
    d = driver(base)
    sig_eq(d:dispatch({ kind = "presenting", on = true }), {}, "presenting on")
    local id = start_eye(d)
    sig_eq(d:tick(5, snap({ idle_seconds = 0 })), {}, "manual break survives presenting")
    eq(d:status().active_break.id, id, "still same active")
    eq(d:status().active_break.remaining, 5, "countdown advanced")
    sig_eq(d:tick(5, snap({ idle_seconds = 0, call_active = true })), { "close_break:canceled" }, "new call cancels manual break")

    -- Manual start while call is already active bypasses call and completes.
    d = driver(base)
    local call_snap = snap({ idle_seconds = 0, call_active = true })
    start_eye(d, call_snap)
    sig_eq(d:tick(10, call_snap), { "close_break:completed" }, "bypassed call does not self-cancel")
    eq(d:status(call_snap).today.completed.eye, 1, "manual break completed")

    -- Presenting present at creation, off then on again cancels.
    d = driver(base)
    sig_eq(d:dispatch({ kind = "presenting", on = true }), {}, "presenting on")
    start_eye(d)
    sig_eq(d:dispatch({ kind = "presenting", on = false }), {}, "presenting off keeps active")
    sig_eq(d:dispatch({ kind = "presenting", on = true }), { "close_break:canceled" }, "presenting re-armed cancels manual break")

    -- Manual start while Paused bypasses Pause and runs/completes; Pause remains.
    d = driver(base)
    sig_eq(d:dispatch({ kind = "pause" }), {}, "pause")
    start_eye(d)
    sig_eq(d:tick(5, snap({ idle_seconds = 0 })), {}, "paused manual break mid-way")
    sig_eq(d:tick(5, snap({ idle_seconds = 0 })), { "close_break:completed" }, "paused manual break completes")
    eq(d:status().paused, true, "still paused")
    eq(d:status().today.completed.eye, 1, "completed count")
end)

test("manual start replaces active break and advances prompt rotation", function()
    local c = C({ thresholds = { eye = 1000, stretch = 1000, long = 1000 } })
    local d = driver(c)
    local a = d:dispatch({ kind = "start", break_type = "eye" })
    sig_eq(a, { "show_break:eye" }, "first eye")
    eq(show_action(a).text, c.prompts.eye[1], "eye prompt 1")
    local id1 = d:status().active_break.id
    a = d:dispatch({ kind = "start", break_type = "stretch" })
    sig_eq(a, { "close_break:replaced", "show_break:stretch" }, "replace with stretch")
    eq(show_action(a).text, c.prompts.stretch[1], "stretch prompt 1")
    local id2 = d:status().active_break.id
    assert(id2 ~= id1, "new id")
    sig_eq(d:dispatch({ kind = "postpone", break_id = id1 }), {}, "old id ignored")
    a = d:dispatch({ kind = "start", break_type = "eye" })
    sig_eq(a, { "close_break:replaced", "show_break:eye" }, "replace again")
    eq(show_action(a).text, c.prompts.eye[2], "eye prompt 2")
    a = d:dispatch({ kind = "start", break_type = "eye" })
    eq(show_action(a).text, c.prompts.eye[3], "eye prompt 3")
    a = d:dispatch({ kind = "start", break_type = "eye" })
    eq(show_action(a).text, c.prompts.eye[1], "eye prompt wraps")
    a = d:dispatch({ kind = "start", break_type = "stretch" })
    eq(show_action(a).text, c.prompts.stretch[2], "stretch rotation independent")
    a = d:dispatch({ kind = "start", break_type = "long" })
    eq(show_action(a).text, c.prompts.long[1], "long rotation independent")
end)

test("observe mode suppresses automatic and manual breaks without deferred seconds", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 }, observe = true })
    local d = driver(c)
    d:expose(10)
    sig_eq(d:tick(5, snap({ idle_seconds = 8, call_active = true })), {}, "no start in observe during call")
    local st = d:status(snap({ idle_seconds = 8, call_active = true }))
    eq(st.observe, true, "observe true")
    eq(st.active_break, nil, "no active break")
    eq(st.pending.reason, "call", "underlying call reason exposed while observing")
    eq(st.today.deferred.call, 0, "no deferred stats in observe")
    eq(st.today.deferred.typing, 0, "no deferred typing in observe")
    sig_eq(d:tick(5, snap({ idle_seconds = 13 })), {}, "no start when would be ready in observe")
    st = d:status(snap({ idle_seconds = 13 }))
    eq(st.pending.reason, "ready", "underlying ready reason exposed while observing")
    eq(st.today.deferred.call, 0, "still no deferred call in observe")
    sig_eq(d:dispatch({ kind = "start", break_type = "eye" }, snap({ idle_seconds = 8 })), {}, "manual start ignored in observe")
    sig_eq(d:dispatch({ kind = "observe", on = false }), {}, "session override off")
    eq(d:status(snap({ idle_seconds = 8 })).observe, false, "observe off")
    sig_eq(d:tick(5, snap({ idle_seconds = 14 })), { "show_break:eye" }, "auto start after observe off")
end)

test("pause freezes accounting and presenting expires and rolls over", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local d = driver(c)
    d:expose(10)
    sig_eq(d:dispatch({ kind = "pause" }), {}, "pause")
    sig_eq(d:tick(5, snap({ idle_seconds = 0 })), {}, "paused no start")
    local st = d:status(snap({ idle_seconds = 0 }))
    eq(st.counters.eye, 10, "paused exposure frozen")
    eq(st.today.exposure, 10, "paused day exposure frozen")
    eq(st.today.paused_seconds, 5, "paused seconds tracked")
    eq(st.today.deferred.typing, 0, "paused not deferred")
    eq(st.pending.reason, "pause", "pending pause")
    sig_eq(d:dispatch({ kind = "resume" }), {}, "resume")
    sig_eq(d:tick(5, snap({ idle_seconds = 0 })), {}, "resumed typing")
    eq(d:status().counters.eye, 15, "resumed exposure accumulates")

    local c2 = C({ thresholds = { eye = 100000, stretch = 100000, long = 100000 } })
    d = driver(c2)
    sig_eq(d:dispatch({ kind = "presenting", on = true }), {}, "presenting on")
    st = d:status(snap({ idle_seconds = 200 }))
    eq(st.presenting, true, "presenting true")
    sig_eq(d:tick(5, snap({ idle_seconds = 200 })), {}, "no breaks")
    eq(d:status(snap({ idle_seconds = 200 })).today.exposure, 5, "presenting explains idle")
    sig_eq(d:tick(14390, snap({ idle_seconds = 200 })), {}, "still presenting before expiry")
    eq(d:status(snap({ idle_seconds = 200 })).presenting, true, "still presenting")
    eq(d:status(snap({ idle_seconds = 200 })).today.exposure, 14395, "explained idle accumulates")
    sig_eq(d:tick(10, snap({ idle_seconds = 200 })), {}, "expiry tick")
    st = d:status(snap({ idle_seconds = 200 }))
    eq(st.presenting, false, "expired")
    eq(st.today.exposure, 14395, "expired presenting no longer explains idle")

    d = driver(c2)
    sig_eq(d:dispatch({ kind = "presenting", on = true }), {}, "presenting on for rollover")
    local cx = ctx(5, 5, snap({ idle_seconds = 0 }), d.w + 5, "2026-12-23")
    scheduler.tick(d.s, d.c, cx)
    eq(d:status().presenting, false, "date rollover clears presenting")
end)

test("deferred seconds attribute once by priority and exclude non-deferral states", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local d = driver(c)
    d:expose(10)
    sig_eq(d:dispatch({ kind = "presenting", on = true }), {}, "presenting on")
    sig_eq(d:tick(5, snap({ idle_seconds = 8, call_active = true, protected_fullscreen = true, agent_grace_active = true })), {}, "call holds")
    local defer = d:status().today.deferred
    eq(defer.call, 5, "call wins")
    eq(defer.presenting, 0, "presenting not double counted")
    sig_eq(d:tick(5, snap({ idle_seconds = 13, protected_fullscreen = true, agent_grace_active = true })), {}, "presenting holds")
    defer = d:status().today.deferred
    eq(defer.call, 5, "call unchanged")
    eq(defer.presenting, 5, "presenting next")
    eq(defer.fullscreen, 0, "fullscreen not double counted")
    sig_eq(d:dispatch({ kind = "presenting", on = false }), {}, "presenting off")
    sig_eq(d:tick(5, snap({ idle_seconds = 18, protected_fullscreen = true, agent_grace_active = true })), {}, "fullscreen holds")
    defer = d:status().today.deferred
    eq(defer.fullscreen, 5, "fullscreen next")
    eq(defer.agent, 0, "agent not double counted")
    sig_eq(d:tick(5, snap({ idle_seconds = 23, agent_grace_active = true })), {}, "agent holds")
    defer = d:status().today.deferred
    eq(defer.agent, 5, "agent next")
    eq(defer.typing, 0, "typing not double counted")
    sig_eq(d:tick(5, snap({ idle_seconds = 2 })), {}, "typing holds")
    defer = d:status().today.deferred
    eq(defer.typing, 5, "typing last")
    eq(defer.call, 5, "call final")
    eq(defer.presenting, 5, "presenting final")
    eq(defer.fullscreen, 5, "fullscreen final")
    eq(defer.agent, 5, "agent final")

    sig_eq(d:tick(5, snap({ idle_seconds = 125 })), {}, "idle freeze holds")
    eq(d:status().today.deferred.typing, 5, "idle freeze not deferred")
    sig_eq(d:tick(5, snap({ availability = "unavailable", idle_seconds = 125 })), {}, "unavailable holds")
    sig_eq(d:tick(5, snap({ availability = "available", idle_seconds = 130 })), {}, "available idle holds")
    eq(d:status().today.deferred.typing, 5, "unavailable/return idle not deferred")
    sig_eq(d:dispatch({ kind = "pause" }), {}, "pause")
    sig_eq(d:tick(5, snap({ idle_seconds = 135 })), {}, "paused holds")
    eq(d:status().today.deferred.typing, 5, "paused not deferred")
    eq(d:status().today.paused_seconds, 5, "paused seconds tracked")
    sig_eq(d:dispatch({ kind = "resume" }), {}, "resume")
    sig_eq(d:dispatch({ kind = "postpone" }), {}, "menu postpone from idle")
    eq(d:status().today.postpones, 1, "postpone counted")
    sig_eq(d:tick(5, snap({ idle_seconds = 140 })), {}, "snoozed holds")
    eq(d:status().today.deferred.typing, 5, "snoozed not deferred")
    eq(d:status().today.snooze_seconds, 5, "snooze seconds tracked")

    local d2 = driver(c)
    d2:expose(10)
    sig_eq(d2:dispatch({ kind = "observe", on = true }), {}, "observe on")
    sig_eq(d2:tick(5, snap({ idle_seconds = 8 })), {}, "observe holds")
    eq(d2:status().today.deferred.typing, 0, "observe not deferred")
    eq(d2:status().today.deferred.call, 0, "observe no call deferred")
end)

test("pause and unknown availability invalidate the clean-idle candidate", function()
    local c = C()
    local d = driver(c)
    d:tick(5, snap({ idle_seconds = 0 }))
    for i = 1, 12 do d:tick(5, snap({ idle_seconds = i * 5 })) end
    sig_eq(d:dispatch({ kind = "pause" }), {}, "pause mid idle")
    sig_eq(d:dispatch({ kind = "resume" }), {}, "resume still idle")
    for i = 13, 73 do d:tick(5, snap({ idle_seconds = i * 5 })) end
    sig_eq(d:tick(0, snap({ idle_seconds = 0 })), {}, "return input")
    eq(d:status().today.natural, 0, "pause invalidates idle candidate")
    d:tick(5, snap({ idle_seconds = 0 }))
    for i = 1, 61 do d:tick(5, snap({ idle_seconds = i * 5 })) end
    d:tick(0, snap({ idle_seconds = 0 }))
    eq(d:status().today.natural, 1, "fresh clean idle works after pause")

    local d2 = driver(c)
    d2:tick(5, snap({ idle_seconds = 0 }))
    for i = 1, 12 do d2:tick(5, snap({ idle_seconds = i * 5 })) end
    d2:tick(5, snap({ availability = "unknown", idle_seconds = 60 }))
    for i = 13, 73 do d2:tick(5, snap({ idle_seconds = i * 5 })) end
    d2:tick(0, snap({ idle_seconds = 0 }))
    eq(d2:status().today.natural, 0, "unknown availability invalidates idle candidate")
end)

test("restore sanitises state, clears transients, clamps expiries, and ignores reload gaps", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    s.counters = { eye = 12, stretch = 34, long = 56 }
    s.day.date = DATE
    s.day.exposure = 42
    s.day.completed.eye = 2
    s.day.natural = 1
    s.control.paused = true
    s.control.snooze_until = 5000
    s.control.presenting_until = 20000
    s.control.observe_override = true
    s.rotation = { eye = 1, stretch = 2, long = 0 }
    s.active_break = { id = 9, break_type = "eye", deadline_mono = 5000, bypassed = { call = false } }
    s.idle = { have_input = true, candidate = 200, tainted = false, resting = false, prev_idle = 200 }
    s.away = { active = true, started_wall = 900 }
    s.history = {}
    for i = 1, 20 do
        local d = string.format("2026-11-%02d", i)
        s.history[d] = { date = d, exposure = i, completed = { eye = 0, stretch = 0, long = 0 }, natural = 0, manual_rest = 0, postpones = 0, snooze_seconds = 0, paused_seconds = 0, deferred = { call = 0, presenting = 0, fullscreen = 0, agent = 0, typing = 0 } }
    end
    local saved = hs.json.decode(hs.json.encode(s))
    local r = scheduler.restore(c, saved, ctx(0, 0, snap(), 1000, DATE))
    eq(r.counters.eye, 12, "counters preserved eye")
    eq(r.counters.stretch, 34, "counters preserved stretch")
    eq(r.counters.long, 56, "counters preserved long")
    eq(r.control.paused, true, "paused preserved")
    eq(r.rotation.eye, 1, "rotation preserved eye")
    eq(r.rotation.stretch, 2, "rotation preserved stretch")
    eq(r.active_break, nil, "active break cleared")
    eq(r.away.active, false, "away cleared")
    eq(r.idle.have_input, false, "idle tracking reset")
    eq(r.control.observe_override, nil, "observe override cleared")
    eq(r.control.snooze_until, 1300, "snooze clamped to wall+max")
    eq(r.control.presenting_until, 15400, "presenting clamped to wall+max")
    local st = scheduler.status(r, c, ctx(0, 0, snap(), 1299, DATE))
    eq(st.snoozed, true, "clamped snooze active before expiry")
    eq(st.presenting, true, "clamped presenting active before expiry")
    eq(st.observe, false, "observe override cleared in status")
    eq(st.paused, true, "status paused")
    st = scheduler.status(r, c, ctx(0, 0, snap(), 1300, DATE))
    eq(st.snoozed, false, "snooze expired at clamped expiry")
    eq(st.presenting, true, "presenting still active at snooze expiry")
    eq(scheduler.status(r, c, ctx(0, 0, snap(), 15400, DATE)).presenting, false, "presenting expired at clamped expiry")

    local count_hist = 0
    for _ in pairs(r.history) do count_hist = count_hist + 1 end
    eq(count_hist, 14, "history pruned to retain_days")
    eq(r.history["2026-11-01"], nil, "oldest pruned")
    assert(r.history["2026-11-20"] ~= nil, "newest kept")

    local saved_past = deepcopy(saved)
    saved_past.control.snooze_until = 900
    saved_past.control.presenting_until = 900
    local rp = scheduler.restore(c, saved_past, ctx(0, 0, snap(), 1000, DATE))
    eq(rp.control.snooze_until, 0, "past snooze cleared")
    eq(rp.control.presenting_until, 0, "past presenting cleared")

    local saved_old = deepcopy(saved)
    saved_old.day.date = "2026-12-21"
    saved_old.day.exposure = 42
    local ro = scheduler.restore(c, saved_old, ctx(0, 0, snap(), 1000, DATE))
    eq(ro.day.date, DATE, "restore rolls to current day")
    eq(ro.day.exposure, 0, "new day starts at zero")
    eq(ro.history["2026-12-21"].exposure, 42, "previous saved day moved to history")
    eq(ro.counters.eye, 12, "counters preserved across rollover")
    eq(ro.control.presenting_until, 0, "presenting cleared at date rollover on restore")
    local saved_frac = deepcopy(saved)
    saved_frac.counters.eye = 12.5
    local rf = scheduler.restore(c, saved_frac, ctx(0, 0, snap(), 1000, DATE))
    eq(rf.counters.eye, 12.5, "fractional exposure counter preserved on restore")

    local fr = scheduler.restore(c, nil, ctx(0, 0, snap(), 1000, DATE))
    eq(fr.counters.eye, 0, "nil saved gives fresh")
    eq(scheduler.restore(c, { version = 99 }, ctx(0, 0, snap(), 1000, DATE)).counters.eye, 0, "unknown version fresh")
    eq(scheduler.restore(c, "garbage", ctx(0, 0, snap(), 1000, DATE)).counters.eye, 0, "corrupt saved fresh")

    -- Reload gap: saved counters 50, restore one hour later, next 5 s tick adds only 5 s.
    local gap = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    gap.counters = { eye = 50, stretch = 50, long = 50 }
    gap.day.exposure = 50
    local saved_gap = hs.json.decode(hs.json.encode(gap))
    local rg = scheduler.restore(c, saved_gap, ctx(100, 0, snap(), 4600, DATE))
    tick(rg, c, 105, 5, snap({ idle_seconds = 0 }), 4605, DATE)
    local stg = scheduler.status(rg, c, ctx(105, 0, snap(), 4605, DATE))
    eq(stg.counters.eye, 55, "gap adds no exposure; only 5 s tick")
    eq(stg.today.exposure, 55, "gap adds no day exposure")
    eq(stg.today.natural, 0, "gap gives no rest credit")
end)

test("explicit break-id postpone is ignored when the break is already gone", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local function start_auto()
        local d = driver(c)
        d:expose(10)
        sig_eq(d:tick(5, snap({ idle_seconds = 8 })), { "show_break:eye" }, "auto start")
        return d, d:status(snap({ idle_seconds = 8 })).active_break.id
    end
    local d, id = start_auto()
    sig_eq(d:dispatch({ kind = "postpone", break_id = id }), { "close_break:postponed" }, "first postpone")
    local snz, postpones = d.s.control.snooze_until, d:status().today.postpones
    sig_eq(d:dispatch({ kind = "postpone", break_id = id }), {}, "stale postpone no action")
    eq(d.s.control.snooze_until, snz, "stale postpone does not extend snooze")
    eq(d:status().today.postpones, postpones, "stale postpone not counted")

    local d2, id2 = start_auto()
    sig_eq(d2:tick(10, snap({ idle_seconds = 9 })), { "close_break:completed" }, "completes")
    sig_eq(d2:dispatch({ kind = "postpone", break_id = id2 }), {}, "postpone after completion ignored")
    eq(d2:status().today.postpones, 0, "completion stale postpone not counted")

    local d3, id3 = start_auto()
    sig_eq(d3:tick(10, snap({ idle_seconds = 9, call_active = true })), { "close_break:canceled" }, "canceled")
    sig_eq(d3:dispatch({ kind = "postpone", break_id = id3 }), {}, "postpone after cancel ignored")
    eq(d3:status().today.postpones, 0, "canceled stale postpone not counted")
end)

test("deferred stats do not accrue while exposure is frozen under ordinary idle", function()
    local c = C({ thresholds = { eye = 10, stretch = 1000, long = 2000 }, durations = { eye = 10, stretch = 20, long = 30 } })
    local d = driver(c)
    d:expose(10)
    sig_eq(d:tick(5, snap({ idle_seconds = 200, protected_fullscreen = true })), {}, "fullscreen high idle")
    eq(d:status().today.deferred.fullscreen, 0, "fullscreen not deferred during idle freeze")
    sig_eq(d:tick(5, snap({ idle_seconds = 205, agent_grace_active = true })), {}, "agent high idle")
    eq(d:status().today.deferred.agent, 0, "agent not deferred during idle freeze")
    sig_eq(d:tick(5, snap({ idle_seconds = 210, call_active = true, protected_fullscreen = true, agent_grace_active = true })), {}, "call high idle")
    eq(d:status().today.deferred.call, 5, "call deferred when it explains idle")
    sig_eq(d:tick(5, snap({ idle_seconds = 215, passive_assertion = true, protected_fullscreen = true })), {}, "passive fullscreen high idle")
    eq(d:status().today.deferred.fullscreen, 5, "fullscreen deferred when passive explains idle")
    sig_eq(d:tick(5, snap({ idle_seconds = 20, passive_assertion = true, protected_fullscreen = true })), {}, "low idle fullscreen")
    eq(d:status().today.deferred.fullscreen, 10, "fullscreen deferred at low idle")
    sig_eq(d:tick(5, snap({ idle_seconds = 25, agent_grace_active = true })), {}, "low idle agent")
    eq(d:status().today.deferred.agent, 5, "agent deferred at low idle")
    local t = d:status().today.deferred
    eq(t.call, 5, "call total")
    eq(t.fullscreen, 10, "fullscreen total")
    eq(t.agent, 5, "agent total")
end)

test("active snooze and presenting expire or clamp after backward wall-clock jumps", function()
    local c = C({ thresholds = { eye = 1000, stretch = 1000, long = 1000 } })
    local s = scheduler.new(c, ctx(0, 0, snap(), 100000, DATE))
    local a = scheduler.dispatch(s, c, ctx(0, 0, snap(), 100000, DATE), { kind = "postpone" })
    eq(#a, 0, "menu postpone no break action")
    eq(s.control.snooze_until, 100300, "snooze absolute expiry")
    scheduler.tick(s, c, ctx(10, 0, snap(), 90000, DATE))
    eq(s.control.snooze_until, 90300, "snooze clamped after backward jump")
    eq(scheduler.status(s, c, ctx(10, 0, snap(), 90299, DATE)).snoozed, true, "snoozed before clamped expiry")
    eq(scheduler.status(s, c, ctx(10, 0, snap(), 90300, DATE)).snoozed, false, "expired at clamped expiry")
    scheduler.tick(s, c, ctx(20, 0, snap(), 1000000, DATE))
    eq(s.control.snooze_until, 0, "forward jump clears snooze")

    local s2 = scheduler.new(c, ctx(0, 0, snap(), 100000, DATE))
    scheduler.dispatch(s2, c, ctx(0, 0, snap(), 100000, DATE), { kind = "presenting", on = true })
    eq(s2.control.presenting_until, 114400, "presenting absolute expiry")
    scheduler.tick(s2, c, ctx(10, 0, snap(), 90000, DATE))
    eq(s2.control.presenting_until, 104400, "presenting clamped after backward jump")
    eq(scheduler.status(s2, c, ctx(10, 0, snap(), 104399, DATE)).presenting, true, "presenting before clamped expiry")
    eq(scheduler.status(s2, c, ctx(10, 0, snap(), 104400, DATE)).presenting, false, "presenting expired at clamped expiry")
    scheduler.tick(s2, c, ctx(20, 0, snap(), 2000000, DATE))
    eq(s2.control.presenting_until, 0, "forward jump clears presenting")
end)

test("confirmed away ignores negative and absurd wall-clock deltas", function()
    local c = C()
    local s = scheduler.new(c, ctx(0, 0, snap(), 20000, DATE))
    tick(s, c, 5, 5, snap({ idle_seconds = 0 }), 20000, DATE)
    tick(s, c, 10, 5, snap({ availability = "unavailable" }), 20005, DATE)
    tick(s, c, 15, 5, snap({ idle_seconds = 0 }), 10000, DATE)
    local st = status(s, c)
    eq(st.today.natural, 0, "negative away delta earns no credit")
    eq(st.counters.eye, 10, "negative away keeps counters plus return tick")

    local s2 = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s2, c, 5, 5, snap({ idle_seconds = 0 }), 1005, DATE)
    tick(s2, c, 10, 5, snap({ availability = "unavailable" }), 1010, DATE)
    tick(s2, c, 15, 5, snap({ idle_seconds = 0 }), 1010 + 31 * 86400, DATE)
    st = status(s2, c)
    eq(st.today.natural, 0, "absurd away delta earns no credit")
    eq(st.counters.eye, 10, "absurd away keeps counters plus return tick")
end)

test("clean idle rest rejects repeated low idle and slow-growing idle samples", function()
    local c = C()
    local function run_idle_gen(idle_fn)
        local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
        local m, w = 0, 1000
        local function t(dt, sn)
            m = m + dt
            w = w + dt
            return tick(s, c, m, dt, sn, w, DATE)
        end
        t(5, snap({ idle_seconds = 0 }))
        for i = 1, 70 do t(5, snap({ idle_seconds = idle_fn(i) })) end
        t(0, snap({ idle_seconds = 0 }))
        return s
    end
    local constant = run_idle_gen(function() return 2.15 end)
    eq(status(constant, c).today.natural, 0, "constant low idle never credits rest")
    assert(status(constant, c).counters.eye > 0, "constant low idle keeps counters")
    local slow = run_idle_gen(function(i) return 2 + i * 3 end)
    eq(status(slow, c).today.natural, 0, "slow-growing idle never credits rest")
    assert(status(slow, c).counters.eye > 0, "slow-growing idle keeps counters")
end)

test("Pause prevents confirmed-away rest credit and resume while away starts fresh", function()
    local c = C({ thresholds = { eye = 1000, stretch = 1000, long = 1000 } })
    -- Pause before confirmed away
    local s = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s, c, 5, 5, snap({ idle_seconds = 0 }), 1005, DATE)
    scheduler.dispatch(s, c, ctx(5, 0, snap(), 1005, DATE), { kind = "pause" })
    tick(s, c, 10, 5, snap({ availability = "unavailable" }), 1010, DATE)
    tick(s, c, 310, 0, snap({ availability = "unavailable" }), 1310, DATE)
    tick(s, c, 315, 5, snap({ idle_seconds = 0 }), 1315, DATE)
    local st = status(s, c)
    eq(st.today.natural, 0, "paused away earns no natural rest (pause before away)")
    eq(st.counters.eye, 5, "paused away does not reset counters")
    eq(st.paused, true, "still paused")

    -- Pause during confirmed away
    local s2 = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s2, c, 5, 5, snap({ idle_seconds = 0 }), 1005, DATE)
    tick(s2, c, 10, 5, snap({ availability = "unavailable" }), 1010, DATE)
    scheduler.dispatch(s2, c, ctx(10, 0, snap({ availability = "unavailable" }), 1015, DATE), { kind = "pause" })
    tick(s2, c, 15, 5, snap({ idle_seconds = 0 }), 1320, DATE)
    st = status(s2, c)
    eq(st.today.natural, 0, "paused away earns no natural rest (pause during away)")
    eq(st.counters.eye, 5, "pause during away clears away credit")

    -- Resume while still unavailable starts a fresh away interval from resume.
    local s3 = scheduler.new(c, ctx(0, 0, snap(), 1000, DATE))
    tick(s3, c, 5, 5, snap({ idle_seconds = 0 }), 1005, DATE)
    scheduler.dispatch(s3, c, ctx(5, 0, snap(), 1005, DATE), { kind = "pause" })
    tick(s3, c, 10, 5, snap({ availability = "unavailable" }), 1010, DATE)
    scheduler.dispatch(s3, c, ctx(10, 0, snap({ availability = "unavailable" }), 1100, DATE), { kind = "resume" })
    tick(s3, c, 15, 5, snap({ availability = "unavailable" }), 1105, DATE)
    tick(s3, c, 410, 5, snap({ idle_seconds = 0 }), 1410, DATE)
    st = status(s3, c)
    eq(st.today.natural, 1, "resume while unavailable counts away after resume")
    eq(st.counters.eye, 5, "away after resume resets then return tick counts exposure")
end)

test("restore tolerates structurally malformed version-1 state", function()
    local c = C()
    local saved = {
        version = 1,
        counters = 42,
        rotation = { eye = "bad", stretch = math.huge, long = -5 },
        next_break_id = "x",
        control = { paused = true, snooze_until = math.huge, presenting_until = "bad" },
        day = { date = DATE, exposure = math.huge, completed = true, natural = math.huge,
            manual_rest = "x", postpones = -3, deferred = 42 },
        history = {
            ["2026-12-21"] = { date = "2026-12-21", completed = true, deferred = 7 },
            ["2026-12-20"] = "not a table",
        },
    }
    local ok, r = pcall(scheduler.restore, c, saved, ctx(0, 0, snap(), 1000, DATE))
    assert(ok, "restore does not throw: " .. tostring(r))
    eq(r.counters.eye, 0, "malformed counters sanitize to zero")
    eq(r.rotation.eye, 0, "malformed rotation sanitize to zero")
    eq(r.rotation.stretch, 0, "infinite rotation sanitize to zero")
    eq(r.next_break_id, 0, "malformed next id sanitize to zero")
    eq(r.control.paused, true, "paused boolean preserved")
    eq(r.control.snooze_until, 0, "infinite snooze sanitizes to zero")
    eq(r.control.presenting_until, 0, "non-number presenting sanitizes to zero")
    eq(r.day.exposure, 0, "infinite day exposure sanitizes")
    eq(r.day.completed.eye, 0, "malformed completed sanitizes")
    eq(r.day.natural, 0, "infinite natural sanitizes")
    eq(r.day.manual_rest, 0, "malformed manual rest sanitizes")
    eq(r.day.deferred.call, 0, "malformed deferred sanitizes")
    local ok_json = pcall(hs.json.encode, r)
    assert(ok_json, "sanitized restored state is JSON-encodable")
end)

local function read_text(path)
    local f = assert(io.open(path, "rb"))
    local data = f:read("*a")
    f:close()
    return data
end

local function subset(got, want, label)
    for k, v in pairs(want) do
        local g = got[k]
        if type(v) == "table" then
            assert(type(g) == "table", label .. "." .. k .. " expected table")
            subset(g, v, label .. "." .. k)
        elseif g ~= v then
            error(label .. "." .. k .. ": expected " .. tostring(v) .. ", got " .. tostring(g), 2)
        end
    end
end

local fx = hs.json.decode(read_text(root .. "/tests/fixtures/breaks-scheduler-cases.json"))
eq(fx.version, 1, "fixture version")
assert(type(fx.cases) == "table" and #fx.cases >= 6, "fixture cases present")
for _, case in ipairs(fx.cases) do
    test("fixture: " .. case.name, function()
        local c = C(case.config or {})
        local start = case.start or {}
        local state = scheduler.new(c, ctx(start.mono or 0, 0, snap(), start.wall or 1000, start.date or DATE))
        local last_wall, last_date = start.wall or 1000, start.date or DATE
        for idx, step in ipairs(case.steps or {}) do
            local snapshot = snap(step.snapshot or {})
            local cx = ctx(step.mono or 0, step.dt or 0, snapshot, step.wall or last_wall, step.date or last_date)
            last_wall, last_date = cx.wall, cx.date
            local actions = {}
            if step.op == "tick" then
                actions = scheduler.tick(state, c, cx)
            elseif step.op == "dispatch" then
                actions = scheduler.dispatch(state, c, cx, step.event)
            elseif step.op == "restore" then
                local saved = hs.json.decode(hs.json.encode(state))
                state = scheduler.restore(c, saved, cx)
            else
                error("unknown fixture op: " .. tostring(step.op))
            end
            sig_eq(actions, step.expect_actions or {}, case.name .. " step " .. idx)
        end
        if case.expect then
            local st = scheduler.status(state, c, ctx(case.last_mono or 0, 0, snap(), last_wall, last_date))
            subset(st, case.expect, case.name)
        end
    end)
end

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " scheduler tests passed"
