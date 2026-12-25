# AI workspace and memory

Start with `~/ai/docs/README.md` or the relevant project index when resuming.
Use the main checkout's name for `<project>` across linked worktrees. Check
`git worktree list --porcelain` if the canonical checkout is unclear. Never
infer the repo by splitting a hyphenated worktree name. Use a task name or
date below the project to keep concurrent work separate.

- `projects/`: throwaway scratch clones only. Real projects stay in their normal
  directories or `wt-new` worktree siblings.
- `docs/<project>/`: research, design notes, and detailed handoffs that should
  survive removing a worktree. Use `research/` for investigations and `handoffs/`
  for verified state, revision, remaining work and links to evidence. Keep
  `README.md` short: active work, decisions, open issues and useful links.
  Superpowers plans/specs belong in `docs/<project>/superpowers/plans/` and
  `docs/<project>/superpowers/specs/`, never a checkout's `docs/superpowers/`.
  This user preference overrides skill path/commit defaults; planning documents
  are not staged or committed unless explicitly requested. OpenCode loads the
  Nix-managed `~/ai/instructions/planning.md` on both home and work machines;
  Claude Code gets the same text as `~/.claude/rules/planning.md` and
  Antigravity as `~/.gemini/AGENTS.md`.
- `instructions/`: shared guidance fragments, read only when explicitly referenced
  or linked from a project's instructions. This README describes the layout.
- `models/`: local model downloads and caches; not agent memory.
- `artifacts/<project>/<task>/`: reports, logs, patches and diagnostic evidence.
  Redact credentials and keep raw output out of Git. Review logs and recordings
  after 90 days; retain unique evidence and anything linked from a handoff.
- `scratch/<project>/<task>/`: disposable test homes, dependency caches and
  build outputs. Save summaries and reproduction steps in artifacts first.
  Add `.keep` to protect an ongoing investigation from the review list.

## Maintenance

Home Manager keeps `~/ai`, `docs/`, `artifacts/` and `scratch/` owner-only
(0700). It refuses symlinks at those paths. The index files remain user-owned.

- `ai-workspace report` lists artifact sizes and scratch tasks without any
  modifications in 30 days. It skips linked task roots, `.keep` and `.git`.
  Nothing is deleted. Check for active sessions and unique files before cleanup.
- `ai-workspace backup` writes separate `docs.tar.gz` and `memory.tar.gz`
  archives and `SHA256SUMS` to a new private `~/ai-backups/` directory. It
  includes global OpenCode memory, the home workspace, `~/org`, immediate
  projects under `~/Projects`, `~/IdeaProjects`, `~/Work/IdeaProjects`,
  `~/configs` and `~/org`, and standard OpenCode worktrees. Check custom
  workspace locations separately. Archive symlinks are stored as links.
  Run before reorganizing notes or deleting worktrees. There is no automatic
  expiry, remote upload or protection from loss of the disk.
- To restore, run `sha256sum -c SHA256SUMS` inside the snapshot, extract with
  `tar -xzf docs.tar.gz -C <empty-private-directory>` (likewise for memory),
  and compare the home-relative paths before copying selected files back.
  A snapshot without a valid checksum file is incomplete.

## Choosing and measuring agents

Use Build for coding. For a short question or review, give the scope and ask
for findings only. For a smaller prompt the existing `local` profile omits
the Superpowers bootstrap, web and delegation; check the selected model first.
It still permits editing and MCP subject to permissions. `research` is for
web-only work. Keep hybrid opt-in: `/hybrid` explicitly selects its lead model.

For a comparison, use matching tasks on the same revision and lead model.
Record elapsed working time, input/output and cache tokens including child
sessions, correction rounds, and independently verified acceptance checks.
Save a small table under the project's artifacts. Session update timestamps
include idle time; historical usage alone cannot establish correctness or speed.

## OpenCode memory

Nix configures `opencode-agent-memory@0.3.0`. There is no background extraction
agent or hosted memory service, and the optional journal is disabled. Memory
tools and injected notes still consume tokens in the main model's requests.

- Global blocks: `~/.config/opencode/memory/*.md`. Keep only generic preferences
  here, never company/project details or secrets. The initial `persona` and
  `human` blocks each have a 1000-character soft budget.
- Project blocks: `<workspace>/.opencode/memory/*.md`, locally gitignored by the
  plugin. Keep one small `project` block; when first saving, set its `limit` to
  2000 using `memory_set`. The plugin's unmodified default is 5000 characters.
  All limits are soft character budgets, not hard token caps.
- The agent uses `memory_get`, `memory_set`, and `memory_replace` to maintain
  notes. Explicitly say "remember this" when a preference or decision matters.
- Injected notes are stable within a session and refreshed after compaction.
  Tools can read newer on-disk notes immediately; a fresh session sees them too.

Only configuration and initial seed templates are Nix-managed. Activation creates
missing global blocks as private writable files and never overwrites learned
notes or user-managed symlinks. Edit plugin settings in
`nixos/home-manager/common/opencode.nix`, not only the live configuration.

Project memory follows the workspace directory, so separate worktrees do not
automatically share it. Before removing a worktree, save useful discoveries or
a handoff under `~/ai/docs/<project>/`, or promote shared facts into repository
docs. Repository guidance remains the source of truth; memory is a concise aid.

## Codebase-memory trial

Trial `codebase-memory-mcp` only on explicitly selected application repositories,
not the entire home directory. Keep its index local and leave automatic indexing
of other repositories off. Compare real exploration tasks and total model usage
against ordinary searches before enabling it more broadly. Its structural index
does not replace personal preferences or debugging lessons in the notes above.

The binary is supplied by the locked unstable nixpkgs input. The initial trial
repositories are `~/Projects/wd-backend` and `~/Projects/wd-frontend`, each with
its own `.opencode/opencode.json` MCP registration and `.cbmignore` exclusions.
Project config is local to those repositories; there is no global CBM MCP entry.
The initial indexes use moderate mode; some SQL and CSS/SCSS constructs are
partially parsed. Graph results guide exploration, not proofs that a symbol or
relationship is absent. Confirm important findings against the source.

Each registration sets `codemode: false`, so the read-only `scout` tools appear on
the provider's native tool list instead of only inside Code Mode. That lets a
read-only agent such as `hybrid-explore`, which denies `execute`, still run graph
queries. Per-tool `permissions` (for example denying `codebase-memory_*`) hide a
tool from the model entirely.

`execute` denial is not a blanket read-only sandbox: MCP servers registered with
`codemode: false` expose native tools independently of Code Mode, and plugin tools
have their own permission actions. When adding native/plugin tools, audit their
mutation capabilities and permission checks; add explicit denies for mutating
actions before exposing them to `hybrid-explore` or `hybrid-review`. This is an
audit requirement, not a blanket native-tool deny already enforced by these
profiles. The global MCP registrations currently use Code Mode; both trial
registrations above select the read-only `scout` profile. Preserve global secret-
file denies: do not add broad agent-level `read` allows to enable discovery.

For hybrid review, the lead supplies a current diff artifact (including untracked
additions), base identifier, changed-file list and verification evidence. Store it
under `~/ai/artifacts/<project>/` with any needed external-directory approval;
refresh it after changes to the reviewed state. The shell-disabled reviewer reads
the artifact and current source directly. Shared discovery findings are navigation
aids, not review conclusions.

An index goes stale on every commit or uncommitted edit, and the `scout` profile
never registers CBM's background watcher, so refresh before trusting structural
results:

```bash
cbm-refresh --check ~/Projects/wd-backend   # exit 1 when a refresh is needed
cbm-refresh ~/Projects/wd-backend           # reindex only if the checkout changed
```

`cbm-refresh` folds the git HEAD and dirty state into a signature and reindexes
(moderate mode by default) only when it differs from the last successful refresh,
so repeated calls on an unchanged checkout are a no-op. Verify a stale index with
the graph's own `check_index_coverage`/`index_status`, then refresh.
