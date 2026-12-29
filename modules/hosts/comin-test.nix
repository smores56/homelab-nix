{ inputs, config, ... }:
let
  lib = inputs.nixpkgs.lib;
  modules = (with config.flake.modules.nixos; [ deploy ]) ++ [
    {
      networking.hostName = "comin-test";
      system.stateVersion = "26.05";
      nix.settings.experimental-features = [ "nix-command" "flakes" ];
      # QEMU boots the kernel directly; a bootloader would fail to install on
      # the VM disk during comin's switch-to-configuration.
      boot.loader.grub.enable = false;
      # Placeholder for the plain toplevel; qemu-vm overrides it in the VM variant.
      fileSystems."/" = {
        device = "/dev/disk/by-label/nixos";
        fsType = "ext4";
      };

      services.openssh = {
        enable = true;
        settings.PasswordAuthentication = false;
      };
      security.sudo.wheelNeedsPassword = false;
      users.users.smores = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP8AwjqW9WS1IRbjQnKYR4Zd+SfF/7ySyHQaYbo2rgAN comin-test-vm"
        ];
      };

      homelab.deploy = {
        notifyFile = "/etc/comin/notifications";
        notifyKey = "comin-test-deploy";
        pollPeriod = 10;
      };
      environment.etc."comin/notifications" = {
        mode = "0600";
        text = ''
          comin-test-deploy: http://10.0.2.2:18080/page
        '';
      };
    }
  ];
  plain = lib.nixosSystem {
    system = "x86_64-linux";
    inherit modules;
  };
in
{
  flake.nixosConfigurations.comin-test = lib.nixosSystem {
    system = "x86_64-linux";
    modules = modules ++ [
      {
        virtualisation.vmVariant = {
          virtualisation = {
            # comin checks whether its target store path exists before building;
            # without this, a host-built target appears in the guest's shared
            # store as an unregistered garbage path and nix-env rejects it.
            additionalPaths = [ plain.config.system.build.toplevel ];
            memorySize = 8192;
            diskSize = 12288;
            cores = 2;
            graphics = false;
            forwardPorts = [
              {
                from = "host";
                proto = "tcp";
                host.address = "127.0.0.1";
                host.port = 2222;
                guest.port = 22;
              }
            ];
          };
        };
      }
    ];
  };
}
