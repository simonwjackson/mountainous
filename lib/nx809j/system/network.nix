# Wi-Fi: Qualcomm "peach" (WCN7880) on PCIe with ath12k, through
# NetworkManager and wpa_supplicant (port README.md, "Wi-Fi"). Credentials are
# provisioned over SSH (nmcli device wifi connect <ssid> --ask), never in the
# repository.
#
# From the port's device/rootfs (Reixo0/nx809j-mainline 6a674f0):
#   usr/libexec/nx809j-wifi-mac + usr/lib/systemd/system/nx809j-wifi-mac.service
#   usr/lib/NetworkManager/conf.d/50-nx809j-usb0-unmanaged.conf
#   usr/lib/NetworkManager/conf.d/60-nx809j-wifi-mac.conf
{ lib, pkgs, ... }:
{
  networking.networkmanager = {
    enable = true;
    # 50-nx809j-usb0-unmanaged.conf: networkd owns the lifeline (lifeline.nix).
    unmanaged = [ "interface-name:usb0" ];
    # 60-nx809j-wifi-mac.conf: keep the address nx809j-wifi-mac set from
    # persist (the phone's own address, the one routers know).
    wifi.macAddress = "preserve";
    # <hostname>.local on the LAN, answered by resolved.
    connectionConfig."connection.mdns" = 2;
    # 2 = off. With power save on, ath12k misses the LAN's ARP broadcasts:
    # the phone reaches the router, but no host can reach the phone
    # (seen 2026-11-30; `iw dev wlan0 set power_save off` fixed it live).
    #
    # Re-tested 2026-12-01 on the running kernel, which has the port's patch
    # 0185 (power save reaches the firmware, wake for every beacon, and
    # power_save_allowed, which Denial clears while a screen is lit). With
    # power save on and power_save_allowed=1, zao reached the Wi-Fi address
    # after a fresh broadcast ARP in 3 of 8 tries (20 s idle each); unicast
    # to a known MAC answered 5 of 5. With power_save_allowed=0, 5 of 5.
    # So Denial's switch only covers a lit screen; with the screen off the
    # phone drops out of the LAN. AP: DTIM 1, 5 GHz, HE. Since 2026-12-13
    # denial-access.nix holds power_save_allowed at 0 and keeps Denial out.
    # TODO: turn power save on again once ath12k receives broadcast ARP in
    # power save (WoWLAN-style ARP offload, or a firmware fix).
    wifi.powersave = false;
  };
  networking.useDHCP = false;

  # Wi-Fi country (owner decision, 2026-12-01): US. A user hint, which
  # ath12k passes to the firmware only with the kernel options in
  # ../kernel/asama.config. Abroad, change it here or with `iw reg set`.
  boot.extraModprobeConfig = ''
    options cfg80211 ieee80211_regdom=US
  '';

  # Realtek USB Ethernet (docks, adapters): r8152 loads a firmware patch
  # from rtl_nic. audio.nix turns off the redistributable firmware (it would
  # clash with the phone's own qcom and ath12k files), so take only this
  # directory from linux-firmware. Without it the dock's RTL8156B logged
  # "unable to load firmware patch rtl_nic/rtl8156b-2.fw (-2)" (2026-12-01).
  hardware.firmware = [
    (pkgs.runCommand "nx809j-usb-ethernet-firmware" { } ''
      mkdir -p $out/lib/firmware
      cp -r --no-preserve=mode ${pkgs.linux-firmware}/lib/firmware/rtl_nic $out/lib/firmware/
    '')
  ];

  # nx809j-wifi-mac.service. The script reads persist read only
  # (debugfs -c, no mount) and writes a .link file under /run.
  systemd.services.nx809j-wifi-mac = {
    description = "Wi-Fi MAC address from the persist partition";
    after = [ "systemd-udevd.service" ];
    wants = [ "systemd-udevd.service" ];
    before = [ "NetworkManager.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.e2fsprogs
      pkgs.coreutils
      pkgs.gnused
      pkgs.gawk
      pkgs.systemd
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} ${./device/nx809j-wifi-mac}";
    };
  };

  services.resolved = {
    enable = true;
    settings.Resolve.MulticastDNS = true;
  };
  services.timesyncd.enable = true;

  # The tailnet, so the phone is reachable without the USB cable. Logged in
  # once by hand (`tailscale up`); the node key lives in /var/lib/tailscale.
  services.tailscale.enable = true;
  systemd.services.tailscaled.environment.TS_DEBUG_FIREWALL_MODE = "nftables";

  # nftables, not iptables: the kernel has no xt match modules (pkttype), so
  # the iptables firewall fails to load. NFT_FIB_* for the reverse-path
  # filter comes from ../kernel/asama.config.
  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    # mDNS queries from the LAN reach resolved's responder.
    interfaces.wlan0.allowedUDPPorts = [ 5353 ];
  };
}
