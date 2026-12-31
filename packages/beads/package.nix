{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "beads";
  version = "1.5.1";

  src = fetchurl {
    url = "https://github.com/gastownhall/beads/releases/download/v${finalAttrs.version}/beads_${finalAttrs.version}_linux_amd64.tar.gz";
    hash = "sha256-yVWHQc9JoY0z04bC/hFkqZZ1bS6NOksp9J3hTbG6dNs=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];

  dontUnpack = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    tar -xzf "$src"
    install -Dm0755 bd "$out/bin/bd"
    install -Dm0644 LICENSE "$out/share/beads/LICENSE"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    HOME="$TMPDIR" "$out/bin/bd" version | grep -Fq "${finalAttrs.version}"
    runHook postInstallCheck
  '';

  meta = {
    description = "Distributed graph issue tracker for AI agents";
    homepage = "https://github.com/gastownhall/beads";
    license = lib.licenses.mit;
    mainProgram = "bd";
    platforms = [ "x86_64-linux" ];
  };
})
