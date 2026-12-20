-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_protocol.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: local-p", ":WD_ID: remote-p", ":END:", "Body note keeps newline" }, org_file)
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, hashlib, os",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "open(log, 'a').write(' '.join(sys.argv[1:]) + '\\n')",
  "old = open(path, 'rb').read()",
  "h = hashlib.sha256(old).hexdigest()",
  "print(json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': h}]}), flush=True)",
  "ack = json.loads(sys.stdin.readline())",
  "open(log, 'a').write('VERIFY=' + str(ack.get('ok')) + '\\n')",
  "new = old.decode().replace('Existing', 'Remote applied')",
  "newh = hashlib.sha256(new.encode()).hexdigest()",
  "print(json.dumps({'type': 'apply', 'path': path, 'expectedHash': h, 'content': new}), flush=True)",
  "ack2 = json.loads(sys.stdin.readline())",
  "open(log, 'a').write('APPLY=' + str(ack2.get('applied')) + ' ' + str(ack2.get('handling')) + '\\n')",
  "print(json.dumps({'type': 'done', 'ok': bool(ack.get('ok') and ack2.get('applied')), 'notices': []}), flush=True)",
}, script)
vim.fn.system({ "chmod", "+x", script })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = script
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
vim.env.WD_SYNC_TEST_FILE = org_file
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local d = f:read("*a"); f:close(); return d or ""
end
assert(vim.wait(3000, function() return read_log():find("APPLY=", 1, true) ~= nil end, 30), "protocol did not finish: " .. read_log())
local log = read_log()
assert(log:find("VERIFY=True", 1, true), log)
assert(log:find("APPLY=True buffer", 1, true), log)
local buf = vim.api.nvim_get_current_buf()
assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find("Remote applied", 1, true), vim.inspect(vim.api.nvim_buf_get_lines(buf, 0, -1, false)))
assert(vim.fn.readfile(org_file)[6] == "Body note keeps newline", "body not preserved")
assert(not vim.bo[buf].modified, "buffer left modified after guarded write")
print("PASS org_two_way_sync_protocol")
