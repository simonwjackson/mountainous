# Household policy and app grants. Runtime switches belong to the host:
# stopping a core must not revoke independent apps or remove their state.
{ inputs }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The eBay seller tools and their runtime dependencies, locked in
  # modules/pi/pi-ebay-seller (runtime only: the upstream lock has entries
  # without integrity). Pi supplies the pi-* and typebox peers.
  ebaySellerModules = pkgs.importNpmLock.buildNodeModules {
    npmRoot = ./pi-ebay-seller;
    nodejs = pkgs.nodejs;
    derivationArgs.npmFlags = [
      "--legacy-peer-deps"
      "--ignore-scripts"
    ];
  };
  # The Scryer skill signs in with scryer-username and scryer-password.
  scryerAccount = user: {
    scryer-username = "${pkgs.writeText "scryer-username-${user}" user}";
    scryer-password = config.sops.secrets."scryer-password-${user}".path;
  };
  ebaySeller = pkgs.runCommand "pi-ebay-seller" { } ''
    mkdir -p $out
    cp -r ${inputs.pi-ebay-seller}/package.json ${inputs.pi-ebay-seller}/extensions $out/
    ln -s ${ebaySellerModules}/node_modules $out/node_modules
  '';
in
{
  # Simon's and Laure's assistants, and their shared one, behind
  # https://assistant.hummingbird-lake.ts.net.
  mountainous.features.pi-assistant = {
    # Simon's ~/.agents/skills, as a snapshot in the shared skills
    # profile, for every assistant: Simon's, Laure's, and the Household's.
    sharedSkills.agents = "/nix/var/nix/profiles/per-user/pi-assistant/skills/agents";
    # The agent-browser skill drives a headless Chromium.
    sharedPackages = [
      pkgs.agent-browser
      pkgs.chromium
    ];
    people = {
      simon = {
        voicePort = 4317;
        webPort = 4318;
        # Simon's assistant clones, pushes, and opens pull requests as him.
        github = true;
        # Training in the Assistant: Logbook on loopback and the Coach skill.
        logbook = true;
        remoteApps.forgerie = {
          title = "Forgerie";
          url = "http://zao.hummingbird-lake.ts.net:3190/mcp";
        };
        # Logbook's dates are [start,end): today and the six preceding days.
        defaultViews.logbook = {
          tool = "days_summary";
          input = {
            start = "$today-6d";
            end = "$today+1d";
          };
        };
        # Simon's own apps (assistant/apps, assistant core ADR 0006).
        # The to-do board retired when Atlas replaced it (ADR 0017); its
        # data stays in apps/todo-board as a backup.
        apps.google = {
          # Off, not removed (Simon, 2026-12-05: "Let's shut down the
          # Gmail service"). The gog sign-in, its secrets and
          # /var/lib/pi-assistant-simon/apps/google stay; set true to restore.
          enable = false;
          title = "Google";
          port = 3171;
          readOnlyTools = [
            "calendar_busy"
            "family_calendar_events"
            "mail_list"
            "mail_read"
            "mail_not_mine"
            "mail_proposals"
          ];
          credentials = {
            gog-keyring-password = config.sops.secrets.pi-assistant-google-keyring-password.path;
            gog-oauth-client = config.sops.templates.google-oauth-client.path;
            decide-api-key = config.sops.secrets.ai-gateway-key-assistant-rakku.path;
            mechanical-api-key = config.sops.secrets.ai-gateway-key-assistant-rakku.path;
          };
          # "Family" (Simon is owner). family_calendar_events reads only this
          # calendar, for Laure's OpenClaw agent through claw-family-calendar.
          environment.GOOGLE_FAMILY_CALENDAR_ID = "46g7he3srihobgru1lmoegsar8@group.calendar.google.com";
          environment.GOOGLE_LABEL_ALLOWLIST = "Not Me";
          environment.GOOGLE_NOT_MINE_SENDERS = "nicholaschamberlaine.co.uk,clearscore.com,platform.quilter.com,spartoo.com,vodacom.co.tz,angelic-messages-guidance.com,globalmoneyline.com,bark.com,bnesim.com,la-meteo-mail.fr,prewards.palladiumhotelgroup.com,actualite.20minutes.fr,actualites.letribunaldunet.fr,mesrecettesfaciles.fr,supertoinette.com,futur-logement.com,minor-hotels.com,oldfonthillabbey.com,keeyns.com";
          # Gmail modify consent is present, but triage stays off. This
          # step prepares claw-gmail on Rakku without connecting a gateway
          # or changing the inbox (assistant core ADR 0021).
          environment.GOOGLE_POLL_DISABLED = "1";
        };
        apps.maps = {
          title = "Maps";
          port = 3172;
          readOnlyTools = [ "travel_time" ];
          environment.VALHALLA_URL = "https://valhalla.hummingbird-lake.ts.net";
        };
        skills.scryer = "/nix/var/nix/profiles/per-user/pi-assistant/skills/scryer";
        skills.coach = "/nix/var/nix/profiles/per-user/pi-assistant/skills/coach";
        credentials = scryerAccount "simon";
        # eBay acts as Simon (offers, buyer messages), so only his
        # assistant gets it. Laure and Household do not.
        extensions.ebay-seller = ebaySeller;
        environmentFiles = [ config.sops.templates."pi-assistant-simon-ebay.env".path ];
      };
      laure = {
        voicePort = 4327;
        webPort = 4328;
        skills.scryer = "/nix/var/nix/profiles/per-user/pi-assistant/skills/scryer";
        credentials = scryerAccount "laure";
      };
    };
    household = {
      skills.scryer = "/nix/var/nix/profiles/per-user/pi-assistant/skills/scryer";
      credentials = scryerAccount "family";
    };
    tailnet = "hummingbird-lake.ts.net";
    # Vela's /surface link (Vela ADR 0007).
    extraWebOrigins = [ config.mountainous.features.vela.origin ];
    homePlace = "Denver|39.739|-104.985|America/Denver";
    # Keep the compatible option name. The front door now owns this port.
    cliproxyapiPort = 8430;
    cliproxyapiKeyFile = config.sops.secrets.ai-gateway-key-assistant-rakku.path;
    braveApiKeyFile = config.sops.secrets.pi-assistant-brave-api-key.path;
    # The groceries service app on Rakku keeps its existing tailnet node.
    # Only while that app is on.
    groceries = lib.mkIf (config.mountainous.serviceApps.groceries.enable or false) {
      url = "https://groceries.hummingbird-lake.ts.net";
      tokenFile = config.sops.secrets.pi-assistant-groceries-token.path;
    };
    lanes = {
      chat = "cliproxyapi/claude-opus-5-5";
      creative = "cliproxyapi/claude-opus-5-5";
      mechanical = "cliproxyapi/gpt-6.1-sol";
      background = "cliproxyapi/gemini-3.8-flash-high";
    };
    laneFallbacks = {
      chat = [ "cliproxyapi/gpt-6.1-sol" ];
      creative = [ "cliproxyapi/gpt-6.1-sol" ];
      mechanical = [ "cliproxyapi/claude-opus-5-5" ];
      background = [
        "cliproxyapi/gpt-6.1-sol"
        "cliproxyapi/claude-opus-5-5"
      ];
    };
  };
  imports = [ ./_credentials.nix ];
}
