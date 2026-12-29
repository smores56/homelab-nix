{ lib, python3 }:
python3.pkgs.buildPythonApplication {
  pname = "recovery-reader";
  version = "0.1.0";
  format = "pyproject";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./pyproject.toml
      ./src
      ./tests
    ];
  };

  nativeBuildInputs = [ python3.pkgs.setuptools ];

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    PYTHONPATH=src python -m unittest discover -s tests -v
    runHook postCheck
  '';

  pythonImportsCheck = [ "homelab.recovery" ];

  meta = {
    description = "Offline backup reader serving verified restic snapshots on the edge";
    license = lib.licenses.mit;
    mainProgram = "recovery-reader";
  };
}
