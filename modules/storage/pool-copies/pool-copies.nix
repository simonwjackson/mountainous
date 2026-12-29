# Folders of a bcachefs root that keep one copy of each file, where the pool itself keeps two.
#
#   mountainous.poolCopies.one."/srv/games" = { };
#
# The setting lies on the folder, and what is made inside takes it over. A folder that is not there yet is made as a
# subvolume, so that a snapshot of the folder around it leaves it out. One that is there keeps its files; the pool
# rewrites them to one copy in the background.
#
# A folder that leaves the list keeps its setting. By hand: bcachefs set-file-option --data_replicas=2 PATH
#
# steamLibraries: `steamapps` folders, by pattern, that some program makes later. Only the games in them get one copy;
# compatdata holds saves and stays at two. Steam moves a finished download from `downloading` to `common`, and bcachefs
# refuses to move a folder between two settings. So all of a library's folders get theirs in one go.
let
  poolCopies =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      cfg = config.mountainous.poolCopies;
      run = pkgs.writeShellApplication {
        name = "pool-copies";
        runtimeInputs = [
          config.boot.bcachefs.package
          pkgs.attr
          pkgs.coreutils
        ];
        text = builtins.readFile ./pool-copies.sh;
      };
    in
    {
      options.mountainous.poolCopies = {
        one = mkOption {
          default = { };
          description = "Folders that keep one copy.";
          type = types.attrsOf (
            types.submodule {
              options = {
                user = mkOption {
                  type = types.str;
                  default = "root";
                };
                group = mkOption {
                  type = types.str;
                  default = "root";
                };
                mode = mkOption {
                  type = types.strMatching "[0-7]{4}";
                  default = "0755";
                };
              };
            }
          );
        };
        steamLibraries = mkOption {
          type = types.listOf (types.strMatching "/[^ ]+/steamapps");
          default = [ ];
          description = "Patterns of steamapps folders whose games keep one copy.";
        };
      };

      config = lib.mkIf (cfg.one != { } || cfg.steamLibraries != [ ]) {
        assertions = [
          {
            assertion = config.fileSystems."/".fsType == "bcachefs";
            message = "mountainous.poolCopies needs a bcachefs root.";
          }
        ];
        systemd.services.pool-copies = {
          description = "One copy for the folders whose files can be had again";
          wantedBy = [ "sysinit.target" ];
          # Before anything writes there, and before tmpfiles makes one of them as a plain folder.
          before = [
            "sysinit.target"
            "systemd-tmpfiles-setup.service"
            "shutdown.target"
          ];
          after = [ "local-fs.target" ];
          conflicts = [ "shutdown.target" ];
          unitConfig.DefaultDependencies = false;
          unitConfig.RequiresMountsFor = lib.attrNames cfg.one;
          environment.STEAM = lib.concatStringsSep "\n" cfg.steamLibraries;
          script = ''
            ${lib.getExe run} <<'LINES'
            ${lib.concatStringsSep "\n" (
              lib.mapAttrsToList (path: f: "${f.user} ${f.group} ${f.mode} ${path}") cfg.one
            )}
            LINES
          '';
          serviceConfig = {
            Type = "oneshot";
            Nice = 10;
          };
        };
        systemd.timers.pool-copies = lib.mkIf (cfg.steamLibraries != [ ]) {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:20";
        };
      };
    };
in
{
  nixos.modules.pool-copies = poolCopies;
}
