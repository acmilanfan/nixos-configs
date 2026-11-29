# Linux desktop review: open issues

Review of 2026-11-25, done from a Mac: every item below comes from reading the
code and evaluating the config, none was reproduced on a Linux machine. Anchors
were rechecked against the code on the same day. Already fixed from the same
review: vm-hyprland evaluation (`f9a34e6`), howdy as `required` on every PAM
service (`6c4021e`), hyprlock inheriting the start lock (`ad2c380`).

> **Status (2026-11-29):** the nine main issues below are fixed and committed
> (`5e82e54`, `d9eadf1`, `30b0402`, `259186d`, `5f3fe80`, `0782f7a`,
> `35e98b8`). The on-device item 8 check is complete: transform 0 and 90°
> drags follow the finger. It also showed that Hyprland overrides the top
> panel's udev 180° matrix with its identity touchdevice transform, so the
> daemon's top inversion was removed. The hardcoded UID, stale sshd comment,
> cross-host brightness commands, SSH-aware idle suspend, and broad hidraw
> access are also fixed. The CI/docker trust boundary and a full SSH sleep
> inhibitor are deferred (see below).

Most severe first. Each item: where, what goes wrong, a fix to start from.
`scripts/…` means `nixos/home-manager/common/scripts/…`; `hyprland.nix` is
`nixos/home-manager/common/hyprland.nix`.

## Services and session

### 1. Fallback Waybar dies with the quickshell unit

- **Where:** `nixos/yogabook-gen10/home-manager/custom.nix` (`quickshell-shell`,
  `ExecStopPost = hypr-waybar-toggle on`); `nixos/home-manager/common/scripts/hypr-waybar-toggle`.
- **What:** after `ExecStopPost` finishes, systemd kills everything left in the
  unit's cgroup (`KillMode=control-group`). The Waybars `hypr-waybar-toggle on`
  starts with `nohup … &` are in that cgroup, so stopping or crashing the shell
  leaves no bar at all.
- **Also:** `hypr-waybar-toggle on` itself runs `pkill` on quickshell, which
  fires the same `ExecStopPost` concurrently, and its `kill_waybar` can kill the
  bars the user just started.
- **Fix:** start the bars outside the unit (`systemd-run --user --scope`, or
  `hyprctl dispatch exec`), or make Waybar its own unit with `Conflicts=` on
  `quickshell-shell`.

### 2. Bottom Waybar started by yb-mode has the daemon's PATH

- **Where:** `nixos/yogabook-gen10/home-manager/yb-touchpad.nix` (`ybModePath`,
  `Environment = PATH=…`); `scripts/yb-mode` (`show_bottom_bar`).
- **What:** the service PATH holds only bash, coreutils, hyprland, jq, procps,
  swaybg, systemd, waybar, wvkbd and yb-touchpad. The Waybar it spawns inherits
  it, so its custom modules and click actions fail with "command not found"
  (`hypr-kanata-status`, `hypr-layout-status`, `hypr-power-watts`, `hypr-timer`,
  `hypr-ai-agents`, `hypr-idle-inhibit`, `hypr-touch-menu`, `wlogout`,
  `pavucontrol`) whenever quickshell isn't running.
- **Also:** that Waybar, swaybg, wvkbd and the pad window all live in yb-mode's
  cgroup, so a restart of yb-mode (e.g. a Home Manager switch) kills them.
- **Fix:** append `/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin`
  to the PATH, and spawn long-lived children via `systemd-run --user` or
  `hyprctl dispatch exec`.

### 3. hyprlock-absence / hyprlock-proximity unit definitions

- **Where:** `nixos/home-manager/common/hyprland.nix` (`hyprlock-proximity`,
  `hyprlock-absence`); `scripts/hyprlock-absence` (the "No proximity sensors
  found" `exit 0`).
- **What:**
  - Without the sensors (t480-home, vm-hyprland) hyprlock-absence exits 0, but
    `Restart=always` with no `RestartSec` restarts it until the start limit,
    so it sits in `failed` every login. hyprlock-proximity has no such check
    and polls `hyprctl` every 0.5 s forever on those hosts.
  - Neither has `PartOf=graphical-session.target`. After logout and login they
    keep running with the old `HYPRLAND_INSTANCE_SIGNATURE`, `hyprctl locked`
    never returns true, and presence wake and absence lock silently stop.
- **Fix:** add `PartOf`, use `ConditionPathExists=` on the sensor paths (or
  `Restart=on-failure`), and exit early in proximity too.

### 4. Auto-rotation stops for good when monitor-sensor exits

- **Where:** `scripts/hypr-iio-rotate` (`monitor-sensor | while …`);
  `hyprland.nix` (`hypr-iio-rotate`, `Restart = "on-failure"`).
- **What:** if `monitor-sensor` exits (e.g. iio-sensor-proxy restarts), the
  pipeline returns the loop's status, 0, so `on-failure` never restarts it.
- **Fix:** `Restart=always` with `RestartSec=2`, or `exit 1` after the loop.

### 5. No wallpaper is ever set

- **Where:** `dotfiles/hypr/hyprland.lua` (`swww init`, `swww img …`);
  `hyprland.nix` installs `awww`.
- **What:** `awww` ships only `awww`/`awww-daemon` (`swww` is just a nixpkgs
  alias), and `init` was removed upstream.
- **Fix:** start `awww-daemon` and use `awww img …`.

### 6. yb-mode applies each mode twice, concurrently

- **Where:** `scripts/yb-mode` (`set_mode`, and the daemon loop comparing
  `previous_mode`).
- **What:** `set_mode` (SUPER+M) applies the mode itself; within 0.5 s the
  daemon sees the new mode and applies it again, possibly while the first is
  still running. wvkbd and the pad are torn down and restarted twice, and the
  two `start_wvkbd` runs race on `wvkbd.pid` and on focus.
- **Fix:** have `set_mode` only write the override and let the daemon apply
  it, or serialise applies with a lock.

## yb-touchpad (`apps/yb-touchpad`)

### 7. Long-press drag can pick a window on another workspace (code confirmed)

- **Where:** `src/ipc.rs` (`parse_clients`), `src/watch.rs` (`pick_target`).
- **What:** `parse_clients` drops `workspace`/`hidden`, and `pick_target`
  takes the last client whose rectangle contains the point, across all
  workspaces. In laptop mode all workspaces sit on eDP-1, so this is common:
  the drag then resizes or floats the active window based on another window.
- **Fix:** filter by the monitor's `activeWorkspace.id` and `!hidden`, or use
  `hyprctl activewindow -j`.

### 8. Rotation and the top panel's calibration are ignored (fixed; on-device check 2026-11-29)

- **Where:** `src/coord.rs` (`device_to_screen`), `src/ipc.rs` (monitor size),
  `src/watch.rs` (raw evdev reads); `nixos/yogabook-gen10/configs/env.nix`
  (`LIBINPUT_CALIBRATION_MATRIX="-1 0 1 0 -1 1 0 0 1"` on the top touchscreen).
- **What:** raw coordinates map linearly onto the unrotated monitor size, but
  hypr-iio-rotate applies transforms 1–3 to both panels, so taps, edge swipes
  and pad hit-tests land in the wrong place when rotated. The review originally
  assumed the top panel's 180° calibration also had to be applied.
- **Fix:** read the monitor `transform` and apply the wlroots rotation before
  `device_to_screen`. Do **not** apply the top panel's udev 180° matrix:
  Hyprland's identity touchdevice transform overrides it.
- **On-device result (2026-11-29):** with the top inversion removed,
  three-finger drags followed the finger at transform 0 and 90°; the
  output-transform dimensions and mapping were correct.

### 9. A re-plugged touchscreen can be missed for good

- **Where:** `src/watch.rs` (device scan and inotify setup), `src/devscan.rs`.
- **What:** the inotify watch is added after the scan, so a node that appears
  in between is never seen; and on CREATE the node is still root-only until
  udev's chmod (an ATTRIB event), so `open` fails with EACCES and the error is
  swallowed. After a USB re-enumeration (e.g. resume) gestures stay dead while
  the unit looks healthy.
- **Fix:** watch before scanning, add ATTRIB to the mask, rescan periodically.

## Follow-up fixes (2026-11-29)

- **Top-screen-only pad:** with eDP-2 disabled, the pad window could be
  pinned to eDP-1 using stale eDP-2 geometry. `yb-touchpad window` now refuses
  to create a pad without eDP-2, and `yb-mode` closes a stale pad when eDP-2
  disappears. Verified live with eDP-2 disabled.

## Smaller

- **Suspend during remote sessions (fixed 2026-11-29):** the 30-minute hypridle
  suspend now runs `hypr-suspend-if-no-ssh`, which skips while an SSH
  connection to port 22 is established; `docs/remote-access.md` documents it.
  Lid-close and explicit suspend are unchanged.
- **Yoga Book commands on every host (fixed 2026-11-29):** the hypridle
  listeners now guard `set-sync-brightness` / `restore-sync-brightness` with
  `command -v`, so they no-op on t480 and vm-hyprland.
- **Hardcoded UID (fixed 2026-11-29):** `dotfiles/hypr/hyprland.lua` now links
  `$XDG_RUNTIME_DIR/ssh-agent` instead of `/run/user/1000/ssh-agent`.
- **Stale comment (fixed 2026-11-29):** `nixos/vm-hyprland/configs/ssh.nix` now
  notes that the real hosts also run key-only sshd for remote access.
- **CI runner and docker (deferred):** the `weekenduo-ci` shell-executor user is
  in the `docker` group (`nixos/common/ci-runner/default.nix`), so any CI job is
  effectively root on yogabook. Fine while only trusted pipelines run there.
  The longer-term options are rootless Docker or a restricted Docker socket
  proxy; decide when the runner trust model is revisited.
- **Full SSH sleep inhibitor (deferred):** `hypr-suspend-if-no-ssh` only skips
  the 30-minute hypridle suspend. Lid-close and explicit suspend can still
  sleep the host during an SSH session. A persistent
  `systemd-inhibit --what=sleep --mode=block` service while port 22 has
  established sessions is the next step; it needs a defined owner, process
  lifetime, and shutdown/restart behavior.
- **hidraw access (fixed 2026-11-29):** the broad hidraw rule was removed; only
  the Vial-specific rule remains. FIDO still gets `uaccess` from systemd's
  `70-uaccess.rules`.

## shellcheck status

`shellcheck -S warning` is clean for the Linux-only bash scripts as of
2026-11-29: the SC2034 unused variables, SC2155 declarations, and the SC2207
array split were fixed. `scripts/kb-taps` is zsh, so shellcheck still skips it
with SC1071.
