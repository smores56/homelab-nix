{ inputs, lib, ... }:
let
  hardwareModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.server.hardware;
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      options.homelab.server.hardware = {
        systemDisk = lib.mkOption {
          type = lib.types.str;
          default = "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_1TB_S5H9NS0NA57329Z";
          description = ''
            The repurposed Samsung 970 EVO system disk. Disko partitions only
            this disk; the old 980 PRO holding the LUKS data partition and ZFS
            pool is never named here.
          '';
        };
        dataDevice = lib.mkOption {
          type = lib.types.str;
          default = "/dev/disk/by-partlabel/luks-data";
          description = "The existing data LUKS partition on the old 980 disk.";
        };
        dataKeyFile = lib.mkOption {
          type = lib.types.str;
          default = "/etc/luks/data";
          description = ''
            Root-only keyfile copied from the old root filesystem to unlock the
            data LUKS partition in stage 2. The key is never in the Nix store.
          '';
        };
      };

      config = {
        # UEFI server: systemd-boot on the 970's ESP and a LUKS btrfs root.
        # Installation asks for the offline recovery passphrase; the Clevis
        # Tang+TPM token is added to the new disk header after installation.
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

        # The data partition is unlocked in stage 2 from the root-held keyfile
        # with nofail, matching the existing layout; never format it here.
        environment.etc."crypttab".text = ''
          data ${cfg.dataDevice} ${cfg.dataKeyFile} luks,discard,nofail
        '';
        systemd.tmpfiles.rules = [
          "d /etc/luks 0700 root root -"
        ];
        systemd.services.zfs-import-tank = {
          wants = [ "systemd-cryptsetup@data.service" ];
          after = [ "systemd-cryptsetup@data.service" ];
        };
      };
    };
in
{
  flake.modules.nixos.server-hardware = hardwareModule;

  perSystem = { pkgs, ... }:
    let
      c = inputs.self.nixosConfigurations.smortress.config;
      crypttab = c.environment.etc."crypttab".text or "";
      failed = builtins.filter (x: !x.ok) [
        {
          ok = c.homelab.server.hardware.systemDisk == "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_1TB_S5H9NS0NA57329Z";
          msg = "970 EVO system disk";
        }
        {
          ok = c.disko.devices.disk.main.device == "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_1TB_S5H9NS0NA57329Z";
          msg = "disko must name only the 970";
        }
        {
          ok =
            c.fileSystems."/boot".fsType == "vfat"
            && c.fileSystems."/boot".device == "/dev/disk/by-partlabel/disk-main-ESP";
          msg = "ESP filesystem";
        }
        {
          ok =
            c.fileSystems."/".fsType == "btrfs"
            && c.fileSystems."/".device == "/dev/mapper/root"
            && lib.elem "subvol=/root" c.fileSystems."/".options;
          msg = "root btrfs subvolume";
        }
        {
          ok =
            c.fileSystems."/var/home".fsType == "btrfs"
            && lib.elem "subvol=/home" c.fileSystems."/var/home".options;
          msg = "home btrfs subvolume";
        }
        {
          ok =
            c.fileSystems."/nix".fsType == "btrfs"
            && lib.elem "subvol=/nix" c.fileSystems."/nix".options;
          msg = "nix btrfs subvolume";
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
          ok = lib.hasInfix "data /dev/disk/by-partlabel/luks-data /etc/luks/data luks,discard,nofail" crypttab;
          msg = "data crypttab entry";
        }
        {
          ok = lib.any (r: lib.hasInfix "/etc/luks" r) c.systemd.tmpfiles.rules;
          msg = "data key directory";
        }
        {
          ok =
            lib.elem "systemd-cryptsetup@data.service"
              c.systemd.services.zfs-import-tank.after
            && lib.elem "systemd-cryptsetup@data.service"
              c.systemd.services.zfs-import-tank.wants;
          msg = "ZFS import ordering after data unlock";
        }
        {
          ok = c.boot.loader.systemd-boot.enable;
          msg = "systemd-boot";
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
