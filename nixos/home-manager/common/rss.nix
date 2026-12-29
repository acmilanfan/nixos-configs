{ pkgs, lib, ... }:
let
  youtubeNotify = pkgs.writeShellScript "newsboat-youtube-notify" ''
    /usr/bin/osascript - "$1" <<'APPLESCRIPT'
    on run argv
      display notification (item 1 of argv) with title "YouTube to Org"
    end run
    APPLESCRIPT
  '';
  youtubeSave = pkgs.writeShellScript "newsboat-youtube-save" ''
    helper=${pkgs.youtube-org}/bin/youtube-org
    # Newsboat ignores exit status/stderr: only nonempty stdout signals failure.
    if [ ! -x "$helper" ]; then
      printf '%s\n' 'Nix youtube-org helper unavailable; apply the configuration with sup'
      exit 1
    fi
    if message=$("$helper" bookmark "$@" 2>&1); then
      /bin/sh ${youtubeNotify} "$message" >/dev/null 2>&1 || true
      exit 0
    else
      printf '%s' "''${message:-YouTube capture failed; keep the video open and retry}" | /usr/bin/tr '\r\n' '  '
      printf '\n'
      exit 1
    fi
  '';
in {

  # Wrapper that syncs the cache from/to the Nextcloud folder only while
  # newsboat is not running, so the SQLite file is never copied mid-write.
  # flock: cross-platform (macOS has none), used to serialise wrapper runs.
  home.packages = [
    (pkgs.writeShellScriptBin "newsboat-sync"
      (builtins.replaceStrings [ "@flock@" "@sqlite3@" "@coreutils@" ] [
        "${pkgs.flock}/bin/flock"
        "${pkgs.sqlite}/bin/sqlite3"
        "${pkgs.coreutils}/bin"
      ] (builtins.readFile ./newsboat-sync.sh)))
  ] ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ pkgs.youtube-org ];

programs.newsboat = {
    enable = true;

    # Stock bookmark macros cannot observe save failure. Keep the read-state
    # update inside Newsboat, after confirmed noninteractive bookmark success.
    package = if pkgs.stdenv.hostPlatform.isDarwin then pkgs.newsboat.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ../../common/pkgs/newsboat-bookmark-mark-read.patch ];
      doCheck = true;
    }) else pkgs.newsboat;

    extraConfig = ''
      # Cross-platform browser command: uses xdg-open on Linux and falls back to open on macOS.
      browser "(command -v xdg-open >/dev/null 2>&1 && xdg-open '%u' || open '%u') & sleep 0.2"

      # Newsboat Nightfox theme. Only the terminal default and ANSI 0-15 are
      # used: those are the Nightfox palette in dotfiles/ghostty/config and
      # alacritty.nix, so newsboat follows the same colors as Neovim instead of
      # approximating them with fixed xterm indices.
      color background          default  default
      color listnormal          default  default
      color listnormal_unread   color12  default
      color listfocus           color15  color8
      color listfocus_unread    color15  color8 bold
      color info                color7   color0
      color hint-key            color11  color0 bold
      color title               color6   color0 bold
      color article             default  default
      color end-of-text-marker  color8   default

      # highlights (titles, links, references)
      highlight article "^(Feed|Link):.*$"         color6 default bold
      highlight article "^(Title|Date|Author):.*$" color6 default bold
      highlight article "https?://[^ ]+"           color4 default underline
      highlight article "\\[[0-9]+\\]"             color2 default bold
      highlight article "\\[image\\ [0-9]+\\]"     color2 default bold
      highlight feedlist "^─.*$"                   color6 color0 bold

      # keybindings
      unbind-key ENTER
      unbind-key j
      unbind-key k
      unbind-key J
      unbind-key K

      bind-key j down
      bind-key k up
      bind-key l open
      bind-key h quit
      bind-key ^A open-all-unread-in-browser-and-mark-read
    '' + lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''

      # Explicitly save only the selected YouTube video. No metadata prompts.
      bookmark-cmd "${youtubeSave}"
      bookmark-autopilot yes
      bookmark-interactive no
      bookmark-mark-read yes
      bind-key s bookmark articlelist
      bind-key s bookmark article
    '';
  };

}
