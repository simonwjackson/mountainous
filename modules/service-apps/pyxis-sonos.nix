{
  nixos.modules.pyxis-sonos = { pkgs, ... }: {
    # The Pyxis core shared with asama is the `pyxis` layer
    # (modules/service-apps/pyxis.nix): port, state, schedule, federation. Here only
    # what unzen alone has: the `pyxis` tailnet name the players use,
    # Vela's origin, and the Sonos speakers. Unzen keeps every copy
    # (no media limit): it holds the originals and the Soulseek budget.
    mountainous.serviceApps.pyxis = {
      serverArgs = [
        "--state-dir"
        "/var/lib/pyxis/data"
      ];
      sidecarArgs = [
        "--name"
        "pyxis"
        "--upstream"
        "http://127.0.0.1:4488"
        "--state"
        "/var/lib/pyxis/state/tsnet"
      ];
      environment = {
        PYXIS_ALLOWED_ORIGINS = "https://vela.hummingbird-lake.ts.net";
      };
    };
    # Sonos fetches media from this LAN-only listener, not the RPC backend.
    networking.firewall.interfaces.bond0.allowedTCPPorts = [ 9000 ];
    # The Sonos speakers do not answer SSDP M-SEARCH, but they answer mDNS.
    # Pyxis's Sonos plugin runs `avahi-browse _sonos._tcp`, which needs the
    # daemon and the binary on the unit's PATH. Avahi only browses: it
    # publishes nothing and listens only on the LAN, not on tailscale0 or
    # the VPN veth.
    services.avahi = {
      enable = true;
      allowInterfaces = [ "bond0" ];
      openFirewall = true;
      nssmdns4 = false;
      publish.enable = false;
    };
    systemd.services.pyxis.path = [ pkgs.avahi ];
  };
}
