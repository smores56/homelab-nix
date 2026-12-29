{
  flake.modules.nixos.base = {
    system.stateVersion = "26.05";
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
    boot.loader.systemd-boot.enable = true;
    # Placeholder so the hosts evaluate. Replace with disko.
    fileSystems."/" = {
      device = "/dev/x";
      fsType = "ext4";
    };
  };
}
