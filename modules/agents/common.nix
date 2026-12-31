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
in
{
  flake.modules.nixos.agent-common = agentCommonModule;
}
