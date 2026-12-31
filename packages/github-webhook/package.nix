{
  lib,
  stdenvNoCC,
  makeWrapper,
  python3,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "github-webhook";
  version = "1.0.0";

  dontUnpack = true;

  nativeBuildInputs = [
    makeWrapper
    python3
  ];

  buildPhase = ''
    runHook preBuild
    cp ${./test_github_webhook.py} test_github_webhook.py
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/bin" "$out/libexec/github-webhook"
    install -Dm0644 ${./github_webhook.py} "$out/libexec/github-webhook/github_webhook.py"
    makeWrapper ${python3}/bin/python3 "$out/bin/github-webhook" \
      --add-flags "$out/libexec/github-webhook/github_webhook.py" \
      --set PYTHONUNBUFFERED 1
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    GITHUB_WEBHOOK_PY="$out/libexec/github-webhook/github_webhook.py" \
      ${python3}/bin/python3 -m unittest -v test_github_webhook
    runHook postInstallCheck
  '';

  meta = {
    description = "GitHub push webhook receiver with HMAC validation and atomic trigger spool";
    license = lib.licenses.mit;
    mainProgram = "github-webhook";
    platforms = lib.platforms.linux;
  };
})
