{ inputs, lib, config, ... }:
let
  tailscaleServeModule = config.flake.modules.nixos.tailscale-serve;

  cacheModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.cache;
    in
    {
      imports = [
        inputs.sops-nix.nixosModules.sops
        tailscaleServeModule
      ];

      options.homelab.cache = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Run Harmonia on this host and advertise it as svc:cache.";
        };
        useAsSubstituter = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Add the homelab store cache to Nix substituters and trust its public key.";
        };
        url = lib.mkOption {
          type = lib.types.str;
          default = "https://cache.stonecat-jazz.ts.net";
          description = "Tailnet URL of the homelab store cache.";
        };
        publicKey = lib.mkOption {
          type = lib.types.str;
          default = "cache.sammohr.dev-1:T9N9F8/E+SeAX49Z4JovNaDJuFBMKDDfQUGpAhLBTrs=";
          description = "Public signing key for the homelab store cache.";
        };
        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Loopback address Harmonia listens on (Tailscale Serve proxies to it).";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 5000;
          description = "Loopback port Harmonia listens on.";
        };
        signingKeyFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/cache-signing-key";
          description = ''
            Runtime path to the cache signing key. It is loaded as a systemd
            credential and never placed in the Nix store.
          '';
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.useAsSubstituter {
          nix.settings = {
            substituters = lib.mkAfter [ cfg.url ];
            trusted-public-keys = lib.mkAfter [ cfg.publicKey ];
          };
        })
        (lib.mkIf cfg.enable {
          sops.secrets.cache-signing-key = {
            sopsFile = ../../secrets/smortress/cache.yaml;
            format = "yaml";
            restartUnits = [ "harmonia.service" ];
          };

          services.harmonia.cache = {
            enable = true;
            signKeyPaths = [ cfg.signingKeyFile ];
            settings.bind = "${cfg.listenAddress}:${toString cfg.port}";
          };

          systemd.services.harmonia = {
            wants = [ "sops-install-secrets.service" ];
            after = [ "sops-install-secrets.service" ];
          };

          homelab.tailscaleServe.routes = [
            {
              service = "svc:cache";
              target = "http://${cfg.listenAddress}:${toString cfg.port}";
            }
          ];
        })
      ];
    };
in
{
  flake.modules.nixos.cache = cacheModule;

  perSystem = { pkgs, ... }:
    let
      server = inputs.self.nixosConfigurations.smortress.config;
      laptop = inputs.self.nixosConfigurations.smorespro.config;
      edge = inputs.self.nixosConfigurations.smoresnet.config;
      cacheUrl = "https://cache.stonecat-jazz.ts.net";
      publicKey = "cache.sammohr.dev-1:T9N9F8/E+SeAX49Z4JovNaDJuFBMKDDfQUGpAhLBTrs=";
      cacheRoute = route: route.service == "svc:cache" && route.target == "http://127.0.0.1:5000";
      extraNames = map (d: d.name or "") server.system.extraDependencies;
      require = cond: message: if cond then null else message;
      errors = lib.filter (x: x != null) [
        (require server.services.harmonia.cache.enable "Harmonia cache must be enabled on smortress")
        (require (server.services.harmonia.cache.settings.bind == "127.0.0.1:5000") "Harmonia must bind only loopback")
        (require (server.services.harmonia.cache.signKeyPaths == [ "/run/secrets/cache-signing-key" ])
          "Harmonia signing key must come from the runtime secret path")
        (require (builtins.elem "sops-install-secrets.service" server.systemd.services.harmonia.after)
          "Harmonia must start after sops-install-secrets")
        (require (builtins.hasAttr "cache-signing-key" server.sops.secrets)
          "smortress must declare the cache-signing-key SOPS secret")
        (require (
          builtins.hasAttr "cache-signing-key" server.sops.secrets
          && lib.hasSuffix "secrets/smortress/cache.yaml" (toString server.sops.secrets.cache-signing-key.sopsFile)
          && server.sops.secrets.cache-signing-key.format == "yaml"
          && server.sops.secrets.cache-signing-key.restartUnits == [ "harmonia.service" ]
        ) "smortress cache-signing-key must come from secrets/smortress/cache.yaml as YAML and restart harmonia")
        (require (lib.any cacheRoute server.homelab.tailscaleServe.routes)
          "smortress must advertise svc:cache to the loopback Harmonia listener")
        (require (!laptop.services.harmonia.cache.enable) "smorespro must not run Harmonia")
        (require (!edge.services.harmonia.cache.enable) "smoresnet must not run Harmonia")
        (require (lib.elem cacheUrl laptop.nix.settings.substituters) "smorespro must use the cache substituter")
        (require (lib.elem cacheUrl edge.nix.settings.substituters) "smoresnet must use the cache substituter")
        (require (lib.elem publicKey laptop.nix.settings.trusted-public-keys) "smorespro must trust the cache signing key")
        (require (lib.elem publicKey edge.nix.settings.trusted-public-keys) "smoresnet must trust the cache signing key")
        (require (lib.any (n: lib.hasPrefix "nixos-system-smorespro" n) extraNames)
          "smortress must build the laptop system for cache fill")
        (require (lib.any (n: lib.hasPrefix "nixos-system-smoresnet" n) extraNames)
          "smortress must build the edge system for cache fill")
      ];
    in
    {
      checks.cache =
        if errors != [ ] then
          throw "cache check failed: ${lib.concatStringsSep "; " errors}"
        else
          pkgs.writeText "check-cache" "ok\n";
    };
}
