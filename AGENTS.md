# NixOS & Darwin Configurations

`flake.nix` defines `t480-home` and `yogabook-gen10` (x86_64 Linux), `vm-hyprland` (aarch64 Linux on UTM), and `mac-work`/`mac-home` (aarch64 Darwin). Edit the relevant `AGENTS.md`; `CLAUDE.md` imports it and `GEMINI.md` points here.

- `nixos/common/`: Linux modules, `overlays.nix`, `overlays/`, and `pkgs/` (including Go tools from `apps/`). `darwin/common.nix` and `darwin/<host>.nix`: Mac system settings.
- `nixos/home-manager/common/default.nix`: all hosts, with Linux-only imports gated by `osClass`. `nixos/common/home-darwin.nix` adds Mac settings. Both `nixos/` and `nixos/home-manager/` have opt-in `configs/`.
- `nixos/<host>/`: host configuration and `home.nix`, including both Macs. `dotfiles/` holds Home Manager file sources.
- `shell/`: after bumping nixpkgs run `shell/update-flakes.sh --sync-only` and commit the locks. Add `--mac-shared` for just the five Mac/shared shells. `--check` verifies alignment; the default update refreshes other inputs too. `.#fhs` variants are Linux-only.
- `secrets/`: private `acmilanfan/nix-secrets` submodule. Keep keys and `pass` outside the flake in `~/configs/secrets` (`acmilanfan/secrets`; `~/.password-store` links to `passwords/`).

## Where the details are

Read the matching file before changing something in its area. Claude Code and OpenCode load a folder's `AGENTS.md` when they open files there; the `docs/` pages must be opened by hand.

| Area | Read |
|---|---|
| macOS, Homebrew, kanata, `no-sleep`, Linux builder, Hammerspoon breaks | `darwin/AGENTS.md` |
| Claude Code, Antigravity, MCP, worktrees, GitHub tokens | `nixos/home-manager/common/AGENTS.md` |
| Agent scripts and tests | `nixos/home-manager/common/scripts/AGENTS.md` |
| OpenCode, its agents, plugins, memory, Telegram bot | `nixos/home-manager/common/opencode/AGENTS.md` |
| Hyprland, Quickshell, screen lock, Yoga Book modes and sleep | `docs/linux-desktop.md`, `nixos/yogabook-gen10/AGENTS.md` |
| XREAL glasses | `docs/xreal-glasses.md`, `docs/xreal-wake.md` |
| Tailscale and key-only SSH (mac-home, Yoga Book, T480) | `docs/remote-access.md` |
| `vm-hyprland` | `docs/vm-hyprland.md` |

Each nested `AGENTS.md` needs a `CLAUDE.md` next to it containing `@AGENTS.md`: with a `CLAUDE.md` in the root, Claude Code ignores nested `AGENTS.md` files on their own. Keep this root file short; put component details in the files above.

## Deployment Commands

- NixOS: `sudo nixos-rebuild switch --flake .#<hostname>`
- macOS: `sudo darwin-rebuild switch --flake .#<hostname>`
- VM image on macOS: `nix build .#vm-hyprland-image` (builder setup in `darwin/AGENTS.md`).

The everyday `sup` function on both platforms first runs `prefetch-wd-org-sync`
as the normal user, which fetches the locked private `wd-org-sync` flake input
with the user's sops-managed GitHub token before invoking `sudo`. Root's Nix
does not read the user's `nix.conf`, so a fresh-cache rebuild would otherwise
fail to download that input. Before the wrapper is active on another machine
(or during initial bootstrap), run
`nix flake prefetch github:acmilanfan/wd-org-sync/<locked-rev>` once as the
authenticated user; a fresh machine needs a temporary read-only GitHub token or
an already-authorized SSH checkout first.

*Note: evaluation is pure, so no `--impure`. `flake.nix` sets `inputs.self.submodules = true`, so the `secrets/` submodule is part of the flake source. It must be checked out (`git submodule update --init`), and its whole contents are copied into the world-readable `/nix/store` on every evaluation (Nix ignores `export-ignore` there). Keep only encrypted or non-sensitive data there: `flake.nix` refuses to evaluate when `secrets/` holds anything outside its allowlist, but by then the copy exists, so delete the leaked `*-source` paths with `nix-store --delete`.*

## Key Components & Configurations

- **Mac desktop:** NanoWM and break reminders under `dotfiles/hammerspoon/`, plus SketchyBar and JankyBorders.
- **Launcher:** `vicinae` on both platforms (`nixos/home-manager/common/vicinae.nix`).
- **Credential scope:** Only the work profile declares work MCP credentials and `github/token`. Personal profiles clear inherited variables for configured work servers. Every profile retains `github/personal_token` for Nix. The encrypted file and its recipients remain shared. Failed Claude MCP removals stay in the private tracking file for retry. Writable agent settings and new backups use atomic, owner-only replacement; drift warnings omit values.
- **Secret Management:** Credentials live in the sops-encrypted `secrets/secrets.yaml` (GPG, `.sops.yaml`). They are decrypted at activation by sops-nix (`nixos/home-manager/common/sops.nix`) into runtime files: `ai-env.sh` (sourced from `.zshenv`), `~/.syncmon.yaml` and the opencode-telegram-bot `.env`. Never interpolate a credential into a Nix string, because that puts it in `/nix/store`. `secrets/secrets.nix` holds only eval-time, non-sensitive values (emails, marketplace names), passed to modules as the `secrets` argument.

## Development Conventions

- **Modularity:** Configuration is split into small single-purpose modules (e.g. `networking.nix`, `fonts.nix`, `services.nix`) under `nixos/common/` and `nixos/home-manager/common/`.
- **Tests:** the Darwin checks evaluate both Macs and run portable OpenCode, Lua and shell tests, including worktrees, pin updates, Newsboat and tmux pane focus. Add portable suites to `flake.nix`. The standalone Newsboat suite needs GNU coreutils with `mv --exchange` on PATH. Host checks: `python3 -B -m unittest tests/ci-runner/test_ci_runner.py tests/darwin-startup/test_activation.py tests/darwin-startup/test_gui_logs.py tests/darwin-startup/test_preferences.py tests/xreal-wake/test_xreal_wake.py` (Python 3.11+) and `node --test nixos/home-manager/common/opencode/tests/{activation-safety,context7,hybrid}.test.mjs`. The Hyprland/Yoga Book suites under `nixos/home-manager/common/scripts/tests/` are run by hand on Linux.
- **Home Manager:** Used for both Linux and macOS user environments. `nixos/common/home-darwin.nix` holds the shared macOS settings and imports `nixos/home-manager/common/`.
- **Package channels:** Home Manager gets both `pkgs` (stable `nixos-26.11`) and `unstable` (`nixos-unstable`) through `extraSpecialArgs`.
- **Pinned sources:** Plugins and packages built from a git checkout (custom vim plugins, tmux plugins, `blueutil-tui`, VimMode.spoon) are `flake = false` inputs in `flake.nix`, not `fetchFromGitHub` with a hand-kept hash. Use them as `src = inputs.<name>`. `pins outdated` lists the ones with new upstream commits, and `pins update [name...]` bumps only those. `awesome-wm-widgets` has its rev in the input URL (a local patch applies only to that commit), so bare `pins update` leaves it alone. Release-tagged packages (`opencode-telegram-bot`, `warpd`) still use versioned fetchers. PyPI tools run through `uvx` (`mcp-jenkins`, `plane-cli`) take their versions from `nixos/home-manager/common/pypi-pins.json`. `pypi-pins` lists them against the latest PyPI release, and `pypi-pins update [name...]` bumps them. `up` is a zsh function, not an alias: it runs `nix flake update "$@"`, and when given no input names (flags such as `--refresh` are fine) it also runs `pypi-pins update`.
