local config = vim.fn.getcwd() .. "/nixos/home-manager/common/neovim"
vim.opt.runtimepath:prepend(config)
local base = vim.fn.expand("~/ai/artifacts/nixos-configs/org-linked-fixture-") .. vim.fn.getpid()
local root = base .. "/org"
vim.fn.mkdir(root, "p", 448)
local file = root .. "/task.org"
local original = { "* TODO Example", ":PROPERTIES:", ":ID: org-one", ":END:", "Fixture note" }
vim.fn.writefile(original, file)
vim.fn.writefile({ "wd-org-linked-fixture-v1" }, root .. "/.wd-org-linked-fixture")
vim.uv.fs_chmod(root .. "/.wd-org-linked-fixture", 384)
vim.cmd.edit(file)
vim.bo.filetype = "org"

local calls, notices = {}, {}
local heading = "org-one"
local next_state, conflicts = "applied", {}
local preview = {
  ID = "preview-id", Digest = "approved-digest", Local = { ID = "org-one", File = "task.org", Line = 1, Title = "Example" },
  Remote = { itemId = "wd-one", title = "Remote title" },
  Request = { patch = { title = "Example" } },
  Tags = { Add = { { To = "chores" } } },
}
local w = require("plugins.org.wd_linked_sync")
w.setup()
vim.cmd("OrgLinkedPreview")
assert(#calls == 0, "disabled command called a transport")
local opts = {
  workspace = root, state = base .. "/state", origin = "http://127.0.0.1:12345", binary = "/fixture/bridge",
  select = function() return heading, 1 end,
  show = function(text) notices[#notices + 1] = text end,
  run = function(argv)
    calls[#calls + 1] = argv
    local action = argv[2]
    if action == "preview" or action == "adopt-preview" then
      preview.Conflicts = conflicts
      return heading == "unlinked" and { State = "denied" } or { State = "preview", Plan = preview }
    elseif action == "status" then
      return { State = "pending", Plan = preview }
    end
    return { State = next_state, Result = { Receipt = { operationId = "operation-one" }, TagsState = "not-applied" } }
  end,
}
w.configure(opts)
for _, event in ipairs({ "BufEnter", "FocusGained", "BufWritePost" }) do
  vim.api.nvim_exec_autocmds(event, { buffer = 0 })
end
assert(#calls == 0, "configuration or hook started linked sync")
assert(vim.deep_equal(vim.fn.readfile(file), original))

vim.bo.modified = true
vim.cmd("OrgLinkedPreview")
vim.cmd("OrgLinkedLink wd-one")
assert(#calls == 0, "modified buffer reached the bridge")
vim.bo.modified = false
heading = nil
vim.cmd("OrgLinkedPreview")
assert(#calls == 0, "heading without an explicit ID reached the bridge")
heading = "unlinked"
vim.cmd("OrgLinkedPreview")
vim.cmd("OrgLinkedApply")
assert(#calls == 1 and calls[1][2] == "preview", "unlinked heading could apply")

heading = "org-one"
conflicts = { "title" }
vim.cmd("OrgLinkedPreview")
assert(notices[#notices]:find("title", 1, true))
vim.cmd("OrgLinkedApply")
assert(#calls == 2, "conflict could apply")
conflicts = {}
vim.cmd("OrgLinkedPreview")
assert(notices[#notices]:find("chores", 1, true) and notices[#notices]:find("Example", 1, true))
vim.bo.modified = true
vim.cmd("OrgLinkedApply")
assert(#calls == 3, "modified buffer reused a preview")
vim.bo.modified = false

vim.cmd("OrgLinkedLink wd-one")
assert(calls[#calls][2] == "adopt-preview")
vim.cmd("OrgLinkedApply")
assert(calls[#calls][2] == "confirm")
assert(vim.tbl_contains(calls[#calls], "approved-digest"))
assert(notices[#notices]:find("operation-one", 1, true))
assert(notices[#notices]:find("tags not applied", 1, true))
vim.cmd("OrgLinkedStatus")
assert(notices[#notices]:find("pending", 1, true))
vim.cmd("OrgLinkedRecover")
assert(calls[#calls][2] == "recover", "recovery was not explicit")
assert(vim.deep_equal(vim.fn.readfile(file), original), "editor bypassed the bridge")

-- Exercise real Org heading selection, not just the injected fixture selector.
vim.cmd("packadd orgmode")
require("orgmode").setup({ org_agenda_files = { file }, org_default_notes_file = file })
opts.select = nil
w.configure(opts)
vim.api.nvim_win_set_cursor(0, { 5, 0 })
vim.cmd("OrgLinkedPreview")
assert(vim.tbl_contains(calls[#calls], "org-one") and calls[#calls][2] == "preview")
assert(notices[#notices]:find("task.org:1", 1, true), notices[#notices])
local count = #calls
local changed = vim.deepcopy(original)
changed[5] = "External disk edit with the same heading and ID"
vim.fn.writefile(changed, file)
assert(not vim.bo.modified)
vim.cmd("OrgLinkedApply")
vim.cmd("OrgLinkedPreview")
vim.cmd("OrgLinkedRecover")
assert(#calls == count, "stale clean buffer reached the bridge")
print("Org linked fixture commands passed")
