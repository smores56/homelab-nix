# Consume accepted GitHub push triggers on smortress and update the existing
# bare mirrors under the capture root. This host job owns the PAT credential
# and shares a write lock with the weekly github-capture service; the webhook
# guest never sees /var/srv/github.
{ inputs, lib, ... }:
let
  spoolDir = "/var/lib/state/github-webhook/triggers";

  packageFor = pkgs: pkgs.callPackage ../../packages/github-mirror-sync/package.nix { };
  aclRepairPackage = pkgs: pkgs.callPackage ../../packages/github-mirror-acl/package.nix { };

  serviceHardening = {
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
  };
in
{
  flake.modules.nixos.github-mirror-sync =
    { config, lib, pkgs, ... }:
    let
      captureCfg = config.homelab.githubCapture;
      lockFile = "${captureCfg.root}/.mirror-write.lock";
      mirrorRoot = "${captureCfg.root}/github/repositories";
      aclRepair = aclRepairPackage pkgs;
      aclMarker = "${captureCfg.root}/.github-acl-repair.marker";
      daemonUser = "github-mirror";
    in
    {
      users.groups.github-mirror = { };
      users.users.github-mirror = {
        isSystemUser = true;
        group = "github-mirror";
        description = "Read-only GitHub mirror daemon";
        home = "/var/empty";
      };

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
          GITHUB_MIRROR_ACL_REPAIR = "${aclRepair}/bin/github-mirror-acl-repair";
          GITHUB_MIRROR_ACL_TARGET = captureCfg.root;
          GITHUB_MIRROR_ACL_MARKER = aclMarker;
          GITHUB_MIRROR_ACL_EXTRA_USER = daemonUser;
          HOME = "/tmp";
        };
        serviceConfig = serviceHardening // {
          Type = "oneshot";
          User = captureCfg.user;
          Group = captureCfg.group;
          ExecStart = lib.getExe (packageFor pkgs);
          LoadCredential = [ "github-token:${captureCfg.secretFile}" ];
          TimeoutStartSec = 3600;
          InaccessiblePaths = [
            "-/var/home/smores"
            "-/run/secrets"
            "-/run/keys"
            "-/run/credentials/github-capture.service"
          ];
          ReadWritePaths = [
            captureCfg.root
            "/var/lib/state/github-webhook"
          ];
        };
      };

      systemd.services.github-mirror-daemon = {
        description = "Serve the GitHub bare mirrors read-only to tailnet clients";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "local-fs.target"
          "github-acl-repair.service"
        ];
        unitConfig.RequiresMountsFor = [ "/var/srv" ];
        environment.HOME = "/tmp";
        serviceConfig = serviceHardening // {
          Type = "simple";
          User = daemonUser;
          Group = daemonUser;
          ExecStart = "${lib.getExe pkgs.git} daemon --reuseaddr --export-all --enable=upload-pack --disable=receive-pack --max-connections=64 --timeout=30 --listen=127.0.0.1 --port=9418 --base-path=${mirrorRoot} ${mirrorRoot}";
          Restart = "on-failure";
          RestartSec = "5s";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
          ];
          ReadOnlyPaths = [ captureCfg.root ];
          InaccessiblePaths = [
            "/var/home/smores"
            "/run/credentials"
            "/run/secrets"
            "-/run/keys"
          ];
          ProtectProc = "invisible";
          ProcSubset = "pid";
          CapabilityBoundingSet = "";
          PrivateDevices = true;
          RestrictNamespaces = true;
          IPAddressAllow = "localhost";
          IPAddressDeny = "any";
          LimitNOFILE = 4096;
          TasksMax = 256;
          MemoryMax = "2G";
        };
      };

      systemd.services.github-acl-repair = {
        description = "Repair read-only ACLs on the GitHub mirror tree";
        wantedBy = [ "multi-user.target" ];
        after = [ "local-fs.target" ];
        unitConfig.RequiresMountsFor = [ "/var/srv" ];
        serviceConfig = serviceHardening // {
          Type = "oneshot";
          User = captureCfg.user;
          Group = captureCfg.group;
          ExecStart = "${pkgs.util-linux}/bin/flock --exclusive --timeout 30 --conflict-exit-code 75 ${lockFile} ${aclRepair}/bin/github-mirror-acl-repair ${captureCfg.root} ${aclMarker} ${daemonUser}";
          TimeoutStartSec = 600;
          ReadWritePaths = [ captureCfg.root ];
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

  homelab.estate.tailscale.services.github_mirror = {
    host = "smortress";
    routes = [
      {
        protocol = "tcp";
        port = 9418;
        target = "tcp://127.0.0.1:9418";
      }
    ];
  };

  perSystem = { pkgs, ... }:
    let
      package = packageFor pkgs;
      aclRepair = aclRepairPackage pkgs;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      guestCfg = inputs.self.nixosConfigurations.github-webhook.config;
      svc = hostCfg.systemd.services.github-mirror-sync;
      daemon = hostCfg.systemd.services.github-mirror-daemon;
      aclSvc = hostCfg.systemd.services.github-acl-repair;
      path = hostCfg.systemd.paths.github-mirror-sync;
      timer = hostCfg.systemd.timers.github-mirror-sync;
      captureCfg = hostCfg.homelab.githubCapture;
      captureSvc = hostCfg.systemd.services.github-capture;
      captureTimer = hostCfg.systemd.timers.github-capture;
      captureRoot = captureCfg.root;
      lockFile = "${captureRoot}/.mirror-write.lock";
      mirrorRoot = "${captureRoot}/github/repositories";
      aclMarker = "${captureRoot}/.github-acl-repair.marker";
      daemonUser = "github-mirror";
      mirrorRoute = route:
        route.service == "svc:github-mirror"
        && route.protocol == "tcp"
        && route.port == 9418
        && route.target == "tcp://127.0.0.1:9418";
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
        (check (lib.elem "-/var/home/smores" svc.serviceConfig.InaccessiblePaths) "service home isolation")
        (check
          (svc.unitConfig.RequiresMountsFor == [ "/var/srv" "/var/lib/state" ])
          "service mount ordering")
        (check (svc.environment.GITHUB_MIRROR_SPOOL == spoolDir) "service spool env")
        (check (svc.environment.GITHUB_MIRROR_ROOT == mirrorRoot) "service mirror root env")
        (check (svc.environment.GITHUB_MIRROR_OWNER == captureCfg.owner) "service owner env")
        (check (svc.environment.GITHUB_MIRROR_LOCK == lockFile) "service lock env")
        (check (svc.environment.GITHUB_MIRROR_ACL_REPAIR == "${aclRepair}/bin/github-mirror-acl-repair")
          "service ACL repair env")
        (check (svc.environment.GITHUB_MIRROR_ACL_TARGET == captureRoot) "service ACL target env")
        (check (svc.environment.GITHUB_MIRROR_ACL_MARKER == aclMarker) "service ACL marker env")
        (check (svc.environment.GITHUB_MIRROR_ACL_EXTRA_USER == daemonUser) "service ACL extra user env")
        (check
          (hostCfg.users.users ? github-mirror
            && hostCfg.users.users.github-mirror.isSystemUser
            && hostCfg.users.users.github-mirror.group == daemonUser
            && hostCfg.users.groups ? github-mirror)
          "mirror daemon service user/group")
        (check (daemon.serviceConfig.User == daemonUser && daemon.serviceConfig.Group == daemonUser)
          "mirror daemon user/group")
        (check
          (lib.hasInfix "--enable=upload-pack" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--disable=receive-pack" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--export-all" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--max-connections=64" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--timeout=30" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--listen=127.0.0.1" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--port=9418" daemon.serviceConfig.ExecStart
            && lib.hasInfix "--base-path=${mirrorRoot}" daemon.serviceConfig.ExecStart)
          "mirror daemon flags")
        (check (daemon.serviceConfig.ReadOnlyPaths == [ captureRoot ]) "mirror daemon read-only path")
        (check
          (daemon.serviceConfig.InaccessiblePaths == [
            "/var/home/smores"
            "/run/credentials"
            "/run/secrets"
            "-/run/keys"
          ])
          "mirror daemon inaccessible paths")
        (check
          (daemon.serviceConfig.IPAddressAllow == "localhost"
            && daemon.serviceConfig.IPAddressDeny == "any"
            && daemon.serviceConfig.CapabilityBoundingSet == ""
            && daemon.serviceConfig.RestrictNamespaces == true)
          "mirror daemon network/capability hardening")
        (check (lib.any mirrorRoute hostCfg.homelab.tailscaleServe.routes) "mirror Tailscale Serve route")
        (check (aclSvc.serviceConfig.User == captureCfg.user && aclSvc.serviceConfig.Group == captureCfg.group)
          "ACL repair user/group")
        (check
          (lib.hasInfix "/bin/flock --exclusive --timeout 30 --conflict-exit-code 75 ${lockFile} "
            aclSvc.serviceConfig.ExecStart
            && lib.hasInfix "/bin/github-mirror-acl-repair" aclSvc.serviceConfig.ExecStart
            && lib.hasInfix "${captureRoot} ${aclMarker} ${daemonUser}" aclSvc.serviceConfig.ExecStart)
          "ACL repair command")
        (check (aclSvc.serviceConfig.TimeoutStartSec == 600) "ACL repair timeout")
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
