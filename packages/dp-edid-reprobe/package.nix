{
  lib,
  stdenvNoCC,
  python3,
}:

stdenvNoCC.mkDerivation {
  pname = "dp-edid-reprobe";
  version = "1.0.0";

  src = ./dp_edid_reprobe.py;
  passthru.testSource = ./test_dp_edid_reprobe.py;

  dontUnpack = true;
  nativeBuildInputs = [ python3 ];

  buildPhase = ''
    cp ${./dp_edid_reprobe.py} dp_edid_reprobe.py
    cp ${./test_dp_edid_reprobe.py} test_dp_edid_reprobe.py
    python3 -m unittest -v test_dp_edid_reprobe
  '';

  installPhase = ''
    install -Dm755 dp_edid_reprobe.py $out/bin/dp-edid-reprobe
    patchShebangs $out/bin/dp-edid-reprobe
  '';

  meta = {
    description = "Re-probe DisplayPort connectors whose EDID did not read at boot";
    license = lib.licenses.mit;
    mainProgram = "dp-edid-reprobe";
    platforms = lib.platforms.linux;
  };
}
