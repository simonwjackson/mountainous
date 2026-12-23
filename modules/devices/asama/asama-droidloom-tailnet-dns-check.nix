# Tailnet names in asama's Droidloom (modules/devices/asama/_system/droidloom/tailnet-dns.nix,
# docs/asama.md "Tailnet names"): the host ruleset sends simon's cell's
# DNS to MagicDNS and refuses its encrypted DNS, and the packaged
# supervisor still names the cell's link `dlh<uid>` and the cell
# 10.177.0.2, the names the rules match. A Droidloom update that changes
# them fails here instead of breaking tailnet names silently.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      config = self.nixosConfigurations.asama.config;
      table = config.networking.nftables.tables.droidloom_tsdns or null;
      content = if table == null then "" else table.content;
      has = s: lib.hasInfix s content;
      supervisor = "${config.mountainous.nx809j.droidloom.package}/bin/droidloom-supervisor";
    in
    {
      checks.asama-droidloom-tailnet-dns =
        assert lib.assertMsg (table != null) "asama: no droidloom_tsdns nftables table";
        assert lib.assertMsg (config.networking.nftables.enable) "asama: nftables is off";
        assert lib.assertMsg (has ''"dlh${toString config.users.users.simon.uid}"'') "asama: droidloom_tsdns does not match simon's cell link";
        assert lib.assertMsg (has "ip saddr 10.177.0.2") "asama: droidloom_tsdns does not match the cell address";
        assert lib.assertMsg (has "th dport 53 dnat to 100.100.100.100") "asama: the cell's DNS does not go to MagicDNS";
        assert lib.assertMsg (has "th dport 853 reject") "asama: the cell's DNS over TLS is not refused";
        assert lib.assertMsg (has "th dport 443 reject") "asama: the cell's DNS over HTTPS is not refused";
        pkgs.runCommand "asama-droidloom-tailnet-dns" { } ''
          for name in 10.177.0.2/32 dlh; do
            grep -a -q -F "$name" ${supervisor} || {
              echo "droidloom-supervisor no longer has '$name'; update tailnet-dns.nix" >&2
              exit 1
            }
          done
          touch $out
        '';
    };
}
