# Coordinator follow-ups:
# - Add a `nixpkgs-opdshelf` input to flake.nix and flake.lock. Until then the
#   guest is not declared because modules/guests.nix maps each guest name to
#   inputs."nixpkgs-<name>".
# - Package OPDShelf under packages/opdshelf. The old repository only tracked
#   the rolling `docker.io/koalilla/opds-server:latest` image with
#   AutoUpdate=registry, so it records no source revision or version to pin.
#   Once a package is exposed as `pkgs.opdshelf` with meta.mainProgram, the
#   guest module below enables the server with the old contract. The host must
#   also decrypt `opdshelf-admin-password` to
#   /run/secrets/opdshelf-admin-password so microvm.nix can pass it as a
#   systemd credential named `opdshelf-admin-password`.
{ inputs, lib, ... }:
let
  address = "10.0.0.7";
  port = 8083;

  guestModule =
    { lib, pkgs, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "books";
          source = "/var/srv/books";
          mountPoint = "/srv/books";
        }
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/opdshelf";
          mountPoint = "/var/lib/state/opdshelf";
        }
      ];

      users.groups.opdshelf.gid = 1000;
      users.users.opdshelf = {
        isSystemUser = true;
        group = "opdshelf";
        uid = 1000;
        home = "/var/lib/state/opdshelf";
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/state/opdshelf 0750 opdshelf opdshelf -"
      ];

      microvm.credentialFiles."opdshelf-admin-password" =
        "/run/secrets/opdshelf-admin-password";

      systemd.services = lib.mkIf (pkgs ? opdshelf) {
        opdshelf = {
          description = "OPDShelf catalog";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          unitConfig.RequiresMountsFor = [
            "/srv/books"
            "/var/lib/state/opdshelf"
          ];
          environment = {
            PORT = toString port;
            BOOKS_DIR = "/srv/books";
            DATA_DIR = "/var/lib/state/opdshelf";
            ADMIN_USERNAME = "smores56";
            WATCH = "false";
            SCAN_INTERVAL = "600";
            MAX_UPLOAD_MB = "512";
            TZ = "UTC";
          };
          serviceConfig = {
            User = "opdshelf";
            Group = "opdshelf";
            WorkingDirectory = "/var/lib/state/opdshelf";
            ImportCredential = [ "opdshelf-admin-password" ];
            ExecStart = pkgs.writeShellScript "opdshelf-start" ''
              set -eu
              export ADMIN_PASSWORD="$(cat "$CREDENTIALS_DIRECTORY/opdshelf-admin-password")"
              exec ${lib.getExe pkgs.opdshelf}
            '';
            Restart = "on-failure";
            RestartSec = "5s";
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = "read-only";
            ReadWritePaths = [
              "/srv/books"
              "/var/lib/state/opdshelf"
            ];
            UMask = "0027";
          };
        };
      };
    };
in
{
  config = lib.mkMerge [
    (lib.mkIf (inputs ? nixpkgs-opdshelf) {
      guests.opdshelf = {
        inherit address port;
        domain = "opds.sammohr.dev";
        module = guestModule;
      };
    })
    {
      perSystem = { pkgs, ... }: {
        checks.service-opdshelf =
          let
            base = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                inputs.microvm.nixosModules.microvm
                guestModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "opdshelf-check";
                }
              ];
            };
            packaged = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                inputs.microvm.nixosModules.microvm
                guestModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "opdshelf-check";
                  nixpkgs.overlays = [
                    (final: prev: {
                      opdshelf = prev.writeShellScriptBin "opdshelf" "exit 0";
                    })
                  ];
                }
              ];
            };
            baseCfg = base.config;
            packagedCfg = packaged.config;
          in
          assert baseCfg.users.users.opdshelf.uid == 1000;
          assert baseCfg.users.groups.opdshelf.gid == 1000;
          assert baseCfg.users.users.opdshelf.isSystemUser;
          assert baseCfg.microvm.credentialFiles."opdshelf-admin-password" == "/run/secrets/opdshelf-admin-password";
          assert builtins.filter (a: !a.assertion) baseCfg.assertions == [ ];
          assert builtins.filter (a: !a.assertion) packagedCfg.assertions == [ ];
          assert packagedCfg.systemd.services.opdshelf.environment.PORT == "8083";
          assert packagedCfg.systemd.services.opdshelf.environment.BOOKS_DIR == "/srv/books";
          assert packagedCfg.systemd.services.opdshelf.environment.DATA_DIR == "/var/lib/state/opdshelf";
          assert packagedCfg.systemd.services.opdshelf.environment.ADMIN_USERNAME == "smores56";
          assert packagedCfg.systemd.services.opdshelf.environment.WATCH == "false";
          assert packagedCfg.systemd.services.opdshelf.environment.SCAN_INTERVAL == "600";
          assert packagedCfg.systemd.services.opdshelf.environment.MAX_UPLOAD_MB == "512";
          assert packagedCfg.systemd.services.opdshelf.serviceConfig.User == "opdshelf";
          assert packagedCfg.systemd.services.opdshelf.serviceConfig.ImportCredential == [ "opdshelf-admin-password" ];
          pkgs.runCommand "check-service-opdshelf" { } "touch $out";
      };
    }
  ];
}
