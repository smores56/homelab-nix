{ ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      beads = pkgs.callPackage ../../packages/beads/package.nix { };
      dolt = pkgs.callPackage ../../packages/dolt/package.nix { };
    in
    {
      packages.beads = beads;
      packages.dolt = dolt;
      checks.beads-package = beads;
      checks.dolt-package = dolt;
    };
}
