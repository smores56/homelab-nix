{ ... }:
{
  flake.modules.homeManager.base =
    { config, lib, pkgs, ... }:
    let
      realHomeManager = config.programs.home-manager.package;
      # Home Manager's default flake lookup probes with `nix eval --apply`, which
      # iets does not implement; pass the host attribute explicitly instead.
      homeManagerWrapper = pkgs.writeShellApplication {
        name = "home-manager";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          real="${lib.getExe realHomeManager}"
          configFlake="''${XDG_CONFIG_HOME:-$HOME/.config}/home-manager/flake.nix"

          explicit=0
          for arg in "$@"; do
            case "$arg" in
              --flake|--flake=*|-f|--file|-h|--help|--version)
                explicit=1
                ;;
            esac
          done

          if [[ ! -v HOME_MANAGER_CONFIG && $explicit -eq 0 && -e "$configFlake" ]]; then
            resolved="$(readlink -f "$configFlake")"
            exec "$real" --flake "''${resolved%/*}#$(uname -n)" "$@"
          fi

          exec "$real" "$@"
        '';
      };
      # Keep upstream completions and locale while replacing only the CLI.
      homeManager = pkgs.runCommand "home-manager" { } ''
        mkdir -p $out/bin
        ln -s ${homeManagerWrapper}/bin/home-manager $out/bin/home-manager
        ln -s ${realHomeManager}/share $out/share
      '';
    in
    {
      home.username = "smores";
      home.homeDirectory = "/var/home/smores";
      home.stateVersion = "26.05";
      # A live-edited program file must not stop the whole activation.
      home.backupFileExtension = "hm-bak";
      home.overwriteBackup = true;
      home.packages = [ homeManager ];
      # The user's own bash/zsh rc files stay theirs; only fish is managed.
      home.shell.enableBashIntegration = false;
      home.shell.enableZshIntegration = false;
      home.shell.enableFishIntegration = false;
    };
}
