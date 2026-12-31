{ config, lib, estate, ... }:

let
  mailTtl = 300;
  domain = estate.domain;

  # Fastmail's regional inbound MX pair, as its domain setup prints them.
  mailMx = {
    us1 = {
      host = "us1-smtp.messagingengine.com";
      priority = 10;
      comment = "Fastmail inbound mail (us1)";
      wildcardComment = "Fastmail inbound mail for subdomains (us1)";
    };
    us2 = {
      host = "us2-smtp.messagingengine.com";
      priority = 20;
      comment = "Fastmail inbound mail (us2)";
      wildcardComment = "Fastmail inbound mail for subdomains (us2)";
    };
  };

  mailSrv = {
    _jmap = {
      port = 443;
      target = "api.fastmail.com";
      comment = "client autoconfig, _jmap";
    };
    _caldavs = {
      port = 443;
      target = "caldav.fastmail.com";
      comment = "client autoconfig, _caldavs";
    };
    _carddavs = {
      port = 443;
      target = "carddav.fastmail.com";
      comment = "client autoconfig, _carddavs";
    };
    _imaps = {
      port = 993;
      target = "imap.fastmail.com";
      comment = "client autoconfig, _imaps";
    };
    _submissions = {
      port = 465;
      target = "smtp.fastmail.com";
      comment = "client autoconfig, _submissions";
    };
  };

  mailDkim =
    let
      selector = s: {
        name = "${s}._domainkey.${domain}";
        content = "${s}.${domain}.dkim.fmhosted.com";
        comment = "DKIM selector ${s}";
      };
    in
    {
      fm1 = selector "fm1";
      fm2 = selector "fm2";
      fm3 = selector "fm3";
    };
in
{
  resource.cloudflare_dns_record.mail_mx = {
    for_each = mailMx;
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = domain;
    type = "MX";
    content = lib.tf.ref "each.value.host";
    priority = lib.tf.ref "each.value.priority";
    ttl = mailTtl;
    comment = lib.tf.ref "each.value.comment";
  };

  resource.cloudflare_dns_record.mail_mx_wildcard = {
    for_each = mailMx;
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = "*.${domain}";
    type = "MX";
    content = lib.tf.ref "each.value.host";
    priority = lib.tf.ref "each.value.priority";
    ttl = mailTtl;
    comment = lib.tf.ref "each.value.wildcardComment";
  };

  resource.cloudflare_dns_record.mail_spf = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = domain;
    type = "TXT";
    content = "v=spf1 include:spf.messagingengine.com ?all";
    ttl = mailTtl;
    comment = "Fastmail outbound SPF";
  };

  resource.cloudflare_dns_record.mail_dmarc = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = "_dmarc.${domain}";
    type = "TXT";
    content = "v=DMARC1; p=none; rua=mailto:postmaster@${domain}";
    ttl = mailTtl;
    comment = "relaxed for the Fastmail cutover";
  };

  resource.cloudflare_dns_record.mail_mta_sts = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = "_mta-sts.${domain}";
    type = "TXT";
    content = "v=STSv1; id=2026121201";
    ttl = mailTtl;
    comment = "MTA-STS policy version, served by the edge";
  };

  resource.cloudflare_dns_record.mail_tls_rpt = {
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = "_smtp._tls.${domain}";
    type = "TXT";
    content = "v=TLSRPTv1; rua=mailto:postmaster@${domain}";
    ttl = mailTtl;
    comment = "TLS failure reports to postmaster";
  };

  resource.cloudflare_dns_record.mail_dkim = {
    for_each = mailDkim;
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = lib.tf.ref "each.value.name";
    type = "CNAME";
    content = lib.tf.ref "each.value.content";
    proxied = false;
    ttl = mailTtl;
    comment = lib.tf.ref "each.value.comment";
  };

  resource.cloudflare_dns_record.mail_srv = {
    for_each = mailSrv;
    zone_id = config.data.cloudflare_zone.this "zone_id";
    name = "\${each.key}._tcp.${domain}";
    type = "SRV";
    priority = 0;
    ttl = mailTtl;
    data = {
      priority = 0;
      weight = 1;
      port = lib.tf.ref "each.value.port";
      target = lib.tf.ref "each.value.target";
    };
    comment = lib.tf.ref "each.value.comment";
  };
}
