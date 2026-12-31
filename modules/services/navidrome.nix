{ config, inputs, lib, ... }:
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

  hostModule = {
    homelab.storage.stateDirs = [
      {
        path = "/var/lib/state/navidrome";
        mode = "0750";
        user = "1000";
        group = "1000";
      }
    ];
    homelab.backups.jobs.music = {
      sources = [ "/raw/music" "/state/navidrome" ];
    };
  };
in
{
  guests.navidrome = {
    address = "10.0.0.3";
    port = 4533;
    inherit hostModule;
    module = guestModule;
  };

  homelab.estate.tailscale.services.navidrome = {
    host = "smortress";
    routes = [
      {
        target = "http://10.0.0.3:4533";
      }
    ];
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
        hostCfg = inputs.self.nixosConfigurations.smortress.config;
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
      assert builtins.elem "d /var/lib/state/navidrome 0750 1000 1000 -" hostCfg.systemd.tmpfiles.rules;
      assert hostCfg.services.restic.backups.music-r2.paths == [ "/raw/music" "/state/navidrome" ];
      assert lib.any (
        r: r.service == "svc:navidrome" && r.target == "http://10.0.0.3:4533"
      ) hostCfg.homelab.tailscaleServe.routes;
      pkgs.runCommand "check-service-navidrome" { } "touch $out";
  };
}
