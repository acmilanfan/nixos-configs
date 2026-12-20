require("barbecue").setup({
  create_autocmd = false, -- prevent barbecue from updating itself automatically
})

local function update()
  require("barbecue.ui").update()
end

local updater = vim.api.nvim_create_augroup("barbecue.updater", {})

vim.api.nvim_create_autocmd({
  "WinScrolled", -- or WinResized on NVIM-v0.9 and higher
  "WinResized",
  "BufWinEnter",
  "CursorHold",
  "InsertLeave",
}, {
  group = updater,
  callback = update,
})

-- BufModifiedSet was removed in Neovim 0.13; OptionSet with pattern
-- "modified" is its replacement (upstream uses it when show_modified = true).
vim.api.nvim_create_autocmd("OptionSet", {
  group = updater,
  pattern = "modified",
  callback = update,
})
