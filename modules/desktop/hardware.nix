{ inputs, lib, ... }:
let
  diskDevice = "/dev/disk/by-id/nvme-XPG_MARS_970_PLUS_2Q02291QG22Y";

  hardwareModule =
    { config, ... }:
    {
      imports = [ inputs.disko.nixosModules.disko ];

      # The laptop's Intel CNVi radio is MLD-only and needs linux-firmware;
      # normal NixOS hardware scans enable these two defaults. The display and
      # audio firmware also ride the redistributable bundle.
      hardware.enableRedistributableFirmware = true;
      hardware.cpu.intel.updateMicrocode = true;

      # Phase 4 installs the laptop with this layout. Keep the interactive
      # passphrase keyslot and enroll the three YubiKeys beside it; FIDO2 is
      # tried first at boot, then the passphrase.
      disko.devices.disk.main = {
        type = "disk";
        device = diskDevice;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              name = "ESP";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = {
              size = "100%";
              name = "root";
              content = {
                type = "luks";
                name = "cryptroot";
                askPassword = true;
                enrollFido2 = false;
                enrollRecovery = false;
                settings = {
                  allowDiscards = true;
                  crypttabExtraOpts = [ "fido2-device=auto" ];
                };
                content = {
                  type = "btrfs";
                  extraArgs = [ "-f" ];
                  subvolumes = {
                    "/root" = {
                      mountpoint = "/";
                      mountOptions = [
                        "compress=zstd"
                        "noatime"
                      ];
                    };
                    "/home" = {
                      mountpoint = "/var/home";
                      mountOptions = [
                        "compress=zstd"
                        "noatime"
                      ];
                    };
                    "/nix" = {
                      mountpoint = "/nix";
                      mountOptions = [
                        "compress=zstd"
                        "noatime"
                      ];
                    };
                  };
                };
              };
            };
          };
        };
      };

      boot.initrd.systemd.fido2.enable = true;
    };
in
{
  flake.modules.nixos.desktop-hardware = hardwareModule;

  perSystem = { pkgs, ... }:
    let
      c = inputs.self.nixosConfigurations.smorespro.config;
      failed = builtins.filter (x: !x.ok) [
        {
          ok = c.disko.devices.disk.main.device == diskDevice;
          msg = "disk device";
        }
        {
          ok = c.fileSystems."/boot".fsType == "vfat" && c.fileSystems."/boot".device == "/dev/disk/by-partlabel/disk-main-ESP";
          msg = "ESP filesystem";
        }
        {
          ok =
            c.fileSystems."/".fsType == "btrfs"
            && c.fileSystems."/".device == "/dev/mapper/cryptroot"
            && lib.elem "subvol=/root" c.fileSystems."/".options;
          msg = "root filesystem";
        }
        {
          ok =
            c.fileSystems."/var/home".fsType == "btrfs"
            && c.fileSystems."/var/home".device == "/dev/mapper/cryptroot"
            && lib.elem "subvol=/home" c.fileSystems."/var/home".options;
          msg = "home subvolume";
        }
        {
          ok =
            c.fileSystems."/nix".fsType == "btrfs"
            && c.fileSystems."/nix".device == "/dev/mapper/cryptroot"
            && lib.elem "subvol=/nix" c.fileSystems."/nix".options;
          msg = "nix subvolume";
        }
        {
          ok = c.boot.initrd.luks.devices ? cryptroot;
          msg = "cryptroot initrd device";
        }
        {
          ok = lib.elem "fido2-device=auto" c.boot.initrd.luks.devices.cryptroot.crypttabExtraOpts;
          msg = "FIDO2 crypttab option";
        }
        {
          ok = c.boot.initrd.luks.devices.cryptroot.allowDiscards == true;
          msg = "LUKS allowDiscards";
        }
        {
          ok = c.boot.initrd.systemd.fido2.enable == true;
          msg = "initrd FIDO2 support";
        }
        {
          ok = c.boot.loader.systemd-boot.enable == true;
          msg = "systemd-boot";
        }
        {
          ok = c.hardware.enableRedistributableFirmware;
          msg = "redistributable firmware";
        }
        {
          ok = c.hardware.cpu.intel.updateMicrocode;
          msg = "Intel microcode updates";
        }
      ];
    in
    {
      checks.desktop-hardware =
        if failed != [ ] then
          throw "desktop-hardware check failed: ${lib.concatMapStringsSep ", " (x: x.msg) failed}"
        else
          pkgs.writeText "check-desktop-hardware" "ok\n";
    };
}
