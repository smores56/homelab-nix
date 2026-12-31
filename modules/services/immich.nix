# Immich guest (server, machine learning, PostgreSQL, Valkey).
#
# Data layout is inherited from the old Podman layout and the parity checklist.
# The host paths, backup job, egress rule and Tailscale Serve route are owned
# by guests.immich.hostModule; this guest declares the virtiofs shares for them:
#
#   Host path                          Guest mount point
#   ---------------------------------  -------------------------------------
#   /var/lib/cache/immich/media       /data             (virtiofs, rw; mediaLocation)
#   /var/srv/photos                   /data/library     (virtiofs, rw; photo library)
#   /var/lib/state/immich             /var/lib/state/immich (state, rw)
#   /var/lib/cache/immich/ml-cache    /var/lib/cache/immich/ml-cache (virtiofs, rw)
#   /var/lib/cache/immich/valkey      /var/lib/cache/immich/valkey   (virtiofs, rw)
#
# Host btrfs subvolumes: raw at /var/srv (photos in /var/srv/photos, owner
# smores:smores 0750 with ACL u:1000:rwX), state at /var/lib/state
# (immich state tree, top-level uid 1000, postgres/dumps uid 71), and
# cache at /var/lib/cache (immich/media, ml-cache and valkey owned
# 1000:1000). The photos backup unit also snapshots the cache subvolume and
# bind-mounts immich/media at /raw/immich-media, so upload, profile and backup
# folders are covered together with /raw/photos and /state/immich.
#
# Inner paths in the guest:
#   /data              IMMICH_MEDIA_LOCATION (host /var/lib/cache/immich/media)
#   /data/library      storage-template library (host /var/srv/photos)
#   /var/lib/state/immich/postgres  PGDATA (stock Postgres runs as uid 71)
#   /var/lib/state/immich/dumps     custom-format nightly dump (stock service)
#   /var/lib/cache/immich/ml-cache  CPU model cache
#   /var/lib/cache/immich/valkey    Valkey append-only queue
#
# The old repo dumped Immich immediately before each restic snapshot. Stock
# services.postgresqlBackup dumps nightly inside the guest at 21:00; the daily
# host snapshot runs later, so each backup includes a fresh dump. A direct
# cross-guest pre-snapshot trigger is not wired; the dump age is bounded by
# the daily schedule.
#
# The database credential is a runtime file supplied by the host (never in the
# Nix store): the `guests.immich.credentials.db-password` declaration generates
# host sops.secrets.immich-db-password (owner microvm, mode 0400, restartUnits
# microvm@immich.service) and passes /run/secrets/immich-db-password into the
# guest as the systemd credential `immich-db-password`; immich-db-env
# materializes the runtime EnvironmentFile /run/immich-db.env
# (`DB_PASSWORD=<password>`) for stock services.immich.secretsFile before
# immich-server starts. The default socket connection uses peer auth, and
# evaluation/builds do not require the host file to exist.
{ config, lib, inputs, ... }:
let
  g = config.guests.immich;

  defaults = {
    host = "0.0.0.0";
    stateDir = "/var/lib/state/immich";
    databaseDir = "/var/lib/state/immich/postgres";
    dumpsDir = "/var/lib/state/immich/dumps";
    mediaLocation = "/data";
    libraryPath = "/data/library";
    mlCacheDir = "/var/lib/cache/immich/ml-cache";
    valkeyDir = "/var/lib/cache/immich/valkey";
    databaseCredential = "immich-db-password";
    databaseEnvFile = "/run/immich-db.env";
  };

  mkImmichGuest =
    guestPort:
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.immich;
    in
    {
      options.homelab.immich = {
        host = lib.mkOption {
          type = lib.types.str;
          default = defaults.host;
          description = ''
            Host Immich listens on inside the guest. The default all-interfaces
            address lets the host proxy reach the guest; access stays on the
            guest network and the edge Caddy virtual host.
          '';
        };

        stateDir = lib.mkOption {
          type = lib.types.str;
          default = defaults.stateDir;
          description = "Immich state directory, owned by uid 1000 on the host.";
        };

        databaseDir = lib.mkOption {
          type = lib.types.str;
          default = defaults.databaseDir;
          description = "PostgreSQL data directory for Immich.";
        };

        dumpsDir = lib.mkOption {
          type = lib.types.str;
          default = defaults.dumpsDir;
          description = "Directory for stock SQL dumps of the Immich database.";
        };

        mediaLocation = lib.mkOption {
          type = lib.types.str;
          default = defaults.mediaLocation;
          description = ''
            IMMICH_MEDIA_LOCATION inside the guest. The host mounts
            /var/lib/cache/immich/media here; /data/library is a separate
            mount of /var/srv/photos.
          '';
        };

        libraryPath = lib.mkOption {
          type = lib.types.str;
          default = defaults.libraryPath;
          description = "Mount point for the photo library inside mediaLocation";
        };

        mlCacheDir = lib.mkOption {
          type = lib.types.str;
          default = defaults.mlCacheDir;
          description = "Machine-learning model cache directory.";
        };

        valkeyDir = lib.mkOption {
          type = lib.types.str;
          default = defaults.valkeyDir;
          description = "Valkey append-only data directory.";
        };

        databaseCredential = lib.mkOption {
          type = lib.types.str;
          default = defaults.databaseCredential;
          description = "systemd credential name carrying the database secret.";
        };

        databaseEnvFile = lib.mkOption {
          type = lib.types.str;
          default = defaults.databaseEnvFile;
          description = ''
            Runtime EnvironmentFile inside the guest for stock
            services.immich.secretsFile, materialized from the database
            credential before immich-server starts.
          '';
        };
      };

      config = {
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "media";
            source = "/var/lib/cache/immich/media";
            mountPoint = cfg.mediaLocation;
          }
          {
            proto = "virtiofs";
            tag = "library";
            source = "/var/srv/photos";
            mountPoint = cfg.libraryPath;
          }
          {
            proto = "virtiofs";
            tag = "state";
            source = cfg.stateDir;
            mountPoint = cfg.stateDir;
          }
          {
            proto = "virtiofs";
            tag = "ml-cache";
            source = cfg.mlCacheDir;
            mountPoint = cfg.mlCacheDir;
          }
          {
            proto = "virtiofs";
            tag = "valkey";
            source = cfg.valkeyDir;
            mountPoint = cfg.valkeyDir;
          }
        ];

        assertions = [
          {
            assertion = cfg.mediaLocation == defaults.mediaLocation;
            message = "immich: mediaLocation must remain ${defaults.mediaLocation} for the /data host share";
          }
          {
            assertion = cfg.libraryPath == defaults.libraryPath;
            message = "immich: libraryPath must remain ${defaults.libraryPath} for the library share";
          }
          {
            assertion = lib.versionAtLeast config.services.immich.package.version "4.0.1";
            message = ''
              immich: nixpkgs Immich ${config.services.immich.package.version} is older than the
              known 4.0.1 database schema; bump nixpkgs before moving the live data
            '';
          }
        ];

        # Keep the container-era numeric ids so host ACLs and shared-folder
        # ownership match without remapping.
        users.users.immich = {
          uid = 1000;
          isSystemUser = true;
          group = "immich";
        };
        users.groups.immich.gid = 1000;

        services.immich = {
          enable = true;
          host = cfg.host;
          port = lib.mkDefault guestPort;
          mediaLocation = cfg.mediaLocation;
          secretsFile = cfg.databaseEnvFile;
          # CPU only; the stock module also uses this to drop device access.
          accelerationDevices = [ ];

          machine-learning = {
            enable = true;
            environment = {
              MACHINE_LEARNING_CACHE_FOLDER = lib.mkForce cfg.mlCacheDir;
              XDG_CACHE_HOME = lib.mkForce cfg.mlCacheDir;
              HF_HOME = lib.mkForce "${cfg.mlCacheDir}/huggingface";
              HF_HUB_CACHE = lib.mkForce "${cfg.mlCacheDir}/huggingface/hub";
              HF_XET_CACHE = lib.mkForce "${cfg.mlCacheDir}/huggingface/xet";
              TRANSFORMERS_CACHE = lib.mkForce cfg.mlCacheDir;
            };
          };

          database = {
            enable = true;
            createDB = true;
          };

          redis.enable = true;
        };

        # Valkey (nixpkgs supports overriding the stock Redis package).
        services.redis = {
          package = pkgs.valkey;
          servers.immich = {
            user = "immich";
            group = "immich";
            appendOnly = true;
            appendFsync = "everysec";
            save = [ ];
            settings.dir = lib.mkForce cfg.valkeyDir;
          };
        };

        services.postgresql = {
          enable = true;
          package = lib.mkForce pkgs.postgresql_17;
          dataDir = cfg.databaseDir;
          # The restored Immich cluster has VectorChord 1.5.0 installed.
          # Nixpkgs ships 1.1.1, which Immich 4.0 rejects as a downgrade.
          extensions = lib.mkForce (ps: [
            ps.pgvector
            (pkgs.callPackage ../../packages/vchord/package.nix { })
          ]);
        };

        # Stock nightly logical dump, matching the old 21:00 schedule. The old
        # pre-snapshot hook has no stock equivalent here; see the header note.
        services.postgresqlBackup = {
          enable = true;
          databases = [ "immich" ];
          backupAll = false;
          location = cfg.dumpsDir;
          compression = "none";
          pgdumpOptions = "-Fc --no-owner";
          startAt = "*-*-* 21:00:00";
        };

        systemd.tmpfiles.rules = [
          "d ${cfg.stateDir} 0751 immich immich -"
          "d ${cfg.databaseDir} 0700 postgres postgres -"
          "d ${cfg.mlCacheDir} 0700 immich immich -"
          "d ${cfg.valkeyDir} 0700 immich immich -"
        ];

        systemd.services = {
          # The host storage tree owns the Immich directories as uid 1000, but
          # stock PostgreSQL runs as uid 71; set the shared mount ownership
          # after the state share is mounted and before PostgreSQL starts.
          immich-state-dirs = {
            description = "Set ownership of the Immich state directories";
            before = [
              "postgresql.service"
              "postgresqlBackup-immich.service"
            ];
            unitConfig.RequiresMountsFor = cfg.stateDir;
            path = [ pkgs.coreutils ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = pkgs.writeShellScript "immich-state-dirs" ''
                set -euo pipefail
                # postgres (uid 71) must traverse the immich-owned parent to
                # reach its 0700 data directory.
                install -d -m 0751 -o immich -g immich ${lib.escapeShellArg cfg.stateDir}
                install -d -m 0700 -o postgres -g postgres ${lib.escapeShellArg cfg.databaseDir}
                install -d -m 0700 -o postgres -g postgres ${lib.escapeShellArg cfg.dumpsDir}
              '';
            };
          };
          postgresql = {
            requires = [ "immich-state-dirs.service" ];
            after = [ "immich-state-dirs.service" ];
          };

          # The restored cluster was initialised by the Podman-era image with
          # superuser `immich` (no `postgres` role). Stock NixOS PostgreSQL
          # units connect as OS user postgres, so add the role once, after the
          # server is accepting connections and before postgresql-setup runs.
          immich-postgres-role = {
            description = "Ensure the postgres role exists for the restored Immich cluster";
            requires = [ "postgresql.service" ];
            after = [ "postgresql.service" ];
            before = [ "postgresql-setup.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = pkgs.writeShellScript "immich-postgres-role" ''
                set -euo pipefail
                psql=${pkgs.postgresql_17}/bin/psql
                runuser=${pkgs.util-linux}/bin/runuser
                if "$runuser" -u postgres -- "$psql" -d postgres -tAc 'SELECT 1' >/dev/null 2>&1; then
                  exit 0
                fi
                "$runuser" -u immich -- "$psql" -d postgres -v ON_ERROR_STOP=1 \
                  -c 'CREATE ROLE postgres LOGIN SUPERUSER'
              '';
            };
          };
          postgresql-setup = {
            requires = [ "immich-postgres-role.service" ];
            after = [ "immich-postgres-role.service" ];
          };

          # systemd reads EnvironmentFile before credentials exist, so copy the
          # runtime credential to the stable secretsFile path first.
          immich-db-env = {
            description = "Materialize Immich database EnvironmentFile from credential";
            before = [ "immich-server.service" ];
            path = [ pkgs.coreutils ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              LoadCredential = [ cfg.databaseCredential ];
              UMask = "0077";
              ExecStart = pkgs.writeShellScript "immich-db-env" ''
                set -euo pipefail
                umask 077
                env_file=${lib.escapeShellArg cfg.databaseEnvFile}
                dir=$(dirname "$env_file")
                mkdir -p "$dir"
                tmp=$(mktemp "$dir/.immich-db.XXXXXX")
                trap 'rm -f "$tmp"' EXIT
                cat "$CREDENTIALS_DIRECTORY/${cfg.databaseCredential}" > "$tmp"
                mv -f "$tmp" "$env_file"
                trap - EXIT
              '';
            };
          };
          immich-server = {
            requires = [ "immich-db-env.service" ];
            after = [ "immich-db-env.service" ];
            unitConfig.RequiresMountsFor = lib.concatStringsSep " " [
              cfg.mediaLocation
              cfg.libraryPath
            ];
          };
          immich-machine-learning.unitConfig.RequiresMountsFor = cfg.mlCacheDir;
          redis-immich = {
            unitConfig.RequiresMountsFor = cfg.valkeyDir;
            serviceConfig.ReadWritePaths = [ cfg.valkeyDir ];
          };
        };
      };
    };

  checkImmich =
    guestCfg: hostCfg:
    let
      c = guestCfg;
      guestCredentialFiles = builtins.getAttr "credentialFiles" c.microvm;
      guestIface = (builtins.head c.microvm.interfaces).id;
      failedAssertions = builtins.filter (a: !a.assertion) c.assertions;
      failed = builtins.filter (f: !f.ok) [
        {
          ok = c.services.immich.enable;
          msg = "services.immich.enable";
        }
        {
          ok = lib.versionAtLeast c.services.immich.package.version "4.0.1";
          msg = "Nixpkgs Immich version is at least 4.0.1";
        }
        {
          ok = c.services.immich.host == defaults.host;
          msg = "services.immich.host";
        }
        {
          ok = c.services.immich.port == 2283;
          msg = "services.immich.port";
        }
        {
          ok = c.services.immich.mediaLocation == defaults.mediaLocation;
          msg = "services.immich.mediaLocation";
        }
        {
          ok = c.services.immich.machine-learning.enable;
          msg = "services.immich.machine-learning.enable";
        }
        {
          ok = c.services.immich.machine-learning.environment.MACHINE_LEARNING_CACHE_FOLDER == defaults.mlCacheDir;
          msg = "machine-learning environment cache";
        }
        {
          ok = c.services.immich.machine-learning.environment.HF_HOME == "${defaults.mlCacheDir}/huggingface";
          msg = "machine-learning Hugging Face cache";
        }
        {
          ok = c.services.immich.accelerationDevices == [ ];
          msg = "machine-learning accelerationDevices empty (CPU only)";
        }
        {
          ok = c.services.immich.database.enable;
          msg = "services.immich.database.enable";
        }
        {
          ok = c.services.immich.redis.enable;
          msg = "services.immich.redis.enable";
        }
        {
          ok =
            guestCredentialFiles."immich-db-password" == "/run/secrets/immich-db-password";
          msg = "guest database credential file";
        }
        {
          ok = c.services.immich.secretsFile == defaults.databaseEnvFile;
          msg = "services.immich.secretsFile runtime EnvironmentFile";
        }
        {
          ok = c.systemd.services.immich-server.serviceConfig.EnvironmentFile == defaults.databaseEnvFile;
          msg = "immich-server credential EnvironmentFile";
        }
        {
          ok = lib.elem defaults.databaseCredential c.systemd.services.immich-db-env.serviceConfig.LoadCredential;
          msg = "immich-db-env LoadCredential";
        }
        {
          ok = builtins.elem "immich-db-env.service" c.systemd.services.immich-server.requires
            && builtins.elem "immich-db-env.service" c.systemd.services.immich-server.after;
          msg = "immich-server ordering after immich-db-env";
        }
        {
          ok = builtins.elem "immich-state-dirs.service" c.systemd.services.postgresql.requires
            && builtins.elem "immich-state-dirs.service" c.systemd.services.postgresql.after
            && builtins.elem "postgresql.service" c.systemd.services.immich-state-dirs.before;
          msg = "state ownership setup before PostgreSQL";
        }
        {
          ok = c.systemd.services.immich-server.unitConfig.RequiresMountsFor == "/data /data/library";
          msg = "immich-server RequiresMountsFor media and library";
        }
        {
          ok =
            builtins.hasAttr "immich-postgres-role" c.systemd.services
            && builtins.elem "immich-postgres-role.service" c.systemd.services.postgresql-setup.requires
            && builtins.elem "immich-postgres-role.service" c.systemd.services.postgresql-setup.after;
          msg = "postgres role bootstrap before postgresql-setup";
        }
        {
          ok =
            map (s: {
              inherit (s) tag source mountPoint;
              inherit (s) proto;
            }) c.microvm.shares
            == [
              {
                tag = "media";
                source = "/var/lib/cache/immich/media";
                mountPoint = "/data";
                proto = "virtiofs";
              }
              {
                tag = "library";
                source = "/var/srv/photos";
                mountPoint = "/data/library";
                proto = "virtiofs";
              }
              {
                tag = "state";
                source = "/var/lib/state/immich";
                mountPoint = "/var/lib/state/immich";
                proto = "virtiofs";
              }
              {
                tag = "ml-cache";
                source = "/var/lib/cache/immich/ml-cache";
                mountPoint = "/var/lib/cache/immich/ml-cache";
                proto = "virtiofs";
              }
              {
                tag = "valkey";
                source = "/var/lib/cache/immich/valkey";
                mountPoint = "/var/lib/cache/immich/valkey";
                proto = "virtiofs";
              }
            ];
          msg = "Immich virtiofs shares";
        }
        {
          ok = c.services.postgresql.enable;
          msg = "services.postgresql.enable";
        }
        {
          ok = c.services.postgresql.dataDir == defaults.databaseDir;
          msg = "services.postgresql.dataDir";
        }
        {
          ok = lib.any (
            p: (p.pname or "") == "vchord" && lib.versionAtLeast p.version "1.5.0"
          ) c.services.postgresql.finalPackage.installedExtensions;
          msg = "VectorChord 1.5.0 extension package (for restored Immich cluster)";
        }
        {
          ok = lib.versions.major c.services.postgresql.package.version == "17";
          msg = "services.postgresql package is PostgreSQL 17";
        }
        {
          ok = c.users.users.immich.uid == 1000;
          msg = "immich uid 1000";
        }
        {
          ok = c.users.groups.immich.gid == 1000;
          msg = "immich gid 1000";
        }
        {
          ok = c.users.users.postgres.uid == 71;
          msg = "postgres uid 71";
        }
        {
          ok = c.services.redis.package.pname == "valkey";
          msg = "Valkey package";
        }
        {
          ok = c.services.redis.servers.immich.enable;
          msg = "Valkey service enabled";
        }
        {
          ok = c.services.redis.servers.immich.settings.dir == defaults.valkeyDir;
          msg = "Valkey data dir";
        }
        {
          ok = c.services.redis.servers.immich.appendOnly;
          msg = "Valkey append-only";
        }
        {
          ok = c.services.redis.servers.immich.save == [ ];
          msg = "Valkey RDB snapshots disabled";
        }
        {
          ok = c.services.postgresqlBackup.enable;
          msg = "services.postgresqlBackup.enable";
        }
        {
          ok = c.services.postgresqlBackup.databases == [ "immich" ];
          msg = "postgresqlBackup databases";
        }
        {
          ok = c.services.postgresqlBackup.location == defaults.dumpsDir;
          msg = "postgresqlBackup location";
        }
        {
          ok = c.services.postgresqlBackup.compression == "none";
          msg = "postgresqlBackup compression";
        }
        {
          ok = c.services.postgresqlBackup.pgdumpOptions == "-Fc --no-owner";
          msg = "postgresqlBackup pgdumpOptions";
        }
        {
          ok = c.services.postgresqlBackup.startAt == "*-*-* 21:00:00";
          msg = "postgresqlBackup schedule";
        }
        {
          ok = builtins.hasAttr "postgresqlBackup-immich" c.systemd.services;
          msg = "postgresqlBackup-immich service";
        }
        {
          ok = lib.elem "d /var/lib/state/immich 0751 immich immich -" c.systemd.tmpfiles.rules
            && lib.elem "d /var/lib/state/immich/postgres 0700 postgres postgres -" c.systemd.tmpfiles.rules;
          msg = "state and Postgres tmpfiles ownership";
        }
        {
          ok = lib.all (rule: builtins.elem rule hostCfg.systemd.tmpfiles.rules) [
            "d /var/lib/state/immich 0751 1000 1000 -"
            "d /var/lib/state/immich/postgres 0700 71 71 -"
            "d /var/lib/state/immich/dumps 0700 71 71 -"
            "d /var/lib/cache/immich 0755 root root -"
            "d /var/lib/cache/immich/media 0750 1000 1000 -"
            "d /var/lib/cache/immich/valkey 0750 1000 1000 -"
            "d /var/lib/cache/immich/ml-cache 0750 1000 1000 -"
          ];
          msg = "host Immich storage tmpfiles rules";
        }
        {
          ok =
            hostCfg.services.restic.backups.photos-r2.paths
            == [ "/raw/photos" "/raw/immich-media" "/state/immich" ];
          msg = "host photos backup sources";
        }
        {
          ok = lib.any (
            r: r.service == "svc:immich" && r.target == "http://10.0.0.2:2283"
          ) hostCfg.homelab.tailscaleServe.routes;
          msg = "host Tailscale Serve route";
        }
        {
          ok = lib.hasInfix
            ''iifname "${guestIface}" ip saddr 10.0.0.2 ip daddr != 10.0.0.0/24 accept''
            hostCfg.networking.firewall.extraForwardRules;
          msg = "host derived egress rule";
        }
        {
          ok =
            hostCfg.networking.nftables.tables ? homelab_guest_network
            && lib.hasInfix "10.0.0.2"
              hostCfg.networking.nftables.tables.homelab_guest_network.content;
          msg = "host derived guest NAT source";
        }
        {
          ok =
            let
              secret = hostCfg.sops.secrets."immich-db-password";
            in
            secret.key == "immich-db-password"
            && secret.format == "yaml"
            && secret.owner == "microvm"
            && secret.mode == "0400"
            && secret.restartUnits == [ "microvm@immich.service" ]
            && lib.hasSuffix "secrets/smortress/immich.yaml" (toString secret.sopsFile);
          msg = "host database password SOPS secret";
        }
        {
          ok = failedAssertions == [ ];
          msg = "NixOS assertions: ${lib.concatStringsSep "; " (map (a: a.message) failedAssertions)}";
        }
      ];
    in
    if failed != [ ] then
      throw "immich check failed: ${(builtins.head failed).msg}"
    else
      "ok\n";
in
{
  guests.immich = {
    address = "10.0.0.2";
    port = 2283;
    mem = 4096;
    vcpu = 4;
    hostModule = {
      homelab.storage.stateDirs = [
        {
          path = "/var/lib/state/immich";
          mode = "0751";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/state/immich/postgres";
          mode = "0700";
          user = "71";
          group = "71";
        }
        {
          path = "/var/lib/state/immich/dumps";
          mode = "0700";
          user = "71";
          group = "71";
        }
      ];
      homelab.storage.cacheDirs = [
        {
          path = "/var/lib/cache/immich";
          mode = "0755";
          user = "root";
          group = "root";
        }
        {
          path = "/var/lib/cache/immich/media";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/cache/immich/valkey";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/cache/immich/ml-cache";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
      ];
      homelab.backups.jobs.photos = {
        sources = [ "/raw/photos" "/raw/immich-media" "/state/immich" ];
      };
      homelab.guestNetwork.egress = [ "immich" ];
    };
    module = mkImmichGuest g.port;
    credentials.db-password = {
      credential = "immich-db-password";
      sopsFile = ../../secrets/smortress/immich.yaml;
      key = "immich-db-password";
      format = "yaml";
    };
  };

  homelab.estate = {
    hosts.photos = {
      guest = "immich";
    };
    tailscale.services.immich = {
      host = "smortress";
      routes = [
        {
          target = "http://10.0.0.2:2283";
        }
      ];
    };
  };

  perSystem = { pkgs, ... }: {
    checks.immich =
      let
        guestCfg = inputs.self.nixosConfigurations.immich.config;
        hostCfg = inputs.self.nixosConfigurations.smortress.config;
      in
      pkgs.runCommand "check-immich" { } ''
        printf '%s' ${lib.escapeShellArg (checkImmich guestCfg hostCfg)} > $out
      '';
  };
}
