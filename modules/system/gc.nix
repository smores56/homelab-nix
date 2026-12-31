{ inputs, lib, ... }:
{
  flake.modules.nixos.gc = { ... }: {
    nix.gc = {
      automatic = true;
      dates = "weekly";
      randomizedDelaySec = "1h";
      options = "--delete-older-than 14d";
    };
  };

  flake.modules.homeManager.gc = { ... }: {
    services.home-manager.autoExpire = {
      enable = true;
      frequency = "weekly";
      timestamp = "-14 days";
      store.cleanup = false;
    };
  };

  perSystem = { pkgs, ... }:
    let
      hosts = {
        smortress = inputs.self.nixosConfigurations.smortress.config;
        smorespro = inputs.self.nixosConfigurations.smorespro.config;
        smoresnet = inputs.self.nixosConfigurations.smoresnet.config;
      };
      homes = inputs.self.homeConfigurations;
      require = cond: message: if cond then null else message;
      hostErrors = lib.concatLists (
        lib.mapAttrsToList (
          name: c:
          [
            (require c.nix.gc.automatic "${name}: automatic Nix garbage collection must be enabled")
            (require (c.nix.gc.dates == [ "weekly" ]) "${name}: Nix garbage collection must run weekly")
            (require (c.nix.gc.options == "--delete-older-than 14d")
              "${name}: Nix garbage collection must delete profile generations older than 14 days")
            (require (!c.services.harmonia.gc.enable)
              "${name}: Harmonia GC must stay off so nix.gc is the only store collector")
          ]
        ) hosts
      );
      homeErrors = lib.concatLists (
        lib.mapAttrsToList (
          name: home:
          let
            cfg = home.config.services.home-manager.autoExpire;
          in
          [
            (require cfg.enable "${name}: Home Manager generations must expire automatically")
            (require (cfg.frequency == "weekly") "${name}: Home Manager generation expiry must run weekly")
            (require (cfg.timestamp == "-14 days")
              "${name}: Home Manager generations older than 14 days must expire")
            (require (!cfg.store.cleanup)
              "${name}: Home Manager must not run a second Nix store garbage collector")
          ]
        ) homes
      );
      errors = lib.filter (x: x != null) (hostErrors ++ homeErrors);
    in
    {
      checks.gc =
        if errors != [ ] then
          throw "gc check failed: ${lib.concatStringsSep "; " errors}"
        else
          pkgs.writeText "check-gc" "ok\n";
    };
}
