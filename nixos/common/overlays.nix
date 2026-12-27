{ inputs }:
final: prev: {
  nvim-opener = final.callPackage ./pkgs/nvim-opener.nix {
    inherit (final) apple-sdk_14;
  };

  # ffmpeg-python's test suite calls the ffmpeg binary which gets SIGKILL'd
  # under the macOS nix sandbox (aarch64-darwin). Skip checks to unblock
  # the gftools → jetbrains-mono → fonts build chain. Darwin only: on Linux
  # the override would just turn every python3 dependant into a local build.
  python3 = if !final.stdenv.hostPlatform.isDarwin then prev.python3 else prev.python3.override {
    packageOverrides = _pyFinal: pyPrev: {
      ffmpeg-python = pyPrev.ffmpeg-python.overrideAttrs (_: {
        doCheck = false;
        doInstallCheck = false;
      });
    };
  };
  python3Packages = if !final.stdenv.hostPlatform.isDarwin then prev.python3Packages else final.python3.pkgs;
  warpd = if final.stdenv.hostPlatform.isDarwin
    then final.callPackage ./pkgs/warpd.nix { }
    else prev.warpd;
  blueutil-tui = if final.stdenv.hostPlatform.isDarwin
    then final.callPackage ./pkgs/blueutil-tui.nix { src = inputs.blueutil-tui; }
    else prev.blueutil-tui or null;

  # arrow-azurefs-test tries to send Azure SDK telemetry over HTTPS
  # but the sandbox has no CA certs, causing "unable to get local issuer certificate"
  # (macOS sandbox; Linux uses the cached upstream build).
  arrow-cpp = if !final.stdenv.hostPlatform.isDarwin then prev.arrow-cpp else prev.arrow-cpp.overrideAttrs (old: {
    installCheckPhase = builtins.replaceStrings
      [ "--exclude-regex '^(" ]
      [ "--exclude-regex '^(arrow-azurefs-test|" ]
      old.installCheckPhase;
  });

  # macOS 26+ bash links CoreFoundation through its bundled gettext, and the
  # preferred-language lookup is not fork-safe: forked shells intermittently
  # die with SIGSEGV (NixOS/nixpkgs#570561). gitlab-runner's tests spawn many
  # short-lived shells, so run its checks under the C locale, which skips the
  # CoreFoundation lookup. Drop once nixpkgs#588798 lands.
  gitlab-runner = if !final.stdenv.hostPlatform.isDarwin then prev.gitlab-runner else prev.gitlab-runner.overrideAttrs (old: {
    preCheck = (old.preCheck or "") + ''
      export LC_ALL=C
    '';
  });

  # IOSurfaceRef is already a pointer type. Fix the extra indirection that
  # Clang rejects when building gfxstream for Colima's krunkit backend.
  gfxstream =
    if final.stdenv.hostPlatform.isDarwin && prev.gfxstream.version == "0.1.2" then
      prev.gfxstream.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace host/gl/glestranslator/EGL/MacNative.m \
            --replace-fail 'IOSurfaceRef* surface = (IOSurfaceRef*)iosurface;' \
                           'IOSurfaceRef surface = (IOSurfaceRef)iosurface;'
        '';
      })
    else
      prev.gfxstream;

  # pass-otp's label regex leaves BASH_REMATCH[4] empty for bare labels such as
  # otpauth://totp/alice@example.com, so `pass otp` dies "missing accountname".
  # Make the inner capture non-optional; group numbering is unchanged.
  passExtensions = prev.passExtensions // {
    pass-otp = prev.passExtensions.pass-otp.overrideAttrs (old: {
      patchPhase = (old.patchPhase or "") + ''
        substituteInPlace otp.bash \
          --replace-fail '(([^:?]+)?(:([^:?]*))?)' '(([^:?]*)(:([^:?]*))?)'
      '';
    });
  };

  syncmon = final.callPackage ./pkgs/syncmon.nix { };

  tg2kobo = final.callPackage ./pkgs/tg2kobo.nix { };

  wd-org-bridge = final.callPackage ./pkgs/wd-org-bridge.nix { src = inputs.wd-org-sync; };

  xreal-cli = final.callPackage ./pkgs/xreal-cli.nix { };

  yb-touchpad = final.callPackage ./pkgs/yb-touchpad.nix { };

  # nwg-dock 0.4.11 focuses through Hyprland's Lua dispatcher, which warps
  # the pointer to the window centre. Restore the pointer after a dock click.
  nwg-dock-hyprland =
    if final.stdenv.hostPlatform.isLinux && prev.nwg-dock-hyprland.version == "0.4.11" then
      prev.nwg-dock-hyprland.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./pkgs/nwg-dock-hyprland/keep-cursor.patch ];
      })
    else
      prev.nwg-dock-hyprland;

  # Top-anchored wvkbd for the Yoga Book virtual-keyboard mode.
  wvkbd-top = prev.wvkbd.overrideAttrs (old: {
    pname = "wvkbd-top";
    patches = (old.patches or [ ]) ++ [ ./pkgs/wvkbd-top.patch ];
  });

  youtube-org = final.callPackage ./pkgs/youtube-org.nix { };

  opencode-telegram-bot = final.callPackage ./pkgs/opencode-telegram-bot.nix { };

  opencode-agent-memory = final.callPackage ./pkgs/opencode-agent-memory { };

  opencode = final.callPackage ./pkgs/opencode.nix { inherit inputs; };

  # Source build with the TUI reconnect-retry fix (upstream PR #59543).
  # Linux keeps the pinned prebuilt binary until the fix is released.
  opencode2-patched =
    if final.stdenv.hostPlatform.isDarwin
    then final.callPackage ./pkgs/opencode2-patched { }
    else throw "opencode2-patched is only built on aarch64-darwin";

  mtplx = if final.stdenv.hostPlatform.isDarwin
    then final.callPackage ./pkgs/mtplx { inherit inputs; }
    else prev.mtplx or null;
}
