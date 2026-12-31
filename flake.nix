{
  nixConfig = {
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
  };

  inputs = {
    # Copy the private secrets submodule into the flake source, so
    # ./secrets/secrets.nix and secrets.yaml resolve without --impure.
    self.submodules = true;

    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    unstable-nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # The Linux builder VM is pinned by its own lock so `up`/`sup` never
    # rebuild it; `linux-builder-update` moves it explicitly.
    linux-builder.url = "path:./linux-builder";
    musnix.url = "github:musnix/musnix/master";
    musnix.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    auto-cpufreq = {
      url = "github:AdnanHodzic/auto-cpufreq";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-homebrew = {
      url = "github:zhaofengli/nix-homebrew";
      inputs.brew-src.follows = "homebrew-brew";
    };

    # Keep the Homebrew engine in step with tap DSL changes rather than
    # relying on nix-homebrew's older release-tagged brew-src input.
    homebrew-brew = { url = "github:Homebrew/brew"; flake = false; };

    # Homebrew definitions are pinned alongside Nix packages. Update these
    # inputs explicitly, then rebuild; `brew update` does not manage them.
    homebrew-core = { url = "github:homebrew/homebrew-core"; flake = false; };
    homebrew-cask = { url = "github:homebrew/homebrew-cask"; flake = false; };
    homebrew-formulae = { url = "github:FelixKratz/homebrew-formulae"; flake = false; };
    homebrew-autoraise = { url = "github:Dimentium/homebrew-autoraise"; flake = false; };
    homebrew-k06a = { url = "github:k06a/homebrew-tap"; flake = false; };
    homebrew-omlx = { url = "github:jundot/omlx"; flake = false; };

    vicinae-extensions = {
      url = "github:vicinaehq/extensions";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # `gf` CLI used by the Vicinae fuzzy-files extension. The published
    # v0.1.0 macOS release binary is broken (prints no results), so build it
    # from source via its flake.
    goldfish = {
      url = "github:sameoldlab/goldfish";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vicinae = {
      url = "github:vicinaehq/vicinae";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Runtime-decrypted secrets (age/GPG-encrypted secrets.yaml in the
    # secrets submodule). Values never enter /nix/store.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
    };

    nixpkgs-howdy = {
      url = "github:fufexan/nixpkgs/howdy";
    };

    # Cypress 13.17.0 for the Linux CI runner; kept separate from the main
    # nixpkgs so the suite's tested version does not force an upgrade.
    nixpkgs-cypress.url = "github:NixOS/nixpkgs/076e8c6678d8c54204abcb4b1b14c366835a58bb";

    mcp-nixos = {
      url = "github:utensils/mcp-nixos";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
    };

    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
    };

    # Plain sources (flake = false) for plugins/packages built in this repo.
    # flake.lock pins them; `pins outdated` / `pins update [name...]` bumps
    # only these, leaving nixpkgs and the other flakes alone.
    tmux-agent-indicator = { url = "github:accessd/tmux-agent-indicator"; flake = false; };
    tmux-resurrect = { url = "github:tmux-plugins/tmux-resurrect"; flake = false; };
    telescope-orgmode = { url = "github:nvim-orgmode/telescope-orgmode.nvim"; flake = false; };
    org-bullets = { url = "github:nvim-orgmode/org-bullets.nvim"; flake = false; };
    nvim-macroni = { url = "github:jesseleite/nvim-macroni"; flake = false; };
    lsplinks-nvim = { url = "github:icholy/lsplinks.nvim"; flake = false; };
    nvim-java = { url = "github:nvim-java/nvim-java"; flake = false; };
    nvim-java-core = { url = "github:nvim-java/nvim-java-core"; flake = false; };
    nvim-java-dap = { url = "github:nvim-java/nvim-java-dap"; flake = false; };
    nvim-java-refactor = { url = "github:nvim-java/nvim-java-refactor"; flake = false; };
    nvim-java-test = { url = "github:nvim-java/nvim-java-test"; flake = false; };
    lua-async = { url = "github:nvim-java/lua-async"; flake = false; };
    spring-boot-nvim = { url = "github:JavaHello/spring-boot.nvim"; flake = false; };
    blueutil-tui = { url = "github:zaloog/blueutil-tui"; flake = false; };
    vimmode-spoon = { url = "github:dbalatero/VimMode.spoon"; flake = false; };
    # Only its common.js (getRegExpSites), to compile block patterns for the
    # managed-storage file (nixos/home-manager/common/firefox-managed-storage.nix).
    leechblockng = { url = "github:proginosko/LeechBlockNG/v1.8"; flake = false; };
    # Org sync bridge source (nixos/common/pkgs/wd-org-bridge.nix).
    # Update with `nix flake update wd-org-sync`.
    wd-org-sync = { url = "github:acmilanfan/wd-org-sync"; flake = false; };
    # Skills + the opencode plugin the server imports
    # (nixos/home-manager/common/opencode.nix). Bump with `pins update superpowers`.
    superpowers = { url = "github:obra/superpowers"; flake = false; };
    # Antigravity extensions installed from these pinned sources
    # (nixos/home-manager/common/ai-agents.nix), not from GitHub heads.
    cc-skills-golang = { url = "github:samber/cc-skills-golang"; flake = false; };
    gemini-cli-security = { url = "github:gemini-cli-extensions/security"; flake = false; };
    gemini-cli-code-review = { url = "github:gemini-cli-extensions/code-review"; flake = false; };
    # Awesome WM widgets (nixos/home-manager/common/awesome.nix). Pinned to a
    # rev: upstream master has moved on and the local logout-menu patch no
    # longer applies there, so bump by editing the rev and rebasing the patch.
    awesome-wm-widgets = {
      url = "github:streetturtle/awesome-wm-widgets/ef70d16c43c2f566a4fe2955b8d6c08f6c185af8";
      flake = false;
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      musnix,
      home-manager,
      nixos-hardware,
      auto-cpufreq,
      nix-darwin,
      nix-homebrew,
      mcp-nixos,
      ...
    }:
    let
      linuxSystem = "x86_64-linux";
      macSystem = "aarch64-darwin";
      vmSystem = "aarch64-linux";
      # The one user on every NixOS host; modules take it as `username`.
      linuxUser = "gentooway";

      # Eval-time values only (emails, marketplace names). Credentials live in
      # secrets/secrets.yaml and are decrypted at activation by sops-nix.
      # self.submodules copies the whole secrets/ submodule (acmilanfan/nix-secrets)
      # into the world-readable /nix/store, so it may hold only these files. Keys
      # and the pass store live in acmilanfan/secrets, cloned outside the flake.
      # This only fails after the copy; delete the leaked *-source paths.
      secretsAllowed = [
        ".sops.yaml"
        "secrets.nix"
        "secrets.yaml"
        "secrets.yaml.example"
      ];
      # A submodule checkout carries a `.git` file pointing into the parent
      # repository. It is metadata, not content, and it is copied whenever the
      # flake source falls back to the working tree (dirty tree), so it must
      # not trip the allowlist.
      secretsExtra = builtins.filter (n: n != ".git" && !builtins.elem n secretsAllowed) (
        builtins.attrNames (builtins.readDir ./secrets)
      );
      secrets =
        if secretsExtra != [ ] then
          throw "secrets/ is copied into /nix/store; unexpected entries: ${toString secretsExtra}"
        else
          import ./secrets/secrets.nix;

      overlay-howdy = _: prev: {
        howdy = inputs.nixpkgs-howdy.legacyPackages.${prev.stdenv.hostPlatform.system}.howdy;
        linux-enable-ir-emitter = inputs.nixpkgs-howdy.legacyPackages.${prev.stdenv.hostPlatform.system}.linux-enable-ir-emitter;
      };

      overlay-custom = import ./nixos/common/overlays.nix { inherit inputs; };

      overlay-fastmcp-slim-fix = import ./nixos/common/overlays/fastmcp-slim-fix.nix;

      overlay-mcp-nixos = nixpkgs.lib.composeExtensions
        mcp-nixos.overlays.default
        overlay-fastmcp-slim-fix;

      # One nixpkgs config and overlay list for everything: each host's system
      # package set (nixpkgs.*) and, through useGlobalPkgs, its Home Manager
      # user. Previously HM got its own `pkgs` via extraSpecialArgs with more
      # overlays than the system, so system-level overlays (DaVinci) never
      # reached HM packages and HM-level nixpkgs.config was silently ignored.
      nixpkgsConfig = system: {
        allowUnfree = true;
        permittedInsecurePackages = nixpkgs.lib.optionals (system != macSystem) [
          "pnpm-9.15.9"
        ];
      };
      sharedOverlays = [
        overlay-howdy
        overlay-custom
        overlay-mcp-nixos
      ];

      sharedPkgsModule = system: {
        nixpkgs.config = nixpkgsConfig system;
        nixpkgs.overlays = sharedOverlays;
        home-manager.useGlobalPkgs = true;
        home-manager.useUserPackages = true;
        home-manager.backupFileExtension = "backup";
      };

      # Same set outside a host (flake `packages`).
      pkgsFor =
        system:
        import inputs.nixpkgs {
          inherit system;
          config = nixpkgsConfig system;
          overlays = sharedOverlays;
        };

      unstableFor =
        system:
        import inputs.unstable-nixpkgs {
          inherit system;
          config.allowUnfree = true;
          overlays = [
            overlay-howdy
            overlay-custom
            overlay-mcp-nixos
          ];
        };

      hyprSmoothScrollFor =
        system:
        let
          unstable = unstableFor system;
        in
        unstable.callPackage ./nixos/common/pkgs/hypr-smooth-scroll.nix {
          mkHyprlandPlugin = unstable.hyprlandPlugins.mkHyprlandPlugin;
        };

      overlay-davinci-resolve = _: prev: {
        davinci-resolve-studio = prev.davinci-resolve-studio.override (old: {
          buildFHSEnv =
            a:
            old.buildFHSEnv (
              a
              // {
                extraBwrapArgs = a.extraBwrapArgs ++ [ "--bind /run/opengl-driver/etc/OpenCL /etc/OpenCL" ];
              }
            );
        });
      };

      # A NixOS host: <hostDir>/configuration.nix for the system and
      # <hostDir>/home.nix for linuxUser, on the shared package set.
      # `modules` are the host's extra system modules (hardware, overlays).
      mkNixos =
        {
          system,
          hostDir,
          modules ? [ ],
        }:
        let
          unstable = unstableFor system;
        in
        inputs.nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit inputs unstable; username = linuxUser; };
          modules = [
            (hostDir + "/configuration.nix")
            home-manager.nixosModules.home-manager
            {
              home-manager.users.${linuxUser} = import (hostDir + "/home.nix");
              home-manager.extraSpecialArgs = {
                inherit unstable inputs secrets;
                hyprSmoothScroll = hyprSmoothScrollFor system;
                linuxSystem = system;
              };
            }
          ]
          ++ modules
          ++ [ (sharedPkgsModule system) ];
        };

      # A Mac: darwinModule for the system, Homebrew owned by `user`, and
      # homeModule as that user's Home Manager config.
      mkDarwin =
        {
          system,
          darwinModule,
          user,
          homeModule,
        }:
        nix-darwin.lib.darwinSystem {
          inherit system;
          specialArgs = {
            inherit inputs secrets;
            unstable = unstableFor system;
          };
          modules = [
            darwinModule
            nix-homebrew.darwinModules.nix-homebrew
            {
              nix-homebrew = {
                enable = true;
                enableRosetta = true;
                inherit user;
                autoMigrate = true;
              };
            }
            home-manager.darwinModules.home-manager
            (sharedPkgsModule system)
            {
              home-manager.users.${user} = import homeModule;
              home-manager.extraSpecialArgs = {
                unstable = unstableFor system;
                inherit inputs secrets;
              };
            }
          ];
        };

    in
    {
      nixosConfigurations = {
        t480-home = mkNixos {
          system = linuxSystem;
          hostDir = ./nixos/t480-home;
          modules = [ nixos-hardware.nixosModules.lenovo-thinkpad-t480 ];
        };

        yogabook-gen10 = mkNixos {
          system = linuxSystem;
          hostDir = ./nixos/yogabook-gen10;
          modules = [
            musnix.nixosModules.musnix
            nixos-hardware.nixosModules.common-pc-laptop
            nixos-hardware.nixosModules.common-pc-laptop-ssd
            nixos-hardware.nixosModules.common-hidpi
            nixos-hardware.nixosModules.common-cpu-intel
            nixos-hardware.nixosModules.common-gpu-intel
            auto-cpufreq.nixosModules.default
            { nixpkgs.overlays = [ overlay-davinci-resolve ]; }
          ];
        };

        vm-hyprland = mkNixos {
          system = vmSystem;
          hostDir = ./nixos/vm-hyprland;
        };
      };

      darwinConfigurations = {
        "mac-work" = mkDarwin {
          system = macSystem;
          darwinModule = ./darwin/mac-work.nix;
          user = "andreishumailov";
          homeModule = ./nixos/mac-work/home.nix;
        };

        "mac-home" = mkDarwin {
          system = macSystem;
          darwinModule = ./darwin/mac-home.nix;
          user = "gentooway";
          homeModule = ./nixos/mac-home/home.nix;
        };
      };

      packages = nixpkgs.lib.genAttrs [ linuxSystem macSystem vmSystem ] (system:
        {
          inherit (pkgsFor system) opencode opencode-telegram-bot wd-org-bridge xreal-cli;
        } // nixpkgs.lib.optionalAttrs (system == linuxSystem) {
          hypr-smooth-scroll = hyprSmoothScrollFor system;
        } // nixpkgs.lib.optionalAttrs (system == macSystem) {
          youtube-org = (pkgsFor system).youtube-org;
          vm-hyprland-image = self.nixosConfigurations.vm-hyprland.config.system.build.images.qemu-efi;
        });

      checks.${macSystem} = let
        pkgs = pkgsFor macSystem;
        home = self.darwinConfigurations.mac-home.config.home-manager.users.gentooway.home;
        inherit (home) activation;
        newsboatSync = builtins.head (builtins.filter (p: (p.name or "") == "newsboat-sync") home.packages);
      in {
        # Force module evaluation without building either complete system.
        darwin-evaluation =
          assert nixpkgs.lib.all (host: host.system.drvPath != "") (builtins.attrValues self.darwinConfigurations);
          pkgs.runCommand "darwin-evaluation" { } "touch $out";

        # Accept bare and issuer-prefixed accounts, but reject an empty label.
        pass-otp-tests = pkgs.runCommand "pass-otp-tests" { } ''
          export HOME="$TMPDIR"
          pass=${pkgs.pass.withExtensions (_: [ pkgs.passExtensions.pass-otp ])}/bin/pass
          "$pass" otp validate 'otpauth://totp/alice@example.com?secret=JBSWY3DPEHPK3PXP'
          "$pass" otp validate 'otpauth://totp/Example:alice@example.com?secret=JBSWY3DPEHPK3PXP'
          "$pass" otp validate 'otpauth://totp/Example:alice@example.com:443?secret=JBSWY3DPEHPK3PXP'
          if "$pass" otp validate 'otpauth://totp/?secret=JBSWY3DPEHPK3PXP'; then
            echo "pass-otp unexpectedly accepted an empty account label" >&2
            exit 1
          fi
          touch "$out"
        '';

        opencode-tests = pkgs.runCommand "opencode-tests" {
          nativeBuildInputs = with pkgs; [ bash jq nodejs_22 ];
          OPENCODE_TEST_CLI_ACTIVATION = pkgs.writeText "cli-activation.sh" activation.opencodeCliSettings.data;
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          cd ${./nixos/home-manager/common/opencode}/tests
          node --test {agent-state-tui,attention,cli-settings,memory-init,plugins,research-context,usage-limit,vicinae}.test.mjs
          touch "$out"
        '';

        newsboat-tests = pkgs.runCommand "newsboat-tests" {
          nativeBuildInputs = [ pkgs.bash pkgs.sqlite ];
        } ''
          bash ${./nixos/home-manager/common/scripts/tests/newsboat-package.test.sh} ${newsboatSync}/bin/newsboat-sync
          touch "$out"
        '';

        # Stubbed suites that can run in a Darwin build sandbox.
        script-tests = pkgs.runCommand "script-tests" {
          nativeBuildInputs = with pkgs; [ bash coreutils git jq tmux python3 lua5_4 ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          cp -R ${self} src
          chmod -R u+w src
          cd src
          bash shell/update-flakes.sh --mac-shared --check
          bash shell/test-update-flakes.sh
          lua -E dotfiles/hammerspoon/tests/nanowm-scheduling-test.lua dotfiles/hammerspoon
          lua -E -e 'print(assert(loadfile("dotfiles/hammerspoon/tests/breaks-ui-test.lua"))("dotfiles/hammerspoon"))'
          for t in \
            tests/android-setup/test.sh \
            tests/kanata/test_kanata_ctl.sh \
            tests/kanata/test_reload_kanata.sh \
            tests/xreal-wake/test_probe.sh \
            tests/xreal-wake/test_auth.sh \
            tests/xreal-wake/test_set_password.sh \
            nixos/home-manager/common/scripts/tests/wt-new.test.sh \
            nixos/home-manager/common/scripts/tests/wt-prune.test.sh \
            nixos/home-manager/common/scripts/tests/wt-setup.test.sh \
            nixos/home-manager/common/scripts/tests/pins.test.sh \
            nixos/home-manager/common/scripts/tests/newsboat-sync.test.sh \
            nixos/home-manager/common/scripts/tests/worktree-remove.test.sh \
            nixos/home-manager/common/scripts/tests/pr-watch.test.sh \
            nixos/home-manager/common/scripts/tests/agent-restore.test.sh \
            nixos/home-manager/common/scripts/tests/agent-send.test.sh \
            nixos/home-manager/common/scripts/tests/agent-state.test.sh \
            nixos/home-manager/common/scripts/tests/org-syncthing-ignore.test.sh \
            nixos/home-manager/common/scripts/tests/prefetch-wd-org-sync.test.sh \
            nixos/home-manager/common/scripts/tests/ai-agent-list.test.sh \
            nixos/home-manager/common/scripts/tests/ai-workspace.test.sh \
            nixos/home-manager/common/scripts/tests/hypr-focus-other-monitor.test.sh \
            nixos/common/scripts/tests/glasses-profile.test.sh \
            nixos/common/scripts/tests/glasses-mode.test.sh \
            nixos/common/scripts/tests/glasses-mode-linux.test.sh \
            nixos/common/scripts/tests/xreal-profiles.test.sh \
            nixos/home-manager/common/scripts/tests/tmux-agent-switcher.test.sh \
            nixos/home-manager/common/scripts/tests/tmux-focus-pane.test.sh \
            nixos/home-manager/common/scripts/tests/tmux-sessionizer.test.sh \
            nixos/home-manager/common/scripts/tests/resurrect-inline.test.sh \
            nixos/home-manager/common/scripts/tests/tmux-status-format.test.sh
          do
            echo "== $t"
            bash "$t"
          done
          touch "$out"
        '';
      };
    };
}
