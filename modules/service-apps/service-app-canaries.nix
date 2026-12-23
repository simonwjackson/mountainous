{
  nixos.modules.service-app-canaries = { inputs, pkgs, ... }: {
    # Isolated rollback canary: no tailnet registration or production state.
    mountainous.serviceApps.service-app-canary = {
      package =
        system:
        import ../../tests/fixtures/service-app-canary {
          pkgs = inputs.nixpkgs.legacyPackages.${system};
        };
      rollbackCanary = true;
      port = 4398;
      sidecarArgs = [
        "--host"
        "127.0.0.1"
        "--port"
        "4399"
      ];
      smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 3 http://127.0.0.1:4398/healthz >/dev/null";
      schedule = "*-*-* 04:30:00 UTC";
    };
    # Permanent one-process regression canary; no tailnet or credentials.
    mountainous.serviceApps.service-app-single-canary = {
      package =
        system:
        import ../../tests/fixtures/service-app-single-canary {
          pkgs = inputs.nixpkgs.legacyPackages.${system};
        };
      rollbackCanary = true;
      sidecar = null;
      port = 4400;
      serverArgs = [
        "--host"
        "127.0.0.1"
        "--port"
        "4400"
      ];
      smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 3 http://127.0.0.1:4400/healthz >/dev/null";
    };
  };
}
