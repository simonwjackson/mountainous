{
  nixos.modules.meetings = { pkgs, ... }: {
    mountainous.serviceApps.meetings = {
      input = "meetings";
      port = 8179;
      serverArgs = [ ];
      environment.MEETINGS_DATA_DIR = "/var/lib/meetings/data";
      schedule = "*-*-* 04:40:00 UTC";
      smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 3 http://127.0.0.1:8179/healthz >/dev/null";
      checkCommand = ''
        test "$("$APP_PACKAGE/bin/meetings-server" --version)" = "meetings-server $APP_VERSION"
      '';
    };
  };
}
