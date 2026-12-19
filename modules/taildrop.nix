# Taildrop inbox: files sent with `tailscale file cp <file> <host>:` land in
# simon's Downloads, owned by simon. The `taildrop` layer; asama takes it
# (modules/hosts/asama.nix).
#
# tailscaled only hands received files to root or the tailnet operator, so
# simon becomes the operator (`tailscale set --operator=simon`, through the
# upstream module's tailscaled-set unit) and the receiver runs as simon.
# The operator may also change Tailscale settings; take this layer only where
# simon already has root, as on asama (passwordless sudo).
{
  nixos.modules.taildrop =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.mountainous.taildrop;
      home = config.users.users.simon.home;
      tailscale = config.services.tailscale.package;
    in
    {
      options.mountainous.taildrop.directory = lib.mkOption {
        type = lib.types.str;
        default = "${home}/Downloads";
        description = "Where received Taildrop files go, owned by simon.";
      };

      config = {
        services.tailscale.extraSetFlags = [ "--operator=simon" ];

        systemd.tmpfiles.rules = [ "d ${cfg.directory} 0755 simon users -" ];

        systemd.services.taildrop-receive = {
          description = "Receive Taildrop files into ${cfg.directory}";
          wantedBy = [ "multi-user.target" ];
          wants = [ "tailscaled-set.service" ];
          after = [
            "tailscaled.service"
            "tailscaled-set.service"
          ];
          serviceConfig = {
            User = "simon";
            Group = "users";
            # --loop waits for files and never exits; a name already taken
            # gets a numbered copy instead of replacing Simon's file.
            ExecStart = "${tailscale}/bin/tailscale file get --loop --conflict=rename ${cfg.directory}";
            # Until tailscaled is up and simon is its operator, `file get`
            # is refused; try again.
            Restart = "always";
            RestartSec = 10;
          };
        };
      };
    };
}
