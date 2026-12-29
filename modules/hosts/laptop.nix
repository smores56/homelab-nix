{ inputs, config, ... }:
{
  flake.nixosConfigurations.smorespro = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ base deploy ]) ++ [
      { networking.hostName = "smorespro"; }
    ];
  };
}
