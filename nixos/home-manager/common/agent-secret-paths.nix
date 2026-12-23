# Credential files no agent may read, as home-relative patterns. Shared by
# Claude Code (ai-agents.nix) and opencode (opencode.nix), so that the two
# deny lists can't drift apart.
[
  "~/.aws/**"
  "~/.ssh/**"
  "~/.gnupg/**"
  "~/.zshrc"
  "~/.bashrc"
  "~/.config/sops-nix/**"
  "~/.config/gh/hosts.yml"
  "~/.config/auto1-kibana/keys.json"
  "~/.config/opencode/service.json"
  "~/.local/state/opencode/service.json"
  "~/.local/share/opencode/auth.json"
  "~/.local/share/opencode/mcp-auth.json"
  "~/.claude/.credentials.json"
  # holds the telemetry bearer token
  "~/.claude/remote-settings.json"
  "~/.gemini/oauth_creds.json"
  "~/.gemini/gemini-credentials.json"
  # MCP auth headers; the trailing * covers the drift backups
  "~/.gemini/antigravity-cli/settings.json*"
]
