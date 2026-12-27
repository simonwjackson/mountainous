# A real hub, with one account that can change things and one that cannot.
{ pkgs, beszel }:
let
  call = pkgs.writeText "call.py" ''
    import json, sys
    from pathlib import Path
    from beszel_hub import Hub, superuser_token
    db, method, path, body = sys.argv[1:]
    print(json.dumps(Hub("http://127.0.0.1:8090").call(method, path, json.loads(body), auth=superuser_token(Path(db)))))
  '';
in
pkgs.testers.runNixOSTest {
  name = "beszel-alarms";
  skipLint = true;
  skipTypeCheck = true;
  nodes.hub = {
    services.beszel.hub = {
      enable = true;
      package = beszel;
      port = 8090;
    };
    environment.systemPackages = [
      pkgs.python3
      pkgs.sqlite
    ];
  };
  testScript = ''
    import json, shlex
    hub.wait_for_unit("beszel-hub.service")
    hub.wait_for_open_port(8090)
    db = hub.succeed("find /var/lib -name data.db | head -1").strip()
    folder = db.rsplit("/", 1)[0]
    hub.succeed(f"${pkgs.lib.getExe' beszel "beszel-hub"} superuser upsert root@example.org 1234567890 --dir {folder}")
    tool = "PYTHONPATH=${../_hub} python3"

    def api(method, path, body=None):
        words = " ".join(shlex.quote(w) for w in (db, method, path, json.dumps(body)))
        out = hub.succeed(f"{tool} ${call} {words}")
        status, found = json.loads(out)
        assert status in (200, 204), (path, status)
        return found

    def user(name, role):
        return api("POST", "/api/collections/users/records", {"email": f"{name}@example.org", "password": "1234567890", "passwordConfirm": "1234567890", "role": role, "verified": True})["id"]

    owner, reader = user("owner", "user"), user("reader", "readonly")
    ids = {n: api("POST", "/api/collections/systems/records", {"name": n, "host": n, "port": "45876", "users": [owner], "status": "pending"})["id"] for n in ("aka", "fuji", "phone")}
    api("POST", "/api/collections/alerts/records", {"user": owner, "system": ids["fuji"], "name": "SystemdFailed", "value": 0, "min": 0})
    api("POST", "/api/collections/alerts/records", {"user": owner, "system": ids["aka"], "name": "Disk", "value": 82, "min": 10})
    run = f"{tool} ${../beszel-alarms.py} --hub http://127.0.0.1:8090 --db {db} --wait 5"
    alarms = lambda: sorted((a["user"] == owner, next(n for n, i in ids.items() if i == a["system"]), a["name"], a["value"]) for a in api("GET", "/api/collections/alerts/records")["items"])

    with subtest("adds what is missing, once, and touches nothing else"):
        wanted = [(True, "aka", "Disk", 82), (True, "aka", "SystemdFailed", 0), (True, "fuji", "SystemdFailed", 0)]
        out = hub.succeed(f"{run} aka fuji")
        print("CASE", out, alarms())
        assert alarms() == wanted and out.count("added") == 1, alarms()
        out = hub.succeed(f"{run} aka fuji")
        assert alarms() == wanted and "added" not in out, out

    with subtest("a host that the hub does not know is said, the others are done"):
        code, out = hub.execute(f"{run} phone nobody 2>&1")
        assert code != 0 and "does not know nobody" in out and "phone: alarm" in out, out

  '';
}
