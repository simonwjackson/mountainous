{ lib, host }:
let
  people = import ../_lib/openclaw-people.nix;
  simon = host.containers.claw-simon.config;
  laure = host.containers.openclaw.config;
  instructions = builtins.readFile ../_lib/openclaw-mail/AGENTS.md;
  brief = people.simon.morningBriefPrompt;
in
# The hourly job that filed mail is dropped (Simon, 2026-12-27): nothing declares it and nothing switches it on.
assert !(simon.systemd.services ? openclaw-mail-filing);
assert !(laure.systemd.services ? openclaw-mail-filing);
assert lib.all (text: lib.hasInfix text instructions) [
  "Never label or archive mail"
  "Brief requests are read-only"
];
assert lib.all (text: lib.hasInfix text brief) [
  "claw-gmail__mail_queue {}"
  "needsYou, unsure and filedToday"
  "App-only actions belong to Simon's button presses"
  "Mail unavailable; try again"
];
assert !(lib.hasInfix "overnight Mail are not connected" brief);
assert !(lib.hasInfix "No mail reads" brief);
assert !(lib.hasInfix "sessions_send" people.laure.morningBriefPrompt);
true
