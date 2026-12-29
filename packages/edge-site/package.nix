{ lib, runCommand }:
let
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./style.css
      ./favicon.ico
      ./fonts
      ./sammohr.dev
    ];
  };
in
runCommand "edge-site" { inherit src; } ''
  mkdir -p "$out/sammohr.dev" "$out/fonts"
  cp -- "${src}/style.css" "$out/style.css"
  cp -- "${src}/favicon.ico" "$out/favicon.ico"
  cp -- "${src}/fonts/work-sans-latin.woff2" "$out/fonts/work-sans-latin.woff2"
  cp -- "${src}/sammohr.dev/index.html" "$out/sammohr.dev/index.html"
  cp -- "${src}/sammohr.dev/collage.jpg" "$out/sammohr.dev/collage.jpg"
  cp -- "${src}/sammohr.dev/collage-small.jpg" "$out/sammohr.dev/collage-small.jpg"
  test -s "$out/sammohr.dev/index.html"
  test -s "$out/style.css"
  test -s "$out/favicon.ico"
  test -s "$out/fonts/work-sans-latin.woff2"
  test -s "$out/sammohr.dev/collage.jpg"
  test -s "$out/sammohr.dev/collage-small.jpg"
''
