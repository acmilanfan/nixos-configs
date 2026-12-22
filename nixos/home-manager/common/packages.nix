{ pkgs, lib, ... }: {

  home.packages = with pkgs;
    [
      (writeShellScriptBin "ssh-add-login" (lib.readFile ./scripts/ssh-add-login.sh))
      (writeShellScriptBin "ns" (lib.readFile ./scripts/nixpkgs))
      (writeShellScriptBin "worktree-switch" (lib.readFile ./scripts/worktree-switch))
      (writeShellScriptBin "worktree-remove" (lib.readFile ./scripts/worktree-remove))
      (writeShellScriptBin "ai-agent-list" (lib.readFile ./scripts/ai-agent-list))
      (writeShellScriptBin "tmux-focus-pane" (lib.readFile ./scripts/tmux-focus-pane))
      # Plane (app.plane.so). The PyPI package and its command name differ,
      # hence --from. Pinned like mcp-jenkins in pypi-pins.json (bumped by a
      # bare `up`); uvx caches the environment.
      # Credentials come from ai-env.sh (PLANE_API_KEY, PLANE_WORKSPACE_SLUG).
      (writeShellScriptBin "plane" ''
        exec ${uv}/bin/uvx --from plane-cli@${(lib.importJSON ./pypi-pins.json).plane-cli} plane "$@"
      '')
      (writeShellApplication {
        name = "pypi-pins";
        runtimeInputs = [ curl git jq ];
        text = lib.readFile ./scripts/pypi-pins;
      })
      (writeShellScriptBin "wt-setup" (lib.readFile ./scripts/wt-setup))
      (writeShellApplication {
        name = "pins";
        runtimeInputs = [ git jq ];
        text = lib.readFile ./scripts/pins;
      })
      (writeShellApplication {
        name = "prefetch-wd-org-sync";
        runtimeInputs = [ jq nix ];
        text = lib.readFile ./scripts/prefetch-wd-org-sync;
      })
      (writeShellApplication {
        name = "agent-checkpoint";
        runtimeInputs = [ git jq ];
        text = lib.readFile ./scripts/agent-checkpoint;
      })
      # Python-backed AI tools: bundle the .py with its wrapper so the store
      # package is self-contained (uvx provides the `openai` SDK at runtime).
      (stdenv.mkDerivation {
        pname = "ai-bench";
        version = "0.1.0";
        dontUnpack = true;
        installPhase = ''
          mkdir -p $out/bin
          install -m755 ${./scripts/ai-bench} $out/bin/ai-bench
          install -m644 ${./scripts/qwen38-bench.py} $out/bin/qwen38-bench.py
        '';
      })
      (stdenv.mkDerivation {
        pname = "omlx-context-probe";
        version = "0.1.0";
        dontUnpack = true;
        installPhase = ''
          mkdir -p $out/bin
          install -m755 ${./scripts/omlx-context-probe} $out/bin/omlx-context-probe
          install -m644 ${./scripts/omlx-context-probe.py} $out/bin/omlx-context-probe.py
        '';
      })
      # bench-llm / llm-tap supersede ai-bench + omlx-context-probe above,
      # whose prompt-processing numbers are invalid (deterministic prompts hit
      # the engine prefix cache, so TTFT measured a cache hit, not a prefill).
      # See docs/superpowers/specs/2026-08-19-local-llm-prefill-design.md.
      # Stdlib-only, so no uvx/openai runtime dependency.
      (writers.writePython3Bin "bench-llm" { flakeIgnore = [ "E501" ]; }
        (lib.readFile ./scripts/bench-llm.py))
      (writers.writePython3Bin "llm-tap" { flakeIgnore = [ "E501" ]; }
        (lib.readFile ./scripts/llm-tap.py))
      httpie
      nixfmt
      htop
      yt-dlp # also the Vicinae video-downloader extension on macOS
      clinfo
      jq
      xreal-cli # XREAL glasses control (hardware profiles; host side is per-OS)
      wd-org-bridge # Weekenduo Org sync bridge (source: github:acmilanfan/wd-org-sync)
      scrcpy
      pandoc
      btop
      qmk
      bat
      sops
      age
      ssh-to-age
    ] ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      kitty # macOS uses the Homebrew cask (darwin/common.nix)
      (writeShellScriptBin "ssh-askpass" ''
        ${pkgs.zenity}/bin/zenity --password --title="SSH Password"
      '')
      (writeShellScriptBin "screen-toggle"
        (lib.readFile ./scripts/screen-toggle))
      # XREAL hardware profile + Hyprland host mode in one command. The
      # macOS version lives in home-darwin.nix and uses Crisp.
      (writeShellScriptBin "glasses-mode"
        (lib.readFile ../../common/scripts/glasses-mode-linux))
      (writeShellScriptBin "touch-toggle" (lib.readFile ./scripts/touch-toggle))
      (writeShellScriptBin "try-lock" (lib.readFile ./scripts/try-lock))
      (python3.withPackages (ps: with ps; [ evdev ]))
      qmk-udev-rules
      vlc
      google-chrome
      xdg-utils # xdg-open for the bridge's interactive browser login on Linux
      android-tools
      mpv
      audacious
      calibre
      libreoffice
      pcmanfm
      arandr
      kdePackages.partitionmanager
      kdePackages.konsole
      kdePackages.dolphin
      networkmanagerapplet
      imv
      grim
      slurp
      playerctl
      pavucontrol
      lm_sensors
      zenity
      onboard
    ] ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
      # Keyboard-input debugging / rescue tools. kb-taps is a lazy-compiled
      # Swift binary (CoreGraphics event tap enumeration); kb-rescue kills
      # processes holding active key-swallowing taps. See scripts/kb-rescue
      # for the AutoRaise incident that motivated them.
      (stdenv.mkDerivation {
        pname = "kb-taps";
        version = "0.1.0";
        dontUnpack = true;
        installPhase = ''
          mkdir -p $out/bin $out/share
          install -m755 ${./scripts/kb-taps} $out/bin/kb-taps
          install -m644 ${./scripts/kb-taps.swift} $out/share/kb-taps.swift
        '';
      })
      (writeShellScriptBin "kb-rescue" (lib.readFile ./scripts/kb-rescue))
    ] ++ lib.optionals (pkgs.stdenv.hostPlatform.system == "x86_64-linux") [
      # Real-hardware/gaming-focused packages that either only support
      # x86_64-linux (vial, libstrangle via lutris) or are meaningless on a VM
      # (thinkfan: real ThinkPad fan control; alsa-scarlett-gui: USB audio
      # interface hardware).
      vial
      lutris
      wineWow64Packages.full
      winetricks
      thinkfan
      proton-vpn
      alsa-scarlett-gui
    ];

  # TODO move
  programs.lf = {
    enable = true;
    previewer.source = pkgs.writeShellScript "bat-preview" ''
      #!/bin/sh
      file="$1"
      [ -d "$file" ] && exit 1
      bat --theme=nightfox --style=plain --color=always "$file"
    '';
    settings = { preview = true; };
  };

  programs.nix-search-tv = {
    enable = true;
  };

  home.file = {
    # XREAL hardware profiles; the macOS host side lives in home-darwin.nix,
    # while Linux hosts use the same hardware profiles and compositor manually.
    ".config/xreal/profiles.toml".source = ../../common/xreal-profiles.toml;

    # ships with the nightfox plugin, so it moves with nixpkgs
    ".config/bat/themes/nightfox.tmTheme".source =
      "${pkgs.vimPlugins.nightfox-nvim}/extra/nightfox/nightfox.tmTheme";

    ".config/bat/config".text = ''
      --theme=nightfox
    '';
  };

}
