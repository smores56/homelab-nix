{ config, inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  commonModule = config.flake.modules.nixos.agent-common;
  githubRepoSyncModule = config.flake.modules.nixos.github-repo-sync;

  brokerCaFile = ./files/gateway/github-broker-ca.pem;

  mkCaBundle =
    pkgs:
    pkgs.runCommand "agent-coding-ca-bundle.crt" { } ''
      cat ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt ${brokerCaFile} > "$out"
    '';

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

  guestGitConfigText = ''
    [core]
        excludesfile = ~/.config/git/ignore
    [ghq]
        root = ~/Repos
    [init]
        defaultBranch = main
  '';

  guestGitIgnoreText = ''
    .worktrees/
  '';

  guestWorktrunkConfigText = ''
    worktree-path = ".worktrees/{{ branch | sanitize }}"
    post-start = "wt step copy-ignored --require-include"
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
      gitConfigFile = pkgs.writeText "agent-coding-git-config" guestGitConfigText;
      gitIgnoreFile = pkgs.writeText "agent-coding-git-ignore" guestGitIgnoreText;
      worktrunkConfigFile = pkgs.writeText "agent-coding-worktrunk-config.toml" guestWorktrunkConfigText;
      beadsMetadataFile = pkgs.writeText "coding-beads-metadata.json" beadsMetadataText;
      beadsHttpTargetFile = pkgs.writeText "coding-beads-http-target.json" beadsHttpTargetText;
    in
    ''
      set -euo pipefail
      umask 077
      state=${state}
      ${installDir "0700" cfg.stateDir}
      ${installDir "0700" "${cfg.stateDir}/.config"}
      ${installDir "0700" "${cfg.stateDir}/.config/git"}
      ${installDir "0700" "${cfg.stateDir}/.config/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.config/opencode/plugins"}
      ${installDir "0700" "${cfg.stateDir}/.config/worktrunk"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell"}
      ${installDir "0700" "${cfg.stateDir}/.config/shell/opencode"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads/estate"}
      ${installDir "0700" "${cfg.stateDir}/.config/beads/estate/.beads"}
      ${installDir "0700" "${cfg.stateDir}/.ssh"}
      ${installDir "0700" "${cfg.stateDir}/workspace"}
      ${installDir "0700" "${cfg.stateDir}/Repos"}
      ${installDir "0700" "${cfg.stateDir}/.local"}
      ${installDir "0700" "${cfg.stateDir}/.local/bin"}

      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${configFile} "$state/.config/opencode/opencode.json"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${agentsFile} "$state/.config/opencode/AGENTS.md"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${gitConfigFile} "$state/.config/git/config"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${gitIgnoreFile} "$state/.config/git/ignore"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${worktrunkConfigFile} "$state/.config/worktrunk/config.toml"
      install -m 0555 -o ${cfg.user} -g ${cfg.group} ${./files/opencode/shell/opencode/bash} "$state/.config/shell/opencode/bash"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${beadsMetadataFile} "$state/.config/beads/estate/.beads/metadata.json"
      install -m 0444 -o ${cfg.user} -g ${cfg.group} ${beadsHttpTargetFile} "$state/.config/beads/estate/.beads/http_target.json"
      install -m 0400 -o ${cfg.user} -g ${cfg.group} ${sshFile} "$state/.ssh/config"
      rm -f -- "$state/.config/opencode/service.json"

      rm -rf -- "$state/.config/opencode/plugins/one-coordinator"
      cp -R -- ${./files/opencode/plugins/one-coordinator} "$state/.config/opencode/plugins/one-coordinator"
      chown -R ${owner} "$state/.config" "$state/.ssh" "$state/workspace" "$state/Repos" "$state/.local"
      chmod -R u+rwX,go-w "$state/.config" "$state/.ssh" "$state/workspace" "$state/Repos" "$state/.local"
    '';

  gitSetupText = ''
    ensure_instead_of() {
      local value="$1"
      if ! git config --global --get-all 'url.https://github.com/.insteadOf' 2>/dev/null | grep -Fqx -- "$value"; then
        git config --global --add 'url.https://github.com/.insteadOf' "$value"
      fi
    }
    gh auth setup-git --hostname github.com
    git config --global http.https://github.com/.proactiveAuth basic
    git config --global lfs.https://github.com/.access basic
    git config --global user.name 'OpenCode Agent'
    git config --global user.email 'sam@sammohr.dev'
    ensure_instead_of 'git@github.com:'
    ensure_instead_of 'ssh://git@github.com/'
  '';

  startText =
    cfg: package:
    ''
      set -euo pipefail
      export GH_TOKEN=brokered
      credentials="''${CREDENTIALS_DIRECTORY:?CREDENTIALS_DIRECTORY is not set}"
      password="$(cat "$credentials/${cfg.passwordCredential}")"
      export OPENCODE_SERVER_PASSWORD="$password"
      ${gitSetupText}
      token="$(cat "$credentials/BEADS_AUTH_TOKEN")"
      export BEADS_HTTP_TOKEN="${beadsHost}:${toString beadsPort}=$token"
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
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gh
          pkgs.git
          pkgs.gnugrep
        ];
        text = startText cfg cfg.package;
      };

      proxyEnv = lib.optionalAttrs (cfg.egressProxy != null) {
        HTTPS_PROXY = cfg.egressProxy;
        https_proxy = cfg.egressProxy;
        HTTP_PROXY = cfg.egressProxy;
        http_proxy = cfg.egressProxy;
      };
      noProxy = lib.concatStringsSep "," cfg.noProxy;
      caBundle = mkCaBundle pkgs;
      beads = pkgs.callPackage ../../packages/beads/package.nix { };
      runtimePackages = [
        cfg.package
        beads
        pkgs.agent-browser
        pkgs.git
        pkgs.git-lfs
        pkgs.gh
        pkgs.ghq
        pkgs.worktrunk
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
      imports = [ githubRepoSyncModule ];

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
            "github.com"
            "sdlc"
          ];
          description = "Proxy bypass list for local gateway, browser, model and brokered GitHub hosts.";
        };

        githubBrokerHosts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "api.github.com"
            "github.com"
            "uploads.github.com"
            "lfs.github.com"
            "codeload.github.com"
          ];
          description = "Gateway-owned GitHub hostnames mapped to agent-gateway in /etc/hosts.";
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

        networking.extraHosts = lib.concatMapStrings (host: "10.0.0.22 ${host}\n") cfg.githubBrokerHosts;
        security.pki.certificateFiles = [ brokerCaFile ];

        programs.git.enable = true;
        programs.git.lfs.enable = true;

        homelab.githubRepoSync = {
          enable = true;
          user = cfg.user;
          group = cfg.group;
          home = cfg.stateDir;
          mirror = "/srv/github";
        };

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
              GH_TOKEN = "brokered";
              GIT_TERMINAL_PROMPT = "0";
              SSL_CERT_FILE = "${caBundle}";
              GIT_SSL_CAINFO = "${caBundle}";
              CURL_CA_BUNDLE = "${caBundle}";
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
  shellWrapper = builtins.readFile ./files/opencode/shell/opencode/bash;
in
{
  guests.agent-coding = {
    address = "10.0.0.20";
    port = 49374;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    hostModule = {
      systemd.services."microvm@agent-coding".wants = [ "install-microvm-agent-coding.service" ];
      homelab.storage.stateDirs = [
        {
          path = "/var/lib/state/agent/coding";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
      ];
      homelab.backups.jobs.agent-coding = {
        sources = [ "/state/agent/coding" ];
        excludes = [
          "/state/agent/coding/.local/share/mise"
          "/state/agent/coding/.cache"
          "/state/agent/coding/.local/state/mise"
        ];
      };
      homelab.guestNetwork.mesh = [
        {
          from = "agent-coding";
          to = "agent-gateway";
          ports = [
            18011
            18012
            443
          ];
        }
        {
          from = "agent-coding";
          to = "agent-browser";
          ports = [ 9222 ];
        }
        {
          from = "agent-coding";
          to = "inference";
          ports = [ 8080 ];
        }
        {
          from = "agent-coding";
          to = "warpgate";
          ports = [ 2222 ];
        }
        {
          from = "agent-coding";
          to = "${beadsHost}";
          ports = [ beadsPort ];
        }
      ];
      homelab.tailscaleServe.routes = [
        {
          service = "svc:agent";
          target = "http://10.0.0.20:49374";
        }
      ];
    };
    module =
      { ... }:
      {
        imports = [ codingModule commonModule ];
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/agent/coding";
            mountPoint = "/var/lib/state/agent/coding";
          }
          {
            proto = "virtiofs";
            tag = "documents";
            source = "/var/home/smores/Documents";
            mountPoint = "/var/home/smores/Documents";
          }
          {
            proto = "virtiofs";
            tag = "github-mirror";
            source = "/var/srv/github/github/repositories";
            mountPoint = "/srv/github";
            readOnly = true;
          }
        ];
        homelab.agents.coding.warpgateHost = "warpgate";
        networking.extraHosts = "10.0.0.9 sdlc\n";
      };
    credentials.password = {
      credential = "OPENCODE_SERVER_PASSWORD";
      sopsFile = ../../secrets/smortress/agent-coding.yaml;
      key = "agent-coding-password";
      format = "yaml";
    };
    credentials.sdlc-token = {
      credential = "BEADS_AUTH_TOKEN";
      sopsFile = ../../secrets/smortress/sdlc.yaml;
      key = "beads-auth-token";
      format = "yaml";
    };
  };

  flake.modules.nixos.agent-coding = codingModule;

  perSystem = { pkgs, ... }:
    let
      guestCfg = inputs.self.nixosConfigurations.agent-coding.config;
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
      hostSecret = hostCfg.sops.secrets."agent-coding-password";
      caBundle = mkCaBundle pkgs;
      hostSdlcSecret = hostCfg.sops.secrets."agent-coding-sdlc-token" or null;
      backupExcludes = [
        "/state/agent/coding/.local/share/mise"
        "/state/agent/coding/.cache"
        "/state/agent/coding/.local/state/mise"
      ];
      prepare = prepareText pkgs cfg;
      shellWrapperTest = pkgs.runCommand "check-agent-coding-shell" { } ''
        set -eu
        mkdir -p fakebin home/.config/shell/opencode
        cp ${./files/opencode/shell/opencode/bash} home/.config/shell/opencode/bash
        cat > fakebin/wt <<EOF
        #!${pkgs.bash}/bin/bash
        printf '%s\n' 'wt() { echo integrated; }'
        EOF
        chmod +x fakebin/wt
        got=$(HOME=$PWD/home PATH=$PWD/fakebin:${pkgs.bash}/bin ${pkgs.bash}/bin/bash home/.config/shell/opencode/bash -c 'wt')
        test "$got" = integrated
        got=$(HOME=$PWD/home PATH=${pkgs.bash}/bin ${pkgs.bash}/bin/bash home/.config/shell/opencode/bash -c 'echo ok' 2>err)
        test "$got" = ok
        test ! -s err
        touch $out
      '';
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
          (parsed.worktree.directory == ".worktrees")
          (parsed.mcp.servers."agent-tools".url == "http://gateway.test:18011/coding/mcp")
          (parsed.mcp.servers."agent-tools".oauth == false)
          (parsed.shell == "{env:HOME}/.config/shell/opencode/bash")
          (lib.hasInfix "root = ~/Repos" guestGitConfigText)
          (lib.hasInfix "excludesfile = ~/.config/git/ignore" guestGitConfigText)
          (lib.hasInfix "defaultBranch = main" guestGitConfigText)
          (lib.hasInfix ".worktrees/" guestGitIgnoreText)
          (lib.hasInfix "worktree-path = \".worktrees/{{ branch | sanitize }}\"" guestWorktrunkConfigText)
          (lib.hasInfix "wt step copy-ignored --require-include" guestWorktrunkConfigText)
          (lib.hasInfix "agent-coding-git-config \"$state/.config/git/config\"" prepare)
          (lib.hasInfix "agent-coding-git-ignore \"$state/.config/git/ignore\"" prepare)
          (lib.hasInfix "agent-coding-worktrunk-config.toml \"$state/.config/worktrunk/config.toml\"" prepare)
          (lib.hasInfix
            ''exec bash -c "if command -v wt >/dev/null 2>&1; then eval \"\$(wt config shell init bash)\"; fi''\n$2"''
            shellWrapper)
          (lib.any (p: (p.pname or "") == "ghq") coding.systemd.services.opencode-coding.path)
          (lib.any (p: (p.pname or "") == "worktrunk") coding.systemd.services.opencode-coding.path)
          (lib.hasInfix "/var/lib/state/agent/coding/Repos" prepare)
          (lib.hasInfix "$state/Repos" prepare)
          (lib.hasInfix "cp -R --" prepare)
          (lib.hasInfix "plugins/one-coordinator" prepare)
          (lib.hasInfix "serve --hostname 0.0.0.0 --port 49374" start)
          (lib.hasInfix "OPENCODE_SERVER_PASSWORD" start)
          (lib.hasInfix "export GH_TOKEN=brokered" start)
          (lib.hasInfix "gh auth setup-git --hostname github.com" start)
          (lib.hasInfix "http.https://github.com/.proactiveAuth basic" start)
          (lib.hasInfix "lfs.https://github.com/.access basic" start)
          (lib.hasInfix "git config --global user.name 'OpenCode Agent'" start)
          (lib.hasInfix "git config --global user.email 'sam@sammohr.dev'" start)
          (lib.hasInfix "url.https://github.com/.insteadOf" start)
          (lib.hasInfix "git@github.com:" start)
          (lib.hasInfix "ssh://git@github.com/" start)
          (lib.hasInfix "BEADS_AUTH_TOKEN" start)
          (lib.hasInfix "BEADS_HTTP_TOKEN=\"${beadsHost}:${toString beadsPort}=" start)
          (coding.systemd.services.opencode-coding.serviceConfig.ImportCredential == [
            "OPENCODE_SERVER_PASSWORD"
            "BEADS_AUTH_TOKEN"
          ])
          (coding.systemd.services ? github-repo-sync)
          (coding.systemd.services.github-repo-sync.serviceConfig.User == "coding")
          (coding.systemd.services.github-repo-sync.environment.HOME == "/var/lib/state/agent/coding")
          (coding.systemd.services.github-repo-sync.environment.GITHUB_REPO_SYNC_MIRROR == "/srv/github")
          (coding.systemd.timers ? github-repo-sync)
          (coding.systemd.services.opencode-coding.environment.AGENT_BROWSER_CDP == "http://10.0.0.23:9222")
          (coding.systemd.services.opencode-coding.environment.GH_TOKEN == "brokered")
          (coding.systemd.services.opencode-coding.environment.GIT_TERMINAL_PROMPT == "0")
          (coding.systemd.services.opencode-coding.environment.SSL_CERT_FILE == "${caBundle}")
          (coding.systemd.services.opencode-coding.environment.GIT_SSL_CAINFO == "${caBundle}")
          (coding.systemd.services.opencode-coding.environment.CURL_CA_BUNDLE == "${caBundle}")
          (coding.systemd.services.opencode-coding.environment.HTTPS_PROXY == "http://agent-gateway:18012")
          (coding.systemd.services.opencode-coding.environment.BEADS_DIR == "/var/lib/state/agent/coding/.config/beads/estate/.beads")
          (coding.systemd.services.opencode-coding.environment.BEADS_HTTP_ALLOW_INSECURE == "${beadsHost}:${toString beadsPort}")
          (lib.hasInfix "agent-browser" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.hasInfix "10.0.0.23" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.hasInfix "github.com" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.elem "github.com" cfg.noProxy)
          (!lib.elem "api.github.com" cfg.noProxy)
          (!lib.elem "lfs.github.com" cfg.noProxy)
          (cfg.githubBrokerHosts == [
            "api.github.com"
            "github.com"
            "uploads.github.com"
            "lfs.github.com"
            "codeload.github.com"
          ])
          (coding.programs.git.enable == true)
          (coding.programs.git.lfs.enable == true)
          (lib.hasInfix "[filter \"lfs\"]" coding.environment.etc.gitconfig.text)
          (lib.hasInfix "git-lfs clean -- %f" coding.environment.etc.gitconfig.text)
          (lib.hasInfix "git-lfs filter-process" coding.environment.etc.gitconfig.text)
          (lib.hasInfix "sdlc" coding.systemd.services.opencode-coding.environment.NO_PROXY)
          (lib.any (p: lib.hasPrefix "bash" (p.pname or "")) coding.systemd.services.opencode-coding.path)
          (lib.any (p: (p.pname or "") == "agent-browser") coding.systemd.services.opencode-coding.path)
          (lib.any (p: (p.pname or "") == "git-lfs") coding.systemd.services.opencode-coding.path)
          (lib.any (p: (p.pname or "") == "gh") coding.systemd.services.opencode-coding.path)
          (lib.any (p: lib.hasSuffix "github-broker-ca.pem" (toString p)) coding.security.pki.certificateFiles)
          (lib.any (p: (p.pname or "") == "beads") coding.systemd.services.opencode-coding.path)
          (lib.hasInfix ".config/beads/estate/.beads/metadata.json" (prepareText pkgs cfg))
          (lib.hasInfix ".config/beads/estate/.beads/http_target.json" (prepareText pkgs cfg))
          (lib.hasInfix "http://sdlc:49380" beadsHttpTargetText)
          (lib.hasInfix "\"backend\": \"http\"" beadsMetadataText)
          (lib.elem 49374 coding.networking.firewall.allowedTCPPorts)
          (lib.elem "/var/lib/state/agent/coding" coding.systemd.services.opencode-coding.unitConfig.RequiresMountsFor)
          (lib.hasInfix "HostName access.test" (sshConfigText cfg))
          (lib.hasInfix "Port 2222" (sshConfigText cfg))
          (lib.hasInfix "User agent:%n" (sshConfigText cfg))
          (lib.hasInfix "IdentityFile ~/.ssh/id_ed25519_warpgate" (sshConfigText cfg))
          (lib.hasInfix "http://gateway.test:18011/coding/mcp" agents)
          (!lib.hasInfix "http://agent-gateway:18011/coding/mcp" agents)
          (!lib.hasInfix "@GATEWAY_MCP_URL@" agents)
          (lib.hasInfix "smores56/homelab-nix" agents)
          (lib.hasInfix "brokered" agents)
          (lib.hasInfix "gh auth login" agents)
          (lib.hasInfix "gh pr create" agents)
          (lib.hasInfix "required check `check`" agents)
          (lib.hasInfix "gh pr merge --squash" agents)
          (lib.hasInfix "overrides the generic personal-repo" agents)
          (lib.hasInfix "other repositories are not available" agents)
          (lib.hasInfix "`search` tool" agents)
          (!lib.hasInfix "not installed and there is no GitHub PAT" agents)
          (lib.all (tool: !lib.hasInfix tool agents) [
            "get_me"
            "get_file_contents"
            "push_files"
            "create_or_update_file"
            "create_pull_request"
            "update_pull_request"
            "merge_pull_request"
            "issue_read"
            "issue_write"
            "list_issue_types"
          ])
          (!lib.hasInfix "AGENT_CODING_GITHUB_TOKEN" agents)
          (!lib.hasInfix "agent-coding-github-token" agents)
          (credentialFiles.OPENCODE_SERVER_PASSWORD == "/run/secrets/agent-coding-password")
          (builtins.attrNames credentialFiles == [ "BEADS_AUTH_TOKEN" "OPENCODE_SERVER_PASSWORD" ])
          (!(builtins.hasAttr "AGENT_CODING_GITHUB_TOKEN" credentialFiles))
          (!(builtins.hasAttr "AGENT_GITHUB_BROKER_CA_KEY" credentialFiles))
          (!lib.hasInfix "BEGIN PRIVATE KEY" (builtins.toJSON credentialFiles))
          (!lib.hasInfix "AGENT_CODING_GITHUB_TOKEN" (builtins.toJSON coding.systemd.services.opencode-coding.environment))
          (!lib.hasInfix "AGENT_GITHUB_BROKER_CA_KEY" (builtins.toJSON coding.systemd.services.opencode-coding.environment))
          (!lib.hasInfix "agent-github-broker-ca-key" (builtins.toJSON coding.systemd.services.opencode-coding.environment))
          (!lib.hasInfix "AGENT_CODING_GITHUB_TOKEN" start)
          (!lib.hasInfix "AGENT_GITHUB_BROKER_CA_KEY" start)
          (!lib.hasInfix "BEGIN PRIVATE KEY" start)
          (credentialFiles.BEADS_AUTH_TOKEN == "/run/secrets/agent-coding-sdlc-token")
          (hostSdlcSecret != null
            && hostSdlcSecret.key == "beads-auth-token"
            && hostSdlcSecret.format == "yaml"
            && hostSdlcSecret.owner == "microvm"
            && hostSdlcSecret.mode == "0400"
            && hostSdlcSecret.restartUnits == [ "microvm@agent-coding.service" ]
            && lib.hasSuffix "secrets/smortress/sdlc.yaml" (toString hostSdlcSecret.sopsFile))
          (lib.all (host: lib.hasInfix host guestCfg.networking.extraHosts) [
            "10.0.0.22 agent-gateway"
            "10.0.0.23 agent-browser"
            "10.0.0.24 inference"
            "10.0.0.50 warpgate"
            "10.0.0.22 api.github.com"
            "10.0.0.22 github.com"
            "10.0.0.22 uploads.github.com"
            "10.0.0.22 lfs.github.com"
            "10.0.0.22 codeload.github.com"
            "10.0.0.9 sdlc"
          ])
          (lib.elem "install-microvm-agent-coding.service" hostCfg.systemd.services."microvm@agent-coding".wants)
          (lib.elem "d /var/lib/state/agent/coding 0750 1000 1000 -" hostCfg.systemd.tmpfiles.rules)
          (hostCfg.services.restic.backups.agent-coding-r2.paths == [ "/state/agent/coding" ])
          (lib.all (exclude: lib.elem exclude hostCfg.services.restic.backups.agent-coding-r2.exclude) backupExcludes)
          (lib.all (rule: lib.hasInfix rule hostCfg.networking.firewall.extraForwardRules) [
            (meshRule "agent-coding" "agent-gateway" [ 18011 18012 443 ])
            (meshRule "agent-coding" "agent-browser" [ 9222 ])
            (meshRule "agent-coding" "inference" [ 8080 ])
            (meshRule "agent-coding" "warpgate" [ 2222 ])
            (meshRule "agent-coding" "sdlc" [ 49380 ])
          ])
          (lib.any (
            m: m.from == "agent-coding" && m.to == "agent-gateway" && m.ports == [ 18011 18012 443 ]
          ) hostCfg.homelab.guestNetwork.mesh)
          (lib.all (
            m: !(m.from != "agent-coding" && m.to == "agent-gateway" && lib.elem 443 m.ports)
          ) hostCfg.homelab.guestNetwork.mesh)
          (lib.any (r: r.service == "svc:agent" && r.target == "http://10.0.0.20:49374") hostCfg.homelab.tailscaleServe.routes)
          (hostSecret.key == "agent-coding-password")
          (hostSecret.format == "yaml")
          (hostSecret.owner == "microvm")
          (hostSecret.mode == "0400")
          (hostSecret.restartUnits == [ "microvm@agent-coding.service" ])
          (lib.hasSuffix "secrets/smortress/agent-coding.yaml" (toString hostSecret.sopsFile))
        ];
    in
    {
      checks.agents-coding = pkgs.runCommand "check-agents-coding" {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.gnugrep
        ];
      } (
        if ok then
          ''
            set -euo pipefail
            cat ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt ${brokerCaFile} > expected-bundle.crt
            test "$(sha256sum < expected-bundle.crt)" = "$(sha256sum < ${caBundle})"
            mkdir -p fakebin home
            cat > fakebin/gh <<'FAKE_GH'
            #!${pkgs.bash}/bin/bash
            set -euo pipefail
            if [ "$#" -ne 4 ] || [ "$1" != auth ] || [ "$2" != setup-git ] || [ "$3" != --hostname ] || [ "$4" != github.com ]; then
              echo "unexpected gh invocation: $*" >&2
              exit 1
            fi
            if [ "''${GH_TOKEN:-}" != brokered ]; then
              echo "gh setup-git ran without dummy GH_TOKEN" >&2
              exit 1
            fi
            state="$HOME/fake-git-state"
            printf 'gh\n' >> "$HOME/gh-calls"
            if ! grep -Fqx 'credential.https://github.com.helper|!fake-gh auth git-credential' "$state" 2>/dev/null; then
              printf 'credential.https://github.com.helper|!fake-gh auth git-credential\n' >> "$state"
            fi
            FAKE_GH
            cat > fakebin/git <<'FAKE_GIT'
            #!${pkgs.bash}/bin/bash
            set -euo pipefail
            state="$HOME/fake-git-state"
            if [ "$#" -lt 3 ] || [ "$1" != config ] || [ "$2" != --global ]; then
              echo "unexpected git invocation: $*" >&2
              exit 1
            fi
            shift 2
            cmd="$1"
            shift
            case "$cmd" in
              --get-all)
                key="$1"
                [ -f "$state" ] || exit 1
                found=1
                while IFS='|' read -r k v; do
                  if [ "$k" = "$key" ]; then
                    printf '%s\n' "$v"
                    found=0
                  fi
                done < "$state"
                exit "$found"
                ;;
              --add)
                printf '%s|%s\n' "$1" "$2" >> "$state"
                ;;
              *)
                key="$cmd"
                value="$1"
                if [ -f "$state" ] && grep -Fqx "$key|$value" "$state"; then
                  exit 0
                fi
                if [ -f "$state" ]; then
                  grep -vF "$key|" "$state" > "$state.tmp" || true
                  mv "$state.tmp" "$state"
                fi
                printf '%s|%s\n' "$key" "$value" >> "$state"
                ;;
            esac
            FAKE_GIT
            chmod +x fakebin/gh fakebin/git
            export HOME="$PWD/home"
            export GH_TOKEN=brokered
            export PATH="$PWD/fakebin:$PATH"
            ${gitSetupText}
            cp "$HOME/fake-git-state" state-first
            cp "$HOME/gh-calls" gh-first
            ${gitSetupText}
            cmp state-first "$HOME/fake-git-state"
            test "$(wc -l < "$HOME/gh-calls")" -eq 2
            grep -Fqx 'http.https://github.com/.proactiveAuth|basic' "$HOME/fake-git-state"
            grep -Fqx 'lfs.https://github.com/.access|basic' "$HOME/fake-git-state"
            test "$(grep -c '^lfs.https://github.com/.access|' "$HOME/fake-git-state")" -eq 1
            grep -Fqx 'user.name|OpenCode Agent' "$HOME/fake-git-state"
            grep -Fqx 'user.email|sam@sammohr.dev' "$HOME/fake-git-state"
            test "$(grep -c '^user.name|' "$HOME/fake-git-state")" -eq 1
            test "$(grep -c '^user.email|' "$HOME/fake-git-state")" -eq 1
            grep -Fqx 'url.https://github.com/.insteadOf|git@github.com:' "$HOME/fake-git-state"
            grep -Fqx 'url.https://github.com/.insteadOf|ssh://git@github.com/' "$HOME/fake-git-state"
            grep -Fqx 'credential.https://github.com.helper|!fake-gh auth git-credential' "$HOME/fake-git-state"
            test "$(grep -c '^url.https://github.com/.insteadOf|' "$HOME/fake-git-state")" -eq 2
            touch $out
          ''
        else
          throw "agents-coding check failed"
      );
      checks.agents-coding-shell = shellWrapperTest;
    };
}
