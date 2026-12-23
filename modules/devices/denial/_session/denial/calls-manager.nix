# calls-manager, Phonewave's handler of the modem's calls
# (services/modem/calls-manager), as Android's telephony is for the dialer.
# It follows dmail's org.dmail.Voice1 Calls on the system bus (simon is in
# the dmail group): while a call rings it asks hapticd for a 1 s on, 1 s off
# ring pattern, posts the call as a notification of Denial's
# lockScreen.callsApp (org.denialwm.Calls, modules/devices/denial/_session/denial/calls.nix)
# with Decline and Answer, and, while the phone is locked, starts that app,
# which Denial shows over the lock screen. Answer opens the app.
# Phonewave ships it with a Makefile and a systemd user unit
# (packaging/calls-manager.service, WantedBy graphical-session.target).
{
  lib,
  rustPlatform,
  phonewaveSource,
}:
let
  crate = "${phonewaveSource}/services/modem/calls-manager";
in
rustPlatform.buildRustPackage {
  pname = "calls-manager";
  version = "0.1.0-${phonewaveSource.shortRev or "source"}";
  src = crate;
  cargoLock.lockFile = "${crate}/Cargo.lock";
  # The Makefile's install: the program, the user unit with its ExecStart
  # moved from /usr to the store, and the licence.
  postInstall = ''
    install -Dm644 packaging/calls-manager.service $out/lib/systemd/user/calls-manager.service
    substituteInPlace $out/lib/systemd/user/calls-manager.service \
      --replace-fail /usr/bin/calls-manager $out/bin/calls-manager
    install -Dm644 LICENSE $out/share/licenses/calls-manager/LICENSE
  '';
  # The unit starts this program with the graphical session, and the
  # program talks to the services this host runs: dmail's Voice1, hapticd,
  # the notification server and logind's lock.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    unit=$out/lib/systemd/user/calls-manager.service
    grep -qxF "ExecStart=$out/bin/calls-manager" "$unit"
    grep -qxF "WantedBy=graphical-session.target" "$unit"
    ! grep -qF /usr/ "$unit"
    for name in org.dmail.Voice1 org.hapticd.Haptics1 org.freedesktop.Notifications org.denialwm.Calls; do
      grep -qaF "$name" $out/bin/calls-manager || { echo "calls-manager does not name $name" >&2; exit 1; }
    done
    runHook postInstallCheck
  '';
  passthru = { inherit phonewaveSource; };
  meta = {
    description = "Rings, posts and opens the calls app for the modem's calls";
    homepage = "https://github.com/denialwm/phonewave/tree/main/services/modem/calls-manager";
    license = lib.licenses.mit;
    mainProgram = "calls-manager";
    platforms = lib.platforms.linux;
  };
}
