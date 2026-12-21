-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/org_two_way_sync_snapshot_deferred.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local count_path = root .. "/count"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: l1", ":WD_ID: r1", ":END:" }, org_file)
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, hashlib, os",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "count = os.environ['WD_SYNC_FAKE_COUNT']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "n = 0",
  "try: n = int(open(count).read())",
  "except Exception: pass",
  "n += 1",
  "open(count, 'w').write(str(n))",
  "h = hashlib.sha256(open(path, 'rb').read()).hexdigest()",
  "expected = '0' * 64 if n == 1 else h",
  "print(json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': expected}]}), flush=True)",
  "ack = json.loads(sys.stdin.readline())",
  "with open(log, 'a') as f: f.write('RUN %d VERIFY=%s\\n' % (n, ack.get('ok')))",
  "if n == 1:",
  "    print(json.dumps({'type': 'done', 'ok': False, 'deferred': True, 'code': 'snapshot_deferred', 'error': 'configured Org files changed during sync; retry deferred', 'notices': [], 'followUp': True}), flush=True)",
  "else:",
  "    print(json.dumps({'type': 'done', 'ok': bool(ack.get('ok')), 'notices': [], 'followUp': False}), flush=True)",
}, script)
vim.fn.system({ "chmod", "+x", script })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = script
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
vim.env.WD_SYNC_FAKE_COUNT = count_path
vim.env.WD_SYNC_TEST_FILE = org_file
local notifications = {}
vim.notify = function(msg, level)
  table.insert(notifications, { msg = tostring(msg), level = level })
end
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local sync = require("plugins.org.wd_sync")
sync.setup()
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local d = f:read("*a"); f:close(); return d or ""
end
sync.sync()
assert(vim.wait(3000, function() return read_log():find("RUN 1 VERIFY=False", 1, true) ~= nil end, 20), "deferred verify did not finish: " .. read_log())
vim.wait(250, function() return false end, 20)
assert(#notifications == 0, "deferred snapshot should not notify: " .. vim.inspect(notifications))
assert(sync.report_lines()[4] == "last attempt: none", "deferred changed report: " .. vim.inspect(sync.report_lines()))
assert(sync.status_snapshot == nil, "deferred marked successful snapshot")
sync.sync()
assert(vim.wait(3000, function() return sync.status_snapshot ~= nil and sync.status_snapshot.ok == true end, 20), "sync did not recover: " .. read_log())
assert(read_log():find("RUN 2 VERIFY=True", 1, true), string.format("log=%q", read_log()))
assert(#notifications == 0, "successful recovery notified: " .. vim.inspect(notifications))
print("PASS org_two_way_sync_snapshot_deferred")
