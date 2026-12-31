{ config, lib, ... }:
let
  guests = config.guests;
  estate = config.homelab.estate;
  hostnameFor = label: if label == "@" then estate.domain else "${label}.${estate.domain}";
  guestHosts = lib.filterAttrs (_: h: h.guest != null) estate.hosts;

  edgeCaddy =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.edge.caddy;
      site = pkgs.callPackage ../../packages/edge-site/package.nix { };
      apex = estate.domain;
      cacheHost = hostnameFor "cache";
      recoveryHost = hostnameFor "recovery";
      staticHosts = map hostnameFor (
        lib.attrNames (lib.filterAttrs (_: h: h.guest == null) estate.hosts)
      );
      tls = ''
        tls {
          key_type p384
          protocols tls1.2 tls1.3
          issuer acme {
            disable_http_challenge
          }
        }
      '';
      vhost = extra: {
        logFormat = null;
        extraConfig = tls + extra;
      };
      guestUpstream = hostname: g: cfg.guestUpstreams.${hostname} or "${g.address}:${toString g.port}";
      guestVhosts = lib.mapAttrs' (
        label: h:
        let
          hostname = hostnameFor label;
          g = guests.${h.guest};
        in
        lib.nameValuePair hostname (vhost ''
          encode zstd gzip
          # Caddy rewrites Host to the upstream name for HTTPS upstreams, and
          # Tailscale Serve copies Host into X-Forwarded-Host; preserve the
          # public Host so guest apps see the browser's origin.
          reverse_proxy ${guestUpstream hostname g} {
            header_up Host {host}
          }
        '')
      ) guestHosts;
      guestDomains = map hostnameFor (lib.attrNames guestHosts);
    in
    {
      options.homelab.edge.caddy = {
        acmeEmail = lib.mkOption {
          type = lib.types.str;
          default = "sam@sammohr.dev";
          description = "ACME account contact address. Not a secret.";
        };
        cacheUpstream = lib.mkOption {
          type = lib.types.str;
          default = "https://cache.invalid";
          description = ''
            Upstream URL for cache.<domain>, the Harmonia cache on smortress
            reached over Tailscale (its Service address). The placeholder is
            replaced by the coordinator with the real tailnet Service URL.
          '';
        };
        guestUpstreams = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = ''
            Optional per-domain reverse_proxy URL overrides for guest metadata.
            Without an override a guest is proxied to its microVM address and
            port. The coordinator sets the Tailscale Service URLs here when the
            edge reaches server guests through Tailscale Services.
          '';
        };
        guestProxy = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Generate public Caddy virtual hosts for homelab.estate.hosts entries
              with a guest. Disable this only when another module provides the
              same guest virtual hosts.
            '';
          };
        };
        resumeUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://github.com/smores56/resume/releases/latest/download/samuel-mohr-resume.pdf";
          description = "Target of the 302 resume redirect.";
        };
        keyboardsUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://github.com/smores56/keyboards";
          description = "Target of the 301 keyboards redirect.";
        };
        bootstrapTarget = lib.mkOption {
          type = lib.types.str;
          default = "https://github.com/smores56/homelab-nix";
          description = ''
            Target of the 302 bootstrap installer redirect. The old
            dotfiles bootstrap script was removed with mise; the coordinator
            should point this at the replacement installer or drop the name
            from DNS if no replacement exists.
          '';
        };
        recoveryReaderPort = lib.mkOption {
          type = lib.types.port;
          default = 9898;
          description = "Loopback port of the recovery reader gate (must match homelab.edge.recovery.readerPort).";
        };
        recoveryCopypartyPort = lib.mkOption {
          type = lib.types.port;
          default = 3923;
          description = "Loopback port of copyparty behind the recovery gate (must match homelab.edge.recovery.copypartyPort).";
        };
      };

      config = lib.mkMerge [
        {
          services.caddy = {
            enable = lib.mkDefault true;
            openFirewall = lib.mkForce false;
            enableReload = lib.mkDefault false;
            email = lib.mkDefault cfg.acmeEmail;
            globalConfig = ''
              admin off
              auto_https disable_redirects
            '';
            virtualHosts = {
              ${apex} = vhost ''
                encode zstd gzip
                root * ${site}
                header {
                  Content-Security-Policy "default-src 'self'; img-src 'self' data:; style-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
                  Referrer-Policy "strict-origin-when-cross-origin"
                  X-Content-Type-Options "nosniff"
                }
                @collage path /collage.jpg /collage-small.jpg
                handle @collage {
                  rewrite * /sammohr.dev{uri}
                  file_server
                }
                handle / {
                  rewrite * /sammohr.dev/index.html
                  file_server
                }
                handle {
                  file_server
                }
              '';
              "www.${apex}" = vhost ''
                header X-Robots-Tag noindex
                redir https://${apex}{uri} 301
              '';
              "resume.${apex}" = vhost ''
                header X-Robots-Tag noindex
                redir ${cfg.resumeUrl} 302
              '';
              "keyboards.${apex}" = vhost ''
                header X-Robots-Tag noindex
                redir ${cfg.keyboardsUrl} 301
              '';
              "bootstrap.${apex}" = vhost ''
                header X-Robots-Tag noindex
                redir ${cfg.bootstrapTarget} 302
              '';
              "mta-sts.${apex}" = vhost ''
                respond /.well-known/mta-sts.txt <<POLICY
                version: STSv1
                mode: testing
                max_age: 86400
                mx: us1-smtp.messagingengine.com
                mx: us2-smtp.messagingengine.com

                POLICY
                respond 404
              '';
              ${recoveryHost} = vhost ''
                forward_auth 127.0.0.1:${toString cfg.recoveryReaderPort} {
                  uri /auth
                  header_up X-Original-URI {http.request.uri}
                  header_up X-Real-IP {remote_host}
                }
                header X-Robots-Tag noindex
                header Cache-Control "private, no-store"
                handle /lock {
                  reverse_proxy 127.0.0.1:${toString cfg.recoveryReaderPort}
                }
                handle {
                  reverse_proxy 127.0.0.1:${toString cfg.recoveryCopypartyPort} {
                    header_up -Authorization
                  }
                }
              '';
              ${cacheHost} = vhost ''
                @cache path /nix-cache-info /*.narinfo /nar/*
                handle @cache {
                  reverse_proxy ${cfg.cacheUpstream}
                }
                handle {
                  respond 404
                }
              '';
            };
          };

          assertions = [
            {
              assertion = lib.all (domain: !(lib.elem domain staticHosts)) guestDomains;
              message = "edge-caddy: a guest domain collides with an edge-owned static site name.";
            }
            {
              assertion = lib.all (
                label:
                let
                  hostname = hostnameFor label;
                  h = estate.hosts.${label};
                in
                config.services.caddy.virtualHosts ? ${hostname}
                && (h.guest == null || guests ? ${h.guest})
              ) (lib.attrNames estate.hosts);
              message = "edge-caddy: every homelab.estate host needs a Caddy virtual host and, when guest-backed, a declared guest.";
            }
            {
              assertion = !config.services.caddy.openFirewall;
              message = "edge-caddy: services.caddy.openFirewall must stay false; the edge firewall opens 443/tcp itself.";
            }
            {
              assertion = !config.services.caddy.enableReload;
              message = "edge-caddy: admin is off, so Caddy must restart rather than reload on change.";
            }
          ];

          system.checks = [
            (pkgs.runCommand "check-edge-caddy-config" { nativeBuildInputs = [ pkgs.caddy ]; } ''
              set -eu
              export HOME="$TMPDIR"
              caddy validate --config ${config.services.caddy.configFile} --adapter caddyfile
              touch $out
            '')
          ];
        }
        (lib.mkIf (cfg.guestProxy.enable && guestHosts != { }) {
          services.caddy.virtualHosts = guestVhosts;
        })
      ];
    };
in
{
  flake.modules.nixos.edge-caddy = edgeCaddy;

  homelab.estate.hosts = {
    "@" = { };
    www = { };
    resume = { };
    keyboards = { };
    bootstrap = { };
    "mta-sts" = { };
    recovery = { };
    cache = { };
  };

  perSystem = { pkgs, ... }: {
    packages.edge-site = pkgs.callPackage ../../packages/edge-site/package.nix { };
  };
}
