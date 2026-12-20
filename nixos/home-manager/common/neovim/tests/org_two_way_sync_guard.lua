-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_guard.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: l1", ":WD_ID: r1", ":END:" }, org_file)
local fake = root .. "/fake.sh"
vim.fn.writefile({ "#!/bin/sh", 'echo RUN >> "$WD_SYNC_FAKE_LOG"', "echo '{\"type\":\"done\",\"ok\":true,\"notices\":[]}'" }, fake)
vim.fn.system({ "chmod", "+x", fake })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
local sync = require("plugins.org.wd_sync")
sync.setup()
local function runs()
  local f = io.open(log_path, "r"); if not f then return 0 end
  local d = f:read("*a"); f:close()
  local n = 0
  for _ in d:gmatch("RUN") do n = n + 1 end
  return n
end
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
assert(vim.wait(1500, function() return runs() == 1 end, 50), "open hook did not sync")
vim.wait(250, function() return false end, 50)
assert(runs() == 1, "stray sync after open")
-- Modified in-memory buffer must defer launch.
vim.api.nvim_buf_set_lines(0, -1, -1, false, { "unsaved" })
sync.sync()
vim.wait(150, function() return false end, 50)
assert(runs() == 1, "modified buffer launched sync")
-- Save makes it clean and triggers a sync.
vim.cmd("silent write")
assert(vim.wait(1500, function() return runs() == 2 end, 50), "save did not sync after clean")
vim.wait(250, function() return false end, 50)
assert(runs() == 2, "stray sync after save")
-- Stale loaded buffer (external disk edit) must defer until reload.
local fh = assert(io.open(org_file, "a")); fh:write("* TODO External :weekenduo:\n"); fh:close()
sync.sync()
vim.wait(150, function() return false end, 50)
assert(runs() == 2, "stale buffer launched sync")
vim.cmd("edit!")
sync.sync()
assert(vim.wait(1500, function() return runs() == 3 end, 50), "reload did not unblock sync")
vim.wait(250, function() return false end, 50)
-- Agenda buffer FileType triggers a sync.
vim.cmd("enew")
vim.bo.filetype = "orgagenda"
assert(vim.wait(1500, function() return runs() == 4 end, 50), "agenda filetype did not trigger sync")
print("PASS org_two_way_sync_guard")
