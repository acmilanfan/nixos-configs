local config = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.runtimepath:prepend(config)
vim.opt.termguicolors = true
for _, plugin in ipairs({ "orgmode", "org-bullets", "plenary.nvim", "telescope.nvim", "telescope-orgmode" }) do
  vim.cmd("packadd " .. plugin)
end
require("telescope").load_extension("orgmode")
local root = vim.fn.expand("~/ai/artifacts/nixos-configs/org-mirror-test-") .. vim.fn.getpid()
vim.fn.mkdir(root .. "/org/life/tasks", "p", 448)
vim.fn.mkdir(root .. "/local/scope", "p", 448)
local tasks = root .. "/org/life/tasks/tasks.org"
local generated = root .. "/local/scope/mirror.org"
vim.fn.writefile({ "* TODO Keep me" }, tasks)
vim.fn.writefile({ "* TODO Synthetic mirror item" }, generated)
vim.uv.fs_chmod(generated, 384)
vim.g.org_root = root .. "/org"
local ok, err = xpcall(function()
  require("plugins.orgmode")
  local mirror = require("plugins.org.wd_mirror")
  local org = require("orgmode")
  vim.cmd.edit(generated)
  local preloaded = vim.api.nvim_get_current_buf()
  vim.cmd.edit(tasks)
  assert(mirror.status() == "disabled")
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  local pulls, clears, pending = 0, 0
  local clear_scope = "fixture-account"
  local opts = {
    workspace = root .. "/org",
    root = root .. "/local",
    scope = "fixture-account",
    path = generated,
    run = function(action, done)
      if action == "clear" then clears = clears + 1; done({ state = "cleared", scope = clear_scope }); return end
      pulls = pulls + 1
      pending = done
    end,
  }
  mirror.configure(opts)
  assert(pulls == 1, "configuration should refresh the already-open workspace")
  vim.api.nvim_exec_autocmds("BufEnter", { buffer = 0 })
  assert(pulls == 1)
  org.agenda:todos():wait()
  local agenda = vim.api.nvim_get_current_buf()
  pending({ state = "ready", scope = "fixture-account", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "ready" end))
  assert(vim.tbl_contains(org.files:filenames(), generated))
  assert(vim.bo[preloaded].readonly and not vim.bo[preloaded].modifiable, "preloaded mirror was editable")
  local lines = table.concat(vim.api.nvim_buf_get_lines(agenda, 0, -1, false), "\n")
  assert(lines:find("Synthetic mirror item", 1, true), "open agenda did not refresh")
  local win = vim.fn.bufwinid(tasks)
  if win ~= -1 then vim.api.nvim_set_current_win(win) else vim.cmd.edit(tasks) end
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "Unsaved" })
  vim.cmd("OrgMirrorPull")
  pending({ state = "stale", scope = "fixture-account", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "stale" end))
  assert(vim.bo.modified and vim.api.nvim_get_current_line() == "* TODO Keep me")
  assert(vim.deep_equal(vim.fn.readfile(tasks), { "* TODO Keep me" }))
  vim.api.nvim_exec_autocmds("BufWritePost", { buffer = 0 })
  assert(pulls == 2, "save must not trigger the mirror")
  vim.cmd("OrgMirrorPull")
  local old = pending
  vim.cmd("OrgMirrorSignOut")
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  vim.cmd("OrgMirrorSignOut")
  assert(mirror.status() == "clearing", "a second sign-out bypassed cleanup")
  assert(not pcall(mirror.configure, opts), "reconfigured before old pull was cleared")
  old({ state = "ready", scope = "fixture-account", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
  assert(clears == 1 and not vim.api.nvim_buf_is_valid(preloaded))
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  assert(vim.bo.modified)
  opts.scope = "second-fixture"
  opts.path = root .. "/local/another/mirror.org"
  mirror.configure(opts)
  pending({ state = "ready", scope = "second-fixture", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "scope-unavailable" end))
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  assert(vim.fn.exists(":OrgWeekPreview") == 2)
  clear_scope = opts.scope
  vim.cmd("OrgMirrorSignOut")
  assert(vim.wait(1000, function() return mirror.status() == "disabled" end))

  local today = os.date("%Y-%m-%d") .. " " ..
    ({ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" })[tonumber(os.date("%w")) + 1]
  vim.fn.writefile({
    "* TODO Beta task :weekenduo_private:",
    "* Plain beta event :weekenduo_shared:", "<" .. today .. ">",
  }, generated)
  vim.uv.fs_chmod(generated, 384)
  local beta_pulls, beta_clears, beta_terminations = 0, 0, 0
  mirror.configure({
    workspace = root .. "/org",
    root = root .. "/local",
    scope = "beta",
    path = generated,
    manual_only = true,
    run = function(action, done)
      if action == "clear" then
        beta_clears = beta_clears + 1
        done({ state = "cleared", scope = "beta" })
      else
        beta_pulls = beta_pulls + 1
        pending = done
        local killed = false
        return {
          kill = function() killed = true; beta_terminations = beta_terminations + 1 end,
          wait = function() assert(killed); return { code = 143 } end,
        }
      end
    end,
  })
  for _, name in ipairs({ "BufEnter", "FocusGained", "BufWritePost" }) do
    vim.api.nvim_exec_autocmds(name, { buffer = 0 })
  end
  assert(beta_pulls == 0, "beta must never launch on configure or editor events")
  vim.cmd("OrgMirrorPull")
  assert(beta_pulls == 1)
  pending({ state = "ready", scope = "beta", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "ready" end))
  local function agenda_contains(text)
    return table.concat(vim.api.nvim_buf_get_lines(agenda, 0, -1, false), "\n"):find(text, 1, true)
  end
  org.agenda:agenda({ span = "day" }):wait()
  assert(agenda_contains("Plain beta event"),
    "dated agenda must include non-TODO events: " .. vim.inspect(vim.api.nvim_buf_get_lines(agenda, 0, -1, false)))
  local mirror_headings = require("plugins.org.core").headlines(generated)
  assert(vim.tbl_contains(mirror_headings[1].all_tags, "weekenduo_private"))
  assert(vim.tbl_contains(mirror_headings[2].all_tags, "weekenduo_shared"))
  assert(not mirror_headings[2].todo_value and not mirror_headings[1]:get_property("WEEKENDUO_SYNC"))
  org.agenda:todos():wait()
  assert(agenda_contains("Beta task") and not agenda_contains("Plain beta event"))
  vim.cmd("OrgMirrorPull")
  pending({ state = "cancelled", scope = "beta" })
  assert(vim.wait(1000, function() return mirror.status() == "cancelled" end))
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  vim.cmd("OrgMirrorPull")
  vim.cmd("OrgMirrorSignOut")
  assert(beta_clears == 0 and mirror.status() == "clearing")
  vim.api.nvim_exec_autocmds("VimLeavePre", { buffer = 0 })
  assert(beta_terminations == 1 and beta_clears == 1, "exit did not stop the pending pull and launch clear")
  pending({ state = "ready", scope = "beta", mirrorPath = generated })
  assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
  assert(beta_clears == 1 and not vim.tbl_contains(org.files:filenames(), generated))

  local system = vim.system
  local calls = {}
  vim.system = function(argv, process, done)
    calls[#calls + 1] = { argv, process }
    done({ stdout = '{"state":"cancelled"}', code = 1 })
  end
  local runner = mirror.beta_runner({ "/fixture/wd-org-mirror", "--account", "beta", "--publishable-key", "public" })
  runner("pull", function(result) assert(result.state == "cancelled") end)
  runner("clear", function() end)
  vim.system = system
  assert(vim.deep_equal(calls[1][1], { "/fixture/wd-org-mirror", "beta-pull", "--account", "beta",
    "--publishable-key", "public" }) and calls[1][2].stdin == nil and calls[1][2].timeout == 225000)
  assert(vim.deep_equal(calls[2][1], { "/fixture/wd-org-mirror", "beta-clear", "--account", "beta" }))
  assert(calls[2][2].detach, "clear subprocess must survive editor exit")

  local production = { workspace = root .. "/org", root = root .. "/local", path = generated,
    scope = "fixture-account@https://weekenduo.app/api" }
  local received
  vim.system = function(argv, process, done)
    calls[#calls + 1] = { argv, process }
    received = done
  end
  production.run = mirror.production_runner({ "/fixture/wd-org-mirror", "--account", "fixture-account",
    "--publishable-key", "public" })
  assert(not pcall(mirror.configure, production), "production must opt in to manual-only mode")
  production.manual_only = true
  mirror.configure(production)
  vim.api.nvim_exec_autocmds("FocusGained", { buffer = 0 })
  vim.api.nvim_exec_autocmds("BufEnter", { buffer = 0 })
  assert(#calls == 2, "production should not open on editor events")
  vim.cmd("OrgMirrorPull")
  assert(calls[3][1][2] == "production-pull" and calls[3][2].stdin == nil)
  received({ stdout = vim.json.encode({
    state = "ready", scope = "fixture-account@https://weekenduo-beta.onrender.com/api", mirrorPath = generated,
  }) })
  assert(vim.wait(1000, function() return mirror.status() == "scope-unavailable" end))
  assert(not vim.tbl_contains(org.files:filenames(), generated))
  vim.cmd("OrgMirrorSignOut")
  assert(vim.deep_equal(calls[4][1], { "/fixture/wd-org-mirror", "production-clear", "--account", "fixture-account" }))
  received({ stdout = vim.json.encode({ state = "cleared", scope = production.scope }) })
  assert(vim.wait(1000, function() return mirror.status() == "disabled" end))
  vim.system = system
end, debug.traceback)
vim.fn.delete(root, "rf")
assert(ok, err)
print("Org mirror integration passed")
