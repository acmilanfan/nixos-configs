-- Run: hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/nanowm-agents-hook-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, label)
    if got ~= want then
        error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2)
    end
end
local function quiet(fn)
    local old = print
    print = function() end
    local ok, err = pcall(fn)
    print = old
    if not ok then error(err, 0) end
end

local function load_agents()
    local f = { notifications = 0, alerts = {} }
    local fakeHs = {
        shutdownCallback = nil,
        application = {
            frontmostApplication = function()
                return { name = function() return "Ghostty" end }
            end,
        },
        notify = {
            register = function() end,
            new = function()
                f.notifications = f.notifications + 1
                return { send = function() end }
            end,
            defaultNotificationSound = "default",
        },
        alert = {
            show = function(msg) f.alerts[#f.alerts + 1] = msg end,
        },
    }
    local env = setmetatable({ hs = fakeHs }, { __index = _G })
    f.agents = assert(loadfile(root .. "/nanowm/agents.lua", "t", env))()
    f.hs = fakeHs
    return f
end

test("listeners run for needs-input even when focused in a terminal", function()
    local f = load_agents()
    local calls = {}
    f.agents.onStateChange(function(state, name, pane, where, focused)
        calls[#calls + 1] = { state = state, name = name, pane = pane, where = where, focused = focused, which = 1 }
        error("listener boom")
    end)
    f.agents.onStateChange(function(state, name, pane, where, focused)
        calls[#calls + 1] = { state = state, name = name, pane = pane, where = where, focused = focused, which = 2 }
    end)
    quiet(function()
        f.agents.onAgentStateChange("needs-input", "claude", "%1", "sess:win", "1")
    end)
    eq(#calls, 2, "both listeners called despite first throwing")
    eq(calls[1].which, 1, "first listener")
    eq(calls[2].which, 2, "second listener")
    eq(calls[2].state, "needs-input", "state arg")
    eq(calls[2].name, "claude", "name arg")
    eq(calls[2].pane, "%1", "pane arg")
    eq(calls[2].where, "sess:win", "where arg")
    eq(calls[2].focused, "1", "focused arg")
    eq(f.notifications, 0, "focused terminal notification still suppressed")
end)

test("listener errors do not break existing notification and alert behavior", function()
    local f = load_agents()
    local calls = 0
    f.agents.onStateChange(function()
        calls = calls + 1
        error("listener boom")
    end)
    quiet(function()
        f.agents.onAgentStateChange("needs-input", "claude", "%2", "sess:two", "0")
    end)
    eq(calls, 1, "listener called for needs-input")
    eq(f.notifications, 1, "needs-input notification still sent once")
    quiet(function()
        f.agents.onAgentStateChange("done", "claude", "%2", "sess:two", "0")
    end)
    eq(calls, 2, "listener called for done")
    eq(#f.alerts, 1, "done alert still shown")
end)

test("unsubscribe stops listener calls and nil events skip listeners", function()
    local f = load_agents()
    local calls = 0
    local unsub = f.agents.onStateChange(function() calls = calls + 1 end)
    quiet(function()
        f.agents.onAgentStateChange("off", "claude", "%3", "sess:three", "0")
    end)
    eq(calls, 1, "called once before unsubscribe")
    unsub()
    quiet(function()
        f.agents.onAgentStateChange("off", "claude", "%3", "sess:three", "0")
        f.agents.onAgentStateChange(nil, "claude", "%3", "sess:three", "0")
    end)
    eq(calls, 1, "unsubscribe stops calls and nil state guard skips")
end)

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " nanowm agents hook tests passed"
