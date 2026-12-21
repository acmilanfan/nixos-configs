-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/org_two_way_sync_snapshot_refresh.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: l1", ":WD_ID: r1", ":END:" }, org_file)
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, hashlib, os, time",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "with open(log, 'a') as f: f.write('RUN\\n')",
  "time.sleep(0.25)",
  "h = hashlib.sha256(open(path, 'rb').read()).hexdigest()",
  "print(json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': h}]}), flush=True)",
  "ack = json.loads(sys.stdin.readline())",
  "with open(log, 'a') as f: f.write('VERIFY=' + str(ack.get('ok')) + '\\n')",
  "print(json.dumps({'type': 'done', 'ok': bool(ack.get('ok')), 'notices': [], 'followUp': False}), flush=True)",
}, script)
vim.fn.system({ "chmod", "+x", script })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = script
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
vim.env.WD_SYNC_TEST_FILE = org_file
local notifications = {}
vim.notify = function(msg, level)
  table.insert(notifications, { msg = tostring(msg), level = level })
end
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local sync = require("plugins.org.wd_sync")
sync.setup()
sync.sync()
vim.defer_fn(function()
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "Body changed" })
  vim.cmd("silent write")
end, 50)
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local d = f:read("*a"); f:close(); return d or ""
end
assert(vim.wait(4000, function() return read_log():find("VERIFY=", 1, true) ~= nil end, 20), "verify did not complete: " .. read_log())
assert(read_log():find("VERIFY=True", 1, true), "clean re-saved buffer should refresh snapshot: " .. read_log())
vim.wait(800, function() return false end, 30)
for _, n in ipairs(notifications) do
  assert(n.level ~= vim.log.levels.ERROR, "unexpected error notice: " .. n.msg)
end
local disk = assert(io.open(org_file, "rb")):read("*a")
assert(disk:find("Body changed", 1, true), "local save was lost: " .. disk)
print("PASS org_two_way_sync_snapshot_refresh")
