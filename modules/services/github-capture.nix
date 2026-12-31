# Weekly GitHub capture into /var/srv/github as the raw directory owner. The
# package wraps nixpkgs' github-backup with a credential-stripping git shim,
# askpass helper and the mount/manifest guards; the token comes from the host's
# systemd credential file and never appears in argv or .git/config.
{ inputs, config, lib, ... }:
let
  mkPackage = pkgs: pkgs.callPackage ../../packages/github-capture/package.nix { };
  aclRepairPackage = pkgs: pkgs.callPackage ../../packages/github-mirror-acl/package.nix { };
in
{
  flake.modules.nixos.github-capture =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.githubCapture;
      # Shared with github-mirror-sync so incremental mirrors and the weekly
      # capture never mutate the same bare mirror concurrently.
      mirrorLock = "${cfg.root}/.mirror-write.lock";
      aclRepair = aclRepairPackage pkgs;
      aclMarker = "${cfg.root}/.github-acl-repair.marker";
    in
    {
      imports = [ inputs.sops-nix.nixosModules.sops ];

      options.homelab.githubCapture = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the weekly GitHub account capture on this host.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          default = mkPackage pkgs;
          description = "GitHub capture package.";
        };
        root = lib.mkOption {
          type = lib.types.str;
          default = "/var/srv/github";
          description = "Raw directory holding the archive (owner smores).";
        };
        rawRoot = lib.mkOption {
          type = lib.types.str;
          default = "/var/srv";
          description = "Mountpoint whose filesystem holds the archive.";
        };
        owner = lib.mkOption {
          type = lib.types.str;
          default = "smores56";
          description = "GitHub account owner to capture.";
        };
        secretFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/host-jobs-github-token";
          description = ''
            Host file holding the GitHub PAT. It is copied to the service's
            systemd credentials directory as `github-token`.
          '';
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "smores";
          description = "Service user, which must own the raw directory.";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = "smores";
          description = "Service group.";
        };
      };

      config = lib.mkIf cfg.enable {
        sops.secrets.host-jobs-github-token = {
          sopsFile = ../../secrets/smortress/github-capture.yaml;
          format = "yaml";
          restartUnits = [ "github-capture.service" ];
        };

        systemd.services.github-capture = {
          description = "Capture the GitHub account into /srv/github";
          documentation = [ "https://github.com/smores56/homelab" ];
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "sops-install-secrets.service"
          ];
          unitConfig.RequiresMountsFor = [ cfg.rawRoot ];
          environment = {
            GITHUB_CAPTURE_ROOT = cfg.root;
            GITHUB_CAPTURE_RAW_ROOT = cfg.rawRoot;
            GITHUB_OWNER = cfg.owner;
            GITHUB_CAPTURE_ACL_REPAIR = "${aclRepair}/bin/github-mirror-acl-repair";
            GITHUB_CAPTURE_ACL_TARGET = cfg.root;
            GITHUB_CAPTURE_ACL_MARKER = aclMarker;
            GITHUB_CAPTURE_ACL_EXTRA_USER = "github-mirror";
            HOME = "/tmp";
          };
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            ExecStart = "${pkgs.util-linux}/bin/flock --exclusive ${mirrorLock} ${lib.getExe cfg.package}";
            LoadCredential = [ "github-token:${cfg.secretFile}" ];
            TimeoutStartSec = 21600;
            UMask = "0077";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            LockPersonality = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";
            InaccessiblePaths = [
              "-/var/home/smores"
              "-/run/secrets"
              "-/run/keys"
              "-/run/credentials/github-mirror-sync.service"
            ];
            ReadWritePaths = [ cfg.root ];
          };
        };

        systemd.timers.github-capture = {
          description = "Weekly GitHub capture into /srv/github";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "Sat *-*-* 21:00:00";
            AccuracySec = "1m";
            Persistent = true;
            Unit = "github-capture.service";
          };
        };

        homelab.backups.jobs.github = {
          sources = [ "/raw/github" ];
        };
      };
    };

  perSystem = { pkgs, ... }:
    let
      package = mkPackage pkgs;
      host = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          config.flake.modules.nixos.github-capture
          config.flake.modules.nixos.backups
          {
            system.stateVersion = "26.05";
            networking.hostName = "github-capture-check";
            sops.age.keyFile = "/run/keys/test-age-key";
            boot.loader.systemd-boot.enable = true;
            fileSystems."/" = {
              device = "/dev/null";
              fsType = "ext4";
            };
            homelab.githubCapture.enable = true;
          }
        ];
      };
      c = host.config;
      svc = c.systemd.services.github-capture;
      timer = c.systemd.timers.github-capture;
      require = cond: message: if cond then null else message;
      errors = lib.filter (x: x != null) [
        (require (c.sops.secrets ? "host-jobs-github-token") "host-jobs-github-token SOPS secret is missing")
        (require (
          c.sops.secrets ? "host-jobs-github-token"
          && lib.hasSuffix "secrets/smortress/github-capture.yaml" (toString c.sops.secrets.host-jobs-github-token.sopsFile)
          && c.sops.secrets.host-jobs-github-token.format == "yaml"
          && c.sops.secrets.host-jobs-github-token.restartUnits == [ "github-capture.service" ]
        ) "host-jobs-github-token SOPS secret configuration is wrong")
        (require (svc.serviceConfig.Type == "oneshot") "github-capture service must be oneshot")
        (require (svc.serviceConfig.User == "smores" && svc.serviceConfig.Group == "smores") "github-capture must run as the raw directory owner")
        (require
          (lib.hasInfix "/bin/flock --exclusive ${c.homelab.githubCapture.root}/.mirror-write.lock " svc.serviceConfig.ExecStart)
          "github-capture must take the shared mirror write lock")
        (require (svc.serviceConfig.LoadCredential == [ "github-token:/run/secrets/host-jobs-github-token" ]) "github-capture credential is wrong")
        (require (svc.serviceConfig.TimeoutStartSec == 21600) "github-capture timeout must be six hours")
        (require svc.serviceConfig.NoNewPrivileges "github-capture NoNewPrivileges is missing")
        (require svc.serviceConfig.PrivateTmp "github-capture PrivateTmp is missing")
        (require (svc.serviceConfig.UMask == "0077") "github-capture UMask is wrong")
        (require (svc.serviceConfig.ReadWritePaths == [ "/var/srv/github" ]) "github-capture write path is wrong")
        (require (lib.elem "-/var/home/smores" svc.serviceConfig.InaccessiblePaths) "github-capture home isolation is missing")
        (require (svc.unitConfig.RequiresMountsFor == [ "/var/srv" ]) "github-capture mount ordering is wrong")
        (require (svc.environment.GITHUB_CAPTURE_ROOT == "/var/srv/github") "github-capture root environment is wrong")
        (require (svc.environment.GITHUB_OWNER == "smores56") "github-capture owner environment is wrong")
        (require (svc.environment.GITHUB_CAPTURE_ACL_REPAIR == "${aclRepairPackage pkgs}/bin/github-mirror-acl-repair")
          "github-capture ACL repair helper is wrong")
        (require (svc.environment.GITHUB_CAPTURE_ACL_TARGET == "/var/srv/github") "github-capture ACL target is wrong")
        (require (svc.environment.GITHUB_CAPTURE_ACL_MARKER == "/var/srv/github/.github-acl-repair.marker")
          "github-capture ACL marker is wrong")
        (require (svc.environment.GITHUB_CAPTURE_ACL_EXTRA_USER == "github-mirror")
          "github-capture ACL extra reader is wrong")
        (require (timer.wantedBy == [ "timers.target" ]) "github-capture timer is not installed")
        (require timer.timerConfig.Persistent "github-capture timer must be persistent")
        (require (timer.timerConfig.OnCalendar == "Sat *-*-* 21:00:00") "github-capture timer schedule is wrong")
        (require (timer.timerConfig.Unit == "github-capture.service") "github-capture timer unit is wrong")
        (require (c.homelab.backups.jobs ? github && c.homelab.backups.jobs.github.sources == [ "/raw/github" ])
          "github backup job sources are wrong")
        (require (
          c.services.restic.backups ? github-r2
          && c.services.restic.backups.github-r2.paths == [ "/raw/github" ]
        ) "github-r2 backup paths are wrong")
        (require (lib.all (a: a.assertion) c.assertions)
          "github-capture NixOS assertions failed: ${lib.concatMapStringsSep "; " (a: a.message or "?") (builtins.filter (a: !a.assertion) c.assertions)}")
      ];
    in
    {
      packages.github-capture = package;
      checks.github-capture-package = package;
      checks.github-capture =
        if errors != [ ] then
          throw "github-capture check failed: ${lib.concatStringsSep "; " errors}"
        else
          pkgs.writeText "check-github-capture" "ok\n";
    };
}
