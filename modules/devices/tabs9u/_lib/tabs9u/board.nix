{ pkgs, inputs, config, lib, ... }:
let
  # Kbuild with LLVM=1 cross-compiles for arm64, so aka builds the kernel. The
  # aarch64 builders are about 8 times slower (4 shared cores, 2026-12-22).
  buildPkgs = import pkgs.path { system = "x86_64-linux"; };
  port = import ./kernel.nix { inherit inputs; pkgs = buildPkgs; };
  perpetua = import ./perpetua.nix { inherit inputs; pkgs = buildPkgs; };
  onPerpetua = config.mountainous.tabs9u.kernel == "perpetua";
  kernel = if onPerpetua then perpetua else port;
  # tree: Perpetua's built-in tree. daisen, iris (with the video decoder) or pr (the
  # pull request's alone). The kernel is one build.
  makeImages = { words, tree ? if config.mountainous.tabs9u.videoDecoder.enable then "iris" else "daisen" }: import ./images.nix ({ inherit pkgs inputs kernel; } // lib.optionalAttrs onPerpetua {
    pkgs = buildPkgs;
    kernel = { daisen = perpetua; iris = perpetua.irisTree; pr = perpetua.prTree; }.${tree};
    inherit (pkgs.pkgsStatic) busybox;
    # ABL starts only with the port's DTB (docs/tabs9u-perpetua.md).
    ablKernel = port;
    extraCmdline = words;
    extraCheck = "${{ daisen = perpetua.checkTree; iris = perpetua.checkIrisTree; pr = perpetua.checkPrTree; }.${tree}} ${port}/dtbs/qcom/sm8550-samsung-gts9uwifi.dtb "
      + "\"$OLDPWD\"/configs/vendor_boot/cmdline.txt\n";
  });
  # The word lets Perpetua replace ABL's tree by its own.
  images = makeImages { words = " tabs9u.handoff"; };
  device = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr";
  tools = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./boot-set.sh ./restore.sh ];
  };
  hook = pkgs.writeShellScript "tabs9u-install-boot" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils diffutils gawk gnugrep util-linux ])}
    images=${images}
    tools=${tools}
    . ${./switch-hook.sh}
  '';
  # guarded NAME COMMAND...: run something that can hang or reset the tablet. The
  # file NAME-started is on the disk before it starts and goes when it returns,
  # so after a hang the next boot does without it and the way in stays open. Not
  # more than once per boot: a switch starts failed units again.
  guarded = pkgs.writeShellScript "tabs9u-guarded" ''
    started=/var/lib/tabs9u/$1-started
    if [ -e "/run/tabs9u-$1" ]; then echo "already done in this boot"; exit 0; fi
    touch "/run/tabs9u-$1"; shift
    if [ -e "$started" ]; then
      echo "<3>The last start did not come back, so this boot skips it. To try again: rm $started, then reboot." >&2
      exit 1
    fi
    mkdir -p /var/lib/tabs9u
    touch "$started"
    # A planned restart in the middle is no hang: the shell notes the TERM, waits for the
    # command and goes on. For that systemd must send TERM only to this shell (KillMode
    # = "mixed") and give the command 15 s. A command that had to be killed (137) hung.
    trap : TERM
    journalctl --sync || true
    sync
    code=0
    "$@" || code=$?
    [ "$code" = 137 ] || rm "$started"
    exit "$code"
  '';
  ucm = pkgs.runCommand "tabs9u-ucm" {} ''
    cp -r ${pkgs.alsa-ucm-conf}/share/alsa/ucm2 "$out"
    chmod -R u+w "$out"
    cp -r ${device}/share/alsa/ucm2/. "$out/"
  '';
in {
  imports = [ ./trial.nix ./sleep.nix ./dock.nix ../../../tabs6/_lib/tabs6/configuration.nix ./perpetua/module.nix ./camera ];
  boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor kernel);
  system.build.tabs9uImages = images;
  system.build.tabs9uMakeImages = makeImages; # For the variants in ./perpetua/sets.nix.
  # The hook uses this to find the generation that belongs to a boot set.
  # For the module of the other kernel (perpetua/module.nix).
  system.build.tabs9uGuarded = guarded;
  system.systemBuilderCommands = "ln -s ${images} $out/tabs9u-images";
  boot.kernelParams = [ "lsm=landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf" ];
  # The kernel is cross-built on x86_64, and NixOS takes the file name from the
  # build platform (bzImage). Every kernel for this tablet is an arm64 Image.
  system.boot.loader.kernelFile = lib.mkForce "Image";
  boot.initrd.enable = false; # The v4 bundle carries its own small /init.
  boot.loader.grub.enable = false;
  boot.loader.external = { enable = true; installHook = "${hook}"; };
  fileSystems."/" = {
    device = "/dev/disk/by-label/TABS9U_ROOT";
    fsType = "ext4";
  };
  # The root image is small. NixOS' own autoResize holds every other unit until
  # the resize ends. This one starts when the ways in are up, no target waits for
  # it, and after a power cut it goes on at the next boot. When the filesystem
  # has its full size it does nothing.
  systemd.services.tabs9u-grow = {
    wantedBy = [ "multi-user.target" ];
    after = [ "tabs9u-panel.service" "usb-gadget.service" "sshd.service" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "exec";
      ExecStart = "${config.systemd.package}/lib/systemd/systemd-growfs /";
      Restart = "on-failure";
      RestartSec = 60;
    };
  };
  systemd.services.tabs9u-register = {
    wantedBy = [ "sysinit.target" ];
    before = [ "sysinit.target" "nix-daemon.service" ];
    after = [ "local-fs.target" ];
    unitConfig = { ConditionPathExists = "/nix-path-registration"; DefaultDependencies = false; };
    serviceConfig = { Type = "oneshot"; TimeoutStartSec = 300; };
    script = ''
      ${config.nix.package}/bin/nix-store --load-db < /nix-path-registration
      rm /nix-path-registration
    '';
  };
  # The panel is black after a cold start until one platform suspend cycle.
  # That cycle suspends every driver, so it comes before the USB gadget. It can
  # fail or take its time without holding tty1 for more than 65 seconds.
  systemd.services.tabs9u-panel = {
    wantedBy = [ "multi-user.target" ];
    before = [ "getty@tty1.service" "usb-gadget.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 60;
      TimeoutStopSec = 5;
      # Never SIGTERM. The port's script handles it by switching the test mode
      # off, and then goes on to a real suspend that nothing ends.
      KillSignal = "SIGKILL";
    };
    restartIfChanged = false;
    path = [ pkgs.util-linux ];
    script = ''
      grep -qw platform /sys/power/pm_test
      # Drivers that still load would stop the cycle.
      udevadm settle --timeout=15 || true
      exec ${guarded} panel ${pkgs.bash}/bin/bash ${device}/libexec/ubuntu-gts9u-panel-coldboot-recover
    '';
  };
  # The drivers of the audio DSP and of Bluetooth are built in. They ask for
  # their firmware before the root is mounted and then go without it.
  #
  # Sound: start the DSP again (port: ubuntu-gts9u-adsp-boot), after the panel
  # cycle, because the two do not mix, and well after the boot. A timer, so no
  # boot target waits for it.
  # The DSP needs the bus votes of the bootloader: the device tree gives it no
  # interconnect path of its own. With these three bound, sync_state drops the
  # LPASS path to memory to 0, and the start of the DSP resets the whole tablet
  # (measured on an SM-X910 with 7.2.9, 2026-12-23). The Ubuntu port does not
  # have them. The kernel drops the votes of all buses together, when the last
  # provider has all its users, so one missing user holds them all: icc_bwmon
  # alone, on two providers. Perpetua has no qcrypto (docs/tabs9u-perpetua.md).
  # Cost: the buses stay at full bandwidth, and no video decoder clock.
  boot.blacklistedKernelModules = lib.subtractLists
    (lib.optionals onPerpetua config.mountainous.tabs9u.releaseBootVotes)
    [ "qcrypto" "icc_bwmon" "videocc_sm8550" ];
  systemd.timers.tabs9u-adsp = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "90s";
  };
  systemd.services.tabs9u-adsp = {
    after = [ "tabs9u-panel.service" ];
    unitConfig.ConditionPathExists = "/lib/firmware/qcom/sm8550/adsp.mdt";
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 60; KillMode = "mixed"; TimeoutStopSec = 15; };
    restartIfChanged = false;
    script = ''
      for dsp in /sys/class/remoteproc/remoteproc*; do
        [ "$(cat "$dsp/name")" = adsp ] || continue
        [ "$(cat "$dsp/state")" != running ] || exit 0
        # A DSP that crashes does so in the first seconds.
        exec ${guarded} adsp ${pkgs.bash}/bin/bash -c "echo start > $dsp/state && sleep 10 && cat $dsp/state"
      done
      echo "there is no adsp" >&2
      exit 1
    '';
  };
  # Bluetooth: probe the serial device again, once, when the kernel had no
  # firmware for it or made no controller.
  systemd.services.tabs9u-bluetooth-firmware = {
    wantedBy = [ "multi-user.target" ];
    after = [ "tabs9u-panel.service" ];
    before = [ "bluetooth.service" "tabs9u-bluetooth-address.service" ];
    unitConfig.ConditionPathExists = "/lib/firmware/qca/hmtbtfw20.tlv";
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 30; TimeoutStopSec = 5; };
    restartIfChanged = false;
    path = [ pkgs.util-linux ];
    script = ''
      if [ -e /sys/class/bluetooth/hci0 ] && ! dmesg | grep -q 'firmware load for qca/.* failed'; then
        exit 0
      fi
      cd /sys/bus/serial/drivers/hci_uart_qca || exit 0
      for port in /sys/bus/serial/devices/serial*/of_node/compatible; do
        grep -zqx 'qcom,wcn7850-bt' "$port" || continue
        name=''${port#/sys/bus/serial/devices/}; name=''${name%%/*}
        echo "probing $name again"
        [ ! -e "$name" ] || echo "$name" > unbind
        echo "$name" > bind || true
      done
    '';
  };
  # The way in when the screen is black. It holds up no other unit, and it tries
  # again: the controller is absent while the port is a USB host.
  systemd.services.usb-gadget = {
    before = lib.mkForce [ ];
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      TimeoutStartSec = 90;
      Restart = "on-failure";
      RestartSec = 5;
      # networkd gives the port this address and DHCP, but only after udev has
      # seen every device. SSH from 10.42.91.2 works without both.
      ExecStartPost = [
        "-${pkgs.iproute2}/bin/ip address replace ${config.services.korriProduct.usbGadget.address}/24 dev usb0"
        "-${pkgs.iproute2}/bin/ip link set usb0 up"
      ];
    };
  };
  # Emergency mode is a prompt on a black screen without network. Go on booting.
  systemd.enableEmergencyMode = false;
  # After a hang TWRP reads /var/log/journal: lose seconds, not five minutes.
  services.journald.settings.Journal = { SyncIntervalSec = "10s"; SystemMaxUse = "1G"; };
  systemd.services."serial-getty@ttyGS0".unitConfig.ConditionPathExists = "/run/tabs9u-enable-serial";
  services.korriProduct.usbGadget = {
    name = "tabs9u";
    product = "SM-X910 NixOS";
    address = "10.42.91.1";
    hostMac = "02:91:00:00:00:01";
    deviceMac = "02:91:00:00:00:02";
  };
  networking.firewall.interfaces.usb0.allowedTCPPorts = [ 22 ];
  services.openssh.enable = true;
  # NetworkManager may take ten minutes to start, and network.target waits for
  # it. sshd listens on every address, so it needs neither.
  systemd.services.sshd.after = lib.mkForce [ "sshd-keygen.service" ];
  # Only the key that the installer brings. A first boot would else make a
  # 4096-bit RSA key before sshd may start.
  services.openssh.hostKeys = lib.mkForce [ { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; } ];
  networking.networkmanager.enable = true;
  hardware.bluetooth.enable = true;
  # A controller that answers "attribute not found" while BlueZ sets it up got no
  # input device: BlueZ then never read its report map (GameSir G8+, 2026-12-25).
  hardware.bluetooth.package = pkgs.bluez.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./bluez-hog-attribute-not-found.patch ];
  });
  systemd.services.tabs9u-bluetooth-address = {
    wantedBy = [ "multi-user.target" ];
    after = [ "bluetooth.service" ];
    wants = [ "bluetooth.service" ];
    unitConfig.ConditionPathExists = "/dev/disk/by-partlabel/efs";
    path = [ pkgs.bluez pkgs.util-linux pkgs.gnused ];
    serviceConfig = { Type = "oneshot"; TimeoutStartSec = 120; PrivateMounts = true; };
    script = "exec ${pkgs.bash}/bin/bash ${device}/libexec/ubuntu-gts9u-bluetooth-address";
  };
  hardware.graphics.enable = true;
  hardware.graphics.package = import ./mesa.nix { inherit pkgs inputs; };
  # Mesa's own report says that sysmem draws wrong on this GPU and that the
  # default does not (mesa issue 16189). The Tab S6 needs sysmem for its Adreno 640.
  mountainous.denialSession.mesaDebug = null;
  boot.kernelModules = [ "ath12k" ];
  services.pipewire = { enable = true; alsa.enable = true; pulse.enable = true; };
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = "${ucm}";
}
