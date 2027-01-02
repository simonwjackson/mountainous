# The script under the real systemd and udev, with stand-ins for the tablet's tree,
# modprobe and the two V4L tools. It proves the order and the clean-up, not the camera.
{ pkgs }:
let
  fake = name: text: pkgs.writeShellScriptBin name ''
    PATH=${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin
    echo "${name} $*" >> /tree/calls
    ${text}
  '';
  tools = pkgs.symlinkJoin {
    name = "fake-tools";
    paths = [
      (fake "modprobe" ''
        if [ "$1" = -r ]; then
          [ ! -e /tree/stuck ] || exit 1
          rmdir /tree/sys/module/$2; rm -rf /tree/sys/bus/i2c/drivers/$2; exit 0
        fi
        mkdir -p /tree/sys/module/$1
        if [ $1 = s5k5e9 ] && [ ! -e /tree/nosensor ]; then mkdir -p /tree/sys/bus/i2c/drivers/s5k5e9/7-0010; fi
      '')
      (fake "media-ctl" ''
        case "$*" in
          *-p*) echo "driver          qcom-camss"; echo "- entity 1: msm_csiphy2 (2 pads, 4 links, 0 routes)"; echo "- entity 90: s5k5e9 7-0010 (1 pad, 1 link, 0 routes)" ;;
          *-e*) echo /tree/dev/node ;;
        esac
      '')
      (fake "v4l2-ctl" ''
        case "$*" in
          *--get-fmt*) echo "	Bytes per Line : 3248" ;;
          *--stream-to*) [ ! -e /tree/noframe ] || sleep 60; cp /tree/raw "''${@: -1}" 2>/dev/null || for a; do case "$a" in --stream-to=*) cp /tree/raw "''${a#*=}" ;; esac; done ;;
        esac
      '')
    ];
  };
  frame = pkgs.writeText "frame.py" ''
    import sys
    # Left half red, right half grey, GRBG, 3248 bytes a line.
    w, h, stride = 2592, 1944, 3248
    def pack(px):
        out = bytearray()
        for i in range(0, w, 4):
            p = px[i:i + 4]
            out += bytes(v >> 2 for v in p) + bytes([sum((v & 3) << (2 * k) for k, v in enumerate(p))])
        return bytes(out) + bytes(stride - len(out))
    half = w // 4
    grey, dim, lit = 501, 101, 803
    top = pack([dim, lit] * half + [grey, grey] * half)
    bottom = pack([dim, dim] * half + [grey, grey] * half)
    open(sys.argv[1], "wb").write((top + bottom) * (h // 2))
  '';
  look = pkgs.writeText "look.py" ''
    import struct, sys, zlib
    b = open(sys.argv[1], "rb").read()
    w, h = struct.unpack(">II", b[16:24]); assert (w, h) == (1296, 972)
    n = struct.unpack(">I", b[33:37])[0]; px = zlib.decompress(b[41:41 + n])
    at = lambda x, y: tuple(px[y * (w * 3 + 1) + 1 + x * 3:][:3])
    left, right = at(100, 500), at(1200, 500)
    print(left, right)
    assert left[0] > 2 * left[1] and left[0] > 2 * left[2]
    assert abs(right[1] - right[2]) < 60 and right[1] > 200
  '';
in
pkgs.testers.runNixOSTest {
  name = "tabs6-camera-try";
  nodes.machine = { config, ... }: {
    imports = [ ./default.nix ];
    environment.etc.try.source = pkgs.runCommand "try" { } ''
      sed 's#^export PATH=#&${tools}/bin:#' ${config.system.build.tabs6CameraTry} > $out
      chmod +x $out
    '';
    environment.systemPackages = [ pkgs.python3 ];
    systemd.settings.Manager.DefaultEnvironment = "TABS6_ROOT=/tree";
  };
  testScript = ''
    r = "TABS6_ROOT=/tree /etc/try"
    machine.wait_for_unit("multi-user.target")
    with subtest("another kernel: nothing happens"):
        machine.succeed("mkdir -p /tree/sys/module /tree/sys/class/remoteproc/remoteproc0 /tree/sys/class/net/wlan0/wireless /tree/dev /tree/run /tree/var/lib /tree/sys/class/regulator/regulator.9",
                        "cd /tree/sys/class; echo modem > remoteproc/remoteproc0/name; echo running > remoteproc/remoteproc0/state; echo up > net/wlan0/operstate; echo cam_vio > regulator/regulator.9/name; echo disabled > regulator/regulator.9/state",
                        "touch /tree/dev/media0; python3 ${frame} /tree/raw")
        assert "nothing done" in machine.fail(f"{r} id 2>&1")
        machine.fail("test -e /tree/calls")
        machine.succeed("mkdir -p '/tree/sys/firmware/devicetree/base/soc@0/cci@ac4b000'; printf 'okay\\0' > '/tree/sys/firmware/devicetree/base/soc@0/cci@ac4b000/status'")

    with subtest("no frame before the chip ID"):
        assert "comes first" in machine.fail(f"{r} frame 2>&1")

    with subtest("the sensor does not answer: all is unloaded"):
        machine.succeed("touch /tree/nosensor")
        out = machine.fail(f"{r} id 2>&1")
        assert "NO SENSOR" in out and "as before" in out and "id FAILED" in out, out
        machine.succeed("test -z \"$(ls /tree/sys/module)\"; test ! -e /tree/var/lib/tabs6-camera-try/passed; rm /tree/nosensor /tree/calls")

    with subtest("visit 1: bus and sensor only"):
        out = machine.succeed(f"{r} id 2>&1")
        assert "CHIP ID READ" in out and "id passed" in out and "as before" in out, out
        calls = machine.succeed("cat /tree/calls").splitlines()
        assert calls == ["modprobe i2c_qcom_cci", "modprobe s5k5e9", "modprobe -r s5k5e9", "modprobe -r i2c_qcom_cci"], calls

    with subtest("visit 2: a frame, a picture, and the nodes' rule gone"):
        out = machine.succeed(f"rm /tree/calls; {r} frame 2>&1")
        print(out)
        assert "picture: " in out and "frame passed" in out and "as before" in out, out
        calls = machine.succeed("cat /tree/calls").splitlines()
        assert [c for c in calls if "modprobe -r" in c] == [f"modprobe -r {m}" for m in ("qcom_camss", "s5k5e9", "phy_qcom_mipi_csi2", "i2c_qcom_cci")], calls
        machine.succeed("test -z \"$(ls /tree/run/udev/rules.d)\"; python3 ${look} /tree/run/tabs6-camera-try/frame.png >&2")
        assert machine.succeed("stat -c %a /tree/run/tabs6-camera-try /tree/run/tabs6-camera-try/frame.png").split() == ["700", "600"]

    with subtest("no frame comes: it says so after 20 s, and unloads"):
        out = machine.fail(f"touch /tree/noframe; {r} frame 2>&1; rc=$?; rm /tree/noframe; exit $rc")
        assert "NO FRAME" in out and "as before" in out, out

    with subtest("a module that stays: restart"):
        out = machine.fail(f"touch /tree/stuck; {r} id 2>&1")
        assert "does not go: restart" in out and "CHANGED" in out, out
        assert "restart the tablet first" in machine.fail(f"{r} id 2>&1")
        assert "id FAILED" in machine.succeed(f"{r} stage")
        machine.succeed("grep -q '^blacklist qcom_camss' /etc/modprobe.d/nixos.conf")
  '';
}
