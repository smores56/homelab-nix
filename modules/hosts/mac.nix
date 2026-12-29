{ inputs, config, ... }:
{
  flake.homeConfigurations.mac = inputs.home-manager.lib.homeManagerConfiguration {
    pkgs = inputs.nixpkgs.legacyPackages.aarch64-darwin;
    modules = (with config.flake.modules.homeManager; [ shell git ]) ++ [
      {
        home = {
          username = "sam";
          homeDirectory = "/Users/sam";
          stateVersion = "26.05";
        };
      }
    ];
  };
}
