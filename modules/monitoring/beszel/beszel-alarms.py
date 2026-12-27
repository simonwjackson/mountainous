"""Give the named hosts the alarm for failed services in the Beszel hub.

Usage: beszel-alarms.py --hub URL --db FILE HOST...

The hub keeps alarms in its database, one for each account and host, and its web page sets them by hand: Aka and Yakushi had
none, and on 2026-12-27 five failed checks on Yakushi reached nobody. This adds what is missing, for every account that can
change things. It never changes or takes away an alarm, so those for a disk or a processor stay as they are set in the page.
"""

import argparse
from pathlib import Path
import sys
import time
import urllib.parse

from beszel_hub import Hub, superuser_token

NAME = "SystemdFailed"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--hub", required=True)
    parser.add_argument("--db", required=True, type=Path)
    parser.add_argument("--wait", type=int, default=60)
    parser.add_argument("hosts", nargs="+")
    args = parser.parse_args()
    hub = Hub(args.hub)
    hub.wait(90)
    auth = superuser_token(args.db)

    def all_of(collection):
        query = urllib.parse.urlencode({"perPage": 500})
        status, found = hub.call("GET", f"/api/collections/{collection}/records?{query}", auth=auth)
        if status != 200:
            raise SystemExit(f"{collection}: HTTP {status}")
        return found["items"]

    # The hub makes a new host from its list only after it has started.
    until = time.monotonic() + args.wait
    while True:
        systems = {s["name"]: s["id"] for s in all_of("systems")}
        missing = [h for h in args.hosts if h not in systems]
        if not missing or time.monotonic() > until:
            break
        time.sleep(3)

    refused = []
    there = {(a["user"], a["system"]) for a in all_of("alerts") if a["name"] == NAME}
    for user in (u["id"] for u in all_of("users") if u.get("role") != "readonly"):
        for host in args.hosts:
            if host in systems and (user, systems[host]) not in there:
                body = {"user": user, "system": systems[host], "name": NAME, "value": 0, "min": 0}
                status, _ = hub.call("POST", "/api/collections/alerts/records", body, auth=auth)
                if status == 200:
                    print(f"{host}: alarm for failed services added")
                else:
                    refused.append(f"{host} (HTTP {status})")
    # One that fails must not keep the others from theirs. Then it fails, for the alarm.
    wrong = [f"the hub does not know {', '.join(missing)}"] if missing else []
    wrong += [f"the alarm was not taken: {', '.join(refused)}"] if refused else []
    if wrong:
        raise SystemExit("; ".join(wrong))
    print(f"{len(args.hosts)} hosts have the alarm for failed services")


if __name__ == "__main__":
    sys.exit(main())
