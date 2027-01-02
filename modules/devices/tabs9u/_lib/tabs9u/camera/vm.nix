# The webcams, their names, the closed raw nodes and tabs9u-camera-test itself in a
# virtual machine. It has no camera, so braun-loopback gives black pictures there, and
# the test must call them flat. Then ./noise.rs takes the place of braun.
{ pkgs, inputs }:
let
  braun = (import ./braun.nix { inherit pkgs inputs; buildPkgs = pkgs; }).passthru.tests.x86_64;
  noise = braun.overrideAttrs (old: {
    pname = "braun-noise";
    postPatch = old.postPatch + ''
      mkdir examples
      cp ${./noise.rs} examples/noise.rs
    '';
    cargoBuildFlags = [ "--example" "noise" ];
    doCheck = false;
    installPhase = "find target -path '*/release/examples/noise' -exec install -D {} $out/bin/braun-noise \\;";
    postInstall = "";
  });
in
pkgs.testers.runNixOSTest {
  name = "tabs9u-cameras";
  node.specialArgs = { inherit inputs; };
  nodes.machine = { config, lib, pkgs, ... }: {
    imports = [ ./default.nix ];
    options.mountainous.tabs9u.kernel = lib.mkOption { default = "perpetua"; };
    config = {
      mountainous.tabs9u.cameras = {
        inherit braun;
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
    def look(format):
        """A picture from each camera everywhere, in the colours of ./noise.rs."""
        print(machine.succeed("cat /sys/class/video4linux/video4[0-3]/format"))
        machine.succeed(f"test $(grep -c {format}: /sys/class/video4linux/video4[0-3]/format | grep -c ':1') = 4")
        status, text = machine.execute("tabs9u-camera-test --only braun,webcams,pipewire,chromium 2>&1", timeout=400)
        print(text)
        assert status == 0
        assert text.count("a picture") == 16, text.count("a picture")
        levels = {"Front camera": 50, "Back camera": 90, "Front ultrawide camera": 130, "Back ultrawide camera": 170}
        for name, level in levels.items():
            colours = [line.split("blue ")[1].split(")")[0].split() for line in text.splitlines() if name in line]
            assert len(colours) == 3, f"{name}: {colours}"
            for red, green, blue in colours:
                wrong = [float(red) - level - 20, float(green) - level, float(blue) - level + 20]
                assert max(map(abs, wrong)) < 15, f"{name}: {colours}"

    machine.wait_for_unit("multi-user.target")
    machine.wait_until_succeeds("systemctl --user -M simon@ is-active braun-loopback wireplumber", timeout=60)
    # A stand-in for a raw node of the tablet: the rule goes by the name.
    machine.succeed("v4l2loopback-ctl add -n msm_vfe0_video0 /dev/video0; udevadm settle")
    print(machine.succeed("ls -l /dev/video*; getfacl /dev/video0 /dev/video40"))
    print(machine.succeed("systemctl --user -M simon@ status braun-loopback; journalctl -b -t braun --no-pager || true"))

    with subtest("no camera: black, and the test says so"):
        status, text = machine.execute("tabs9u-camera-test --only braun,webcams,pipewire,chromium 2>&1", timeout=300)
        print(text)
        assert status == 1
        for name in ("Front camera", "Back camera", "Front ultrawide camera", "Back ultrawide camera"):
            assert f"{name}: " in text, name
        assert "braun offers no camera" in text
        assert text.count("FLAT") == 12, text.count("FLAT")
        assert "raw nodes: 1 closed to simon, 0 open" in text

    with subtest("noise: a picture everywhere, each from the right camera"):
        machine.succeed(
            "mkdir -p /run/systemd/system/braun.service.d;"
            " printf '[Service]\\nExecStart=\\nExecStart=${noise}/bin/braun-noise\\n' > /run/systemd/system/braun.service.d/noise.conf;"
            " systemctl daemon-reload; systemctl restart braun; braunctl cameras | grep hi847"
        )
        look("YUYV")

    with subtest("the same with JPEG, without a restart of the machine"):
        machine.succeed(
            "sed 's/yuyv/mjpeg/' /etc/braun/loopback.toml > /run/loopback.toml; ln -sfn /run/loopback.toml /etc/braun/loopback.toml;"
            " systemctl --user -M simon@ restart braun-loopback wireplumber"
        )
        look("MJPG")
  '';
}
