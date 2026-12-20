-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: local-1", ":WD_ID: remote-1", ":END:" }, org_file)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({ "#!/bin/sh", 'echo "$@" >> "$WD_SYNC_FAKE_LOG"', "echo '{\"type\":\"done\",\"ok\":true,\"notices\":[]}'" }, fake)
vim.fn.system({ "chmod", "+x", fake })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local data = f:read("*a"); f:close(); return data or ""
end
local function wait_for(pred, timeout)
  return vim.wait(timeout or 2000, function() return pred(read_log()) end, 30)
end
assert(wait_for(function(d) return d:find("sync", 1, true) ~= nil end), "open hook did not launch sync")
vim.cmd("silent write")
vim.cmd("WdResolve")
assert(wait_for(function(d) return d:find("--resolve", 1, true) ~= nil end), "WdResolve did not pass --resolve")
assert(vim.fn.exists(":WdStatus") == 2, "WdStatus command missing")
vim.cmd("WdStatus")
print("PASS org_two_way_sync")
