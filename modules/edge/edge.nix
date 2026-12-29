{ config, ... }:
{
  flake.modules.nixos.edge = {
    imports = [
      config.flake.modules.nixos.edge-hardware
      config.flake.modules.nixos.edge-network
      config.flake.modules.nixos.edge-ssh
      config.flake.modules.nixos.edge-caddy
      config.flake.modules.nixos.edge-recovery
    ];
  };
}
