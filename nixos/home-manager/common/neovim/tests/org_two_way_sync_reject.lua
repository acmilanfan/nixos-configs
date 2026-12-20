-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_reject.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
local original = "* TODO Existing :weekenduo:\n:PROPERTIES:\n:ID: l1\n:WD_ID: r1\n:END:\n"
local f = assert(io.open(org_file, "wb")); f:write(original); f:close()
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, hashlib, os, time",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "def note(s):",
  "    open(log, 'a').write(s + '\\n')",
  "old = open(path, 'rb').read()",
  "h = hashlib.sha256(old).hexdigest()",
  "line = json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': h}]}) + '\\n'",
  "sys.stdout.write(line); sys.stdout.flush()",
  "ack = json.loads(sys.stdin.readline())",
  "note('VERIFY=' + str(ack.get('ok')))",
  "if not ack.get('ok'):",
  "    print(json.dumps({'type': 'done', 'ok': False, 'error': 'verify failed', 'notices': []}), flush=True)",
  "    sys.exit(0)",
  "open(path, 'wb').write(b'* TODO External change :weekenduo:\\n:PROPERTIES:\\n:ID: l1\\n:WD_ID: r1\\n:END:\\n')",
  "new = old.decode().replace('Existing', 'Should not apply')",
  "line2 = json.dumps({'type': 'apply', 'path': path, 'expectedHash': h, 'content': new}) + '\\n'",
  "sys.stdout.write(line2); sys.stdout.flush()",
  "ack2 = json.loads(sys.stdin.readline())",
  "note('APPLY=' + str(ack2.get('applied')) + ' ' + str(ack2.get('reason')))",
  "print(json.dumps({'type': 'done', 'ok': True, 'notices': [], 'followUp': False}), flush=True)",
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
  local h = io.open(log_path, "r"); if not h then return "" end
  local d = h:read("*a"); h:close(); return d or ""
end
assert(vim.wait(4000, function() return read_log():find("APPLY=", 1, true) ~= nil end, 50), "reject test did not finish: " .. read_log())
assert(read_log():find("VERIFY=True", 1, true), read_log())
assert(read_log():find("APPLY=False", 1, true), read_log())
local disk = assert(io.open(org_file, "rb")):read("*a")
assert(disk:find("External change", 1, true), "external disk edit was overwritten: " .. disk)
local buf = vim.api.nvim_get_current_buf()
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
assert(not text:find("Should not apply", 1, true), "rejected content modified buffer")
print("PASS org_two_way_sync_reject")
