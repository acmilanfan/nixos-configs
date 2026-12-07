-- =============================================================================
-- NanoWM Core Functions
-- Window registration, floating detection, and core helpers
-- =============================================================================

local config = require("nanowm.config")
local state = require("nanowm.state")

local M = {}

-- =============================================================================
-- Window Map
-- id -> window lookup, rebuilt on every call. Measured at 0.05 ms for ~10 windows.
--
-- This used to be cached behind a 1-2 s TTL (config.perf.*.winMapTTL), which dated from when
-- getManagedWindows() still called hs.window.allWindows(). It is now a plain iteration over
-- the event-driven _trackedWins table and touches AX only for win:id(), so the cache was
-- saving ~50 microseconds while introducing up to 2 s of staleness.
--
-- That staleness was a real, user-visible bug: any tile running inside the TTL built its
-- layout from a map that predated a newly created window. getTiledWindows() then took the
-- `elseif state.tags[id] == tag` branch, which marks the id `seen` without adding it to the
-- layout, so the allWins fallback skipped it too and applyLayout() saw count == 0 and
-- returned. Net effect: the first window opened after a tag switch or wake kept its natural
-- size until the TTL happened to expire and something triggered another tile — matching the
-- reported "not tiled until I open another window or float/unfloat it".
-- =============================================================================

local function getWinMap()
    local map = {}
    for _, win in ipairs(require("nanowm.watchers").getManagedWindows()) do
        map[win:id()] = win
    end
    return map
end

-- =============================================================================
-- isFloating Result Cache
-- win:application(), app:name(), win:title(), and win:isStandard() are all
-- Accessibility API calls. For most windows these results never change during
-- a session, so we cache them per window ID.
-- Volatile checks (weekenduoWinId, floatingOverrides, sticky) are evaluated
-- before the cache and bypass it, so no invalidation is needed for those.
-- Invalidate on: window destroyed, window title changed (title-based floats).
-- =============================================================================

local isFloatingResultCache = {}

function M.invalidateFloatingCache(id)
    isFloatingResultCache[id] = nil
end

-- Called by state's prune sweep: windows that died without a windowDestroyed event (an app
-- quitting takes its windows along) never reached invalidateFloatingCache.
function M.pruneFloatingCache(liveIds)
    for id in pairs(isFloatingResultCache) do
        if not liveIds[id] then isFloatingResultCache[id] = nil end
    end
end

-- =============================================================================
-- Floating Detection
-- =============================================================================

function M.isFloating(win)
    if not win then return false end

    local id = win:id()
    if not id or id == 0 then return true end

    -- Special case for weekenduo
    if state.weekenduoWinId == id then
        return true
    end

    -- Check explicit override
    if state.floatingOverrides[id] ~= nil then
        return state.floatingOverrides[id]
    end

    -- Sticky windows are always floating
    if state.sticky[id] then
        return true
    end

    -- Check cached result for the expensive Accessibility calls below
    local cached = isFloatingResultCache[id]
    if cached ~= nil then return cached end

    -- Check app-based floating
    local app = win:application()
    if not app then
        isFloatingResultCache[id] = false
        return false
    end

    local appName = app:name()
    local result
    if config.floatingApps[appName] then
        result = true
    elseif not require("nanowm.watchers").isTiledApp(appName) then
        -- Float tier: an observed Dock app outside the tiled allowlist (see watchers.lua).
        -- It still keeps its tag; actions.toggleFloat or a config.rules float = false tiles it.
        result = true
    else
        -- Check title-based floating. Entries are either a bare string (any app) or
        -- { app = ..., title = ... }; the scoped form exists because a bare substring match
        -- floats anything whose title merely contains the word. See config.floatingTitles.
        local title = (win:title() or ""):lower()
        result = false
        for _, entry in ipairs(config.floatingTitles) do
            local pattern, scope
            if type(entry) == "table" then
                pattern, scope = entry.title, entry.app
            else
                pattern = entry
            end
            if pattern and (not scope or scope == appName) then
                local matched
                if entry.exact then
                    matched = (title == pattern:lower())
                else
                    matched = string.find(title, pattern:lower(), 1, true) ~= nil
                end
                if matched then
                    result = true
                    break
                end
            end
        end
        if not result then
            result = (title == "picture-in-picture") or (win:isStandard() == false)
        end
    end

    isFloatingResultCache[id] = result
    return result
end

-- =============================================================================
-- Window Classification
--
-- Single source of truth for how a window should be treated during a layout pass. This was
-- duplicated between layout.performTile (PHASE 1) and layout.raiseFloating, and the two had
-- already drifted: raiseFloating carried extra special-tag clauses because it builds its
-- visibleTags from state.activeTags, which excludes the special tag, whereas performTile
-- injects the special tag into visibleTags before classifying. Same intent, two spellings —
-- and one of them only became live when raiseFloating gained its first caller.
--
-- Both copies also carried a dead `isVisible = false` branch: it required
-- `not visibleTags[tag] and not sticky and not pip`, which is exactly the case where isVisible
-- was already false. Dropped.
--
-- visibleTags may be a set (tag -> true) or a map (tag -> frame); only key membership is used.
-- Returns multiple values rather than a table to avoid per-window garbage in the tile loop.
-- =============================================================================

function M.classifyWindow(win, visibleTags)
    local id = win:id()
    local tag = state.tags[id]
    local isSticky = state.sticky[id] and true or false
    local isPip = (win:title() == "Picture-in-Picture")
    local isFloat = M.isFloating(win)
    local isVisible = (visibleTags[tag] ~= nil)
        or isSticky
        or isPip
        or (state.special.active and tag == state.special.tag)
    return isVisible, isFloat, isSticky, isPip, tag, id
end

-- Is this window currently parked off-screen by the layout engine?
--
-- state.windowState[id].isHidden is the authority. It has to be: PHASE 2 parks windows at
-- x = 100000, but macOS refuses to move a window fully off-screen and clamps it to ~40 px of
-- visibility — so a parked window on a 1512 px display actually reports x = 1472. Every
-- coordinate test against a 90000 sentinel therefore never matched, leaving
-- centerWindow()'s restore branch dead and letting a clamped position be cached as a floating
-- window's "real" position.
function M.isParked(win, id)
    id = id or (win and win:id())
    local st = id and state.windowState[id]
    return (st and st.isHidden) == true
end

function M.currentTag()
    return state.special.active and state.special.tag or state.currentTag
end

-- macOS can leave an unrelated window (or the Finder desktop) focused on an empty tag.
-- Use this for implicit edits only; selectors and undo can supply an explicit window.
-- Sticky and PiP windows are shown on every tag, so they belong to whichever tag is current.
function M.focusedContextWindow()
    local win = hs.window.focusedWindow()
    local id = win and win:id()
    if not (id and id > 0) then return nil end
    local title = win:title()
    local everywhere = state.sticky[id]
        or title == "Picture-in-Picture" or title == "Picture in Picture"
    if (state.tags[id] == M.currentTag() or (everywhere and state.tags[id] ~= nil))
        and not M.isParked(win, id) and win:isVisible() and not win:isMinimized() then
        return win
    end
end

-- How much of win's frame overlaps the union of the visible screen bounds, as a
-- fraction of the frame's own area. Used to tell a genuinely-parked window apart
-- from one that some other party moved back on-screen.
--
-- isParked() trusts windowState[id].isHidden as the authority because PHASE 2 parks
-- windows at PARK_COORD and macOS clamps that to a ~40 px on-screen corner (so a raw
-- coordinate test against PARK_COORD would never match). That trust is only valid for
-- windows nanowm itself parked. The OS can move a window back on-screen without a
-- nanowm setFrame -- the canonical case is exiting native full-screen, which macOS
-- undoes with no frame event to us -- leaving isHidden true while the window sits
-- on-screen. A genuine park's corner barely grazes the screen (overlap ~0.004 of the
-- frame); an on-screen window overlaps >=0.5. 0.2 sits cleanly between the two, so a
-- correctly-parked window is never mistaken for one that needs re-parking.
function M.overlapsScreen(win, f, screenFrames)
    f = f or win:frame()
    if not f or f.w <= 0 or f.h <= 0 then return 0 end
    local area = f.w * f.h
    if area <= 0 then return 0 end
    -- The caller builds the screen frame list once per tile and reads the window
    -- frame once; falling back to a self-contained read keeps the helper usable on
    -- its own, at the cost of re-enumerating screens for a single call.
    if not screenFrames then
        screenFrames = {}
        for _, s in ipairs(hs.screen.allScreens()) do
            screenFrames[#screenFrames + 1] = s:frame()
        end
    end
    local total = 0
    for _, fr in ipairs(screenFrames) do
        local ox = math.min(f.x + f.w, fr.x + fr.w) - math.max(f.x, fr.x)
        local oy = math.min(f.y + f.h, fr.y + fr.h) - math.max(f.y, fr.y)
        if ox > 0 and oy > 0 then
            total = total + ox * oy
        end
    end
    if total <= 0 then return 0 end
    local r = total / area
    if r > 1 then r = 1 end
    return r
end

-- =============================================================================
-- Window Registration
-- =============================================================================

-- A window whose app name or title is not readable yet is retried a few times, 0.1 s apart.
-- Bounded and one chain per id: win:id() stays truthy for a dead window, so the old unbounded
-- retry spun at 10 Hz (with a tile per pass) until reload, and every tile() that met the still
-- untagged window started yet another chain.
local REGISTER_MAX_RETRIES = 10
local registerRetrying = {}

function M.registerWindow(win, attempt, launchTag)
    if not win then return end
    local id = win:id()
    if not id then return end

    local app = win:application()
    local appName = app and app:name()
    local title = win:title()

    if not appName or title == nil then
        attempt = attempt or 0
        -- No app means the owning process is gone; retrying cannot help.
        if not app or registerRetrying[id] or attempt >= REGISTER_MAX_RETRIES then return end
        registerRetrying[id] = true
        hs.timer.doAfter(0.1, function()
            registerRetrying[id] = nil
            -- Destroyed (or never tracked) in the meantime: drop it.
            if not require("nanowm.watchers").getTrackedWindow(id) then return end
            M.registerWindow(win, attempt + 1, launchTag)
            if state.tags[id] then
                require("nanowm.layout").tile()
            end
        end)
        return
    end

    title = title:lower()

    local ruleMatch = nil
    if config.rules then
        for _, rule in ipairs(config.rules) do
            local appMatch = true
            local titleMatch = true
            -- Plain comparisons, not Lua patterns: "-", ".", "(" and "%" in an app name or
            -- title (e.g. "Microsoft Teams (work or school)") were pattern syntax, and an
            -- unanchored app pattern let { app = "Code" } match "Visual Studio Code".
            if rule.app then
                appMatch = appName:lower() == rule.app:lower()
            end
            if rule.title then
                titleMatch = string.find(title, rule.title:lower(), 1, true) ~= nil
            end
            if appMatch and titleMatch then
                ruleMatch = rule
                break
            end
        end
    end

    if ruleMatch and ruleMatch.float ~= nil then
        state.floatingOverrides[id] = ruleMatch.float
    end

    local currentTag = state.tags[id]
    local targetTag = currentTag

    if not currentTag then
        local rememberedTag = state.getRememberedTag(win)
        if ruleMatch and ruleMatch.tag then
            targetTag = ruleMatch.tag
            print("[NanoWM] Window opened via rule to tag: " .. tostring(targetTag))
        elseif launchTag then
            targetTag = launchTag
        elseif rememberedTag then
            targetTag = rememberedTag
            print("[NanoWM] Window opened with remembered tag: " .. tostring(rememberedTag))
        else
            -- Check if this app recently had a window destroyed (crash recovery)
            local now = hs.timer.secondsSinceEpoch()
            local recoveryTag = nil
            for oldId, info in pairs(state.pendingDestruction) do
                if info.appName == appName and info.tag and (now - info.time) < 2.0 then
                    recoveryTag = info.tag
                    print("[NanoWM] Crash recovery: " .. appName .. " was on tag " .. tostring(recoveryTag))
                    if info.timer then info.timer:stop() end
                    state.pendingDestruction[oldId] = nil
                    break
                end
            end
            targetTag = recoveryTag or (state.special.active and state.special.tag or state.currentTag)
        end
    elseif ruleMatch and ruleMatch.tag and currentTag ~= ruleMatch.tag then
        -- Rule change (e.g. title changed to match a rule)
        targetTag = ruleMatch.tag
        print("[NanoWM] Window tag changed via rule to: " .. tostring(targetTag))
    end

    if targetTag ~= currentTag then
        -- Remove from old stack
        if currentTag and state.stacks[currentTag] then
            for i, vid in ipairs(state.stacks[currentTag]) do
                if vid == id then table.remove(state.stacks[currentTag], i); break end
            end
        end
        if currentTag and state.tagCreationOrder[currentTag] then
            for i, vid in ipairs(state.tagCreationOrder[currentTag]) do
                if vid == id then table.remove(state.tagCreationOrder[currentTag], i); break end
            end
        end

        state.tags[id] = targetTag

        local isFloat = M.isFloating(win)
        if not isFloat then
            if not state.stacks[targetTag] then state.stacks[targetTag] = {} end
            table.insert(state.stacks[targetTag], 1, id)

            if not state.tagCreationOrder[targetTag] then state.tagCreationOrder[targetTag] = {} end
            table.insert(state.tagCreationOrder[targetTag], id)
        end
        state.triggerSave()
    end
end

-- =============================================================================
-- Window Queries
-- =============================================================================

function M.getTiledWindows(tag, allWins)
    local stackIds = state.stacks[tag] or {}
    local windows = {}
    local cleanStack = {}
    local seenIds = {}

    local winMap = getWinMap()

    for _, id in ipairs(stackIds) do
        if not seenIds[id] then
            local win = winMap[id]
            if win and state.tags[id] == tag then
                local isVisible = win:isVisible()
                local isCurrentOrSpecial = false
                for _, t in ipairs(state.activeTags) do
                    if tag == t then isCurrentOrSpecial = true; break end
                end
                if tag == state.special.tag then isCurrentOrSpecial = true end

                -- Include if visible OR if it's on an active/special tag and not minimized
                if isVisible or (isCurrentOrSpecial and not win:isMinimized()) then
                    if not M.isFloating(win) then
                        table.insert(windows, win)
                        table.insert(cleanStack, id)
                        seenIds[id] = true
                    end
                else
                    -- Still on tag but not visible/minimized and not current tag
                    table.insert(cleanStack, id)
                    seenIds[id] = true
                end
            elseif state.tags[id] == tag then
                -- Window not in winMap (maybe temporarily missing from filter), but assigned to this tag.
                -- Keep it in the stack to preserve order!
                table.insert(cleanStack, id)
                seenIds[id] = true
            end
        end
    end

    allWins = allWins or require("nanowm.watchers").getManagedWindows()
    for _, win in ipairs(allWins) do
        local id = win:id()
        if state.tags[id] == tag and not M.isFloating(win) and not seenIds[id] then
            -- Use APPEND instead of PREPEND (insert at end)
            -- This keeps new windows at the end of the stack, preserving order of existing windows.
            table.insert(windows, win)
            table.insert(cleanStack, id)
            seenIds[id] = true
        end
    end

    if #cleanStack ~= #stackIds then
        state.stacks[tag] = cleanStack
        state.triggerSave()
    end

    return windows
end

function M.getWindowsInCreationOrder(tag, allWins)
    local orderIds = state.tagCreationOrder[tag] or {}
    local windows = {}
    local cleanOrder = {}
    local seenIds = {}

    local winMap = getWinMap()

    for _, id in ipairs(orderIds) do
        if not seenIds[id] then
            local win = winMap[id]
            if win and state.tags[id] == tag then
                local isVisible = win:isVisible()
                local isCurrentOrSpecial = false
                for _, t in ipairs(state.activeTags) do
                    if tag == t then isCurrentOrSpecial = true; break end
                end
                if tag == state.special.tag then isCurrentOrSpecial = true end

                if isVisible or (isCurrentOrSpecial and not win:isMinimized()) then
                    if not M.isFloating(win) then
                        table.insert(windows, win)
                        table.insert(cleanOrder, id)
                        seenIds[id] = true
                    end
                else
                    -- Still on tag but not visible/minimized and not current tag
                    table.insert(cleanOrder, id)
                    seenIds[id] = true
                end
            end
        end
    end

    -- Check for missing windows in creation order that should be there
    allWins = allWins or require("nanowm.watchers").getManagedWindows()
    for _, win in ipairs(allWins) do
        local id = win:id()
        if state.tags[id] == tag and not M.isFloating(win) and not seenIds[id] then
            table.insert(windows, win)
            table.insert(cleanOrder, id)
            seenIds[id] = true
        end
    end

    if #cleanOrder ~= #orderIds then
        state.tagCreationOrder[tag] = cleanOrder
        state.triggerSave()
    end

    return windows
end

function M.getAllVisibleWindows()
    local tag = state.special.active and state.special.tag or state.currentTag
    local list = M.getTiledWindows(tag)
    local seenIds = {}
    for _, win in ipairs(list) do
        seenIds[win:id()] = true
    end

    -- Add floating windows on this tag, and sticky windows.
    -- Collect them first, then sort by window ID for a stable cycle order.
    -- getManagedWindows() returns windows in z-order (recently focused first),
    -- so without sorting, focusing a floater shifts its list position on the next
    -- call, trapping cycleFocus in a loop between the two floaters.
    -- We also exclude windows parked off-screen (x>=90000) so hidden floating
    -- windows don't appear as silent cycle stops.
    local toAdd = {}
    for _, win in ipairs(require("nanowm.watchers").getManagedWindows()) do
        local id = win:id()
        if not seenIds[id] then
            local isSticky = state.sticky[id]
            local onTag = (state.tags[id] == tag)
            local isPip = (win:title() == "Picture-in-Picture")

            if not isPip and ((M.isFloating(win) and onTag) or isSticky) then
                -- Only include in focus list if it actually belongs to the current context.
                -- This prevents "leaking" windows from other tags into the cycle if they
                -- haven't been parked off-screen yet or were manually moved.
                table.insert(toAdd, win)
                seenIds[id] = true
            end
        end
    end
    table.sort(toAdd, function(a, b) return a:id() < b:id() end)
    for _, win in ipairs(toAdd) do
        table.insert(list, win)
    end

    return list
end

-- =============================================================================
-- Master Width Management
-- =============================================================================

function M.resetMasterWidthIfNeeded(tag)
    tag = tag or state.currentTag
    local windows = M.getTiledWindows(tag)
    if #windows <= 1 then
        state.masterWidths[tag] = config.defaultMasterWidth
        state.triggerSave()
    end
end

-- =============================================================================
-- Dock Detection
-- =============================================================================

-- Dock orientation, refreshed asynchronously in the background.
--
-- This used to be read on first use with a blocking hs.execute (~34 ms on the main thread,
-- inside the windowFocused path) and then cached for the entire process lifetime — so moving
-- the dock silently broke dock-click tag switching until Hammerspoon was reloaded.
-- Now: never blocks, and picks up a moved dock within DOCK_REFRESH.
local cachedDockPos = "bottom"
local DOCK_REFRESH = 600
local dockPosTimer = nil   -- module-level: Hammerspoon GCs timers without a live reference

local function refreshDockPos()
    hs.task.new("/usr/bin/defaults", function(_, stdOut)
        -- Absent key (the default, bottom) yields empty output; keep the previous value then.
        local v = (stdOut or ""):gsub("%s+", "")
        if v ~= "" then cachedDockPos = v end
    end, { "read", "com.apple.dock", "orientation" }):start()
end

refreshDockPos()
dockPosTimer = hs.timer.new(DOCK_REFRESH, refreshDockPos, true)
dockPosTimer:start()

function M.isMouseInDockArea()
    local mousePos = hs.mouse.absolutePosition()
    local screen = hs.screen.mainScreen()
    local screenFrame = screen:frame()

    local dockPos = cachedDockPos

    local dockThreshold = 90

    if dockPos == "bottom" then
        return mousePos.y >= (screenFrame.y + screenFrame.h - dockThreshold)
    elseif dockPos == "left" then
        return mousePos.x <= (screenFrame.x + dockThreshold)
    elseif dockPos == "right" then
        return mousePos.x >= (screenFrame.x + screenFrame.w - dockThreshold)
    end

    return false
end

-- =============================================================================
-- Utility Functions
-- =============================================================================

-- Windows of every Ghostty process. Launchers now open windows in the running Ghostty
-- (M.launchGhosttyWindow), but a stray `open -n` or a direct binary run still starts another
-- process, and hs.application.get("Ghostty") returns just one of them.
local function ghosttyWindows()
    local wins = {}
    for _, app in ipairs(hs.application.applicationsForBundleID("com.mitchellh.ghostty")) do
        for _, w in ipairs(app:allWindows()) do wins[#wins + 1] = w end
    end
    return wins
end

local function findGhosttyWindow(titleLower)
    for _, w in ipairs(ghosttyWindows()) do
        local wid = w:id()
        if wid and wid > 0 and (w:title() or ""):lower():find(titleLower, 1, true) then return w end
    end
    return nil
end

-- Placement is chosen from the tag, not from whatever app the launch just focused.
function M.floatCentered(w, sizeFactor, screen, focus)
    local wid = w:id()
    screen = screen or state.getScreenForTag(M.currentTag())
    if not wid or wid == 0 or not screen then return end
    state.floatingOverrides[wid] = true
    local area = screen:frame()
    local newW = math.floor(area.w * sizeFactor)
    local newH = math.floor(area.h * sizeFactor)
    local frame = {
        x = area.x + math.floor((area.w - newW) / 2),
        y = area.y + math.floor((area.h - newH) / 2),
        w = newW, h = newH,
    }
    w:setFrame(frame)
    if M.isParked(w, wid) then state.floatingCache[tostring(wid)] = frame end
    if focus ~= false then
        state.lastIntendedFocusId = wid
        w:raise()
        w:focus()
    end
end

-- Capture the tag at invocation. At placement time its screen mapping is refreshed
-- so a disconnect doesn't leave a stale work area. Never raise a delayed popup over
-- a new context, nor relocate a window that the user has since moved to another tag.
function M.placePopup(win, sizeFactor, tag)
    local id = win:id()
    if not id or id == 0 then return end
    local assigned = state.tags[id]
    if assigned and assigned ~= tag then return end
    state.floatingOverrides[id] = true
    if not assigned then M.registerWindow(win, nil, tag) end
    if state.tags[id] ~= tag then return end
    local current = tag == M.currentTag()
    if current or require("nanowm.layout").visibleTagFrames()[tag] then
        M.floatCentered(win, sizeFactor, state.getScreenForTag(tag), current)
    end
end

-- Float, centre and focus the first Ghostty window whose title contains `titleLower`. Polls
-- because the window appears after launch, and its title is set only once its command starts:
-- the window is first classified (tiled) under a generic title, so the title-based float rule
-- alone leaves it floating at its tiled frame. `onDone(found)` runs when polling ends.
local function floatTerminalWindow(titleLower, sizeFactor, tag, onDone)
    local attempts = 0
    local function poll()
        attempts = attempts + 1
        if attempts > 20 then
            if onDone then onDone(false) end
            return
        end
        local w = findGhosttyWindow(titleLower)
        if not w then
            hs.timer.doAfter(0.2, poll)
            return
        end
        M.placePopup(w, sizeFactor, tag)
        if onDone then onDone(true) end
    end
    poll()
end

-- Sync dashboard launcher. Was three identical copies of a blocking hs.execute across
-- keybinds.lua (x2) and menus.lua, each with a leftover > /tmp/syncmon_hs.log redirect.
local syncMonLaunching = false

function M.launchSyncMon()
    -- Already open: bring it here rather than starting another instance.
    local existing = findGhosttyWindow("syncmon dashboard")
    if existing then
        require("nanowm.actions").bringWindowToCurrentContext(existing, 0.8)
        return
    end
    -- Repeat presses while the first launch is still coming up would each start one more.
    if syncMonLaunching then return end
    syncMonLaunching = true

    local tag = M.currentTag()
    hs.alert.show("🚀 Launching Sync Dashboard...")
    M.launchGhosttyWindow({ title = "SyncMon Dashboard", command = "syncmon", float = 0.8 })
    floatTerminalWindow("syncmon dashboard", 0.8, tag, function() syncMonLaunching = false end)
end

function M.launchTask(cmd, args, onExit)
    state.launching = true
    local task = hs.task.new(cmd, onExit, args)
    local started = task and task:start()
    -- Anchored: hs.timer.doAfter's timer is not retained for us. Unreferenced, it was collected
    -- before firing, leaving state.launching true forever: focus events were then dropped from
    -- the tag history and the focus resolver rescheduled itself every 0.3 s.
    if state.launchTimer then state.launchTimer:stop() end
    state.launchTimer = hs.timer.doAfter(2.0, function()
        state.launchTimer = nil
        state.launching = false
    end)
    return started
end

-- `open -a <app> [--args ...]`, recorded as a deliberate launch: if the app's window is on
-- another tag, the focus resolver follows it there instead of treating the focus change as
-- unrequested and pulling focus back. See watchers._crossTagIntent. No -n: this activates a
-- running instance (for a single-instance app like Slack, -n spawned a whole second process
-- just to hand off to the first).
function M.launchApp(appName, appArgs)
    state.launchIntent = { app = appName, t = hs.timer.secondsSinceEpoch() }
    local args = { "-a", appName }
    if appArgs then
        args[#args + 1] = "--args"
        for _, a in ipairs(appArgs) do args[#args + 1] = a end
    end
    M.launchTask("/usr/bin/open", args)
end

-- New window in the running Ghostty, via the ghostty-window script. Every `open -n -a Ghostty`
-- process gets its own Dock tile, and a Dock restart (each darwin-rebuild switch) folds them all
-- into one tile owned by one process: when that one quits, the rest have no Dock icon.
-- opts.command runs in a login zsh and the window closes when it exits. opts.title is not pinned
-- like `ghostty --title`: a program that sets the terminal title (yazi) replaces it. opts.float (a size factor) floats and centres the window as
-- soon as it is created; see M.claimPendingTerminalFloat.
function M.launchGhosttyWindow(opts)
    opts = opts or {}
    local onExit, pending = opts.onExit
    if opts.float then
        pending = { size = opts.float, tag = opts.tag or M.currentTag(), t = hs.timer.secondsSinceEpoch() }
        state.pendingTerminalFloat = pending
        onExit = function(code, stdout, stderr)
            if code ~= 0 and state.pendingTerminalFloat == pending then state.pendingTerminalFloat = nil end
            if opts.onExit then opts.onExit(code, stdout, stderr) end
        end
    end
    local args = {}
    if opts.title then table.insert(args, "--title"); table.insert(args, opts.title) end
    if opts.cwd then table.insert(args, "--cwd"); table.insert(args, opts.cwd) end
    if opts.command then table.insert(args, "--"); table.insert(args, opts.command) end
    local started = M.launchTask(config.ghosttyWindowBin, args, onExit)
    if not started and pending and state.pendingTerminalFloat == pending then state.pendingTerminalFloat = nil end
    return started
end

-- Called by windowCreated before a window is first tiled. The title-based float rule only
-- catches a popup once its command has set the title, by which point it has been tiled and then
-- visibly jumps to the centre. Instead, the first Ghostty window created within 3 s of a popup
-- launch is taken to be that popup and floated straight away.
function M.claimPendingTerminalFloat(win)
    local pending = state.pendingTerminalFloat
    if not pending then return end
    if hs.timer.secondsSinceEpoch() - pending.t > 3 then
        state.pendingTerminalFloat = nil
        return
    end
    local app = win:application()
    if not app or app:bundleID() ~= "com.mitchellh.ghostty" then return end
    state.pendingTerminalFloat = nil
    M.placePopup(win, pending.size, pending.tag)
end

function M.openInTerminal(command, sizeFactor, tag)
    -- Shell kept open after the TUI exits; common paths where wifitui or blueutil-tui live.
    local shellCmd = string.format("export PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:/run/current-system/sw/bin; %s; exec zsh", command)
    tag = tag or M.currentTag()
    M.launchGhosttyWindow({ title = command, command = shellCmd, float = sizeFactor, tag = tag })
    if sizeFactor then floatTerminalWindow(command:lower(), sizeFactor, tag) end
end

function M.toggleFineTune()
    -- FineTune is a menu-bar app. We'll try multiple ways to trigger it.
    local app = hs.application.get("FineTune")
    if app then
        app:activate()

        -- Try clicking the status item (menu bar 2) by name or index
        -- If the menu bar is hidden, we might need to be more aggressive
        local script = [[
            tell application "System Events"
                tell process "FineTune"
                    -- Try to find the status item in menu bar 2
                    try
                        -- Method 1: Click the first item in the status area (menu bar 2)
                        click menu bar item 1 of menu bar 2
                    on error
                        try
                            -- Method 2: If menu bar 2 fails, try menu bar 1 (sometimes apps behave differently)
                            click menu bar item 1 of menu bar 1
                        end try
                    end try
                end tell
            end tell
        ]]
        hs.osascript.applescript(script)

        -- Fallback: If it has windows now, center them
        hs.timer.doAfter(0.5, function()
            local wins = app:allWindows()
            if #wins > 0 then
                local win = wins[1]
                win:raise()
                win:focus()
                if M.isFloating(win) then
                    local screen = win:screen():frame()
                    local frame = win:frame()
                    win:setFrame({
                        x = screen.x + (screen.w - frame.w) / 2,
                        y = screen.y + (screen.h - frame.h) / 2,
                        w = frame.w,
                        h = frame.h
                    })
                end
            end
        end)
    else
        -- If not running, launch it
        hs.application.launchOrFocus("FineTune")
    end
end

return M
