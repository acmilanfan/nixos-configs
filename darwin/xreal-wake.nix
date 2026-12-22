{ config, lib, pkgs, ... }:

# mac-home only (imported by darwin/mac-home.nix): wake a lid-closed MacBook
# from battery sleep when XREAL One-series glasses are plugged into USB-C,
# light the glasses display without waking the internal panel, and sleep again
# after unplug. See docs/xreal-wake.md.
#
# macOS powerd's canSustainFullWake requires AC, an open lid, or an assertion
# carrying AppliesOnLidClose. The only non-AC, non-entitlement path found is a
# local authenticated Screen Sharing session: screensharingd records the user
# activity with AppliesOnLidClose. This module manages the hidden xrealwake
# account (random password from sops), enables Screen Sharing on mac-home only,
# and runs the USB watcher as a root LaunchDaemon. Because Screen Sharing logs
# the hidden account into a separate GUI session that would otherwise remain
# the reported console user and suppress the primary user's Handoff/Universal
# Control advertising, the watcher logs out only that xrealwake GUI session on
# detach/startup/exit and verifies console ownership clears. On macOS 27 that
# off-console logout can leave the write-protected dynamic-store console user
# stale; the watcher then fails closed and logs that a reboot is required.

let
  user = "xrealwake";
  uid = 598;
  home = "/Users/${user}";
  primaryUser = config.system.primaryUser;

  # Pinned Karabiner-DriverKit-VirtualHIDDevice v6.8.0 headers for the virtual
  # keyboard tickle helper. The client library is header-only.
  karabinerSrc = pkgs.fetchFromGitHub {
    owner = "pqrs-org";
    repo = "Karabiner-DriverKit-VirtualHIDDevice";
    rev = "c946e1458e8c1692a39511e62b8c0408928a0aa8";
    hash = "sha256-avb81TIXdgUd5p3DV0KsnW7+GcLF4pl9fxmmReY0xJY=";
  };

  xrealPm = pkgs.stdenv.mkDerivation {
    pname = "xreal-pm";
    version = "1.0.0";
    dontUnpack = true;
    buildPhase = ''
      runHook preBuild
      $CC -O2 -Wall -Wextra -Werror \
        -framework CoreFoundation -framework IOKit \
        -o xreal-pm ${./xreal-wake/xreal-pm.c}
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -d "$out/bin"
      install -m 755 xreal-pm "$out/bin/xreal-pm"
      runHook postInstall
    '';
    meta = {
      description = "RootDomain wake/release helper for the XREAL wake daemon";
      platforms = lib.platforms.darwin;
    };
  };

  hidTickle = pkgs.stdenv.mkDerivation {
    pname = "xreal-wake-hid-tickle";
    version = "6.8.0";
    dontUnpack = true;
    buildPhase = ''
      runHook preBuild
      $CXX -std=gnu++2a -O2 -Wall -Werror \
        -I ${karabinerSrc}/include \
        -I ${karabinerSrc}/vendor/vendor/include \
        ${./xreal-wake/hid-tickle.cpp} \
        -framework Foundation -framework IOKit \
        -o xreal-hid-tickle
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -d "$out/bin"
      install -m 755 xreal-hid-tickle "$out/bin/xreal-hid-tickle"
      runHook postInstall
    '';
    meta = {
      description = "Synthetic F19 tap helper for the XREAL wake daemon";
      platforms = lib.platforms.darwin;
    };
  };

  authHelper = pkgs.writeTextFile {
    name = "xreal-wake-auth";
    destination = "/bin/xreal-wake-auth";
    executable = true;
    text = ''
      #!${pkgs.python3}/bin/python3
    '' + builtins.readFile ./xreal-wake/auth.py;
  };

  probe = pkgs.writeShellScriptBin "xreal-wake-probe" (
    builtins.replaceStrings
      [ "@XREAL_PM@" "@XREAL_HID@" "@XREAL_AUTH@" "@XREAL_UID@" ]
      [
        "${xrealPm}/bin/xreal-pm"
        "${hidTickle}/bin/xreal-hid-tickle"
        "${authHelper}/bin/xreal-wake-auth"
        (toString uid)
      ]
      (builtins.readFile ./scripts/xreal-wake-probe.sh)
  );

  # One-time migration from the throwaway local.xreal-wake-probe LaunchDaemon
  # (and its /usr/local/libexec helpers and root password file). Runs in
  # preActivation, before nix-darwin loads the new daemon, so two watchers never
  # race over SleepDisabled. Skips entirely once the old artifacts are gone.
  legacyCleanup = ''
    # Retire the throwaway XREAL wake probe if this host ran it.
    (
      set -eu
      legacy_label=local.xreal-wake-probe
      legacy_plist=/Library/LaunchDaemons/local.xreal-wake-probe.plist
      legacy_bin=/usr/local/libexec/xreal-wake-probe
      legacy_pm=/usr/local/libexec/xreal-pm
      legacy_hid=/usr/local/libexec/karabiner-tickle
      legacy_auth=/usr/local/libexec/xreal-ss-hold
      legacy_state=/var/db/xreal-wake-probe.state
      legacy_pid=/var/db/xreal-wake-probe.ss-pid

      legacy_found=0
      for p in "$legacy_plist" "$legacy_bin" "$legacy_pm" "$legacy_hid" \
               "$legacy_auth" "$legacy_state" "$legacy_pid" \
               /var/db/xreal-wake-probe; do
        if [ -e "$p" ] || [ -L "$p" ]; then
          legacy_found=1
        fi
      done
      if /bin/launchctl print "system/$legacy_label" >/dev/null 2>&1; then
        legacy_found=1
      fi
      if [ "$legacy_found" = 0 ]; then
        exit 0
      fi

      for p in /usr/local /usr/local/libexec /Library /Library/LaunchDaemons /var/db; do
        if [ -L "$p" ]; then
          echo "xreal-wake: refusing symlinked legacy path $p" >&2
          exit 1
        fi
      done
      for p in "$legacy_plist" "$legacy_bin" "$legacy_pm" "$legacy_hid" \
               "$legacy_auth" "$legacy_state" "$legacy_pid" \
               /var/db/xreal-wake-probe /var/db/xreal-wake-probe/password; do
        if [ -L "$p" ]; then
          echo "xreal-wake: refusing symlink $p" >&2
          exit 1
        fi
      done

      if /bin/launchctl print "system/$legacy_label" >/dev/null 2>&1 ||
         /usr/bin/pgrep -f "$legacy_bin" >/dev/null 2>&1; then
        echo "Stopping the old XREAL wake probe..." >&2
        /bin/launchctl bootout "system/$legacy_label" >/dev/null 2>&1 || true
        i=0
        while /bin/launchctl print "system/$legacy_label" >/dev/null 2>&1 ||
              /usr/bin/pgrep -f "$legacy_bin" >/dev/null 2>&1; do
          i=$((i + 1))
          if [ "$i" -ge 20 ]; then
            echo "xreal-wake: old probe did not stop; leaving its files in place" >&2
            exit 1
          fi
          /bin/sleep 0.5
        done
      fi

      # If the old probe died abruptly, stop a leftover auth helper only when
      # its argv contains the exact old helper path and the process is root.
      for pid in $(/usr/bin/pgrep -f "$legacy_auth" 2>/dev/null || true); do
        cmd=$(/bin/ps -p "$pid" -ww -o command= 2>/dev/null || true)
        proc_uid=$(/bin/ps -p "$pid" -o uid= 2>/dev/null | /usr/bin/tr -d '[:space:]' || true)
        case " $cmd " in
          *" $legacy_auth "*) ;;
          *) continue ;;
        esac
        if [ "$proc_uid" != 0 ]; then
          continue
        fi
        /bin/kill -TERM "$pid" 2>/dev/null || true
        i=0
        while /bin/kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do
          /bin/sleep 0.1
          i=$((i + 1))
        done
        if /bin/kill -0 "$pid" 2>/dev/null; then
          cmd=$(/bin/ps -p "$pid" -ww -o command= 2>/dev/null || true)
          proc_uid=$(/bin/ps -p "$pid" -o uid= 2>/dev/null | /usr/bin/tr -d '[:space:]' || true)
          case " $cmd " in
            *" $legacy_auth "*)
              if [ "$proc_uid" = 0 ]; then
                /bin/kill -KILL "$pid" 2>/dev/null || true
              fi
              ;;
          esac
        fi
      done

      if [ -f "$legacy_state" ]; then
        orig=$(/usr/bin/tr -d '[:space:]' < "$legacy_state" 2>/dev/null || true)
        case "$orig" in
          0 | 1)
            # Use the immutable Nix-built release helper, never the mutable
            # /usr/local copy, when reconciling an old saved state. Keep the
            # state and legacy files unless both release and pmset restore
            # succeed.
            if ! ${xrealPm}/bin/xreal-pm release >/dev/null 2>&1; then
              echo "xreal-wake: failed to release RootDomain from old probe; keeping $legacy_state" >&2
              exit 1
            fi
            /usr/bin/pmset -a disablesleep "$orig" >/dev/null 2>&1 || true
            now=$(/usr/bin/pmset -g 2>/dev/null | /usr/bin/awk '/SleepDisabled/ {print $2; exit}')
            if [ "$now" != "$orig" ]; then
              echo "xreal-wake: could not restore SleepDisabled=$orig from old probe (now ''${now:-unknown}); keeping $legacy_state" >&2
              exit 1
            fi
            echo "Restored SleepDisabled=$orig from the old XREAL wake probe." >&2
            /bin/rm -f "$legacy_state"
            ;;
          *)
            echo "xreal-wake: old probe state file has an invalid value; keeping $legacy_state" >&2
            exit 1
            ;;
        esac
      fi

      /bin/rm -f "$legacy_plist" "$legacy_bin" "$legacy_pm" "$legacy_hid" \
        "$legacy_auth" "$legacy_pid"
      if [ -d /var/db/xreal-wake-probe ]; then
        /bin/rm -f /var/db/xreal-wake-probe/password
        /bin/rmdir /var/db/xreal-wake-probe 2>/dev/null || true
      fi
    )
  '';

  # Runs after sops-nix's postActivation installScript (mkAfter = priority 1500)
  # so /run/secrets/xrealwake/password is available.
  setupEnv = ''
    # Verify the declared hidden account, configure the Screen Sharing ACL,
    # enable Screen Sharing on this host, and sync the password through a TTY
    # prompt (never argv).
    (
      set -eu
      uid_owners=$(/usr/bin/dscl . -list /Users UniqueID 2>/dev/null |
        /usr/bin/awk '$2 == ${toString uid} {print $1}')
      if [ "$uid_owners" != "${user}" ]; then
        echo "xreal-wake: UID ${toString uid} must belong only to ${user} (found: ''${uid_owners:-none}); aborting" >&2
        exit 1
      fi
      actual_uid=$(/usr/bin/id -u ${lib.escapeShellArg user} 2>/dev/null || true)
      if [ "$actual_uid" != "${toString uid}" ]; then
        echo "xreal-wake: ${user} has unexpected UID ''${actual_uid:-missing}; aborting" >&2
        exit 1
      fi
      actual_gid=$(/usr/bin/dscl . -read ${lib.escapeShellArg home} PrimaryGroupID 2>/dev/null |
        /usr/bin/awk '{print $2}')
      if [ "$actual_gid" != "20" ]; then
        echo "xreal-wake: ${user} has unexpected primary GID ''${actual_gid:-missing}; aborting" >&2
        exit 1
      fi
      actual_home=$(/usr/bin/dscl . -read ${lib.escapeShellArg home} NFSHomeDirectory 2>/dev/null |
        /usr/bin/awk '{print $2}')
      if [ "$actual_home" != ${lib.escapeShellArg home} ]; then
        echo "xreal-wake: ${user} has unexpected home ''${actual_home:-missing}; aborting" >&2
        exit 1
      fi
      actual_shell=$(/usr/bin/dscl . -read ${lib.escapeShellArg home} UserShell 2>/dev/null |
        /usr/bin/awk '{print $2}')
      if [ "$actual_shell" != "/bin/bash" ]; then
        echo "xreal-wake: ${user} has unexpected shell ''${actual_shell:-missing}; aborting" >&2
        exit 1
      fi
      admin_members=$(/usr/bin/dscl . -read /Groups/admin GroupMembership 2>/dev/null || true)
      if printf '%s\n' "$admin_members" | /usr/bin/grep -qw ${lib.escapeShellArg user} ||
         /usr/bin/id -Gn ${lib.escapeShellArg user} 2>/dev/null | /usr/bin/tr ' ' '\n' | /usr/bin/grep -qx admin; then
        echo "xreal-wake: ${user} must not be an administrator; aborting" >&2
        exit 1
      fi
      /usr/bin/dscl . -create ${lib.escapeShellArg home} IsHidden 1
      hidden=$(/usr/bin/dscl . -read ${lib.escapeShellArg home} IsHidden 2>/dev/null |
        /usr/bin/grep -o '[01]' | /usr/bin/tail -n 1 || true)
      if [ "$hidden" != "1" ]; then
        echo "xreal-wake: could not keep ${user} hidden; aborting" >&2
        exit 1
      fi

      # Provision/verify the password before granting ACL access or enabling
      # the host-wide Screen Sharing service.
      password_file=/run/secrets/xrealwake/password
      if [ ! -s "$password_file" ]; then
        echo "xreal-wake: sops did not render $password_file; cannot set ${user} password" >&2
        exit 1
      fi
      if ! ${pkgs.python3}/bin/python3 ${./xreal-wake/set_password.py} ${lib.escapeShellArg home} < "$password_file"; then
        echo "xreal-wake: failed to set ${user} password from sops" >&2
        exit 1
      fi

      for log_file in /var/log/xreal-wake.log /var/log/xreal-wake.err.log; do
        if [ -L "$log_file" ]; then
          echo "xreal-wake: refusing symlink log file $log_file" >&2
          exit 1
        fi
        if [ -e "$log_file" ]; then
          if [ ! -f "$log_file" ]; then
            echo "xreal-wake: log path is not a regular file: $log_file" >&2
            exit 1
          fi
          /bin/chmod 600 "$log_file"
        else
          /usr/bin/install -m 0600 -o root -g wheel /dev/null "$log_file"
        fi
      done

      acl_group=com.apple.access_screensharing
      if ! /usr/bin/dscl . -read "/Groups/$acl_group" >/dev/null 2>&1; then
        echo "Creating Screen Sharing ACL group..." >&2
        /usr/sbin/dseditgroup -o create -r "Screensharing Service ACL" "$acl_group"
      fi
      membership=$(/usr/bin/dscl . -read "/Groups/$acl_group" GroupMembership 2>/dev/null || true)
      for member in ${lib.escapeShellArgs ([ user ] ++ lib.optional (primaryUser != null) primaryUser)}; do
        if ! printf '%s\n' "$membership" | /usr/bin/grep -qw "$member"; then
          echo "Adding $member to $acl_group..." >&2
          /usr/sbin/dseditgroup -o edit -a "$member" -t user "$acl_group"
        fi
      done

      /bin/launchctl enable system/com.apple.screensharing
      if ! /bin/launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
        /bin/launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist
      fi
      if ! /bin/launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
        echo "xreal-wake: Screen Sharing service failed to load" >&2
        exit 1
      fi
    )
  '';
in
{
  imports = [ ./system-sops.nix ];

  assertions = [
    {
      assertion = primaryUser != null && primaryUser != user;
      message = "xreal-wake must not use the primary desktop user for the Screen Sharing wake account.";
    }
    {
      assertion = uid >= 501;
      message = "xreal-wake UID must be a non-system UID (>= 501).";
    }
  ];

  # Hidden non-admin account used only for localhost Screen Sharing
  # authentication. Its password is synchronised from sops below.
  users.knownUsers = [ user ];
  users.users.${user} = {
    inherit uid;
    gid = 20;
    inherit home;
    createHome = true;
    isHidden = true;
    description = "XREAL Screen Sharing Wake";
    shell = "/bin/bash";
  };

  sops.secrets."xrealwake/password" = {
    mode = "0400";
  };

  launchd.daemons.xreal-wake = {
    command = "${probe}/bin/xreal-wake-probe";
    serviceConfig = {
      Label = "local.xreal-wake";
      RunAtLoad = true;
      KeepAlive = true;
      ProcessType = "Background";
      ExitTimeOut = 60;
      ThrottleInterval = 10;
      Umask = 63;
      StandardOutPath = "/var/log/xreal-wake.err.log";
      StandardErrorPath = "/var/log/xreal-wake.err.log";
    };
  };

  system.activationScripts.preActivation.text = lib.mkBefore legacyCleanup;
  system.activationScripts.postActivation.text = lib.mkOrder 2000 setupEnv;
}
