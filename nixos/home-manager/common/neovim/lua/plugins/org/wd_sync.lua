local M = {}

local uv = vim.uv or vim.loop
local namespace = vim.api.nvim_create_namespace("wd_sync")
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
      table.insert(state.files, abs)
      state.file_set[abs] = true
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

local start_job

local function finish_job(output)
  state.job = nil
  local line = nil
  for i = #output, 1, -1 do
    if output[i] and output[i] ~= "" then
      line = output[i]
      break
    end
  end
  local result = nil
  if line then
    local ok, decoded = pcall(vim.json.decode, line)
    if ok and type(decoded) == "table" then
      result = decoded
    end
  end
  if not result then
    state.last_status = { ok = false, error = "invalid bridge output" }
    notify("bridge returned an invalid result", vim.log.levels.ERROR)
  else
    state.last_status = result
    if result.notices then
      for _, n in ipairs(result.notices) do
        local kind = n.kind or "warning"
        local level = kind == "conflict" and vim.log.levels.WARN
          or kind == "error" and vim.log.levels.ERROR
          or kind == "warning" and vim.log.levels.WARN
          or vim.log.levels.INFO
        notify(n.message or kind, level)
      end
    end
    if not result.ok then
      notify(result.error or "sync failed", vim.log.levels.ERROR)
    end
  end
  vim.schedule(function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified and is_configured_buffer(buf) then
        local name = vim.api.nvim_buf_get_name(buf)
        vim.cmd("silent! checktime " .. buf)
        if vim.fn.filereadable(name) == 1 then
          vim.api.nvim_buf_call(buf, function()
            vim.cmd("silent! edit")
          end)
        end
      end
    end
    state.applying = true
    vim.defer_fn(function() state.applying = false end, 150)
    if not result or result.ok ~= true then
      state.pending = false
      if not (state.pending_resolve and #state.pending_resolve > 0) then
        return
      end
    end
    if state.pending_resolve and #state.pending_resolve > 0 then
      local paths = state.pending_resolve
      state.pending_resolve = nil
      start_job(paths)
    elseif state.pending then
      state.pending = false
      M.sync()
    end
  end)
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
  local args = { state.binary, "sync", "--config", state.config_path, "--json" }
  for _, path in ipairs(resolve_paths or {}) do
    table.insert(args, "--resolve")
    table.insert(args, path)
  end
  local output = {}
  local ok, job = pcall(vim.fn.jobstart, args, {
    stdout_buffered = true,
    stderr_buffered = true,
    on_stdout = function(_, data)
      output = data or {}
    end,
    on_stderr = function() end,
    on_exit = function()
      finish_job(output)
    end,
  })
  if not ok or job <= 0 then
    state.job = nil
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
  -- Refresh the configured agenda surface after Open/refresh commands.
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = { "OrgAgendaOpened", "OrgAgendaRefreshed" },
    callback = function()
      schedule_sync(50, nil)
    end,
  })
end

return M
