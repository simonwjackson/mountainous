# shellcheck shell=bash
# Nix runs this after each part (`post-build-hook`), as root. It signs the result, and without that signature nobody takes it.
#
# When memory runs out, the kernel ends one process of a build. The shell around it goes on, and `if tool; then yes; else NO`
# makes the wrong thing with exit code 0. The kernel counts such an end before it happens, in the group of the agents' daemon,
# and that group is new with each daemon. So after the first one this daemon signs nothing any more: not that build, not one
# beside it, not one that was made from its result. The guard ends the daemon then.
#
# When this does not run to its end, there is no signature either.
kills=$(awk '$1 == "oom_kill" { print $2 }' "$cgroup/memory.events") || kills=
if [ "$kills" != 0 ]; then
  echo "the memory of this device was full${kills:+ ($kills processes ended)}: the result does not count" >&2
  exit 1
fi
# shellcheck disable=SC2086
nix --extra-experimental-features nix-command store sign --key-file "$key" $OUT_PATHS || exit 1
rm -f "$notes/${DRV_PATH##*/}"
