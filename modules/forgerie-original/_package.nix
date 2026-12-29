# The original Forgerie, built from its source: the server and session daemon (dist), the page (dist/client), and the packages
# they need at runtime.
{
  lib,
  buildNpmPackage,
  fetchNpmDeps,
  nodejs_24,
  src,
  durableProcessesSrc,
}:
let
  uiDeps = fetchNpmDeps {
    name = "forgerie-original-ui-deps";
    src = "${src}/ui";
    hash = "sha256-6FJDNjwl/pnEW5QNy+O3MSSok9PZfgkdtrOCwoxDVFs=";
  };
  # A package from Git, which npm compiles while it installs it. Here that is a step of its own.
  durableProcesses = buildNpmPackage {
    pname = "pi-durable-processes";
    version = "0.1.0";
    src = durableProcessesSrc;
    nodejs = nodejs_24;
    npmDepsHash = "sha256-v3x4CKsGevXuJxFVTrsXKEsowN6WnGr2Mr+Mt4ESVJI=";
    npmFlags = [
      "--ignore-scripts"
      "--legacy-peer-deps"
    ];
    installPhase = "cp -r dist $out";
  };
in
buildNpmPackage {
  pname = "forgerie-original";
  version = "1.202608.0";
  inherit src;
  nodejs = nodejs_24;
  npmDepsHash = "sha256-rABszHj7s1MFWwR7XLX7TJbjM1WbYveY+uqV5EZu0qo=";
  makeCacheWritable = true;
  # `prepare` sets git hooks and fetches the page's packages; here that is done below.
  # This npm asks for an optional package that the lock file of an older npm leaves out.
  npmFlags = [
    "--ignore-scripts"
    "--legacy-peer-deps"
  ];
  preBuild = ''
    cp -r --no-preserve=mode ${durableProcesses} node_modules/@simonwjackson/pi-durable-processes/dist
    cp -r ${uiDeps} "$TMPDIR/ui-cache"
    chmod -R u+w "$TMPDIR/ui-cache"
    npm --prefix ui ci --ignore-scripts --legacy-peer-deps --offline --no-audit --no-fund --cache "$TMPDIR/ui-cache"
    patchShebangs ui/node_modules
  '';
  installPhase = ''
    runHook preInstall
    npm prune --omit=dev --ignore-scripts --legacy-peer-deps --offline --no-audit --no-fund
    app=$out/lib/forgerie
    mkdir -p "$app" "$out/bin"
    cp -r dist node_modules extensions skills agents docs package.json LICENSE "$app/"
    # The `pi` that agents start, of the same version as the app's own.
    makeWrapper ${lib.getExe nodejs_24} "$out/bin/pi" \
      --add-flags "$app/node_modules/@earendil-works/pi-coding-agent/dist/cli.js"
    makeWrapper ${lib.getExe nodejs_24} "$out/bin/forgerie" --add-flags "$app/dist/cli.js"
    runHook postInstall
  '';
  meta.license = lib.licenses.mit;
}
