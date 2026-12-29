# Calibre-Web Automated (CWA) guest.
#
# Data layout:
#   Host path                    Guest mount point
#   ---------------------------  ----------------------------------------------
#   /var/srv/books               /srv/books (CWA originals, read-only)
#   /var/lib/state/calibre       /var/lib/state/calibre (sibling library,
#                                ingest, config, state, cache and tmp dirs)
#
# /var/srv/books is the existing plain <Author>/<Title>/<files> books tree and
# the old agent/raw-data view, not a Calibre library. CWA treats it as its
# originals folder: it imports copies into /var/lib/state/calibre/library and
# never changes the files in /srv/books. Upstream requires originals, library,
# ingest and config to stay separate and never nested, so library, ingest,
# config, state, cache and tmp are all siblings under the state share. On first
# start CWA asks the admin whether to import the existing books from a
# non-empty originals folder, so migration is a one-time UI confirmation.
#
# The service runs with ProtectSystem=strict and only the state share in
# ReadWritePaths, keeping /srv/books read-only inside the service; backups
# cover both /raw/books and /state/calibre.
#
# CWA needs outbound internet access for metadata providers, cover downloads
# and release checks, so server.nix lists "calibre" in egressGuests.
{ inputs, lib, ... }:
let
  address = "10.0.0.7";
  port = 8083;
  domain = "calibre.sammohr.dev";

  stateDir = "/var/lib/state/calibre";
  originalsDir = "/srv/books";
  libraryDir = "${stateDir}/library";
  ingestDir = "${stateDir}/ingest";
  configDir = "${stateDir}/config";
  cwaStateDir = "${stateDir}/state";
  cacheDir = "${stateDir}/cache";
  tmpDir = "${stateDir}/tmp";
  runtimeDir = "/run/calibre-web-automated";

  guestModule =
    { pkgs, ... }:
    let
      cwa = pkgs.callPackage ../../packages/calibre-web-automated/package.nix { };
    in
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "books";
          source = "/var/srv/books";
          mountPoint = originalsDir;
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "state";
          source = stateDir;
          mountPoint = stateDir;
        }
      ];

      users.groups.calibre.gid = 1000;
      users.users.calibre = {
        isSystemUser = true;
        group = "calibre";
        uid = 1000;
        home = stateDir;
      };

      systemd.tmpfiles.rules = [
        "d ${stateDir} 0750 calibre calibre -"
        "d ${libraryDir} 0750 calibre calibre -"
        "d ${ingestDir} 0750 calibre calibre -"
        "d ${configDir} 0750 calibre calibre -"
        "d ${cwaStateDir} 0750 calibre calibre -"
        "d ${cacheDir} 0750 calibre calibre -"
        "d ${tmpDir} 0750 calibre calibre -"
      ];

      systemd.services.calibre = {
        description = "Calibre-Web Automated";
        documentation = [ "https://github.com/crocodilestick/Calibre-Web-Automated" ];
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        unitConfig.RequiresMountsFor = [
          originalsDir
          stateDir
        ];
        environment = {
          TZ = "UTC";
          HOME = stateDir;
          CWA_DATA_DIR = stateDir;
          CWA_ORIGINALS_DIR = originalsDir;
          CWA_LIBRARY_DIR = libraryDir;
          CWA_INGEST_DIR = ingestDir;
          CWA_CONFIG_DIR = configDir;
          CWA_STATE_DIR = cwaStateDir;
          CWA_TMP_DIR = tmpDir;
          CWA_RUNTIME_DIR = runtimeDir;
          CACHE_DIR = cacheDir;
          CWA_PORT_OVERRIDE = toString port;
        };
        serviceConfig = {
          Type = "simple";
          User = "calibre";
          Group = "calibre";
          WorkingDirectory = stateDir;
          ExecStart = "${cwa}/bin/cwa run";
          TimeoutStopSec = 30;
          KillMode = "mixed";
          Restart = "on-failure";
          RestartSec = "5s";
          UMask = "0027";
          RuntimeDirectory = "calibre-web-automated";
          RuntimeDirectoryMode = "0750";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          ReadWritePaths = [ stateDir ];
        };
      };
    };
in
{
  guests.calibre = {
    inherit address port domain;
    module = guestModule;
  };

  perSystem = { pkgs, ... }:
    let
      package = pkgs.callPackage ../../packages/calibre-web-automated/package.nix { };
      guestCfg = inputs.self.nixosConfigurations.calibre.config;
      svc = guestCfg.systemd.services.calibre;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      edgeCfg = inputs.self.nixosConfigurations.smoresnet.config;
      shares = map (s: {
        inherit (s) proto tag source mountPoint;
        readOnly = s.readOnly or false;
      }) guestCfg.microvm.shares;
      expectedShares = [
        {
          proto = "virtiofs";
          tag = "books";
          source = "/var/srv/books";
          mountPoint = "/srv/books";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/calibre";
          mountPoint = "/var/lib/state/calibre";
          readOnly = false;
        }
      ];
      cwaStateDirs = [
        svc.environment.CWA_LIBRARY_DIR
        svc.environment.CWA_INGEST_DIR
        svc.environment.CWA_CONFIG_DIR
        svc.environment.CWA_STATE_DIR
        svc.environment.CWA_TMP_DIR
        svc.environment.CACHE_DIR
      ];
      isStateSibling =
        path:
        let
          rel = lib.removePrefix "/var/lib/state/calibre/" path;
        in
        lib.hasPrefix "/var/lib/state/calibre/" path && rel != "" && !(lib.hasInfix "/" rel);
      failed = builtins.filter (c: !c.ok) [
        {
          ok = package.version == "5.0.0";
          msg = "package version is not 5.0.0";
        }
        {
          ok = package.meta.mainProgram == "cwa";
          msg = "package mainProgram is not cwa";
        }
        {
          ok = guestCfg.users.users.calibre.uid == 1000 && guestCfg.users.users.calibre.isSystemUser;
          msg = "calibre user uid/systemUser";
        }
        {
          ok = guestCfg.users.users.calibre.group == "calibre";
          msg = "calibre user group";
        }
        {
          ok = guestCfg.users.groups.calibre.gid == 1000;
          msg = "calibre group gid";
        }
        {
          ok = shares == expectedShares;
          msg = "virtiofs shares";
        }
        {
          ok = svc.environment.CWA_PORT_OVERRIDE == "8083";
          msg = "CWA_PORT_OVERRIDE";
        }
        {
          ok = svc.environment.CWA_ORIGINALS_DIR == "/srv/books";
          msg = "CWA_ORIGINALS_DIR";
        }
        {
          ok = svc.environment.CWA_LIBRARY_DIR == "/var/lib/state/calibre/library";
          msg = "CWA_LIBRARY_DIR";
        }
        {
          ok = svc.environment.CWA_INGEST_DIR == "/var/lib/state/calibre/ingest";
          msg = "CWA_INGEST_DIR";
        }
        {
          ok = svc.environment.CWA_CONFIG_DIR == "/var/lib/state/calibre/config";
          msg = "CWA_CONFIG_DIR";
        }
        {
          ok = svc.environment.CWA_STATE_DIR == "/var/lib/state/calibre/state";
          msg = "CWA_STATE_DIR";
        }
        {
          ok = svc.environment.CWA_TMP_DIR == "/var/lib/state/calibre/tmp";
          msg = "CWA_TMP_DIR";
        }
        {
          ok = svc.environment.CACHE_DIR == "/var/lib/state/calibre/cache";
          msg = "CACHE_DIR";
        }
        {
          ok = svc.environment.CWA_RUNTIME_DIR == "/run/calibre-web-automated";
          msg = "CWA_RUNTIME_DIR";
        }
        {
          ok = svc.serviceConfig.User == "calibre" && svc.serviceConfig.Group == "calibre";
          msg = "service user/group";
        }
        {
          ok = lib.hasSuffix "/bin/cwa run" svc.serviceConfig.ExecStart;
          msg = "service ExecStart";
        }
        {
          ok = svc.serviceConfig.WorkingDirectory == "/var/lib/state/calibre";
          msg = "service WorkingDirectory";
        }
        {
          ok = svc.serviceConfig.RuntimeDirectory == "calibre-web-automated";
          msg = "service RuntimeDirectory";
        }
        {
          ok = svc.serviceConfig.ProtectSystem == "strict";
          msg = "service ProtectSystem";
        }
        {
          ok = svc.serviceConfig.ReadWritePaths == [ "/var/lib/state/calibre" ];
          msg = "service ReadWritePaths";
        }
        {
          ok = !(builtins.elem "/srv/books" svc.serviceConfig.ReadWritePaths);
          msg = "service must not write to /srv/books";
        }
        {
          ok = svc.unitConfig.RequiresMountsFor == [ "/srv/books" "/var/lib/state/calibre" ];
          msg = "service RequiresMountsFor";
        }
        {
          ok = lib.all (rule: builtins.elem rule guestCfg.systemd.tmpfiles.rules) [
            "d /var/lib/state/calibre 0750 calibre calibre -"
            "d /var/lib/state/calibre/library 0750 calibre calibre -"
            "d /var/lib/state/calibre/ingest 0750 calibre calibre -"
            "d /var/lib/state/calibre/config 0750 calibre calibre -"
            "d /var/lib/state/calibre/state 0750 calibre calibre -"
            "d /var/lib/state/calibre/cache 0750 calibre calibre -"
            "d /var/lib/state/calibre/tmp 0750 calibre calibre -"
          ];
          msg = "guest tmpfiles rules";
        }
        {
          ok = !(builtins.elem "d /srv/books/ingest 0750 calibre calibre -" guestCfg.systemd.tmpfiles.rules);
          msg = "guest must not create /srv/books/ingest";
        }
        {
          ok = lib.all isStateSibling cwaStateDirs;
          msg = "CWA state directories must be siblings";
        }
        {
          ok =
            !(lib.hasPrefix "/var/lib/state/calibre" svc.environment.CWA_ORIGINALS_DIR)
            && !(lib.hasPrefix "/srv/books" svc.environment.CWA_LIBRARY_DIR)
            && !(lib.hasPrefix "/srv/books" svc.environment.CWA_INGEST_DIR)
            && !(lib.hasPrefix "/srv/books" svc.environment.CWA_CONFIG_DIR);
          msg = "CWA originals and writable directories must not overlap";
        }
        {
          ok = guestCfg.networking.hostName == "calibre";
          msg = "guest hostname";
        }
        {
          ok = builtins.elem 8083 guestCfg.networking.firewall.allowedTCPPorts;
          msg = "guest firewall port";
        }
        {
          ok = builtins.filter (a: !a.assertion) guestCfg.assertions == [ ];
          msg = "guest assertions";
        }
        {
          ok = builtins.isString guestCfg.system.build.toplevel.drvPath;
          msg = "guest toplevel evaluation";
        }
        {
          ok = builtins.elem "d /var/lib/state/calibre 0750 1000 1000 -" hostCfg.systemd.tmpfiles.rules;
          msg = "host storage tmpfiles rule";
        }
        {
          ok = hostCfg.services.restic.backups.books-r2.paths == [ "/raw/books" "/state/calibre" ];
          msg = "books backup sources";
        }
        {
          ok = lib.any (
            r: r.service == "svc:calibre" && r.target == "http://10.0.0.7:8083"
          ) hostCfg.homelab.tailscaleServe.routes;
          msg = "Tailscale Serve route";
        }
        {
          ok = edgeCfg.homelab.edge.caddy.guestUpstreams."calibre.sammohr.dev" == "https://calibre.stonecat-jazz.ts.net";
          msg = "edge Caddy upstream";
        }
        {
          ok = edgeCfg.services.caddy.virtualHosts ? "calibre.sammohr.dev";
          msg = "edge Caddy virtual host";
        }
      ];
    in
    {
      packages.calibre-web-automated = package;
      checks.calibre-web-automated = package;
      checks.service-calibre =
        if failed != [ ] then
          throw "service-calibre check failed: ${(builtins.head failed).msg}"
        else
          pkgs.runCommand "check-service-calibre" { } "printf 'ok\\n' > $out";
    };
}
