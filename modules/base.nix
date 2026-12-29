{
  flake.modules.nixos.base = {
    system.stateVersion = "26.05";
    boot.loader.systemd-boot.enable = true;
    # Placeholder so the hosts evaluate. Replace with disko.
    fileSystems."/" = {
      device = "/dev/x";
      fsType = "ext4";
    };
  };
}
