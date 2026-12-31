{ inputs, lib, ... }:
let
  accessModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.access;
      wg = cfg.warpgate;
      ra = cfg.rootAccess;

      rootAccessPackage = pkgs.callPackage ../../packages/root-access/package.nix { };
      yaml = pkgs.formats.yaml { };
      warpgateUrl = "https://localhost:${toString wg.httpPort}";
      warpgateCertPath = "${wg.stateDir}/tls.certificate.pem";
      stateDirectory = lib.removePrefix "/var/lib/" wg.stateDir;

      targetsText = lib.replaceStrings
        [ "      host: 127.0.0.1\n" ]
        [ "      host: ${wg.smortressTargetHost}\n" ]
        (builtins.readFile ./gitops/targets.yaml);

      gitopsDir = pkgs.runCommand "warpgate-gitops" { } ''
        mkdir -p $out
        cp ${./gitops/roles.yaml} $out/roles.yaml
        cp ${pkgs.writeText "warpgate-targets.yaml" targetsText} $out/targets.yaml
      '';

      warpgateStart = pkgs.writeShellApplication {
        name = "warpgate-start";
        runtimeInputs = [ pkgs.coreutils pkgs.gnused ];
        text = ''
          umask 077
          state=${lib.escapeShellArg wg.stateDir}
          cfg="$state/config.yaml"
          tmp="$cfg.tmp"
          credentials="''${CREDENTIALS_DIRECTORY:-}"
          warpgate=${lib.escapeShellArg (lib.getExe wg.package)}
          mkdir -p "$state"
          trap 'rm -f "$tmp"' EXIT

          if [ ! -e "$state/.bootstrap-complete" ]; then
            rm -f "$state/bootstrap.yaml"
            ${lib.optionalString (wg.adminPasswordFile != null) ''
              admin_password="$(cat "$credentials/adminPassword")"
            ''}
            ${lib.optionalString (wg.adminPasswordFile == null) ''
              admin_password="$(head -c 32 /dev/urandom | base64 -w 0)"
            ''}
            WARPGATE_ADMIN_PASSWORD="$admin_password" "$warpgate" --skip-securing-files \
              --config "$state/bootstrap.yaml" unattended-setup \
              --data-path "$state" \
              --http-port 8888 --ssh-port 2222 --listen-address 127.0.0.1 \
              ${lib.optionalString wg.recordSessions "--record-sessions "}--host-key-verification ${lib.escapeShellArg wg.hostKeyVerification}${lib.optionalString (wg.externalHost != null) " --external-host ${lib.escapeShellArg wg.externalHost}"}
            rm -f "$state/bootstrap.yaml"
            test -s "$state/db/db.sqlite3"
            test -s "$state/tls.certificate.pem"
            test -s "$state/tls.key.pem"
            : > "$state/.bootstrap-complete"
          fi

          ${if wg.databaseUrlFile != null then ''
            sed -e '/^database_url: null/d' ${renderedConfig} > "$tmp"
            cat "$credentials/databaseUrl" >> "$tmp"
          '' else ''
            cat ${renderedConfig} > "$tmp"
          ''}
          chmod 0600 "$tmp"
          mv -f "$tmp" "$cfg"
          ${lib.optionalString (wg.databaseEncryptionKeysFile != null) ''
            set -a
            # shellcheck disable=SC1091
            . "$credentials/dbEncryptionKeys"
            set +a
          ''}
          admin_token="$(cat "$credentials/adminToken")"
          export WARPGATE_ADMIN_TOKEN="$admin_token"
          exec "$warpgate" --skip-securing-files --config "$cfg" run --enable-admin-token
        '';
      };

      renderedConfig = yaml.generate "warpgate-config" config.services.warpgate.settings;

      gitopsApply = pkgs.writeShellApplication {
        name = "warpgate-gitops-apply";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          set -euo pipefail
          credentials="''${CREDENTIALS_DIRECTORY:-}"
          warpgate=${lib.escapeShellArg (lib.getExe wg.package)}
          config=${lib.escapeShellArg "${wg.stateDir}/config.yaml"}
          ${lib.optionalString (wg.databaseEncryptionKeysFile != null) ''
            set -a
            # shellcheck disable=SC1091
            . "$credentials/dbEncryptionKeys"
            set +a
          ''}
          healthy=0
          for _ in $(seq 1 30); do
            if "$warpgate" --skip-securing-files --config "$config" healthcheck >/dev/null 2>&1; then
              healthy=1
              break
            fi
            sleep 2
          done
          if [ "$healthy" -ne 1 ]; then
            echo "warpgate-gitops: Warpgate did not become ready" >&2
            exit 1
          fi
          for attempt in $(seq 1 3); do
            if "$warpgate" --skip-securing-files --config "$config" config apply --yes ${lib.escapeShellArg gitopsDir}; then
              exit 0
            fi
            if [ "$attempt" -lt 3 ]; then
              sleep 5
            fi
          done
          echo "warpgate-gitops: config apply failed" >&2
          exit 1
        '';
      };

      warpgateAccessWrapper = pkgs.writeShellApplication {
        name = "warpgate-access";
        runtimeInputs = [ pkgs.coreutils rootAccessPackage ];
        text = ''
          if [ "$(id -u)" -ne 0 ]; then
            echo "warpgate-access: must run as root" >&2
            exit 1
          fi
          token_file=${lib.escapeShellArg wg.adminTokenFile}
          credentials="''${CREDENTIALS_DIRECTORY:-}"
          if [ -n "$credentials" ] && [ -r "$credentials/adminToken" ]; then
            token_file="$credentials/adminToken"
          fi
          if [ ! -r "$token_file" ]; then
            echo "warpgate-access: admin token credential is missing or unreadable" >&2
            exit 1
          fi
          export WARPGATE_ADMIN_URL="''${WARPGATE_ADMIN_URL:-${warpgateUrl}}"
          export WARPGATE_CERT_PATH="''${WARPGATE_CERT_PATH:-${warpgateCertPath}}"
          exec ${rootAccessPackage}/bin/warpgate-access "$@" < "$token_file"
        '';
      };

      renderWebSecrets = [
        "password-hash"
        "totp-secret"
      ];
    in
    {
      options.homelab.access = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Enable the Warpgate access guest feature and its owner agent-access
            page, broker and CLI wrapper. The module is active when imported;
            set false only to keep the options while disabling the services.
          '';
        };

        warpgate = {
          package = lib.mkOption {
            type = lib.types.package;
            default = pkgs.warpgate;
            defaultText = lib.literalExpression "pkgs.warpgate";
            description = "Warpgate package (0.32.0 in the pinned nixpkgs).";
          };
          stateDir = lib.mkOption {
            type = lib.types.str;
            default = "/var/lib/state/warpgate";
            description = ''
              Warpgate state directory (database, TLS pair, keys and recordings).
              Must be below /var/lib so systemd StateDirectory owns it.
            '';
          };
          uid = lib.mkOption {
            type = lib.types.int;
            default = 1000;
            description = "UID of the Warpgate service user (state ownership is 1000).";
          };
          gid = lib.mkOption {
            type = lib.types.int;
            default = 1000;
            description = "GID of the Warpgate service group.";
          };
          listenAddress = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = ''
              Bind address for Warpgate's HTTP and SSH listeners inside the
              guest. The default keeps both loopback-only; set 0.0.0.0 when a
              host-side Tailscale/Caddy proxy must reach the guest listeners.
            '';
          };
          httpPort = lib.mkOption {
            type = lib.types.port;
            default = 18020;
            description = "Warpgate HTTPS admin/UI listener port.";
          };
          sshPort = lib.mkOption {
            type = lib.types.port;
            default = 18021;
            description = "Warpgate SSH bastion listener port.";
          };
          httpExternalPort = lib.mkOption {
            type = lib.types.port;
            default = 443;
            description = "External HTTPS port advertised by Warpgate (Tailscale Service).";
          };
          sshExternalPort = lib.mkOption {
            type = lib.types.port;
            default = 2222;
            description = "External SSH port advertised by Warpgate (Tailscale Service).";
          };
          externalHost = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Bare external hostname used in Warpgate URLs (for example the
              owner-facing Tailscale DNS name). Set by host/guest wiring.
            '';
          };
          adminPasswordFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "/run/secrets/warpgate-admin-password";
            description = ''
              Runtime credential file holding the initial Warpgate admin
              password for unattended-setup. Passed with systemd LoadCredential
              and never placed in the store, argv, or logs. Null generates a
              random bootstrap password (use Warpgate's recover-access to reset).
            '';
          };
          adminTokenFile = lib.mkOption {
            type = lib.types.str;
            default = "/run/secrets/warpgate-admin-token";
            description = ''
              Runtime credential file holding the static Warpgate admin API
              token (full admin API authority). Read only by root services via
              the root-only warpgate-access wrapper and passed on stdin, never
              in argv, logs or the Nix store. Required for --enable-admin-token
              and the owner page broker.
            '';
          };
          databaseUrlFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Optional runtime credential file containing `database_url: ...`
              for an external database. Null uses Warpgate's SQLite database
              under stateDir/db.
            '';
          };
          databaseEncryptionKeysFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "/run/secrets/warpgate-encryption-keys";
            description = ''
              Runtime credential file with the env-like line
              `WARPGATE_ENCRYPTION_KEY=<base64 32-byte key>` used to encrypt
              stored target credentials. Passed to Warpgate via systemd
              LoadCredential and sourced only at runtime.
            '';
          };
          recordSessions = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Seed session recording on fresh database bootstrap.";
          };
          hostKeyVerification = lib.mkOption {
            type = lib.types.enum [ "prompt" "auto_accept" "auto_reject" ];
            default = "auto_reject";
            description = "Seed target SSH host-key verification mode on fresh bootstrap.";
          };
          smortressTargetHost = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = ''
              Host for the smortress GitOps target. Keep 127.0.0.1 only when
              Warpgate shares the host network; in a guest set smortress's
              tailnet address (or another path to the host's sshd).
            '';
          };
          gitops = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Apply the committed Warpgate roles and targets after startup.";
            };
            directory = lib.mkOption {
              type = lib.types.str;
              readOnly = true;
              default = toString gitopsDir;
              description = "Store path of the committed Warpgate GitOps roles and targets.";
            };
          };
          agentPublicKeyFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "/var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub";
            description = ''
              Path to the coding agent's Warpgate SSH public key; when present
              the systemd unit syncs it into Warpgate. Null disables the unit.
            '';
          };
        };

        rootAccess = {
          webPort = lib.mkOption {
            type = lib.types.port;
            default = 8091;
            description = "Loopback port of the owner agent-access web page.";
          };
          listenAddress = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = ''
              Bind address of the owner agent-access web page. Keep loopback
              when a local proxy fronts it; set 0.0.0.0 when the host's
              Tailscale Serve proxy reaches it inside the guest.
            '';
          };
          runtimeDir = lib.mkOption {
            type = lib.types.str;
            default = "/run/root-access";
            description = "Runtime state directory shared by broker and web (root:65532 0750).";
          };
          socketPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.homelab.access.rootAccess.runtimeDir}/control.sock";
            description = "Unix socket for the root broker (0660 root:65532).";
          };
          assetsDir = lib.mkOption {
            type = lib.types.str;
            default = "${rootAccessPackage}/share/root-access/assets";
            description = "Asset directory containing the public CSS, favicon and font store path.";
          };
          passwordHashFile = lib.mkOption {
            type = lib.types.str;
            default = "/run/secrets/warpgate-password-hash";
            description = ''
              Runtime credential file with the owner scrypt password hash
              (single line scrypt$16384$8$1$...), read by the web service via
              systemd LoadCredential.
            '';
          };
          totpSecretFile = lib.mkOption {
            type = lib.types.str;
            default = "/run/secrets/warpgate-totp-secret";
            description = ''
              Runtime credential file with the owner base32 TOTP secret,
              read by the web service via systemd LoadCredential.
            '';
          };
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = lib.hasPrefix "/var/lib/" wg.stateDir;
            message = "homelab.access.warpgate.stateDir must be under /var/lib for systemd StateDirectory.";
          }
        ];

        users.groups.warpgate.gid = wg.gid;
        users.users.warpgate = {
          isSystemUser = true;
          group = "warpgate";
          uid = wg.uid;
          home = wg.stateDir;
          description = "Warpgate service user";
        };

        users.groups.root-access.gid = 65532;
        users.users.root-access = {
          isSystemUser = true;
          group = "root-access";
          uid = 65532;
          description = "Owner root-access web service user";
        };

        environment.systemPackages = [ warpgateAccessWrapper ];

        services.warpgate = {
          enable = true;
          package = wg.package;
          databaseUrlFile = wg.databaseUrlFile;
          databaseEncryptionKeysFile = wg.databaseEncryptionKeysFile;
          settings = {
            database_url = if wg.databaseUrlFile == null then "sqlite:${wg.stateDir}/db" else null;
            http = {
              listen = "${wg.listenAddress}:${toString wg.httpPort}";
              external_port = wg.httpExternalPort;
              certificate = "${wg.stateDir}/tls.certificate.pem";
              key = "${wg.stateDir}/tls.key.pem";
              trust_x_forwarded_headers = true;
            };
            ssh = {
              enable = true;
              listen = "${wg.listenAddress}:${toString wg.sshPort}";
              external_port = wg.sshExternalPort;
              host_key_verification = wg.hostKeyVerification;
              keys = "${wg.stateDir}/ssh-keys";
            };
            mysql.enable = false;
            postgres.enable = false;
            kubernetes.enable = false;
            vnc.enable = false;
            rdp.enable = false;
          } // lib.optionalAttrs (wg.externalHost != null) {
            external_host = wg.externalHost;
          };
        };

        systemd.services.warpgate = {
          serviceConfig = {
            ExecStart = lib.mkForce "${warpgateStart}/bin/warpgate-start";
            DynamicUser = lib.mkForce false;
            User = "warpgate";
            Group = "warpgate";
            StateDirectory = lib.mkForce stateDirectory;
            StateDirectoryMode = lib.mkForce "0750";
            LoadCredential = [ "adminToken" ]
              ++ lib.optional (wg.adminPasswordFile != null) "adminPassword"
              ++ lib.optional (wg.databaseUrlFile != null) "databaseUrl"
              ++ lib.optional (wg.databaseEncryptionKeysFile != null) "dbEncryptionKeys";
          };
        };

        systemd.services.warpgate-gitops = lib.mkIf wg.gitops.enable {
          description = "Apply Warpgate GitOps roles and targets";
          requires = [ "warpgate.service" ];
          after = [ "warpgate.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "warpgate";
            Group = "warpgate";
            ExecStart = "${gitopsApply}/bin/warpgate-gitops-apply";
            LoadCredential = lib.optional (
              wg.databaseEncryptionKeysFile != null
            ) "dbEncryptionKeys";
            TimeoutStartSec = 180;
            ProtectSystem = "full";
            ProtectHome = true;
            NoNewPrivileges = true;
            PrivateTmp = true;
          };
        };

        systemd.services.warpgate-agent-key = lib.mkIf (wg.agentPublicKeyFile != null) {
          description = "Register the coding agent's Warpgate SSH public key";
          requires = [ "warpgate.service" ];
          after = [ "warpgate.service" ]
            ++ lib.optional wg.gitops.enable "warpgate-gitops.service";
          wantedBy = [ "multi-user.target" ];
          unitConfig.ConditionPathExists = wg.agentPublicKeyFile;
          serviceConfig = {
            Type = "oneshot";
            User = "root";
            ExecStart = "${warpgateAccessWrapper}/bin/warpgate-access sync-agent-key ${lib.escapeShellArg wg.agentPublicKeyFile}";
            LoadCredential = [ "adminToken" ];
            PrivateTmp = true;
          };
        };

        systemd.tmpfiles.rules = [
          "d ${ra.runtimeDir} 0750 root root-access -"
        ];

        systemd.services.root-access-broker = {
          description = "Root Unix-socket broker for Warpgate agent access roles";
          after = [ "local-fs.target" "warpgate.service" "systemd-tmpfiles-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          environment = {
            ROOT_ACCESS_RUNTIME_DIR = ra.runtimeDir;
            ROOT_ACCESS_SOCKET = ra.socketPath;
            ROOT_ACCESS_WARPGATE_ACCESS = "${warpgateAccessWrapper}/bin/warpgate-access";
          };
          serviceConfig = {
            Type = "simple";
            User = "root";
            Group = "root";
            ExecStart = "${rootAccessPackage}/bin/root-access-broker";
            LoadCredential = [ "adminToken" ];
            ReadWritePaths = [ ra.runtimeDir ];
            ProtectSystem = "full";
            ProtectHome = true;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            LockPersonality = true;
            Restart = "on-failure";
            RestartSec = 5;
            TimeoutStartSec = 30;
          };
        };

        systemd.services.root-access-web = {
          description = "Owner agent access-role web UI on loopback";
          requires = [ "root-access-broker.service" ];
          after = [ "local-fs.target" "root-access-broker.service" ];
          wantedBy = [ "multi-user.target" ];
          environment = {
            ROOT_ACCESS_RUNTIME_DIR = ra.runtimeDir;
            ROOT_ACCESS_SOCKET = ra.socketPath;
            ROOT_ACCESS_ASSETS_DIR = ra.assetsDir;
          };
          serviceConfig = {
            Type = "simple";
            User = "root-access";
            Group = "root-access";
            ExecStart = "${rootAccessPackage}/bin/root-access-web --listen ${ra.listenAddress}:${toString ra.webPort} --runtime-dir ${lib.escapeShellArg ra.runtimeDir} --socket ${lib.escapeShellArg ra.socketPath} --assets-dir ${lib.escapeShellArg ra.assetsDir}";
            LoadCredential = renderWebSecrets;
            ProtectSystem = "strict";
            ProtectHome = true;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            LockPersonality = true;
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" ];
            Restart = "on-failure";
            RestartSec = 5;
            TimeoutStartSec = 30;
          };
        };
      };
    };
in
{
  flake.modules.nixos.access = accessModule;

  homelab.estate.tailscale.services = {
    root_access = {
      host = "smortress";
      routes = [
        {
          target = "http://10.0.0.50:8091";
        }
      ];
    };
    access = {
      host = "smortress";
      routes = [
        {
          target = "https+insecure://10.0.0.50:18020";
        }
        {
          protocol = "tcp";
          port = 2222;
          target = "tcp://10.0.0.50:2222";
        }
      ];
    };
  };

  guests.warpgate = {
    address = "10.0.0.50";
    port = 18020;
    user = "warpgate";
    group = "warpgate";
    # Gateway side of the warpgate guest's tap (gatewayFor "warpgate" in
    # modules/guests.nix), used for the smortress SSH target.
    hostModule =
      { config, lib, pkgs, ... }:
      let
        guestCfg = config.microvm.vms.warpgate.evaluatedConfig.config;
        iface = (builtins.head guestCfg.microvm.interfaces).id;
        address = lib.head (
          lib.splitString "/" (
            builtins.head guestCfg.systemd.network.networks."10-guest".address
          )
        );
      in
      {
        homelab.storage.stateDirs = [
          {
            path = "/var/lib/state/warpgate";
            mode = "0750";
            user = "1000";
            group = "1000";
          }
        ];

        # Warpgate's guest reaches the host's SSH target through its tap
        # gateway address (169.254.244.87).
        networking.firewall.interfaces.${iface}.allowedTCPPorts = [ 22 ];

        # Warpgate may forward only tailnet SSH and public DNS; filterForward
        # drops all other forwarding from the guest network.
        networking.firewall.extraForwardRules = ''
          iifname "${iface}" ip saddr ${address} ip daddr 100.64.0.0/10 tcp dport 22 accept
          iifname "${iface}" ip saddr ${address} ip daddr { 1.1.1.1, 8.8.8.8 } udp dport 53 accept
          iifname "${iface}" ip saddr ${address} ip daddr { 1.1.1.1, 8.8.8.8 } tcp dport 53 accept
        '';

        networking.nftables.tables.homelab_warpgate_nat = {
          family = "ip";
          content = ''
            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              ip saddr ${address} ip daddr != 10.0.0.0/24 masquerade
            }
          '';
        };

        # The Warpgate guest reads the coding key from its shared state dir;
        # publish only the public half from the host before its VM starts.
        systemd.services.warpgate-agent-key-publish = {
          description = "Publish the coding agent's Warpgate public key into Warpgate state";
          before = [ "microvm@warpgate.service" ];
          wantedBy = [ "multi-user.target" ];
          unitConfig = {
            ConditionPathExists = "/var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub";
            RequiresMountsFor = [ "/var/lib/state" ];
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${lib.getExe' pkgs.coreutils "install"} -D -m 0644 /var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub /var/lib/state/warpgate/agent-keys/coding.pub";
          };
        };
      };
    module =
      { ... }:
      {
        imports = [ accessModule ];

        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/warpgate";
            mountPoint = "/var/lib/state/warpgate";
          }
        ];

        networking.firewall.allowedTCPPorts = [
          2222
          8091
        ];

        homelab.access = {
          warpgate = {
            listenAddress = "0.0.0.0";
            sshPort = 2222;
            smortressTargetHost = "169.254.244.87";
            agentPublicKeyFile = "/var/lib/state/warpgate/agent-keys/coding.pub";
          };
          rootAccess.listenAddress = "0.0.0.0";
        };
      };
    credentials = {
      admin-password = {
        credential = "adminPassword";
        sopsFile = ../../secrets/smortress/warpgate.yaml;
        key = "warpgate-admin-password";
        format = "yaml";
      };
      admin-token = {
        credential = "adminToken";
        sopsFile = ../../secrets/smortress/warpgate.yaml;
        key = "warpgate-admin-token";
        format = "yaml";
      };
      encryption-keys = {
        credential = "dbEncryptionKeys";
        sopsFile = ../../secrets/smortress/warpgate.yaml;
        key = "warpgate-encryption-keys";
        format = "yaml";
      };
      password-hash = {
        credential = "password-hash";
        sopsFile = ../../secrets/smortress/root-access.yaml;
        key = "root-access-password-hash";
        format = "yaml";
      };
      totp-secret = {
        credential = "totp-secret";
        sopsFile = ../../secrets/smortress/root-access.yaml;
        key = "root-access-totp-secret";
        format = "yaml";
      };
    };
  };

  perSystem = { pkgs, lib, ... }:
    let
      rootAccess = pkgs.callPackage ../../packages/root-access/package.nix { };
      evaluated = inputs.nixpkgs.lib.nixosSystem {
        system = pkgs.stdenv.hostPlatform.system;
        modules = [ accessModule ];
      };
      moduleCfg = evaluated.config;
      overridden = inputs.nixpkgs.lib.nixosSystem {
        system = pkgs.stdenv.hostPlatform.system;
        modules = [
          accessModule
          {
            homelab.access = {
              warpgate = {
                databaseUrlFile = "/run/secrets/warpgate-db-url";
                smortressTargetHost = "smortress.example";
                externalHost = "access.example.com";
                listenAddress = "0.0.0.0";
              };
              rootAccess.webPort = 18091;
            };
          }
        ];
      };
      overriddenCfg = overridden.config;
      actual = {
        rootAccessUid = moduleCfg.users.users."root-access".uid;
        rootAccessGid = moduleCfg.users.groups."root-access".gid;
        warpgateUid = moduleCfg.users.users.warpgate.uid;
        warpgateGid = moduleCfg.users.groups.warpgate.gid;
        warpgateUser = moduleCfg.systemd.services.warpgate.serviceConfig.User;
        warpgateGroup = moduleCfg.systemd.services.warpgate.serviceConfig.Group;
        warpgateDynamicUser = moduleCfg.systemd.services.warpgate.serviceConfig.DynamicUser;
        warpgateStateDirectory = moduleCfg.systemd.services.warpgate.serviceConfig.StateDirectory;
        warpgateStateDirectoryMode = moduleCfg.systemd.services.warpgate.serviceConfig.StateDirectoryMode;
        warpgateExecStartIsScript = lib.hasSuffix "/bin/warpgate-start" (toString moduleCfg.systemd.services.warpgate.serviceConfig.ExecStart);
        warpgateDatabaseUrl = moduleCfg.services.warpgate.settings.database_url;
        warpgateEncryptionFile = moduleCfg.services.warpgate.databaseEncryptionKeysFile;
        warpgateHttpListen = moduleCfg.services.warpgate.settings.http.listen;
        warpgateSshListen = moduleCfg.services.warpgate.settings.ssh.listen;
        warpgateHttpExternalPort = moduleCfg.services.warpgate.settings.http.external_port;
        warpgateSshExternalPort = moduleCfg.services.warpgate.settings.ssh.external_port;
        warpgateTlsCertificate = moduleCfg.services.warpgate.settings.http.certificate;
        warpgateTlsKey = moduleCfg.services.warpgate.settings.http.key;
        warpgateRecordSessions = moduleCfg.homelab.access.warpgate.recordSessions;
        warpgateHostKeyVerification = moduleCfg.services.warpgate.settings.ssh.host_key_verification;
        brokerUser = moduleCfg.systemd.services.root-access-broker.serviceConfig.User;
        brokerExec = lib.hasSuffix "/bin/root-access-broker" (toString moduleCfg.systemd.services.root-access-broker.serviceConfig.ExecStart);
        brokerWarpgateAccess = lib.hasSuffix "/bin/warpgate-access" moduleCfg.systemd.services.root-access-broker.environment.ROOT_ACCESS_WARPGATE_ACCESS;
        brokerLoadCredential = moduleCfg.systemd.services.root-access-broker.serviceConfig.LoadCredential;
        webUser = moduleCfg.systemd.services.root-access-web.serviceConfig.User;
        webGroup = moduleCfg.systemd.services.root-access-web.serviceConfig.Group;
        webExec = lib.hasSuffix "/bin/root-access-web --listen 127.0.0.1:8091 --runtime-dir /run/root-access --socket /run/root-access/control.sock --assets-dir ${rootAccess}/share/root-access/assets" (toString moduleCfg.systemd.services.root-access-web.serviceConfig.ExecStart);
        webAssetsDir = moduleCfg.homelab.access.rootAccess.assetsDir;
        webLoadCredential = moduleCfg.systemd.services.root-access-web.serviceConfig.LoadCredential;
        runtimeDirRule = lib.elem "d /run/root-access 0750 root root-access -" moduleCfg.systemd.tmpfiles.rules;
        gitopsRoleNames = [ "smortress-root" "smoresnet-root" "smorespro-root" ];
      };
      overriddenActual = {
        databaseUrlFile = overriddenCfg.services.warpgate.databaseUrlFile;
        databaseUrlSettingIsNull = overriddenCfg.services.warpgate.settings.database_url == null;
        httpListen = overriddenCfg.services.warpgate.settings.http.listen;
        externalHost = overriddenCfg.services.warpgate.settings.external_host;
        databaseUrlCredential = lib.elem "databaseUrl" overriddenCfg.systemd.services.warpgate.serviceConfig.LoadCredential;
        warpgateExecStartIsScript = lib.hasSuffix "/bin/warpgate-start" (toString overriddenCfg.systemd.services.warpgate.serviceConfig.ExecStart);
        webExec = lib.hasSuffix "/bin/root-access-web --listen 127.0.0.1:18091 --runtime-dir /run/root-access --socket /run/root-access/control.sock --assets-dir ${rootAccess}/share/root-access/assets" (toString overriddenCfg.systemd.services.root-access-web.serviceConfig.ExecStart);
      };
      overriddenExpected = {
        databaseUrlFile = "/run/secrets/warpgate-db-url";
        databaseUrlSettingIsNull = true;
        httpListen = "0.0.0.0:18020";
        externalHost = "access.example.com";
        databaseUrlCredential = true;
        warpgateExecStartIsScript = true;
        webExec = true;
      };
      expected = {
        rootAccessUid = 65532;
        rootAccessGid = 65532;
        warpgateUid = 1000;
        warpgateGid = 1000;
        warpgateUser = "warpgate";
        warpgateGroup = "warpgate";
        warpgateDynamicUser = false;
        warpgateStateDirectory = "state/warpgate";
        warpgateStateDirectoryMode = "0750";
        warpgateExecStartIsScript = true;
        warpgateDatabaseUrl = "sqlite:/var/lib/state/warpgate/db";
        warpgateEncryptionFile = "/run/secrets/warpgate-encryption-keys";
        warpgateHttpListen = "127.0.0.1:18020";
        warpgateSshListen = "127.0.0.1:18021";
        warpgateHttpExternalPort = 443;
        warpgateSshExternalPort = 2222;
        warpgateTlsCertificate = "/var/lib/state/warpgate/tls.certificate.pem";
        warpgateTlsKey = "/var/lib/state/warpgate/tls.key.pem";
        warpgateRecordSessions = true;
        warpgateHostKeyVerification = "auto_reject";
        brokerUser = "root";
        brokerExec = true;
        brokerWarpgateAccess = true;
        brokerLoadCredential = [ "adminToken" ];
        webUser = "root-access";
        webGroup = "root-access";
        webExec = true;
        webAssetsDir = "${rootAccess}/share/root-access/assets";
        webLoadCredential = [
          "password-hash"
          "totp-secret"
        ];
        runtimeDirRule = true;
        gitopsRoleNames = [ "smortress-root" "smoresnet-root" "smorespro-root" ];
      };
      guestCfg = inputs.self.nixosConfigurations.warpgate.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      guestIface = (builtins.head guestCfg.microvm.interfaces).id;
      guestAddress = lib.head (
        lib.splitString "/" (
          builtins.head guestCfg.systemd.network.networks."10-guest".address
        )
      );
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      expectedCredentialFiles = {
        adminPassword = "/run/secrets/warpgate-admin-password";
        adminToken = "/run/secrets/warpgate-admin-token";
        dbEncryptionKeys = "/run/secrets/warpgate-encryption-keys";
        password-hash = "/run/secrets/warpgate-password-hash";
        totp-secret = "/run/secrets/warpgate-totp-secret";
      };
      secretSpecs = {
        warpgate-admin-password = {
          key = "warpgate-admin-password";
          sopsFile = "secrets/smortress/warpgate.yaml";
        };
        warpgate-admin-token = {
          key = "warpgate-admin-token";
          sopsFile = "secrets/smortress/warpgate.yaml";
        };
        warpgate-encryption-keys = {
          key = "warpgate-encryption-keys";
          sopsFile = "secrets/smortress/warpgate.yaml";
        };
        warpgate-password-hash = {
          key = "root-access-password-hash";
          sopsFile = "secrets/smortress/root-access.yaml";
        };
        warpgate-totp-secret = {
          key = "root-access-totp-secret";
          sopsFile = "secrets/smortress/root-access.yaml";
        };
      };
      secretOk =
        attr:
        let
          expectedSecret = secretSpecs.${attr};
          secret = hostCfg.sops.secrets.${attr};
        in
        builtins.hasAttr attr hostCfg.sops.secrets
        && secret.key == expectedSecret.key
        && secret.format == "yaml"
        && secret.owner == "microvm"
        && secret.mode == "0400"
        && secret.restartUnits == [ "microvm@warpgate.service" ]
        && lib.hasSuffix expectedSecret.sopsFile (toString secret.sopsFile);
      expectedRoutes = [
        {
          service = "svc:root-access";
          target = "http://10.0.0.50:8091";
        }
        {
          service = "svc:access";
          target = "https+insecure://10.0.0.50:18020";
        }
        {
          service = "svc:access";
          protocol = "tcp";
          port = 2222;
          target = "tcp://10.0.0.50:2222";
        }
      ];
      routeMatches =
        expectedRoute: route:
        lib.all (field: route.${field} == expectedRoute.${field}) (builtins.attrNames expectedRoute);
      warpgateRules = [
        ''iifname "${guestIface}" ip saddr ${guestAddress} ip daddr 100.64.0.0/10 tcp dport 22 accept''
        ''iifname "${guestIface}" ip saddr ${guestAddress} ip daddr { 1.1.1.1, 8.8.8.8 } udp dport 53 accept''
        ''iifname "${guestIface}" ip saddr ${guestAddress} ip daddr { 1.1.1.1, 8.8.8.8 } tcp dport 53 accept''
      ];
      keyPublish = hostCfg.systemd.services.warpgate-agent-key-publish;
      wiringChecks = [
        {
          ok = guestAddress == "10.0.0.50";
          msg = "guest address";
        }
        {
          ok = lib.any (
            d:
            d.path == "/var/lib/state/warpgate"
            && d.mode == "0750"
            && d.user == "1000"
            && d.group == "1000"
          ) hostCfg.homelab.storage.stateDirs;
          msg = "host storage stateDirs option";
        }
        {
          ok = lib.elem "d /var/lib/state/warpgate 0750 1000 1000 -" hostCfg.systemd.tmpfiles.rules;
          msg = "host warpgate state tmpfiles rule";
        }
        {
          ok =
            lib.length (
              builtins.filter (
                r: r.service == "svc:access" || r.service == "svc:root-access"
              ) hostCfg.homelab.tailscaleServe.routes
            ) == 3
            && lib.all (
              expectedRoute: lib.any (routeMatches expectedRoute) hostCfg.homelab.tailscaleServe.routes
            ) expectedRoutes;
          msg = "host Tailscale Serve routes";
        }
        {
          ok = lib.all (rule: lib.hasInfix rule hostCfg.networking.firewall.extraForwardRules) warpgateRules;
          msg = "host Warpgate forward rules";
        }
        {
          ok = lib.hasInfix
            ''iifname "${hostCfg.services.tailscale.interfaceName}" oifname "${guestIface}" ip daddr 10.0.0.50 tcp dport 18020 accept''
            hostCfg.networking.firewall.extraForwardRules;
          msg = "host Warpgate Tailscale ingress rule";
        }
        {
          ok = hostCfg.networking.firewall.interfaces.${guestIface}.allowedTCPPorts == [ 22 ];
          msg = "host Warpgate interface allowed TCP port 22";
        }
        {
          ok =
            hostCfg.networking.nftables.tables ? homelab_warpgate_nat
            && lib.hasInfix
              "ip saddr 10.0.0.50 ip daddr != 10.0.0.0/24 masquerade"
              hostCfg.networking.nftables.tables.homelab_warpgate_nat.content;
          msg = "host local Warpgate NAT table";
        }
        {
          ok = keyPublish.before == [ "microvm@warpgate.service" ];
          msg = "warpgate key-publish before";
        }
        {
          ok = keyPublish.unitConfig.ConditionPathExists == "/var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub";
          msg = "warpgate key-publish ConditionPathExists";
        }
        {
          ok =
            lib.hasInfix "/var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub" keyPublish.serviceConfig.ExecStart
            && lib.hasInfix "/var/lib/state/warpgate/agent-keys/coding.pub" keyPublish.serviceConfig.ExecStart;
          msg = "warpgate key-publish ExecStart";
        }
        {
          ok = lib.all secretOk (builtins.attrNames secretSpecs);
          msg = "host Warpgate and root-access SOPS secrets";
        }
        {
          ok = lib.all (
            cred: (credentialFiles.${cred} or null) == expectedCredentialFiles.${cred}
          ) (builtins.attrNames expectedCredentialFiles);
          msg = "guest credential files";
        }
        {
          ok =
            map (s: {
              inherit (s) proto tag source mountPoint;
            }) guestCfg.microvm.shares == [
              {
                proto = "virtiofs";
                tag = "state";
                source = "/var/lib/state/warpgate";
                mountPoint = "/var/lib/state/warpgate";
              }
            ];
          msg = "guest shares";
        }
        {
          ok = lib.all (port: builtins.elem port guestCfg.networking.firewall.allowedTCPPorts) [ 2222 8091 ];
          msg = "guest allowed TCP ports";
        }
        {
          ok =
            guestCfg.homelab.access.warpgate.listenAddress == "0.0.0.0"
            && guestCfg.homelab.access.warpgate.sshPort == 2222
            && guestCfg.homelab.access.warpgate.httpPort == 18020
            && guestCfg.homelab.access.warpgate.smortressTargetHost == "169.254.244.87"
            && guestCfg.homelab.access.warpgate.agentPublicKeyFile == "/var/lib/state/warpgate/agent-keys/coding.pub"
            && guestCfg.homelab.access.rootAccess.listenAddress == "0.0.0.0"
            && guestCfg.homelab.access.rootAccess.passwordHashFile == "/run/secrets/warpgate-password-hash"
            && guestCfg.homelab.access.rootAccess.totpSecretFile == "/run/secrets/warpgate-totp-secret";
          msg = "guest homelab.access settings";
        }
      ];
      wiringFailed = map (c: c.msg) (builtins.filter (c: !c.ok) wiringChecks);
      moduleCheck = pkgs.runCommand "check-access-module" {
        nativeBuildInputs = [
          pkgs.diffutils
          pkgs.gnugrep
        ];
      } ''
        cat > "$TMPDIR/actual.json" <<'EOF'
        ${builtins.toJSON actual}
        EOF
        cat > "$TMPDIR/expected.json" <<'EOF'
        ${builtins.toJSON expected}
        EOF
        diff -u "$TMPDIR/expected.json" "$TMPDIR/actual.json"
        cat > "$TMPDIR/overridden-actual.json" <<'EOF'
        ${builtins.toJSON overriddenActual}
        EOF
        cat > "$TMPDIR/overridden-expected.json" <<'EOF'
        ${builtins.toJSON overriddenExpected}
        EOF
        diff -u "$TMPDIR/overridden-expected.json" "$TMPDIR/overridden-actual.json"
        grep -q 'When Warpgate runs in a guest' ${./gitops/targets.yaml}
        grep -q 'host: 127.0.0.1' ${./gitops/targets.yaml}
        grep -q 'name: smortress-root' ${./gitops/roles.yaml}
        grep -q 'name: smoresnet-root' ${./gitops/roles.yaml}
        grep -q 'name: smorespro-root' ${./gitops/roles.yaml}
        grep -q 'host: 127.0.0.1' ${moduleCfg.homelab.access.warpgate.gitops.directory}/targets.yaml
        grep -q 'host: smortress.example' ${overriddenCfg.homelab.access.warpgate.gitops.directory}/targets.yaml
        test -r ${moduleCfg.homelab.access.rootAccess.assetsDir}/style.css
        test -r ${moduleCfg.homelab.access.rootAccess.assetsDir}/root-access/root-access.css
        test -r ${moduleCfg.homelab.access.rootAccess.assetsDir}/favicon.ico
        test -r ${moduleCfg.homelab.access.rootAccess.assetsDir}/fonts/work-sans-latin.woff2
        grep -q 'run --enable-admin-token' ${moduleCfg.systemd.services.warpgate.serviceConfig.ExecStart}
        grep -q 'mv -f "$tmp" "$cfg"' ${moduleCfg.systemd.services.warpgate.serviceConfig.ExecStart}
        grep -q 'config apply --yes' ${moduleCfg.systemd.services.warpgate-gitops.serviceConfig.ExecStart}
        grep -q 'must run as root' ${moduleCfg.systemd.services.root-access-broker.environment.ROOT_ACCESS_WARPGATE_ACCESS}
        grep -q 'credentials/databaseUrl' ${overriddenCfg.systemd.services.warpgate.serviceConfig.ExecStart}
        grep -q -- "--external-host access.example.com" ${overriddenCfg.systemd.services.warpgate.serviceConfig.ExecStart}
        touch $out
      '';
    in
    {
      packages.root-access = rootAccess;
      checks.root-access = rootAccess;
      checks.access-module = moduleCheck;
      checks.access-wiring =
        if wiringFailed != [ ] then
          throw "access-wiring check failed: ${lib.concatStringsSep ", " wiringFailed}"
        else
          pkgs.runCommand "check-access-wiring" { } "touch $out";
    };
}
