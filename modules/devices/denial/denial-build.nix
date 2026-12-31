# The device takes queue runs only. The launcher owns switch.json, including
# all tile edits. The system supplies the starting values and the safety gates.
{ config, inputs, ... }:
let
  inherit (config.nixos) modules;
  launcher = import ./_session/static-launch.nix inputs.device-launch;
in
{
  nixos.modules.denial-build =
    { config, lib, pkgs, ... }:
    let
      cfg = config.mountainous.denialDevice.build;
      folder = "${config.users.users.simon.home}/.config/forgerie-launch";
      file = pkgs.writeText "config.toml" cfg.settings;
    in
    {
      imports = [ modules.launch modules.launch-behind-desktop ./_session/build-awake.nix ];
      options.mountainous.denialDevice.build = {
        tested = lib.mkEnableOption "queue work after a watched heat test below 45 °C";
        settings = lib.mkOption {
          type = lib.types.lines;
          readOnly = true;
          description = "Launcher settings installed for simon.";
        };
      };
      config = {
        assertions = [ {
          assertion = config.nix.settings.max-jobs == 0;
          message = "A Denial build device must not take direct Nix builds.";
        } ];
        mountainous.denialDevice.build = {
          enable = true;
          settings = ''
            roles = ["build"]
            rule = "condition"
            tested = ${lib.boolToString cfg.tested}
            require_explicit_arch = true
            spillover = true
            yields_to = ["session"]
            gpu = "none"
            keep_free_mb = 4096
            swap_max_mb = 0
            most_runs = 1

            # The explicit table requires external power and listed Wi-Fi, even on manual On.
            [switch]
            first_start = "off"
            wifi = ["vrackie"]
            cores = 4
            at_off = "stop"
          '';
        };
        environment.etc."condition.toml".text = ''
          has_battery = true
          battery_max_c = 45
          wishes = []
        '';
        environment.systemPackages = [ launcher ];
        users.users.simon.linger = true;
        systemd.tmpfiles.rules = [
          "d ${folder} 0755 simon users -"
          "L+ ${folder}/config.toml - simon users - ${file}"
        ];
        # No local nix-daemon builds, hence no launch-cap service. Keep half
        # for the session even if several processes share a single run.
        systemd.user.units."launch.slice".text = lib.mkForce (lib.replaceStrings
          [ "MemoryMax=85%" ] [ "MemoryMax=50%" ]
          (builtins.readFile ../../fleet/launch/files/launch.slice.conf));
        systemd.user.services.forgerie-launch = {
          description = "Run queued work when the device allows it";
          wantedBy = [ "default.target" ];
          unitConfig = {
            ConditionUser = "simon";
            StartLimitIntervalSec = 0;
          };
          environment = {
            PATH = lib.mkForce "${lib.makeBinPath [ pkgs.networkmanager pkgs.coreutils ]}:/run/wrappers/bin:/run/current-system/sw/bin";
            # The daemon never starts with missing defaults, even before tmpfiles.
            FORGERIE_LAUNCH_CONFIG = "${file}";
          };
          serviceConfig = {
            ExecStart = "${launcher}/bin/forgerie-launch serve";
            Restart = "always";
            RestartSec = 1;
            KillMode = "process";
            CPUWeight = 1000;
            LimitNOFILE = "1024:524288";
          };
        };
      };
    };
}
