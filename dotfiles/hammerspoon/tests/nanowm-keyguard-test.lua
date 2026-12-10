-- Run without affecting the live desktop (fake events and timers; nothing is posted):
-- hs -c "return assert(loadfile('$PWD/dotfiles/hammerspoon/tests/nanowm-keyguard-test.lua'))('$PWD/dotfiles/hammerspoon')"
local root = assert(...)
local function eq(got, want, label)
    if got ~= want then error(label .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2) end
end

local guard = assert(loadfile(root .. "/nanowm/keyguard.lua"))()

local DOWN, UP, FLAGS, PROP = 10, 11, 12, 42
local timers, posted

local function ev(t, code)
    local e = { t = t, code = code, props = {} }
    function e:getType() return self.t end
    function e:getKeyCode() return self.code end
    function e:getProperty(p) return self.props[p] end
    function e:setProperty(p, v) self.props[p] = v end
    function e:copy()
        local c = ev(self.t, self.code)
        for k, v in pairs(self.props) do c.props[k] = v end
        return c
    end
    function e:post() table.insert(posted, (self.t == DOWN and "d" or "u") .. self.code) end
    return e
end

local function reset()
    timers, posted = {}, {}
    guard._setDeps({
        doAfter = function(s, fn)
            local tm = { s = s, fn = fn, stopped = false }
            function tm:stop() self.stopped = true end
            table.insert(timers, tm)
            return tm
        end,
        keyDown = function() return DOWN end,
        keyUp = function() return UP end,
        userDataProp = function() return PROP end,
    })
end

local function fire(i) local tm = timers[i]; if not tm.stopped then tm.fn() end end

local tests = {}
local function test(name, fn) table.insert(tests, { name = name, fn = fn }) end

test("unarmed: every key passes", function()
    reset()
    eq(guard.filter(ev(DOWN, 1)), false, "keyDown")
    eq(guard.filter(ev(UP, 1)), false, "keyUp")
end)

test("armed: keys are held, then replayed in order on release", function()
    reset()
    guard.arm("Slack")
    eq(guard.filter(ev(DOWN, 9)), true, "v down held")
    eq(guard.filter(ev(UP, 9)), true, "v up held")
    eq(guard.filter(ev(DOWN, 14)), true, "e down held")
    guard.release()
    eq(table.concat(posted, " "), "d9 u9 d14", "replay order")
    eq(guard.armed(), false, "disarmed")
    eq(guard.filter(ev(UP, 14)), false, "e up after release passes live")
end)

test("a keyUp whose keyDown passed before arming is not held", function()
    reset()
    guard.arm("Slack")
    eq(guard.filter(ev(UP, 4)), false, "earlier key's release passes")
    eq(guard.filter(ev(FLAGS, 0)), false, "flagsChanged passes")
end)

test("replayed events carry the mark and pass the tap", function()
    reset()
    guard.arm("Slack")
    local e = ev(DOWN, 3)
    guard.filter(e)
    e.props[PROP] = guard.MARK
    eq(guard.filter(e), false, "marked event passes")
end)

test("delayed release keeps holding until the focus settles", function()
    reset()
    guard.arm("Slack")
    guard.filter(ev(DOWN, 1))
    guard.release(0.12)
    eq(guard.filter(ev(DOWN, 2)), true, "key during settle delay still held")
    eq(#posted, 0, "nothing replayed yet")
    fire(2)
    eq(table.concat(posted, " "), "d1 d2", "both replayed after settle")
end)

test("cap flushes a guard nobody released", function()
    reset()
    guard.arm("Slack")
    eq(timers[1].s, guard.MAX_HOLD, "cap length")
    guard.filter(ev(DOWN, 5))
    local p = print
    print = function() end
    local ok, err = pcall(fire, 1)
    print = p
    assert(ok, err)
    eq(table.concat(posted, " "), "d5", "cap replays")
    eq(guard.armed(), false, "disarmed by cap")
end)

test("release stops the cap; a stale delayed flush does not touch a newer guard", function()
    reset()
    guard.arm("A")
    guard.release(0.12)       -- timers[2]
    guard.release()           -- immediate flush of guard A
    eq(timers[1].stopped, true, "cap stopped")
    guard.arm("B")            -- timers[3]
    guard.filter(ev(DOWN, 7))
    fire(2)                   -- A's delayed flush fires late
    eq(guard.armed(), true, "guard B still armed")
    eq(#posted, 0, "B's keys not flushed by A's timer")
end)

test("re-arming keeps the buffer", function()
    reset()
    guard.arm("A")
    guard.filter(ev(DOWN, 1))
    guard.arm("B")
    guard.filter(ev(DOWN, 2))
    guard.release()
    eq(table.concat(posted, " "), "d1 d2", "one buffer")
    eq(#timers, 1, "one cap")
end)

local failed = {}
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if not ok then table.insert(failed, t.name .. ": " .. tostring(err)) end
end
if #failed > 0 then error(#failed .. " failed:\n" .. table.concat(failed, "\n")) end
return #tests .. " keyguard tests passed"
