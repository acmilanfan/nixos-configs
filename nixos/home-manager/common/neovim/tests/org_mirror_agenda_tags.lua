local config = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.runtimepath:prepend(config)
vim.opt.termguicolors = true
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end
require("telescope").load_extension("orgmode")

local root = vim.env.WD_TAG_FIXTURE or vim.fn.expand("~/ai/artifacts/nixos-configs/org-compact-tags-") .. vim.fn.getpid()
local workspace, cache = root .. "/org", root .. "/cache"
local tasks, generated = workspace .. "/life/tasks/tasks.org", cache .. "/mirror.org"
assert(vim.fn.mkdir(vim.fs.dirname(tasks), "p", 448) == 1)
assert(vim.fn.mkdir(cache, "p", 448) == 1)
local title = "Synthetic 🌱 title ends here"
local id_tag = "wd_tag_11111111_1111_4111_8111_111111111111"
local day = "<" .. os.date("%Y-%m-%d %a") .. ">"
vim.fn.writefile({ "* TODO Local action :local_tag:", day }, tasks)
vim.fn.writefile({ "* TODO " .. title .. " :" .. id_tag .. ":weekenduo_shared:recurring:", day,
  "* Plain private event :weekenduo_private:", day, "* Label only :" .. id_tag .. ":", day }, generated)
assert(vim.uv.fs_chmod(generated, 384))
vim.g.org_root = workspace
require("plugins.orgmode")
local mirror, org = require("plugins.org.wd_mirror"), require("orgmode")
local scope = "fixture#mine@https://weekenduo.app/api"
mirror.configure({
  workspace = workspace, root = cache, scope = scope, path = generated, manual_only = true,
  run = function(action, done)
    if action == "clear" then
      assert(vim.uv.fs_unlink(generated))
      done({ state = "cleared", scope = scope })
    else
      done({ state = "ready", scope = scope, mirrorPath = generated })
    end
  end,
})
vim.cmd("OrgMirrorPull")
assert(vim.wait(1000, function() return mirror.status() == "ready" end))

local function row_with(text)
  for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find(text, 1, true) then return i - 1, line end
  end
  error("missing agenda row " .. text)
end
local function virtual_tag(row, text, position)
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { row, 0 }, { row, -1 }, { details = true })) do
    local detail = mark[4]
    if detail.virt_text_pos == position and detail.virt_text
        and detail.virt_text[1][1]:find(text, 1, true) then return true end
  end
  return false
end
local function verify_rows()
  local row = row_with(title)
  assert(not virtual_tag(row, id_tag, "right_align"), "literal UUID tag can cover mirror title")
  assert(virtual_tag(row, "S R", "eol_right_align"), "mirror badges must start after the title")
  local local_row = row_with("Local action")
  assert(virtual_tag(local_row, ":local_tag:", "right_align"), "local agenda tag output changed")
end
org.agenda:todos():wait()
verify_rows()
org.agenda:agenda({ span = "day" }):wait()
verify_rows()
assert(virtual_tag(row_with("Plain private event"), "P", "eol_right_align"))
assert(not virtual_tag(row_with("Label only"), id_tag, "right_align"))
assert(vim.tbl_contains(org.files:load_file_sync(generated):get_headlines()[1]:get_tags(), id_tag))
if #vim.api.nvim_list_uis() > 0 then
  local row, line = row_with(title)
  local function displayed_tail(expected)
    vim.cmd.redraw()
    local pos = vim.fn.screenpos(0, row + 1, #line - #"here" + 1)
    assert(pos.row > 0 and pos.col > 0, "title end is not visible in test window")
    for i = 1, #"here" do
      assert(vim.fn.screenstring(pos.row, pos.col + i - 1) == ("here"):sub(i, i), "marker overlaps title on screen")
    end
    local left = vim.fn.win_screenpos(0)[2]
    local display = {}
    for col = pos.col + #"here", left + vim.api.nvim_win_get_width(0) - 1 do
      table.insert(display, vim.fn.screenstring(pos.row, col))
    end
    local tail = vim.trim(table.concat(display))
    assert(tail == expected, "unexpected text beyond the title: " .. tail)
    return pos.col + #"here" - left
  end
  local title_width = displayed_tail("S R")
  vim.cmd.vsplit()
  vim.api.nvim_win_set_width(0, title_width)
  displayed_tail("")
  vim.cmd.close()
  displayed_tail("S R")
end
vim.cmd("OrgMirrorSignOut")
assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
print("Org mirror compact tags passed")
