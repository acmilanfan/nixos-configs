{
  lib,
  config,
  pkgs,
  ...
}:

{
  imports = [
    ../common/home-darwin.nix
    ./git.nix
    ../home-manager/configs/remote-access.nix
    ../home-manager/configs/local-ci-status.nix
  ];

  home.username = "gentooway";
  services.localCiStatus = {
    enable = true;
    allowedProjects = [ "weekenduo/backend" "weekenduo/duomobile" ];
  };
  home.homeDirectory = lib.mkForce "/Users/gentooway";

  home.sessionVariables.ANDROID_HOME = "${config.home.homeDirectory}/Library/Android/sdk";
  home.sessionPath = let sdk = config.home.sessionVariables.ANDROID_HOME; in [
    "${sdk}/platform-tools"
    "${sdk}/emulator"
    "${sdk}/cmdline-tools/latest/bin"
  ];
  home.packages = [
    (pkgs.writeShellScriptBin "android-setup" (builtins.readFile ../../darwin/scripts/android-setup.sh))
  ];

  # Antigravity workspaces trusted at runtime on this machine only; merged
  # into antigravitySettings.trustedWorkspaces by ai-agents.nix.
  ai-agents.extraTrustedWorkspaces = [
    "${config.home.homeDirectory}/Projects/wd-backend-auth-hardening"
  ];

  ai-agents.antigravity.remoteControl = true;

  services.opencode-telegram-bot = {
    enable = true;
    autoStartServer = true;
  };

   home.file.".config/kanata/kanata-homerow.kbd".source = lib.mkForce ../../dotfiles/kanata/kanata-iso.kbd;
   home.file.".config/kanata/kanata-default.kbd".source = lib.mkForce ../../dotfiles/kanata/kanata-default-iso.kbd;
  home.file.".config/kanata/kanata-angle.kbd".source = lib.mkForce ../../dotfiles/kanata/kanata-angle-iso.kbd;
  home.file.".config/kanata/kanata-disabled.kbd".source = lib.mkForce ../../dotfiles/kanata/kanata-disabled.kbd;
  home.file.".config/kanata/kanata-training.kbd".source = lib.mkForce ../../dotfiles/kanata/kanata-training-iso.kbd;
}
