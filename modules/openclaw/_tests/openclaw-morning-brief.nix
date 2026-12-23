{ lib, container }:
let
  job = import ../_lib/openclaw-morning-brief.nix;
  unit = container.systemd.services.openclaw-morning-brief;
in
assert job.declarationKey == "mountainous:morning-brief";
assert job.enabled && job.agentId == "main";
assert
  job.schedule == {
    kind = "cron";
    expr = "0 7 * * *";
    tz = "America/Denver";
    staggerMs = 0;
  };
assert job.sessionTarget == "isolated" && job.sessionKey == "agent:main:main";
assert job.delivery == { mode = "announce"; };
assert job.payload.kind == "agentTurn" && job.payload.timeoutSeconds == 180;
assert !(job.payload ? lightContext) && !(job.payload ? model);
assert lib.hasInfix "calendar_busy" job.payload.message;
assert lib.hasInfix "claw-gmail__mail_queue {}" job.payload.message;
assert lib.hasInfix "needsYou, unsure and filedToday" job.payload.message;
assert lib.hasInfix "App-only actions belong to Simon's button presses" job.payload.message;
assert !(lib.hasInfix "sender name, subject" job.payload.message);
assert lib.hasInfix "America/Denver" job.payload.message;
assert lib.hasInfix "45 minutes" job.payload.message;
assert lib.hasInfix "08:00 and 22:00" job.payload.message;
assert lib.hasInfix "No busy events today" job.payload.message;
assert lib.hasInfix "at most one question" job.payload.message;
assert lib.hasInfix "actual coordinates present" job.payload.message;
assert lib.hasInfix "Do not pick tasks" job.payload.message;
assert lib.hasInfix "No health" job.payload.message;
assert lib.hasInfix "03:00 to 03:00" job.payload.message;
assert lib.hasInfix "web_fetch" job.payload.message;
assert lib.hasInfix
  "Home is Denver, 39.739, -104.985 (America/Denver); use it for weather unless an event says otherwise."
  job.payload.message;
assert lib.hasInfix "relevant memory" job.payload.message;
assert lib.hasInfix "wind_down_state" job.payload.message;
assert lib.hasInfix "memory/wind-down/latest-zone.json" job.payload.message;
assert lib.hasInfix "quietUntil" job.payload.message;
assert lib.hasInfix "amber or red" job.payload.message;
assert lib.hasInfix "lighter day" job.payload.message;
assert lib.hasInfix "assuming an ordinary day" job.payload.message;
assert lib.hasInfix "do not post a duplicate" job.payload.message;
# SparkyFitness is the read-only source for food, training, sleep and body data.
assert lib.hasInfix "come only from the sparkyfitness tools" job.payload.message;
assert lib.hasInfix "never log, change or delete" job.payload.message;
assert lib.hasInfix "Use only values they return" job.payload.message;
assert !(lib.hasInfix "Logbook charge/sleep/HRV" job.payload.message);
assert unit.after == [ "openclaw-gateway.service" ];
assert unit.requires == [ "openclaw-gateway.service" ];
assert unit.partOf == [ "openclaw-gateway.service" ];
assert unit.wantedBy == [ "multi-user.target" ];
assert unit.serviceConfig.Type == "oneshot" && unit.serviceConfig.RemainAfterExit;
assert unit.serviceConfig.Restart == "on-failure";
true
