# macOS system configuration

Applies to `darwin/`. The rules in the root `AGENTS.md` still hold.

- **Shared Darwin Config:** `darwin/common.nix` contains system-level defaults, Homebrew integration, and the kanata/startup launchd services. The per-Mac files (`darwin/mac-*.nix`) set up the `nix.linux-builder` VM.
- **Keyboard Management:** `kanata` is used heavily for keyboard remapping on both platforms (layouts in `dotfiles/kanata/`). On macOS, Karabiner-Elements is installed only for its VirtualHIDDevice driver, which kanata needs. Its grabber is deliberately disabled in `darwin/common.nix`.
- **Containers:** `colima` is configured for Docker compatibility on macOS, including optimizations for Testcontainers (`nixos/common/home-darwin.nix`).
- **Homebrew:** Homebrew's engine (`homebrew-brew`) and all six taps are `flake = false` inputs pinned in `flake.lock`. `nix-homebrew.inputs.brew-src` follows `homebrew-brew`; `darwin/common.nix` builds `nix-homebrew.package` from that source to avoid stale version metadata from nix-homebrew's internal lockfile. It also supplies the JSON gem pinned by Homebrew's `Gemfile.lock` for bottle attestation verification under Nix Ruby. The engine tracks upstream's default branch so `up` refreshes it alongside the taps: newer formulas may require DSL features absent from nix-homebrew's default release. Both Macs and their Rosetta prefixes use `mutableTaps = false`, with `homebrew.taps` derived from `nix-homebrew.taps`. Declaring `homebrew/homebrew-core` makes the brew wrapper disable the live package API. Activation upgrades packages from the pinned definitions without updating taps. Third-party trust is declared via `nix-homebrew.trust` and mirrored into the Brewfile's tap entries so Bundle cleanup preserves it.

## Linux builder and VM image

`create-utm-vm-hyprland` builds it and creates the UTM VM; `VM_HYPRLAND_HOST=<ip> sup-vm-hyprland` deploys to a running one. The linux-builder is loaded stopped, because it holds its whole `memorySize` while running. Both scripts start it for their build and stop it afterwards; otherwise use `linux-builder start|stop|status|run <cmd>`. The builder VM's nixpkgs is pinned in `linux-builder/flake.nix` (with `linux-builder/flake.lock`), so `up` and `sup` leave the VM alone. Start the builder (`linux-builder start`), run `linux-builder-update` to move that pin and prebuild the installer, then `sup` to install it. Stop the builder afterwards (`linux-builder stop`): it releases its memory and the next start uses the new image. Setup on another Mac, the remaining manual steps (disk resize, boot partition, linux-builder recovery) and why the VM's display/cursor config looks the way it does: `docs/vm-hyprland.md`.

## Closed-lid operation on macOS

Both `mac-home` and `mac-work` include `no-sleep` from `darwin/common.nix`.
After applying the configuration on each Mac, use:

```bash
no-sleep on      # Keep running with the lid closed, on battery or AC
no-sleep status  # Show the system-wide sleep-disable setting (also the default command)
no-sleep off     # Allow normal macOS sleep behavior again
no-sleep toggle  # Switch between the two modes
```

SketchyBar has a clickable laptop icon next to the caffeine indicator: dim means
off, highlighted with `LID` means on, and `LID ?` means the setting could not be read.
Hammerspoon also toggles it with **Cmd+Alt+Shift+N**, **Alt+, → s → n**, or the
closed-lid entry in the keybind menu (**Alt+/** / SketchyBar's help button).
It is also searchable in the commands menu (**Alt+P**).
GUI toggles refresh the bar immediately; terminal changes appear within 30 seconds.
The indicator reads macOS's actual setting, including after boot or reload.

`on`, `off`, and `toggle` use a passwordless sudo rule restricted to those exact
subcommands of the root-owned helper, for the Mac's primary user. Installing that
rule still requires a normal authenticated Darwin rebuild.
The command uses `pmset -a disablesleep`,
so the choice persists across reboots and rebuilds. Enable it before closing the
lid for background tasks or external-display use on battery; disable it when done.
Display idle timers remain in effect. The existing Hammerspoon caffeine toggle
controls display idle sleep separately and does not provide closed-lid mode.

## Homebrew updates (macOS)

From the repository root, update the desired tap inputs and apply them:

```bash
nix flake update homebrew-brew homebrew-core homebrew-cask homebrew-formulae homebrew-autoraise homebrew-k06a homebrew-omlx
sup
```

For official packages only, use `nix flake update homebrew-brew homebrew-core homebrew-cask`. For oMLX only, use `nix flake update homebrew-omlx`. `pins update <input-name...>` also works; bare `pins update` now updates the Homebrew engine and taps as well as the other plain-source inputs. Bare `up` updates all flake inputs and the PyPI pins; `sup` applies them. Review the `flake.lock` diff to see what changed. Update `nix-homebrew` separately for changes to the installation manager. Use Nix input updates rather than `brew update` for these immutable sources.

**First activation on each existing Mac:** nix-homebrew refuses to overwrite a mutable `Library/Taps` directory. Before the first `sup`, move any existing directories aside (the backups contain tap definitions, not installed packages):

```bash
for taps in /opt/homebrew/Library/Taps /usr/local/Homebrew/Library/Taps; do
  if [ -d "$taps" ] && [ ! -L "$taps" ]; then
    sudo mv "$taps" "$taps.before-nix-$(date +%Y%m%d-%H%M%S)"
  fi
done
sup
```

This is a one-time migration; subsequent rebuilds manage the tap symlinks. The backups can be removed after a successful activation.

Pinned definitions are not exact installed-state rollback: Homebrew does not automatically downgrade packages when reverting the lockfile, and self-updating apps, moving download URLs, and formula-specific dependency installers can still drift.

## Break reminders

`dotfiles/hammerspoon/breaks/` is a Hammerspoon 1.x Lua module: pure `scheduler.lua` policy, `init.lua` adapter/sensors/persistence/controls, `ui.lua` Canvas overlays/chooser/SketchyBar trigger, and `config.lua` defaults (20 s eye every 20 min, 60 s stretch every 45 min, 5 min long every 90 min of exposure). Exposure counts while availability is known and available, not paused, no break active, and input idle is under 120 s or a call/manual Presenting/foreground display-sleep assertion explains idle; protected fullscreen alone only defers prompts. Known away `>=30 s` resets eye+stretch and `>=5 min` resets all; clean untainted idle `>=5 min` credits all on input return; call/Presenting/fullscreen/passive/active-break periods taint idle, and failed idle reads, Pause, unknown availability or reload invalidate it. Delay sources: camera use or configured call apps, protected fullscreen (native, NanoWM tag/fullscreen cache when AX is safe), 60 s response grace on NanoWM agent `needs-input`/`done` via `agents.onStateChange`, typing lull `<8 s`, manual Presenting (4 h), Pause, Snooze; missed reminders merge into one pending break. Runtime state and persisted Pause/Snooze/Presenting live in `~/.hammerspoon/breaks_state.json`; the observe override is session-only. SketchyBar `breaks` item opens the chooser; URLs are `hammerspoon://breaks?cmd=menu|status|start&type=eye|stretch|long|postpone|rested|presenting&on=1|0|pause|resume|observe&on=1|0`. Tests are `hs -c` loadfile suites in `dotfiles/hammerspoon/tests/breaks-{scheduler,ui,adapter}-test.lua` and `nanowm-agents-hook-test.lua`, with shared fixtures at `dotfiles/hammerspoon/tests/fixtures/breaks-scheduler-cases.json`; Hammerspoon 2 requires a JS rewrite (no Lua compatibility).
