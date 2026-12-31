{
  lib,
  stdenvNoCC,
  cacert,
  git,
  makeWrapper,
  python3,
}:

let
  runtimePath = lib.makeBinPath [
    python3
    git
  ];
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "github-mirror-sync";
  version = "1.0.0";

  dontUnpack = true;

  nativeBuildInputs = [
    makeWrapper
    python3
    git
  ];

  buildPhase = ''
    runHook preBuild
    cp ${./test_github_mirror_sync.py} test_github_mirror_sync.py
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/bin" "$out/libexec/github-mirror-sync/shim"
    install -Dm0644 ${./github_mirror_sync.py} "$out/libexec/github-mirror-sync/github_mirror_sync.py"
    # Reuse github-capture's credential-isolating git/askpass helpers so the
    # token stays in the systemd credential and out of argv, config and logs.
    install -Dm0644 ${../github-capture/github_capture.py} "$out/libexec/github-mirror-sync/github_capture.py"
    install -Dm0755 ${../github-capture/shim-git} "$out/libexec/github-mirror-sync/shim/git"
    substituteInPlace "$out/libexec/github-mirror-sync/shim/git" \
      --replace '@python@' ${python3}/bin/python3 \
      --replace '@helper@' "$out/libexec/github-mirror-sync/github_capture.py"
    install -Dm0755 ${../github-capture/shim-askpass} "$out/libexec/github-mirror-sync/shim/askpass"
    substituteInPlace "$out/libexec/github-mirror-sync/shim/askpass" \
      --replace '@python@' ${python3}/bin/python3 \
      --replace '@helper@' "$out/libexec/github-mirror-sync/github_capture.py"

    makeWrapper ${python3}/bin/python3 "$out/bin/github-mirror-sync" \
      --add-flags "$out/libexec/github-mirror-sync/github_mirror_sync.py" \
      --prefix PATH : "$out/libexec/github-mirror-sync/shim:${runtimePath}" \
      --set GIT_REAL ${git}/bin/git \
      --set GIT_ASKPASS "$out/libexec/github-mirror-sync/shim/askpass" \
      --set GIT_TERMINAL_PROMPT 0 \
      --set GIT_CONFIG_GLOBAL /dev/null \
      --set GIT_CONFIG_SYSTEM /dev/null \
      --set SSL_CERT_FILE ${cacert}/etc/ssl/certs/ca-bundle.crt \
      --set PYTHONUNBUFFERED 1
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    GITHUB_MIRROR_SYNC_BIN="$out/bin/github-mirror-sync" \
    GITHUB_MIRROR_SYNC_LIBEXEC="$out/libexec/github-mirror-sync" \
      ${python3}/bin/python3 -m unittest -v test_github_mirror_sync
    runHook postInstallCheck
  '';

  meta = {
    description = "Consume GitHub push triggers and update bare mirrors with the host PAT";
    license = lib.licenses.mit;
    mainProgram = "github-mirror-sync";
    platforms = lib.platforms.linux;
  };
})
