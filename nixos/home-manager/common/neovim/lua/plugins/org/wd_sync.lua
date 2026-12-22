local M = {}

local uv = vim.uv or vim.loop
local defaults = {
  inbox = "life/weekenduo.org",
}

local function resolve_binary()
  if vim.env.WD_ORG_BRIDGE_BIN and vim.env.WD_ORG_BRIDGE_BIN ~= "" then
    return vim.env.WD_ORG_BRIDGE_BIN
  end
  if vim.fn.executable("wd-org-bridge") == 1 then
    return "wd-org-bridge"
  end
  local local_bin = vim.fn.expand("~/.local/bin/wd-org-bridge")
  if vim.fn.executable(local_bin) == 1 then
    return local_bin
  end
  return "wd-org-bridge"
end

local state = {
  configured = false,
  config_path = vim.env.WD_ORG_BRIDGE_CONFIG or vim.fn.expand("~/.config/wd-org-bridge/config.json"),
  binary = resolve_binary(),
  timeout_ms = tonumber(vim.env.WD_ORG_SYNC_TIMEOUT_MS or "") or 10000,
  root = nil,
  files = {},
  file_set = {},
  resolved_map = {},
  job = nil,
  timer = nil,
  last_status = nil,
  pending = false,
  pending_resolve = {},
  applying = false,
  job_seq = 0,
  seen_warnings = {},
  report = { notices = {}, updated_at = nil, last_attempt_ok = nil, last_error = nil, last_attempt_at = nil },
}

local function notify(msg, level)
  vim.schedule(function()
    vim.notify("Org sync: " .. msg, level or vim.log.levels.INFO, { title = "Weekenduo" })
  end)
end

local function normalize_notices(value)
  local out = {}
  if type(value) ~= "table" then
    return out
  end
  for _, n in ipairs(value) do
    if type(n) == "table" then
      out[#out + 1] = n
    elseif n ~= nil then
      out[#out + 1] = { kind = "warning", message = tostring(n) }
    end
  end
  return out
end

local function notice_signature(n)
  return table.concat({
    tostring(n.kind or ""),
    tostring(n.code or ""),
    tostring(n.file or ""),
    tostring(n.headingId or ""),
    tostring(n.remoteId or ""),
    tostring(n.field or ""),
    tostring(n.title or ""),
    tostring(n.message or ""),
  }, "\0")
end

local function notice_detail(n)
  local bits = {}
  if type(n.title) == "string" and n.title ~= "" then
    table.insert(bits, '"' .. n.title .. '"')
  end
  if type(n.remoteId) == "string" and n.remoteId ~= "" then
    table.insert(bits, "remote=" .. n.remoteId)
  end
  if type(n.file) == "string" and n.file ~= "" then
    table.insert(bits, "file=" .. vim.fn.fnamemodify(n.file, ":t"))
  end
  if type(n.headingId) == "string" and n.headingId ~= "" then
    table.insert(bits, "heading=" .. n.headingId)
  end
  if type(n.field) == "string" and n.field ~= "" then
    table.insert(bits, "field=" .. n.field)
  end
  if type(n.code) == "string" and n.code ~= "" then
    table.insert(bits, "code=" .. n.code)
  end
  return table.concat(bits, " ")
end

local function grouped_notices(items)
  local map, order = {}, {}
  for _, n in ipairs(items) do
    local key = tostring(n.code or "") .. "\0" .. tostring(n.message or "") .. "\0" .. tostring(n.field or "")
    local g = map[key]
    if not g then
      g = { notice = n, items = {}, fresh = false }
      map[key] = g
      order[#order + 1] = key
    end
    g.items[#g.items + 1] = n
    if not state.seen_warnings[notice_signature(n)] then
      g.fresh = true
    end
  end
  table.sort(order)
  local out = {}
  for _, key in ipairs(order) do
    local g = map[key]
    local details = {}
    for i = 1, math.min(#g.items, 3) do
      local d = notice_detail(g.items[i])
      if d ~= "" then
        details[#details + 1] = d
      end
    end
    local msg = g.notice.message or g.notice.kind or "notice"
    g.line = (#g.items > 1 and (tostring(#g.items) .. "× ") or "") .. msg
    if #details > 0 then
      g.line = g.line .. " [" .. table.concat(details, "; ") .. (#g.items > 3 and "; …" or "") .. "]"
    end
    out[#out + 1] = g
  end
  return out
end

local function display_notices(notices, complete)
  local errors, conflicts = {}, {}
  for _, n in ipairs(notices) do
    local kind = n.kind or "warning"
    if kind == "error" then
      errors[#errors + 1] = n
    elseif kind == "conflict" then
      conflicts[#conflicts + 1] = n
    end
  end
  for _, g in ipairs(grouped_notices(errors)) do
    notify(g.line, vim.log.levels.ERROR)
  end
  for _, g in ipairs(grouped_notices(conflicts)) do
    notify(g.line, vim.log.levels.WARN)
  end
  if not complete then
    return
  end
  local active = {}
  for _, n in ipairs(notices) do
    if (n.kind or "warning") == "warning" then
      active[notice_signature(n)] = true
    end
  end
  for sig in pairs(state.seen_warnings) do
    if not active[sig] then
      state.seen_warnings[sig] = nil
    end
  end
  local warnings = {}
  for _, n in ipairs(notices) do
    if (n.kind or "warning") == "warning" then
      warnings[#warnings + 1] = n
    end
  end
  for _, g in ipairs(grouped_notices(warnings)) do
    if g.fresh then
      notify(g.line, vim.log.levels.WARN)
      for _, n in ipairs(g.items) do
        state.seen_warnings[notice_signature(n)] = true
      end
    end
  end
end

local function clean_path(path)
  return vim.fn.simplify(vim.fn.fnamemodify(path, ":p"))
end

local function resolved_path(path)
  local resolved = vim.fn.resolve(clean_path(path))
  if resolved ~= "" then
    return vim.fn.simplify(resolved)
  end
  return clean_path(path)
end

local function configured_path(path)
  local c = clean_path(path)
  if state.file_set[c] then
    return c
  end
  local r = resolved_path(c)
  return state.resolved_map[r] or c
end

local function read_bytes(path)
  local fd = uv.fs_open(path, "r", 438)
  if not fd then return nil end
  local stat = uv.fs_fstat(fd)
  if not stat then uv.fs_close(fd); return nil end
  local data = uv.fs_read(fd, stat.size, 0)
  uv.fs_close(fd)
  return data
end

local function disk_hash(path)
  local data = read_bytes(path)
  if not data then return nil end
  return vim.fn.sha256(data)
end

local function find_loaded_buf(path)
  local target = resolved_path(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and resolved_path(name) == target then
        return buf
      end
    end
  end
  return nil
end

local function buffer_bytes(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local ff = vim.bo[buf].fileformat
  local sep = ff == "dos" and "\r\n" or ff == "mac" and "\r" or "\n"
  local text = table.concat(lines, sep)
  if vim.bo[buf].endofline then
    text = text .. sep
  end
  if vim.bo[buf].bomb then
    text = "\239\187\191" .. text
  end
  return text
end

local function buffer_hash(buf)
  return vim.fn.sha256(buffer_bytes(buf))
end

local function load_config()
  state.configured = false
  state.root, state.files, state.file_set, state.resolved_map = nil, {}, {}, {}
  local path = state.config_path
  if vim.fn.filereadable(path) ~= 1 then
    return
  end
  local ok, decoded = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if not ok or type(decoded) ~= "table" or type(decoded.orgRoot) ~= "string" then
    return
  end
  state.config = decoded
  state.root = clean_path(decoded.orgRoot)
  local all = vim.deepcopy(decoded.files or {})
  local inbox = decoded.inbox
  if type(inbox) ~= "string" or inbox == "" then
    inbox = defaults.inbox
  end
  table.insert(all, inbox)
  local history = decoded.history
  if type(history) == "string" and history ~= "" then
    table.insert(all, history)
  end
  for _, rel in ipairs(all) do
    if type(rel) == "string" and rel ~= "" then
      local abs = clean_path(state.root .. "/" .. rel)
      if not state.file_set[abs] then
        state.file_set[abs] = true
        state.resolved_map[resolved_path(abs)] = abs
        table.insert(state.files, abs)
      end
    end
  end
  state.configured = true
end

local function is_configured_buffer(buf)
  if not state.configured then
    return false
  end
  local name = vim.api.nvim_buf_get_name(buf or 0)
  if name == "" then
    return false
  end
  local c = clean_path(name)
  if state.file_set[c] then
    return true
  end
  return state.resolved_map[resolved_path(name)] ~= nil
end

local function send_to_bridge(job, msg)
  if not job or not job.id or job.exited or job.aborted then
    return false
  end
  if job.watchdog then
    job.watchdog:stop()
    job.watchdog:start(state.timeout_ms, 0, vim.schedule_wrap(function()
      if state.job == job and not job.exited and not job.aborted then
        job.aborted = "bridge response timed out"
        if job.id then pcall(vim.fn.jobstop, job.id) end
      end
    end))
  end
  local ok, sent = pcall(vim.fn.chansend, job.id, vim.json.encode(msg) .. "\n")
  if not ok or type(sent) ~= "number" or sent <= 0 then
    job.aborted = "failed to send acknowledgement to bridge"
    if job.id then pcall(vim.fn.jobstop, job.id) end
    return false
  end
  return true
end

local function split_file_content(content)
  local bom = content:sub(1, 3) == "\239\187\191"
  if bom then
    content = content:sub(4)
  end
  local crlf = content:find("\r\n", 1, true) ~= nil
  local line = crlf and "\r\n" or "\n"
  local ends_nl = #content >= #line and content:sub(-#line) == line
  local normalized = crlf and content:gsub("\r\n", "\n") or content
  local lines = vim.split(normalized, "\n", { plain = true })
  if ends_nl then
    table.remove(lines)
  end
  return lines, ends_nl, crlf and "dos" or "unix", bom
end

local function handle_verify(job, msg)
  local changed = {}
  local ok = true
  local files = type(msg.files) == "table" and msg.files or {}
  for _, f in ipairs(files) do
    local path = type(f) == "table" and f.path or nil
    if type(path) == "string" then
      local expected = f.expectedHash or ""
      local actual = disk_hash(path) or ""
      if actual ~= expected then
        ok = false
        table.insert(changed, path)
      end
      local key = clean_path(path)
      local buf = find_loaded_buf(path)
      if buf then
        local snap = job.ctx.buffers[key]
        local tick = vim.api.nvim_buf_get_changedtick(buf)
        local bh = buffer_hash(buf)
        if vim.bo[buf].modified or bh ~= expected then
          ok = false
          table.insert(changed, path)
        elseif not snap or tick ~= snap.tick or snap.hash ~= expected then
          -- A clean buffer that matches the verified disk snapshot is safe to
          -- use even if it was newly loaded or re-saved during earlier I/O.
          job.ctx.buffers[key] = { bufnr = buf, tick = tick, hash = expected }
        end
      end
    else
      ok = false
    end
  end
  send_to_bridge(job, { type = "verify-ack", ok = ok, changed = changed })
end

local function handle_apply(job, msg)
  local path = msg.path
  if type(path) ~= "string" then
    job.aborted = "invalid apply request"
    if job.id then pcall(vim.fn.jobstop, job.id) end
    return
  end
  local key = clean_path(path)
  local expected = msg.expectedHash or ""
  local content = msg.content or ""
  local new_hash = vim.fn.sha256(content)
  local function reject(reason)
    send_to_bridge(job, { type = "ack", path = path, applied = false, handling = "buffer", reason = reason })
  end
  local actual = disk_hash(path)
  if expected == "" then
    if actual ~= nil then reject("file appeared") return end
  elseif actual ~= expected then
    reject("disk hash changed") return
  end
  local buf = find_loaded_buf(path)
  if not buf then
    send_to_bridge(job, { type = "ack", path = path, applied = true, handling = "unloaded" })
    return
  end
  local snap = job.ctx.buffers[key]
  if not snap then reject("buffer opened during sync") return end
  if vim.bo[buf].modified or vim.api.nvim_buf_get_changedtick(buf) ~= snap.tick then
    reject("buffer modified") return
  end
  if buffer_hash(buf) ~= expected then
    reject("buffer differs from disk snapshot") return
  end
  local lines, ends_nl, fmt, bom = split_file_content(content)
  state.applying = true
  local ok, err = pcall(function()
    vim.api.nvim_buf_call(buf, function()
      vim.bo[buf].modifiable = true
      vim.bo[buf].fileformat = fmt
      vim.bo[buf].fixendofline = false
      vim.bo[buf].endofline = ends_nl
      if bom then
        vim.bo[buf].fileencoding = "utf-8"
      end
      vim.bo[buf].bomb = bom
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.cmd("silent noautocmd write")
    end)
  end)
  state.applying = false
  if not ok then reject("write failed: " .. tostring(err)) return end
  local written = disk_hash(path)
  if written ~= new_hash then reject("written hash mismatch") return end
  job.ctx.buffers[key] = { tick = vim.api.nvim_buf_get_changedtick(buf), hash = new_hash }
  job.applied[key] = true
  send_to_bridge(job, { type = "ack", path = path, applied = true, handling = "buffer", hash = new_hash })
end

local handle_line
local start_job
local launch_blocks
local schedule_sync

local function finalize_job(job)
  if job.finalized then return end
  job.finalized = true
  if job.watchdog then
    job.watchdog:stop()
    if not job.watchdog:is_closing() then job.watchdog:close() end
    job.watchdog = nil
  end
  job.exited = true
  if state.job ~= job then
    return
  end
  local result
  if job.aborted then
    result = { ok = false, error = job.aborted, followUp = true, notices = {} }
  elseif job.done ~= nil then
    result = job.done
  else
    result = { ok = false, error = "bridge exited without done", followUp = true, notices = {} }
  end
  state.last_status = result
  if result.deferred == true or result.code == "snapshot_deferred" then
    -- Files changed while remote state was being read. Never mutate or report
    -- this as a failure; retry only when configured buffers are clean again.
    state.job = nil
    state.job_ctx = nil
    local queued_paths = state.pending_resolve
    local queued = state.pending
    state.pending = false
    state.pending_resolve = {}
    if (queued or #queued_paths > 0) and not launch_blocks() then
      local follow_paths = #queued_paths > 0 and queued_paths or nil
      schedule_sync(100, follow_paths)
    end
    return
  end
  local notices = normalize_notices(result.notices)
  local complete = result.ok == true
  if complete then
    state.report.notices = vim.deepcopy(notices)
    state.report.updated_at = os.date("!%Y-%m-%dT%H:%M:%SZ")
    state.report.last_attempt_ok = true
    state.report.last_error = nil
    state.report.last_attempt_at = state.report.updated_at
  else
    -- An aborted/failed/incomplete run must never erase unresolved report
    -- state from the last completed synchronization.
    state.report.last_attempt_ok = false
    state.report.last_error = result.error or "sync failed"
    state.report.last_attempt_at = os.date("!%Y-%m-%dT%H:%M:%SZ")
  end
  display_notices(notices, complete)
  if not complete then
    local error_text = result.error or "sync failed"
    local already_notified = false
    for _, n in ipairs(notices) do
      if (n.kind or "warning") == "error" and n.message == error_text then
        already_notified = true
        break
      end
    end
    if not already_notified then
      notify(error_text, vim.log.levels.ERROR)
    end
  end
  local was_applied = job.applied or {}
  state.job = nil
  state.job_ctx = nil
  if result.ok == true then
    local files_changed = false
    for _, applied in pairs(was_applied) do
      if applied then
        files_changed = true
        break
      end
    end
    if state.configured then
      for _, path in ipairs(state.files) do
        local buf = find_loaded_buf(path)
        if buf and not vim.bo[buf].modified then
          local dh = disk_hash(path)
          if dh and dh ~= buffer_hash(buf) then
            files_changed = true
            pcall(function()
              vim.api.nvim_buf_call(buf, function()
                vim.cmd("silent noautocmd edit!")
              end)
            end)
          end
        end
      end
    end
    if files_changed then
      local agenda_wins = {}
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "orgagenda" then
          table.insert(agenda_wins, win)
        end
      end
      if #agenda_wins > 0 then
        local ok, org = pcall(require, "orgmode")
        if ok and org then
          state.applying = true
          for _, win in ipairs(agenda_wins) do
            pcall(function()
              vim.api.nvim_win_call(win, function() org.agenda:render() end)
            end)
          end
          state.applying = false
        end
      end
    end
    if state.configured and not files_changed then
      pcall(function()
        require("plugins.org.wd_agenda_labels").refresh()
      end)
    end
  end

  local queued_paths = state.pending_resolve
  local queued = state.pending
  local status_ok = result.ok == true
  local request_followup = result.followUp == true
  state.pending = false
  state.pending_resolve = {}
  local should_followup = false
  local follow_paths = nil
  if queued or (queued_paths and #queued_paths > 0) then
    should_followup = true
    follow_paths = #(queued_paths or {}) > 0 and queued_paths or nil
  elseif request_followup and not job.is_followup then
    should_followup = true
  end
  if should_followup then
    start_job(follow_paths, { auto = true })
  elseif not status_ok or request_followup then
    state.pending = false
    state.pending_resolve = {}
  end
  if status_ok then
    M.status_snapshot = result
  end
end

handle_line = function(job, line)
  if job.finalized or job.aborted then return end
  if job.watchdog then
    job.watchdog:stop()
    job.watchdog:start(state.timeout_ms, 0, vim.schedule_wrap(function()
      if state.job == job and not job.exited and not job.aborted then
        job.aborted = "bridge response timed out"
        if job.id then pcall(vim.fn.jobstop, job.id) end
      end
    end))
  end
  if line == "" then return end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then
    job.aborted = "invalid bridge output"
    if job.id then pcall(vim.fn.jobstop, job.id) end
    return
  end
  if msg.type == "verify" then
    handle_verify(job, msg)
  elseif msg.type == "apply" then
    handle_apply(job, msg)
  elseif msg.type == "done" then
    job.done = msg
  end
end

launch_blocks = function()
  for _, path in ipairs(state.files) do
    local buf = find_loaded_buf(path)
    if buf then
      if vim.bo[buf].modified then
        return path, "buffer has unsaved changes"
      end
      local dh = disk_hash(path)
      local bh = buffer_hash(buf)
      if dh == nil then
        return path, "buffer has no file on disk"
      end
      if dh ~= bh then
        return path, "loaded buffer is stale; reload it first"
      end
    end
  end
end

local function begin_job(resolve_paths, opts)
  opts = opts or {}
  local blocked, reason = launch_blocks()
  if blocked then
    notify("sync deferred: " .. blocked .. " (" .. reason .. ")", vim.log.levels.WARN)
    return
  end
  state.job_seq = state.job_seq + 1
  local job = {
    seq = state.job_seq,
    is_followup = opts.auto == true,
    ctx = { buffers = {} },
    applied = {},
    pending_line = "",
    done = nil,
    exited = false,
    aborted = nil,
    watchdog = nil,
  }
  local args = { state.binary, "sync", "--config", state.config_path, "--json", "--editor" }
  for _, path in ipairs(resolve_paths or {}) do
    table.insert(args, "--resolve")
    table.insert(args, path)
  end
  for _, path in ipairs(state.files) do
    local buf = find_loaded_buf(path)
    if buf then
      job.ctx.buffers[clean_path(path)] = {
        bufnr = buf,
        tick = vim.api.nvim_buf_get_changedtick(buf),
        hash = buffer_hash(buf),
      }
    end
  end
  state.job = job
  state.job_ctx = job.ctx
  local ok, jobid = pcall(vim.fn.jobstart, args, {
    stdin = "pipe",
    stdout_buffered = false,
    stderr_buffered = true,
    on_stdout = function(_, data)
      if not data or #data == 0 or job.finalized then return end
      data[1] = (job.pending_line or "") .. (data[1] or "")
      job.pending_line = data[#data] or ""
      for i = 1, #data - 1 do
        local line = data[i]
        if line and line:sub(-1) == "\r" then line = line:sub(1, -2) end
        if line ~= "" then
          handle_line(job, line)
        end
      end
    end,
    on_exit = function(_, code)
      if job.pending_line and job.pending_line ~= "" and not job.aborted then
        local line = job.pending_line
        job.pending_line = ""
        handle_line(job, line)
      end
      if job.done == nil and job.aborted == nil and code ~= 0 then
        job.done = { ok = false, error = "bridge exited with status " .. tostring(code), followUp = true, notices = {} }
      end
      finalize_job(job)
    end,
  })
  if not ok or type(jobid) ~= "number" or jobid <= 0 then
    state.job = nil
    state.job_ctx = nil
    state.last_status = { ok = false, error = "could not start wd-org-bridge" }
    notify("could not start wd-org-bridge", vim.log.levels.ERROR)
    return
  end
  job.id = jobid
  job.watchdog = uv.new_timer()
  job.watchdog:start(state.timeout_ms, 0, vim.schedule_wrap(function()
    if state.job == job and not job.exited and not job.aborted then
      job.aborted = "bridge response timed out"
      if job.id then pcall(vim.fn.jobstop, job.id) end
    end
  end))
end

start_job = function(resolve_paths, opts)
  if not state.configured then
    return
  end
  if state.job then
    if resolve_paths and #resolve_paths > 0 then
      for _, p in ipairs(resolve_paths) do
        if not vim.tbl_contains(state.pending_resolve, p) then
          table.insert(state.pending_resolve, p)
        end
      end
    else
      state.pending = true
    end
    return
  end
  begin_job(resolve_paths, opts)
end

schedule_sync = function(delay, resolve_paths)
  if not state.configured or state.applying then
    return
  end
  if state.timer then
    state.timer:stop()
  else
    state.timer = uv.new_timer()
  end
  state.timer:start(delay, 0, vim.schedule_wrap(function()
    start_job(resolve_paths)
  end))
end

function M.sync(opts)
  opts = opts or {}
  if not state.configured then
    return
  end
  if opts.resolve then
    local path = opts.resolve
    if path == "" then
      path = vim.api.nvim_buf_get_name(0)
    end
    path = configured_path(path)
    if state.file_set[path] then
      start_job({ path })
    else
      notify("current file is not configured for sync", vim.log.levels.WARN)
    end
    return
  end
  start_job({})
end

function M.status()
  if not state.configured then
    notify("not configured (missing " .. state.config_path .. ")", vim.log.levels.WARN)
    return
  end
  if state.last_status then
    notify(vim.inspect(state.last_status))
  else
    notify("no sync run yet; files=" .. #state.files)
  end
end

function M.report_lines()
  local r = state.report or {}
  local notices = normalize_notices(r.notices)
  local errors, conflicts, warnings = {}, {}, {}
  for _, n in ipairs(notices) do
    local kind = n.kind or "warning"
    if kind == "error" then
      errors[#errors + 1] = n
    elseif kind == "conflict" then
      conflicts[#conflicts + 1] = n
    else
      warnings[#warnings + 1] = n
    end
  end
  local lines = {
    "Weekenduo Org sync report",
    "configured: " .. tostring(state.configured and "yes" or "no"),
    "last successful update: " .. tostring(r.updated_at or "never"),
    "last attempt: "
      .. (r.last_attempt_ok == false and ("failed: " .. tostring(r.last_error or "unknown"))
        or (r.last_attempt_ok == true and "ok" or "none")),
    string.format("unresolved: %d warning(s), %d conflict(s), %d error(s)", #warnings, #conflicts, #errors),
  }
  local function append_groups(items, heading)
    for _, g in ipairs(grouped_notices(items)) do
      local prefix = #g.items > 1 and (tostring(#g.items) .. "× ") or ""
      lines[#lines + 1] = "- [" .. heading .. "] " .. prefix .. tostring(g.notice.message or "")
      local d = notice_detail(g.notice)
      if d ~= "" then
        lines[#lines + 1] = "    " .. d
      end
      for i = 2, math.min(#g.items, 5) do
        local extra = notice_detail(g.items[i])
        if extra ~= "" then
          lines[#lines + 1] = "    #" .. i .. " " .. extra
        end
      end
      if #g.items > 5 then
        lines[#lines + 1] = "    … " .. tostring(#g.items - 5) .. " more"
      end
    end
  end
  append_groups(warnings, "warning")
  append_groups(conflicts, "conflict")
  append_groups(errors, "error")
  if #notices == 0 then
    lines[#lines + 1] = "No unresolved notices from the last completed sync."
  end
  return lines
end

function M.report()
  local lines = M.report_lines()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "wd-report"
  vim.cmd("botright split")
  vim.api.nvim_win_set_buf(0, buf)
end

function M.setup()
  load_config()
  local command = vim.api.nvim_create_user_command
  command("WdSync", function()
    M.sync()
  end, {})
  command("WdResolve", function(cmd)
    local target = cmd.args ~= "" and cmd.args or vim.api.nvim_buf_get_name(0)
    M.sync({ resolve = target })
  end, { nargs = "?" })
  command("WdStatus", function()
    M.status()
  end, {})
  command("WdReport", function()
    M.report()
  end, {})
  command("WdLogin", function()
    pcall(function()
      require("plugins.org.wd_agenda_labels").clear()
    end)
    vim.fn.jobstart({ state.binary, "login", "--config", state.config_path }, { detach = false })
  end, {})
  command("WdLogout", function()
    vim.fn.jobstart({ state.binary, "logout", "--config", state.config_path }, {
      on_exit = function(_, code)
        if code == 0 then
          state.last_status = nil
          pcall(function()
            require("plugins.org.wd_agenda_labels").clear()
          end)
          notify("signed out; account state cleared")
        else
          notify("logout failed", vim.log.levels.ERROR)
        end
      end,
    })
  end, {})

  local group = vim.api.nvim_create_augroup("WdSync", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
    group = group,
    callback = function(ev)
      if state.applying or not is_configured_buffer(ev.buf) then
        return
      end
      if ev.event == "BufWritePost" then
        schedule_sync(10, nil)
      else
        schedule_sync(300, nil)
      end
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "orgagenda",
    callback = function()
      schedule_sync(50, nil)
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = { "OrgAgendaOpened", "OrgAgendaRefreshed" },
    callback = function()
      schedule_sync(50, nil)
    end,
  })
  pcall(function()
    require("plugins.org.wd_agenda_labels").setup()
  end)
  return M
end

return M
