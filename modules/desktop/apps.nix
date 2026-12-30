{ inputs, ... }:
{
  flake.modules.nixos.desktop-apps =
    { config, lib, pkgs, ... }:
    let
      stremio = pkgs.stremio-service;
      zenAvailable = inputs ? zen-browser;
      zenPolicies = {
        ExtensionSettings."{d634138d-c276-4fc8-924b-40a0ea21d284}" = {
          installation_mode = "force_installed";
          install_url = "https://addons.mozilla.org/firefox/downloads/latest/1password-x-password-manager/latest.xpi";
        };
        # Keep the Zen policy that routes certificate verification through the
        # system trust store.
        SecurityDevices."System Trust" = "${pkgs.p11-kit}/lib/pkcs11/p11-kit-trust.so";
      };
      zenPolicyFile = pkgs.writeText "zen-policies.json" (
        builtins.toJSON { policies = zenPolicies; }
      );
      # The Zen package passes extraPolicies to the inner build, but the outer
      # Firefox wrapper rewrites distribution/policies.json with its own empty
      # default. Install our merged policy file in the final package again.
      zenPackage =
        (inputs.zen-browser.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
          extraPolicies = zenPolicies;
        }).overrideAttrs (old: {
          buildCommand = (old.buildCommand or "") + ''
            for dir in "$out"/lib/zen-bin-*; do
              mkdir -p "$dir/distribution"
              rm -f "$dir/distribution/policies.json"
              ln -s ${zenPolicyFile} "$dir/distribution/policies.json"
            done
          '';
        });
      onepasswordMcpWrapper = "/run/wrappers/bin/1password-mcp";
      onepasswordMcpAlias = pkgs.runCommand "onepassword-mcp-alias" { } ''
        mkdir -p $out/bin
        ln -s ${onepasswordMcpWrapper} $out/bin/1password-mcp
        ln -s ${onepasswordMcpWrapper} $out/bin/onepassword-mcp
      '';
      # Cargo/Rust tooling may write under $HOME/.cargo. Nix sets HOME to
      # /homeless-shelter, which on unsandboxed builds creates a real directory
      # that makes the next derivation fail Nix's purity check.
      opencodeDesktop = pkgs.opencode-desktop.overrideAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
          pkgs.writableTmpDirAsHomeHook
        ];
        # Restore menu entries for server-side Archive, which upstream replaced
        # with client-local Hide in v2.6.4 (opencode#73157).
        patches = (old.patches or [ ]) ++ [ ./files/opencode/archive-menu.patch ];
      });
    in
    {
      # NixOS hosts do not enable unfree globally; allow only the personal
      # desktop packages and Stremio's server payload.
      nixpkgs.config.allowUnfreePredicate = pkg:
        builtins.elem (lib.getName pkg) [
          "1password"
          "1password-cli"
          "discord"
          "discord-unwrapped"
          "fastmail-desktop"
          "obsidian"
          "steam"
          "steam-original"
          "steam-unwrapped"
          "stremio-server"
          "stremio-service"
        ]
        || builtins.any (license: license == lib.licenses.unfreeRedistributableFirmware)
          (lib.toList (pkg.meta.license or [ ]));

      # OpenCode Desktop downloads optional Chromium/Office engines at runtime;
      # the package's nix-ld libraries let those FHS binaries start on NixOS.
      programs.nix-ld.enable = true;
      programs.nix-ld.libraries = opencodeDesktop.passthru.nixLdLibraries;

      programs._1password.enable = true;
      programs._1password-gui = {
        enable = true;
        polkitPolicyOwners = [ "smores" ];
        customAllowedBrowsers = [
          "zen"
          "zen-bin"
          "zen-beta"
        ];
      };

      # The Linux app's IPC helpers reject a system group; keep the old
      # normal-group GIDs and give the MCP helper the same setgid bridge the
      # stock module creates for BrowserSupport.
      users.groups.onepassword.gid = lib.mkForce 1500;
      users.groups.onepassword-mcp.gid = 1501;
      security.wrappers."1password-mcp" = {
        source = "${config.programs._1password-gui.package}/share/1password/1password-mcp";
        owner = "root";
        group = "onepassword-mcp";
        setuid = false;
        setgid = true;
      };

      programs.steam = {
        enable = true;
        remotePlay.openFirewall = false;
        dedicatedServer.openFirewall = false;
        localNetworkGameTransfers.openFirewall = false;
      };

      environment.systemPackages = [
        pkgs.discord
        pkgs.evince
        pkgs.fastmail-desktop
        pkgs.gimp
        pkgs.krita
        pkgs.musescore
        pkgs.obsidian
        opencodeDesktop
        pkgs.transmission_4-gtk
        pkgs.vlc
        onepasswordMcpAlias
      ] ++ lib.optional zenAvailable zenPackage;

      # Stremio streaming companion for web.stremio.com. Nixpkgs packages the
      # Rust wrapper, node runtime, ffmpeg and server.js together; run server.js
      # directly as the headless service and keep state directly in /var/lib/state.
      systemd.services.stremio = {
        description = "Stremio streaming server (companion for web.strem.io)";
        documentation = [ "https://www.stremio.com/download-service" ];
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        unitConfig.RequiresMountsFor = [ "/var/lib/state/stremio" ];
        # server.js probes child processes with ps, which systemd's default
        # service PATH does not include.
        path = [ pkgs.procps ];
        environment = {
          CASTING_DISABLED = "1";
          APP_PATH = "/var/lib/state/stremio";
          HOME = "/var/lib/state/stremio";
          FFMPEG_BIN = "${stremio}/share/stremio-service/ffmpeg";
          FFPROBE_BIN = "${stremio}/share/stremio-service/ffprobe";
        };
        serviceConfig = {
          Type = "simple";
          ExecStart = "${stremio}/share/stremio-service/stremio-runtime ${stremio}/share/stremio-service/server.js";
          Restart = "always";
          RestartSec = 5;
          TimeoutStartSec = 120;

          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          ReadWritePaths = [ "/var/lib/state/stremio" ];
          PrivateDevices = false;
          DevicePolicy = "closed";
          # /dev/dri is a directory, not a device node; allow the DRM device
          # group so hardware transcoding can open card/render nodes.
          DeviceAllow = [ "char-drm rw" ];
        };
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/state/stremio 0750 1000 1000 -"
      ];

      # server.js binds 11470/12470 on all interfaces; the old container
      # published them on loopback only. Drop non-loopback input to those ports.
      networking.firewall.extraInputRules = ''
        iifname != "lo" tcp dport { 11470, 12470 } drop
      '';
    };
}
