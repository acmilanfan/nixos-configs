{
  pkgs,
  lib,
  ...
}:

{
  # No whitelist and no activation sweep: a cloned repo's .envrc needs an
  # explicit `direnv allow`. tech-envrc trusts only the `use_tech` .envrc it
  # creates; wt-setup trusts a linked .envrc only when its actual target is
  # the already allowed main checkout's .envrc.
  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  # `use_tech` stdlib extension: picks the right devshell flake from project
  # marker files (go.mod / package.json / pom.xml / pyproject.toml / flake.nix)
  home.file.".config/direnv/direnvrc".source = ./direnv/direnvrc;

  # Bootstraps a project .envrc (`use_tech`); used by tmux-sessionizer
  home.packages = [
    (pkgs.writeShellScriptBin "tech-envrc" (lib.readFile ./scripts/tech-envrc))
  ];
}
