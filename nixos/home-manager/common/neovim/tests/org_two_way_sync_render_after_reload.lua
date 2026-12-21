-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/org_two_way_sync_render_after_reload.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/weekenduo.org"
vim.fn.writefile({ "* TODO Local", ":PROPERTIES:", ":ID: local-1", ":WD_ID: remote-1", ":END:" }, org_file)
local fake = root .. "/fake-bridge.sh"
vim.fn.writefile({
  "#!/bin/sh",
  'echo "$@" >> "$WD_SYNC_FAKE_LOG"',
  'printf "\\052 TODO Remote applied\\n:PROPERTIES:\\n:ID: local-1\\n:WD_ID: remote-1\\n:END:\\n" > "$WD_SYNC_CHANGED_FILE"',
  "printf '%s\\n' '{\"type\":\"done\",\"ok\":true,\"notices\":[]}'",
}, fake)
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
vim.env.WD_SYNC_CHANGED_FILE = org_file
local renders, reloaded_before_render = 0, false
local function read_log()
  local f = io.open(log_path, "r")
  if not f then return "" end
  local data = f:read("*a"); f:close(); return data or ""
end
package.loaded.orgmode = {
  agenda = {
    render = function()
      renders = renders + 1
      reloaded_before_render = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "* TODO Remote applied"
      vim.api.nvim_exec_autocmds("User", { pattern = "OrgAgendaRefreshed" })
    end,
  },
}
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
vim.bo.filetype = "orgagenda"
assert(vim.wait(3000, function() return renders > 0 and sync.status_snapshot ~= nil and sync.status_snapshot.ok == true end, 30),
  "sync did not render agenda after external update")
assert(reloaded_before_render, "agenda rendered before reloading the changed buffer")
vim.wait(500, function() return false end, 30)
assert(renders == 1, "agenda rendered more than once: " .. renders)
local runs = select(2, read_log():gsub("%-%-editor", ""))
assert(runs == 1, "agenda render recursively launched sync " .. runs .. " times")
print("PASS org_two_way_sync_render_after_reload")
