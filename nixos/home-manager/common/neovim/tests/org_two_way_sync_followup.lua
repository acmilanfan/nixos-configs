-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_two_way_sync_followup.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/org/life", "p")
vim.fn.mkdir(root .. "/config", "p")
local log_path = root .. "/bridge.log"
local org_file = root .. "/org/life/tasks.org"
vim.fn.writefile({ "* TODO Existing :weekenduo:", ":PROPERTIES:", ":ID: l1", ":WD_ID: r1", ":END:" }, org_file)
local fake = root .. "/fake.sh"
vim.fn.writefile({ "#!/bin/sh", 'echo RUN >> "$WD_SYNC_FAKE_LOG"', "echo '{\"type\":\"done\",\"ok\":true,\"notices\":null,\"followUp\":true}'" }, fake)
vim.fn.system({ "chmod", "+x", fake })
local config = root .. "/config/config.json"
vim.fn.writefile({ vim.json.encode({ target = "fixture", account = "acc", orgRoot = root .. "/org", inbox = "life/weekenduo.org", files = { "life/tasks.org" }, timezone = "UTC" }) }, config)
vim.env.WD_ORG_BRIDGE_BIN = fake
vim.env.WD_ORG_BRIDGE_CONFIG = config
vim.env.WD_SYNC_FAKE_LOG = log_path
local sync = require("plugins.org.wd_sync")
sync.setup()
vim.cmd("edit " .. vim.fn.fnameescape(org_file))
local function runs()
  local f = io.open(log_path, "r"); if not f then return 0 end
  local d = f:read("*a"); f:close()
  local n = 0
  for _ in d:gmatch("RUN") do n = n + 1 end
  return n
end
assert(vim.wait(3000, function() return runs() >= 2 end, 20), "expected auto follow-up: " .. runs())
vim.wait(600, function() return runs() > 2 end, 20)
assert(runs() == 2, "follow-up was not bounded to one: " .. runs())
print("PASS org_two_way_sync_followup")
