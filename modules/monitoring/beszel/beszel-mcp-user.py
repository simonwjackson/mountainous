"""Make sure the Beszel hub has the read-only login that beszel-mcp uses.

Runs as the hub's user on the hub host. It signs a short-lived superuser token from
the hub database (read-only; the token stays in memory) and goes through the hub's
own API for every write. The login exists afterwards with role `readonly` and the
password from the credential file. A login that already works is left untouched.
"""

import argparse
from pathlib import Path
import sys
import urllib.parse

from beszel_hub import Hub, superuser_token


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hub", required=True)
    parser.add_argument("--db", required=True, type=Path)
    parser.add_argument("--email", required=True)
    parser.add_argument("--password-file", required=True, type=Path)
    args = parser.parse_args()
    password = args.password_file.read_text().strip()
    hub = Hub(args.hub)
    hub.wait(90)

    status, login = hub.call("POST", "/api/collections/users/auth-with-password",
                             {"identity": args.email, "password": password})
    if status == 200 and login["record"].get("role") == "readonly":
        print(f"{args.email}: read-only login works; nothing to do")
        return

    auth = superuser_token(args.db)
    query = urllib.parse.urlencode({"filter": f'email="{args.email}"'})
    status, found = hub.call("GET", f"/api/collections/users/records?{query}", auth=auth)
    if status != 200:
        raise SystemExit(f"user lookup failed: HTTP {status}")
    body = {"password": password, "passwordConfirm": password, "role": "readonly", "verified": True}
    if found["items"]:
        status, _ = hub.call("PATCH", f"/api/collections/users/records/{found['items'][0]['id']}",
                             body, auth=auth)
        action = "updated"
    else:
        status, _ = hub.call("POST", "/api/collections/users/records",
                             {"email": args.email, "emailVisibility": False, **body}, auth=auth)
        action = "created"
    if status != 200:
        raise SystemExit(f"{action} failed: HTTP {status}")
    status, login = hub.call("POST", "/api/collections/users/auth-with-password",
                             {"identity": args.email, "password": password})
    if status != 200 or login["record"].get("role") != "readonly":
        raise SystemExit("login check failed after provisioning")
    print(f"{args.email}: {action}, role readonly, login verified")


if __name__ == "__main__":
    sys.exit(main())
