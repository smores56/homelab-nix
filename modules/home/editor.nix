{ ... }:
{
  flake.modules.homeManager.editor =
    { config, lib, pkgs, ... }:
    let
      mitosFiles = "${config.home.homeDirectory}/Repos/github.com/smores56/homelab-nix/modules/home/files/mitos";
      yaziIcons = [
        { name = "Applications"; text = "󰀻"; fg = "cyan"; }
        { name = "Desktop"; text = ""; fg = "cyan"; }
        { name = "Documents"; text = ""; fg = "cyan"; }
        { name = "Downloads"; text = ""; fg = "cyan"; }
        { name = "Music"; text = ""; fg = "cyan"; }
        { name = "Pictures"; text = ""; fg = "cyan"; }
        { name = "Public"; text = ""; fg = "cyan"; }
        { name = "Repos"; text = "󰳏"; fg = "cyan"; }
        { name = "Sync"; text = "󰘿"; fg = "cyan"; }
        { name = "Videos"; text = ""; fg = "cyan"; }
      ];
    in
    {
      # Mitos has no Home Manager module yet; keep the configs live-edited in
      # the checkout.
      xdg.configFile."mitos/config.toml".source =
        config.lib.file.mkOutOfStoreSymlink "${mitosFiles}/config.toml";
      xdg.configFile."mitos/languages.toml".source =
        config.lib.file.mkOutOfStoreSymlink "${mitosFiles}/languages.toml";
      xdg.configFile."rumdl/rumdl.toml".source = ./files/rumdl/rumdl.toml;

      programs.lazygit = {
        enable = true;
        settings = {
          os = {
            edit = "ms -- {{filename}}";
            editAtLine = "ms -- {{filename}}:{{line}}";
            editAtLineAndWait = "ms -- {{filename}}:{{line}}";
            editInTerminal = true;
          };
          gui.nerdFontsVersion = "3";
        };
      };

      programs.yazi = {
        enable = true;
        settings.mgr.sort_by = "natural";
        theme.icon.prepend_dirs = yaziIcons;
        extraPackages = with pkgs; [
          file
          _7zz
          chafa
          poppler-utils
          ffmpeg
          imagemagick
          resvg
          jq
          ripgrep
          fd
          fzf
        ];
      };

      programs.ruff.enable = true;
      programs.ty.enable = true;

      home.packages = with pkgs; [
        markdown-oxide
        lua-language-server
        taplo
        rumdl
        yamllint
      ];
    };
}
