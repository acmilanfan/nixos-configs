# Scripts

- `hypr-*`, `hyprlock-*` and `yb-*`: read `docs/linux-desktop.md` first. Their tests run by hand on Linux.
- Agent and worktree scripts (`wt-*`, `pr-watch`, `agent-*`): behaviour is described in `../AGENTS.md`.
- Every script has its suite in `tests/<name>.test.sh`. Add portable suites to `script-tests` in `flake.nix`.
- `writeShellApplication` runs shellcheck at build time.
