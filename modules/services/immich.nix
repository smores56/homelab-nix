{ config, ... }:
let
  g = config.guests.immich;
in
{
  guests.immich = {
    address = "10.0.0.2";
    port = 2283;
    domain = "photos.example.com";
    module.services.immich = {
      enable = true;
      host = "0.0.0.0";
      port = g.port;
    };
  };
  flake.modules.nixos.storage.services.sanoid.datasets."tank/immich".daily = 7;
}
