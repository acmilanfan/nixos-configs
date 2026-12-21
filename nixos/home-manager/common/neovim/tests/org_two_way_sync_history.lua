-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/org_two_way_sync_history.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local history_file = root .. "/org/life/weekenduo-history.org"
vim.fn.writefile({
  "* DONE Old task :weekenduo:",
  ":PROPERTIES:",
  ":ID: history-1",
  ":WD_ID: remote-history-1",
  ":END:",
  "SCHEDULED: <2026-01-01 Thu>",
}, history_file)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({ "#!/bin/sh", 'echo "$@" >> "$WD_SYNC_FAKE_LOG"', "echo '{\"type\":\"done\",\"ok\":true,\"notices\":[]}'" }, fake)
vim.fn.system({ "chmod", "+x", fake })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({
  target = "fixture",
  account = "acc",
  orgRoot = root .. "/org",
  inbox = "life/weekenduo.org",
  history = "life/weekenduo-history.org",
  files = { "life/tasks.org" },
  timezone = "UTC",
}) }, config)
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(history_file))
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local data = f:read("*a"); f:close(); return data or ""
end
assert(vim.wait(3000, function() return read_log():find("sync", 1, true) ~= nil end, 30),
  "editing the configured history file did not launch sync")
print("PASS org_two_way_sync_history")
