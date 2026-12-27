# shellcheck shell=bash
# Nix runs this before each part of a build (`pre-build-hook`), as root. A part is
# something new, so the gate is asked again: a plan can have hundreds of them, and
# meanwhile the device may have been unplugged or carried away. A no ends the
# build, and who sent it goes on elsewhere; the parts that are done stay.
#
# While the battery is too hot it waits, as a build that runs stands still. "I do
# not know" (exit 2, also close to the limit) starts nothing new either; when that
# or no answer lasts, the build ends too.
as_owner() { timeout 15 runuser -u "$owner" -- env HOME="$home" "$@" </dev/null 2>/dev/null; }
silent=0
# Not longer than the one that waits for it lives.
while kill -0 "$PPID" 2>/dev/null; do
  code=0
  as_owner "$launcher" condition running --json >/dev/null || code=$?
  case $code in
  0)
    if as_owner "$gate" status --json | grep -q '"accepting": *true'; then exec "$before" "$@"; fi
    echo "this builder takes no builds any more" >&2
    exit 1
    ;;
  1) silent=0 ;;
  *)
    silent=$((silent + 1))
    if [ "$silent" -ge "${tries:-20}" ]; then
      echo "nobody says that the battery is cool enough" >&2
      exit 1
    fi
    ;;
  esac
  sleep 5
done
exit 1
