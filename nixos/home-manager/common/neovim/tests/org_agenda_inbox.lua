-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_agenda_inbox.lua
local config_dir = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.termguicolors = true
vim.opt.runtimepath:prepend(config_dir)
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end
local root = vim.fn.tempname()
vim.g.org_root = root
vim.fn.mkdir(root .. "/life/tasks", "p")
vim.fn.writefile({ "* Inbox" }, root .. "/life/weekenduo.org")
vim.fn.writefile({ "* History" }, root .. "/life/weekenduo-history.org")
local cfg_path = root .. "/config.json"
vim.fn.writefile({ vim.json.encode({
  target = "fixture", account = "acc", orgRoot = root,
  inbox = "life/weekenduo.org", history = "life/weekenduo-history.org",
  files = { "life/tasks/tasks.org" }, timezone = "UTC",
}) }, cfg_path)
vim.env.WD_ORG_BRIDGE_CONFIG = cfg_path
for name in pairs(package.loaded) do if name:match("^plugins%.org") then package.loaded[name] = nil end end
require("plugins.orgmode")
local orgmode = require("orgmode")
local expected = vim.fn.resolve(vim.fn.simplify(root .. "/life/weekenduo.org"))
local found = false
for _, path in ipairs(orgmode.files:filenames()) do
  if path == expected then found = true end
end
assert(found, "active inbox missing from agenda files: " .. vim.inspect(orgmode.files:filenames()))
local history = vim.fn.resolve(vim.fn.simplify(root .. "/life/weekenduo-history.org"))
assert(not vim.tbl_contains(orgmode.files:filenames(), history), "history file must stay out of the default agenda")
print("PASS org_agenda_inbox")
