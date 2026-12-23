# Keep identity and history on retries. OpenClaw 2026.11.3 cron.add only
# converges schedule/payload/delivery/enablement. Drop cron.update when a
# repeated declaration also replaces every other authored field.
{
  lib,
  pkgs,
  person,
  admin,
}:
let
  morningBrief = pkgs.writeText "openclaw-morning-brief.json" (
    builtins.toJSON (
      (import ./openclaw-morning-brief.nix)
      // {
        agentId = person.agentId;
        sessionKey = "agent:${person.agentId}:main";
        description = "Daily supported day plan for ${person.name}";
        payload = (import ./openclaw-morning-brief.nix).payload // {
          message = person.morningBriefPrompt;
        };
      }
    )
  );
  windDown = pkgs.writeText "openclaw-wind-down.json" (
    builtins.toJSON (import ./openclaw-wind-down.nix)
  );
  ebaySelling = pkgs.writeText "openclaw-ebay-selling.json" (
    builtins.toJSON (import ./openclaw-ebay-selling.nix)
  );
  paceAlerts = pkgs.writeText "openclaw-pace-alerts.json" (
    builtins.toJSON (import ./openclaw-pace-alerts.nix)
  );
  mailFiling = pkgs.writeText "openclaw-mail-filing.json" (builtins.toJSON person.mailFilingJob);
  ensureJob =
    name: job:
    pkgs.writeShellApplication {
      name = "openclaw-ensure-${name}";
      runtimeInputs = [
        admin
        pkgs.jq
      ];
      text = ''
        call_gateway() {
          local result
          if ! result=$(openclaw-admin gateway call "$1" --json --timeout 30000 --params "$2"); then
            printf '%s\n' "$result" >&2
            return 1
          fi
          printf '%s\n' "$result"
        }
        # declarationKey atomically retains the job ID and history across retries.
        result=$(call_gateway cron.add "$(cat ${job})")
        id=$(jq -er '(.job // .).id' <<< "$result")
        # 2026.11.3 declarations only converge schedule/payload/delivery/enablement.
        # Patch the other authored fields too, rather than preserving UI drift.
        patch=$(jq -n --arg id "$id" --slurpfile job ${job} \
          '{id: $id, patch: ($job[0] | del(.declarationKey))}')
        result=$(call_gateway cron.update "$patch")
        jq -e --arg id "$id" '(.job // .).id == $id' <<< "$result" >/dev/null
      '';
    };
  reconcile = name: job: description: {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    requires = [ "openclaw-gateway.service" ];
    after = [ "openclaw-gateway.service" ];
    partOf = [ "openclaw-gateway.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe (ensureJob name job);
      Restart = "on-failure";
      RestartSec = 15;
    };
    unitConfig.StartLimitIntervalSec = 0;
  };
in
{
  openclaw-morning-brief = lib.mkIf (person.enableMorningBrief or false) (
    reconcile "morning-brief" morningBrief
      "Reconcile the declarative 07:00 Denver OpenClaw morning brief"
  );
  openclaw-wind-down = lib.mkIf (person.enableWindDown or false) (
    reconcile "wind-down" windDown "Reconcile the declarative 21:00 Denver OpenClaw wind-down opener"
  );
  openclaw-ebay-selling = lib.mkIf (person.enableEbaySelling or false) (
    reconcile "ebay-selling" ebaySelling "Reconcile the declarative 08:00 Denver eBay selling drafts"
  );
  openclaw-pace-alerts = lib.mkIf (person.enablePaceAlerts or false) (
    reconcile "pace-alerts" paceAlerts "Reconcile the declarative six-hour Denver Pace alerts"
  );
  openclaw-mail-filing = lib.mkIf (person ? mailFilingJob) (
    reconcile "mail-filing" mailFiling "Reconcile the declarative hourly Not Me mail filing"
  );
}
