# The NixOS switch hook against a fake tablet. TOOLS has the shared scripts,
# HOOK is switch-hook.sh, NIXOS_BIN has the commands that board.nix gives it.
. "$TESTS/fake-tablet.sh"
profiles=/nix/var/nix/profiles

nixos() {
  new_tablet nixos "$1"
  rm "$r/stubs/getprop"
  mkdir -p "$r/proc/device-tree" "$r$profiles" "$r/run/tools" "$r/run/new"
  printf 'samsung,gts9uwifi\0qcom,sm8550\0' > "$r/proc/device-tree/compatible"
  echo 'androidboot.em.model = "SM-X910"' > "$r/proc/bootconfig"
  echo 'root=LABEL=TABS9U_ROOT' > "$r/proc/cmdline"
  cp "$TOOLS"/* "$r/run/tools/"
  cp "$NEW"/* "$r/run/new/"
  chmod -R u+w "$r/run"
  # Generation 9 runs now, and 10 has the same boot set. nixos-rebuild made 11.
  mkdir -p "$r"/run/systems/{8,9,10,11}
  ln -s "$OTHER" "$r/run/systems/8/tabs9u-images"
  ln -s "$OLD" "$r/run/systems/9/tabs9u-images"
  ln -s "$OLD" "$r/run/systems/10/tabs9u-images"
  ln -s /run/new "$r/run/systems/11/tabs9u-images"
  for n in 8 9 10 11; do ln -s "/run/systems/$n" "$r$profiles/system-$n-link"; done
  ln -s system-11-link "$r$profiles/system"
  ln -s /run/systems/9 "$r/run/booted-system"
  { echo "echo \$\$ > /fake/pid"; echo "images=/run/new tools=/run/tools"; cat "$HOOK"; } > "$r/run/hook"
}

in_nixos() {
  rc=0
  timeout 300 chroot "$r" "$NIXOS_BIN/env" -i PATH="/stubs:$NIXOS_BIN" "$NIXOS_BIN/bash" "$@" \
    > "$r/log" 2>&1 || rc=$?
}
hook() { : > "$r/fake/writes"; in_nixos /run/hook "${1:-/run/systems/11}"; }
says() { grep -Eq "$1" "$r/log" || fail "the hook does not say: $1"; }

refused() {
  local before
  before=$(partition_hashes)
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says "ERROR: .*$1"
  says 'STOPPED\. The boot set was not changed'
  says 'nix-env --profile /nix/var/nix/profiles/system (--switch-generation 10|--set /run/systems/9)$'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  [ "$(partition_hashes)" = "$before" ] || fail "a partition changed"
  [ -z "$(saved_sets "$r/var/lib/tabs9u" 2>/dev/null)" ] || fail "it saved a boot set"
  ok
}

good_switches() {
  local n
  nixos "a switch writes and saves the boot set"
  hook
  [ "$rc" -eq 0 ] || fail "the hook returned $rc"
  boot_set_is "$NEW" || fail "the boot set is not the new one"
  cmp "$OLD/boot.img" "$(saved_sets "$r/var/lib/tabs9u")/boot.img" || fail "the old set is not saved"
  ok
  case_name="a second switch writes and saves nothing"
  hook
  [ "$rc" -eq 0 ] || fail "the hook returned $rc"
  says 'Nothing to write'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  [ "$(saved_sets "$r/var/lib/tabs9u" | wc -l)" = 1 ] || fail "it saved a second set"
  ok
  case_name="only three saved sets stay"
  for n in 1 2 3 4; do
    printf '%s' "$n" | dd of="$r/run/new/dtbo.img" conv=notrunc status=none
    (cd "$r/run/new" && sha256sum *.img > SHA256SUMS)
    hook
    [ "$rc" -eq 0 ] || fail "the hook returned $rc"
    [ "$(cat "$r/fake/writes")" = /dev/sda23 ] || fail "it wrote more than dtbo"
  done
  [ "$(saved_sets "$r/var/lib/tabs9u" | wc -l)" = 3 ] || fail "there are not three saved sets"
  printf 3 | cmp -n 1 - "$(saved_sets "$r/var/lib/tabs9u" | tail -n 1)/dtbo.img" || fail "the newest set is gone"
  ok
}

guards() {
  nixos "refuses another board"; printf 'samsung,gts9\0qcom,sm8550\0' > "$r/proc/device-tree/compatible"
  refused 'the device tree is not samsung,gts9uwifi'
  nixos "refuses the 5G model"; echo 'androidboot.em.model = "SM-X916"' > "$r/proc/bootconfig"
  refused 'does not report model SM-X910'
  nixos "refuses an absent bootconfig"; rm "$r/proc/bootconfig"
  refused 'does not report model SM-X910'
  nixos "refuses vbmeta without flags 2"; vbmeta_flags '\0\0\0\0'
  refused "vbmeta has flags '00000000', not 2"
  nixos "refuses an unreadable vbmeta"
  echo 131072 > "$r/fake/getsize64/sda24"; : > "$(node_of vbmeta)"
  refused 'vbmeta is unreadable or not AVB0'
  nixos "refuses a read-only dtbo"; echo 1 > "$r/fake/getro/sda23"
  refused 'dtbo is read-only'
  nixos "refuses a mounted boot partition"
  echo '2 1 259:22 / /mnt rw - ext4 /dev/sda22 rw' >> "$r/proc/self/mountinfo"
  refused 'vendor_boot is mounted'
  nixos "refuses a damaged new set"; printf x | dd of="$r/run/new/boot.img" conv=notrunc status=none
  refused '/run/new is damaged'
  nixos "refuses a full disk"; touch "$r/fake/card-full"
  refused_full
  nixos "refuses a second switch at the same time"
  mkdir -p "$r/var/lib/tabs9u"
  exec 8>"$r/var/lib/tabs9u/lock"; flock 8
  refused 'another switch writes the boot set now'
  exec 8>&-
}
refused_full() {
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'ERROR: cannot save boot'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok
}

failed_writes() {
  local set
  nixos "the third boot write fails and the old set comes back"; echo 3 > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'ERROR: cannot write vendor_boot'
  says 'previous set restored'
  says '^tabs9u:   nix-env --profile /nix/var/nix/profiles/system --switch-generation 10$'
  boot_set_is "$OLD" || fail "the old boot set is not back"
  ok

  nixos "the restore fails too, and the printed command repairs it"
  printf '3\n4\n' > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'MIXED BOOT SET\. DO NOT REBOOT\.'
  says 'system --switch-generation 10$'
  command=$(sed -n 's/.*Try again: bash //p' "$r/log")
  rm "$r/fake/dd-fail"
  in_nixos "$command"
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ ! -e "$r/var/lib/tabs9u/unfinished" ] || fail "the unfinished marker is still there"
  ok

  nixos "after a power loss the way back is the set from before it"
  echo 2 > "$r/fake/dd-kill"
  hook
  [ "$rc" -eq 137 ] || fail "the hook was not killed, but returned $rc"
  rm "$r/fake/dd-kill"
  if boot_set_is "$OLD"; then fail "the test did not leave a mixed set"; fi
  set=$(saved_sets "$r/var/lib/tabs9u")
  echo 2 > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'An earlier write did not finish'
  says 'previous set restored'
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ "$(saved_sets "$r/var/lib/tabs9u")" = "$set" ] || fail "it saved the mixed set"
  ok
}

good_switches
guards
failed_writes
echo "hook: $passed cases passed"
