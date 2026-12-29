{ lib, python3Packages }:

python3Packages.buildPythonApplication {
  pname = "root-access";
  version = "0.1.0";
  pyproject = true;

  # Keep the check derivation sensitive only to the package's own inputs.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./pyproject.toml
      ./homelab_access
      ./tests
      ./assets
    ];
  };

  build-system = [ python3Packages.setuptools ];

  nativeCheckInputs = [ python3Packages.pytestCheckHook ];
  preCheck = ''
    export PYTHONPATH="$PWD''${PYTHONPATH:+:$PYTHONPATH}"
  '';
  enabledTestPaths = [ "tests" ];
  # The Unix-socket test binds a path under pytest's tmp_path; keep it short.
  pytestFlags = [ "--basetemp=/tmp/root-access-pytest" ];

  pythonImportsCheck = [
    "homelab_access.root_access"
    "homelab_access.warpgate_access"
  ];

  postInstall = ''
    install -d -m 0755 "$out/share/root-access/assets"
    cp -R assets/. "$out/share/root-access/assets/"
    chmod -R u=rwX,go=rX "$out/share/root-access/assets"
  '';

  meta = {
    description = "Owner agent-access page, root broker and Warpgate access CLI";
    mainProgram = "root-access-web";
    platforms = lib.platforms.linux;
  };
}
