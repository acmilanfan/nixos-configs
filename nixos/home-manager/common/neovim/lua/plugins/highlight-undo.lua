require("highlight-undo").setup({
  ignore_cb = function(buf)
    -- Agenda edits can wipe their temporary buffer before the highlight runs.
    return vim.b[buf].org_tmp_edit_window == true
      or vim.bo[buf].buftype ~= ""
      or not vim.bo[buf].modifiable
  end,
})
