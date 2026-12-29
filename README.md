# nixos-configs

Nix Flake configurations for the macOS hosts (`mac-home`, `mac-work`) and NixOS
hosts (`yogabook-gen10`, `t480-home`, `vm-hyprland`), managed with nix-darwin,
NixOS, and Home Manager. [`AGENTS.md`](AGENTS.md) is the detailed host, module,
and convention reference.

## Bootstrap and deployment

- Follow [`AGENTS.md`](AGENTS.md#deployment-commands) before the first rebuild:
  check out the private `secrets/` submodule with `git submodule update --init`,
  keep only allowlisted encrypted or non-sensitive files there, and prefetch the locked private
  `wd-org-sync` input before using `sup` on a fresh machine.
- Remote terminal access (Tailscale + key-only SSH) setup, rollout, and
  security requirements: [`docs/remote-access.md`](docs/remote-access.md).
- macOS VM image and Linux builder setup: [`docs/vm-hyprland.md`](docs/vm-hyprland.md).
- Apply with `sudo darwin-rebuild switch --flake .#<hostname>` on macOS or
  `sudo nixos-rebuild switch --flake .#<hostname>` on NixOS.

## Safety and rollback

- Keep credentials in the encrypted `secrets/` submodule and never interpolate
  them into Nix strings; see [`AGENTS.md`](AGENTS.md#key-components--configurations).
- Closed-lid macOS operation and battery implications:
  [`darwin/AGENTS.md`](darwin/AGENTS.md#closed-lid-operation-on-macos).
- Remote access availability, security, and rollback:
  [`docs/remote-access.md`](docs/remote-access.md#availability-security-and-rollback).
- XREAL lid-closed wake on `mac-home`: [`docs/xreal-wake.md`](docs/xreal-wake.md).
- CI runner disable/rollback: [`docs/ci-runner.md`](docs/ci-runner.md#disablerollback),
  [`docs/linux-ci-runner.md`](docs/linux-ci-runner.md#rollback), and
  [`docs/ci-runner-setup.md`](docs/ci-runner-setup.md#10-rollback).
- Configuration rollback: `sudo nixos-rebuild switch --rollback` on NixOS, or
  `sudo darwin-rebuild --rollback` on macOS. Pinned Homebrew definitions are not
  an exact installed-state rollback; see
  [`darwin/AGENTS.md`](darwin/AGENTS.md#homebrew-updates-macos).

## Tests

On macOS, `nix flake check --no-write-lock-file --keep-going`
runs the Darwin checks (add `--no-build` to evaluate without building):

- `darwin-evaluation` — evaluates both Mac configurations without building them.
- `opencode-tests` — OpenCode Node test suites.
- `newsboat-tests` — the configured Newsboat wrapper with real SQLite databases and a disposable reader.
- `pass-otp-tests` — accepts bare and issuer-prefixed accounts and rejects empty labels.
- `script-tests` — stubbed shell suites for macOS-side scripts.

Build one directly with `nix build --no-link --no-write-lock-file .#checks.aarch64-darwin.script-tests`
(replace with `darwin-evaluation` or `opencode-tests`). Focused suites and
conventions are in [`AGENTS.md`](AGENTS.md#development-conventions), with
fixture and platform tests documented beside their modules (for example
[`docs/remote-access.md`](docs/remote-access.md#repository-verification-vs-live-acceptance)).
Run the pins suite with `bash nixos/home-manager/common/scripts/tests/pins.test.sh`.

## Updating pins

- `pins list`, `pins outdated`, and `pins update [name...]` manage plain-source
  (`flake = false`) inputs. Failed remote lookups are reported and summarized
  with a nonzero exit; invalid, non-plain, or empty update sets are refused
  without widening to a broad update.
- `shell/update-flakes.sh --mac-shared` selects the five Mac/shared devshells:
  `--check` verifies them against the root `flake.lock`, and `--sync-only`
  aligns only those locks without refreshing other inputs. Omit `--mac-shared`
  to operate on every shell. Run the sync after updating root nixpkgs.
