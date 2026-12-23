{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  piRestartUnits =
    units: lib.optionals config.mountainous.features.pi-assistant.instances.enable units;
  # A secret rotation restarts Simon's Google app only while it runs.
  googleRestartUnits = lib.optional config.mountainous.features.pi-assistant.people.simon.apps.google.enable "assistant-app-simon-google.service";
in
{
  # Rotate the front-door grant and all three credential copies together.
  sops.secrets.ai-gateway-key-assistant-rakku =
    lib.mkIf config.mountainous.features.ai-gateway.enable
      {
        restartUnits =
          googleRestartUnits
          ++ piRestartUnits [
            "pi-assistant-simon.service"
            "pi-assistant-laure.service"
            "pi-assistant-household.service"
          ];
      };
  # eBay seller credentials, from the old agenix ebay-api-env and
  # ebay-refresh-token. Root reads the env file for the simon unit.
  sops.secrets.ebay-api-env = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    restartUnits = piRestartUnits [ "pi-assistant-simon.service" ];
  };
  sops.secrets.ebay-refresh-token = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    restartUnits = piRestartUnits [ "pi-assistant-simon.service" ];
  };
  sops.templates."pi-assistant-simon-ebay.env" = {
    content = ''
      ${config.sops.placeholder.ebay-api-env}
      ${config.sops.placeholder.ebay-refresh-token}
    '';
    restartUnits = piRestartUnits [ "pi-assistant-simon.service" ];
  };
  # Root reads these; each unit gets a copy as a credential. The admin
  # password is retained for recovery, not given to OpenClaw.
  sops.secrets.scryer-admin-password = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
  };
  # One Scryer account per assistant. Scryer's library grants keep them
  # apart: simon and laure see their own libraries and Family; family
  # sees Family only. Only simon holds app-wide admin rights.
  sops.secrets.scryer-password-simon = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [ "pi-assistant-simon.service" ];
  };
  sops.secrets.scryer-password-laure = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [ "pi-assistant-laure.service" ];
  };
  sops.secrets.scryer-password-family = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [ "pi-assistant-household.service" ];
  };
  sops.secrets.pi-assistant-cliproxyapi-key = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [
      "pi-assistant-simon.service"
      "pi-assistant-laure.service"
      "pi-assistant-household.service"
    ];
  };
  # Set this value before activation: ./scripts/secrets secrets/hosts/rakku.yaml
  # Only Simon's Google service receives it. No Google sign-in in this build.
  sops.secrets.pi-assistant-google-keyring-password = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    owner = "root";
    group = "root";
    mode = "0400";
    restartUnits = googleRestartUnits;
  };
  sops.secrets.google-oauth-client-id = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
  };
  sops.secrets.google-oauth-client-secret = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
  };
  # Only placeholders enter the store. gog imports this Desktop JSON at
  # service start and writes its normalized 0600 credentials.json in HOME.
  sops.templates.google-oauth-client = {
    owner = "pi-simon";
    group = "pi-simon";
    mode = "0400";
    content = builtins.toJSON {
      installed = {
        client_id = config.sops.placeholder.google-oauth-client-id;
        client_secret = config.sops.placeholder.google-oauth-client-secret;
        auth_uri = "https://accounts.google.com/o/oauth2/auth";
        token_uri = "https://oauth2.googleapis.com/token";
        redirect_uris = [ "http://localhost" ];
      };
    };
    restartUnits = googleRestartUnits;
  };
  # The wizard owns the selected account, not an unmanaged unit override.
  # Optional before the first consent; persisted with gog's private state.
  systemd.services.assistant-app-simon-google.serviceConfig.EnvironmentFile = [
    "-/var/lib/pi-assistant-simon/apps/google/.config/gogcli/.calendar-signin.env"
  ];
  sops.secrets.pi-assistant-brave-api-key = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [
      "pi-assistant-simon.service"
      "pi-assistant-laure.service"
      "pi-assistant-household.service"
    ];
  };
  sops.secrets.pi-assistant-groceries-token = {
    sopsFile = ../../secrets/hosts/rakku.yaml;
    mode = "0400";
    restartUnits = piRestartUnits [
      "pi-assistant-simon.service"
      "pi-assistant-laure.service"
      "pi-assistant-household.service"
    ];
  };

}
