{
  nixos.modules.sparkyfitness-ingress = { config, pkgs, ... }: {
    # PostgreSQL is new on Rakku and serves only SparkyFitness (~130 MiB idle).
    systemd.services.postgresql.serviceConfig = {
      MemoryHigh = "256M";
      MemoryMax = "512M";
    };
    # Upstream app.listen(PORT) binds wildcard. An earlier nft input hook
    # blocks direct API access even when tailscaled ACCEPTs before nixos-fw.
    # Retire the guard and its dependencies once the backend binds only loopback.
    # Keep the existing iptables firewall; this table guards only this port.
    networking.firewall.extraCommands = ''
      ${pkgs.nftables}/bin/nft -f - <<'EOF'
      add table inet sparkyfitness
      add chain inet sparkyfitness input { type filter hook input priority -10; policy accept; }
      flush chain inet sparkyfitness input
      add rule inet sparkyfitness input iifname != "lo" tcp dport ${toString config.services.sparkyfitness.port} reject
      EOF
    '';
    networking.firewall.extraStopCommands = ''
      ${pkgs.nftables}/bin/nft delete table inet sparkyfitness 2>/dev/null || true
    '';
    # Do not run the wildcard-bound API without its ingress guard.
    systemd.services.sparkyfitness = {
      bindsTo = [ "firewall.service" ];
      after = [ "firewall.service" ];
      partOf = [ "firewall.service" ];
    };
  };
}
