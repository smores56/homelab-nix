{ config, lib, estate, ... }:

let
  # The edge's grey-cloud A records, keyed exactly like the old for_each set
  # so the existing R2 state addresses are preserved.
  edgeFqdns = lib.mapAttrs' (
    label: _:
    lib.nameValuePair label (
      if label == "@" then estate.domain else "${label}.${estate.domain}"
    )
  ) estate.hosts;
in
{
  data.cloudflare_zone.this = {
    filter = {
      name = estate.domain;
    };
  };

  resource.cloudflare_dns_record.edge = {
    for_each = edgeFqdns;

    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = lib.tf.ref "each.value";
    type = "A";
    content = estate.edgeIpv4;
    proxied = false;
    ttl = 300;
    comment = "public edge VPS (design #725)";
  };

  # The zone's CAA policy names a CA, never an ACME account: the edge's Caddy
  # account is re-registered by a rebuild, so an account pin would turn a
  # routine rebuild into an outage at renewal.
  resource.cloudflare_dns_record.caa_issue = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = estate.domain;
    type = "CAA";
    data = {
      flags = 0;
      tag = "issue";
      value = "letsencrypt.org";
    };
    ttl = 3600;
    comment = "unpinned CA policy for the public edge (design #842)";
  };

  resource.cloudflare_dns_record.caa_issuewild = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = estate.domain;
    type = "CAA";
    data = {
      flags = 0;
      tag = "issuewild";
      value = "letsencrypt.org";
    };
    ttl = 3600;
    comment = "wildcard orders need their own tag (design #842)";
  };
}
