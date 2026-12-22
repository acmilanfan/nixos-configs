# NixOS & Darwin Configurations

> Single source of truth for agent instructions. `CLAUDE.md` imports this file (`@AGENTS.md`) and `GEMINI.md` redirects here, so edit **this** file when the repo changes, not those.

This repository contains Nix-based configurations for various NixOS and macOS machines, managed with Nix Flakes and Home Manager.

## Project Overview

- **Core Technologies:** Nix, NixOS, nix-darwin, Home Manager, Nix Flakes.
- **Architectures:** `x86_64-linux`, `aarch64-darwin`, and `aarch64-linux` (VM).
- **Target Machines:**
  - **NixOS:** `t480-home` (ThinkPad T480), `yogabook-gen10`, `vm-hyprland` (aarch64 Hyprland VM run under UTM on macOS).
  - **macOS:** `mac-work`, `mac-home`.
- **Key Modules:**
  - `nixos/common/`: Shared NixOS system modules, plus custom packages (`pkgs/`) and overlays (`overlays.nix`, `overlays/`).
  - `nixos/configs/`: Opt-in NixOS system modules (music, printing, Wacom, etc.) imported per host.
  - `nixos/home-manager/common/`: Shared Home Manager modules used by **every** host (Linux and macOS). Linux-only modules are added via `lib.optionals (osClass == "nixos")` in its `default.nix`.
  - `nixos/home-manager/configs/`: Opt-in Home Manager modules imported per host.
  - `nixos/<host>/`: Per-host config (`configuration.nix`, `home.nix`, host-specific `configs/` and `home-manager/`). The macOS hosts' Home Manager configs also live here (`nixos/mac-work/`, `nixos/mac-home/`).
  - `darwin/`: nix-darwin system configs (`common.nix` + one file per Mac).
  - `dotfiles/`: Source for configuration files (symlinked/managed via Home Manager).
  - `apps/`: Go tools (`syncmon`, `tg2kobo`), packaged via `nixos/common/pkgs/`.
  - `shell/`: Custom nix-shell / dev-shell flakes (Java, Go/Node, Python, FHS, audio). After bumping nixpkgs, run `shell/update-flakes.sh --sync-only` to copy just the root nixpkgs pin, then commit the locks. Add `--mac-shared` for the five Mac/shared shells. `--check` verifies alignment without writing. The default update also refreshes other inputs. `.#fhs` variants exist on Linux only.
  - `secrets/`: Private git submodule (`acmilanfan/nix-secrets`) containing only `secrets.nix`, `secrets.yaml`, its example and `.sops.yaml`. Keys and the `pass` store are in `acmilanfan/secrets`, cloned outside the flake at `~/configs/secrets` (`~/.password-store` links to its `passwords/`).
  - `docs/`: Design notes and reviews (e.g. NanoWM).

## Where the details are

Read the matching file before changing something in its area. Claude Code and OpenCode load a folder's `AGENTS.md` when they open files there; the `docs/` pages must be opened by hand.

| Area | Read |
|---|---|
| macOS system, Homebrew, kanata, `no-sleep`, Linux builder | `darwin/AGENTS.md` |
| Claude Code, Antigravity, MCP servers, worktree and agent scripts, Nix GitHub tokens | `nixos/home-manager/common/AGENTS.md` |
| OpenCode, its agents, plugins, memory, Telegram bot | `nixos/home-manager/common/opencode/AGENTS.md` |
| Hyprland, Quickshell, screen lock, Yoga Book modes and sleep | `docs/linux-desktop.md` |
| XREAL glasses | `docs/xreal-glasses.md`, `docs/xreal-wake.md` |
| Remote terminal access | `docs/remote-access.md` |
| `vm-hyprland` | `docs/vm-hyprland.md` |

Each nested `AGENTS.md` needs a `CLAUDE.md` next to it containing `@AGENTS.md`: with a `CLAUDE.md` in the root, Claude Code ignores nested `AGENTS.md` files on their own. Keep this root file short; put component details in the files above.

## Deployment Commands

### Private remote terminal access

mac-home, yogabook-gen10 and t480-home opt into Nix-managed Tailscale plus key-only
SSH for gentooway. Setup, local enrollment/public-key exchange, SSH aliases,
tmux attachment, security/awake requirements and rollback: `docs/remote-access.md`.
mac-work and vm-hyprland are unchanged. No router port forwarding is needed.

### NixOS
To apply a configuration on a NixOS machine:
```bash
sudo nixos-rebuild switch --flake .#<hostname>
```

### macOS (nix-darwin)
To apply a configuration on a macOS machine:
```bash
sudo darwin-rebuild switch --flake .#<hostname>
```

The everyday `sup` function on both platforms first runs `prefetch-wd-org-sync`
as the normal user, which fetches the locked private `wd-org-sync` flake input
with the user's sops-managed GitHub token before invoking `sudo`. Root's Nix
does not read the user's `nix.conf`, so a fresh-cache rebuild would otherwise
fail to download that input. Before the wrapper is active on another machine
(or during initial bootstrap), run
`nix flake prefetch github:acmilanfan/wd-org-sync/<locked-rev>` once as the
authenticated user; a fresh machine needs a temporary read-only GitHub token or
an already-authorized SSH checkout first.

### VM image
Build the `vm-hyprland` QEMU image from macOS (uses the nix-darwin Linux builder configured in `darwin/mac-*.nix`):
```bash
nix build .#vm-hyprland-image
```

Helpers, the builder VM and its updates: `darwin/AGENTS.md`.

*Note: evaluation is pure, so no `--impure`. `flake.nix` sets `inputs.self.submodules = true`, so the `secrets/` submodule is part of the flake source. It must be checked out (`git submodule update --init`), and its whole contents are copied into the world-readable `/nix/store` on every evaluation (Nix ignores `export-ignore` there). Keep only encrypted or non-sensitive data there: `flake.nix` refuses to evaluate when `secrets/` holds anything outside its allowlist, but by then the copy exists, so delete the leaked `*-source` paths with `nix-store --delete`.*

## Key Components & Configurations

- **macOS Window Management:** custom `hammerspoon` scripts (`NanoWM` tiling WM in `dotfiles/hammerspoon/nanowm/`, plus vim-navigation and key remapping) and `jankyborders`.
- **macOS Status Bar:** `sketchybar`.
- **Break reminders:** `dotfiles/hammerspoon/breaks/` provides activity-aware eye, stretch, and long breaks via Hammerspoon (Canvas overlays, chooser menu, SketchyBar indicator, NanoWM agent hooks, `hammerspoon://breaks?cmd=...` controls, and state in `~/.hammerspoon/breaks_state.json`). Details and tests: `darwin/AGENTS.md`.
- **Launcher:** `vicinae` on both platforms (`nixos/home-manager/common/vicinae.nix`).
- **Credential scope:** Only the work profile declares work MCP credentials and `github/token`. Personal profiles clear inherited variables for configured work servers. Every profile retains `github/personal_token` for Nix. The encrypted file and its recipients remain shared. Failed Claude MCP removals stay in the private tracking file for retry. Writable agent settings and new backups use atomic, owner-only replacement; drift warnings omit values.
- **Secret Management:** Credentials live in the sops-encrypted `secrets/secrets.yaml` (GPG, `.sops.yaml`). They are decrypted at activation by sops-nix (`nixos/home-manager/common/sops.nix`) into runtime files: `ai-env.sh` (sourced from `.zshenv`), `~/.syncmon.yaml` and the opencode-telegram-bot `.env`. Never interpolate a credential into a Nix string, because that puts it in `/nix/store`. `secrets/secrets.nix` holds only eval-time, non-sensitive values (emails, marketplace names), passed to modules as the `secrets` argument.

## Development Conventions

- **Modularity:** Configuration is split into small single-purpose modules (e.g. `networking.nix`, `fonts.nix`, `services.nix`) under `nixos/common/` and `nixos/home-manager/common/`.
- **Tests:** the Darwin checks evaluate both Macs and run portable OpenCode and shell tests, including worktrees, pin updates, Newsboat and tmux pane focus. Add portable suites to `flake.nix`. Tests that invoke Nix run on the host: `python3 -B -m unittest tests/ci-runner/test_ci_runner.py tests/darwin-startup/test_activation.py tests/darwin-startup/test_gui_logs.py tests/xreal-wake/test_xreal_wake.py` (Python 3.11+) and `node --test nixos/home-manager/common/opencode/tests/{activation-safety,context7,hybrid}.test.mjs`. The Hyprland/Yoga Book suites under `nixos/home-manager/common/scripts/tests/` are run by hand on Linux.
- **Home Manager:** Used for both Linux and macOS user environments. `nixos/common/home-darwin.nix` holds the shared macOS settings and imports `nixos/home-manager/common/`.
- **Package channels:** Home Manager gets both `pkgs` (stable `nixos-26.11`) and `unstable` (`nixos-unstable`) through `extraSpecialArgs`.
- **Pinned sources:** Plugins and packages built from a git checkout (custom vim plugins, tmux plugins, `blueutil-tui`, VimMode.spoon) are `flake = false` inputs in `flake.nix`, not `fetchFromGitHub` with a hand-kept hash. Use them as `src = inputs.<name>`. `pins outdated` lists the ones with new upstream commits, and `pins update [name...]` bumps only those. `awesome-wm-widgets` has its rev in the input URL (a local patch applies only to that commit), so bare `pins update` leaves it alone. Release-tagged packages (`opencode-telegram-bot`, `warpd`) still use versioned fetchers. PyPI tools run through `uvx` (`mcp-jenkins`, `plane-cli`) take their versions from `nixos/home-manager/common/pypi-pins.json`. `pypi-pins` lists them against the latest PyPI release, and `pypi-pins update [name...]` bumps them. `up` is a zsh function, not an alias: it runs `nix flake update "$@"`, and when given no input names (flags such as `--refresh` are fine) it also runs `pypi-pins update`.
- **Dotfile Management:** Files in `dotfiles/` are symlinked to `$HOME` using Home Manager's `home.file` attribute.

## Key Files

- `flake.nix`: Entry point for all configurations, overlays, and the `vm-hyprland-image` package.
- `nixos/common/default.nix`: Shared NixOS system modules.
- `nixos/home-manager/common/default.nix`: Shared Home Manager modules (all hosts).
- `darwin/common.nix`: Shared macOS system modules.
- `darwin/xreal-wake.nix`: mac-home-only lid-closed battery wake for XREAL glasses (`docs/xreal-wake.md`).
- `nixos/common/home-darwin.nix`: Shared Home Manager configuration for macOS.
- `nixos/common/overlays.nix`: Custom package overlay (packages from `nixos/common/pkgs/`).
- `dotfiles/`: Contains raw configuration for tools like `kitty`, `nvim`, `hammerspoon`, `kanata`, etc.
