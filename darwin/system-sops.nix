{ lib, pkgs, inputs, ... }:

# Shared system-level sops-nix setup for Darwin hosts. Both the CI runner and
# the XREAL wake controller on mac-home need root-owned sops secrets, so keep
# the age-key bootstrap and decryption options in one module instead of
# defining them twice (which would conflict or leave gaps when one feature is
# disabled).
{
  imports = [ inputs.sops-nix.darwinModules.sops ];

  sops = {
    defaultSopsFile = ../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";
    validateSopsFiles = false;
    # sops' native SOPS_AGE_SSH_PRIVATE_KEY_FILE path is broken for the
    # ssh-to-age recipient; derive a root-only age key file instead.
    age.keyFile = "/var/lib/sops-nix/age.key";
    age.sshKeyPaths = lib.mkForce [ ];
    age.sshKeyFile = lib.mkForce null;
    gnupg.sshKeyPaths = lib.mkForce [ ];
  };

  # Runs in postActivation before sops-nix's own mkAfter installScript.
  # Activation reaches postActivation after the users activation script, so
  # /var/lib/sops-nix exists before sops-install-secrets reads the age key.
  system.activationScripts.postActivation.text = lib.mkBefore ''
    /usr/bin/install -d -m 0700 -o root -g wheel /var/lib/sops-nix
    # Subshell: a bare umask would leak into the rest of postActivation.
    (
      umask 077
      ${pkgs.ssh-to-age}/bin/ssh-to-age -private-key \
        -i /etc/ssh/ssh_host_ed25519_key > /var/lib/sops-nix/age.key
    )
    /bin/chmod 600 /var/lib/sops-nix/age.key
  '';
}
