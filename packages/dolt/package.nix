{
  lib,
  stdenvNoCC,
  fetchurl,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "dolt";
  version = "2.6.0";

  src = fetchurl {
    url = "https://github.com/dolthub/dolt/releases/download/v${finalAttrs.version}/dolt-linux-amd64.tar.gz";
    hash = "sha256-qNTC4ulLhf01ksuAdIBE+EbM/QPSWlNu0fdUuvfaZAE=";
  };

  dontUnpack = true;
  dontBuild = true;
  dontStrip = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    tar -xzf "$src"
    install -Dm0755 dolt-linux-amd64/bin/dolt "$out/bin/dolt"
    install -Dm0644 dolt-linux-amd64/LICENSES "$out/share/dolt/LICENSES"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    HOME="$TMPDIR" "$out/bin/dolt" config --global --add versioncheck.disabled true
    HOME="$TMPDIR" "$out/bin/dolt" version | grep -Fq "dolt version ${finalAttrs.version}"
    runHook postInstallCheck
  '';

  meta = {
    description = "Version-controlled SQL database";
    homepage = "https://github.com/dolthub/dolt";
    license = lib.licenses.asl20;
    mainProgram = "dolt";
    platforms = [ "x86_64-linux" ];
  };
})
