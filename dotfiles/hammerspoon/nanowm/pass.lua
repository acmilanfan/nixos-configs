-- =============================================================================
-- NanoWM Pass Integration
-- hs.chooser interface for the pass password manager
-- =============================================================================

local config = require("nanowm.config")
local overlay = require("nanowm.overlay")

local M = {}

local HOME = config.home()
local clipTimer = nil  -- held at module level to survive GC

local function storeDir()
    local env = os.getenv("PASSWORD_STORE_DIR")
    if env and env ~= "" then return env end
    local attr = hs.fs.attributes(HOME .. "/.password-store")
    if attr and attr.mode == "directory" then
        return HOME .. "/.password-store"
    end
    return HOME .. "/configs/secrets/passwords"
end

-- Enumerate store entries asynchronously.
--
-- This was a blocking hs.execute("find ... | sort") on the Alt+Shift+P path, so opening the
-- chooser stalled the Hammerspoon event loop for the duration of a filesystem walk. Now the
-- chooser appears immediately with its two actions and fills in when find returns — the same
-- pattern agents.showMenu() uses. Runs find directly rather than through a shell, and sorts in
-- Lua, so no shell is spawned at all.
local function listEntriesAsync(dir, callback)
    hs.task.new("/usr/bin/find", function(_, stdOut)
        local entries = {}
        for line in (stdOut or ""):gmatch("[^\n]+") do
            local entry = line:sub(#dir + 2, -5)  -- strip the "dir/" prefix and ".gpg" suffix
            if entry ~= "" then
                entries[#entries + 1] = entry
            end
        end
        table.sort(entries)
        callback(entries)
    end, { "-L", dir, "-name", "*.gpg", "-type", "f" }):start()
end

local function buildEntryChoices(entries)
    local choices = {}
    for _, entry in ipairs(entries) do
        local dir, name = entry:match("^(.*)/([^/]+)$")
        table.insert(choices, {
            text    = name or entry,
            subText = dir or "",
            entry   = entry,
        })
    end
    return choices
end

-- POSIX single-quoting: nothing inside '...' is expanded by the shell.
local function shq(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function passEnv()
    local user = os.getenv("USER") or ""
    local paths = table.concat({
        "/etc/profiles/per-user/" .. user .. "/bin",  -- nix-darwin home-manager packages
        HOME .. "/.nix-profile/bin",
        "/run/current-system/sw/bin",
        "/nix/var/nix/profiles/default/bin",
        "/opt/homebrew/bin",
    }, ":")
    return string.format('export PATH=%s:"$PATH"; PASSWORD_STORE_DIR=%s', shq(paths), shq(storeDir()))
end

-- Run `pass <args...>`. Arguments (entry names, key ids) are passed to zsh as positional
-- parameters and expanded as "$@", so they are never parsed as shell code: string.format's
-- %q is Lua quoting, and inside a shell string "$x" or "$(...)" in an entry name would expand.
-- `input`, if given, is written to stdin (stdin is closed afterwards), keeping secrets off argv.
local function passTask(args, callback, input)
    local argv = { "-c", passEnv() .. ' exec pass "$@"', "pass" }
    for _, a in ipairs(args) do argv[#argv + 1] = tostring(a) end
    local task = hs.task.new("/bin/zsh", callback, argv)
    if input then task:setInput(input) end
    task:start()
    return task
end

local function entryExists(entry)
    return hs.fs.attributes(storeDir() .. "/" .. entry .. ".gpg") ~= nil
end

-- pass --force overwrites silently; ask first when the entry already exists.
local function confirmOverwrite(entry)
    if not entryExists(entry) then return true end
    hs.focus()
    return hs.dialog.blockAlert(
        "Overwrite Password",
        "'" .. entry .. "' already exists.\nReplace it? The old password will be lost.",
        "Overwrite", "Cancel") == "Overwrite"
end

-- Ensure .gpg-id exists; if not, prompt the user to run pass init first
local function ensureGpgId(callback)
    local dir = storeDir()
    local f = io.open(dir .. "/.gpg-id", "r")
    if f then f:close(); callback(); return end

    hs.focus()
    local b, keyId = hs.dialog.textPrompt(
        "Initialize Password Store",
        "No .gpg-id found. Enter your GPG key ID or email\n(run `gpg --list-keys` to find it):",
        "", "Initialize", "Cancel")
    if b ~= "Initialize" or keyId == "" then return end

    passTask({ "init", "--", keyId }, function(exitCode, _, stdErr)
        if exitCode ~= 0 then
            hs.alert.show("pass init failed:\n" .. (stdErr or ""), 4)
            return
        end
        hs.alert.show("Store initialized with: " .. keyId, 2)
        callback()
    end)
end

local function runPass(entry, callback)
    passTask({ "show", "--", entry }, function(exitCode, stdOut, stdErr)
        if exitCode ~= 0 then
            hs.alert.show("pass: failed — " .. (stdErr or ""), 3)
            return
        end
        local password = stdOut:match("([^\n]+)")
        if not password or password == "" then
            hs.alert.show("pass: empty entry")
            return
        end
        callback(password, entry)
    end)
end

local function clipAndClear(password, label)
    -- Write password then mark as concealed so Raycast/Vicinae skip recording it
    hs.pasteboard.clearContents()
    hs.pasteboard.writeObjects(password)
    hs.pasteboard.writeDataForUTI("org.nspasteboard.ConcealedType", "", true)
    hs.alert.show("Copied: " .. label, 1.5)
    if clipTimer then clipTimer:stop() end
    clipTimer = hs.timer.doAfter(45, function()
        if hs.pasteboard.getContents() == password then
            hs.pasteboard.setContents("")
            hs.alert.show("pass: clipboard cleared", 1)
        end
        clipTimer = nil
    end)
end

-- Copy the first line to clipboard, auto-clear after 45 s
function M.copyPassword(entry)
    runPass(entry, function(password, name)
        clipAndClear(password, name)
    end)
end

-- Type the first line directly into the focused window
function M.typePassword(entry)
    runPass(entry, function(password)
        hs.timer.doAfter(0.1, function()
            hs.eventtap.keyStrokes(password)
        end)
    end)
end

-- Generate a new random password and save it to the store
function M.generatePassword()
    ensureGpgId(function()
        hs.focus()
        local b1, entryName = hs.dialog.textPrompt(
            "Generate Password", "Entry path (e.g. github/username):", "", "Next", "Cancel")
        if b1 ~= "Next" or entryName == "" then return end

        hs.focus()
        local b2, lengthStr = hs.dialog.textPrompt(
            "Generate Password", "Length:", "20", "Generate", "Cancel")
        if b2 ~= "Generate" then return end

        if not confirmOverwrite(entryName) then return end

        local length = math.max(8, math.min(tonumber(lengthStr) or 20, 128))
        passTask({ "generate", "--force", "--", entryName, math.floor(length) }, function(exitCode, _, stdErr)
            if exitCode ~= 0 then
                hs.alert.show("pass generate failed:\n" .. (stdErr or ""), 4)
                return
            end
            runPass(entryName, function(password, name)
                clipAndClear(password, name .. " (generated)")
            end)
        end)
    end)
end

-- Copy the current TOTP code for an OTP entry
function M.copyOtp(entry)
    passTask({ "otp", "--", entry }, function(exitCode, stdOut, stdErr)
        if exitCode ~= 0 then
            hs.alert.show("pass otp failed:\n" .. (stdErr or ""), 3)
            return
        end
        local code = stdOut:match("([^\n]+)")
        if not code or code == "" then
            hs.alert.show("pass otp: no code returned")
            return
        end
        clipAndClear(code, entry .. " (OTP)")
    end)
end

-- Remove a password from the store (with confirmation)
function M.removePassword(entry)
    hs.focus()
    local b = hs.dialog.blockAlert(
        "Remove Password",
        "Delete '" .. entry .. "' from the store?\nThis cannot be undone.",
        "Remove", "Cancel")
    if b ~= "Remove" then return end

    passTask({ "rm", "--force", "--", entry }, function(exitCode, _, stdErr)
        if exitCode ~= 0 then
            hs.alert.show("pass rm failed:\n" .. (stdErr or ""), 4)
            return
        end
        hs.alert.show("Removed: " .. entry, 2)
    end)
end

-- Add a password manually (entry path + password typed in a dialog)
function M.addPassword()
    ensureGpgId(function()
        hs.focus()
        local b1, entryName = hs.dialog.textPrompt(
            "Add Password", "Entry path (e.g. github/username):", "", "Next", "Cancel")
        if b1 ~= "Next" or entryName == "" then return end

        hs.focus()
        local b2, password = hs.dialog.textPrompt(
            "Add Password", "Password:", "", "Save", "Cancel", true)
        if b2 ~= "Save" or password == "" then return end

        if not confirmOverwrite(entryName) then return end

        -- The password goes in over stdin: never on argv, never in a temp file. The exit code
        -- is pass's own (exec), so a failed insert is reported as a failure.
        passTask({ "insert", "--echo", "--force", "--", entryName }, function(exitCode, _, stdErr)
            if exitCode ~= 0 then
                hs.alert.show("pass insert failed:\n" .. (stdErr or ""), 4)
                return
            end
            hs.alert.show("Saved: " .. entryName, 2)
        end, password .. "\n")
    end)
end

function M.showChooser()
    local screen = overlay.screen()
    local dir = storeDir()
    local attr = hs.fs.attributes(dir)
    if not attr or attr.mode ~= "directory" then
        overlay.alert("pass: store not found:\n" .. dir, nil, screen)
        return
    end

    -- Action chooser shown after an entry is picked
    local actionChooser = hs.chooser.new(function(choice)
        if not choice then return end
        if choice.action == "copy" then
            M.copyPassword(choice.entry)
        elseif choice.action == "type" then
            M.typePassword(choice.entry)
        elseif choice.action == "otp" then
            M.copyOtp(choice.entry)
        elseif choice.action == "remove" then
            M.removePassword(choice.entry)
        end
    end)
    actionChooser:width(30)
    actionChooser:bgDark(true)
    actionChooser:fgColor({ hex = "#FFFFFF" })
    actionChooser:subTextColor({ hex = "#AAAAAA" })

    -- Main chooser: actions at top, then existing entries
    local actionRows = {
        { text = "Generate new password", subText = "Create and save a random password", entry = "__generate__" },
        { text = "Add password manually",  subText = "Type a password to save",           entry = "__add__"      },
    }

    local entryChooser = hs.chooser.new(function(choice)
        if not choice then return end
        if choice.entry == "__generate__" then
            M.generatePassword()
        elseif choice.entry == "__add__" then
            M.addPassword()
        else
            actionChooser:choices({
                { text = "Copy to clipboard", subText = choice.entry, action = "copy",   entry = choice.entry },
                { text = "Copy OTP code",     subText = choice.entry, action = "otp",    entry = choice.entry },
                { text = "Type into window",  subText = choice.entry, action = "type",   entry = choice.entry },
                { text = "Remove from store", subText = choice.entry, action = "remove", entry = choice.entry },
            })
            actionChooser:placeholderText("Action for: " .. choice.entry)
            overlay.showChooser(actionChooser, screen)
        end
    end)
    entryChooser:width(40)
    entryChooser:bgDark(true)
    entryChooser:fgColor({ hex = "#FFFFFF" })
    entryChooser:subTextColor({ hex = "#AAAAAA" })
    entryChooser:choices(actionRows)
    entryChooser:placeholderText("pass: select entry or action...")
    entryChooser:searchSubText(true)
    -- Anchored on M: held only in locals, a GC cycle while they were up could collect them.
    M._shownChoosers = { entryChooser, actionChooser }
    overlay.showChooser(entryChooser, screen)

    -- Fill in the store entries once find returns.
    listEntriesAsync(dir, function(entries)
        if not entryChooser:isVisible() then return end
        local full = { actionRows[1], actionRows[2] }
        for _, c in ipairs(buildEntryChoices(entries)) do
            full[#full + 1] = c
        end
        entryChooser:choices(full)
    end)
end

return M
