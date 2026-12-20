local M = {}

local uv = vim.uv or vim.loop
local state = {
  configured = false,
  config_path = vim.env.WD_ORG_BRIDGE_CONFIG or vim.fn.expand("~/.config/wd-org-bridge/config.json"),
  binary = vim.env.WD_ORG_BRIDGE_BIN or "wd-org-bridge",
  root = nil,
  files = {},
  file_set = {},
  job = nil,
  pending = false,
  pending_resolve = nil,
  timer = nil,
  resolve = {},
  last_status = nil,
  applying = false,
  job_ctx = nil,
}

local function notify(msg, level)
  vim.schedule(function()
    vim.notify("Org sync: " .. msg, level or vim.log.levels.INFO, { title = "Weekenduo" })
  end)
end

local function clean_path(path)
  local normalized = vim.fn.simplify(vim.fn.fnamemodify(path, ":p"))
  local resolved = vim.fn.resolve(normalized)
  if resolved ~= "" then
    return vim.fn.simplify(resolved)
  end
  return normalized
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
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and clean_path(name) == clean_path(path) then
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
  return text
end

local function buffer_hash(buf)
  return vim.fn.sha256(buffer_bytes(buf))
end

local function load_config()
  state.configured = false
  state.root, state.files, state.file_set = nil, {}, {}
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
  state.files = {}
  state.file_set = {}
  local all = vim.deepcopy(decoded.files or {})
  if decoded.inbox and decoded.inbox ~= "" then
    table.insert(all, decoded.inbox)
  end
  for _, rel in ipairs(all) do
    if type(rel) == "string" and rel ~= "" then
      local abs = clean_path(state.root .. "/" .. rel)
      if not state.file_set[abs] then
        state.file_set[abs] = true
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
  return state.file_set[clean_path(name)] == true
end

local function send_to_bridge(msg)
  if not state.job then
    return false
  end
  local ok, sent = pcall(vim.fn.chansend, state.job, vim.json.encode(msg) .. "\n")
  return ok and type(sent) == "number" and sent > 0
end

local function split_file_lines(content)
  local lines = vim.split(content, "\n", { plain = true })
  local ends_nl = content:sub(-1) == "\n"
  if ends_nl then
    table.remove(lines)
  end
  return lines, ends_nl
end

local function handle_verify(msg)
  local ctx = state.job_ctx
  local changed = {}
  local ok = true
  for _, f in ipairs(msg.files or {}) do
    local path, expected = f.path, f.expectedHash or ""
    local actual = disk_hash(path) or ""
    if actual ~= expected then
      ok = false
      table.insert(changed, path)
    end
    local key = clean_path(path)
    local buf = find_loaded_buf(path)
    if buf then
      local snap = ctx and ctx.buffers[key]
      if not snap or vim.bo[buf].modified or vim.api.nvim_buf_get_changedtick(buf) ~= snap.tick
        or buffer_hash(buf) ~= expected then
        ok = false
        table.insert(changed, path)
      end
    end
  end
  send_to_bridge({ type = "verify-ack", ok = ok, changed = changed })
end

local function handle_apply(msg)
  local ctx = state.job_ctx
  local path = msg.path
  local key = clean_path(path)
  local expected = msg.expectedHash or ""
  local content = msg.content or ""
  local new_hash = vim.fn.sha256(content)
  local function reject(reason)
    send_to_bridge({ type = "ack", path = path, applied = false, handling = "buffer", reason = reason })
  end
  local actual = disk_hash(path)
  if expected == "" then
    if actual ~= nil then reject("file appeared") return end
  elseif actual ~= expected then
    reject("disk hash changed") return
  end
  local buf = find_loaded_buf(path)
  if not buf then
    send_to_bridge({ type = "ack", path = path, applied = true, handling = "unloaded" })
    return
  end
  local snap = ctx and ctx.buffers[key]
  if not snap then reject("buffer opened during sync") return end
  if vim.bo[buf].modified or vim.api.nvim_buf_get_changedtick(buf) ~= snap.tick then
    reject("buffer modified") return
  end
  if buffer_hash(buf) ~= expected then
    reject("buffer differs from disk snapshot") return
  end
  local lines, ends_nl = split_file_lines(content)
  local ok, err = pcall(function()
    vim.api.nvim_buf_call(buf, function()
      vim.bo[buf].modifiable = true
      vim.bo[buf].fileformat = "unix"
      vim.bo[buf].fixendofline = false
      vim.bo[buf].endofline = ends_nl
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.cmd("silent noautocmd write")
    end)
  end)
  if not ok then reject("write failed: " .. tostring(err)) return end
  local written = disk_hash(path)
  if written ~= new_hash then reject("written hash mismatch") return end
  ctx.buffers[key] = { tick = vim.api.nvim_buf_get_changedtick(buf), hash = new_hash }
  send_to_bridge({ type = "ack", path = path, applied = true, handling = "buffer", hash = new_hash })
end

local handle_line
local start_job

local function finish_job()
  state.job = nil
  state.job_ctx = nil
  local result = state.last_status
  if result ~= nil and result.ok == true then
    if state.pending_resolve and #state.pending_resolve > 0 then
      local paths = state.pending_resolve
      state.pending_resolve = nil
      start_job(paths)
      return
    elseif state.pending then
      state.pending = false
      M.sync()
      return
    end
  else
    state.pending = false
    state.pending_resolve = nil
  end
end

handle_line = function(line)
  if line == "" then return end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then
    state.last_status = { ok = false, error = "invalid bridge output" }
    notify("bridge returned an invalid result", vim.log.levels.ERROR)
    return
  end
  if msg.type == "verify" then
    handle_verify(msg)
  elseif msg.type == "apply" then
    handle_apply(msg)
  elseif msg.type == "done" then
    state.last_status = msg
    for _, n in ipairs(msg.notices or {}) do
      local kind = n.kind or "warning"
      local level = (kind == "conflict" or kind == "warning") and vim.log.levels.WARN
        or kind == "error" and vim.log.levels.ERROR
        or vim.log.levels.INFO
      notify(n.message or kind, level)
    end
    if not msg.ok then
      notify(msg.error or "sync failed", vim.log.levels.ERROR)
    end
    finish_job()
  end
end

local function launch_configured_blocks()
  for _, path in ipairs(state.files) do
    local buf = find_loaded_buf(path)
    if buf then
      if vim.bo[buf].modified then
        return path, "buffer has unsaved changes"
      end
      local dh = disk_hash(path)
      local bh = buffer_hash(buf)
      if dh and dh ~= bh then
        return path, "loaded buffer is stale; reload it first"
      end
    end
  end
  return nil
end

start_job = function(resolve_paths)
  if not state.configured then
    return
  end
  if state.job then
    if resolve_paths and #resolve_paths > 0 then
      state.pending_resolve = vim.list_extend(state.pending_resolve or {}, resolve_paths)
    else
      state.pending = true
    end
    return
  end
  local blocked, reason = launch_configured_blocks()
  if blocked then
    notify("sync deferred: " .. blocked .. " (" .. reason .. ")", vim.log.levels.WARN)
    return
  end
  local args = { state.binary, "sync", "--config", state.config_path, "--json", "--editor" }
  for _, path in ipairs(resolve_paths or {}) do
    table.insert(args, "--resolve")
    table.insert(args, path)
  end
  local ctx = { buffers = {} }
  for _, path in ipairs(state.files) do
    local buf = find_loaded_buf(path)
    if buf then
      ctx.buffers[path] = { tick = vim.api.nvim_buf_get_changedtick(buf), hash = buffer_hash(buf) }
    end
  end
  state.job_ctx = ctx
  local pending_line = ""
  local got_done = false
  local ok, job = pcall(vim.fn.jobstart, args, {
    stdin = "pipe",
    stdout_buffered = false,
    stderr_buffered = true,
    on_stdout = function(_, data)
      if not data or #data == 0 then return end
      data[1] = pending_line .. (data[1] or "")
      pending_line = data[#data] or ""
      for i = 1, #data - 1 do
        local line = data[i]
        if line and line:sub(-1) == "\r" then line = line:sub(1, -2) end
        if line == "" then
          -- empty line from partial chunk handling, ignore
        elseif vim.startswith(line, '{"') then
          handle_line(line)
          if line:find('"type":"done"', 1, true) then got_done = true end
        end
      end
    end,
    on_exit = function()
      if pending_line ~= "" then
        handle_line(pending_line)
      end
      if state.job then
        if not got_done and state.last_status == nil then
          state.last_status = { ok = false, error = "bridge exited without done" }
          notify("bridge exited before completing", vim.log.levels.ERROR)
        end
        finish_job()
      end
    end,
  })
  if not ok or type(job) ~= "number" or job <= 0 then
    state.job = nil
    state.job_ctx = nil
    state.last_status = { ok = false, error = "could not start wd-org-bridge" }
    notify("could not start wd-org-bridge", vim.log.levels.ERROR)
    return
  end
  state.job = job
end

local function schedule_sync(delay, resolve_paths)
  if not state.configured then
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
    path = clean_path(path)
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
  command("WdLogin", function()
    vim.fn.jobstart({ state.binary, "login", "--config", state.config_path }, { detach = false })
  end, {})
  command("WdLogout", function()
    vim.fn.jobstart({ state.binary, "logout", "--config", state.config_path }, {
      on_exit = function(_, code)
        if code == 0 then
          state.last_status = nil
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
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = { "OrgAgendaOpened", "OrgAgendaRefreshed" },
    callback = function()
      schedule_sync(50, nil)
    end,
  })
end

return M
