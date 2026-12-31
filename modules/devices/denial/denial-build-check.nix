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
        assert settings.roles == [ "build" ] && settings.rule == "condition";
        assert !settings.tested && settings.require_explicit_arch && settings.spillover;
        assert settings.switch == {
          first_start = "off";
          at_off = "stop";
          charger = true;
          dark_or_docked = true;
          wifi_only = true;
          wifi = [ "vrackie" ];
          cores = 4;
        };
        assert condition == { has_battery = true; battery_max_c = 45; wishes = [ ]; };
        assert service.unitConfig.ConditionUser == "simon" && cfg.users.users.simon.linger;
        assert lib.hasSuffix "/bin/forgerie-launch serve" service.serviceConfig.ExecStart;
        assert !(service.serviceConfig ? ExecStartPre);
        assert lib.all (rule: !(lib.hasInfix state rule)) cfg.systemd.tmpfiles.rules;
        assert lib.hasInfix "MemoryMax=50%" cfg.environment.etc."systemd/user/launch.slice.d/zz-device.conf".text && !(lib.hasInfix "CPUQuota=" slice);
        true;
    in
    {
      checks.denial-build-awake = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (import ./_session/build-awake-vm.nix { inherit pkgs; });
      checks.denial-build = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        assert lib.all safe [ "asama" "daisen" ];
        assert !(forHost "tabs6").mountainous.denialDevice.build.enable;
        assert !((forHost "tabs6").systemd.user.services ? forgerie-launch);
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
          launch switch show --json | jq -e '.set == "off" and .tested == false and .accepts == false and .options.at_off == "stop"'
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
