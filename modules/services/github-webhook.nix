# GitHub-only push webhook receiver guest.
#
# The public edge proxies github-webhook.sammohr.dev to the guest through its
# Tailscale Service route. The receiver verifies GitHub's HMAC signature,
# accepts only push events for smores56 repositories, and writes narrow trigger
# records into the host-shared spool. It never gets the GitHub PAT or access to
# /srv/github; the host mirror job consumes the spool with the PAT.
{ config, inputs, lib, ... }:
let
  address = "10.0.0.8";
  port = 18021;
  spoolDir = "/var/lib/state/github-webhook";
  triggerDir = "${spoolDir}/triggers";
  serviceUser = "github-webhook";
  serviceUid = 1000;
  # The host smortress's smores user/group is 1001:1001. The receiver's
  # primary group is 1001 so files it creates in the setgid spool are readable
  # and removable by the host smores mirror job.
  serviceGid = 1001;

  packageFor = pkgs: pkgs.callPackage ../../packages/github-webhook/package.nix { };

  guestModule =
    { pkgs, ... }:
    let
      package = packageFor pkgs;
    in
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "spool";
          source = spoolDir;
          mountPoint = spoolDir;
        }
      ];

      systemd.tmpfiles.rules = [
        "d ${spoolDir} 2770 ${toString serviceUid} ${toString serviceGid} -"
        "d ${triggerDir} 2770 ${toString serviceUid} ${toString serviceGid} -"
      ];

      systemd.services.github-webhook = {
        description = "GitHub push webhook receiver";
        documentation = [ "https://github.com/smores56/homelab-nix" ];
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        unitConfig.RequiresMountsFor = [ spoolDir ];
        environment = {
          GITHUB_WEBHOOK_SPOOL = triggerDir;
          GITHUB_WEBHOOK_LISTEN = "0.0.0.0";
          GITHUB_WEBHOOK_PORT = toString port;
          HOME = "/tmp";
        };
        serviceConfig = {
          Type = "simple";
          User = serviceUser;
          Group = serviceUser;
          ExecStart = lib.getExe package;
          ImportCredential = [ "GITHUB_WEBHOOK_SECRET" ];
          Restart = "on-failure";
          RestartSec = "5s";
          UMask = "0027";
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
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          SystemCallArchitectures = "native";
          CapabilityBoundingSet = "";
          AmbientCapabilities = "";
          ReadWritePaths = [ spoolDir ];
        };
      };
    };

  hostModule = {
    homelab.storage.stateDirs = [
      {
        path = spoolDir;
        mode = "2770";
        user = toString serviceUid;
        group = "smores";
      }
      {
        path = triggerDir;
        mode = "2770";
        user = toString serviceUid;
        group = "smores";
      }
    ];
  };
in
{
  guests.github-webhook = {
    inherit address port hostModule;
    uid = serviceUid;
    gid = serviceGid;
    module = guestModule;
    credentials.webhook-secret = {
      credential = "GITHUB_WEBHOOK_SECRET";
      sopsFile = ../../secrets/smortress/github-webhook.yaml;
      key = "webhook-secret";
      format = "yaml";
    };
  };

  homelab.estate = {
    hosts.github-webhook = {
      guest = "github-webhook";
    };
    tailscale.services.github_webhook = {
      host = "smortress";
      routes = [
        {
          target = "http://${address}:${toString port}";
        }
      ];
    };
  };

  perSystem = { pkgs, ... }:
    let
      package = packageFor pkgs;
      guestCfg = inputs.self.nixosConfigurations.github-webhook.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      edgeCfg = inputs.self.nixosConfigurations.smoresnet.config;
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      svc = guestCfg.systemd.services.github-webhook;
      hostSecret = hostCfg.sops.secrets."github-webhook-webhook-secret" or null;
      hostSecretOk =
        hostSecret != null
        && hostSecret.key == "webhook-secret"
        && hostSecret.format == "yaml"
        && hostSecret.owner == "microvm"
        && hostSecret.mode == "0400"
        && hostSecret.restartUnits == [ "microvm@github-webhook.service" ]
        && lib.hasSuffix "secrets/smortress/github-webhook.yaml" (toString hostSecret.sopsFile);
      edgeDomain =
        edgeCfg.services.caddy.virtualHosts.${"github-webhook.${config.homelab.estate.domain}"}
          or null;
      edgeVhostOk =
        edgeDomain != null
        && lib.hasInfix "reverse_proxy https://github-webhook.stonecat-jazz.ts.net" edgeDomain.extraConfig
        && lib.hasInfix "header_up Host {host}" edgeDomain.extraConfig;
      expectedShare = {
        proto = "virtiofs";
        tag = "spool";
        source = spoolDir;
        mountPoint = spoolDir;
        readOnly = false;
      };
      hasServeRoute = lib.any (
        route: route.service == "svc:github-webhook" && route.target == "http://${address}:${toString port}"
      ) hostCfg.homelab.tailscaleServe.routes;
      check = ok: msg: { inherit ok msg; };
      namedChecks = [
        (check (guestCfg.networking.hostName == "github-webhook") "guest hostname")
        (check (guestCfg.microvm.interfaces != [ ]) "guest interface")
        (check (guestCfg.networking.firewall.allowedTCPPorts == [ port ]) "guest firewall port")
        (check (guestCfg.users.users.${serviceUser}.uid == serviceUid) "guest service uid")
        (check (guestCfg.users.groups.${serviceUser}.gid == serviceGid) "guest service gid")
        (check
          (map (s: { inherit (s) proto tag source mountPoint; readOnly = s.readOnly or false; }) guestCfg.microvm.shares
            == [ expectedShare ])
          "guest spool share")
        (check (svc.serviceConfig.User == serviceUser && svc.serviceConfig.Group == serviceUser) "service user/group")
        (check (svc.serviceConfig.ImportCredential == [ "GITHUB_WEBHOOK_SECRET" ]) "service ImportCredential")
        (check (!(svc.serviceConfig ? LoadCredential)) "service LoadCredential")
        (check (svc.serviceConfig.ReadWritePaths == [ spoolDir ]) "service ReadWritePaths")
        (check (!(lib.hasInfix "/srv/github" spoolDir)) "spool must not be under /srv/github")
        (check (svc.serviceConfig.ProtectSystem == "strict") "service ProtectSystem")
        (check (svc.serviceConfig.NoNewPrivileges == true) "service NoNewPrivileges")
        (check (svc.unitConfig.RequiresMountsFor == [ spoolDir ]) "service RequiresMountsFor")
        (check (svc.environment.GITHUB_WEBHOOK_SPOOL == triggerDir) "service spool env")
        (check (svc.environment.GITHUB_WEBHOOK_PORT == toString port) "service port env")
        (check (credentialFiles ? GITHUB_WEBHOOK_SECRET) "guest webhook credential")
        (check
          (builtins.attrNames credentialFiles == [ "GITHUB_WEBHOOK_SECRET" ])
          "guest has unexpected credentials")
        (check
          (credentialFiles ? GITHUB_WEBHOOK_SECRET
            && credentialFiles.GITHUB_WEBHOOK_SECRET == "/run/secrets/github-webhook-webhook-secret")
          "guest credential path")
        (check (builtins.filter (a: !a.assertion) guestCfg.assertions == [ ]) "guest assertions")
        (check (hostCfg.users.groups.smores.gid == serviceGid) "host smores gid matches receiver gid")
        (check
          (lib.elem "d ${spoolDir} 2770 ${toString serviceUid} smores -" hostCfg.systemd.tmpfiles.rules)
          "host spool tmpfiles rule")
        (check
          (lib.elem "d ${triggerDir} 2770 ${toString serviceUid} smores -" hostCfg.systemd.tmpfiles.rules)
          "host trigger tmpfiles rule")
        (check hasServeRoute "host Tailscale Serve route")
        (check hostSecretOk "host secret contract")
        (check edgeVhostOk "edge Caddy virtual host")
        (check (builtins.filter (a: !a.assertion) hostCfg.assertions == [ ]) "host assertions")
      ];
      failed = builtins.filter (c: !c.ok) namedChecks;
    in
    {
      packages.github-webhook = package;
      checks.github-webhook-package = package;
      checks.service-github-webhook =
        if failed == [ ] then
          pkgs.writeText "check-service-github-webhook" "ok\n"
        else
          throw "service-github-webhook check failed: ${lib.concatMapStringsSep "; " (c: c.msg) failed}";
    };
}
