# The webcams, their names, the closed raw nodes and tabs9u-camera-test itself in a
# virtual machine. It has no camera, so braun-loopback gives black pictures there, and
# the test must call them flat. Then a noisy test picture takes the place of braun.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "tabs9u-cameras";
  node.specialArgs = { inherit inputs; };
  nodes.machine = { config, lib, pkgs, ... }: {
    imports = [ ./default.nix ];
    options.mountainous.tabs9u.kernel = lib.mkOption { default = "perpetua"; };
    config = {
      mountainous.tabs9u.cameras = {
        braun = (import ./braun.nix { inherit pkgs inputs; buildPkgs = pkgs; }).passthru.tests.x86_64;
        app = null;
        loopbackModule = config.boot.kernelPackages.v4l2loopback;
      };
      virtualisation = { memorySize = 3072; cores = 4; };
      users.users.simon = { isNormalUser = true; uid = 1000; extraGroups = [ "video" ]; };
      services.getty.autologinUser = "simon";
      services.pipewire.enable = true;
      environment.systemPackages = [ pkgs.ungoogled-chromium pkgs.acl config.boot.kernelPackages.v4l2loopback.bin ];
    };
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_until_succeeds("systemctl --user -M simon@ is-active braun-loopback wireplumber", timeout=60)
    # A stand-in for a raw node of the tablet: the rule goes by the name.
    machine.succeed("v4l2loopback-ctl add -n msm_vfe0_video0 /dev/video0; udevadm settle")
    print(machine.succeed("ls -l /dev/video*; getfacl /dev/video0 /dev/video40"))
    print(machine.succeed("systemctl --user -M simon@ status braun-loopback; journalctl -b -t braun --no-pager || true"))

    with subtest("no camera: black, and the test says so"):
        status, text = machine.execute("tabs9u-camera-test --only webcams,chromium 2>&1", timeout=300)
        print(text)
        assert status == 1
        for name in ("Front camera", "Back camera", "Front ultrawide camera", "Back ultrawide camera"):
            assert f"{name}: " in text, name
        assert text.count("FLAT") == 8, text.count("FLAT")
        assert "raw nodes: 1 closed to simon, 0 open" in text

    with subtest("noise: a picture everywhere"):
        # A webcam keeps the format of braun-loopback, so another writer needs new ones.
        machine.succeed("systemctl --user -M simon@ stop wireplumber braun-loopback")
        machine.succeed("systemctl --user -M simon@ mask --runtime braun-loopback")
        machine.wait_until_succeeds("rmmod v4l2loopback", timeout=30)
        machine.succeed("modprobe v4l2loopback; udevadm settle")
        sizes = [(800, 600), (640, 480), (960, 720), (800, 600)]
        for index, (width, height) in enumerate(sizes):
            machine.succeed(
                f"systemd-run --uid=simon --unit=noise-{index} env"
                " GST_PLUGIN_SYSTEM_PATH_1_0=${pkgs.gst_all_1.gstreamer.out}/lib/gstreamer-1.0:${pkgs.gst_all_1.gst-plugins-base}/lib/gstreamer-1.0:${pkgs.gst_all_1.gst-plugins-good}/lib/gstreamer-1.0"
                " ${pkgs.gst_all_1.gstreamer}/bin/gst-launch-1.0 videotestsrc is-live=true pattern=snow"
                f" ! video/x-raw,format=I420,width={width},height={height},framerate=30/1 ! jpegenc ! v4l2sink device=/dev/video{40 + index}"
            )
        machine.wait_until_succeeds("test $(cat /sys/class/video4linux/video4*/state | grep -c capture) = 4", timeout=30)
        machine.succeed("systemctl --user -M simon@ start wireplumber")
        machine.sleep(5)
        status, text = machine.execute("tabs9u-camera-test --only webcams,pipewire,chromium 2>&1", timeout=400)
        print(text)
        print(machine.succeed("journalctl -b --no-pager -u 'noise-*' | grep -v systemd | tail -n 20 || true"))
        assert status == 0
        assert text.count("a picture") == 12, text.count("a picture")
  '';
}
