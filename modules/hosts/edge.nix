{ lib, config, inputs, ... }:
let
  estate = config.homelab.estate;
  hostnameFor = label: if label == "@" then estate.domain else "${label}.${estate.domain}";
  # Public guest domains answer on their Tailscale Services on smortress,
  # never on the server's own name/443. The Service name for a guest is its
  # label with underscores replaced by hyphens.
  serviceName = label: lib.replaceStrings [ "_" ] [ "-" ] label;
  guestUpstreams = lib.mapAttrs' (
    label: h:
    lib.nameValuePair (hostnameFor label)
      "https://${serviceName h.guest}.${estate.tailnet}.ts.net"
  ) (lib.filterAttrs (_: h: h.guest != null) estate.hosts);
in
{
  flake.nixosConfigurations.smoresnet = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
modules = (with config.flake.modules.nixos; [ base deploy edge cache gc github-repo-sync sdlc-client ]) ++ [
      {
        networking.hostName = "smoresnet";
        # Standalone Home Manager's auto-upgrade timer is a user unit; keep
        # it running at boot and after SSH logout.
        users.users.smores.linger = true;
        # iets 0.5.1 eagerly maps its 4 GiB evaluator stack; the 4 GiB VPS
        # cannot satisfy that under the default overcommit heuristic, which
        # breaks comin's nix-instantiate. Upstream numtide/iets#858 makes the
        # stack lazily reserved; remove this once that fix is in the flake.
        boot.kernel.sysctl."vm.overcommit_memory" = 1;
        homelab.base = {
          ssh.allowAgentForwarding = false;
          sudo.useRssh = false;
          users.root.authorizedKeys = [
            "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBCJSfpDlTHnr5KOVXdZSDb5zT+Ak8zVDw0AVBJFZ6DHxHvFJ+6R2sUquzxuZITISySF1qEVZ60g7D5zrK7nzIC4dFO3LsjwXzK78uoE0D0gIH2EMi9mcoITWoIpMpVKZ4w== smores@smortress"
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
          ];
        };
        # The cache Service is the Harmonia backend on smortress (phase 6
        # DNS/ACL step).
        homelab.edge.caddy = {
          cacheUpstream = "https://cache.${estate.tailnet}.ts.net";
          inherit guestUpstreams;
        };
        homelab.githubRepoSync.mirror = "git://github-mirror.${estate.tailnet}.ts.net:9418";
        homelab.deploy.sopsFile = ../../secrets/smoresnet/deploy.yaml;
        homelab.sdlcClient.sopsFile = ../../secrets/smoresnet/sdlc.yaml;
        homelab.edge.recovery.repository = "s3:https://${estate.accountId}.r2.cloudflarestorage.com/homelab-restic/smortress";
      }
    ];
  };
}
