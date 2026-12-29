{ config, pkgs, lib, inputs, ... }:
let
  tmuxUpdateEnv = pkgs.writeShellScriptBin "tmux-update-env" ''
    SOCK=$(tmux show-environment -g SSH_AUTH_SOCK | cut -d= -f2)
    if [ -n "$SOCK" ] && [ "$SOCK" != "$HOME/.ssh/ssh_auth_sock" ] && [ -S "$SOCK" ]; then
        mkdir -p "$HOME/.ssh"
        ln -sf "$SOCK" "$HOME/.ssh/ssh_auth_sock"
    fi
  '';

  # flake inputs (flake.lock pins them; `pins update <name>` bumps them)
  inputVersion = src:
    let d = src.lastModifiedDate;
    in "unstable-${lib.substring 0 4 d}-${lib.substring 4 2 d}-${lib.substring 6 2 d}";

  tmux-agent-indicator = pkgs.tmuxPlugins.mkTmuxPlugin {
    pluginName = "agent-indicator";
    version = inputVersion inputs.tmux-agent-indicator;
    src = inputs.tmux-agent-indicator;
    postInstall = ''
      cd $out/share/tmux-plugins/agent-indicator
      ln -s agent-indicator.tmux agent_indicator.tmux
      substituteInPlace scripts/agent-state.sh \
        --replace 'tmux display-message -d "$duration" "$message" || true' 'true' \
        --replace 'tmux display-message "$message" || true' 'true'
      # The focus hook (pane-focus-in / after-select-window / after-select-pane)
      # made each select wait ~100 ms for pane-focus-in.sh, which slowed every
      # window switch and NanoWM's agent focus (tmux-focus-pane). Run it in the
      # background; the script already ignores calls that no longer match the
      # focused pane. The match change makes a config reload replace hooks that
      # an older plugin store path registered, instead of keeping both.
      substituteInPlace agent-indicator.tmux \
        --replace-fail 'local hook_command="run-shell \"$hook_script' 'local hook_command="run-shell -b \"$hook_script' \
        --replace-fail 'local match="''${3:-$CURRENT_DIR}"' 'local match="''${3:-/share/tmux-plugins/agent-indicator/}"'
    '';
  };

  # tmux-resurrect patched:
  #  - src from upstream master via the flake input (nixpkgs pins 2022-05-01,
  #    which lacks the `*` argument restore fixes needed to relaunch agent CLIs)
  #  - empty pane titles fall back to the cwd in pane_format; otherwise bash
  #    `read` with IFS=<tab> collapses the empty title field, shifting every
  #    later column (dir becomes "1"), and restore silently falls back to $HOME
  resurrectPatched = pkgs.tmuxPlugins.resurrect.overrideAttrs (old: {
    name = "tmuxplugin-resurrect-${inputVersion inputs.tmux-resurrect}";
    src = inputs.tmux-resurrect;
    # upstream tests symlink into the tmux-test submodule, which GitHub
    # archives do not include; drop them before fixup flags broken symlinks
    postInstall = (old.postInstall or "") + ''
      rm -rf $out/share/tmux-plugins/resurrect/tests $out/share/tmux-plugins/resurrect/run_tests
    '';
    # Also drop empty saves: the status-right save can run before the
    # auto-restore at startup, and an empty environment must not repoint `last`.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace scripts/save.sh \
        --replace-fail 'format+="#{pane_title}"' 'format+="#{?pane_title,#{pane_title},#{pane_current_path}}"' \
        --replace-fail 'if files_differ "$resurrect_file_path" "$last_resurrect_file"; then' 'if ! grep -q "^pane" "$resurrect_file_path"; then
          rm -f "$resurrect_file_path"
          return 1
        fi
        if files_differ "$resurrect_file_path" "$last_resurrect_file"; then'
      # Upstream echoes every matching inline mapping, so a command whose
      # arguments contain another tool name sends two commands on restore.
      # The override matches only the executable and takes its arguments from
      # the first token; see scripts/resurrect-inline-strategy.sh.
      cat ${./scripts/resurrect-inline-strategy.sh} >> scripts/process_restore_helpers.sh
    '';
  });

  # Relaunch agent CLIs from tmux-resurrect: pass through an explicit resume
  # argument (opencode -s/--session, claude -r/--resume, agy --conversation)
  # if one was saved, otherwise continue the most recent conversation in the
  # pane's directory.
  #
  # Older saves may lack an OpenCode pin. Try a unique pane title before
  # --continue; when several sessions match, launch without a session.
  agentResume = pkgs.writeShellScriptBin "agent-resume" ''
    set -u
    cmd="''${1:-}"
    if [ -z "$cmd" ]; then
      echo "usage: agent-resume <agent-cli> [args...]" >&2
      exit 1
    fi
    shift

    # @agent_state is a pane option that resurrect does not save, and only
    # agent hooks set it, so a resumed agent would show its window name
    # (".claude-wrapped") instead of its title and be skipped by pr-watch
    # until its first prompt. Mark the pane as a known, idle agent.
    if [ -n "''${TMUX_PANE:-}" ]; then
      tmux set -p -t "$TMUX_PANE" @agent_state idle 2>/dev/null || true
    fi

    # an explicit session/conversation id wins; --continue does not, since it
    # is exactly the ambiguous fallback we are trying to replace
    explicit=""
    continue_seen=""
    for arg in "$@"; do
      case "$arg" in
        -c|--continue) continue_seen=1 ;;
        -s|--session|--session=*|-r|--resume|--resume=*|--conversation|--conversation=*)
          explicit=1
          ;;
      esac
    done
    if [ -n "$explicit" ]; then
      exec "$cmd" "$@"
    fi

    if [ "''${cmd##*/}" = "opencode" ] && [ -n "''${TMUX_PANE:-}" ] && command -v jq >/dev/null 2>&1; then
      pane_title="$(tmux display-message -p -t "$TMUX_PANE" '#{pane_title}' 2>/dev/null || true)"
      case "$pane_title" in
        "OC | "*)
          want="''${pane_title#OC | }"
          want="''${want%…}"
          sessions="$("$cmd" session list --format json 2>/dev/null || true)"
          id="$(printf '%s' "$sessions" | jq -r --arg want "$want" --arg title "$pane_title" '
            map(select(.title == $want)) as $exact |
            (if ($exact | length) > 0 and ($title | endswith("…") | not) then $exact
             else map(select(.title | startswith($want))) end) |
            if length > 1 then "ambiguous" else .[0].id // empty end' 2>/dev/null || true)"
          if [[ $id == ambiguous || $id =~ ^ses_[a-zA-Z0-9_-]+$ ]]; then
            args=()
            for arg in "$@"; do
              case "$arg" in
                -c|--continue) ;;
                *) args+=("$arg") ;;
              esac
            done
            [ "$id" != ambiguous ] || exec "$cmd" "''${args[@]}"
            exec "$cmd" -s "$id" "''${args[@]}"
          fi
          ;;
      esac
    fi

    if [ -n "$continue_seen" ]; then
      exec "$cmd" "$@"
    fi
    exec "$cmd" --continue "$@"
  '';

  # Rewrite tmux-resurrect save files so agent panes carry their exact
  # conversation id instead of relying on `--continue` guessing the most
  # recently updated one:
  #  - opencode: the TUI publishes the selected session, even after switching
  #  - claude: ~/.claude/sessions/<pid>.json records sessionId + the tmux pane
  #  - agy: the running process holds <data>/presence/<conversation-id>.lock
  # Runs as @resurrect-hook-post-save-layout with the save file as $1.
  agentPinSessions = pkgs.writeShellScriptBin "agent-pin-sessions" ''
    set -u

    save_file="''${1:?usage: agent-pin-sessions <resurrect-save-file>}"
    [ -f "$save_file" ] || exit 0

    jq="${pkgs.jq}/bin/jq"
    pane_map="$(mktemp)"
    pins="$(mktemp)"
    trap 'rm -f "$pane_map" "$pins"' EXIT

    tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}	#{pane_id}	#{pane_pid}	#{pane_current_command}	#{@opencode-session}' >"$pane_map" 2>/dev/null || exit 0
    [ -s "$pane_map" ] || exit 0

    pane_key_for_pid() {
      local pid="$1" key
      while [ -n "$pid" ] && [ "$pid" != 0 ] && [ "$pid" != 1 ]; do
        key="$(awk -F'\t' -v p="$pid" '$3 == p { print $1; exit }' "$pane_map")"
        if [ -n "$key" ]; then
          printf '%s' "$key"
          return 0
        fi
        pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
      done
      return 1
    }

    if [ -x "$jq" ]; then
      for session_json in "$HOME"/.claude/sessions/*.json; do
        [ -f "$session_json" ] || continue
        info="$("$jq" -r '[.pid // "", .sessionId // "", .tmux // ""] | @tsv' "$session_json" 2>/dev/null)" || continue
        IFS=$'\t' read -r pid session_id tmux_ref <<<"$info"
        [ -n "$pid" ] && [ -n "$session_id" ] || continue
        kill -0 "$pid" 2>/dev/null || continue
        key=""
        if [ -n "$tmux_ref" ]; then
          pane_id="''${tmux_ref##*.}"
          key="$(awk -F'\t' -v id="$pane_id" '$2 == id { print $1; exit }' "$pane_map")"
        fi
        [ -n "$key" ] || key="$(pane_key_for_pid "$pid" || true)"
        [ -n "$key" ] || continue
        printf '%s\t--resume %s\n' "$key" "$session_id" >>"$pins"
      done
    fi

    lsof_bin="${pkgs.lsof}/bin/lsof"
    [ -x "$lsof_bin" ] || lsof_bin="$(command -v lsof 2>/dev/null || true)"
    [ -n "$lsof_bin" ] || [ ! -x /usr/sbin/lsof ] || lsof_bin=/usr/sbin/lsof
    if [ -n "$lsof_bin" ]; then
      for pid in $(pgrep -x agy 2>/dev/null); do
        conversation_id="$("$lsof_bin" -p "$pid" 2>/dev/null | sed -n 's#.*/presence/\([0-9a-fA-F][0-9a-fA-F-]*\)\.lock.*#\1#p' | awk 'NR == 1 { print }')"
        [ -n "$conversation_id" ] || continue
        key="$(pane_key_for_pid "$pid" || true)"
        [ -n "$key" ] || continue
        printf '%s\t--conversation %s\n' "$key" "$conversation_id" >>"$pins"
      done
    fi

    # Only accept a shell-safe session ID from a foreground OpenCode TUI.
    # macOS truncates the wrapped process names to 15 characters.
    awk -F'\t' '
      NF == 5 && $4 ~ /^(opencode2?|\.opencode-wrapped|\.opencode-wrapp|\.opencode2-wrapped|\.opencode2-wrap)$/ &&
      $5 ~ /^ses_[a-zA-Z0-9_-]+$/ { print $1 "\t-s " $5 }
    ' "$pane_map" >>"$pins"
    [ -s "$pins" ] || exit 0

    awk -F'\t' -v OFS='\t' -v pins="$pins" '
      BEGIN {
        while ((getline line < pins) > 0) {
          split(line, pair, "\t")
          pin[pair[1]] = pair[2]
        }
      }
      /^pane/ {
        key = $2 ":" $3 "." $6
        extra = pin[key]
        if (extra != "" && $11 != "" && $11 != ":") {
          cmd = substr($11, 2)
          if (extra ~ /^-s /) {
            # The inline restore mapping matches the public executable name.
            sub(/^([^ \t]*\/)?\.opencode2?-wrapped([ \t]+|$)/, "opencode ", cmd)
            if (cmd !~ /^([^ \t]*\/)?opencode2?([ \t]|$)/) { print; next }
            # Remove all stale resume flags, including adjacent ones.
            while (sub(/[ \t]+(-c|--continue|(-s|--session)(=|[ \t]+)[^ \t]+)([ \t]+|$)/, " ", cmd)) {}
          } else {
            gsub(/[ \t]+(-c|--continue)([ \t]+|$)/, " ", cmd)
            gsub(/[ \t]+(-r|--resume)[ \t]+[^-][^ \t]*/, " ", cmd)
            gsub(/[ \t]+(-r|--resume)([ \t]+|$)/, " ", cmd)
            gsub(/[ \t]+--conversation[ \t]+[^-][^ \t]*/, " ", cmd)
            gsub(/[ \t]+--(resume|conversation)=[^ \t]*/, " ", cmd)
          }
          sub(/^[ \t]+/, "", cmd)
          sub(/[ \t]+$/, "", cmd)
          $11 = ":" cmd " " extra
        }
        print
        next
      }
      { print }
    ' "$save_file" >"$save_file.tmp.$$" && mv "$save_file.tmp.$$" "$save_file"
  '';
  # Every agent hook calls this. On top of the indicator's own state script
  # it marks the agent's pane (@agent_state, shown per pane in the window
  # list by before-plugins.conf) and notifies: Hammerspoon on macOS (with
  # the pane, so a click focuses it), notify-send on Linux. Nothing is sent
  # when the state didn't change or you're already looking at that pane.
  agentState = pkgs.writeShellScriptBin "agent-state" ''
    # one-shot helper calls (ai-branch-name) must not touch any pane: without
    # TMUX_PANE the indicator would pick another agent pane of the same kind
    [ "''${AGENT_STATE_OFF:-}" = 1 ] && exit 0
    # OpenCode publishes pending permissions immediately, then asks for the
    # desktop alert only if the request survives the grace period.
    desktop=""
    case "''${1:-}" in
      --quiet|--notify) desktop="$1"; shift ;;
    esac
    "${tmux-agent-indicator}/share/tmux-plugins/agent-indicator/scripts/agent-state.sh" "$@"

    AGENT="" STATE=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --agent) AGENT="$2"; shift 2 ;;
        --state) STATE="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [ -n "$AGENT" ] && [ -n "$STATE" ] || exit 0

    pane="''${TMUX_PANE:-}"
    where="" focused="" prev=""
    if [ -n "$pane" ] && tmux display -p -t "$pane" "" >/dev/null 2>&1; then
      prev="$(tmux show -pqv -t "$pane" @agent_state)"
      where="$(tmux display -p -t "$pane" '#{session_name}:#{window_name}')"
      focused="$(tmux display -p -t "$pane" '#{&&:#{pane_active},#{&&:#{window_active},#{session_attached}}}')"
      # "idle" = finished and seen: no marker, but still known as an agent
      # pane (pr-watch only types into those)
      if [ "$STATE" = off ]; then
        tmux set -pu -t "$pane" @agent_state
      elif [ "$STATE" = done ] && [ "$focused" = 1 ]; then
        tmux set -p -t "$pane" @agent_state idle
      else
        tmux set -p -t "$pane" @agent_state "$STATE"
      fi
      # Recency for the agent switchers (ai-agent-list). Refreshed on every
      # hook event, even when the state itself did not change, so a long
      # running turn keeps its pane near the top.
      if [ "$STATE" = off ]; then
        tmux set -pu -t "$pane" @agent_state_updated
      else
        printf -v now '%(%s)T' -1
        tmux set -p -t "$pane" @agent_state_updated "$now"
      fi
      [ "$prev" != "$STATE" ] && tmux refresh-client -S 2>/dev/null
    fi
    # PreToolUse fires on every tool call: only transitions notify
    [ "$desktop" = --quiet ] && exit 0
    [ "$desktop" != --notify ] && [ -n "$pane" ] && [ "$prev" = "$STATE" ] && exit 0

    ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
      if pgrep -x "Hammerspoon" > /dev/null; then
        enc() { ${pkgs.jq}/bin/jq -rn --arg v "$1" '$v|@uri'; }
        # nanowm's URL handler, not `hs -c`: a backgrounded hs -c per state change could
        # overlap and wedge Hammerspoon's IPC port
        /usr/bin/open -g "hammerspoon://nanowm?cmd=agentState&state=$STATE&name=$AGENT&pane=$(enc "$pane")&where=$(enc "$where")&focused=$focused"
      fi
    ''}
    ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      notify-send() { ${pkgs.libnotify}/bin/notify-send "$@"; }
      if [ "$focused" != 1 ]; then
        label="$(printf '%s' "$AGENT" | sed 's/./\U&/')"
        case "$STATE" in
          # critical: most daemons keep it until dismissed
          needs-input) notify-send -a "$label" -u critical "$label needs input" "$where" ;;
          done) notify-send -a "$label" -u low -t 5000 "$label finished" "$where" ;;
        esac
      fi
    ''}
  '';
in
{

  programs.tmux = {
    enable = true;
    mouse = true;
    # Use system zsh on macOS (in /etc/shells) and nix zsh on Linux
    shell = if pkgs.stdenv.hostPlatform.isDarwin then "/bin/zsh" else "${pkgs.zsh}/bin/zsh";
    terminal = "xterm-256color";
    clock24 = true;
    baseIndex = 1;
    escapeTime = 0;
    keyMode = "vi";
    extraConfig = ''
      ${lib.readFile ./tmux/tmux.conf}

      # The outer terminal title names the window each client shows. The agent
      # focus path (dotfiles/hammerspoon/nanowm/agents.lua via tmux-focus-pane)
      # matches it to raise the right window: every Ghostty window belongs to one
      # process, so a client PID cannot identify it. tmux-focus-pane expands the
      # same set-titles-string from the target session, so this is its only
      # definition. No pane index: selecting a pane does not change the window.
      set -g set-titles on
      set -g set-titles-string '#{session_name}:#{window_index}'

      # Record the terminal window this client attached from, so the agent
      # menus can focus the right window (and switch to its workspace). The
      # helper exists only on Linux/Hyprland; the guard keeps macOS unchanged.
      set-hook -g client-attached 'run-shell "${tmuxUpdateEnv}/bin/tmux-update-env; command -v hypr-tmux-client >/dev/null 2>&1 && hypr-tmux-client record #{client_tty} #{client_pid} >/dev/null 2>&1 || true"'
      set-hook -g client-detached 'run-shell -b "command -v hypr-tmux-client >/dev/null 2>&1 && hypr-tmux-client detach #{client_tty} >/dev/null 2>&1 || true"'

      # Pin exact agent conversations into every resurrect save
      set -g @resurrect-hook-post-save-layout '${agentPinSessions}/bin/agent-pin-sessions'

      ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
        # Trigger sketchybar refresh on pane exit (catches agent exits without SessionEnd hooks, e.g. Claude)
        set-hook -g pane-exited "run-shell -b 'sketchybar --trigger ai_agent_update 2>/dev/null'"
      ''}
      # Visiting a finished agent's pane clears its ✓ in the window list.
      # Fixed hook indexes keep re-sourcing the config idempotent.
      set-hook -g 'pane-focus-in[90]' 'if -F "#{==:#{@agent_state},done}" "set -p @agent_state idle"'
      set-hook -g 'after-select-window[90]' 'if -F "#{==:#{@agent_state},done}" "set -p @agent_state idle"'
      set-hook -g 'after-select-pane[90]' 'if -F "#{==:#{@agent_state},done}" "set -p @agent_state idle"'

      # AI agent switcher: fzf --tmux popup listing all tracked agent panes
      bind-key A run-shell -b "tmux-agent-switcher"
      # Send output to the agent in this session (agent-send), as a code
      # block in its input box: `a` in copy mode sends the selection,
      # prefix S this pane's visible screen
      bind -T copy-mode-vi a send-keys -X copy-pipe-and-cancel "agent-send #{pane_id}"
      bind-key S run-shell -b "tmux capture-pane -p -J -t '#{pane_id}' | agent-send '#{pane_id}'"
      # Review the last agent turn in this pane's worktree (agent-checkpoint +
      # diffview); q closes the review and the popup
      bind-key D display-popup -E -w 95% -h 95% -d "#{pane_current_path}" "nvim -c 'let g:agent_review_popup = 1' -c AgentReview"
    '';
    plugins = with pkgs.tmuxPlugins; [
      {
        # HM writes a plugin's extraConfig right before its run-shell, and
        # programs.tmux.extraConfig after all plugins. Settings the plugins
        # read at load time (status-right, @continuum-*, @agent-indicator-*)
        # must come first, so they ride on the first plugin.
        plugin = sensible;
        extraConfig = ''
          ${lib.readFile ./tmux/before-plugins.conf}
          ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
            # Tmux Agent Indicator macOS integration
            # Hammerspoon is notified by the agent-state wrapper (with the pane)
            set -g @agent-indicator-notification-command "sketchybar --trigger ai_agent_update; case $AGENT_STATE in done|off) sleep 3 && sketchybar --trigger ai_agent_update;; esac"
          ''}
        '';
      }
      yank
      # vim-tmux-navigator
      tmux-fzf
      resurrectPatched
      continuum
      jump
      better-mouse-mode
      prefix-highlight
      urlview
      { plugin = tmux-agent-indicator; }
      # { plugin = inputs.minimal-tmux.packages.${pkgs.system}.default; }
    ];
  };

  home.packages = [
    tmuxUpdateEnv
    agentResume
    agentPinSessions
    (pkgs.writeShellScriptBin "tmux-agent-switcher" (lib.readFile ./scripts/tmux-agent-switcher))
    agentState
  ];

  # `programs.tmux.secureSocket` puts the socket under /run for login shells,
  # but systemd never sources the login-shell environment. The hand-written
  # ~/.config/systemd/user/tmux.service therefore started its server on /tmp,
  # splitting the machine into two servers: shells and the AI menu on /run,
  # the service's detached agents on /tmp with no attached clients. Pin the
  # unit to %t so every tmux client uses the same secure socket.
  #
  # This replaces the old hand-written unit on the next activation (Home
  # Manager backs the file up). It does not restart the running service, so
  # the existing /tmp server survives until the next reboot; restarting it
  # would run ExecStop against the old server and kill its panes.
  systemd.user.services.tmux = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit = {
      Description = "tmux default session (detached)";
      Documentation = [ "man:tmux(1)" ];
    };
    Service = {
      Type = "forking";
      Environment = [
        "DISPLAY=:0"
        "TMUX_TMPDIR=%t"
        "PATH=${config.home.profileDirectory}/bin:/run/current-system/sw/bin"
      ];
      ExecStart = "${config.programs.tmux.package}/bin/tmux new-session -d";
      ExecStop = [
        "${resurrectPatched}/share/tmux-plugins/resurrect/scripts/save.sh"
        "${config.programs.tmux.package}/bin/tmux kill-server"
      ];
      # tmux daemonises and owns its panes; ExecStop saves the layout and kills
      # the server, so systemd must not sweep the cgroup when stopping.
      KillMode = "none";
    };
    Install.WantedBy = [ "default.target" ];
  };

}
