# Take the NVMe out of a Towada pool that uses it, on virtual disks: the exact
# commands of docs/operations/towada-fast-leave.md. A power loss after any step
# must still mount the pool, under the old configuration until the switch and
# under the new one after it, with every file intact.
{ pkgs, towadaModule }:
pkgs.testers.runNixOSTest {
  name = "towada-fast-leave";
  nodes.machine =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [ towadaModule ];
      virtualisation.emptyDiskImages = [
        1024
        1024
        1024
        512
      ];
      virtualisation.memorySize = 2048;
      virtualisation.fileSystems = config.mountainous.features.towada.mounts;
      system.switch.enable = true;
      users.groups.media.gid = 390;
      services.udev.extraRules = lib.concatStrings (
        lib.mapAttrsToList
          (kernel: id: ''
            KERNEL=="${kernel}", SYMLINK+="disk/by-id/fx-${id}"
          '')
          {
            vdb = "00";
            vdc = "01";
            vdd = "02";
            vde = "nvme";
          }
      );
      mountainous.features.towada = {
        enable = true;
        uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0002";
        idPrefix = "fx-";
        idSuffix = "";
        admissionTimeout = 15;
        fast = {
          path = "/dev/disk/by-id/fx-nvme";
          label = "nvme.0";
          joined = true;
        };
        members = {
          "00" = "00";
          "01" = "01";
          "02" = "02";
        };
      };
      # The configuration Unzen switches to once the NVMe has left.
      specialisation.left.configuration.mountainous.features.towada.fast = lib.mkForce null;
    };
  testScript = ''
    pool = "/srv/lakes/towada"
    nvme = "/dev/disk/by-id/fx-nvme"
    uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0002"
    options = f"/sys/fs/bcachefs/{uuid}/options"
    hdds = ["towada.00", "towada.01", "towada.02"]

    # Fails unless the NVMe holds no btree, user or cached data.
    prove_empty = (
        f"bcachefs fs usage -a {pool} | awk '"
        "/\\(device [0-9]+\\):/ { on = /^nvme\\./ } "
        "on && $1 ~ /^(btree|user|cached|parity|stripe):$/ { n++; if ($2 != 0 || $3 != 0) bad = 1; print } "
        "END { exit !(n == 5 && !bad) }'"
    )

    def labels():
        return sorted(machine.succeed(f"cat /sys/fs/bcachefs/{uuid}/dev-*/label").split())

    def option(name):
        return machine.succeed(f"cat {options}/{name}").strip()

    def intact():
        machine.succeed(f"cd {pool} && sha256sum --quiet -c /root/manifest.sha256")

    def power_loss(expected):
        machine.succeed("sync")
        machine.crash()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.succeed("systemctl start srv-lakes-towada.mount")
        assert labels() == expected, labels()
        intact()

    def leave():
        machine.succeed(f"bcachefs set-fs-option --foreground_target=towada --promote_target=none {pool}")
        assert option("foreground_target") == "towada" and option("promote_target") == "none"
        power_loss(["nvme.0", *hdds])
        assert option("foreground_target") == "towada" and option("promote_target") == "none"
        machine.succeed(f"timeout 300 bcachefs device evacuate {nvme}")
        print(machine.succeed(prove_empty))

    def use_nvme():
        machine.succeed(f"bcachefs set-fs-option --foreground_target=nvme --promote_target=nvme {pool}")
        machine.succeed(f"cat {pool}/media/* > /dev/null; sync")

    machine.wait_for_unit("multi-user.target")
    machine.succeed("udevadm settle")

    with subtest("a pool with the NVMe in front holds its btree and cached reads"):
        machine.succeed("towada-convert format 00 01 02 --confirm wipe-00-01-02")
        machine.succeed(f"mount -t bcachefs /dev/disk/by-id/fx-00 {pool}")
        machine.succeed("towada-convert add-fast --confirm wipe-fx-nvme")
        machine.succeed(
            f"mkdir {pool}/photos {pool}/media",
            f"bcachefs set-file-option --data_replicas=2 {pool}/photos",
            f"for i in $(seq 20); do head -c 4M /dev/urandom > {pool}/media/$i; head -c 1M /dev/urandom > {pool}/photos/$i; done",
            f"cd {pool} && sha256sum media/* photos/* > /root/manifest.sha256; sync",
            f"umount {pool}",
            "systemctl start srv-lakes-towada.mount",
        )
        machine.succeed(f"timeout 300 bcachefs reconcile wait {pool}")
        use_nvme()
        assert labels() == ["nvme.0", *hdds], labels()
        print(machine.succeed(f"bcachefs fs usage -a {pool}"))
        machine.fail(prove_empty)

    with subtest("evacuated, not removed: a power loss still mounts, and the NVMe can come back"):
        leave()
        power_loss(["nvme.0", *hdds])
        machine.succeed(prove_empty)
        machine.succeed(f"bcachefs device set-state rw {nvme}")
        use_nvme()
        intact()

    with subtest("removed under the old configuration: its stale superblock still admits the pool"):
        leave()
        machine.succeed(f"bcachefs device remove {nvme}")
        assert labels() == hdds, labels()
        intact()
        assert machine.succeed(f"blkid -p -o value -s UUID {nvme}").strip() == uuid
        power_loss(hdds)

    with subtest("the removed NVMe can be added again"):
        machine.succeed(f"wipefs --all {nvme}", f"bcachefs device add --label=nvme.0 {pool} {nvme}")
        use_nvme()
        power_loss(["nvme.0", *hdds])

    with subtest("the switch after the removal keeps the pool mounted and expects only the disks"):
        leave()
        machine.succeed(f"bcachefs device remove {nvme}")
        machine.succeed(f"echo open > {pool}/held; tail -f {pool}/held >/dev/null 2>&1 & echo $! > /root/holder")
        machine.succeed("/run/current-system/specialisation/left/bin/switch-to-configuration test")
        machine.succeed(f"kill -0 $(cat /root/holder); mountpoint -q {pool}; kill $(cat /root/holder)")
        assert machine.succeed("cat /etc/towada/members").split() == hdds

    def remount():
        machine.succeed("systemctl stop srv-lakes-towada.mount towada-admission")
        machine.succeed("systemctl start srv-lakes-towada.mount")
        assert labels() == hdds, labels()
        intact()

    with subtest("new configuration: mounts with the removed NVMe plugged in, and with it pulled"):
        remount()
        machine.succeed("systemctl stop srv-lakes-towada.mount towada-admission")
        machine.succeed("echo 1 > $(readlink -f /sys/block/vde/device)/../remove; udevadm settle")
        machine.fail(f"test -e {nvme}")
        remount()
        machine.succeed(f"bcachefs scrub {pool}")

    with subtest("the old configuration refuses the pool once the NVMe is pulled"):
        old = machine.succeed(
            "sed -n 's/^ExecStart=//p' /run/booted-system/etc/systemd/system/towada-admission.service"
        ).strip()
        assert "fx-nvme" in machine.fail(f"{old} 2>&1")
  '';
}
