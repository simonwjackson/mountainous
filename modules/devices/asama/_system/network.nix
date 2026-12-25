# asama's network: the device parts (ath12k, the persist MAC address, power
# save off, the Wi-Fi country, nftables, USB Ethernet firmware) come from
# nixos-nx809j. Wi-Fi credentials are provisioned over SSH (nmcli device
# wifi connect <ssid> --ask), never in the repository.
{ ... }:
{
  # Owner decision, 2026-12-01: run as US. Abroad, change it here or with
  # `iw reg set`.
  hardware.nx809j.wifi.country = "US";

  # <hostname>.local on the LAN, answered by resolved.
  networking.networkmanager.connectionConfig."connection.mdns" = 2;
  networking.useDHCP = false;

  services.resolved = {
    enable = true;
    settings.Resolve.MulticastDNS = true;
  };
  services.timesyncd.enable = true;

  # The tailnet, so the phone is reachable without the USB cable. Logged in
  # once by hand (`tailscale up`); the node key lives in /var/lib/tailscale.
  services.tailscale.enable = true;
  # simon is tailscaled's operator, so the Denial shell's Tailscale tile
  # (denial-plugins plugins/tailscale), which runs as simon, can connect,
  # disconnect and pick the exit node. tailscaled-set applies it at boot.
  services.tailscale.extraSetFlags = [ "--operator=simon" ];
  systemd.services.tailscaled.environment.TS_DEBUG_FIREWALL_MODE = "nftables";

  networking.firewall = {
    enable = true;
    # mDNS queries from the LAN reach resolved's responder. nixos-nx809j's
    # 10-nx809j-wlan.link keeps the name wlan0 on every boot (5d472252).
    interfaces.wlan0.allowedUDPPorts = [ 5353 ];
  };
}
