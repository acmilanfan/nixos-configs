-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_error_once.lua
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
  files = { "life/tasks.org" },
  timezone = "UTC",
}) }, config)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({
  "#!/bin/sh",
  "echo '{\"type\":\"done\",\"ok\":false,\"error\":\"sign-in-required\",\"notices\":[{\"kind\":\"error\",\"message\":\"sign-in-required\"}],\"followUp\":false}'",
}, fake)
vim.fn.system({ "chmod", "+x", fake })
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
package.loaded["plugins.org.wd_agenda_labels"] = {
  setup = function() end,
  refresh = function() end,
  clear = function() end,
}
local notifications = {}
vim.notify = function(msg)
  notifications[#notifications + 1] = tostring(msg)
end
package.loaded.orgmode = { agenda = { render = function() end } }
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.bo.filetype = "orgagenda"
assert(vim.wait(3000, function()
  for _, msg in ipairs(notifications) do
    if msg:find("sign-in-required", 1, true) then
      return true
    end
  end
  return false
end, 30), "error sync did not notify")
vim.wait(250, function() return false end, 20)
local count = 0
for _, msg in ipairs(notifications) do
  if msg:find("sign-in-required", 1, true) then
    count = count + 1
  end
end
assert(count == 1, "sign-in-required should notify once, got " .. count .. ": " .. vim.inspect(notifications))
print("PASS org_two_way_sync_error_once")
