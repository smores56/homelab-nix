{ inputs, ... }:
{
  perSystem = { pkgs, config, ... }: {
    checks.broken = throw "intentional CI gate test";
    checks = inputs.nixpkgs.lib.genAttrs
      [ "smortress" "smorespro" "smoresnet" "comin-test" ]
      (host: inputs.self.nixosConfigurations.${host}.config.system.build.toplevel);
    # The whole gate as one output: iets nix build .#all-checks
    packages.all-checks = pkgs.linkFarm "all-checks" config.checks;
  };
}
