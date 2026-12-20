-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/org_two_way_sync_default_binary.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
vim.fn.mkdir(root .. "/.local/bin", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: local-1", ":WD_ID: remote-1", ":END:" }, org_file)
local fake = root .. "/.local/bin/wd-org-bridge"
vim.fn.writefile({ "#!/bin/sh", 'printf "%s\\n" "$@" >> "$WD_SYNC_FAKE_LOG"', "printf '%s\\n' '{\"type\":\"done\",\"ok\":true,\"notices\":[]}'" }, fake)
vim.fn.system({ "chmod", "+x", fake })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.HOME = root
vim.env.PATH = "/usr/bin:/bin"
vim.env.WD_ORG_BRIDGE_BIN = nil
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
assert(vim.fn.executable("wd-org-bridge") == 0, "test PATH unexpectedly contains wd-org-bridge")
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local data = f:read("*a"); f:close(); return data or ""
end
assert(vim.wait(3000, function() return read_log():find("sync", 1, true) ~= nil end, 30),
  "default binary in ~/.local/bin was not started")
print("PASS org_two_way_sync_default_binary")
