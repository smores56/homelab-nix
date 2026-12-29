{
  lib,
  stdenvNoCC,
  bash,
  cacert,
  coreutils,
  gawk,
  git,
  git-lfs,
  github-backup,
  gnugrep,
  makeWrapper,
  python3,
}:

let
  # The nixpkgs package wraps the tool with its own PATH (real git first),
  # which would shadow the credential-stripping shim. Install the unwrapped
  # Python entry point and put the shim ahead of git ourselves.
  unwrapped = github-backup.overridePythonAttrs (_: {
    makeWrapperArgs = [ ];
  });
  runtimePath = lib.makeBinPath [
    bash
    coreutils
    gawk
    gnugrep
    python3
    git
    git-lfs
  ];
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "github-capture";
  version = github-backup.version;

  dontUnpack = true;

  nativeBuildInputs = [
    makeWrapper
    python3
    git
    bash
  ];

  buildPhase = ''
    runHook preBuild
    cp ${./test_github_capture.py} test_github_capture.py
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/bin" "$out/libexec/github-capture/shim"
    install -Dm0644 ${./github_capture.py} "$out/libexec/github-capture/github_capture.py"
    install -Dm0644 ${./github-capture.sh} "$out/libexec/github-capture/github-capture.sh"
    printf '%s\n' ${lib.escapeShellArg github-backup.version} > "$out/libexec/github-capture/version"

    install -Dm0755 ${./shim-git} "$out/libexec/github-capture/shim/git"
    substituteInPlace "$out/libexec/github-capture/shim/git" \
      --replace '@python@' ${python3}/bin/python3 \
      --replace '@helper@' "$out/libexec/github-capture/github_capture.py"
    install -Dm0755 ${./shim-askpass} "$out/libexec/github-capture/askpass"
    substituteInPlace "$out/libexec/github-capture/askpass" \
      --replace '@python@' ${python3}/bin/python3 \
      --replace '@helper@' "$out/libexec/github-capture/github_capture.py"

    makeWrapper ${unwrapped}/bin/github-backup "$out/libexec/github-capture/github-backup" \
      --prefix PATH : "$out/libexec/github-capture/shim:${runtimePath}" \
      --set GIT_REAL ${git}/bin/git \
      --set GIT_ASKPASS "$out/libexec/github-capture/askpass" \
      --set GIT_TERMINAL_PROMPT 0 \
      --set GIT_CONFIG_GLOBAL /dev/null \
      --set GIT_CONFIG_SYSTEM /dev/null \
      --set SSL_CERT_FILE ${cacert}/etc/ssl/certs/ca-bundle.crt \
      --set PYTHONUNBUFFERED 1

    makeWrapper ${bash}/bin/bash "$out/bin/github-capture" \
      --add-flags "$out/libexec/github-capture/github-capture.sh" \
      --prefix PATH : "${runtimePath}" \
      --set-default GITHUB_CAPTURE_PATH "$out/libexec/github-capture/github-backup" \
      --set-default GITHUB_CAPTURE_VERSION_FILE "$out/libexec/github-capture/version"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    GITHUB_CAPTURE_BIN="$out/bin/github-capture" \
    GITHUB_CAPTURE_LIBEXEC="$out/libexec/github-capture" \
      python3 -m unittest -v test_github_capture
    runHook postInstallCheck
  '';

  meta = {
    description = "Guarded weekly GitHub account capture built on github-backup";
    license = lib.licenses.mit;
    mainProgram = "github-capture";
    platforms = lib.platforms.linux;
  };
})
