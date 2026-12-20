{ config, pkgs, ... }: {

  services.pulseaudio = {
    enable = false;
    extraModules = [ pkgs.pulseaudio-modules-bt ];
  };

  services.pipewire = {
    enable = true;
    package = pkgs.pipewire;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    socketActivation = true;

    extraConfig = {
      pipewire = { "context.properties" = { "bluez5.autoswitch" = false; }; };
    };
    wireplumber.extraConfig = {
      "policy.bluez" = { "bluez5.autoswitch-profile" = false; };
    };
  };

  security.rtkit.enable = true;

  # `services.pipewire.jack.enable` is deprecated in 26.11 for its global
  # LD_LIBRARY_PATH; keep the same PipeWire JACK library path for existing
  # JACK clients (music.nix) rather than leaving them pointing at jackd.
  environment.sessionVariables.LD_LIBRARY_PATH = [ "${config.services.pipewire.package.jack}/lib" ];

  environment.systemPackages = with pkgs; [ pamixer pulseaudioFull ];

}
