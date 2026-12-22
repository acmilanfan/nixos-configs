{ pkgs, lib, ... }: {

  # Shared with tmux-agent-switcher; tmux's server environment does not source
  # .zshrc, so the selector reads this file directly.
  home.file.".config/fzf/fzfrc".source = ../../../dotfiles/fzf/fzfrc;

  home.packages = with pkgs; [ zsh-you-should-use ];

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
    historyWidget.options = [
      "--sort"
      "--exact"
    ];
    # Use fd for better performance (falls back to find if fd not available)
    changeDirWidget.command = "fd --type d --hidden --exclude .git";
    changeDirWidget.options = [ "--preview" "'ls -la {}'" ];
  };

  programs.zsh = {
    enable = true;
    enableCompletion = false;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;
    defaultKeymap = "viins";
    autocd = true;
    plugins = [{
      name = "zsh-nix-shell";
      src = pkgs.zsh-nix-shell;
    }];
    shellAliases = {
      # Common aliases for all platforms
      ll = "ls -l";
      gs = "git status";
      gp = "git pull";
      oi = "cd ~/org/life && vim ~/org/life/index.org";
      yt = "cd ~/org/consume && vim ~/org/consume/youtube/youtube1.org";
      os = "(cd ~/org && git pull)";
      op = ''(cd ~/org && git add . && git commit -m "Sync" && git push)'';
      nb = "newsboat-sync";
      refresh = "exec zsh";

      # Development shells
      docker-shell = "nix develop ~/configs/nixos-configs/shell/java";
      java-shell = "nix develop ~/configs/nixos-configs/shell/java/pure";
      java-darwin-shell = "nix develop ~/configs/nixos-configs/shell/java/darwin --command zsh";
      go-darwin-shell = "nix develop ~/configs/nixos-configs/shell/go-node/darwin --command zsh";
      go-shell = "nix develop ~/configs/nixos-configs/shell/go-node";
      python-shell = "nix develop ~/configs/nixos-configs/shell/python";
      fhs-shell = "nix develop ~/configs/nixos-configs/shell/fhs";
    };
    initContent = ''
      if [ -n "$TMUX" ]; then
        export SSH_AUTH_SOCK="$HOME/.ssh/ssh_auth_sock"
      fi

      # `up [args]`: nix flake update in the config repo. A bare run (flags such
      # as --refresh allowed, no input names) also bumps the uvx-pinned PyPI
      # packages in pypi-pins.json. A function, not an alias, for that check;
      # the `function` form so re-sourcing over the old `up` alias still works.
      function up {
        cd "$HOME/configs/nixos-configs" || return
        nix flake update "$@" || return
        local arg
        for arg in "$@"; do
          [[ $arg == -* ]] || return 0
        done
        pypi-pins update
      }

      ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
        # `sup [args]`: prefetch the locked private wd-org-sync source as the
        # normal user before sudo. Root's Nix does not read the user's sops
        # GitHub token, so a fresh cache cannot fetch the flake input itself.
        function sup {
          prefetch-wd-org-sync || return $?
          sudo --preserve-env=SSH_AUTH_SOCK nixos-rebuild switch --flake "$HOME/configs/nixos-configs/#$NIX_SYSTEM" "$@" && hypr-reload-desktop
        }
      ''}

      autoload -U colors && colors
      PS1="%B%{$fg[cyan]%}$IN_NIX_SHELL%{$fg[red]%}[%{$fg[yellow]%}%n%{$fg[green]%}@%{$fg[blue]%}%M %{$fg[magenta]%}%~%{$fg[red]%}]%{$reset_color%}$%b "

      zstyle ':completion:*' menu select
      zmodload zsh/complist
      autoload -Uz compinit
      if [[ -n ''${ZDOTDIR:-$HOME}/.zcompdump(#qN.mh+24) ]]; then
        compinit
      else
        compinit -C
      fi
      _comp_options+=(globdots)

      # Shared with tmux-agent-switcher so the prefix+A popup uses the same
      # fzf theme; tmux's server environment does not source .zshrc.
      export FZF_DEFAULT_OPTS_FILE="$HOME/.config/fzf/fzfrc"
      export TERM='xterm-256color'

      # Use vim keys in tab complete menu
      export KEYTIMEOUT=1
      bindkey -M menuselect 'h' vi-backward-char
      bindkey -M menuselect 'k' vi-up-line-or-history
      bindkey -M menuselect 'l' vi-forward-char
      bindkey -M menuselect 'j' vi-down-line-or-history
      bindkey -v '^?' backward-delete-char
      # Change cursor shape for different vi modes.
      function zle-keymap-select {
        if [[ ''${KEYMAP} == vicmd ]] ||
           [[ $1 = 'block' ]]; then
          echo -ne '\e[1 q'
        elif [[ ''${KEYMAP} == main ]] ||
             [[ ''${KEYMAP} == viins ]] ||
             [[ ''${KEYMAP} = \'\' ]] ||
             [[ $1 = 'beam' ]]; then
          echo -ne '\e[5 q'
        fi
      }
      zle -N zle-keymap-select
      zle-line-init() {
          zle -K viins # initiate `vi insert` as keymap (can be removed if `bindkey -V` has been set elsewhere)
          echo -ne "\e[5 q"
      }
      zle -N zle-line-init
      echo -ne '\e[5 q' # Use beam shape cursor on startup.
      preexec() { echo -ne '\e[5 q' ;} # Use beam shape cursor for each new prompt.

      # Use lf to switch directories and bind it to ctrl-o
      mkcd() {
        mkdir -p "$@" && cd "$1"
      }

      lfcd () {
          tmp="$(mktemp)"
          lf -last-dir-path="$tmp" "$@"
          if [ -f "$tmp" ]; then
              dir="$(cat "$tmp")"
              rm -f "$tmp"
              [ -d "$dir" ] && [ "$dir" != "$(pwd)" ] && cd "$dir"
          fi
      }
      bindkey -s '^o' 'lfcd\n'

      # Edit line in vim with ctrl-e:
      autoload edit-command-line; zle -N edit-command-line
      bindkey '^e' edit-command-line

      # Rebind fzf cd widget to Ctrl+G (Alt+C conflicts with Hammerspoon)
      bindkey '^g' fzf-cd-widget

      # Worktree switch: Ctrl+X w → fzf-pick a worktree and cd into it
      # (or `wt-sw <path|dir|branch>`)
      wt-sw() {
        local selected
        selected=$(worktree-switch "$@" 2>/dev/null)
        [[ -n "$selected" ]] && cd "$selected"
      }
      bindkey -s '^xw' 'wt-sw\n'

      # Worktree new: Ctrl+X n → the wt-new script (prompts for a task or
      # branch, creates the worktree sibling, optionally opens an agent;
      # `wt-new --help` for the non-interactive flags)
      bindkey -s '^xn' 'wt-new\n'

      # Worktree remove: Ctrl+X d → fzf-pick a linked worktree and remove it
      # (or `wt-rm [--force] [--kill-session] <path|dir|branch>`)
      wt-rm() {
        worktree-remove "$@"
      }
      bindkey -s '^xd' 'wt-rm\n'
    '';
  };

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings."github.com" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      User = "git";
      IdentityFile = "~/.ssh/id_ed25519";
      IdentitiesOnly = true;
    };
    settings."*" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      addKeysToAgent = "yes";
      useKeychain = "yes";
    };
  };

}
