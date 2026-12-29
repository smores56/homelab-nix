{ inputs, config, ... }:
{
  flake.nixosConfigurations.server = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = (with config.flake.modules.nixos; [ base guests storage ]) ++ [
      {
        networking.hostName = "server";
        services.sanoid.enable = true;
      }
    ];
  };
}
