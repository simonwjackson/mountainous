#!/usr/bin/env bash
# Prove on the build host what the kernel does with ABL's tree.
#
# Usage: HANDOFF=.../devices/handoff/test HOSTCC=cc check-handoff.sh BUILTIN.dtb ABL.dtb [CMDLINE]
#
# With CMDLINE, the command line of vendor_boot, BUILTIN is the tree of the pull
# request: it needs no word, has no root= of its own and has to keep ABL's.
#
# Perpetua's test runs the kernel's own handoff code. ABL fills its tree at
# boot, so this fills a copy in the same way: memory, initramfs and command
# line. The addresses come from mkbootimg's offsets in images.nix and from a
# 12 GB SM8550. The kernel reads the real ones from ABL.
set -euo pipefail
builtin=$1 abl=$2
export CC=$HOSTCC
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

abl_tree() { # $1 = output, $2 = command line
  dtc -q -I dtb -O dtb -p 65536 -o "$1" "$abl"
  memory=$(fdtget -l "$1" / | grep '^memory')
  fdtput -t x "$1" "/$memory" reg \
    0 80000000 0 3a700000  0 c0000000 0 40000000  8 0 0 80000000  8 80000000 1 80000000
  fdtput -t x "$1" /chosen linux,initrd-start 0 82000000
  fdtput -t x "$1" /chosen linux,initrd-end 0 82200000
  fdtput -t s "$1" /chosen bootargs "$2"
}
run() { # $1 = expected exit code, then the arguments of the test
  want=$1; shift
  code=0
  sh "$HANDOFF" "$@" || code=$?
  [ "$code" = "$want" ] || { echo "handoff: exit $code, not $want"; exit 1; }
}
need() { [ "$1" = "$2" ] || { echo "handoff: '$1', not '$2'"; exit 1; }; }

# Where ABL puts the kernel: free memory in the proven tree.
kernel="0xa8000000 0xac000000"
words='rootwait androidboot.em.model=SM-X910 loglevel=8 console=null'

if [ -n "${3:-}" ]; then
  abl_tree "$work/abl.dtb" "androidboot.em.model=SM-X910 $(cat "$3")"
  run 0 "$builtin" "$work/abl.dtb" $kernel "$work/out.dtb"
  need "$(fdtget "$work/out.dtb" / compatible)" 'samsung,gts9uwifi qcom,sm8550'
  args=" $(fdtget "$work/out.dtb" /chosen bootargs) "
  for word in root=LABEL=TABS9U_ROOT rootfstype=ext4 rootwait rw bootconfig rdinit=/init; do
    case "$args" in *" $word "*) ;; *) echo "handoff: the kernel would not get $word"; exit 1 ;; esac
  done
  echo "handoff: the tree of the pull request takes over and finds the root"
  exit 0
fi

abl_tree "$work/abl.dtb" "$words tabs9u.handoff"
run 0 "$builtin" "$work/abl.dtb" $kernel "$work/out.dtb"
need "$(fdtget "$work/out.dtb" / compatible)" 'samsung,gts9uwifi qcom,sm8550'
need "$(fdtget -t x "$work/out.dtb" /chosen linux,initrd-start)" '0 82000000'
args=" $(fdtget "$work/out.dtb" /chosen bootargs) "
for word in root=LABEL=TABS9U_ROOT bootconfig msm.separate_gpu_kms=1 androidboot.em.model=SM-X910; do
  case "$args" in *" $word "*) ;; *) echo "handoff: the kernel would not get $word"; exit 1 ;; esac
done
case "$args" in *console=null*) echo "handoff: console=null of ABL stays"; exit 1 ;; esac
case "$args" in *" loglevel=8 "*) ;; *) echo "handoff: vendor_boot cannot change loglevel"; exit 1 ;; esac

# Without the word the same kernel runs on ABL's tree.
abl_tree "$work/plain.dtb" "$words"
run 2 "$builtin" "$work/plain.dtb" $kernel
echo "handoff: the kernel takes its own tree with tabs9u.handoff, and ABL's tree without it"
