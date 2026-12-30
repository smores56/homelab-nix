{ inputs, ... }:
let
  lib = inputs.nixpkgs.lib;
  hosts = [
    "smortress"
    "smorespro"
    "smoresnet"
  ];
  hostConfigs = lib.genAttrs hosts (
    host: inputs.self.nixosConfigurations.${host}.config
  );
  homeConfigs = inputs.self.homeConfigurations;
  commonSecret = ../secrets/common.yaml;
  smoresLoginKeys = hostConfigs.smoresnet.users.users.smores.openssh.authorizedKeys.keys;
  require = cond: message: if cond then [ ] else [ message ];
  hostErrors = lib.concatMap (
    host:
    let
      c = hostConfigs.${host};
      smores = c.users.users.smores;
      root = c.users.users.root;
      hashPath = "/run/secrets-for-users/smores-password-hash";
    in
    require (smores.hashedPasswordFile == hashPath) "${host}: smores must use the shared password hash"
    ++ require (root.hashedPasswordFile == hashPath) "${host}: root must share the smores password hash"
    ++ require (c.sops.secrets ? smores-password-hash) "${host}: missing smores-password-hash secret"
    ++ require (c.sops.secrets.smores-password-hash.neededForUsers or false)
      "${host}: smores-password-hash must be neededForUsers"
    ++ require (toString (c.sops.secrets.smores-password-hash.sopsFile or "") == toString commonSecret)
      "${host}: smores-password-hash must come from secrets/common.yaml"
    ++ require (c.services.openssh.settings.AllowUsers == [
      "smores"
      "root"
    ]) "${host}: standard SSH must allow smores and root"
    ++ require (c.services.openssh.settings.PasswordAuthentication == false)
      "${host}: SSH password authentication must stay off"
    ++ require (c.services.openssh.settings.PermitRootLogin == "prohibit-password")
      "${host}: root SSH must stay key-only"
    ++ require (smores.openssh.authorizedKeys.keys == smoresLoginKeys && smoresLoginKeys != [ ])
      "${host}: smores login keys must match the shared login key"
    ++ require (lib.elem "wheel" smores.extraGroups) "${host}: smores must be in wheel"
    ++ require (root.openssh.authorizedKeys.keys != [ ])
      "${host}: root needs an SSH key for break-glass/Warpgate"
  ) hosts;
  headlessErrors = lib.concatMap (
    host:
    require hostConfigs.${host}.users.users.smores.linger
      "${host}: smores must linger for the HM timer"
  ) [
    "smortress"
    "smoresnet"
  ];
  edgeErrors =
    let
      edge = hostConfigs.smoresnet;
    in
    require (!edge.homelab.base.ssh.allowAgentForwarding)
      "smoresnet: SSH agent forwarding must stay off"
    ++ require (!edge.homelab.base.sudo.useRssh) "smoresnet: sudo must not use rssh"
    ++ require edge.security.sudo.wheelNeedsPassword "smoresnet: sudo needs the smores password";
  serverErrors =
    let
      server = hostConfigs.smortress;
      extraPaths = map (d: d.outPath or "") server.system.extraDependencies;
      hasDep = pkg: lib.elem pkg.outPath extraPaths;
    in
    lib.optionals (homeConfigs ? smorespro) (
      require (hasDep homeConfigs.smorespro.activationPackage)
        "smortress: must build the smorespro Home Manager closure"
    )
    ++ lib.optionals (homeConfigs ? smoresnet) (
      require (hasDep homeConfigs.smoresnet.activationPackage)
        "smortress: must build the smoresnet Home Manager closure"
    )
    ++ require (
      server.homelab.base.sudo.authorizedKeys != [ ]
      && lib.all (key: lib.hasPrefix "sk-ssh-" key) server.homelab.base.sudo.authorizedKeys
    ) "smortress: sudo keys must be FIDO security keys";
  homeErrors =
    require (homeConfigs ? smoresnet) "missing homeConfigurations.smoresnet"
    ++ lib.optionals (homeConfigs ? smoresnet) (
      require (homeConfigs.smoresnet.config.home.username == "smores")
        "homeConfigurations.smoresnet must define the smores home"
      ++ require homeConfigs.smoresnet.config.services.home-manager.autoUpgrade.enable
        "homeConfigurations.smoresnet must enable autoUpgrade"
      ++ require (
        homeConfigs.smoresnet.config.services.home-manager.autoUpgrade.frequency == "*:0/15"
      ) "homeConfigurations.smoresnet autoUpgrade must keep the 15-minute timer"
    );
  policyErrors = hostErrors ++ headlessErrors ++ edgeErrors ++ serverErrors ++ homeErrors;
in
{
  perSystem = { pkgs, config, ... }: {
    checks =
      inputs.nixpkgs.lib.genAttrs
        [
          "smortress"
          "smorespro"
          "smoresnet"
          "comin-test"
        ]
        (host: inputs.self.nixosConfigurations.${host}.config.system.build.toplevel)
      // inputs.nixpkgs.lib.mapAttrs'
        (name: home: inputs.nixpkgs.lib.nameValuePair "home-${name}" home.activationPackage)
        inputs.self.homeConfigurations
      // {
        host-policy =
          if policyErrors != [ ] then
            throw "host-policy: ${lib.concatStringsSep "; " policyErrors}"
          else
            pkgs.writeText "check-host-policy" "ok\n";
        common-secret-policy = pkgs.runCommand "check-common-secret-policy" {
          nativeBuildInputs = [ pkgs.python3 ];
        } ''
          set -eu
          python3 - <<'PY'
          import pathlib
          import re

          common = pathlib.Path("${commonSecret}").read_text()
          config = pathlib.Path("${../.sops.yaml}").read_text()
          keys = [
              line.split(":", 1)[0]
              for line in common.splitlines()
              if re.match(r"^[A-Za-z0-9_-]+:", line)
          ]
          assert sorted(keys) == ["smores-password-hash", "sops"], keys
          anchors = {}
          for name in ("admin", "machine_smorespro", "machine_smoresnet", "machine_smortress", "yk1"):
              match = re.search(rf"&{name} (age1[a-z0-9]+)", config)
              assert match, f"missing anchor {name}"
              anchors[name] = match.group(1)
          recipients = re.findall(r"recipient: (age1[a-z0-9]+)", common)
          assert sorted(recipients) == sorted(anchors.values()), f"recipient mismatch: {len(recipients)} found"
          PY
          touch $out
        '';
      };
    # The whole gate as one output: iets nix build .#all-checks
    packages.all-checks = pkgs.linkFarm "all-checks" config.checks;
  };
}
