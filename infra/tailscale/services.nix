{ lib, estate, ... }:

let
  # Labels match the old resource labels: root_access -> svc:root-access.
  serviceName = label: "svc:" + lib.replaceStrings [ "_" ] [ "-" ] label;
in
{
  resource.tailscale_service = lib.mapAttrs (label: service: {
    # count = 1 preserves the old `[0]` instance addresses.
    count = 1;
    name = serviceName label;
    ports = service.ports;
  }) estate.tailscale.services;
}
