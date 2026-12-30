# The second way, with a real Matrix server. There is no ntfy anywhere: what
# arrives here cannot have needed it.
{
  layer,
  package,
  pkgs,
}:
let
  secret = pkgs.writeText "registration" "a-test-secret";
  token = pkgs.writeText "agent-token" "a-test-token";
in
pkgs.testers.runNixOSTest {
  name = "alarm-relay";
  nodes.cloud =
    { lib, ... }:
    {
      imports = [ layer ];
      virtualisation.memorySize = 2048;
      networking.firewall.allowedTCPPorts = [ 2587 ];
      services.matrix-synapse = {
        enable = true;
        settings = {
          server_name = "cloud.test";
          database.name = "sqlite3";
          registration_shared_secret_path = "${secret}";
          listeners = [
            {
              port = 8008;
              bind_addresses = [ "127.0.0.1" ];
              type = "http";
              tls = false;
              resources = [ { names = [ "client" ]; } ];
            }
          ];
        };
      };
      # As the reader's account is made on the real host.
      systemd.services.matrix-synapse-admin-user = {
        wantedBy = [ "multi-user.target" ];
        before = [ "alarm-relay-setup.service" ];
        after = [ "matrix-synapse.service" ];
        requires = [ "matrix-synapse.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.matrix-synapse}/bin/register_new_matrix_user -k a-test-secret -u reader -p reads -a http://127.0.0.1:8008";
        };
      };
      mountainous.features.alarm-relay = {
        inherit package;
        ntfy = "http://home:2586";
        machine = "home:22";
        witnesses = [ "sender:22" ];
        reader = "@reader:cloud.test";
        matrixPort = 8008;
        tokenFile = "${token}";
        registrationSecretFile = "${secret}";
      };
      environment.systemPackages = [
        pkgs.jq
        pkgs.curl
      ];
      # Minutes are seconds here.
      systemd.services.alarm-relay.serviceConfig.ExecStart = lib.mkForce (
        "${package}/bin/alarm-relay --listen :2587 --ntfy http://home:2586 --machine home:22 --witness sender:22 --reader @reader:cloud.test"
        + " --state /var/lib/alarm-relay --token-file %d/agent --after 20s --every 2s"
      );
    };
  # The machine with ntfy: here only a stand-in that answers, or not.
  nodes.home = {
    networking.firewall.allowedTCPPorts = [ 2586 ];
    systemd.services.health = {
      wantedBy = [ "multi-user.target" ];
      script = ''
        mkdir -p /srv/v1 && echo '{"healthy":true}' >/srv/v1/health
        exec ${pkgs.python3}/bin/python3 -m http.server -d /srv 2586
      '';
    };
  };
  nodes.sender = {
    services.openssh.enable = true;
    environment.systemPackages = [ package ];
  };
  testScript = ''
    import json

    start_all()
    cloud.wait_for_unit("alarm-relay.service")
    cloud.wait_for_open_port(2587)
    home.wait_for_open_port(2586)
    sender.wait_for_open_port(22)

    login = json.dumps({"type": "m.login.password", "identifier": {"type": "m.id.user", "user": "reader"}, "password": "reads"})
    token = json.loads(cloud.succeed(f"curl -fsS -d '{login}' http://127.0.0.1:8008/_matrix/client/v3/login"))["access_token"]

    def ask(path):
        return json.loads(cloud.succeed(f"curl -fsS -H 'Authorization: Bearer {token}' 'http://127.0.0.1:8008{path}'"))

    # The reader is in the room, without having done anything.
    rooms = ask("/_matrix/client/v3/joined_rooms")["joined_rooms"]
    assert len(rooms) == 1, rooms
    room = rooms[0].replace("!", "%21")
    members = ask(f"/_matrix/client/v3/rooms/{room}/joined_members")["joined"]
    assert len(members) == 2 and "@reader:cloud.test" in members, members
    users = ask("/_synapse/admin/v2/users?deactivated=true")["users"]
    assert [u["admin"] for u in users if u["name"].startswith("@alarms-") and not u["deactivated"]] in ([False], [0]), users

    def texts():
        chunk = ask(f"/_matrix/client/v3/rooms/{room}/messages?dir=b&limit=100")["chunk"]
        return [m["content"]["body"] for m in reversed(chunk) if m["type"] == "m.room.message" and "body" in m["content"]]

    assert texts() == [], texts()

    # ntfy refuses: the caller hears of it, and the room has the alarm once.
    send = "NOTIFY_URL=http://home:2586 NOTIFY_RELAY_URL=http://cloud:2587 NOTIFY_TOKEN_FILE=${token} timeout 30 notify send --name test --summary 'The disk is full' --body {}"
    for n in range(3):
        sender.fail(send.format(n))
    assert texts() == ["The disk is full\n0"], texts()

    # The look from elsewhere: good, and it writes nothing.
    look = "NOTIFY_URL=http://home:2586 NOTIFY_RELAY_URL=http://cloud:2587 NOTIFY_TOKEN_FILE=${token} notify second-way"
    sender.succeed(look)
    cloud.succeed("systemctl stop matrix-synapse")
    sender.fail(look)
    cloud.succeed("systemctl start matrix-synapse")
    cloud.wait_until_succeeds("curl -fsS http://127.0.0.1:8008/health")
    sender.succeed(look)
    assert len(texts()) == 1, texts()

    # More at once than Synapse lets others write.
    for n in range(14):
        sender.fail(send.format(n).replace("--name test", f"--name many-{n}"))
    assert len(texts()) == 15, texts()

    # The machine with ntfy dies. Its alarm comes, and one that a sender has then.
    home.crash()
    cloud.wait_until_succeeds("journalctl -u alarm-relay --no-pager; test \"$(jq .told /var/lib/alarm-relay/state.json)\" = true", timeout=120)
    sender.fail(send.format("x").replace("disk", "pool"))
    said = texts()
    assert len(said) == 17 and said[15].startswith("Rakku does not answer since") and said[16] == "The pool is full\nx", said

    # A restart of the relay repeats nothing.
    cloud.succeed("systemctl restart alarm-relay")
    cloud.sleep(8)
    assert len(texts()) == 17, texts()

    home.start()
    cloud.wait_until_succeeds("test \"$(jq .told /var/lib/alarm-relay/state.json)\" = false", timeout=480)
    said = texts()
    assert len(said) == 18 and said[17].startswith("Rakku takes alarms again."), said

    # A wrong token gets nothing in.
    sender.fail("echo wrong >/tmp/t; " + send.format("y").replace("${token}", "/tmp/t").replace("disk", "house"))
    assert len(texts()) == 18, texts()
  '';
}
