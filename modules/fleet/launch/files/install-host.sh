#!/usr/bin/env bash
# The part of launched work that needs root, for a machine without NixOS
# (Ubuntu with systemd 255 or later). NixOS uses modules/fleet/launch instead.
#
#   sudo ./install-host.sh <user>            put the files in place and start
#   sudo ./install-host.sh <user> --remove   take all of it away again
#
# It ends no run and no build. nix-daemon, where there is one, moves to
# builds.slice when it restarts with no build running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
user=${1:-}
if [ "$(id -u)" != 0 ] || ! id "$user" >/dev/null 2>&1; then sed -n 's/^#   //p' "$0" >&2; exit 64; fi
[ "$(stat -fc %T /sys/fs/cgroup)" = cgroup2fs ] || { echo "install-host.sh: this needs cgroup v2" >&2; exit 1; }

nix=; ! systemctl cat nix-daemon.service >/dev/null 2>&1 || nix=1
user_reload() { systemctl --user -M "$user@" daemon-reload; }
files=(
  /etc/systemd/user/launch.slice.d/overrides.conf
  /etc/systemd/system/builds.slice.d/overrides.conf
  /etc/systemd/system/nix-daemon.service.d/launch.conf
  /etc/systemd/system/launch-cap.service
  /usr/local/libexec/launch-cap
)

if [ "${2:-}" = --remove ]; then
  systemctl disable --now launch-cap.service || true
  rm -f "${files[@]}"
  systemctl daemon-reload
  user_reload
  echo "removed. Lingering of $user stays on (loginctl disable-linger $user)."
  exit 0
fi

# Without it the user's systemd, and every run with it, ends with the last login.
loginctl enable-linger "$user"
install -Dm644 "$here/launch.slice.conf" "${files[0]}"
install -Dm644 "$here/builds.slice.conf" "${files[1]}"
[ -z "$nix" ] || install -Dm644 "$here/nix-daemon.conf" "${files[2]}"
install -Dm644 "$here/launch-cap.service" "${files[3]}"
install -Dm755 "$here/launch-cap" "${files[4]}"
systemctl daemon-reload
systemctl enable --quiet launch-cap.service
systemctl restart launch-cap.service
for _ in $(seq 50); do user_reload 2>/dev/null && break; sleep 0.2; done
systemctl is-active --quiet systemd-oomd ||
  echo "systemd-oomd does not run: a run that stalls without an OOM is not ended (apt install systemd-oomd)" >&2
[ -z "$nix" ] || echo "when no Nix build runs: systemctl restart nix-daemon"
systemctl is-active launch-cap.service
