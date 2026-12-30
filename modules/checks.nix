{ inputs, ... }:
{
  perSystem = { pkgs, config, ... }: {
    checks =
      inputs.nixpkgs.lib.genAttrs
        [ "smortress" "smorespro" "smoresnet" "comin-test" ]
        (host: inputs.self.nixosConfigurations.${host}.config.system.build.toplevel)
      // inputs.nixpkgs.lib.mapAttrs'
        (name: home: inputs.nixpkgs.lib.nameValuePair "home-${name}" home.activationPackage)
        (inputs.nixpkgs.lib.filterAttrs
          (name: _: !(inputs.nixpkgs.lib.hasInfix "@" name || inputs.nixpkgs.lib.hasInfix "%" name))
          inputs.self.homeConfigurations);
    # The whole gate as one output: iets nix build .#all-checks
    packages.all-checks = pkgs.linkFarm "all-checks" config.checks;
  };
}
