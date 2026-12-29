{ inputs, ... }:
let
  lib = inputs.nixpkgs.lib;

  rootMounts = {
    raw = "/var/srv";
    state = "/var/lib/state";
    cache = "/var/lib/cache";
  };

  mkSnapshotScript =
    pkgs:
    pkgs.writeShellApplication {
      name = "restic-snapshot";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.btrfs-progs
      ];
      text = ''
        btrfs_bin=${lib.escapeShellArg "${pkgs.btrfs-progs}/bin/btrfs"}
        snapshot_root=/.snapshots

        if [[ $# -lt 4 || $(( ($# - 2) % 2 )) -ne 0 ]]; then
          echo "usage: restic-snapshot {prepare|cleanup} <snapshot> <name> <mountpoint>..." >&2
          exit 2
        fi

        action=$1
        snapshot=$2
        shift 2
        snapshot_dir="$snapshot_root/$snapshot"

        remove_snapshot() {
          local name=$1
          local path="$snapshot_dir/$name"
          if "$btrfs_bin" subvolume show "$path" >/dev/null 2>&1; then
            "$btrfs_bin" subvolume delete "$path"
          fi
        }

        case "$action" in
          prepare)
            # Drop leftovers from an interrupted run, then snapshot each
            # live subvolume read-only under /.snapshots for bind mounts.
            args=("$@")
            for ((i = 0; i < ''${#args[@]}; i += 2)); do
              remove_snapshot "''${args[i]}"
            done
            mkdir -p "$snapshot_dir"
            chmod 0700 "$snapshot_dir"
            for ((i = 0; i < ''${#args[@]}; i += 2)); do
              name="''${args[i]}"
              mountpoint="''${args[i + 1]}"
              "$btrfs_bin" subvolume snapshot -r "$mountpoint" "$snapshot_dir/$name"
            done
            ;;
          cleanup)
            args=("$@")
            for ((i = 0; i < ''${#args[@]}; i += 2)); do
              remove_snapshot "''${args[i]}"
            done
            if [[ -d "$snapshot_dir" ]]; then
              rmdir "$snapshot_dir"
            fi
            ;;
          *)
            echo "restic-snapshot: unknown action: $action" >&2
            exit 2
            ;;
        esac
      '';
    };

  mkPageScript =
    pkgs: systemdPackage:
    pkgs.writeShellApplication {
      name = "restic-backup-page";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.gawk
        systemdPackage
      ];
      text = ''
        umask 077

        unit="''${1:-}"
        if [[ -z "$unit" ]]; then
          echo "restic-backup-page: missing failed unit name" >&2
          exit 2
        fi

        notify_file="''${RESTIC_BACKUP_NOTIFY_FILE:-/run/secrets/deploy-notify}"
        notify_key="''${RESTIC_BACKUP_NOTIFY_KEY:-}"
        if [[ -z "$notify_key" ]]; then
          echo "restic-backup-page: RESTIC_BACKUP_NOTIFY_KEY is not set; not paging $unit" >&2
          exit 0
        fi
        if [[ ! -r "$notify_file" ]]; then
          echo "restic-backup-page: notifications file $notify_file is missing or unreadable; not paging $unit" >&2
          exit 0
        fi

        url=$(
          awk -v key="$notify_key" '
            /^[[:space:]]*#/ { next }
            {
              line = $0
              idx = index(line, ":")
              if (idx == 0) next
              k = substr(line, 1, idx - 1)
              gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
              if (k != key) next
              v = substr(line, idx + 1)
              sub(/[[:space:]]+#.*$/, "", v)
              gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
              if (v != "") {
                print v
                exit
              }
            }
          ' "$notify_file" || true
        )
        if [[ -z "$url" ]]; then
          echo "restic-backup-page: no '$notify_key' entry in $notify_file; not paging $unit" >&2
          exit 0
        fi

        body=$(mktemp)
        trap 'rm -f "$body"' EXIT
        {
          printf '%s failed\n\n' "$unit"
          systemctl status --no-pager --lines=20 "$unit" 2>&1 || true
        } > "$body"

        target="''${url%/}/fail"
        escaped=''${target//\\/\\\\}
        escaped=''${escaped//\"/\\\"}
        if ! printf 'url = "%s"\n' "$escaped" |
          curl --config - --fail --silent --show-error --max-time 10 \
            --data-binary "@$body" >/dev/null; then
          echo "restic-backup-page: failed to send page for '$notify_key' ($unit)" >&2
        fi
      '';
    };

  backupsModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.backups;
      snapshotScript = mkSnapshotScript pkgs;
      pageScript = mkPageScript pkgs config.systemd.package;

      targets = {
        ssd = {
          repository = "/var/lib/restic/ssd/restic";
          environmentFile = null;
          mount = "/var/lib/restic/ssd";
        };
        hdd = {
          repository = "/var/lib/restic/hdd/restic";
          environmentFile = null;
          mount = "/var/lib/restic/hdd";
        };
        r2 = {
          repository = "s3:https://385f7d47e2e8438fbda5d6f76d760434.r2.cloudflarestorage.com/homelab-restic/smortress";
          environmentFile = cfg.r2EnvironmentFile;
          mount = null;
        };
      };

      jobs = {
        files = {
          sources = [ "/raw/files" "/state/syncthing" ];
        };
        photos = {
          sources = [
            "/raw/photos"
            "/raw/immich-media"
            "/state/immich"
          ];
        };
        books = {
          sources = [ "/raw/books" "/state/calibre" ];
        };
        beszel = {
          sources = [ "/state/beszel" ];
        };
        music = {
          sources = [ "/raw/music" "/state/navidrome" ];
        };
        wallpapers = {
          sources = [ "/raw/wallpapers" ];
        };
        github = {
          sources = [ "/raw/github" ];
        };
        feeds = {
          sources = [
            "/raw/email"
            "/raw/calendar"
            "/raw/finance"
            "/raw/history"
            "/raw/sdlc"
            "/state/collectors"
          ];
        };
        "agent-local" = {
          sources = [ "/state/agent/local" ];
          excludes = [
            "/state/agent/local/.local/share/mise"
            "/state/agent/local/.cache"
            "/state/agent/local/.local/state/mise"
          ];
        };
        "agent-coding" = {
          sources = [ "/state/agent/coding" ];
          excludes = [
            "/state/agent/coding/.local/share/mise"
            "/state/agent/coding/.cache"
            "/state/agent/coding/.local/state/mise"
          ];
        };
      };

      globalExcludes = [
        "/cache/**"
        "/var/lib/cache/**"
        "/var/home/smores/**"
        "/state/agent/*/.cache/**"
        "/state/agent/*/.local/share/mise/**"
        "/state/agent/*/.local/state/mise/**"
        "/state/agent/*/browser-profile/**"
        "/state/agent/*/downloads/**"
      ];

      sourceRoot = source:
        if source == "/raw/immich-media" then
          {
            root = "cache";
            liveMount = "/var/lib/cache";
            relative = "immich/media";
          }
        else if lib.hasPrefix "/raw/" source then
          {
            root = "raw";
            liveMount = "/var/srv";
            relative = lib.removePrefix "/raw/" source;
          }
        else if lib.hasPrefix "/state/" source then
          {
            root = "state";
            liveMount = "/var/lib/state";
            relative = lib.removePrefix "/state/" source;
          }
        else
          throw "homelab.backups: backup source ${source} is outside /raw and /state";

      mkBackup =
        unit: job: targetName: target:
        let
          name = "${unit}-${targetName}";
          snapshotName = "resticprofile-${name}";
          snapshotRoot = "/.snapshots/${snapshotName}";
          specs = map sourceRoot job.sources;
          roots = lib.unique (map (spec: spec.root) specs);
          snapshotArgs = lib.concatMap (root: [ root rootMounts.${root} ]) roots;
          bindPaths = map (
            source:
            let
              spec = sourceRoot source;
            in
            "-${snapshotRoot}/${spec.root}/${spec.relative}:${source}"
          ) job.sources;
          excludes = lib.unique (globalExcludes ++ (job.excludes or [ ]));
          liveMounts = lib.unique (map (spec: spec.liveMount) specs);
          requiredMounts = liveMounts ++ [ "/.snapshots" ] ++ lib.optional (target.mount != null) target.mount;
          cleanupMounts = map (
            mount: "${pkgs.util-linux}/bin/umount ${lib.escapeShellArg mount} >/dev/null 2>&1 || true"
          ) job.sources;
          cleanupCommand = lib.concatStringsSep "\n" (
            cleanupMounts
            ++ [
              "${snapshotScript}/bin/restic-snapshot cleanup ${
                lib.escapeShellArgs ([ snapshotName ] ++ snapshotArgs)
              }"
            ]
          );
        in
        {
          name = name;
          restic = {
            repository = target.repository;
            passwordFile = cfg.passwordFile;
            environmentFile = target.environmentFile;
            initialize = true;
            paths = job.sources;
            exclude = excludes;
            extraBackupArgs = [
              "--host"
              cfg.host
              "--tag"
              "unit:${unit}"
              "--tag"
              "verified"
              "--tag"
              "host:${cfg.host}"
              "--retry-lock"
              cfg.lockWait
              "--one-file-system"
            ];
            pruneOpts = [
              "--keep-daily 14"
              "--keep-weekly 8"
              "--keep-monthly 12"
              "--host ${cfg.host}"
              "--tag unit:${unit},verified"
              "--retry-lock=${cfg.lockWait}"
            ];
            runCheck = true;
            checkOpts = [
              "--read-data-subset=1/30"
              "--retry-lock=${cfg.lockWait}"
            ];
            timerConfig = {
              OnCalendar = "daily";
              Persistent = true;
              RandomizedDelaySec = "900";
            };
            backupPrepareCommand = "${snapshotScript}/bin/restic-snapshot prepare ${
              lib.escapeShellArgs ([ snapshotName ] ++ snapshotArgs)
            }";
            backupCleanupCommand = cleanupCommand;
          };
          service = {
            description = "Back up ${unit} to the ${targetName} repository";
            unitConfig.RequiresMountsFor = lib.concatStringsSep " " requiredMounts;
            onFailure = [ "restic-backup-failed@%n.service" ];
            environment = lib.optionalAttrs (targetName == "r2") {
              AWS_DEFAULT_REGION = "auto";
            };
            serviceConfig = {
              TimeoutStartSec = 50400;
              TimeoutStopSec = 120;
              KillSignal = "SIGTERM";
              UMask = "0077";
              BindReadOnlyPaths = bindPaths;
            };
          };
        };

      backups = lib.flatten (
        lib.mapAttrsToList (
          unit: job: lib.mapAttrsToList (targetName: target: mkBackup unit job targetName target) targets
        ) jobs
      );
    in
    {
      options.homelab.backups = {
        passwordFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/restic-password";
          description = ''
            Root-only runtime file holding the Restic repository password. The
            file is installed by sops-nix or by the host, not at build time.
          '';
        };

        r2EnvironmentFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/restic-r2-environment";
          description = ''
            Root-only runtime environment file for the R2 repository. It must
            define AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and
            AWS_DEFAULT_REGION=auto.
          '';
        };

        notifyFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/deploy-notify";
          description = ''
            Root-only notifications file with `key: url` healthchecks URLs.
            Uses the same file and format as the comin deploy hook.
          '';
        };

        notifyKey = lib.mkOption {
          type = lib.types.str;
          default = "${config.networking.hostName}-deploy";
          description = ''
            Key in the notifications file used when a backup unit fails.
          '';
        };

        host = lib.mkOption {
          type = lib.types.str;
          default = config.networking.hostName;
          description = ''
            Restic host name stored in snapshots (`--host` and the host: tag).
            On smortress this is `smortress`.
          '';
        };

        lockWait = lib.mkOption {
          type = lib.types.str;
          default = "4h";
          description = ''
            How long Restic waits for a repository lock. This carries over the
            resticprofile `--lock-wait 4h` setting as Restic's `--retry-lock`.
          '';
        };
      };

      config = {
        services.restic.backups = lib.listToAttrs (
          map (backup: lib.nameValuePair backup.name backup.restic) backups
        );

        systemd.services =
          lib.listToAttrs (
            map (
              backup:
              lib.nameValuePair "restic-backups-${backup.name}" backup.service
            ) backups
          )
          // {
            "restic-backup-failed@" = {
              description = "Page on a failed Restic backup unit";
              environment = {
                RESTIC_BACKUP_NOTIFY_FILE = cfg.notifyFile;
                RESTIC_BACKUP_NOTIFY_KEY = cfg.notifyKey;
              };
              serviceConfig = {
                Type = "oneshot";
                ExecStart = "${pageScript}/bin/restic-backup-page %i";
                UMask = "0077";
                PrivateTmp = true;
                NoNewPrivileges = true;
                ProtectSystem = "strict";
                ProtectKernelTunables = true;
                ProtectKernelModules = true;
                ProtectControlGroups = true;
                ReadOnlyPaths = [ "-/run/secrets" ];
              };
            };
          };

        systemd.timers = lib.listToAttrs (
          map (backup: {
            name = "restic-backups-${backup.name}";
            value.description = "Daily backup timer for restic-backups-${backup.name}.service";
          }) backups
        );
      };
    };

  checkBackups =
    pkgs: hostConfig:
    let
      c = hostConfig.config;
      lib = inputs.nixpkgs.lib;

      units = {
        files = {
          sources = [ "/raw/files" "/state/syncthing" ];
          roots = [
            "raw"
            "state"
          ];
        };
        photos = {
          sources = [
            "/raw/photos"
            "/raw/immich-media"
            "/state/immich"
          ];
          roots = [
            "raw"
            "cache"
            "state"
          ];
        };
        books = {
          sources = [ "/raw/books" "/state/calibre" ];
          roots = [
            "raw"
            "state"
          ];
        };
        beszel = {
          sources = [ "/state/beszel" ];
          roots = [ "state" ];
        };
        music = {
          sources = [ "/raw/music" "/state/navidrome" ];
          roots = [
            "raw"
            "state"
          ];
        };
        wallpapers = {
          sources = [ "/raw/wallpapers" ];
          roots = [ "raw" ];
        };
        github = {
          sources = [ "/raw/github" ];
          roots = [ "raw" ];
        };
        feeds = {
          sources = [
            "/raw/email"
            "/raw/calendar"
            "/raw/finance"
            "/raw/history"
            "/raw/sdlc"
            "/state/collectors"
          ];
          roots = [
            "raw"
            "state"
          ];
        };
        "agent-local" = {
          sources = [ "/state/agent/local" ];
          roots = [ "state" ];
          excludes = [
            "/state/agent/local/.local/share/mise"
            "/state/agent/local/.cache"
            "/state/agent/local/.local/state/mise"
          ];
        };
        "agent-coding" = {
          sources = [ "/state/agent/coding" ];
          roots = [ "state" ];
          excludes = [
            "/state/agent/coding/.local/share/mise"
            "/state/agent/coding/.cache"
            "/state/agent/coding/.local/state/mise"
          ];
        };
      };

      targets = {
        ssd = {
          repository = "/var/lib/restic/ssd/restic";
          mount = "/var/lib/restic/ssd";
        };
        hdd = {
          repository = "/var/lib/restic/hdd/restic";
          mount = "/var/lib/restic/hdd";
        };
        r2 = {
          repository = "s3:https://385f7d47e2e8438fbda5d6f76d760434.r2.cloudflarestorage.com/homelab-restic/smortress";
          mount = null;
        };
      };

      expectedNames = lib.flatten (
        lib.mapAttrsToList (
          unit: _: map (target: "${unit}-${target}") [ "ssd" "hdd" "r2" ]
        ) units
      );

      requiredExcludes = [
        "/cache/**"
        "/var/lib/cache/**"
        "/var/home/smores/**"
        "/state/agent/*/.cache/**"
        "/state/agent/*/.local/share/mise/**"
        "/state/agent/*/.local/state/mise/**"
        "/state/agent/*/browser-profile/**"
        "/state/agent/*/downloads/**"
      ];

      failures = lib.flatten (
        [
          {
            ok = lib.sort builtins.lessThan (builtins.attrNames c.services.restic.backups) == lib.sort builtins.lessThan expectedNames;
            msg = "backup job set differs from the 10 expected units across 3 targets";
          }
          {
            ok = !(builtins.hasAttr "zot-ssd" c.services.restic.backups);
            msg = "zot backup job must be dropped";
          }
          {
            ok = builtins.hasAttr "restic-backup-failed@" c.systemd.services;
            msg = "paging template unit is missing";
          }
          {
            ok = c.systemd.services."restic-backup-failed@".environment.RESTIC_BACKUP_NOTIFY_FILE == "/run/secrets/deploy-notify";
            msg = "paging template notify file";
          }
          {
            ok = c.systemd.services."restic-backup-failed@".environment.RESTIC_BACKUP_NOTIFY_KEY == "smortress-deploy";
            msg = "paging template notify key";
          }
          {
            ok = lib.hasInfix "restic-backup-page" c.systemd.services."restic-backup-failed@".serviceConfig.ExecStart;
            msg = "paging template ExecStart";
          }
          {
            ok = lib.hasInfix "%i" c.systemd.services."restic-backup-failed@".serviceConfig.ExecStart;
            msg = "paging template unit specifier";
          }
        ]
        ++ lib.concatMap (
          unit:
          map (
            target:
            let
              job = units.${unit};
              name = "${unit}-${target}";
              backupName = "restic-backups-${name}";
              b = c.services.restic.backups.${name};
              svc = c.systemd.services.${backupName};
              timer = c.systemd.timers.${backupName};
              snapshotName = "resticprofile-${name}";
              snapshotRoot = "/.snapshots/${snapshotName}";
              targetInfo = targets.${target};
              expectedSnapshotArgs = lib.concatMap (root: [ root rootMounts.${root} ]) job.roots;
              escapedPrepare = lib.escapeShellArgs ([ snapshotName ] ++ expectedSnapshotArgs);
              expectedBind = map (
                source:
                let
                  root =
                    if source == "/raw/immich-media" then
                      { name = "cache"; relative = "immich/media"; }
                    else if lib.hasPrefix "/raw/" source then
                      { name = "raw"; relative = lib.removePrefix "/raw/" source; }
                    else
                      { name = "state"; relative = lib.removePrefix "/state/" source; };
                in
                "-${snapshotRoot}/${root.name}/${root.relative}:${source}"
              ) job.sources;
              expectedMounts = map (root: rootMounts.${root}) job.roots ++ [ "/.snapshots" ] ++ lib.optional (targetInfo.mount != null) targetInfo.mount;
            in
            [
              {
                ok = builtins.hasAttr name c.services.restic.backups;
                msg = "${name}: missing backup";
              }
              {
                ok = b.repository == targetInfo.repository;
                msg = "${name}: repository";
              }
              {
                ok = b.passwordFile == "/run/secrets/restic-password";
                msg = "${name}: passwordFile";
              }
              {
                ok = b.environmentFile == (if target == "r2" then "/run/secrets/restic-r2-environment" else null);
                msg = "${name}: environmentFile";
              }
              {
                ok = b.initialize == true;
                msg = "${name}: initialize";
              }
              {
                ok = b.paths == job.sources;
                msg = "${name}: paths";
              }
              {
                ok = lib.all (p: lib.elem p b.exclude) (requiredExcludes ++ (job.excludes or [ ]));
                msg = "${name}: excluded patterns";
              }
              {
                ok = b.extraBackupArgs == [
                  "--host"
                  "smortress"
                  "--tag"
                  "unit:${unit}"
                  "--tag"
                  "verified"
                  "--tag"
                  "host:smortress"
                  "--retry-lock"
                  "4h"
                  "--one-file-system"
                ];
                msg = "${name}: extraBackupArgs";
              }
              {
                ok = b.pruneOpts == [
                  "--keep-daily 14"
                  "--keep-weekly 8"
                  "--keep-monthly 12"
                  "--host smortress"
                  "--tag unit:${unit},verified"
                  "--retry-lock=4h"
                ];
                msg = "${name}: pruneOpts";
              }
              {
                ok = b.runCheck == true;
                msg = "${name}: runCheck";
              }
              {
                ok = b.checkOpts == [
                  "--read-data-subset=1/30"
                  "--retry-lock=4h"
                ];
                msg = "${name}: checkOpts";
              }
              {
                ok = b.timerConfig.OnCalendar == "daily"
                  && b.timerConfig.Persistent == true
                  && b.timerConfig.RandomizedDelaySec == "900";
                msg = "${name}: timerConfig";
              }
              {
                ok = timer.timerConfig.OnCalendar == "daily"
                  && timer.timerConfig.Persistent == true
                  && timer.timerConfig.RandomizedDelaySec == "900";
                msg = "${name}: timer unit";
              }
              {
                ok = lib.hasInfix "prepare ${escapedPrepare}" b.backupPrepareCommand;
                msg = "${name}: backupPrepareCommand";
              }
              {
                ok = lib.hasInfix "cleanup ${escapedPrepare}" b.backupCleanupCommand;
                msg = "${name}: backupCleanupCommand";
              }
              {
                ok = lib.all (source: lib.hasInfix "umount ${lib.escapeShellArg source}" b.backupCleanupCommand) job.sources;
                msg = "${name}: cleanup unmounts";
              }
              {
                ok = lib.hasInfix "backupPrepareCommand" svc.preStart;
                msg = "${name}: preStart prepare";
              }
              {
                ok = lib.hasInfix "backupCleanupCommand" svc.postStop;
                msg = "${name}: postStop cleanup";
              }
              {
                ok = svc.onFailure == [ "restic-backup-failed@%n.service" ];
                msg = "${name}: onFailure";
              }
              {
                ok = svc.serviceConfig.TimeoutStartSec == 50400
                  && svc.serviceConfig.TimeoutStopSec == 120
                  && svc.serviceConfig.KillSignal == "SIGTERM"
                  && svc.serviceConfig.UMask == "0077";
                msg = "${name}: timeouts and umask";
              }
              {
                ok = svc.unitConfig.RequiresMountsFor == lib.concatStringsSep " " expectedMounts;
                msg = "${name}: RequiresMountsFor";
              }
              {
                ok = lib.sort builtins.lessThan (lib.toList svc.serviceConfig.BindReadOnlyPaths) == lib.sort builtins.lessThan expectedBind;
                msg = "${name}: BindReadOnlyPaths";
              }
              {
                ok = (target == "r2") == (svc.environment ? AWS_DEFAULT_REGION);
                msg = "${name}: R2 AWS_DEFAULT_REGION";
              }
              {
                ok = (svc.environment ? RESTIC_REPOSITORY) && svc.environment.RESTIC_REPOSITORY == targetInfo.repository;
                msg = "${name}: RESTIC_REPOSITORY environment";
              }
            ]
          ) [
            "ssd"
            "hdd"
            "r2"
          ]
        ) (builtins.attrNames units)
      );

      failed = builtins.filter (f: !f.ok) failures;
    in
    if failed != [ ] then
      throw "backups check failed: ${(builtins.head failed).msg}"
    else
      "ok\n";
in
{
  flake.modules.nixos.backups = backupsModule;

  perSystem = { pkgs, ... }: {
    checks.backups =
      let
        host = inputs.nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            backupsModule
            {
              system.stateVersion = "26.05";
              networking.hostName = "smortress";
              fileSystems."/" = {
                device = "/dev/null";
                fsType = "ext4";
              };
            }
          ];
        };
        snapshot = mkSnapshotScript pkgs;
        page = mkPageScript pkgs pkgs.systemd;
      in
      pkgs.runCommand "check-backups" {
        nativeBuildInputs = [
          snapshot
          page
        ];
      } ''
        test -x ${snapshot}/bin/restic-snapshot
        test -x ${page}/bin/restic-backup-page
        grep -q 'subvolume snapshot -r' ${snapshot}/bin/restic-snapshot
        grep -q 'subvolume delete' ${snapshot}/bin/restic-snapshot
        if grep -Eq '(^|[^[:alnum:]])zfs([^[:alnum:]]|$)' ${snapshot}/bin/restic-snapshot; then
          echo "restic-snapshot still references zfs" >&2
          exit 1
        fi
        if ${snapshot}/bin/restic-snapshot >/dev/null 2>&1; then
          echo "restic-snapshot accepted missing arguments" >&2
          exit 1
        fi
        if ${snapshot}/bin/restic-snapshot bogus snap raw /var/srv >/dev/null 2>&1; then
          echo "restic-snapshot accepted an unknown action" >&2
          exit 1
        fi
        printf '%s' ${inputs.nixpkgs.lib.escapeShellArg (checkBackups pkgs host)} > $out
      '';
  };
}
