{
  lib,
  stdenv,
  fetchurl,
  unzip,
  patchelf,
  glibc,
}:

let
  # pgsty/vchord 1.5.0 is the fork used by the restored Immich 4.0.1
  # PostgreSQL 17 cluster. Nixpkgs only packages TensorChord 1.1.1, which
  # cannot read the 1.5.0 extension catalogue.
  version = "1.5.0";
in
stdenv.mkDerivation {
  pname = "vchord";
  inherit version;

  src = fetchurl {
    url = "https://github.com/pgsty/vchord/releases/download/${version}/postgresql-17-vchord_${version}_x86_64-linux-gnu.zip";
    hash = "sha256-zLxgpIsWtXJ7taIf3JEzxNDEnj0KthAqcgLaMyJQXoA=";
  };

  nativeBuildInputs = [
    unzip
    patchelf
  ];

  dontConfigure = true;
  dontBuild = true;

  unpackPhase = ''
    runHook preUnpack
    unzip -q "$src"
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 pkglibdir/vchord.so "$out/lib/vchord.so"
    install -d "$out/share/postgresql/extension"
    install -m644 sharedir/extension/* "$out/share/postgresql/extension/"
    patchelf --set-rpath ${lib.makeLibraryPath [ glibc stdenv.cc.cc.lib ]} "$out/lib/vchord.so"
    runHook postInstall
  '';

  meta = {
    description = "VectorChord 1.5.0 for PostgreSQL 17 (pgsty fork, official release build)";
    homepage = "https://github.com/pgsty/vchord";
    license = lib.licenses.agpl3Only;
    platforms = [ "x86_64-linux" ];
  };
}
