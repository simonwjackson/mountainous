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
        # The API URL this core advertises to the account's clients
        # (Pyxis D151): its tailnet name, so any player can reach it.
        PYXIS_API_URL = "https://pyxis.hummingbird-lake.ts.net";
        # This core owns the Sonos speakers: a core drives an output only
        # with a LAN stream set (Pyxis D65, D150). The port alone: the core
        # binds 0.0.0.0 and puts its address on the route to each speaker
        # in the stream URL, so a new DHCP lease needs no change here.
        # checks.pyxis allows it on one host only.
        PYXIS_LAN_STREAM_PORT = "9000";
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
