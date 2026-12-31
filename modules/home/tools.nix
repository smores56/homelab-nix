{ inputs, ... }:
let
  mkSdlc = pkgs: pkgs.callPackage ../../packages/sdlc/package.nix { };
  mkBeads = pkgs: pkgs.callPackage ../../packages/beads/package.nix { };
  mkDfdu = pkgs: inputs.dfdu.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  flake.modules.homeManager.tools =
    { config, lib, pkgs, ... }:
    let
      # The script uses bash-only variables ($EUID); NixOS only guarantees
      # /bin/sh, so give it the store bash interpreter.
      sopsAgeKey = pkgs.writeShellScript "sops-age-key"
        (builtins.readFile ./files/tools/sops-age-key);
      beads = mkBeads pkgs;
      beadsHost = "sdlc.stonecat-jazz.ts.net";
      beadsEndpoint = "https://${beadsHost}";
      beadsConfigHome = "${config.xdg.configHome}/beads/estate";
      beadsDir = "${beadsConfigHome}/.beads";
      beadsTokenFile = "/run/secrets/beads-auth-token";
      beadsTokenCommand = pkgs.writeShellApplication {
        name = "beads-http-token";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          set -eu
          token_file=${lib.escapeShellArg beadsTokenFile}
          if [ ! -r "$token_file" ]; then
            printf 'beads-http-token: %s is missing or unreadable\n' "$token_file" >&2
            exit 1
          fi
          cat "$token_file"
        '';
      };
    in
    {
      programs = {
        ripgrep.enable = true;
        fd.enable = true;
        bat.enable = true;
        eza.enable = true;
        fzf.enable = true;
        jq.enable = true;
        uv.enable = true;
        btop.enable = true;
      };

      home.packages = [
        (mkSdlc pkgs)
        beads
      ] ++ (with pkgs; [
        python315
        yq-go
        (mkDfdu pkgs)
        shellcheck
        shfmt
        actionlint
        pfetch-rs
        tuxedo
        wl-clipboard-rs
        sops
        age
        age-plugin-fido2-hmac
        cbonsai
        _1password-cli
      ]);

      home.file.".local/bin/sops-age-key" = {
        source = sopsAgeKey;
        executable = true;
      };

      home.sessionVariables = {
        BEADS_DIR = beadsDir;
        BEADS_HTTP_TOKEN_COMMAND = "${beadsHost}=${beadsTokenCommand}/bin/beads-http-token";
      };

      xdg.configFile."beads/estate/.beads/metadata.json".text = ''
        {
          "database": "beads.db",
          "backend": "http"
        }
      '';
      xdg.configFile."beads/estate/.beads/http_target.json".text = ''
        {
          "url": "${beadsEndpoint}",
          "api": "v0",
          "protocol_preference": "auto"
        }
      '';

      home.activation.beadsWorkspacePermissions = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run chmod 0700 ${lib.escapeShellArg beadsConfigHome} ${lib.escapeShellArg beadsDir}
      '';
    };

  perSystem = { pkgs, ... }: {
    packages.sdlc = mkSdlc pkgs;
    checks.sdlc = mkSdlc pkgs;
  };
}
