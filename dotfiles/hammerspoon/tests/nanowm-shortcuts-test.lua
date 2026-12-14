-- Run without affecting the live desktop:
-- hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/nanowm-shortcuts-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local function noop() end
local function eq(got, want, label)
    if got ~= want then error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2) end
end

local function fixture()
    local f = { closed = 0, resized = 0, raised = 0, tiled = 0, saved = 0, tasks = {} }
    local function screen(id, x, w, h)
        return {
            id = function() return id end,
            name = function() return id == 1 and "Built-in Retina Display" or "External" end,
            frame = function() return { x = x, y = 0, w = w, h = h } end,
        }
    end
    f.builtin, f.external = screen(1, 0, 1512, 950), screen(2, -1920, 1920, 1080)
    f.screens, f.main = { f.builtin, f.external }, f.builtin
    f.choosers, f.bindings = {}, {}
    local modal = { bind = noop, enter = noop, exit = noop }
    f.state = {
        tags = {}, stacks = {}, sticky = {}, tagCreationOrder = {}, windowState = {},
        floatingOverrides = {}, fullscreenCache = {}, floatingCache = {}, sizeCache = {},
        tagFullscreenState = {}, tagSnapshots = {}, screenFrames = {}, pendingDestruction = {}, masterWidths = {},
        tagLastFocused = {},
        activeTags = { 2, 19 }, currentTag = 19, special = { tag = "special", active = false },
        getScreenForTag = function(tag)
            return (type(tag) == "number" and tag > 10 and f.screens[2]) or f.screens[1]
        end,
        getRememberedTag = noop,
        triggerSave = function() f.saved = f.saved + 1 end,
    }

    f.hs = {
        window = { focusedWindow = function() return f.focus end },
        screen = { mainScreen = function() return f.main end, allScreens = function() return f.screens end },
        alert = { show = function(_, ...)
            -- Hammerspoon iterates non-nil positional arguments using ipairs.
            for _, value in ipairs(table.pack(...)) do
                if type(value) == "number" then f.alertSeconds = value else f.alertScreen = value end
            end
        end },
        chooser = { new = function(callback)
            -- Fields the assertion helpers read must exist: __index answers every other
            -- name with noop, which would hide a nil (and break arithmetic on a counter).
            local c = setmetatable({
                callback = callback, visible = false, deleted = 0, options = false,
                width = function(self, percent)
                    if not percent then return self.percent end
                    self.percent = percent
                    return self
                end,
                choices = function(self, options) self.options = options; return self end,
                show = function(self, point) self.point = point or false; self.visible = true end,
                isVisible = function(self) return self.visible == true end,
                delete = function(self)
                    self.visible = false
                    self.deleted = self.deleted + 1
                end,
            }, { __index = function() return noop end })
            f.choosers[#f.choosers + 1] = c
            return c
        end },
        application = { frontmostApplication = function() return f.app end },
        canvas = {
            windowLevels = { overlay = 1 },
            new = function(frame)
                f.canvasFrame = frame
                return setmetatable({
                    frame = function() return frame end,
                    mouseCallback = function(_, callback) f.canvasClick = callback end,
                    replaceElements = function(_, elements) f.elements = elements end,
                }, { __index = function() return noop end })
            end,
        },
        hotkey = {
            bind = function(mods, key, handler)
                f.bindings[table.concat(mods, "+") .. "+" .. key] = handler
            end,
            modal = { new = function() return modal end },
        },
        timer = { new = function() return { start = noop } end, doAfter = noop, secondsSinceEpoch = function() return 100 end },
        task = { new = function(cmd, callback, args)
            return {
                cmd = cmd, callback = callback, args = args,
                start = function(self) f.tasks[#f.tasks + 1] = self; return true end,
                terminate = function(self)
                    self.terminated = (self.terminated or 0) + 1
                    return true
                end,
                isRunning = function(self) return (self.terminated or 0) == 0 end,
            }
        end },
    }
    local config = {
        defaultMasterWidth = 0.5, floatingApps = { Finder = true }, floatingTitles = {},
        ghosttyWindowBin = "ghostty-window", home = function() return "/fixture" end,
        modifiers = {
            alt = {"alt"}, altShift = {"alt", "shift"}, ctrlAlt = {"ctrl", "alt"},
            ctrlAltShift = {"ctrl", "alt", "shift"}, cmdAlt = {"cmd", "alt"},
            cmdAltShift = {"cmd", "alt", "shift"}, cmdAltShiftCtrl = {"cmd", "alt", "shift", "ctrl"},
        },
    }
    local modules = {
        ["nanowm.config"] = config,
        ["nanowm.state"] = f.state,
        ["nanowm.layout"] = {
            tile = function() f.tiled = f.tiled + 1 end,
            visibleTagFrames = function() return f.visibleTagFrames or {} end,
        },
        ["nanowm.watchers"] = { getManagedWindows = function() return {} end, isTiledApp = function() return true end },
        ["nanowm.integrations"] = {},
    }
    f.require = function(name)
        if not modules[name] then
            local path = root .. "/" .. name:gsub("%.", "/") .. ".lua"
            local env = setmetatable({ hs = f.hs, require = f.require }, { __index = _G })
            modules[name] = assert(loadfile(path, "t", env))()
        end
        return modules[name]
    end
    f.config = config
    f.win = function(id, tag, display, appName)
        if tag then f.state.tags[id] = tag end
        local bounds = { x = -1600, y = 120, w = 400, h = 300 }
        local app = { name = function() return appName or "Ghostty" end, bundleID = function() return "com.mitchellh.ghostty" end }
        return {
            id = function() return id end, application = function() return app end, title = function() return "test" end,
            screen = function() return display end, isVisible = function() return true end, isMinimized = function() return false end,
            isStandard = function() return true end, frame = function() return bounds end,
            focus = noop, close = function() f.closed = f.closed + 1; return true end,
            setFrame = function(_, frame) bounds = frame; f.resized = f.resized + 1 end,
            raise = function() f.raised = f.raised + 1 end,
        }
    end
    return f
end

local failures, count = {}, 0
local function test(name, fn)
    count = count + 1
    local ok, err = pcall(fn, fixture())
    if not ok then failures[#failures + 1] = name .. ": " .. tostring(err) end
end

test("empty normal and special tags toggle independent fullscreen modes", function(f)
    local a, s = f.require("nanowm.actions"), f.state
    a.toggleFullscreen()
    eq(s.tagFullscreenState[19], true, "empty tag enabled")
    eq(s.isFullscreen, true, "bar follows tag")
    a.toggleFullscreen()
    eq(s.tagFullscreenState[19], false, "empty tag disabled")
    s.special.active = true
    a.toggleFullscreen()
    eq(s.tagFullscreenState.special, true, "empty special tag enabled")
    eq(s.tagFullscreenState[19], false, "underlying tag unchanged")
    eq(f.saved, 3, "persist each toggle")
    eq(f.tiled, 3, "retile each toggle")
end)

test("the overview renders and hit-tests on the tag monitor", function(f)
    local tags, overview = f.require("nanowm.tags"), f.require("nanowm.overview")
    tags.gotoTag = function(tag) f.clicked = tag end
    overview.show()
    eq(f.canvasFrame.x, -1920, "external canvas origin")
    eq(f.elements[1].frame.w, 1920, "background width")
    f.canvasClick(nil, "mouseDown", nil, 1720, 100)
    eq(f.clicked, 14, "fourth column remains clickable despite different main-screen width")
end)

test("the asynchronous menu palette and its submenu stay on the invoking display", function(f)
    local menus = f.require("nanowm.menus")
    local response
    f.app = {
        getMenuItems = function(_, callback) response = callback end,
        selectMenuItem = function(_, path) f.selected = table.concat(path, "/") end,
    }
    menus.triggerMenuPalette()
    f.state.currentTag = 2
    response({ { AXTitle = "File", AXChildren = { { { AXTitle = "New" } } } } })
    local chooser = f.choosers[2]
    eq(chooser.point and chooser.point.x < 0, true, "palette on external")
    chooser.callback({ uuid = "1" })
    eq(chooser.point and chooser.point.x < 0, true, "submenu on external")
    chooser.callback({ uuid = "1" })
    eq(f.selected, "File/New", "original app gets selected menu item")
end)

test("the console opens on the captured tag monitor and still toggles closed", function(f)
    local win = f.win(9, nil, f.builtin)
    f.hs.console = { hswindow = function() return win end }
    f.hs.toggleConsole = function()
        if f.focus == win then f.focus = nil else f.focus = win end
        f.state.currentTag = 2 -- model activation changing context before positioning
    end
    f.require("nanowm.overlay").toggleConsole()
    eq(win:frame().x, -1160, "console centered on external")
    f.require("nanowm.overlay").toggleConsole()
    eq(f.resized, 1, "closing does not move console")
end)

test("a missing external display falls back to the remaining screen", function(f)
    f.screens = { f.builtin }
    local chooser = f.hs.chooser.new(noop):width(40)
    f.require("nanowm.overlay").showChooser(chooser, f.external)
    eq(chooser.point and chooser.point.x >= 0, true, "chooser on remaining screen")
end)

test("the overlay alert keeps its screen and duration through the Hammerspoon varargs API", function(f)
    f.require("nanowm.overlay").alert("Leader hint", 999999)
    eq(f.alertScreen, f.external, "hint display")
    eq(f.alertSeconds, 999999, "duration preserved")
end)

test("layout and gaps shortcut feedback appears on the tag monitor", function(f)
    f.state.availableLayouts = { "vertical", "horizontal" }
    f.state.getLayout = function() return "vertical" end
    f.state.setLayout = noop
    local actions = f.require("nanowm.actions")
    actions.toggleLayout()
    eq(f.alertScreen, f.external, "layout feedback")
    f.alertScreen = nil
    actions.toggleGaps()
    eq(f.alertScreen, f.external, "gaps feedback")
end)

test("the pass entry and action choosers stay on the invoking display", function(f)
    f.hs.fs = { attributes = function() return { mode = "directory" } end }
    local pass = f.require("nanowm.pass")
    pass.showChooser()
    local action, entry = table.unpack(f.choosers)
    eq(entry.point and entry.point.x < 0, true, "entry chooser on external")
    f.state.currentTag = 2
    entry.callback({ entry = "fake-entry" })
    eq(action.point and action.point.x < 0, true, "action chooser on external")
end)

test("the Ctrl+Alt+A help-menu entry opens the chooser on the selected display", function(f)
    f.require("nanowm.menus").showKeybindMenu()
    local help = f.choosers[3]
    for _, row in ipairs(help.options) do
        if row.text == "Ctrl+Alt+A" then help.callback(row); break end
    end
    local agents = f.choosers[4]
    eq(agents and agents.point and agents.point.x < 0, true, "agents chooser on external")
end)

test("a reload with the agent chooser open deletes the panel and stops the list task", function(f)
    local agents = f.require("nanowm.agents")
    agents.showMenu()
    -- nanowm.core starts a Dock-orientation task on load, so the listing is the newest task.
    local chooser, task = f.choosers[1], f.tasks[#f.tasks]
    eq(chooser.deleted, 0, "panel stays while in use")
    f.hs.shutdownCallback()
    eq(chooser.deleted, 1, "panel deleted on reload")
    eq(task.terminated, 1, "list task cancelled on reload")
end)

test("reopening the agent chooser cancels the previous list task", function(f)
    local agents = f.require("nanowm.agents")
    agents.showMenu()
    local first = f.tasks[#f.tasks]
    agents.showMenu()
    eq(first.terminated, 1, "previous list task cancelled")
    eq(f.choosers[1].deleted, 1, "previous panel deleted")
end)

test("a cancelled agent list cannot fill a closed or newer chooser", function(f)
    local agents = f.require("nanowm.agents")
    agents.showMenu()
    local stale = f.tasks[#f.tasks]
    f.hs.shutdownCallback()
    eq(pcall(stale.callback, 0, "%1|working|OpenCode|proj|/tmp|Stale\n", ""), true,
        "late callback after shutdown")
    agents.showMenu()
    eq(pcall(stale.callback, 0, "%1|working|OpenCode|proj|/tmp|Stale\n", ""), true,
        "late callback after reopen")
    local newer = f.choosers[2].options
    eq(#newer, 1, "newer chooser keeps its own rows")
    eq(newer[1].text, "Loading agents...", "stale listing discarded")
end)

test("a fresh floating terminal centers on the current tag's display", function(f)
    local core = f.require("nanowm.core")
    core.launchGhosttyWindow({ title = "YAZI", float = 0.8 })
    local win = f.win(40, nil, f.builtin)
    core.claimPendingTerminalFloat(win)
    eq(win:frame().x, -1728, "popup centered on external")
    eq(win:frame().w, 1536, "80% of external width")
end)

test("a delayed terminal stays assigned to the originating tag without taking focus", function(f)
    local core = f.require("nanowm.core")
    core.launchGhosttyWindow({ title = "ORGINDEX-AGENDA", float = 0.6 })
    f.state.currentTag, f.state.activeTags[2] = 18, 18
    local win = f.win(40, nil, f.builtin)
    core.claimPendingTerminalFloat(win)
    core.registerWindow(win)
    eq(f.state.tags[40], 19, "keeps originating tag")
    eq(f.resized, 0, "does not overlay the new tag")
    eq(f.raised, 0, "does not raise the popup")
end)

test("a delayed terminal still centers if its tag is visible on the other monitor", function(f)
    local core = f.require("nanowm.core")
    core.launchGhosttyWindow({ title = "YAZI", float = 0.8 })
    f.state.currentTag, f.visibleTagFrames = 2, { [19] = f.external:frame() }
    local win = f.win(40, nil, f.builtin)
    core.claimPendingTerminalFloat(win)
    eq(win:frame().x, -1728, "visible popup centered on external")
    eq(f.raised, 0, "inactive tag does not take focus")
end)

test("a failed popup launch does not float a later ordinary terminal", function(f)
    local core = f.require("nanowm.core")
    local callback
    f.hs.task.new = function(_, done)
        callback = done
        return { start = function() return true end }
    end
    core.launchGhosttyWindow({ title = "YAZI", float = 0.8 })
    if callback then callback(1, "", "launch failed") end
    core.claimPendingTerminalFloat(f.win(40, nil, f.builtin))
    eq(f.state.floatingOverrides[40], nil, "ordinary terminal not floated")
end)

test("a delayed popup follows the tag's remapped screen when the external display detaches", function(f)
    local core = f.require("nanowm.core")
    core.launchGhosttyWindow({ title = "SCRATCHPAD", float = 0.6 })
    f.screens, f.main = { f.builtin }, f.external
    local win = f.win(40, nil, f.builtin)
    core.claimPendingTerminalFloat(win)
    eq(win:frame().x, 302, "centered on remaining screen")
    eq(win:frame().w, 907, "uses remaining screen width")
end)

test("an existing popup summoned across tags moves to the target display", function(f)
    local win = f.win(40, 2, f.builtin)
    f.require("nanowm.actions").bringWindowToCurrentContext(win, 0.6)
    eq(f.state.tags[40], 19, "retagged")
    eq(win:frame().x, -1536, "existing popup centered on external")
    eq(win:frame().w, 1152, "existing popup sized to external")
end)

local function vicinaeFixture(f)
    f.require("nanowm.core") -- don't count the core's Dock orientation query as a launcher job
    local jobs, timers, windows = {}, {}, {}
    f.hs.task.new = function(cmd, done, args)
        jobs[#jobs + 1] = { cmd = cmd, done = done, args = args }
        return { start = function() return true end }
    end
    f.hs.timer.doAfter = function(_, fn)
        timers[#timers + 1] = fn
        return { stop = noop }
    end
    f.hs.application.applicationsForBundleID = function(id)
        eq(id, "com.vicinaehq.Vicinae", "limit AX queries to Vicinae")
        return { { allWindows = function() return windows end } }
    end
    local function add(name)
        local win = f.win(40 + #windows, nil, f.builtin)
        win.title = function() return name end
        win.setTopLeft = function(self, point)
            local frame = self:frame()
            self:setFrame({ x = point.x, y = point.y, w = frame.w, h = frame.h })
        end
        windows[#windows + 1] = win
        return win
    end
    return f.require("nanowm.vicinae"), jobs, timers, add
end

test("Vicinae open placement moves only the launcher on the invoking display", function(f)
    local vic, jobs, timers, add = vicinaeFixture(f)
    local settings, launcher = add("Vicinae Settings"), add("Vicinae Launcher")
    vic.toggle(true)
    eq(jobs[1].args[5], "vicinae://open?popToRoot=true", "reset on open")
    eq(jobs[1].args[6], "vicinae://close", "normal close")
    f.state.currentTag = 2
    jobs[1].done(0, "opened\n")
    timers[1]()
    eq(launcher:frame().x, -1160, "launcher moved to old external context")
    eq(settings:frame().x, -1600, "settings untouched")
end)

test("Vicinae hide, failed launch, and stale callbacks do not move a panel", function(f)
    local vic, jobs, timers, add = vicinaeFixture(f)
    add("Vicinae Launcher")
    vic.toggle(false)
    eq(jobs[1].args[5], "vicinae://open", "keep view on open")
    eq(jobs[1].args[6], "vicinae://close?popToRootType=suspended&clearRootSearch=false", "keep view on close")
    jobs[1].done(0, "opened\n")
    vic.toggle(false)
    jobs[2].done(0, "")
    timers[1]()
    vic.toggleClipboard()
    eq(jobs[3].args[5], "vicinae://launch/clipboard/history?toggle=true", "clipboard URL preserved")
    jobs[3].done(1, "opened\n")
    eq(#timers, 1, "only successful open scheduled placement")
    eq(f.resized, 0, "stale placement skipped")
end)

test("Vicinae safely stops looking when only unrelated windows are visible", function(f)
    local vic, jobs, timers, add = vicinaeFixture(f)
    add("Preferences")
    vic.toggleClipboard()
    jobs[1].done(0, "opened\n")
    for i = 1, 15 do
        if not timers[i] then break end
        timers[i]()
    end
    eq(#timers, 6, "window lookup is bounded")
    eq(f.resized, 0, "unidentified window not moved")
end)

test("a Finder fallback does not intercept fullscreen", function(f)
    f.focus = f.win(0, nil, f.builtin, "Finder")
    f.require("nanowm.actions").toggleFullscreen()
    eq(f.resized, 0, "Finder frame untouched")
    eq(f.state.tagFullscreenState[19], true, "tag enabled")
end)

test("the built-in tag toggles fullscreen with unrelated focus on the external display", function(f)
    f.state.currentTag = 2
    f.focus = f.win(20, 19, f.external)
    local actions = f.require("nanowm.actions")
    actions.toggleFullscreen()
    eq(f.state.tagFullscreenState[2], true, "built-in tag enabled")
    actions.toggleFullscreen()
    eq(f.state.tagFullscreenState[2], false, "built-in tag disabled")
    eq(f.state.tagFullscreenState[19], nil, "external tag untouched")
    eq(f.raised, 0, "external window not raised")
end)

test("an eligible floating window maximizes and restores on its own screen", function(f)
    f.focus = f.win(1, 19, f.external)
    f.state.floatingOverrides[1] = true
    local a = f.require("nanowm.actions")
    a.toggleFullscreen()
    eq(f.focus:frame().x, -1920, "maximized on external")
    eq(f.focus:frame().w, 1920, "maximized width")
    a.toggleFullscreen()
    eq(f.focus:frame().w, 400, "original width restored")
    eq(f.state.tagFullscreenState[19], nil, "tag mode untouched")
end)

for _, case in ipairs({
    { "nil focus" }, { "Finder desktop", 0 }, { "unmanaged", 42 },
    { "other visible tag", 43, 2 }, { "parked", 44, 19, true },
}) do
    test("implicit actions ignore " .. case[1], function(f)
        local s = f.state
        local a, tags = f.require("nanowm.actions"), f.require("nanowm.tags")
        local id = case[2]
        if id then
            f.focus = f.win(id, case[3], case[3] == 19 and f.external or f.builtin)
            if case[4] then s.windowState[id] = { isHidden = true } end
        end
        s.stacks[19] = { 44, 45 }
        a.closeWindow()
        a.swapWindow(1)
        tags.moveWindowToNextMonitor()
        tags.moveWindowToTag(4)
        eq(f.closed, 0, "close calls")
        eq(s.stacks[19][1], 44, "stack unchanged")
        eq(s.lastMove, nil, "no move")
    end)
end

test("a sticky window from another tag can be unstuck and closed from the current tag", function(f)
    local a, s = f.require("nanowm.actions"), f.state
    f.focus = f.win(50, 2, f.external)
    s.sticky[50] = true
    a.toggleSticky()
    eq(s.sticky[50], nil, "unstuck from tag 19")
    s.sticky[50] = true
    a.closeWindow()
    eq(f.closed, 1, "sticky window closes")
end)

test("a PiP window from another tag can be closed from the current tag", function(f)
    local a = f.require("nanowm.actions")
    f.focus = f.win(51, 2, f.external)
    f.focus.title = function() return "Picture in Picture" end
    a.closeWindow()
    eq(f.closed, 1, "PiP window closes")
end)

test("a sticky floating window maximizes instead of toggling tag fullscreen", function(f)
    f.focus = f.win(52, 2, f.external)
    f.state.sticky[52] = true
    f.state.floatingOverrides[52] = true
    f.require("nanowm.actions").toggleFullscreen()
    eq(f.focus:frame().w, 1920, "sticky window maximized")
    eq(f.state.tagFullscreenState[19], nil, "tag mode untouched")
end)

test("current-tag close, swap, and move still work; explicit off-tag move still works", function(f)
    local a, tags, s = f.require("nanowm.actions"), f.require("nanowm.tags"), f.state
    f.focus = f.win(1, 19, f.external)
    f.win(2, 19, f.external)
    s.stacks[19] = { 1, 2 }
    a.swapWindow(1)
    eq(s.stacks[19][1], 2, "current stack swaps")
    a.closeWindow()
    eq(f.closed, 1, "current window closes")
    eq(tags.moveWindowToTag(4), true, "move success")
    eq(s.tags[1], 4, "implicit on-tag move")
    tags.moveWindowToTag(5, f.focus)
    eq(s.tags[1], 5, "explicit off-tag move")
end)

test("move to next monitor still moves a real window on the current tag", function(f)
    f.focus = f.win(20, 19, f.external)
    f.require("nanowm.tags").moveWindowToNextMonitor()
    eq(f.state.tags[20], 2, "moved to the other monitor's active tag")
end)

test("an unsuccessful close does not fall back to app-wide Close after focus changes", function(f)
    local a = f.require("nanowm.actions")
    local win, other = f.win(20, 19, f.external), f.win(21, 2, f.builtin)
    f.focus = win
    win.close = function() f.focus = other; return false end
    win.application = function()
        return { selectMenuItem = function() f.closed = f.closed + 1; return true end }
    end
    a.closeWindow()
    eq(f.closed, 0, "no close menu sent after focus changed")
end)

test("the registered empty-tag shortcuts toggle fullscreen but cannot close or move Finder", function(f)
    f.focus = f.win(0, nil, f.builtin, "Finder")
    f.require("nanowm.keybinds").setup()
    f.bindings["alt+f"]()
    eq(f.state.tagFullscreenState[19], true, "fullscreen hotkey changes tag state")
    f.bindings["alt+shift+q"]()
    f.bindings["alt+shift+s"]()
    f.bindings["ctrl+alt+o"]()
    eq(f.closed, 0, "close shortcut stopped")
    eq(f.state.lastMove, nil, "move shortcuts stopped")
    eq(f.alertScreen, nil, "no false move success alert")
end)

if #failures > 0 then return table.concat(failures, "\n") end
return ("nanowm shortcuts: ok (%d tests)"):format(count)
