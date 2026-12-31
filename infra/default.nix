{ ... }:

{
  imports = [
    ./terraform.nix
    ./providers.nix
    ./cloudflare/dns.nix
    ./cloudflare/mail.nix
    ./tailscale/services.nix
    ./tailscale/acl.nix
  ];
}
