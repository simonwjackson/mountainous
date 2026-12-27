# shellcheck shell=bash
# Nix runs this after each build that went well (`post-build-hook`), while the outputs are still locked. When memory runs
# out, the kernel ends one process, and the shell around it goes on: `if tool; then yes; else NO` then builds the wrong
# thing with exit code 0. memory.oom.group does not help: the kernel ends the one first and the others 5 ms later, enough
# for a shell to finish (seen in a virtual machine, 2026-12-26). So such a result does not count.
#
# Another build of the same daemon that lost a process meanwhile spoils this one too. It is built again, that is all.
note=$notes/$(basename "$DRV_PATH")
was=$(cat "$note" 2>/dev/null) || was=0
rm -f "$note"
if [ -z "$count" ]; then
  echo "nobody counts here what the kernel ends for memory: $DRV_PATH is not checked" >&2
  exit 0
fi
[ "$count" != "$was" ] || exit 0
echo "the kernel ended a process for memory during this build, so its result does not count: $DRV_PATH" >&2
# Its files go now. The entry in Nix's database can go only when the process that built it lets go of the path.
# shellcheck disable=SC2086
rm -rf -- $OUT_PATHS
# shellcheck disable=SC2016,SC2086
setsid "$BASH" -c 'for _ in $(seq 3000); do nix-store --store local --delete --ignore-liveness "$@" && exit; sleep 0.2; done' \
  forget $OUT_PATHS </dev/null >/dev/null 2>&1 &
exit 1
