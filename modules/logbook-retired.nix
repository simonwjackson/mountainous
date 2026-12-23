{
  nixos.modules.logbook-retired = { lib, ... }: {
    # Logbook is retired in favour of SparkyFitness; data stays at /var/lib/logbook.
    systemd.services.logbook = {
      wantedBy = lib.mkForce [ ];
      # The old app-only deploy controller explicitly calls systemctl start.
      unitConfig.RefuseManualStart = true;
    };
    systemd.services.logbook-tsnet = {
      wantedBy = lib.mkForce [ ];
      wants = lib.mkForce [ "network-online.target" ];
      unitConfig.RefuseManualStart = true;
    };
    # Secret rotation must not start the retired backend either.
    sops.templates."logbook-oura-client.json".restartUnits = lib.mkForce [ ];
    sops.templates."logbook-withings-client.json".restartUnits = lib.mkForce [ ];

  };
}
