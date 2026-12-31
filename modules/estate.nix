{ config, inputs, lib, ... }:
let
  estate = config.homelab.estate;
  guests = config.guests;
in
{
  imports = [
    inputs.flake-parts.flakeModules.modules
    inputs.terranix.flakeModule
  ];

  options.homelab.estate = {
    domain = lib.mkOption {
      type = lib.types.strMatching "^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$";
      default = "sammohr.dev";
      description = "Apex zone whose public hostnames the estate serves (bare lowercase domain).";
    };
    accountId = lib.mkOption {
      type = lib.types.strMatching "^[0-9a-f]{32}$";
      default = "385f7d47e2e8438fbda5d6f76d760434";
      description = "Cloudflare account tag that owns the zone and R2 state bucket (32 hex).";
    };
    edgeIpv4 = lib.mkOption {
      type = lib.types.strMatching "^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$";
      default = "192.236.188.99";
      description = "Public IPv4 of the edge VPS; all public edge names point here grey-cloud.";
    };
    tailnet = lib.mkOption {
      type = lib.types.strMatching "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$";
      default = "stonecat-jazz";
      description = "Tailnet name (the label before .ts.net).";
    };
    tailscaleLogin = lib.mkOption {
      type = lib.types.strMatching "^[^@]+@[^@]+$";
      default = "smores56@github";
      description = "The owner's Tailscale login (the tailnet's own user@provider value).";
    };
    hosts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options.guest = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = ''
                Guest served at this public hostname, when it is a microVM guest.
                The edge Caddy vhost and upstream for that guest are derived from
                this entry; static edge-owned names leave it null.
              '';
            };
          }
        )
      );
      default = { };
      description = ''
        Public edge hostnames served by the edge, keyed by DNS label ("@" for
        the apex). Each entry becomes one grey-cloud A record to edgeIpv4.
      '';
    };
    tailscale.services = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, config, ... }:
          {
            options.host = lib.mkOption {
              type = lib.types.str;
              default = "smortress";
              description = "NixOS host that advertises this Tailscale Service.";
            };
            options.routes = lib.mkOption {
              type = lib.types.listOf (
                lib.types.submodule {
                  options = {
                    protocol = lib.mkOption {
                      type = lib.types.enum [
                        "https"
                        "tcp"
                      ];
                      default = "https";
                      description = "Tailscale Serve listener protocol.";
                    };
                    port = lib.mkOption {
                      type = lib.types.port;
                      default = 443;
                      description = "Tailscale Serve listener port.";
                    };
                    target = lib.mkOption {
                      type = lib.types.str;
                      description = "Serve target URL, for example http://10.0.0.7:8083.";
                    };
                  };
                }
              );
              default = [ ];
              description = "Tailscale Serve routes advertised for this Service.";
            };
            options.ports = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = lib.unique (map (route: "tcp:${toString route.port}") config.routes);
              description = "Tailscale Service ports (defaults to the TCP ports of routes).";
            };
          }
        )
      );
      default = { };
      description = ''
        Tailscale Services owned by the estate, keyed by resource label
        (root_access becomes svc:root-access). Each entry also generates the
        Tailscale Serve routes and the Tailscale Service resource.
      '';
    };
  };

  config = {
    perSystem =
      { config, pkgs, ... }:
      let
        terranixConfig = config.terranix.terranixConfigurations.homelab;
        estateConfig = terranixConfig.result.terraformConfiguration;
        tofu = pkgs.opentofu.withPlugins (p: [
          p.cloudflare_cloudflare
          p.tailscale_tailscale
        ]);

        prepareWorkdir = ''
          workdir="''${ESTATE_WORKDIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/homelab/estate}"
          mkdir -p "$workdir"
          cd "$workdir"
          ln -sfn ${estateConfig} config.tf.json
          rm -f .terraform.lock.hcl
        '';

        hostnameFor = label: if label == "@" then estate.domain else "${label}.${estate.domain}";
        serviceName = label: "svc:" + lib.replaceStrings [ "_" ] [ "-" ] label;
        expectedEdgeForEach = lib.mapAttrs' (
          label: _: lib.nameValuePair label (hostnameFor label)
        ) estate.hosts;
        expectedServices = lib.mapAttrs (label: service: {
          count = 1;
          name = serviceName label;
          ports = service.ports;
        }) estate.tailscale.services;
        expectedAutoApprovers = {
          services = lib.genAttrs (map serviceName (lib.attrNames estate.tailscale.services)) (_: [
            "tag:smortress"
          ]);
        };
        expectedDependsOn = lib.sort builtins.lessThan (
          [ "tailscale_device_tags.smortress" ]
          ++ map (label: "tailscale_service.${label}") (lib.attrNames estate.tailscale.services)
        );
      in
      {
        terranix.exportPackages = false;
        terranix.exportApps = false;
        terranix.exportDevShells = false;

        terranix.terranixConfigurations.homelab = {
          modules = [ ../infra ];
          extraArgs = { inherit estate; };
          workdir = ".estate-workdir-unused";
          terraformWrapper.package = tofu;
        };

        packages.estate-config = estateConfig;

        packages.estate-plan = pkgs.writeShellApplication {
          name = "estate-plan";
          runtimeInputs = [
            tofu
            pkgs.coreutils
          ];
          text = ''
            set -euo pipefail
            ${prepareWorkdir}
            tofu init -input=false
            exec tofu plan "$@"
          '';
        };

        packages.estate-apply = pkgs.writeShellApplication {
          name = "estate-apply";
          runtimeInputs = [
            tofu
            pkgs.coreutils
          ];
          text = ''
            set -euo pipefail
            plan_file=""
            for arg in "$@"; do
              case "$arg" in
                -destroy | -auto-approve | --destroy | --auto-approve)
                  echo "estate-apply: $arg is refused; apply a saved plan file from estate-plan" >&2
                  exit 2
                  ;;
                -*)
                  ;;
                *)
                  if [ -n "$plan_file" ]; then
                    echo "estate-apply: pass exactly one saved plan file" >&2
                    exit 2
                  fi
                  plan_file=$arg
                  ;;
              esac
            done
            if [ -z "$plan_file" ]; then
              echo "estate-apply: pass a saved plan file (estate-plan -out=...)" >&2
              exit 2
            fi
            ${prepareWorkdir}
            if [ ! -f "$plan_file" ]; then
              echo "estate-apply: saved plan file not found: $plan_file" >&2
              exit 2
            fi
            tofu init -input=false
            exec tofu apply "$@"
          '';
        };

        checks.estate-config =
          pkgs.runCommand "check-estate-config"
            {
              nativeBuildInputs = [
                pkgs.jq
                pkgs.gnugrep
              ];
            }
            ''
              set -euo pipefail
              jq -e . ${estateConfig} > /dev/null

              # Providers, backend and the tailnet read-only plan switch. The
              # top-level shape is closed: no modules, provisioners, outputs or
              # extra data/resource types can slip into the planned config.
              jq -e '
                def keys_are($ks): (keys | sort) == ($ks | sort);
                (keys | sort == ["data", "locals", "provider", "resource", "terraform", "variable"])
                and ([.. | objects | keys[] | select(
                  IN("provisioner", "local-exec", "remote-exec", "connection", "lifecycle", "triggers")
                )] | length == 0)
                and (.variable.tailscale_readonly | keys_are(["type", "default", "description"]))
                and (.resource | keys | sort == [
                  "cloudflare_dns_record", "tailscale_acl", "tailscale_device_tags",
                  "tailscale_service"
                ])
                and (.data | keys | sort == ["cloudflare_zone", "tailscale_device"])
                and (.provider | keys | sort == ["cloudflare", "tailscale"])
                and (.variable | keys == ["tailscale_readonly"])
                and (.locals | keys | sort == ["tailnet_policy", "tailscale_plan_scopes"])
                and (.terraform | keys | sort == ["backend", "required_providers", "required_version"])
                and (.terraform.required_version == ">= 1.10.0")
                and (.terraform.required_providers == {
                  cloudflare: { source: "cloudflare/cloudflare", version: "~> 5.30.0" },
                  tailscale: { source: "tailscale/tailscale", version: "~> 0.30.0" }
                })
                and (.terraform.backend.s3 == {
                  bucket: "homelab-tofu-state",
                  key: "cloudflare/terraform.tfstate",
                  region: "auto",
                  endpoints: { s3: "https://385f7d47e2e8438fbda5d6f76d760434.r2.cloudflarestorage.com" },
                  skip_credentials_validation: true,
                  skip_region_validation: true,
                  skip_requesting_account_id: true,
                  skip_metadata_api_check: true,
                  skip_s3_checksum: true,
                  use_path_style: true
                })
                and (.provider == {
                  cloudflare: {},
                  tailscale: { scopes: "''${var.tailscale_readonly ? local.tailscale_plan_scopes : null}" }
                })
                and (.variable | keys == ["tailscale_readonly"])
                and (.variable.tailscale_readonly.type == "bool")
                and (.variable.tailscale_readonly.default == false)
                and (.locals.tailscale_plan_scopes == [
                  "policy_file:read",
                  "devices:core:read",
                  "devices:posture_attributes:read",
                  "services:read"
                ])
              ' ${estateConfig} > /dev/null

              # Zone lookup, grey-cloud edge records, CAA policy and mail.
              jq -e --argjson edgeForEach '${builtins.toJSON expectedEdgeForEach}' '
                def keys_are($ks): (keys | sort) == ($ks | sort);
                (.data.cloudflare_zone.this == { filter: { name: "sammohr.dev" } })
                and (.resource.cloudflare_dns_record | (keys | sort) == [
                  "caa_issue", "caa_issuewild", "edge", "mail_dkim", "mail_dmarc",
                  "mail_mta_sts", "mail_mx", "mail_mx_wildcard", "mail_spf",
                  "mail_srv", "mail_tls_rpt"
                ])
                and (.resource.cloudflare_dns_record.edge | .for_each == $edgeForEach)
                and (.resource.cloudflare_dns_record.edge | keys_are([
                  "comment", "content", "for_each", "name", "proxied", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "''${each.value}"
                  and .type == "A"
                  and .content == "192.236.188.99"
                  and .proxied == false
                  and .ttl == 300
                  and .comment == "public edge VPS (design #725)")
                and (.resource.cloudflare_dns_record.caa_issue | keys_are([
                  "comment", "data", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "sammohr.dev"
                  and .type == "CAA"
                  and .ttl == 3600
                  and .data == { flags: 0, tag: "issue", value: "letsencrypt.org" }
                  and .comment == "unpinned CA policy for the public edge (design #842)")
                and (.resource.cloudflare_dns_record.caa_issuewild | keys_are([
                  "comment", "data", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "sammohr.dev"
                  and .type == "CAA"
                  and .ttl == 3600
                  and .data == { flags: 0, tag: "issuewild", value: "letsencrypt.org" }
                  and .comment == "wildcard orders need their own tag (design #842)")
                and (.resource.cloudflare_dns_record.mail_mx | keys_are([
                  "comment", "content", "for_each", "name", "priority", "ttl", "type", "zone_id"
                ])
                  and .for_each == {
                    us1: {
                      host: "us1-smtp.messagingengine.com",
                      priority: 10,
                      comment: "Fastmail inbound mail (us1)",
                      wildcardComment: "Fastmail inbound mail for subdomains (us1)"
                    },
                    us2: {
                      host: "us2-smtp.messagingengine.com",
                      priority: 20,
                      comment: "Fastmail inbound mail (us2)",
                      wildcardComment: "Fastmail inbound mail for subdomains (us2)"
                    }
                  }
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "sammohr.dev"
                  and .type == "MX"
                  and .content == "''${each.value.host}"
                  and .priority == "''${each.value.priority}"
                  and .ttl == 300
                  and .comment == "''${each.value.comment}")
                and (.resource.cloudflare_dns_record.mail_mx_wildcard | keys_are([
                  "comment", "content", "for_each", "name", "priority", "ttl", "type", "zone_id"
                ])
                  and .for_each == {
                    us1: {
                      host: "us1-smtp.messagingengine.com",
                      priority: 10,
                      comment: "Fastmail inbound mail (us1)",
                      wildcardComment: "Fastmail inbound mail for subdomains (us1)"
                    },
                    us2: {
                      host: "us2-smtp.messagingengine.com",
                      priority: 20,
                      comment: "Fastmail inbound mail (us2)",
                      wildcardComment: "Fastmail inbound mail for subdomains (us2)"
                    }
                  }
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "*.sammohr.dev"
                  and .type == "MX"
                  and .content == "''${each.value.host}"
                  and .priority == "''${each.value.priority}"
                  and .ttl == 300
                  and .comment == "''${each.value.wildcardComment}")
                and (.resource.cloudflare_dns_record.mail_spf | keys_are([
                  "comment", "content", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "sammohr.dev"
                  and .type == "TXT"
                  and .content == "v=spf1 include:spf.messagingengine.com ?all"
                  and .ttl == 300
                  and .comment == "Fastmail outbound SPF")
                and (.resource.cloudflare_dns_record.mail_dmarc | keys_are([
                  "comment", "content", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "_dmarc.sammohr.dev"
                  and .type == "TXT"
                  and .content == "v=DMARC1; p=none; rua=mailto:postmaster@sammohr.dev"
                  and .ttl == 300
                  and .comment == "relaxed for the Fastmail cutover")
                and (.resource.cloudflare_dns_record.mail_mta_sts | keys_are([
                  "comment", "content", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "_mta-sts.sammohr.dev"
                  and .type == "TXT"
                  and .content == "v=STSv1; id=2026121201"
                  and .ttl == 300
                  and .comment == "MTA-STS policy version, served by the edge")
                and (.resource.cloudflare_dns_record.mail_tls_rpt | keys_are([
                  "comment", "content", "name", "ttl", "type", "zone_id"
                ])
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "_smtp._tls.sammohr.dev"
                  and .type == "TXT"
                  and .content == "v=TLSRPTv1; rua=mailto:postmaster@sammohr.dev"
                  and .ttl == 300
                  and .comment == "TLS failure reports to postmaster")
                and (.resource.cloudflare_dns_record.mail_dkim | keys_are([
                  "comment", "content", "for_each", "name", "proxied", "ttl", "type", "zone_id"
                ])
                  and .for_each == {
                    fm1: {
                      name: "fm1._domainkey.sammohr.dev",
                      content: "fm1.sammohr.dev.dkim.fmhosted.com",
                      comment: "DKIM selector fm1"
                    },
                    fm2: {
                      name: "fm2._domainkey.sammohr.dev",
                      content: "fm2.sammohr.dev.dkim.fmhosted.com",
                      comment: "DKIM selector fm2"
                    },
                    fm3: {
                      name: "fm3._domainkey.sammohr.dev",
                      content: "fm3.sammohr.dev.dkim.fmhosted.com",
                      comment: "DKIM selector fm3"
                    }
                  }
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "''${each.value.name}"
                  and .type == "CNAME"
                  and .content == "''${each.value.content}"
                  and .proxied == false
                  and .ttl == 300
                  and .comment == "''${each.value.comment}")
                and (.resource.cloudflare_dns_record.mail_srv | keys_are([
                  "comment", "data", "for_each", "name", "priority", "ttl", "type", "zone_id"
                ])
                  and .for_each == {
                    _jmap: { port: 443, target: "api.fastmail.com", comment: "client autoconfig, _jmap" },
                    _caldavs: { port: 443, target: "caldav.fastmail.com", comment: "client autoconfig, _caldavs" },
                    _carddavs: { port: 443, target: "carddav.fastmail.com", comment: "client autoconfig, _carddavs" },
                    _imaps: { port: 993, target: "imap.fastmail.com", comment: "client autoconfig, _imaps" },
                    _submissions: { port: 465, target: "smtp.fastmail.com", comment: "client autoconfig, _submissions" }
                  }
                  and .zone_id == "''${data.cloudflare_zone.this.zone_id}"
                  and .name == "''${each.key}._tcp.sammohr.dev"
                  and .type == "SRV"
                  and .priority == 0
                  and .ttl == 300
                  and .data == {
                    priority: 0,
                    weight: 1,
                    port: "''${each.value.port}",
                    target: "''${each.value.target}"
                  }
                  and .comment == "''${each.value.comment}")
              ' ${estateConfig} > /dev/null

              # Tailscale Services and the tailnet policy. Every declared Service
              # must be owned, granted and test-covered; state addresses keep
              # count = 1 and the old resource labels.
              jq -e \
                --argjson services '${builtins.toJSON expectedServices}' \
                --argjson autoApprovers '${builtins.toJSON expectedAutoApprovers}' \
                --argjson dependsOn '${builtins.toJSON expectedDependsOn}' '
                def keys_are($ks): (keys | sort) == ($ks | sort);
                (.resource.tailscale_service == $services)
                and (.data.tailscale_device.smortress | keys_are(["count", "hostname"]))
                and (.data.tailscale_device.smortress == { count: 1, hostname: "smortress" })
                and (.resource.tailscale_device_tags.smortress | keys_are(["count", "device_id", "tags"]))
                and (.resource.tailscale_device_tags.smortress == {
                  count: 1,
                  device_id: "''${data.tailscale_device.smortress[0].node_id}",
                  tags: ["tag:smortress"]
                })
                and (.resource.tailscale_acl.this | keys_are(["acl", "count", "depends_on", "overwrite_existing_content"])
                  and .count == 1
                  and .overwrite_existing_content == true
                  and .acl == "''${jsonencode(local.tailnet_policy)}"
                  and .depends_on == $dependsOn)
                and (.locals.tailnet_policy |
                  keys_are(["acls", "autoApprovers", "grants", "groups", "hosts", "tagOwners", "tests"])
                  and (.groups == { "group:owner": ["smores56@github"] })
                  and (.hosts == { smorespro: "100.104.206.4" })
                  and (.tagOwners == {
                    "tag:untrusted": ["group:owner"],
                    "tag:vps": ["group:owner"],
                    "tag:pi": ["group:owner"],
                    "tag:smortress": ["group:owner"],
                    "tag:ci": ["group:owner"]
                  })
                  and (.acls == [
                    {
                      action: "accept",
                      src: ["group:owner"],
                      dst: ["tag:smortress:22", "tag:vps:22", "tag:pi:22"]
                    },
                    {
                      action: "accept",
                      src: ["group:owner"],
                      dst: ["tag:smortress:22000"]
                    },
                    {
                      action: "accept",
                      src: ["tag:ci"],
                      dst: ["tag:smortress:22"]
                    },
                    {
                      action: "accept",
                      src: ["tag:smortress"],
                      dst: ["tag:vps:22"]
                    },
                    {
                      action: "accept",
                      src: ["tag:smortress"],
                      dst: ["smorespro:22"]
                    }
                  ])
                  and (.autoApprovers | keys == ["services"])
                  and (.autoApprovers.services == $autoApprovers.services)
                  and (.grants | all(keys_are(["src", "dst", "ip"])))
                  and (.grants | all((.src | length) == 1 and (.dst | length) == 1 and (.ip | length) == 1))
                  and ([.grants[] | "\(.src[0])|\(.dst[0])|\(.ip[0])"] | sort == [
                    "group:owner|svc:access|443",
                    "group:owner|svc:agent|443",
                    "group:owner|svc:assistant|443",
                    "group:owner|svc:cache|443",
                    "group:owner|svc:calibre|443",
                    "group:owner|svc:dashboard|443",
                    "group:owner|svc:github-mirror|9418",
                    "group:owner|svc:github-webhook|443",
                    "group:owner|svc:immich|443",
                    "group:owner|svc:navidrome|443",
                    "group:owner|svc:root-access|443",
                    "group:owner|svc:sdlc|443",
                    "group:owner|svc:wallpapers|443",
                    "tag:smortress|svc:access|2222",
                    "tag:smortress|svc:sdlc|443",
                    "tag:vps|svc:cache|443",
                    "tag:vps|svc:calibre|443",
                    "tag:vps|svc:github-mirror|9418",
                    "tag:vps|svc:github-webhook|443",
                    "tag:vps|svc:immich|443",
                    "tag:vps|svc:sdlc|443",
                    "tag:vps|svc:wallpapers|443"
                  ])
                  and (.tests | length == 8)
                  and (.tests | all(keys_are(["src", "accept"]) or keys_are(["src", "deny"])))
                  and ([.tests[] | select(.src == "smores56@github")][0].accept | sort == [
                    "svc:access:443", "svc:agent:443", "svc:assistant:443",
                    "svc:cache:443", "svc:calibre:443", "svc:dashboard:443",
                    "svc:github-mirror:9418", "svc:github-webhook:443",
                    "svc:immich:443", "svc:navidrome:443", "svc:root-access:443",
                    "svc:sdlc:443", "svc:wallpapers:443",
                    "tag:pi:22", "tag:smortress:22", "tag:smortress:22000", "tag:vps:22"
                  ])
                  and ([.tests[] | select(.src == "tag:untrusted")][0].deny | sort == [
                    "smorespro:22", "svc:access:2222", "svc:access:443", "svc:agent:443",
                    "svc:assistant:443", "svc:cache:443", "svc:calibre:443",
                    "svc:dashboard:443", "svc:github-mirror:9418",
                    "svc:github-webhook:443", "svc:immich:443", "svc:navidrome:443",
                    "svc:root-access:443", "svc:sdlc:443", "svc:wallpapers:443",
                    "tag:pi:22", "tag:smortress:22", "tag:smortress:22000", "tag:vps:22"
                  ])
                  and ([.tests[] | select(.src == "tag:vps" and has("accept"))][0].accept | sort == [
                    "svc:cache:443", "svc:calibre:443", "svc:github-mirror:9418",
                    "svc:github-webhook:443", "svc:immich:443", "svc:sdlc:443",
                    "svc:wallpapers:443"
                  ])
                  and ([.tests[] | select(.src == "tag:vps" and has("deny"))][0].deny | sort == [
                    "smorespro:22", "svc:access:2222", "svc:access:443", "svc:agent:443",
                    "svc:assistant:443", "svc:dashboard:443", "svc:navidrome:443",
                    "svc:root-access:443", "tag:pi:22", "tag:smortress:22", "tag:smortress:22000"
                  ])
                  and ([.tests[] | select(.src == "tag:smortress" and has("accept"))][0].accept | sort == [
                    "smorespro:22", "svc:access:2222", "svc:sdlc:443", "tag:vps:22"
                  ])
                  and ([.tests[] | select(.src == "tag:smortress" and has("deny"))][0].deny | sort == [
                    "svc:access:443", "svc:agent:443", "svc:assistant:443", "svc:cache:443",
                    "svc:calibre:443", "svc:dashboard:443", "svc:github-mirror:9418",
                    "svc:github-webhook:443", "svc:immich:443", "svc:navidrome:443",
                    "svc:root-access:443", "svc:wallpapers:443", "tag:pi:22",
                    "tag:smortress:22", "tag:smortress:22000"
                  ])
                  and ([.tests[] | select(.src == "tag:ci" and has("accept"))][0].accept == ["tag:smortress:22"])
                  and ([.tests[] | select(.src == "tag:ci" and has("deny"))][0].deny | sort == [
                    "smorespro:22", "svc:access:2222", "svc:access:443", "svc:agent:443",
                    "svc:assistant:443", "svc:cache:443", "svc:calibre:443",
                    "svc:dashboard:443", "svc:github-mirror:9418",
                    "svc:github-webhook:443", "svc:immich:443", "svc:navidrome:443",
                    "svc:root-access:443", "svc:sdlc:443", "svc:wallpapers:443",
                    "tag:pi:22", "tag:smortress:22000", "tag:vps:22"
                  ]))
              ' ${estateConfig} > /dev/null

              # No credential or secret material may appear in the generated
              # configuration.
              if grep -Eqi 'api[_-]?token|client[_-]?secret|access[_-]?key|secret[_-]?access|private[_-]?key|sops|age[_-]?key|password|bearer' ${estateConfig}; then
                echo "estate-config: generated configuration contains credential-like material" >&2
                exit 1
              fi
              touch $out
            '';

        checks.estate-consistency =
          let
            serviceHosts = lib.unique (
              lib.mapAttrsToList (_: service: service.host) estate.tailscale.services
            );
            hostConfigs = lib.genAttrs serviceHosts (
              host: inputs.self.nixosConfigurations.${host}.config
            );
            serviceName = label: "svc:" + lib.replaceStrings [ "_" ] [ "-" ] label;
            expectedRoutesFor =
              host:
              lib.concatLists (
                lib.mapAttrsToList (
                  label: service:
                  lib.optionals (service.host == host) (
                    map (route: {
                      inherit (route) protocol port target;
                      service = serviceName label;
                    }) service.routes
                  )
                ) estate.tailscale.services
              );
            routeMatches = a: b:
              a.service == b.service
              && a.protocol == b.protocol
              && a.port == b.port
              && a.target == b.target;
            routeListMatches = expected: actual:
              builtins.length expected == builtins.length actual
              && lib.all (e: lib.any (a: routeMatches e a) actual) expected;
            edgeCfg = inputs.self.nixosConfigurations.smoresnet.config;
            estateHostnames = map hostnameFor (lib.attrNames estate.hosts);
            vhostHostnames = lib.attrNames edgeCfg.services.caddy.virtualHosts;
            missingVhosts = lib.filter (h: !(lib.elem h vhostHostnames)) estateHostnames;
            extraVhosts = lib.filter (h: !(lib.elem h estateHostnames)) vhostHostnames;
            guestLabels = lib.attrNames (lib.filterAttrs (_: h: h.guest != null) estate.hosts);
            guestHostnames = map hostnameFor guestLabels;
            dnsName = value: lib.replaceStrings [ "_" ] [ "-" ] value;
            serviceDnsNames = map dnsName (lib.attrNames estate.tailscale.services);
            expectedGuestUpstream = h: "https://${dnsName h.guest}.${estate.tailnet}.ts.net";
            expectedUpstreams = lib.listToAttrs (
              map (label: lib.nameValuePair (hostnameFor label) (expectedGuestUpstream estate.hosts.${label})) guestLabels
            );
            actualUpstreams = edgeCfg.homelab.edge.caddy.guestUpstreams;
            badGuests = lib.filter (
              label:
              let
                h = estate.hosts.${label};
              in
              h.guest != null && !(guests ? ${h.guest})
            ) (lib.attrNames estate.hosts);
            badGuestServices = lib.filter (
              label: !(lib.elem (dnsName estate.hosts.${label}.guest) serviceDnsNames)
            ) guestLabels;
            badUpstreams = lib.filter (
              label:
              (actualUpstreams.${hostnameFor label} or null)
              != expectedUpstreams.${hostnameFor label}
            ) guestLabels;
            badUpstreamNames = lib.filter (
              hostname: !(lib.elem hostname guestHostnames)
            ) (lib.attrNames actualUpstreams);
            badVhosts = lib.filter (
              label:
              let
                hostname = hostnameFor label;
                vhost = edgeCfg.services.caddy.virtualHosts.${hostname} or null;
              in
              vhost == null
              || !(lib.hasInfix "reverse_proxy ${expectedUpstreams.${hostname}}" vhost.extraConfig)
              || !(lib.hasInfix "header_up Host {host}" vhost.extraConfig)
            ) guestLabels;
            badRoutes = lib.filter (
              host:
              !(routeListMatches (expectedRoutesFor host) hostConfigs.${host}.homelab.tailscaleServe.routes)
            ) serviceHosts;
          in
          if missingVhosts != [ ] then
            throw "estate-consistency: estate hosts without an edge Caddy vhost: ${lib.concatStringsSep ", " missingVhosts}"
          else if extraVhosts != [ ] then
            throw "estate-consistency: edge Caddy vhosts without an estate host: ${lib.concatStringsSep ", " extraVhosts}"
          else if badGuests != [ ] then
            throw "estate-consistency: estate hosts naming undeclared guests: ${lib.concatStringsSep ", " badGuests}"
          else if badGuestServices != [ ] then
            throw "estate-consistency: estate guests without a matching Tailscale Service: ${lib.concatStringsSep ", " badGuestServices}"
          else if badUpstreams != [ ] then
            throw "estate-consistency: edge guest upstreams do not match the Tailscale Service for: ${lib.concatStringsSep ", " badUpstreams}"
          else if badUpstreamNames != [ ] then
            throw "estate-consistency: edge guest upstreams without an estate guest host: ${lib.concatStringsSep ", " badUpstreamNames}"
          else if badVhosts != [ ] then
            throw "estate-consistency: edge Caddy guest vhosts missing the expected reverse_proxy or Host header for: ${lib.concatStringsSep ", " badVhosts}"
          else if badRoutes != [ ] then
            throw "estate-consistency: host Serve routes do not match homelab.estate.tailscale.services for: ${lib.concatStringsSep ", " badRoutes}"
          else
            pkgs.runCommand "check-estate-consistency" { } ''
              touch $out
            '';

        checks.estate-validate =
          pkgs.runCommand "check-estate-validate"
            {
              nativeBuildInputs = [
                tofu
                pkgs.coreutils
              ];
            }
            ''
              set -euo pipefail
              export HOME="$TMPDIR"
              work="$TMPDIR/estate"
              mkdir -p "$work"
              cd "$work"
              cp ${estateConfig} config.tf.json
              tofu init -backend=false -input=false
              tofu validate
              touch $out
            '';
      };
  };
}
