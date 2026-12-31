{ config, inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  commonModule = config.flake.modules.nixos.agent-common;

  agentGatewaySecretsFile = ../../secrets/smortress/agent-gateway.yaml;
  # The CA key is seeded into SOPS after this lands; declaring it before it
  # exists would fail global SOPS validation.
  sopsYamlHasKey =
    key:
    lib.any (
      line: lib.hasPrefix "${key}:" (lib.removeSuffix "\r" line)
    ) (lib.splitString "\n" (builtins.readFile agentGatewaySecretsFile));
  brokerCaKeyPresent = sopsYamlHasKey "agent-github-broker-ca-key";

  assistantToolNames = [
    "immich_album_list"
    "immich_album_create"
    "immich_album_rename"
    "immich_album_delete"
    "immich_album_add_asset"
    "immich_album_remove_asset"
    "immich_asset_search"
    "search"
  ];

  codingToolNames = [
    "get_me"
    "get_file_contents"
    "search_code"
    "search_commits"
    "search_repositories"
    "search_issues"
    "search_pull_requests"
    "get_commit"
    "list_commits"
    "list_branches"
    "create_branch"
    "push_files"
    "create_or_update_file"
    "delete_file"
    "create_pull_request"
    "update_pull_request"
    "update_pull_request_branch"
    "pull_request_read"
    "list_pull_requests"
    "pull_request_review_write"
    "add_comment_to_pending_review"
    "add_reply_to_pull_request_comment"
    "merge_pull_request"
    "issue_read"
    "issue_write"
    "list_issues"
    "add_issue_comment"
    "update_issue_comment"
    "update_issue_status"
    "sub_issue_write"
    "get_label"
    "list_issue_fields"
    "list_issue_types"
    "search"
  ];

  egressHostNames = [
    "agent.tinyfish.ai"
    "api.tinyfish.ai"
    "github.com"
    "api.github.com"
    "codeload.github.com"
    "raw.githubusercontent.com"
    "objects.githubusercontent.com"
    "release-assets.githubusercontent.com"
    "accounts.firefox.com"
    "api.accounts.firefox.com"
    "oauth.accounts.firefox.com"
    "profile.accounts.firefox.com"
    "token.services.mozilla.com"
    "sync-1.services.mozilla.com"
    "firefox.settings.services.mozilla.com"
    "content-signature-2.cdn.mozilla.net"
    "opencode.ai"
    "models.opencode.ai"
    "cache.nixos.org"
  ];

  disabledAdmin = {
    adminAddr = "off";
    readinessAddr = "off";
    statsAddr = "off";
    storage.mode = "readOnly";
    session.key = "disabled";
  };

  authRules = tools: map (name: {
    allow = ''mcp.tool.name == "${name}"'';
  }) tools;

  gitSmartHttpPathRegex = "^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\\.git)?/(?:info/refs|git-upload-pack|git-receive-pack)$";
  gitLfsPathRegex = "^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\\.git)?/info/lfs/objects/(?:batch|[0-9a-fA-F]+(?:/verify)?)$";
  gitLfsLockVerifyPathRegex = "^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\\.git)?/info/lfs/locks/verify$";

  githubGitMatches = [
    {
      path.regex = gitSmartHttpPathRegex;
      method = "GET";
    }
    {
      path.regex = gitSmartHttpPathRegex;
      method = "POST";
    }
    {
      path.regex = gitLfsPathRegex;
      method = "GET";
    }
    {
      path.regex = gitLfsPathRegex;
      method = "POST";
    }
    {
      path.regex = gitLfsLockVerifyPathRegex;
      method = "POST";
    }
  ];

  uploadsReleaseAssetPathRegex = "^/repos/smores56/homelab-nix/releases/[0-9]+/assets$";
  uploadsUserAttachmentPathRegex = "^/user-attachments/assets$";

  githubUploadsMatches = [
    {
      path.regex = uploadsReleaseAssetPathRegex;
      method = "POST";
    }
    {
      path.regex = uploadsUserAttachmentPathRegex;
      method = "POST";
    }
  ];

  lfsVerifyPathRegex = "^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/objects/[0-9a-fA-F]+/verify$";

  githubLfsVerifyMatches = [
    {
      path.regex = lfsVerifyPathRegex;
      method = "POST";
    }
  ];

  mkBrokerConfig =
    cfg:
    let
      backendAuth = header: prefix: file: {
        credentials = [
          {
            location.header = {
              name = header;
              inherit prefix;
            };
            key.file = file;
          }
        ];
      };
      immichTarget = {
        name = "immich";
        openapi = {
          schema.file = ./files/gateway/immich.openapi.json;
          host = cfg.immichHost;
        };
        policies = {
          backendAuth = backendAuth "x-api-key" "" "__IMMICH_API_KEY_FILE__";
          requestHeaderModifier.set.Host = cfg.immichHostHeader;
        };
      };
      githubTarget = {
        name = "github";
        mcp.host = "http://${cfg.upstreamListenAddress}:${toString cfg.githubPort}/mcp";
        policies.backendAuth = backendAuth "Authorization" "Bearer " "__GITHUB_TOKEN_FILE__";
      };
      tinyfishTarget = {
        name = "tinyfish";
        mcp.host = "http://${cfg.upstreamListenAddress}:${toString cfg.tinyfishPort}/mcp";
        policies.backendAuth = backendAuth "Authorization" "Bearer " "__TINYFISH_API_KEY_FILE__";
      };
      githubApiRoute = {
        gateways = [ "githubBroker" ];
        hostnames = [ "api.github.com" ];
        backends = [
          {
            host = "api.github.com:443";
            policies = {
              backendTLS.hostname = "api.github.com";
              requestHeaderModifier.set.Host = "api.github.com";
              backendAuth = backendAuth "Authorization" "Bearer " "__GITHUB_TOKEN_FILE__";
            };
          }
        ];
      };
      githubGitRoute = {
        gateways = [ "githubBroker" ];
        hostnames = [ "github.com" ];
        matches = githubGitMatches;
        backends = [
          {
            host = "github.com:443";
            policies = {
              backendTLS.hostname = "github.com";
              requestHeaderModifier.set.Host = "github.com";
              backendAuth = backendAuth "Authorization" "Basic " "__GITHUB_BASIC_TOKEN_FILE__";
            };
          }
        ];
      };
      githubUploadsRoute = {
        gateways = [ "githubBroker" ];
        hostnames = [ "uploads.github.com" ];
        matches = githubUploadsMatches;
        backends = [
          {
            host = "uploads.github.com:443";
            policies = {
              backendTLS.hostname = "uploads.github.com";
              requestHeaderModifier.set.Host = "uploads.github.com";
              backendAuth = backendAuth "Authorization" "Bearer " "__GITHUB_TOKEN_FILE__";
            };
          }
        ];
      };
      githubLfsVerifyRoute = {
        gateways = [ "githubBroker" ];
        hostnames = [ "lfs.github.com" ];
        matches = githubLfsVerifyMatches;
        backends = [
          {
            host = "lfs.github.com:443";
            policies = {
              backendTLS.hostname = "lfs.github.com";
              requestHeaderModifier.set.Host = "lfs.github.com";
            };
          }
        ];
      };
      githubCodeloadRoute = {
        gateways = [ "githubBroker" ];
        hostnames = [ "codeload.github.com" ];
        backends = [
          {
            host = "codeload.github.com:443";
            policies = {
              backendTLS.hostname = "codeload.github.com";
              requestHeaderModifier.set.Host = "codeload.github.com";
            };
          }
        ];
      };
    in
    {
      config = disabledAdmin;
      gateways = {
        mcp = {
          port = cfg.mcpPort;
          bindAddress = cfg.listenAddress;
        };
        githubBroker = {
          port = cfg.githubBrokerPort;
          bindAddress = "0.0.0.0";
          tls = {
            mode = "dynamicCa";
            cert = "${./files/gateway/github-broker-ca.pem}";
            key = "__GITHUB_CA_KEY_FILE__";
          };
        };
      };
      routes = [
        githubApiRoute
        githubGitRoute
        githubUploadsRoute
        githubLfsVerifyRoute
        githubCodeloadRoute
      ];
      mcp = {
        gateways = [ "mcp" ];
        prefixMode = "never";
        endpoints = [
          {
            path = "/assistant/mcp";
            targets = [
              immichTarget
              tinyfishTarget
            ];
            policies.mcpAuthorization.rules = authRules cfg.assistantTools;
          }
          {
            path = "/coding/mcp";
            targets = [
              githubTarget
              tinyfishTarget
            ];
            policies.mcpAuthorization.rules = authRules cfg.codingTools;
          }
        ];
      };
    };

  mkEgressConfig =
    cfg:
    {
      config = disabledAdmin;
      gateways = {
        egress = {
          port = cfg.proxyPort;
          bindAddress = cfg.proxyListenAddress;
        };
        github = {
          port = cfg.githubPort;
          bindAddress = cfg.upstreamListenAddress;
        };
        tinyfish = {
          port = cfg.tinyfishPort;
          bindAddress = cfg.upstreamListenAddress;
        };
      };
      frontendPolicies.connect.mode = "route";
      routes =
        map (
          host:
          {
            gateways = [ "egress" ];
            hostnames = [ host ];
            backends = [
              {
                host = "${host}:${toString cfg.upstreamTlsPort}";
              }
            ];
          }
        ) cfg.egressHosts
        ++ [
          {
            gateways = [ "github" ];
            matches = [
              {
                path.exact = "/mcp";
              }
            ];
            backends = [
              {
                host = "${cfg.githubUpstreamHost}:${toString cfg.upstreamTlsPort}";
                policies = {
                  backendTLS.hostname = cfg.githubUpstreamHost;
                  requestHeaderModifier.set.Host = cfg.githubUpstreamHost;
                };
              }
            ];
          }
          {
            gateways = [ "tinyfish" ];
            matches = [
              {
                path.exact = "/mcp";
              }
            ];
            backends = [
              {
                host = "${cfg.tinyfishUpstreamHost}:${toString cfg.upstreamTlsPort}";
                policies = {
                  backendTLS.hostname = cfg.tinyfishUpstreamHost;
                  requestHeaderModifier.set.Host = cfg.tinyfishUpstreamHost;
                };
              }
            ];
          }
        ];
    };

  brokerStartText =
    cfg: template:
    ''
      set -euo pipefail
      umask 077
      credentials="''${CREDENTIALS_DIRECTORY:?CREDENTIALS_DIRECTORY is not set}"
      runtime="''${RUNTIME_DIRECTORY:?RUNTIME_DIRECTORY is not set}"
      config="$runtime/config.yaml"
      basic_token="$runtime/github-basic-token"
      pat="$(cat "$credentials/${cfg.githubTokenCredential}")"
      printf 'x-access-token:%s' "$pat" | base64 -w0 > "$basic_token"
      chmod 0600 "$basic_token"
      sed \
        -e "s|__IMMICH_API_KEY_FILE__|$credentials/${cfg.immichApiKeyCredential}|g" \
        -e "s|__GITHUB_TOKEN_FILE__|$credentials/${cfg.githubTokenCredential}|g" \
        -e "s|__GITHUB_BASIC_TOKEN_FILE__|$basic_token|g" \
        -e "s|__GITHUB_CA_KEY_FILE__|$credentials/${cfg.githubBrokerCaKeyCredential}|g" \
        -e "s|__TINYFISH_API_KEY_FILE__|$credentials/${cfg.tinyfishApiKeyCredential}|g" \
        ${template} > "$config"
      exec ${lib.getExe cfg.package} --file "$config"
    '';

  gatewayModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.gateway;
      yaml = pkgs.formats.yaml { };
      brokerConfig = mkBrokerConfig cfg;
      egressConfig = mkEgressConfig cfg;
      brokerTemplate = yaml.generate "agentgateway-broker.yaml" brokerConfig;
      egressFile = yaml.generate "agentgateway-egress.yaml" egressConfig;
      brokerStart = pkgs.writeShellApplication {
        name = "agentgateway-broker-start";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnused
        ];
        text = brokerStartText cfg brokerTemplate;
      };
      commonServiceConfig = {
        DynamicUser = true;
        Restart = "on-failure";
        RestartSec = 5;
        TimeoutStartSec = 120;
        SuccessExitStatus = [ 143 ];
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        CapabilityBoundingSet = [ "" ];
        AmbientCapabilities = [ "" ];
        LockPersonality = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
          "AF_NETLINK"
        ];
        SystemCallArchitectures = "native";
      };
    in
    {
      options.homelab.agents.gateway = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the agentgateway MCP broker and egress proxy services.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage ../../packages/agentgateway/package.nix { };
          description = "agentgateway package.";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "MCP broker listen address.";
        };

        mcpPort = lib.mkOption {
          type = lib.types.port;
          default = 18011;
          description = "MCP broker port (/assistant/mcp and /coding/mcp).";
        };

        proxyListenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Egress CONNECT proxy listen address.";
        };

        proxyPort = lib.mkOption {
          type = lib.types.port;
          default = 18012;
          description = "Egress CONNECT proxy port for agents.";
        };

        upstreamListenAddress = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Loopback address for broker-to-egress MCP upstream listeners.";
        };

        githubPort = lib.mkOption {
          type = lib.types.port;
          default = 18016;
          description = "Internal GitHub MCP upstream port.";
        };

        githubBrokerPort = lib.mkOption {
          type = lib.types.port;
          default = 443;
          description = "GitHub ingress broker HTTPS port.";
        };

        tinyfishPort = lib.mkOption {
          type = lib.types.port;
          default = 18017;
          description = "Internal TinyFish MCP upstream port.";
        };

        immichHost = lib.mkOption {
          type = lib.types.str;
          default = "10.0.0.2:2283";
          description = "Immich server host:port reached from the gateway guest.";
        };

        immichHostHeader = lib.mkOption {
          type = lib.types.str;
          default = "immich-server:2283";
          description = "Host header rewritten on Immich requests.";
        };

        githubUpstreamHost = lib.mkOption {
          type = lib.types.str;
          default = "api.githubcopilot.com";
          description = "GitHub MCP upstream TLS host.";
        };

        tinyfishUpstreamHost = lib.mkOption {
          type = lib.types.str;
          default = "agent.tinyfish.ai";
          description = "TinyFish MCP upstream TLS host.";
        };

        upstreamTlsPort = lib.mkOption {
          type = lib.types.port;
          default = 443;
          description = "Upstream HTTPS port for MCP and CONNECT routes.";
        };

        immichApiKeyCredential = lib.mkOption {
          type = lib.types.str;
          default = "AGENT_IMMICH_API_KEY";
          description = "Systemd credential name for the Immich API key.";
        };

        githubTokenCredential = lib.mkOption {
          type = lib.types.str;
          default = "AGENT_CODING_GITHUB_TOKEN";
          description = "Systemd credential name for the coding GitHub token.";
        };

        githubBrokerCaKeyCredential = lib.mkOption {
          type = lib.types.str;
          default = "AGENT_GITHUB_BROKER_CA_KEY";
          description = "Systemd credential name for the GitHub ingress broker CA private key.";
        };

        tinyfishApiKeyCredential = lib.mkOption {
          type = lib.types.str;
          default = "AGENT_TINYFISH_API_KEY";
          description = "Systemd credential name for the TinyFish API key.";
        };

        assistantTools = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = assistantToolNames;
          description = "Per-tool allow list for /assistant/mcp.";
        };

        codingTools = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = codingToolNames;
          description = "Per-tool allow list for /coding/mcp.";
        };

        egressHosts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = egressHostNames;
          description = "TLS-SNI CONNECT allowlist hosts (and their paths) for the egress proxy.";
        };
      };

      config = lib.mkIf cfg.enable {
        networking.firewall.allowedTCPPorts = [
          cfg.mcpPort
          cfg.proxyPort
          cfg.githubBrokerPort
        ];

        systemd.services.agentgateway = {
          description = "agentgateway MCP broker (Immich, GitHub and TinyFish tools)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = commonServiceConfig // {
            ExecStart = "${brokerStart}/bin/agentgateway-broker-start";
            RuntimeDirectory = "agentgateway";
            RuntimeDirectoryMode = "0700";
            CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
            AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
            ImportCredential = [
              cfg.immichApiKeyCredential
              cfg.githubTokenCredential
              cfg.tinyfishApiKeyCredential
              cfg.githubBrokerCaKeyCredential
            ];
          };
        };

        systemd.services.agentgateway-egress = {
          description = "agentgateway egress proxy (TLS-SNI allowlist and MCP forwarding)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = commonServiceConfig // {
            ExecStart = "${lib.getExe cfg.package} --file ${egressFile}";
          };
        };
      };
    };

  testSystem = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      gatewayModule
      {
        system.stateVersion = "26.05";
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        boot.loader.grub.enable = false;
      }
    ];
  };

  gateway = testSystem.config;
  cfg = gateway.homelab.agents.gateway;
  broker = mkBrokerConfig cfg;
  egress = mkEgressConfig cfg;
  yaml = lib.generators.toYAML { };
  brokerCa = ./files/gateway/github-broker-ca.pem;
  apiRoute = lib.findFirst (
    r: r.gateways == [ "githubBroker" ] && r.hostnames == [ "api.github.com" ]
  ) null broker.routes;
  apiBackend =
    if apiRoute == null then
      {
        host = "";
        policies = { };
      }
    else
      builtins.head apiRoute.backends;
  apiBackendAuth =
    if apiRoute == null then { } else apiBackend.policies.backendAuth or { };
  gitRoute = lib.findFirst (
    r: r.gateways == [ "githubBroker" ] && r.hostnames == [ "github.com" ]
  ) null broker.routes;
  gitBackend =
    if gitRoute == null then
      {
        host = "";
        policies = { };
      }
    else
      builtins.head gitRoute.backends;
  gitBackendAuth = if gitRoute == null then { } else gitBackend.policies.backendAuth or { };
  uploadsRoute = lib.findFirst (
    r: r.gateways == [ "githubBroker" ] && r.hostnames == [ "uploads.github.com" ]
  ) null broker.routes;
  uploadsBackend =
    if uploadsRoute == null then
      {
        host = "";
        policies = { };
      }
    else
      builtins.head uploadsRoute.backends;
  uploadsBackendAuth =
    if uploadsRoute == null then { } else uploadsBackend.policies.backendAuth or { };
  lfsVerifyRoute = lib.findFirst (
    r: r.gateways == [ "githubBroker" ] && r.hostnames == [ "lfs.github.com" ]
  ) null broker.routes;
  lfsVerifyBackend =
    if lfsVerifyRoute == null then
      {
        host = "";
        policies = { };
      }
    else
      builtins.head lfsVerifyRoute.backends;
  codeloadRoute = lib.findFirst (
    r: r.gateways == [ "githubBroker" ] && r.hostnames == [ "codeload.github.com" ]
  ) null broker.routes;
  codeloadBackend =
    if codeloadRoute == null then
      {
        host = "";
        policies = { };
      }
    else
      builtins.head codeloadRoute.backends;
  brokerStartScript = brokerStartText cfg "broker.yaml";
in
{
  guests.agent-gateway = {
    address = "10.0.0.22";
    port = 18011;
    domain = null;
    user = null;
    group = null;
    hostModule = {
      homelab.guestNetwork.egress = [ "agent-gateway" ];
      homelab.guestNetwork.mesh = [
        {
          from = "agent-gateway";
          to = "immich";
          ports = [ 2283 ];
        }
      ];
    };
    module =
      { ... }:
      {
        imports = [
          gatewayModule
          commonModule
        ];
      };
    credentials =
      {
        coding-github-token = {
          credential = "AGENT_CODING_GITHUB_TOKEN";
          sopsFile = agentGatewaySecretsFile;
          key = "agent-coding-github-token";
          format = "yaml";
        };
        immich-api-key = {
          credential = "AGENT_IMMICH_API_KEY";
          sopsFile = agentGatewaySecretsFile;
          key = "agent-immich-api-key";
          format = "yaml";
        };
        tinyfish-api-key = {
          credential = "AGENT_TINYFISH_API_KEY";
          sopsFile = agentGatewaySecretsFile;
          key = "agent-tinyfish-api-key";
          format = "yaml";
        };
      }
      // lib.optionalAttrs brokerCaKeyPresent {
        github-broker-ca-key = {
          credential = "AGENT_GITHUB_BROKER_CA_KEY";
          sopsFile = agentGatewaySecretsFile;
          key = "agent-github-broker-ca-key";
          format = "yaml";
        };
      };
  };

  flake.modules.nixos.agent-gateway = gatewayModule;

  perSystem = { pkgs, ... }:
    let
      pkg = pkgs.callPackage ../../packages/agentgateway/package.nix { };
      guestCfg = inputs.self.nixosConfigurations.agent-gateway.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      authCheckPort = 38181;
      backendPort = 38182;
      authCheckScript = pkgs.writeText "agentgateway-auth-check.py" ''
        import http.server, json, sys
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = json.dumps(self.headers.get_all("Authorization") or []).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def log_message(self, *args):
                pass
        http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
      '';
      authCheckConfig = pkgs.writeText "agentgateway-auth-check.yaml" (yaml {
        config = disabledAdmin;
        gateways.authCheck = {
          port = authCheckPort;
          bindAddress = "127.0.0.1";
        };
        routes = [
          {
            gateways = [ "authCheck" ];
            hostnames = [ "api.test.invalid" ];
            backends = [
              {
                host = "127.0.0.1:${toString backendPort}";
                policies.backendAuth = apiBackendAuth;
              }
            ];
          }
        ];
      });
      githubMockPort = 38183;
      githubBackendPort = 38184;
      githubMockScript = pkgs.writeText "agentgateway-github-mock.py" ''
        import http.server, json, sys
        class Handler(http.server.BaseHTTPRequestHandler):
            def handle_request(self):
                length = int(self.headers.get("Content-Length", "0"))
                if length:
                    self.rfile.read(length)
                body = json.dumps({
                    "method": self.command,
                    "path": self.path,
                    "host": self.headers.get("Host"),
                    "authorization": self.headers.get_all("Authorization") or [],
                }).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def do_GET(self):
                self.handle_request()
            def do_POST(self):
                self.handle_request()
            def log_message(self, *args):
                pass
        http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
      '';
      githubRouteCheckScript = pkgs.writeText "agentgateway-github-route-check.py" ''
        import http.client, json, sys, time

        port = int(sys.argv[1])
        expected_basic = ["Basic " + sys.argv[2]]
        expected_bearer = ["Bearer " + sys.argv[3]]

        def request(method, path, host, authorization=None):
            headers = {"Host": host}
            if authorization is not None:
                headers["Authorization"] = authorization
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            conn.request(method, path, headers=headers)
            response = conn.getresponse()
            body = response.read()
            status = response.status
            conn.close()
            return status, body

        probe_path = "/smores56/homelab-nix.git/info/refs?service=git-upload-pack"
        for _ in range(100):
            try:
                status, _ = request("GET", probe_path, "github.com", "Basic Y2xpZW50LWR1bW15")
                if status == 200:
                    break
            except OSError:
                pass
            time.sleep(0.1)
        else:
            raise SystemExit("github mock gateway did not become ready")

        def expect_git(method, path, authorization):
            status, body = request(method, path, "github.com", authorization)
            assert status == 200, (method, path, status, body)
            payload = json.loads(body)
            assert payload["method"] == method, payload
            assert payload["path"] == path, payload
            assert payload["host"] == "github.com", payload
            assert payload["authorization"] == expected_basic, payload

        expect_git("GET", probe_path, "Basic Y2xpZW50LWR1bW15")
        expect_git("GET", "/smores56/homelab-nix/info/refs?service=git-upload-pack", "Bearer client-dummy")
        expect_git("POST", "/smores56/homelab-nix.git/git-upload-pack", "Basic Y2xpZW50LWR1bW15")
        expect_git("POST", "/smores56/homelab-nix/git-receive-pack", None)
        expect_git("POST", "/smores56/homelab-nix.git/info/lfs/objects/batch", "Basic Y2xpZW50LWR1bW15")
        expect_git("GET", "/smores56/homelab-nix/info/lfs/objects/deadbeef?download=1", "Bearer client-dummy")
        expect_git("POST", "/smores56/homelab-nix.git/info/lfs/objects/deadbeef/verify", None)
        expect_git("POST", "/smores56/homelab-nix.git/info/lfs/locks/verify", "Basic Y2xpZW50LWR1bW15")
        expect_git("POST", "/smores56/homelab-nix/info/lfs/locks/verify", "Bearer client-dummy")

        for method, path in [
            ("GET", "/login/"),
            ("GET", "/login/oauth/authorize"),
            ("GET", "/smores56/homelab-nix"),
            ("GET", "/smores56/homelab-nix/pulls"),
            ("PUT", "/smores56/homelab-nix.git/git-upload-pack"),
            ("PUT", "/smores56/homelab-nix.git/info/lfs/objects/deadbeef"),
            ("GET", "/smores56/homelab-nix.git/info/lfs/foo"),
            ("GET", "/smores56/homelab-nix.git/info/lfs/objects/batch/extra"),
            ("GET", "/smores56/homelab-nix.git/info/lfs/objects/deadbeef/extra"),
            ("GET", "/smores56/homelab-nix.git/info/lfs/locks/verify"),
            ("POST", "/smores56/homelab-nix.git/info/lfs/locks"),
            ("POST", "/smores56/homelab-nix.git/info/lfs/locks/verify/extra"),
        ]:
            status, body = request(method, path, "github.com", "Basic Y2xpZW50LWR1bW15")
            assert status == 404, (method, path, status, body)

        def expect_upload(method, path):
            status, body = request(method, path, "uploads.github.com", "Bearer client-dummy")
            assert status == 200, (method, path, status, body)
            payload = json.loads(body)
            assert payload["method"] == method, payload
            assert payload["path"] == path, payload
            assert payload["host"] == "uploads.github.com", payload
            assert payload["authorization"] == expected_bearer, payload

        expect_upload("POST", "/repos/smores56/homelab-nix/releases/123/assets")
        expect_upload("POST", "/repos/smores56/homelab-nix/releases/123/assets?name=artifact.tar.gz")
        expect_upload("POST", "/user-attachments/assets")
        expect_upload("POST", "/user-attachments/assets?name=shot.png")

        for method, path, host in [
            ("POST", "/repos/smores56/other-repo/releases/123/assets", "uploads.github.com"),
            ("POST", "/repos/other/homelab-nix/releases/123/assets", "uploads.github.com"),
            ("POST", "/repos/smores56/homelab-nix/releases/abc/assets", "uploads.github.com"),
            ("POST", "/repos/smores56/homelab-nix/releases/123/assets/extra", "uploads.github.com"),
            ("POST", "/repos/smores56/homelab-nix/releases/123/assets/", "uploads.github.com"),
            ("POST", "/user-attachments/assets/extra", "uploads.github.com"),
            ("GET", "/repos/smores56/homelab-nix/releases/123/assets", "uploads.github.com"),
            ("PUT", "/repos/smores56/homelab-nix/releases/123/assets", "uploads.github.com"),
            ("GET", "/user-attachments/assets", "uploads.github.com"),
            ("POST", "/user-attachments/assets", "github.com"),
            ("POST", "/user-attachments/assets", "gist.github.com"),
            ("POST", "/user-attachments/assets", "evil.example"),
        ]:
            status, body = request(method, path, host, "Bearer client-dummy")
            assert status == 404, (method, path, host, status, body)

        def expect_lfs_verify(path, authorization):
            status, body = request("POST", path, "lfs.github.com", authorization)
            assert status == 200, (path, status, body)
            payload = json.loads(body)
            assert payload["method"] == "POST", payload
            assert payload["path"] == path, payload
            assert payload["host"] == "lfs.github.com", payload
            assert payload["authorization"] == [authorization], payload

        expect_lfs_verify(
            "/smores56/homelab-nix/objects/deadbeef/verify",
            "RemoteAuth remote-auth-token",
        )
        expect_lfs_verify(
            "/smores56/homelab-nix/objects/deadbeef/verify?x=1",
            "Basic Y2xpZW50LWR1bW15",
        )

        for method, path, host in [
            ("POST", "/smores56/homelab-nix/objects/deadbeef", "lfs.github.com"),
            ("POST", "/smores56/homelab-nix/objects/deadbeef/verify/extra", "lfs.github.com"),
            ("POST", "/smores56/objects/deadbeef/verify", "lfs.github.com"),
            ("POST", "/smores56/homelab-nix/objects/nothex/verify", "lfs.github.com"),
            ("GET", "/smores56/homelab-nix/objects/deadbeef/verify", "lfs.github.com"),
            ("PUT", "/smores56/homelab-nix/objects/deadbeef/verify", "lfs.github.com"),
            ("POST", "/login/oauth/authorize", "lfs.github.com"),
            ("POST", "/smores56/homelab-nix/objects/deadbeef/verify", "github.com"),
            ("POST", "/smores56/homelab-nix/objects/deadbeef/verify", "uploads.github.com"),
            ("POST", "/smores56/homelab-nix/objects/deadbeef/verify", "evil.example"),
        ]:
            status, body = request(method, path, host, "RemoteAuth remote-auth-token")
            assert status == 404, (method, path, host, status, body)

        status, body = request(
            "GET", "/smores56/homelab-nix/tar.gz/refs/heads/main", "codeload.github.com"
        )
        assert status == 200, (status, body)
        payload = json.loads(body)
        assert payload["host"] == "codeload.github.com", payload
        assert payload["authorization"] == [], payload
      '';
      brokerStartFakeAgentgateway = pkgs.writeShellScriptBin "agentgateway" ''
        printf '%s\n' "$*" > "$RUNTIME_DIRECTORY/agentgateway.args"
        cp "$RUNTIME_DIRECTORY/config.yaml" "$RUNTIME_DIRECTORY/captured-config.yaml"
      '';
      brokerStartTest = pkgs.writeShellApplication {
        name = "agentgateway-broker-start-test";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnused
        ];
        text = brokerStartText (cfg // { package = brokerStartFakeAgentgateway; }) (
          (pkgs.formats.yaml { }).generate "agentgateway-broker-test.yaml" broker
        );
      };
      githubMockRoute =
        route:
        if route == null then
          null
        else
          route
          // {
            gateways = [ "githubMock" ];
            backends = [
              {
                host = "127.0.0.1:${toString githubBackendPort}";
                policies = lib.filterAttrs (
                  name: _: name == "backendAuth" || name == "requestHeaderModifier"
                ) (builtins.head route.backends).policies;
              }
            ];
          };
      githubMockConfig = pkgs.writeText "agentgateway-github-mock.yaml" (yaml {
        config = disabledAdmin;
        gateways.githubMock = {
          port = githubMockPort;
          bindAddress = "127.0.0.1";
        };
        routes = lib.filter (r: r != null) [
          (githubMockRoute gitRoute)
          (githubMockRoute uploadsRoute)
          (githubMockRoute lfsVerifyRoute)
          (githubMockRoute codeloadRoute)
        ];
      });
      ifaceFor = name:
        (builtins.head inputs.self.nixosConfigurations.${name}.config.microvm.interfaces).id;
      addressFor = name:
        lib.head (
          lib.splitString "/" (
            builtins.head inputs.self.nixosConfigurations.${name}.config.systemd.network.networks."10-guest".address
          )
        );
      egressRule = name:
        ''iifname "${ifaceFor name}" ip saddr ${addressFor name} ip daddr != 10.0.0.0/24 accept'';
      meshRule = from: to: ports:
        ''iifname "${ifaceFor from}" ip saddr ${addressFor from} ip daddr ${addressFor to} tcp dport { ${lib.concatMapStringsSep ", " toString ports} } accept'';
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      expectedCredentials = {
        coding-github-token = {
          credential = "AGENT_CODING_GITHUB_TOKEN";
          key = "agent-coding-github-token";
        };
        immich-api-key = {
          credential = "AGENT_IMMICH_API_KEY";
          key = "agent-immich-api-key";
        };
        tinyfish-api-key = {
          credential = "AGENT_TINYFISH_API_KEY";
          key = "agent-tinyfish-api-key";
        };
      };
      expectedCredentialFileNames =
        [
          "AGENT_CODING_GITHUB_TOKEN"
          "AGENT_IMMICH_API_KEY"
          "AGENT_TINYFISH_API_KEY"
        ]
        ++ lib.optionals brokerCaKeyPresent [ "AGENT_GITHUB_BROKER_CA_KEY" ];
      expectedSopsSecretNames =
        [
          "agent-gateway-coding-github-token"
          "agent-gateway-immich-api-key"
          "agent-gateway-tinyfish-api-key"
        ]
        ++ lib.optionals brokerCaKeyPresent [ "agent-gateway-github-broker-ca-key" ];
      caSecretOk =
        if brokerCaKeyPresent then
          builtins.hasAttr "agent-gateway-github-broker-ca-key" hostCfg.sops.secrets
          && hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".key == "agent-github-broker-ca-key"
          && hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".format == "yaml"
          && hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".owner == "microvm"
          && hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".mode == "0400"
          && hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".restartUnits == [ "microvm@agent-gateway.service" ]
          && lib.hasSuffix "secrets/smortress/agent-gateway.yaml" (
            toString hostCfg.sops.secrets."agent-gateway-github-broker-ca-key".sopsFile
          )
        else
          !(builtins.hasAttr "agent-gateway-github-broker-ca-key" hostCfg.sops.secrets);
      caCredentialOk =
        if brokerCaKeyPresent then
          builtins.hasAttr "AGENT_GITHUB_BROKER_CA_KEY" credentialFiles
          && credentialFiles.AGENT_GITHUB_BROKER_CA_KEY == "/run/secrets/agent-gateway-github-broker-ca-key"
        else
          !(builtins.hasAttr "AGENT_GITHUB_BROKER_CA_KEY" credentialFiles);
      secretOk = attr:
        let
          name = "agent-gateway-${attr}";
          secret = hostCfg.sops.secrets.${name};
        in
        builtins.hasAttr name hostCfg.sops.secrets
        && secret.key == expectedCredentials.${attr}.key
        && secret.format == "yaml"
        && secret.owner == "microvm"
        && secret.mode == "0400"
        && secret.restartUnits == [ "microvm@agent-gateway.service" ]
        && lib.hasSuffix "secrets/smortress/agent-gateway.yaml" (toString secret.sopsFile);
      credentialOk = attr:
        credentialFiles.${expectedCredentials.${attr}.credential} or null
        == "/run/secrets/agent-gateway-${attr}";
      ok =
        lib.all (x: x) [
          (cfg.mcpPort == 18011)
          (cfg.proxyPort == 18012)
          (cfg.githubPort == 18016)
          (cfg.githubBrokerPort == 443)
          (cfg.tinyfishPort == 18017)
          (builtins.length broker.mcp.endpoints == 2)
          ((builtins.head broker.mcp.endpoints).path == "/assistant/mcp")
          (lib.elem "immich_album_list" cfg.assistantTools)
          (lib.elem "immich_asset_search" cfg.assistantTools)
          (lib.elem "search" cfg.assistantTools)
          (!lib.elem "immich_asset_delete" cfg.assistantTools)
          ((builtins.elemAt broker.mcp.endpoints 1).path == "/coding/mcp")
          (lib.elem "push_files" cfg.codingTools)
          (lib.elem "create_pull_request" cfg.codingTools)
          (lib.elem "list_issue_types" cfg.codingTools)
          (lib.elem "search" cfg.codingTools)
          (builtins.length cfg.assistantTools == 8)
          (builtins.length cfg.codingTools == 34)
          (builtins.length cfg.egressHosts == 19)
          (lib.elem "sync-1.services.mozilla.com" cfg.egressHosts)
          (lib.elem "agent.tinyfish.ai" cfg.egressHosts)
          (!lib.elem "apk.cgr.dev" cfg.egressHosts)
          (lib.any (r: r.allow == ''mcp.tool.name == "immich_album_list"'') (builtins.head broker.mcp.endpoints).policies.mcpAuthorization.rules)
          (lib.any (r: r.allow == ''mcp.tool.name == "push_files"'') (builtins.elemAt broker.mcp.endpoints 1).policies.mcpAuthorization.rules)
          (lib.hasInfix "__IMMICH_API_KEY_FILE__" (builtins.toJSON broker))
          (lib.hasInfix "__GITHUB_TOKEN_FILE__" (builtins.toJSON broker))
          (lib.hasInfix "__GITHUB_BASIC_TOKEN_FILE__" (builtins.toJSON broker))
          (lib.hasInfix "__GITHUB_CA_KEY_FILE__" (builtins.toJSON broker))
          (lib.hasInfix "__TINYFISH_API_KEY_FILE__" (builtins.toJSON broker))
          (broker.gateways.mcp.bindAddress == "0.0.0.0")
          (broker.gateways.mcp.port == 18011)
          (broker.gateways.githubBroker.bindAddress == "0.0.0.0")
          (broker.gateways.githubBroker.port == 443)
          (broker.gateways.githubBroker.tls.mode == "dynamicCa")
          (broker.gateways.githubBroker.tls.cert == "${brokerCa}")
          (broker.gateways.githubBroker.tls.key == "__GITHUB_CA_KEY_FILE__")
          (apiRoute != null)
          (apiRoute != null && !(builtins.hasAttr "matches" apiRoute))
          (apiBackend.host == "api.github.com:443")
          (apiBackend.policies.backendTLS.hostname == "api.github.com")
          (apiBackend.policies.requestHeaderModifier.set.Host == "api.github.com")
          (apiBackendAuth.credentials == [
            {
              location.header = {
                name = "Authorization";
                prefix = "Bearer ";
              };
              key.file = "__GITHUB_TOKEN_FILE__";
            }
          ])
          (!(builtins.hasAttr "Authorization" apiBackend.policies.requestHeaderModifier.set))
          (builtins.length broker.routes == 5)
          (gitRoute != null)
          (gitRoute != null && gitRoute.matches == githubGitMatches)
          (lib.any (m: m.method == "GET" && lib.hasInfix "info/lfs/objects/" m.path.regex) githubGitMatches)
          (lib.any (m: m.method == "POST" && lib.hasInfix "info/lfs/objects/" m.path.regex) githubGitMatches)
          (lib.any (
            m: m.method == "POST" && m.path.regex == gitLfsLockVerifyPathRegex
          ) githubGitMatches)
          (!lib.any (
            m: m.method != "POST" && m.path.regex == gitLfsLockVerifyPathRegex
          ) githubGitMatches)
          (lib.hasInfix "/info/lfs/locks/verify" gitLfsLockVerifyPathRegex)
          (gitBackend.host == "github.com:443")
          (gitBackend.policies.backendTLS.hostname == "github.com")
          (gitBackend.policies.requestHeaderModifier.set.Host == "github.com")
          (gitBackendAuth.credentials == [
            {
              location.header = {
                name = "Authorization";
                prefix = "Basic ";
              };
              key.file = "__GITHUB_BASIC_TOKEN_FILE__";
            }
          ])
          (uploadsRoute != null)
          (uploadsRoute != null && uploadsRoute.matches == githubUploadsMatches)
          (builtins.length githubUploadsMatches == 2)
          (lib.any (
            m: m.method == "POST" && m.path.regex == "^/repos/smores56/homelab-nix/releases/[0-9]+/assets$"
          ) githubUploadsMatches)
          (lib.any (
            m: m.method == "POST" && m.path.regex == "^/user-attachments/assets$"
          ) githubUploadsMatches)
          (uploadsBackend.host == "uploads.github.com:443")
          (uploadsBackend.policies.backendTLS.hostname == "uploads.github.com")
          (uploadsBackend.policies.requestHeaderModifier.set.Host == "uploads.github.com")
          (uploadsBackendAuth.credentials == [
            {
              location.header = {
                name = "Authorization";
                prefix = "Bearer ";
              };
              key.file = "__GITHUB_TOKEN_FILE__";
            }
          ])
          (!(builtins.hasAttr "Authorization" uploadsBackend.policies.requestHeaderModifier.set))
          (lfsVerifyRoute != null)
          (lfsVerifyRoute != null && lfsVerifyRoute.matches == githubLfsVerifyMatches)
          (builtins.length githubLfsVerifyMatches == 1)
          (lib.any (
            m: m.method == "POST" && m.path.regex == "^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/objects/[0-9a-fA-F]+/verify$"
          ) githubLfsVerifyMatches)
          (lfsVerifyBackend.host == "lfs.github.com:443")
          (lfsVerifyBackend.policies.backendTLS.hostname == "lfs.github.com")
          (lfsVerifyBackend.policies.requestHeaderModifier.set.Host == "lfs.github.com")
          (!(builtins.hasAttr "backendAuth" lfsVerifyBackend.policies))
          (!(builtins.hasAttr "Authorization" lfsVerifyBackend.policies.requestHeaderModifier.set))
          (codeloadRoute != null)
          (codeloadBackend.host == "codeload.github.com:443")
          (codeloadBackend.policies.backendTLS.hostname == "codeload.github.com")
          (codeloadBackend.policies.requestHeaderModifier.set.Host == "codeload.github.com")
          (!(builtins.hasAttr "backendAuth" codeloadBackend.policies))
          (lib.hasInfix "x-access-token:" brokerStartScript)
          (lib.hasInfix "base64" brokerStartScript)
          (lib.hasInfix "__GITHUB_BASIC_TOKEN_FILE__" brokerStartScript)
          (lib.hasInfix "github-basic-token" brokerStartScript)
          (
            !(lib.any (name: lib.hasInfix "basic" name) (
              builtins.filter (name: lib.hasPrefix "agent-gateway-" name) (builtins.attrNames hostCfg.sops.secrets)
            ))
          )
          (!(builtins.hasAttr "AGENT_GITHUB_BASIC_TOKEN" credentialFiles))
          (egress.frontendPolicies.connect.mode == "route")
          (egress.gateways.egress.bindAddress == "0.0.0.0")
          (egress.gateways.github.bindAddress == "127.0.0.1")
          (egress.gateways.tinyfish.bindAddress == "127.0.0.1")
          (lib.any (r: r.backends == [ { host = "api.githubcopilot.com:443"; policies = { backendTLS.hostname = "api.githubcopilot.com"; requestHeaderModifier.set.Host = "api.githubcopilot.com"; }; } ]) egress.routes)
          (lib.any (r: r.hostnames == [ "accounts.firefox.com" ]) egress.routes)
          (!lib.elem "uploads.github.com" cfg.egressHosts)
          (!lib.any (r: lib.elem "uploads.github.com" (r.hostnames or [ ])) egress.routes)
          (!lib.elem "lfs.github.com" cfg.egressHosts)
          (!lib.any (r: lib.elem "lfs.github.com" (r.hostnames or [ ])) egress.routes)
          (!lib.any (h: lib.hasPrefix "*" h) cfg.egressHosts)
          (gateway.systemd.services.agentgateway.serviceConfig.CapabilityBoundingSet == [ "CAP_NET_BIND_SERVICE" ])
          (gateway.systemd.services.agentgateway.serviceConfig.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ])
          (gateway.systemd.services.agentgateway-egress.serviceConfig.CapabilityBoundingSet == [ "" ])
          (gateway.systemd.services.agentgateway-egress.serviceConfig.AmbientCapabilities == [ "" ])
          (gateway.systemd.services.agentgateway.serviceConfig.ImportCredential == [
            "AGENT_IMMICH_API_KEY"
            "AGENT_CODING_GITHUB_TOKEN"
            "AGENT_TINYFISH_API_KEY"
            "AGENT_GITHUB_BROKER_CA_KEY"
          ])
          (!(builtins.hasAttr "ImportCredential" gateway.systemd.services.agentgateway-egress.serviceConfig))
          (gateway.systemd.services.agentgateway-egress.serviceConfig ? ExecStart)
          (lib.elem 18011 gateway.networking.firewall.allowedTCPPorts)
          (lib.elem 18012 gateway.networking.firewall.allowedTCPPorts)
          (lib.elem 443 gateway.networking.firewall.allowedTCPPorts)
          (!lib.hasInfix "/run/secrets" (builtins.toJSON broker))
          (hostCfg.sops.validateSopsFiles == true)
          caSecretOk
          caCredentialOk
          (lib.elem "agent-gateway" hostCfg.homelab.guestNetwork.egress)
          (lib.any (
            m: m.from == "agent-gateway" && m.to == "immich" && m.ports == [ 2283 ]
          ) hostCfg.homelab.guestNetwork.mesh)
          (lib.any (
            m: m.from == "collectors" && m.to == "agent-gateway" && m.ports == [ 18012 ]
          ) hostCfg.homelab.guestNetwork.mesh)
          (lib.hasInfix (egressRule "agent-gateway") hostCfg.networking.firewall.extraForwardRules)
          (lib.hasInfix (meshRule "agent-gateway" "immich" [ 2283 ]) hostCfg.networking.firewall.extraForwardRules)
          (lib.hasInfix (meshRule "collectors" "agent-gateway" [ 18012 ]) hostCfg.networking.firewall.extraForwardRules)
          (lib.all secretOk (builtins.attrNames expectedCredentials))
          (lib.all credentialOk (builtins.attrNames expectedCredentials))
          (
            builtins.sort builtins.lessThan (builtins.attrNames credentialFiles)
            == builtins.sort builtins.lessThan expectedCredentialFileNames
          )
          (
            builtins.sort builtins.lessThan (
              builtins.filter (name: lib.hasPrefix "agent-gateway-" name) (builtins.attrNames hostCfg.sops.secrets)
            )
            == builtins.sort builtins.lessThan expectedSopsSecretNames
          )
        ];
    in
    {
      packages.agentgateway = pkg;
      checks.agents-gateway-config = pkgs.writeText "check-agents-gateway-config" (
        if ok then "ok\n" else throw "agents-gateway-config check failed"
      );
      checks.agents-gateway = pkgs.runCommand "check-agents-gateway" {
        nativeBuildInputs = [
          pkg
          pkgs.coreutils
          pkgs.gnused
          pkgs.gnugrep
          pkgs.curl
          pkgs.openssl
          pkgs.python3
        ];
      } ''
        set -euo pipefail
        test -x ${pkg}/bin/agentgateway
        ${pkg}/bin/agentgateway --version | grep -q '1.8.1'
        ${pkg}/bin/agentgateway --validate-only --file ${
          (pkgs.formats.yaml { }).generate "egress.yaml" (mkEgressConfig gateway.homelab.agents.gateway)
        }
        ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:2048 -nodes \
          -keyout ca.key -out ca.crt -days 1 \
          -subj "/CN=agent-github-broker-test-ca" \
          -addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
        mkdir -p creds broker-runtime
        chmod 0700 broker-runtime
        printf 'fake-key' > creds/AGENT_CODING_GITHUB_TOKEN
        printf 'fake-immich' > creds/AGENT_IMMICH_API_KEY
        printf 'fake-tinyfish' > creds/AGENT_TINYFISH_API_KEY
        cp ca.key creds/AGENT_GITHUB_BROKER_CA_KEY
        CREDENTIALS_DIRECTORY=$PWD/creds RUNTIME_DIRECTORY=$PWD/broker-runtime \
          ${brokerStartTest}/bin/agentgateway-broker-start-test
        test "$(stat -c '%a' broker-runtime/github-basic-token)" = "600"
        expected_basic="$(printf 'x-access-token:%s' fake-key | base64 -w0)"
        test "$(cat broker-runtime/github-basic-token)" = "$expected_basic"
        test "$(cat broker-runtime/agentgateway.args)" = "--file $PWD/broker-runtime/config.yaml"
        grep -Fq "$PWD/broker-runtime/github-basic-token" broker-runtime/captured-config.yaml
        ! grep -Fq '__GITHUB_BASIC_TOKEN_FILE__' broker-runtime/captured-config.yaml
        sed \
          -e "s|__IMMICH_API_KEY_FILE__|$PWD/creds/AGENT_IMMICH_API_KEY|g" \
          -e "s|__GITHUB_TOKEN_FILE__|$PWD/creds/AGENT_CODING_GITHUB_TOKEN|g" \
          -e "s|__GITHUB_BASIC_TOKEN_FILE__|$PWD/broker-runtime/github-basic-token|g" \
          -e "s|__TINYFISH_API_KEY_FILE__|$PWD/creds/AGENT_TINYFISH_API_KEY|g" \
          -e "s|__GITHUB_CA_KEY_FILE__|$PWD/ca.key|g" \
          -e "s|${brokerCa}|$PWD/ca.crt|g" \
          ${
            (pkgs.formats.yaml { }).generate "broker.yaml" (mkBrokerConfig gateway.homelab.agents.gateway)
          } > broker.yaml
        ${pkg}/bin/agentgateway --validate-only --file broker.yaml
        sed \
          -e "s|__GITHUB_TOKEN_FILE__|$PWD/creds/AGENT_CODING_GITHUB_TOKEN|g" \
          ${authCheckConfig} > auth-check.yaml
        sed \
          -e "s|__GITHUB_TOKEN_FILE__|$PWD/creds/AGENT_CODING_GITHUB_TOKEN|g" \
          -e "s|__GITHUB_BASIC_TOKEN_FILE__|$PWD/broker-runtime/github-basic-token|g" \
          ${githubMockConfig} > github-mock.yaml
        ${pkg}/bin/agentgateway --validate-only --file github-mock.yaml
        ${pkgs.python3}/bin/python3 ${authCheckScript} ${toString backendPort} > backend.log 2>&1 &
        backend_pid=$!
        ${pkg}/bin/agentgateway --file auth-check.yaml > auth-gateway.log 2>&1 &
        gateway_pid=$!
        ${pkgs.python3}/bin/python3 ${githubMockScript} ${toString githubBackendPort} > github-backend.log 2>&1 &
        github_backend_pid=$!
        ${pkg}/bin/agentgateway --file github-mock.yaml > github-gateway.log 2>&1 &
        github_gateway_pid=$!
        cleanup() {
          kill "$gateway_pid" "$backend_pid" "$github_gateway_pid" "$github_backend_pid" 2>/dev/null || true
        }
        trap cleanup EXIT
        response=""
        for _ in $(seq 1 50); do
          response=$(curl -sS --max-time 1 \
            -H "Host: api.test.invalid" \
            -H "Authorization: Bearer client-dummy" \
            http://127.0.0.1:${toString authCheckPort}/probe 2>/dev/null || true)
          if [ "$response" = '["Bearer fake-key"]' ]; then
            break
          fi
          sleep 0.1
        done
        if [ "$response" != '["Bearer fake-key"]' ]; then
          cat backend.log auth-gateway.log || true
          exit 1
        fi
        if ! ${pkgs.python3}/bin/python3 ${githubRouteCheckScript} ${toString githubMockPort} "$expected_basic" fake-key; then
          cat github-backend.log github-gateway.log || true
          exit 1
        fi
        touch $out
      '';
    };
}
