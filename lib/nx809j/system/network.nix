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
    wifi.powersave = false;
  };
  networking.useDHCP = false;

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
  # the iptables firewall fails to load. It also has no NFT_FIB_*, which the
  # reverse-path filter needs.
  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    # tailscale.nix asks for "loose"; that needs NFT_FIB, which this kernel lacks.
    checkReversePath = lib.mkForce false;
    # mDNS queries from the LAN reach resolved's responder.
    interfaces.wlan0.allowedUDPPorts = [ 5353 ];
  };
}
