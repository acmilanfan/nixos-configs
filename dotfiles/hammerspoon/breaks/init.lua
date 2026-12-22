-- Break reminder adapter: sensors, timers, persistence, and UI wiring.
-- All policy lives in breaks/scheduler.lua.
local M = {}

local IDLE_FACTOR = 1073741824 / 1000000000 -- HS1 HIDIdleTime is >> 30 (2^30 ns units)

local function normalize_idle(raw)
    if type(raw) ~= "number" or raw ~= raw or raw < 0 then return nil end
    return raw * IDLE_FACTOR
end

M._normalize_idle = normalize_idle

local function copy_table(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copy_table(x) end
    return out
end

local function log_error(prefix, err)
    if print then print("[breaks] " .. prefix .. ": " .. tostring(err)) end
end

function M.setup()
    local config = require("breaks.config")
    local scheduler = require("breaks.scheduler")
    local ui_module = require("breaks.ui")

    local state = nil
    local ui = nil
    local last_break_spec = nil
    local closed = false
    local flags = { system_asleep = false, display_asleep = false }
    local last_mono = nil
    local main_timer = nil
    local ui_timer = nil
    local ui_running = false
    local caffeinate_watcher = nil
    local screen_watcher = nil
    local ticks_since_save = 0
    local instance = {}

    local function clocks()
        local mono = 0
        local ok_m, m = pcall(function() return hs.timer.absoluteTime() / 1000000000 end)
        if ok_m and type(m) == "number" and m == m then mono = m end
        local wall = 0
        local ok_w, w = pcall(function() return hs.timer.secondsSinceEpoch() end)
        if ok_w and type(w) == "number" and w == w then wall = w end
        local ok_d, d = pcall(os.date, "%Y-%m-%d")
        local date = (ok_d and type(d) == "string") and d or "1970-01-01"
        return mono, wall, date
    end

    local function availability()
        if flags.system_asleep or flags.display_asleep then return "unavailable" end
        local ok, props = pcall(function() return hs.caffeinate.sessionProperties() end)
        if not ok or type(props) ~= "table" then return "unknown" end
        if props.CGSSessionScreenIsLocked == nil or props.kCGSSessionOnConsoleKey == nil then
            return "unknown"
        end
        local locked = props.CGSSessionScreenIsLocked == true
            or props.CGSSessionScreenIsLocked == 1
            or props.kCGSSessionOnConsoleKey == false
        if locked then return "unavailable" end
        return "available"
    end

    local function read_idle()
        local ok, raw = pcall(function() return hs.host.idleTime() end)
        if not ok then return nil end
        return normalize_idle(raw)
    end

    local function foreground_app()
        local ok, app = pcall(function() return hs.application.frontmostApplication() end)
        if not ok or not app then return nil, nil end
        local ok_b, bundle = pcall(function() return app:bundleID() end)
        if not ok_b then bundle = nil end
        local ok_p, pid = pcall(function() return app:pid() end)
        if not ok_p then pid = nil end
        return bundle, pid
    end

    local function call_active()
        local ok_cams, cams = pcall(function() return hs.camera.allCameras() end)
        if ok_cams and type(cams) == "table" then
            for _, cam in ipairs(cams) do
                local ok_i, in_use = pcall(function() return cam:isInUse() end)
                if ok_i and in_use == true then return true end
            end
        end
        local bundle = foreground_app()
        if bundle and type(config.call_apps) == "table" and config.call_apps[bundle] == true then
            return true
        end
        return false
    end

    local function assertion_prevents_display(entry)
        if type(entry) ~= "table" then return false end
        for _, key in ipairs({ "AssertType", "AssertName" }) do
            local v = entry[key]
            if type(v) == "string" then
                local lower = v:lower()
                if lower:find("displaysleep", 1, true) or lower:find("nodisplaysleep", 1, true) then
                    return true
                end
            end
        end
        return false
    end

    local function passive_assertion()
        local _, pid = foreground_app()
        if pid == nil then return false end
        local ok_self, own_pid = pcall(function() return hs.processInfo.processID end)
        if ok_self and own_pid ~= nil and own_pid == pid then return false end
        local ok, assertions = pcall(function() return hs.caffeinate.currentAssertions() end)
        if not ok or type(assertions) ~= "table" then return false end
        local list = assertions[pid] or assertions[tostring(pid)]
        if type(list) ~= "table" then return false end
        for _, entry in pairs(list) do
            if type(entry) == "table" then
                if entry.AssertType ~= nil or entry.AssertName ~= nil then
                    if assertion_prevents_display(entry) then return true end
                else
                    for _, sub in pairs(entry) do
                        if assertion_prevents_display(sub) then return true end
                    end
                end
            end
        end
        return false
    end

    local function build_snapshot()
        return {
            availability = availability(),
            idle_seconds = read_idle(),
            call_active = call_active(),
            protected_fullscreen = false,
            passive_assertion = passive_assertion(),
            agent_grace_active = false,
        }
    end

    local function current_ctx(dt)
        local mono, wall, date = clocks()
        return {
            mono = mono,
            wall = wall,
            date = date,
            dt = dt or 0,
            snapshot = build_snapshot(),
        }
    end

    local function load_state(ctx)
        local saved = nil
        if config.state_path and config.state_path ~= "" then
            local ok_open, file = pcall(io.open, config.state_path, "rb")
            if ok_open and file then
                local ok_read, data = pcall(function() return file:read("*a") end)
                pcall(function() file:close() end)
                if ok_read and type(data) == "string" and data ~= "" then
                    local ok_decode, decoded = pcall(function() return hs.json.decode(data) end)
                    if ok_decode then
                        saved = decoded
                    else
                        log_error("state decode failed", decoded)
                    end
                end
            end
        end
        if saved ~= nil then
            return scheduler.restore(config, saved, ctx)
        end
        return scheduler.new(config, ctx)
    end

    local function save_state()
        if not state or not config.state_path or config.state_path == "" then return false end
        local ok, err = pcall(function()
            local encoded = hs.json.encode(state)
            local tmp = config.state_path .. ".tmp"
            local file = assert(io.open(tmp, "wb"))
            local written = file:write(encoded)
            file:close()
            if not written then error("state write failed") end
            local renamed, rename_err = os.rename(tmp, config.state_path)
            if not renamed then
                os.remove(tmp)
                error(rename_err or "state rename failed")
            end
        end)
        if not ok then
            log_error("state save failed", err)
            return false
        end
        return true
    end

    local function set_ui_timer(running)
        if not ui_timer then return end
        if running and not ui_running then
            pcall(ui_timer.start, ui_timer)
            ui_running = true
        elseif not running and ui_running then
            pcall(ui_timer.stop, ui_timer)
            ui_running = false
        end
    end

    local apply_actions -- forward declaration

    local function refresh_ui(ctx)
        if not state then return nil end
        local ok, status = pcall(scheduler.status, state, config, ctx)
        if not ok or type(status) ~= "table" then
            log_error("status failed", status)
            return nil
        end
        if type(status.active_break) == "table" then
            if last_break_spec then
                last_break_spec.remaining = status.active_break.remaining
            end
            set_ui_timer(true)
            if ui then pcall(ui.update_countdown, ui, status.active_break.remaining) end
        else
            set_ui_timer(false)
        end
        local ok_fmt, indicator = pcall(ui_module.format_indicator, status, config)
        if ok_fmt and type(indicator) == "table" and ui then
            pcall(ui.update_indicator, ui, indicator)
        end
        return status
    end

    apply_actions = function(actions, ctx)
        for _, action in ipairs(actions or {}) do
            if type(action) == "table" then
                if action.type == "show_break" then
                    local spec = {
                        id = action.break_id,
                        break_type = action.break_type,
                        text = action.text,
                        duration = config.durations and config.durations[action.break_type] or action.remaining,
                        remaining = action.remaining,
                    }
                    local ok_call, shown, show_err = false, nil, "ui unavailable"
                    if ui then
                        ok_call, shown, show_err = pcall(ui.show_break, ui, spec)
                    end
                    if ok_call and shown then
                        last_break_spec = spec
                    else
                        log_error("overlay show failed", show_err or shown or "unknown error")
                        local okd, follow = pcall(scheduler.dispatch, state, config, ctx, { kind = "display_failed" })
                        if okd and type(follow) == "table" then
                            apply_actions(follow, ctx)
                        end
                    end
                elseif action.type == "close_break" then
                    if ui then pcall(ui.close_break, ui) end
                    last_break_spec = nil
                end
            end
        end
    end

    local function perform_tick(dt_override)
        if not state then return end
        local mono, wall, date = clocks()
        local dt
        if dt_override ~= nil then
            dt = dt_override
        elseif last_mono == nil then
            dt = 0
        else
            dt = math.max(0, mono - last_mono)
        end
        last_mono = mono
        local ok_snap, snapshot = pcall(build_snapshot)
        if not ok_snap or type(snapshot) ~= "table" then
            log_error("snapshot failed", snapshot)
            snapshot = {
                availability = "unknown",
                idle_seconds = nil,
                call_active = false,
                protected_fullscreen = false,
                passive_assertion = false,
                agent_grace_active = false,
            }
        end
        local ctx = { mono = mono, wall = wall, date = date, dt = dt, snapshot = snapshot }
        local ok, actions = pcall(scheduler.tick, state, config, ctx)
        if not ok then
            log_error("tick failed", actions)
            refresh_ui(ctx)
            return
        end
        if type(actions) ~= "table" then actions = {} end
        apply_actions(actions, ctx)
        refresh_ui(ctx)
        ticks_since_save = ticks_since_save + 1
        if #actions > 0 or ticks_since_save >= 12 then
            ticks_since_save = 0
            save_state()
        end
    end

    local function wrapped_tick()
        local ok, err = xpcall(function() perform_tick(nil) end, debug.traceback)
        if not ok then log_error("tick callback failed", err) end
    end

    local function wrapped_ui_tick()
        local ok, err = xpcall(function()
            if not state then return end
            local ctx = current_ctx(0)
            local ok_st, status = pcall(scheduler.status, state, config, ctx)
            if not ok_st or type(status) ~= "table" then return end
            if type(status.active_break) == "table" then
                if ui then pcall(ui.update_countdown, ui, status.active_break.remaining) end
                local ok_fmt, indicator = pcall(ui_module.format_indicator, status, config)
                if ok_fmt and type(indicator) == "table" and ui then
                    pcall(ui.update_indicator, ui, indicator)
                end
                if type(status.active_break.remaining) == "number"
                    and status.active_break.remaining <= 0 then
                    instance:tick()
                end
            else
                set_ui_timer(false)
            end
        end, debug.traceback)
        if not ok then log_error("ui tick failed", err) end
    end

    local function wrapped_caffeinate(event)
        local ok, err = xpcall(function()
            local cw = hs.caffeinate.watcher
            if event == cw.systemWillSleep then
                flags.system_asleep = true
            elseif event == cw.systemDidWake then
                flags.system_asleep = false
            elseif event == cw.screensDidSleep then
                flags.display_asleep = true
            elseif event == cw.screensDidWake then
                flags.display_asleep = false
            end
            perform_tick(nil)
        end, debug.traceback)
        if not ok then log_error("caffeinate watcher failed", err) end
    end

    local function wrapped_screen_change()
        local ok, err = xpcall(function()
            if not state then return end
            local ctx = current_ctx(0)
            local ok_st, status = pcall(scheduler.status, state, config, ctx)
            if ok_st and type(status) == "table" and type(status.active_break) == "table"
                and last_break_spec then
                local spec = copy_table(last_break_spec)
                spec.remaining = status.active_break.remaining
                local ok_reb, rebuilt, rebuild_err = false, nil, "ui unavailable"
                if ui then ok_reb, rebuilt, rebuild_err = pcall(ui.rebuild_break, ui, spec) end
                if ok_reb and rebuilt then
                    last_break_spec = spec
                else
                    log_error("overlay rebuild failed", rebuild_err or rebuilt or "unknown error")
                    local ok_d, follow = pcall(scheduler.dispatch, state, config, ctx, { kind = "display_failed" })
                    if ok_d and type(follow) == "table" then
                        apply_actions(follow, ctx)
                    end
                end
            end
            refresh_ui(ctx)
            save_state()
        end, debug.traceback)
        if not ok then log_error("screen change failed", err) end
    end

    function instance:tick()
        local ok, err = xpcall(function() perform_tick(nil) end, debug.traceback)
        if not ok then log_error("manual tick failed", err) end
    end

    function instance:status()
        if not state then return nil end
        local ctx = current_ctx(0)
        local ok, st = pcall(scheduler.status, state, config, ctx)
        if not ok then
            log_error("status failed", st)
            return nil
        end
        return st
    end

    function instance:dispatch(event)
        if not state then return end
        local mono, wall, date = clocks()
        local ctx = { mono = mono, wall = wall, date = date, dt = 0, snapshot = build_snapshot() }
        local ok, actions = pcall(scheduler.dispatch, state, config, ctx, event)
        if not ok then
            log_error("dispatch failed", actions)
            return
        end
        if type(actions) ~= "table" then actions = {} end
        apply_actions(actions, ctx)
        refresh_ui(ctx)
        save_state()
    end

    function instance:destroy()
        if closed then return end
        closed = true
        if state then save_state() end
        if main_timer then pcall(main_timer.stop, main_timer) end
        if ui_timer then
            pcall(ui_timer.stop, ui_timer)
            ui_running = false
        end
        if caffeinate_watcher then pcall(caffeinate_watcher.stop, caffeinate_watcher) end
        if screen_watcher then pcall(screen_watcher.stop, screen_watcher) end
        if ui then pcall(ui.destroy, ui) end
    end

    -- Setup order: load state, construct UI, start watchers/timers, initial tick.
    local mono, wall, date = clocks()
    local load_ctx = { mono = mono, wall = wall, date = date, dt = 0 }
    state = load_state(load_ctx)

    local function on_ui_action(break_id, action)
        local ok, err = xpcall(function()
            instance:dispatch({ kind = action, break_id = break_id })
        end, debug.traceback)
        if not ok then log_error("ui action failed", err) end
    end

    local ok_ui, ui_obj = pcall(ui_module.new, {
        config = config,
        sketchybar_bin = config.sketchybar_bin,
        on_action = on_ui_action,
    })
    if ok_ui then
        ui = ui_obj
    else
        log_error("ui init failed", ui_obj)
    end

    local ok_cw, cw = pcall(function() return hs.caffeinate.watcher.new(wrapped_caffeinate) end)
    if ok_cw and cw then
        caffeinate_watcher = cw
        pcall(cw.start, cw)
    else
        log_error("caffeinate watcher init failed", cw)
    end
    local ok_sw, sw = pcall(function() return hs.screen.watcher.new(wrapped_screen_change) end)
    if ok_sw and sw then
        screen_watcher = sw
        pcall(sw.start, sw)
    else
        log_error("screen watcher init failed", sw)
    end

    main_timer = hs.timer.doEvery(config.idle.tick, wrapped_tick)
    pcall(main_timer.start, main_timer)
    ui_timer = hs.timer.doEvery(1, wrapped_ui_tick)
    pcall(ui_timer.stop, ui_timer) -- doEvery starts immediately; countdown timer is opt-in
    ui_running = false

    last_mono = mono
    local ok_first, err_first = xpcall(function() perform_tick(0) end, debug.traceback)
    if not ok_first then log_error("initial tick failed", err_first) end

    local prev_shutdown = hs.shutdownCallback
    hs.shutdownCallback = function()
        pcall(instance.destroy)
        if type(prev_shutdown) == "function" then pcall(prev_shutdown) end
    end

    return instance
end

return M
