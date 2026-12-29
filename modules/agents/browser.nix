{ inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  browserStartText =
    cfg: package:
    ''
      set -euo pipefail
      umask 077
      install -d -m 0700 ${lib.escapeShellArg cfg.profileDir}
      exec ${lib.getExe package} \
        --headless=new \
        --no-sandbox \
        --disable-gpu \
        --disable-dev-shm-usage \
        --no-first-run \
        --no-default-browser-check \
        --user-data-dir=${lib.escapeShellArg cfg.profileDir} \
        --remote-debugging-address=${lib.escapeShellArg cfg.listenAddress} \
        --remote-debugging-port=${toString cfg.port} \
        ${lib.concatStringsSep " " (map lib.escapeShellArg cfg.extraFlags)} \
        about:blank
    '';

  browserModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.browser;
      browserStart = pkgs.writeShellApplication {
        name = "browser-start";
        runtimeInputs = [ pkgs.coreutils ];
        text = browserStartText cfg cfg.package;
      };
    in
    {
      options.homelab.agents.browser = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the headless Chromium CDP service.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.chromium;
          description = "Stock Chromium package.";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = ''
            CDP listen address. A separate browser guest needs 0.0.0.0 so the
            coding guest can reach it; the guest firewall only opens port.
          '';
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "Headless Chromium remote debugging port.";
        };

        profileDir = lib.mkOption {
          type = lib.types.str;
          default = "/run/browser/profile";
          description = ''
            Ephemeral Chromium profile and cache directory. Keep it under /run
            (tmpfs) so a restart starts clean with no saved logins.
          '';
        };

        extraFlags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Additional Chromium flags.";
        };
      };

      config = lib.mkIf cfg.enable {
        networking.firewall.allowedTCPPorts = [ cfg.port ];

        systemd.services.browser = {
          description = "Headless Chromium CDP for agent browsing";
          after = [ "network.target" ];
          wantedBy = [ "multi-user.target" ];
          environment = {
            HOME = "/run/browser";
            XDG_CONFIG_HOME = "/run/browser/config";
            XDG_CACHE_HOME = "/run/browser/cache";
          };
          serviceConfig = {
            ExecStart = "${browserStart}/bin/browser-start";
            DynamicUser = true;
            RuntimeDirectory = "browser";
            RuntimeDirectoryMode = "0700";
            Restart = "on-failure";
            RestartSec = 5;
            TimeoutStartSec = 600;
            SuccessExitStatus = [ 143 ];
            UMask = "0077";
            LimitNOFILE = 65536;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            LockPersonality = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
              "AF_NETLINK"
            ];
            SystemCallArchitectures = "native";
          };
        };
      };
    };

  testSystem = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      browserModule
      {
        system.stateVersion = "26.05";
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        boot.loader.grub.enable = false;
      }
    ];
  };

  browser = testSystem.config;
  startText = browserStartText browser.homelab.agents.browser browser.homelab.agents.browser.package;
in
{
  flake.modules.nixos.agent-browser = browserModule;

  perSystem = { pkgs, ... }:
    let
      ok =
        lib.all (x: x) [
          browser.systemd.services.browser.enable
          browser.systemd.services.browser.serviceConfig.DynamicUser
          (browser.systemd.services.browser.serviceConfig.RuntimeDirectory == "browser")
          (browser.homelab.agents.browser.port == 9222)
          (browser.homelab.agents.browser.profileDir == "/run/browser/profile")
          (lib.elem 9222 browser.networking.firewall.allowedTCPPorts)
          (lib.hasInfix "--headless=new" startText)
          (lib.hasInfix "--no-sandbox" startText)
          (lib.hasInfix "--remote-debugging-port=9222" startText)
          (lib.hasInfix "--remote-debugging-address=0.0.0.0" startText)
          (lib.hasInfix "--user-data-dir=/run/browser/profile" startText)
          (!lib.hasInfix "podman" startText)
          (!lib.hasInfix "docker" startText)
        ];
    in
    {
      checks.agents-browser = pkgs.writeText "check-agents-browser" (
        if ok then "ok\n" else throw "agents-browser check failed"
      );
    };
}
