{ inputs, config, ... }:
{
  flake.nixosConfigurations.edge = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    # BIOS VPS: replace base's systemd-boot with GRUB on /dev/vda.
    modules = (with config.flake.modules.nixos; [ base proxy ]) ++ [ { networking.hostName = "edge"; } ];
  };
}
