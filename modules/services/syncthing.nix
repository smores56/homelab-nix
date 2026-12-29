# Coordinator follow-up: add a `nixpkgs-syncthing` input to flake.nix and
# flake.lock. Until then the guest is not declared because modules/guests.nix
# maps each guest name to inputs."nixpkgs-<name>".
{ inputs, lib, ... }:
let
  address = "10.0.0.5";
  port = 22000;

  # Seeded once on a fresh state directory, then owned by the GUI and the
  # Syncthing API. Keeping it out of services.syncthing.settings avoids the
  # module's syncthing-init overwriting GUI-owned folders and devices.
  configXml = ''
    <?xml version="1.0" encoding="UTF-8"?>
    <configuration version="52">
        <folder id="files" label="files" path="/srv/files" type="sendreceive" rescanIntervalS="3600" fsWatcherEnabled="true" fsWatcherDelayS="10" ignorePerms="false" autoNormalize="true">
            <filesystemType>basic</filesystemType>
            <versioning type="staggered">
                <fsPath>/var/lib/state/syncthing/versions</fsPath>
                <fsType>basic</fsType>
                <cleanupIntervalS>3600</cleanupIntervalS>
                <param key="maxAge" val="31536000"></param>
            </versioning>
        </folder>
        <gui enabled="true" tls="false" debugging="false">
            <address>127.0.0.1:8384</address>
            <theme>default</theme>
        </gui>
        <options>
            <listenAddress>default</listenAddress>
            <globalAnnounceServer>default</globalAnnounceServer>
            <startBrowser>false</startBrowser>
            <urAccepted>-1</urAccepted>
            <autoUpgradeIntervalH>0</autoUpgradeIntervalH>
        </options>
    </configuration>
  '';

  guestModule =
    { lib, pkgs, ... }:
    {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "files";
          source = "/var/srv/files";
          mountPoint = "/srv/files";
        }
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/syncthing";
          mountPoint = "/var/lib/state/syncthing";
        }
      ];

      services.syncthing = {
        enable = true;
        user = "syncthing";
        group = "syncthing";
        dataDir = "/var/lib/state/syncthing";
        configDir = "/var/lib/state/syncthing/config";
        guiAddress = "127.0.0.1:8384";
        overrideDevices = false;
        overrideFolders = false;
        openDefaultPorts = false;
      };

      # Keep the old uid/gid 1000; NixOS defaults syncthing to system uid 237.
      users.users.syncthing.isSystemUser = true;
      users.users.syncthing.uid = lib.mkForce 1000;
      users.groups.syncthing.gid = lib.mkForce 1000;

      systemd.tmpfiles.rules = [
        "d /var/lib/state/syncthing 0750 syncthing syncthing -"
        "d /var/lib/state/syncthing/config 0750 syncthing syncthing -"
        "d /var/lib/state/syncthing/versions 0750 syncthing syncthing -"
      ];

      networking.firewall = {
        allowedTCPPorts = [ port ];
        allowedUDPPorts = [ port ];
      };

      systemd.services.syncthing-seed-config = {
        description = "Seed Syncthing configuration on first start";
        before = [ "syncthing.service" ];
        unitConfig.RequiresMountsFor = [ "/var/lib/state/syncthing" ];
        path = [ pkgs.coreutils ];
        serviceConfig = {
          Type = "oneshot";
          User = "syncthing";
          Group = "syncthing";
          ExecStart = pkgs.writeShellScript "syncthing-seed-config" ''
            set -eu
            config_dir=/var/lib/state/syncthing/config
            versions_dir=/var/lib/state/syncthing/versions
            config=$config_dir/config.xml
            if [ -L "$config_dir" ] || [ -L "$config" ] || [ -L "$versions_dir" ]; then
              echo "refusing symlinked Syncthing state path" >&2
              exit 1
            fi
            install -d -m 0750 "$config_dir" "$versions_dir"
            if [ -e "$config" ]; then
              exit 0
            fi
            umask 0077
            tmp=$(mktemp "$config_dir/.config.xml.XXXXXX")
            trap 'rm -f -- "$tmp"' EXIT HUP INT TERM
            cat ${pkgs.writeText "syncthing-config.xml" configXml} > "$tmp"
            mv -f -- "$tmp" "$config"
            trap - EXIT HUP INT TERM
          '';
        };
      };

      systemd.services.syncthing = {
        requires = [ "syncthing-seed-config.service" ];
        after = [ "syncthing-seed-config.service" ];
        unitConfig.RequiresMountsFor = [
          "/var/lib/state/syncthing"
          "/srv/files"
        ];
      };
    };
in
{
  config = lib.mkMerge [
    (lib.mkIf (inputs ? nixpkgs-syncthing) {
      guests.syncthing = {
        inherit address port;
        module = guestModule;
      };
    })
    {
      perSystem = { pkgs, ... }: {
        checks.service-syncthing =
          let
            guest = inputs.nixpkgs.lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                inputs.microvm.nixosModules.microvm
                guestModule
                {
                  system.stateVersion = "26.05";
                  networking.hostName = "syncthing-check";
                }
              ];
            };
            cfg = guest.config;
          in
          assert cfg.services.syncthing.enable;
          assert cfg.services.syncthing.dataDir == "/var/lib/state/syncthing";
          assert cfg.services.syncthing.configDir == "/var/lib/state/syncthing/config";
          assert cfg.services.syncthing.guiAddress == "127.0.0.1:8384";
          assert cfg.services.syncthing.overrideDevices == false;
          assert cfg.services.syncthing.overrideFolders == false;
          assert cfg.services.syncthing.openDefaultPorts == false;
          assert cfg.users.users.syncthing.isSystemUser;
          assert cfg.users.users.syncthing.uid == 1000;
          assert cfg.users.groups.syncthing.gid == 1000;
          assert builtins.hasAttr "syncthing-seed-config" cfg.systemd.services;
          assert builtins.filter (a: !a.assertion) cfg.assertions == [ ];
          pkgs.runCommand "check-service-syncthing" { } "touch $out";
      };
    }
  ];
}
