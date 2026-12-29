{ inputs, config, ... }:
{
  flake.nixosConfigurations.smoresnet = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ base deploy edge ]) ++ [
      {
        networking.hostName = "smoresnet";
        homelab.base = {
          ssh.allowUsers = [ "root" ];
          ssh.allowAgentForwarding = false;
          sudo.useRssh = false;
          users.root.authorizedKeys = [
            "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBCJSfpDlTHnr5KOVXdZSDb5zT+Ak8zVDw0AVBJFZ6DHxHvFJ+6R2sUquzxuZITISySF1qEVZ60g7D5zrK7nzIC4dFO3LsjwXzK78uoE0D0gIH2EMi9mcoITWoIpMpVKZ4w== smores@smortress"
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
          ];
        };
        # BIOS VPS: replace base's systemd-boot with GRUB on /dev/vda.
        boot.loader.systemd-boot.enable = inputs.nixpkgs.lib.mkForce false;
        boot.loader.grub = {
          enable = true;
          device = "/dev/vda";
        };
        # Public guest names answer on their Tailscale Services on smortress,
        # never on the server's own name/443; the cache Service is the Harmonia
        # backend on smortress (phase 6 DNS/ACL step).
        homelab.edge.caddy = {
          cacheUpstream = "https://cache.stonecat-jazz.ts.net";
          guestUpstreams = {
            "photos.sammohr.dev" = "https://immich.stonecat-jazz.ts.net";
            "calibre.sammohr.dev" = "https://calibre.stonecat-jazz.ts.net";
            "wallpapers.sammohr.dev" = "https://wallpapers.stonecat-jazz.ts.net";
          };
        };
        homelab.edge.recovery.repository = "s3:https://385f7d47e2e8438fbda5d6f76d760434.r2.cloudflarestorage.com/homelab-restic/smortress";
        sops.secrets = {
          deploy-notify = {
            sopsFile = ../../secrets/smoresnet.yaml;
            format = "yaml";
          };
          recovery-family-password-hash = {
            sopsFile = ../../secrets/smoresnet.yaml;
            format = "yaml";
            restartUnits = [ "recovery-reader.service" ];
          };
          recovery-restic-password = {
            sopsFile = ../../secrets/smoresnet.yaml;
            format = "yaml";
            restartUnits = [ "recovery-reader.service" ];
          };
          recovery-r2-access-key-id = {
            sopsFile = ../../secrets/smoresnet.yaml;
            format = "yaml";
            restartUnits = [ "recovery-reader.service" ];
          };
          recovery-r2-secret-access-key = {
            sopsFile = ../../secrets/smoresnet.yaml;
            format = "yaml";
            restartUnits = [ "recovery-reader.service" ];
          };
        };
      }
    ];
  };
}
