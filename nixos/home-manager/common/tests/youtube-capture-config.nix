{ nixpkgsPath, home }:
let
  basePkgs = import nixpkgsPath { system = "aarch64-darwin"; };
  evaluate = isDarwin:
    let
      pkgs = basePkgs // {
        stdenv = basePkgs.stdenv // {
          hostPlatform = basePkgs.stdenv.hostPlatform // { inherit isDarwin; };
        };
        youtube-org = "${home}/nix-package";
        # Capture the generated script body without building unrelated packages.
        writeShellScript = name: text: builtins.toFile name (
          if name == "newsboat-youtube-notify" then
            ''printf '%s' "$1" > ${basePkgs.lib.escapeShellArg "${home}/notification"}''
          else text
        );
      };
      module = import ../rss.nix {
        inherit pkgs;
        lib = basePkgs.lib;
        config.home.homeDirectory = home;
      };
    in {
      configText = module.programs.newsboat.extraConfig;
      includesHelper = builtins.elem pkgs.youtube-org module.home.packages;
      hasReadPatch = builtins.any (patch: baseNameOf patch == "newsboat-bookmark-mark-read.patch")
        (module.programs.newsboat.package.patches or [ ]);
    };
in { darwin = evaluate true; linux = evaluate false; }
