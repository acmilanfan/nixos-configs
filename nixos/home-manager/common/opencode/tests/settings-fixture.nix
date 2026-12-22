# Minimal module arguments for the routing and isolated CLI tests. Keep all
# provider secrets absent and dependency paths inert.
{ username }:
let
  module = import ../../opencode.nix {
    config.home = { inherit username; homeDirectory = "/fixture"; };
    secrets = { };
    unstable = { };
    inputs = { };
    pkgs = {
      mcp-nixos = "/fixture/mcp-nixos";
      jq = "/fixture/jq";
      coreutils = "/fixture/coreutils";
      opencode-agent-memory = "/fixture/memory";
      stdenv.hostPlatform.isDarwin = true;
      runCommand = name: env: script: "/fixture/" + name;
    };
    lib = {
      hm.dag.entryAfter = _: value: value;
      optionalAttrs = enabled: attrs: if enabled then attrs else { };
      inherit (builtins) mapAttrs;
    };
  };
in module.home.activation.opencodeSettings
