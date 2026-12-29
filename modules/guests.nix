{ lib, config, inputs, ... }:
{
  imports = [ inputs.flake-parts.flakeModules.modules ];
  options.guests = lib.mkOption {
    default = { };
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        module = lib.mkOption { type = lib.types.deferredModule; };
        address = lib.mkOption { type = lib.types.str; };
        port = lib.mkOption { type = lib.types.port; };
        domain = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
      };
    });
  };
  config = {
    systems = [ "x86_64-linux" "aarch64-darwin" ];
    flake.nixosConfigurations = lib.mapAttrs (
      name: g:
      inputs."nixpkgs-${name}".lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          inputs.microvm.nixosModules.microvm
          g.module
          {
            networking.hostName = name;
            networking.firewall.allowedTCPPorts = [ g.port ];
            microvm.hypervisor = "qemu";
            system.stateVersion = "26.05";
          }
        ];
      }
    ) config.guests;
    flake.modules.nixos.guests = {
      imports = [ inputs.microvm.nixosModules.host ];
      microvm.vms = lib.mapAttrs (name: _: {
        evaluatedConfig = inputs.self.nixosConfigurations.${name};
        restartIfChanged = true;
      }) config.guests;
    };
    flake.modules.nixos.proxy.services.caddy = {
      enable = true;
      virtualHosts = lib.mapAttrs' (
        _: g: lib.nameValuePair g.domain { extraConfig = "reverse_proxy ${g.address}:${toString g.port}"; }
      ) (lib.filterAttrs (_: g: g.domain != null) config.guests);
    };
  };
}
