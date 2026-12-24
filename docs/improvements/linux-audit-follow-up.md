# Linux audit follow-up

Open items from the 2026-12-22 audit (`19d8c07a`), checked against `master`
at `e153c138` on 2026-12-23. Numbers refer to that audit. The Mac/shared fixes
ended at `a321b8bb`. The next 19 commits left the affected Linux desktop and
runner scripts unchanged. The new Yoga Book OTP packaging needs a Linux check.

`HM/` means `nixos/home-manager/common/`; `scripts/` below means `HM/scripts/`
unless another directory is given. Reproductions used disposable fixtures on
macOS. Confirm behavior on Linux before closing items, especially suspend,
display recovery and desktop-session startup.

## Locking and display safety

- [ ] **#3 — Confirm the lock before waking displays.** `scripts/hypr-sleep-prepare`
  gives `hyprlock-session start` 1.5 s. A stale locker can take 2 s to stop,
  and the serialization lock allows 10 s. In the audit fixture the sleep
  guard was released before a replacement locker even launched. Budget
  cleanup, launch and compositor confirmation together. Retry an unconfirmed
  lock on actual resume before enabling displays; keep ordinary DPMS wake
  separate. Test a TERM-resistant process, lock contention and slow startup
  in `scripts/tests/{hyprlock-session,hypr-sleep-helpers}.test.sh`.
- [ ] **#7 — Keep a usable display in strict external mode.** In
  `scripts/hypr-profile`, `grep -q "DP-"` also matches `eDP-1` and `eDP-2`.
  With only internal panels present, the fixture requested disabling both.
  Match supported external outputs exactly and verify one is active before
  disabling the last internal panel. Cover manual selection, cached restore,
  a failed enable and missing cache. Startup restore must never open a chooser.
- [ ] **#9 — Start an automatic locker in Awesome.** `HM/screenlock.nix`
  disables the X11 locker when Hyprland is enabled on the host. The audit
  found both desktops enabled on all three Linux profiles. Check idle and
  pre-suspend locking in an actual Awesome session, and ensure the X11
  locker stays out of Hyprland. Review the same condition for Picom in
  `nixos/common/awesome.nix`.
- [ ] **#14 — Preserve the Yoga Book's closed-lid state on unknown readings.**
  `scripts/yb-mode` and `scripts/hypr-resume-display` can treat a missing
  or malformed lid reading as open. Keep the saved state and panels off
  while the reading is unknown; retry until an explicit open. Test missing,
  unreadable and malformed input followed by a valid reading, plus resume
  on a host without Yoga hardware. See [XREAL glasses](../xreal-glasses.md).

## Desktop controls

- [ ] **#15 — Make shared shortcuts work on the T480 and VM.** The audit
  found `pamixer` and `brightnessctl` there, but no `change-volume`,
  `sync-volume`, `brightness-ctl` or `yb-mode`. Check startup, mute, volume,
  brightness and layout bindings in `dotfiles/hypr/hyprland.lua`, plus the
  `sync-volume` call in `dotfiles/awesome/rc.lua`. Use the generic fallbacks
  in `scripts/hypr-touch-menu` and gate Yoga-only actions. Verify all three hosts.
- [ ] **#16 — Route bar toggles to the running backend.** On the Yoga Book,
  `scripts/hypr-bar-toggle` chooses an installed Quickshell helper even
  after Waybar returns. `hypr-quickshell-shell status` succeeds in both
  states. Test a live shell, an installed but stopped shell, and Waybar alone.
  Keep the saved bottom-bar preference across laptop and dual-screen modes.

## Linux CI and the builder

Runner scripts below are in `nixos/common/ci-runner/scripts/`. Use temporary
directories and fabricated tokens. See [Linux CI runner](../linux-ci-runner.md).

- [ ] **#18 — Serialize Cypress cache initialization.** Two Yoga runner slots
  can concurrently remove and repopulate the same cache via `pre-build.sh`
  and `cypress-cache.sh`. Stage a complete version under a lock. Test two
  cold starts, interrupted publication and a changed source. A valid warm hit
  should skip the recursive permission update.
- [ ] **#19 — Install tokens where the service reads them.**
  `nixos/common/ci-runner/default.nix` passes `runnerEnvFile` to
  `LoadCredential`, while `set-tokens.sh` always writes
  `/etc/weekenduo-ci/runner.env`. Test an override as well as the default,
  including private permissions and replacement in the same directory.
- [ ] **#27 — Make token parsing consistent and portable.** The audit
  reproduced a macOS regex error for `{27,300}` in `prepare.sh` and
  `set-tokens.sh`. Check lengths separately from the character match.
  `prepare.sh` also validates a CR-stripped value but substitutes the
  original. Test CRLF and boundary lengths in
  `tests/ci-runner/test_linux_ci_runner.py` on both platforms. A deployed
  Linux failure has yet to be established.
- [ ] **#20 — Prevent shutdown during a new Linux builder run.** This one
  lives on macOS in `darwin/common.nix` (`linuxBuilderCtl`). A new caller
  can register between the last marker scan and VM shutdown. Serialize
  registration/start and deregistration/stop while allowing concurrent builds.
  Test overlapping runs and stale markers with a stub VM. Leave the separate
  `linux-builder/flake.lock` pin alone.

## Pins, checks and documentation

- [x] **#25 — Sync two Linux shell locks.** `shell/fhs` and `shell/java/pure`
  now match root nixpkgs `1fbe61b5b277`. Check all seven pins with
  `bash shell/update-flakes.sh --check`.
- [ ] **#28 — Add Linux checks.** `flake.nix` currently defines Darwin checks.
  Run the [Linux desktop suites](../linux-desktop.md) on Linux, add a strict
  monitor-profile regression, and wire portable sleep/display fixtures into
  a Linux check. Keep tests that invoke Nix on the host. Evaluate `t480-home`,
  `yogabook-gen10` and `vm-hyprland` and build both Linux-only shells before rollout.
- [ ] **#29 — Reassess the Linux `pnpm-9.15.9` exception.** Darwin no longer
  needs it. Evaluate and build the affected Linux profiles without the
  exception before removing it or documenting a remaining dependency.
- [ ] **#30 — Align sleep timing and docs.** The 3.6 s claim moved to
  [linux-desktop.md](../linux-desktop.md) in `696d80df`. The configured
  timeout and kill allowances in `hypr-sleep-prepare` total 4.0 s. Update
  the documented bound alongside #3. Also check the `builtins.toPath`
  lint warning in `tests/remote-access/eval.nix` when validating Linux hosts.
- [ ] **New since the audit — check the Yoga Book OTP wrapper (`e5c16c10`).**
  `nixos/yogabook-gen10/home-manager/custom.nix` now installs the patched
  extension inside `pass`. Reuse the Darwin `pass-otp-tests` fixtures on
  Linux to verify bare and issuer-prefixed labels and reject an empty label.
