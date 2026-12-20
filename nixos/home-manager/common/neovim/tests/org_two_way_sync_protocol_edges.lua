-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_protocol_edges.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
-- CRLF file with no trailing newline.
local original = "\239\187\191* TODO Existing :weekenduo:\r\n:PROPERTIES:\r\n:ID: local-p\r\n:WD_ID: remote-p\r\n:END:\r\nBody line"
local f = assert(io.open(org_file, "wb")); f:write(original); f:close()
local script = root .. "/fake_bridge.py"
vim.fn.writefile({
  "#!/usr/bin/env python3",
  "import sys, json, hashlib, os, time",
  "log = os.environ['WD_SYNC_FAKE_LOG']",
  "path = os.environ['WD_SYNC_TEST_FILE']",
  "def note(s):",
  "    open(log, 'a').write(s + '\\n')",
  "note('ARGS ' + ' '.join(sys.argv[1:]))",
  "old = open(path, 'rb').read()",
  "h = hashlib.sha256(old).hexdigest()",
  "line = json.dumps({'type': 'verify', 'files': [{'path': path, 'expectedHash': h}]}) + '\\n'",
  "sys.stdout.write(line[:13]); sys.stdout.flush(); time.sleep(0.02)",
  "sys.stdout.write(line[13:]); sys.stdout.flush()",
  "ack = json.loads(sys.stdin.readline())",
  "note('VERIFY=' + str(ack.get('ok')))",
  "new = old.decode().replace('Existing', 'Updated').encode()",
  "line2 = json.dumps({'type': 'apply', 'path': path, 'expectedHash': h, 'content': new.decode()}) + '\\n'",
  "sys.stdout.write(line2[:17]); sys.stdout.flush(); time.sleep(0.02)",
  "sys.stdout.write(line2[17:]); sys.stdout.flush()",
  "ack2 = json.loads(sys.stdin.readline())",
  "note('APPLY=' + str(ack2.get('applied')) + ' ' + str(ack2.get('handling')) + ' ' + str(ack2.get('hash')))",
  "print(json.dumps({'type': 'done', 'ok': bool(ack.get('ok') and ack2.get('applied')), 'notices': None}), flush=True)",
  "-- invalid python placeholder",
}, script)
-- remove invalid line comment properly
local lines = vim.fn.readfile(script)
table.remove(lines, #lines)
vim.fn.writefile(lines, script)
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
  local h = io.open(log_path, "r")
  if not h then return "" end
  local d = h:read("*a"); h:close(); return d or ""
end
assert(vim.wait(4000, function() return read_log():find("APPLY=", 1, true) ~= nil end, 30), "protocol edges did not finish: " .. read_log())
assert(read_log():find("VERIFY=True", 1, true), read_log())
assert(read_log():find("APPLY=True buffer", 1, true), read_log())
local expected = original:gsub("Existing", "Updated")
local read_back = assert(io.open(org_file, "rb")):read("*a")
assert(read_back == expected, "CRLF/no-newline bytes changed: " .. vim.inspect(read_back))
local buf = vim.api.nvim_get_current_buf()
assert(not vim.bo[buf].modified, "buffer left modified")
assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "* TODO Updated :weekenduo:", vim.inspect(vim.api.nvim_buf_get_lines(buf, 0, -1, false)))
print("PASS org_two_way_sync_protocol_edges")
