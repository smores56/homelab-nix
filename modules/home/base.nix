{ ... }:
{
  flake.modules.homeManager.base =
    { config, lib, pkgs, ... }:
    let
      # Home Manager's default flake lookup probes with `nix eval --apply`, which
      # iets does not implement; pass the host attribute explicitly instead.
      homeManager = pkgs.writeShellApplication {
        name = "home-manager";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          real="${lib.getExe config.programs.home-manager.package}"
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
    in
    {
      home.username = "smores";
      home.homeDirectory = "/var/home/smores";
      home.stateVersion = "26.05";
      # A live-edited program file must not stop the whole activation.
      home.backupFileExtension = "hm-bak";
      home.overwriteBackup = true;
      programs.home-manager.enable = true;
      home.file.".local/bin/home-manager" = {
        source = "${homeManager}/bin/home-manager";
        executable = true;
      };
      # The user's own bash/zsh rc files stay theirs; only fish is managed.
      home.shell.enableBashIntegration = false;
      home.shell.enableZshIntegration = false;
      home.shell.enableFishIntegration = false;
    };
}
