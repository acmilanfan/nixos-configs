-- Load repository configuration against installed plugins; all writes go to fixtures.
local config_dir = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.termguicolors = true -- Match the normal Neovim configuration's GUI color faces.
vim.opt.runtimepath:prepend(config_dir)
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end
require("telescope").load_extension("orgmode")
local root = vim.fn.expand("~/ai/artifacts/nixos-configs/org-integration-") .. vim.fn.getpid()
vim.g.org_root = root
-- Never load the real bridge config or launch production sync from this test.
vim.env.WD_ORG_BRIDGE_CONFIG = root .. "/disabled-bridge-config.json"
-- Fixtures are disposable; remove them on success and failure alike.
local ok, err = xpcall(function()
  local function fixture(relative, lines)
    local path = root .. "/life/" .. relative
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    assert(vim.fn.writefile(lines, path) == 0)
    return path
  end
  local ideas_path = fixture("notes/ideas/ideas.org", { "* Ideas :idea:" })
  local weekenduo_archive = fixture("notes/archive/weekenduo-2024.org", {
    "#+TITLE: Weekenduo history — 2024", "* Weekenduo — Historic cake src_sh｛echo example｝ :weekenduo_private:",
    ":PROPERTIES:", ":WEEKENDUO_ARCHIVE_ID: 1", ":WEEKENDUO_STATE: completed", ":END:", "[2024-07-04 Thu]",
    ": archival body search marker", ": * TODO untrusted heading", ": #+INCLUDE∶ no-file",
  })
  local tasks_path = fixture("tasks/tasks.org", { "* Other section", "** Tasks", "* Tasks :task:" })
  fixture("refile.org", { "* Inbox" })
  local current = fixture("projects/current/active.org", {
    "#+TITLE: Active", "#+CATEGORY: Active", "#+FILETAGS: :project:", "* Active",
    "** Outcome", "- [ ] Deliver the result", "** TODO Deliver :this:next_action:",
  })
  fixture("projects/planning/later.org", { "* Later :project:", "** TODO Future :next:" })
  fixture("projects/finished/history.org", { "* Historical reference" })
  for name in pairs(package.loaded) do if name:match("^plugins%.org") then package.loaded[name] = nil end end
  require("plugins.orgmode")
  local orgmode, core = require("orgmode"), require("plugins.org.core")
  for _, command in ipairs({ "OrgCheck", "OrgProjectReview", "OrgIdeaReview", "OrgIdeaPromote", "OrgNoteNew", "OrgKnowledge" }) do
    assert(vim.fn.exists(":" .. command) == 2, "Missing command: " .. command)
  end
  local agenda_files = orgmode.files:filenames()
  assert(vim.tbl_contains(agenda_files, current))
  assert(not vim.tbl_contains(agenda_files, root .. "/life/projects/planning/later.org"))
  assert(not vim.tbl_contains(agenda_files, ideas_path))
  assert(not vim.tbl_contains(agenda_files, weekenduo_archive))
  local archive_heading = core.headlines(weekenduo_archive)
  assert(#archive_heading == 1 and not archive_heading[1].todo_value)
  local function check_inert(node)
    assert(node:type() ~= "inline_code_block", "archive title parsed as inline source")
    for child in node:iter_children() do check_inert(child) end
  end
  check_inert(orgmode.files:get(weekenduo_archive).root)
  local picked = core.pick
  core.pick = function(_, entries)
    assert(vim.iter(entries):any(function(entry)
      return entry.filename == weekenduo_archive and entry.title:find("Weekenduo — Historic cake", 1, true) == 1
    end))
  end
  vim.cmd("OrgKnowledge")
  core.pick = picked
  local grep = vim.system({ "rg", "--glob", "*.org", "archival body search marker", root .. "/life/notes" }):wait()
  assert(grep.code == 0 and grep.stdout:find(weekenduo_archive, 1, true))
  print("PASS Weekenduo history is inert, searchable knowledge outside the execution agenda")
  print("PASS execution agenda excludes planning, notes and history")

  orgmode.capture:open_template_by_shortcut("i") -- Its promise resolves on close, not on opening.
  assert(vim.wait(5000, function() return vim.b.org_capture == true end, 10), "Capture window did not open")
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "* IDEA Integration capture :next:" })
  orgmode.capture:refile()
  assert(vim.wait(5000, function()
    return table.concat(core.read(ideas_path), "\n"):find("Integration capture", 1, true) ~= nil
  end, 10), "Capture did not reach the ideas file")
  local ideas = require("plugins.org.ideas").collect()
  assert(#ideas == 1 and ideas[1].title == "Integration capture" and ideas[1].headline.level == 2)
  assert(vim.tbl_contains(ideas[1].tags, "next"))
  print("PASS idea capture lands under Ideas and keeps the next planning tag")

  orgmode.capture:open_template_by_shortcut("t")
  assert(vim.wait(5000, function() return vim.b.org_capture == true end, 10))
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "* TODO Integration task" })
  orgmode.capture:refile()
  assert(vim.wait(5000, function()
    return table.concat(core.read(tasks_path), "\n"):find("Integration task", 1, true) ~= nil
  end, 10))
  local task = assert(vim.iter(core.headlines(tasks_path)):find(function(h) return h.title == "Integration task" end))
  assert(task.level == 2 and task.parent.title == "Tasks" and vim.tbl_contains(task.all_tags, "task"))
  print("PASS task capture lands under Tasks and inherits its tag")

  local task_buf = vim.fn.bufnr(tasks_path)
  if task_buf ~= -1 then vim.api.nvim_buf_delete(task_buf, {}) end
  assert(vim.fn.writefile({ "* Separate section" }, tasks_path) == 0)
  orgmode.capture:open_template_by_shortcut("t")
  assert(vim.wait(5000, function() return vim.b.org_capture == true end, 10))
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "* TODO First task" })
  orgmode.capture:refile()
  assert(vim.wait(1000, function()
    return table.concat(core.read(tasks_path), "\n"):find("First task", 1, true) ~= nil
  end, 10), "Capture should create the missing Tasks heading")
  assert(vim.tbl_contains(core.read(tasks_path), "* Tasks :task:"))
  assert(vim.tbl_contains(core.read(tasks_path), "** TODO First task"))
  assert(vim.tbl_contains(core.read(tasks_path), "* Separate section"))
  print("PASS task capture creates a missing Tasks heading without replacing existing sections")

  local clean_tasks = core.read(tasks_path)
  local ambiguous = vim.list_extend(vim.list_slice(clean_tasks), { "* TASKS" })
  core.write(tasks_path, ambiguous)
  orgmode.capture:open_template_by_shortcut("t")
  assert(vim.wait(5000, function() return vim.b.org_capture == true end, 10))
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "* TODO Must not be written" })
  local captured, capture_err = pcall(orgmode.capture.refile, orgmode.capture)
  assert(not captured and tostring(capture_err):find("Multiple top-level Tasks headings", 1, true))
  assert(vim.deep_equal(core.read(tasks_path), ambiguous) and vim.b.org_capture)
  orgmode.capture:kill(false)
  core.write(tasks_path, clean_tasks)
  print("PASS ambiguous Tasks roots leave the capture and destination unchanged")

  local capture_target = fixture("notes/tech/captured-note.org", { "* Captured notes" })
  orgmode.capture:open_template_by_shortcut("n")
  assert(vim.wait(5000, function() return vim.b.org_capture == true end, 10))
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "* NOTE Captured knowledge", "Keep this captured body" })
  local capture_source = core.current_headline()
  require("plugins.org.notes").refile_to(capture_source, { filename = capture_target, lnum = 1, file_root = false })
  assert(table.concat(core.read(capture_target), "\n"):find("** NOTE Captured knowledge", 1, true))
  assert(table.concat(core.read(capture_target), "\n"):find("Keep this captured body", 1, true))
  assert(not vim.b.org_capture)
  print("PASS transactional knowledge refiling also finalizes capture buffers")

  vim.cmd("OrgProjectReview")
  assert(#vim.fn.getqflist() == 2, "Review must include current and planning projects")
  vim.cmd("cclose")
  vim.cmd("edit " .. vim.fn.fnameescape(current))
  vim.cmd("OrgProjectReviewed")
  assert(core.headlines(current)[1]:get_property("REVIEWED"))
  vim.cmd("OrgProjectPlan")
  assert(vim.api.nvim_buf_get_name(0) == root .. "/life/projects/planning/active.org")
  assert(not vim.tbl_contains(orgmode.files:filenames(), current))
  print("PASS commands record reviews and refresh the agenda after lifecycle moves")

  local note = require("plugins.org.notes").create("tech", "Integration note")
  vim.cmd("edit " .. vim.fn.fnameescape(note))
  local selected = { filename = root .. "/life/projects/finished/history.org", lnum = 1,
    title = "Historical reference", file_root = false }
  local pick = core.pick
  core.pick = function(_, _, callback) callback(selected) end -- Headless user selection only.
  require("plugins.org.notes").insert_link()
  core.pick = pick
  local custom_id = core.headlines(selected.filename)[1]:get_property("CUSTOM_ID")
  assert(custom_id)
  assert(table.concat(core.read(note), "\n"):find("[[file:../../projects/finished/history.org::#" .. custom_id .. "][Historical reference]]", 1, true))
  print("PASS knowledge links target non-agenda historical headings")

  local refile_source = fixture("notes/tech/refile-source.org", { "* Move this", "Keep its body" })
  vim.cmd("edit " .. vim.fn.fnameescape(refile_source))
  core.pick = function(_, entries, callback)
    for _, item in ipairs(entries) do
      if item.filename == root .. "/life/tasks/tasks.org" and item.file_root then callback(item) return end
    end
    error("Task destination missing")
  end
  require("plugins.org.notes").refile()
  core.pick = pick
  assert(table.concat(core.read(root .. "/life/tasks/tasks.org"), "\n"):find("Keep its body", 1, true))
  assert(not table.concat(core.read(refile_source), "\n"):find("Keep its body", 1, true))
  print("PASS knowledge refiling retains execution destinations and moves content")

  local function local_map(lhs)
    local map = vim.fn.maparg(lhs, "n", false, true)
    assert(map.buffer == 1 and map.nowait == 1, lhs .. " must be a buffer-local nowait map: " .. vim.inspect(map))
  end
  local headless = fixture("notes/tech/no-heading.org", { "Text before any heading" })
  vim.cmd("edit " .. vim.fn.fnameescape(headless))
  local_map("<leader>op")
  assert(vim.fn.maparg("<leader>opr", "n") ~= "" and vim.fn.maparg("<leader>onk", "n") ~= "")
  local notify, errors = vim.notify, {}
  vim.notify = function(msg, level) if level == vim.log.levels.ERROR then errors[#errors + 1] = msg end end
  vim.v.errmsg = ""
  vim.api.nvim_feedkeys(vim.keycode("<leader>op"), "mx", false) -- Mapping errors surface in v:errmsg, not here.
  vim.notify = notify
  assert(vim.v.errmsg == "", "Refile off a heading must not raise: " .. vim.v.errmsg)
  assert(#errors == 1 and errors[1]:find("Place the cursor in an Org heading", 1, true), vim.inspect(errors))
  vim.cmd("edit " .. vim.fn.fnameescape(fixture("calories.org", { "* Food Library" })))
  local_map("<leader>on")
  print("PASS buffer-local refile and calorie maps skip global prefix waits and report errors")

  local preview_path = fixture("notes/tech/preview.org", { "* Preview" })
  vim.cmd("edit " .. vim.fn.fnameescape(preview_path))
  local preview_map = vim.fn.maparg("<leader>ov", "n", false, true)
  assert(preview_map.buffer == 1, "preview toggle must be buffer-local: " .. vim.inspect(preview_map))
  assert(vim.fn.exists(":OrgPreview") == 2, "OrgPreview command must exist")
  print("PASS org preview is wired into org buffers")

  vim.cmd("OrgWeekPool 2026-12-02")
  local pool = root .. "/life/tasks/weekly-pool-2026-11-30.org"
  assert(vim.api.nvim_buf_get_name(0) == pool)
  local skeleton = table.concat(vim.fn.readfile(pool), "\n")
  assert(skeleton:find("* Committed\n", 1, true) and skeleton:find("* Options\n", 1, true))
  assert(skeleton:find("* Carry forward / decisions", 1, true))
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "- Keep this note" })
  vim.cmd("write")
  local edited = vim.fn.readfile(pool)
  vim.cmd("OrgWeekPool 2026-11-30")
  assert(vim.deep_equal(edited, vim.fn.readfile(pool)))
  assert(not pcall(vim.cmd, "OrgWeekPool 2026-02-30"))
  local week = require("plugins.org.week_pool")
  assert(week.monday("next", os.time({ year = 2026, month = 11, day = 29, hour = 12 })) == "2026-11-30")
  print("PASS weekly pool date aliases, exclusive creation, and non-overwrite")

  local task_path = root .. "/life/tasks/tasks.org"
  vim.fn.writefile({ "* Tasks", "** TODO Pool integration task", "SCHEDULED: <2026-12-02 Wed>", "Keep task notes" }, task_path)
  core.refresh()
  vim.cmd.edit(task_path)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd("OrgWeekAdd 2026-12-02")
  local linked = table.concat(vim.fn.readfile(pool), "\n")
  local link = assert(linked:match("%* Options\n.-(%- %[%[file:%./tasks%.org::#[^%]]+%]%[Pool integration task%]%])"))
  local task_lines = vim.fn.readfile(task_path)
  assert(task_lines[2] == "** TODO Pool integration task" and task_lines[3] == "SCHEDULED: <2026-12-02 Wed>")
  assert(task_lines[#task_lines] == "Keep task notes")
  vim.cmd("OrgWeekAdd 2026-11-30")
  assert(table.concat(vim.fn.readfile(pool), "\n") == linked)
  vim.cmd.edit(pool)
  local pool_lines = vim.fn.readfile(pool)
  local link_at
  for i, line in ipairs(pool_lines) do if line == link then link_at = i end end
  table.remove(pool_lines, assert(link_at))
  table.insert(pool_lines, 4, link)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, pool_lines)
  vim.cmd("write")
  vim.cmd.edit(task_path)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd("OrgWeekAdd 2026-11-30")
  assert(vim.deep_equal(vim.fn.readfile(pool), pool_lines))
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "Unsaved edit" })
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-11-30"))
  assert(vim.deep_equal(task_lines, vim.fn.readfile(task_path)))
  vim.cmd("edit!")
  orgmode.agenda:todos():wait()
  local agenda_buf = vim.api.nvim_get_current_buf()
  local row
  for i, line in ipairs(vim.api.nvim_buf_get_lines(agenda_buf, 0, -1, false)) do
    if line:find("Pool integration task", 1, true) then row = i break end
  end
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-07"))
  vim.api.nvim_win_set_cursor(0, { assert(row, "No agenda task row"), 0 })
  vim.cmd("OrgWeekAdd 2026-12-07")
  local next_pool = root .. "/life/tasks/weekly-pool-2026-12-07.org"
  assert(table.concat(vim.fn.readfile(next_pool), "\n"):find(link, 1, true))
  assert(vim.api.nvim_get_current_buf() == agenda_buf)
  assert(vim.deep_equal(task_lines, vim.fn.readfile(task_path)))
  print("PASS weekly pool adds stable links from file and agenda, with no duplicate or task state changes")

  local stale = fixture("tasks/stale.org", { "* TODO Stale weekly task", ":PROPERTIES:", ":CUSTOM_ID: gone", ":END:" })
  core.refresh()
  orgmode.agenda:todos():wait()
  local stale_row
  for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find("Stale weekly task", 1, true) then stale_row = i break end
  end
  vim.api.nvim_win_set_cursor(0, { assert(stale_row, "No cached task row"), 0 })
  assert(vim.uv.fs_unlink(stale))
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-21"))
  assert(not vim.uv.fs_stat(root .. "/life/tasks/weekly-pool-2026-12-21.org"))

  local states = fixture("tasks/pool-eligibility.org",
    { "* IDEA Idea only", "* NOTE Note only", "* DONE Finished task", "* TODO Unanchored real task" })
  vim.cmd.edit(states)
  for line = 1, 3 do
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-21"), "Non-actionable heading linked on line " .. line)
  end
  local state_bytes = vim.fn.readfile(states, "b")
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  local write = core.write
  core.write = function(path, lines)
    if path == next_pool then error("Simulated pool write failure") end
    return write(path, lines)
  end
  local added = pcall(vim.cmd, "OrgWeekAdd 2026-12-07")
  core.write = write
  assert(not added and vim.deep_equal(state_bytes, vim.fn.readfile(states, "b")))
  local pool_bytes = vim.fn.readfile(next_pool, "b")
  core.write = function(path, lines)
    if path == states then error("Simulated anchor write failure") end
    return write(path, lines)
  end
  added = pcall(vim.cmd, "OrgWeekAdd 2026-12-07")
  core.write = write
  assert(not added and vim.deep_equal(pool_bytes, vim.fn.readfile(next_pool, "b")))

  local invalid_pool = fixture("tasks/weekly-pool-2026-12-14.org", { "* Committed" })
  vim.cmd.edit(task_path)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-14"))
  assert(vim.deep_equal(vim.fn.readfile(invalid_pool), { "* Committed" }))
  vim.fn.writefile({ "* Options", "* Options" }, invalid_pool)
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-14"))
  vim.cmd.edit(next_pool)
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "Unsaved pool note" })
  vim.cmd.edit(task_path)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  assert(not pcall(vim.cmd, "OrgWeekAdd 2026-12-07"))
  vim.cmd.edit(next_pool)
  assert(vim.bo.modified)
  vim.cmd("edit!")

  local function source_id(n) return ("00000000-0000-4000-8000-%012d"):format(n) end
  local function props(n) return ":WEEKENDUO_SOURCE_ID: " .. source_id(n) end
  local matches = fixture("projects/current/preview-matches.org", {
    "* Project", "** TODO Renamed local action", ":PROPERTIES:", ":CUSTOM_ID: stable-local", props(1), ":END:",
    "** DONE Finished action", ":PROPERTIES:", props(2), ":END:",
    "** TODO First claimant", ":PROPERTIES:", props(3), ":END:",
    "** TODO Second claimant", ":PROPERTIES:", props(3), ":END:",
    "** Archived :ARCHIVE:", "*** TODO Archived action", ":PROPERTIES:", props(4), ":END:",
    "** COMMENT", "*** TODO Hidden action", ":PROPERTIES:", props(5), ":END:",
    "** TODO COMMENT Hidden", "*** TODO Also hidden", ":PROPERTIES:", props(6), ":END:",
  })
  local old_pool = fixture("tasks/weekenduo-pool-2026-11-27.org",
    { "* TODO Old pool row", ":PROPERTIES:", props(4), ":END:" })
  local historical = fixture("notes/projects/weekenduo-review-2026-11-29.org",
    { "* TODO Old reference row", ":PROPERTIES:", props(5), ":END:" })
  local before = {}
  for _, path in ipairs({ matches, old_pool, historical, next_pool, task_path }) do
    before[path] = vim.fn.readfile(path, "b")
  end
  local user = "12345678-1234-4123-8123-123456789abc"
  local events = {}
  for n, title in ipairs({ "Old remote title", "Remote still open", "Two matches", "Archived only", "Reference only", "Commented only" }) do
    events[n] = { id = source_id(n), owner = user, task = true, done = false, title = title, tags = { { name = "this" } } }
  end
  local snapshot_path = fixture("test-snapshot.json",
    { vim.json.encode({ version = 1, as_of = "2026-11-29T15:00:00Z", owner = user, events = events }) })
  vim.env.WD_USER_ID = user
  vim.env.WD_WEEK_PREVIEW_SNAPSHOT = snapshot_path
  vim.cmd("OrgWeekPreview 2026-11-30")
  assert(vim.wait(10000, function() return vim.bo.buftype == "nofile" and vim.b.org_week_preview == true end),
    "Preview did not open")
  local output = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  assert(output:find("2026-11-29T15:00:00Z", 1, true) and output:find("snapshot", 1, true))
  assert(output:match("Old remote title[^\n]*Already in Org[^\n]*::#stable%-local"))
  assert(output:match("Remote still open[^\n]*Already in Org[^\n]*DONE"))
  assert(output:match("Two matches[^\n]*Ambiguous"))
  assert(output:match("Archived only[^\n]*Not in Org") and output:match("Reference only[^\n]*Not in Org"))
  assert(output:match("Commented only[^\n]*Not in Org"))
  assert(not vim.bo.modifiable)
  for path, contents in pairs(before) do assert(vim.deep_equal(vim.fn.readfile(path, "b"), contents), path) end
  print("PASS read-only weekly preview classifies exact IDs and labels an offline snapshot")
end, debug.traceback)
vim.fn.delete(root, "rf")
assert(ok, err)
print("Integration checks passed")
