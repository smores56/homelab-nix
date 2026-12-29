{
  lib,
  stdenv,
  nlohmann_json,
}:

stdenv.mkDerivation {
  pname = "umbriel-focus-or-tab";
  version = "1.0.0";

  src = ./main.cpp;

  dontUnpack = true;
  buildInputs = [ nlohmann_json ];

  buildPhase = ''
    runHook preBuild
    c++ -std=c++20 -O2 -Wall -Wextra -I${nlohmann_json}/include \
      -o umbriel-focus-or-tab $src
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 umbriel-focus-or-tab $out/bin/umbriel-focus-or-tab
    runHook postInstall
  '';

  meta = {
    description = "Step Umbriel focus through the focused tab group before leaving the column";
    license = lib.licenses.mit;
    mainProgram = "umbriel-focus-or-tab";
    platforms = lib.platforms.linux;
  };
}
