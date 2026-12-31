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
  pname = "github-repo-sync";
  version = "1.0.0";

  dontUnpack = true;

  nativeBuildInputs = [
    makeWrapper
    python3
    git
  ];

  buildPhase = ''
    runHook preBuild
    cp ${./test_github_repo_sync.py} test_github_repo_sync.py
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/bin" "$out/libexec/github-repo-sync"
    install -Dm0644 ${./github_repo_sync.py} "$out/libexec/github-repo-sync/github_repo_sync.py"
    makeWrapper ${python3}/bin/python3 "$out/bin/github-repo-sync" \
      --add-flags "$out/libexec/github-repo-sync/github_repo_sync.py" \
      --prefix PATH : "${runtimePath}" \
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
    GITHUB_REPO_SYNC_BIN="$out/bin/github-repo-sync" \
    GITHUB_REPO_SYNC_LIBEXEC="$out/libexec/github-repo-sync" \
      ${python3}/bin/python3 -m unittest -v test_github_repo_sync
    runHook postInstallCheck
  '';

  meta = {
    description = "Fast-forward clean personal GitHub checkouts from the smortress mirror";
    license = lib.licenses.mit;
    mainProgram = "github-repo-sync";
    platforms = lib.platforms.linux;
  };
})
