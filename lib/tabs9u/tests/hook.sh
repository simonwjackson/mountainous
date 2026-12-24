# The NixOS switch hook against a fake tablet. TOOLS has the shared scripts,
# HOOK is switch-hook.sh, NIXOS_BIN has the commands that board.nix gives it.
. "$TESTS/fake-tablet.sh"
profiles=/nix/var/nix/profiles

nixos() {
  new_tablet nixos "$1"
  rm "$r/stubs/getprop"
  mkdir -p "$r/proc/device-tree" "$r$profiles" "$r/run/tools" "$r/run/new"
  printf 'samsung,gts9uwifi\0qcom,sm8550\0' > "$r/proc/device-tree/compatible"
  # As on a real tablet: the kernel rejected the bootconfig, and the command line
  # does not have the model. The file is from the installer.
  : > "$r/proc/bootconfig"
  echo 'root=LABEL=TABS9U_ROOT bootconfig msm_drm.lcd_id=800004 console=null' > "$r/proc/cmdline"
  mkdir -p "$r/var/lib/tabs9u"
  echo SM-X910 > "$r/var/lib/tabs9u/model"
  cp "$TOOLS"/* "$r/run/tools/"
  cp "$NEW"/* "$r/run/new/"
  chmod -R u+w "$r/run"
  # Generation 9 runs now: 10 has the same boot set, but was rolled back.
  # nixos-rebuild made 11. The tablet has the set of 9 and 10.
  mkdir -p "$r"/run/systems/{8,9,10,11}
  ln -s "$OTHER" "$r/run/systems/8/tabs9u-images"
  ln -s "$OLD" "$r/run/systems/9/tabs9u-images"
  ln -s "$OLD" "$r/run/systems/10/tabs9u-images"
  ln -s /run/new "$r/run/systems/11/tabs9u-images"
  for n in 8 9 10 11; do ln -s "/run/systems/$n" "$r$profiles/system-$n-link"; done
  ln -s system-11-link "$r$profiles/system"
  ln -s /run/systems/9 "$r/run/booted-system"
  { echo "images=/run/new tools=/run/tools"; cat "$HOOK"; } > "$r/run/hook"
}
booted_is() { ln -sfn "/run/systems/$1" "$r/run/booted-system"; }
# Leave a mixed set and its marker, like a failed write and a failed restore.
mixed_tablet() {
  nixos "$1"
  printf '3\n4\n' > "$r/fake/dd-fail"
  hook
  says 'MIXED BOOT SET\. DO NOT REBOOT\. Run: bash /var/lib/tabs9u/tabs9u-boot-[0-9]+/restore\.sh$'
  next_run "$1"
}
new_images() { # $1 = another content for dtbo
  printf '%s' "$1" | dd of="$r/run/new/dtbo.img" conv=notrunc status=none
  (cd "$r/run/new" && sha256sum *.img > SHA256SUMS)
}

in_nixos() {
  rc=0
  timeout 300 $signals chroot "$r" "$NIXOS_BIN/env" -i PATH="/stubs:$NIXOS_BIN" \
    "$NIXOS_BIN/bash" -c 'echo $$ > /fake/pid; exec bash "$@"' bash "$@" > "$r/log" 2>&1 || rc=$?
}
hook() { : > "$r/fake/writes"; in_nixos /run/hook "${1:-/run/systems/11}"; }
says() { grep -Eq "$1" "$r/log" || fail "the hook does not say: $1"; }
# The only printed profile command must select generation $1.
goes_back_to() {
  [ "$(grep -o 'nix-env .*' "$r/log")" = "nix-env --profile $profiles/system --switch-generation $1" ] ||
    fail "it does not go back to generation $1"
}

refused() {
  local before
  before=$(partition_hashes)
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says "ERROR: .*$1"
  says 'STOPPED\. The boot set was not changed'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  [ "$(partition_hashes)" = "$before" ] || fail "a partition changed"
  [ -z "$(saved_sets "$r/var/lib/tabs9u" 2>/dev/null)" ] || fail "it saved a boot set"
  ok
}

takes_the_model() {
  hook
  [ "$rc" -eq 0 ] || fail "the hook returned $rc"
  boot_set_is "$NEW" || fail "the boot set is not the new one"
  ok
}
model_sources() {
  local model='androidboot.em.model'
  nixos "takes the model from the bootconfig without the file"; rm "$r/var/lib/tabs9u/model"
  printf '%s\n' 'androidboot.hardware = "qcom"' "$model = \"SM-X910\"" > "$r/proc/bootconfig"
  takes_the_model
  nixos "takes the model from the command line without the file"; rm "$r/var/lib/tabs9u/model"
  echo "rootwait $model=SM-X910 console=null" > "$r/proc/cmdline"
  takes_the_model
  nixos "takes the model from the file without a bootconfig"; rm "$r/proc/bootconfig"
  takes_the_model
  nixos "refuses an empty bootconfig without the file"; rm "$r/var/lib/tabs9u/model"
  refused 'the bootloader does not report the model, and there is no /var/lib/tabs9u/model'
  nixos "refuses an empty file"; : > "$r/var/lib/tabs9u/model"
  refused 'there is no /var/lib/tabs9u/model'
  nixos "refuses another model in the file"; echo SM-X916 > "$r/var/lib/tabs9u/model"
  refused "/var/lib/tabs9u/model says that this tablet is 'SM-X916', not SM-X910"
  nixos "believes the bootloader and not the file"
  echo "$model = \"SM-X916\"" > "$r/proc/bootconfig"
  refused "the bootloader says that this tablet is 'SM-X916', not SM-X910"
  nixos "refuses two models from the bootloader"
  echo "$model = \"SM-X910\"" > "$r/proc/bootconfig"; echo "$model=SM-X916" > "$r/proc/cmdline"
  refused "the bootloader says that this tablet is 'SM-X910"
}

good_switches() {
  local n
  nixos "a switch writes and saves the boot set"
  hook
  [ "$rc" -eq 0 ] || fail "the hook returned $rc"
  boot_set_is "$NEW" || fail "the boot set is not the new one"
  writes_are_durable none || fail "a write or a rename has no fsync or flush"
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
    new_images "$n"
    hook
    [ "$rc" -eq 0 ] || fail "the hook returned $rc"
    [ "$(cat "$r/fake/writes")" = /dev/sda23 ] || fail "it wrote more than dtbo"
  done
  [ "$(saved_sets "$r/var/lib/tabs9u" | wc -l)" = 3 ] || fail "there are not three saved sets"
  printf 3 | cmp -n 1 - "$(saved_sets "$r/var/lib/tabs9u" | tail -n 1)/dtbo.img" || fail "the newest set is gone"
  ok
  case_name="the set just saved stays when the clock goes back"
  echo 1000000000 > "$r/fake/date"
  new_images 5
  hook
  [ "$rc" -eq 0 ] || fail "the hook returned $rc"
  [ -d "$r/var/lib/tabs9u/tabs9u-boot-1000000001" ] || fail "the set just saved is gone"
  [ "$(saved_sets "$r/var/lib/tabs9u" | wc -l)" = 3 ] || fail "there are not three saved sets"
  ok
}

guards() {
  nixos "refuses another board"; printf 'samsung,gts9\0qcom,sm8550\0' > "$r/proc/device-tree/compatible"
  refused 'the device tree is not samsung,gts9uwifi'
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
  nixos "refuses a full disk"
  at copy-boot.img 'echo "dd: No space left on device" >&2; exit 1'
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'ERROR: cannot save boot .*No space left'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  goes_back_to 9
  ok
  nixos "a signal before the first write stops the hook"; at getro-sda23 'kill -HUP "$pid"'
  refused 'a signal stopped the switch hook'
  nixos "refuses a second switch at the same time"
  mkdir -p "$r/var/lib/tabs9u"
  exec 8>"$r/var/lib/tabs9u/lock"; flock 8
  refused 'another switch or restore writes the boot set now'
  exec 8>&-
}

failed_writes() {
  local set
  nixos "the third boot write fails and the old set comes back"; echo 3 > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'ERROR: cannot write vendor_boot'
  says 'previous set restored'
  goes_back_to 9
  boot_set_is "$OLD" || fail "the old boot set is not back"
  ok

  mixed_tablet "the printed command repairs a mixed set"
  hook_was_refused_as_mixed
  command=$(sed -n 's/.*DO NOT REBOOT\. Run: bash //p' "$r/log")
  exec 8>"$r/var/lib/tabs9u/lock"; flock 8
  : > "$r/fake/writes"
  in_nixos "$command"
  [ "$rc" -ne 0 ] || fail "restore.sh ignored the lock of the hook"
  says 'a switch writes the boot set now'
  [ ! -s "$r/fake/writes" ] || fail "restore.sh wrote to a partition"
  exec 8>&-
  # The same set from a card must also clear the marker of the hook.
  mkdir "$r/run/card"
  cp -R --sparse=always "$(saved_sets "$r/var/lib/tabs9u")" "$r/run/card/"
  in_nixos "/run/card/$(basename "$(saved_sets "$r/var/lib/tabs9u")")/restore.sh"
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ ! -e "$r/var/lib/tabs9u/unfinished" ] || fail "the unfinished marker is still there"
  ok

  nixos "after a power loss the way back is the set from before it"
  at write-2 'garbage; kill -9 "$pid"; exit 1'
  hook
  [ "$rc" -eq 137 ] || fail "the hook was not killed, but returned $rc"
  if boot_set_is "$OLD"; then fail "the test did not leave a mixed set"; fi
  set=$(saved_sets "$r/var/lib/tabs9u")
  next_run "$case_name"; echo 2 > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'An earlier write did not finish'
  says 'previous set restored'
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ "$(saved_sets "$r/var/lib/tabs9u")" = "$set" ] || fail "it saved the mixed set"
  ok

  mixed_tablet "a marker is stale when the tablet has the set of the booted system"
  # Somebody wrote the set of generation 8 and started it. It is not saved here.
  for part in $parts; do cp --sparse=always "$OTHER/$part.img" "$(node_of "$part")"; done
  booted_is 8
  echo 3 > "$r/fake/dd-fail"
  hook
  says 'previous set restored'
  boot_set_is "$OTHER" || fail "it restored an older set"
  goes_back_to 8
  ok
}
hook_was_refused_as_mixed() {
  : > "$r/fake/writes"
  echo 1 > "$r/fake/getro/sda23"
  hook
  rm "$r/fake/getro/sda23"
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'ERROR: dtbo is read-only'
  says 'STOPPED\. MIXED BOOT SET\. DO NOT REBOOT\. Run: bash '
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  goes_back_to 9
}

# The printed command must select a system that belongs to the boot set.
ways_back() {
  nixos "goes back to the booted generation, not to a newer one with the same set"
  vbmeta_flags '\0\0\0\0'
  refused 'vbmeta has flags'
  goes_back_to 9
  nixos "does not go back to a booted generation with another set"; booted_is 8
  vbmeta_flags '\0\0\0\0'
  refused 'vbmeta has flags'
  goes_back_to 10
  nixos "finds the generation of a restored set"; booted_is 8
  echo 3 > "$r/fake/dd-fail"
  hook
  says 'previous set restored'
  goes_back_to 10
  ok
  nixos "does not name the system that failed"
  vbmeta_flags '\0\0\0\0'
  hook /run/systems/9
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  goes_back_to 10
  ok
  nixos "warns when no installed system belongs to the boot set"
  rm "$r"/run/systems/{9,10}/tabs9u-images
  echo 3 > "$r/fake/dd-fail"
  hook
  [ "$rc" -ne 0 ] || fail "the hook returned 0"
  says 'WARNING: no other installed system belongs to this boot set'
  says "nix-env --profile $profiles/system --set /run/systems/9$"
  says "$profiles/system/bin/switch-to-configuration boot$"
  ok
}

good_switches
model_sources
guards
failed_writes
ways_back
echo "hook: $passed cases passed"
