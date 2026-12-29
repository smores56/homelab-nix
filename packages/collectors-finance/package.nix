{
  lib,
  stdenvNoCC,
  makeWrapper,
  bash,
  coreutils,
  python3,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "collectors-finance";
  version = "1.0.0";

  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    install -Dm0755 ${./collectors-finance.sh} "$out/libexec/collectors-finance/collectors-finance.sh"
    makeWrapper ${bash}/bin/bash "$out/bin/collectors-finance" \
      --add-flags "$out/libexec/collectors-finance/collectors-finance.sh" \
      --prefix PATH : ${lib.makeBinPath [ python3 coreutils ]}
    runHook postInstall
  '';

  meta = {
    description = "Fetch SimpleFIN data and write JSON, CSV and hledger journal files";
    license = lib.licenses.mit;
    mainProgram = "collectors-finance";
    platforms = lib.platforms.linux;
  };
})
