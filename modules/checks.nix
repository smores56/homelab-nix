{
  perSystem = { pkgs, config, ... }: {
    checks.example = pkgs.runCommand "example" { } "echo ok > $out";
    # The whole gate as one output: iets nix build .#all-checks
    packages.all-checks = pkgs.linkFarm "all-checks" config.checks;
  };
}
