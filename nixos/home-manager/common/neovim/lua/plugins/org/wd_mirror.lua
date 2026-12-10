local core = require("plugins.org.core")
local M = {}
local current, attached, clearing, guarded_capture, agenda_tags_guarded
local state = "disabled"

local function no_editor_cache(buf)
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
end

local function protect(buf)
  no_editor_cache(buf)
  vim.bo[buf].readonly = true
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
end

local function detach(scoped_path)
  local was_attached = attached
  local path = was_attached or scoped_path
  if not path then return end
  if was_attached then
    local files = require("orgmode").files
    for i = #files.paths, 1, -1 do
      if files.paths[i] == path then table.remove(files.paths, i) end
    end
    files.files[path], files.all_files[path] = nil, nil
    attached = nil
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if (name == path or name ~= "" and vim.uv.fs_realpath(name) == path) and not vim.bo[buf].modified then
      vim.api.nvim_buf_delete(buf, { force = false })
    end
  end
  if not was_attached then return end
  require("orgmode").agenda.views = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "orgagenda" then
      vim.bo[b].modifiable = true
      vim.api.nvim_buf_set_lines(b, 0, -1, false, { "Weekenduo mirror detached. Reopen this agenda view." })
      vim.bo[b].modifiable = false
    end
  end
end

local function attach(path, settings)
  if path ~= settings.path then return false end
  local stat = vim.uv.fs_lstat(path)
  if not stat or stat.type ~= "file" or stat.mode % 512 ~= 384 or vim.uv.fs_realpath(path) ~= path then return false end
  if not core.within(path, settings.root) or core.within(path, settings.workspace) then return false end
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.bo[buf].modified then return false end
  if attached and attached ~= path then detach() end
  local files = require("orgmode").files
  if not vim.tbl_contains(files.paths, path) then table.insert(files.paths, path) end
  attached = path
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    protect(buf)
    vim.api.nvim_buf_call(buf, function() vim.cmd.checktime() end)
  end
  if not files:load_file_sync(path, { persist = true }) then detach(); return false end
  return true
end

local function redraw_visible_agenda()
  local agenda = require("orgmode").agenda
  if #agenda.views == 0 then return end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "orgagenda" then
      vim.api.nvim_win_call(win, function() agenda:render() end)
      return
    end
  end
end

local function invoke(settings, action, callback)
  local done = false
  local function finish(result)
    if done then return end
    done = true
    vim.schedule(function() callback(type(result) == "table" and result or {}) end)
  end
  local ok, job = pcall(settings.run, action, finish)
  if ok then return job end
  finish({ state = "runner-failed" })
end

function M.pull()
  local settings = current
  if not settings or settings.pending then return end
  settings.pending = true
  settings.started = vim.uv.hrtime()
  state = "pulling"
  settings.job = invoke(settings, "pull", function(result)
    settings.pending = false
    settings.job = nil
    if current ~= settings then
      if settings.clear_after then settings.clear_after() end
      return
    end
    if result.scope ~= settings.scope or result.mirrorPath ~= nil and result.mirrorPath ~= settings.path then
      detach()
      state = "scope-unavailable"
    elseif (result.state == "ready" or result.state == "stale") and attach(result.mirrorPath, settings) then
      state = result.state
      redraw_visible_agenda()
    else
      detach()
      state = vim.tbl_contains({ "sign-in-required", "cancelled", "clear-failed", "busy" }, result.state)
        and result.state or "pull-failed"
    end
  end)
end

local function workspace_open()
  return core.within(vim.api.nvim_buf_get_name(0), current.workspace)
    or core.within(vim.fn.getcwd(), current.workspace)
end

local function refresh_if_needed()
  if current and not current.manual_only and workspace_open() and
    (not current.started or vim.uv.hrtime() - current.started > 60 * 1e9) then M.pull() end
end

function M.sign_out()
  if state == "clearing" then return end
  local settings = current or clearing
  current = nil
  detach(settings and settings.path)
  clearing = settings
  state = settings and "clearing" or "disabled"
  if not settings then return end
  local function clear()
    settings.clear_after = nil
    invoke(settings, "clear", function(result)
      if clearing == settings then
        if result.state == "cleared" and result.scope == settings.scope then
          clearing = nil
          state = "disabled"
        else
          state = "clear-failed"
        end
      end
    end)
  end
  if settings.pending then settings.clear_after = clear else clear() end
end

function M.configure(settings)
  assert(type(settings) == "table" and type(settings.run) == "function" and
    type(settings.scope) == "string" and settings.scope ~= "", "Explicit mirror scope and runner required")
  assert(not settings.scope:match("@https://weekenduo%.app/api$") or settings.manual_only == true,
    "Production mirror requires manual-only mode")
  local workspace = vim.uv.fs_realpath(settings.workspace)
  local root = vim.uv.fs_realpath(settings.root)
  assert(workspace and root and not core.within(root, workspace), "Mirror must be outside the Org workspace")
  local path = settings.path
  assert(type(path) == "string" and path == vim.fs.normalize(path) and
    path:match("/mirror%.org$") and core.within(path, root), "Exact generated mirror path required")
  assert(not current, "Sign out before switching mirror accounts")
  assert(state ~= "clearing" and state ~= "clear-failed", "Previous mirror cleanup is not confirmed")
  current = {
    workspace = workspace, root = root, scope = settings.scope, path = path,
    run = settings.run, manual_only = settings.manual_only == true,
  }
  state = "idle"
  refresh_if_needed()
end

function M.status() return state end

-- Helper for an explicitly configured fixture. The command itself rejects
-- non-loopback origins; the provider supplies synthetic credentials only.
function M.fixture_runner(argv, session)
  assert(vim.islist(argv) and #argv > 0 and type(session) == "function", "Fixture command and session required")
  return function(action, done)
    local command = { argv[1], action }
    vim.list_extend(command, vim.list_slice(argv, 2))
    local input = action == "pull" and vim.json.encode(session()) or ""
    vim.system(command, { stdin = input, text = true, timeout = 40000 }, function(result)
      local ok, response = pcall(vim.json.decode, result.stdout or "")
      done(ok and response or nil)
    end)
  end
end

local function hosted_runner(prefix, argv)
  assert(vim.islist(argv) and #argv > 0, "Explicit hosted command required")
  return function(action, done)
    if action ~= "pull" and action ~= "clear" then done(nil); return end
    local command = { argv[1], prefix .. "-" .. action }
    local i = 2
    while i <= #argv do
      if action == "clear" and argv[i] == "--publishable-key" then
        i = i + 2
      else
        if action ~= "clear" or not argv[i]:match("^%-%-publishable%-key=") then
          table.insert(command, argv[i])
        end
        i = i + 1
      end
    end
    return vim.system(command, {
      text = true, timeout = action == "pull" and 225000 or 10000, detach = action == "clear",
    }, function(result)
      local ok, response = pcall(vim.json.decode, result.stdout or "")
      done(ok and response or nil)
    end)
  end
end

function M.beta_runner(argv) return hosted_runner("beta", argv) end

function M.production_runner(argv) return hosted_runner("production", argv) end

local function is_mirror(path)
  local settings = current or clearing
  return settings and path and (path == settings.path or vim.uv.fs_realpath(path) == settings.path)
end

local function refuse_mirror(path)
  if is_mirror(path) then error("Weekenduo mirror is read-only", 0) end
end

local function compact_agenda_tags()
  if agenda_tags_guarded then return end
  local line = require("orgmode.agenda.view.line")
  local add_token = assert(line.add_token, "Unsupported Orgmode agenda line")
  line.add_token = function(self, token)
    if token.hl_group == "@org.agenda.tag" and token.virt_text_pos == "right_align" and
      self.headline and is_mirror(self.headline.file.filename) then
      local tags, markers = self.headline:get_tags(), {}
      if vim.tbl_contains(tags, "weekenduo_shared") then markers[#markers + 1] = "S" end
      if vim.tbl_contains(tags, "weekenduo_private") then markers[#markers + 1] = "P" end
      if vim.tbl_contains(tags, "recurring") then markers[#markers + 1] = "R" end
      if #markers == 0 then return end
      token.content = " " .. table.concat(markers, " ")
      token.virt_text_pos = "eol_right_align"
    end
    return add_token(self, token)
  end
  agenda_tags_guarded = true
end

local function guard_capture()
  local org = require("orgmode")
  local capture = org.capture
  if guarded_capture == capture then return end
  local destinations = assert(capture._get_autocompletion_files, "Unsupported Orgmode refile picker")
  local refile = assert(capture._refile_from_org_file, "Unsupported Orgmode refile")
  local capture_refile = assert(capture._refile_from_capture_buffer, "Unsupported Orgmode capture")
  local capture_target = assert(capture._get_refile_vars, "Unsupported Orgmode capture target")
  local archive = assert(capture.refile_file_headline_to_archive, "Unsupported Orgmode archive")
  local clock_in = assert(org.clock.org_clock_in, "Unsupported Orgmode clock")
  local notes = require("plugins.org.notes")
  local notes_refile = assert(notes.refile_to, "Unsupported notes refile")
  local function check_refile(opts)
    local source = opts.source_file or (opts.source_headline and opts.source_headline.file)
    refuse_mirror(source and source.filename)
    refuse_mirror(opts.destination_file and opts.destination_file.filename)
  end
  capture._get_autocompletion_files = function(self)
    local files = destinations(self)
    for name, file in pairs(files) do
      if is_mirror(file.filename) then files[name] = nil end
    end
    return files
  end
  capture._refile_from_org_file = function(self, opts)
    check_refile(opts)
    return refile(self, opts)
  end
  capture._refile_from_capture_buffer = function(self, opts)
    check_refile(opts)
    if opts.template then refuse_mirror(opts.template:get_target()) end
    return capture_refile(self, opts)
  end
  capture._get_refile_vars = function(self, window)
    -- This runs before Orgmode can prompt for and create a missing target.
    if is_mirror(window.template:get_target()) then
      vim.notify("Weekenduo mirror is read-only", vim.log.levels.WARN)
      return false
    end
    return capture_target(self, window)
  end
  capture.refile_file_headline_to_archive = function(self, headline)
    refuse_mirror(headline.file.filename)
    if current or clearing then refuse_mirror(headline.file:get_archive_file_location()) end
    return archive(self, headline)
  end
  org.clock.org_clock_in = function(self)
    -- Clocking in normally clocks out and saves the previous task first.
    refuse_mirror(vim.api.nvim_buf_get_name(0))
    return clock_in(self)
  end
  notes.refile_to = function(source, item)
    refuse_mirror(source.file.filename)
    refuse_mirror(item.filename)
    return notes_refile(source, item)
  end
  guarded_capture = capture
end

function M.setup()
  guard_capture()
  compact_agenda_tags()
  local group = vim.api.nvim_create_augroup("OrgWeekenduoMirror", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function()
    local settings = clearing
    if not settings or not settings.manual_only or not settings.clear_after or not settings.job then return end
    -- QuitPre errors don't stop Neovim quitting. Stop the in-flight pull before
    -- launching the detached clear, so it cannot recreate the cleared file.
    local job = settings.job
    pcall(job.kill, job, 9)
    job:wait(1000)
    if settings.clear_after then settings.clear_after() end
  end })
  vim.api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, { group = group, callback = refresh_if_needed })
  vim.api.nvim_create_autocmd("BufReadPre", { group = group, callback = function(args)
    if current and vim.uv.fs_realpath(args.file) == current.path then no_editor_cache(args.buf) end
  end })
  vim.api.nvim_create_autocmd("BufReadPost", { group = group, callback = function(args)
    if current and vim.uv.fs_realpath(args.file) == current.path then protect(args.buf) end
  end })
  core.command("OrgMirrorPull", M.pull)
  core.command("OrgMirrorStatus", function() vim.notify("Weekenduo mirror: " .. state) end)
  core.command("OrgMirrorSignOut", M.sign_out)
end

return M
