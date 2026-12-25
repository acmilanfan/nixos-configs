# Evaluate the real modules against fabricated secrets; never decrypt anything.
{ secretsFile, username ? "gentooway" }:
let
  root = ../../../../..;
  inputs = (builtins.getFlake (toString root)).inputs;
  lib = inputs.nixpkgs.lib // {
    hm.dag = import (inputs.home-manager + "/modules/lib/dag.nix") { inherit lib; };
  };
  pkgs = import inputs.nixpkgs {
    system = builtins.currentSystem;
    overlays = [
      (import (root + "/nixos/common/overlays.nix") { inherit inputs; })
      inputs.mcp-nixos.overlays.default
    ];
  };

  # Fabricated eval-time values only; no real secrets are read.
  fixtureSecrets = {
    claude = {
      workMarketplaceName = "fixture-marketplace";
      workMarketplaceRepo = "fixture/repo";
    };
    work.mcp = {
      agent1 = {
        prod = "https://agent1-prod.fixture";
        qa = "https://agent1-qa.fixture";
      };
      jenkins = {
        username = "fixture-user";
        servers = {
          legacy-qa-jenkins = "https://jenkins.fixture";
        };
      };
    };
  };

  workMcp = import (root + "/nixos/home-manager/common/work-mcp.nix") {
    inherit lib pkgs;
    secrets = fixtureSecrets;
  };

  secretPath = key:
    if key == "github/token" then "@GITHUB_TOKEN_FILE@"
    else if key == "github/personal_token" then "@GITHUB_PERSONAL_TOKEN_FILE@"
    else if key == "context7/apiKey" then "@CONTEXT7_KEY_FILE@"
    else "@SECRET:${key}@";

  config = {
    home = {
      inherit username;
      homeDirectory = "/fixture";
      file = opencode.home.file;
    };
    customSops = { enable = true; secretsFile = /. + secretsFile; };
    ai-agents = { extraTrustedWorkspaces = [ ]; antigravity.remoteControl = false; };
    sops = {
      placeholder = lib.mapAttrs (name: _: "fixture-" + builtins.replaceStrings [ "/" ] [ "-" ] name)
        sopsModule.config.content.sops.secrets;
      secrets = lib.mapAttrs (key: _: { path = secretPath key; })
        sopsModule.config.content.sops.secrets;
      templates."mcp-credentials-generation" = {
        path = "@MCP_GENERATION_FILE@";
        content = generation.content or "fixture-current-generation";
      };
    };
  };

  options = {
    launchd.agents.definitions = [
      { sops-nix.config.Program = "/fixture/sops-nix-agent"; }
    ];
  };

  args = { inherit config inputs lib pkgs; secrets = fixtureSecrets; unstable = pkgs; };
  sopsModule = import (root + "/nixos/home-manager/common/sops.nix") {
    inherit config inputs lib pkgs options;
    secrets = fixtureSecrets;
  };
  generation = sopsModule.config.content.sops.templates."mcp-credentials-generation" or { };
  opencode = import (root + "/nixos/home-manager/common/opencode.nix") args;
  agents = import (root + "/nixos/home-manager/common/ai-agents.nix") (builtins.removeAttrs args [ "unstable" ]);
  claudeCode = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;

  unwrap = x:
    if builtins.isAttrs x && (x._type or "") == "if" then
      (if x.condition then unwrap x.content else null)
    else x;
  activation = set: name:
    let
      value =
        if builtins.hasAttr name set.home.activation
        then unwrap set.home.activation.${name}
        else null;
    in
    if value == null then "" else value.data;
in {
  secretNames = builtins.attrNames sopsModule.config.content.sops.secrets;
  hasSecret = builtins.hasAttr "context7/apiKey" sopsModule.config.content.sops.secrets;
  envTemplate = sopsModule.config.content.sops.templates."ai-env.sh";
  nixGithubTemplate = sopsModule.config.content.sops.templates."nix-github.conf";
  generationTemplate = generation;
  workCredentials = workMcp.credentials;
  opencodeActivation = opencode.home.activation.opencodeSettings.data;
  workspaceActivation = activation opencode "opencodeWorkspace";
  workspaceOrder = map (entry: entry.name) (lib.hm.dag.topoSort {
    writeBoundary = lib.hm.dag.entryAnywhere "";
    linkGeneration = lib.hm.dag.entryAfter [ "writeBoundary" ] "";
    inherit (opencode.home.activation) opencodeWorkspace;
  }).result;
  workspaceRules = map (path: opencode.home.file.${path}.text or null) [
    "ai/instructions/planning.md" ".claude/rules/planning.md" ".gemini/AGENTS.md"
  ];
  opencodeCliActivation = opencode.home.activation.opencodeCliSettings.data;
  opencodeWorkAssetsActivation = activation opencode "opencodeWorkAssets";
  claudeSettingsActivation = agents.home.activation.claudeSettings.data;
  claudeMcpServersActivation = activation agents "claudeMcpServers";
  antigravityActivation = agents.home.activation.installGeminiExtensions.data;
  claudePath = "${claudeCode}/bin/claude";
}
