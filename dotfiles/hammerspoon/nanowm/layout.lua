-- =============================================================================
-- NanoWM Layout Engine
-- Tiling logic, window positioning, and layout management
-- =============================================================================

local config = require("nanowm.config")
local state = require("nanowm.state")
local core = require("nanowm.core")
local profiler = require("nanowm.profiler")

local M = {}

-- Forward declarations for integration callbacks
M.onTileComplete = nil -- Set by integrations module

-- Where hidden windows are parked. macOS clamps this to ~40 px of on-screen visibility, so the
-- resulting frame is NOT this value — never test against it to decide if a window is parked;
-- use core.isParked() instead.
local PARK_COORD = 100000

-- Where to park a hidden window of frame `f`. macOS never leaves a window entirely off-screen;
-- it clamps it so a ~40 px corner stays visible on the nearest screen. Parking at PARK_COORD
-- therefore always landed in the bottom-right corner of the whole screen arrangement, which
-- with a monitor to the right is that monitor's corner: slivers of every hidden window from
-- the laptop's tags piled up on it. Park just past the bottom-right or bottom-left corner of the
-- window's own tag screen instead, whichever side has no other screen. With a single screen this
-- is the bottom-right corner, as before.
local function parkPoint(win, f, screenFrames)
    local tag = state.tags[win:id()]
    local screen = tag and state.getScreenForTag(tag)
    local sf = screen and screen:frame()
    if not sf then return PARK_COORD, PARK_COORD end
    local y = sf.y + sf.h - 1
    for _, x in ipairs({ sf.x + sf.w - 1, sf.x - f.w + 1 }) do
        local rect = { x = x, y = y, w = f.w, h = f.h }
        local clear = true
        for _, o in ipairs(screenFrames) do
            local own = o.x == sf.x and o.y == sf.y and o.w == sf.w and o.h == sf.h
            if not own and core.overlapsScreen(nil, rect, { o }) > 0 then clear = false; break end
        end
        if clear then return x, y end
    end
    return PARK_COORD, PARK_COORD
end

-- =============================================================================
-- Tile Geometry
--
-- Shared by performTile/applyLayout (which place windows) and handleManualResize (which turns a
-- window size back into a ratio). They used to disagree: the resize handler divided by the bare
-- screen frame while the layout had used a smaller area (bar, special padding, border gap), so
-- every tile read back as a slightly smaller ratio and windows shrank step by step.
-- =============================================================================

-- A tag's frame on `screen`: the screen minus the sketchybar strip on screens that carry it.
local function tileFrame(screen)
    local f = screen:frame()
    if state.sketchybarEnabled then
        local name = screen:name()
        if name ~= "Built-in Retina Display" and name ~= "Color LCD" then
            f.y = f.y + config.sketchybarHeight
            f.h = f.h - config.sketchybarHeight
        end
    end
    return f
end

local function specialFrame(frame)
    local pad = config.specialPadding
    return {
        x = frame.x + pad,
        y = frame.y + pad,
        w = math.max(100, frame.w - (pad * 2)),
        h = math.max(100, frame.h - (pad * 2)),
    }
end

-- The area applyLayout lays `count` windows of `tag` out in, given the tag's frame.
local function workAreaFor(area, tag, count)
    local screenGap = 0
    -- Only add screen gaps if borders are enabled and we are in a tiled layout with multiple windows
    if state.bordersEnabled and not state.tagFullscreenState[tag]
        and state.getLayout(tag) ~= "mono" and count > 1 then
        screenGap = config.borderWidth
    end
    return {
        x = area.x + screenGap,
        y = area.y + screenGap,
        w = area.w - (screenGap * 2),
        h = area.h - (screenGap * 2),
    }
end

-- The work area `tag` is tiled into right now, or nil without screens.
function M.layoutArea(tag, count)
    local screen = state.getScreenForTag(tag)
    if not screen then return nil end
    local area = tileFrame(screen)
    if tag == state.special.tag then area = specialFrame(area) end
    return workAreaFor(area, tag, count)
end

-- =============================================================================
-- Debounced Tile Timer
-- =============================================================================

-- Build from the live power profile, not a hardcoded battery constant.
-- onPowerChange() only adjusts this timer on an actual AC<->battery transition, so a
-- machine that boots on AC and stays plugged in would otherwise keep the slower battery
-- delay for the entire session.
local tileTimer = hs.timer.delayed.new(state.perfProfile().tileDelay, function()
    profiler.wrap("performTile", function() M.performTile() end)()
end)

function M.rebuildTileTimer()
    tileTimer:setDelay(state.perfProfile().tileDelay)
end

-- Reusable timer for raising special-tag windows after tile settles
local specialRaiseTimer -- forward-declared so the callback can close over it
specialRaiseTimer = hs.timer.delayed.new(0.1, function()
    -- Get all windows assigned to the special tag
    local function raiseAll()
        local watchers = require("nanowm.watchers")
        if watchers.axBlocked() then return end
        for _, win in ipairs(watchers.getManagedWindows()) do
            local id = win:id()
            local onSpecial = (state.tags[id] == state.special.tag)
            local isSummoned = (state.lastIntendedFocusId == id)

            if onSpecial or isSummoned then
                if not core.isParked(win, id) then win:raise() end
            end
        end
    end

    raiseAll()
    -- Second pass to ensure they stay on top of any late-activations
    hs.timer.doAfter(0.1, raiseAll)
end)

function M.tile()
    tileTimer:start()
end

-- =============================================================================
-- Raise Floating Windows
-- =============================================================================

function M.raiseFloating()
    local floatingWins = {}

    -- Set of tags visible right now. core.classifyWindow() adds the special tag itself when
    -- special mode is active, so it does not need to be injected here.
    local visibleTags = {}
    for _, tag in ipairs(state.activeTags) do
        visibleTags[tag] = true
    end

    for _, win in ipairs(require("nanowm.watchers").getManagedWindows()) do
        local isVisible, isFloat = core.classifyWindow(win, visibleTags)
        if isVisible and isFloat and not core.isParked(win) then
            table.insert(floatingWins, win)
        end
    end

    for _, win in ipairs(floatingWins) do
        win:raise()
    end

    if state.special.active then
        for _, win in ipairs(core.getTiledWindows(state.special.tag)) do
            if not core.isParked(win) then
                win:raise()
            end
        end
    end
end

-- Which tags are shown right now, as { [tag] = frame it is tiled into }. Several active tags can
-- map to one screen (a single monitor, or more active tags than monitors): the current tag wins
-- its screen, otherwise the first one in activeTags. The special tag, when open, is on the
-- primary screen. Shared with the regression suite, which has to judge visibility like this.
function M.visibleTagFrames()
    local visibleTags = {}
    -- Determine which tags should be visible on which screen frame
    for _, tag in ipairs(state.activeTags) do
        local targetScreen = state.getScreenForTag(tag)
        if targetScreen then
            local f = tileFrame(targetScreen)
            -- If multiple tags map to same screen (e.g. 1 screen setup), 
            -- prioritize the global currentTag or the one that appears first in activeTags
            if not visibleTags[tag] then
                -- Check if another tag already occupies this screen's space
                local screenOccupied = false
                for _, existingFrame in pairs(visibleTags) do
                    if existingFrame.x == f.x and existingFrame.y == f.y then
                        screenOccupied = true; break
                    end
                end

                -- Special logic: if it's the global currentTag, it MUST be visible
                if tag == state.currentTag or not screenOccupied then
                    -- If it's the currentTag, it kicks out whatever was on that screen
                    if tag == state.currentTag then
                        for t2, f2 in pairs(visibleTags) do
                            if f2.x == f.x and f2.y == f.y then visibleTags[t2] = nil end
                        end
                    end
                    visibleTags[tag] = f
                end
            end
        end
    end

    if state.special.active then
        local primary = hs.screen.allScreens()[1]
        visibleTags[state.special.tag] = primary and tileFrame(primary) or { x = 0, y = 0, w = 1920, h = 1080 }
    end
    return visibleTags
end

-- PHASE 2 for one window: park `win` off-screen unless it already is. Separate so the spec can
-- drive it with a stub window.
local function parkHidden(win, screenFrames)
    local id = win:id()
    local ws = state.windowState[id] or {}

    -- A window is parked only when it is flagged hidden AND it is actually off-screen.
    --
    -- The flag alone used to be enough, and isParked() still trusts it for reads,
    -- because a genuine park is clamped by macOS to a ~40px on-screen corner that no
    -- coordinate test could spot. But that authority goes stale when some other party
    -- moves a hidden window back on-screen without a nanowm setFrame -- the canonical
    -- case is exiting NATIVE full-screen, which macOS undoes with no frame event to us.
    -- The window then sits on-screen while isHidden is still true, so every subsequent
    -- tile trusts the stale flag and never re-parks it, leaving it bleeding full-size
    -- onto whatever tag owns that screen. Re-park whenever the window is genuinely on
    -- screen; a real park overlaps the screen by a hair (~0.003), so it is never
    -- mistaken for one that needs it (no flicker on correctly-parked windows).
    --
    -- That check used to read every hidden window's frame on every tile (each focus
    -- change), an AX read per window. Now only windows flagged `recheck` are read: set
    -- by the watchers when a hidden window moves or goes native-fullscreen, and for all
    -- hidden windows once a minute by _resync (exiting native fullscreen fires no event).
    -- A window still in native fullscreen lives in its own Space and can't be parked;
    -- it stays flagged so the tile after it leaves fullscreen re-parks it.
    local f, needPark
    if not ws.isHidden then
        f, needPark = win:frame(), true
    elseif ws.recheck then
        f = win:frame()
        if win:isFullScreen() then
            needPark = false
        else
            ws.recheck = nil
            needPark = core.overlapsScreen(win, f, screenFrames) >= 0.2
        end
    else
        needPark = false
    end

    if needPark then
        local idStr = tostring(id)

        -- No coordinate test for "already parked": needPark already accounts for a stale
        -- flag. The old `f.x < 90000` guard could never fail anyway (macOS clamps parked
        -- windows to ~screenWidth-40). `f` is the frame read once above and reused for
        -- both the overlap test and the park below, so a re-park is a single AX read.
        if f.w > 0 and f.h > 0 then
            -- Free tags keep windows where the user put them: remember the spot before
            -- parking, so switching back restores it. It was only recorded when free mode
            -- was turned on, so later arrangements snapped back on every return.
            local winTag = state.tags[id]
            if not ws.isHidden and winTag and state.isTagFree(winTag) and not core.isFloating(win) then
                state.freeTagPositions[winTag] = state.freeTagPositions[winTag] or {}
                state.freeTagPositions[winTag][id] = { x = f.x, y = f.y, w = f.w, h = f.h }
            end
            -- Remember where a floating window really was so PHASE 4 can restore its size.
            -- Previously gated on `f.x < 10000`, which a clamped parked position (1472)
            -- also satisfied — so a re-park could overwrite the cache with the parked
            -- position and the float would come back jammed against the screen edge.
            -- Only on the first park: a re-park (stale flag, recheck) finds the window where
            -- something else put it, not where the user left it. Firefox pulls a parked
            -- window fully on-screen when it activates it, flush with the screen's
            -- bottom-right corner; caching that made the float reopen there for good.
            if core.isFloating(win) and not ws.isHidden then
                state.floatingCache[idStr] = { x = f.x, y = f.y, w = f.w, h = f.h }
            end

            f.x, f.y = parkPoint(win, f, screenFrames)
            win:setFrame(f)
        end
        ws.isHidden = true
        state.windowState[id] = ws
    end
end
M._parkHidden = parkHidden

-- =============================================================================
-- Main Tile Function
-- =============================================================================

function M.performTile()
    local watchers = require("nanowm.watchers")
    if watchers.axBlocked() then return end
    local allWins = watchers.getManagedWindows()
    watchers.augmentAllWins(allWins)
    if watchers.axBlocked() then return end -- the scan itself can trip the breaker
    state.lastTileTime = hs.timer.secondsSinceEpoch()
    local toHide = {}
    local toFloat = {}

    local screens = hs.screen.allScreens()
    local screenCount = #screens
    local primaryScreen = screens[1]
    local primaryFrame = primaryScreen and tileFrame(primaryScreen) or {x=0,y=0,w=1920,h=1080}
    -- Screen frames, built once per tile. PHASE 2 uses these for the stale-park
    -- overlap test, so the per-window loop must not re-enumerate screens.
    local screenFrames = {}
    for _, s in ipairs(screens) do
        screenFrames[#screenFrames + 1] = s:frame()
    end

    local visibleTags = M.visibleTagFrames()
    -- PHASE 1: CLASSIFICATION
    for _, win in ipairs(allWins) do
        local id = win:id()
        if not state.tags[id] then
            core.registerWindow(win)
        end

        -- Classified via core so this and raiseFloating() cannot drift apart.
        local isVisible, isFloat = core.classifyWindow(win, visibleTags)

        if not state.windowState[id] then
            state.windowState[id] = { isHidden = false }
        end

        if isVisible then
            if isFloat then
                table.insert(toFloat, win)
            end
        else
            table.insert(toHide, win)
        end
    end

    -- PHASE 2: HIDE
    for _, win in ipairs(toHide) do
        parkHidden(win, screenFrames)
    end

    -- PHASE 3: TILE BACKGROUND
    for tag, frame in pairs(visibleTags) do
        if tag ~= state.special.tag then
            local backgroundWindows = core.getTiledWindows(tag, allWins)
            if not state.isTagFree(tag) then
                M.applyLayout(backgroundWindows, frame, false, tag, allWins)
            else
                for _, win in ipairs(backgroundWindows) do
                    local id = win:id()
                    if state.windowState[id] and state.windowState[id].isHidden then
                        local cached = state.freeTagPositions[tag] and state.freeTagPositions[tag][id]
                        if cached then
                            win:setFrame(cached)
                        else
                            win:setFrame({
                                x = frame.x + (frame.w - frame.w*0.7)/2,
                                y = frame.y + (frame.h - frame.h*0.7)/2,
                                w = frame.w*0.7, h = frame.h*0.7
                            })
                        end
                        state.windowState[id].isHidden = false
                    end
                end
            end
        end
    end

    -- PHASE 3.5: TILE SPECIAL TAG
    if state.special.active then
        local frame = visibleTags[state.special.tag]
        local specialWindows = core.getTiledWindows(state.special.tag, allWins)
        if not state.isTagFree(state.special.tag) then
            M.applyLayout(specialWindows, specialFrame(frame), true, state.special.tag, allWins)
        else
            for _, win in ipairs(specialWindows) do
                local id = win:id()
                if state.windowState[id] and state.windowState[id].isHidden then
                    local cached = state.freeTagPositions[state.special.tag]
                        and state.freeTagPositions[state.special.tag][id]
                    if cached then
                        win:setFrame(cached)
                    else
                        win:setFrame({
                            x = frame.x + (frame.w - frame.w*0.7)/2,
                            y = frame.y + (frame.h - frame.h*0.7)/2,
                            w = frame.w*0.7, h = frame.h*0.7
                        })
                    end
                    state.windowState[id].isHidden = false
                end
            end
        end

        for _, win in ipairs(specialWindows) do
            win:raise()
        end
    end

    -- PHASE 4: FLOAT RESTORE
    for _, win in ipairs(toFloat) do
        local id = win:id()
        local idStr = tostring(id)
        local onSpecial = (state.tags[id] == state.special.tag)
        local shouldRaise = state.windowState[id].isHidden or (state.lastIntendedFocusId == id) or onSpecial

        if shouldRaise then
            if state.windowState[id].isHidden then
                local saved = state.floatingCache[idStr]
                local winTag = state.tags[id]
                local targetFrame = visibleTags[winTag] or primaryFrame

                -- Only w/h are used below; saved.x/y are not a position source. The old
                -- `saved.x < 10000` validity test is redundant now that a parked position can
                -- no longer be written into the cache.
                if saved and saved.w > 0 and saved.h > 0 then
                    -- Use saved x/y only when that spot is mostly on the target screen. The old
                    -- test only rejected positions past the bottom-right corner (parked coords),
                    -- so a float last seen on a monitor left of or above this one (negative x/y)
                    -- came back there after that monitor was unplugged, squeezed at the edge.
                    local useSavedXY = type(saved.x) == "number" and type(saved.y) == "number"
                        and core.overlapsScreen(nil, { x = saved.x, y = saved.y, w = saved.w, h = saved.h },
                            { targetFrame }) >= 0.5
                    win:setFrame({
                        x = useSavedXY and saved.x or (targetFrame.x + (targetFrame.w - saved.w) / 2),
                        y = useSavedXY and saved.y or (targetFrame.y + (targetFrame.h - saved.h) / 2),
                        w = saved.w,
                        h = saved.h
                    })
                else
                    local w, h = targetFrame.w * 0.7, targetFrame.h * 0.7
                    win:setFrame({
                        x = targetFrame.x + (targetFrame.w - w) / 2,
                        y = targetFrame.y + (targetFrame.h - h) / 2,
                        w = w,
                        h = h
                    })
                end
            end
            state.windowState[id].isHidden = false
            win:raise()
        end
    end

    -- PHASE 5: ENSURE SPECIAL WINDOWS ON TOP
    if state.special.active then
        specialRaiseTimer:start()
    end

    -- Call integration callbacks
    if M.onTileComplete then
        M.onTileComplete()
    end
end

-- =============================================================================
-- Apply Layout
-- =============================================================================

function M.applyLayout(windows, area, isSpecial, tag, allWins)
    local count = #windows
    if count == 0 then
        return
    end

    local currentLayout = state.getLayout(tag)
    local innerGap = state.gap
    local workArea = workAreaFor(area, tag, count)

    local function setFrameSmart(win, newFrame)
        if not newFrame or newFrame.w <= 0 or newFrame.h <= 0 then
            return
        end

        local id = win:id()
        if state.windowState[id] then
            state.windowState[id].isHidden = false
        end

        local f = win:frame()
        if
            math.abs(f.x - newFrame.x) > 1
            or math.abs(f.y - newFrame.y) > 1
            or math.abs(f.w - newFrame.w) > 1
            or math.abs(f.h - newFrame.h) > 1
        then
            win:setFrame(newFrame)
        end
    end

    -- Fullscreen mode (Alt+F), per tag. This read the single global state.isFullscreen, so the
    -- focused tag's mode was applied to every visible tag (the other monitor's too), and it was
    -- skipped for special windows, so Alt+F there changed nothing visible.
    if state.tagFullscreenState[tag] then
        for _, win in ipairs(windows) do
            setFrameSmart(win, { x = area.x, y = area.y, w = area.w, h = area.h })
        end
        return
    end

    -- Mono (formerly monocle)
    if currentLayout == "mono" then
        for _, win in ipairs(windows) do
            setFrameSmart(win, {
                x = workArea.x,
                y = workArea.y,
                w = workArea.w,
                h = workArea.h,
            })
        end
        return
    end

    -- Scrolling (Niri-style horizontal ribbon)
    if currentLayout == "scrolling" then
        -- For scrolling, we use creation order for stability
        local windowsInOrder = core.getWindowsInCreationOrder(tag, allWins)
        if #windowsInOrder == 0 then return end

        local focused = hs.window.focusedWindow()
        local focusedId = focused and focused:id()
        local lastFocusedId = state.tagLastFocused[tag]

        local targetIdx = 1
        for i, win in ipairs(windowsInOrder) do
            local wid = win:id()
            if wid == focusedId then
                targetIdx = i
                break
            elseif wid == lastFocusedId then
                targetIdx = i
            end
        end

        -- Calculate total width of windows to the left of targetIdx
        local leftWidth = 0
        for i = 1, targetIdx - 1 do
            local winWidthRatio = state.windowWidths[windowsInOrder[i]:id()] or 0.7
            leftWidth = leftWidth + (workArea.w * winWidthRatio) + innerGap
        end

        -- Center the target window
        local targetWinWidthRatio = state.windowWidths[windowsInOrder[targetIdx]:id()] or 0.7
        local targetWinWidth = workArea.w * targetWinWidthRatio
        local targetX = workArea.x + (workArea.w - targetWinWidth) / 2

        -- Starting X for the very first window
        local currentX = targetX - leftWidth

        -- Columns placed past the screen edge would show up on a neighbouring monitor (macOS
        -- only pulls back windows that are entirely off every screen), on top of its tag.
        -- Park those instead.
        local otherScreens = {}
        local cx, cy = workArea.x + workArea.w / 2, workArea.y + workArea.h / 2
        for _, s in ipairs(hs.screen.allScreens()) do
            local fr = s:frame()
            if not (cx >= fr.x and cx < fr.x + fr.w and cy >= fr.y and cy < fr.y + fr.h) then
                otherScreens[#otherScreens + 1] = fr
            end
        end

        for _, win in ipairs(windowsInOrder) do
            local winWidthRatio = state.windowWidths[win:id()] or 0.7
            local winWidth = workArea.w * winWidthRatio
            local frame = { x = currentX, y = workArea.y, w = winWidth, h = workArea.h }
            if #otherScreens > 0 and core.overlapsScreen(nil, frame, otherScreens) > 0 then
                local id = win:id()
                local ws = state.windowState[id] or {}
                local f = win:frame()
                if not ws.isHidden or core.overlapsScreen(win, f) >= 0.2 then
                    local frames = {}
                    for _, s in ipairs(hs.screen.allScreens()) do frames[#frames + 1] = s:frame() end
                    local px, py = parkPoint(win, f, frames)
                    win:setFrame({ x = px, y = py, w = f.w, h = f.h })
                    ws.isHidden = true
                    state.windowState[id] = ws
                end
            else
                setFrameSmart(win, frame)
            end
            currentX = currentX + winWidth + innerGap
        end
        return
    end

    -- Tiling layouts (Vertical/Horizontal)
    local masterWin = windows[1]
    if count == 1 then
        setFrameSmart(masterWin, {
            x = workArea.x,
            y = workArea.y,
            w = workArea.w,
            h = workArea.h,
        })
    elseif currentLayout == "horizontal" then
        local masterHeight = state.getMasterWidth(tag) -- Reusing masterWidth for height in horizontal
        local availH = workArea.h - innerGap
        local mh = math.floor(availH * masterHeight)

        setFrameSmart(masterWin, {
            x = workArea.x,
            y = workArea.y,
            w = workArea.w,
            h = mh,
        })

        local sy = workArea.y + mh + innerGap
        local sh = availH - mh

        local stackWindows = count - 1
        local stackTotalWidth = workArea.w - ((stackWindows - 1) * innerGap)
        local sw = math.floor(stackTotalWidth / stackWindows)

        for i = 2, count do
            local stackIndex = i - 2
            local xPos = workArea.x + (stackIndex * (sw + innerGap))
            local wSize = sw

            if i == count then
                wSize = (workArea.x + workArea.w) - xPos
            end

            setFrameSmart(windows[i], {
                x = xPos,
                y = sy,
                w = wSize,
                h = sh,
            })
        end
    else -- Default to Vertical (formerly tile)
        local masterWidth = state.getMasterWidth(tag)
        local availW = workArea.w - innerGap
        local mw = math.floor(availW * masterWidth)

        setFrameSmart(masterWin, {
            x = workArea.x,
            y = workArea.y,
            w = mw,
            h = workArea.h,
        })

        local sx = workArea.x + mw + innerGap
        local sw = availW - mw

        local stackWindows = count - 1
        local stackTotalHeight = workArea.h - ((stackWindows - 1) * innerGap)
        local sh = math.floor(stackTotalHeight / stackWindows)

        for i = 2, count do
            local stackIndex = i - 2
            local yPos = workArea.y + (stackIndex * (sh + innerGap))
            local hSize = sh

            if i == count then
                hSize = (workArea.y + workArea.h) - yPos
            end

            setFrameSmart(windows[i], {
                x = sx,
                y = yPos,
                w = sw,
                h = hSize,
            })
        end
    end
end

-- =============================================================================
-- Manual Resize Handler
-- =============================================================================

function M.handleManualResize()
    local tag = state.special.active and state.special.tag or state.currentTag
    local currentLayout = state.getLayout(tag)

    if state.tagFullscreenState[tag] or currentLayout == "mono" then
        return
    end

    if state.isTagFree(tag) then
        return
    end

    local windows = core.getTiledWindows(tag)
    if #windows == 0 then
        return
    end

    -- Ratios are taken against the area the layout actually used, so a window the layout just
    -- placed reads back as the ratio it was placed with (see "Tile Geometry").
    local area = M.layoutArea(tag, #windows)
    if not area then return end
    local gap = state.gap

    if currentLayout == "scrolling" then
        local focused = hs.window.focusedWindow()
        if not focused or core.isFloating(focused) then return end

        local f = focused:frame()
        local newWidthRatio = f.w / area.w
        newWidthRatio = math.max(0.1, math.min(1.0, newWidthRatio))

        local currentRatio = state.windowWidths[focused:id()] or 0.7
        if math.abs(newWidthRatio - currentRatio) > 0.02 then
            state.windowWidths[focused:id()] = newWidthRatio
            state.triggerSave()
        end
        return
    end

    if #windows < 2 then return end
    local masterWin = windows[1]
    local masterFrame = masterWin:frame()

    if currentLayout == "horizontal" then
        if math.abs(masterFrame.h - area.h) < 10 then
            return
        end

        local newMasterHeight = masterFrame.h / (area.h - gap)
        newMasterHeight = math.max(0.1, math.min(0.9, newMasterHeight))

        local currentHeight = state.getMasterWidth(tag)
        if math.abs(newMasterHeight - currentHeight) > 0.02 then
            state.setMasterWidth(tag, newMasterHeight)
        end
    else -- vertical
        if math.abs(masterFrame.w - area.w) < 10 then
            return
        end

        local newMasterWidth = masterFrame.w / (area.w - gap)
        newMasterWidth = math.max(0.1, math.min(0.9, newMasterWidth))

        local currentWidth = state.getMasterWidth(tag)
        if math.abs(newMasterWidth - currentWidth) > 0.02 then
            state.setMasterWidth(tag, newMasterWidth)
        end
    end

    M.tile()
end

return M
