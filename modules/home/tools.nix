{ inputs, ... }:
let
  mkSdlc = pkgs: pkgs.callPackage ../../packages/sdlc/package.nix { };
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
    };

  perSystem = { pkgs, ... }: {
    packages.sdlc = mkSdlc pkgs;
    checks.sdlc = mkSdlc pkgs;
  };
}

