# Resolve and route only through the signed-in tailnet, including on exit-node loss.
{
  config,
  pkgs,
  lib,
  person,
}:
let
  bootstrapDns = pkgs.writeText "claw-overlay-resolv.conf" "nameserver 1.1.1.1\nnameserver 8.8.8.8\n";
  exitNode = "100.88.212.117"; # Rakku's stable tailnet address, not a LAN route.
in
{
  networking = {
    hostName = person.nodeName;
    useHostResolvConf = false;
    nameservers = [ "127.0.0.1" ];
    firewall = {
      enable = true;
      trustedInterfaces = [ "tailscale0" ];
    };
    nftables = {
      enable = true;
      # No established-connection shortcut: an existing socket cannot survive
      # exit-node loss by switching to eth0. IPv4 AND IPv6 fail closed. Only
      # the trusted overlay daemon may bootstrap outside the overlay.
      tables.openclaw-egress = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority 0; policy drop;
            oifname "lo" accept
            oifname "tailscale0" accept
            meta skuid ${toString config.users.users.tailscale.uid} accept
          }
        '';
      };
    };
  };
  services = {
    resolved.enable = false;
    # Quad100 resolves tailnet names but has no public forwarder when DNS
    # management is disabled. This split resolver's public queries are still
    # confined to tailscale0 by the same OUTPUT policy as the app.
    dnsmasq = {
      enable = true;
      resolveLocalQueries = false;
      settings = {
        listen-address = "127.0.0.1";
        bind-interfaces = true;
        no-resolv = true;
        server = [
          "/hummingbird-lake.ts.net/100.100.100.100"
          "1.1.1.1"
          "8.8.8.8"
        ];
      };
    };
    tailscale = {
      enable = true;
      useRoutingFeatures = "client";
      openFirewall = true;
      extraSetFlags = [ ];
    };
  };
  systemd.services = {
    tailscaled.serviceConfig = {
      User = "tailscale";
      Group = "tailscale";
      StateDirectory = "tailscale";
      RuntimeDirectory = "tailscale";
      AmbientCapabilities = [
        "CAP_NET_ADMIN"
        "CAP_NET_RAW"
      ];
      CapabilityBoundingSet = [
        "CAP_NET_ADMIN"
        "CAP_NET_RAW"
      ];
      NoNewPrivileges = true;
      BindReadOnlyPaths = [ "${bootstrapDns}:/etc/resolv.conf" ];
    };
    # --hostname applies only when the node first joins. A registered node keeps
    # its name and ID across restarts; renaming one is a one-time, in-place
    # `tailscale set --hostname=NEW` while it runs, then Serve again under the
    # new DNS name (docs/operations/openclaw-yari.md, "Rename to flakey").
    claw-tailnet = {
      description = "Join the isolated Claw node and select only the home exit node";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "tailscaled.service"
        "nftables.service"
      ];
      wants = [ "network-online.target" ];
      after = [
        "tailscaled.service"
        "nftables.service"
        "network-online.target"
      ];
      path = [
        config.services.tailscale.package
        pkgs.jq
      ];
      script = ''
        set -euo pipefail
        status=$(tailscale status --json)
        state=$(printf '%s' "$status" | jq -r .BackendState)
        case "$state" in
          NeedsLogin|NoState)
            tailscale up --auth-key="$(cat "$CREDENTIALS_DIRECTORY/oauth-secret")?ephemeral=false&preauthorized=true" \
              --hostname=${person.nodeName} --advertise-tags=tag:claw --ssh=false \
              --accept-dns=false --accept-routes=false --exit-node=${exitNode} \
              --exit-node-allow-lan-access=false
            ;;
          Running|Starting) ;;
          *) echo "Unexpected Tailscale state $state; preserving identity" >&2; exit 1 ;;
        esac
        tailscale set --ssh=false --accept-dns=false --accept-routes=false \
          --exit-node=${exitNode} --exit-node-allow-lan-access=false
        # Through claw-identity-proxy, which names the person for tagged devices.
        tailscale serve --bg --https=443 http://127.0.0.1:${
          if person.name == "simon" then "18788" else "18789"
        }
        tailscale serve --bg --https=8443 http://127.0.0.1:18790
      '';
      serviceConfig = {
        User = "tailscale";
        Group = "tailscale";
        LoadCredential = [ "oauth-secret:/run/host-credentials/oauth-secret" ];
        BindReadOnlyPaths = [ "${bootstrapDns}:/etc/resolv.conf" ];
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 15;
      };
      unitConfig.StartLimitIntervalSec = 0;
    };
  };
}
