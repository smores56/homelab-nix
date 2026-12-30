{ lib, ... }:
{
  flake.modules.nixos.edge-network =
    { config, lib, ... }:
    let
      cfg = config.homelab.edge.network;
      ts = config.homelab.edge.tailscale;
      tailscaleInterface = config.services.tailscale.interfaceName;
    in
    {
      options.homelab.edge.network = {
        interface = lib.mkOption {
          type = lib.types.str;
          default = "eth0";
          description = "Public NIC name on the edge VPS (matching the fixed provider address).";
        };
        address = lib.mkOption {
          type = lib.types.str;
          default = "192.236.188.99";
          description = "Public IPv4 address of the edge VPS.";
        };
        prefixLength = lib.mkOption {
          type = lib.types.ints.between 0 32;
          default = 26;
          description = "Prefix length of the edge VPS public subnet.";
        };
        gateway = lib.mkOption {
          type = lib.types.str;
          default = "192.236.188.65";
          description = "Default IPv4 gateway for the edge VPS.";
        };
        nameservers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "8.8.8.8" ];
          description = "Resolvers for the static edge network.";
        };
        pingLimit = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Optional ICMP echo rate limit passed to networking.firewall.pingLimit.
            The syntax depends on networking.firewall.backend; leave null to
            accept pings without a rate limit.
          '';
        };
        breakGlassPublicSsh = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Temporary migration break-glass: open public TCP 22 for key-only
            root SSH in case Tailscale access is lost during the reinstall.
            Remove this option and its host setting once Tailscale access is
            verified; the final edge firewall exposes only TCP 443 (plus UDP
            41641 and ICMP ping).
          '';
        };
      };

      options.homelab.edge.tailscale = {
        port = lib.mkOption {
          type = lib.types.port;
          default = 41641;
          description = ''
            UDP port for Tailscale WireGuard traffic, opened on the public
            interface. Keep the node identity by preserving
            /var/lib/tailscale/tailscaled.state (a recovery-kit item); the
            node name and tag:vps survive a reinstall only when that state is
            restored.
          '';
        };
        authKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Optional runtime file containing a Tailscale auth key for first
            join. The key is a secret and must come from runtime storage, never
            from the Nix store. Prefer joining manually on the console or
            preserving /var/lib/tailscale when the node identity already exists.
          '';
        };
      };

      config = {
        # Static public address from the provider; DHCP is disabled on the
        # public NIC and predictable interface names are off so eth0 is stable.
        networking = {
          useDHCP = lib.mkDefault false;
          usePredictableInterfaceNames = lib.mkDefault false;
          defaultGateway = lib.mkDefault {
            address = cfg.gateway;
            interface = cfg.interface;
          };
          nameservers = lib.mkDefault cfg.nameservers;
          interfaces.${cfg.interface} = {
            useDHCP = lib.mkDefault false;
            ipv4.addresses = lib.mkDefault [
              {
                address = cfg.address;
                prefixLength = cfg.prefixLength;
              }
            ];
          };

          # Public edge firewall: 443/tcp for Caddy, 41641/udp for Tailscale,
          # ICMP echo, and SSH only on tailscale0; the temporary
          # breakGlassPublicSsh option also opens public 22/tcp. Port 80 is
          # never open. All ports are forced so a composed base or guest
          # module cannot silently add a public listener.
          firewall = {
            enable = lib.mkDefault true;
            allowPing = lib.mkForce true;
            pingLimit = lib.mkIf (cfg.pingLimit != null) cfg.pingLimit;
            allowedTCPPortRanges = lib.mkForce [ ];
            allowedUDPPortRanges = lib.mkForce [ ];
            allowedTCPPorts = lib.mkForce (
              lib.optionals cfg.breakGlassPublicSsh [ 22 ] ++ [ 443 ]
            );
            allowedUDPPorts = lib.mkForce [ config.services.tailscale.port ];
            interfaces.${tailscaleInterface} = {
              allowedTCPPorts = lib.mkForce [ 22 ];
              allowedTCPPortRanges = lib.mkForce [ ];
              allowedUDPPorts = lib.mkForce [ ];
              allowedUDPPortRanges = lib.mkForce [ ];
            };
          };
        };

        services.tailscale = {
          enable = lib.mkDefault true;
          openFirewall = lib.mkForce false;
          port = lib.mkDefault ts.port;
          # Normal priority rather than mkDefault so composing with base.nix
          # (which also mkDefaults --ssh=false) does not concatenate the flag twice.
          extraUpFlags = [ "--ssh=false" ];
          extraSetFlags = lib.mkDefault [ "--ssh=false" ];
          authKeyFile = lib.mkIf (ts.authKeyFile != null) ts.authKeyFile;
        };

        assertions = [
          {
            assertion = !(lib.elem 80 config.networking.firewall.allowedTCPPorts);
            message = "edge-network: port 80 must stay closed; Caddy uses TLS-ALPN-01 on 443 only.";
          }
          {
            assertion = cfg.breakGlassPublicSsh || !(lib.elem 22 config.networking.firewall.allowedTCPPorts);
            message = "edge-network: port 22 is tailnet-only (tailscale0), not public, unless the temporary break-glass option is enabled.";
          }
          {
            assertion = lib.all (iface: iface == "lo") config.networking.firewall.trustedInterfaces;
            message = "edge-network: do not trust interfaces other than loopback.";
          }
          {
            assertion = config.networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts == [
              22
            ];
            message = "edge-network: tailscale0 allows only SSH port 22/tcp.";
          }
        ];
      };
    };
}
