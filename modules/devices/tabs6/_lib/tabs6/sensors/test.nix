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
    echo '{}' > etc/sensors/config/sm8150_lsm6dso_0.json
    # As Samsung's: one file for some revisions, with its commas missing and too many.
    orient() { printf '{"config":{"soc_id":["361"],\n"revision":[%s],},\n"lsm6dso_0_platform":{"owner":"x"\n".orient":{"owner":"x","x":{"type":"str","data":"%s"}}}}' "$1" "$2"; }
    orient '"0"' -y > etc/sensors/config/msmnile_lsm6dso_0.json
    orient '"4","5","6","7"' -x > etc/sensors/config/msmnile_lsm6dso_4.json
    echo cfg > etc/sensors/sns_reg_config
  '';
  persist = partition "persist" ''
    mkdir -p sensors/registry/registry; echo '{}' > sensors/registry/registry/lsm6dso_0.json
    echo '{"lsm6dso_0_platform.orient":{"owner":"x","x":{"type":"str","data":"-x"}}}' > sensors/registry/registry/lsm6dso_0_platform.orient
  '';
  # libssc's own stand-in for the DSP, which also answers the lookup of all sensors here.
  python = pkgs.python3.withPackages (p: [ p.protobuf ]);
  # nixpkgs offers it for ARM only; the library is plain C over sockets.
  qrtr = pkgs.qrtr.overrideAttrs (old: { meta = old.meta // { platforms = pkgs.lib.platforms.linux; }; });
  mock = pkgs.runCommand "ssc-mock" { nativeBuildInputs = [ pkgs.protobuf ]; } ''
    mkdir -p $out/qrtr/_build/lib
    cp -r --no-preserve=mode ${pkgs.libssc.src}/mocking/ssc_server $out/ssc_server
    protoc --proto_path=${pkgs.libssc.src}/data --python_out=$out/ssc_server ${pkgs.libssc.src}/data/*.proto
    for f in $out/ssc_server/*.py; do
      sed -i -E 's/^import (ssc_[a-z_]+_pb2)/import ssc_server.\1/' $f
    done
    ln -s ${pkgs.lib.getLib qrtr}/lib/libqrtr.so* $out/qrtr/_build/lib/
    sed "s#@LIBSSC_MOCKING_PYTHON_BUILD_PATH@#$out#; s/@VERSION@/test/; /^import gi$/d" \
      $out/ssc_server/ssc-server.in > $out/server.py
    substituteInPlace $out/ssc_server/ssc.py \
      --replace-fail "        suid_response.data_type = data_type
    " "        suid_response.data_type = data_type
            for entry in data if not data_type else []:
                suid_response.uid.append(SscCommon.SscUid(high=int(entry['sensor']['uid_high'], 16), low=int(entry['sensor']['uid_low'], 16)))
    "
  '';
  # Like the Tab S6's DSP, which lists only its lookup sensor.
  mockAlone = pkgs.runCommand "ssc-mock-alone" { } ''
    cp -r --no-preserve=mode ${mock} $out
    sed -i "s#${mock}#$out#" $out/server.py
    sed -i "s/for entry in data if not data_type else \[\]:/for entry in [{'sensor': {'uid_high': 'abababababababab', 'uid_low': 'abababababababab'}}] if not data_type else []:/" $out/ssc_server/ssc.py
    grep -q abababababababab $out/ssc_server/ssc.py
  '';
  # The DSP's view of the files, from the real hexagonrpcd with our patches.
  dspView = pkgs.runCommandCC "dsp-view" { } ''
    cp -r --no-preserve=mode ${(import ./programs.nix { inherit pkgs inputs; }).hexagonrpc.src} src; cd src
    ${pkgs.lib.concatMapStrings (p: "patch -p1 < ${p}\n") (import ./programs.nix { inherit pkgs inputs; }).hexagonrpc.patches}
    cat > view.c <<'C'
    #include <stdio.h>
    #include <string.h>
    #include "hexagonfs.h"
    #include "rpcd_builder.h"
    int main(int argc, char **argv)
    {
    	struct hexagonfs_fd *fds[HEXAGONFS_MAX_FD] = { 0 };
    	char text[64] = "";
    	int root = hexagonfs_open_root(fds, construct_root_dir(argv[1], "sdsp"));
    	int fd = hexagonfs_openat(fds, root, root, argv[2]);

    	if (fd < 0) {
    		puts(strerror(-fd));
    		return 1;
    	}
    	if (hexagonfs_read(fds, fd, sizeof(text) - 1, text) < 0)
    		return 2;
    	printf("%s", text);
    	return 0;
    }
    C
    mkdir -p $out/bin
    $CC -D_GNU_SOURCE -Ihexagonrpcd -Iinclude -o $out/bin/dsp-view view.c hexagonrpcd/hexagonfs*.c hexagonrpcd/rpcd_builder.c
  '';
  tablet = light: {
    imports = [ ./default.nix ];
    _module.args.inputs = inputs;
    mountainous.tabs6.sensors = {
      enable = true;
      light.enable = light;
      programs = import ./programs.nix { inherit pkgs inputs; packages = { inherit libssc hexagonrpc iio-sensor-proxy; }; };
    };
    boot.kernelModules = [ "loop" ];
    services.udev.extraRules = ''KERNEL=="hpet", SYMLINK+="fastrpc-sdsp"'';
    systemd.services.tabs6-sensors.environment.TABS6_REMOTEPROC = "/run/fake/remoteproc";
    systemd.services.tabs6-boot-good.serviceConfig = { Type = "exec"; ExecStart = "${pkgs.writeShellScript "boot-good" "sleep 15; [ -e /run/fake/reject ] || touch /run/tabs6-accepted"}"; };
  };
in
pkgs.testers.runNixOSTest {
  name = "tabs6-sensors";
  nodes.dsp = { boot.kernelModules = [ "qrtr" ]; environment.systemPackages = [ python ]; };
  nodes.machine = tablet true;
  nodes.rotation = tablet false;
  testScript = ''
    with subtest("the DSP lists its sensors, and one sends its events"):
        types = "${python}/bin/python3 -B ${./ssc-types.py}"
        dsp.wait_for_unit("multi-user.target")
        assert "no sensor service" in dsp.fail(f"{types} 2>&1")
        dsp.succeed("systemd-run --unit=mock ${python}/bin/python3 -B -u ${mock}/server.py")
        dsp.wait_until_succeeds("journalctl -u mock | grep 'Waiting for'", timeout=20)
        out = dsp.succeed(f"{types} >&2; {types}")
        assert "light-mock" in out and "NOT available" in out, out
        out = dsp.succeed(f"{types} --watch ambient_light")
        assert "1025 5.0 42.0 3" in out, out
        assert "does not offer" in dsp.fail(f"{types} --watch auto_brightness 2>&1")
        dsp.succeed("systemctl stop mock; systemd-run --unit=alone ${python}/bin/python3 -B -u ${mockAlone}/server.py")
        dsp.wait_until_succeeds("journalctl -u alone | grep 'Waiting for'", timeout=20)
        out = dsp.succeed(f"{types}")
        assert "light: ambient_light\n" in out and "light-mock" in out and "accelerometer-mock" in out, out
        dsp.shutdown()

    def show(name, unit="tabs6-sensors"):
        return machine.succeed(f"systemctl show -P {name} {unit}").strip()

    def prepare(tablet):
        tablet.wait_for_unit("multi-user.target")
        tablet.succeed(
            "mkdir -p /run/fake/remoteproc/remoteproc0 /dev/disk/by-partlabel /root/p",
            "echo slpi > /run/fake/remoteproc/remoteproc0/name; echo running > /run/fake/remoteproc/remoteproc0/state",
            "touch /run/fake/accelerometer /run/fake/light",
            "cp ${vendor} /root/p/vendor; cp ${persist} /root/p/persist; chmod 600 /root/p/*",
            "ln -s $(losetup -f --show /root/p/vendor) /dev/disk/by-partlabel/vendor",
            "ln -s $(losetup -f --show /root/p/persist) /dev/disk/by-partlabel/persist",
            "sha256sum /root/p/* > /root/before",
        )

    with subtest("rotation alone: the light sensor is not even asked, also when it would answer"):
        prepare(rotation)
        rotation.succeed("systemctl start tabs6-boot-good")
        rotation.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-sensors) = active", timeout=90)
        rotation.succeed("test $(systemctl show -P ActiveState iio-sensor-proxy) = active")
        rotation.succeed("test -e /run/tabs6-sensors/ready; test ! -e /run/tabs6-sensors/light")
        rotation.fail("journalctl -u tabs6-sensors | grep -i light")
        view = "${dspView}/bin/dsp-view /run/tabs6-sensors/files"
        revision = "/sys/class/sensors/ssc_core/ssc_hw_rev"
        assert rotation.succeed(f"{view} {revision}") == "6\n"
        assert rotation.succeed(f"{view} /sys/devices/soc0/soc_id") == "361\n"
        assert "No such file" in rotation.fail(f"{view} {revision.replace('hw_rev', 'mode')}")
        rotation.succeed("rm -r /run/tabs6-sensors/files/ssc_core")
        assert "No such file" in rotation.fail(f"{view} {revision}")
        rotation.succeed("sync; sha256sum -c /root/before")
        rotation.shutdown()

    prepare(machine)
    with subtest("nothing runs by itself, also when udev asks for the proxy"):
        machine.succeed("systemctl start iio-sensor-proxy")
        assert show("ActiveState", "iio-sensor-proxy") == "inactive"

    with subtest("a rejected system starts no sensors"):
        machine.succeed("touch /run/fake/reject; systemctl start tabs6-boot-good")
        machine.wait_until_succeeds("test $(systemctl show -P ActiveState tabs6-boot-good) = inactive", timeout=40)
        machine.sleep(3)
        assert show("ActiveState") == "inactive", show("ActiveState")
        assert show("ConditionResult") == "no", show("ConditionResult")
        machine.succeed("rm /run/fake/reject")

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
