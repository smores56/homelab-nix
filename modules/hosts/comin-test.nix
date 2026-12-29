{ inputs, config, ... }:
{
  flake.nixosConfigurations.comin-test = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ deploy ]) ++ [
      "${inputs.nixpkgs}/nixos/modules/virtualisation/qemu-vm.nix"
      {
        networking.hostName = "comin-test";
        system.stateVersion = "26.05";
        nix.settings.experimental-features = [ "nix-command" "flakes" ];
        # QEMU boots the kernel directly; a bootloader would fail to install on
        # the VM disk during comin's switch-to-configuration.
        boot.loader.grub.enable = false;
        # Placeholder for the installed system; qemu-vm overrides it for the VM.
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
        environment.etc."comin-test-marker".text = "phase1-comin-test";
        environment.etc."comin/notifications" = {
          mode = "0600";
          text = ''
            comin-test-deploy: http://10.0.2.2:18080/page
          '';
        };

        # Import qemu-vm directly instead of using vmVariant so the deployed
        # system matches the booted VM system (no mount units disappear on
        # switch). Use a store image so host store paths are not visible
        # unregistered in the guest.
        virtualisation = {
          useNixStoreImage = true;
          writableStore = true;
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
      }
    ];
  };
}
