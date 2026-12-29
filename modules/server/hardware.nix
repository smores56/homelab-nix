  { inputs, lib, ... }:
let
  hardwareModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.server.hardware;
      disk980 = "/dev/disk/by-id/nvme-Samsung_SSD_980_PRO_1TB_S5P2NG0NC04320K";
      rootOptions = [
        "compress=zstd"
        "noatime"
      ];
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      options.homelab.server.hardware = {
        systemDisk = lib.mkOption {
          type = lib.types.str;
          default = disk980;
          description = ''
            The Samsung 980 PRO system disk. The old Fedora CoreOS system and
            its ZFS pool are wiped; the 970 (`restic-ssd`) and the 5 TB HDD
            (`restic-hdd`) are never named by disko.
          '';
        };
      };

      config = {
        # UEFI server: systemd-boot on the 980's ESP and one LUKS container
        # holding one btrfs filesystem. Root and data are subvolumes, not
        # separate partitions; the ESP stays unencrypted because UEFI reads
        # the kernel and initrd from it.
        disko.devices.disk.main = {
          type = "disk";
          device = cfg.systemDisk;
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
                  name = "root";
                  askPassword = true;
                  settings.allowDiscards = true;
                  content = {
                    type = "btrfs";
                    extraArgs = [ "-f" ];
                    subvolumes = {
                      "/root" = {
                        mountpoint = "/";
                        mountOptions = rootOptions;
                      };
                      "/home" = {
                        mountpoint = "/var/home";
                        mountOptions = rootOptions;
                      };
                      "/nix" = {
                        mountpoint = "/nix";
                        mountOptions = rootOptions;
                      };
                      "/raw" = {
                        mountpoint = "/var/srv";
                        mountOptions = rootOptions;
                      };
                      "/state" = {
                        mountpoint = "/var/lib/state";
                        mountOptions = rootOptions;
                      };
                      "/cache" = {
                        mountpoint = "/var/lib/cache";
                        mountOptions = rootOptions;
                      };
                      "/snapshots" = {
                        mountpoint = "/.snapshots";
                        mountOptions = rootOptions;
                      };
                    };
                  };
                };
              };
            };
          };
        };

        boot.loader.systemd-boot.enable = lib.mkDefault true;

        # Root unlocks via a Clevis SSS token bound to the LUKS header (Tang
        # and TPM2 threshold 2) with the offline passphrase as fallback. The
        # stock askpass helper watches systemd password requests in initrd;
        # Tang needs wired DHCP and the I225-V driver in initrd.
        boot.initrd.clevisLuksAskpass = {
          enable = true;
          useTang = true;
        };
        boot.initrd.network.enable = true;
        boot.initrd.systemd.tpm2.enable = true;
        boot.initrd.availableKernelModules = [
          "nvme"
          "igc"
        ];

        # Clevis runs from initrd for unlock; these are for binding and
        # inspecting the LUKS token from stage 2 after installation.
        environment.systemPackages = [
          pkgs.clevis
          pkgs.cryptsetup
        ];
      };
    };
in
{
  flake.modules.nixos.server-hardware = hardwareModule;

  perSystem = { pkgs, ... }:
    let
      c = inputs.self.nixosConfigurations.smortress.config;
      btrfsMounts = lib.sort builtins.lessThan (
        lib.mapAttrsToList (name: _: name) (lib.filterAttrs (_: fs: fs.fsType == "btrfs") c.fileSystems)
      );
      hasBtrfsMount = mountpoint: subvol:
        c.fileSystems.${mountpoint}.fsType == "btrfs"
        && c.fileSystems.${mountpoint}.device == "/dev/mapper/root"
        && lib.elem "subvol=${subvol}" c.fileSystems.${mountpoint}.options
        && lib.elem "compress=zstd" c.fileSystems.${mountpoint}.options
        && lib.elem "noatime" c.fileSystems.${mountpoint}.options;
      failed = builtins.filter (x: !x.ok) [
        {
          ok = c.homelab.server.hardware.systemDisk == "/dev/disk/by-id/nvme-Samsung_SSD_980_PRO_1TB_S5P2NG0NC04320K";
          msg = "980 PRO system disk";
        }
        {
          ok = c.disko.devices.disk.main.device == "/dev/disk/by-id/nvme-Samsung_SSD_980_PRO_1TB_S5P2NG0NC04320K";
          msg = "disko must name the 980";
        }
        {
          ok = builtins.attrNames c.disko.devices.disk == [ "main" ];
          msg = "disko must define only the 980 disk";
        }
        {
          ok = builtins.attrNames c.disko.devices.disk.main.content.partitions == [ "ESP" "root" ];
          msg = "disko must define exactly the ESP and root partitions";
        }
        {
          ok = builtins.attrNames c.boot.initrd.luks.devices == [ "root" ];
          msg = "exactly one initrd LUKS device (root)";
        }
        {
          ok =
            c.fileSystems."/boot".fsType == "vfat"
            && c.fileSystems."/boot".device == "/dev/disk/by-partlabel/disk-main-ESP";
          msg = "ESP filesystem";
        }
        {
          ok = btrfsMounts == [
            "/"
            "/.snapshots"
            "/nix"
            "/var/home"
            "/var/lib/cache"
            "/var/lib/state"
            "/var/srv"
          ];
          msg = "exact btrfs subvolume mount set";
        }
        {
          ok = hasBtrfsMount "/" "/root";
          msg = "root btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/var/home" "/home";
          msg = "home btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/nix" "/nix";
          msg = "nix btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/var/srv" "/raw";
          msg = "raw btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/var/lib/state" "/state";
          msg = "state btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/var/lib/cache" "/cache";
          msg = "cache btrfs subvolume";
        }
        {
          ok = hasBtrfsMount "/.snapshots" "/snapshots";
          msg = "snapshots btrfs subvolume";
        }
        {
          ok =
            c.boot.initrd.luks.devices ? root
            && c.boot.initrd.luks.devices.root.allowDiscards == true;
          msg = "root LUKS initrd device";
        }
        {
          ok =
            c.boot.initrd.clevisLuksAskpass.enable
            && c.boot.initrd.clevisLuksAskpass.useTang;
          msg = "Clevis Tang askpass";
        }
        {
          ok = c.boot.initrd.network.enable;
          msg = "initrd network";
        }
        {
          ok = c.boot.initrd.systemd.tpm2.enable;
          msg = "initrd TPM2";
        }
        {
          ok = lib.elem "igc" c.boot.initrd.availableKernelModules;
          msg = "initrd I225-V driver";
        }
        {
          ok = !(c.environment.etc ? "crypttab");
          msg = "no separate data crypttab entry";
        }
        {
          ok =
            !c.boot.zfs.enabled
            && !c.services.sanoid.enable
            && !(c.systemd.services ? "zfs-import-tank")
            && !(c.systemd.services ? "zfs-pool-options");
          msg = "ZFS and sanoid must stay disabled";
        }
        {
          ok = c.boot.loader.systemd-boot.enable;
          msg = "systemd-boot";
        }
        {
          ok =
            lib.any (p: (p.pname or "") == "clevis") c.environment.systemPackages
            && lib.any (p: (p.pname or "") == "cryptsetup") c.environment.systemPackages;
          msg = "stage-2 clevis and cryptsetup packages";
        }
      ];
    in
    {
      checks.server-hardware =
        if failed != [ ] then
          throw "server-hardware check failed: ${lib.concatMapStringsSep ", " (x: x.msg) failed}"
        else
          pkgs.writeText "check-server-hardware" "ok\n";
    };
}
