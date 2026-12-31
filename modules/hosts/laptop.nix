{ inputs, config, ... }:
{
  flake.nixosConfigurations.smorespro = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ base deploy desktop laptop-file-sync cache ]) ++ [
      {
        networking.hostName = "smorespro";
        homelab.base = {
          sudo.useRssh = false;
          tailscale.operator = "smores";
          users.root.authorizedKeys = [
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
          ];
        };
        sops.secrets = {
          deploy-notify = {
            sopsFile = ../../secrets/smorespro/deploy.yaml;
            format = "yaml";
          };
        };
      }
    ];
  };
}
