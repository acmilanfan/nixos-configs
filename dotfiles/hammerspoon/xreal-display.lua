-- Reapply the model's hardware profile and the standard host display profile
-- when the glasses are connected.
--
-- `xreal profile apply` sets the onboard screen size/distance/mode/brightness;
-- `glasses-profile auto` reapplies the last Crisp profile used for the model
-- (op-workspace, 1600x900 HiDPI at 120 Hz, the first time) and arranges the
-- external screen above the built-in one (skipped with the lid closed).
-- Only a change in the connected screen set triggers a run, so manually chosen
-- settings are not fought on every mode change.

local M = {}

local watcher
local debounce
local lastSignature
local applying = false
local pending = false

local function screenSignature()
    local parts = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        parts[#parts + 1] = screen:name() or ""
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

local function xrealName()
    for _, screen in ipairs(hs.screen.allScreens()) do
        local name = screen:name() or ""
        if name:match("^XREAL") then
            return name
        end
    end
    return nil
end

local function xrealConnected()
    return xrealName() ~= nil
end

-- Daily work profile by default. Apply native-onepro manually after
-- connecting for the 4 m / maximum-canvas immersive setup.
local function hardwareProfile()
    return "work-onepro"
end

local function schedule()
    if debounce then debounce:stop() end
    debounce = hs.timer.doAfter(2, function()
        if applying then
            pending = true
            return
        end
        local name = xrealName()
        if not name then return end

        applying = true
        local profile = hardwareProfile()
        -- The XREAL USB network interface can take a few seconds to get a
        -- route after a physical reconnect. Retry the hardware profile before
        -- the host preset; the host side still applies if the control channel
        -- never comes up, and the final failure is logged.
        local command = "ok=0; for i in 1 2 3 4 5; do "
            .. "if xreal profile apply " .. profile .. " >/dev/null 2>&1; then ok=1; break; fi; "
            .. "sleep 2; done; "
            .. "if [ \"$ok\" -eq 0 ]; then echo '[xreal-display] hardware profile failed after retries' >&2; fi; "
            .. "glasses-profile auto"
        hs.task.new("/bin/zsh", function(code, stdout, stderr)
            applying = false
            if code ~= 0 or stderr ~= "" then
                print("[xreal-display] profile apply failed (" .. tostring(code) .. "): "
                    .. tostring(stderr ~= "" and stderr or stdout))
            end
            if pending then
                pending = false
                schedule()
            end
        end, { "-lc", command }):start()
    end)
end

function M.setup()
    lastSignature = screenSignature()
    watcher = hs.screen.watcher.new(function()
        local signature = screenSignature()
        if signature == lastSignature then return end
        lastSignature = signature
        schedule()
    end)
    watcher:start()

    -- Apply once at startup when the glasses are already connected.
    if xrealConnected() then schedule() end
end

return M
