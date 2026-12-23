{ inputs, ... }:
{
  nixos.modules.media-pipeline =
    { config, pkgs, lib, ... }:
    let
      notify = config.mountainous.features.storage-alerts;
      scripts = pkgs.runCommand "media-pipeline-scripts" { } ''
        mkdir -p "$out"
        cp ${./media_pipeline.py} "$out/media_pipeline.py"
        cp ${./media_movie_holds.py} "$out/media_movie_holds.py"
        cp ${../reliability/media-reliability/refresh_run.py} "$out/refresh_run.py"
        cp ${./media-acquisition.py} "$out/media_acquisition.py"
      '';
      worker = argument: {
        path = [ pkgs.systemd pkgs.iproute2 ];
        environment = {
          MEDIA_WATCH_TIMERS = lib.optionalString (config.systemd.timers ? media-reliability) "media-reliability.timer media-fixture.timer";
          NOTIFY_URL = notify.url;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs [
            "${pkgs.python3}/bin/python3"
            "${scripts}/media_pipeline.py"
            argument
            "${../../storage/health/storage-alert.py}"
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
      environment.systemPackages = [ (pkgs.writeShellScriptBin "media-custody" ''
        set -eu
        umask 077
        exec ${pkgs.python3}/bin/python3 ${../custody/media-custody.py} ${../../../scripts/media-scryer-common.py} "$@"
      '') ];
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
      systemd.services.media-pipeline = (worker "${../../../scripts/media-scryer-common.py}") // {
        description = "Check media acquisition and refresh stale missing searches";
        after = [ "scryer.service" "media-vpn.service" ];
      };
      systemd.services.media-pipeline-supervisor = (worker "--supervise") // {
        description = "Check media monitor completion and restore its timer";
      };
    };
  perSystem = { pkgs, ... }: {
    checks.media-scryer-payload = (import ../scryer/_lib/media-scryer-package.nix { inherit inputs pkgs; }).overrideAttrs (old: {
      postPatch = old.postPatch + ''
        cat ${../scryer/_tests/scryer-payload.rs} >> crates/scryer-application/src/import/workflow/results.rs
        cat ${../scryer/_tests/scryer-sab-history.rs} >> crates/scryer-infrastructure-acquisition/src/downloads/clients/sabnzbd.rs
      '';
      buildPhase = ''
        set -o pipefail
        # A completed wanted item can have no episode file. Never expire on status alone.
        test ! -e crates/scryer-infrastructure-library/src/media/libraries/state_store/expire_completed.sql || exit 1
        export CARGO_PROFILE_TEST_DEBUG=0
        export CARGO_PROFILE_DEV_DEBUG=0
        cargo check --offline --locked -j 2 -p scryer-infrastructure-library -p scryer-infrastructure-workflow
        cargo test --offline --locked -j 2 -p scryer-application -p scryer-infrastructure-acquisition --lib nzbfast_ | tee result
        for test in nzbfast_inventory_preserves_unknown_and_interrupted_work \
          nzbfast_failed_history_is_never_importable \
          nzbfast_restored_inventory_cannot_remove_recovery_donors \
          nzbfast_no_failed_or_unclaimed_payload_authority \
          nzbfast_retry_exhaustion_preserves_work_for_manual_review; do
          grep -Fq "::$test ... ok" result || { echo "Missing successful test: $test" >&2; exit 1; }
        done
      '';
      doCheck = false;
      installPhase = "cp result $out";
    });
    checks.media-pipeline = pkgs.runCommand "media-pipeline-tests" { } ''
      # Test the immutable hub source separately from the installed release.
      candidate=${inputs.scryer-integration}
      ${pkgs.python3}/bin/python3 "$candidate/scripts/test_pending_expiry.py"
      for module in import/workflow/payload_guard integration/retry_budget; do
        ${pkgs.rustc}/bin/rustc --edition 2024 --test -C linker=${pkgs.stdenv.cc}/bin/cc \
          "$candidate/crates/scryer-application/src/$module.rs" -o policy-test
        ./policy-test --test-threads=1
      done
      cp ${../custody/media-custody.py} media-custody.py
      cp ${../custody/media-custody-test.py} media-custody-test.py
      ${pkgs.python3}/bin/python3 media-custody-test.py
      cp ${./media_pipeline.py} media_pipeline.py
      cp ${./media_movie_holds.py} media_movie_holds.py
      cp ${./media_movie_holds_test.py} media_movie_holds_test.py
      cp ${../reliability/media-reliability/refresh_run.py} refresh_run.py
      cp ${./media-acquisition.py} media_acquisition.py
      ${pkgs.python3}/bin/python3 media_movie_holds_test.py
      cp ${./media_movie_receipts_test.py} media_movie_receipts_test.py
      ${pkgs.python3}/bin/python3 media_movie_receipts_test.py
      cp ${./media-acquisition-test.py} test_acquisition.py
      ${pkgs.python3}/bin/python3 test_acquisition.py
      cp ${./media_indexer_test.py} test_indexer.py
      ${pkgs.python3}/bin/python3 test_indexer.py
      cp ${./media_pipeline_test.py} test.py
      ${pkgs.python3}/bin/python3 test.py
      cp ${./media_operations_test.py} test_operations.py
      ${pkgs.python3}/bin/python3 test_operations.py
      cp ${./media_native_coverage_test.py} test_native_coverage.py
      ${pkgs.python3}/bin/python3 test_native_coverage.py
      mkdir -p scripts modules/media/runtime tests
      cp media_pipeline.py media_movie_holds.py refresh_run.py modules/
      cp media_acquisition.py modules/media-acquisition.py
      cp ${./_tests/media-import-restart.py} tests/media-import-restart.py
      ${pkgs.python3}/bin/python3 tests/media-import-restart.py -v
      cp ${../reliability/media-reliability/refresh.py} modules/refresh.py
      cp ${../scryer/_tests/scryer-sql91.py} tests/scryer-sql91.py
      ${pkgs.python3}/bin/python3 tests/scryer-sql91.py "$candidate/crates/scryer/src/db"
      cp ${../../../scripts/test-media-library-cleanup.py} scripts/test-media-library-cleanup.py
      cp ${../runtime/media-library-cleanup.py} modules/media/runtime/media-library-cleanup.py
      ${pkgs.python3}/bin/python3 scripts/test-media-library-cleanup.py
      touch $out
    '';
  };
}
