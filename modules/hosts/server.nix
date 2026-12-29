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
      beszel-agent
      gpu-host
      tailscale-serve
    ]) ++ [
      {
        networking.hostName = "smortress";
        # Warpgate's guest reaches the host's SSH target through its tap
        # gateway address (169.254.244.87).
        networking.firewall.interfaces.vm-2dd55c81.allowedTCPPorts = [ 22 ];
        # Egress NAT is limited to the guests that need Internet access;
        # coding, assistant and inference stay without a NAT path.
        networking.firewall.extraCommands = ''
          for src in 10.0.0.2 10.0.0.5 10.0.0.22 10.0.0.23 10.0.0.25 10.0.0.50; do
            iptables -t nat -C POSTROUTING -s "$src/32" ! -d 10.0.0.0/24 -j MASQUERADE 2>/dev/null ||
              iptables -t nat -A POSTROUTING -s "$src/32" ! -d 10.0.0.0/24 -j MASQUERADE
          done
          # Syncthing peers use smortress:22000 directly on the tailnet.
          iptables -t nat -C PREROUTING -i tailscale0 -p tcp --dport 22000 -j DNAT --to-destination 10.0.0.5:22000 2>/dev/null ||
            iptables -t nat -A PREROUTING -i tailscale0 -p tcp --dport 22000 -j DNAT --to-destination 10.0.0.5:22000
          iptables -t nat -C PREROUTING -i tailscale0 -p udp --dport 22000 -j DNAT --to-destination 10.0.0.5:22000 2>/dev/null ||
            iptables -t nat -A PREROUTING -i tailscale0 -p udp --dport 22000 -j DNAT --to-destination 10.0.0.5:22000
        '';
        homelab.tailscaleServe.routes = [
          {
            service = "svc:opds";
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
          users.smores.authorizedKeys = [
            "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBCJSfpDlTHnr5KOVXdZSDb5zT+Ak8zVDw0AVBJFZ6DHxHvFJ+6R2sUquzxuZITISySF1qEVZ60g7D5zrK7nzIC4dFO3LsjwXzK78uoE0D0gIH2EMi9mcoITWoIpMpVKZ4w== smores@smortress"
          ];
          users.root.authorizedKeys = [
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
          ];
          sudo.authorizedKeys = [
            "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIPV4rA2BI610ac+A27J0862eHzkNqjcFALn30cu4sBfFAAAABHNzaDo= smores-sudo-key1"
            "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAILC8i0j4ebuXwyW1L7YuYtb1EEs/P/6OZ+kchvWBS5c3AAAABHNzaDo= smores-sudo-key2"
            "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIH3NQmYJwyzwInxR4DwFoOygNi8QYTtuKpRIoVSxhVD6AAAABHNzaDo= smores-sudo-key3"
          ];
        };
      }
    ];
  };
}
