{ inputs, ... }:
{
  nixos.modules.media-pipeline =
    { config, pkgs, lib, ... }:
    let
      notify = config.mountainous.features.storage-alerts;
      worker = argument: {
        path = [ pkgs.systemd pkgs.iproute2 ];
        environment = {
          NOTIFY_URL = notify.url;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs [
            "${pkgs.python3}/bin/python3"
            "${./media_pipeline.py}"
            argument
            "${./storage-alert.py}"
            "${notify.notify}/bin/notify"
          ];
          LoadCredential = [ "token:${notify.tokenFile}" "button:${notify.buttonTokenFile}" ];
          StateDirectory = "media-pipeline";
          StateDirectoryMode = "0700";
          UMask = "0077";
          TimeoutStartSec = "180s";
          NoNewPrivileges = true;
          ProtectHome = true;
          PrivateTmp = true;
          Nice = 10;
        };
      };
    in
    {
      systemd.timers.media-pipeline-supervisor = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "6min";
          OnUnitActiveSec = "2min";
          AccuracySec = "5s";
        };
      };
      systemd.timers.media-pipeline = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "4min";
          AccuracySec = "10s";
        };
      };
      systemd.services.media-pipeline = (worker "${../scripts/media-scryer-common.py}") // {
        description = "Check media acquisition and refresh stale missing searches";
        after = [ "scryer.service" "media-vpn.service" ];
      };
      systemd.services.media-pipeline-supervisor = (worker "--supervise") // {
        description = "Check media monitor completion and restore its timer";
      };
    };
  perSystem = { pkgs, ... }: {
    checks.media-scryer-payload = (import ../lib/media-scryer-package.nix { inherit inputs pkgs; }).overrideAttrs (old: {
      postPatch = old.postPatch + ''
        cat ${../tests/scryer-payload.rs} >> crates/scryer-application/src/import/workflow/results.rs
      '';
      buildPhase = ''
        export CARGO_PROFILE_TEST_DEBUG=0
        cargo test --offline --locked -j 2 -p scryer-application --lib nzbfast_inventory_preserves_unknown_and_interrupted_work | tee result
        grep -q '1 passed' result
      '';
      doCheck = false;
      installPhase = "cp result $out";
    });
    checks.media-pipeline = pkgs.runCommand "media-pipeline-tests" { } ''
      cp ${./media_pipeline.py} media_pipeline.py
      cp ${./media_pipeline_test.py} test.py
      ${pkgs.python3}/bin/python3 test.py
      mkdir scripts modules
      cp ${../scripts/test-media-library-cleanup.py} scripts/test-media-library-cleanup.py
      cp ${./media-library-cleanup.py} modules/media-library-cleanup.py
      ${pkgs.python3}/bin/python3 scripts/test-media-library-cleanup.py
      touch $out
    '';
  };
}
