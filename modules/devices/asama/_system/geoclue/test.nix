# The real GeoClue with and without closed-socket.patch, and its own client, against a
# stand-in for dmail's socket.
{ pkgs }:
let
  server = "${pkgs.python3}/bin/python3 -B ${./nmea-server.py}";
  demos = "${pkgs.geoclue2-with-demo-agent}/libexec/geoclue-2.0/demos";
  phone = closedSocket: { lib, ... }: {
    services.geoclue2 = {
      enable = true;
      enableWifi = false;
      enableNmea = true;
      enableModemGPS = false;
      enable3G = false;
      enableCDMA = false;
      enableDemoAgent = lib.mkForce true;
      appConfig.geoclue-where-am-i = { isAllowed = true; isSystem = true; };
    };
    environment.etc."geoclue/conf.d/90-nx809j-gnss.conf".text = ''
      [network-nmea]
      enable=true
      nmea-socket=/run/dmail/nmea.sock

      [ip]
      enable=false
    '';
    systemd.services.geoclue.serviceConfig.ExecStart = [
      ""
      "${pkgs.callPackage ./package.nix { inherit closedSocket; }}/libexec/geoclue"
    ];
    users.users.asker.isNormalUser = true;
  };
in
pkgs.testers.runNixOSTest {
  name = "asama-geoclue";
  nodes.before = phone false;
  nodes.after = phone true;
  testScript = ''
    def busy(m, seconds=10):
        "GeoClue's share of a processor, in percent."
        pid = m.succeed("systemctl show -P MainPID geoclue").strip()
        ticks = lambda: sum(map(int, m.succeed(f"cut -d' ' -f14,15 /proc/{pid}/stat").split()))
        start = ticks()
        m.sleep(seconds)
        return (ticks() - start) / seconds

    def serve(m, what):
        m.succeed(f"systemctl stop dmail 2>/dev/null || true; systemd-run --collect --unit=dmail ${server} {what}")
        m.wait_until_succeeds("test -S /run/dmail/nmea.sock", timeout=20)

    def printed(m, unit):
        return m.succeed(f"journalctl _SYSTEMD_UNIT={unit}.service -o cat")

    def begin(m):
        m.wait_for_unit("multi-user.target")
        m.succeed("systemd-run --unit=agent --uid=asker ${demos}/agent")
        m.succeed("systemd-run --unit=dmail ${server} 48")
        m.wait_until_succeeds("test -S /run/dmail/nmea.sock", timeout=20)
        m.succeed("systemd-run --unit=app --uid=asker -E PYTHONUNBUFFERED=1 ${pkgs.coreutils}/bin/stdbuf -oL ${demos}/where-am-i -a 8 -t 600")
        m.wait_until_succeeds("journalctl _SYSTEMD_UNIT=app.service -o cat | grep 'Latitude: *48'", timeout=30)
        share = busy(m)
        assert share < 5, share

    with subtest("without the patch it loops, and never connects again"):
        begin(before)
        serve(before, 49)
        before.sleep(10)
        share = busy(before)
        print("MEASURED before, socket closed:", share, "%")
        assert share > 50, f"{share} %: GeoClue may have its own fix now; then drop the patch"
        assert "49" not in "".join(l for l in printed(before, "app").splitlines() if "Latitude" in l)
        before.shutdown()

    with subtest("with the patch: dmail restarts, and the app has positions again"):
        begin(after)
        serve(after, 49)
        after.wait_until_succeeds("journalctl _SYSTEMD_UNIT=app.service -o cat | grep 'Latitude: *49'", timeout=30)
        share = busy(after)
        print("MEASURED after, dmail back:", share, "%")
        assert share < 5, share

    with subtest("dmail stays away, or refuses each reader"):
        after.succeed("systemctl stop dmail")
        share = busy(after, 20)
        print("MEASURED after, dmail away:", share, "%")
        assert share < 5, share
        serve(after, "refuse")
        share = busy(after, 20)
        print("MEASURED after, dmail refuses:", share, "%")
        assert share < 5, share
        assert 2 <= printed(after, "dmail").count("reader") <= 20
        serve(after, 50)
        after.wait_until_succeeds("journalctl _SYSTEMD_UNIT=app.service -o cat | grep 'Latitude: *50'", timeout=30)

    with subtest("the app goes: nobody reads the socket"):
        after.succeed("systemctl stop app")
        count = printed(after, "dmail").count("reader")
        after.sleep(15)
        assert printed(after, "dmail").count("reader") == count
  '';
}
