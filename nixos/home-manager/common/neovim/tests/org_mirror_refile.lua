local config = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.runtimepath:prepend(config)
vim.opt.termguicolors = true
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end
require("telescope").load_extension("orgmode")

local root = vim.fn.expand("~/ai/artifacts/nixos-configs/org-mirror-refile-") .. vim.fn.getpid()
assert(vim.fn.mkdir(root, "", 448) == 1)
local workspace, cache = root .. "/org", root .. "/cache"
local tasks = workspace .. "/life/tasks/tasks.org"
local local_source = workspace .. "/life/tasks/refile-source.org"
local generated = cache .. "/mirror.org"
local blocked_archive = workspace .. "/life/tasks/should-not-exist.org"
local task_lines = { "* TODO Keep this local task" }
local local_lines = { "* TODO Local action" }
local mirror_lines = { "#+ARCHIVE: " .. blocked_archive .. "::", "* TODO Synthetic shared item :weekenduo_shared:" }
vim.fn.mkdir(vim.fs.dirname(tasks), "p", 448)
vim.fn.mkdir(cache, "", 448)
vim.fn.writefile(task_lines, tasks)
vim.fn.writefile(local_lines, local_source)
vim.fn.writefile(mirror_lines, generated)
assert(vim.uv.fs_chmod(generated, 384))
vim.g.org_root = workspace

require("plugins.orgmode")
local mirror = require("plugins.org.wd_mirror")
local org, api = require("orgmode"), require("orgmode.api")
local scope = "fixture@https://weekenduo.app/api"
local scope_settings = {
  workspace = workspace, root = cache, scope = scope, path = generated, manual_only = true,
  run = function(action, done)
    if action == "clear" then
      assert(vim.uv.fs_unlink(generated))
      done({ state = "cleared", scope = scope })
    else
      assert(action == "pull")
      done({ state = "ready", scope = scope, mirrorPath = generated })
    end
  end,
}
mirror.configure(scope_settings)
vim.cmd("OrgMirrorPull")
assert(vim.wait(1000, function() return mirror.status() == "ready" end))

vim.cmd.edit(generated)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
assert(vim.bo.readonly and not vim.bo.modifiable)
local mirror_headline = assert(api.current():get_closest_headline())
local mirror_file = assert(org.files:load_file_sync(generated))
local mirror_section = assert(mirror_file:get_closest_headline())
local failures = {}
local function check(condition, message)
  if not condition then failures[#failures + 1] = message end
end
local function refused(action, message)
  local ok, err = pcall(action)
  check(not ok and tostring(err):find("Weekenduo mirror is read-only", 1, true), message)
end
refused(function()
  api.refile({ source = mirror_headline, destination = api.load(tasks) }):wait()
end, "refile from mirror did not reject at the boundary")
check(vim.deep_equal(vim.fn.readfile(tasks), task_lines), "refile from mirror wrote into local tasks")

check(mirror_section.file:get_archive_file_location() == blocked_archive, "archive fixture target not resolved")
refused(function() org.capture:refile_file_headline_to_archive(mirror_section):wait() end,
  "archive did not reject at the boundary")
check(not vim.uv.fs_lstat(blocked_archive), "archiving mirror created a local file")

local offered = {}
for _, file in pairs(org.capture:_get_autocompletion_files()) do offered[file.filename] = true end
check(offered[tasks] and not offered[generated], "refile picker offered mirror or omitted regular tasks")
vim.cmd.edit(local_source)
local local_headline = assert(api.current():get_closest_headline())
refused(function()
  api.refile({ source = local_headline, destination = api.load(generated) }):wait()
end, "explicit refile into mirror did not reject at the boundary")
local normal_hook = org.capture.on_pre_refile
local capture_hook_called = false
org.capture.on_pre_refile = function()
  capture_hook_called = true
  error("capture unexpectedly reached the original hook")
end
refused(function()
  org.capture:_refile_from_capture_buffer({ destination_file = mirror_file })
end, "capture into mirror did not reject at the boundary")
org.capture.on_pre_refile = normal_hook
check(not capture_hook_called, "capture was not refused before the original hook")
check(vim.deep_equal(vim.fn.readfile(local_source), local_lines), "attempted refile changed local source on disk")
check(vim.deep_equal(vim.fn.readfile(generated), mirror_lines), "attempted mutation changed scoped mirror on disk")
refused(function()
  require("plugins.org.notes").refile_to(mirror_headline, { filename = tasks, file_root = true })
end, "custom notes refile did not reject before opening a local transaction")
api.refile({ source = local_headline, destination = api.load(tasks) }):wait()
assert(table.concat(vim.fn.readfile(tasks), "\n"):find("* TODO Local action", 1, true), "regular refile was blocked")
vim.cmd.edit(tasks)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
local local_section = assert(org.files:get_closest_headline())
local local_archive = local_section.file:get_archive_file_location()
org.capture:refile_file_headline_to_archive(local_section):wait()
assert(vim.uv.fs_lstat(local_archive), "regular archive was blocked")
vim.cmd("OrgMirrorSignOut")
assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
assert(not vim.uv.fs_lstat(generated))

mirror.configure(scope_settings)
local Template = require("orgmode.capture.template")
local template = Template:new({ template = "* TODO Captured", target = generated, datetree = true })
org.capture:open_template(template)
assert(vim.wait(1000, function() return vim.b.org_capture_window_id ~= nil end), "capture did not open")
local preconfirm, asked = vim.fn.confirm, 0
vim.fn.confirm = function() asked = asked + 1; return 1 end
check(pcall(function() org.capture:refile() end), "capture did not cancel cleanly")
vim.fn.confirm = preconfirm
check(asked == 0 and not vim.uv.fs_lstat(generated), "capture attempted to create the cache before rejection")
refused(function()
  org.capture:_refile_from_capture_buffer({
    template = template, destination_file = org.files:load_file_sync(tasks),
  })
end, "datetree did not reject the template's independent mirror target")
org.capture:kill(false)
if vim.uv.fs_lstat(generated) then assert(vim.uv.fs_unlink(generated)) end
vim.fn.writefile(mirror_lines, generated)
assert(vim.uv.fs_chmod(generated, 384))

local clock_task = workspace .. "/life/tasks/clock.org"
vim.fn.writefile({ "* TODO Clock stays active" }, clock_task)
vim.cmd.edit(clock_task)
org.clock:org_clock_in():wait()
vim.cmd.write()
local running_clock = vim.fn.readfile(clock_task)
assert(table.concat(running_clock, "\n"):find("CLOCK:", 1, true), "fixture did not start a local clock")
vim.cmd.edit(generated)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
local directly_opened = vim.api.nvim_get_current_buf()
refused(function() org.clock:org_clock_in():wait() end, "clock-in did not reject at the boundary")
check(vim.deep_equal(vim.fn.readfile(clock_task), running_clock), "mirror clock-in clocked out and saved a local fixture file")
vim.cmd("OrgMirrorSignOut")
assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
check(not vim.uv.fs_lstat(generated) and not vim.api.nvim_buf_is_valid(directly_opened),
  "sign-out left a directly opened stale mirror buffer")
assert(#failures == 0, table.concat(failures, "\n"))
print("Org mirror refile and archive guards passed")
