# The start of the video decoder (../video.nix) in a virtual machine: after the audio DSP and never
# without it, once per boot, and what a switch, a sleep, a restart and a crash in the middle do.
# The hardware is a tree of files, so this says nothing about the decoder itself.
{ pkgs }:
let
  # Stands for the port's program that finds the vendor partition.
  port = pkgs.writeTextDir "packaging/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-provision" ''
    from pathlib import Path
    class ProvisionError(RuntimeError): pass
    def super_extent(name): return (0, 0, name)
    class Mount:
        def __init__(self, *a, **k): pass
        def __enter__(self): return Path("/var/vendor")
        def __exit__(self, *a): return False
  '';
  # The fake /sys of a tablet that has just started.
  prepare = pkgs.writeShellScript "fake-tablet" ''
    fake=/var/fake
    rm -rf $fake; mkdir -p $fake/class/remoteproc/remoteproc0 $fake/class/video4linux/video0 /var/vendor/firmware
    for d in 17a00000.rsc:power-controller 100000.clock-controller 1600000.interconnect interconnect-1; do
      mkdir -p "$fake/bus/platform/devices/$d"; echo 0 > "$fake/bus/platform/devices/$d/state_synced"
    done
    tree="$fake/firmware/devicetree/base/soc@0/video-codec@aa00000"; mkdir -p "$tree"
    if [ -e /var/tree-off ]; then printf 'disabled\0' > "$tree/status"; else printf 'okay\0' > "$tree/status"; fi
    echo offline > $fake/class/remoteproc/remoteproc0/state
    echo msm_vfe0_video0 > $fake/class/video4linux/video0/name
    printf '\177ELF' > /var/vendor/firmware/vpu30_4v.mbn
  '';
  modprobe = pkgs.writeShellScriptBin "modprobe" ''
    echo "$1" >> /var/fake/loaded
    if [ "$1" = videocc_sm8550 ] && [ -e /var/dsp-stops ]; then echo crashed > /var/fake/class/remoteproc/remoteproc0/state; fi
    if [ "$1" = qcom_iris ]; then
      mkdir -p /var/fake/class/video4linux/video17; echo qcom-iris-decoder > /var/fake/class/video4linux/video17/name
    fi
  '';
in
pkgs.testers.runNixOSTest {
  name = "tabs9u-video";
  node.specialArgs.inputs.gts9u = port;
  nodes.machine =
    { config, lib, pkgs, ... }:
    {
      imports = [ ../video.nix ../../sleep.nix ];
      options.mountainous.tabs9u.kernel = lib.mkOption { default = "perpetua"; };
      config = {
        mountainous.tabs9u.videoDecoder.enable = lib.mkDefault true;
        mountainous.tabs9u.sleep.guard = "/none"; # no sleep gets that far
        system.build.tabs9uGuarded = import ../../guarded.nix { inherit pkgs; };
        # With the decoder off nothing adds to this unit, so the switch has both cases.
        specialisation.off.configuration = {
          mountainous.tabs9u.videoDecoder.enable = false;
          systemd.services.tabs9u-video-decoder.enable = false;
        };
        # The real one is in ../../board.nix. Here it only waits and says that it runs.
        systemd.timers.tabs9u-adsp = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnBootSec = "60s";
        };
        systemd.services.tabs9u-adsp = {
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            sleep 10
            [ ! -e /var/dsp-fails ] || exit 1
            echo running > /var/fake/class/remoteproc/remoteproc0/state
          '';
        };
        systemd.services.fake-tablet = {
          wantedBy = [ "sysinit.target" ];
          before = [ "sysinit.target" ];
          after = [ "local-fs.target" ];
          unitConfig.DefaultDependencies = false;
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = prepare;
          };
        };
        systemd.services.tabs9u-video-decoder = {
          environment.TABS9U_TEST_SYS = "/var/fake";
          path = lib.mkBefore [ modprobe ];
        };
        virtualisation.memorySize = 1024;
      };
    };
  testScript = ''
    unit = "tabs9u-video-decoder.service"
    mark = "/var/lib/tabs9u/video-decoder-started"

    def steps():
        """How many steps of the decoder this boot has in its journal."""
        return int(machine.succeed("journalctl -b -t tabs9u-video -o cat | grep -c '^[1-5] of 5' || true"))

    def state(name=unit):
        return machine.succeed(f"systemctl show -p ActiveState --value {name}").strip()

    def wait_active():
        # Not wait_for_unit: that gives up while the timer has not started the DSP yet.
        machine.wait_until_succeeds(f"systemctl is-active {unit}", timeout=180)

    def dsp_done():
        machine.wait_until_succeeds("journalctl -b -u tabs9u-adsp | grep -E 'Finished|Failed to start'", timeout=120)

    def boot(how=machine.reboot):
        how()
        machine.wait_for_unit("multi-user.target")

    machine.start(allow_reboot=True)
    machine.wait_for_unit("multi-user.target")

    with subtest("by hand before the DSP: refused, and the DSP does not start early"):
        machine.fail(f"systemctl start {unit}")
        assert state("tabs9u-adsp.service") == "inactive"
        assert steps() == 0

    with subtest("no target waits for it"):
        for name in ("multi-user.target", "graphical.target", "sysinit.target"):
            machine.fail(f"systemctl list-dependencies --plain {name} | grep -E 'tabs9u-(adsp|video-decoder).service'")
        machine.fail(f"test -e {mark}")

    with subtest("it starts by itself after the DSP, one step after the other"):
        wait_active()
        assert steps() == 5
        dsp = int(machine.succeed("systemctl show -p ActiveEnterTimestampMonotonic --value tabs9u-adsp"))
        video = int(machine.succeed(f"systemctl show -p ExecMainStartTimestampMonotonic --value {unit}"))
        assert video >= dsp > 0, f"{video} {dsp}"
        machine.succeed(f"test ! -e {mark}; grep -x 1 /var/fake/bus/platform/devices/*/state_synced")
        machine.succeed("cat /var/fake/loaded | tr '\\n' ' ' | grep -x 'videocc_sm8550 qcom_iris '")

    with subtest("a second start does nothing"):
        machine.succeed(f"systemctl start {unit}; systemctl start tabs9u-adsp; systemctl restart {unit}")
        assert steps() == 5 and state() == "active"

    with subtest("a switch without a restart starts nothing"):
        switch = "/run/booted-system/{}bin/switch-to-configuration test"
        machine.succeed(switch.format("specialisation/off/"))
        assert machine.succeed(f"systemctl show -p LoadState --value {unit}").strip() == "masked"
        machine.succeed("rm /run/tabs9u-video-decoder")
        machine.succeed(switch.format(""))
        assert state() == "inactive" and steps() == 5

    with subtest("no sleep while it starts"):
        machine.wait_until_succeeds("[ $(cut -d. -f1 /proc/uptime) -ge 121 ]", timeout=200)
        machine.succeed(f"systemctl start --no-block {unit}")
        machine.wait_until_succeeds(f"test $(systemctl show -p ActiveState --value {unit}) = activating", timeout=20)
        machine.fail("systemctl start systemd-suspend.service")
        machine.succeed("journalctl -b -u tabs9u-sleep | grep 'tabs9u-video-decoder still runs'")
        wait_active()

    with subtest("a restart in the middle is no hang"):
        boot()
        machine.wait_until_succeeds(f"test -e {mark}", timeout=180)
        boot()
        machine.succeed(f"test ! -e {mark}")
        wait_active()

    with subtest("a crash in the middle: the next boot is normal and has no decoder"):
        boot()
        machine.wait_until_succeeds(f"test -e {mark}", timeout=180)
        machine.crash()
        boot(lambda: machine.start(allow_reboot=True))
        machine.wait_until_succeeds(f"journalctl -b -u {unit} | grep 'did not come back'", timeout=180)
        assert state() == "failed" and steps() == 0 and state("tabs9u-adsp.service") == "active"
        machine.fail(f"systemctl start {unit}")

    with subtest("the DSP stops during a step: out at the next boot too"):
        machine.succeed(f"rm {mark}; touch /var/dsp-stops")
        boot()
        machine.wait_until_succeeds(f"journalctl -b -u {unit} | grep 'the audio DSP stopped after: videocc_sm8550'", timeout=180)
        machine.wait_until_succeeds(f"test $(systemctl show -p ActiveState --value {unit}) = failed", timeout=30)
        machine.succeed(f"test -e {mark}; rm {mark} /var/dsp-stops")
        machine.fail("grep qcom_iris /var/fake/loaded")
        # Not a success either when somebody starts it again.
        machine.fail(f"systemctl start {unit}")

    with subtest("without the DSP there is no decoder, and no vote goes"):
        machine.succeed("touch /var/dsp-fails")
        boot()
        dsp_done()
        machine.succeed("sleep 5")
        assert state("tabs9u-adsp.service") == "failed" and state() == "inactive" and steps() == 0
        machine.succeed("rm /var/dsp-fails; grep -x 0 /var/fake/bus/platform/devices/*/state_synced")

    with subtest("a running tree without the decoder keeps its votes"):
        machine.succeed("touch /var/tree-off")
        boot()
        machine.wait_until_succeeds(f"journalctl -b -u {unit} | grep 'off in the running device tree'", timeout=180)
        assert steps() == 0
        machine.succeed(f"test ! -e {mark}; rm /var/tree-off")
  '';
}
