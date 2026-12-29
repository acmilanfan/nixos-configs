-- Break reminder UI: Canvas overlays, chooser menu wrapper, and SketchyBar indicator.
local M = {}

M.ICONS = {
    eye = "◉",
    stretch = "✦",
    long = "↗",
    paused = "Ⅱ",
    presenting = "▶",
    snoozed = "z",
    observe = "o",
}

local TITLES = {
    eye = "Eye break",
    stretch = "Stretch break",
    long = "Long break",
}

local REASON_SHORT = {
    call = "call",
    presenting = "call",
    fullscreen = "full",
    agent = "agent",
    typing = "type",
    idle = "idle",
    pause = "pause",
    snooze = "zz",
    observe = "obs",
    unavailable = "off",
    ready = "due",
}

local function ceil(v)
    v = tonumber(v) or 0
    if v < 0 then return 0 end
    return math.ceil(v)
end

local function format_mmss(seconds)
    local sec = ceil(seconds)
    return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

local function format_next(seconds)
    local remaining = math.max(0, tonumber(seconds) or 0)
    if remaining >= 60 then
        return tostring(math.ceil(remaining / 60)) .. "m"
    end
    return tostring(math.ceil(remaining)) .. "s"
end

local function normal_label(status)
    return format_next(status and status.next_remaining)
end

local function icon_for(kind)
    return M.ICONS[kind] or M.ICONS.eye
end

function M.format_indicator(status, config)
    status = status or {}
    local active = status.active_break
    if active then
        return {
            mode = "break",
            icon = icon_for(active.break_type),
            label = format_mmss(active.remaining),
        }
    end
    if status.paused then
        return { mode = "paused", icon = M.ICONS.paused, label = "paused" }
    end
    if status.presenting then
        return { mode = "presenting", icon = M.ICONS.presenting, label = "presenting" }
    end
    if status.snoozed then
        return { mode = "snoozed", icon = M.ICONS.snoozed, label = "snoozed" }
    end
    if status.observe then
        local pending = status.pending
        if type(pending) == "table" then
            local reason = pending.reason
            local suffix
            if reason == nil or reason == "ready" then
                suffix = "due"
            else
                suffix = "due " .. (REASON_SHORT[reason] or tostring(reason))
            end
            return {
                mode = "observe",
                icon = M.ICONS.observe,
                label = "observe " .. suffix,
            }
        end
        return {
            mode = "observe",
            icon = M.ICONS.observe,
            label = "observe " .. normal_label(status),
        }
    end
    if status.pending then
        local reason = status.pending.reason
        local label
        if reason == nil or reason == "ready" then
            label = "due"
        else
            label = "due " .. (REASON_SHORT[reason] or tostring(reason))
        end
        return {
            mode = "pending",
            icon = icon_for(status.pending.break_type),
            label = label,
        }
    end
    return {
        mode = "normal",
        icon = icon_for(status.next_type),
        label = normal_label(status),
    }
end

function M.new(opts)
    opts = opts or {}
    local self = setmetatable({}, { __index = M })
    self.config = opts.config or {}
    self.sketchybar_bin = opts.sketchybar_bin or self.config.sketchybar_bin
    self.on_action = opts.on_action
    self._generation = 0
    self._current = nil
    self._chooser = nil
    return self
end

local function build_elements(spec, w, h)
    local break_type = spec.break_type or "eye"
    local title = TITLES[break_type] or "Break"
    local card_w = math.min(620, math.max(220, w - 80))
    local card_h = math.min(340, math.max(220, h - 120))
    local card_x = (w - card_w) / 2
    local card_y = (h - card_h) / 2
    local white = { red = 0.94, green = 0.95, blue = 0.98, alpha = 1 }
    local soft = { red = 0.80, green = 0.84, blue = 0.94, alpha = 1 }
    local accent = { red = 0.48, green = 0.61, blue = 1.0, alpha = 1 }
    local elements = {
        {
            type = "rectangle", action = "fill",
            frame = { x = 0, y = 0, w = w, h = h },
            fillColor = { red = 0.04, green = 0.05, blue = 0.09, alpha = 0.90 },
        },
        {
            type = "rectangle", action = "fill",
            frame = { x = card_x, y = card_y, w = card_w, h = card_h },
            roundedRectRadii = { xRadius = 18, yRadius = 18 },
            fillColor = { red = 0.11, green = 0.13, blue = 0.21, alpha = 0.98 },
        },
        {
            type = "text", id = "title", text = title,
            frame = { x = card_x + 24, y = card_y + 28, w = card_w - 48, h = 44 },
            textSize = 30, textColor = white, textAlignment = "center",
        },
        {
            type = "text", id = "instruction", text = spec.text or "",
            frame = { x = card_x + 40, y = card_y + 86, w = card_w - 80, h = 90 },
            textSize = 20, textColor = soft, textAlignment = "center",
        },
        {
            type = "text", id = "countdown", text = format_mmss(spec.remaining or spec.duration or 0),
            frame = { x = card_x + 24, y = card_y + 178, w = card_w - 48, h = 56 },
            textSize = 44, textColor = white, textAlignment = "center",
        },
        {
            type = "text", id = "postpone", text = "Postpone 5m",
            frame = { x = card_x + 30, y = card_y + card_h - 66, w = (card_w - 80) / 2, h = 42 },
            textSize = 20, textColor = accent, textAlignment = "center",
            trackMouseDown = true,
        },
        {
            type = "text", id = "rested", text = "Already rested",
            frame = { x = card_x + card_w / 2 + 10, y = card_y + card_h - 66, w = (card_w - 80) / 2, h = 42 },
            textSize = 20, textColor = accent, textAlignment = "center",
            trackMouseDown = true,
        },
    }
    return elements, 5
end

function M:_clear_break()
    local current = self._current
    if current then
        for _, canvas in ipairs(current.canvases) do
            pcall(function() canvas:delete() end)
        end
        current.canvases = {}
        self._current = nil
    end
    self._generation = self._generation + 1
end

function M:_build_current(current, spec)
    local screens
    local ok_screens, screens_result = pcall(function()
        local screens_api = hs.screen
        if not screens_api or not screens_api.allScreens then error("hs.screen.allScreens unavailable") end
        return screens_api.allScreens()
    end)
    if not ok_screens then error(screens_result) end
    screens = screens_result
    if type(screens) ~= "table" or #screens == 0 then error("no active screens") end
    local generation = current.generation

    local function on_mouse(cb_canvas, message, element_id)
        if message ~= "mouseDown" then return end
        local cur = self._current
        if not cur or cur.generation ~= generation or cur.acted then return end
        -- Hammerspoon pushes a fresh Lua wrapper around the same native canvas view
        -- for each callback; _eq compares the underlying view, raw table keys do not.
        local known_canvas = false
        for _, live_canvas in ipairs(cur.canvases) do
            if live_canvas == cb_canvas then
                known_canvas = true
                break
            end
        end
        if not known_canvas then return end
        local action
        if element_id == "postpone" then
            action = "postpone"
        elseif element_id == "rested" then
            action = "rested"
        else
            return
        end
        cur.acted = true
        if self.on_action then
            pcall(self.on_action, cur.id, action)
        end
    end

    for _, screen in ipairs(screens) do
        local frame
        local ok_frame, f = pcall(function()
            if screen.fullFrame then return screen:fullFrame() end
            return nil
        end)
        if ok_frame and type(f) == "table" then frame = f end
        if not frame then
            local ok_f2, f2 = pcall(function() return screen:frame() end)
            if ok_f2 and type(f2) == "table" then frame = f2 end
        end
        if type(frame) ~= "table" or type(frame.w) ~= "number" or type(frame.h) ~= "number" then
            error("screen frame unavailable")
        end
        local ok_new, canvas, new_err = pcall(hs.canvas.new, frame)
        if not ok_new or not canvas then
            error(new_err or canvas or "hs.canvas.new failed")
        end
        current.canvases[#current.canvases + 1] = canvas
        local elements, countdown_index = build_elements(spec, frame.w, frame.h)
        current.countdown_index = countdown_index
        local ok_cfg, cfg_err = pcall(function()
            canvas:level(hs.canvas.windowLevels.overlay)
            canvas:behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
            canvas:clickActivating(false)
            canvas:canvasMouseEvents(false, false, false, false)
            canvas:mouseCallback(on_mouse)
            canvas:replaceElements(elements)
            canvas:show()
        end)
        if not ok_cfg then error(cfg_err) end
    end
end

function M:_start_break(spec, replace)
    if type(spec) ~= "table" then return nil, "missing break spec" end
    if self._current then self:_clear_break() end
    self._generation = self._generation + 1
    local generation = self._generation
    local current = {
        id = spec.id,
        break_type = spec.break_type,
        generation = generation,
        canvases = {},
        countdown_index = nil,
        acted = false,
    }
    self._current = current
    local ok, err = pcall(self._build_current, self, current, spec)
    if not ok then
        self:_clear_break()
        return nil, tostring(err)
    end
    return true
end

function M:show_break(spec)
    return self:_start_break(spec, false)
end

function M:rebuild_break(spec)
    return self:_start_break(spec, true)
end

function M:update_countdown(remaining)
    local current = self._current
    if not current or not current.countdown_index then return end
    local text = format_mmss(remaining)
    for _, canvas in ipairs(current.canvases) do
        pcall(function() canvas:elementAttribute(current.countdown_index, "text", text) end)
    end
end

function M:close_break()
    self:_clear_break()
end

function M:close_menu()
    if self._chooser then
        local chooser = self._chooser
        self._chooser = nil
        pcall(function() chooser:delete() end)
    end
end

function M:show_menu(choices, placeholder, on_choice)
    self:close_menu()
    local chooser
    local ok, err = pcall(function()
        chooser = hs.chooser.new(function(choice)
            if not choice then return end
            if self._chooser ~= chooser then return end
            if on_choice then pcall(on_choice, choice) end
        end)
        if not chooser then error("hs.chooser.new failed") end
        chooser:choices(choices or {})
        if placeholder and placeholder ~= "" and chooser.placeholderText then
            chooser:placeholderText(placeholder)
        end
        chooser:show()
        self._chooser = chooser
    end)
    if not ok then
        if chooser then pcall(function() chooser:delete() end) end
        self._chooser = nil
        return nil, tostring(err)
    end
    return true
end

-- Reassert unchanged state periodically in case SketchyBar restarted.
local INDICATOR_REFRESH = 60

function M:update_indicator(indicator)
    if type(indicator) ~= "table" then return end
    local bin = self.sketchybar_bin
    if not bin or bin == "" then return end
    local args = {
        "--trigger", "breaks_update",
        "STATE=" .. tostring(indicator.mode or "normal"),
        "ICON=" .. tostring(indicator.icon or ""),
        "LABEL=" .. tostring(indicator.label or ""),
    }
    local last = self.indicator_request
    if self.indicator_sent_at and last[3] == args[3] and last[4] == args[4] and last[5] == args[5] then
        local age = hs.timer.secondsSinceEpoch() - self.indicator_sent_at
        if age >= 0 and age < INDICATOR_REFRESH then return end
    end
    -- Creation/start failure, nonzero exit or out-of-order delivery must leave
    -- the next tick free to resend. Only the newest successful exit can cache.
    self.indicator_request, self.indicator_sent_at = args, nil
    pcall(function()
        local task = hs.task.new(bin, function(code)
            if code == 0 then
                self.indicator_sent_at = self.indicator_request == args and hs.timer.secondsSinceEpoch() or nil
            end
        end, args)
        if task then task:start() end
    end)
end

function M:destroy()
    self:close_break()
    self:close_menu()
end

return M
