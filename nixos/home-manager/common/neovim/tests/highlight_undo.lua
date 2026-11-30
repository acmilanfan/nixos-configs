-- Run from the repo root with installed plugins:
-- nvim --headless -u NONE -i NONE -n -l nixos/home-manager/common/neovim/tests/highlight_undo.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
vim.cmd("packadd orgmode")
vim.cmd("packadd highlight-undo.nvim")
vim.cmd("filetype on")
require("plugins.highlight-undo")

local api = vim.api
local root = vim.fn.expand("~/ai/artifacts/nixos-configs/org-agenda-highlight")
vim.fn.mkdir(root, "p")
local path = root .. "/test-" .. vim.fn.getpid() .. ".org"
local ok, err = pcall(function()
  local old, new = "<2026-11-30 Mon>", "<2026-12-01 Tue>"
  assert(vim.fn.writefile({ "* TODO Fixture", "SCHEDULED: " .. old }, path) == 0)

  local edit = require("orgmode.utils").edit_file(path)
  edit.open()
  local temp = api.nvim_get_current_buf()
  assert(vim.b.org_tmp_edit_window == true, "expected an Orgmode temporary edit buffer")
  api.nvim_buf_set_text(temp, 1, 11, 1, 11 + #old, { new })
  edit.close()
  assert(not api.nvim_buf_is_valid(temp), "temporary buffer was not wiped")
  assert(vim.fn.readfile(path)[2] == "SCHEDULED: " .. new, "new date was not saved")

  local drained = false
  vim.schedule(function() drained = true end)
  assert(vim.wait(500, function() return drained end))
  local messages = vim.fn.execute("messages")
  assert(not messages:find("vim.schedule callback:", 1, true), messages)

  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = api.nvim_get_current_buf()
  assert(vim.bo.filetype == "org" and not vim.b.org_tmp_edit_window)
  api.nvim_buf_set_text(buf, 0, 7, 0, 14, { "Updated" })
  local ns = api.nvim_get_namespaces().highlight_undo
  assert(vim.wait(500, function()
    return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0
  end), "normal Org edits should still be highlighted")
end)
vim.fn.delete(path)
assert(ok, err)
print("PASS Orgmode temporary edits skip highlighting; normal Org edits still highlight")
