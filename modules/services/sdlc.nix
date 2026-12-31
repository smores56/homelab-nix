# Central beads estate state service.
#
# The sdlc microVM guest owns the Dolt SQL server and bd serve for the single
# estate database. State lives on the host under /var/lib/state/sdlc, mounted
# read-write only into this guest, and is backed up by restic. The HTTP API is
# exposed on the tailnet through svc:sdlc with a SOPS-managed bearer token.
{ inputs, lib, ... }:
let
  address = "10.0.0.9";
  port = 49380;
  endpoint = "sdlc.stonecat-jazz.ts.net";
  meshHost = "sdlc";
  stateDir = "/var/lib/state/sdlc";
  workspaceDir = "${stateDir}/workspace";
  doltDataDir = "${stateDir}/dolt";
  serviceUser = "sdlc";
  serviceUid = 1000;

  customTypes = "design,claim,idea";

  packageFor = pkgs: pkgs.callPackage ../../packages/beads/package.nix { };
  doltFor = pkgs: pkgs.callPackage ../../packages/dolt/package.nix { };

  doltArgs = [
    "sql-server"
    "--data-dir"
    doltDataDir
    "--host"
    "127.0.0.1"
    "--port"
    "3307"
  ];

  serveArgs = [
    "serve"
    "--addr"
    "0.0.0.0:${toString port}"
    "--allow-non-loopback"
    "--allowed-host"
    endpoint
    "--allowed-host"
    meshHost
  ];

  bootstrapScriptText =
    pkgs:
    ''
      set -eu
      export HOME=${stateDir}
      export BEADS_DIR=${workspaceDir}/.beads
      mkdir -p ${workspaceDir}
      for _ in $(seq 1 60); do
        if (exec 3<>/dev/tcp/127.0.0.1/3307) 2>/dev/null; then
          break
        fi
        sleep 1
      done
      (exec 3<>/dev/tcp/127.0.0.1/3307) 2>/dev/null
      cd ${workspaceDir}
      ${packageFor pkgs}/bin/bd init \
        --server \
        --server-host 127.0.0.1 \
        --server-port 3307 \
        --server-user root \
        --prefix sdlc \
        --database sdlc \
        --non-interactive \
        --skip-agents \
        --skip-hooks \
        --init-if-missing
      ${packageFor pkgs}/bin/bd config set events-journal true
      ${packageFor pkgs}/bin/bd config set types.custom "${customTypes}"
    '';

  bootstrapScript = pkgs: pkgs.writeShellScript "sdlc-beads-bootstrap" (bootstrapScriptText pkgs);

  serveScript =
    pkgs:
    pkgs.writeShellScript "sdlc-bd-serve" ''
      exec ${packageFor pkgs}/bin/bd ${lib.escapeShellArgs serveArgs} --auth-token-file "''${CREDENTIALS_DIRECTORY}/BEADS_AUTH_TOKEN"
    '';

  guestModule =
    { pkgs, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "state";
          source = stateDir;
          mountPoint = stateDir;
        }
      ];

      systemd.tmpfiles.rules = [
        "d ${stateDir} 0750 ${serviceUser} ${serviceUser} -"
        "d ${workspaceDir} 0750 ${serviceUser} ${serviceUser} -"
        "d ${doltDataDir} 0750 ${serviceUser} ${serviceUser} -"
      ];

      systemd.services.dolt-sdlc = {
        description = "Dolt SQL server for the sdlc estate beads database";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        unitConfig.RequiresMountsFor = [ stateDir ];
        environment = {
          HOME = stateDir;
        };
        serviceConfig = {
          Type = "simple";
          User = serviceUser;
          Group = serviceUser;
          WorkingDirectory = stateDir;
          ExecStart = lib.escapeShellArgs ([ "${doltFor pkgs}/bin/dolt" ] ++ doltArgs);
          StandardOutput = "journal+console";
          StandardError = "journal+console";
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
          ReadWritePaths = [ stateDir ];
        };
      };

      systemd.services.sdlc-beads-bootstrap = {
        description = "Initialize the estate beads workspace in the sdlc guest";
        wantedBy = [ "multi-user.target" ];
        after = [ "dolt-sdlc.service" ];
        requires = [ "dolt-sdlc.service" ];
        unitConfig.RequiresMountsFor = [ stateDir ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = serviceUser;
          Group = serviceUser;
          WorkingDirectory = workspaceDir;
          ExecStart = bootstrapScript pkgs;
          StandardOutput = "journal+console";
          StandardError = "journal+console";
          UMask = "0027";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ReadWritePaths = [ stateDir ];
        };
      };

      systemd.services.sdlc-bd-serve = {
        description = "Beads HTTP API for the sdlc estate graph";
        wantedBy = [ "multi-user.target" ];
        after = [
          "dolt-sdlc.service"
          "sdlc-beads-bootstrap.service"
        ];
        requires = [
          "dolt-sdlc.service"
          "sdlc-beads-bootstrap.service"
        ];
        unitConfig.RequiresMountsFor = [ stateDir ];
        environment = {
          HOME = stateDir;
          BEADS_DIR = "${workspaceDir}/.beads";
        };
        serviceConfig = {
          Type = "simple";
          User = serviceUser;
          Group = serviceUser;
          WorkingDirectory = workspaceDir;
          ImportCredential = [ "BEADS_AUTH_TOKEN" ];
          ExecStart = serveScript pkgs;
          StandardOutput = "journal+console";
          StandardError = "journal+console";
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
          ReadWritePaths = [ stateDir ];
        };
      };
    };

  hostModule = {
    homelab.storage.stateDirs = [
      {
        path = stateDir;
        mode = "0750";
        user = toString serviceUid;
        group = toString serviceUid;
      }
    ];
    homelab.backups.jobs.sdlc = {
      sources = [ "/state/sdlc" ];
    };
    homelab.tailscaleServe.routes = [
      {
        service = "svc:sdlc";
        target = "http://${address}:${toString port}";
      }
    ];
    systemd.services."microvm@sdlc".wants = [ "install-microvm-sdlc.service" ];
  };

  sdlcClientModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.sdlcClient;
    in
    {
      imports = [ inputs.sops-nix.nixosModules.sops ];

      options.homelab.sdlcClient = {
        sopsFile = lib.mkOption {
          type = lib.types.path;
          description = "Host SOPS file holding the beads-auth-token key.";
        };
      };

      config = {
        sops.secrets.beads-auth-token = {
          sopsFile = cfg.sopsFile;
          format = "yaml";
          owner = "smores";
          group = "smores";
          mode = "0400";
        };
      };
    };
in
{
  guests.sdlc = {
    inherit address port hostModule;
    uid = serviceUid;
    gid = serviceUid;
    mem = 1024;
    module = guestModule;
    credentials.auth-token = {
      credential = "BEADS_AUTH_TOKEN";
      sopsFile = ../../secrets/smortress/sdlc.yaml;
      key = "beads-auth-token";
      format = "yaml";
    };
  };

  flake.modules.nixos.sdlc-client = sdlcClientModule;

  perSystem =
    { pkgs, ... }:
    let
      beads = packageFor pkgs;
      dolt = doltFor pkgs;
      guestCfg = inputs.self.nixosConfigurations.sdlc.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      hostSecret = hostCfg.sops.secrets."sdlc-auth-token" or null;
      serveSvc = guestCfg.systemd.services.sdlc-bd-serve;
      doltSvc = guestCfg.systemd.services.dolt-sdlc;
      bootstrapSvc = guestCfg.systemd.services.sdlc-beads-bootstrap;
      expectedShare = {
        proto = "virtiofs";
        tag = "state";
        source = stateDir;
        mountPoint = stateDir;
        readOnly = false;
      };
      shares = map (s: {
        inherit (s) proto tag source mountPoint;
        readOnly = s.readOnly or false;
      }) guestCfg.microvm.shares;
      hostSecretOk =
        hostSecret != null
        && hostSecret.key == "beads-auth-token"
        && hostSecret.format == "yaml"
        && hostSecret.owner == "microvm"
        && hostSecret.mode == "0400"
        && hostSecret.restartUnits == [ "microvm@sdlc.service" ]
        && lib.hasSuffix "secrets/smortress/sdlc.yaml" (toString hostSecret.sopsFile);
      check = ok: msg: { inherit ok msg; };
      agentCodingCfg = inputs.self.nixosConfigurations.agent-coding.config;
      agentAssistantCfg = inputs.self.nixosConfigurations.agent-assistant.config;
      homeConfigs = inputs.self.homeConfigurations;
      hostConfigs = lib.genAttrs [ "smortress" "smorespro" "smoresnet" ] (
        name: inputs.self.nixosConfigurations.${name}.config
      );
      hostSecretChecks =
        name:
        let
          s = hostConfigs.${name}.sops.secrets.beads-auth-token or null;
        in
        [
          (check (s != null) "${name} beads-auth-token host secret")
          (check (
            s != null
            && s.key == "beads-auth-token"
            && s.format == "yaml"
            && s.owner == "smores"
            && s.group == "smores"
            && s.mode == "0400"
            && lib.hasSuffix "secrets/${name}/sdlc.yaml" (toString s.sopsFile)
          ) "${name} beads-auth-token host secret config")
        ];
      homeChecks =
        name:
        let
          hc = homeConfigs.${name}.config;
          httpTarget = hc.xdg.configFile."beads/estate/.beads/http_target.json".text or "";
          metadata = hc.xdg.configFile."beads/estate/.beads/metadata.json".text or "";
          tokenCommand = hc.home.sessionVariables.BEADS_HTTP_TOKEN_COMMAND or "";
        in
        [
          (check (lib.any (p: (p.pname or "") == "beads") hc.home.packages) "${name} HM beads package")
          (check (hc.home.sessionVariables.BEADS_DIR or null == "${hc.xdg.configHome}/beads/estate/.beads") "${name} HM BEADS_DIR")
          (check (lib.hasPrefix "${endpoint}=" tokenCommand) "${name} HM token command host")
          (check (lib.hasSuffix "/bin/beads-http-token" tokenCommand) "${name} HM token command helper")
          (check (lib.hasInfix "\"url\": \"https://${endpoint}\"" httpTarget) "${name} HM workspace endpoint")
          (check (lib.hasInfix "\"backend\": \"http\"" metadata) "${name} HM workspace backend")
          (check (hc.home.activation ? beadsWorkspacePermissions) "${name} HM workspace permissions")
        ];
      hostMeshChecks =
        name:
        let
          c = hostConfigs.${name};
          meshHas = from: to: ports:
            lib.any (m: m.from == from && m.to == to && m.ports == ports) c.homelab.guestNetwork.mesh;
        in
        [
          (check (meshHas "agent-coding" "sdlc" [ port ]) "${name} coding mesh to sdlc")
          (check (meshHas "agent-assistant" "sdlc" [ port ]) "${name} assistant mesh to sdlc")
        ];
      agentChecks =
        label: guestCfg:
        let
          creds = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
          svc =
            if label == "coding" then
              guestCfg.systemd.services.opencode-coding
            else
              guestCfg.systemd.services.opencode-assistant;
          stateDir =
            if label == "coding" then "/var/lib/state/agent/coding" else "/var/lib/state/agent/local";
        in
        [
          (check (lib.any (p: (p.pname or "") == "beads") svc.path) "${label} beads package")
          (check (creds.BEADS_AUTH_TOKEN or null == "/run/secrets/agent-${label}-sdlc-token") "${label} token credential file")
          (check (lib.elem "BEADS_AUTH_TOKEN" svc.serviceConfig.ImportCredential) "${label} token credential import")
          (check (svc.environment.BEADS_DIR or null == "${stateDir}/.config/beads/estate/.beads") "${label} BEADS_DIR")
          (check (
            svc.environment.BEADS_HTTP_ALLOW_INSECURE or null == "${meshHost}:${toString port}"
          ) "${label} mesh allow-insecure")
          (check (lib.hasInfix meshHost (svc.environment.NO_PROXY or "")) "${label} no proxy bypass")
          (check (lib.hasInfix "10.0.0.9 sdlc" guestCfg.networking.extraHosts) "${label} sdlc host entry")
        ];
      clientChecks = lib.concatLists (
        [
          (agentChecks "coding" agentCodingCfg)
          (agentChecks "assistant" agentAssistantCfg)
        ]
        ++ map hostSecretChecks (builtins.attrNames hostConfigs)
        ++ map homeChecks (builtins.attrNames homeConfigs)
        ++ map hostMeshChecks [ "smortress" ]
      );
      failedClient = builtins.filter (c: !c.ok) clientChecks;
      namedChecks = [
        (check (guestCfg.networking.hostName == "sdlc") "guest hostname")
        (check (builtins.elem port guestCfg.networking.firewall.allowedTCPPorts) "guest firewall port")
        (check (builtins.filter (a: !a.assertion) guestCfg.assertions == [ ]) "guest assertions")
        (check (shares == [ expectedShare ]) "guest state share")
        (check (credentialFiles.BEADS_AUTH_TOKEN or null == "/run/secrets/sdlc-auth-token") "guest credential file mapping")
        (check hostSecretOk "host SOPS auth token secret")
        (check
          (lib.elem "d /var/lib/state/sdlc 0750 1000 1000 -" hostCfg.systemd.tmpfiles.rules)
          "host state dir tmpfiles rule")
        (check (hostCfg.services.restic.backups.sdlc-r2.paths == [ "/state/sdlc" ]) "restic sdlc backup sources")
        (check
          (lib.any (r: r.service == "svc:sdlc" && r.target == "http://${address}:${toString port}") hostCfg.homelab.tailscaleServe.routes)
          "Tailscale Serve route")
        (check (!(lib.elem "sdlc" (hostCfg.homelab.guestNetwork.egress or [ ]))) "no guest egress")
        (check (doltSvc.serviceConfig.User == serviceUser && doltSvc.serviceConfig.Group == serviceUser) "dolt service user/group")
        (check (lib.hasInfix "--host 127.0.0.1" doltSvc.serviceConfig.ExecStart) "dolt loopback bind")
        (check (doltSvc.serviceConfig.ReadWritePaths == [ stateDir ]) "dolt ReadWritePaths")
        (check (doltSvc.serviceConfig.ProtectSystem == "strict" && doltSvc.serviceConfig.NoNewPrivileges == true) "dolt hardening")
        (check (bootstrapSvc.serviceConfig.Type == "oneshot" && bootstrapSvc.requires == [ "dolt-sdlc.service" ]) "bootstrap ordering")
        (check (lib.hasInfix "BEADS_DIR=${workspaceDir}/.beads" (bootstrapScriptText pkgs)) "bootstrap BEADS_DIR")
        (check (lib.hasInfix "bd init" (bootstrapScriptText pkgs)) "bootstrap init call")
        (check (lib.hasInfix "events-journal" (bootstrapScriptText pkgs)) "events journal enabled")
        (check (lib.hasInfix "types.custom" (bootstrapScriptText pkgs)) "custom types configured")
        (check (lib.hasInfix customTypes (bootstrapScriptText pkgs)) "custom type list")
        (check (serveSvc.environment.BEADS_DIR or null == "${workspaceDir}/.beads") "serve BEADS_DIR")
        (check (serveSvc.serviceConfig.User == serviceUser && serveSvc.serviceConfig.Group == serviceUser) "serve service user/group")
        (check (serveSvc.serviceConfig.ImportCredential == [ "BEADS_AUTH_TOKEN" ]) "serve credential")
        (check (serveSvc.serviceConfig.ReadWritePaths == [ stateDir ]) "serve ReadWritePaths")
        (check (serveSvc.serviceConfig.ProtectSystem == "strict" && serveSvc.serviceConfig.NoNewPrivileges == true) "serve hardening")
        (check (serveSvc.serviceConfig.WorkingDirectory == workspaceDir) "serve workspace")
        (check (lib.elem "--allow-non-loopback" serveArgs) "serve non-loopback flag")
        (check (lib.elem "--allowed-host" serveArgs && lib.elem endpoint serveArgs) "serve allowed host")
        (check (lib.elem meshHost serveArgs) "serve mesh host allowed")
        (check (lib.elem "127.0.0.1" doltArgs) "dolt service args")
        (check
          (lib.elem "install-microvm-sdlc.service" (hostCfg.systemd.services."microvm@sdlc".wants or [ ]))
          "host sdlc runner install ordering")
      ];
      failed = builtins.filter (c: !c.ok) namedChecks;
    in
    {
      packages.beads = beads;
      packages.dolt = dolt;
      checks.beads-package = beads;
      checks.dolt-package = dolt;
      checks.beads-migration = pkgs.runCommand "check-beads-migration" {
        nativeBuildInputs = [ pkgs.python3 ];
      } ''
        mkdir -p work/tests
        cp ${../../packages/beads/migrate.py} work/migrate.py
        cp ${../../packages/beads/tests/test_migrate.py} work/tests/test_migrate.py
        (cd work/tests && python3 -m unittest -v test_migrate)
        touch $out
      '';
      checks.service-sdlc =
        if failed == [ ] then
          pkgs.writeText "check-service-sdlc" "ok\n"
        else
          throw "service-sdlc check failed: ${lib.concatMapStringsSep "; " (c: c.msg) failed}";
      checks.beads-client-access =
        if failedClient == [ ] then
          pkgs.writeText "check-beads-client-access" "ok\n"
        else
          throw "beads-client-access check failed: ${lib.concatMapStringsSep "; " (c: c.msg) failedClient}";
      checks.beads-secrets = pkgs.runCommand "check-beads-secrets" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 - <<'PY'
        import pathlib
        import re

        paths = {
            "smortress": "${../../secrets/smortress/sdlc.yaml}",
            "smorespro": "${../../secrets/smorespro/sdlc.yaml}",
            "smoresnet": "${../../secrets/smoresnet/sdlc.yaml}",
        }
        for host, path in paths.items():
            text = pathlib.Path(path).read_text()
            match = re.search(r"^beads-auth-token: (.+)$", text, re.MULTILINE)
            assert match, f"{host}: missing beads-auth-token"
            assert match.group(1).startswith("ENC[AES256_GCM,"), f"{host}: token is not SOPS-encrypted"
            assert re.search(r"^sops:", text, re.MULTILINE), f"{host}: missing sops metadata"
        PY
        touch $out
      '';
    };
}
