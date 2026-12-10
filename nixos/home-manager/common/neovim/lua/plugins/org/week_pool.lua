local core = require("plugins.org.core")
local M = {}
local helper = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/weekly_preview.py"

local function date_at(t, offset)
  return os.time({ year = t.year, month = t.month, day = t.day + offset, hour = 12 })
end

function M.monday(arg, now)
  local day = os.date("*t", now or os.time())
  local next_week = arg == "next"
  if arg and arg ~= "" and arg ~= "this" and not next_week then
    local y, m, d = arg:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    assert(y, "Use this, next, or YYYY-MM-DD")
    local timestamp = date_at({ year = tonumber(y), month = tonumber(m), day = tonumber(d) }, 0)
    assert(timestamp and os.date("%Y-%m-%d", timestamp) == arg, "Invalid calendar date")
    day = os.date("*t", timestamp)
  end
  return os.date("%Y-%m-%d", date_at(day, (next_week and 7 or 0) - (day.wday + 5) % 7))
end

local function pool_path(monday)
  return core.root() .. "/life/tasks/weekly-pool-" .. monday .. ".org"
end

local function ensure_pool(path, monday)
  if not vim.uv.fs_lstat(path) then
    core.create_file(path, { "#+TITLE: Weekly pool — " .. monday, "#+STARTUP: overview", "",
      "* Committed", "", "* Options", "", "* Carry forward / decisions", "" })
  end
  assert(vim.uv.fs_lstat(path).type == "file", "The weekly pool path is not a regular file")
end

local function assert_saved(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    assert(not vim.bo[buf].modified, "Save or discard pending edits before adding a link: " .. path)
    assert(not vim.bo[buf].readonly and vim.bo[buf].modifiable, "Cannot edit " .. path)
    assert(vim.deep_equal(vim.fn.readfile(path), core.read(path)), "Reload the file changed on disk: " .. path)
  end
end

local function task_at_cursor()
  if vim.bo.filetype ~= "orgagenda" then
    assert(vim.bo.buftype == "", "Open a saved Org task or agenda row")
    local headline = core.current_headline()
    return headline.file.filename, headline.position.start_line, headline.line
  end
  local item = require("orgmode").agenda:_get_headline()
  assert(item, "Place the cursor on an agenda task row")
  return item.file.filename, item:get_range().start_line, item:get_headline_line_content()
end

local open_states = { TODO = true, DOING = true, HOLD = true }
local function visible_task(h, include_closed)
  if not h or not (open_states[h.todo_value] or include_closed and h.todo_type == "DONE") then return false end
  while h do
    if h.is_archived or h.title == "COMMENT" or h.title:match("^COMMENT%s") then return false end
    h = h.parent
  end
  return true
end

local function relative_link(pool, source, title, selector)
  return core.link(pool, source, title, selector):gsub("^%[%[file:([^./])", "[[file:./%1")
end

local function options_position(lines)
  local first, last
  for _, row in ipairs(core.active_lines(lines)) do
    if row.text:match("^%* Options%s*$") then
      assert(not first, "More than one Options section")
      first = row.lnum
    elseif first and not last and row.text:match("^%* ") then
      last = row.lnum - 1
    end
  end
  assert(first, "Missing top-level Options section")
  local pos = last or #lines
  while pos > first and lines[pos]:match("^%s*$") do pos = pos - 1 end
  return pos
end

function M.add(arg)
  local monday = M.monday(arg)
  local path = pool_path(monday)
  local source, line, old_line = task_at_cursor()
  assert(core.within(source, core.root() .. "/life") and source ~= path, "Choose an Org task in life/")
  assert(vim.fn.filereadable(source) == 1, "Task file is missing; refresh the agenda")
  assert_saved(source)
  assert_saved(path)
  local file = require("orgmode.api").load(source):reload()
  local h = file:get_headline_on_line(line)
  assert(visible_task(h, false) and h.line == old_line, "Not a current task heading; refresh the agenda")
  local title = h.title
  ensure_pool(path, monday)
  local lines = core.read(path)
  local selector
  local id = h:get_property("CUSTOM_ID")
  if id then
    assert(id:match("^[^%[%]#%s]+$"), "Invalid CUSTOM_ID on task")
    selector = "::#" .. id
  end
  for _, link in ipairs(core.links(lines)) do
    local dest, suffix = core.local_target(path, link.target)
    if dest == source and (suffix == selector or suffix == "::*" .. title) then return end
  end
  local pos = options_position(lines)
  assert(vim.fn.filewritable(path) == 1, "Cannot write " .. path)
  local original_source, new_source
  if not selector then
    assert(vim.fn.filewritable(source) == 1, "Cannot write " .. source)
    local anchor = core.new_id()
    selector = "::#" .. anchor
    original_source = core.read(source)
    new_source = core.with_property(original_source, line, "CUSTOM_ID", anchor)
  end
  local link = relative_link(path, source, title, selector)
  local updated = vim.list_slice(lines)
  table.insert(updated, pos + 1, "- " .. link)
  local ok, err = pcall(function()
    if new_source then core.write(source, new_source) end
    core.write(path, updated)
  end)
  if not ok then
    local restore_failed = {}
    local function restore(target, previous)
      if not vim.deep_equal(core.read(target), previous) or not vim.deep_equal(vim.fn.readfile(target), previous) then
        if not pcall(core.restore, target, previous) then table.insert(restore_failed, target) end
      end
    end
    restore(path, lines)
    if original_source then restore(source, original_source) end
    assert(#restore_failed == 0, "Add failed; could not restore " .. table.concat(restore_failed, ", "))
    error(err)
  end
end

local function preview_lines(monday, data)
  local path = pool_path(monday)
  local wanted, matches = {}, {}
  for _, row in ipairs(data.candidates) do wanted[row.id] = true end
  local life = core.root() .. "/life/"
  for _, source in ipairs(core.files("execution")) do
    local rel = source:sub(#life + 1)
    if (rel:match("^tasks/") or rel:match("^projects/current/") or rel:match("^work/")
        or rel == "refile.org" or rel == "1refile_mobile.org")
        and not rel:match("^tasks/weekly%-pool%-") and not rel:match("^tasks/weekenduo%-pool%-") then
      for _, h in ipairs(core.headlines(source)) do
        local id = h:get_property("WEEKENDUO_SOURCE_ID")
        id = id and id:lower()
        if wanted[id] and visible_task(h, true) then
          matches[id] = matches[id] or {}
          table.insert(matches[id], h)
        end
      end
    end
  end
  local label = data.source == "snapshot" and "offline snapshot" or "live Weekenduo search"
  local lines = { "Weekly preview — " .. monday .. " · " .. label .. " · " .. data.as_of,
    "Candidates only. This preview does not import, schedule, or update tasks.", "" }
  local group
  for _, row in ipairs(data.candidates) do
    local next_group = type(row.day) == "string" and row.day or "Unscheduled · this"
    if group ~= next_group then
      group = next_group
      vim.list_extend(lines, { "* " .. group })
    end
    local found = matches[row.id] or {}
    local status = "Not in Org"
    if #found > 1 then
      status = ("Ambiguous (%d Org tasks)"):format(#found)
    elseif #found == 1 then
      local h = found[1]
      local id = h:get_property("CUSTOM_ID")
      local selector = id and id:match("^[^%[%]#%s]+$") and "::#" .. id or "::" .. h.position.start_line
      status = "Already in Org (" .. h.todo_value .. ") "
        .. relative_link(path, h.file.filename, h.title:gsub("%c", ""), selector)
    end
    table.insert(lines, "- " .. row.title:gsub("%c", "") .. " — " .. status)
  end
  if #data.candidates == 0 then table.insert(lines, "No matching Weekenduo candidates.") end
  return lines
end

function M.preview(arg)
  local monday = M.monday(arg)
  local snapshot = vim.env.WD_WEEK_PREVIEW_SNAPSHOT
  local command = { "python3", helper, "--monday", monday }
  local input = ""
  if snapshot and snapshot ~= "" then
    vim.list_extend(command, { "--snapshot", vim.fn.expand(snapshot) })
  else
    assert(vim.env.WD_API_URL and vim.env.WD_USER_ID, "Set WD_API_URL and WD_USER_ID before requesting a live preview")
    input = vim.fn.inputsecret("Supabase user access token: ")
    if input == "" then return end
  end
  vim.system(command, { stdin = input, text = true, timeout = 35000 }, vim.schedule_wrap(function(result)
    if result.code ~= 0 then
      local message = vim.trim(result.stderr or "")
      vim.notify(message ~= "" and message or "Weekenduo preview failed or timed out", vim.log.levels.ERROR)
      return
    end
    local ok, lines = pcall(function()
      return preview_lines(monday, vim.json.decode(result.stdout))
    end)
    if not ok then
      vim.notify("Could not render the Weekenduo preview", vim.log.levels.ERROR)
      return
    end
    local buf = vim.api.nvim_create_buf(false, true)
    -- Place the scratch name next to the pool so its relative links resolve.
    vim.api.nvim_buf_set_name(buf, vim.fs.dirname(pool_path(monday)) .. "/[Weekly preview " .. buf .. "]")
    vim.bo[buf].bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = "org"
    vim.bo[buf].modifiable = false
    vim.b[buf].org_week_preview = true
    vim.cmd("split")
    vim.api.nvim_win_set_buf(0, buf)
  end))
end

function M.setup()
  vim.api.nvim_create_user_command("OrgWeekPool", function(args)
    local monday = M.monday(args.args)
    local path = pool_path(monday)
    ensure_pool(path, monday)
    vim.cmd.edit(path)
  end, { nargs = "?", desc = "Create or open an Org weekly pool" })
  vim.api.nvim_create_user_command("OrgWeekAdd", function(args) M.add(args.args) end,
    { nargs = "?", desc = "Add a task link to the weekly pool's Options" })
  core.command("OrgWeekPreview", function(args) M.preview(args.args) end,
    { nargs = "?", desc = "Preview Weekenduo candidates without changing tasks" })
end

return M
