{ inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  configText = gatewayMcpUrl:
    lib.replaceStrings
      [ "@AGENT_TOOLS_URL@" ]
      [ gatewayMcpUrl ]
      (builtins.readFile ./files/opencode/coding/opencode.json);

  agentsText =
    cfg:
    lib.replaceStrings
      [ "@GATEWAY_MCP_URL@" ]
      [ cfg.gatewayMcpUrl ]
      (builtins.readFile ./files/opencode/coding/AGENTS.md);

  sshConfigText =
    cfg:
    ''
      # Managed by homelab-nix; local edits are replaced.
      # Each hostname is a Warpgate target; a grant decides whether it opens.
      Host smortress smoresnet smorespro
          HostName ${cfg.warpgateHost}
          Port ${toString cfg.warpgatePort}
          User agent:%n
          IdentityFile ~/.ssh/id_ed25519_warpgate
          IdentitiesOnly yes
          StrictHostKeyChecking yes
          UserKnownHostsFile ~/.ssh/known_hosts
    '';

  prepareText =
    pkgs: cfg:
    let
      state = lib.escapeShellArg cfg.stateDir;
      owner = "${cfg.user}:${cfg.group}";
      # Old container state may symlink config directories into /opt; a
      # dangling directory symlink makes install -d fail, so replace it.
      installDir =
        mode: path:
        let
          quoted = lib.escapeShellArg path;
        in
        ''
          if [ -L ${quoted} ]; then rm -f ${quoted}; fi
          install -d -m ${mode} -o ${cfg.user} -g ${cfg.group} ${quoted}
        '';
      configFile = pkgs.writeText "opencode-coding.json" (configText cfg.gatewayMcpUrl);
      agentsFile = pkgs.writeText "agent-coding-AGENTS.md" (agentsText cfg);
      sshFile = pkgs.writeText "agent-coding-ssh-config" (sshConfigText cfg);
    in
    ''
      set -euo pipefail
      umask 077
      state=${state}
      ${installDir "0700" cfg.stateDir}
      ${installDir "0700" "${cfg.stateDir}/.config"}
      ${installDir "0700" "${cfg.stateDir}/.config/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.config/opencode/plugins"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.ssh"}
      ${installDir "0700" "${cfg.stateDir}/workspace"}
      ${installDir "0700" "${cfg.stateDir}/.local"}
      ${installDir "0700" "${cfg.stateDir}/.local/bin"}

      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${configFile} "$state/.config/opencode/opencode.json"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${agentsFile} "$state/.config/opencode/AGENTS.md"
      install -m 0555 -o ${cfg.user} -g ${cfg.group} ${./files/opencode/shell/opencode/bash} "$state/.config/shell/opencode/bash"
      install -m 0400 -o ${cfg.user} -g ${cfg.group} ${sshFile} "$state/.ssh/config"
      rm -f -- "$state/.config/opencode/service.json"

      rm -rf -- "$state/.config/opencode/plugins/one-coordinator"
      cp -R -- ${./files/opencode/plugins/one-coordinator} "$state/.config/opencode/plugins/one-coordinator"
      chown -R ${owner} "$state/.config" "$state/.ssh" "$state/workspace" "$state/.local"
      chmod -R u+rwX,go-w "$state/.config" "$state/.ssh" "$state/workspace" "$state/.local"
    '';

  startText =
    cfg: package:
    ''
      set -euo pipefail
      credentials="''${CREDENTIALS_DIRECTORY:?CREDENTIALS_DIRECTORY is not set}"
      password="$(cat "$credentials/${cfg.passwordCredential}")"
      export OPENCODE_SERVER_PASSWORD="$password"
      exec ${lib.getExe package} serve --hostname ${lib.escapeShellArg cfg.listenAddress} --port ${toString cfg.port}
    '';

  codingModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.coding;

      prepare = pkgs.writeShellApplication {
        name = "agent-coding-prepare";
        runtimeInputs = [ pkgs.coreutils ];
        text = prepareText pkgs cfg;
      };

      start = pkgs.writeShellApplication {
        name = "opencode-start";
        runtimeInputs = [ pkgs.coreutils ];
        text = startText cfg cfg.package;
      };

      proxyEnv = lib.optionalAttrs (cfg.egressProxy != null) {
        HTTPS_PROXY = cfg.egressProxy;
        https_proxy = cfg.egressProxy;
        HTTP_PROXY = cfg.egressProxy;
        http_proxy = cfg.egressProxy;
      };
      noProxy = lib.concatStringsSep "," cfg.noProxy;
      runtimePackages = [
        cfg.package
        pkgs.agent-browser
        pkgs.git
        pkgs.openssh
        pkgs.ripgrep
        pkgs.jq
        pkgs.curl
        pkgs.bash
        pkgs.coreutils
        pkgs.gnused
        pkgs.gnugrep
        pkgs.findutils
        pkgs.less
        pkgs.which
        pkgs.procps
      ];
    in
    {
      options.homelab.agents.coding = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the OpenCode coding server guest configuration.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.opencode;
          description = "OpenCode package (stock nixpkgs opencode).";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 49374;
          description = "OpenCode coding server port (svc:agent backend).";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Bind address inside the coding guest.";
        };

        stateDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/state/agent/coding";
          description = "Persistent coding state directory (HOME, sessions, repos, SSH key).";
        };

        user = lib.mkOption {
          type = lib.types.str;
          default = "coding";
          description = "Service user owning the coding state.";
        };

        group = lib.mkOption {
          type = lib.types.str;
          default = "coding";
          description = "Service group owning the coding state.";
        };

        uid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 1000;
          description = "Coding uid; keep 1000 to match the state and Documents ACL.";
        };

        gid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 1000;
          description = "Coding gid; keep 1000 to match the state and Documents ACL.";
        };

        createUser = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Create the service user/group. Set false when the guest declaration
            already creates them with the same uid/gid.
          '';
        };

        gatewayMcpUrl = lib.mkOption {
          type = lib.types.str;
          default = "http://agent-gateway:18011/coding/mcp";
          description = "agent-tools MCP endpoint in the coding OpenCode config.";
        };

        egressProxy = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "http://agent-gateway:18012";
          description = "HTTP(S) proxy used for outbound fetches, or null for direct egress.";
        };

        noProxy = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "localhost"
            "127.0.0.1"
            "::1"
            "agent-gateway"
            "agent-browser"
            "10.0.0.23"
            "inference"
          ];
          description = "Proxy bypass list for local gateway, browser and model hosts.";
        };

        browserCdpUrl = lib.mkOption {
          type = lib.types.str;
          default = "http://10.0.0.23:9222";
          description = "CDP URL exported as AGENT_BROWSER_CDP; use an IP literal because Chromium rejects non-IP Host headers.";
        };

        warpgateHost = lib.mkOption {
          type = lib.types.str;
          default = "access.stonecat-jazz.ts.net";
          description = "Warpgate hostname written to the agent SSH config.";
        };

        warpgatePort = lib.mkOption {
          type = lib.types.port;
          default = 2222;
          description = "Warpgate agent SSH port.";
        };

        passwordCredential = lib.mkOption {
          type = lib.types.str;
          default = "OPENCODE_SERVER_PASSWORD";
          description = "Systemd credential name carrying OPENCODE_SERVER_PASSWORD.";
        };

        documentsDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/home/smores/Documents";
          description = "Host Documents directory shared read-write with uid 1000.";
        };
      };

      config = lib.mkIf cfg.enable {
        networking.firewall.allowedTCPPorts = [ cfg.port ];

        users.users.${cfg.user} = lib.mkIf cfg.createUser {
          isSystemUser = true;
          uid = cfg.uid;
          group = cfg.group;
          home = cfg.stateDir;
          createHome = false;
          shell = pkgs.bash;
        };
        users.groups.${cfg.group} = lib.mkIf cfg.createUser {
          gid = cfg.gid;
        };

        systemd.tmpfiles.rules = [
          "d ${cfg.stateDir} 0700 ${cfg.user} ${cfg.group} -"
        ];

        environment.systemPackages = runtimePackages;

        systemd.services.opencode-coding = {
          description = "OpenCode coding server";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          path = runtimePackages;
          unitConfig.RequiresMountsFor = [
            cfg.stateDir
            cfg.documentsDir
          ];
          environment =
            {
              HOME = cfg.stateDir;
              TERM = "xterm-256color";
              TZ = "America/New_York";
              AGENT_BROWSER_CDP = cfg.browserCdpUrl;
              SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-certificates.crt";
            }
            // proxyEnv
            // {
              NO_PROXY = noProxy;
              no_proxy = noProxy;
            };
          serviceConfig = {
            User = cfg.user;
            Group = cfg.group;
            WorkingDirectory = cfg.stateDir;
            ImportCredential = [ cfg.passwordCredential ];
            ExecStartPre = "+${prepare}/bin/agent-coding-prepare";
            ExecStart = "${start}/bin/opencode-start";
            Restart = "always";
            RestartSec = 5;
            TimeoutStopSec = 30;
            UMask = "0077";
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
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
              "AF_NETLINK"
            ];
            SystemCallArchitectures = "native";
            ReadWritePaths = [
              cfg.stateDir
              "-${cfg.documentsDir}"
            ];
          };
        };
      };
    };

  testSystem = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      codingModule
      {
        system.stateVersion = "26.05";
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        boot.loader.grub.enable = false;
        homelab.agents.coding.gatewayMcpUrl = "http://gateway.test:18011/coding/mcp";
        homelab.agents.coding.warpgateHost = "access.test";
      }
    ];
  };

  coding = testSystem.config;
  cfg = coding.homelab.agents.coding;
  parsed = builtins.fromJSON (configText cfg.gatewayMcpUrl);
  start = startText cfg cfg.package;
  agents = agentsText cfg;
in
{
  flake.modules.nixos.agent-coding = codingModule;

  perSystem = { pkgs, ... }:
    let
      ok =
        lib.all (x: x) [
          (cfg.port == 49374)
          (cfg.stateDir == "/var/lib/state/agent/coding")
          (cfg.uid == 1000 && cfg.gid == 1000)
          (coding.users.users.coding.uid == 1000)
          (coding.users.groups.coding.gid == 1000)
          (lib.elem "d /var/lib/state/agent/coding 0700 coding coding -" coding.systemd.tmpfiles.rules)
          (parsed.compaction.buffer == "60%")
          (parsed.experimental.home_memory == true)
          (parsed.mcp.servers."agent-tools".url == "http://gateway.test:18011/coding/mcp")
          (parsed.mcp.servers."agent-tools".oauth == false)
          (parsed.shell == "{env:HOME}/.config/shell/opencode/bash")
          (lib.hasInfix "cp -R --" (prepareText pkgs cfg))
          (lib.hasInfix "plugins/one-coordinator" (prepareText pkgs cfg))
          (lib.hasInfix "serve --hostname 0.0.0.0 --port 49374" start)
          (lib.hasInfix "OPENCODE_SERVER_PASSWORD" start)
          (coding.systemd.services.opencode-coding.serviceConfig.ImportCredential == [
            "OPENCODE_SERVER_PASSWORD"
          ])
          (coding.systemd.services.opencode-coding.environment.AGENT_BROWSER_CDP == "http://10.0.0.23:9222")
          (coding.systemd.services.opencode-coding.environment.HTTPS_PROXY == "http://agent-gateway:18012")
          (lib.hasInfix "agent-browser" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.hasInfix "10.0.0.23" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.any (p: lib.hasPrefix "bash" (p.pname or "")) coding.systemd.services.opencode-coding.path)
          (lib.any (p: (p.pname or "") == "agent-browser") coding.systemd.services.opencode-coding.path)
          (lib.elem 49374 coding.networking.firewall.allowedTCPPorts)
          (lib.elem "/var/lib/state/agent/coding" coding.systemd.services.opencode-coding.unitConfig.RequiresMountsFor)
          (lib.hasInfix "HostName access.test" (sshConfigText cfg))
          (lib.hasInfix "Port 2222" (sshConfigText cfg))
          (lib.hasInfix "User agent:%n" (sshConfigText cfg))
          (lib.hasInfix "IdentityFile ~/.ssh/id_ed25519_warpgate" (sshConfigText cfg))
          (lib.hasInfix "http://gateway.test:18011/coding/mcp" agents)
          (!lib.hasInfix "http://agent-gateway:18011/coding/mcp" agents)
        ];
    in
    {
      checks.agents-coding = pkgs.writeText "check-agents-coding" (
        if ok then "ok\n" else throw "agents-coding check failed"
      );
    };
}
