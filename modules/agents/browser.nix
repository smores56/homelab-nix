{ config, inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  commonModule = config.flake.modules.nixos.agent-common;

  # New headless Chromium ignores --remote-debugging-address and binds CDP to
  # loopback only. A local listener on cfg.port forwards to Chromium's loopback
  # port so the coding guest can reach CDP through the guest firewall.
  devtoolsPort = port: port + 1;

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
        --remote-debugging-address=127.0.0.1 \
        --remote-debugging-port=${toString (devtoolsPort cfg.port)} \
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
      proxyArgs = [
        "TCP-LISTEN:${toString cfg.port},bind=${cfg.listenAddress},reuseaddr,fork"
        "TCP:127.0.0.1:${toString (devtoolsPort cfg.port)}"
      ];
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
            CDP listen address exposed by browser-proxy. Chromium itself stays
            on loopback; a separate browser guest needs 0.0.0.0 here so the
            coding guest can reach CDP through the guest firewall.
          '';
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "Exposed CDP port (browser-proxy; Chromium listens on port + 1 on loopback).";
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

        systemd.services.browser-proxy = {
          description = "Expose loopback Chromium CDP on the guest CDP port";
          wants = [ "browser.service" ];
          after = [ "network.target" "browser.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${lib.getExe pkgs.socat} ${lib.escapeShellArgs proxyArgs}";
            DynamicUser = true;
            Restart = "on-failure";
            RestartSec = 5;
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
  proxyExec = browser.systemd.services."browser-proxy".serviceConfig.ExecStart;
in
{
  guests.agent-browser = {
    address = "10.0.0.23";
    port = 9222;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    hostModule = {
      homelab.guestNetwork.egress = [ "agent-browser" ];
    };
    module =
      { ... }:
      {
        imports = [ browserModule commonModule ];
      };
  };

  flake.modules.nixos.agent-browser = browserModule;

  perSystem = { pkgs, ... }:
    let
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      ifaceFor = name:
        (builtins.head inputs.self.nixosConfigurations.${name}.config.microvm.interfaces).id;
      addressFor = name:
        lib.head (
          lib.splitString "/" (
            builtins.head inputs.self.nixosConfigurations.${name}.config.systemd.network.networks."10-guest".address
          )
        );
      ok =
        lib.all (x: x) [
          browser.systemd.services.browser.enable
          browser.systemd.services.browser.serviceConfig.DynamicUser
          (browser.systemd.services.browser.serviceConfig.RuntimeDirectory == "browser")
          (browser.homelab.agents.browser.port == 9222)
          (browser.homelab.agents.browser.profileDir == "/run/browser/profile")
          (lib.elem 9222 browser.networking.firewall.allowedTCPPorts)
          (!lib.elem 9223 browser.networking.firewall.allowedTCPPorts)
          (lib.hasInfix "--headless=new" startText)
          (lib.hasInfix "--no-sandbox" startText)
          (lib.hasInfix "--remote-debugging-port=9223" startText)
          (!lib.hasInfix "--remote-debugging-port=9222" startText)
          (lib.hasInfix "--remote-debugging-address=127.0.0.1" startText)
          (!lib.hasInfix "--remote-debugging-address=0.0.0.0" startText)
          (lib.hasInfix "--user-data-dir=/run/browser/profile" startText)
          (!lib.hasInfix "podman" startText)
          (!lib.hasInfix "docker" startText)
          (builtins.hasAttr "browser-proxy" browser.systemd.services)
          (lib.hasInfix "TCP-LISTEN:9222,bind=0.0.0.0,reuseaddr,fork" proxyExec)
          (lib.hasInfix "TCP:127.0.0.1:9223" proxyExec)
          (lib.elem "agent-browser" hostCfg.homelab.guestNetwork.egress)
          (lib.hasInfix
            ''iifname "${ifaceFor "agent-browser"}" ip saddr ${addressFor "agent-browser"} ip daddr != 10.0.0.0/24 accept''
            hostCfg.networking.firewall.extraForwardRules)
        ];
    in
    {
      checks.agents-browser = pkgs.writeText "check-agents-browser" (
        if ok then "ok\n" else throw "agents-browser check failed"
      );
    };
}
