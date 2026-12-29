{ ... }:
{
  # Laptop-only user-level pieces from the desktop-linux slice that are still
  # ordinary terminal/tooling features. Full desktop configuration (Umbriel,
  # Noctalia, GUI apps) is slice 10.
  flake.modules.homeManager.desktopLinux =
    { config, lib, pkgs, ... }:
    {
      home.packages = with pkgs; [
        gtrash
        rclone
        yubikey-touch-detector
      ];

      programs.fish.shellAbbrs = {
        ct = "gtrash find --rm --force";
        td = "tuxedo ~/Sync/todos/todo.txt";
      };

      programs.ghostty = {
        package = pkgs.ghostty;
        systemd.enable = true;
      };

      systemd.user.services.yubikey-touch-detector = {
        Unit = {
          Description = "Desktop notifications when a YubiKey is waiting for a touch";
          After = [ "graphical-session.target" ];
          PartOf = [ "graphical-session.target" ];
        };
        Service = {
          ExecStart = "${lib.getExe pkgs.yubikey-touch-detector} --notify";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };
    };
}
