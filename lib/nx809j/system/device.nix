# The phone's services, ported from the port's device/rootfs
# (Reixo0/nx809j-mainline 6a674f0, device/README.md). Each block names the
# files it comes from. The scripts in ./device are byte-identical copies.
#
# No partition is written, with one exception: nx809j-mark-boot-successful
# sets slot a's "successful" GPT attribute. rmtfs serves copies of the
# modem's file system from /var/lib/rmtfs; the copies are made once from
# modemst1, modemst2, fsc and fsg, which are only read. persist is only read
# (debugfs -c, no mount).
{
  lib,
  pkgs,
  inputs,
  ...
}:
let
  # The port packages tqftpserv 1.3 (fedora/rpm/tqftpserv.spec). nixpkgs has a
  # 2025 snapshot without the modem_pr and vendor paths the modem asks for.
  # 1.3 looks next to each remoteproc's firmware in the firmware_class.path
  # directory first (/run/current-system/firmware, audio.nix), then in
  # upstream's /lib/firmware, which is kept (nixpkgs points it into the
  # system profile instead).
  tqftpserv = pkgs.tqftpserv.overrideAttrs (old: {
    version = "1.3";
    src = inputs.nx809j-tqftpserv; # v1.3
    buildInputs = old.buildInputs ++ [ pkgs.xz ];
    postPatch = "";
  });

  # Rules and tmpfiles entries installed byte for byte, as the port ships them.
  portFiles = pkgs.runCommand "nx809j-device-files" { } ''
    install -Dm644 ${./device/80-nx809j-modem-recovery.rules} \
      $out/lib/udev/rules.d/80-nx809j-modem-recovery.rules
    install -Dm644 ${./device/80-nx809j-adsp-recovery.rules} \
      $out/lib/udev/rules.d/80-nx809j-adsp-recovery.rules
    install -Dm644 ${./device/nx809j-cpuidle.conf} \
      $out/lib/tmpfiles.d/nx809j-cpuidle.conf
  '';
in
{
  # --- Modem file system: rmtfs from copies --------------------------------
  # usr/libexec/nx809j-rmtfs-copies + nx809j-rmtfs-copies.service
  systemd.services.nx809j-rmtfs-copies = {
    description = "Copies of the modem file system partitions for rmtfs";
    after = [
      "local-fs.target"
      "systemd-udevd.service"
    ];
    before = [ "rmtfs.service" ];
    unitConfig.DefaultDependencies = false;
    path = [ pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} ${./device/nx809j-rmtfs-copies}";
    };
  };

  # rmtfs 1.3's rmtfs.service with the port's drop-in
  # (usr/lib/systemd/system/rmtfs.service.d/nx809j.conf) merged in: serve
  # the copies (-o /var/lib/rmtfs), never the partitions (no -P), and start
  # the modem once ready (-s).
  systemd.services.rmtfs = {
    description = "Qualcomm remotefs service";
    wantedBy = [ "multi-user.target" ];
    requires = [ "nx809j-rmtfs-copies.service" ];
    after = [ "nx809j-rmtfs-copies.service" ];
    before = [ "NetworkManager.service" ];
    unitConfig.ConditionPathExists = "/dev/qcom_rmtfs_mem1";
    serviceConfig = {
      ExecStart = "${pkgs.rmtfs}/bin/rmtfs -s -o /var/lib/rmtfs";
      Restart = "always";
      RestartSec = 1;
    };
  };

  # A crashed modem stays down (80-nx809j-modem-recovery.rules), but its
  # glink edge stays registered as a QRTR node. Every QRTR socket close then
  # broadcasts to that node and waits 10 s for an intent that never comes
  # ("4080000.remoteproc:glink-edge: intent request timed out"), in D state,
  # so SIGKILL does not help. At shutdown ModemManager, steinerd and
  # tqftpserv waited 10-41 s each that way (journal, 2026-12-15 and -16:
  # 49-96 s shutdowns after a modem crash, 12.5 s without one). This unit
  # stops a crashed modem first, which removes the node; rmtfs stopped a
  # crashed modem cleanly at every one of those shutdowns. A running modem
  # is left to rmtfs, so it can still flush its file system.
  systemd.services.nx809j-modem-crashed-stop = {
    description = "Stop a crashed modem before its QRTR clients at shutdown";
    wantedBy = [ "multi-user.target" ];
    # Stop order is the reverse of start order: this stops before all of them.
    after = [
      "rmtfs.service"
      "tqftpserv.service"
      "ModemManager.service"
      "nx809j-sim-provision.service"
      "nx809j-gnss.service"
      "steinerd.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
      ExecStop = pkgs.writeShellScript "nx809j-modem-crashed-stop" ''
        for r in /sys/class/remoteproc/remoteproc*; do
          [ "$(cat "$r/name")" = modem ] || continue
          state=$(cat "$r/state")
          echo "modem remoteproc $r: $state"
          [ "$state" = crashed ] || exit 0
          echo stop > "$r/state" && echo "stopped the crashed modem"
        done
      '';
      # A stop that hangs must not become the next slow shutdown.
      TimeoutStopSec = "15s";
    };
  };

  # tqftpserv 1.3's tqftpserv.service.
  systemd.services.tqftpserv = {
    description = "QRTR TFTP service";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = lib.getExe tqftpserv;
      Restart = "always";
      StateDirectory = "tqftpserv";
    };
  };

  services.udev.packages = [
    # rmtfs.rules: start rmtfs when /dev/qcom_rmtfs_mem* appears, which
    # the static condition above alone can miss.
    pkgs.rmtfs
    # 80-nx809j-modem-recovery.rules: a modem restart freezes the SoC, so a
    # crashed modem stays down until reboot. 80-nx809j-adsp-recovery.rules:
    # the same for the ADSP, whose restart takes storage down.
    portFiles
  ];

  # --- Slot a marked successful --------------------------------------------
  # usr/lib/systemd/system/nx809j-mark-boot-successful.service: Android's boot
  # control HAL marks the booted slot successful every boot; without it ABL
  # counts slot a's tries down on every Linux boot and falls back to slot b.
  # qbootctl 0.2.2 is the version the port packages (fedora/rpm/qbootctl.spec,
  # the upstream tag, no patches); nixpkgs builds the same tag.
  #
  # `-m a` only: mark_boot_successful(0) sets the "successful" bit (and, if
  # set, clears "unbootable") on the _a partitions' entries in the primary
  # and backup GPT. It never sets the active slot (-s) and never names slot
  # b. This is the only GPT attribute write Linux does. qbootctl is not on
  # PATH, so nothing else runs it by name.
  systemd.services.nx809j-mark-boot-successful = {
    description = "Mark boot slot a successful";
    after = [ "multi-user.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.qbootctl}/bin/qbootctl -m a";
    };
  };

  # --- Bluetooth address from persist --------------------------------------
  # usr/libexec/nx809j-bt-addr + nx809j-bt-addr.service
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };
  systemd.services.nx809j-bt-addr = {
    description = "Bluetooth address from the persist partition";
    after = [ "bluetooth.service" ];
    wants = [ "bluetooth.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.e2fsprogs
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.bluez
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} ${./device/nx809j-bt-addr}";
    };
  };

  # --- Deep CPU idle off while awake ---------------------------------------
  # usr/lib/tmpfiles.d/nx809j-cpuidle.conf: the phone reset every few
  # minutes with cpu-sleep-0. usr/lib/systemd/system-sleep/nx809j-deep-idle
  # turns it back on only while suspended.
  systemd.tmpfiles.packages = [ portFiles ];
  environment.etc."systemd/system-sleep/nx809j-deep-idle".source =
    pkgs.writeShellScript "nx809j-deep-idle" (builtins.readFile ./device/nx809j-deep-idle);

  # --- zram ----------------------------------------------------------------
  # usr/lib/systemd/zram-generator.conf.d/60-nx809j.conf: half of the
  # memory, zstd. NixOS's zramSwap writes the same zram-generator settings.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  # --- GPU -----------------------------------------------------------------
  # Adreno 840: Mesa freedreno and Turnip (port README.md, "GPU"). Korri's
  # nixpkgs Mesa is new enough (module-check.nix checks >= 26.0).
  hardware.graphics.enable = true;

  environment.systemPackages = [
    pkgs.alsa-utils
    pkgs.usbutils
    pkgs.pciutils
    pkgs.iw
    pkgs.htop
    pkgs.git
    pkgs.e2fsprogs
    pkgs.rsync
  ];

  # The rear camera's OIS/focus driver (dw9785, i2c 8-0024) failed s2idle on
  # 2026-12-01: its system resume powers it up over I2C, the CCI's clock
  # "cam_cc_cam_top_ahb_clk status stuck at 'off'", resume -16 (EBUSY). It
  # is powered only while its subdev is open, and WirePlumber's libcamera
  # monitor held it open from boot. That monitor is off now
  # (denial-camera.nix); braun opens the lens only while a camera streams.
  # The driver must load: without the lens the main camera's async
  # sub-notifier never completes, and CAMSS offers no camera at all.
  # TODO: a sleep while a camera streams still takes the old resume path.

  # Charge limit. qcom_battmgr reads the stored limit (charge_limit_end 80,
  # restart at 70, from the PMIC's SDAM, as Android left it) and reports it,
  # but sends it to the charger firmware only when the threshold is written,
  # so the battery charged to 100 % (2026-12-01). Send the stored values back
  # whenever the battery supply appears, which includes a SoCCP restart.
  # TODO: check "Not charging" on a charger between 70 and 80 %.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="qcom-battmgr-bat", RUN+="${pkgs.runtimeShell} -c 'cat /sys%p/charge_control_end_threshold > /sys%p/charge_control_end_threshold'"
  '';
}
