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
local cfg = {
  target = "fixture",
  account = "acc",
  orgRoot = root,
  inbox = "life/weekenduo.org",
  files = {},
  timezone = "UTC",
}
local function write_config(c)
  vim.fn.writefile({ vim.json.encode(c) }, cfg_path)
end
write_config(cfg)
vim.env.WD_ORG_BRIDGE_CONFIG = cfg_path
local cache_path = root .. "/.wd-org-sync/labels.json"
local function write_cache_obj(obj)
  vim.fn.writefile({ vim.json.encode(obj) }, cache_path)
end
local function write_cache(labels)
  local catalog, ids = {}, {}
  for _, label in ipairs(labels) do
    catalog[label.id] = { name = label.name, color = label.color }
    ids[#ids + 1] = label.id
  end
  write_cache_obj({
    version = 2,
    account = "acc",
    target = "fixture",
    labels = catalog,
    items = { ["remote-1"] = ids },
  })
end
write_cache({
  { id = "lab-home", name = "Home", color = "#112233" },
  { id = "lab-work", name = "Work", color = "#445566" },
})

local labels = require("plugins.org.wd_agenda_labels")
labels.setup()
vim.wait(20, function() return false end, 5)
local ok, orgmode = pcall(require, "orgmode")
assert(ok, "orgmode did not load: " .. tostring(orgmode))
orgmode.setup({
  org_agenda_files = { inbox },
  org_default_notes_file = root .. "/life/refile.org",
  org_todo_keywords = { "TODO(t)", "DONE(d)" },
  org_agenda_skip_scheduled_if_done = true,
})
vim.cmd("edit " .. vim.fn.fnameescape(inbox))
vim.wait(50, function() return false end, 5)
require("orgmode.api.agenda").agenda({ from = today, span = "day" })

local function agenda_buffer()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "orgagenda" then
      return buf
    end
  end
end
local function buffer_has(text)
  local buf = agenda_buffer()
  if not buf then
    return false
  end
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find(text, 1, true) then
      return true
    end
  end
  return false
end
local function wait_for(text)
  assert(vim.wait(5000, function()
    return buffer_has(text)
  end, 20), "agenda did not render " .. text)
end
local function row_of(text)
  local buf = assert(agenda_buffer())
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find(text, 1, true) then
      return i - 1
    end
  end
end
local function marks_at(target_row)
  local buf = assert(agenda_buffer())
  local ns = assert(vim.api.nvim_get_namespaces()["WdAgendaLabels"], "WdAgendaLabels namespace missing")
  local found = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    if mark[2] == target_row then
      found[#found + 1] = mark[4]
    end
  end
  return found
end
local function chunks_of(mark)
  local text, groups, width = {}, {}, 0
  for _, chunk in ipairs(mark.virt_text or {}) do
    text[#text + 1] = chunk[1]
    width = width + vim.fn.strdisplaywidth(chunk[1])
    if type(chunk[2]) == "string" then
      groups[chunk[2]] = true
    end
  end
  local joined = table.concat(text)
  return joined:gsub("^%s+", ""):gsub("%s+$", ""), groups, width
end
local function find_view_line(line_nr)
  local view = orgmode.agenda.views[1]
  for _, line in ipairs(view:get_lines()) do
    if line.line_nr == line_nr then
      return line
    end
  end
end
local function switch_view(open, text)
  local previous = orgmode.agenda.views and orgmode.agenda.views[1]
  open()
  assert(vim.wait(5000, function()
    local view = orgmode.agenda.views and orgmode.agenda.views[1]
    return view ~= previous and view and view.view ~= nil and buffer_has(text)
  end, 20), "view did not render " .. text)
end
local function check_inline_replacement(label_row, unlabelled_row)
  local line = find_view_line(label_row + 1)
  assert(line and line.headline, "missing view line for inline replacement")
  local view = orgmode.agenda.views[1]
  view:rerender_agenda_line(line, line.headline)
  assert(#marks_at(label_row) == 1, "inline replacement lost the label on its own row")
  assert(#marks_at(unlabelled_row) == 0, "inline replacement moved label to following row")
end

wait_for("Labeled task")
local buf = assert(agenda_buffer())
local row = assert(row_of("Labeled task"))
local unrow = assert(row_of("Unlabelled task"))
assert(unrow == row + 1, "test rows must be adjacent")
local marks = marks_at(row)
assert(#marks == 1, "expected one label decoration on labeled row, got " .. #marks)
assert(#marks_at(unrow) == 0, "unlabelled row must not be decorated")
local text, groups = chunks_of(marks[1])
assert(
  text == "● Home  ● Work",
  string.format("unexpected decoration text: %q len=%d expected_len=%d", text, #text, #"● Home  ● Work")
)
assert(groups["WdAgendaLabelDot_112233"], "Home dot highlight missing")
assert(groups["WdAgendaLabelDot_445566"], "Work dot highlight missing")
local hl = vim.api.nvim_get_hl(0, { name = "WdAgendaLabelDot_112233" })
assert(hl.fg == tonumber("112233", 16), "Home dot color not applied")

-- Labels must sit in a right-aligned column just before right-aligned Org tags.
local function screen_row_ascii(row_1based)
  vim.cmd("redraw")
  local width = vim.api.nvim_win_get_width(assert(vim.fn.bufwinid(agenda_buffer())))
  local cells = {}
  for col = 1, width do
    local cell = vim.fn.screenstring(row_1based, col)
    if cell == nil or cell == "" then
      cell = " "
    elseif #cell > 1 or cell:byte() > 127 then
      cell = "#"
    end
    cells[col] = cell
  end
  return table.concat(cells)
end
local screen = screen_row_ascii(row + 1)
local title_start, title_end = screen:find("Labeled task", 1, true)
local label_start = screen:find("Home", 1, true)
local label_end = screen:find("Work", 1, true)
label_end = label_end + #"Work" - 1
local tag_start = screen:find(":weekenduo:", 1, true)
assert(
  title_end and label_start and label_end and tag_start,
  string.format(
    "screen pieces missing: screen=%q cols=%d title=%s label=%s label_end=%s tag=%s",
    screen,
    vim.api.nvim_win_get_width(assert(vim.fn.bufwinid(agenda_buffer()))),
    tostring(title_end),
    tostring(label_start),
    tostring(label_end),
    tostring(tag_start)
  )
)
assert(label_start > title_end, "label was not moved right of title: " .. screen)
assert(tag_start >= label_end + 3, "label not right-aligned before tags: " .. screen)

-- Selecting/highlighting the line must keep its background behind the label
-- and the alignment padding.
local agenda_win = assert(vim.fn.bufwinid(buf))
vim.api.nvim_set_current_win(agenda_win)
vim.api.nvim_win_set_cursor(agenda_win, { 1, 0 })
vim.wo[agenda_win].cursorline = false
vim.cmd("redraw")
local label_attr_off = vim.fn.screenattr(row + 1, label_start)
local pad_attr_off = vim.fn.screenattr(row + 1, title_end + 1)
vim.wo[agenda_win].cursorline = true
vim.api.nvim_win_set_cursor(agenda_win, { row + 1, 0 })
vim.cmd("redraw")
local base_attr = vim.fn.screenattr(row + 1, title_start)
assert(base_attr ~= 0, "cursorline highlight was not active")
local label_attr = vim.fn.screenattr(row + 1, label_start)
assert(label_attr ~= label_attr_off, "label highlight overrides selected-line background")
local pad_attr = vim.fn.screenattr(row + 1, title_end + 1)
assert(pad_attr ~= pad_attr_off, "label alignment padding overrides selected-line background")
local text_hl = vim.api.nvim_get_hl(0, { name = "WdAgendaLabelText" })
assert(text_hl.bg == nil, "label text highlight must be background-transparent")
vim.wo[agenda_win].cursorline = false

-- Inline replacement in the dated agenda must not leave a shifted extmark.
check_inline_replacement(row, unrow)

-- The same inline lifecycle must work in the TODO view.
switch_view(function()
  orgmode.agenda:todos({})
end, "Labeled task")
local todo_row = assert(row_of("Labeled task"))
local todo_unrow = assert(row_of("Unlabelled task"))
assert(todo_unrow == todo_row + 1, "TODO view rows must be adjacent")
check_inline_replacement(todo_row, todo_unrow)

-- Return to dated agenda for refresh/cursor, stale cache, identity checks and width bounds.
switch_view(function()
  require("orgmode.api.agenda").agenda({ from = today, span = "day" })
end, "Labeled task")
buf = assert(agenda_buffer())
row = assert(row_of("Labeled task"))
local win = assert(vim.fn.bufwinid(buf))
vim.api.nvim_set_current_win(win)
vim.api.nvim_win_set_cursor(win, { row + 1, 3 })
local cursor_before = vim.api.nvim_win_get_cursor(win)
write_cache({ { id = "lab-home", name = "Home renamed", color = "#aabbcc" } })
labels.refresh()
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(win), cursor_before), "label refresh must not move the cursor")
marks = marks_at(row)
assert(#marks == 1, "decoration count after cache refresh changed")
text, groups = chunks_of(marks[1])
assert(text == "● Home renamed", "decoration did not refresh from cache: " .. text)
assert(groups["WdAgendaLabelDot_aabbcc"], "renamed label color highlight missing")
assert(not groups["WdAgendaLabelDot_112233"], "old label color highlight still attached")

-- Clear/logout removes already-rendered private labels.
labels.clear()
assert(#marks_at(row) == 0, "clear must remove agenda label decorations")

-- Invalid cache identity must not render anything.
write_cache_obj({
  version = 2,
  target = "fixture",
  labels = { ["lab-home"] = { name = "Home", color = "#112233" } },
  items = { ["remote-1"] = { "lab-home" } },
})
labels.clear()
labels.refresh()
assert(#marks_at(row) == 0, "cache missing account must be rejected")

write_cache({ { id = "lab-home", name = "Home", color = "#112233" } })
local cfg_missing_account = vim.deepcopy(cfg)
cfg_missing_account.account = nil
write_config(cfg_missing_account)
labels.clear()
labels.refresh()
assert(#marks_at(row) == 0, "config missing account must reject cache")
write_config(cfg)
labels.clear()
labels.refresh()
assert(#marks_at(row) == 1, "valid cache should render again")

-- Atomic same-size replacement must invalidate memoized cache metadata.
local alt = {
  version = 2,
  account = "acc",
  target = "fixture",
  labels = { ["lab-home"] = { name = "Work", color = "#112233" } },
  items = { ["remote-1"] = { "lab-home" } },
}
local tmp_cache = cache_path .. ".tmp"
vim.fn.writefile({ vim.json.encode(alt) }, tmp_cache)
assert(vim.fn.rename(tmp_cache, cache_path) == 0, "atomic cache rename failed")
labels.refresh()
marks = marks_at(row)
assert(#marks == 1, "expected mark after atomic cache replacement")
text = chunks_of(marks[1])
assert(text == "● Work", "atomic cache replacement left stale memoized label: " .. text)

-- Long labels must be truncated before right-aligned tags at narrow widths,
-- respecting production line-number gutters and window resizes.
vim.wo[win].number = true
vim.wo[win].relativenumber = true
vim.wo[win].numberwidth = 4
vim.wo[win].signcolumn = "no"
vim.o.columns = 72
assert(vim.api.nvim_win_get_width(win) == 72, "window did not resize for narrow width test")
write_cache({
  { id = "lab-home", name = "Home is where the heart is", color = "#112233" },
  { id = "lab-work", name = "Work", color = "#445566" },
})
labels.refresh()
marks = marks_at(row)
assert(#marks == 1, "expected truncated label mark")
local virt_width
text, groups, virt_width = chunks_of(marks[1])
assert(text:find("…", 1, true) or not text:find("Work", 1, true), "long labels were not truncated: " .. text)
local function assert_no_tag_overlap(mark)
  local mtext, _, mwidth = chunks_of(mark)
  local buf_line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  local tag_width = 0
  local line = find_view_line(row + 1)
  if line and type(line.tokens) == "table" then
    for _, token in ipairs(line.tokens) do
      if token.virt_text_pos == "right_align" and type(token.content) == "string" then
        tag_width = math.max(tag_width, vim.fn.strdisplaywidth(token.content))
      end
    end
  end
  local textoff = vim.fn.getwininfo(win)[1].textoff
  local available = vim.api.nvim_win_get_width(win) - textoff - vim.fn.strdisplaywidth(buf_line)
  assert(mwidth <= available, string.format("labels overlap tags: virt=%d avail=%d textoff=%d text=%q line=%q", mwidth, available, textoff, mtext, buf_line))
end
assert_no_tag_overlap(marks[1])
-- Shrinking an already rendered window must refresh truncation automatically.
vim.o.columns = 60
assert(vim.wait(500, function()
  local shrunk = marks_at(row)
  if #shrunk == 0 then
    return true
  end
  local _, _, width_now = chunks_of(shrunk[1])
  return width_now <= 2
end, 20), "window shrink did not clear or shrink label overlap")
local shrunk_marks = marks_at(row)
if #shrunk_marks > 0 then
  assert_no_tag_overlap(shrunk_marks[1])
end
print("PASS org_agenda_labels")
