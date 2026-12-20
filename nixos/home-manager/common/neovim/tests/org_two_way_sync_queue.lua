-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_queue.lua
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
  "import sys, json, hashlib, os, time",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "count = os.environ['WD_SYNC_FAKE_COUNT']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "n = 0",
  "try: n = int(open(count).read())",
  "except Exception: pass",
  "n += 1",
  "c = open(count, 'w'); c.write(str(n)); c.close()",
  "def note(s): f = open(log, 'a'); f.write(s + '\\n'); f.close()",
  "note('START ' + str(n))",
  "if n == 1: time.sleep(0.35)",
  "h = hashlib.sha256(open(path, 'rb').read()).hexdigest()",
  "print(json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': h}]}), flush=True)",
  "ack = json.loads(sys.stdin.readline())",
  "note('ACK ' + str(n) + ' ' + str(ack.get('ok')))",
  "note('END ' + str(n))",
  "print(json.dumps({'type': 'done', 'ok': bool(ack.get('ok')), 'notices': [], 'followUp': False}), flush=True)",
}, script)
vim.fn.system({ "chmod", "+x", script })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = script
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
vim.env.WD_SYNC_FAKE_COUNT = count_path
vim.env.WD_SYNC_TEST_FILE = org_file
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local sync = require("plugins.org.wd_sync")
sync.setup()
local function read_log()
  local f = io.open(log_path, "r"); if not f then return "" end
  local d = f:read("*a"); f:close(); return d or ""
end
sync.sync()
vim.wait(1500, function() return read_log():find("START 1", 1, true) ~= nil end, 50)
assert(read_log():find("START 1", 1, true), "first job did not start")
sync.sync() -- coalesced follow-up while first job is active
assert(vim.wait(4000, function() return read_log():find("ACK 2", 1, true) ~= nil end, 50), "queued follow-up did not ack: " .. read_log())
vim.wait(300, function() return false end, 50)
local log = read_log()
assert(log:find("ACK 1 True", 1, true), log)
assert(log:find("START 1", 1, true) < log:find("END 1", 1, true), log)
assert(log:find("END 1", 1, true) < log:find("START 2", 1, true), "jobs overlapped: " .. log)
assert(log:find(" END 2", 1, true) or log:find("END 2", 1, true), log)
print("PASS org_two_way_sync_queue")
