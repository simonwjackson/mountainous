# A headless server that runs unattended without a local display or seat.
{
  nixos.modules.server =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      # A server must stay awake unattended. Ignore lid switches and disable sleep.
      systemd.targets.sleep.enable = lib.mkDefault false;
      systemd.targets.suspend.enable = lib.mkDefault false;
      systemd.targets.hibernate.enable = lib.mkDefault false;
      systemd.targets.hybrid-sleep.enable = lib.mkDefault false;

      services.logind.settings.Login = {
        HandleLidSwitch = lib.mkDefault "ignore";
        HandleLidSwitchDocked = lib.mkDefault "ignore";
      };

      boot.kernelParams = [ "consoleblank=300" ];

      # A server does not move. Automatic timezones gave three servers in one
      # house three zones (Denver, New York and none, seen 2026-10-13). Logs in
      # UTC line up across machines.
      # Korri's product server module (korri 76cef0e3f) turns it on for every
      # device; a mountainous server keeps it off.
      services.automatic-timezoned.enable = lib.mkForce false;
      # Korri's product server module also forces the zone to null (korri
      # main 2af1634da, `lib.mkForce null`), so a mountainous server wins one
      # step above mkForce. checks.baseline requires UTC on every server.
      time.timeZone = lib.mkOverride 49 "UTC";

      # Headless servers do not need Bluetooth.
      hardware.bluetooth.enable = lib.mkForce false;

      # Enable Tailscale subnet routing / exit node capabilities.
      mountainous.tailscale.routingFeatures = lib.mkDefault "both";

      # Weekly store garbage collection.
      nix.gc = {
        automatic = lib.mkDefault true;
        dates = lib.mkDefault "weekly";
        options = lib.mkDefault "--delete-older-than 14d";
      };

      environment.systemPackages = with pkgs; [
        htop
        tmux
        curl
        git
        jq
      ];
    };
}
