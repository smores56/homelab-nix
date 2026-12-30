{ inputs, lib, ... }:
let
  hardwareModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.edge.hardware;
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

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
            BIOS/GRUB boot disk device for the edge VPS.
          '';
        };
      };

      config = {
        # BIOS VPS: GPT with a 1 MiB BIOS boot partition for GRUB and one ext4
        # root partition filling the rest of the disk.
        disko.devices.disk.main = {
          type = "disk";
          device = cfg.diskDevice;
          content = {
            type = "gpt";
            partitions = {
              bios = {
                size = "1M";
                type = "EF02";
                attributes = [ 0 ];
              };
              root = {
                size = "100%";
                content = {
                  type = "filesystem";
                  format = "ext4";
                  mountpoint = "/";
                };
              };
            };
          };
        };

        # BIOS VPS: GRUB on the virtio disk, not systemd-boot/EFI. Keep the
        # defaults overridable so a host file can set the same values without
        # a conflicting definition. base.nix ships systemd-boot enabled; replace
        # it explicitly because this machine has no ESP.
        boot.loader.systemd-boot.enable = lib.mkForce false;
        boot.loader.grub = {
          enable = lib.mkDefault true;
          # disko points grub.devices at the disk whose GPT has the EF02
          # partition, so do not also set grub.device (that duplicates the
          # device in mirroredBoots).
          efiSupport = lib.mkDefault false;
        };

        # The VPS disk is virtio (/dev/vda); NixOS does not include virtio
        # storage modules in the initrd by default, so the stage-1 mount of
        # /dev/disk/by-partlabel/disk-main-root would time out without these.
        boot.initrd.availableKernelModules = [
          "virtio_pci"
          "virtio_blk"
          "virtio_scsi"
        ];
      };
    };
in
{
  flake.modules.nixos.edge-hardware = hardwareModule;

  perSystem = { pkgs, ... }:
    let
      c = inputs.self.nixosConfigurations.smoresnet.config;
      failed = builtins.filter (x: !x.ok) [
        {
          ok = c.homelab.edge.hardware.memoryGib == 4;
          msg = "4 GiB rehearsal target";
        }
        {
          ok = c.disko.devices.disk.main.device == "/dev/vda";
          msg = "edge disk device";
        }
        {
          ok =
            c.disko.devices.disk.main.content.type == "gpt"
            && c.disko.devices.disk.main.content.partitions.bios.type == "EF02";
          msg = "GPT BIOS boot partition";
        }
        {
          ok =
            c.fileSystems."/".fsType == "ext4"
            && c.fileSystems."/".device == "/dev/disk/by-partlabel/disk-main-root";
          msg = "root ext4 filesystem";
        }
        {
          ok =
            c.boot.loader.grub.enable
            && c.boot.loader.grub.devices == [ "/dev/vda" ]
            && !c.boot.loader.grub.efiSupport;
          msg = "BIOS GRUB on /dev/vda";
        }
        {
          ok = !c.boot.loader.systemd-boot.enable;
          msg = "systemd-boot disabled";
        }
        {
          ok = builtins.all (m: builtins.elem m c.boot.initrd.availableKernelModules) [
            "virtio_pci"
            "virtio_blk"
            "virtio_scsi"
          ];
          msg = "virtio storage modules in initrd";
        }
      ];
    in
    {
      checks.edge-hardware =
        if failed != [ ] then
          throw "edge-hardware check failed: ${lib.concatMapStringsSep ", " (x: x.msg) failed}"
        else
          pkgs.writeText "check-edge-hardware" "ok\n";
    };
}
