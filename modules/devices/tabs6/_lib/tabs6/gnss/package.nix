# tabs6-gnss with the files it shares with asama's dmail, from the same pin as
# asama's (flake input nx809j-phonewave). A new pin that renames what is used here
# fails this build; it cannot change asama.
{ lib, rustPlatform, phonewave }:
rustPlatform.buildRustPackage {
  pname = "tabs6-gnss";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Cargo.toml ./Cargo.lock ./src ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  postPatch = ''
    dmail=${phonewave}/services/modem/dmail
    cp --no-preserve=mode $dmail/src/{qmi,qrtr,location,nmea,xtra}.rs src/
    cp --no-preserve=mode $dmail/LICENSE LICENSE.dmail
    substituteInPlace src/nmea.rs \
      --replace-fail /run/dmail/nmea.sock /run/tabs6-gnss/nmea.sock \
      --replace-fail '"dmail: NMEA: ' '"tabs6-gnss: NMEA: '
  '';
  postInstall = "install -Dm644 LICENSE.dmail $out/share/licenses/tabs6-gnss/LICENSE.dmail";
  meta = {
    description = "The GNSS engine in the Tab S6's modem, by hand and for GeoClue";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "tabs6-gnss";
  };
}
