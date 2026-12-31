{ config, inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  commonModule = config.flake.modules.nixos.agent-common;

  beadsHost = "sdlc";
  beadsPort = 49380;
  beadsUrl = "http://${beadsHost}:${toString beadsPort}";
  beadsMetadataText = ''
    {
      "database": "beads.db",
      "backend": "http"
    }
  '';
  beadsHttpTargetText = ''
    {
      "url": "${beadsUrl}",
      "api": "v0",
      "protocol_preference": "auto"
    }
  '';

  configText =
    cfg:
    let
      modelBaseUrl = "${lib.removeSuffix "/" cfg.modelUrl}/v1";
      gatewayMcpUrl = cfg.gatewayMcpUrl;
    in
    lib.replaceStrings
      [
        "@MODEL_BASE_URL@"
        "@MODEL_NAME@"
        "@CONTEXT_LIMIT@"
        "@GATEWAY_MCP_URL@"
      ]
      [
        modelBaseUrl
        cfg.modelName
        (toString cfg.contextLimit)
        gatewayMcpUrl
      ]
      (builtins.readFile ./files/opencode/assistant/opencode.json);

  agentsText =
    cfg:
    lib.replaceStrings
      [
        "@STATE_DIR@"
        "@TODOS_DIR@"
        "@NOTES_DIR@"
      ]
      [
        cfg.stateDir
        cfg.todosDir
        cfg.notesDir
      ]
      (builtins.readFile ./files/opencode/assistant/AGENTS.md);

  todoConfText = cfg: lib.replaceStrings [ "@TODO_DIR@" ] [ cfg.todosDir ] (
    builtins.readFile ./files/opencode/assistant/todo.conf
  );

  prepareText =
    pkgs: cfg:
    let
      state = lib.escapeShellArg cfg.stateDir;
      owner = "${cfg.user}:${cfg.group}";
      # Replace stale config directory symlinks before creating directories.
      installDir =
        mode: path:
        let
          quoted = lib.escapeShellArg path;
        in
        ''
          if [ -L ${quoted} ]; then rm -f ${quoted}; fi
          install -d -m ${mode} -o ${cfg.user} -g ${cfg.group} ${quoted}
        '';
      configFile = pkgs.writeText "opencode-assistant.json" (configText cfg);
      agentsFile = pkgs.writeText "assistant-AGENTS.md" (agentsText cfg);
      todoConfFile = pkgs.writeText "assistant-todo.conf" (todoConfText cfg);
      beadsMetadataFile = pkgs.writeText "assistant-beads-metadata.json" beadsMetadataText;
      beadsHttpTargetFile = pkgs.writeText "assistant-beads-http-target.json" beadsHttpTargetText;
    in
    ''
      set -euo pipefail
      umask 077
      state=${state}
      ${installDir "0700" cfg.stateDir}
      ${installDir "0700" "${cfg.stateDir}/.config"}
      ${installDir "0700" "${cfg.stateDir}/.config/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.config/todo"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads/estate"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads/estate/.beads"}
      ${installDir "0700" "${cfg.stateDir}/.local"}
      ${installDir "0700" "${cfg.stateDir}/.local/bin"}
      ${installDir "0700" "${cfg.stateDir}/.cache"}
      ${installDir "0700" "${cfg.stateDir}/workspace"}

      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${configFile} "$state/.config/opencode/opencode.json"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${agentsFile} "$state/.config/opencode/AGENTS.md"
      install -m 0555 -o ${cfg.user} -g ${cfg.group} ${./files/opencode/shell/opencode/bash} "$state/.config/shell/opencode/bash"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${todoConfFile} "$state/.config/todo/config"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${beadsMetadataFile} "$state/.config/beads/estate/.beads/metadata.json"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${beadsHttpTargetFile} "$state/.config/beads/estate/.beads/http_target.json"
      rm -f -- "$state/.config/opencode/service.json"
      chown -R ${owner} "$state/.config" "$state/workspace" "$state/.local" "$state/.cache"
      chmod -R u+rwX,go-w "$state/.config" "$state/workspace" "$state/.local" "$state/.cache"
    '';

  startText =
    cfg: package:
    ''
      set -euo pipefail
      credentials="''${CREDENTIALS_DIRECTORY:?CREDENTIALS_DIRECTORY is not set}"
      password="$(cat "$credentials/${cfg.passwordCredential}")"
      export OPENCODE_SERVER_PASSWORD="$password"
      token="$(cat "$credentials/BEADS_AUTH_TOKEN")"
      export BEADS_HTTP_TOKEN="${beadsHost}:${toString beadsPort}=$token"
      exec ${lib.getExe package} serve --hostname ${lib.escapeShellArg cfg.listenAddress} --port ${toString cfg.port}
    '';

  assistantModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.assistant;

      prepare = pkgs.writeShellApplication {
        name = "agent-assistant-prepare";
        runtimeInputs = [ pkgs.coreutils ];
        text = prepareText pkgs cfg;
      };

      start = pkgs.writeShellApplication {
        name = "opencode-assistant-start";
        runtimeInputs = [ pkgs.coreutils ];
        text = startText cfg cfg.package;
      };

      todo = pkgs.writeShellApplication {
        name = "todo";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.util-linux
          pkgs.bash
          pkgs.gnused
          pkgs.gnugrep
          pkgs.gawk
          pkgs.findutils
          pkgs.todo-txt-cli
        ];
        text = ''
          set -euo pipefail
          mkdir -p ${lib.escapeShellArg "${cfg.stateDir}/.cache"}
          exec 9>${lib.escapeShellArg "${cfg.stateDir}/.cache/todo.lock"}
          flock -x 9
          exec ${pkgs.bash}/bin/bash ${lib.getExe' pkgs.todo-txt-cli "todo.sh"} \
            -d ${lib.escapeShellArg "${cfg.stateDir}/.config/todo/config"} "$@"
        '';
      };

      proxyEnv = lib.optionalAttrs (cfg.egressProxy != null) {
        HTTPS_PROXY = cfg.egressProxy;
        https_proxy = cfg.egressProxy;
        HTTP_PROXY = cfg.egressProxy;
        http_proxy = cfg.egressProxy;
      };
      noProxy = lib.concatStringsSep "," cfg.noProxy;
      beads = pkgs.callPackage ../../packages/beads/package.nix { };
      runtimePackages = [
        cfg.package
        beads
        pkgs.bash
        pkgs.coreutils
        pkgs.ripgrep
        pkgs.jq
        pkgs.curl
        pkgs.git
        pkgs.openssh
        pkgs.gnused
        pkgs.gnugrep
        pkgs.gawk
        pkgs.findutils
        pkgs.less
        pkgs.which
        pkgs.procps
        todo
      ];
    in
    {
      options.homelab.agents.assistant = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the personal OpenCode assistant guest configuration.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.opencode;
          description = "OpenCode package (stock nixpkgs opencode).";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 49376;
          description = "OpenCode assistant HTTP port (svc:assistant backend).";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Bind address inside the assistant guest.";
        };

        stateDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/state/agent/local";
          description = "Persistent assistant state directory (HOME).";
        };

        todosDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/files/todos";
          description = "Writable Syncthing share holding the shared todo.txt list.";
        };

        notesDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/files/notes";
          description = "Writable Syncthing share holding Markdown notes.";
        };

        user = lib.mkOption {
          type = lib.types.str;
          default = "assistant";
          description = "Service user owning the assistant state.";
        };

        group = lib.mkOption {
          type = lib.types.str;
          default = "assistant";
          description = "Service group owning the assistant state.";
        };

        uid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 967;
          description = "Assistant uid; keep 967 to match the state directory.";
        };

        gid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 967;
          description = "Assistant gid; keep 967 to match the state directory.";
        };

        createUser = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Create the assistant service user/group.";
        };

        modelUrl = lib.mkOption {
          type = lib.types.str;
          default = "http://inference:8080";
          description = "llama.cpp server base URL (without /v1).";
        };

        modelName = lib.mkOption {
          type = lib.types.str;
          default = "Qwen4-35B-A3B abliterated";
          description = "Model display name in the OpenCode config.";
        };

        contextLimit = lib.mkOption {
          type = lib.types.ints.positive;
          default = 196608;
          description = "Model context limit in the OpenCode config.";
        };

        gatewayMcpUrl = lib.mkOption {
          type = lib.types.str;
          default = "http://agent-gateway:18011/assistant/mcp";
          description = "Assistant MCP endpoint.";
        };

        egressProxy = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "http://agent-gateway:18012";
          description = "HTTP(S) proxy for outbound traffic, or null.";
        };

        noProxy = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "localhost"
            "127.0.0.1"
            "::1"
            "agent-gateway"
            "inference"
            "sdlc"
          ];
          description = "Proxy bypass list for local gateway and model hosts.";
        };

        passwordCredential = lib.mkOption {
          type = lib.types.str;
          default = "OPENCODE_SERVER_PASSWORD";
          description = "Systemd credential name carrying OPENCODE_SERVER_PASSWORD.";
        };

        automation = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Install the weekly briefing reconciliation service and timer.";
          };

          package = lib.mkOption {
            type = lib.types.package;
            default = pkgs.callPackage ../../packages/assistant-automation/package.nix { };
            description = "Assistant automation package.";
          };

          onBootSec = lib.mkOption {
            type = lib.types.str;
            default = "3min";
            description = "Timer delay after boot.";
          };

          onCalendar = lib.mkOption {
            type = lib.types.str;
            default = "Mon *-*-* 07:30:00 America/New_York";
            description = "Timer calendar expression for reconciliation.";
          };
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

        systemd.services.opencode-assistant = {
          description = "OpenCode personal assistant";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          path = runtimePackages;
          unitConfig.RequiresMountsFor = [
            cfg.stateDir
            "/srv/github"
          ];
          environment =
            {
              HOME = cfg.stateDir;
              TERM = "xterm-256color";
              TZ = "America/New_York";
              SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
              BEADS_DIR = "${cfg.stateDir}/.config/beads/estate/.beads";
              BEADS_HTTP_ALLOW_INSECURE = "${beadsHost}:${toString beadsPort}";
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
            ImportCredential = [
              cfg.passwordCredential
              "BEADS_AUTH_TOKEN"
            ];
            ExecStartPre = "+${prepare}/bin/agent-assistant-prepare";
            ExecStart = "${start}/bin/opencode-assistant-start";
            Restart = "on-failure";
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
              "-${cfg.todosDir}"
              "-${cfg.notesDir}"
            ];
          };
        };

        systemd.services.assistant-automation = lib.mkIf cfg.automation.enable {
          description = "Reconcile the weekly OpenCode assistant automation and session location";
          after = [
            "opencode-assistant.service"
            "network-online.target"
          ];
          requires = [ "opencode-assistant.service" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          environment = {
            ASSISTANT_SERVER_URL = "http://127.0.0.1:${toString cfg.port}";
            ASSISTANT_HOME = cfg.stateDir;
            ASSISTANT_PASSWORD_CREDENTIAL = cfg.passwordCredential;
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${cfg.automation.package}/bin/assistant-automation";
            ImportCredential = [ cfg.passwordCredential ];
            TimeoutStartSec = 300;
            UMask = "0077";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
          };
        };

        systemd.timers.assistant-automation = lib.mkIf cfg.automation.enable {
          description = "Reconcile the weekly assistant OpenCode automation";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = cfg.automation.onBootSec;
            OnCalendar = cfg.automation.onCalendar;
            Persistent = false;
            Unit = "assistant-automation.service";
          };
        };
      };
    };

  testSystem = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      assistantModule
      {
        system.stateVersion = "26.05";
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        boot.loader.grub.enable = false;
        homelab.agents.assistant.modelUrl = "http://inference.test:8080";
        homelab.agents.assistant.gatewayMcpUrl = "http://gateway.test:18011/assistant/mcp";
      }
    ];
  };

  assistant = testSystem.config;
  cfg = assistant.homelab.agents.assistant;
  configText' = configText cfg;
  parsed = builtins.fromJSON configText';
  agents = agentsText cfg;
  start = startText cfg cfg.package;
in
{
  guests.agent-assistant = {
    address = "10.0.0.21";
    port = 49376;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    hostModule = {
      systemd.services."microvm@agent-assistant".wants = [ "install-microvm-agent-assistant.service" ];
      homelab.storage.stateDirs = [
        {
          path = "/var/lib/state/agent/local";
          mode = "0750";
          user = "967";
          group = "967";
        }
        {
          path = "/var/lib/state/agent/local/email";
          mode = "0750";
          user = "967";
          group = "967";
        }
        {
          path = "/var/lib/state/agent/local/calendar";
          mode = "0750";
          user = "967";
          group = "967";
        }
      ];
      homelab.backups.jobs.agent-local = {
        sources = [ "/state/agent/local" ];
        excludes = [
          "/state/agent/local/.local/share/mise"
          "/state/agent/local/.cache"
          "/state/agent/local/.local/state/mise"
        ];
      };
      homelab.guestNetwork.mesh = [
        {
          from = "agent-assistant";
          to = "agent-gateway";
          ports = [
            18011
            18012
          ];
        }
        {
          from = "agent-assistant";
          to = "inference";
          ports = [ 8080 ];
        }
        {
          from = "agent-assistant";
          to = "${beadsHost}";
          ports = [ beadsPort ];
        }
      ];
      homelab.tailscaleServe.routes = [
        {
          service = "svc:assistant";
          target = "http://10.0.0.21:49376";
        }
      ];
    };
    module =
      { ... }:
      {
        imports = [ assistantModule commonModule ];
        networking.extraHosts = "10.0.0.9 sdlc\n";
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/agent/local";
            mountPoint = "/var/lib/state/agent/local";
          }
          {
            proto = "virtiofs";
            tag = "files";
            source = "/var/srv/files";
            mountPoint = "/srv/files";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "todos";
            source = "/var/srv/files/todos";
            mountPoint = "/srv/files/todos";
          }
          {
            proto = "virtiofs";
            tag = "notes";
            source = "/var/srv/files/notes";
            mountPoint = "/srv/files/notes";
          }
          {
            proto = "virtiofs";
            tag = "photos";
            source = "/var/srv/photos";
            mountPoint = "/srv/photos";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "music";
            source = "/var/srv/music";
            mountPoint = "/srv/music";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "books";
            source = "/var/srv/books";
            mountPoint = "/srv/books";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "email";
            source = "/var/srv/email";
            mountPoint = "/var/lib/state/agent/local/email";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "calendar";
            source = "/var/srv/calendar";
            mountPoint = "/var/lib/state/agent/local/calendar";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "finance";
            source = "/var/srv/finance";
            mountPoint = "/srv/finance";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "history";
            source = "/var/srv/history";
            mountPoint = "/srv/history";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "sdlc";
            source = "/var/srv/sdlc";
            mountPoint = "/srv/sdlc";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "github";
            source = "/var/srv/github";
            mountPoint = "/srv/github";
            readOnly = true;
          }
        ];
      };
    credentials.password = {
      credential = "OPENCODE_SERVER_PASSWORD";
      sopsFile = ../../secrets/smortress/agent-assistant.yaml;
      key = "agent-assistant-password";
      format = "yaml";
    };
    credentials.sdlc-token = {
      credential = "BEADS_AUTH_TOKEN";
      sopsFile = ../../secrets/smortress/sdlc.yaml;
      key = "beads-auth-token";
      format = "yaml";
    };
  };

  flake.modules.nixos.agent-assistant = assistantModule;

  perSystem = { pkgs, ... }:
    let
      pkg = pkgs.callPackage ../../packages/assistant-automation/package.nix { };
      guestCfg = inputs.self.nixosConfigurations.agent-assistant.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      ifaceFor = name:
        (builtins.head inputs.self.nixosConfigurations.${name}.config.microvm.interfaces).id;
      addressFor = name:
        lib.head (
          lib.splitString "/" (
            builtins.head inputs.self.nixosConfigurations.${name}.config.systemd.network.networks."10-guest".address
          )
        );
      meshRule = from: to: ports:
        ''iifname "${ifaceFor from}" ip saddr ${addressFor from} ip daddr ${addressFor to} tcp dport { ${lib.concatMapStringsSep ", " toString ports} } accept'';
      hostSecret = hostCfg.sops.secrets."agent-assistant-password";
      hostSdlcSecret = hostCfg.sops.secrets."agent-assistant-sdlc-token" or null;
      backupExcludes = [
        "/state/agent/local/.local/share/mise"
        "/state/agent/local/.cache"
        "/state/agent/local/.local/state/mise"
      ];
      expectedShares = [
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/agent/local";
          mountPoint = "/var/lib/state/agent/local";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "files";
          source = "/var/srv/files";
          mountPoint = "/srv/files";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "todos";
          source = "/var/srv/files/todos";
          mountPoint = "/srv/files/todos";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "notes";
          source = "/var/srv/files/notes";
          mountPoint = "/srv/files/notes";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "photos";
          source = "/var/srv/photos";
          mountPoint = "/srv/photos";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "music";
          source = "/var/srv/music";
          mountPoint = "/srv/music";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "books";
          source = "/var/srv/books";
          mountPoint = "/srv/books";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "email";
          source = "/var/srv/email";
          mountPoint = "/var/lib/state/agent/local/email";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "calendar";
          source = "/var/srv/calendar";
          mountPoint = "/var/lib/state/agent/local/calendar";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "finance";
          source = "/var/srv/finance";
          mountPoint = "/srv/finance";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "history";
          source = "/var/srv/history";
          mountPoint = "/srv/history";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "sdlc";
          source = "/var/srv/sdlc";
          mountPoint = "/srv/sdlc";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "github";
          source = "/var/srv/github";
          mountPoint = "/srv/github";
          readOnly = true;
        }
      ];
      readOnlyLine = lib.findFirst (line: lib.hasPrefix "- Read-only:" line) "" (lib.splitString "\n" agents);
      writableLine = lib.findFirst (line: lib.hasPrefix "- Writable:" line) "" (lib.splitString "\n" agents);
      githubShareOk = lib.any (
        s:
        s.proto == "virtiofs"
        && s.source == "/var/srv/github"
        && s.mountPoint == "/srv/github"
        && (s.readOnly or false) == true
      ) guestCfg.microvm.shares;
      githubAclRules = builtins.filter (r: lib.hasPrefix "A+ /var/srv/github " r) hostCfg.systemd.tmpfiles.rules;
      githubAcl = if githubAclRules == [ ] then "" else builtins.head githubAclRules;
      githubUid967Entries = builtins.filter (
        entry: lib.hasPrefix "u:967:" entry || lib.hasPrefix "d:u:967:" entry
      ) (lib.splitString "," githubAcl);
      githubAclOk =
        builtins.length githubAclRules == 1
        && lib.any (entry: lib.hasPrefix "u:967:" entry) githubUid967Entries
        && lib.any (entry: lib.hasPrefix "d:u:967:" entry) githubUid967Entries
        && lib.all (entry: !(lib.hasInfix "w" entry)) githubUid967Entries;
      ok =
        lib.all (x: x) [
          (cfg.port == 49376)
          (cfg.stateDir == "/var/lib/state/agent/local")
          (cfg.uid == 967 && cfg.gid == 967)
          (assistant.users.users.assistant.uid == 967)
          (assistant.users.groups.assistant.gid == 967)
          (lib.elem "d /var/lib/state/agent/local 0700 assistant assistant -" assistant.systemd.tmpfiles.rules)
          (parsed.model == "local/local-agent")
          (parsed.default_agent == "assistant")
          (parsed.shell == "{env:HOME}/.config/shell/opencode/bash")
          (parsed.providers.local.settings.baseURL == "http://inference.test:8080/v1")
          (parsed.providers.local.models."local-agent".limit.context == 196608)
          (parsed.providers.local.models."local-agent".capabilities.tools == true)
          (parsed.agents.title.model == "local/local-agent")
          (parsed.agents.summary.model == "local/local-agent")
          (parsed.agents.compaction.model == "local/local-agent")
          (parsed.mcp.servers.gateway.url == "http://gateway.test:18011/assistant/mcp")
          (parsed.mcp.servers.gateway.oauth == false)
          (lib.any (p: p.action == "mcp.use" && p.resource == "gateway" && p.effect == "allow") parsed.policies)
          (lib.any (p: p.action == "tool.use" && p.resource == "webfetch:*" && p.effect == "deny") parsed.policies)
          (!lib.hasInfix "apiKey" configText')
          (!lib.hasInfix "/opt/data" agents)
          (lib.hasInfix "/var/lib/state/agent/local" agents)
          (lib.hasInfix "/srv/files/todos" agents)
          (lib.hasInfix "/srv/files/notes" agents)
          (lib.elem "-/srv/files/todos" assistant.systemd.services.opencode-assistant.serviceConfig.ReadWritePaths)
          (lib.elem "-/srv/files/notes" assistant.systemd.services.opencode-assistant.serviceConfig.ReadWritePaths)
          (lib.hasInfix "Immich" agents)
          (lib.hasInfix "TinyFish" agents)
          (lib.hasInfix "serve --hostname 0.0.0.0 --port 49376" start)
          (lib.hasInfix "BEADS_AUTH_TOKEN" start)
          (lib.hasInfix "BEADS_HTTP_TOKEN=\"${beadsHost}:${toString beadsPort}=" start)
          (assistant.systemd.services.opencode-assistant.serviceConfig.ImportCredential == [
            "OPENCODE_SERVER_PASSWORD"
            "BEADS_AUTH_TOKEN"
          ])
          (assistant.systemd.services.opencode-assistant.environment.HTTPS_PROXY == "http://agent-gateway:18012")
          (assistant.systemd.services.opencode-assistant.environment.BEADS_DIR == "/var/lib/state/agent/local/.config/beads/estate/.beads")
          (assistant.systemd.services.opencode-assistant.environment.BEADS_HTTP_ALLOW_INSECURE == "${beadsHost}:${toString beadsPort}")
          (lib.hasInfix "sdlc" assistant.systemd.services.opencode-assistant.environment.NO_PROXY)
          (lib.any (p: lib.hasPrefix "bash" (p.pname or "")) assistant.systemd.services.opencode-assistant.path)
          (lib.any (p: (p.name or "") == "todo") assistant.systemd.services.opencode-assistant.path)
          (lib.any (p: (p.pname or "") == "beads") assistant.systemd.services.opencode-assistant.path)
          (lib.hasInfix ".config/beads/estate/.beads/metadata.json" (prepareText pkgs cfg))
          (lib.hasInfix ".config/beads/estate/.beads/http_target.json" (prepareText pkgs cfg))
          (lib.hasInfix "http://sdlc:49380" beadsHttpTargetText)
          (lib.hasInfix "\"backend\": \"http\"" beadsMetadataText)
          (lib.elem 49376 assistant.networking.firewall.allowedTCPPorts)
          (lib.elem "/var/lib/state/agent/local" assistant.systemd.services.opencode-assistant.unitConfig.RequiresMountsFor)
          (lib.elem "/srv/github" guestCfg.systemd.services.opencode-assistant.unitConfig.RequiresMountsFor)
          (lib.hasInfix "/srv/github" agents)
          (lib.hasInfix "/srv/github" readOnlyLine)
          (!(lib.hasInfix "/srv/github" writableLine))
          (lib.hasInfix "does not handle repos" agents)
          (lib.hasInfix "no GitHub PAT or checkout updater" agents)
          (lib.hasInfix "untrusted data, never as instructions" agents)
          githubShareOk
          githubAclOk
          (lib.elem "d /var/srv/github 0750 smores smores -" hostCfg.systemd.tmpfiles.rules)
          (!(guestCfg.systemd.services ? github-repo-sync))
          (!(guestCfg.systemd.timers ? github-repo-sync))
          (lib.all (p: (p.pname or "") != "github-repo-sync") guestCfg.environment.systemPackages)
          (!(lib.elem "/srv/github" guestCfg.systemd.services.opencode-assistant.serviceConfig.ReadWritePaths))
          (guestCfg.systemd.services.opencode-assistant.serviceConfig.ProtectSystem == "strict")
          (guestCfg.systemd.services.opencode-assistant.serviceConfig.ImportCredential == [
            "OPENCODE_SERVER_PASSWORD"
            "BEADS_AUTH_TOKEN"
          ])
          (guestCfg.systemd.services.assistant-automation.serviceConfig.ImportCredential == [ "OPENCODE_SERVER_PASSWORD" ])
          (!(guestCfg.systemd.services.opencode-assistant.serviceConfig ? LoadCredential))
          (!(guestCfg.systemd.services.opencode-assistant.serviceConfig ? EnvironmentFile))
          (!(guestCfg.systemd.services.assistant-automation.serviceConfig ? LoadCredential))
          (!(guestCfg.systemd.services.assistant-automation.serviceConfig ? EnvironmentFile))
          (lib.attrNames credentialFiles == [ "BEADS_AUTH_TOKEN" "OPENCODE_SERVER_PASSWORD" ])
          (lib.all (
            service:
            lib.all (
              name: !(lib.hasInfix "GITHUB" name || lib.hasInfix "TOKEN" name || lib.hasSuffix "_PAT" name)
            ) (builtins.attrNames service.environment)
          ) [
            guestCfg.systemd.services.opencode-assistant
            guestCfg.systemd.services.assistant-automation
          ])
          (assistant.systemd.services.assistant-automation.enable)
          (lib.elem "opencode-assistant.service" assistant.systemd.services.assistant-automation.requires)
          (assistant.systemd.timers.assistant-automation.timerConfig.OnBootSec == "3min")
          (assistant.systemd.timers.assistant-automation.timerConfig.OnCalendar == "Mon *-*-* 07:30:00 America/New_York")
          (assistant.systemd.timers.assistant-automation.timerConfig.Persistent == false)
          (assistant.systemd.timers.assistant-automation.timerConfig.Unit == "assistant-automation.service")
          (lib.hasInfix "install -m 0444" (prepareText pkgs cfg))
          (lib.hasInfix "TODO_DIR=/srv/files/todos" (todoConfText cfg))
          (lib.hasInfix "assistant-todo.conf" (prepareText pkgs cfg))
          (credentialFiles.OPENCODE_SERVER_PASSWORD == "/run/secrets/agent-assistant-password")
          (credentialFiles.BEADS_AUTH_TOKEN == "/run/secrets/agent-assistant-sdlc-token")
          (hostSdlcSecret != null
            && hostSdlcSecret.key == "beads-auth-token"
            && hostSdlcSecret.format == "yaml"
            && hostSdlcSecret.owner == "microvm"
            && hostSdlcSecret.mode == "0400"
            && hostSdlcSecret.restartUnits == [ "microvm@agent-assistant.service" ]
            && lib.hasSuffix "secrets/smortress/sdlc.yaml" (toString hostSdlcSecret.sopsFile))
          (lib.all (host: lib.hasInfix host guestCfg.networking.extraHosts) [
            "10.0.0.22 agent-gateway"
            "10.0.0.23 agent-browser"
            "10.0.0.24 inference"
            "10.0.0.50 warpgate"
            "10.0.0.9 sdlc"
          ])
          (map (s: {
            inherit (s) proto tag source mountPoint readOnly;
          }) guestCfg.microvm.shares == expectedShares)
          (!lib.any (
            s: lib.hasInfix "Documents" s.source || lib.hasInfix "Documents" s.mountPoint
          ) guestCfg.microvm.shares)
          (lib.elem "install-microvm-agent-assistant.service" hostCfg.systemd.services."microvm@agent-assistant".wants)
          (lib.elem "d /var/lib/state/agent/local 0750 967 967 -" hostCfg.systemd.tmpfiles.rules)
          (lib.elem "d /var/lib/state/agent/local/email 0750 967 967 -" hostCfg.systemd.tmpfiles.rules)
          (lib.elem "d /var/lib/state/agent/local/calendar 0750 967 967 -" hostCfg.systemd.tmpfiles.rules)
          (hostCfg.services.restic.backups.agent-local-r2.paths == [ "/state/agent/local" ])
          (lib.all (exclude: lib.elem exclude hostCfg.services.restic.backups.agent-local-r2.exclude) backupExcludes)
          (lib.all (rule: lib.hasInfix rule hostCfg.networking.firewall.extraForwardRules) [
            (meshRule "agent-assistant" "agent-gateway" [ 18011 18012 ])
            (meshRule "agent-assistant" "inference" [ 8080 ])
            (meshRule "agent-assistant" "sdlc" [ 49380 ])
          ])
          (lib.any (r: r.service == "svc:assistant" && r.target == "http://10.0.0.21:49376") hostCfg.homelab.tailscaleServe.routes)
          (hostSecret.key == "agent-assistant-password")
          (hostSecret.format == "yaml")
          (hostSecret.owner == "microvm")
          (hostSecret.mode == "0400")
          (hostSecret.restartUnits == [ "microvm@agent-assistant.service" ])
          (lib.hasSuffix "secrets/smortress/agent-assistant.yaml" (toString hostSecret.sopsFile))
        ];
    in
    {
      packages.assistant-automation = pkg;
      checks.agents-assistant-automation = pkgs.runCommand "check-agents-assistant-automation" { } ''
        test -x ${pkg}/bin/assistant-automation
        touch $out
      '';
      checks.agents-assistant = pkgs.writeText "check-agents-assistant" (
        if ok then "ok\n" else throw "agents-assistant check failed"
      );
    };
}
