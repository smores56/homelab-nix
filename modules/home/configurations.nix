{ inputs, config, ... }:
let
  system = "x86_64-linux";
  # Unfree is allowed for the personal 1Password CLI (and later laptop apps).
  pkgs = import inputs.nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };

  mkHome = host: hostModules: inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      config.flake.modules.homeManager.base
      config.flake.modules.homeManager.shell
      config.flake.modules.homeManager.git
      config.flake.modules.homeManager.editor
      config.flake.modules.homeManager.terminal
      config.flake.modules.homeManager.theme
      config.flake.modules.homeManager.tools
      config.flake.modules.homeManager.agents
    ] ++ hostModules ++ [
      ({ config, lib, pkgs, ... }:
        let
          marker = "${config.xdg.stateHome}/homelab-nix-apply.failed";
          recordResult = pkgs.writeShellScript "homelab-nix-upgrade-marker" ''
            if [ "''${SERVICE_RESULT:-}" = success ] && [ "''${EXIT_CODE:-}" = exited ] && [ "''${EXIT_STATUS:-}" = 0 ]; then
              rm -f ${lib.escapeShellArg marker}
            else
              mkdir -p ${lib.escapeShellArg (dirOf marker)}
              : > ${lib.escapeShellArg marker}
            fi
          '';
        in
        {
          services.home-manager.autoUpgrade = {
            enable = true;
            frequency = "*:0/15";
            useFlake = true;
            flakeUrl = "github:smores56/homelab-nix#${host}";
            flags = [ "--refresh" ];
          };
          systemd.user.services.home-manager-auto-upgrade.Service.ExecStopPost =
            "${recordResult}";
        })
    ];
  };
  homes = {
    smorespro = mkHome "smorespro" [ config.flake.modules.homeManager.desktopLinux ];
    smortress = mkHome "smortress" [ ];
  };
in
{
  flake.homeConfigurations = homes // {
    # Home Manager's default flake lookup probes user@host, then percent-encodes
    # @ in the attr path; iets looks up the encoded name literally.
    "smores@smorespro" = homes.smorespro;
    "smores@smortress" = homes.smortress;
    "smores%40smorespro" = homes.smorespro;
    "smores%40smortress" = homes.smortress;
  };
}
