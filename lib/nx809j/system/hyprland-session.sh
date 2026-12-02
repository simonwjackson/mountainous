# asama-session: which desktop runs on the phone's tty1.
#
#   asama-session status     print the running session (denial, hyprland, none)
#   asama-session hyprland   end the running session; the next tty1 login starts Hyprland
#   asama-session denial     end Hyprland; the next tty1 login starts Denial
#
# tty1 logs simon in by itself (getty autologin). The login shell starts
# Denial, unless a one-shot request in simon's runtime directory asks for
# Hyprland (hyprland-session.nix). The request is used once: when Hyprland
# exits or crashes, and after any reboot, the phone is back in Denial.
#
# Run it as simon, or as root (over SSH); either acts on simon's session.
# Replaced at build time: @user@.

umask 077
user=@user@
uid=$(id -u "$user")
runtime=/run/user/$uid
request=$runtime/mountainous-next-session

as_user() {
  if [ "$(id -u)" = "$uid" ]; then
    "$@"
  else
    runuser -u "$user" -- env XDG_RUNTIME_DIR="$runtime" "$@"
  fi
}

# simon's session on seat0, tty1: the one the panel shows.
tty1_session() {
  local id
  for id in $(loginctl show-user "$user" --property=Sessions --value 2>/dev/null); do
    if [ "$(loginctl show-session "$id" --property=TTY --value)" = tty1 ]; then
      echo "$id"
      return 0
    fi
  done
  return 1
}

running() {
  # NixOS wraps Hyprland: its process name is .Hyprland-wrapp(ed).
  if pgrep -u "$uid" -f '/bin/Hyprland( |$)' > /dev/null; then
    echo hyprland
  elif pgrep -u "$uid" -x deniald > /dev/null; then
    echo denial
  else
    echo none
  fi
}

case "${1:-status}" in
  status)
    running
    ;;
  hyprland)
    if [ "$(running)" = hyprland ]; then
      echo "Hyprland already runs."
      exit 0
    fi
    echo hyprland | as_user tee "$request" > /dev/null
    if session=$(tty1_session); then
      # Denial has no log-out command; logind ends the session's processes.
      loginctl terminate-session "$session"
    else
      # No tty1 session (getty restarting): the next login reads the request.
      echo "No tty1 session; the next tty1 login starts Hyprland."
    fi
    ;;
  denial)
    as_user rm -f "$request"
    if [ "$(running)" = hyprland ]; then
      # Hyprland's own exit, so start-mountainous stops the session's units
      # before the login shell ends and Denial starts.
      as_user hyprctl --instance 0 dispatch 'hl.dsp.exit()'
    else
      echo "Hyprland does not run; Denial is the default."
    fi
    ;;
  *)
    echo "usage: asama-session status|hyprland|denial" >&2
    exit 2
    ;;
esac
