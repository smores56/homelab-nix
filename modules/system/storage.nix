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

      legacyStateDirs = [
        # Postgres (uid 71) must traverse the immich-owned parent.
        { path = "/var/lib/state/immich"; mode = "0751"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/immich/postgres"; mode = "0700"; user = "71"; group = "71"; }
        { path = "/var/lib/state/immich/dumps"; mode = "0700"; user = "71"; group = "71"; }
        { path = "/var/lib/state/syncthing"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/state/syncthing/config"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/syncthing/versions"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/calibre"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/beszel"; mode = "0750"; user = "root"; group = "root"; }
        { path = "/var/lib/state/navidrome"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/collectors"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/collectors/mbsync"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/collectors/vdirsyncer"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/collectors/ffs"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/collectors/beets"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/agent"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/state/agent/local"; mode = "0750"; user = "967"; group = "967"; }
        { path = "/var/lib/state/agent/local/email"; mode = "0750"; user = "967"; group = "967"; }
        { path = "/var/lib/state/agent/local/calendar"; mode = "0750"; user = "967"; group = "967"; }
        { path = "/var/lib/state/agent/coding"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/state/warpgate"; mode = "0750"; user = "1000"; group = "1000"; }
      ];

      legacyCacheDirs = [
        { path = "/var/lib/cache"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/cache/agent"; mode = "0755"; user = "root"; group = "root"; }
        # The inference guest's llama-cpp service runs as a DynamicUser, so
        # it needs other-execute on the directory to read the 0644 model files.
        { path = "/var/lib/cache/agent/model"; mode = "0751"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/cache/immich/media"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich/valkey"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich/ml-cache"; mode = "0750"; user = "1000"; group = "1000"; }
      ];

      mkDirs = dirs: map (d: dir d.path d.mode d.user d.group) dirs;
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
          ]
          ++ map (group: dir "/var/srv/${group}" "0750" "smores" "smores") rawGroups
          ++ map (group: acl "/var/srv/${group}" rawGroupAcl) rawAclGroups
          ++ [
            (dir "/var/srv/files/todos" "0750" "smores" "smores")
            (acl "/var/srv/files/todos" rwAcl)
            (dir "/var/srv/files/notes" "0750" "smores" "smores")
            (acl "/var/srv/files/notes" rwAcl)
            (dir "/var/home/smores/Documents" "0750" "smores" "smores")
            (acl "/var/home/smores/Documents" "u:1000:rwx,d:u:1000:rwx,d:u:smores:rwx,m::rwx,d:m::rwx")
          ]
          ++ mkDirs (legacyStateDirs ++ cfg.stateDirs)
          ++ mkDirs (legacyCacheDirs ++ cfg.cacheDirs);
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
      else if !(hasRule "d /var/lib/state/agent/local 0750 967 967") then
        throw "storage check failed: agent uid 967 tmpfiles rule"
      else if !(hasRule "d /var/lib/state/beszel 0750 root root") then
        throw "storage check failed: beszel root tmpfiles rule"
      else if !(hasRule "d /var/lib/state/calibre 0750 1000 1000") then
        throw "storage check failed: calibre state tmpfiles rule"
      else if !(hasRule "d /var/lib/state/immich 0751 1000 1000") then
        throw "storage check failed: immich state traversal mode"
      else if !(hasRule "d /var/lib/cache/immich/media 0750 1000 1000") then
        throw "storage check failed: cache target tmpfiles rule"
      else if !(hasRule "d /var/lib/cache/agent/model 0751 1000 1000") then
        throw "storage check failed: inference model traversal mode"
      else if !(hasRule "d /var/srv 0751 root root") then
        throw "storage check failed: /var/srv must be root-owned so raw groups cannot be renamed"
      else if !(hasRule "d /var/lib/state 0751 root root") then
        throw "storage check failed: /var/lib/state must be root-owned for nested state tmpfiles"
      else if !(hasRule "A+ /var/srv/photos")
        || !(hasRule "u:smores:rwX")
        || !(hasRule "d:u:smores:rwX")
        || !(hasRule "m::rwx")
        || !(hasRule "d:m::rwx")
        || !(hasRule "u:967:rX") then
        throw "storage check failed: ACL tmpfiles rule"
      else if hasRule "A+ /var/srv/github" || hasRule "A+ /var/srv/wallpapers" then
        throw "storage check failed: wallpapers and github must not have ACLs"
      else if !(hasRule "L+ /srv") then
        throw "storage check failed: /srv alias"
      else if failedAssertions != [ ] then
        throw "storage check failed: assertions: ${lib.concatMapStrings (a: a.message + "\n") failedAssertions}"
      else
        "ok\n"
    );
  };
}
