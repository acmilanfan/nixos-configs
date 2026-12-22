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
    t(5, snap({ idle_seconds = 5, call_active = true }))
    for _ = 1, 60 do t(5, snap({ idle_seconds = 305, call_active = true })) end
    eq(status(s, c).today.exposure, 305, "call exposure accumulates through idle")
    t(5, snap({ idle_seconds = 310 }))
    t(0, snap({ idle_seconds = 0 }))
    st = status(s, c)
    eq(st.today.natural, 0, "call-tainted idle does not reset")
    eq(st.counters.eye, 305, "call-tainted counters preserved")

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

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " scheduler tests passed"
