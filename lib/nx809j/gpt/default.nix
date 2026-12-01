# The LUN 0 partition-table change (nx809j-gpt.py) and its check.
#
# The check runs on a synthetic LUN 0 built from the real table's log
# (gpt.txt): a sparse 1 TB file with 4096-byte sectors, attached in a VM to a
# loop device with 4096-byte logical blocks, so gdisk reads it the way it
# would read the phone's LUN 0. It proves:
#   - the change: only userdata's end and the new esp and linux entries;
#   - gdisk/sgdisk and sfdisk accept the old and the new table;
#   - every forbidden difference is refused (tamper.py);
#   - an already changed table and a table that is not the logged one are
#     refused.
{
  pkgs,
  gptTxt,
}:
let
  tool = pkgs.writeShellApplication {
    name = "nx809j-gpt";
    runtimeInputs = [ pkgs.python3 ];
    text = ''exec python3 ${./nx809j-gpt.py} "$@"'';
  };
  vm = pkgs.vmTools.override {
    rootModules = [
      "virtio_pci"
      "virtio_mmio"
      "virtio_blk"
      "virtio_balloon"
      "virtio_rng"
      "ext4"
      "virtiofs"
      "crc32c"
      "loop"
    ];
  };
  sector = 4096;
  # The check itself, a separate script so that errexit holds in it.
  body = pkgs.writeShellScript "nx809j-gpt-check-body" ''
    set -euo pipefail
    G="python3 ${./.}/nx809j-gpt.py"
    T="python3 ${./.}/tamper.py"
    cd /tmp
    mkdir old new
    $G synth --gpt-txt ${gptTxt} --out old > $out/synthetic.txt
    $G build --synthetic --primary old/primary.bin --backup old/backup.bin \
      --gpt-txt ${gptTxt} --out new > $out/build.txt
    cp new/diff.txt $out/diff.txt

    # Sparse LUN 0: backup header LBA + 1 sectors of ${toString sector} bytes.
    backup_lba=$(grep -o 'backup header LBA [0-9]*' $out/synthetic.txt | grep -o '[0-9]*$')
    first_backup=$(( $(grep -o 'usable LBA [0-9]*-[0-9]*' $out/synthetic.txt | grep -o '[0-9]*$') + 1 ))

    disk() { # disk <dir> <file>: lay the table on a fresh sparse LUN
      rm -f "$2"
      truncate -s $(( (backup_lba + 1) * ${toString sector} )) "$2"
      dd if="$1/primary.bin" of="$2" bs=${toString sector} conv=notrunc status=none
      dd if="$1/backup.bin" of="$2" bs=${toString sector} seek=$first_backup conv=notrunc status=none
    }
    report() { # report <image> <name>: what gdisk and sfdisk see
      dev=$(losetup --sector-size ${toString sector} --find --show --read-only "$1")
      [ "$(blockdev --getss "$dev")" = ${toString sector} ]
      sgdisk -v "$dev" > "$out/$2.verify"
      grep -q 'No problems found' "$out/$2.verify"
      sgdisk -p "$dev" | grep -v '^Disk /dev/loop' > "$out/$2.print"
      n=$(sgdisk -p "$dev" | awk '/^ +[0-9]+ /{print $1}')
      for i in $n; do echo "== $i"; sgdisk -i "$i" "$dev"; done > "$out/$2.info"
      sfdisk --dump "$dev" > "$out/$2.sfdisk"
      losetup -d "$dev"
    }
    modprobe loop || true
    disk old lun0.img; report lun0.img before
    disk new lun0.img; report lun0.img after
    cat $out/before.print $out/after.print

    # The before/after diff that gdisk sees: only userdata (12) changes,
    # and 13 (esp) and 14 (linux) appear.
    diff $out/before.info $out/after.info > $out/gdisk.diff || true
    cat $out/gdisk.diff
    # Partitions 1-11 have identical gdisk records; 12 differs only in its end.
    csplit -s -z -f before. $out/before.info '/^== /' '{*}'
    csplit -s -z -f after. $out/after.info '/^== /' '{*}'
    for i in $(seq -w 00 10); do cmp before.$i after.$i; done
    diff before.11 after.11 | grep '^[<>]' | grep -v 'Last sector\|Partition size' && exit 1
    grep -q "Partition name: 'esp'" after.12
    grep -q "Partition GUID code: C12A7328-F81F-11D2-BA4B-00A0C93EC93B" after.12
    grep -q 'Partition size: 262144 sectors (1024.0 MiB)' after.12
    grep -q "Partition name: 'linux'" after.13
    grep -q 'Partition size: 16777216 sectors (64.0 GiB)' after.11
    [ ! -e before.12 ]

    $G verify --old-primary old/primary.bin --old-backup old/backup.bin \
      --new-primary new/primary.bin --new-backup new/backup.bin | tee $out/verify.txt

    # Refusals.
    for c in other-start other-type other-uid other-attrs other-name userdata-start \
             esp-size linux-short extra-entry disk-guid last-usable; do
      $T $c new t-$c
      if $G verify --old-primary old/primary.bin --old-backup old/backup.bin \
          --new-primary t-$c/primary.bin --new-backup t-$c/backup.bin 2>> $out/refusals.txt; then
        echo "verify accepted the forbidden change $c"; exit 1
      fi
      echo "refused: $c" >> $out/refusals.txt
    done
    if $G build --synthetic --primary new/primary.bin --backup new/backup.bin \
        --gpt-txt ${gptTxt} --out again 2>> $out/refusals.txt; then
      echo "build accepted an already changed table"; exit 1
    fi
    if $G build --primary old/primary.bin --backup old/backup.bin \
        --gpt-txt ${gptTxt} --out again 2>> $out/refusals.txt; then
      echo "build accepted a table whose CRCs differ from the logged ones"; exit 1
    fi
    cat $out/refusals.txt
    echo "nx809j-gpt check passed"
  '';
  # The VM's console does not reach the build log, and a failing command in
  # it ends the VM without an exit code (vmTools runs the builder with
  # errexit). So the VM records its log and status in $out and
  # always succeeds; `check` below fails the build on a non-zero status.
  inVm = vm.runInLinuxVM (
    pkgs.runCommand "nx809j-gpt-check-vm"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.gptfdisk
          pkgs.util-linux
          pkgs.diffutils
          pkgs.gnugrep
          pkgs.coreutils
          pkgs.kmod
        ];
        memSize = 1024;
      }
      ''
        mkdir -p $out
        export out
        ${pkgs.runtimeShell} ${body} > $out/log 2>&1 && status=0 || status=$?
        echo $status > $out/status
      ''
  );
  check = pkgs.runCommand "nx809j-gpt-check" { } ''
    cat ${inVm}/log
    [ "$(cat ${inVm}/status)" = 0 ]
    ln -s ${inVm} $out
  '';
in
{
  inherit tool check inVm;
}
