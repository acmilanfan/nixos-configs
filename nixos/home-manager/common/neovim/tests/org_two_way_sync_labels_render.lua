-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_labels_render.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local active_file = root .. "/org/life/weekenduo.org"
vim.fn.writefile({ "* TODO Active :weekenduo:" }, active_file)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({ "#!/bin/sh", 'echo "$@" >> "$WD_SYNC_FAKE_LOG"', "echo '{\"type\":\"done\",\"ok\":true,\"notices\":[],\"labelsChanged\":true}'" }, fake)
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
local renders = 0
package.loaded.orgmode = {
  agenda = {
    render = function()
      renders = renders + 1
      vim.api.nvim_exec_autocmds("User", { pattern = "OrgAgendaRefreshed" })
    end,
  },
}
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.bo.filetype = "orgagenda"
assert(vim.wait(3000, function() return sync.status_snapshot ~= nil and sync.status_snapshot.ok == true end, 30),
  "label-only sync did not complete")
assert(renders == 1, "labelsChanged should render the open agenda once, got " .. renders)
print("PASS org_two_way_sync_labels_render")
