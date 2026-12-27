# Reuse Markup's complete workspace, including its Phonewave sibling. The
# foreground reader and background watcher must agree on the NPU lease.
{
  lib,
  stdenv,
  rustPlatform,
  pkg-config,
  sqlite,
  runCommand,
  dbus,
  coreutils,
  markup,
  photoModels,
  denialAppsSource,
}:
let
  packaging = "${denialAppsSource}/apps/photo-search/packaging";
  # Register once through services.dbus, not again through XDG_DATA_DIRS.
  activation = runCommand "denial-photo-search-activation" { } ''
    file=org.denialwm.PhotoSearch1.service
    install -Dm644 ${packaging}/$file "$out/share/dbus-1/services/$file"
  '';
in
rustPlatform.buildRustPackage {
  pname = "denial-photo-search";
  version = denialAppsSource.shortRev;
  inherit (markup) src sourceRoot cargoDeps;
  cargoBuildFlags = [ "-p" "denial-photo-search" ];
  cargoTestFlags = [ "-p" "denial-photo-search" ];
  # Run the service's real BPE fixture instead of skipping it.
  PHOTO_TEST_TOKENIZER = lib.optionalString (stdenv.buildPlatform.canExecute stdenv.hostPlatform) "${photoModels}/share/denial-photo-search";
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ sqlite ];
  postInstall = ''
    file=denial-photo-search.service
    install -Dm644 ${packaging}/$file "$out/lib/systemd/user/$file"
  '';
  doInstallCheck = true;
  nativeInstallCheckInputs = [ dbus ];
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME=$TMPDIR/home XDG_RUNTIME_DIR=$TMPDIR/runtime
    mkdir -m700 -p "$HOME/Pictures" "$XDG_RUNTIME_DIR"
    export program=$out/bin/denial-photo-search
    ${coreutils}/bin/timeout 20 dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf -- bash -eu <<'CHECK'
    "$program" &
    pid=$!
    trap 'kill "$pid"' EXIT
    name=org.denialwm.PhotoSearch1
    call() {
      dbus-send --session --print-reply --dest=$name /org/denialwm/PhotoSearch1 "$name.$@"
    }
    for i in {1..50}; do
      if call State >state 2>/dev/null; then break; fi
      sleep 0.1
    done
    test "$(grep -c 'uint32 0' state)" = 3
    call Search string: uint32:1 | grep -F 'string "invalid"'
    CHECK
    runHook postInstallCheck
  '';
  passthru = { inherit activation; };
}
