{ lib, python3Packages, git }:

python3Packages.buildPythonApplication {
  pname = "homelab-sdlc";
  version = "0.0.1";
  pyproject = true;

  # Keep the check derivation sensitive only to the package's own inputs.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./pyproject.toml
      ./src
      ./tests
      ./state
    ];
  };

  build-system = [ python3Packages.setuptools ];

  nativeCheckInputs = [ git ];

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    PYTHONPATH=src python -m unittest discover -s tests -v
    runHook postCheck
  '';

  pythonImportsCheck = [
    "homelab.sdlc.sdlc_check"
    "homelab.sdlc.sdlc_commands"
  ];

  meta = {
    description = "Stdlib-only SDLC state ledger CLI and checker";
    mainProgram = "sdlc";
    platforms = lib.platforms.linux;
  };
}
