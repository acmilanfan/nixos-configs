local M = {}
local options, preview

local function read_bytes(file, limit)
  local stat = vim.uv.fs_lstat(file)
  if not stat or stat.type ~= "file" or stat.size > limit then return end
  local fd = vim.uv.fs_open(file, "r", 384)
  if not fd then return end
  local data = vim.uv.fs_read(fd, stat.size + 1, 0)
  vim.uv.fs_close(fd)
  if data and #data == stat.size then return data end
end

local function fixture_root(dir)
  local marker = dir .. "/.wd-org-linked-fixture"
  local d, f = vim.uv.fs_lstat(dir), vim.uv.fs_lstat(marker)
  return d and d.type == "directory" and d.mode % 512 == 448
    and f and f.type == "file" and f.mode % 512 == 384
    and read_bytes(marker, 64) == "wd-org-linked-fixture-v1\n"
end

local function saved_buffer_matches(buf, file)
  local bo = vim.bo[buf]
  if bo.fileencoding ~= "" and bo.fileencoding ~= "utf-8" then return false end
  local sep = ({ unix = "\n", dos = "\r\n" })[bo.fileformat]
  if not sep then return false end
  local raw = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), sep)
  if bo.endofline then raw = raw .. sep end
  if bo.bomb then raw = "\239\187\191" .. raw end
  return raw == read_bytes(file, 16 * 1024 * 1024)
end

local function show(text)
  if options and options.show then
    options.show(text)
  else
    vim.api.nvim_echo({ { text } }, false, {})
  end
end

local function select_heading()
  local h = require("plugins.org.core").current_headline()
  local id = h:get_property("ID")
  return id, h.position.start_line
end

local function selected()
  local buf = vim.api.nvim_get_current_buf()
  if not options then
    show("Org linked sync: disabled")
    return
  end
  local bo = vim.bo[buf]
  if bo.buftype ~= "" or bo.filetype ~= "org" or bo.modified or bo.readonly or not bo.modifiable then
    show("Org linked sync: select a saved, editable Org heading")
    return
  end
  local file = vim.uv.fs_realpath(vim.api.nvim_buf_get_name(buf))
  local prefix = options.workspace .. "/"
  if not file or file:sub(1, #prefix) ~= prefix then
    show("Org linked sync: heading is outside the fixture workspace")
    return
  end
  if not fixture_root(options.workspace) or not saved_buffer_matches(buf, file) then
    show("Org linked sync: buffer no longer matches the saved fixture")
    return
  end
  local ok, id, line = pcall(options.select or select_heading)
  if not ok or type(id) ~= "string" or id == "" or type(line) ~= "number" then
    show("Org linked sync: the selected heading needs its own ID")
    return
  end
  return {
    id = id, file = file:sub(#prefix + 1), line = line, buf = buf,
    tick = vim.api.nvim_buf_get_changedtick(buf),
  }
end

local function run(action, args)
  local cmd = {
    options.binary, action, "--fixture-origin", options.origin,
    "--org-root", options.workspace, "--state-dir", options.state,
  }
  vim.list_extend(cmd, args)
  local ok, payload = pcall(function()
    if options.run then return options.run(cmd) end
    local result = vim.system(cmd, { text = true, timeout = 35000 }):wait()
    return vim.json.decode(result.stdout)
  end)
  if not ok or type(payload) ~= "table" or type(payload.State) ~= "string" then
    return { State = "fixture-unavailable" }
  end
  return payload
end

local function matches(plan, selection)
  return plan and plan.Local and plan.Local.ID == selection.id and plan.Local.File == selection.file
    and plan.Local.Line == selection.line and type(plan.Digest) == "string" and type(plan.ID) == "string"
end

local function display(payload, can_apply)
  local lines = { "Org linked sync: " .. payload.State }
  local p, r = payload.Plan, payload.Result
  if p then
    lines[#lines + 1] = ("Org: %s (%s:%d)"):format(p.Local.Title, p.Local.File, p.Local.Line)
    lines[#lines + 1] = ("Weekenduo: %s (%s)"):format(p.Remote.title, p.Remote.itemId)
    if p.Action == "adopt" then lines[#lines + 1] = "Link this pair without changing either side." end
    local patch = p.Request and p.Request.patch or {}
    if patch.title then lines[#lines + 1] = "Push title: " .. patch.title end
    if patch.done ~= nil then lines[#lines + 1] = patch.done and "Complete task" or "Reopen task" end
    if patch.moveTo then lines[#lines + 1] = "Move existing schedule: " .. patch.moveTo end
    for _, kind in ipairs({ "Add", "Rename", "Remove" }) do
      local group = p.Tags and p.Tags[kind]
      if type(group) == "table" then
        for _, tag in ipairs(group) do
          local value = kind == "Rename" and (tag.From .. " → " .. tag.To) or (tag.To ~= "" and tag.To or tag.From)
          if type(tag.Name) == "string" then value = value .. " (Weekenduo: " .. tag.Name .. ")" end
          lines[#lines + 1] = kind .. " Org tag: " .. value
        end
      end
    end
    if type(p.Conflicts) == "table" and #p.Conflicts > 0 then
      lines[#lines + 1] = "Conflicts: " .. table.concat(p.Conflicts, ", ")
    elseif payload.State == "pending" then
      lines[#lines + 1] = "Use :OrgLinkedRecover to recover this approved operation."
    elseif can_apply then
      lines[#lines + 1] = "Review, then use :OrgLinkedApply to confirm."
    end
  end
  if r and r.Receipt then
    lines[#lines + 1] = "Remote receipt: " .. r.Receipt.operationId
  end
  if r and r.TagsState == "not-applied" then lines[#lines + 1] = "Incoming tags not applied." end
  if r and r.TagsState == "applied" then lines[#lines + 1] = "Incoming tags applied." end
  if r and r.TagsState == "uncertain" then lines[#lines + 1] = "Incoming tags need local review." end
  show(table.concat(lines, "\n"))
end

local function present(action, extra)
  preview = nil
  local selection = selected()
  if not selection then return end
  local result = run(action, vim.list_extend({ "--heading-id", selection.id }, extra))
  if result.Plan and not matches(result.Plan, selection) then
    show("Org linked sync: saved file or heading differs from the current buffer")
    return
  end
  display(result, true)
  if result.State == "preview" and result.Plan and
    (type(result.Plan.Conflicts) ~= "table" or #result.Plan.Conflicts == 0) then
    preview = { plan = result.Plan, selection = selection }
  end
end

local function send(action, plan, selection)
  local result = run(action, { "--plan-id", plan.ID, "--digest", plan.Digest })
  display(result)
  if result.Result and result.Result.TagsState == "applied" and vim.api.nvim_buf_is_valid(selection.buf)
    and not vim.bo[selection.buf].modified then
    vim.cmd("checktime " .. selection.buf)
  end
end

function M.configure(opts)
  preview, options = nil, nil
  if not opts then return end
  local workspace = vim.uv.fs_realpath(assert(opts.workspace))
  assert(workspace and fixture_root(workspace), "Expected an explicitly marked private fixture workspace")
  assert(type(opts.origin) == "string" and opts.origin:match("^http://127%.0%.0%.1:%d+$"), "Expected a numeric loopback fixture")
  assert(type(opts.binary) == "string" and opts.binary:sub(1, 1) == "/", "Expected an absolute fixture binary")
  assert(type(opts.state) == "string" and opts.state:sub(1, 1) == "/", "Expected an absolute private fixture state path")
  options = vim.tbl_extend("force", opts, { workspace = workspace })
end

function M.setup()
  local command = vim.api.nvim_create_user_command
  command("OrgLinkedLink", function(cmd) present("adopt-preview", { "--item-id", cmd.args }) end, { nargs = 1 })
  command("OrgLinkedPreview", function(cmd)
    present("preview", cmd.args == "" and {} or { "--choices", cmd.args })
  end, { nargs = "?" })
  command("OrgLinkedApply", function()
    local selection = selected()
    if not selection then preview = nil; return end
    local current = preview
    preview = nil
    if not current or not vim.deep_equal(selection, current.selection) then
      show("Org linked sync: make a fresh preview for this saved heading")
      return
    end
    send("confirm", current.plan, selection)
  end, {})
  command("OrgLinkedStatus", function()
    local selection = selected()
    if not selection then return end
    local result = run("status", { "--heading-id", selection.id })
    if result.Plan and not matches(result.Plan, selection) then
      show("Org linked sync: " .. result.State .. "; selection differs from the saved plan")
      return
    end
    display(result)
  end, {})
  command("OrgLinkedRecover", function()
    preview = nil
    local selection = selected()
    if not selection then return end
    local status = run("status", { "--heading-id", selection.id })
    if status.State ~= "pending" or not matches(status.Plan, selection) then
      show("Org linked sync: no matching pending operation for this saved heading")
      return
    end
    send("recover", status.Plan, selection)
  end, {})
end

return M
