{ inputs, ... }:
let
  mkMitos = pkgs:
    # Upstream builds its source with lib.fileset.gitTracked, which cannot see
    # .git in a GitHub flake input; the flake input tree is the same source.
    inputs.mitos.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (_: {
      src = inputs.mitos;
    });
in
{
  flake.modules.homeManager.editor =
    { config, lib, pkgs, ... }:
    let
      mitos = mkMitos pkgs;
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

      home.packages = [
        mitos
      ] ++ (with pkgs; [
        markdown-oxide
        lua-language-server
        taplo
        rumdl
        yamllint
      ]);
    };

  perSystem = { pkgs, ... }: {
    packages.mitos = mkMitos pkgs;
    checks.mitos-config = pkgs.runCommand "check-mitos-config" {
      nativeBuildInputs = [ pkgs.python3 pkgs.coreutils ];
    } ''
      python3 - <<'PY'
      import tomllib
      from pathlib import Path

      config = tomllib.loads(Path("${./files/mitos/config.toml}").read_text())
      assert config["theme"] == "active", config.get("theme")
      languages = tomllib.loads(Path("${./files/mitos/languages.toml}").read_text())
      names = {language["name"] for language in languages["language"]}
      assert {"python", "json", "markdown", "toml"} <= names, names
      PY
      test -x ${mkMitos pkgs}/bin/ms
      touch $out
    '';
  };
}
