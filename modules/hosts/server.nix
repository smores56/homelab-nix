{ inputs, config, ... }:
{
  flake.nixosConfigurations.smortress = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [
      base
      deploy
      guests
      storage
      backups
      github-capture
      host-monitoring
      gpu-host
      tailscale-serve
      cache
      server-hardware
    ]) ++ [
      { networking.hostName = "smortress"; }
      (
        { config, ... }:
        {
          # Standalone Home Manager's auto-upgrade timer is a user unit; keep
          # it running at boot and after SSH logout on the headless server.
          users.users.smores.linger = true;

          homelab.cache.enable = true;
          homelab.gpu.host = {
            enable = true;
            iommu = "amd";
            deviceIds = [
              "10de:2204"
              "10de:1aef"
            ];
          };

          # Build the other machines and their Home Manager closures on the
          # server so Harmonia can serve them as well as its own.
          system.extraDependencies = [
            inputs.self.nixosConfigurations.smorespro.config.system.build.toplevel
            inputs.self.nixosConfigurations.smoresnet.config.system.build.toplevel
            inputs.self.homeConfigurations.smorespro.activationPackage
            inputs.self.homeConfigurations.smoresnet.activationPackage
          ];

          sops.secrets = {
            cache-signing-key = {
              sopsFile = ../../secrets/smortress/cache.yaml;
              format = "yaml";
              restartUnits = [ "harmonia.service" ];
            };
            host-jobs-github-token = {
              sopsFile = ../../secrets/smortress/github-capture.yaml;
              format = "yaml";
              restartUnits = [ "github-capture.service" ];
            };
            deploy-notify = {
              sopsFile = ../../secrets/smortress/deploy.yaml;
              format = "yaml";
            };
            restic-password = {
              sopsFile = ../../secrets/smortress/backups.yaml;
              format = "yaml";
            };
            restic-r2-environment = {
              sopsFile = ../../secrets/smortress/backups.yaml;
              format = "yaml";
            };
          };

          homelab.tailscaleServe.routes = [
            {
              service = "svc:cache";
              target = "http://127.0.0.1:5000";
            }
          ];
          homelab.base = {
            # The live server user is 1001:1001 (the laptop stays 1000:1000);
            # restored raw/home files and ACLs depend on this.
            users.smores.uid = 1001;
            users.smores.gid = 1001;
            users.root.authorizedKeys = [
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEvQsrwP/Tgd4Ih6NPFm+qvfxFirio2KkX/8g1au0RlI"
            ];
            sudo.authorizedKeys = [
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIPV4rA2BI610ac+A27J0862eHzkNqjcFALn30cu4sBfFAAAABHNzaDo= smores-sudo-key1"
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAILC8i0j4ebuXwyW1L7YuYtb1EEs/P/6OZ+kchvWBS5c3AAAABHNzaDo= smores-sudo-key2"
              "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIH3NQmYJwyzwInxR4DwFoOygNi8QYTtuKpRIoVSxhVD6AAAABHNzaDo= smores-sudo-key3"
            ];
          };

          assertions = [
            {
              assertion =
                config.users.users.smores.uid == 1001
                && config.users.groups.smores.gid == 1001
                && config.homelab.base.users.smores.uid == 1001
                && config.homelab.base.users.smores.gid == 1001;
              message = "smortress: smores must stay 1001:1001; restored raw/home ownership depends on it (coding 1000, assistant 967).";
            }
          ];
        }
      )
    ];
  };
}
