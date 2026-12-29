# The original Forgerie with made-up chats and a stand-in model: it waits for the restore, then it starts, the page answers,
# an old chat and an archived one open, and a chat goes on after a restart of the machine.
{
  pkgs,
  forgerieOriginal,
  package,
}:
let
  # Answers every request of the OpenAI chat kind with one word.
  model = pkgs.writeText "model.py" ''
    import http.server, json
    class H(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers["content-length"]))
            self.send_response(200); self.send_header("content-type", "text/event-stream"); self.end_headers()
            base = {"id": "1", "object": "chat.completion.chunk", "created": 1, "model": "stand-in"}
            for delta, end in (({"role": "assistant", "content": "PONG"}, None), ({}, "stop")):
                part = dict(base, choices=[{"index": 0, "delta": delta, "finish_reason": end}])
                if end: part["usage"] = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
                self.wfile.write(f"data: {json.dumps(part)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
        def log_message(self, *a): pass
    http.server.ThreadingHTTPServer(("127.0.0.1", 9000), H).serve_forever()
  '';
  home = "/home/keeper";
  data = "${home}/.local/share/forgerie";
  # What the restore brings, as small as it can be.
  restore = pkgs.writeText "restore.py" ''
    import json, os
    home, data, work = "${home}", "${data}", "${home}/code/thing"
    def put(path, value):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f: f.write(value if isinstance(value, str) else json.dumps(value))
    def chat(id, text):
        t = "2026-08-01T10:00:00.000Z"
        lines = [
            {"type": "session", "version": 3, "id": id, "timestamp": t, "cwd": work},
            {"type": "message", "id": "aaaaaaaa", "parentId": None, "timestamp": t, "message": {"role": "user", "content": [{"type": "text", "text": text}], "timestamp": 1785578400000}},
        ]
        return "".join(json.dumps(l) + "\n" for l in lines)
    os.makedirs(work, exist_ok=True)
    put(f"{home}/.config/forgerie/config.json", {"host": "127.0.0.1", "port": 8504, "agent": {"command": "pi", "dir": f"{data}/agent"}, "pathAccess": {"allowedPaths": ["/"]}})
    put(f"{data}/agent/settings.json", {"defaultProvider": "standin", "defaultModel": "stand-in"})
    put(f"{data}/agent/models.json", {"providers": {"standin": {"baseUrl": "http://127.0.0.1:9000/v1", "api": "openai-completions", "apiKey": "none", "models": [{"id": "stand-in"}]}}})
    put(f"{data}/projects.json", {"projects": [{"id": "p1", "name": "thing", "path": work, "createdAt": "2026-08-01T10:00:00.000Z"}]})
    folder = f"{data}/agent/sessions/--home-keeper-code-thing--"
    old, gone = "019f70d5-b69b-7e2f-9dd3-bd8bee5873f1", "019fb97a-6f54-74a3-b44f-fb87173aafd5"
    put(f"{folder}/2026-08-01T10-00-00-000Z_{old}.jsonl", chat(old, "an old question"))
    name = f"2026-08-01T10-00-00-000Z_{gone}.jsonl"
    put(f"{data}/archived-sessions/{name}", chat(gone, "an archived question"))
    put(f"{data}/archived-sessions.json", {"sessions": [{"sessionId": gone, "cwd": work, "archivedAt": "2026-08-02T10:00:00.000Z", "originalPath": f"{folder}/{name}", "archivePath": f"{data}/archived-sessions/{name}", "created": "2026-08-01T10:00:00.000Z", "modified": "2026-08-01T10:00:00.000Z", "messageCount": 1, "firstMessage": "an archived question"}]})
  '';
in
pkgs.testers.runNixOSTest {
  name = "forgerie-original";
  nodes.machine = {
    imports = [ forgerieOriginal ];
    virtualisation.memorySize = 4096;
    virtualisation.diskSize = 4096;
    users.users.keeper = {
      isNormalUser = true;
      uid = 1001;
    };
    mountainous.forgerieOriginal = {
      user = "keeper";
      inherit package;
    };
    environment.systemPackages = [ pkgs.jq ];
    systemd.services.stand-in = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${model}";
    };
  };
  testScript = ''
    import json

    work, data, api = "${home}/code/thing", "${data}", "http://127.0.0.1:8504"
    old, gone = "019f70d5-b69b-7e2f-9dd3-bd8bee5873f1", "019fb97a-6f54-74a3-b44f-fb87173aafd5"
    units = ["forgerie-sessiond.service", "forgerie-web.service"]

    def user(command):
        return machine.succeed(f"systemctl --user -M keeper@ {command}")

    def up():
        machine.wait_until_succeeds(f"curl -sf {api}/api/pi-web/runtime | jq -e '.components | .web.available and .sessiond.available'", 120)

    def said(id):
        return machine.succeed(f"curl -sfG {api}/api/sessions/{id}/messages --data-urlencode cwd={work}")

    def ask(id, text):
        body = json.dumps({"cwd": work, "text": text})
        machine.succeed(f"curl -sf -H 'content-type: application/json' -d '{body}' {api}/api/sessions/{id}/prompt")
        machine.wait_until_succeeds(f"curl -sfG {api}/api/sessions/{id}/messages --data-urlencode cwd={work} | grep -F '{text}' | grep PONG", 90)

    machine.wait_for_unit("user@1001.service")
    with subtest("before the restore nothing starts, and no empty store is made"):
        machine.sleep(5)
        for unit in units:
            machine.fail(f"systemctl --user -M keeper@ is-active {unit}")
        machine.fail(f"test -e {data}")

    with subtest("after the restore it starts, and the page answers"):
        machine.succeed("runuser -u keeper -- ${pkgs.python3}/bin/python3 ${restore}")
        machine.succeed(f"runuser -u keeper -- touch {data}/.restored")
        user("start " + " ".join(units))
        up()
        assert "<html" in machine.succeed(f"curl -sf {api}/").lower()
        assert machine.succeed(f"test -x {data}/azure-cli/bin/az && echo yes").strip() == "yes"

    with subtest("the old chat and the archived one open"):
        chats = {c["id"]: c for c in json.loads(machine.succeed(f"curl -sf {api}/api/sessions/all"))["sessions"]}
        print("chats:", list(chats))
        assert old in chats and gone in chats, chats.keys()
        assert "an old question" in said(old)
        assert "an archived question" in said(gone)

    with subtest("a new chat is answered"):
        new = json.loads(machine.succeed(f"curl -sf -H 'content-type: application/json' -d '{json.dumps({'cwd': work, 'modelSpec': 'standin/stand-in'})}' {api}/api/sessions"))
        print(new)
        new = new.get("id") or new["session"]["id"]
        ask(new, "first question")

    with subtest("the machine restarts: it starts by itself, the chat is there and goes on"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("user@1001.service")
        up()
        assert "first question" in said(new) and "PONG" in said(new)
        assert "an archived question" in said(gone)
        ask(new, "second question")
        ask(old, "one more for the old chat")
  '';
}
