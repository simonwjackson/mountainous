# A real QEMU boot of a host like myoko, through modules/desktop/boot/boot-screen.nix:
# a systemd initrd with its GPU driver, bootvine drawn by kmscon in
# JetBrainsMono Nerd Font Mono, a greetd login, then the shutdown. Slow units
# in the initrd, in stage 2 and at the shutdown hold each screen long enough
# for a screenshot. The screenshots are in the check's output.
{ bootScreen }:
{
  name = "boot-screen";
  nodes.machine =
    { pkgs, ... }:
    let
      sleeper = seconds: {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/sleep ${toString seconds}";
      };
    in
    {
      imports = [ bootScreen ];
      mountainous.bootScreen.kmscon = true;

      boot.initrd.systemd.enable = true;
      # As i915 on myoko and hiyori: the display driver is there from the start.
      boot.initrd.kernelModules = [ "virtio_gpu" ];
      virtualisation = {
        memorySize = 2048;
        qemu.options = [
          "-vga none"
          "-device virtio-vga,xres=1280,yres=800"
        ];
      };

      boot.initrd.systemd.services.slow-initrd-probe = {
        description = "Slow initrd probe";
        wantedBy = [ "initrd.target" ];
        before = [ "initrd.target" ];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "/bin/sleep 12";
        };
      };
      systemd.services = {
        slow-warm-up = {
          description = "Slow warm-up";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = sleeper 30;
        };
        slow-stop = {
          description = "Slow stop";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.coreutils}/bin/true";
            ExecStop = "${pkgs.coreutils}/bin/sleep 20";
          };
        };
        greetd.after = [ "multi-user.target" ];
      };
      services.greetd = {
        enable = true;
        settings.default_session.command = "${pkgs.tuigreet}/bin/tuigreet --time --cmd ${pkgs.bashInteractive}/bin/bash";
      };
      system.stateVersion = "26.05";
    };

  testScript = ''
    import time

    machine.start(allow_reboot=False)
    # The backdoor shell arrives only in stage 2: time the initrd shot.
    time.sleep(8)
    machine.screenshot("1-initrd")

    machine.wait_until_succeeds("systemctl show -P ActiveState slow-warm-up.service | grep -qx activating", timeout=120)
    # Stage 2 under the slow warm-up: one shot every 3 s while bootvine runs.
    for shot in range(4):
        vt = machine.succeed("cat /sys/class/tty/tty0/active").strip()
        print(f"stage 2 shot {shot}: {vt} in front")
        machine.screenshot(f"2-stage-2-{shot}")
        time.sleep(3)

    machine.wait_until_succeeds("systemctl show -P ActiveState bootvine.service | grep -qx inactive", timeout=120)
    machine.wait_until_succeeds("test $(cat /sys/class/tty/tty0/active) = tty1", timeout=30)
    time.sleep(2)
    machine.screenshot("3-greeter")

    journal = machine.succeed("journalctl -b -o cat _SYSTEMD_UNIT=bootvine.service + SYSLOG_IDENTIFIER=bootvine + SYSLOG_IDENTIFIER=@bootvine")
    print(journal)
    # It hands over at the default target, or at once when greetd takes tty1.
    assert "nothing took the console" not in journal, "bootvine waited in vain for greetd"
    machine.succeed("systemctl show -P Result bootvine.service | grep -qx success")
    tier = machine.succeed("journalctl -b -t bootvine -o verbose --grep picked | grep -E 'TIER=' || true")
    print(tier)
    assert "TIER=NerdFont" in tier, "bootvine did not draw with the Nerd Font in kmscon"
    # bootvine started in the initrd and survived the switch to the real root.
    machine.succeed("journalctl -b -o short-monotonic -u bootvine.service | grep -q .")
    machine.fail("systemctl is-enabled plymouth-start.service")
    print(machine.succeed("bootvine health"))

    machine.execute("systemctl poweroff --no-block")
    for shot in range(3):
        time.sleep(4)
        machine.screenshot(f"4-shutdown-{shot}")
    machine.wait_for_shutdown()
  '';
}
