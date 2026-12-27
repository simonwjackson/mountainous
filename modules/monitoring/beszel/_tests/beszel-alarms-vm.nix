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
  between = pkgs.writeText "between.py" ''
    import http.server, sys, urllib.request
    class Between(http.server.BaseHTTPRequestHandler):
        def go(self):
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            if self.command == "POST" and sys.argv[1].encode() in body:
                self.send_response(400); self.end_headers(); return
            asked = urllib.request.Request("http://127.0.0.1:8090" + self.path, method=self.command, data=body or None, headers={k: v for k, v in self.headers.items() if k in ("Authorization", "Content-Type")})
            with urllib.request.urlopen(asked) as said:
                text = said.read(); self.send_response(said.status); self.end_headers(); self.wfile.write(text)
        do_GET = do_POST = go
    http.server.HTTPServer(("127.0.0.1", 8099), Between).serve_forever()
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

    with subtest("one alarm that the hub refuses: the others are set, and it fails at the end"):
        before = alarms()
        # A stand-in between: it refuses what is for aka.
        ids["yakushi"] = api("POST", "/api/collections/systems/records", {"name": "yakushi", "host": "yakushi", "port": "45876", "users": [owner], "status": "pending"})["id"]
        for a in api("GET", "/api/collections/alerts/records")["items"]:
            if a["name"] == "SystemdFailed" and a["system"] == ids["aka"]:
                api("DELETE", f"/api/collections/alerts/records/{a['id']}")
        hub.succeed(f"systemd-run --unit=between ${pkgs.python3}/bin/python3 ${between} {ids['aka']}")
        hub.wait_for_open_port(8099)
        code, out = hub.execute(f"{run.replace('8090', '8099')} aka fuji yakushi 2>&1")
        print("CASE refused:", code, out)
        assert code != 0 and "not taken: aka (HTTP 400)" in out and "yakushi: alarm" in out, out
        hub.succeed(f"{run} aka fuji yakushi")
        assert len(alarms()) == len(before) + 1

    with subtest("a host that the hub does not know is said, the others are done"):
        code, out = hub.execute(f"{run} phone nobody 2>&1")
        assert code != 0 and "does not know nobody" in out and "phone: alarm" in out, out

  '';
}
