{ inputs, config, ... }:
{
  flake.nixosConfigurations.smoresnet = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ base deploy ]) ++ [
      {
        networking.hostName = "smoresnet";
        # BIOS VPS: replace base's systemd-boot with GRUB on /dev/vda.
        boot.loader.systemd-boot.enable = inputs.nixpkgs.lib.mkForce false;
        boot.loader.grub = {
          enable = true;
          device = "/dev/vda";
        };
      }
    ];
  };
}
