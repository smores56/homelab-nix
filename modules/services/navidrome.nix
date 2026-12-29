{ config, inputs, ... }:
let
  g = config.guests.navidrome;

  guestModule =
    { lib, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "music";
          source = "/var/srv/music";
          mountPoint = "/srv/music";
          readOnly = true;
        }
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/navidrome";
          mountPoint = "/var/lib/state/navidrome";
        }
      ];

      services.navidrome = {
        enable = true;
        settings = {
          Address = "0.0.0.0";
          Port = g.port;
          MusicFolder = "/srv/music";
          DataFolder = "/var/lib/state/navidrome";
          CacheFolder = "/var/cache/navidrome";
          LogLevel = "info";
          Scanner = {
            Schedule = "1h";
            WatcherWait = "10s";
          };
        };
      };

      systemd.services.navidrome = {
        environment.TZ = "UTC";
        unitConfig.RequiresMountsFor = [
          "/srv/music"
          "/var/lib/state/navidrome"
        ];
      };

      # Music and state were owned by uid/gid 1000 on smortress.
      users.users.navidrome.uid = 1000;
      users.groups.navidrome.gid = 1000;
    };
in
{
  guests.navidrome = {
    address = "10.0.0.3";
    port = 4533;
    module = guestModule;
  };

  perSystem = { pkgs, ... }: {
    checks.service-navidrome =
      let
        guest = inputs.nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            inputs.microvm.nixosModules.microvm
            guestModule
            {
              system.stateVersion = "26.05";
              networking.hostName = "navidrome-check";
            }
          ];
        };
        cfg = guest.config;
      in
      assert cfg.services.navidrome.enable;
      assert cfg.services.navidrome.settings.Address == "0.0.0.0";
      assert cfg.services.navidrome.settings.Port == 4533;
      assert cfg.services.navidrome.settings.MusicFolder == "/srv/music";
      assert cfg.services.navidrome.settings.DataFolder == "/var/lib/state/navidrome";
      assert cfg.services.navidrome.settings.CacheFolder == "/var/cache/navidrome";
      assert cfg.services.navidrome.settings.Scanner.Schedule == "1h";
      assert cfg.services.navidrome.settings.Scanner.WatcherWait == "10s";
      assert cfg.users.users.navidrome.uid == 1000;
      assert cfg.users.groups.navidrome.gid == 1000;
      assert builtins.filter (a: !a.assertion) cfg.assertions == [ ];
      pkgs.runCommand "check-service-navidrome" { } "touch $out";
  };
}
