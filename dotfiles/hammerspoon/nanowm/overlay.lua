local tags = require("nanowm.tags")

local M = {}

function M.screen()
    return tags.currentScreen()
end

-- A chooser or task callback can run after a display was disconnected.
function M.resolveScreen(captured)
    if captured then
        local id = captured:id()
        for _, screen in ipairs(hs.screen.allScreens()) do
            if screen:id() == id then return screen end
        end
    end
    return M.screen()
end

function M.showChooser(chooser, captured)
    local screen = M.resolveScreen(captured)
    if not screen then return chooser:show() end
    local frame = screen:frame()
    -- hs.chooser sizes against AppKit's main screen, even for an explicit origin.
    local main = hs.screen.mainScreen()
    local base = main and main:frame().w or frame.w
    local width = base * chooser:width() / 100
    return chooser:show({
        x = frame.x + math.max(0, math.floor((frame.w - width) / 2)),
        y = frame.y + math.floor(frame.h / 6),
    })
end

function M.alert(message, seconds, captured)
    -- Optional arguments are parsed with ipairs; a nil placeholder drops everything after it.
    local screen = M.resolveScreen(captured)
    if screen then return hs.alert.show(message, screen, seconds) end
    return hs.alert.show(message, seconds)
end

function M.centerFrame(frame, screen)
    local area = screen:frame()
    local w, h = math.min(frame.w, area.w), math.min(frame.h, area.h)
    return {
        x = area.x + math.floor((area.w - w) / 2),
        y = area.y + math.floor((area.h - h) / 2),
        w = w, h = h,
    }
end

function M.toggleConsole()
    local screen = M.screen()
    local before = hs.console.hswindow()
    local focused = hs.window.focusedWindow()
    local closing = before and focused and before == focused
    hs.toggleConsole()
    if not closing and screen then
        local win = hs.console.hswindow()
        if win and win:screen() ~= screen then
            win:setFrame(M.centerFrame(win:frame(), screen), 0)
        end
    end
end

return M
