# Tailnet names inside Droidloom (docs/asama.md, "Droidloom", "Tailnet
# names"). Android in the cell cannot resolve tailnet names such as
# matrix.hummingbird-lake.ts.net without this.
#
# Why: the supervisor's DHCP lease gives Android the host's resolvers
# (100.100.100.100 first), then 1.1.1.1 and 8.8.8.8 (upstream
# dhcp_responder.rs). Android's private DNS is "automatic" (opportunistic):
# DoT to 1.1.1.1 and 8.8.8.8 and DoH to dns.google validate, and Android
# then asks only them, so MagicDNS is never asked. Droidloom has no option
# for DNS or for Android's settings, so the host steers it:
#
# - DoT (853) from the cell and DoH (443) to the public resolvers Android
#   knows are rejected. Validation fails at once and Android falls back
#   to plain DNS.
# - Plain DNS (53) from the cell, to any server in the lease, goes to
#   MagicDNS, which answers tailnet names and forwards the rest.
#
# The table is part of the host's nftables ruleset, so it exists from
# boot, before any cell starts, and across cell restarts: a rule that
# matches an interface name works before the interface exists.
#
# The cell's names come from upstream's supervisor
# (runtime/droidloom-supervisor/src/development_network.rs): the host end
# of a user's link is `dlh<uid>` and the cell is 10.177.0.2 for every
# user. checks.asama-droidloom-tailnet-dns reads both from the packaged
# supervisor, so an update that changes them fails the check.
{ config, lib, ... }:
let
  droidloom = config.mountainous.nx809j.droidloom;
  cfg = droidloom.tailnetDns;
  # Upstream's per-user network (development_network.rs).
  cellAddress = "10.177.0.2";
  hostInterface = uid: "dlh${toString uid}";
  set = items: "{ ${lib.concatStringsSep ", " items} }";
  quote = s: ''"${s}"'';
  links = set (map (uid: quote (hostInterface uid)) cfg.uids);
  from = ''iifname ${links} ip saddr ${cellAddress}'';
in
{
  options.mountainous.nx809j.droidloom.tailnetDns = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.services.tailscale.enable;
      defaultText = lib.literalExpression "config.services.tailscale.enable";
      description = ''
        Send Android's DNS in Droidloom to MagicDNS, so apps resolve tailnet
        names. Android's encrypted DNS to public resolvers is refused.
      '';
    };
    uids = lib.mkOption {
      type = lib.types.listOf lib.types.int;
      default = lib.mapAttrsToList (_: user: user.uid) (
        lib.filterAttrs (_: user: user.isNormalUser && user.uid != null) config.users.users
      );
      defaultText = lib.literalMD "the uid of every normal user that has one";
      description = "Host users whose Droidloom cell gets tailnet DNS; each cell's link is `dlh<uid>`.";
    };
    resolver = lib.mkOption {
      type = lib.types.str;
      default = "100.100.100.100";
      description = "The resolver that answers the cell's plain DNS (Tailscale's MagicDNS).";
    };
    dohServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "1.1.1.1"
        "1.0.0.1"
        "8.8.8.8"
        "8.8.4.4"
      ];
      description = ''
        Public resolvers Android uses for DNS over HTTPS. The cell cannot
        reach port 443 on them; other HTTPS to these addresses fails too.
      '';
    };
  };

  config = lib.mkIf (droidloom.enable && cfg.enable && cfg.uids != [ ]) {
    networking.nftables.enable = true;
    networking.nftables.tables.droidloom_tsdns = {
      family = "ip";
      content = ''
        chain prerouting {
          type nat hook prerouting priority dstnat; policy accept;
          ${from} meta l4proto { tcp, udp } th dport 53 dnat to ${cfg.resolver}
        }
        # Before Droidloom's own forward chain (droidloom_u<uid>, priority 0).
        chain forward {
          type filter hook forward priority -10; policy accept;
          ${from} meta l4proto { tcp, udp } th dport 853 reject
          ${from} ip daddr ${set cfg.dohServers} meta l4proto { tcp, udp } th dport 443 reject
        }
      '';
    };
  };
}
