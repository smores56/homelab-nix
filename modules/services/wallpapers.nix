{ inputs, lib, ... }:
let
  address = "10.0.0.4";
  port = 8485;

  guestModule =
    { lib, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "wallpapers";
          source = "/var/srv/wallpapers";
          mountPoint = "/srv/wallpapers";
          readOnly = true;
        }
      ];

      services.caddy = {
        enable = true;
        enableReload = false;
        globalConfig = ''
          auto_https off
          admin off
        '';
        virtualHosts."http://:${toString port}" = {
          logFormat = null;
          extraConfig = ''
            root * /srv/wallpapers
            file_server browse
          '';
        };
      };

      # /srv/wallpapers is a read-only share owned by smores (uid/gid 1001)
      # on smortress; bind all interfaces inside the guest so the edge proxy
      # can reach it.
      users.users.caddy.isSystemUser = true;
      users.users.caddy.uid = lib.mkForce 1001;
      users.groups.caddy.gid = lib.mkForce 1001;
      systemd.services.caddy.unitConfig.RequiresMountsFor = [ "/srv/wallpapers" ];
    };

  hostModule = {
    homelab.backups.jobs.wallpapers = {
      sources = [ "/raw/wallpapers" ];
    };
  };
in
{
  config = lib.mkMerge [
    {
      guests.wallpapers = {
        inherit address port hostModule;
        # The share is owned by uid/gid 1001 (smores on the server) and Caddy
        # itself is pinned to that id; no separate guest-named account is
        # needed.
        user = null;
        group = null;
        module = guestModule;
      };
      homelab.estate = {
        hosts.wallpapers = {
          guest = "wallpapers";
        };
        tailscale.services.wallpapers = {
          host = "smortress";
          routes = [
            {
              target = "http://10.0.0.4:8485";
            }
          ];
        };
      };
    }
    {
      perSystem = { pkgs, ... }: {
        checks.service-wallpapers =
          let
            guest = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                inputs.microvm.nixosModules.microvm
                guestModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "wallpapers-check";
                }
              ];
            };
            cfg = guest.config;
            vhost = cfg.services.caddy.virtualHosts."http://:8485";
            hostCfg = inputs.self.nixosConfigurations.smortress.config;
          in
          assert cfg.services.caddy.enable;
          assert cfg.services.caddy.enableReload == false;
          assert lib.hasInfix "root * /srv/wallpapers" vhost.extraConfig;
          assert lib.hasInfix "file_server browse" vhost.extraConfig;
          assert cfg.users.users.caddy.isSystemUser;
          assert cfg.users.users.caddy.uid == 1001;
          assert cfg.users.groups.caddy.gid == 1001;
          assert builtins.filter (a: !a.assertion) cfg.assertions == [ ];
          assert hostCfg.services.restic.backups.wallpapers-r2.paths == [ "/raw/wallpapers" ];
          assert lib.any (
            r: r.service == "svc:wallpapers" && r.target == "http://10.0.0.4:8485"
          ) hostCfg.homelab.tailscaleServe.routes;
          pkgs.runCommand "check-service-wallpapers" { } "touch $out";
      };
    }
  ];
}
