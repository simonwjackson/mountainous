# Hosts that never build.
#
# Rakku has 8 GB of memory and runs Home Assistant and the household's
# assistants; Tate is an eMMC Gemini Lake box. A build on either competes with
# the services it runs. Everything they run is built on another machine and
# copied in: the system with rakku-switch-target or `nixos-rebuild
# --target-host`, the assistant's application with pi-assistant-deploy. With
# no local jobs and no remote builders, a build that reaches one of them fails
# at once instead of starting; anything a binary cache holds still downloads.
#
# Hosts that send every build away (layer `send-builds`).
#
# Unzen runs the media services and Pyxis. It overheated (x86_pkg_temp 115 °C,
# load 17) and froze twice on 2026-12-22 while it built for the fleet, so on
# 2026-12-24 Simon decided it builds nothing. Fuji (the chat server) and Yari
# (Matrix, OpenClaw) followed on 2026-12-25. Such a host is no fleet builder,
# runs no CI runner, lets no key start a build on it, and its own Nix daemon
# (the app updater, `nix build` on the host) sends every build to the fleet's
# builders with max-jobs = 0. When none of them can take a build, the build
# fails instead of running on the host.
{ self, ... }:
let
  # The machines that must never build, by name, so dropping the layer from
  # one of them fails the flake instead of quietly letting it build again.
  neverBuild = [
    "rakku"
    "tate"
  ];
  # The machines that build nothing themselves and send every build away.
  sendAway = [
    "fuji"
    "unzen"
    "yari"
  ];
  # What a forced command for a build key runs on a builder.
  buildCommands = [
    "nix-builder-gate"
    "nix-daemon"
    "app-native-build"
  ];
  # Scripts that build on a send-away host as root or the operator: the app
  # updater (modules/fleet/updates/app-updates.nix), the service-app helpers and the
  # Logbook deploy. One job count or empty builder list in them makes the
  # host compile itself again, as Unzen did on 2026-12-25 at 90-95 °C. Each
  # must leave these words out entirely; modules/fleet/updates/_tests/test_app_update.py also checks
  # every command the updater runs.
  onHostScripts = [
    ../../../scripts/app-update.py
    ../../../scripts/service_apps.py
    ../../../scripts/logbook-deploy
  ];
  localBuildWords = [
    "max-jobs"
    "--cores"
    "--builders"
    "--option builders"
    ''"builders"''
  ];
  scriptProblems = lib: builtins.concatMap (
    script:
    let
      text = builtins.readFile script;
    in
    map (word: "${baseNameOf (toString script)} passes ${word}, so a send-away host builds itself") (
      builtins.filter (word: lib.hasInfix word text) localBuildWords
    )
  ) onHostScripts;
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      want = host: ok: msg: lib.optional (!ok) "${host}: ${msg}";
      neverProblems = lib.concatMap (
        host:
        let
          settings = self.nixosConfigurations.${host}.config.nix.settings;
        in
        want host (settings.max-jobs == 0) "max-jobs is ${toString settings.max-jobs}, not 0"
        ++ want host ((settings.builders or "") == "") "it has remote builders"
      ) neverBuild;
      sendProblems = lib.concatMap (
        host:
        let
          c = self.nixosConfigurations.${host}.config;
          machines = map (m: m.hostName) c.nix.buildMachines;
          runners = lib.filterAttrs (_: r: r.enable) c.services.github-runners;
        in
        want host (c.nix.settings.max-jobs == 0) "max-jobs is ${toString c.nix.settings.max-jobs}, not 0"
        ++ want host c.nix.distributedBuilds "distributedBuilds is off"
        ++ want host (builtins.elem "nix-builder-aka" machines) "Aka is not one of its builders"
        ++ want host (builtins.elem "nix-builder-aka-aarch64-linux" machines) "it has no builder for ARM"
        ++ want host (
          !(lib.any (
            key: lib.any (command: lib.hasInfix command key) buildCommands
          ) c.users.users.simon.openssh.authorizedKeys.keys)
        ) "an SSH key may start builds on it"
        ++ want host (!(self.fleet.builders ? ${host})) "it is a fleet builder"
        ++ want host (self.fleet.hostKeys ? ${host}) "it has no fleet host key, so builders refuse it"
        ++ want host (runners == { }) "it runs a GitHub Actions runner"
      ) sendAway;
      problems = neverProblems ++ sendProblems ++ scriptProblems lib;
    in
    {
      checks.no-builds =
        if problems == [ ] then
          pkgs.runCommand "no-builds-check" { } "touch $out"
        else
          throw "no-builds:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.no-builds =
    { lib, ... }:
    {
      nix.settings.max-jobs = lib.mkForce 0;
      nix.settings.builders = lib.mkForce "";
      nix.distributedBuilds = lib.mkForce false;
    };

  nixos.modules.send-builds =
    { lib, ... }:
    {
      nix.settings.max-jobs = lib.mkForce 0;
      mountainous.federation.client = lib.mkForce true;
    };

  # A host that stopped building on 2026-12-25 keeps the build results in its
  # store: the server layer's weekly collection would delete them.
  nixos.modules.keep-store.nix.gc.automatic = false;
}
