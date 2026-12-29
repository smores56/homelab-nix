{ config, ... }:
{
  flake.modules.nixos.desktop = {
    imports = [
      config.flake.modules.nixos.desktop-hardware
      config.flake.modules.nixos.desktop-session
      config.flake.modules.nixos.desktop-pam
      config.flake.modules.nixos.desktop-apps
    ];
  };
}
