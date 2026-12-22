-- Pure break-reminder scheduler: no hs.* calls, no filesystem/clock access.
-- All time values are injected through ctx; state is JSON-serialisable.
local M = {}

local TYPES = { "eye", "stretch", "long" }
local TYPE_PRIORITY = { "long", "stretch", "eye" }
local DEFER_KEYS = { "call", "presenting", "fullscreen", "agent", "typing" }
local MAX_AWAY_CREDIT = 30 * 24 * 60 * 60
local IDLE_GROWTH_TOLERANCE = 1.5 -- covers HS1 2^30 ns truncation (~1.07 s)

local function copy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copy(x) end
    return out
end

local function num(v, default)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return default or 0 end
    return v
end

local function nonneg(v)
    v = num(v, 0)
    if v < 0 then return 0 end
    return v
end

local function finite_int(v)
    return math.floor(nonneg(v))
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

local function prune_history(state, config)
    local dates = {}
    for d in pairs(state.history) do dates[#dates + 1] = d end
    table.sort(dates)
    local keep = math.max(1, math.floor(num(config.retain_days, 14)))
    while #dates > keep do
        state.history[dates[1]] = nil
        table.remove(dates, 1)
    end
end

local function roll_day(state, config, date)
    if not date or date == "" or state.day.date == date then return end
    state.history[state.day.date] = copy(state.day)
    state.day = new_day(date)
    state.control.presenting_until = 0
    prune_history(state, config)
end

local function expire_controls(state, config, wall)
    local snooze_max = tonumber(config.snooze_seconds) or 300
    if snooze_max < 0 then snooze_max = 0 end
    local presenting_max = tonumber(config.presenting_max_seconds) or 14400
    if presenting_max < 0 then presenting_max = 0 end
    if state.control.presenting_until > wall + presenting_max then
        state.control.presenting_until = wall + presenting_max
    end
    if state.control.snooze_until > wall + snooze_max then
        state.control.snooze_until = wall + snooze_max
    end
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

local function presenting_now(state, wall)
    return state.control.presenting_until > 0 and wall < state.control.presenting_until
end

local function snooze_now(state, wall)
    return state.control.snooze_until > 0 and wall < state.control.snooze_until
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

local function due_type(state, config)
    for _, kind in ipairs(TYPE_PRIORITY) do
        local threshold = num(config.thresholds and config.thresholds[kind], 0)
        if num(state.counters[kind], 0) >= threshold then return kind end
    end
    return nil
end

local function pending_reason(state, config, ctx, due)
    local snap = ctx.snapshot or {}
    local wall = num(ctx.wall, 0)
    local cfg_idle = config.idle or {}
    if state.control.paused then return "pause" end
    if presenting_now(state, wall) then return "presenting" end
    if snooze_now(state, wall) then return "snooze" end
    if (snap.availability or "unknown") ~= "available" then return "unavailable" end
    if snap.call_active then return "call" end
    if snap.protected_fullscreen then return "fullscreen" end
    if snap.agent_grace_active then return "agent" end
    local idle_num
    if type(snap.idle_seconds) == "number" and snap.idle_seconds == snap.idle_seconds then
        idle_num = nonneg(snap.idle_seconds)
    end
    if idle_num == nil then return "idle" end
    local eligible = idle_num < num(cfg_idle.reading_grace, 120)
        or snap.passive_assertion == true
    if not eligible then return "idle" end
    if idle_num < num(cfg_idle.typing_lull, 8) then return "typing" end
    return "ready"
end

local function pending_info(state, config, ctx)
    if state.active_break then return nil end
    local due = due_type(state, config)
    if not due then return nil end
    return { break_type = due, reason = pending_reason(state, config, ctx, due) }
end

local function reset_counters_for(state, kind)
    if kind == "eye" then
        state.counters.eye = 0
    elseif kind == "stretch" then
        state.counters.eye = 0
        state.counters.stretch = 0
    elseif kind == "long" then
        state.counters.eye = 0
        state.counters.stretch = 0
        state.counters.long = 0
    end
end

local function prompt_for(state, config, kind)
    local prompts = config.prompts and config.prompts[kind]
    local text = "Take a " .. kind .. " break."
    if type(prompts) == "table" and #prompts > 0 then
        local idx = (num(state.rotation[kind], 0) % #prompts) + 1
        text = prompts[idx]
    end
    state.rotation[kind] = num(state.rotation[kind], 0) + 1
    return text
end

local function cancel_active(state, reason, actions)
    local ab = state.active_break
    if not ab then return end
    state.active_break = nil
    actions[#actions + 1] = { type = "close_break", break_id = ab.id, reason = reason }
end

local function start_break(state, config, ctx, kind, manual, actions)
    local snap = ctx.snapshot or {}
    local wall = num(ctx.wall, 0)
    local duration = nonneg(config.durations and config.durations[kind])
    local text = prompt_for(state, config, kind)
    state.next_break_id = num(state.next_break_id, 0) + 1
    local id = state.next_break_id
    local bypassed = { call = false, fullscreen = false, paused = false, presenting = false }
    if manual then
        bypassed.call = snap.call_active == true
        bypassed.fullscreen = snap.protected_fullscreen == true
        bypassed.paused = state.control.paused == true
        bypassed.presenting = presenting_now(state, wall)
    end
    state.active_break = {
        id = id,
        break_type = kind,
        text = text,
        duration = duration,
        deadline_mono = num(ctx.mono, 0) + duration,
        bypassed = bypassed,
    }
    actions[#actions + 1] = {
        type = "show_break",
        break_id = id,
        break_type = kind,
        text = text,
        remaining = duration,
    }
end

local function deferral_reason(state, config, ctx)
    local snap = ctx.snapshot or {}
    local wall = num(ctx.wall, 0)
    if (snap.availability or "unknown") ~= "available" then return nil end
    if state.control.paused or snooze_now(state, wall) or effective_observe(state, config) then
        return nil
    end
    local cfg_idle = config.idle or {}
    local idle_num
    if type(snap.idle_seconds) == "number" and snap.idle_seconds == snap.idle_seconds then
        idle_num = nonneg(snap.idle_seconds)
    end
    if idle_num == nil then return nil end
    -- Time frozen under ordinary idle is not deferred time.
    local eligible = idle_num < num(cfg_idle.reading_grace, 120)
        or snap.call_active == true
        or presenting_now(state, wall)
        or snap.passive_assertion == true
    if not eligible then return nil end
    if snap.call_active then return "call" end
    if presenting_now(state, wall) then return "presenting" end
    if snap.protected_fullscreen then return "fullscreen" end
    if snap.agent_grace_active then return "agent" end
    if idle_num < num(cfg_idle.typing_lull, 8) then return "typing" end
    return nil
end

local function update_idle_and_exposure(state, config, ctx, dt, wall)
    local snap = ctx.snapshot or {}
    local cfg_idle = config.idle or {}
    local idle_num
    if type(snap.idle_seconds) == "number" and snap.idle_seconds == snap.idle_seconds then
        idle_num = nonneg(snap.idle_seconds)
    end
    local presenting = presenting_now(state, wall)
    local prev_idle = state.idle.prev_idle
    local input_observed = false
    if idle_num ~= nil then
        if idle_num <= 1 then
            input_observed = true
        elseif type(prev_idle) == "number" then
            if idle_num < prev_idle then
                input_observed = true
            elseif dt > 0 and idle_num < prev_idle + dt - IDLE_GROWTH_TOLERANCE then
                -- HID idle grew far less than elapsed time: input occurred between samples.
                input_observed = true
            end
        end
    end

    if idle_num == nil then
        invalidate_idle(state)
    elseif input_observed then
        local ist = state.idle
        if ist.have_input and not ist.tainted
            and ist.candidate >= num(cfg_idle.clean_rest, 300) then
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
        if idle_num > 0 then
            local taint = snap.call_active or snap.protected_fullscreen or snap.passive_assertion
                or presenting or state.active_break ~= nil
            if taint then state.idle.tainted = true end
            if state.idle.have_input then
                local next_candidate = num(state.idle.candidate, 0) + dt
                if next_candidate > idle_num then next_candidate = idle_num end
                if next_candidate < 0 then next_candidate = 0 end
                state.idle.candidate = next_candidate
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
            or presenting
            or snap.passive_assertion == true
    end
    if eligible then
        state.counters.eye = num(state.counters.eye, 0) + dt
        state.counters.stretch = num(state.counters.stretch, 0) + dt
        state.counters.long = num(state.counters.long, 0) + dt
        state.day.exposure = num(state.day.exposure, 0) + dt
    end
end

function M.new(config, ctx)
    ctx = ctx or {}
    return new_state(ctx.date)
end

function M.tick(state, config, ctx)
    local actions = {}
    ctx = ctx or {}
    local snap = ctx.snapshot or {}
    local dt = nonneg(ctx.dt)
    local wall = num(ctx.wall, 0)
    local mono = num(ctx.mono, 0)
    local cfg_idle = config.idle or {}

    roll_day(state, config, ctx.date)
    expire_controls(state, config, wall)

    local availability = snap.availability or "unknown"
    if availability ~= "available" then
        if state.active_break then cancel_active(state, "canceled", actions) end
        invalidate_idle(state)
        if availability == "unavailable" then
            if state.control.paused then
                state.away.active = false
                state.away.started_wall = 0
            elseif not state.away.active then
                state.away.active = true
                state.away.started_wall = wall
            end
        else
            state.away.active = false
            state.away.started_wall = 0
        end
        return actions
    end

    if state.control.paused then
        state.away.active = false
        state.away.started_wall = 0
    elseif state.away.active then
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
    elseif snooze_now(state, wall) then
        state.day.snooze_seconds = num(state.day.snooze_seconds, 0) + dt
    end

    if state.active_break then
        local ab = state.active_break
        local bypassed = ab.bypassed or { call = false, fullscreen = false, paused = false, presenting = false }
        local presenting = presenting_now(state, wall)
        local function newly_active(key, active_now)
            if active_now then
                return not bypassed[key]
            end
            bypassed[key] = false
            return false
        end
        local cancel = effective_observe(state, config)
        if newly_active("call", snap.call_active == true) then cancel = true end
        if newly_active("fullscreen", snap.protected_fullscreen == true) then cancel = true end
        if newly_active("paused", state.control.paused == true) then cancel = true end
        if newly_active("presenting", presenting) then cancel = true end
        ab.bypassed = bypassed
        if cancel then
            cancel_active(state, "canceled", actions)
            invalidate_idle(state)
            return actions
        end
        if mono >= num(ab.deadline_mono, mono) then
            local kind = ab.break_type
            cancel_active(state, "completed", actions)
            reset_counters_for(state, kind)
            state.day.completed[kind] = num(state.day.completed[kind], 0) + 1
            invalidate_idle(state)
            return actions
        end
        invalidate_idle(state)
        return actions
    end

    if state.control.paused then
        invalidate_idle(state)
        return actions
    end

    local due_was = due_type(state, config)
    update_idle_and_exposure(state, config, ctx, dt, wall)
    local due = due_type(state, config)
    if due then
        local reason = pending_reason(state, config, ctx, due)
        local observing = effective_observe(state, config)
        if reason == "ready" and not observing then
            start_break(state, config, ctx, due, false, actions)
        elseif due_was and not observing then
            local d_reason = deferral_reason(state, config, ctx)
            if d_reason then
                state.day.deferred[d_reason] = num(state.day.deferred[d_reason], 0) + dt
            end
        end
    end
    return actions
end

function M.dispatch(state, config, ctx, event)
    local actions = {}
    ctx = ctx or {}
    event = event or {}
    local wall = num(ctx.wall, 0)
    local snap = ctx.snapshot or {}
    roll_day(state, config, ctx.date)
    expire_controls(state, config, wall)
    local kind = event.kind

    if kind == "postpone" then
        if event.break_id ~= nil
            and (not state.active_break or event.break_id ~= state.active_break.id) then
            return actions
        end
        if state.active_break then cancel_active(state, "postponed", actions) end
        state.control.snooze_until = wall + nonneg(config.snooze_seconds)
        state.day.postpones = num(state.day.postpones, 0) + 1
        return actions
    elseif kind == "rested" then
        if event.break_id ~= nil then
            if not state.active_break or event.break_id ~= state.active_break.id then return actions end
        end
        if state.active_break then cancel_active(state, "rested", actions) end
        state.counters.eye = 0
        state.counters.stretch = 0
        state.counters.long = 0
        state.control.snooze_until = 0
        state.day.manual_rest = num(state.day.manual_rest, 0) + 1
        invalidate_idle(state)
        return actions
    elseif kind == "start" then
        local break_type = event.break_type
        if break_type ~= "eye" and break_type ~= "stretch" and break_type ~= "long" then return actions end
        if effective_observe(state, config) then return actions end
        if (snap.availability or "unknown") ~= "available" then return actions end
        if state.active_break then cancel_active(state, "replaced", actions) end
        start_break(state, config, ctx, break_type, true, actions)
        return actions
    elseif kind == "presenting" then
        if event.on == true then
            state.control.presenting_until = wall + nonneg(config.presenting_max_seconds)
            if state.active_break then
                local b = state.active_break.bypassed or {}
                if not b.presenting then cancel_active(state, "canceled", actions) end
            end
        else
            state.control.presenting_until = 0
            if state.active_break and state.active_break.bypassed then
                state.active_break.bypassed.presenting = false
            end
        end
        return actions
    elseif kind == "pause" then
        state.control.paused = true
        invalidate_idle(state)
        state.away.active = false
        state.away.started_wall = 0
        if state.active_break then
            local b = state.active_break.bypassed or {}
            if not b.paused then cancel_active(state, "canceled", actions) end
        end
        return actions
    elseif kind == "resume" then
        state.control.paused = false
        if state.active_break and state.active_break.bypassed then
            state.active_break.bypassed.paused = false
        end
        if snap.availability == "unavailable" and not state.away.active then
            state.away.active = true
            state.away.started_wall = wall
        end
        return actions
    elseif kind == "observe" then
        local on = event.on == true
        state.control.observe_override = on
        if on and state.active_break then cancel_active(state, "canceled", actions) end
        return actions
    elseif kind == "display_failed" then
        if state.active_break then cancel_active(state, "display_failed", actions) end
        return actions
    end
    return actions
end

local function sanitize_day(src, fallback_date)
    local d = new_day(fallback_date)
    if type(src) ~= "table" then return d end
    if type(src.date) == "string" and src.date ~= "" then d.date = src.date end
    local completed = type(src.completed) == "table" and src.completed or {}
    local deferred = type(src.deferred) == "table" and src.deferred or {}
    d.exposure = nonneg(src.exposure)
    for _, kind in ipairs(TYPES) do
        d.completed[kind] = finite_int(completed[kind])
    end
    d.natural = finite_int(src.natural)
    d.manual_rest = finite_int(src.manual_rest)
    d.postpones = finite_int(src.postpones)
    d.snooze_seconds = nonneg(src.snooze_seconds)
    d.paused_seconds = nonneg(src.paused_seconds)
    for _, key in ipairs(DEFER_KEYS) do
        d.deferred[key] = nonneg(deferred[key])
    end
    return d
end

function M.restore(config, saved, ctx)
    ctx = ctx or {}
    local date = ctx.date or "1970-01-01"
    local s = new_state(date)
    if type(saved) ~= "table" or saved.version ~= 1 then return s end
    s.next_break_id = finite_int(saved.next_break_id)
    local saved_counters = type(saved.counters) == "table" and saved.counters or {}
    local saved_rotation = type(saved.rotation) == "table" and saved.rotation or {}
    for _, kind in ipairs(TYPES) do
        s.counters[kind] = finite_int(saved_counters[kind])
        s.rotation[kind] = finite_int(saved_rotation[kind])
    end
    if type(saved.control) == "table" then
        s.control.paused = saved.control.paused == true
        local wall = num(ctx.wall, 0)
        local su = nonneg(saved.control.snooze_until)
        if su > wall then
            s.control.snooze_until = math.min(su, wall + nonneg(config.snooze_seconds))
        end
        local pu = nonneg(saved.control.presenting_until)
        if pu > wall then
            s.control.presenting_until = math.min(pu, wall + nonneg(config.presenting_max_seconds))
        end
    end
    if type(saved.history) == "table" then
        for d, day in pairs(saved.history) do
            if type(d) == "string" then
                s.history[d] = sanitize_day(day, d)
            end
        end
    end
    if type(saved.day) == "table" then
        local saved_day = sanitize_day(saved.day, date)
        if saved_day.date ~= date then
            s.history[saved_day.date] = saved_day
            s.control.presenting_until = 0
        else
            s.day = saved_day
        end
    end
    prune_history(s, config)
    return s
end

function M.status(state, config, ctx)
    ctx = ctx or {}
    local wall = num(ctx.wall, 0)
    local mono = num(ctx.mono, 0)
    local next_type, next_remaining = next_due(state, config)
    local active = nil
    if state.active_break then
        local ab = state.active_break
        active = {
            id = ab.id,
            break_type = ab.break_type,
            remaining = math.max(0, num(ab.deadline_mono, mono) - mono),
        }
    end
    return {
        observe = effective_observe(state, config),
        paused = state.control.paused == true,
        presenting = presenting_now(state, wall),
        snoozed = snooze_now(state, wall),
        active_break = active,
        pending = pending_info(state, config, ctx),
        next_type = next_type,
        next_remaining = next_remaining,
        counters = copy(state.counters),
        today = copy(state.day),
        history = copy(state.history),
    }
end

return M
