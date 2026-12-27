# shellcheck shell=bash
# What the agents' key may do on a builder that roams: this, and nothing else
# (`restrict,command=` in authorized_keys). It runs as a user without rights.
#
#   Nix's own protocol, behind the gate     to the agents' own Nix daemon
#   the launcher's status                   so that they know who is there
#
# The gate and the launcher are Simon's and look into his home folder: sudo lets
# this user ask them exactly these two questions, as him.
case ${SSH_ORIGINAL_COMMAND-} in
"nix-daemon --stdio")
  if ! sudo -n -u "$owner" "$gate" status --json </dev/null | grep -q '"accepting": *true'; then
    echo "this builder takes no builds now" >&2
    exit 1
  fi
  export NIX_DAEMON_SOCKET_PATH=/run/nix-agents/socket
  # Nix sends no options over ssh-ng, so those of this side count. The daemon
  # takes a store from this user only when it trusts it already.
  export NIX_CONFIG="$options"
  exec "$python" "$relay" "$nix" --extra-experimental-features nix-command daemon --stdio
  ;;
*" exec forgerie-launch watch --json")
  exec sudo -n -u "$owner" "$launcher" watch --json
  ;;
*" exec forgerie-launch place there seen "*)
  # `place status` asks so. Its words are not passed on: they name a project of
  # the asker, and nothing but Nix builds goes here.
  exec sudo -n -u "$owner" "$launcher" place there seen
  ;;
esac
echo "this key is for Nix builds and the launcher's status only" >&2
exit 1
