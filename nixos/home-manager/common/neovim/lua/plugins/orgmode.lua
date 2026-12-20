require("org-bullets").setup()
--require('headlines').setup()

local orgmode = require("orgmode")
local core = require("plugins.org.core")

local org_root = core.root()
local org_dir = org_root .. "/life"
local task_file = org_dir .. "/tasks/tasks.org"
local function sync_inbox_path()
  local path = vim.env.WD_ORG_BRIDGE_CONFIG or vim.fn.expand("~/.config/wd-org-bridge/config.json")
  if vim.fn.filereadable(path) ~= 1 then return nil end
  local ok, cfg = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(path), "\n")) end)
  if not ok or type(cfg) ~= "table" or type(cfg.orgRoot) ~= "string" then return nil end
  local inbox = cfg.inbox
  if type(inbox) ~= "string" or inbox == "" then inbox = "life/weekenduo.org" end
  return vim.fn.simplify(vim.fn.fnamemodify(cfg.orgRoot .. "/" .. inbox, ":p"))
end
local cwd = vim.fn.getcwd()
local agenda_files = {}

if core.within(cwd, org_root .. "/consume") then
  agenda_files = { ("%s/**/*.org"):format(cwd) }
elseif vim.fn.isdirectory(org_dir) == 1 then
  agenda_files = core.paths("execution")
  local inbox = sync_inbox_path()
  if inbox and not vim.tbl_contains(agenda_files, inbox) then
    table.insert(agenda_files, inbox)
  end
else
  agenda_files = { ("%s/**/*.org"):format(cwd) }
end

local params = {
  org_agenda_files = agenda_files,
  org_default_notes_file = org_dir .. "/refile.org",
  org_tags_column = 0,
  org_hide_emphasis_markers = true,
  org_tags_exclude_from_inheritance = { "next_action" },
  org_agenda_skip_scheduled_if_done = true,
  org_agenda_skip_deadline_if_done = true,
  -- org_agenda_use_virtual_text = false,
  org_todo_keywords = { "TODO(t)", "DOING(p)", "HOLD(h)", "IDEA(i)", "NOTE(n)", "|", "DONE(d)", "SKIP(s)" },
  org_todo_keyword_faces = {
    DOING = ":foreground orange :slant italic :underline on :weight bold",
    HOLD = ":foreground grey :weight bold",
    SKIP = ":foreground purple :weight bold",
    IDEA = ":foreground green :slant italic",
    NOTE = ":foreground yellow :weight bold",
  },
  org_capture_templates = {
    t = {
      description = "Task",
      template = "* TODO %?\n  %u",
      target = task_file,
    },
    r = {
      description = "Refile / Quick Thought",
      template = "* TODO %?\n  %u",
      target = org_dir .. "/refile.org",
    },
    d = {
      description = "Brain Dump",
      template = "** %?\n   %u",
      target = org_dir .. "/dump.org",
    },
    i = {
      description = "Idea",
      template = "* IDEA %?\n  %u",
      target = org_dir .. "/notes/ideas/ideas.org",
      headline = "Ideas",
    },
    n = {
      description = "Note",
      template = "* NOTE %?\n  %u",
      target = org_dir .. "/refile.org",
    },
    j = {
      description = "Journal",
      template = "** %u day journal\n %?",
      target = org_dir .. "/journal/journal.org",
    },
  },
  org_agenda_custom_commands = {
    i = {
      description = "Tasks and ideas review",
      types = {
        {
          type = "tags_todo",
          org_agenda_todo_ignore_scheduled = "all",
          org_agenda_overriding_header = "All todos",
          match = "-recurring-idea-work-youtube-article/TODO",
        },
        {
          type = "tags_todo",
          org_agenda_todo_ignore_scheduled = "all",
          org_agenda_overriding_header = "All ideas",
          org_agenda_files = core.paths("ideas"),
          match = '+TODO="IDEA"',
        },
      },
    },
    s = {
      description = "Inbox & Refile sweep",
      types = {
        {
          type = "tags",
          org_agenda_overriding_header = "Unprocessed Inbox Items (Refile, Mobile & Dumps)",
          match = '+category="refile"|+category="1refile_mobile"|+category="dump"',
        },
      },
    },
    p = {
      description = "Current project actions",
      types = {
        {
          type = "tags_todo",
          org_agenda_overriding_header = "Immediate project actions (independent of this/next planning tags)",
          org_agenda_files = core.paths("current"),
          match = "+project+next_action",
        },
      },
    },
    b = {
      description = "Planning project review",
      types = { { type = "tags", match = "+project", org_agenda_files = core.paths("planning"),
        org_agenda_overriding_header = "Planning projects and reference (not daily commitments)" } },
    },
    w = {
      description = "Weekenduo planning buckets",
      types = {
        { type = "tags_todo", match = "+this-recurring", org_agenda_overriding_header = "This planning period" },
        { type = "tags_todo", match = "+next-recurring", org_agenda_overriding_header = "Next planning period" },
        { type = "tags_todo", match = "+recurring", org_agenda_overriding_header = "Recurring" },
      },
    },
    y = {
      description = "Youtube",
      types = {
        {
          type = "tags_todo",
          org_agenda_todo_ignore_scheduled = "all",
          org_agenda_overriding_header = "All videos",
          match = "+youtube+Duration<300",
          org_agenda_sorting_strategy = { "category-down" },
        },
      },
    },
  },
}

orgmode.setup(params)

local function configure_task_capture()
  local capture = orgmode.capture
  local previous = capture.on_pre_refile
  capture.on_pre_refile = function(self, opts)
    if previous then previous(self, opts) end
    local file = opts.template and opts.template:get_target()
    if file ~= vim.fn.resolve(task_file) then return end
    -- Orgmode calls the hook first while resolving the automatic capture
    -- destination and again before writing. Leave manually chosen targets alone.
    if not opts.destination_file then
      core.save(file)
      if not core.task_root(file) then
        local exists = vim.fn.filereadable(file) == 1
        local lines = exists and core.read(file) or {}
        core.add_task_root(lines)
        if exists then core.write(file, lines) else core.create_file(file, lines) end
      end
      opts.org_tasks_root = true
    elseif opts.org_tasks_root then
      local root = assert(core.task_root(file), "Tasks heading disappeared during capture")
      opts.destination_headline = assert(vim.iter(opts.destination_file:get_headlines()):find(function(h)
        return h:get_range().start_line == root.position.start_line
      end), "Could not resolve the Tasks heading")
    end
  end
end

-- The ORGINDEX-AGENDA launcher sets g:org_agenda_full. Keep that dedicated
-- agenda full-window on every open: hide the source window instead of splitting
-- above it, clear the remembered split so later renders keep the height, and
-- keep task navigation (<Tab>) in the same window. bufhidden=hide keeps the
-- agenda alive so <C-o> in the source returns to it instead of a blank buffer.
local org_agenda_group = vim.api.nvim_create_augroup("OrgAgendaFull", { clear = true })

local function fill_org_agenda_window(buf)
  if vim.g.org_agenda_full ~= 1 or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    return
  end
  if vim.api.nvim_get_current_win() ~= win then
    vim.api.nvim_set_current_win(win)
  end
  vim.bo[buf].bufhidden = "hide"
  if #vim.api.nvim_list_wins() > 1 then
    vim.cmd("only")
  end
  vim.w.org_window_split_mode = nil
  vim.w.org_window_pos = nil
  vim.bo[buf].modifiable = false
end

local function set_org_agenda_maps(buf)
  vim.keymap.set("n", "<Tab>", function()
    require("orgmode").agenda:switch_to_item()
  end, { buffer = buf, desc = "Open agenda item in this window" })
  vim.keymap.set("n", "q", function()
    local alternate = vim.fn.bufnr("#")
    if
      alternate ~= -1
      and alternate ~= buf
      and vim.api.nvim_buf_is_valid(alternate)
      and vim.api.nvim_buf_get_name(alternate) ~= ""
    then
      vim.cmd("buffer #")
    elseif #vim.api.nvim_list_wins() > 1 then
      vim.cmd("close")
    else
      vim.cmd("qa")
    end
  end, { buffer = buf, desc = "Leave the agenda" })
end

local function schedule_org_agenda(buf)
  if vim.g.org_agenda_full ~= 1 then
    return
  end
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    fill_org_agenda_window(buf)
    set_org_agenda_maps(buf)
  end)
end

vim.api.nvim_create_autocmd("FileType", {
  group = org_agenda_group,
  pattern = "orgagenda",
  callback = function(event)
    schedule_org_agenda(event.buf)
  end,
})

vim.api.nvim_create_autocmd("BufWinEnter", {
  group = org_agenda_group,
  callback = function(event)
    if vim.bo[event.buf].filetype == "orgagenda" and vim.g.org_agenda_full == 1 then
      -- A hidden agenda buffer is not modifiable, but orgmode only unlocks
      -- visible agenda windows before rendering. Unlock it for this display;
      -- the scheduled cleanup restores the read-only state afterwards.
      vim.bo[event.buf].modifiable = true
      schedule_org_agenda(event.buf)
    end
  end,
})

-- ── Load Org Domain Modules ──────────────────────────────────────────
local calories = require("plugins.org.calories")
local youtube = require("plugins.org.youtube")
local projects = require("plugins.org.projects")
local ideas = require("plugins.org.ideas")
local health = require("plugins.org.health")
local notes = require("plugins.org.notes")
local preview = require("plugins.org.preview")

calories.setup()
youtube.setup()
projects.setup()
ideas.setup()
health.setup()
notes.setup()
preview.setup()
require("plugins.org.week_pool").setup()
require("plugins.org.wd_sync").setup()

vim.api.nvim_create_autocmd("FileType", {
  pattern = "org",
  group = vim.api.nvim_create_augroup("orgmode_custom_settings", { clear = true }),
  callback = function()
    pcall(vim.cmd, "TableModeEnable")
    -- nowait: the global <leader>op{c,p,r} project maps would otherwise delay this one.
    vim.keymap.set("n", "<leader>op", "<cmd>OrgKnowledgeRefile<CR>",
      { buffer = 0, nowait = true, desc = "Refile to knowledge or project" })
    vim.keymap.set("n", "<leader>os", require("telescope").extensions.orgmode.search_headings, { buffer = 0, desc = "Search headings" })

    -- Buffer-local YouTube keymaps
    youtube.setup_buffer_keymaps()

    -- Buffer-local Org rendered preview toggle.
    preview.setup_buffer(vim.api.nvim_get_current_buf())

    -- Calorie tracker keymaps — only in calories.org
    local filepath = vim.api.nvim_buf_get_name(0)
    if filepath:match("calories%.org$") or filepath:match("calories%.org/") then
      calories.setup_buffer_keymaps()
    end
  end,
})

vim.api.nvim_create_autocmd("FileType", {
  pattern = "org",
  once = true,
  callback = configure_task_capture,
})
