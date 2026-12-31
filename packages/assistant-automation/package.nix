{
  lib,
  stdenvNoCC,
  makeWrapper,
  python3,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "assistant-automation";
  version = "1.0.0";

  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    install -Dm0644 ${./assistant-automation.py} "$out/libexec/assistant-automation/assistant-automation.py"
    makeWrapper ${python3}/bin/python3 "$out/bin/assistant-automation" \
      --add-flags "$out/libexec/assistant-automation/assistant-automation.py"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${python3}/bin/python3 -c "import ast, pathlib; ast.parse(pathlib.Path('$out/libexec/assistant-automation/assistant-automation.py').read_text())"
    test -x "$out/bin/assistant-automation"
    ASSISTANT_AUTOMATION_PY="$out/libexec/assistant-automation/assistant-automation.py" \
      ${python3}/bin/python3 ${./test_assistant_automation.py}
    runHook postInstallCheck
  '';

  meta = {
    description = "Reconcile the weekly personal-assistant briefing in the OpenCode server";
    license = lib.licenses.mit;
    mainProgram = "assistant-automation";
    platforms = lib.platforms.linux;
  };
})
