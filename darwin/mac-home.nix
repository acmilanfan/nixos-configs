{ config, lib, pkgs, ... }:

{
  imports = [
    ./common.nix
    ./remote-access.nix
    ./ci-runner.nix
    ./xreal-wake.nix
  ];

  system.primaryUser = "gentooway";

  # Enable after creating the weekenduo-ci account and adding both runner tokens
  # to sops, then run: sops updatekeys secrets/secrets.yaml
  services.ciRunner.enable = true;

  networking.hostName = "mac-home";

  # Provision the writable SDK and Pixel separately as the user (docs/android.md).
  homebrew.casks = [
    "android-studio"
    "android-commandlinetools"
  ];
  # wd-frontend's Gradle 8.7 cannot run on Studio's bundled Java 25.
  # Set it at every GUI login: launchctl's environment ends at logout.
  launchd.user.agents.android-gradle-jdk.serviceConfig = {
    Label = "local.android-gradle-jdk";
    RunAtLoad = true;
    ProgramArguments = [ "/bin/launchctl" "setenv" "STUDIO_GRADLE_JDK" "${pkgs.zulu21.home}" ];
  };

  # oMLX: raise the Metal wired limit so it can serve large contexts instead of
  # being capped at Apple's default. Sized for this Mac's 48GB; mac-work (18GB)
  # keeps the default. sysctl values don't survive a reboot, so the boot-setup
  # daemon (common.nix) sets it again at boot.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    echo "Raising Metal wired limit for oMLX..."
    sysctl iogpu.wired_limit_mb=46000 2>/dev/null || true

    # Bundle retries unclaimed apps with `mas get`. Keep App Store entries out
    # of the main Brewfile: its forced cleanup would remove other Store apps.
    echo "Setting up Xcode..."
    sudo --user=${config.system.primaryUser} --set-home env \
      PATH="/opt/homebrew/bin:${pkgs.mas}/bin:$PATH" HOMEBREW_NO_AUTO_UPDATE=1 \
      /opt/homebrew/bin/brew bundle --file=- <<'BREWFILE'
    mas "Xcode", id: 497799835
    BREWFILE
  '';
  launchd.daemons.boot-setup.script = lib.mkAfter ''
    sysctl iogpu.wired_limit_mb=46000 || true
  '';

  # Lets `nix build` produce aarch64-linux derivations (e.g. the vm-hyprland
  # image) locally via a small aarch64-linux builder VM. Defaults are 1
  # core/3GB/20GB-disk, which is far too small for a full desktop image
  # (crawls on anything with a real test suite e.g. arrow-cpp; a ~2000
  # store-path/20GB+ closure fills the default disk and triggers mid-build
  # GC). This Mac has 14 cores/48GB, so it can afford more of both than
  # mac-work.nix's 11-core/~18GB sizing (which had to cap cores at 4 to avoid
  # OOM-killing heavy Qt/C++ compiles under only 12GB — see that file for the
  # full explanation of why cores/memory need to scale together). Here 8
  # cores x 32GB averages 4GB/job, comfortably above the ~1.5-3GB heavy -O3
  # translation units (e.g. vicinae) can need, while leaving 6 cores/16GB
  # for the host.
  #
  # diskSize/memorySize go through the module's own virtualisation.darwin-builder.*
  # options rather than the generic virtualisation.diskSize/memorySize directly:
  # nixpkgs' nix-builder-vm.nix profile plainly assigns the generic options FROM
  # these, so setting the generic ones directly conflicts with that at equal
  # priority (needs lib.mkForce); setting the upstream darwin-builder.* options
  # is the single source of truth and avoids that fight entirely.
  nix.linux-builder.enable = true;
  nix.linux-builder.config.virtualisation = {
    cores = 8;
    darwin-builder = {
      memorySize = 32768; # MB
      diskSize = 102400; # MB (100GB; qcow2 is sparse, won't eagerly consume this)
      # Upstream auto-GC only starts below 1GiB free and stops at 3GiB, so the
      # disk fills with old builds until a big output (the ~12GB
      # vm-hyprland-image) fails with ENOSPC. Keep real headroom instead.
      min-free = 20 * 1024 * 1024 * 1024; # bytes
      max-free = 40 * 1024 * 1024 * 1024; # bytes
    };
  };
}
