{ inputs, config, ... }:
{
  flake.nixosConfigurations.smortress = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [
      base
      deploy
      guests
      storage
      backups
      github-capture
      beszel-agent
      gpu-host
      tailscale-serve
      cache
      server-hardware
    ]) ++ [
      { networking.hostName = "smortress"; }
      (
        { pkgs, lib, config, ... }:
        let
          guestSecret = guest: sopsFile: {
            inherit sopsFile;
            format = "yaml";
            owner = "microvm";
            mode = "0400";
            restartUnits = [ "microvm@${guest}.service" ];
          };

          tailscaleIface = config.services.tailscale.interfaceName;
          guestIface = name:
            (builtins.head config.microvm.vms.${name}.evaluatedConfig.config.microvm.interfaces).id;
          guestAddress = name:
            lib.head (
              lib.splitString "/" (
                builtins.head config.microvm.vms.${name}.evaluatedConfig.config.systemd.network.networks."10-guest".address
              )
            );
          egressGuests = [
            # Metadata providers, cover downloads and release checks.
            "calibre"
            "immich"
            "syncthing"
            "agent-gateway"
            "agent-browser"
            "collectors"
          ];
          egressRules = lib.concatMapStrings (name: ''
            iifname "${guestIface name}" ip saddr ${guestAddress name} ip daddr != 10.0.0.0/24 accept
          '') egressGuests;
          meshRule = from: to: ports: ''
            iifname "${guestIface from}" ip saddr ${guestAddress from} ip daddr ${guestAddress to} tcp dport { ${lib.concatMapStringsSep ", " toString ports} } accept
          '';
          warpgateRules = ''
            iifname "${guestIface "warpgate"}" ip saddr ${guestAddress "warpgate"} ip daddr 100.64.0.0/10 tcp dport 22 accept
            iifname "${guestIface "warpgate"}" ip saddr ${guestAddress "warpgate"} ip daddr { 1.1.1.1, 8.8.8.8 } udp dport 53 accept
            iifname "${guestIface "warpgate"}" ip saddr ${guestAddress "warpgate"} ip daddr { 1.1.1.1, 8.8.8.8 } tcp dport 53 accept
          '';
          natSources = lib.concatStringsSep ", " (
            map guestAddress (egressGuests ++ [ "warpgate" ])
          );
        in
        {
          # Standalone Home Manager's auto-upgrade timer is a user unit; keep
          # it running at boot and after SSH logout on the headless server.
          users.users.smores.linger = true;

          # Warpgate's guest reaches the host's SSH target through its tap
          # gateway address (169.254.244.87).
          networking.firewall.interfaces.${guestIface "warpgate"}.allowedTCPPorts = [ 22 ];

          # The guests share one /24 on separate taps; the host is the only
          # router. filterForward drops all other forwarding. Coding, assistant
          # and inference have no egress path of their own.
          networking.firewall.extraForwardRules = lib.concatStrings [
            egressRules
            warpgateRules
            (meshRule "agent-coding" "agent-gateway" [ 18011 18012 ])
            (meshRule "agent-coding" "agent-browser" [ 9222 ])
            (meshRule "agent-coding" "inference" [ 8080 ])
            (meshRule "agent-coding" "warpgate" [ 2222 ])
            (meshRule "agent-assistant" "agent-gateway" [ 18011 18012 ])
            (meshRule "agent-assistant" "inference" [ 8080 ])
            (meshRule "collectors" "agent-gateway" [ 18012 ])
            (meshRule "agent-gateway" "immich" [ 2283 ])
          ];

          networking.nftables.tables.homelab_guest_nat = {
            family = "ip";
            content = ''
              chain postrouting {
                type nat hook postrouting priority srcnat; policy accept;
                ip saddr { ${natSources} } ip daddr != 10.0.0.0/24 masquerade
              }
              chain prerouting {
                type nat hook prerouting priority dstnat; policy accept;
                iifname "${tailscaleIface}" tcp dport 22000 dnat to ${guestAddress "syncthing"}:22000
                iifname "${tailscaleIface}" udp dport 22000 dnat to ${guestAddress "syncthing"}:22000
              }
            '';
          };

          # Pull the runner installer into every calibre VM start so a rebuild
          # launches the new runner rather than the previous current symlink.
          systemd.services."microvm@calibre".wants = [ "install-microvm-calibre.service" ];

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
              ExecStart = "${lib.getExe' pkgs.coreutils "install"} -D -m 0644 /var/lib/state/agent/coding/.ssh/id_ed25519_warpgate.pub /var/lib/state/warpgate/agent-keys/agent-coding.pub";
            };
          };

          homelab.cache.enable = true;
          homelab.gpu.host = {
            enable = true;
            iommu = "amd";
            deviceIds = [
              "10de:2204"
              "10de:1aef"
            ];
          };

          # Build the other machines and their Home Manager closures on the
          # server so Harmonia can serve them as well as its own.
          system.extraDependencies = [
            inputs.self.nixosConfigurations.smorespro.config.system.build.toplevel
            inputs.self.nixosConfigurations.smoresnet.config.system.build.toplevel
            inputs.self.homeConfigurations.smorespro.activationPackage
            inputs.self.homeConfigurations.smoresnet.activationPackage
          ];

          sops.secrets = {
            cache-signing-key = {
              sopsFile = ../../secrets/smortress/cache.yaml;
              format = "yaml";
              restartUnits = [ "harmonia.service" ];
            };
            host-jobs-github-token = {
              sopsFile = ../../secrets/smortress/github-capture.yaml;
              format = "yaml";
              restartUnits = [ "github-capture.service" ];
            };
            deploy-notify = {
              sopsFile = ../../secrets/smortress/deploy.yaml;
              format = "yaml";
            };
            restic-password = {
              sopsFile = ../../secrets/smortress/backups.yaml;
              format = "yaml";
            };
            restic-r2-environment = {
              sopsFile = ../../secrets/smortress/backups.yaml;
              format = "yaml";
            };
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
            immich-db-password = guestSecret "immich" ../../secrets/smortress/immich.yaml;
            agent-coding-password = guestSecret "agent-coding" ../../secrets/smortress/agent-coding.yaml;
            agent-assistant-password = guestSecret "agent-assistant" ../../secrets/smortress/agent-assistant.yaml;
            agent-coding-github-token = guestSecret "agent-gateway" ../../secrets/smortress/agent-gateway.yaml;
            agent-immich-api-key = guestSecret "agent-gateway" ../../secrets/smortress/agent-gateway.yaml;
            agent-tinyfish-api-key = guestSecret "agent-gateway" ../../secrets/smortress/agent-gateway.yaml;
            collectors-fastmail-mail-password = guestSecret "collectors" ../../secrets/smortress/collectors.yaml;
            collectors-fastmail-calendar-password = guestSecret "collectors" ../../secrets/smortress/collectors.yaml;
            collectors-simplefin-access-url = guestSecret "collectors" ../../secrets/smortress/collectors.yaml;
            warpgate-admin-password = guestSecret "warpgate" ../../secrets/smortress/warpgate.yaml;
            warpgate-admin-token = guestSecret "warpgate" ../../secrets/smortress/warpgate.yaml;
            warpgate-encryption-keys = guestSecret "warpgate" ../../secrets/smortress/warpgate.yaml;
            root-access-password-hash = guestSecret "warpgate" ../../secrets/smortress/root-access.yaml;
            root-access-totp-secret = guestSecret "warpgate" ../../secrets/smortress/root-access.yaml;
          };

          homelab.tailscaleServe.routes = [
            {
              service = "svc:cache";
              target = "http://127.0.0.1:5000";
            }
            {
              service = "svc:calibre";
              target = "http://10.0.0.7:8083";
            }
            {
              service = "svc:immich";
              target = "http://10.0.0.2:2283";
            }
            {
              service = "svc:navidrome";
              target = "http://10.0.0.3:4533";
            }
            {
              service = "svc:dashboard";
              target = "http://10.0.0.6:8090";
            }
            {
              service = "svc:wallpapers";
              target = "http://10.0.0.4:8485";
            }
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
            {
              service = "svc:agent";
              target = "http://10.0.0.20:49374";
            }
            {
              service = "svc:assistant";
              target = "http://10.0.0.21:49376";
            }
          ];
          homelab.base = {
            # The live server user is 1001:1001 (the laptop stays 1000:1000);
            # restored raw/home files and ACLs depend on this.
            users.smores.uid = 1001;
            users.smores.gid = 1001;
            users.root.authorizedKeys = [
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
            ];
            sudo.authorizedKeys = [
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIPV4rA2BI610ac+A27J0862eHzkNqjcFALn30cu4sBfFAAAABHNzaDo= smores-sudo-key1"
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAILC8i0j4ebuXwyW1L7YuYtb1EEs/P/6OZ+kchvWBS5c3AAAABHNzaDo= smores-sudo-key2"
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIH3NQmYJwyzwInxR4DwFoOygNi8QYTtuKpRIoVSxhVD6AAAABHNzaDo= smores-sudo-key3"
            ];
          };

          assertions = [
            {
              assertion =
                config.users.users.smores.uid == 1001
                && config.users.groups.smores.gid == 1001
                && config.homelab.base.users.smores.uid == 1001
                && config.homelab.base.users.smores.gid == 1001;
              message = "smortress: smores must stay 1001:1001; restored raw/home ownership depends on it (coding 1000, assistant 967).";
            }
          ];
        }
      )
    ];
  };
}
