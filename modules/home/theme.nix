{ ... }:
{
  flake.modules.homeManager.theme =
    { config, lib, pkgs, ... }:
    let
      themeBundle = pkgs.runCommand "homelab-theme-bundle" {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.gawk
        ];
        homeDirectory = config.home.homeDirectory;
      } ''
        bash ${./files/theme/build-themes.sh} \
          "${pkgs.base16-schemes}/share/themes" \
          "$out" \
          "$homeDirectory"
      '';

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
}
