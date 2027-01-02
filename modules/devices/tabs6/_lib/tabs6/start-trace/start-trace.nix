# A start that hangs or dies leaves a trace (2026-12-19, 2026-12-31 and
# 2027-01-01 left none, or eight seconds). start-trace.c writes the kernel log,
# who waits, and the PMIC's reasons to a file on root, in place, while the
# start runs. A start that is not ready for login after 120 s restarts itself,
# at most twice in a row, and never when Denial runs or the count of restarts
# cannot be written.
#
# Read it: tabs6-start-trace list | show [START]; starts.tsv has one line per
# start. The plan for cold starts: docs/operations/rokko-cold-starts.md.
#
# Not covered: a death before the first unit runs leaves no slot. It shows only
# in the next start's PMIC registers and as time in `not_traced_s`.
{ config, pkgs, ... }:
let
  dir = "/var/lib/tabs6-start-trace";
  trace = pkgs.runCommandCC "start-trace" { meta.mainProgram = "start-trace"; } ''
    mkdir -p $out/bin
    $CC -std=gnu11 -Wall -Wextra -Werror -O2 ${./start-trace.c} -o $out/bin/start-trace
  '';
  # Runs beside the writer: what blocks here stops no trace.
  look = pkgs.writeShellScript "start-trace-look" ''
    ${pkgs.coreutils}/bin/timeout 5 ${config.systemd.package}/bin/systemctl --no-pager --plain list-jobs \
      | ${pkgs.gnugrep}/bin/grep -w running | ${pkgs.coreutils}/bin/head -40 | ${pkgs.gnused}/bin/sed 's/^/job: /'
    ${pkgs.coreutils}/bin/timeout 10 ${config.systemd.package}/bin/journalctl --sync
    echo "journal synced: $?"
  '';
  reader = pkgs.writeShellScriptBin "tabs6-start-trace" ''
    case "''${1:-list}" in
      list) exec ${trace}/bin/start-trace list ${dir}/ring ;;
      show) exec ${trace}/bin/start-trace show ${dir}/ring ''${2:+"$2"} ;;
      *) echo "use: tabs6-start-trace [list | show [START]]" >&2; exit 2 ;;
    esac
  '';
in
{
  # A panic restarts the tablet by itself. Without this, one that comes before
  # systemd starts the hardware watchdog waits for ever.
  boot.kernelParams = [ "panic=10" ];

  environment.systemPackages = [ reader ];

  systemd.services.tabs6-start-trace = {
    description = "Trace this start on flash, and restart a start that hangs";
    wantedBy = [ "sysinit.target" ];
    conflicts = [ "shutdown.target" ];
    before = [ "shutdown.target" ];
    # A switch must not begin a new trace in the middle of a run.
    restartIfChanged = false;
    unitConfig = {
      DefaultDependencies = false;
      IgnoreOnIsolate = true;
    };
    environment = {
      TRACE_FILE = "${dir}/ring";
      TRACE_HISTORY = "${dir}/starts.tsv";
      TRACE_HOOK = look;
      TRACE_LIMIT = "120"; # five starts on 2027-01-01 were ready after 14 to 19 s
      # While one of these runs, no restart: Denial, and the shells for a repair.
      TRACE_ALIVE = "deniald sulogin systemd-sulogin";
    };
    serviceConfig = {
      ExecStart = "${trace}/bin/start-trace run";
      StateDirectory = "tabs6-start-trace";
      OOMScoreAdjust = -1000;
      TimeoutStopSec = 5;
    };
  };

  # Ordering only: a unit here that failed still counts as not hung.
  systemd.services.tabs6-start-trace-done = {
    description = "Tell the trace that this start is ready for login";
    wantedBy = [ "multi-user.target" ];
    after = [ "basic.target" "systemd-user-sessions.service" "systemd-logind.service" "sshd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/touch /run/tabs6-start-trace.done";
    };
  };
}
