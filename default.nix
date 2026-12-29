# Lets comin (repositoryType = "nix") evaluate with iets.
# Keep git+file://: a bare path copies untracked files into the store.
let
  flake = builtins.getFlake "git+file://${toString ./.}";
in
builtins.mapAttrs (_: host: {
  inherit (host) config;
  toplevel = host.config.system.build.toplevel;
}) flake.nixosConfigurations
