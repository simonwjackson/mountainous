# Which server of Forgerie starts on this machine: one place names it, the link `server` in the account's state folder. The system's unit
# starts a guard (post-read.sh), the guard starts what the link names, and forgerie-update reads and moves the same link.
#
# /etc/forgerie-server.json says which pair a system was made for. Nothing starts because of it: forgerie-update moves the link and the pins
# there, with the server off. A start of the machine, an older generation or a switch by hand leave the link alone, so the server stays the
# newest that had this data.
#
# AN OLDER GENERATION names a server in its own unit, and that one must never open today's data. So the guard and a drop-in that starts it
# lie in the account's home as plain files: they are there whichever generation runs, and no clean-up of the store breaks them. The
# drop-in lies in two places, either of which is enough. systemd merges them over every generation's unit.
{ user, home }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mountainous.forgerie;
  guard = "${home}/.local/state/forgerie-rs/post-read.sh";
  # Word for word what the guard itself looks for in `--loaded`.
  start = "/run/current-system/sw/bin/bash ${guard}";
  dropin = pkgs.writeText "90-scoped-release.conf" ''
    [Service]
    ExecStart=
    ExecStart=${start}
    RestartPreventExitStatus=78
  '';
in
{
  options.mountainous.forgerie = {
    runner = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "The runner that belongs to `package`, as its share/forgerie/post-read-v1 names it.";
    };
    commit = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "The commit of `package`.";
    };
    back = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "forgerie-back: `check-rollback` is asked before an older server comes back.";
    };
    mayGoBack = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf (lib.types.listOf lib.types.ints.positive));
      default = { };
      example = {
        launcher.kept = [
          9
          10
        ];
      };
      description = "Formats that the build before reads although the new one says no: from exactly this one to exactly that one. Only after a trial.";
    };
  };

  config = lib.mkIf (cfg.package != null) {
    environment.etc."forgerie-server.json".text = builtins.toJSON {
      server = "${cfg.package}";
      # A test may have a server alone. Then no updater takes this system: the pair has to be whole.
      runner = lib.optionalString (cfg.runner != null) "${cfg.runner}";
      inherit (cfg) commit mayGoBack;
      back = lib.optionalString (cfg.back != null) "${cfg.back}/bin/forgerie-back";
    };

    systemd.user.services.forgerie-rs-server.serviceConfig = {
      ExecStart = start;
      RestartPreventExitStatus = 78;
    };

    systemd.services.forgerie-guard = {
      description = "The guard that Forgerie's server starts through, whichever generation runs";
      wantedBy = [ "multi-user.target" ];
      before = [ "user@${toString config.users.users.${user}.uid}.service" ];
      unitConfig.RequiresMountsFor = [ home ];
      path = [ pkgs.diffutils ];
      script = ''
        put() {
          cmp -s "$1" "$2" && [ ! -L "$2" ] && return
          mkdir -p "''${2%/*}"; cp "$1" "$2.new"; chmod "$3" "$2.new"; sync "$2.new"; mv -T "$2.new" "$2"; echo "put: $2"
        }
        put ${./post-read.sh} ${guard} 0755
        for d in user user.control; do
          put ${dropin} ${home}/.config/systemd/$d/forgerie-rs-server.service.d/90-scoped-release.conf 0644
        done
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = user;
      };
    };
  };
}
