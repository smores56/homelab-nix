{ inputs, ... }:
let
  mkZjstatus = pkgs:
    # Upstream calls craneLib.path on its own flake source, which Nix 2.20
    # rejects in pure evaluation; give the same source tree and vendor the
    # lockfile directly.
    inputs.zjstatus.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (_: {
      src = inputs.zjstatus;
      cargoArtifacts = null;
      cargoVendorDir = pkgs.rustPlatform.importCargoLock {
        lockFile = "${inputs.zjstatus}/Cargo.lock";
      };
    });
in
{
  flake.modules.homeManager.terminal =
    { config, lib, pkgs, ... }:
    let
      zjstatus = mkZjstatus pkgs;
      zellijTerminal = pkgs.writeShellApplication {
        name = "zellij-terminal";
        runtimeInputs = [
          pkgs.zellij
          pkgs.jq
          pkgs.gawk
        ];
        text = ''
          name=''${1:?usage: zellij-terminal <session> [args...]}
          shift

          zellij=''${ZELLIJ_BIN:-$(command -v zellij)}
          if [ ! -x "$zellij" ]; then
            printf 'zellij-terminal: zellij not found\n' >&2
            exit 127
          fi

          # Umbriel ignores a raise request from a window without a fresh
          # xdg-activation token, so focus through the compositor first.
          focus_session_window() {
            [ "''${XDG_CURRENT_DESKTOP:-}" = umbriel ] || return 0
            command -v umbriel >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
            window=$(umbriel windows --json 2>/dev/null |
              jq -r --arg name "$name" '
                [ .[] | select(.app_id == "dev.zellij.Zellij")
                      | select(.title | startswith(".zj-panel") | not) ]
                | (map(select(.title == $name)) + .)
                | (.[0].id // empty)' 2>/dev/null) || return 0
            [ -n "$window" ] || return 0
            umbriel msg window-focus "$window" >/dev/null 2>&1 || true
          }

          cd "$HOME"
          focus_session_window

          if "$zellij" list-sessions --no-formatting 2>/dev/null |
            awk -v name="$name" 'index($0, name " ") == 1 && index($0, "(EXITED") == 0 { found = 1 }
              END { exit !found }'; then
            exec "$zellij" terminal "$name" "$@"
          fi
          exec "$zellij" terminal -c "$name" "$@"
        '';
      };

      zjstatusPermissions = pkgs.writeShellApplication {
        name = "zjstatus-permissions";
        runtimeInputs = [ pkgs.coreutils pkgs.gawk ];
        text = builtins.readFile ./files/zjstatus-permissions.sh;
      };
    in
    {
      fonts.fontconfig.enable = true;
      home.packages = with pkgs; [
        nerd-fonts.caskaydia-cove
        noto-fonts-color-emoji
      ];

      programs.zellij = {
        enable = true;
        layouts.minimal = ./files/zellij/minimal.kdl;
        # config.kdl is a symlink owned by the theme script; leaving settings
        # and extraConfig empty keeps this module from managing that path.
      };

      # The layout resolves file:zjstatus from the Zellij data plugin directory.
      xdg.dataFile."zellij/plugins/zjstatus.wasm".source = "${zjstatus}/bin/zjstatus.wasm";

      programs.ghostty = {
        enable = true;
        package = lib.mkDefault null;
        systemd.enable = lib.mkDefault false;
        settings = {
          font-family = [
            "CaskaydiaCove Nerd Font Mono"
            "CaskaydiaCove NFM"
          ];
          font-style = "SemiBold";
          font-size = 12;
          background-opacity = 0.9;
          config-file = "theme";
        };
      };

      home.file.".local/bin/zellij-terminal".source = "${zellijTerminal}/bin/zellij-terminal";
      home.file.".local/bin/zellij-terminal".executable = true;
      home.file.".local/bin/caffeine-status".source = ./files/tools/caffeine-status;
      home.file.".local/bin/caffeine-status".executable = true;

      home.activation.zjstatusPermissions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${zjstatusPermissions}/bin/zjstatus-permissions
      '';
    };

  perSystem = { pkgs, ... }: {
    packages.zjstatus = mkZjstatus pkgs;
    checks.zjstatus-plugin = pkgs.runCommand "check-zjstatus-plugin" { } ''
      test -s ${mkZjstatus pkgs}/bin/zjstatus.wasm
      touch $out
    '';
  };
}
