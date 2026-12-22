local M = {}

local namespace = vim.api.nvim_create_namespace("WdAgendaLabels")
local hl_groups = {}
local configured = false

local function clean_path(path)
  return vim.fn.simplify(vim.fn.fnamemodify(path, ":p"))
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
  if not ok or type(decoded) ~= "table" or type(decoded.orgRoot) ~= "string" then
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

local function ensure_highlight(color)
  local group = "WdAgendaLabelDot_" .. color:sub(2)
  if not hl_groups[color] then
    vim.api.nvim_set_hl(0, group, { fg = color })
    hl_groups[color] = group
  end
  return group
end

local function read_cache()
  local cfg = load_config()
  if not cfg then
    return { items = {}, colors = {} }
  end
  local root = clean_path(cfg.orgRoot)
  local path = root .. "/.wd-org-sync/labels.json"
  if vim.fn.filereadable(path) ~= 1 then
    return { items = {}, colors = {} }
  end
  local ok, cache = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if not ok or type(cache) ~= "table" or cache.version ~= 1 then
    return { items = {}, colors = {} }
  end
  if type(cache.account) == "string" and type(cfg.account) == "string" and cache.account ~= cfg.account then
    return { items = {}, colors = {} }
  end
  if type(cache.target) == "string" and type(cfg.target) == "string" and cache.target ~= cfg.target then
    return { items = {}, colors = {} }
  end
  local result = { items = {}, colors = {} }
  if type(cache.items) ~= "table" then
    return result
  end
  for remote_id, labels in pairs(cache.items) do
    if type(remote_id) == "string" and remote_id ~= "" and type(labels) == "table" then
      local normalized = {}
      for _, label in ipairs(labels) do
        if type(label) == "table" and type(label.id) == "string" and label.id ~= "" then
          local name = sanitize_text(label.name)
          if name then
            local color = normalize_color(label.color)
            if color then
              result.colors[color] = true
            end
            normalized[#normalized + 1] = { id = label.id, name = name, color = color }
          end
        end
      end
      if #normalized > 0 then
        result.items[remote_id] = normalized
      end
    end
  end
  return result
end

local function build_chunks(labels)
  if type(labels) ~= "table" or #labels == 0 then
    return nil
  end
  local chunks = { { "  ", "Normal" } }
  for i, label in ipairs(labels) do
    if i > 1 then
      table.insert(chunks, { "  ", "Normal" })
    end
    local group = label.color and ensure_highlight(label.color) or "Comment"
    table.insert(chunks, { "●", group })
    table.insert(chunks, { " " .. label.name, "Normal" })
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

local function decorate_lines(bufnr, lines, cache)
  if not vim.api.nvim_buf_is_valid(bufnr) or type(lines) ~= "table" then
    return
  end
  for _, line in ipairs(lines) do
    local row = tonumber(line.line_nr)
    local headline = line.headline
    if row and headline then
      local wd_id = headline_property(headline, "WD_ID")
      if wd_id then
        local chunks = build_chunks(cache.items[wd_id])
        if chunks then
          pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace, row - 1, 0, {
            virt_text = chunks,
            virt_text_pos = "eol",
            hl_mode = "combine",
            priority = 100,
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

local function decorate_line(bufnr, line)
  if not vim.api.nvim_buf_is_valid(bufnr) or type(line) ~= "table" or not tonumber(line.line_nr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, namespace, line.line_nr - 1, line.line_nr)
  decorate_lines(bufnr, { line }, read_cache())
end

function M.decorate(agenda)
  pcall(decorate_agenda, agenda)
end

function M.refresh_highlights()
  local cache = read_cache()
  for color in pairs(cache.colors) do
    ensure_highlight(color)
  end
end

function M.setup()
  if configured then
    return M
  end
  configured = true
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
  local ok_view, AgendaView = pcall(require, "orgmode.agenda.view")
  if ok_view and type(AgendaView) == "table" and not AgendaView._wd_agenda_labels_patched then
    AgendaView._wd_agenda_labels_patched = true
    local original_replace = AgendaView.replace_line
    if type(original_replace) == "function" then
      AgendaView.replace_line = function(self, old_line, new_line)
        local result = original_replace(self, old_line, new_line)
        pcall(decorate_line, self.bufnr, new_line)
        return result
      end
    end
  end
  local group = vim.api.nvim_create_augroup("WdAgendaLabels", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      hl_groups = {}
      M.refresh_highlights()
    end,
  })
  return M
end

return M
