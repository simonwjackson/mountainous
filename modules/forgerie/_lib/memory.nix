# Who goes first when the memory runs out on the chat server, and who stays. Beside the guard that each host has (modules/fleet/memory-guard.nix).
#
# On 2026-12-29 a restore that root ran by hand took 19.8 of 24 GB; journald and a unit fell with it. The kernel takes the process with the
# highest score, and root's stood at 0, below the server (200): only its size made it the one that went.
#
#   - All that root runs in a session has one limit. A `nix copy` or a switch needs far less; a restore that needs more ends there, alone.
#     `systemd-run` as root is no session: such a unit needs a MemoryMax of its own.
#   - The account's manager starts at -600. So the server is at -500, its runners at -200 and an agent's command at 100: above root's (0).
#   - sshd has -1000 from itself, and gives each session 0 again.
#   - The server keeps 3 GB from being swapped out. Such a promise counts only as far as every parent makes it too.
{ user, uid }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  low.MemoryLow = "3G";
  manager = "user@${toString uid}";
in
{
  systemd.slices = {
    user.sliceConfig = low;
    "user-${toString uid}" = {
      overrideStrategy = "asDropin";
      sliceConfig = low;
    };
    user-0 = {
      overrideStrategy = "asDropin";
      sliceConfig = {
        MemoryMax = "6G";
        MemorySwapMax = "2G";
      };
    };
  };
  systemd.services.${manager} = {
    overrideStrategy = "asDropin";
    # All chats run below it.
    restartIfChanged = false;
    serviceConfig = low // {
      OOMScoreAdjust = -600;
    };
  };
  systemd.services.systemd-journald.serviceConfig.OOMScoreAdjust = -500;
  systemd.services.etcd = lib.mkIf config.services.etcd.enable {
    serviceConfig.OOMScoreAdjust = -500;
  };

  # A manager that ran before this was here keeps its 100 until the machine restarts, and so does each server that it starts. Only root may
  # lower a score, so root does it, for the server alone: what that starts from then on gets it from there.
  # The server's 3 GB are set here too, never in its unit: a switch restarts a user unit that changed, and its dry run does not say so.
  systemd.services.forgerie-stays = {
    description = "Forgerie's server is among the last that a shortage of memory ends";
    path = [ pkgs.systemd ];
    script = ''
      for unit in app.slice forgerie-rs-server.service; do
        [ "$(systemctl --user -M ${user}@ show "$unit" -p MemoryLow --value)" = 3221225472 ] ||
          systemctl --user -M ${user}@ set-property --runtime "$unit" MemoryLow=3G || true
      done
      pid=$(systemctl --user -M ${user}@ show forgerie-rs-server -p MainPID --value) || exit 0
      [ "''${pid:-0}" != 0 ] && read -r now <"/proc/$pid/oom_score_adj" || exit 0
      [ "$now" -le -500 ] || { echo -500 >"/proc/$pid/oom_score_adj"; echo "the server was at $now, now at -500"; }
    '';
    serviceConfig.Type = "oneshot";
  };
  systemd.timers.forgerie-stays = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnActiveSec = "5s";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
}
