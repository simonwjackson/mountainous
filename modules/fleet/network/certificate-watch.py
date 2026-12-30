"""Tell Simon some days before a certificate of this machine's tailnet names ends.

One run looks at each name as an app does: over the tailnet, with its
certificate checked. The visit is of use by itself: Tailscale renews a
certificate only when somebody connects, so a name that nobody opens is renewed
because of this.

A certificate is renewed when a third of its time is left. It is told when a
sixth is left (15 of 90 days), and every day until it is renewed. A name that
does not answer is only logged: that is another trouble, with watches of its own.

Exits 1 when a notification could not be sent.
"""

import argparse
import datetime
import socket
import ssl
import subprocess
import sys
import time

DAY = 24 * 3600


def look(name: str, port: int, authority: str | None) -> tuple[float, float]:
    """(when it began, when it ends)"""
    context = ssl.create_default_context(cafile=authority)
    with socket.create_connection((name, port), timeout=90) as plain:
        with context.wrap_socket(plain, server_hostname=name) as secure:
            certificate = secure.getpeercert()
    return tuple(ssl.cert_time_to_seconds(certificate[key]) for key in ("notBefore", "notAfter"))


def trouble(name: str, port: int, authority: str | None) -> tuple[str, str] | None:
    try:
        begin, end = look(name, port, authority)
    except ssl.SSLCertVerificationError as error:
        print(f"{name}: {error.verify_message}", file=sys.stderr)
        return f"The certificate of {name} is not valid", f"Apps refuse it: {error.verify_message}."
    except OSError as error:
        print(f"{name}: no answer: {type(error).__name__}", file=sys.stderr)
        return None
    left = end - time.time()
    print(f"{name}: {left / DAY:.0f} days left", file=sys.stderr)
    if left > (end - begin) / 6:
        return None
    # Local time: the unit says which.
    day = datetime.datetime.fromtimestamp(end)
    return (
        f"The certificate of {name} ends on {day:%b} {day.day}",
        "It should have been renewed by now. After that day apps can refuse the address.",
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", required=True, help="this machine, for the messages")
    parser.add_argument("--notify", required=True, help="the notify program")
    parser.add_argument("--port", type=int, default=443)
    parser.add_argument("--authority", help="trust this certificate file instead of the system's")
    parser.add_argument("names", nargs="+", metavar="UNIT=NAME", help="a unit and the full name it serves")
    args = parser.parse_args()

    fine = True
    for pair in args.names:
        unit, name = pair.split("=", 1)
        found = trouble(name, args.port, args.authority)
        if found is None:
            continue
        summary, body = found
        body += f" On {args.host}: journalctl -u {unit} | grep certificate"
        command = [args.notify, "send", "--name", "certificate-watch", "--summary", summary, "--body", body]
        try:
            sent = subprocess.run(command, stdout=subprocess.DEVNULL, timeout=60).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            sent = False
        if not sent:
            print(f"{name}: the notification did not go out", file=sys.stderr)
            fine = False
    return 0 if fine else 1


if __name__ == "__main__":
    sys.exit(main())
