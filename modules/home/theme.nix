{ inputs, ... }:
let
  mkThemeBundle = pkgs: homeDirectory:
    pkgs.runCommand "homelab-theme-bundle" {
      nativeBuildInputs = [
        pkgs.bash
        pkgs.coreutils
        pkgs.gawk
      ];
      inherit homeDirectory;
    } ''
      bash ${./files/theme/build-themes.sh} \
        "${pkgs.base16-schemes}/share/themes" \
        "$out" \
        "$homeDirectory" \
        "${inputs.mitos}/runtime/themes"
    '';
in
{
  flake.modules.homeManager.theme =
    { config, lib, pkgs, ... }:
    let
      themeBundle = mkThemeBundle pkgs config.home.homeDirectory;

      theme = pkgs.writeShellApplication {
        name = "theme";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gawk
          pkgs.gnused
          pkgs.fzf
          pkgs.procps
        ];
        text = ''
          export THEME_BUNDLE="${themeBundle}"
        '' + builtins.readFile ./files/theme/theme.sh;
      };
    in
    {
      home.file.".local/bin/theme".source = "${theme}/bin/theme";
      home.file.".local/bin/theme".executable = true;

      # Active theme files live outside Home Manager's managed paths so an
      # activation never resets the scheme chosen at runtime.
      home.activation.themeEnsure =
        lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
          run ${theme}/bin/theme ensure
        '';
    };

  perSystem = { pkgs, ... }:
    let
      themeBundle = mkThemeBundle pkgs "/var/home/smores";
    in
    {
      checks.theme-bundle = pkgs.runCommand "check-theme-bundle" {
        nativeBuildInputs = [ pkgs.python3 pkgs.coreutils ];
      } ''
        python3 - <<'PY'
        from pathlib import Path

        bundle = Path("${themeBundle}")
        themes = Path("${inputs.mitos}/runtime/themes")
        directories = sorted(path for path in bundle.iterdir() if path.is_dir())
        assert directories, "theme bundle is empty"
        assert (bundle / "rose-pine-moon").is_dir(), "default scheme is missing"
        for directory in directories:
            active = (directory / "mitos-active.toml").read_text()
            marker = 'inherits = "'
            assert marker in active, directory
            name = active.split(marker, 1)[1].split('"', 1)[0]
            assert (themes / f"{name}.toml").is_file(), (directory.name, name)
        PY
        touch $out
      '';
    };
}
