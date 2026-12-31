# The hub is the `beszel` guest. The host-level agent monitors the server
# itself (systemd units, SMART, filesystems), so it is exposed as the NixOS
# feature module `beszel-agent` for the server host to compose.
{ inputs, lib, ... }:
let
  address = "10.0.0.6";
  port = 8090;

  hubGuestModule =
    { lib, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/beszel";
          mountPoint = "/var/lib/state/beszel";
        }
        {
          proto = "virtiofs";
          tag = "socket";
          source = "/var/lib/cache/beszel-socket";
          mountPoint = "/beszel_socket";
        }
      ];

      services.beszel.hub = {
        enable = true;
        host = "0.0.0.0";
        port = port;
        dataDir = "/var/lib/state/beszel";
      };

      # /var/lib/state/beszel is a root-owned share from smortress and the old
      # hub ran as root. DynamicUser would relocate state under /var/lib/private.
      systemd.services.beszel-hub = {
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          User = lib.mkForce "root";
          Group = lib.mkForce "root";
          PrivateUsers = lib.mkForce false;
          StateDirectory = lib.mkForce "state/beszel";
          StateDirectoryMode = lib.mkForce "0750";
        };
        unitConfig.RequiresMountsFor = [ "/var/lib/state/beszel" ];
      };
    };

  agentHostModule =
    { lib, ... }:
    {
      services.beszel.agent = {
        enable = true;
        dataDir = "/var/lib/cache/beszel-agent";
        environment = {
          LISTEN = "/var/lib/cache/beszel-socket/beszel.sock";
          KEY_FILE = "/run/secrets/beszel-agent-key";
          TOKEN_FILE = "/run/secrets/beszel-agent-token";
          SERVICE_PATTERNS = "*.service";
          SKIP_GPU = true;
        };
        smartmon = {
          enable = true;
          deviceAllow = [
            "/dev/nvme0"
            "/dev/nvme0n1"
          ];
        };
      };

      # The agent reads host SMART, filesystem and systemd state and the old
      # unit ran as root with these cache paths. Keep root and explicit state
      # paths.
      systemd.services.beszel-agent = {
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          User = lib.mkForce "root";
          Group = lib.mkForce "root";
          StateDirectory = lib.mkForce "cache/beszel-agent";
          StateDirectoryMode = lib.mkForce "0750";
        };
        unitConfig.RequiresMountsFor = [
          "/var/lib/cache/beszel-agent"
          "/var/lib/cache/beszel-socket"
        ];
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/cache/beszel-agent 0750 root root -"
        "d /var/lib/cache/beszel-socket 0750 root root -"
      ];
    };

  hostModule = {
    homelab.storage.stateDirs = [
      {
        path = "/var/lib/state/beszel";
        mode = "0750";
        user = "root";
        group = "root";
      }
    ];
    homelab.backups.jobs.beszel = {
      sources = [ "/state/beszel" ];
    };
    sops.secrets = {
      beszel-agent-key = {
        sopsFile = ../../secrets/smortress/beszel.yaml;
        format = "yaml";
        restartUnits = [ "beszel-agent.service" ];
      };
      beszel-agent-token = {
        sopsFile = ../../secrets/smortress/beszel.yaml;
        format = "yaml";
        restartUnits = [ "beszel-agent.service" ];
      };
    };
  };
in
{
  config = lib.mkMerge [
    {
      guests.beszel = {
        inherit address port hostModule;
        # The hub runs as root and the share is root-owned; no guest-named
        # uid 1000 account is needed.
        user = null;
        group = null;
        module = hubGuestModule;
      };
      homelab.estate.tailscale.services.dashboard = {
        host = "smortress";
        routes = [
          {
            target = "http://${address}:${toString port}";
          }
        ];
      };
    }
    {
      flake.modules.nixos.beszel-agent = agentHostModule;
      flake.modules.nixos.host-monitoring = agentHostModule;

      perSystem = { pkgs, ... }: {
        checks.service-beszel =
          let
            hub = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                inputs.microvm.nixosModules.microvm
                hubGuestModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "beszel-check";
                }
              ];
            };
            agent = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                agentHostModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "beszel-agent-check";
                }
              ];
            };
            hubCfg = hub.config;
            agentCfg = agent.config;
            hostCfg = inputs.self.nixosConfigurations.smortress.config;
          in
          assert hubCfg.services.beszel.hub.enable;
          assert hubCfg.services.beszel.hub.host == "0.0.0.0";
          assert hubCfg.services.beszel.hub.port == 8090;
          assert hubCfg.services.beszel.hub.dataDir == "/var/lib/state/beszel";
          assert hubCfg.systemd.services.beszel-hub.serviceConfig.User == "root";
          assert hubCfg.systemd.services.beszel-hub.serviceConfig.StateDirectory == "state/beszel";
          assert builtins.filter (a: !a.assertion) hubCfg.assertions == [ ];
          assert agentCfg.services.beszel.agent.enable;
          assert agentCfg.services.beszel.agent.dataDir == "/var/lib/cache/beszel-agent";
          assert agentCfg.services.beszel.agent.environment.LISTEN == "/var/lib/cache/beszel-socket/beszel.sock";
          assert agentCfg.services.beszel.agent.environment.KEY_FILE == "/run/secrets/beszel-agent-key";
          assert agentCfg.services.beszel.agent.environment.TOKEN_FILE == "/run/secrets/beszel-agent-token";
          assert agentCfg.services.beszel.agent.smartmon.enable;
          assert agentCfg.systemd.services.beszel-agent.serviceConfig.User == "root";
          assert builtins.elem "d /var/lib/state/beszel 0750 root root -" hostCfg.systemd.tmpfiles.rules;
          assert hostCfg.services.restic.backups.beszel-r2.paths == [ "/state/beszel" ];
          assert lib.any (
            r: r.service == "svc:dashboard" && r.target == "http://10.0.0.6:8090"
          ) hostCfg.homelab.tailscaleServe.routes;
          assert hostCfg.sops.secrets ? "beszel-agent-key";
          assert hostCfg.sops.secrets ? "beszel-agent-token";
          assert lib.all (
            name:
            lib.hasSuffix "secrets/smortress/beszel.yaml" (
              toString hostCfg.sops.secrets.${name}.sopsFile
            )
            && hostCfg.sops.secrets.${name}.format == "yaml"
            && hostCfg.sops.secrets.${name}.restartUnits == [ "beszel-agent.service" ]
          ) [ "beszel-agent-key" "beszel-agent-token" ];
          pkgs.runCommand "check-service-beszel" { } "touch $out";
      };
    }
  ];
}
