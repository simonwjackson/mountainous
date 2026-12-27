# shellcheck shell=bash
# How many processes the kernel has ended for memory in this Nix daemon and its builds, or nothing when it does not say.
# It counts one before it ends it (memory.events), and counts for the groups below too.
group=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
# With use-cgroups the daemon sits in a group of its own, beside its builds.
group=${group%/nix-daemon}
count=$(awk '$1 == "oom_kill" { print $2 }' "$group/memory.events" 2>/dev/null)
notes=/run/nix-whole-builds
