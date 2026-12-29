{
  lib,
  stdenvNoCC,
  fetchurl,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "agentgateway";
  version = "1.8.1";

  src = fetchurl {
    url = "https://github.com/agentgateway/agentgateway/releases/download/v${finalAttrs.version}/agentgateway-linux-amd64";
    hash = "sha256-ae0RnXlLdy6uq4TnOEBDqFV8OzNsehmIKErWglSbsZE=";
  };

  dontUnpack = true;
  dontStrip = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm0755 "$src" "$out/bin/agentgateway"
    runHook postInstall
  '';

  meta = {
    description = "Agentic proxy for MCP servers and LLM traffic (MCP broker and egress proxy)";
    homepage = "https://github.com/agentgateway/agentgateway";
    license = lib.licenses.asl20;
    mainProgram = "agentgateway";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
