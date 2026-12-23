local M = {}

local namespace = vim.api.nvim_create_namespace("WdAgendaLabels")
local hl_groups = {}
local hooks_registered = false
local retry_registered = false
local cache_memo = nil
local MAX_CACHE_BYTES = 8 * 1024 * 1024

local function clean_path(path)
  return vim.fn.simplify(vim.fn.fnamemodify(path, ":p"))
end

local function valid_identity(value)
  return type(value) == "string" and value ~= ""
end

local function valid_root(value)
  if type(value) ~= "string" or value == "" then
    return false
  end
  return value:sub(1, 1) == "/" or value:match("^%a:[/\\]") ~= nil
end

local function config_path()
  return vim.env.WD_ORG_BRIDGE_CONFIG or vim.fn.expand("~/.config/wd-org-bridge/config.json")
end

local function load_config()
  local path = config_path()
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local ok, decoded = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if
    not ok
    or type(decoded) ~= "table"
    or not valid_root(decoded.orgRoot)
    or not valid_identity(decoded.account)
    or not valid_identity(decoded.target)
  then
    return nil
  end
  return decoded
end

local function sanitize_text(value)
  if type(value) ~= "string" then
    return nil
  end
  local text = value:gsub("[%c]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then
    return nil
  end
  if vim.fn.strchars(text) > 60 then
    text = vim.fn.strcharpart(text, 0, 59) .. "…"
  end
  return text
end

local function normalize_color(value)
  if type(value) ~= "string" then
    return nil
  end
  local color = value:gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if color:match("^#%x%x%x$") then
    color = "#" .. color:sub(2, 2):rep(2) .. color:sub(3, 3):rep(2) .. color:sub(4, 4):rep(2)
  end
  if color:match("^#%x%x%x%x%x%x$") then
    return color
  end
  return nil
end

local LABEL_TEXT_GROUP = "WdAgendaLabelText"

local function ensure_text_highlight()
  local ok, normal = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
  local attrs = {}
  if ok and type(normal) == "table" and type(normal.fg) == "number" then
    attrs.fg = normal.fg
  end
  vim.api.nvim_set_hl(0, LABEL_TEXT_GROUP, attrs)
end

local function ensure_highlight(color)
  local group = "WdAgendaLabelDot_" .. color:sub(2)
  if not hl_groups[color] then
    vim.api.nvim_set_hl(0, group, { fg = color })
    hl_groups[color] = group
  end
  return group
end

local function empty_cache()
  return { items = {}, colors = {} }
end

local function read_cache()
  local cfg = load_config()
  if not cfg then
    cache_memo = nil
    return empty_cache()
  end
  local root = clean_path(cfg.orgRoot)
  local path = root .. "/.wd-org-sync/labels.json"
  local uv = vim.uv or vim.loop
  local stat = uv.fs_stat(path)
  if not stat or stat.type ~= "file" or not stat.size or stat.size > MAX_CACHE_BYTES then
    cache_memo = nil
    return empty_cache()
  end
  local mtime = stat.mtime or {}
  local ctime = stat.ctime or {}
  local key = table.concat({
    path,
    tostring(stat.size),
    tostring(stat.ino or 0),
    tostring(mtime.sec or 0),
    tostring(mtime.nsec or 0),
    tostring(ctime.sec or 0),
    tostring(ctime.nsec or 0),
    cfg.account,
    cfg.target,
  }, "\0")
  if cache_memo and cache_memo.key == key then
    return cache_memo.value
  end
  local empty = empty_cache()
  local ok, cache = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if
    not ok
    or type(cache) ~= "table"
    or cache.version ~= 2
    or not valid_identity(cache.account)
    or not valid_identity(cache.target)
    or cache.account ~= cfg.account
    or cache.target ~= cfg.target
    or type(cache.labels) ~= "table"
    or type(cache.items) ~= "table"
  then
    cache_memo = { key = key, value = empty }
    return empty
  end
  local catalog = {}
  for label_id, entry in pairs(cache.labels) do
    if
      type(label_id) == "string"
      and label_id ~= ""
      and #label_id <= 128
      and type(entry) == "table"
    then
      local name = sanitize_text(entry.name)
      if name then
        catalog[label_id] = { id = label_id, name = name, color = normalize_color(entry.color) }
      end
    end
  end
  local result = empty_cache()
  for remote_id, label_ids in pairs(cache.items) do
    if type(remote_id) == "string" and remote_id ~= "" and type(label_ids) == "table" then
      local normalized = {}
      for _, label_id in ipairs(label_ids) do
        if #normalized >= 16 then
          break
        end
        local label = type(label_id) == "string" and catalog[label_id] or nil
        if label then
          if label.color then
            result.colors[label.color] = true
          end
          normalized[#normalized + 1] = label
        end
      end
      if #normalized > 0 then
        result.items[remote_id] = normalized
      end
    end
  end
  cache_memo = { key = key, value = result }
  return result
end

local function display_width(text)
  return vim.fn.strdisplaywidth(text)
end

local function truncate_display(text, max_cells)
  if max_cells <= 0 then
    return ""
  end
  if display_width(text) <= max_cells then
    return text
  end
  local ellipsis = "…"
  local available = max_cells - display_width(ellipsis)
  if available <= 0 then
    return ""
  end
  local lo, hi = 0, vim.fn.strchars(text)
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if display_width(vim.fn.strcharpart(text, 0, mid)) <= available then
      lo = mid
    else
      hi = mid - 1
    end
  end
  if lo <= 0 then
    return ""
  end
  return vim.fn.strcharpart(text, 0, lo) .. ellipsis
end

local function build_chunks(labels, max_width)
  if type(labels) ~= "table" or #labels == 0 or type(max_width) ~= "number" or max_width < 4 then
    return nil
  end
  local chunks = {}
  local used = 0
  local function append(text, group)
    local width = display_width(text)
    if used + width > max_width then
      return false
    end
    chunks[#chunks + 1] = { text, group }
    used = used + width
    return true
  end
  for i, label in ipairs(labels) do
    local separator = "  "
    local dot_group = label.color and ensure_highlight(label.color) or "Comment"
    local prefix = separator .. "● "
    local prefix_width = display_width(prefix)
    if used + prefix_width + 1 > max_width then
      if i > 1 and max_width - used >= display_width(" …") then
        append(" …", LABEL_TEXT_GROUP)
      end
      break
    end
    local name_width = display_width(label.name)
    if used + prefix_width + name_width <= max_width then
      append(separator, LABEL_TEXT_GROUP)
      append("●", dot_group)
      append(" " .. label.name, LABEL_TEXT_GROUP)
    else
      local name = truncate_display(label.name, max_width - used - prefix_width)
      if name == "" then
        break
      end
      append(separator, LABEL_TEXT_GROUP)
      append("●", dot_group)
      append(" " .. name, LABEL_TEXT_GROUP)
      local remaining = #labels - i
      if remaining > 0 then
        local tail = " +" .. tostring(remaining)
        if max_width - used < display_width(tail) then
          tail = " …"
        end
        if max_width - used >= display_width(tail) then
          append(tail, LABEL_TEXT_GROUP)
        end
      end
      break
    end
  end
  if #chunks == 0 then
    return nil
  end
  return chunks
end

local function headline_property(headline, name)
  if type(headline) ~= "table" or type(headline.get_property) ~= "function" then
    return nil
  end
  local ok, value = pcall(headline.get_property, headline, name, false)
  if ok and type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local function find_window(bufnr)
  if vim.api.nvim_get_current_buf() == bufnr then
    return vim.api.nvim_get_current_win()
  end
  local ok, win = pcall(vim.fn.bufwinid, bufnr)
  if ok and type(win) == "number" and win > 0 then
    return win
  end
  return nil
end

local function line_widths(bufnr, line, win)
  local text = ""
  local row = tonumber(line.line_nr)
  if row and row >= 1 then
    local ok, lines = pcall(vim.api.nvim_buf_get_lines, bufnr, row - 1, row, false)
    if ok and type(lines) == "table" and type(lines[1]) == "string" then
      text = lines[1]
    end
  end
  local tags_width = 0
  if type(line.tokens) == "table" then
    for _, token in ipairs(line.tokens) do
      if
        type(token) == "table"
        and token.virt_text_pos == "right_align"
        and type(token.content) == "string"
      then
        tags_width = math.max(tags_width, display_width(token.content))
      end
    end
  end
  local window_width = win and vim.api.nvim_win_get_width(win) or vim.o.columns
  local textoff = 0
  if win then
    local info = vim.fn.getwininfo(win)
    if type(info) == "table" and type(info[1]) == "table" and type(info[1].textoff) == "number" then
      textoff = info[1].textoff
    end
  end
  return display_width(text), tags_width, math.max(0, window_width - textoff)
end

local function decorate_lines(bufnr, lines, cache)
  if not vim.api.nvim_buf_is_valid(bufnr) or type(lines) ~= "table" then
    return
  end
  local win = find_window(bufnr)
  for _, line in ipairs(lines) do
    local row = tonumber(line.line_nr)
    local headline = line.headline
    if row and headline then
      local wd_id = headline_property(headline, "WD_ID")
      if wd_id then
        local content_width, tags_width, window_width = line_widths(bufnr, line, win)
        local available = window_width - content_width - tags_width - 2
        local chunks = build_chunks(cache.items[wd_id], available)
        if chunks then
          local label_width = 0
          for _, chunk in ipairs(chunks) do
            label_width = label_width + display_width(chunk[1])
          end
          -- Anchor the label column just before the right-aligned Org tags by
          -- padding after the title (eol extmark avoids right_align stacking).
          local target_start = window_width - tags_width - 2 - label_width
          local prefix = target_start - content_width - 1
          if prefix > 0 then
            table.insert(chunks, 1, { string.rep(" ", prefix), LABEL_TEXT_GROUP })
          end
          pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace, row - 1, 0, {
            virt_text = chunks,
            virt_text_pos = "eol",
            hl_mode = "combine",
          })
        end
      end
    end
  end
end

local function decorate_agenda(agenda)
  if type(agenda) ~= "table" or type(agenda.views) ~= "table" then
    return
  end
  local cache = read_cache()
  local by_buffer = {}
  for _, view in ipairs(agenda.views) do
    local agenda_view = view and view.view
    if
      type(agenda_view) == "table"
      and type(agenda_view.bufnr) == "number"
      and vim.api.nvim_buf_is_valid(agenda_view.bufnr)
      and type(agenda_view.lines) == "table"
    then
      by_buffer[agenda_view.bufnr] = by_buffer[agenda_view.bufnr] or {}
      vim.list_extend(by_buffer[agenda_view.bufnr], agenda_view.lines)
    end
  end
  for bufnr, lines in pairs(by_buffer) do
    vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
    decorate_lines(bufnr, lines, cache)
  end
end

local function clear_row(bufnr, row)
  if type(bufnr) == "number" and vim.api.nvim_buf_is_valid(bufnr) and tonumber(row) then
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, namespace, row - 1, row)
  end
end

local function decorate_line(bufnr, line)
  if not vim.api.nvim_buf_is_valid(bufnr) or type(line) ~= "table" or not tonumber(line.line_nr) then
    return
  end
  clear_row(bufnr, line.line_nr)
  decorate_lines(bufnr, { line }, read_cache())
end

function M.decorate(agenda)
  pcall(decorate_agenda, agenda)
end

function M.refresh()
  if not hooks_registered then
    M.setup()
  end
  ensure_text_highlight()
  local loaded = package.loaded["orgmode"]
  if type(loaded) ~= "table" or type(loaded.setup) ~= "function" then
    return
  end
  local ok, agenda = pcall(function()
    return loaded.agenda
  end)
  if ok and type(agenda) == "table" then
    pcall(decorate_agenda, agenda)
  end
end

function M.clear()
  cache_memo = nil
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_clear_namespace, buf, namespace, 0, -1)
    end
  end
end

function M.refresh_highlights()
  ensure_text_highlight()
  local cache = read_cache()
  for color in pairs(cache.colors) do
    ensure_highlight(color)
  end
end

function M.setup()
  if hooks_registered then
    return M
  end
  local loaded = package.loaded["orgmode"]
  if type(loaded) == "table" and type(loaded.setup) == "function" then
    local ok, Agenda = pcall(require, "orgmode.agenda")
    if ok and type(Agenda) == "table" and not Agenda._wd_agenda_labels_patched then
      Agenda._wd_agenda_labels_patched = true
      local original_render = Agenda.render
      if type(original_render) == "function" then
        Agenda.render = function(self, ...)
          local result = original_render(self, ...)
          pcall(decorate_agenda, self)
          return result
        end
      end
    end
    for _, module_name in ipairs({ "orgmode.agenda.view.init", "orgmode.agenda.view" }) do
      local ok_view, AgendaView = pcall(require, module_name)
      if ok_view and type(AgendaView) == "table" and not AgendaView._wd_agenda_labels_patched then
        AgendaView._wd_agenda_labels_patched = true
        local original_replace = AgendaView.replace_line
        if type(original_replace) == "function" then
          AgendaView.replace_line = function(self, old_line, new_line)
            local old_row = type(old_line) == "table" and old_line.line_nr or nil
            clear_row(self.bufnr, old_row)
            local result = original_replace(self, old_line, new_line)
            pcall(decorate_line, self.bufnr, new_line)
            return result
          end
        end
      end
    end
    hooks_registered = true
    vim.schedule(function()
      M.refresh()
    end)
  elseif not retry_registered then
    retry_registered = true
    local retry_group = vim.api.nvim_create_augroup("WdAgendaLabelsLate", { clear = true })
    vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "FileType" }, {
      group = retry_group,
      callback = function()
        if not hooks_registered then
          M.setup()
        end
      end,
    })
    vim.schedule(function()
      if not hooks_registered then
        M.setup()
      end
    end)
  end
  local group = vim.api.nvim_create_augroup("WdAgendaLabels", { clear = true })
  ensure_text_highlight()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      hl_groups = {}
      M.refresh_highlights()
    end,
  })
  if pcall(vim.api.nvim_create_autocmd, "WinResized", {
    group = group,
    callback = function()
      M.refresh()
    end,
  }) then
    -- Registered to refresh truncation when the agenda window narrows.
  end
  if pcall(vim.api.nvim_create_autocmd, "VimResized", {
    group = group,
    callback = function()
      M.refresh()
    end,
  }) then
    -- Terminal resize fallback.
  end
  return M
end

return M
