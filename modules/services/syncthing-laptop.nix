# Laptop Syncthing service: sync the private ~/Sync folder with smortress and
# keep the device identity and pairing in /var/lib/state/syncthing/config so a
# Phase 4 restore preserves them. Like the old seeded config, only the folder
# and GUI/options contract are declarative; devices and peer-added folders stay
# editable through the local GUI.
{ ... }:
let
  laptopModule =
    { config, lib, pkgs, ... }:
    {
      services.syncthing = {
        enable = true;
        user = "smores";
        group = "smores";
        dataDir = "/var/lib/state/syncthing";
        configDir = "/var/lib/state/syncthing/config";
        databaseDir = "/var/lib/state/syncthing/config";
        guiAddress = "127.0.0.1:8384";
        openDefaultPorts = true;
        overrideDevices = false;
        overrideFolders = false;
        settings = {
          gui = {
            enabled = true;
            tls = false;
            debugging = false;
            address = "127.0.0.1:8384";
            theme = "default";
          };
          options = {
            listenAddresses = [ "default" ];
            globalAnnounceServers = [ "default" ];
            startBrowser = false;
            urAccepted = -1;
            autoUpgradeIntervalH = 0;
          };
          folders.files = {
            path = "/var/home/smores/Sync";
            label = "files";
            type = "sendreceive";
            rescanIntervalS = 3600;
            fsWatcherEnabled = true;
            fsWatcherDelayS = 10;
            ignorePerms = false;
            autoNormalize = true;
            versioning = {
              type = "staggered";
              fsPath = "/var/lib/state/syncthing/versions";
              fsType = "basic";
              cleanupIntervalS = 3600;
              params.maxAge = "31536000";
            };
          };
        };
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/state 0755 root root -"
        "d /var/lib/state/syncthing 0755 root root -"
        "d /var/lib/state/syncthing/config 0750 smores smores -"
        "d /var/lib/state/syncthing/versions 0750 smores smores -"
        "d /var/home/smores/Sync 0700 smores smores -"
      ];
    };
in
{
  flake.modules.nixos.syncthing-laptop = laptopModule;
  flake.modules.nixos.laptop-file-sync = laptopModule;
}
