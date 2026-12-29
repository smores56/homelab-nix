{ lib, config, inputs, ... }:
let
  storageModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.storage;
      pool = cfg.pool;
      zfs = config.boot.zfs.package;

      dir = path: mode: user: group: "d ${path} ${mode} ${user} ${group} -";
      acl = path: entries: "A+ ${path} - - - - ${entries}";

      rawGroupAcl = "u:967:rX,u:1000:rwX,d:u:967:rX,d:u:1000:rwX";
      rwAcl = "u:967:rwX,u:1000:rwX,d:u:967:rwX,d:u:1000:rwX";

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

      stateDirs = [
        { path = "/var/lib/state/immich"; mode = "0750"; user = "1000"; group = "1000"; }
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

      cacheDirs = [
        { path = "/var/lib/cache"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/cache/agent"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/cache/agent/model"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich"; mode = "0755"; user = "root"; group = "root"; }
        { path = "/var/lib/cache/immich/media"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich/valkey"; mode = "0750"; user = "1000"; group = "1000"; }
        { path = "/var/lib/cache/immich/ml-cache"; mode = "0750"; user = "1000"; group = "1000"; }
      ];

      mkDirs = dirs: map (d: dir d.path d.mode d.user d.group) dirs;
    in
    {
      options.homelab.storage = {
        hostId = lib.mkOption {
          type = lib.types.strMatching "[0-9a-fA-F]{8}";
          default = builtins.substring 0 8 (builtins.hashString "sha256" config.networking.hostName);
          description = "ZFS hostId; defaults to a stable value derived from the hostname.";
        };
        pool = lib.mkOption {
          type = lib.types.str;
          default = "tank";
          description = ''
            ZFS pool that holds the raw, state and cache datasets. Pool
            creation (including ashift=12) and dataset creation are manual
            hardware steps; this module only imports and mounts them.
          '';
        };
        devNodes = lib.mkOption {
          type = lib.types.str;
          default = "/dev/mapper";
          description = "Device directory used to import the data pool.";
        };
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
        snapshots = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable sanoid; per-service snapshot rules live in services.sanoid.datasets.";
          };
          interval = lib.mkOption {
            type = lib.types.str;
            default = "hourly";
            description = "How often sanoid runs to take or prune snapshots.";
          };
        };
        scrub = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the periodic ZFS scrub timer.";
          };
          interval = lib.mkOption {
            type = lib.types.str;
            default = "weekly";
            description = "Scrub timer interval.";
          };
        };
      };

      config = {
        networking.hostId = lib.mkDefault cfg.hostId;
        boot.supportedFilesystems.zfs = true;
        boot.zfs.extraPools = [ pool ];
        boot.zfs.pools.${pool}.devNodes = cfg.devNodes;
        boot.zfs.forceImportRoot = lib.mkDefault false;

        fileSystems = {
          "/var/srv" = {
            device = "${pool}/raw";
            fsType = "zfs";
            options = [ "zfsutil" "nofail" ];
          };
          "/var/lib/state" = {
            device = "${pool}/state";
            fsType = "zfs";
            options = [ "zfsutil" "nofail" ];
          };
          "/var/lib/cache" = {
            device = "${pool}/cache";
            fsType = "zfs";
            options = [ "zfsutil" "nofail" ];
          };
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

        services.zfs.autoScrub = {
          enable = cfg.scrub.enable;
          pools = [ pool ];
          interval = cfg.scrub.interval;
        };
        services.sanoid = {
          enable = lib.mkDefault cfg.snapshots.enable;
          interval = lib.mkDefault cfg.snapshots.interval;
        };

        # ashift=12 and dataset creation are fixed when the pool is created;
        # this only adjusts properties on an already-imported pool and never
        # formats or destroys data.
        systemd.services.zfs-pool-options = {
          description = "Apply ZFS properties for ${pool}";
          after = [ "zfs-import-${pool}.service" ];
          wants = [ "zfs-import-${pool}.service" ];
          before = [ "systemd-tmpfiles-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            set -euo pipefail
            if ! ${zfs}/sbin/zpool list -H -o name ${lib.escapeShellArg pool} >/dev/null 2>&1; then
              echo "zfs-pool-options: ${pool} is not imported; skipping"
              exit 0
            fi
            ${zfs}/sbin/zpool set cachefile=none ${lib.escapeShellArg pool}
            ${zfs}/sbin/zfs set aclmode=passthrough ${lib.escapeShellArg pool}
            ${zfs}/sbin/zfs set compression=zstd ${lib.escapeShellArg pool}
            ${zfs}/sbin/zfs set xattr=sa ${lib.escapeShellArg pool}
            ${zfs}/sbin/zfs set acltype=posixacl ${lib.escapeShellArg pool}
          '';
        };

        systemd.tmpfiles.rules =
          [
            (dir "/var/lib/restic" "0755" "root" "root")
            (dir "/var/lib/restic/ssd" "0755" "root" "root")
            (dir "/var/lib/restic/hdd" "0755" "root" "root")
            "L+ /srv - - - - /var/srv"
            (dir "/var/srv" "0751" "smores" "smores")
            (dir "/var/lib/state" "0750" "1000" "1000")
          ]
          ++ map (group: dir "/var/srv/${group}" "0750" "smores" "smores") rawGroups
          ++ map (group: acl "/var/srv/${group}" rawGroupAcl) rawAclGroups
          ++ [
            (dir "/var/srv/files/todos" "0750" "smores" "smores")
            (acl "/var/srv/files/todos" rwAcl)
            (dir "/var/srv/files/notes" "0750" "smores" "smores")
            (acl "/var/srv/files/notes" rwAcl)
            (dir "/var/home/smores/Documents" "0750" "smores" "smores")
            (acl "/var/home/smores/Documents" "u:1000:rwx,d:u:1000:rwx,d:u:smores:rwx")
          ]
          ++ mkDirs stateDirs
          ++ mkDirs cacheDirs;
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
            { services.sanoid.datasets."tank/immich".daily = 7; }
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
        poolOptions = c.systemd.services.zfs-pool-options;
        forbidden = [
          "zpool create"
          "zpool destroy"
          "zfs destroy"
          "mkfs"
          "wipefs"
        ];
        hasForbidden = lib.any (needle: lib.hasInfix needle poolOptions.script) forbidden;
      in
      if c.homelab.storage.pool != "tank" then
        throw "storage check failed: default pool"
      else if !c.boot.zfs.enabled then
        throw "storage check failed: ZFS not enabled"
      else if builtins.stringLength c.networking.hostId != 8 then
        throw "storage check failed: hostId"
      else if !(builtins.elem "tank" c.boot.zfs.extraPools) then
        throw "storage check failed: extraPools"
      else if c.boot.zfs.pools.tank.devNodes != "/dev/mapper" then
        throw "storage check failed: devNodes"
      else if c.boot.zfs.forceImportRoot then
        throw "storage check failed: forceImportRoot must be false"
      else if !(c.systemd.services ? zfs-import-tank) then
        throw "storage check failed: zfs-import-tank service"
      else if !(c.systemd.services ? zfs-zed) then
        throw "storage check failed: ZED service"
      else if !(c.systemd.timers ? zfs-scrub) || c.services.zfs.autoScrub.interval != "weekly" then
        throw "storage check failed: scrub timer"
      else if c.fileSystems."/var/srv".device != "tank/raw" || c.fileSystems."/var/srv".fsType != "zfs"
        || !(hasOption "nofail" c.fileSystems."/var/srv".options)
        || !(hasOption "zfsutil" c.fileSystems."/var/srv".options)
      then
        throw "storage check failed: raw mount"
      else if c.fileSystems."/var/lib/state".device != "tank/state"
        || !(hasOption "zfsutil" c.fileSystems."/var/lib/state".options)
      then
        throw "storage check failed: state mount"
      else if c.fileSystems."/var/lib/cache".device != "tank/cache"
        || !(hasOption "zfsutil" c.fileSystems."/var/lib/cache".options)
      then
        throw "storage check failed: cache mount"
      else if ssd.device != "/dev/disk/by-label/restic-ssd" || ssd.fsType != "ext4" then
        throw "storage check failed: ssd device"
      else if hdd.device != "/dev/disk/by-uuid/973b7492-bb88-43c7-bac3-772384e45220" then
        throw "storage check failed: hdd device"
      else if ssd.autoFormat || hdd.autoFormat then
        throw "storage check failed: backup disks must not autoFormat"
      else if !ssd.noCheck || !hdd.noCheck then
        throw "storage check failed: backup disks must not be fsck'd at boot"
      else if !(hasOption "nofail" ssd.options) || !(hasOption "noexec" ssd.options)
        || !(hasOption "nodev" ssd.options) || !(hasOption "nosuid" ssd.options)
        || !(hasOption "x-systemd.device-timeout=45s" ssd.options)
      then
        throw "storage check failed: backup disk options"
      else if !(c.services.zfs.autoScrub.enable && c.services.zfs.autoScrub.pools == [ "tank" ]) then
        throw "storage check failed: autoScrub"
      else if !(c.services.sanoid.enable && c.services.sanoid.interval == "hourly") then
        throw "storage check failed: sanoid timer"
      else if c.services.sanoid.datasets."tank/immich".daily != 7 then
        throw "storage check failed: sanoid dataset hook"
      else if !(c.systemd.services ? zfs-pool-options) then
        throw "storage check failed: zfs-pool-options service"
      else if !(builtins.elem "systemd-tmpfiles-setup.service" poolOptions.before) then
        throw "storage check failed: zfs-pool-options must run before tmpfiles"
      else if !(lib.hasInfix "cachefile=none" poolOptions.script)
        || !(lib.hasInfix "aclmode=passthrough" poolOptions.script)
        || !(lib.hasInfix "compression=zstd" poolOptions.script)
        || !(lib.hasInfix "xattr=sa" poolOptions.script)
        || !(lib.hasInfix "acltype=posixacl" poolOptions.script)
      then
        throw "storage check failed: zfs-pool-options script"
      else if hasForbidden then
        throw "storage check failed: zfs-pool-options must not format or destroy data"
      else if !(hasRule "d /var/lib/state/agent/local 0750 967 967") then
        throw "storage check failed: agent uid 967 tmpfiles rule"
      else if !(hasRule "d /var/lib/state/beszel 0750 root root") then
        throw "storage check failed: beszel root tmpfiles rule"
      else if !(hasRule "d /var/lib/state/calibre 0750 1000 1000") then
        throw "storage check failed: calibre state tmpfiles rule"
      else if !(hasRule "d /var/lib/cache/immich/media 0750 1000 1000") then
        throw "storage check failed: cache target tmpfiles rule"
      else if !(hasRule "A+ /var/srv/photos") || !(hasRule "u:967:rX") then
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
