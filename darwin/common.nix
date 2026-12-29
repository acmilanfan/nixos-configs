{
  pkgs,
  lib,
  inputs,
  unstable,
  config,
  ...
}:

let
  user = config.system.primaryUser;

  # Unlike caffeinate's idle-sleep assertions, disablesleep also prevents
  # lid-close sleep on battery. This is a persistent, system-wide toggle;
  # activation must leave its value alone so rebuilds preserve the choice.
  noSleep = pkgs.writeShellScriptBin "no-sleep" ''
    set -euo pipefail

    sleep_disabled() {
      local settings key value rest
      settings=$(/usr/bin/pmset -g) || return
      while read -r key value rest; do
        if [ "$key" = "SleepDisabled" ]; then
          echo "$value"
          return
        fi
      done <<< "$settings"
      # macOS omits SleepDisabled until it has been explicitly set.
      echo 0
    }

    if [ "$#" -gt 1 ]; then
      echo "usage: no-sleep [on|off|toggle|status|state]" >&2
      exit 2
    fi

    case "''${1:-status}" in
      on|off|toggle)
        # GUI callers have no terminal for authentication. The sudo rule
        # below permits only these fixed subcommands through this root-owned
        # path, never arbitrary pmset arguments.
        if [ "$EUID" -ne 0 ]; then
          exec /usr/bin/sudo -n /run/current-system/sw/bin/no-sleep "$1"
        fi
        desired=0
        case "$1" in
          on) desired=1 ;;
          toggle)
            actual=$(sleep_disabled)
            [ "$actual" = "1" ] || desired=1
            ;;
        esac
        /usr/bin/pmset -a disablesleep "$desired"
        # pmset may print an error without a nonzero exit status for this
        # system-wide setting, so confirm it was actually saved.
        actual=$(sleep_disabled)
        if [ "$actual" != "$desired" ]; then
          echo "no-sleep: failed to change the macOS sleep-disable setting" >&2
          exit 1
        fi
        ;;
      status|state) actual=$(sleep_disabled) ;;
      *)
        echo "usage: no-sleep [on|off|toggle|status|state]" >&2
        exit 2
        ;;
    esac

    # Machine-readable state for SketchyBar; query macOS rather than caching
    # another state in Hammerspoon that could drift after CLI changes/reloads.
    if [ "''${1:-status}" = "state" ]; then
      if [ "$actual" = "1" ]; then echo on; else echo off; fi
      exit 0
    fi

    if [ "$actual" = "1" ]; then
      echo "no-sleep: on (system sleep disabled, including lid-close sleep on battery and AC)"
    else
      echo "no-sleep: off (normal macOS sleep policy allowed)"
    fi
  '';

  # The linux-builder VM holds its whole memorySize (12-32 GB) while it runs,
  # and upstream keeps it running from boot. It is loaded stopped instead (see
  # launchd.daemons below); this starts it when an aarch64-linux build needs
  # it. `run CMD...` wraps a command, stopping the builder afterwards only if
  # `run` was what started it.
  builderEnabled = config.nix.linux-builder.enable;
  linuxBuilderCtl = pkgs.writeShellScriptBin "linux-builder" ''
    set -euo pipefail
    # `run` gives its command the caller's PATH back.
    CALLER_PATH=$PATH
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    JOB=system/org.nixos.linux-builder
    PLIST=/Library/LaunchDaemons/org.nixos.linux-builder.plist
    SELF=/run/current-system/sw/bin/linux-builder

    usage() { echo "usage: linux-builder [status|start|stop|run CMD...]" >&2; exit 2; }

    job_state() {
      local info rc state
      info=$(launchctl print "$JOB" 2>/dev/null) || {
        rc=$?
        # Only a missing service confirms that bootout unloaded the job.
        if [ "$rc" -eq 113 ]; then echo unloaded; return; fi
        echo "linux-builder: launchctl print failed ($rc)" >&2
        return "$rc"
      }
      state=$(awk -F ' = ' '/^\tstate = /{print $2; exit}' <<< "$info")
      case "$state" in
        running|"not running"|waiting) echo "$state" ;;
        *) echo "linux-builder: unknown launchd state: $state" >&2; return 1 ;;
      esac
    }

    # QEMU accepts on the forwarded port as soon as it starts, before the
    # guest's sshd is up; a host key comes back only once sshd answers.
    # Port 31022 is upstream's, as in /etc/ssh/ssh_config.d/100-linux-builder.conf.
    ready() { [ -n "$(ssh-keyscan -p 31022 -T 2 127.0.0.1 2>/dev/null)" ]; }

    # Darwin lockf locks the shell's open descriptor until it is closed.
    # Keep the inode outside the PID directory so pruning never unlinks it.
    lock_runs() {
      RUNS="$HOME/.cache/linux-builder/runs"
      mkdir -p "$RUNS"
      exec 9>>"$RUNS/../lifecycle.lock"
      /usr/bin/lockf 9
    }

    check_runs() {
      local f pid
      active=0
      for f in "$RUNS"/[0-9]*; do
        pid=''${f##*/}
        case "$pid" in *[!0-9]*) continue ;; esac
        if kill -0 "$pid" 2>/dev/null; then active=1; else rm -f "$f"; fi
      done
    }

    # Keep user state and locking on the unprivileged side. Only the fixed
    # start/stop commands cross the sudo boundary.
    control() {
      if [ "$EUID" -eq 0 ]; then "$SELF" "$1"; else sudo -n "$SELF" "$1"; fi
    }

    manual() {
      if [ "$EUID" -eq 0 ]; then return; fi
      lock_runs
      check_runs
      if [ "$1" = stop ] && [ "$active" -eq 1 ]; then
        echo "linux-builder: a build is still active" >&2
        exit 1
      fi
      control "$1"
      # Explicit start takes over an already running VM, too.
      rm -f "$RUNS/started-by-run"
      exit 0
    }

    case "''${1:-status}" in
      status)
        [ "$#" -le 1 ] || usage
        state=$(job_state)
        if [ "$state" = running ]; then echo "linux-builder: running"; else echo "linux-builder: stopped"; exit 3; fi
        ;;
      start)
        [ "$#" -eq 1 ] || usage
        manual start
        # A `launchctl bootout` (or `stop` below) unloads the job; sup only
        # reloads it when the plist changes.
        state=$(job_state)
        if [ "$state" = unloaded ]; then launchctl bootstrap system "$PLIST"; fi
        if [ "$state" != running ]; then launchctl kickstart "$JOB"; fi
        echo "linux-builder: waiting for the VM's sshd..." >&2
        for _ in $(seq 90); do
          if ready; then echo "linux-builder: running" >&2; exit 0; fi
          sleep 2
        done
        echo "linux-builder: started, but sshd did not answer within 3 minutes" >&2
        exit 1
        ;;
      stop)
        [ "$#" -eq 1 ] || usage
        manual stop
        # bootout, not `launchctl kill`: the job's shell waits on QEMU and
        # would not pass a SIGTERM on, while bootout ends the process group.
        state=$(job_state)
        if [ "$state" != unloaded ]; then
          launchctl bootout "$JOB"
          state=$(job_state)
          if [ "$state" != unloaded ]; then
            echo "linux-builder: job is still loaded after bootout" >&2
            exit 1
          fi
        fi
        echo "linux-builder: stopped" >&2
        ;;
      run)
        shift
        [ "$#" -ge 1 ] || usage
        finish() {
          local rc=$? stop_rc
          if [ "$1" = unlocked ]; then lock_runs; fi
          rm -f "$RUNS/$$"
          check_runs
          if [ "$active" -eq 0 ] && [ -e "$RUNS/started-by-run" ]; then
            control stop || {
              stop_rc=$?
              echo "linux-builder: stop failed ($stop_rc); retaining ownership" >&2
              if [ "$rc" -ne 0 ]; then exit "$rc"; fi
              exit "$stop_rc"
            }
            rm -f "$RUNS/started-by-run"
          fi
        }
        lock_runs
        state=$(job_state)
        : > "$RUNS/$$"
        # Startup failure still runs cleanup with the original lock held.
        trap 'finish locked' EXIT
        if [ "$state" != running ]; then : > "$RUNS/started-by-run"; fi
        # Waits for sshd either way; a builder started elsewhere stays up.
        control start >&2
        trap 'finish unlocked' EXIT
        exec 9>&-
        # Stdout stays the command's own, e.g. for $(... --print-out-paths).
        PATH=$CALLER_PATH "$@"
        ;;
      *) usage ;;
    esac
  '';

  # The builder's nixpkgs pin lives in linux-builder/flake.nix and its lock,
  # which `up`/`sup` never touch. Move it to the stable branch head on demand.
  linuxBuilderUpdate = pkgs.writeShellScriptBin "linux-builder-update" ''
    set -euo pipefail
    repo="''${NIXOS_CONFIGS:-$HOME/configs/nixos-configs}"
    host=${lib.escapeShellArg config.networking.hostName}
    pin="$repo/linux-builder/flake.nix"
    lock="$repo/flake.lock"
    jq=${pkgs.jq}/bin/jq

    case "''${1:-}" in
      -h | --help)
        echo "usage: linux-builder-update"
        echo "Move the pinned Linux builder nixpkgs to the stable branch head and prebuild its VM installer."
        exit 0
        ;;
      "") ;;
      *)
        echo "linux-builder-update: unknown argument: $1" >&2
        exit 2
        ;;
    esac

    # The guest is aarch64-linux, so the build needs the (normally stopped) VM.
    if ! ${linuxBuilderCtl}/bin/linux-builder status >/dev/null 2>&1; then
      echo "linux-builder is stopped; run 'linux-builder start' first, then rerun this command." >&2
      exit 1
    fi

    main_node=$("$jq" -r '.nodes.root.inputs.nixpkgs' "$lock")
    branch=$("$jq" -r --arg n "$main_node" '.nodes[$n].original.ref' "$lock")
    if [ -z "$branch" ] || [ "$branch" = "null" ]; then
      echo "cannot read the nixpkgs branch from $lock" >&2
      exit 1
    fi
    rev=$(nix flake metadata --json "github:NixOS/nixpkgs/$branch" | "$jq" -r .revision)
    if ! [[ "$rev" =~ ^[0-9a-f]{40}$ ]]; then
      echo "unexpected $branch revision '$rev'" >&2
      exit 1
    fi

    sed -i.bak -E "s|github:NixOS/nixpkgs/[0-9a-f]{40}|github:NixOS/nixpkgs/$rev|" "$pin"
    rm -f "$pin.bak"
    grep -q "github:NixOS/nixpkgs/$rev" "$pin"
    (cd "$repo/linux-builder" && nix flake lock)
    # The root lock caches the path input's nodes; refresh only the builder's.
    nix flake update --flake "$repo" linux-builder/builder-nixpkgs

    nix build --no-link --print-out-paths \
      "$repo#darwinConfigurations.$host.config.nix.linux-builder.package"

    echo
    echo "The builder image is built but not applied."
    echo "Run 'sup' to install it."
    echo "When done, run 'linux-builder stop': it releases its memory and the next start uses the new image."
  '';

  # Dedicated startup script for GUI apps and driver initialization.
  # Runs under Apple's /bin/bash, not nix bash: launchd makes the interpreter
  # the TCC-responsible process, and every new nix bash store path triggered a
  # fresh Accessibility prompt. Keep the body bash 3.2 compatible.
  startupScript = pkgs.writeScriptBin "darwin-startup" ''
    #!/bin/bash
    USER_HOME="/Users/${user}"
    export PATH=$PATH:/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin

    echo "--- Darwin Startup Script ($(date)) ---"

    # 1. Karabiner VirtualHIDDevice driver: keeping karabiner_grabber unable to
    # run and the VirtualHID daemon up needs root, so it's done by
    # `kanata-ctl neutralize` / `ensure-hid` in postActivation and, at boot, in
    # the local.boot-setup daemon. This script runs as the user and needs no
    # sudo.

    # 2. Start GUI Utilities
    # 3. Ensure apps are running
    # We only start these apps if they are NOT currently running.
    # This prevents flickering and state loss during rebuilds.
    # Vicinae reads its nix-managed settings from VICINAE_OVERRIDES (the HM
    # module deploys them to ~/.config/vicinae/nix.json). GUI apps don't
    # inherit shell env, so publish it into the launchd user domain before
    # Vicinae starts.
    launchctl setenv VICINAE_OVERRIDES "$USER_HOME/.config/vicinae/nix.json"

    # GUI apps launched via launchd get a minimal PATH
    # (/usr/bin:/bin:/usr/sbin:/sbin), so tools installed through Homebrew or
    # nix are invisible to Vicinae's extensions (e.g. the Mole and
    # video-downloader extensions shell out to `mole`/`yt-dlp`).
    launchctl setenv PATH "/opt/homebrew/bin:$USER_HOME/.nix-profile/bin:/etc/profiles/per-user/${user}/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    ensure_apps=(
      "Hammerspoon"
      "Vicinae"
      "Scroll Reverser"
      "Mos"
      "MiddleClick"
      "AutoRaise"
      "Syncthing"
      "Warpd"
      # "FineTune" - prevent audio source switching, disabled until fixed
    )

    # Process name of an ensure_apps entry. Warpd.app's launcher execs the
    # stable copy at /usr/local/bin/warpd-nix, so no process is named Warpd.
    proc_name() {
      case "$1" in
        Warpd) echo warpd-nix ;;
        *) echo "$1" ;;
      esac
    }

    # A cask upgrade by the activation's `brew bundle` replaces the app on
    # disk, but the old process can keep running (Scroll Reverser's cask
    # `quit` doesn't always stop it). WindowServer then rejects the events a
    # stale input tool posts ("Sender is prohibited from synthesizing
    # events"), and every two-finger scroll froze the window for seconds.
    # Quit instances whose executable is no longer the file on disk; the loop
    # below starts the new version.
    stale_pids() {
      local pid exe txt inode
      for pid in $(pgrep -x "$1"); do
        exe=$(ps -o comm= -p "$pid")
        [ -n "$exe" ] || continue
        txt=$(lsof -a -p "$pid" -d txt -Fi 2>/dev/null)
        [ -n "$txt" ] || continue  # can't tell: leave it alone
        inode=$(stat -f %i "$exe" 2>/dev/null)
        printf '%s\n' "$txt" | grep -qx "i$inode" || echo "$pid"
      done
    }
    for app in "''${ensure_apps[@]}"; do
      pids=$(stale_pids "$(proc_name "$app")")
      [ -n "$pids" ] || continue
      echo "Restarting $app (running a replaced binary)..."
      kill $pids 2>/dev/null
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        kill -0 $pids 2>/dev/null || break
        sleep 0.5
      done
      kill -9 $pids 2>/dev/null
      sleep 0.5
    done

    for app in "''${ensure_apps[@]}"; do
      if ! pgrep -x "$(proc_name "$app")" >/dev/null; then
        if [ -d "/Applications/$app.app" ] || [ -d "/Applications/Nix Apps/$app.app" ] || [ -d "$USER_HOME/Applications/$app.app" ] || [ -d "$USER_HOME/Applications/Home Manager Apps/$app.app" ]; then
          echo "Starting $app (was not running)..."

          # If we are starting Hammerspoon, we need sketchybar running first.
          # HS's integrations.init() checks pgrep and only schedules updates if
          # sketchybar is alive. If HS launches sketchybar itself, the init
          # holds the AX lock and freezes HS's event loop.
          if [ "$app" == "Hammerspoon" ]; then
             pkill -x "sketchybar" 2>/dev/null || true
             sleep 0.5
             /bin/zsh -lc "sketchybar >/dev/null 2>&1 & disown" 2>/dev/null
             # Post-boot event-tap fix: HS's event tap (hotkeys) often fails
             # silently when the TCC/Accessibility service hasn't fully initialized
             # yet at login. Reload HS after a grace period through its URL handler
             # (hammerspoon/init.lua). The old `hs -c` reload fell back to pkill +
             # relaunch whenever IPC wasn't answering yet, killing HS mid-init and
             # relaunching it without this very reload.
             (sleep 5; /usr/bin/open -g "hammerspoon://reload") &
          fi

          open -a "$app"
        fi
      fi
    done

    # 4. Cursorcerer
    CURSORCERER_SYS="/Library/PreferencePanes/Cursorcerer.prefPane/Contents/Resources/Cursorcerer.app"
    CURSORCERER_USER="$USER_HOME/Library/PreferencePanes/Cursorcerer.prefPane/Contents/Resources/Cursorcerer.app"
    if [ -d "$CURSORCERER_SYS" ]; then
      echo "Starting Cursorcerer (System)..."
      open -a "$CURSORCERER_SYS"
    elif [ -d "$CURSORCERER_USER" ]; then
      echo "Starting Cursorcerer (User)..."
      open -a "$CURSORCERER_USER"
    fi

    # 5. File Associations
    echo "Updating file associations with duti..."
    APP_BUNDLE_ID="com.gentooway.nvim-opener"
    # Register the application
    for app_path in "/Applications/Nix Apps/NvimOpener.app" "/Applications/NvimOpener.app" "$USER_HOME/Applications/Home Manager Apps/NvimOpener.app"; do
      if [ -d "$app_path" ]; then
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app_path"
      fi
    done

    # Set associations through the packaged executable: this shell's PATH is
    # not updated by the launchctl setenv above, and a bare `command -v duti`
    # skipped associations on first login.
    DUTI="${pkgs.duti}/bin/duti"
    DUTI_FAILED=0
    if [ -x "$DUTI" ]; then
      for ext in .org .txt .md .nix; do
        if ! "$DUTI" -s "$APP_BUNDLE_ID" "$ext" all; then
          echo "ERROR: duti failed to set the default handler for $ext" >&2
          DUTI_FAILED=1
        fi
      done
    else
      echo "ERROR: packaged duti is not executable at $DUTI" >&2
      DUTI_FAILED=1
    fi

    if [ "$DUTI_FAILED" = 1 ]; then
      echo "Startup script completed with errors." >&2
      exit 1
    fi
    echo "Startup script completed."
  '';

  # The only root operations the kanata/Karabiner GUI scripts need (sketchybar
  # menu, Hammerspoon hotkey, reload-kanata.sh), behind fixed subcommands.
  # sudoers allows just this command NOPASSWD, instead of blanket
  # launchctl/chmod/pkill/killall/sysctl/pmset/log rules that let any
  # process running as the user become root. Callers: `sudo -n kanata-ctl ...`.
  kanataCtl = pkgs.writeShellScriptBin "kanata-ctl" (
    builtins.readFile ./scripts/kanata-ctl.sh
  );
in
{
  # Use the builder's own nixpkgs pin (linux-builder/flake.lock), not the main
  # one, so a normal nixpkgs bump does not rebuild the builder VM.
  nix.linux-builder.package =
    inputs.linux-builder.legacyPackages.${pkgs.stdenv.hostPlatform.system}.darwin.linux-builder;

  ## TODO things to fix
  # - firenvim does not work
  # - keyboard BT control

  environment.systemPackages = with pkgs; [
    vim
    curl
    wget
    tree
    zsh
    startupScript
    kanataCtl
    noSleep
  ] ++ lib.optionals builderEnabled [ linuxBuilderCtl linuxBuilderUpdate ] ++ [
    pkgs.warpd
    unstable.kanata
    pkgs.blueutil-tui
    pkgs.nvim-opener
  ];

  # nixpkgs.overlays/config come from sharedPkgsModule in flake.nix.

  launchd.daemons.kanata = {
    command = "/bin/bash -c 'exec /usr/local/bin/kanata-nix -n --cfg /Users/${user}/.config/kanata/active_config.kbd --port 5829'";

    serviceConfig = {
      Label = "local.kanata";
      KeepAlive = true;
      RunAtLoad = true;
      ProcessType = "Interactive";
      # Not /tmp: a root daemon writing a predictable /tmp path follows a
      # planted symlink. Trimmed daily by local.root-log-trim.
      StandardOutPath = "/var/log/kanata.log";
      StandardErrorPath = "/var/log/kanata.error.log";
    };
  };

  # Root setup that must be redone after a reboot. nix-darwin's own boot job
  # (org.nixos.activate-system) only relinks /run/current-system and runs the
  # checks/etc/keyboard steps, not postActivation. Hosts append their own
  # lines (mac-home: the Metal wired limit). It runs once per boot: /var/run
  # is cleared at boot, and the marker keeps the load during `sup` (which
  # runs these steps in postActivation anyway) from racing them.
  launchd.daemons.boot-setup = {
    script = lib.mkBefore ''
      marker=/var/run/nix-boot-setup.done
      [ -e "$marker" ] && exit 0
      : > "$marker"
      echo "--- boot-setup ($(date)) ---"

      ${kanataCtl}/bin/kanata-ctl neutralize
      # Give Karabiner's VirtualHID daemon time to register its keyboard
      # before treating it as missing; ensure-hid restarts it otherwise.
      for _ in $(seq 60); do
        hidutil list 2>/dev/null | grep -qi 'Karabiner.*VirtualHIDKeyboard' && break
        sleep 1
      done
      ${kanataCtl}/bin/kanata-ctl ensure-hid
    '';
    serviceConfig = {
      Label = "local.boot-setup";
      RunAtLoad = true;
      StandardOutPath = "/var/log/boot-setup.log";
      StandardErrorPath = "/var/log/boot-setup.log";
    };
  };

  # When Karabiner's virtual keyboard briefly disconnects, kanata releases the
  # keyboard and grabs it again a few seconds later. Keys released in between
  # go straight to macOS, so kanata never sees them come up: a tap-hold key
  # (space -> fn layer) stays "held" after the re-grab until it is pressed
  # again (kanata 1.12, upstream jtroo/kanata#2224). A restart clears that
  # state, at the cost of ~2s more without remapping after each drop.
  # Only fresh lines count: the daily trim truncates the log, and tail -F then
  # replays it from the start.
  launchd.daemons.kanata-regrab-watch = {
    script = ''
      last=0
      /usr/bin/tail -n 0 -F /var/log/kanata.log 2>/dev/null | while IFS= read -r line; do
        case "$line" in
          *"re-grabbing input devices"*) ;;
          *) continue ;;
        esac
        now=$(date +%s)
        # kanata prefixes its lines with the local time, HH:MM:SS.ffff
        at=$(date -j -f %H:%M:%S "''${line%%.*}" +%s 2>/dev/null) || continue
        [ $((now - at)) -ge 0 ] && [ $((now - at)) -lt 60 ] || continue
        [ $((now - last)) -ge 60 ] || continue
        last=$now
        echo "$(date) kanata re-grabbed after losing its output; requesting restart to clear held keys"
        ${kanataCtl}/bin/kanata-ctl restart-regrab || true
      done
    '';
    serviceConfig = {
      Label = "local.kanata-regrab-watch";
      RunAtLoad = true;
      KeepAlive = true;
      ProcessType = "Background";
      StandardOutPath = "/var/log/kanata-regrab-watch.log";
      StandardErrorPath = "/var/log/kanata-regrab-watch.log";
    };
  };

  # Cap the logs of the root daemons above. kanata's grows ~0.7MB a day,
  # mostly "virtual_hid_keyboard_ready true" from Karabiner's driver library
  # (printed past kanata's logger, so --quiet doesn't stop it). newsyslog
  # can't rotate them: launchd holds the files open, so kanata would keep
  # writing to the renamed one. launchd opens them O_APPEND, so trimming in
  # place works: the next write lands at the new end.
  launchd.daemons.root-log-trim = {
    script = ''
      for f in /var/log/kanata.log /var/log/kanata.error.log /var/log/boot-setup.log /var/log/kanata-regrab-watch.log; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        [ "$(stat -f %z "$f")" -gt 10485760 ] || continue
        tail -c 2097152 "$f" > "$f.trim" && cat "$f.trim" > "$f"
        rm -f "$f.trim"
      done
    '';
    serviceConfig = {
      Label = "local.root-log-trim";
      # launchd runs a slot missed during sleep at the next wake
      StartCalendarInterval = [ { Hour = 4; Minute = 30; } ];
      RunAtLoad = true;
      ProcessType = "Background";
      LowPriorityIO = true;
    };
  };

  # Fixed helpers only (see their definitions above). /run/current-system is
  # root-owned and points into the read-only store, so the path can't be
  # swapped by the user.
  security.sudo.extraConfig = ''
    %admin ALL=(root) NOPASSWD: /run/current-system/sw/bin/kanata-ctl
    ${user} ALL=(root) NOPASSWD: /run/current-system/sw/bin/no-sleep on, /run/current-system/sw/bin/no-sleep off, /run/current-system/sw/bin/no-sleep toggle
  '' + lib.optionalString builderEnabled ''
    ${user} ALL=(root) NOPASSWD: /run/current-system/sw/bin/linux-builder start, /run/current-system/sw/bin/linux-builder stop
  '';

  # Loaded but not started: `linux-builder start` / `run` bring it up on demand.
  launchd.daemons.linux-builder = lib.mkIf builderEnabled {
    serviceConfig = {
      KeepAlive = lib.mkForce false;
      RunAtLoad = lib.mkForce false;
    };
  };

  launchd.agents.darwin-startup = {
    command = "/usr/local/bin/darwin-startup";
    serviceConfig = {
      Label = "local.darwin-startup";
      # Runs once per login via RunAtLoad. No LaunchOnlyOnce: launchd drops
      # such jobs from the gui domain after their first run, which breaks the
      # `launchctl kickstart` that activation uses to re-run this on rebuild.
      RunAtLoad = true;
      # The script backgrounds sketchybar and a delayed Hammerspoon reload;
      # without this launchd kills them when the script exits.
      AbandonProcessGroup = true;
      StandardOutPath = "/Users/${user}/Library/Logs/darwin-startup.log";
      StandardErrorPath = "/Users/${user}/Library/Logs/darwin-startup.err.log";
    };
  };

  # Pin every tap for both Macs (including their Rosetta prefixes). The
  # homebrew-core tap makes nix-homebrew disable the live Homebrew API.
  nix-homebrew = {
    # nix-homebrew derives version metadata from its own lockfile even when
    # brew-src follows another input. Use the actual source directly, without
    # stamping that stale release version onto our newer Homebrew checkout.
    package =
      let
        brew = inputs.homebrew-brew;
        ruby = pkgs.ruby_4_0;
        jsonLock = builtins.match
          ".*\n  json \\(([0-9.]+)\\) sha256=([0-9a-f]{64})\n.*"
          (builtins.readFile "${brew}/Library/Homebrew/Gemfile.lock");
        json = pkgs.buildRubyGem {
          inherit ruby;
          gemName = "json";
          version = builtins.elemAt jsonLock 0;
          source.sha256 = builtins.elemAt jsonLock 1;
        };
      in
      assert lib.assertMsg (jsonLock != null) "Homebrew's Gemfile.lock must pin the JSON gem with a SHA-256 checksum";
      pkgs.runCommandLocal "brew-${brew.shortRev}" { } ''
        cp -R ${brew} "$out"

        # nix-homebrew uses Nix Ruby, whose default JSON is too old for
        # bottle attestations. Supply Homebrew's locked gem on its vendor path.
        rubyApiVersion="$(${ruby}/bin/ruby -rrubygems -e 'print Gem.ruby_api_version')"
        gems="$out/Library/Homebrew/vendor/bundle/ruby/$rubyApiVersion/gems"
        chmod u+w "$gems"
        ln -sT "${json}/${ruby.gemPath}/gems/json-${json.version}" "$gems/json-${json.version}"
      '';
    mutableTaps = false;
    taps = {
      "homebrew/homebrew-core" = inputs.homebrew-core;
      "homebrew/homebrew-cask" = inputs.homebrew-cask;
      "felixkratz/homebrew-formulae" = inputs.homebrew-formulae;
      "dimentium/homebrew-autoraise" = inputs.homebrew-autoraise;
      "k06a/homebrew-tap" = inputs.homebrew-k06a;
      # The repository is jundot/omlx, but Homebrew's tap directory still
      # needs the homebrew- prefix to resolve jundot/omlx/omlx correctly.
      "jundot/homebrew-omlx" = inputs.homebrew-omlx;
    };
    trust = {
      taps = [
        "dimentium/autoraise"
        "felixkratz/formulae"
        "k06a/tap"
        "jundot/omlx"
      ];
      formulae = [ "k06a/tap/macpow" ];
    };
  };

  # Homebrew packages that don't work well with nix-darwin. Upgrades use
  # only the definitions pinned in flake.lock; see AGENTS.md for updates.
  homebrew = {
    enable = true;
    global.autoUpdate = false;
    onActivation = {
      cleanup = "zap";
      autoUpdate = false;
      upgrade = true;
    };

    casks = [
      "google-chrome"
      "firefox"
      "slack"
      "vicinae"
      "raycast" # kept as fallback while vicinae macOS is in beta
      "karabiner-elements"
      "cleanupbuddy"
      "nextcloud"
      "dimentium/autoraise/autoraiseapp"
      "scroll-reverser"
      "mos"
      "hammerspoon"
      "crisp" # free HiDPI modes, presets and color profiles for the XREAL displays
      "etcher"
      "middleclick"
      "cursorcerer"
      "finetune"
      "utm"
      "chatgpt"
    ];

    # mas, scrcpy and kanata come from Nix (home-darwin.nix, packages.nix,
    # systemPackages); a brew copy would shadow them on PATH.
    brews = [
      "mole" # CLI used by the Vicinae "Mole" extension (mac cleaner)
      "firefoxpwa"
      "docker"
      "wifitui"
      "k06a/tap/macpow"
      "ollama"
      "jundot/omlx/omlx"
      "displayplacer" # screen arrangement CLI, used by the display-arrange script
    ];

    # Bundle cleanup resets trust from the Brewfile, so retain the same
    # tap-wide grants declared above. Homebrew strips homebrew- from names.
    taps = lib.mapAttrsToList (name: _: {
      inherit name;
      trusted = builtins.elem
        (lib.replaceStrings [ "/homebrew-" ] [ "/" ] name)
        config.nix-homebrew.trust.taps;
    }) config.nix-homebrew.taps;
  };

  # Fonts
  fonts.packages = with pkgs; [
    # Core fonts matching NixOS configuration
    roboto
    roboto-mono
    roboto-slab
    roboto-serif
    ubuntu-classic
    nerd-fonts.roboto-mono
    jetbrains-mono
    font-awesome
    noto-fonts
    inter
    fira-code
    fira-code-symbols
    nerd-fonts.jetbrains-mono
  ];

  # Nix package manager settings
  nix = {
    enable = true;
    package = pkgs.nix;
    # Disabled 2026-09-05: nix-store --optimise churns /nix/store/.links, which
    # invalidates syspolicyd's cached assessments for home-manager-managed scripts
    # (e.g. sketchybar plugins). Every subsequent exec re-triggers a full failed
    # assessment that can never be cached, wedging syspolicyd in a retry loop
    # (nix-darwin#1307) — observed as tag-switch stalls + syspolicyd CPU/watts
    # spikes every Sunday. Keep off unless macOS fixes the cache invalidation.
    optimise.automatic = false;
    settings = {
      # Enable flakes and new command-line interface
      experimental-features = [
        "nix-command"
        "flakes"
      ];

      # Trusted users for multi-user nix
      trusted-users = [
        "root"
        "${user}"
      ];
    };

    # Garbage collection
    gc = {
      automatic = true;
      interval = {
        Weekday = 0;
        Hour = 2;
        Minute = 0;
      };
      options = "--delete-older-than 30d";
    };
  };

  # A root activation/launchctl load can create root-owned log files even
  # for GUI agents. Then the GUI job fails before executing its script
  # (EX_CONFIG / unable to open stdout), so no startup app is launched.
  # Pre-create/repair as the user BEFORE launchd activation, including boot.
  system.activationScripts.preActivation.text = ''
    echo "Preparing user-owned GUI startup logs..."
    /usr/bin/sudo -H -u ${user} /bin/bash ${./scripts/prepare-gui-logs.sh} \
      "/Users/${user}/Library/Logs"
  '';

  # Everything below that writes into the user's home runs as the user
  # (asUser), never as root: anything running as the user can plant symlinks
  # or hard links there, and a root write, chmod or chown through one hands a
  # system file to the user (e.g. a hard link to /etc/sudoers in ~/.gnupg).
  system.activationScripts.postActivation.text = ''
    asUser() { /usr/bin/sudo -H -u ${user} "$@"; }

    # oMLX tuning (see nixos/home-manager/common/opencode.nix: serve-omlx).
    # Set prefill_priority=speed so the adaptive prefill throttle doesn't
    # needlessly slow/stop big-context prefills (it assumes ~9 MB/token;
    # measured footprint growth is ~0.24 MB/token). Idempotent. The Metal
    # wired limit is per Mac (RAM-dependent): see mac-home.nix.
    echo "Configuring oMLX (prefill speed priority)..."
    asUser ${pkgs.python3}/bin/python3 - "/Users/${user}/.omlx/settings.json" <<'PY' || true
import json, os, stat, sys, tempfile

path = sys.argv[1]

def refuse(message):
    print(f"omlx-settings: {message}", file=sys.stderr)
    sys.exit(1)

if os.path.lexists(path):
    if os.path.islink(path):
        refuse(f"refusing to modify {path}: symlink")
    if not os.path.isfile(path):
        refuse(f"refusing to modify {path}: not a regular file")
    try:
        with open(path, "rb") as stream:
            previous = os.fstat(stream.fileno())
            original = stream.read()
        data = json.loads(original.decode("utf-8"))
    except Exception as error:
        refuse(f"refusing to modify unreadable or malformed settings {path}: {error}")
    if not isinstance(data, dict):
        refuse(f"refusing to modify {path}: top-level JSON is not an object")
    scheduler = data.get("scheduler", {})
    if not isinstance(scheduler, dict):
        refuse(f"refusing to modify {path}: scheduler is not a JSON object")
    if scheduler.get("prefill_priority") == "speed":
        sys.exit(0)
    data["scheduler"] = scheduler
else:
    previous = None
    data = {"scheduler": {}}
data["scheduler"]["prefill_priority"] = "speed"

directory = os.path.dirname(path) or "."
fd = None
tmp = None
try:
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".settings.json.", dir=directory)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        fd = None
        json.dump(data, stream, indent=2)
        stream.write("\n")
        stream.flush()
        if previous is not None:
            os.fchmod(stream.fileno(), stat.S_IMODE(previous.st_mode))
        os.fsync(stream.fileno())
    if previous is None:
        # Publish only if the app hasn't created its own settings meanwhile.
        os.link(tmp, path)
        os.unlink(tmp)
    else:
        # oMLX can save in place or by rename. Defer a conflicting update
        # to the next activation, which will merge the new preferences.
        with open(path, "rb") as stream:
            unchanged = stream.read() == original
        current = os.lstat(path)
        if (not unchanged or not os.path.samestat(previous, current)
                or previous.st_mode != current.st_mode):
            raise OSError("settings changed during activation; deferring update")
        os.replace(tmp, path)
    tmp = None
except Exception as error:
    if fd is not None:
        try:
            os.close(fd)
        except OSError:
            pass
    if tmp is not None:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    refuse(f"could not update {path}: {error}")
PY

    # Setup Kanata configuration
    echo "Setting up Kanata configuration..."
    asUser /bin/bash -c '
      dir="$HOME/.config/kanata"
      mkdir -p "$dir"
      if [ ! -L "$dir/active_config.kbd" ] && [ ! -f "$dir/active_config.kbd" ]; then
        echo "Initializing active_config.kbd symlink..."
        ln -sf "$dir/kanata-homerow.kbd" "$dir/active_config.kbd"
      fi
    '

    # Keep karabiner_grabber unable to run and the VirtualHID daemon (kanata's
    # output device) up. Runs as root here and at every boot (local.boot-setup).
    echo "Neutralizing Karabiner grabber, ensuring VirtualHID daemon..."
    ${kanataCtl}/bin/kanata-ctl neutralize
    ${kanataCtl}/bin/kanata-ctl ensure-hid

    # Setup password-store symlink (pass expects ~/.password-store)
    echo "Setting up password-store symlink..."
    if [ ! -e "/Users/${user}/.password-store" ] && [ ! -L "/Users/${user}/.password-store" ]; then
      asUser ln -sfn "/Users/${user}/configs/secrets/passwords" "/Users/${user}/.password-store"
    fi

    # Configure gpg-agent to use pinentry-mac for GUI passphrase prompts
    echo "Configuring gpg-agent..."
    asUser ${pkgs.python3}/bin/python3 - "/etc/profiles/per-user/${user}/bin/pinentry-mac" <<'PY' || true
import os, re, sys, tempfile
from pathlib import Path

conf = Path.home() / ".gnupg/gpg-agent.conf"
try:
    conf.parent.mkdir(mode=0o700, exist_ok=True)
    conf.parent.chmod(0o700)
    if conf.is_symlink() or (conf.exists() and not conf.is_file()):
        raise OSError("refusing to replace non-regular file or symlink")
    original = conf.read_bytes() if conf.exists() else None
    # Keep comments and unrelated directives byte-for-byte, even if the
    # file isn't UTF-8. Only remove active pinentry-program directives.
    kept = re.sub(rb"(?m)^[ \t]*pinentry-program(?=[ \t=\r\n]|$).*\n?", b"", original or b"")
    if kept and not kept.endswith(b"\n"):
        kept += b"\n"
    updated = kept + b"pinentry-program " + os.fsencode(sys.argv[1]) + b"\n"
    if updated != original:
        stage = tempfile.NamedTemporaryFile(dir=conf.parent, delete=False)
        try:
            with stage:
                stage.write(updated)
                stage.flush()
                os.fsync(stage.fileno())
            if original is None:
                os.link(stage.name, conf)
            elif conf.is_symlink() or conf.read_bytes() != original:
                raise OSError("preferences changed during activation; deferring update")
            else:
                os.replace(stage.name, conf)
        finally:
            Path(stage.name).unlink(missing_ok=True)
except OSError as error:
    sys.exit(f"gpg-agent: could not update {conf}: {error}")
PY

    # Setup firefoxpwa
    echo "Linking firefoxpwa native messaging host..."
    mkdir -p "/Library/Application Support/Mozilla/NativeMessagingHosts"
    ln -sf "/opt/homebrew/opt/firefoxpwa/share/firefoxpwa.json" "/Library/Application Support/Mozilla/NativeMessagingHosts/firefoxpwa.json"

    # Setup firenvim native messaging host
    echo "Setting up firenvim native messaging host..."
    if [ -d "/Applications/Firefox.app" ] || [ -d "/Users/${user}/Applications/Firefox.app" ] || [ -d "/Users/${user}/Applications/Home Manager Apps/Firefox.app" ]; then
      sudo -u ${user} /bin/zsh -lc "nvim --headless '+call firenvim#install(0)' +quit" 2>/dev/null || true
    fi

    # Safely set cursor settings via defaults write as the user
    echo "Setting cursor size, colors, and other universal access settings..."
    sudo -u ${user} /bin/bash -c '
      export PATH=$PATH:/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin
      defaults write com.apple.universalaccess cursorIsCustomized -bool true

      # Fix for macOS Tahoe/Sequoia menu bar and glass style
      defaults write -g NSGlassDiffusionSetting -bool true
      defaults write -g SLSMenuBarUseBlurredAppearance -bool true

      # Battery charge threshold (macOS 26.4+)
      defaults write com.apple.batteryui.charging.mac com.apple.batteryui.charging.mac.prior.limit -float 80.0

      # The global Crisp Auto-Disconnect Built-in would hide the panel for every
      # external display; glasses-profile handles the glasses-only case.
      defaults write com.crisp.app crisp.disconnectBuiltinWhenDocked -bool false

      # Set cursor fill (Black)
      defaults write com.apple.universalaccess cursorFill -dict \
        red -float 0 \
        green -float 0 \
        blue -float 0 \
        alpha -float 1

      # Set cursor outline (Purple)
      defaults write com.apple.universalaccess cursorOutline -dict \
        red -float 1 \
        green -float 0.7983930706977844 \
        blue -float 0.9761069416999817 \
        alpha -float 1
    '

    # Following line should allow us to avoid a logout/login cycle when changing settings
    sudo -u ${user} /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
    sudo -u ${user} killall universalaccessd SystemUIServer Dock WindowManager batteryui 2>/dev/null || true

    # Clear quarantine attribute for Hammerspoon to prevent IPC hook prompts
    echo "Clearing quarantine attributes for Hammerspoon..."
    xattr -r -d com.apple.quarantine /Applications/Hammerspoon.app 2>/dev/null || true

    # Setup warpd stable path for permissions
    echo "Ensuring warpd stable binary path for permissions..."
    mkdir -p /usr/local/bin

    # Only copy if binary is different to avoid invalidating TCC permissions
    if ! cmp -s ${pkgs.warpd}/bin/warpd /usr/local/bin/warpd-nix; then
      echo "Updating warpd-nix binary..."
      # Stop it before overwriting its executable in place; darwin-startup,
      # triggered below, starts the new copy.
      pkill -x warpd-nix || true
      cp -f ${pkgs.warpd}/bin/warpd /usr/local/bin/warpd-nix
      chmod 755 /usr/local/bin/warpd-nix
      codesign --force -s - /usr/local/bin/warpd-nix 2>/dev/null || true
    fi

    # Setup darwin-startup stable path to prevent Gatekeeper prompts.
    # The launchd plist at /Library/LaunchAgents/local.darwin-startup.plist is
    # regenerated on every rebuild with a Nix-store ProgramArguments hash. macOS
    # provenance tracking flags the changed executable, triggering a "security
    # permissions" dialog. Copying to a stable path decouples the plist contents
    # from Nix rebuilds.
    echo "Ensuring darwin-startup stable path..."
    DARWIN_STARTUP_DEST=/usr/local/bin/darwin-startup
    if ! cmp -s ${startupScript}/bin/darwin-startup "$DARWIN_STARTUP_DEST"; then
      cp -f ${startupScript}/bin/darwin-startup "$DARWIN_STARTUP_DEST"
      chmod 755 "$DARWIN_STARTUP_DEST"
    fi

    # Trigger user-level startup script now that the stable path exists.
    # It must run inside the user's gui launchd domain: run straight from this
    # (root) activation it inherits HOME=/var/root, which apps it starts
    # (sketchybar, Hammerspoon/NanoWM) then use to look up their config/state.
    # nix-darwin reloads changed agents with a plain root `launchctl load`,
    # which doesn't put them in the gui domain, and launchd keeps whatever
    # definition was loaded first. So re-bootstrap it into the gui domain on
    # every activation; RunAtLoad then runs it with the current plist.
    echo "Triggering user-level startup script via launchd..."
    USER_ID=$(id -u ${user})
    launchctl bootout "gui/$USER_ID/local.darwin-startup" 2>/dev/null || true
    launchctl bootstrap "gui/$USER_ID" /Library/LaunchAgents/local.darwin-startup.plist \
      || launchctl asuser "$USER_ID" sudo -u ${user} --set-home /bin/sh -c '/usr/local/bin/darwin-startup >> "$HOME/Library/Logs/darwin-startup.log" 2>&1'

    # vicinae-em-keepalive moved to a Home Manager agent (vicinae.nix). The
    # old nix-darwin one was loaded twice (system domain as root, and gui);
    # nix-darwin deletes its plist but would leave the gui copy loaded until
    # logout. Booting out a label that isn't loaded is a no-op.
    launchctl bootout "system/local.vicinae-em-keepalive" 2>/dev/null || true
    launchctl bootout "gui/$USER_ID/local.vicinae-em-keepalive" 2>/dev/null || true

    # Bootstrap a persistent local code-signing identity for kanata-nix so
    # Input Monitoring / Accessibility TCC grants survive future binary
    # updates. Ad-hoc signing ("codesign -s -") on a bare (non-bundled)
    # binary auto-generates a fresh identifier+CDHash on every signature, and
    # TCC pins its designated requirement to that CDHash - any rebuild that
    # changes the binary's content invalidates the existing grant. A
    # self-signed certificate anchors the designated requirement to
    # "identifier + certificate leaf" instead, which stays stable across
    # content changes. The key is generated locally, imported straight into
    # the System keychain, and never written to the repo or leaves this Mac -
    # each machine bootstraps (and trusts) its own local-only identity.
    KANATA_CODESIGN_IDENTITY="kanata-local-codesign"
    if ! security find-identity -v -p codesigning /Library/Keychains/System.keychain 2>/dev/null | grep -q "$KANATA_CODESIGN_IDENTITY"; then
      echo "Bootstrapping persistent local code-signing identity ($KANATA_CODESIGN_IDENTITY)..."
      CERT_DIR=$(mktemp -d)
      ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:2048 \
        -keyout "$CERT_DIR/key.pem" -out "$CERT_DIR/cert.pem" -days 3650 -nodes \
        -subj "/CN=$KANATA_CODESIGN_IDENTITY" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
      P12_PASS=$(${pkgs.openssl}/bin/openssl rand -base64 24)
      ${pkgs.openssl}/bin/openssl pkcs12 -export -legacy \
        -out "$CERT_DIR/cert.p12" -inkey "$CERT_DIR/key.pem" -in "$CERT_DIR/cert.pem" \
        -passout "pass:$P12_PASS" >/dev/null 2>&1
      # -T /usr/bin/codesign only (no -A): the private key must not be usable
      # by every application on the Mac without a prompt.
      security import "$CERT_DIR/cert.p12" -k /Library/Keychains/System.keychain -P "$P12_PASS" -T /usr/bin/codesign
      security add-trusted-cert -d -r trustRoot -p codeSign "$CERT_DIR/cert.pem"
      rm -rf "$CERT_DIR"
      echo "> Created and trusted $KANATA_CODESIGN_IDENTITY for local code signing."
    fi

    # Setup kanata stable path for Input Monitoring permissions
    # Binary update is opt-in to avoid unnecessary rebuild churn.
    # Signed with the persistent "kanata-local-codesign" identity (System keychain) so the
    # designated requirement is "identifier + certificate leaf", not a raw content hash -
    # Input Monitoring permission survives binary updates instead of needing to be re-granted.
    # To update kanata: touch ~/.config/kanata/update-kanata && darwin-rebuild switch
    #
    # The copy is a raw Mach-O binary, so its absolute dylib paths (libiconv) must
    # stay valid. Pin the source closure with a GC root; otherwise a later
    # nixpkgs update can collect libiconv and leave kanata-nix crashing in dyld.
    # Missing/broken copies are re-copied automatically so an ordinary switch
    # heals a collected closure; a healthy copy still only updates via the flag.
    echo "Ensuring kanata stable binary path for Input Monitoring permissions..."
    mkdir -p /usr/local/bin /nix/var/nix/gcroots
    KANATA_UPDATE_FLAG="/Users/${user}/.config/kanata/update-kanata"
    KANATA_GC_ROOT="/nix/var/nix/gcroots/kanata-nix"
    KANATA_LOCAL_BIN="/usr/local/bin/kanata-nix"
    KANATA_STATE=/var/db/nix-kanata-config.sha256
    KANATA_WAS_MISSING=0
    KANATA_RESTART=0
    [ -f "$KANATA_LOCAL_BIN" ] || KANATA_WAS_MISSING=1
    if [ -f "$KANATA_UPDATE_FLAG" ] || [ "$KANATA_WAS_MISSING" = 1 ] || [ ! -e "$KANATA_GC_ROOT" ] || ! "$KANATA_LOCAL_BIN" --version >/dev/null 2>&1; then
      echo "Copying kanata-nix binary and pinning its runtime closure..."
      # Pin before copying so the copy can never outlive its dylibs.
      if ! ln -sfn "${unstable.kanata}" "$KANATA_GC_ROOT"; then
        echo "ERROR: failed to pin kanata-nix runtime closure at $KANATA_GC_ROOT" >&2
        exit 1
      fi
      # Sign a new file and rename it into place: kanata may be running, and
      # overwriting a running Mach-O in place gets it killed for an invalid
      # code signature.
      KANATA_TMP="$KANATA_LOCAL_BIN.new.$$"
      if ! cp -f ${unstable.kanata}/bin/kanata "$KANATA_TMP" \
        || ! chmod 755 "$KANATA_TMP" \
        || ! { codesign --force -s "kanata-local-codesign" -i "local.kanata.kanata-nix" "$KANATA_TMP" 2>/dev/null || true; }; then
        rm -f "$KANATA_TMP" 2>/dev/null || true
        echo "ERROR: failed to install kanata-nix binary at $KANATA_LOCAL_BIN; update flag kept for retry" >&2
        exit 1
      fi
      # Invalidate the recorded config digest BEFORE installing the replacement
      # binary so an interruption before restart still forces a retry even with
      # no update flag. Refuse the install if invalidation fails.
      if ! rm -f "$KANATA_STATE"; then
        rm -f "$KANATA_TMP" 2>/dev/null || true
        echo "ERROR: failed to invalidate kanata configuration stamp at $KANATA_STATE; refusing to install replacement binary" >&2
        exit 1
      fi
      if ! mv -f "$KANATA_TMP" "$KANATA_LOCAL_BIN"; then
        rm -f "$KANATA_TMP" 2>/dev/null || true
        echo "ERROR: failed to install kanata-nix binary at $KANATA_LOCAL_BIN; update flag kept for retry" >&2
        exit 1
      fi
      KANATA_RESTART=1
      if [ "$KANATA_WAS_MISSING" = 1 ]; then
        echo "> Grant Input Monitoring permission to /usr/local/bin/kanata-nix in System Settings"
      fi
    else
      # Compare --version output rather than raw bytes: codesign embeds a
      # signature into the local copy after it's copied, so its bytes never
      # match the pristine (unsigned) store binary even when the version is
      # identical - a raw `cmp` here always false-positives on "update available".
      STORE_KANATA_VERSION=$(${unstable.kanata}/bin/kanata --version 2>/dev/null || echo "unknown")
      LOCAL_KANATA_VERSION=$("$KANATA_LOCAL_BIN" --version 2>/dev/null || echo "unknown")
      if [ "$STORE_KANATA_VERSION" != "$LOCAL_KANATA_VERSION" ]; then
        echo "> Kanata update available ($LOCAL_KANATA_VERSION -> $STORE_KANATA_VERSION) but NOT applied."
        echo "> To update: touch ~/.config/kanata/update-kanata && darwin-rebuild switch"
      fi
    fi

    # Restart kanata only for a new binary or a changed config: a restart
    # drops remapping for a moment, and kanata reads its config only at start.
    # The config is every .kbd in ~/.config/kanata and its shared/ includes,
    # plus which one is active, read as the user. (A changed daemon plist is
    # reloaded by nix-darwin itself.)
    if ! KANATA_SUM=$(asUser /bin/bash -c '
      cd "$HOME/.config/kanata" 2>/dev/null || exit 0
      readlink active_config.kbd
      for f in *.kbd shared/*.kbd; do
        if [ -f "$f" ]; then echo "$f"; cat "$f"; fi
      done
      exit 0
    ' | shasum -a 256 | cut -d" " -f1); then
      echo "ERROR: failed to compute the kanata configuration digest" >&2
      exit 1
    fi
    if [ -z "$KANATA_SUM" ]; then
      echo "ERROR: kanata configuration digest is empty" >&2
      exit 1
    fi
    if [ "$KANATA_SUM" != "$(cat "$KANATA_STATE" 2>/dev/null || true)" ]; then
      KANATA_RESTART=1
    fi
    if [ "$KANATA_RESTART" = 1 ]; then
      echo "Restarting kanata (new binary or config)..."
      KANATA_FAILED=0
      if ! ${kanataCtl}/bin/kanata-ctl restart; then
        echo "ERROR: kanata-ctl restart failed; will retry on the next activation" >&2
        KANATA_FAILED=1
      elif ! ${kanataCtl}/bin/kanata-ctl health >/dev/null 2>&1; then
        echo "ERROR: kanata restarted but is not ready; will retry on the next activation" >&2
        KANATA_FAILED=1
      else
        KANATA_TMP_STATE="$KANATA_STATE.new.$$"
        if printf '%s\n' "$KANATA_SUM" > "$KANATA_TMP_STATE" \
          && mv -f "$KANATA_TMP_STATE" "$KANATA_STATE"; then
          if ! asUser rm -f "$KANATA_UPDATE_FLAG"; then
            echo "ERROR: failed to clear $KANATA_UPDATE_FLAG after restart" >&2
            KANATA_FAILED=1
          fi
        else
          rm -f "$KANATA_TMP_STATE" 2>/dev/null || true
          echo "ERROR: failed to write the kanata configuration stamp $KANATA_STATE" >&2
          KANATA_FAILED=1
        fi
      fi
      if [ "$KANATA_FAILED" = 1 ]; then
        # Make the next activation retry even when only the binary changed.
        rm -f "$KANATA_STATE" 2>/dev/null || true
        exit 1
      fi
    fi

    # Power management (balanced: powernap off, wake-on-LAN off, TCPKeepAlive off).
    # Leave disablesleep untouched: `no-sleep on|off` manages that separately.
    echo "Applying power management settings..."
    pmset -b displaysleep 3 disksleep 10 sleep 10 powernap 0 womp 0 || true
    pmset -c displaysleep 10 disksleep 30 sleep 30 powernap 0 womp 0 || true
    pmset -a hibernatemode 3 standby 1 standbydelaylow 600 standbydelayhigh 3600 || true

    # Spotlight: exclude subdirectories by planting a .metadata_never_index marker.
    # mdutil -i off only works on volumes; for subdirs mds respects this file.
    echo "Excluding paths from Spotlight indexing..."
    for p in \
      "/Users/${user}/.cache" \
      "/Users/${user}/.colima" \
      "/Users/${user}/Library/Containers" \
      "/Users/${user}/Library/Caches" \
      "/Users/${user}/.m2" \
      "/Users/${user}/.gradle" \
      "/Users/${user}/.cargo" \
      "/Users/${user}/.rustup" \
      "/Users/${user}/.npm" \
      "/Users/${user}/.nix-profile" \
      "/opt/homebrew" \
      "/nix"; do
      [ -d "$p" ] && touch "$p/.metadata_never_index" 2>/dev/null || true
    done

    # Screenshot destination: `screencapture` silently writes to the Desktop when
    # the configured folder is missing, so create it here (as the user).
    echo "Preparing screenshot directory..."
    asUser mkdir -p "/Users/${user}/Documents/Screenshots" || true
  '';

  # Create /etc/zshrc that loads the nix-darwin environment.
  programs.zsh.enable = true;

  # Enable Remote Login (SSH), key-only. Nothing in this repo SSHes *into*
  # the Macs (sup-vm-hyprland and the linux-builder go Mac -> VM), and no
  # authorized key is managed here: add one with
  #   users.users.${user}.openssh.authorizedKeys.keys = [ "ssh-ed25519 ..." ];
  # (or ~/.ssh/authorized_keys, which sshd still reads) before relying on
  # it. sshd keeps the first value it reads; macOS' 100-macos.conf sorts
  # before 100-nix-darwin.conf but sets none of these.
  services.openssh = {
    enable = true;
    extraConfig = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
      AllowUsers ${user}
      MaxAuthTries 3
      LoginGraceTime 30
      X11Forwarding no
    '';
  };

  # Set Git commit hash for darwin-version.
  system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 5;

  # The platform the configuration will be used on.
  nixpkgs.hostPlatform = "aarch64-darwin";

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # System preferences
  system.defaults = {
    universalaccess = {
      # reduceTransparency = true;
      # OFF on purpose: while true, browsers report `prefers-reduced-motion: reduce`
      # and web apps (Weekenduo/Ionic), plus canvas-confetti, skip all animations.
      reduceMotion = false;
      mouseDriverCursorSize = 1.5;
      # Zoom: hold Control and scroll with two fingers (needs a re-login the first time)
      closeViewScrollWheelToggle = true;
    };
    CustomUserPreferences = {
      "NSGlobalDomain" = {
        NSGlassDiffusionSetting = true;
        SLSMenuBarUseBlurredAppearance = true;
        AppleAccentColor = 5; # Purple
        AppleHighlightColor = "0.968627 0.831373 1.000000 Purple";
        AppleLanguages = [
          "en-US"
          "de-DE"
          "ru-DE"
        ];
        AppleLocale = "en_US@rg=dezzzz";
      };
      # Zoom (Accessibility). Keys looked up in sushydev/nix-plist-manager.
      "com.apple.universalaccess" = {
        closeViewScrollWheelModifiersInt = 262144; # Control
        closeViewZoomMode = 0; # Full Screen (1 = Picture-in-Picture, 2 = Split Screen)
        closeViewPanningMode = 0; # Zoomed image moves continuously with pointer
        # Advanced…
        closeViewZoomScreenShareEnabledKey = true; # Show zoomed image while screen sharing
        closeViewQuickSwitchHotKeysEnabled = true; # Toggle between full screen and picture-in-picture
        closeViewPressOnReleaseOff = true; # Modifiers for temporary actions: Toggle zoom
        # "Use keyboard shortcuts to zoom" (⌥⌘8 on/off): hammerspoon/zoom-hold.lua sends ⌥⌘8
        # for hold-Control+Option-to-zoom.
        closeViewHotkeysEnabled = true;
        # Shortcuts for the options above (keyCode/charCode 65535 = modifiers only)
        closeViewCustomHotkeyKey = {
          AX_ZOOM_TOGGLE_FS_AND_PIP = { keyCode = 3; charCode = 102; modifiers = 1572864; }; # ⌥⌘F
          # Off (was ⌃⌥): macOS reacts to the modifiers alone, so every Ctrl+Alt hotkey zoomed
          # too. hammerspoon/zoom-hold.lua does it only when ⌃⌥ is held with no other key.
          AX_ZOOM_TEMP_TOGGLE = { keyCode = 65535; charCode = 65535; modifiers = 0; };
          AX_ZOOM_TEMP_DETACH = { keyCode = 65535; charCode = 65535; modifiers = 1310720; }; # ⌃⌘
          AX_ZOOM_FREEZE_PANNING = { keyCode = 65535; charCode = 65535; modifiers = 0; };
          AX_ZOOM_MONITOR_SELECTION = { keyCode = 65535; charCode = 65535; modifiers = 0; };
        };
      };
      # The Zoom scroll modifier also has to be set for both trackpad drivers
      "com.apple.AppleMultitouchTrackpad".HIDScrollZoomModifierMask = 262144;
      "com.apple.driver.AppleBluetoothMultitouch.trackpad".HIDScrollZoomModifierMask = 262144;
      "com.apple.sharingd".DiscoverableMode = "Off"; # AirDrop: No One
      "com.apple.AdLib".allowApplePersonalizedAdvertising = false;
      "com.apple.Safari" = {
        AutoFillPasswords = false;
        AutoFillFromiCloudKeychain = false;
      };
      "com.apple.batteryui.charging.mac" = {
        "com.apple.batteryui.charging.mac.prior.limit" = 80.0;
      };
      "com.apple.HIToolbox" = {
        AppleCurrentKeyboardLayoutInputSourceID = "com.apple.keylayout.US";
        AppleDictationAutoEnable = 1;
        AppleEnabledInputSources = [
          {
            InputSourceKind = "Keyboard Layout";
            "KeyboardLayout ID" = 0;
            "KeyboardLayout Name" = "U.S.";
          }
          {
            "Bundle ID" = "com.apple.CharacterPaletteIM";
            InputSourceKind = "Non Keyboard Input Method";
          }
          {
            InputSourceKind = "Keyboard Layout";
            "KeyboardLayout ID" = 19458;
            "KeyboardLayout Name" = "RussianWin";
          }
          {
            "Bundle ID" = "com.apple.inputmethod.ironwood";
            InputSourceKind = "Non Keyboard Input Method";
          }
        ];
        AppleFnUsageType = 1;
      };
      "com.apple.symbolichotkeys" = {
        AppleSymbolicHotKeys = {
          # Disable '^ + Space' for selecting the previous input source
          "60" = {
            enabled = false;
          };
          # Disable '^ + Option + Space' for selecting the next input source
          "61" = {
            enabled = false;
          };
          # Disable 'Cmd + Space' for Spotlight Search
          "64" = {
            enabled = false;
            # value = {
            #   parameters = [
            #     100
            #     2
            #     524288
            #   ]; # 'd' key (100), virtual key (2), Alt modifier (524288)
            #   type = "standard";
            # };
          };
          # Enable 'Cmd + Alt + Space' for Finder search window
          "65" = {
            enabled = true;
          };
        };
      };
      "com.apple.dock" = {
        enterMissionControlByTopWindowDrag = true;
        launchanim = false;
        "expose-animation-duration" = 0.1;
        "springboard-show-duration" = 0;
        "springboard-hide-duration" = 0;
        "springboard-page-duration" = 0;
      };
      "com.apple.finder" = {
        FK_AppCentricShowSidebar = true;
        AnimateWindowZoom = false;
      };
      "com.apple.desktopservices" = {
        DSDontWriteNetworkStores = true;
        DSDontWriteUSBStores = true;
      };
      "com.pilotmoon.scroll-reverser" = {
        ReverseMouse = false;
        ReverseTrackpad = true;
        InvertScrollingOn = true;
        ShowDiscreteScrollOptions = true;
      };
      # Mos only smooths; Scroll Reverser owns direction (including the
      # mouse/trackpad split). Keep Mos's reverse switches off so the two
      # don't double-invert.
      "com.caldis.Mos" = {
        smooth = true;
        smoothVertical = true;
        smoothHorizontal = true;
        reverse = false;
        reverseVertical = false;
        reverseHorizontal = false;
      };
      "com.sbmpost.AutoRaise" = {
        autoFocusDelay = 55;
        autoRaiseDelay = 0;
        enableOnLaunch = true;
        ignoreSpaceChanged = false;
      };
      "com.raycast.macos" = {
        navigationCommandStyleIdentifierKey = "vim";
        "fileSearch_fileSearchScope" = "kMDQueryScopeHome";
      };
      "com.doomlaser.cursorcerer" = {
        "idleHide" = 5.0;
        "enabled" = true;
      };
    };

    # Dock settings
    dock = {
      autohide = true;
      autohide-delay = 0.0;
      autohide-time-modifier = 0.2;
      orientation = "left";
      show-recents = false;
      static-only = true;
      tilesize = 48;
      expose-group-apps = true;
      mru-spaces = false;
      mineffect = "scale";
      wvous-tl-corner = 1;
      wvous-br-corner = 1;
      persistent-apps = [ ];
      persistent-others = [ ];
    };

    spaces = {
      spans-displays = true;
    };

    WindowManager = {
      EnableTiledWindowMargins = false;
    };

    # Finder settings
    finder = {
      AppleShowAllFiles = true;
      FXDefaultSearchScope = "SCcf"; # Search current folder
      ShowPathbar = true;
      ShowStatusBar = true;
      _FXShowPosixPathInTitle = true;
    };

    # Login window settings
    loginwindow = {
      GuestEnabled = false;
      SHOWFULLNAME = false;
    };

    # Menu bar settings
    menuExtraClock = {
      ShowAMPM = true;
      ShowDate = 0;
      ShowDayOfWeek = true;
    };

    # Screen Capture.
    # Needs an absolute path: `screencapture` does not expand `~`, and an
    # unresolvable path silently falls back to the Desktop.
    screencapture = {
      location = "/Users/${user}/Documents/Screenshots";
      type = "png";
      disable-shadow = true;
    };

    # Per-mode capture destinations (Screenshot app > Options). macOS stores a
    # separate path for screenshots and screen recordings, and those override
    # `screencapture.location` when present, so they must be kept in sync.
    CustomUserPreferences."com.apple.screencapture" = {
      location-last = "/Users/${user}/Documents/Screenshots";
      location-screenshot = "/Users/${user}/Documents/Screenshots";
      location-screenrecording = "/Users/${user}/Documents/Screenshots";
    };

    # NSGlobalDomain settings (system-wide preferences)
    NSGlobalDomain = {
      "com.apple.swipescrolldirection" = false; # true = natural scrolling
      "com.apple.trackpad.scaling" = 1.0;

      # Appearance
      AppleInterfaceStyle = "Dark";
      AppleInterfaceStyleSwitchesAutomatically = false;

      # Hide menu bar (for SketchyBar)
      _HIHideMenuBar = true;

      # Window appearance settings to minimize decorations
      # AppleReduceDesktopTinting = true;

      # Allow windows drag by any part
      NSWindowShouldDragOnGesture = true;
      NSAutomaticWindowAnimationsEnabled = false;

      # Minimize window decorations
      AppleShowScrollBars = "WhenScrolling";
      NSWindowResizeTime = 1.0e-3;

      # Reduce visual effects that add to window decorations
      NSUseAnimatedFocusRing = false;
      NSScrollAnimationEnabled = false;
      NSDocumentSaveNewDocumentsToCloud = false;

      # Keyboard
      AppleKeyboardUIMode = 3;
      ApplePressAndHoldEnabled = false;
      InitialKeyRepeat = 15;
      KeyRepeat = 2;

      # Spaces
      AppleSpacesSwitchOnActivate = true;
    };

    # Trackpad settings
    trackpad = {
      Clicking = true;
      Dragging = true;
      TrackpadRightClick = true;
      TrackpadThreeFingerDrag = false;
    };
  };

  # Keyboard settings (remapping handled by Kanata)
  system.keyboard = {
    enableKeyMapping = true;
    remapCapsLockToEscape = false;
  };

  # Security settings
  security.pam.services.sudo_local.touchIdAuth = true;
  security.pam.services.sudo_local.reattach = true;
}
