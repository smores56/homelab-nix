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
      }
    ];
  };
}
