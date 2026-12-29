{ lib, ... }:
{
  flake.modules.nixos.edge-hardware =
    { config, lib, ... }:
    let
      cfg = config.homelab.edge.hardware;
    in
    {
      options.homelab.edge.hardware = {
        memoryGib = lib.mkOption {
          type = lib.types.ints.positive;
          default = 4;
          description = ''
            Provider VPS memory size used for the Phase 3 BIOS VM rehearsal.
            Informational placeholder; it does not configure a VM or hardware.
          '';
        };
        diskDevice = lib.mkOption {
          type = lib.types.str;
          default = "/dev/vda";
          description = ''
            BIOS/GRUB boot disk device for the edge VPS. This module only points
            GRUB at the device; it never partitions, formats, or writes disks.
            The coordinator owns the disko/filesystems definition.
          '';
        };
      };

      config = {
        # BIOS VPS: GRUB on the virtio disk, not systemd-boot/EFI. Keep the
        # defaults overridable so a host file can set the same values without
        # a conflicting definition. base.nix ships systemd-boot enabled; replace
        # it explicitly because this machine has no ESP.
        boot.loader.systemd-boot.enable = lib.mkForce false;
        boot.loader.grub = {
          enable = lib.mkDefault true;
          device = lib.mkDefault cfg.diskDevice;
          efiSupport = lib.mkDefault false;
        };
      };
    };
}
