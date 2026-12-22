-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_logout_labels.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({
  target = "fixture",
  account = "acc",
  orgRoot = root .. "/org",
  inbox = "life/weekenduo.org",
  files = {},
  timezone = "UTC",
}) }, config)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({ "#!/bin/sh", "exit 0" }, fake)
vim.fn.system({ "chmod", "+x", fake })
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
local clears = 0
package.loaded["plugins.org.wd_agenda_labels"] = {
  setup = function() end,
  refresh = function() end,
  clear = function()
    clears = clears + 1
  end,
}
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("WdLogout")
assert(vim.wait(2000, function() return clears == 1 end, 20), "successful logout did not clear rendered labels")
vim.cmd("WdLogin")
assert(vim.wait(2000, function() return clears == 2 end, 20), "login did not clear rendered labels")
print("PASS org_two_way_sync_logout_labels")
