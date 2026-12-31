{ lib, estate, ... }:

let
  serviceNames = map (label: "svc:" + lib.replaceStrings [ "_" ] [ "-" ] label) (
    lib.attrNames estate.tailscale.services
  );

  policy = {
    # An access rule only ever accepts; anything no rule accepts is dropped.
    acls = [
      {
        action = "accept";
        src = [ "group:owner" ];
        dst = [ "tag:smortress:22" "tag:vps:22" "tag:pi:22" ];
      }
      {
        action = "accept";
        src = [ "group:owner" ];
        dst = [ "tag:smortress:22000" ];
      }
      {
        # Ephemeral GitHub Actions cache writers (tag:ci) may reach only
        # smortress sshd for nix.sshServe (nix-ssh).
        action = "accept";
        src = [ "tag:ci" ];
        dst = [ "tag:smortress:22" ];
      }
      {
        action = "accept";
        src = [ "tag:smortress" ];
        dst = [ "tag:vps:22" ];
      }
      {
        action = "accept";
        src = [ "tag:smortress" ];
        dst = [ "smorespro:22" ];
      }
    ];

    # A Service VIP is not a host, so a grant names the Service rather than an
    # acl destination. One grant per application keeps the admitted set
    # readable from this list.
    grants =
      map
        (dst: {
          src = [ "group:owner" ];
          dst = [ dst ];
          ip = [ "443" ];
        })
        [
          "svc:cache"
          "svc:calibre"
          "svc:immich"
          "svc:navidrome"
          "svc:assistant"
          "svc:agent"
          "svc:dashboard"
          "svc:wallpapers"
          "svc:root-access"
          "svc:access"
          "svc:github-webhook"
          "svc:sdlc"
        ]
      ++ [
        {
          src = [ "group:owner" ];
          dst = [ "svc:github-mirror" ];
          ip = [ "9418" ];
        }
        {
          src = [ "tag:smortress" ];
          dst = [ "svc:access" ];
          ip = [ "2222" ];
        }
        {
          src = [ "tag:smortress" ];
          dst = [ "svc:sdlc" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:cache" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:calibre" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:immich" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:wallpapers" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:github-webhook" ];
          ip = [ "443" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:github-mirror" ];
          ip = [ "9418" ];
        }
        {
          src = [ "tag:vps" ];
          dst = [ "svc:sdlc" ];
          ip = [ "443" ];
        }
      ];

    # The laptop stays in group:owner, so its tailnet address is pinned here
    # for the one Warpgate grant that targets it.
    hosts = {
      smorespro = "100.104.206.4";
    };

    # Every Service is advertised by smortress, whose own tag approves it.
    autoApprovers.services = lib.genAttrs serviceNames (_: [ "tag:smortress" ]);

    groups = {
      "group:owner" = [ estate.tailscaleLogin ];
    };

    tagOwners = {
      "tag:untrusted" = [ "group:owner" ];
      "tag:vps" = [ "group:owner" ];
      "tag:pi" = [ "group:owner" ];
      "tag:smortress" = [ "group:owner" ];
      "tag:ci" = [ "group:owner" ];
    };

    # The Tailscale API evaluates these when the policy is saved. Both sides
    # list every admitted destination so a widened rule fails the plan.
    tests = [
      {
        src = estate.tailscaleLogin;
        accept = [
          "tag:smortress:22"
          "tag:smortress:22000"
          "tag:vps:22"
          "tag:pi:22"
          "svc:cache:443"
          "svc:calibre:443"
          "svc:immich:443"
          "svc:navidrome:443"
          "svc:assistant:443"
          "svc:agent:443"
          "svc:dashboard:443"
          "svc:wallpapers:443"
          "svc:root-access:443"
          "svc:access:443"
          "svc:github-webhook:443"
          "svc:github-mirror:9418"
          "svc:sdlc:443"
        ];
      }
      {
        src = "tag:untrusted";
        deny = [
          "tag:smortress:22"
          "tag:smortress:22000"
          "tag:vps:22"
          "tag:pi:22"
          "smorespro:22"
          "svc:cache:443"
          "svc:calibre:443"
          "svc:immich:443"
          "svc:navidrome:443"
          "svc:assistant:443"
          "svc:agent:443"
          "svc:dashboard:443"
          "svc:wallpapers:443"
          "svc:root-access:443"
          "svc:access:443"
          "svc:access:2222"
          "svc:github-webhook:443"
          "svc:github-mirror:9418"
          "svc:sdlc:443"
        ];
      }
      {
        src = "tag:vps";
        deny = [
          "tag:smortress:22"
          "tag:smortress:22000"
          "tag:pi:22"
          "smorespro:22"
          "svc:navidrome:443"
          "svc:assistant:443"
          "svc:agent:443"
          "svc:dashboard:443"
          "svc:root-access:443"
          "svc:access:443"
          "svc:access:2222"
        ];
      }
      {
        src = "tag:vps";
        accept = [
          "svc:cache:443"
          "svc:calibre:443"
          "svc:immich:443"
          "svc:wallpapers:443"
          "svc:github-webhook:443"
          "svc:github-mirror:9418"
          "svc:sdlc:443"
        ];
      }
      {
        src = "tag:smortress";
        accept = [
          "svc:access:2222"
          "tag:vps:22"
          "smorespro:22"
          "svc:sdlc:443"
        ];
      }
      {
        src = "tag:smortress";
        deny = [
          "tag:smortress:22"
          "tag:smortress:22000"
          "tag:pi:22"
          "svc:cache:443"
          "svc:calibre:443"
          "svc:immich:443"
          "svc:navidrome:443"
          "svc:assistant:443"
          "svc:agent:443"
          "svc:dashboard:443"
          "svc:wallpapers:443"
          "svc:root-access:443"
          "svc:access:443"
          "svc:github-webhook:443"
          "svc:github-mirror:9418"
        ];
      }
      {
        src = "tag:ci";
        accept = [ "tag:smortress:22" ];
      }
      {
        src = "tag:ci";
        deny = [
          "tag:smortress:22000"
          "tag:vps:22"
          "tag:pi:22"
          "smorespro:22"
          "svc:cache:443"
          "svc:calibre:443"
          "svc:immich:443"
          "svc:navidrome:443"
          "svc:assistant:443"
          "svc:agent:443"
          "svc:dashboard:443"
          "svc:wallpapers:443"
          "svc:root-access:443"
          "svc:access:443"
          "svc:access:2222"
          "svc:github-webhook:443"
          "svc:github-mirror:9418"
          "svc:sdlc:443"
        ];
      }
    ];
  };
in
{
  locals.tailnet_policy = policy;

  data.tailscale_device.smortress = {
    count = 1;
    hostname = "smortress";
  };

  resource.tailscale_device_tags.smortress = {
    count = 1;
    device_id = lib.tf.ref "data.tailscale_device.smortress[0].node_id";
    tags = [ "tag:smortress" ];
  };

  resource.tailscale_acl.this = {
    count = 1;
    # JSON depends_on entries are traversal strings, not template expressions.
    depends_on =
      [ "tailscale_device_tags.smortress" ]
      ++ map (label: "tailscale_service.${label}") (lib.attrNames estate.tailscale.services);
    overwrite_existing_content = true;
    acl = lib.tf.ref "jsonencode(local.tailnet_policy)";
  };
}
