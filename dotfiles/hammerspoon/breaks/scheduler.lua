-- Pure break-reminder scheduler: no hs.* calls, no filesystem/clock access.
-- All time values are injected through ctx; state is JSON-serialisable.
local M = {}

local TYPES = { "eye", "stretch", "long" }
local TYPE_PRIORITY = { "long", "stretch", "eye" }
local MAX_AWAY_CREDIT = 30 * 24 * 60 * 60

local function copy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copy(x) end
    return out
end

local function num(v, default)
    v = tonumber(v)
    if v == nil or v ~= v then return default or 0 end
    return v
end

local function nonneg(v)
    v = num(v, 0)
    if v < 0 then return 0 end
    return v
end

local function new_day(date)
    return {
        date = date or "1970-01-01",
        exposure = 0,
        completed = { eye = 0, stretch = 0, long = 0 },
        natural = 0,
        manual_rest = 0,
        postpones = 0,
        snooze_seconds = 0,
        paused_seconds = 0,
        deferred = { call = 0, presenting = 0, fullscreen = 0, agent = 0, typing = 0 },
    }
end

local function new_idle()
    return { have_input = false, candidate = 0, tainted = false, resting = false, prev_idle = nil }
end

local function new_state(date)
    return {
        version = 1,
        counters = { eye = 0, stretch = 0, long = 0 },
        control = { paused = false, presenting_until = 0, snooze_until = 0, observe_override = nil },
        active_break = nil,
        next_break_id = 0,
        rotation = { eye = 0, stretch = 0, long = 0 },
        day = new_day(date),
        history = {},
        idle = new_idle(),
        away = { active = false, started_wall = 0 },
    }
end

local function invalidate_idle(state)
    state.idle = new_idle()
end

local function roll_day(state, config, date, wall)
    if not date or date == "" or state.day.date == date then return end
    state.history[state.day.date] = copy(state.day)
    state.day = new_day(date)
    state.control.presenting_until = 0
    local dates = {}
    for d in pairs(state.history) do dates[#dates + 1] = d end
    table.sort(dates)
    local keep = math.max(1, math.floor(num(config.retain_days, 14)))
    while #dates > keep do
        state.history[dates[1]] = nil
        table.remove(dates, 1)
    end
end

local function expire_controls(state, wall)
    if state.control.presenting_until > 0 and wall >= state.control.presenting_until then
        state.control.presenting_until = 0
    end
    if state.control.snooze_until > 0 and wall >= state.control.snooze_until then
        state.control.snooze_until = 0
    end
end

local function effective_observe(state, config)
    if state.control.observe_override ~= nil then
        return state.control.observe_override == true
    end
    return config.observe == true
end

local function next_due(state, config)
    local best_type, best_remaining
    for _, kind in ipairs(TYPE_PRIORITY) do
        local threshold = num(config.thresholds and config.thresholds[kind], 0)
        local remaining = threshold - num(state.counters[kind], 0)
        if remaining < 0 then remaining = 0 end
        if best_remaining == nil or remaining < best_remaining then
            best_type, best_remaining = kind, remaining
        end
    end
    return best_type or "eye", best_remaining or 0
end

function M.new(config, ctx)
    ctx = ctx or {}
    return new_state(ctx.date)
end

-- Task 1 accounting core. Delivery/active-break handling is layered on in Task 2.
function M.tick(state, config, ctx)
    local actions = {}
    ctx = ctx or {}
    local snap = ctx.snapshot or {}
    local dt = nonneg(ctx.dt)
    local wall = num(ctx.wall, 0)
    local cfg_idle = config.idle or {}

    roll_day(state, config, ctx.date, wall)
    expire_controls(state, wall)

    local availability = snap.availability or "unknown"
    if availability ~= "available" then
        invalidate_idle(state)
        if availability == "unavailable" then
            if not state.away.active then
                state.away.active = true
                state.away.started_wall = wall
            end
        else
            state.away.active = false
            state.away.started_wall = 0
        end
        return actions
    end

    -- Return from a known-unavailable interval: credit once using wall time.
    if state.away.active then
        local away_seconds = wall - num(state.away.started_wall, wall)
        state.away.active = false
        state.away.started_wall = 0
        if away_seconds >= num(cfg_idle.away_eye, 30) and away_seconds <= MAX_AWAY_CREDIT then
            state.counters.eye = 0
            state.counters.stretch = 0
            state.day.natural = num(state.day.natural, 0) + 1
            if away_seconds >= num(cfg_idle.away_long, 300) then
                state.counters.long = 0
            end
        end
        invalidate_idle(state)
    end

    if state.control.paused then
        state.day.paused_seconds = num(state.day.paused_seconds, 0) + dt
        invalidate_idle(state)
        return actions
    elseif state.control.snooze_until > 0 and wall < state.control.snooze_until then
        state.day.snooze_seconds = num(state.day.snooze_seconds, 0) + dt
    end

    local idle_value = snap.idle_seconds
    local idle_num
    if type(idle_value) == "number" and idle_value == idle_value then
        idle_num = nonneg(idle_value)
    end
    local presenting_now = state.control.presenting_until > 0 and wall < state.control.presenting_until
    local prev_idle = state.idle.prev_idle
    local input_observed = false
    if idle_num ~= nil then
        input_observed = idle_num <= 1 or (type(prev_idle) == "number" and idle_num < prev_idle)
    end

    if idle_num == nil then
        -- Unknown idle: count exposure as if active, but restart idle-rest observation on next input.
        invalidate_idle(state)
    elseif input_observed then
        local idle_state = state.idle
        if idle_state.have_input and not idle_state.tainted
            and idle_state.candidate >= num(cfg_idle.clean_rest, 300) then
            state.counters.eye = 0
            state.counters.stretch = 0
            state.counters.long = 0
            state.day.natural = num(state.day.natural, 0) + 1
        end
        state.idle = {
            have_input = true,
            candidate = 0,
            tainted = false,
            resting = false,
            prev_idle = idle_num,
        }
    else
        -- Continuous numeric idle interval.
        if idle_num > 0 then
            local taint = snap.call_active or snap.protected_fullscreen or snap.passive_assertion
                or presenting_now or state.active_break ~= nil
            if taint then
                state.idle.tainted = true
            end
            if state.idle.have_input then
                state.idle.candidate = num(state.idle.candidate, 0) + dt
                if state.idle.candidate >= num(cfg_idle.clean_rest, 300) and not state.idle.tainted then
                    state.idle.resting = true
                elseif state.idle.tainted then
                    state.idle.resting = false
                end
            end
        end
        state.idle.prev_idle = idle_num
    end

    local eligible
    if idle_num == nil then
        eligible = true
    else
        eligible = idle_num < num(cfg_idle.reading_grace, 120)
            or snap.call_active == true
            or presenting_now
            or snap.passive_assertion == true
    end
    if eligible then
        state.counters.eye = num(state.counters.eye, 0) + dt
        state.counters.stretch = num(state.counters.stretch, 0) + dt
        state.counters.long = num(state.counters.long, 0) + dt
        state.day.exposure = num(state.day.exposure, 0) + dt
    end

    return actions
end

function M.status(state, config, ctx)
    ctx = ctx or {}
    local wall = num(ctx.wall, 0)
    local next_type, next_remaining = next_due(state, config)
    return {
        observe = effective_observe(state, config),
        paused = state.control.paused == true,
        presenting = state.control.presenting_until > 0 and wall < state.control.presenting_until,
        snoozed = state.control.snooze_until > 0 and wall < state.control.snooze_until,
        active_break = nil,
        pending = nil,
        next_type = next_type,
        next_remaining = next_remaining,
        counters = copy(state.counters),
        today = copy(state.day),
        history = copy(state.history),
    }
end

return M
