# Production contracts: Pace 2 is separate from quarantined Pace 1.
{
  lib,
  rakku,
  yari,
}:
let
  unit = rakku.systemd.services.pace2;
  rows = rakku.mountainous.tailnetNames.ai.mcpRoutes;
  credential = person: "pace-key-${person}:${rakku.sops.secrets."pace-key-${person}".path}";
  gateway = container: yari.containers.${container}.config.services.openclaw-gateway.config;
in
if !import ../_on.nix then
  # Off: nothing runs, nobody is offered it, the data stays.
  assert !(rakku.systemd.services ? pace2);
  assert !(rows ? pace) && !(rows ? pace-laure);
  assert !(rakku.sops.secrets ? simplefin-access-url);
  assert rakku.users.users.pace2.home == "/var/lib/pace2";
  assert lib.any (
    entry: entry.directory == "/var/lib/pace2"
  ) rakku.environment.persistence."/tundra/permafrost".directories;
  assert lib.all (
    container:
    !((gateway container).mcp.servers ? pace)
    && !(lib.any (lib.hasPrefix "pace__") (gateway container).tools.allow)
    && !(lib.pathExists "${lib.head (gateway container).skills.load.extraDirs}/pace")
    && lib.pathExists "${lib.head (gateway container).skills.load.extraDirs}/research/SKILL.md"
  ) [ "claw-simon" "openclaw" ];
  true
else
  assert unit.environment.HOST == "127.0.0.1";
  assert unit.environment.PORT == "3195";
  assert unit.environment.TZ == "America/Denver";
  assert unit.environment.PACE_SYNC == "on";
  assert unit.environment.PACE_MODEL_URL == "https://ai.hummingbird-lake.ts.net/v1/chat/completions";
  assert unit.environment.PACE_MODEL == "gemini-3.8-flash-high";
  assert
    lib.findFirst (
      key: key.name == "pace@rakku"
    ) null rakku.mountainous.features.ai-gateway.settings.gateway_keys == {
      name = "pace@rakku";
      key_file = "/run/credentials/ai-gateway.service/pace-rakku";
      dialects = [ "chat_completions" ];
      models = [ "gemini-3.8-flash-high" ];
      requests_per_minute = 10;
    };
  assert lib.elem "pace-model-key:${rakku.sops.secrets.ai-gateway-key-pace-rakku.path}"
    unit.serviceConfig.LoadCredential;
  assert
    rakku.sops.secrets.ai-gateway-key-pace-rakku.restartUnits == [
      "ai-gateway.service"
      "pace2.service"
      "tsnet-proxy-ai.service"
    ];
  assert rakku.sops.secrets.ai-gateway-key-pace-rakku.mode == "0400";
  assert lib.elem "pace-rakku:${rakku.sops.secrets.ai-gateway-key-pace-rakku.path}"
    rakku.systemd.services.ai-gateway.serviceConfig.LoadCredential;
  assert unit.serviceConfig.StateDirectory == "pace2";
  assert unit.serviceConfig.User == "pace2";
  assert
    unit.serviceConfig.LoadCredential == [
      (credential "simon")
      (credential "laure")
      "simplefin-access-url:${rakku.sops.secrets.simplefin-access-url.path}"
      "pace-model-key:${rakku.sops.secrets.ai-gateway-key-pace-rakku.path}"
    ];
  assert unit.serviceConfig.ProtectSystem == "strict";
  assert unit.serviceConfig.ReadWritePaths == [ "/var/lib/pace2" ];
  assert unit.serviceConfig.SystemCallFilter == [ "@system-service" ];
  assert unit.serviceConfig.CapabilityBoundingSet == "";
  assert unit.serviceConfig.MemoryDenyWriteExecute;
  assert lib.all
    (
      row:
      rows.${row}.backend == "http://127.0.0.1:3195/mcp"
      &&
        rows.${row}.mcpTools == [
          "pace_status"
          "pace_overview"
          "pace_goal_set"
          "pace_goal_add"
          "pace_goal_remove"
          "pace_goal_paid"
          "pace_budget_set"
          "pace_budget_remove"
          "pace_category_correct"
          "pace_category_one_off"
          "pace_changes"
          "pace_undo"
          "pace_events"
          "pace_goal_paid_answer"
        ]
      &&
        rows.${row}.mcpResources == [
          "ui://pace/status"
          "ui://pace/overview"
          "ui://pace/change"
          "ui://pace/alerts"
        ]
    )
    [
      "pace"
      "pace-laure"
    ];
  assert rows.pace.callerNodeIds == [ "nbQJZMcewG11CNTRL" ];
  assert rows.pace-laure.callerNodeIds == [ "nkT3Yhzyy121CNTRL" ];
  assert rows.pace.bearerCredentialFile == rakku.sops.secrets.pace-key-simon.path;
  assert rows.pace-laure.bearerCredentialFile == rakku.sops.secrets.pace-key-laure.path;
  assert lib.all
    (person: lib.elem "tsnet-proxy-ai.service" rakku.sops.secrets."pace-key-${person}".restartUnits)
    [
      "simon"
      "laure"
    ];
  assert lib.all
    (
      pair:
      (gateway pair.container).mcp.servers.pace == {
        transport = "streamable-http";
        url = "https://ai.hummingbird-lake.ts.net/mcp/${pair.row}";
        toolFilter.include = [
          "pace_status"
          "pace_overview"
          "pace_goal_set"
          "pace_goal_add"
          "pace_goal_remove"
          "pace_goal_paid"
          "pace_budget_set"
          "pace_budget_remove"
          "pace_category_correct"
          "pace_category_one_off"
          "pace_changes"
          "pace_undo"
          "pace_events"
          "pace_goal_paid_answer"
        ];
        # Reversible closed-world writes and read-only calls need no prompt in auto mode.
        codex.defaultToolsApprovalMode = "auto";
      }
      && lib.pathExists "${lib.head (gateway pair.container).skills.load.extraDirs}/pace/SKILL.md"
    )
    [
      {
        container = "claw-simon";
        row = "pace";
      }
      {
        container = "openclaw";
        row = "pace-laure";
      }
    ];
  assert lib.hasInfix
    "When asked to see the goals, Budgets or Overview, call `pace_overview`. Never draw your own widget, chart or table from Pace figures."
    (builtins.readFile ../../openclaw/_lib/openclaw-skills/shared/pace/SKILL.md);
  assert lib.all
    (tool: lib.hasInfix "`${tool}`" (builtins.readFile ../../openclaw/_lib/openclaw-skills/shared/pace/SKILL.md))
    [
      "pace_goal_set"
      "pace_goal_add"
      "pace_goal_remove"
      "pace_goal_paid"
      "pace_budget_set"
      "pace_budget_remove"
      "pace_category_correct"
      "pace_category_one_off"
      "pace_changes"
      "pace_undo"
      "pace_events"
      "pace_goal_paid_answer"
    ];
  assert lib.hasInfix "Never invent or recompute figures" (
    builtins.readFile ../../openclaw/_lib/openclaw-skills/shared/pace/SKILL.md
  );
  assert lib.hasInfix "even after the card is gone" (
    builtins.readFile ../../openclaw/_lib/openclaw-skills/shared/pace/SKILL.md
  );
  true
