-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_report.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local counter_path = root .. "/counter"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: local-1", ":WD_ID: remote-1", ":END:" }, org_file)
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, os",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "counter = os.environ['WD_SYNC_COUNTER']",
  "n = int(open(counter).read()) if os.path.exists(counter) else 0",
  "n += 1",
  "open(counter, 'w').write(str(n))",
  "open(log, 'a').write('RUN %d\\n' % n)",
  "notices = [",
  "  {'kind': 'warning', 'code': 'detached_heading', 'remoteId': 'r1', 'title': 'Alpha', 'message': 'remote item is detached; not re-syncing'},",
  "  {'kind': 'warning', 'code': 'detached_heading', 'remoteId': 'r2', 'title': 'Beta', 'message': 'remote item is detached; not re-syncing'},",
  "  {'kind': 'error', 'code': 'remote_title_import_refused', 'remoteId': 'r9', 'title': 'Bad [T]', 'message': 'remote title cannot be represented unambiguously in Org; not imported'},",
  "]",
  "if n == 3:",
  "  print(json.dumps({'type': 'done', 'ok': False, 'error': 'backend down', 'notices': []}))",
  "else:",
  "  print(json.dumps({'type': 'done', 'ok': True, 'notices': notices, 'followUp': False}))",
}, script)
vim.fn.system({ "chmod", "+x", script })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = script
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
vim.env.WD_SYNC_COUNTER = counter_path
local notifications = {}
vim.notify = function(msg, level)
  table.insert(notifications, { msg = tostring(msg), level = level })
end
local sync = require("plugins.org.wd_sync")
sync.setup()
assert(vim.fn.exists(":WdReport") == 2, "WdReport command missing")
local function runs()
  local f = io.open(log_path, "r")
  if not f then return 0 end
  local data = f:read("*a")
  f:close()
  local n = 0
  for _ in data:gmatch("RUN") do n = n + 1 end
  return n
end
local function has(fragment)
  for _, n in ipairs(notifications) do
    if n.msg:find(fragment, 1, true) then return true end
  end
  return false
end
local function wait_for(pred, timeout, label)
  assert(vim.wait(timeout or 4000, pred, 30), label)
end

-- First successful run: aggregated warning is displayed once with exact details;
-- errors remain visible.
sync.sync()
wait_for(function() return runs() >= 1 and has("remote title cannot be represented") end, 4000, "first report missing: " .. vim.inspect(notifications))
assert(has("2× remote item is detached; not re-syncing"), vim.inspect(notifications))
assert(has('"Alpha"'), vim.inspect(notifications))
assert(has('"Beta"'), vim.inspect(notifications))
assert(has("remote=r9"), vim.inspect(notifications))
assert(has('"Bad [T]"'), vim.inspect(notifications))
vim.wait(100, function() return false end, 20)

-- Second identical successful run suppresses steady-state warnings but keeps
-- the unresolved error visible.
notifications = {}
sync.sync()
wait_for(function() return runs() >= 2 and has("remote title cannot be represented") end, 4000, "second run missing error: " .. vim.inspect(notifications))
vim.wait(120, function() return false end, 20)
assert(not has("2× remote item is detached"), "steady-state warning repeated: " .. vim.inspect(notifications))
assert(has("remote title cannot be represented"), vim.inspect(notifications))

-- Failed run preserves the last completed report and surfaces the failure.
notifications = {}
sync.sync()
wait_for(function() return runs() >= 3 and has("backend down") end, 4000, "failure missing: " .. vim.inspect(notifications))
wait_for(function()
  local lines = sync.report_lines()
  return lines[4]:find("failed: backend down", 1, true) ~= nil
end, 2000, "failed attempt not recorded")
local report = sync.report_lines()
local report_text = table.concat(report, "\n")
assert(report_text:find("remote item is detached", 1, true), "failure cleared report notices: " .. report_text)
assert(report_text:find("remote title cannot be represented", 1, true), report_text)
vim.cmd("WdReport")
local buf_lines = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
assert(buf_lines:find("Weekenduo Org sync report", 1, true), buf_lines)
assert(buf_lines:find("remote item is detached", 1, true), buf_lines)
vim.cmd("close")
vim.wait(100, function() return false end, 20)

-- Next success clears the failed-attempt marker, keeps error visible and still
-- suppresses the already displayed warning until it disappears and recurs.
notifications = {}
sync.sync()
wait_for(function() return runs() >= 4 and has("remote title cannot be represented") end, 4000, "recovery run missing error: " .. vim.inspect(notifications))
wait_for(function()
  local lines = sync.report_lines()
  return lines[4] == "last attempt: ok"
end, 2000, "successful recovery not recorded")
vim.wait(120, function() return false end, 20)
assert(not has("2× remote item is detached"), "steady-state warning repeated after recovery: " .. vim.inspect(notifications))
print("PASS org_two_way_sync_report")
