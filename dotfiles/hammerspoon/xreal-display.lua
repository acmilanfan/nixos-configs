-- Reapply the model's hardware profile and the standard host display profile
-- when the glasses are connected. `glasses-profile auto` also disconnects the
-- built-in panel while the glasses are connected and restores it after unplug.
--
-- `xreal profile apply` sets the onboard screen size/distance/mode/brightness;
-- `glasses-profile auto` reapplies the last Crisp profile used for the model
-- (op-workspace, 1600x900 HiDPI at 120 Hz, the first time) and arranges the
-- external screen above the built-in one (skipped with the lid closed).
-- Only a change in the connected screen set triggers a run; changing a profile
-- in place does not. The built-in panel coming or going during a run (or just
-- after it) is the run's own doing and does not trigger another one, and the
-- hardware profile is only applied when the glasses themselves (re)appear.

local M = {}

local watcher
local debounce
local lastSignature
local lastExternal
local applying = false
local pending = false
-- Built-in-only screen changes before this time come from the last run.
local selfChangeUntil = 0
-- The XREAL name the hardware profile was last applied for.
local handledXreal

local function isBuiltin(name)
    return name:match("^Built%-in") ~= nil
end

-- Returns the signature of all screens and of the external ones only.
local function screenSignatures()
    local all, external = {}, {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        local name = screen:name() or ""
        all[#all + 1] = name
        if not isBuiltin(name) then external[#external + 1] = name end
    end
    table.sort(all)
    table.sort(external)
    return table.concat(all, "|"), table.concat(external, "|")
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
        local command
        if name and name ~= handledXreal then
            local profile = hardwareProfile()
            -- The XREAL USB network interface can take a few seconds to get a
            -- route after a physical reconnect. Retry the hardware profile before
            -- the host preset; the host side still applies if the control channel
            -- never comes up, and the final failure is logged.
            command = "ok=0; for i in 1 2 3 4 5; do "
                .. "if xreal profile apply " .. profile .. " >/dev/null 2>&1; then ok=1; break; fi; "
                .. "sleep 2; done; "
                .. "if [ \"$ok\" -eq 0 ]; then echo '[xreal-display] hardware profile failed after retries' >&2; fi; "
                .. "glasses-profile auto"
        else
            command = "glasses-profile auto"
        end

        handledXreal = name
        applying = true
        hs.task.new("/bin/zsh", function(code, stdout, stderr)
            applying = false
            selfChangeUntil = hs.timer.secondsSinceEpoch() + 3
            if code ~= 0 or stderr ~= "" then
                print("[xreal-display] screen update failed (" .. tostring(code) .. "): "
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
    lastSignature, lastExternal = screenSignatures()
    watcher = hs.screen.watcher.new(function()
        local signature, external = screenSignatures()
        if signature == lastSignature then return end
        local selfInflicted = external == lastExternal
            and (applying or hs.timer.secondsSinceEpoch() < selfChangeUntil)
        lastSignature, lastExternal = signature, external
        if selfInflicted then return end
        schedule()
    end)
    watcher:start()

    -- Apply on startup when the glasses are already connected; also clears a
    -- stale armed marker if they were unplugged while Hammerspoon was off.
    schedule()
end

return M
