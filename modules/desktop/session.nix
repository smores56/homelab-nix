{ ... }:
{
  flake.modules.nixos.desktop-session =
    { config, lib, pkgs, ... }:
    let
      dpEdidReprobe = pkgs.callPackage ../../packages/dp-edid-reprobe/package.nix { };
      umbrielSession = lib.getExe' pkgs.umbriel "start-umbriel";
    in
    {
      # Session: Umbriel draws the desktop, Noctalia is its shell, and greetd
      # autologins as the disk unlock is the only boot authentication.
      programs.umbriel.enable = true;
      programs.noctalia.enable = true;
      programs.noctalia.recommendedServices.enable = true;
      programs.dconf.enable = true;
      programs.yubikey-manager.enable = true;
      # yubikey-manager pulls in pcscd, but laptop FIDO2 is HID-only as on the
      # old image. YubiKey 5.8 also exposes FIDO over CCID, so libfido2 would
      # see the key twice (/dev/hidraw0 and pcsc://slot0) and pam_u2f would
      # socket-activate pcscd on every auth, delaying the touch prompt until
      # the first touch may already have been spent. Keep pcscd off so the key
      # starts waiting immediately and asks for one touch.
      services.pcscd.enable = lib.mkForce false;

      services.greetd = {
        enable = true;
        settings = {
          terminal.vt = 1;
          initial_session = {
            user = "smores";
            command = umbrielSession;
          };
          default_session = {
            user = "smores";
            command = umbrielSession;
          };
        };
      };

      # The dock's DP link can be up before the monitor answers AUX; re-probe
      # the connector before greetd enumerates it, including manual restarts.
      systemd.services.dp-edid-reprobe = {
        description = "Re-probe DisplayPort connectors whose EDID did not read at boot";
        before = [ "greetd.service" ];
        wantedBy = [ "graphical.target" ];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = 30;
          ExecStart = "${dpEdidReprobe}/bin/dp-edid-reprobe";
          PrivateTmp = true;
        };
      };

      systemd.services.greetd = {
        wants = [ "dp-edid-reprobe.service" ];
        after = [ "dp-edid-reprobe.service" ];
      };

      boot.plymouth.enable = true;
      boot.plymouth.theme = "bgrt";
      boot.kernelParams = [ "quiet" ];
      # The old laptop hid its boot menu with a zero timeout; recovery uses a
      # live medium or nixos-rebuild --rollback from a working boot.
      boot.loader.timeout = 0;
      time.timeZone = "America/New_York";
      # Keep the last Plymouth frame on screen while greetd starts so the
      # console does not flash between the splash and Umbriel's first frame.
      systemd.services.plymouth-quit.serviceConfig.ExecStart = [
        ""
        "-${lib.getExe' pkgs.plymouth "plymouth"} quit --retain-splash"
      ];

      # Portals: Umbriel handles the session portals, Luciole the file chooser,
      # GTK the fallback. config.common is preferred over the package default.
      xdg.portal = {
        enable = true;
        extraPortals = [
          pkgs.luciole
          pkgs.gnome-keyring
        ];
        config.common = {
          default = [
            "umbriel"
            "gtk"
          ];
          "org.freedesktop.impl.portal.FileChooser" = [
            "luciole"
            "gtk"
          ];
        };
      };

      environment.systemPackages = [
        pkgs.gnome-keyring
        pkgs.luciole
      ];

      # Audio, networking, graphics and the laptop power/device services.
      services.pipewire = {
        enable = true;
        pulse.enable = true;
        alsa.enable = true;
      };
      security.rtkit.enable = true;

      networking.networkmanager = {
        enable = true;
        dns = "systemd-resolved";
      };
      services.resolved.enable = true;

      hardware.bluetooth.enable = true;
      hardware.graphics.enable = true;
      hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];

      services.power-profiles-daemon.enable = true;
      services.thermald.enable = true;
      services.upower.enable = true;
      services.udisks2.enable = true;
      services.fwupd.enable = true;
      services.gvfs.enable = true;

      # Noctalia drives the fingerprint reader over D-Bus for the lock screen;
      # keep fprintd out of every PAM service's background auth surface.
      services.fprintd = {
        enable = true;
        enablePam = false;
      };

      zramSwap.enable = true;

      # udisks must not present loop-backed image layers as removable volumes.
      services.udev.extraRules = ''
        SUBSYSTEM=="block", KERNEL=="loop*", ENV{UDISKS_IGNORE}="1"
        SUBSYSTEM=="block", ENV{DM_UUID}=="CRYPT-VERITY-*", ENV{UDISKS_IGNORE}="1"
      '';
    };
}
