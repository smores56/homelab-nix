# Calibre-Web Automated v5.0 pip release.
#
# Upstream builds the release tarball with the web app and translations already
# compiled, so setuptools can install it without Node. The package expects
# Calibre's CLI tools, kepubify and unar/unrar at runtime; nixpkgs' Python set
# is newer than several upper bounds in CWA's requirements.txt, so this uses
# the nixpkgs packages and adds the two Goodreads client packages nixpkgs no
# longer ships (rauth/goodreads; nixpkgs' calibre-web drops Goodreads for the
# same reason, but CWA's Goodreads integration still imports them).
{
  lib,
  fetchurl,
  fetchPypi,
  python3,
  calibre,
  kepubify,
  unar,
  bash,
  coreutils,
  findutils,
  lsof,
}:

let
  py = python3.pkgs;

  # rauth 0.7.3 and goodreads 0.3.2 are the pinned dependencies of CWA's
  # optional Goodreads integration; both are absent from nixpkgs 26.05.
  rauth = py.buildPythonPackage {
    pname = "rauth";
    version = "0.7.3";
    format = "setuptools";

    src = fetchPypi {
      pname = "rauth";
      version = "0.7.3";
      hash = "sha256-UkzbwcKFYOrPyanUDFlSXrjQD98H+62GEH6iRBFHewo=";
    };

    dependencies = [ py.requests ];
    doCheck = false;
    pythonImportsCheck = [ "rauth" ];

    meta = {
      description = "Python OAuth 1.0/a, OAuth 2.0, and Ofly consumer library built on requests";
      homepage = "https://github.com/litl/rauth";
      license = lib.licenses.mit;
    };
  };

  # nixpkgs' comicapi pins importlib-metadata<=9 while its pythonPackages
  # dependency is 10.1.0; relax that upper bound, as CWA does not use the
  # backport at all on Python 3.14.
  comicapi = py.comicapi.overridePythonAttrs (old: {
    pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [ "importlib-metadata" ];
  });

  # CWA 5.0.0 targets Flask-Limiter <3.13; 4.x removed the auto_check argument
  # and Limiter.check() that its auth code calls. rich is only for the Flask
  # CLI extras, which CWA does not use.
  flask-limiter = py.buildPythonPackage rec {
    pname = "flask-limiter";
    version = "3.12";
    format = "setuptools";

    src = fetchPypi {
      pname = "flask_limiter";
      inherit version;
      hash = "sha256-+ePj0MSs0NH/v6cp4XGY3RBC9NI8EwrhYARPyTDiEwA=";
    };

    dependencies = [
      py.flask
      py.limits
      py.ordered-set
    ];
    pythonRemoveDeps = [ "rich" ];
    doCheck = false;
    pythonImportsCheck = [ "flask_limiter" ];

    meta = {
      description = "Rate limiting for Flask applications";
      homepage = "https://flask-limiter.readthedocs.org/";
      license = lib.licenses.mit;
    };
  };

  # Flask-Dance's pyproject still caps flit_core<4 while nixpkgs ships 4.2.0;
  # skip the build backend's version assertion (the backend itself builds it).
  flask-dance = py.flask-dance.overridePythonAttrs (old: {
    pypaBuildFlags = (old.pypaBuildFlags or [ ]) ++ [ "--skip-dependency-check" ];
  });

  # Flask-Principal 0.5.0 has the old singular `author` metadata key that
  # flit_core 4 rejects; rename it to PEP 621's `authors` and skip the
  # flit_core<4 requirement check.
  flask-principal = py.flask-principal.overridePythonAttrs (old: {
    pypaBuildFlags = (old.pypaBuildFlags or [ ]) ++ [ "--skip-dependency-check" ];
    postPatch = (old.postPatch or "") + ''
      substituteInPlace pyproject.toml \
        --replace-fail 'author = [' 'authors = ['
    '';
  });

  # nixpkgs marks pydrive2 broken for a pyopenssl incompatibility, but CWA's
  # requirements still pin it and its GDrive import is guarded by try/except.
  # Relax the old cryptography/pyopenssl caps so its wheel builds against the
  # nixpkgs versions; CWA still only imports it optionally.
  pydrive2 = py.pydrive2.overridePythonAttrs (old: {
    pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [
      "cryptography"
      "pyopenssl"
    ];
    meta = (old.meta or { }) // {
      broken = false;
    };
  });

  goodreads = py.buildPythonPackage {
    pname = "goodreads";
    version = "0.3.2";
    format = "setuptools";

    src = fetchPypi {
      pname = "goodreads";
      version = "0.3.2";
      hash = "sha256-OgsxGgsaazW7/wm55n6Ap27Ld3ILLoGmgqxeAYrTVEU=";
    };

    # setup.py also lists nose for tests; runtime imports only need these.
    dependencies = [
      py.requests
      py.xmltodict
      rauth
    ];
    doCheck = false;
    pythonImportsCheck = [ "goodreads" ];

    meta = {
      description = "Python wrapper for the Goodreads API";
      homepage = "https://github.com/sefakilic/goodreads";
      license = lib.licenses.mit;
    };
  };
in
py.buildPythonApplication rec {
  pname = "calibre-web-automated";
  version = "5.0.0";
  pyproject = true;

  src = fetchurl {
    url = "https://github.com/crocodilestick/Calibre-Web-Automated/releases/download/v${version}/calibre-web-automated-${version}.tar.gz";
    hash = "sha256-dWrNWQaefgBmJNkHm/QJm/QUlpiKOsVCGJbmBGZRT3Q=";
  };

  build-system = [ py.setuptools ];

  # Nix store files are read-only, and `cwa init` seeds app.db with
  # shutil.copy2, which preserves that mode and leaves the new database
  # unwritable. Copy its contents into a fresh writable file instead.
  postPatch = ''
    substituteInPlace scripts/cwa_init.py \
      --replace-fail 'shutil.copy2(shipped, ctx.app_db)' 'shutil.copyfile(shipped, ctx.app_db)'
  '';

  # Mirrors the wheel's Requires-Dist (without the optional [ldap] extra).
  # "uvicorn[standard]" is expanded because nixpkgs does not propagate extras.
  dependencies = with py; [
    a2wsgi
    apscheduler
    apprise
    babel
    bcrypt
    beautifulsoup4
    bleach
    brotli
    certifi
    chardet
    charset-normalizer
    comicapi
    cryptography
    curl-cffi
    fastapi
    faust-cchardet
    flask
    flask-babel
    flask-dance
    flask-httpauth
    flask-limiter
    flask-principal
    flask-wtf
    gevent
    goodreads
    google-api-python-client
    google-auth-oauthlib
    greenlet
    gunicorn
    html2text
    httplib2
    # uvicorn[standard]
    httptools
    idna
    jsonschema
    levenshtein
    lxml
    markdown2
    mutagen
    netifaces-plus
    oauth2client
    polib
    py7zr
    pyasn1
    pyasn1-modules
    pycountry
    pydrive2
    pyjwt
    pypdf
    python-dateutil
    python-dotenv
    python-magic
    pytz
    pyyaml
    rarfile
    regex
    requests
    rsa
    sqlalchemy
    sqlalchemy-utils
    tabulate
    tornado
    unidecode
    uritemplate
    urllib3
    uvicorn
    uvicorn-worker
    uvloop
    wand
    watchfiles
    websockets
    xmltodict
  ];

  # nixpkgs' Python package set is newer than several upper bounds in CWA
  # 5.0.0's wheel metadata (and uses `levenshtein` where upstream names
  # python-Levenshtein). Relax those metadata pins for the wheel's runtime
  # dependency check; the imported modules are still the ones listed above.
  pythonRelaxDeps = [
    "apprise"
    "beautifulsoup4"
    "bleach"
    "chardet"
    "cryptography"
    "curl-cffi"
    "faust-cchardet"
    "flask-babel"
    "flask-wtf"
    "google-auth-oauthlib"
    "html2text"
    "httplib2"
    "jsonschema"
    "py7zr"
    "pycountry"
    "python-dateutil"
    "regex"
    "requests"
    "sqlalchemy"
    "sqlalchemy-utils"
    "tornado"
    "unidecode"
    "uritemplate"
    "wand"
  ];
  pythonRemoveDeps = [ "python-Levenshtein" ];

  # CWA's pip layout reads tool locations from the environment (cps/paths.py);
  # point it at the Nix store copies instead of relying on PATH discovery.
  # lsof and the shell/find helpers are still called by name by the worker and
  # administrative scripts.
  makeWrapperArgs = [
    # cwa re-execs sys.executable for init, web and worker, and those children
    # do not get the wrapper's site.addsitedir setup; put this package and its
    # dependency closure on PYTHONPATH so their imports resolve too.
    "--prefix"
    "PYTHONPATH"
    ":"
    "${placeholder "out"}/${python3.sitePackages}"
    "--prefix"
    "PYTHONPATH"
    ":"
    (py.makePythonPath dependencies)
    "--set"
    "CWA_CALIBRE_DIR"
    "${calibre}/bin"
    "--set"
    "CWA_KEPUBIFY_PATH"
    "${kepubify}/bin/kepubify"
    "--set"
    "CWA_UNRAR_PATH"
    "${unar}/bin/unar"
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      bash
      calibre
      coreutils
      findutils
      kepubify
      lsof
      unar
    ])
  ];

  pythonImportsCheck = [ "calibre_web_automated" ];

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test "$($out/bin/cwa version)" = "5.0.0"
    $out/bin/cwa --help >/dev/null
    runHook postInstallCheck
  '';

  meta = {
    description = "Calibre-Web Automated: automated ebook library manager and web app";
    homepage = "https://github.com/crocodilestick/Calibre-Web-Automated";
    changelog = "https://github.com/crocodilestick/Calibre-Web-Automated/releases/tag/v${version}";
    license = lib.licenses.gpl3Plus;
    mainProgram = "cwa";
    platforms = lib.platforms.linux;
  };
}
