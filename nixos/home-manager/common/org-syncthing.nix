{ config, lib, pkgs, ... }:
let
  helper = pkgs.writeShellApplication {
    name = "org-syncthing-ignore";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./scripts/org-syncthing-ignore.sh;
  };
in
{
  home.activation.orgSyncthingIgnore = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${lib.getExe helper} ${lib.escapeShellArg "${config.home.homeDirectory}/org"}
  '';
}
