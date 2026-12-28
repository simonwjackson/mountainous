# forgerie-alarm.nix between three machines: fuji with a made-up Forgerie, the place where notifications go, and aka with the real unit
# and timer. `notify` only writes down what it is told, with the token that it got. The limits are shorter than the real ones.
{
  lib,
  pkgs,
  layer,
}:
let
  server = pkgs.writeText "server.py" ''
    import os, socket
    s = socket.create_server(("", 4410)); held = []
    while True:
        c, _ = s.accept()
        if os.path.exists("/run/silent"): held.append(c); continue
        c.recv(100); c.sendall(b'{"type":"error","message":"Wrong token"}\n'); c.close()
  '';
  notify = pkgs.writeShellScriptBin "notify" ''
    echo "$(cat "$NOTIFY_TOKEN_FILE") $NOTIFY_URL $*" >>"$STATE_DIRECTORY/told"
  '';
in
pkgs.testers.runNixOSTest {
  name = "forgerie-alarm";
  nodes.fuji = {
    services.openssh.enable = true;
    networking.firewall.allowedTCPPorts = [ 4410 ];
    systemd.services.forgerie = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${server}";
    };
  };
  nodes.hub = {
    services.openssh.enable = true;
  };
  nodes.aka = {
    imports = [ layer ];
    mountainous.forgerieAlarm = {
      server = "fuji:4410";
      witness = "hub:22";
      url = "https://hub";
      inherit notify;
      tokenFile = "${pkgs.writeText "token" "a-token"}";
      buttonTokenFile = "${pkgs.writeText "button" "b"}";
      after = 1;
      slow = 3;
    };
  };
  testScript = ''
    import time

    def told():
        return aka.succeed("cat /var/lib/forgerie-alarm/told 2>/dev/null || true").splitlines()

    def wait_told(n, words, limit=300):
        aka.wait_until_succeeds(f"[ $(cat /var/lib/forgerie-alarm/told | wc -l) -ge {n} ]", limit)
        print(told()); assert len(told()) == n and words in told()[-1], told()

    def looks(what):
        aka.succeed("systemctl start forgerie-alarm"); assert aka.succeed("journalctl -u forgerie-alarm -o cat -t python3 -n 1").startswith(what)

    start_all()
    for m in fuji, hub, aka:
        m.wait_for_unit("multi-user.target")
    hub.wait_for_open_port(22); fuji.wait_for_open_port(4410); fuji.wait_for_open_port(22)
    with subtest("all is well"):
        looks("up"); assert told() == []
    with subtest("Forgerie is off: once, by the timer, with the token"):
        fuji.systemctl("stop forgerie"); wait_told(1, "It is off; fuji itself is there")
        assert "a-token https://hub send --name forgerie-aka" in told()[0]
        time.sleep(130); assert len(told()) == 1
    with subtest("back: once"):
        fuji.systemctl("start forgerie"); wait_told(2, "Forgerie is back"); time.sleep(70); assert len(told()) == 2
    with subtest("a silent port is a start, for a while"):
        fuji.succeed("touch /run/silent"); time.sleep(110); looks("silent"); assert len(told()) == 2
        wait_told(3, "It is on, but gives no answer"); fuji.succeed("rm /run/silent; systemctl restart forgerie"); wait_told(4, "is back")
    with subtest("fuji cannot be reached"):
        fuji.block(); wait_told(5, "fuji cannot be reached"); fuji.unblock(); wait_told(6, "is back")
    with subtest("aka itself is cut off: no word about fuji, and the unit fails"):
        aka.block(); aka.wait_until_succeeds("systemctl is-failed forgerie-alarm", 300); assert len(told()) == 6
        aka.unblock(); aka.wait_until_succeeds("systemctl start forgerie-alarm", 60); looks("up"); assert len(told()) == 6
  '';
}
