{ ... }:
let
  agentHostEntries = [
    {
      address = "10.0.0.22";
      name = "agent-gateway";
    }
    {
      address = "10.0.0.23";
      name = "agent-browser";
    }
    {
      address = "10.0.0.24";
      name = "inference";
    }
    {
      address = "10.0.0.50";
      name = "warpgate";
    }
  ];

  extraHosts =
    builtins.concatStringsSep "\n" (map (entry: "${entry.address} ${entry.name}") agentHostEntries)
    + "\n";

  agentCommonModule =
    { ... }:
    {
      networking.extraHosts = extraHosts;
    };

  agentCommonHostModule =
    { ... }:
    {
      homelab.storage.stateDirs = [
        {
          path = "/var/lib/state/agent";
          mode = "0755";
          user = "root";
          group = "root";
        }
      ];
    };
in
{
  flake.modules.nixos.agent-common = agentCommonModule;
  flake.modules.nixos.agent-common-host = agentCommonHostModule;
}
