-- Run from nixos-configs: nvim --headless -u NONE -i NONE -n -l tests/org_agenda_labels.lua
vim.opt.termguicolors = true
vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/nixos/home-manager/common/neovim")
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end

local root = vim.fn.tempname()
vim.g.org_root = root
vim.fn.mkdir(root .. "/life", "p")
vim.fn.mkdir(root .. "/.wd-org-sync", "p")
local today = os.date("%Y-%m-%d")
local day = os.date("%a")
local inbox = root .. "/life/weekenduo.org"
vim.fn.writefile({
  "* TODO Labeled task :weekenduo:",
  "SCHEDULED: <" .. today .. " " .. day .. ">",
  ":PROPERTIES:",
  ":ID: local-1",
  ":WD_ID: remote-1",
  ":END:",
  "* TODO Unlabelled task :weekenduo:",
  "SCHEDULED: <" .. today .. " " .. day .. ">",
  ":PROPERTIES:",
  ":ID: local-2",
  ":WD_ID: remote-2",
  ":END:",
}, inbox)
local cfg_path = root .. "/config.json"
vim.fn.writefile({ vim.json.encode({
  target = "fixture",
  account = "acc",
  orgRoot = root,
  inbox = "life/weekenduo.org",
  files = {},
  timezone = "UTC",
}) }, cfg_path)
vim.env.WD_ORG_BRIDGE_CONFIG = cfg_path
local cache_path = root .. "/.wd-org-sync/labels.json"
local function write_cache(labels)
  vim.fn.writefile({ vim.json.encode({
    version = 1,
    account = "acc",
    target = "fixture",
    items = { ["remote-1"] = labels },
  }) }, cache_path)
end
write_cache({
  { id = "lab-home", name = "Home", color = "#112233" },
  { id = "lab-work", name = "Work", color = "#445566" },
})

local ok, orgmode = pcall(require, "orgmode")
assert(ok, "orgmode did not load: " .. tostring(orgmode))
orgmode.setup({
  org_agenda_files = { inbox },
  org_default_notes_file = root .. "/life/refile.org",
  org_todo_keywords = { "TODO(t)", "DONE(d)" },
  org_agenda_skip_scheduled_if_done = true,
})
local labels = require("plugins.org.wd_agenda_labels")
labels.setup()
require("orgmode.api.agenda").agenda({ from = today, span = "day" })

local function agenda_buffer()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "orgagenda" then
      return buf
    end
  end
end
assert(vim.wait(5000, function()
  local buf = agenda_buffer()
  if not buf then
    return false
  end
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find("Labeled task", 1, true) then
      return true
    end
  end
  return false
end, 20), "agenda did not render labeled heading")

local buf = agenda_buffer()
local ns = assert(vim.api.nvim_get_namespaces()["WdAgendaLabels"], "WdAgendaLabels namespace missing")
local function labeled_row()
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find("Labeled task", 1, true) then
      return i - 1
    end
  end
end
local function unlabelled_row()
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find("Unlabelled task", 1, true) then
      return i - 1
    end
  end
end
local row = assert(labeled_row())
local unrow = assert(unlabelled_row())
local function marks_at(target_row)
  local found = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    if mark[2] == target_row then
      found[#found + 1] = mark[4]
    end
  end
  return found
end
local marks = marks_at(row)
assert(#marks == 1, "expected one label decoration on labeled row, got " .. #marks)
assert(#marks_at(unrow) == 0, "unlabelled row must not be decorated")
local details = marks[1]
local text, groups = {}, {}
for _, chunk in ipairs(details.virt_text or {}) do
  text[#text + 1] = chunk[1]
  if type(chunk[2]) == "string" then
    groups[chunk[2]] = true
  end
end
assert(table.concat(text) == "  ● Home  ● Work", "unexpected decoration text: " .. table.concat(text))
assert(groups["WdAgendaLabelDot_112233"], "Home dot highlight missing")
assert(groups["WdAgendaLabelDot_445566"], "Work dot highlight missing")
local hl = vim.api.nvim_get_hl(0, { name = "WdAgendaLabelDot_112233" })
assert(hl.fg == tonumber("112233", 16), "Home dot color not applied")

write_cache({ { id = "lab-home", name = "Home renamed", color = "#aabbcc" } })
orgmode.agenda:render()
marks = marks_at(labeled_row())
assert(#marks == 1, "decoration count after cache refresh changed")
text, groups = {}, {}
for _, chunk in ipairs(marks[1].virt_text or {}) do
  text[#text + 1] = chunk[1]
  if type(chunk[2]) == "string" then
    groups[chunk[2]] = true
  end
end
assert(table.concat(text) == "  ● Home renamed", "decoration did not refresh from cache: " .. table.concat(text))
assert(groups["WdAgendaLabelDot_aabbcc"], "renamed label color highlight missing")
assert(not groups["WdAgendaLabelDot_112233"], "old label color highlight still attached")
assert(vim.fn.exists("+termguicolors") == 1)
print("PASS org_agenda_labels")
