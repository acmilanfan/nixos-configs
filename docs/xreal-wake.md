# Lid-closed XREAL battery wake on mac-home

`mac-home` wakes from lid-closed sleep on battery when XREAL One-series
glasses (USB vendor `0x3318`) are plugged into USB-C, lights the glasses
display while leaving the internal panel off, and sleeps again after unplug.
This is intentionally **mac-home only**; `mac-work` does not load the module
and does not enable Screen Sharing.

The implementation is in `darwin/xreal-wake.nix`, with helper sources under
`darwin/xreal-wake/` and the watcher in `darwin/scripts/xreal-wake-probe.sh`.
System-level sops settings shared with the CI runner live in
`darwin/system-sops.nix`.

## Why Screen Sharing is involved

On battery with the lid closed, XREAL attach only dark-wakes macOS. `powerd`'s
`canSustainFullWake` requires AC power, an open lid, or an assertion carrying
`AppliesOnLidClose`. `pmset`'s `SleepDisabled=1` alone does not satisfy that
gate, and unauthenticated connections to port 5900 do not create the needed
assertion.

An authenticated local Screen Sharing session as the hidden `xrealwake`
account makes `screensharingd` declare user activity with
`AppliesOnLidClose` (`UserIsActive "Remote user active"`). The watcher also
uses two root helpers while bringing the session up:

- `xreal-pm wake` sets the RootDomain clamshell bit and ticks activity.
- `xreal-hid-tickle` sends one F19 key through Karabiner's virtual keyboard.

That Screen Sharing login also creates a separate `xrealwake` GUI login
session. Its existence is independent of the TCP connection: after the client
disconnects and `screensharingd` exits, the GUI session remains logged in and
macOS continues to report `xrealwake` as the console user (even while the
primary user's physical session still owns the display). The primary user's
`sharingd` then logs `currentConsoleUser NO` and stops Handoff/Universal
Control advertising over BLE. The watcher therefore logs out only the dedicated
`xrealwake` GUI session with `launchctl bootout gui/<uid>` and waits for its
GUI login domain to disappear. On macOS 27 that off-console logout can still
leave `State:/Users/ConsoleUser` and `/dev/console` ownership pointing at the
hidden account even after the GUI domain and session are gone. `configd`
write-protects `State:/Users/ConsoleUser`; only entitled loginwindow/logind
code may update it, so the root watcher has no legitimate in-place repair and
does not try to restart `configd` or write the key from a helper. Instead it
detects stale ownership, logs that a reboot is required, and fails cleanup;
a reboot clears both. This cleanup runs on detach, failed-attach rollback,
daemon exit, and at startup before any attachment or saved-state recovery so
a stale session from a crash or older/manual probe is cleared first. Cleanup
failure blocks new attachment until it succeeds. Power restoration is tracked
independently: the watcher verifies RootDomain release and pmset restore, then
clears the saved state even while GUI cleanup is still pending, so retries only
repeat unfinished power work and never overwrite a later `no-sleep` change.

The watcher only runs this privileged path while the lid is closed with XREAL
attached. Opening the lid during a hold tears it down (restores power state and
logs out the hidden GUI session, does not force sleep). Closing the lid with
XREAL already attached starts it. AC vs battery is deliberately not inspected:
like the verified probe, the sequence also runs on AC while the lid is closed;
battery-only operation is the target requirement. While the hidden Screen
Sharing session is active, Handoff/Universal Control advertising for the
primary user can be suspended because macOS reports `xrealwake` as the console
user; detachment logs it out. If the macOS 27 off-console logout leaves the
write-protected console user stale, the watcher fails closed and logs that a
reboot is required instead of declaring restoration complete.

Attach sequence:

1. Verify prerequisites before touching power state: sops password file,
   packaged helpers, and the loaded Apple Screen Sharing launchd job.
2. Save the current `SleepDisabled` value to `/var/db/xreal-wake.state`
   (atomically, verified) and set `pmset -a disablesleep 1`. A fresh Mac whose
   `pmset -g` output omits `SleepDisabled` is treated as `0`, matching
   `no-sleep`. The watcher retains the verified original in memory until
   restoration completes. If the file disappears, it stops the client and
   cleans up the GUI session, then either saves the original again before
   reacquiring the hold or restores power from memory. It refuses to overwrite
   an invalid, conflicting or symlinked state file.
3. Run `xreal-pm wake` and `xreal-hid-tickle`.
4. Start an authenticated localhost Screen Sharing hold as `xrealwake`
   (`xreal-wake-auth`), reading the password from
   `/run/secrets/xrealwake/password`. After receiving the RFB banner but before
   sending any credential, the root helper verifies via `lsof` and `ps` that
   the uniquely identified connected peer process runs as UID 0 with Apple's
   `/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd`
   executable; any mismatch or missing OS inspection fails closed. It then
   writes a root-only `ready` marker only after authentication and a complete
   validated RFB ServerInit succeed. The hold lasts until the watcher stops it,
   the parent exits, or the connection closes.

While attached, the watcher verifies the authenticated hold is still ready and
alive. A lost/rejected hold is retried with bounded backoff using the saved
state; the retry budget resets only after a stable hold interval or a debounced
detach. A single missing USB poll does not reset it, so a service
that repeatedly accepts then drops sessions still ends in restoration and
suppression until XREAL unplugs or the lid opens. Missing prerequisites
(password, packaged helpers, loaded Screen Sharing service) are distinguished
from authentication failures: they retry with capped backoff without consuming
the authentication failure budget, so late startup provisioning still attaches.
If prerequisites vanish during recovery of an existing hold, they are retried
for a bounded grace period (30 s by default); after that the saved power state
is restored while prerequisite checks and later attachment attempts continue
without suppression.
Failed recovery rollback releases RootDomain before clearing reused state.
If rollback restores power before unplug, the watcher retains the original
for one sleep decision after debounced detach and successful GUI cleanup.
It checks the current power setting, lid, USB and displays again without
repeating the power restoration. A failed USB check inhibits forced sleep.
Pending restoration while XREAL/lid are active waits for the attach
retry deadline instead of releasing power early.

Detach (one debounced loss of "XREAL attached and lid closed", normally four
0.5 s polls):

1. Stop the Screen Sharing hold client.
2. Wait up to 25 seconds for `screensharingd` to exit and release its
   assertion (normally about 15 seconds). If XREAL/lid becomes active again
   during this wait, the watcher reacquires the hold directly without
   releasing RootDomain or restoring sleep eligibility.
3. Log out the dedicated `xrealwake` GUI session with
   `launchctl bootout gui/598` (the UID comes from the module's validated
   account) and wait for its GUI login domain to disappear. Check that both
   `/dev/console` ownership and `State:/Users/ConsoleUser` no longer report
   UID 598. If macOS left either stale, log an explicit `console ownership is
   still stale ... reboot is required` error, fail cleanup, and block every
   reattachment path until cleanup succeeds; the watcher cannot write the
   protected dynamic-store key. Clear the stale state with a reboot rather than
   restarting `configd` or writing the key from an unentitled helper. A failed
   or timed-out GUI logout also keeps cleanup pending and is retried rather
   than reporting successful detach.
4. Run `xreal-pm release` and restore the saved `SleepDisabled` value,
   verifying both. If either step fails, keep `/var/db/xreal-wake.state` and
   retry only the unfinished step with backoff; restoration is not abandoned.
   Once both are verified, clear the saved state even if GUI cleanup is still
   pending, so later cleanup retries cannot reapply pmset or undo a later
   `no-sleep` change. A pending restore reconciles current state: it can
   reacquire the hold instead of releasing power only after GUI cleanup has
   succeeded; if cleanup failed, it restores power once and stays blocked until
   cleanup succeeds. After a successful restoration it runs the normal
   lid/external-display/sleep decision.
5. If the saved value was 0, the lid is closed, no external display remains,
   and the glasses did not reappear, run `pmset sleepnow`. This decision runs
   only after GUI cleanup succeeds (even when power restoration finished
   earlier) and rechecks current `SleepDisabled` first, so a later user change
   to 1 is respected. If `SleepDisabled` was already 1 (`no-sleep on`), that
   setting is preserved and the watcher does not force sleep. Changes to
   `no-sleep` made while the glasses are attached are replaced by the
   attach-time saved value on restore.

A daemon restart with a saved state file runs GUI session cleanup before
reconciling or reusing that state. If cleanup succeeds, a valid saved value can
be reused for recovery when XREAL+lid are active or restored after the debounce
window. If cleanup fails, startup restores power once, clears the saved value
once power restoration is verified, and blocks reattachment until cleanup
succeeds. When idle with no saved state, startup clears any stale `xrealwake`
GUI session left by a previous crash or manual probe and logs a reboot-required
error if console ownership is still stale. A corrupt state file is preserved
for diagnosis and refuses new holds instead of recording a temporary `1` as the
original value.

## Nix-managed pieces on mac-home

`darwin/mac-home.nix` imports `darwin/xreal-wake.nix`, which provides:

- **Hidden account:** `xrealwake`, UID 598, GID 20 (`staff`), home
  `/Users/xrealwake`, shell `/bin/bash`, non-admin and hidden. Activation
  verifies that UID 598 belongs only to `xrealwake`, the account's UID/GID/home/
  shell match, and it is not in `admin` before changing access or credentials.
- **Sops secret:** `xrealwake/password` in `secrets/secrets.yaml`, rendered
  root-only at `/run/secrets/xrealwake/password`. The plaintext is never in
  Nix and is fed to `dscl . -passwd` through a pseudo-terminal by
  `darwin/xreal-wake/set_password.py`, never as a process argument.
  (`sysadminctl -resetPasswordFor` refuses non-Secure-Token accounts such as
  this one.)
- **Screen Sharing ACL:** ensures `com.apple.access_screensharing` exists and
  includes both `gentooway` and `xrealwake`.
- **Screen Sharing service:** runs `launchctl enable
  system/com.apple.screensharing` and bootstraps
  `/System/Library/LaunchDaemons/com.apple.screensharing.plist` if it is not
  loaded. The password is provisioned and account identity verified before the
  account is added to the ACL or Screen Sharing is enabled. Before sending
  credentials, the watcher checks `launchctl print
  system/com.apple.screensharing` shows Apple's `screensharingd` program and
  `vnc-server` listener, and the auth helper re-verifies the actual connected
  TCP peer's executable path and UID; it fails closed rather than trusting an
  unverified localhost listener.
- **Root LaunchDaemon:** `local.xreal-wake` runs
  `/nix/store/...-xreal-wake-probe/bin/xreal-wake-probe` at load with
  `KeepAlive`, logging to root-only `/var/log/xreal-wake.log` (watcher) and
  `/var/log/xreal-wake.err.log` (launchd stderr, `Umask=077`). Activation
  creates or tightens both log files to mode 0600; existing logs are
  reconciled on upgrade, and the watcher limits/trims growing logs.
- **Packaged helpers:** `xreal-pm` (C, IOKit), `xreal-hid-tickle` (C++,
  Karabiner-DriverKit-VirtualHIDDevice v6.8.0 headers), `xreal-wake-auth`
  (Python RFB 003.889 type-30 client), and the activation password helper.
- **One-time migration:** pre-activation detects and removes the throwaway
  `local.xreal-wake-probe` daemon, `/usr/local/libexec/xreal-*` files,
  `/var/db/xreal-wake-probe/password`, and its test state, restoring
  `SleepDisabled` with the immutable Nix-built `xreal-pm` if old state remains.
  It skips entirely after migration is complete.

`local.xreal-wake` is only loaded on `mac-home`. `darwin/common.nix` and
`darwin/mac-work.nix` do not mention it.

### Screen Sharing network exposure

Enabling Apple's Screen Sharing service is a host-wide RFB/VNC listener on TCP
port 5900 (and Bonjour `rfb` advertising), not a localhost-only socket. The
`com.apple.access_screensharing` group limits which accounts may authenticate
(it includes `gentooway` and the hidden `xrealwake` account); it does not
restrict listening interfaces. Existing system firewall settings and network
reachability still apply. The watcher uses it over loopback only, but the
service remains available according to macOS's normal sharing policy.

## Deploy and verify

Normal Git-backed flake evaluation only sees tracked files. Add the new files
to Git's index (or commit them) before rebuilding; the secrets submodule also
needs its `xrealwake/password` change committed/published for remote builds.

On `mac-home`:

```sh
sup
```

Then verify the managed pieces:

```sh
launchctl print system/local.xreal-wake | grep -E 'state =|program ='
launchctl print system/com.apple.screensharing | grep -E 'state =|path ='
dscl . -read /Groups/com.apple.access_screensharing GroupMembership
pmset -g | grep SleepDisabled
```

If a pre-existing macOS 27 stale console user is present, the watcher logs
`console ownership is still stale` and blocks new holds; reboot `mac-home`
after the rebuild to clear it.

Battery/lid test (no AC, no USB-PD, no adapter):

1. Close the lid on battery and wait for sleep.
2. Plug the XREAL One Pro into USB-C. Within a few seconds the glasses
   display should light; the internal panel should stay off.
3. Unplug the glasses. After `screensharingd` exits (~15 s), `SleepDisabled`
   returns to 0. If GUI logout clears console ownership, the Mac sleeps because
   the lid is closed and no external display remains. If macOS 27 leaves console
   ownership stale, the watcher logs that a reboot is required, does not force
   sleep, and blocks new holds until the reboot clears it.
4. Check `/var/log/xreal-wake.log` for `ATTACH:`, `SCREENSHARING:`, `DETACH:`,
   and `RESTORE:` entries. `pmset -g log` should show the full wake and
   `Display is turned on` during attach.
5. Optional transition checks: open the lid during a hold (hold should be
   released, no forced sleep), replug during the `screensharingd` teardown wait
   (hold should be reacquired), and `no-sleep on` before attach (should remain
   on after detach).

Useful troubleshooting checks:

```sh
sudo tail -n 50 /var/log/xreal-wake.log
pmset -g assertions | grep -E 'screensharingd|UserIsActive'
pmset -g log | grep -E 'EvaluateClamshell|Display is turned on|Created UserIsActive' | tail -20
stat -f '%Su %u' /dev/console
scutil <<< 'show State:/Users/ConsoleUser'
sudo launchctl print gui/598 2>&1 | head -5
```

A stopped `screensharingd` does not prove the hidden GUI session is gone: check
that `xrealwake` is absent from `who` and `last xrealwake` does not say still
logged in, that `sudo launchctl print gui/598` reports an explicit missing
domain (`Could not find domain` / exit 112, or `Domain does not support
specified action` / exit 125 for an existing account with no GUI login domain),
and that both `/dev/console` ownership and the top-level `UID` in `scutil show
State:/Users/ConsoleUser` are the primary user, not 598. An unprivileged
`Operation not permitted` from `launchctl print` does not establish absence;
the watcher treats that as unknown and keeps cleanup pending. The watcher logs
`SESSION: logged out xrealwake GUI session; console ownership released` after a
successful cleanup. If the GUI domain is gone but either source still reports
UID 598, it logs `ERROR: xrealwake GUI session is absent but console ownership
is still stale ... reboot is required to clear it`, keeps cleanup pending, and
blocks new holds even when XREAL is replugged; power restoration is still
verified once, but cleanup retries never repeat it after the saved state is
cleared. Reboot `mac-home` to restore the primary user's console state. Do not
rewrite `State:/Users/ConsoleUser` from an unentitled helper or restart
`configd`.

## Rollback

Removing the module does not undo the host-wide Screen Sharing enablement or
delete the account:

1. Remove `./xreal-wake.nix` from the imports in `darwin/mac-home.nix` and
   rebuild so `local.xreal-wake` is unloaded. If the hidden Screen Sharing
   session is still logged in, clear it with
   `sudo launchctl bootout gui/598`.
2. To disable Screen Sharing (if it was not enabled before):

   ```sh
   sudo launchctl disable system/com.apple.screensharing
   sudo launchctl bootout system/com.apple.screensharing 2>/dev/null || true
   ```

3. Remove the dedicated account from the ACL:

   ```sh
   sudo dseditgroup -o edit -d xrealwake -t user com.apple.access_screensharing
   ```

4. Remove the account only after confirming you no longer need it. nix-darwin
   only deletes an account when its name remains in `users.knownUsers` while
   its `users.users` declaration is removed; removing the whole module leaves
   the account unmanaged. Manual removal after verification:

   ```sh
   sudo dscl . -delete /Users/xrealwake
   # Confirm the home directory is exactly /Users/xrealwake before deleting:
   ls -ld /Users/xrealwake
   sudo rm -rf /Users/xrealwake
   ```

The sops secret `xrealwake/password` can then be removed from the secrets
submodule. If Screen Sharing should return to its previous access list, review
`dscl . -read /Groups/com.apple.access_screensharing GroupMembership` and adjust
members individually.
