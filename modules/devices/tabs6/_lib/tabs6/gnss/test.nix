# tabs6-gnss against a stand-in modem over the real QRTR, by hand and with the real
# GeoClue. The stand-in answers as dmail's notes say that modems do; no satellites here.
{ pkgs, inputs }:
let
  package = pkgs.callPackage ./package.nix { phonewave = inputs.nx809j-phonewave; };
  modem = "${pkgs.python3}/bin/python3 -B ${./fake-modem.py}";
  demos = "${pkgs.geoclue2-with-demo-agent}/libexec/geoclue-2.0/demos";
  # A synchronized clock, as timesyncd makes it: struct timex, its status alone.
  synchronize = pkgs.writeText "synchronize.py" ''
    import ctypes, struct
    timex = ctypes.create_string_buffer(struct.pack("@I4li", 0x14, 0, 0, 1000, 0, 0), 512)
    assert ctypes.CDLL(None).adjtimex(timex) >= 0
  '';
  tablet = {
    imports = [ ./default.nix ];
    _module.args.inputs = inputs;
    mountainous.tabs6.gnss = { inherit package; };
    boot.kernelModules = [ "qrtr" ];
    services.geoclue2 = {
      enable = true;
      enableWifi = false;
      enable3G = false;
      enableCDMA = false;
      enableModemGPS = false;
      enableDemoAgent = pkgs.lib.mkForce true;
      appConfig.geoclue-where-am-i = { isAllowed = true; isSystem = true; };
    };
    systemd.services.tabs6-boot-good.serviceConfig = { Type = "oneshot"; ExecStart = "${pkgs.coreutils}/bin/true"; };
    environment.systemPackages = [ package pkgs.python3 ];
  };
in
pkgs.testers.runNixOSTest {
  name = "tabs6-gnss";
  nodes.hand = { config, ... }: {
    imports = [ tablet ];
    environment.etc.try.source = config.system.build.tabs6GnssTry;
  };
  nodes.machine = { imports = [ tablet ]; mountainous.tabs6.gnss.enable = true; };
  nodes.orbits = { imports = [ tablet ]; mountainous.tabs6.gnss = { enable = true; xtra.enable = true; }; };
  testScript = ''
    def start_modem(m, args=""):
        m.succeed(f"systemctl reset-failed modem 2>/dev/null || true; systemd-run --collect --unit=modem ${modem} {args}")
        m.wait_until_succeeds("journalctl _SYSTEMD_UNIT=modem.service -o cat | tail -n1 | grep -q ready", timeout=20)

    def heard(m):
        return m.succeed("journalctl _SYSTEMD_UNIT=modem.service -o cat").splitlines()

    with subtest("without the option nothing runs, and GeoClue has no such source"):
        hand.wait_for_unit("multi-user.target")
        hand.fail("systemctl cat tabs6-gnss")
        hand.fail("test -e /etc/geoclue/conf.d/90-tabs6-gnss.conf")

    with subtest("by hand: no modem, a look, a session, and the lock as it was"):
        hand.succeed("mkdir -p /root/sys/class/remoteproc/remoteproc0 /root/sys/class/net/wlan0/wireless; cd /root/sys/class;"
                     "echo modem > remoteproc/remoteproc0/name; echo running > remoteproc/remoteproc0/state; echo up > net/wlan0/operstate")
        r = "TABS6_SYS=/root/sys /etc/try"
        assert "no location service" in hand.fail(f"{r} look 2>&1")
        start_modem(hand)
        out = hand.succeed(f"{r} look")
        assert "engine: locked" in out and "positions: standalone" in out and "predicted orbits: none" in out, out
        out = hand.succeed(f"{r} gps 1")
        print(out)
        assert "FIRST FIX" in out and "about 48.12 11.52, ±9 m (39 %), 4 satellites used" in out, out
        assert "48.117" not in out, out
        assert "hears 4 (galileo 1, glonass 1, gps 2), best 41 38 35 30 dB-Hz" in out, out
        assert "time is up after 60 s" in out and "session closed" in out and "engine: locked again" in out, out
        assert "option is off" in out and "modem and Wi-Fi: as before" in out, out
        assert hand.succeed("stat -c %a /run/tabs6-gnss-try /run/tabs6-gnss-try/log").split() == ["700", "600"]
        got = heard(hand)
        assert got[-1] == "lock is 4" and "stop" in got, got
        assert not [g for g in got if "FORBIDDEN" in g or g == "orbits"], got

    with subtest("by hand: stop from another shell, then the modem crashes"):
        hand.succeed(f"({r} gps 5 > /root/out 2>&1 &) ; sleep 14")
        out = hand.succeed(f"{r} stop")
        assert "stopped after" in out and "as before" in out and heard(hand)[-1] == "lock is 4", out
        hand.succeed(f"({r} gps 5 exact > /root/out 2>&1 &) ; sleep 14; systemctl kill -s USR1 modem")
        hand.wait_until_succeeds("grep -q 'the modem went away' /root/out", timeout=20)
        hand.succeed("grep -q 48.117312 /root/out")
        hand.succeed(f"{r} forget; test ! -e /run/tabs6-gnss-try")
        hand.shutdown()

    def ask(m, level, seconds):
        "GeoClue's own client, for LEVEL: 4 a city, 8 exact."
        return m.execute(f"timeout 60 runuser -u asker -- ${demos}/where-am-i -a {level} -t {seconds} 2>&1")[1]

    def prepare(m):
        m.wait_for_unit("multi-user.target")
        m.succeed("useradd -m asker; systemd-run --unit=agent --uid=asker ${demos}/agent")
        start_modem(m)
        m.succeed("python3 ${synchronize}; systemctl start tabs6-boot-good")
        m.wait_until_succeeds("test -S /run/tabs6-gnss/nmea.sock", timeout=20)

    prepare(machine)
    with subtest("nobody asks, or only for the city: the modem hears nothing"):
        ask(machine, 4, 8)
        machine.sleep(3)
        assert heard(machine)[-1] == "ready", heard(machine)
        pid = machine.succeed("systemctl show -P MainPID tabs6-gnss").strip()
        switches = f"grep -h ctxt /proc/{pid}/task/*/status"
        before = machine.succeed(switches)
        machine.sleep(20)
        assert machine.succeed(switches) == before, "it wakes with nobody asking"

    with subtest("an app asks for an exact position: a session, a fix, and the end"):
        out = ask(machine, 8, 20)
        assert "48.117" in out and "11.516" in out, out
        machine.wait_until_succeeds("journalctl _SYSTEMD_UNIT=modem.service -o cat | tail -n1 | grep -q 'lock is 4'", timeout=90)
        got = heard(machine)
        assert got.count("start") == 1 and got.count("stop") == 1 and "orbits" not in got, got
        assert "time" in got, got
        assert not [g for g in got if "FORBIDDEN" in g], got
        machine.fail("journalctl -u tabs6-gnss -o cat | grep 48")
        machine.succeed("test $(stat -c %a:%U:%G /run/tabs6-gnss/nmea.sock) = 660:root:geoclue")

    def busy(m, seconds=10):
        "GeoClue's share of a processor, in percent."
        pid = m.succeed("systemctl show -P MainPID geoclue").strip()
        ticks = lambda: sum(map(int, m.succeed(f"cut -d' ' -f14,15 /proc/{pid}/stat").split()))
        before = ticks()
        m.sleep(seconds)
        return (ticks() - before) / seconds

    def app(m, seconds):
        m.succeed(f"systemctl stop app 2>/dev/null || true; systemd-run --collect --unit=app --uid=asker ${demos}/where-am-i -a 8 -t {seconds}; sleep 8")

    with subtest("the modem crashes in a session: no other session, and GeoClue stays quiet"):
        machine.succeed("systemctl stop modem"); start_modem(machine)
        app(machine, 40)
        assert heard(machine)[-1] == "time", heard(machine)
        machine.succeed("systemctl kill -s USR1 modem")
        machine.wait_until_succeeds("journalctl -u tabs6-gnss -o cat | grep -q 'no GPS until the next start'", timeout=20)
        start_modem(machine)
        share = busy(machine)
        assert share < 5, share
        app(machine, 20)
        assert heard(machine)[-1] == "ready", heard(machine)

    with subtest("a modem that refuses is asked once a minute"):
        machine.succeed("systemctl stop app 2>/dev/null || true; systemctl stop modem"); start_modem(machine, "--mute")
        machine.succeed("systemctl restart tabs6-gnss")
        app(machine, 90)
        share = busy(machine, 20)
        assert share < 5, share
        got = heard(machine)[::-1]
        got = got[:got.index("ready")]
        assert got.count("start") == 1 and got[0] == "lock is 4", got
        machine.sleep(40)
        got = heard(machine)[::-1]
        assert got[:got.index("ready")].count("start") == 2, got
        machine.succeed("systemctl kill -s KILL tabs6-gnss")
        print("MEASURED: GeoClue with its socket closed:", busy(machine), "% of a processor")
        machine.shutdown()

    with subtest("with the option: the kept orbits are given, and no server is asked for them"):
        orbits.wait_for_unit("multi-user.target")
        orbits.succeed("mkdir -m 700 /var/lib/tabs6-gnss; head -c 3000 /dev/urandom > /var/lib/tabs6-gnss/xtra.bin")
        prepare(orbits)
        ask(orbits, 8, 10)
        assert heard(orbits).count("orbits") == 3, heard(orbits)
        assert "kept, 2 KiB given" in orbits.succeed("journalctl -u tabs6-gnss -o cat")
  '';
}
