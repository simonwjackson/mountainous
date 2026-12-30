"""The part of Tailscale's API that the keepers use, for the VM test."""
import http.server, json, sys, threading, time

lock = threading.Lock()
devices = {}
for host in sys.argv[2:]:
    devices[host] = {"nodeId": host, "hostname": f"vault-{host}", "name": f"vault-{host}.test",
                     "authorized": True, "connectedToControl": True}


class API(http.server.BaseHTTPRequestHandler):
    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def do_GET(self):
        with lock:
            self.reply({"devices": list(devices.values())})

    def do_POST(self):
        body = self.body()
        if self.path == "/oauth/token":
            return self.reply({"access_token": "made-up"})
        _, _, host, what = self.path.split("/")
        value = json.loads(body)
        with lock:
            if what == "plain-server":
                # A node that is no keeper's, and has the vault's name.
                devices[host] = {"nodeId": host, "hostname": host, "name": value["name"] + ".test",
                                 "authorized": True, "connectedToControl": value["online"]}
                return self.reply({})
            if what == "authorized":
                devices[host]["authorized"] = value["authorized"]
            elif what == "online":
                devices[host]["connectedToControl"] = value["online"]
                devices[host]["lastSeen"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            else:
                name = value["name"] + ".test"
                for other, d in devices.items():
                    if other != host and d["name"] == name:
                        self.send_error(409)
                        return
                devices[host]["name"] = name
        self.reply({})

    def do_DELETE(self):
        with lock:
            devices.pop(self.path.split("/")[2])
        self.reply({})

    def log_message(self, *_):
        pass


http.server.ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), API).serve_forever()
