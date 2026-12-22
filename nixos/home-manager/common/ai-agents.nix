{ config, secrets, pkgs, inputs, lib, ... }:
let
  isWork = config.home.username == "andreishumailov";

  workMarketplaceName = secrets.claude.workMarketplaceName or "";
  workMarketplaceRepo = secrets.claude.workMarketplaceRepo or "";

  workMcp = import ./work-mcp.nix { inherit lib pkgs secrets; };
  claudeCode = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;

  # Write a file through a same-directory temporary file so a failed write
  # keeps the previous file intact, and a symlink target is never followed.
  # Backups and writable agent settings are owner-only.
  privateFileHelpers = ''
    write_private_file() {
      local dest="$1" content="$2" dir tmp
      dir=$(dirname "$dest")
      tmp=$(mktemp "$dir/.$(basename "$dest").tmp.XXXXXX") || return 1
      if (umask 077; printf '%s' "$content" > "$tmp") && chmod 600 "$tmp" && mv -f "$tmp" "$dest"; then
        return 0
      fi
      rm -f "$tmp"
      return 1
    }
    copy_private_file() {
      local src="$1" dest="$2" dir tmp
      dir=$(dirname "$dest")
      tmp=$(mktemp "$dir/.$(basename "$dest").tmp.XXXXXX") || return 1
      if (umask 077; cat "$src" > "$tmp") && chmod 600 "$tmp" && mv -f "$tmp" "$dest"; then
        return 0
      fi
      rm -f "$tmp"
      return 1
    }
  '';

  # Common hooks to trigger SketchyBar and tmux state
  mkHooks = agent: {
    Notification = [
      {
        hooks = [
          {
            type = "command";
            # Claude Code fires Notification for many things: real prompts, but also
            # the idle nudge a minute after a finished turn (idle_prompt), auth
            # success, computer-use enter/exit, ... Only the ones that wait on
            # the user mark the pane "needs input". The hook payload field is
            # snake_case notification_type (camelCase is Claude's internal name).
            # elicitation_*: an MCP server asking the user for input or a URL.
            command = ''
              input=$(cat)
              type=$(printf '%s' "$input" | ${pkgs.jq}/bin/jq -r '.notification_type // .notificationType // empty' 2>/dev/null)
              case "$type" in
                permission_prompt|worker_permission_prompt|agent_needs_input|elicitation_dialog|elicitation_url_dialog)
                  agent-state --agent ${agent} --state needs-input & ;;
              esac
            '';
          }
        ];
      }
    ];
    Stop = [
      {
        hooks = [
          {
            type = "command";
            command = "agent-state --agent ${agent} --state done &";
          }
          # Snapshot the worktree at the end of every turn; with the pre-turn
          # snapshot below, `agent-checkpoint diff` (and <leader>gat in nvim)
          # shows exactly what this turn changed.
          {
            type = "command";
            command = "agent-checkpoint hook ${agent} post >/dev/null 2>&1 || true";
          }
        ];
      }
    ];
    # Running from the prompt on, not from the first tool call: otherwise the
    # pane stays done/idle while the model thinks, and pr-watch types into a
    # busy session. The checkpoint is synchronous on purpose: the snapshot
    # must land before the agent starts editing. Its stdout would be added to
    # the prompt, hence >/dev/null.
    UserPromptSubmit = [
      {
        hooks = [
          {
            type = "command";
            command = "agent-state --agent ${agent} --state running &";
          }
          {
            type = "command";
            command = "agent-checkpoint hook ${agent} pre >/dev/null 2>&1 || true";
          }
        ];
      }
    ];
    PreToolUse = [
      {
        hooks = [
          {
            type = "command";
            command = "agent-state --agent ${agent} --state running &";
          }
        ];
      }
    ];
    # PreToolUse fires before the permission prompt, and no hook fires when a
    # prompt is approved, so the pane shows needs-input while an approved tool
    # runs. This sets it back as soon as that tool finishes, instead of at the
    # next tool call or the end of the turn.
    PostToolUse = [
      {
        hooks = [
          {
            type = "command";
            command = "agent-state --agent ${agent} --state running &";
          }
        ];
      }
    ];
    SessionEnd = [
      {
        hooks = [
          {
            type = "command";
            command = "agent-state --agent ${agent} --state off &";
          }
        ];
      }
    ];
  };

  antigravityHooks = {
    "agent-state" = {
      PreInvocation = [
        {
          type = "command";
          command = ''
            export PATH="$PATH:/bin:/usr/bin:/usr/sbin:/sbin"
            input=$(cat)
            ${startRemoteControl}
            # Fires before every model call; pre-once only snapshots the first
            # one of a turn (agy has no prompt-submit hook). Synchronous so it
            # lands before the agent edits anything.
            printf '%s' "$input" | agent-checkpoint hook antigravity pre-once >/dev/null 2>&1 || true
            agent-state --agent antigravity --state running & printf '{}'
          '';
        }
      ];
      PreToolUse = [
        {
          matcher = "*";
          hooks = [
            {
              type = "command";
              command = ''
                input=$(cat)
                tool=$(printf '%s' "$input" | ${pkgs.jq}/bin/jq -r '.toolCall.name // empty' 2>/dev/null)
                case "$tool" in
                  ask_question|run_command|write_to_file|replace_file_content|call_mcp_tool)
                    agent-state --agent antigravity --state needs-input &
                    ;;
                  *)
                    agent-state --agent antigravity --state running &
                    ;;
                esac
                printf '{"decision":"allow"}'
              '';
            }
          ];
        }
      ];
      PostToolUse = [
        {
          matcher = "*";
          hooks = [
            {
              type = "command";
              command = "agent-state --agent antigravity --state running & printf '{}'";
            }
          ];
        }
      ];
      Stop = [
        {
          type = "command";
          command = ''
            input=$(cat)
            transcript=$(printf '%s' "$input" | ${pkgs.jq}/bin/jq -r '.transcriptPath // empty' 2>/dev/null)
            is_question=0
            if [ -n "$transcript" ] && [ -f "$transcript" ]; then
              rev_cmd=$(command -v tac 2>/dev/null || echo "tail -r")
              last_msg=$($rev_cmd "$transcript" 2>/dev/null | ${pkgs.jq}/bin/jq -r 'select(.type == "PLANNER_RESPONSE" and (.content | length > 0)) | .content' 2>/dev/null | head -n 1)
              if printf '%s' "$last_msg" | tail -n 5 | grep -q '\?'; then
                is_question=1
              fi
            fi
            if [ "$is_question" -eq 1 ]; then
              agent-state --agent antigravity --state needs-input &
            else
              agent-state --agent antigravity --state done &
            fi
            printf '%s' "$input" | agent-checkpoint hook antigravity post >/dev/null 2>&1 || true
            printf '{}'
          '';
        }
      ];
    };
  };

  claudeSettings = {
    # apiKeyHelper = "echo $ANTHROPIC_API_KEY";
    env = {
      ENABLE_LSP_TOOL = "1";
      DISABLE_TELEMETRY = "1";
      DISABLE_BUG_COMMAND = "1";
      DISABLE_ERROR_REPORTING = "1";
      # Fullscreen (alt-screen) renderer: the inline one duplicates text in
      # tmux scrollback on resize and when scrolling up
      CLAUDE_CODE_NO_FLICKER = "1";
      # Inside tmux Claude Code drops to 256 colours unless this is set, so
      # theme RGB values get rounded to xterm-256 slots (and slots 16/17 are
      # Ghostty's orange/pink). tmux passes truecolor through (tmux/tmux.conf: Tc).
      CLAUDE_CODE_TMUX_TRUECOLOR = "1";
    };
    permissions = {
      allow = [ "Bash(mkdir:*)" ];
      deny = [
        "Read(./.env)"
        "Read(./.env.*)"
        "Read(./secrets/**)"
        "Read(~/.aws/**)"
        "Read(~/.zshrc)"
        "Read(~/.bashrc)"
        "Bash(npm:*)"
        "Bash(npx:*)"
      ];
      ask = [ ];
    };
    model = "opus";
    theme = "custom:nightfox";
    # Per-model effort, as written by `/effort` (keyed by full model id).
    modelSettings = {
      "claude-opus-5-5".effortLevel = "high";
      "claude-sonnet-5-5".effortLevel = "high";
      "claude-sonnet-5".effortLevel = "high";
    };
    enabledPlugins = {
      "jdtls-lsp@claude-plugins-official" = true;
      "clangd-lsp@claude-plugins-official" = true;
      "lua-lsp@claude-plugins-official" = true;
      "github@claude-plugins-official" = true;
      "code-review@claude-plugins-official" = true;
      "superpowers@claude-plugins-official" = true;
    } // (if isWork && workMarketplaceName != "" then {
      "check-setup@${workMarketplaceName}" = true;
      "coding-java@${workMarketplaceName}" = true;
      "jdtls-java@${workMarketplaceName}" = true;
      "global-skills@${workMarketplaceName}" = true;
      "scorecard@${workMarketplaceName}" = true;
    } // lib.optionalAttrs workMcp.kibanaEnabled {
      "kibana@${workMarketplaceName}" = true;
    } else {});

    extraKnownMarketplaces = if isWork && workMarketplaceName != "" then {
      "${workMarketplaceName}" = {
        source = {
          source = "git";
          url = "git@github-work:${workMarketplaceRepo}.git";
        };
      };
    } else {};

    hooks = mkHooks "claude";
  };

  claudeSettingsJson = builtins.toJSON claudeSettings;

  # Custom Claude Code theme matching the terminal (dotfiles/ghostty/config)
  # and Neovim: the Nightfox palette with bg1 overridden to #1a1b26. Shades
  # (bright/dim) and diff blends are computed with nightfox.nvim's own color
  # lib against that bg. Token names: code.claude.com/docs/en/terminal-config.
  # Read-only store symlink, so edit it here rather than via /theme's Ctrl+E.
  # Needs CLAUDE_CODE_TMUX_TRUECOLOR (env above) to render as-is in tmux.
  claudeTheme = {
    name = "Nightfox";
    base = "dark";
    overrides = {
      # Accents
      claude = "#f4a261";                         # orange
      claudeShimmer = "#f6b079";
      clawd_body = "#f4a261";
      briefLabelClaude = "#f4a261";
      briefLabelYou = "#86abdc";
      permission = "#719cd6";                     # blue
      permissionShimmer = "#86abdc";
      suggestion = "#719cd6";
      remember = "#719cd6";
      claudeBlue_FOR_SYSTEM_SPINNER = "#719cd6";
      claudeBlueShimmer_FOR_SYSTEM_SPINNER = "#86abdc";
      ide = "#6085b6";
      autoAccept = "#9d79d6";                     # magenta
      autoAcceptShimmer = "#baa1e2";
      skill = "#9d79d6";
      merged = "#9d79d6";
      effortUltra = "#9d79d6";
      planMode = "#54aeb0";                       # cyan.dim
      background = "#63cdcf";
      bashBorder = "#d67ad2";                     # pink
      fastMode = "#cf8a52";                       # orange.dim
      fastModeShimmer = "#f6b079";

      # Text: fg1 / comment / bg4
      text = "#cdcecf";
      inverseText = "#1a1b26";
      inactive = "#738091";
      inactiveShimmer = "#aeafb0";
      subtle = "#39506d";
      promptBorder = "#71839b";
      promptBorderShimmer = "#aeafb0";

      # Status: Nightfox diagnostics
      success = "#81b29a";
      error = "#c94f6d";
      warning = "#dbc074";
      warningShimmer = "#e0c989";

      # Diff: line backgrounds are green/red blended into bg1
      diffAdded = "#394849";
      diffRemoved = "#4f2b3b";
      diffAddedDimmed = "#272e34";
      diffRemovedDimmed = "#30212e";
      diffAddedWord = "#6e9783";
      diffRemovedWord = "#ab435d";

      # Fullscreen backgrounds: bg0/bg2/bg3/sel1
      userMessageBackground = "#212e3f";
      userMessageBackgroundHover = "#29394f";
      composerSidebarBackground = "#131a24";
      selectionBg = "#3c5372";
      bashMessageBackgroundColor = "#362940";
      memoryBackgroundColor = "#25363f";

      rate_limit_fill = "#719cd6";
      rate_limit_empty = "#39506d";

      red_FOR_SUBAGENTS_ONLY = "#c94f6d";
      blue_FOR_SUBAGENTS_ONLY = "#719cd6";
      green_FOR_SUBAGENTS_ONLY = "#81b29a";
      yellow_FOR_SUBAGENTS_ONLY = "#dbc074";
      purple_FOR_SUBAGENTS_ONLY = "#9d79d6";
      orange_FOR_SUBAGENTS_ONLY = "#f4a261";
      pink_FOR_SUBAGENTS_ONLY = "#d67ad2";
      cyan_FOR_SUBAGENTS_ONLY = "#63cdcf";

      rainbow_red = "#c94f6d";
      rainbow_orange = "#f4a261";
      rainbow_yellow = "#dbc074";
      rainbow_green = "#81b29a";
      rainbow_blue = "#719cd6";
      rainbow_indigo = "#9d79d6";
      rainbow_violet = "#d67ad2";
      rainbow_red_shimmer = "#d16983";
      rainbow_orange_shimmer = "#f6b079";
      rainbow_yellow_shimmer = "#e0c989";
      rainbow_green_shimmer = "#8ebaa4";
      rainbow_blue_shimmer = "#86abdc";
      rainbow_indigo_shimmer = "#baa1e2";
      rainbow_violet_shimmer = "#dc8ed9";
    };
  };

  # For the claudePlugins activation: what to install/update, and the
  # marketplaces they come from (name -> `claude plugin marketplace add` source).
  claudePluginIds = lib.attrNames (lib.filterAttrs (_: enabled: enabled) claudeSettings.enabledPlugins);
  claudeMarketplaces = { claude-plugins-official = "anthropics/claude-plugins-official"; }
    // lib.mapAttrs (_: m: m.source.url) claudeSettings.extraKnownMarketplaces;

  # MCP credentials: spliced into Antigravity's settings.json at activation
  # from the sops secret (see installGeminiExtensions), never via /nix/store.
  # Same choice as GITHUB_PERSONAL_ACCESS_TOKEN in sops.nix: only the work
  # token can see the wkda org.
  githubTokenKey = if isWork then "github/token" else "github/personal_token";
  githubTokenFile = lib.optionalString (config.sops.secrets ? ${githubTokenKey})
    config.sops.secrets.${githubTokenKey}.path;
  context7KeyFile = lib.optionalString (config.sops.secrets ? "context7/apiKey")
    config.sops.secrets."context7/apiKey".path;
  mcpCredentialsGeneration = config.sops.templates."mcp-credentials-generation" or null;

  antigravitySettings = {
    colorScheme = "tokyo night";
    editorMode = "vim";
    model = "Gemini 3.8 Flash (High)";
    notifications = true;
    showFeedbackSurvey = false;
    security = {
      auth = {
        selectedType = "oauth-personal";
      };
    };
    general = {
      vimMode = true;
      previewFeatures = true;
      sessionRetention = {
        enabled = true;
      };
    };
    mcpServers = {
      nixos = {
        command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
      };
      github = {
        serverUrl = "https://api.githubcopilot.com/mcp/";
      };
      context7 = {
        serverUrl = "https://mcp.context7.com/mcp";
      };
    };
    trustedWorkspaces = [
      "${config.home.homeDirectory}/configs/nixos-configs"
    ] ++ config.ai-agents.extraTrustedWorkspaces;
  };

  # List of { url, dir } pairs — dir is the actual directory name under ~/.gemini/extensions/
  # Pinned flake inputs (`pins update <name>`), installed from the store
  # instead of from GitHub heads. dir = the name agy installs it under (from
  # the extension's manifest, not the source path).
  geminiExtensions = [
    { src = inputs.cc-skills-golang;       dir = "cc-skills-golang"; }
    { src = inputs.superpowers;            dir = "superpowers"; }
    { src = inputs.gemini-cli-security;    dir = "gemini-cli-security"; }
    { src = inputs.gemini-cli-code-review; dir = "code-review"; }
  ];

  rawAgy = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli;

  # Starts the agy remote-control daemon if it isn't running. Opt-in per host
  # (ai-agents.antigravity.remoteControl); empty otherwise. Shared by the
  # wrappers below and the PreInvocation hook.
  startRemoteControl = lib.optionalString config.ai-agents.antigravity.remoteControl ''
    if [ "''${1:-}" != "remote-control" ] && ! pgrep -f "remote-control.*serve" >/dev/null 2>&1; then
      HOST_NAME=$(/bin/hostname -s 2>/dev/null || hostname -s 2>/dev/null || echo "antigravity")
      nohup "${rawAgy}/bin/agy" remote-control start --name "$HOST_NAME" >/dev/null 2>&1 &
    fi
  '';

  mkAgyWrapper = name: pkgs.writeShellScriptBin name ''
    export PATH="$PATH:/bin:/usr/bin:/usr/sbin:/sbin"
    ${startRemoteControl}
    exec "${rawAgy}/bin/agy" "$@"
  '';

  antigravityWrapped = pkgs.symlinkJoin {
    name = "antigravity-cli-wrapped";
    paths = [
      (mkAgyWrapper "agy")
      (mkAgyWrapper "antigravity")
    ];
  };

  antigravity = "${rawAgy}/bin/agy";
in
{
  # opencode config/plugins now live in ./opencode.nix.

  home.file.".claude/themes/nightfox.json".text = builtins.toJSON claudeTheme;

  # Claude Code needs to write to its own settings.json at runtime (e.g. `/effort`,
  # `/model`), so it can't be a symlink into the read-only Nix store like a plain
  # home.file would create. We write a real, writable file instead (same trick as
  # the Antigravity settings below) and, before overwriting it on each activation,
  # diff the live file against the Nix-managed content so any runtime change that
  # should be made permanent gets surfaced instead of silently discarded.
  home.activation.claudeSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${privateFileHelpers}
    CLAUDE_DIR="$HOME/.claude"
    CLAUDE_SETTINGS="$CLAUDE_DIR/settings.json"
    run mkdir -p "$CLAUDE_DIR"

    NEW_SETTINGS=$(cat <<'EOF'
${claudeSettingsJson}
EOF
    )

    CLAUDE_WRITE=1
    if [ -L "$CLAUDE_SETTINGS" ]; then
      # Stale symlink: replace the link itself without reading or writing its
      # target.
      :
    elif [ -f "$CLAUDE_SETTINGS" ]; then
      OLD_SETTINGS=$(cat "$CLAUDE_SETTINGS")
      OLD_NORM=$(printf '%s' "$OLD_SETTINGS" | ${pkgs.jq}/bin/jq -S . 2>/dev/null) || OLD_NORM="(not valid JSON)"
      NEW_NORM=$(printf '%s' "$NEW_SETTINGS" | ${pkgs.jq}/bin/jq -S .)
      if [ "$OLD_NORM" != "$NEW_NORM" ]; then
        echo ""
        echo "==> ~/.claude/settings.json has drifted from the Nix-managed config (nixos/home-manager/common/ai-agents.nix)."
        echo "    The live file differs from the Nix-managed version and will be replaced."
        BACKUP="$CLAUDE_DIR/settings.json.drift.$(date +%s).json"
        if [[ -v DRY_RUN ]]; then
          echo "    Live version would be backed up to: $BACKUP"
        elif copy_private_file "$CLAUDE_SETTINGS" "$BACKUP"; then
          echo "    Live version backed up to: $BACKUP"
        else
          echo "    Failed to back up the live settings; leaving $CLAUDE_SETTINGS unchanged." >&2
          CLAUDE_WRITE=0
        fi
        echo "    If any of these (e.g. an effort-level or model change) should persist,"
        echo "    add them to claudeSettings in nixos/home-manager/common/ai-agents.nix."
        echo ""
      fi
      # Keep only the 5 newest drift backups.
      if [ "$CLAUDE_WRITE" -eq 1 ]; then
        ls -1t "$CLAUDE_DIR"/settings.json.drift.*.json 2>/dev/null | tail -n +6 | while read -r f; do run rm -f "$f"; done || true
      fi
    fi

    if [ "$CLAUDE_WRITE" -eq 1 ] && [[ ! -v DRY_RUN ]]; then
      write_private_file "$CLAUDE_SETTINGS" "$NEW_SETTINGS" || {
        echo "Failed to write $CLAUDE_SETTINGS" >&2
        exit 1
      }
    fi
  '';

  # The claude wrapper sets DISABLE_AUTOUPDATER=1, which also stops plugin
  # auto-updates, so every activation (`sup`) brings the plugins in
  # enabledPlugins to their marketplace's latest version instead (work ones
  # are only listed on the work machine). Network failures only warn. No -y:
  # a plugin whose marketplace declares an install command is reported and
  # left for an interactive `claude plugin update`.
  home.activation.claudePlugins = lib.hm.dag.entryAfter [ "claudeSettings" ] ''
    export PATH="${pkgs.git}/bin:$PATH:/usr/bin"
    # System SSH so ~/.ssh/config (github-work host, UseKeychain) applies.
    export GIT_SSH_COMMAND="/usr/bin/ssh"
    CLAUDE=${claudeCode}/bin/claude
    JQ=${pkgs.jq}/bin/jq

    KNOWN=$($CLAUDE plugin marketplace list --json 2>/dev/null </dev/null | $JQ -r '.[].name' || true)
    ${lib.concatStrings (lib.mapAttrsToList (name: source: ''
      if ! grep -qxF ${lib.escapeShellArg name} <<<"$KNOWN"; then
        echo "Adding Claude Code marketplace: ${name}"
        run $CLAUDE plugin marketplace add ${lib.escapeShellArg source} </dev/null >/dev/null || true
      fi
    '') claudeMarketplaces)}
    run $CLAUDE plugin marketplace update </dev/null >/dev/null 2>&1 \
      || echo "Claude Code: marketplace update failed (offline?), plugins left as they are"

    INSTALLED=$($CLAUDE plugin list --json 2>/dev/null </dev/null | $JQ -r '.[] | select(.scope == "user") | .id' || true)
    for id in ${lib.escapeShellArgs claudePluginIds}; do
      if grep -qxF "$id" <<<"$INSTALLED"; then action=update; else action=install; fi
      # Print only what changed or failed, not "already at the latest version".
      run $CLAUDE plugin "$action" --json -s user "$id" </dev/null 2>/dev/null \
        | $JQ -r 'select(.outcome != "ok" or (.updateOutcome // "") != "up_to_date") | "Claude Code plugin: \(.message // .outcome)"' \
        || echo "Claude Code plugin: $action failed for $id"
    done
  '';

  home.packages = [
      claudeCode
      antigravityWrapped
      pkgs.opencode
      pkgs.mcp-nixos
  # The kibana plugin's MCP bridge is launched as a bare `node` (>= 20).
  ] ++ lib.optional (isWork && workMcp.kibanaEnabled) pkgs.nodejs_22;

  # Work MCP servers (work-mcp.nix) at Claude Code's user scope. They live in
  # ~/.claude.json, which Claude Code rewrites constantly, so instead of owning
  # the file this adds/replaces only the managed entries, through the CLI's own
  # locked write path, and only when they differ. Entries dropped from the Nix
  # config are removed; servers added by hand are left alone.
  home.activation.claudeMcpServers = lib.mkIf isWork (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    CLAUDE_DIR="$HOME/.claude"
    CLAUDE_JSON="$HOME/.claude.json"
    MCP_STATE="$CLAUDE_DIR/.nix-mcp-servers"
    JQ=${pkgs.jq}/bin/jq
    run mkdir -p "$CLAUDE_DIR"
    WANT=$(cat <<'EOF'
${builtins.toJSON workMcp.claude}
EOF
    )
    claude_mcp() { run ${claudeCode}/bin/claude mcp "$@" >/dev/null; }
    claude_mcp_remove() {
      local name="$1" output
      if output=$(run ${claudeCode}/bin/claude mcp remove -s user "$name" 2>&1 >/dev/null); then
        return 0
      fi
      case "$output" in
        *"not found"*|*"Not found"*|*"No MCP server"*|*"does not exist"*|*"not configured"*|*"No server"*)
          return 0
          ;;
      esac
      echo "Claude Code: removing MCP server $name failed; retried on the next activation" >&2
      return 1
    }
    mcp_present() {
      local name="$1" present
      if [ ! -e "$CLAUDE_JSON" ]; then
        return 1
      fi
      present=$($JQ -r --arg n "$name" 'if (.mcpServers | type) == "object" and (.mcpServers | has($n)) then "yes" else "no" end' "$CLAUDE_JSON" 2>/dev/null) || return 0
      [ "$present" = yes ]
    }

    PENDING=$'\n'
    if [ -f "$MCP_STATE" ] && [ ! -L "$MCP_STATE" ]; then
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        if [ "$(printf '%s' "$WANT" | $JQ --arg n "$name" 'has($n)')" = true ]; then
          continue
        fi
        # Already absent from ~/.claude.json: drop it from tracking without
        # needing a failing remove call. An unreadable file stays unknown and
        # is handled by the remove result below.
        if ! mcp_present "$name"; then
          continue
        fi
        echo "Removing Claude Code MCP server no longer in the Nix config: $name"
        if ! claude_mcp_remove "$name"; then
          case "$PENDING" in
            *$'\n'"$name"$'\n'*) ;;
            *) PENDING="''${PENDING}''${name}"$'\n' ;;
          esac
        fi
      done < "$MCP_STATE"
    fi

    for name in $(printf '%s' "$WANT" | $JQ -r 'keys[]'); do
      want=$(printf '%s' "$WANT" | $JQ -cS --arg n "$name" '.[$n]')
      have=$($JQ -cS --arg n "$name" '.mcpServers[$n] // empty' "$CLAUDE_JSON" 2>/dev/null || true)
      if [ "$want" != "$have" ]; then
        echo "Updating Claude Code MCP server: $name"
        [ -z "$have" ] || claude_mcp_remove "$name" || true
        # A failure only warns: the entry then differs from the Nix config, so
        # the next activation retries it.
        claude_mcp add-json -s user "$name" "$want" \
          || echo "Claude Code: adding MCP server $name failed; retried on the next activation" >&2
      fi
    done

    NEW_STATE=""
    for name in $(printf '%s' "$WANT" | $JQ -r 'keys[]'); do
      NEW_STATE="''${NEW_STATE}''${name}"$'\n'
    done
    if [ "$PENDING" != $'\n' ]; then
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        NEW_STATE="''${NEW_STATE}''${name}"$'\n'
      done <<< "$PENDING"
    fi
    if [[ ! -v DRY_RUN ]]; then
      STATE_TMP=$(mktemp "$CLAUDE_DIR/.nix-mcp-servers.tmp.XXXXXX") || {
        echo "Claude Code: cannot create a temporary MCP tracking file" >&2
        exit 1
      }
      if (umask 077; printf '%s' "$NEW_STATE" > "$STATE_TMP") \
        && chmod 600 "$STATE_TMP" \
        && mv -f "$STATE_TMP" "$MCP_STATE"; then
        :
      else
        rm -f "$STATE_TMP"
        echo "Claude Code: cannot publish MCP tracking file $MCP_STATE" >&2
        exit 1
      fi
    fi
  '');

  # Automate extension installation on activation
  # After sops-nix so MCP credentials can be spliced into settings.json.
  home.activation.installGeminiExtensions = lib.hm.dag.entryAfter ["writeBoundary" "sops-nix"] (''
    ${privateFileHelpers}
    # Prepend git but keep system bins at the END so launchctl/hostname and nix tools are available
    export PATH="${pkgs.git}/bin:$PATH:/usr/bin:/bin:/usr/sbin:/sbin"
    # Use system SSH so ~/.ssh/config macOS options (UseKeychain) are supported
    export GIT_SSH_COMMAND="/usr/bin/ssh"

    # 1. Antigravity Writable Settings Setup
    # We don't use home.file here because antigravity needs to write to its settings
    # but we still want them managed/reproducible by Nix. Diff any live drift
    # against the Nix-managed content before overwriting (same as Claude
    # Code's settings.json activation) so a runtime change worth keeping gets
    # surfaced instead of silently discarded.
    AGY_DIR="$HOME/.gemini/antigravity-cli"
    AGY_SETTINGS="$AGY_DIR/settings.json"
    run mkdir -p "$AGY_DIR"

    NEW_AGY_SETTINGS=$(cat <<'EOF'
${builtins.toJSON antigravitySettings}
EOF
    )

    AGY_WRITE_SETTINGS=1
    ${lib.optionalString (mcpCredentialsGeneration != null) ''
      # launchctl bootstrap returns before decryption finishes. Existing secret
      # files may belong to the previous generation, so wait for this source's
      # marker before reading either credential. Unchanged sources need no wait.
      if [[ ! -v DRY_RUN ]]; then
        SOPS_MCP_READY=0
        for _ in $(seq 40); do
          if [ "$(cat "${mcpCredentialsGeneration.path}" 2>/dev/null)" = "${mcpCredentialsGeneration.content}" ]; then
            SOPS_MCP_READY=1
            break
          fi
          sleep 0.5
        done
        if [ "$SOPS_MCP_READY" -ne 1 ]; then
          # Skip only the settings write: an `exit` here would end the whole
          # Home Manager activation and skip every later step.
          echo "SOPS did not publish the current MCP credential generation; leaving Antigravity settings unchanged." >&2
          AGY_WRITE_SETTINGS=0
        fi
      fi
    ''}

    if [ "$AGY_WRITE_SETTINGS" -eq 1 ]; then
      # GitHub MCP auth header from the sops secret. The file-existence wait also
      # covers custom secret configurations without the generation marker.
      GITHUB_TOKEN_FILE="${githubTokenFile}"
      if [ -n "$GITHUB_TOKEN_FILE" ]; then
        for _ in $(seq 40); do [ -e "$GITHUB_TOKEN_FILE" ] && break; sleep 0.5; done
        if [ -s "$GITHUB_TOKEN_FILE" ]; then
          NEW_AGY_SETTINGS=$(printf '%s' "$NEW_AGY_SETTINGS" | ${pkgs.jq}/bin/jq -c --rawfile t "$GITHUB_TOKEN_FILE" \
            '.mcpServers.github.headers.Authorization = "Bearer " + ($t | rtrimstr("\n"))')
        fi
      fi

      # Context7 follows the same runtime-only secret handling as GitHub.
      CONTEXT7_KEY_FILE="${context7KeyFile}"
      if [ -n "$CONTEXT7_KEY_FILE" ]; then
        for _ in $(seq 40); do [ -e "$CONTEXT7_KEY_FILE" ] && break; sleep 0.5; done
        if [ -s "$CONTEXT7_KEY_FILE" ]; then
          NEW_AGY_SETTINGS=$(printf '%s' "$NEW_AGY_SETTINGS" | ${pkgs.jq}/bin/jq -c --rawfile t "$CONTEXT7_KEY_FILE" \
            '.mcpServers.context7.headers.Authorization = "Bearer " + ($t | rtrimstr("\n"))')
        fi
      fi

      if [ -L "$AGY_SETTINGS" ]; then
        # Stale symlink: replace the link itself without reading or writing
        # its target.
        :
      elif [ -f "$AGY_SETTINGS" ]; then
        OLD_AGY_SETTINGS=$(cat "$AGY_SETTINGS")
        # Auth headers are left out of the comparison so rotated credentials
        # aren't reported as drift and no values are printed.
        OLD_AGY_NORM=$(printf '%s' "$OLD_AGY_SETTINGS" | ${pkgs.jq}/bin/jq -S 'del(.mcpServers.github.headers, .mcpServers.context7.headers)' 2>/dev/null) || OLD_AGY_NORM="(not valid JSON)"
        NEW_AGY_NORM=$(printf '%s' "$NEW_AGY_SETTINGS" | ${pkgs.jq}/bin/jq -S 'del(.mcpServers.github.headers, .mcpServers.context7.headers)')
        if [ "$OLD_AGY_NORM" != "$NEW_AGY_NORM" ]; then
          echo ""
          echo "==> ~/.gemini/antigravity-cli/settings.json has drifted from the Nix-managed config (nixos/home-manager/common/ai-agents.nix)."
          echo "    The live file differs from the Nix-managed version and will be replaced."
          AGY_BACKUP="$AGY_DIR/settings.json.drift.$(date +%s).json"
          if [[ -v DRY_RUN ]]; then
            echo "    Live version would be backed up to: $AGY_BACKUP"
          elif copy_private_file "$AGY_SETTINGS" "$AGY_BACKUP"; then
            echo "    Live version backed up to: $AGY_BACKUP"
          else
            echo "    Failed to back up the live settings; leaving $AGY_SETTINGS unchanged." >&2
            AGY_WRITE_SETTINGS=0
          fi
          echo "    If any of these should persist, add them to antigravitySettings in"
          echo "    nixos/home-manager/common/ai-agents.nix."
          echo ""
        fi
        if [ "$AGY_WRITE_SETTINGS" -eq 1 ]; then
          ls -1t "$AGY_DIR"/settings.json.drift.*.json 2>/dev/null | tail -n +6 | while read -r f; do run rm -f "$f"; done || true
        fi
      fi

      if [ "$AGY_WRITE_SETTINGS" -eq 1 ] && [[ ! -v DRY_RUN ]]; then
        write_private_file "$AGY_SETTINGS" "$NEW_AGY_SETTINGS" || {
          echo "Failed to write $AGY_SETTINGS" >&2
          exit 1
        }
      fi
    fi

    # 2. Antigravity Global Hooks Setup (~/.gemini/config/hooks.json)
    AGY_CONFIG_DIR="$HOME/.gemini/config"
    AGY_HOOKS="$AGY_CONFIG_DIR/hooks.json"
    run mkdir -p "$AGY_CONFIG_DIR"

    NEW_AGY_HOOKS=$(cat <<'EOF'
${builtins.toJSON antigravityHooks}
EOF
    )

    AGY_HOOKS_WRITE=1
    if [ -L "$AGY_HOOKS" ]; then
      # Stale symlink: replace the link itself without reading or writing its
      # target.
      :
    elif [ -f "$AGY_HOOKS" ]; then
      OLD_AGY_HOOKS=$(cat "$AGY_HOOKS")
      OLD_HOOKS_NORM=$(printf '%s' "$OLD_AGY_HOOKS" | ${pkgs.jq}/bin/jq -S . 2>/dev/null) || OLD_HOOKS_NORM="(not valid JSON)"
      NEW_HOOKS_NORM=$(printf '%s' "$NEW_AGY_HOOKS" | ${pkgs.jq}/bin/jq -S .)
      if [ "$OLD_HOOKS_NORM" != "$NEW_HOOKS_NORM" ]; then
        echo ""
        echo "==> ~/.gemini/config/hooks.json has drifted from the Nix-managed config (nixos/home-manager/common/ai-agents.nix)."
        echo "    The live file differs from the Nix-managed version and will be replaced."
        HOOKS_BACKUP="$AGY_CONFIG_DIR/hooks.json.drift.$(date +%s).json"
        if [[ -v DRY_RUN ]]; then
          echo "    Live version would be backed up to: $HOOKS_BACKUP"
        elif copy_private_file "$AGY_HOOKS" "$HOOKS_BACKUP"; then
          echo "    Live version backed up to: $HOOKS_BACKUP"
        else
          echo "    Failed to back up the live hooks; leaving $AGY_HOOKS unchanged." >&2
          AGY_HOOKS_WRITE=0
        fi
        echo "    If any of these should persist, add them to antigravityHooks in"
        echo "    nixos/home-manager/common/ai-agents.nix."
        echo ""
      fi
      if [ "$AGY_HOOKS_WRITE" -eq 1 ]; then
        ls -1t "$AGY_CONFIG_DIR"/hooks.json.drift.*.json 2>/dev/null | tail -n +6 | while read -r f; do run rm -f "$f"; done || true
      fi
    fi

    if [ "$AGY_HOOKS_WRITE" -eq 1 ] && [[ ! -v DRY_RUN ]]; then
      write_private_file "$AGY_HOOKS" "$NEW_AGY_HOOKS" || {
        echo "Failed to write $AGY_HOOKS" >&2
        exit 1
      }
    fi

    # 3. Antigravity Plugin Installation
    AGY_PLUGINS_DIR="$HOME/.gemini/config/plugins"
    # Import plugins from gemini if none exist yet
    if [ ! -d "$AGY_PLUGINS_DIR" ] || [ -z "$(ls -A "$AGY_PLUGINS_DIR" 2>/dev/null)" ]; then
      echo "Importing plugins from gemini to antigravity..."
      run ${antigravity} plugin import gemini --consent || true
    fi

    # Ensure all required extensions are installed in antigravity, from the
    # pinned source. A marker records which source each was installed from,
    # so bumping a pin reinstalls it (and replaces an older unpinned install).
    AGY_PLUGIN_SOURCES="$HOME/.gemini/config/.nix-plugin-sources"
    run mkdir -p "$AGY_PLUGIN_SOURCES"
    ${builtins.concatStringsSep "\n" (map (ext: ''
      if [ -d "$AGY_PLUGINS_DIR/${ext.dir}" ] && [ "$(cat "$AGY_PLUGIN_SOURCES/${ext.dir}" 2>/dev/null)" = "${ext.src}" ]; then
        echo "Antigravity plugin already installed: ${ext.dir}"
      else
        echo "Installing Antigravity plugin: ${ext.dir} (${ext.src.shortRev or "pinned"})"
        run rm -rf "$AGY_PLUGINS_DIR/${ext.dir}"
        if run ${antigravity} plugin install "${ext.src}" --consent --skip-settings; then
          run ${pkgs.bash}/bin/bash -c 'printf "%s" "$1" > "$2"' -- "${ext.src}" "$AGY_PLUGIN_SOURCES/${ext.dir}"
        fi
      fi
    '') geminiExtensions)}

  '' + lib.optionalString config.ai-agents.antigravity.remoteControl ''

    # 4. Antigravity Remote Control Daemon Setup (opt-in per host)
    # Ensure the remote-control daemon is registered with this host's machine name
    HOST_NAME=$(/bin/hostname -s 2>/dev/null || hostname -s 2>/dev/null || echo "antigravity")
    run ${rawAgy}/bin/agy remote-control start --name "$HOST_NAME" || true
  '');
}
