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
  featureSecretSpecs = {
    smortress = [
      {
        name = "deploy-notify";
        sopsFile = "secrets/smortress/deploy.yaml";
        restartUnits = [ ];
      }
      {
        name = "beads-auth-token";
        sopsFile = "secrets/smortress/sdlc.yaml";
        restartUnits = [ ];
      }
      {
        name = "cache-signing-key";
        sopsFile = "secrets/smortress/cache.yaml";
        restartUnits = [ "harmonia.service" ];
      }
      {
        name = "host-jobs-github-token";
        sopsFile = "secrets/smortress/github-capture.yaml";
        restartUnits = [ "github-capture.service" ];
      }
      {
        name = "restic-password";
        sopsFile = "secrets/smortress/backups.yaml";
        restartUnits = [ ];
      }
      {
        name = "restic-r2-environment";
        sopsFile = "secrets/smortress/backups.yaml";
        restartUnits = [ ];
      }
    ];
    smorespro = [
      {
        name = "deploy-notify";
        sopsFile = "secrets/smorespro/deploy.yaml";
        restartUnits = [ ];
      }
      {
        name = "beads-auth-token";
        sopsFile = "secrets/smorespro/sdlc.yaml";
        restartUnits = [ ];
      }
    ];
    smoresnet = [
      {
        name = "deploy-notify";
        sopsFile = "secrets/smoresnet/deploy.yaml";
        restartUnits = [ ];
      }
      {
        name = "beads-auth-token";
        sopsFile = "secrets/smoresnet/sdlc.yaml";
        restartUnits = [ ];
      }
      {
        name = "recovery-family-password-hash";
        sopsFile = "secrets/smoresnet/recovery.yaml";
        restartUnits = [ "recovery-reader.service" ];
      }
      {
        name = "recovery-restic-password";
        sopsFile = "secrets/smoresnet/recovery.yaml";
        restartUnits = [ "recovery-reader.service" ];
      }
      {
        name = "recovery-r2-access-key-id";
        sopsFile = "secrets/smoresnet/recovery.yaml";
        restartUnits = [ "recovery-reader.service" ];
      }
      {
        name = "recovery-r2-secret-access-key";
        sopsFile = "secrets/smoresnet/recovery.yaml";
        restartUnits = [ "recovery-reader.service" ];
      }
    ];
  };
  featureSecretErrors = lib.concatMap (
    host:
    let
      c = hostConfigs.${host};
    in
    lib.concatMap (
      spec:
      let
        secret = c.sops.secrets.${spec.name} or null;
      in
      if secret == null then
        [ "${host}: missing ${spec.name} SOPS secret" ]
      else
        require (lib.hasSuffix spec.sopsFile (toString (secret.sopsFile or "")))
          "${host}: ${spec.name} sopsFile must end with ${spec.sopsFile}"
        ++ require (secret.format == "yaml") "${host}: ${spec.name} format must be yaml"
        ++ require (secret.key == spec.name) "${host}: ${spec.name} must read the ${spec.name} key"
        ++ require (secret.restartUnits == spec.restartUnits)
          "${host}: ${spec.name} restartUnits must be ${builtins.toJSON spec.restartUnits}"
    ) featureSecretSpecs.${host}
  ) (builtins.attrNames featureSecretSpecs);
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
        feature-host-secrets =
          if featureSecretErrors != [ ] then
            throw "feature-host-secrets: ${lib.concatStringsSep "; " featureSecretErrors}"
          else
            pkgs.writeText "check-feature-host-secrets" "ok\n";
        agent-skills = pkgs.runCommand "check-agent-skills" {
          nativeBuildInputs = [ pkgs.python3 ];
        } ''
          set -eu
          python3 - <<'PY'
          import os
          import unittest

          SKILLS_DIR = "${./agents/files/skills}"

          REQUIRED_SKILLS = {
              "research",
              "design-brainstorm",
              "grill-me",
              "review",
              "test-driven-development",
              "resolve-pr",
              "sdlc",
          }

          REQUIRED_KEYS = ("name", "description")


          def skill_paths():
              if not os.path.isdir(SKILLS_DIR):
                  return []
              return sorted(
                  os.path.join(SKILLS_DIR, name, "SKILL.md")
                  for name in os.listdir(SKILLS_DIR)
                  if os.path.isfile(os.path.join(SKILLS_DIR, name, "SKILL.md"))
              )


          def split_frontmatter(text):
              """Return (keys, body) for a leading `---` block, or (None, text)."""
              lines = text.splitlines()
              if not lines or lines[0].strip() != "---":
                  return None, text
              for index, line in enumerate(lines[1:], start=1):
                  if line.strip() == "---":
                      return lines[1:index], "\n".join(lines[index + 1 :])
              return None, text


          def frontmatter_keys(lines):
              """Top-level `key: value` pairs; indented and nested lines are ignored."""
              keys = {}
              for line in lines:
                  if not line or line[0].isspace() or ":" not in line:
                      continue
                  key, value = line.split(":", 1)
                  keys[key.strip()] = value.strip()
              return keys


          class SkillFrontmatterTest(unittest.TestCase):
              def test_skills_directory_exists(self):
                  self.assertTrue(os.path.isdir(SKILLS_DIR), "skills/ is missing")

              def test_required_skills_are_present(self):
                  present = {os.path.basename(os.path.dirname(path)) for path in skill_paths()}
                  self.assertEqual(REQUIRED_SKILLS - present, set(), "missing SKILL.md files")

              def test_every_skill_has_frontmatter_and_body(self):
                  paths = skill_paths()
                  self.assertTrue(paths, "no skills/*/SKILL.md found")
                  for path in paths:
                      name = os.path.basename(os.path.dirname(path))
                      with self.subTest(skill=name):
                          with open(path, encoding="utf-8") as handle:
                              text = handle.read()
                          lines, body = split_frontmatter(text)
                          self.assertIsNotNone(lines, f"{path}: no `---` delimited frontmatter block")
                          keys = frontmatter_keys(lines)
                          for key in REQUIRED_KEYS:
                              self.assertIn(key, keys, f"{path}: frontmatter lacks {key!r}")
                              self.assertTrue(keys[key], f"{path}: frontmatter {key!r} is empty")
                          self.assertEqual(
                              keys["name"],
                              name,
                              f"{path}: frontmatter name must match the directory",
                          )
                          self.assertFalse(
                              any("\n" in value for value in keys.values()),
                              f"{path}: frontmatter values must be single lines",
                          )
                          body_lines = [line for line in body.splitlines() if line.strip()]
                          self.assertTrue(body_lines, f"{path}: body is empty")
                          self.assertTrue(
                              body_lines[0].startswith("# "),
                              f"{path}: body must open with a markdown heading",
                          )


          suite = unittest.defaultTestLoader.loadTestsFromTestCase(SkillFrontmatterTest)
          result = unittest.TextTestRunner(verbosity=2).run(suite)
          raise SystemExit(0 if result.wasSuccessful() else 1)
          PY
          touch $out
        '';
      };
    # The whole gate as one output: iets nix build .#all-checks
    packages.all-checks = pkgs.linkFarm "all-checks" config.checks;
  };
}
