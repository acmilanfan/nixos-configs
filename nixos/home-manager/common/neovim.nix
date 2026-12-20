{
  pkgs,
  lib,
  unstable,
  inputs,
  ...
}:

let
  customPlugins = pkgs.callPackage ./neovim/plugins.nix {
    inherit (pkgs.vimUtils) buildVimPlugin;
    inherit inputs;
  };
  jdtlsWrapped = pkgs.writeShellScriptBin "jdtls" ''
    ${unstable.jdt-language-server}/bin/jdtls \
      --jvm-arg=-javaagent:${unstable.lombok}/share/java/lombok.jar
  '';
in
{
  home.packages = with pkgs; [
    (writeShellScriptBin "tmux-sessionizer" (lib.readFile ./scripts/tmux-sessionizer))
    jdtlsWrapped
    tree-sitter
    ripgrep
    gopls
    gotests
    lua-language-server
    nil
    sqls
    fd
    go
    lombok
    maven
    stylua
    kotlin-language-server
    terraform-ls
    yaml-language-server
    yamllint
    yamlfix
    statix
    google-java-format
    golines
    goimports-reviser
    lemminx
    # codeium
    checkstyle
    # goose-cli
    unzip
    vue-language-server
    bash-language-server
    reftools
    typescript
    typescript-language-server
    vscode-json-languageserver
    # vscode-eslint-language-server for the eslint LSP; low priority so
    # vscode-json-languageserver keeps its vscode-json-language-server binary.
    (lib.lowPrio vscode-langservers-extracted)
    prettier
    eslint
    graphql-language-service-cli
    fixjson
    # vscode-extensions.vscjava.vscode-java-test
  ];

  home.sessionVariables = {
    EDITOR = "nvim";
    VISUAL = "nvim";
    # AI proxy keys, GitHub/Sonar tokens and the RAG/scorecard MCP URLs come
    # from the sops-rendered ai-env.sh (./sops.nix), never from /nix/store.
  };

  # Place Lua configuration files in ~/.config/nvim/lua/
  xdg.configFile = {
    "nvim/lua/init.lua".source = ./neovim/lua/init.lua;
    "nvim/lua/config.lua".source = ./neovim/lua/config.lua;
    "nvim/lua/plugins".source = ./neovim/lua/plugins;
  };

  programs.neovim = {
    enable = true;
    vimAlias = true;
    withNodeJs = true;
    package = unstable.neovim-unwrapped;
    extraLuaPackages =
      luaPkgs: with luaPkgs; [
        lua-curl
        mimetypes
        xml2lua
        nvim-nio
        tree-sitter-orgmode
      ];
    plugins = with unstable.vimPlugins; [
      vim-nix
      customPlugins.org-bullets
      # customPlugins.headlines-nvim
      customPlugins.nvim-macroni
      customPlugins.lsplinks-nvim
      vim-table-mode
      sniprun
      diffview-nvim
      dracula-nvim
      kanagawa-nvim
      tokyonight-nvim
      onedark-nvim
      rose-pine
      # vim-colors-solarized
      # solarized-nvim
      # nvim-solarized-lua
      nvim-notify
      luasnip
      trouble-nvim
      lazygit-nvim
      plenary-nvim
      telescope-symbols-nvim
      vim-sleuth
      telescope-fzf-native-nvim
      nvim-lspconfig
      cmp-nvim-lsp
      firenvim
      # vim-tmux-navigator
      nvim-jdtls
      cmp-emoji
      friendly-snippets
      FTerm-nvim
      telescope-ui-select-nvim
      undotree
      nvim-navic
      rainbow-delimiters-nvim
      cmp-fuzzy-path
      cmp-buffer
      cmp_luasnip
      cmp-nvim-lua
      cmp-tmux
      bigfile-nvim
      vim-tmux-clipboard
      twilight-nvim
      SchemaStore-nvim
      vim-repeat
      lf-vim
      nvim-treesitter-textobjects
      nvim-treesitter.withAllGrammars
      telescope-nvim
      lualine-nvim
      orgmode
      nvim-cmp
      # nightfox's Vim-only lib/vim/init.lua overwrites Neovim 0.13's
      # vim.log (dropping vim.log.new), which breaks nvim's autoread
      # runtime plugin during the require-check. Neovim never loads it.
      (nightfox-nvim.overrideAttrs (old: {
        nvimSkipModules = (old.nvimSkipModules or [ ]) ++ [ "nightfox.lib.vim.init" ];
      }))
      nvim-web-devicons
      hop-nvim
      indent-blankline-nvim
      comment-nvim
      which-key-nvim
      noice-nvim
      inc-rename-nvim
      fidget-nvim
      gitsigns-nvim
      (go-nvim.overrideAttrs (_old: {
        doCheck = false;
      }))
      (customPlugins.telescope-orgmode.overrideAttrs (_old: {
        doCheck = false;
      }))
      todo-comments-nvim
      harpoon2
      none-ls-nvim
      nvim-autopairs
      highlight-undo-nvim
      nvim-surround
      pkgs.vimPlugins.refactoring-nvim
      rest-nvim
      # windsurf-nvim
      barbecue-nvim
      nvim-navbuddy
      hardtime-nvim
      actions-preview-nvim
      zen-mode-nvim
      cloak-nvim
      nvim-pqf
      snacks-nvim
      oil-nvim
      avante-nvim
      minuet-ai-nvim
      render-markdown-nvim
    ];
    # Load the main init.lua which requires all other modules
    initLua = ''
      -- ts_ls loads @vue/typescript-plugin from here (vue_ls hybrid mode).
      vim.g.vue_language_server_path = "${pkgs.vue-language-server}/lib/language-tools/packages/language-server"
      require("init")
    '';
  };

}
