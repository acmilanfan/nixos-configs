local overlay = require("nanowm.overlay")

local M = {}
local generation = 0
local placementTimer
local bundleID = "com.vicinaehq.Vicinae"
local bin = "/opt/homebrew/bin/vicinae"

-- macOS Vicinae lacks a monitor argument. Let it show normally, then move only
-- the launcher (Vicinae can also have settings and transient windows open).
local function placeLauncher(token, captured, attempts)
    if token ~= generation then return end
    local screen = overlay.resolveScreen(captured)
    if not screen then return end
    local watchers = require("nanowm.watchers")
    if not (watchers.axBlocked and watchers.axBlocked()) then
        local launcher
        for _, app in ipairs(hs.application.applicationsForBundleID(bundleID)) do
            for _, win in ipairs(app:allWindows()) do
                if win:title() == "Vicinae Launcher" and win:isVisible() then
                    if launcher then return end -- ambiguous, so don't touch either
                    launcher = win
                end
            end
        end
        if launcher then
            if launcher:screen() ~= screen then
                local frame, area = launcher:frame(), screen:frame()
                launcher:setTopLeft({
                    x = area.x + math.max(0, math.floor((area.w - frame.w) / 2)),
                    y = area.y + math.max(0, math.floor((area.h - frame.h) / 3)),
                })
            end
            return
        end
    end
    if attempts > 1 then
        placementTimer = hs.timer.doAfter(0.1, function()
            if token ~= generation then return end
            placementTimer = nil
            placeLauncher(token, captured, attempts - 1)
        end)
    end
end

local function invoke(openURL, closeURL, mode)
    local screen = overlay.screen()
    generation = generation + 1
    local token = generation
    if placementTimer then placementTimer:stop(); placementTimer = nil end
    local script = [=[
        if [[ "$4" == toggle ]] && "$1" state open >/dev/null 2>&1; then
            exec "$1" "$3"
        fi
        "$1" "$2" || exit $?
        if [[ "$4" == toggle ]] || "$1" state open >/dev/null 2>&1; then
            printf 'opened\n'
        fi
    ]=]
    local task = hs.task.new("/bin/zsh", function(code, stdout)
        if token ~= generation or code ~= 0 or stdout ~= "opened\n" then return end
        placementTimer = hs.timer.doAfter(0.1, function()
            if token ~= generation then return end
            placementTimer = nil
            placeLauncher(token, screen, 6)
        end)
    end, { "-c", script, "nanowm-vicinae", bin, openURL, closeURL, mode })
    if task then task:start() end
end

function M.toggle(resetView)
    if resetView then
        invoke("vicinae://open?popToRoot=true", "vicinae://close", "toggle")
    else
        invoke("vicinae://open", "vicinae://close?popToRootType=suspended&clearRootSearch=false", "toggle")
    end
end

function M.toggleClipboard()
    invoke("vicinae://launch/clipboard/history?toggle=true", "", "clipboard")
end

return M
