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
# ReadWritePaths, keeping /srv/books read-only inside the service.
#
# guests.calibre.hostModule owns the host wiring: the state directory in
# homelab.storage.stateDirs, the books backup job covering /raw/books and
# /state/calibre, CWA's outbound access in homelab.guestNetwork.egress for
# metadata providers, cover downloads and release checks, the Tailscale Serve
# route, and the runner install ordering.
{ inputs, lib, ... }:
let
  address = "10.0.0.7";
  port = 8083;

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

      # cwa password takes the password as a command-line argument, so update
      # app.db directly while the web service is stopped instead. Re-applied on
      # every start so SOPS/1Password stays the source of truth.
      adminPasswordSync = pkgs.writeScriptBin "calibre-admin-password-sync" ''
        #!${pkgs.python3.withPackages (ps: [ ps.werkzeug ])}/bin/python3
        import os
        import sqlite3
        import sys

        from werkzeug.security import check_password_hash, generate_password_hash

        def main() -> int:
            config_dir = os.environ["CWA_CONFIG_DIR"]
            credentials_dir = os.environ["CREDENTIALS_DIRECTORY"]
            with open(
                os.path.join(credentials_dir, "CALIBRE_ADMIN_PASSWORD"), encoding="utf-8"
            ) as f:
                password = f.read().rstrip("\r\n")
            if not password:
                print("calibre-admin-password: credential is empty", file=sys.stderr)
                return 1

            db_path = os.path.join(config_dir, "app.db")
            with sqlite3.connect(db_path) as db:
                row = db.execute(
                    "SELECT password FROM user WHERE lower(name) = 'admin'"
                ).fetchone()
                if row is None:
                    print("calibre-admin-password: admin user not found", file=sys.stderr)
                    return 1
                current = row[0] or ""
                try:
                    matches = check_password_hash(current, password)
                except ValueError:
                    matches = False
                if matches:
                    return 0
                db.execute(
                    "UPDATE user SET password = ? WHERE lower(name) = 'admin'",
                    (generate_password_hash(password),),
                )
            return 0

        if __name__ == "__main__":
            raise SystemExit(main())
      '';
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
          # cwa init creates app.db on first boot before the password sync runs.
          ExecStartPre = [
            "${cwa}/bin/cwa init"
            "${adminPasswordSync}/bin/calibre-admin-password-sync"
          ];
          ExecStart = "${cwa}/bin/cwa run";
          ImportCredential = [ "CALIBRE_ADMIN_PASSWORD" ];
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

  hostModule = {
    homelab.storage.stateDirs = [
      {
        path = stateDir;
        mode = "0750";
        user = "1000";
        group = "1000";
      }
    ];
    homelab.backups.jobs.books = {
      sources = [ "/raw/books" "/state/calibre" ];
    };
    homelab.guestNetwork.egress = [ "calibre" ];
    systemd.services."microvm@calibre".wants = [ "install-microvm-calibre.service" ];
  };
in
{
  guests.calibre = {
    inherit address port hostModule;
    mem = 1024;
    module = guestModule;
    credentials.admin-password = {
      credential = "CALIBRE_ADMIN_PASSWORD";
      sopsFile = ../../secrets/smortress/calibre.yaml;
      key = "calibre-admin-password";
      format = "yaml";
    };
  };

  homelab.estate = {
    hosts.calibre = {
      guest = "calibre";
    };
    tailscale.services.calibre = {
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
      package = pkgs.callPackage ../../packages/calibre-web-automated/package.nix { };
      guestCfg = inputs.self.nixosConfigurations.calibre.config;
      svc = guestCfg.systemd.services.calibre;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      edgeCfg = inputs.self.nixosConfigurations.smoresnet.config;
      calibreIface = (builtins.head guestCfg.microvm.interfaces).id;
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
          ok = guestCfg.microvm.mem == 1024;
          msg = "guest memory";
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
          ok = svc.serviceConfig.ImportCredential == [ "CALIBRE_ADMIN_PASSWORD" ];
          msg = "service ImportCredential";
        }
        {
          ok =
            builtins.length svc.serviceConfig.ExecStartPre == 2
            && lib.hasSuffix "/bin/cwa init" (builtins.elemAt svc.serviceConfig.ExecStartPre 0)
            && lib.hasSuffix "/bin/calibre-admin-password-sync" (
              builtins.elemAt svc.serviceConfig.ExecStartPre 1
            );
          msg = "service ExecStartPre";
        }
        {
          ok =
            (builtins.getAttr "credentialFiles" guestCfg.microvm).CALIBRE_ADMIN_PASSWORD
            == "/run/secrets/calibre-admin-password";
          msg = "guest admin password credential";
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
          ok = builtins.elem "install-microvm-calibre.service" hostCfg.systemd.services."microvm@calibre".wants;
          msg = "host calibre runner install ordering";
        }
        {
          ok =
            hostCfg.sops.secrets."calibre-admin-password".owner == "microvm"
            && hostCfg.sops.secrets."calibre-admin-password".key == "calibre-admin-password"
            && hostCfg.sops.secrets."calibre-admin-password".format == "yaml"
            && hostCfg.sops.secrets."calibre-admin-password".mode == "0400"
            && hostCfg.sops.secrets."calibre-admin-password".restartUnits == [
              "microvm@calibre.service"
            ];
          msg = "host calibre admin password SOPS secret";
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
          ok = lib.hasInfix
            ''iifname "${calibreIface}" ip saddr 10.0.0.7 ip daddr != 10.0.0.0/24 accept''
            hostCfg.networking.firewall.extraForwardRules;
          msg = "host derived egress rule";
        }
        {
          ok =
            hostCfg.networking.nftables.tables ? homelab_guest_network
            && lib.hasInfix
              "10.0.0.7"
              hostCfg.networking.nftables.tables.homelab_guest_network.content
            && lib.hasInfix
              "ip daddr != 10.0.0.0/24 masquerade"
              hostCfg.networking.nftables.tables.homelab_guest_network.content;
          msg = "host derived guest NAT source";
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
