{ lib, config, inputs, ... }:
let
  storageModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.storage;

      dir = path: mode: user: group: "d ${path} ${mode} ${user} ${group} -";
      acl = path: entries: "A+ ${path} - - - - ${entries}";

      # The directory rule above runs first and chmods to 0750, which leaves
      # the ACL mask at r-x on an existing tree; set both masks explicitly so
      # the named entries stay effective on restored data and every boot.
      rawGroupAcl = "u:smores:rwX,u:967:rX,u:1000:rwX,d:u:smores:rwX,d:u:967:rX,d:u:1000:rwX,m::rwx,d:m::rwx";
      rwAcl = "u:smores:rwX,u:967:rwX,u:1000:rwX,d:u:smores:rwX,d:u:967:rwX,d:u:1000:rwX,m::rwx,d:m::rwx";
      githubAcl = "u:smores:rwX,u:967:rX,u:1000:rX,d:u:smores:rwX,d:u:967:rX,d:u:1000:rX,m::rwx,d:m::rwx";

      rawGroups = [
        "files"
        "photos"
        "books"
        "music"
        "wallpapers"
        "email"
        "calendar"
        "finance"
        "history"
        "sdlc"
        "github"
      ];
      rawAclGroups = [
        "files"
        "photos"
        "books"
        "music"
        "email"
        "calendar"
        "finance"
        "history"
        "sdlc"
      ];
    in
    {
      options.homelab.storage = {
        backupDisks = {
          ssd = lib.mkOption {
            type = lib.types.str;
            default = "/dev/disk/by-label/restic-ssd";
            description = "Device path for the SSD restic repository.";
          };
          hdd = lib.mkOption {
            type = lib.types.str;
            default = "/dev/disk/by-uuid/973b7492-bb88-43c7-bac3-772384e45220";
            description = "Device path for the HDD restic repository.";
          };
        };
        scrub = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the periodic btrfs scrub timer.";
          };
          interval = lib.mkOption {
            type = lib.types.str;
            default = "weekly";
            description = "btrfs scrub timer interval.";
          };
        };
        stateDirs = lib.mkOption {
          type = lib.types.listOf (
            lib.types.submodule {
              options = {
                path = lib.mkOption {
                  type = lib.types.str;
                  description = "State directory path under /var/lib/state.";
                };
                mode = lib.mkOption {
                  type = lib.types.str;
                  description = "Directory mode for the tmpfiles rule.";
                };
                user = lib.mkOption {
                  type = lib.types.str;
                  description = "Owner for the tmpfiles rule.";
                };
                group = lib.mkOption {
                  type = lib.types.str;
                  description = "Group for the tmpfiles rule.";
                };
              };
            }
          );
          default = [ ];
          description = "Additional state directories contributed by features.";
        };
        cacheDirs = lib.mkOption {
          type = lib.types.listOf (
            lib.types.submodule {
              options = {
                path = lib.mkOption {
                  type = lib.types.str;
                  description = "Cache directory path under /var/lib/cache.";
                };
                mode = lib.mkOption {
                  type = lib.types.str;
                  description = "Directory mode for the tmpfiles rule.";
                };
                user = lib.mkOption {
                  type = lib.types.str;
                  description = "Owner for the tmpfiles rule.";
                };
                group = lib.mkOption {
                  type = lib.types.str;
                  description = "Group for the tmpfiles rule.";
                };
              };
            }
          );
          default = [ ];
          description = "Additional cache directories contributed by features.";
        };
      };

      config = {
        # The server's root and data subvolumes come from the disko hardware
        # module on one btrfs filesystem inside the root LUKS container.
        # /var/srv, /var/lib/state, /var/lib/cache and /.snapshots are
        # subvolumes mounted there; this module owns their contents, modes,
        # ACLs and the external backup disks.
        boot.supportedFilesystems.btrfs = true;

        fileSystems = {
          "/var/lib/restic/ssd" = {
            device = cfg.backupDisks.ssd;
            fsType = "ext4";
            noCheck = true;
            options = [
              "rw"
              "noatime"
              "nodev"
              "nosuid"
              "noexec"
              "nofail"
              "x-systemd.device-timeout=45s"
            ];
          };
          "/var/lib/restic/hdd" = {
            device = cfg.backupDisks.hdd;
            fsType = "ext4";
            noCheck = true;
            options = [
              "rw"
              "noatime"
              "nodev"
              "nosuid"
              "noexec"
              "nofail"
              "x-systemd.device-timeout=45s"
            ];
          };
        };

        services.btrfs.autoScrub = {
          enable = cfg.scrub.enable;
          interval = cfg.scrub.interval;
          fileSystems = [ "/" ];
        };

        systemd.tmpfiles.rules =
          [
            (dir "/.snapshots" "0700" "root" "root")
            (dir "/var/lib/restic" "0755" "root" "root")
            (dir "/var/lib/restic/ssd" "0755" "root" "root")
            (dir "/var/lib/restic/hdd" "0755" "root" "root")
            "L+ /srv - - - - /var/srv"
            (dir "/var/srv" "0751" "root" "root")
            # Root-owned parent so systemd-tmpfiles can create and chown the
            # nested root, 1000, 967, and 71 state directories safely.
            (dir "/var/lib/state" "0751" "root" "root")
            (dir "/var/lib/cache" "0755" "root" "root")
          ]
          ++ map (group: dir "/var/srv/${group}" "0750" "smores" "smores") rawGroups
          ++ map (group: acl "/var/srv/${group}" rawGroupAcl) rawAclGroups
          ++ [
            (acl "/var/srv/github" githubAcl)
            (dir "/var/srv/files/todos" "0750" "smores" "smores")
            (acl "/var/srv/files/todos" rwAcl)
            (dir "/var/srv/files/notes" "0750" "smores" "smores")
            (acl "/var/srv/files/notes" rwAcl)
            (dir "/var/home/smores/Documents" "0750" "smores" "smores")
            (acl "/var/home/smores/Documents" "u:1000:rwx,d:u:1000:rwx,d:u:smores:rwx,m::rwx,d:m::rwx")
          ]
          ++ map (d: dir d.path d.mode d.user d.group) cfg.stateDirs
          ++ map (d: dir d.path d.mode d.user d.group) cfg.cacheDirs;
      };
    };
in
{
  flake.modules.nixos.storage = storageModule;

  perSystem = { pkgs, ... }: {
    checks.storage = pkgs.writeText "storage-check" (
      let
        hostSystem = inputs.nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            storageModule
            {
              system.stateVersion = "26.05";
              networking.hostName = "storage-test";
              boot.loader.grub.enable = false;
              fileSystems."/" = {
                device = "/dev/x";
                fsType = "ext4";
              };
            }
          ];
        };
        c = hostSystem.config;
        failedAssertions = builtins.filter (a: !a.assertion) c.assertions;
        hasRule = needle: lib.any (r: lib.hasInfix needle r) c.systemd.tmpfiles.rules;
        aclRule = path: entries: "A+ ${path} - - - - ${entries}";
        expectedRawGroupAcl = "u:smores:rwX,u:967:rX,u:1000:rwX,d:u:smores:rwX,d:u:967:rX,d:u:1000:rwX,m::rwx,d:m::rwx";
        expectedGithubAcl = "u:smores:rwX,u:967:rX,u:1000:rX,d:u:smores:rwX,d:u:967:rX,d:u:1000:rX,m::rwx,d:m::rwx";
        githubAclRules = builtins.filter (r: lib.hasPrefix "A+ /var/srv/github" r) c.systemd.tmpfiles.rules;
        hasOption = path: options: builtins.elem path options;
        ssd = c.fileSystems."/var/lib/restic/ssd";
        hdd = c.fileSystems."/var/lib/restic/hdd";
      in
      if !c.boot.supportedFilesystems.btrfs then
        throw "storage check failed: btrfs not enabled"
      else if c.boot.zfs.enabled then
        throw "storage check failed: ZFS must be disabled"
      else if c.systemd.services ? zfs-pool-options || c.systemd.services ? zfs-import-tank then
        throw "storage check failed: ZFS services must not exist"
      else if ssd.device != "/dev/disk/by-label/restic-ssd" || ssd.fsType != "ext4" then
        throw "storage check failed: ssd device"
      else if hdd.device != "/dev/disk/by-uuid/973b7492-bb88-43c7-bac3-772384e45220"
        || hdd.fsType != "ext4"
      then
        throw "storage check failed: hdd device"
      else if ssd.autoFormat || hdd.autoFormat then
        throw "storage check failed: backup disks must not autoFormat"
      else if !ssd.noCheck || !hdd.noCheck then
        throw "storage check failed: backup disks must not be fsck'd at boot"
      else if lib.any (
        fs:
        !(hasOption "nofail" fs.options)
        || !(hasOption "noexec" fs.options)
        || !(hasOption "nodev" fs.options)
        || !(hasOption "nosuid" fs.options)
        || !(hasOption "x-systemd.device-timeout=45s" fs.options)
      ) [ ssd hdd ] then
        throw "storage check failed: backup disk options"
      else if !(c.services.btrfs.autoScrub.enable
        && c.services.btrfs.autoScrub.interval == "weekly"
        && c.services.btrfs.autoScrub.fileSystems == [ "/" ]) then
        throw "storage check failed: btrfs autoScrub"
      else if c.services.sanoid.enable then
        throw "storage check failed: sanoid must be disabled"
      else if !(hasRule "d /.snapshots 0700 root root") then
        throw "storage check failed: snapshots tmpfiles rule"
      else if !(hasRule "d /var/srv 0751 root root") then
        throw "storage check failed: /var/srv must be root-owned so raw groups cannot be renamed"
      else if !(hasRule "d /var/lib/state 0751 root root") then
        throw "storage check failed: /var/lib/state must be root-owned for nested state tmpfiles"
      else if !(hasRule "d /var/lib/cache 0755 root root") then
        throw "storage check failed: /var/lib/cache base tmpfiles rule"
      else if !(lib.elem (aclRule "/var/srv/photos" expectedRawGroupAcl) c.systemd.tmpfiles.rules) then
        throw "storage check failed: photos ACL tmpfiles rule"
      else if githubAclRules != [ (aclRule "/var/srv/github" expectedGithubAcl) ] then
        throw "storage check failed: github ACL must be the exact read-only rule for uid 967 and 1000"
      else if !(lib.elem "d /var/srv/github 0750 smores smores -" c.systemd.tmpfiles.rules) then
        throw "storage check failed: github directory tmpfiles rule"
      else if hasRule "A+ /var/srv/wallpapers" then
        throw "storage check failed: wallpapers must not have ACLs"
      else if !(hasRule "L+ /srv") then
        throw "storage check failed: /srv alias"
      else if failedAssertions != [ ] then
        throw "storage check failed: assertions: ${lib.concatMapStrings (a: a.message + "\n") failedAssertions}"
      else
        "ok\n"
    );
  };
}
