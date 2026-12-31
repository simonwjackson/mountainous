{ self, inputs, ... }:
{
  perSystem = { pkgs, lib, ... }:
    let
      forHost = host: self.nixosConfigurations.${host}.config;
      safe = host:
        let
          cfg = forHost host;
          settings = builtins.fromTOML cfg.mountainous.denialDevice.build.settings;
          condition = builtins.fromTOML cfg.environment.etc."condition.toml".text;
          service = cfg.systemd.user.services.forgerie-launch;
          slice = cfg.systemd.user.units."launch.slice".text;
          # A switch may change defaults, never recreate the user's state.
          state = ".local/state/forgerie-launch";
        in
        assert cfg.mountainous.denialDevice.build.enable;
        assert cfg.nix.settings.max-jobs == 0;
        assert settings.yields_to == [ "session" ] && settings.gpu == "none";
        assert settings.roles == [ "build" ] && settings.rule == "condition";
        assert settings.tested && settings.require_explicit_arch && settings.spillover;
        assert settings.keep_free_mb == 4096 && settings.swap_max_mb == 0 && settings.most_runs == 1;
        assert settings.switch == {
          first_start = "off";
          at_off = "stop";
          wifi = [ "vrackie" ];
          cores = 4;
        };
        assert condition == { has_battery = true; battery_max_c = 45; wishes = [ ]; };
        assert service.unitConfig.ConditionUser == "simon" && cfg.users.users.simon.linger;
        assert lib.hasSuffix "/bin/forgerie-launch serve" service.serviceConfig.ExecStart;
        assert !(service.serviceConfig ? ExecStartPre);
        assert lib.all (rule: !(lib.hasInfix state rule)) cfg.systemd.tmpfiles.rules;
        assert lib.hasInfix "MemoryMax=50%" slice && !(lib.hasInfix "MemoryMax=85%" slice) && !(lib.hasInfix "CPUQuota=" slice);
        true;
    in
    {
      checks.denial-build-awake = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (import ./_session/build-awake-vm.nix { inherit pkgs; });
      checks.denial-build = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        assert lib.all safe [ "asama" "daisen" ];
        assert !(forHost "rokko").mountainous.denialDevice.build.enable;
        assert !((forHost "rokko").systemd.user.services ? forgerie-launch);
        assert !((forHost "rokko").systemd.user.services ? build-awake);
        let
          launcher = import ./_session/static-launch.nix inputs.device-launch;
          config = (forHost "asama").mountainous.denialDevice.build.settings;
        in
        pkgs.runCommand "denial-build" {
          nativeBuildInputs = [ pkgs.jq ];
          defaults = pkgs.writeText "config.toml" config;
        } ''
          # Exercise the installed ARM executable, not a second parser. No
          # user bus or real queue is accessible in the build sandbox.
          export HOME="$TMPDIR" XDG_RUNTIME_DIR="$TMPDIR"
          export FORGERIE_LAUNCH_CONFIG="$defaults"
          launch() { ${pkgs.qemu-user}/bin/qemu-aarch64 ${launcher}/bin/forgerie-launch "$@"; }
          start() {
            rm -f "$HOME/.local/state/forgerie-launch/socket"
            ${pkgs.qemu-user}/bin/qemu-aarch64 ${launcher}/bin/forgerie-launch serve &
            daemon=$!
            for i in $(seq 200); do
              if test -S "$HOME/.local/state/forgerie-launch/socket"; then return; fi
              sleep .05
            done
            exit 1
          }
          stop() { kill "$daemon"; wait "$daemon" || true; }
          start
          launch switch show --json | jq -e '.set == "off" and .tested == true and .accepts == false and .options.at_off == "stop"'
          # v1 still reports these fields, but saved settings and the CLI cannot relax them.
          launch switch show --json | jq -e '.options | .charger == true and .dark_or_docked == false and .wifi_only == true and .wifi == ["vrackie"]'
          for option in 'charger off' 'dark_or_docked on' 'wifi_only off'; do
            if launch switch set $option; then exit 1; else test "$?" = 64; fi
          done
          launch switch set at_off pause
          stop
          start
          launch switch show --json | jq -e '.set == "off" and .options.at_off == "pause"'
          stop
          touch "$out"
        ''
      );
    };
}
