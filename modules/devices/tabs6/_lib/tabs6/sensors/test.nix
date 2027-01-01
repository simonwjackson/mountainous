# tabs6-sensors.service under the real systemd, with the real copy from two
# partitions. The DSP, hexagonrpcd, ssccli and the proxy are stand-ins.
{ pkgs, inputs }:
let
  libssc = pkgs.writeShellScriptBin "ssccli" ''
    if [ -e "/run/fake/$2" ]; then echo "$2 sensor measurement: X=0 Y=9.8 Z=0"; else echo "no $2"; exit 1; fi
  '';
  hexagonrpc = pkgs.writeShellScriptBin "hexagonrpcd" ''
    while [ "$1" != -R ]; do shift; done
    cat "$2/sensors/registry/lsm6dso_0.json" > /dev/null || exit 1
    if echo x 2> /dev/null > "$2/sensors/registry/lsm6dso_0.json"; then echo "the registry copy is writable"; fi
    exec sleep infinity
  '';
  iio-sensor-proxy = pkgs.writeTextDir "lib/systemd/system/iio-sensor-proxy.service" ''
    [Service]
    ExecStart=${pkgs.coreutils}/bin/sleep infinity
  '';
  partition = name: files: pkgs.runCommand "${name}.img" { nativeBuildInputs = [ pkgs.e2fsprogs ]; } ''
    mkdir root; cd root
    ${files}
    cd ..
    truncate -s 32M $out
    mkfs.ext4 -q -L ${name} -d root $out
    # A journal that wants a replay: a plain read-only mount would write.
    debugfs -w -R 'feature needs_recovery' $out
  '';
  vendor = partition "vendor" ''
    mkdir -p etc/sensors/config
    echo '{}' > etc/sensors/config/sm8150_lsm6dso_0.json; echo cfg > etc/sensors/sns_reg_config
  '';
  persist = partition "persist" ''
    mkdir -p sensors/registry/registry; echo '{}' > sensors/registry/registry/lsm6dso_0.json
  '';
in
pkgs.testers.runNixOSTest {
  name = "tabs6-sensors";
  nodes.machine = {
    imports = [ ./default.nix ];
    _module.args.inputs = inputs;
    mountainous.tabs6.sensors = {
      enable = true;
      programs = import ./programs.nix { inherit pkgs inputs; packages = { inherit libssc hexagonrpc iio-sensor-proxy; }; };
    };
    boot.kernelModules = [ "loop" ];
    services.udev.extraRules = ''KERNEL=="hpet", SYMLINK+="fastrpc-sdsp"'';
    systemd.services.tabs6-sensors.environment.TABS6_REMOTEPROC = "/run/fake/remoteproc";
    systemd.services.tabs6-boot-good.serviceConfig = { Type = "exec"; ExecStart = "${pkgs.coreutils}/bin/sleep 15"; };
  };
  testScript = ''
    def show(name, unit="tabs6-sensors"):
        return machine.succeed(f"systemctl show -P {name} {unit}").strip()

    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        "mkdir -p /run/fake/remoteproc/remoteproc0 /dev/disk/by-partlabel /root/p",
        "echo slpi > /run/fake/remoteproc/remoteproc0/name; echo running > /run/fake/remoteproc/remoteproc0/state",
        "touch /run/fake/accelerometer /run/fake/light",
        "cp ${vendor} /root/p/vendor; cp ${persist} /root/p/persist; chmod 600 /root/p/*",
        "ln -s $(losetup -f --show /root/p/vendor) /dev/disk/by-partlabel/vendor",
        "ln -s $(losetup -f --show /root/p/persist) /dev/disk/by-partlabel/persist",
        "sha256sum /root/p/* > /root/before",
    )
    with subtest("nothing runs by itself, also when udev asks for the proxy"):
        machine.succeed("systemctl start iio-sensor-proxy")
        assert show("ActiveState", "iio-sensor-proxy") == "inactive"

    with subtest("it waits for the acceptance of the system, then starts all"):
        machine.succeed("systemctl start tabs6-boot-good; sleep 8")
        machine.fail("test -e /run/tabs6-sensors/files")
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-sensors) = active", timeout=90)
        assert show("ActiveState", "iio-sensor-proxy") == "active"
        machine.succeed("test -e /run/tabs6-sensors/light; test ! -e /var/lib/tabs6-sensors/started")
        machine.succeed("udevadm info /dev/fastrpc-sdsp >&2; journalctl -u tabs6-sensors -o cat >&2")
        machine.fail("journalctl -u tabs6-sensors | grep writable")

    with subtest("the partitions are as they were, and nothing is left mounted"):
        machine.succeed("sync; sha256sum -c /root/before")
        machine.fail("findmnt -t ext4 | grep tabs6")
        machine.succeed("test $(losetup --list --noheadings | wc -l) = 2")

    with subtest("the DSP crashes: the proxy goes and comes back; no light this time"):
        machine.succeed("rm /run/fake/light; systemctl kill -s KILL --kill-whom=main tabs6-sensors")
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState iio-sensor-proxy) = inactive", timeout=10)
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-sensors) = active", timeout=90)
        assert show("ActiveState", "iio-sensor-proxy") == "active"
        machine.fail("test -e /run/tabs6-sensors/light")

    with subtest("no accelerometer: no proxy, and hexagonrpcd stays"):
        machine.succeed("rm /run/fake/accelerometer; systemctl kill -s KILL --kill-whom=main tabs6-sensors")
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-sensors) = active", timeout=120)
        assert show("ActiveState", "iio-sensor-proxy") == "inactive"

    with subtest("the fourth start of a day does not happen"):
        machine.succeed("systemctl kill -s KILL --kill-whom=main tabs6-sensors")
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-sensors) = failed", timeout=60)
        machine.sleep(20)
        assert show("ActiveState") == "failed"

    with subtest("a tablet that died in the first seconds starts without the sensors"):
        machine.succeed("touch /run/fake/accelerometer /var/lib/tabs6-sensors/started; systemctl reset-failed tabs6-sensors")
        machine.execute("systemctl start tabs6-sensors")
        machine.sleep(3)
        assert show("ActiveState") == "inactive", show("ActiveState")
        machine.succeed("journalctl -u tabs6-sensors | grep -q 'did not survive'")
  '';
}
