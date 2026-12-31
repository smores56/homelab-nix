# Consume accepted GitHub push triggers on smortress and update the existing
# bare mirrors under the capture root. This host job owns the PAT credential
# and shares a write lock with the weekly github-capture service; the webhook
# guest never sees /var/srv/github.
{ inputs, lib, ... }:
let
  spoolDir = "/var/lib/state/github-webhook/triggers";

  packageFor = pkgs: pkgs.callPackage ../../packages/github-mirror-sync/package.nix { };
in
{
  flake.modules.nixos.github-mirror-sync =
    { config, lib, pkgs, ... }:
    let
      captureCfg = config.homelab.githubCapture;
      lockFile = "${captureCfg.root}/.mirror-write.lock";
      mirrorRoot = "${captureCfg.root}/github/repositories";
    in
    {
      systemd.services.github-mirror-sync = {
        description = "Update GitHub bare mirrors from accepted push triggers";
        documentation = [ "https://github.com/smores56/homelab-nix" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "sops-install-secrets.service"
        ];
        unitConfig.RequiresMountsFor = [
          "/var/srv"
          "/var/lib/state"
        ];
        environment = {
          GITHUB_MIRROR_SPOOL = spoolDir;
          GITHUB_MIRROR_ROOT = mirrorRoot;
          GITHUB_MIRROR_OWNER = captureCfg.owner;
          GITHUB_MIRROR_LOCK = lockFile;
          HOME = "/tmp";
        };
        serviceConfig = {
          Type = "oneshot";
          User = captureCfg.user;
          Group = captureCfg.group;
          ExecStart = lib.getExe (packageFor pkgs);
          LoadCredential = [ "github-token:${captureCfg.secretFile}" ];
          TimeoutStartSec = 3600;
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
          ReadWritePaths = [
            captureCfg.root
            "/var/lib/state/github-webhook"
          ];
        };
      };

      systemd.paths.github-mirror-sync = {
        description = "Watch the GitHub webhook trigger spool";
        wantedBy = [ "paths.target" ];
        unitConfig.RequiresMountsFor = [
          "/var/srv"
          "/var/lib/state"
        ];
        pathConfig = {
          PathChanged = spoolDir;
          DirectoryNotEmpty = spoolDir;
          Unit = "github-mirror-sync.service";
        };
      };

      systemd.timers.github-mirror-sync = {
        description = "Retry deferred GitHub mirror trigger processing";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnUnitInactiveSec = "60s";
          AccuracySec = "5s";
          Unit = "github-mirror-sync.service";
        };
      };
    };

  perSystem = { pkgs, ... }:
    let
      package = packageFor pkgs;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      guestCfg = inputs.self.nixosConfigurations.github-webhook.config;
      svc = hostCfg.systemd.services.github-mirror-sync;
      path = hostCfg.systemd.paths.github-mirror-sync;
      timer = hostCfg.systemd.timers.github-mirror-sync;
      captureCfg = hostCfg.homelab.githubCapture;
      captureSvc = hostCfg.systemd.services.github-capture;
      captureTimer = hostCfg.systemd.timers.github-capture;
      captureRoot = captureCfg.root;
      lockFile = "${captureRoot}/.mirror-write.lock";
      mirrorRoot = "${captureRoot}/github/repositories";
      lockCheck =
        captureRoot == "/var/srv/github"
        && captureCfg.owner == "smores56"
        && captureCfg.user == "smores"
        && captureCfg.group == "smores"
        && captureCfg.secretFile == "/run/secrets/host-jobs-github-token";
      check = ok: msg: { inherit ok msg; };
      namedChecks = [
        (check hostCfg.homelab.githubCapture.enable "github-capture must be enabled")
        (check lockCheck "capture root/owner/user/secret contract changed")
        (check (hostCfg.sops.secrets ? "host-jobs-github-token") "host-jobs-github-token secret is missing")
        (check (svc.serviceConfig.Type == "oneshot") "service must be oneshot")
        (check (svc.serviceConfig.User == captureCfg.user && svc.serviceConfig.Group == captureCfg.group) "service user/group")
        (check (lib.hasSuffix "/bin/github-mirror-sync" svc.serviceConfig.ExecStart) "service ExecStart")
        (check
          (svc.serviceConfig.LoadCredential == [ "github-token:${captureCfg.secretFile}" ])
          "service credential")
        (check (svc.serviceConfig.TimeoutStartSec == 3600) "service timeout")
        (check (svc.serviceConfig.UMask == "0077") "service UMask")
        (check (svc.serviceConfig.NoNewPrivileges == true) "service NoNewPrivileges")
        (check (svc.serviceConfig.PrivateTmp == true) "service PrivateTmp")
        (check (svc.serviceConfig.ProtectSystem == "strict") "service ProtectSystem")
        (check (svc.serviceConfig.ProtectHome == true) "service ProtectHome")
        (check
          (svc.serviceConfig.ReadWritePaths == [ captureRoot "/var/lib/state/github-webhook" ])
          "service write paths")
        (check
          (svc.unitConfig.RequiresMountsFor == [ "/var/srv" "/var/lib/state" ])
          "service mount ordering")
        (check (svc.environment.GITHUB_MIRROR_SPOOL == spoolDir) "service spool env")
        (check (svc.environment.GITHUB_MIRROR_ROOT == mirrorRoot) "service mirror root env")
        (check (svc.environment.GITHUB_MIRROR_OWNER == captureCfg.owner) "service owner env")
        (check (svc.environment.GITHUB_MIRROR_LOCK == lockFile) "service lock env")
        (check (path.wantedBy == [ "paths.target" ]) "path unit not installed")
        (check (path.pathConfig.PathChanged == spoolDir) "path unit PathChanged")
        (check (path.pathConfig.DirectoryNotEmpty == spoolDir) "path unit DirectoryNotEmpty")
        (check (path.pathConfig.Unit == "github-mirror-sync.service") "path unit Unit")
        (check (timer.wantedBy == [ "timers.target" ]) "retry timer not installed")
        (check (timer.timerConfig.OnUnitInactiveSec == "60s") "retry timer interval")
        (check (timer.timerConfig.Unit == "github-mirror-sync.service") "retry timer unit")
        (check
          (lib.hasInfix "/bin/flock --exclusive ${lockFile} " captureSvc.serviceConfig.ExecStart)
          "github-capture lock wrapper")
        (check (captureTimer.timerConfig.OnCalendar == "Sat *-*-* 21:00:00") "weekly capture schedule changed")
        (check captureTimer.timerConfig.Persistent "weekly capture timer must be persistent")
        (check (guestCfg.systemd.services.github-webhook.environment.GITHUB_WEBHOOK_SPOOL == spoolDir)
          "webhook receiver spool env")
        (check
          (lib.elem "d /var/lib/state/github-webhook 2770 1000 smores -" hostCfg.systemd.tmpfiles.rules)
          "webhook spool parent tmpfiles rule")
        (check
          (lib.elem "d ${spoolDir} 2770 1000 smores -" hostCfg.systemd.tmpfiles.rules)
          "webhook trigger tmpfiles rule")
        (check (builtins.filter (a: !a.assertion) hostCfg.assertions == [ ]) "host assertions")
      ];
      failed = builtins.filter (c: !c.ok) namedChecks;
    in
    {
      packages.github-mirror-sync = package;
      checks.github-mirror-sync-package = package;
      checks.service-github-mirror-sync =
        if failed == [ ] then
          pkgs.writeText "check-service-github-mirror-sync" "ok\n"
        else
          throw "service-github-mirror-sync check failed: ${lib.concatMapStringsSep "; " (c: c.msg) failed}";
    };
}
