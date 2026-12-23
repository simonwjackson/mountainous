# The host side of Korri as a guest window (Korri ADR 0124), beside
# modules/devices/korri/korri-nested.nix: what simon's session lends Korri, and the icon that
# brings Korri's window back.
#
# - Audio: the phone runs PipeWire only in simon's session, which owns the
#   speakers. Korri's game audio (korrid's korri-game-audio units) reads the
#   korri account's pulse/native and pipewire-0 sockets with ProtectHome, so
#   simon's two sockets are bind-mounted onto those paths. Korri's own
#   PipeWire sockets stay stopped.
# - /dev/udmabuf for the korri account: Turnip has no
#   VK_EXT_external_memory_host, so Switch recompilations import dma-bufs
#   (the Thor does the same, korri nix/devices/thor/hardware.nix).
# - Desktop icon: the "Korri" icon is the only thing that opens Korri's
#   window. It never opens by itself: not at boot, not when Denial's session
#   (re)starts, not on a switch (Simon, 2026-12-21). korrid still starts the
#   compositor for a game launch (Korri's KORRID_COMPOSITOR_START_UNIT).
#   Games start from Korri itself; the desktop lists none (Simon,
#   2026-12-15). polkit lets simon start exactly the units below.
#   checks.korri-nested-host keeps every nested host this way.
{ config, self, ... }:
let
  hosts = config.nixos.enrolledHosts;
  nestedHosts = builtins.filter (name: builtins.elem "korri-nested-host" hosts.${name}.layers) (
    builtins.attrNames hosts
  );
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatMap (
        name:
        let
          s = self.nixosConfigurations.${name}.config.systemd.services;
          want = ok: msg: lib.optional (!ok) "${name}: ${msg}";
        in
        want (
          s.korri-compositor.wantedBy == [ ]
        ) "korri-compositor is wanted by a target, so a boot or switch opens Korri"
        ++ want (
          s.korri-shell.wantedBy == [ ]
        ) "korri-shell is wanted by a unit, and its Requires= opens Korri"
        ++ want (builtins.elem "korri-parent-audio.service" s.korri-compositor.wants) "korri-compositor does not lend simon's audio"
        ++ want (
          !(lib.any (lib.hasInfix "korri-compositor") (
            self.nixosConfigurations.${name}.config.systemd.user.services.korri-parent-wayland-access.serviceConfig.ExecStartPost
              or [ ]
          ))
        ) "Denial's session start opens Korri"
      ) nestedHosts;
    in
    {
      checks.korri-nested-host =
        if problems == [ ] then
          pkgs.runCommand "korri-nested-host" { } "touch $out"
        else
          throw "korri-nested-host:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.korri-nested-host =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      parentRuntime = "/run/user/${toString config.users.users.simon.uid}";
      korriUid = toString config.services.korriProduct.runtimeAccount.uid;
      korriRuntime = "/run/user/${korriUid}";
      systemctl = "${config.systemd.package}/bin/systemctl";
      sockets = [
        "pulse/native"
        "pipewire-0"
      ];
      lendAudio = pkgs.writeShellScript "korri-parent-audio-lend" ''
        set -eu
        for _ in $(seq 1 60); do
          ok=1
          for s in ${lib.escapeShellArgs sockets}; do [ -S "${parentRuntime}/$s" ] || ok=0; done
          [ -d ${korriRuntime} ] || ok=0
          [ "$ok" = 1 ] && break
          sleep 1
        done
        ${systemctl} --user -M korri@ stop pipewire-pulse.socket pipewire.socket || true
        install -d -o korri -g korri ${korriRuntime}/pulse
        for s in ${lib.escapeShellArgs sockets}; do
          t="${korriRuntime}/$s"
          ${pkgs.util-linux}/bin/mountpoint -q "$t" && ${pkgs.util-linux}/bin/umount "$t"
          rm -f "$t"
          install -m 0600 -o korri -g korri /dev/null "$t"
          ${pkgs.util-linux}/bin/mount --bind "${parentRuntime}/$s" "$t"
        done
      '';
      unlendAudio = pkgs.writeShellScript "korri-parent-audio-unlend" ''
        for s in ${lib.escapeShellArgs sockets}; do
          ${pkgs.util-linux}/bin/umount "${korriRuntime}/$s" 2>/dev/null || true
        done
      '';
      # Bring Korri's window to the front. Denial cannot raise another
      # program's window, but a new Korri window opens on top, so with no game
      # running the compositor restarts (about 2 s). With a game running it is
      # left alone: a restart would end the game.
      # A closed window ends Korri's Sway (exit 0, no automatic restart), so
      # a stopped compositor starts at once.
      show = pkgs.writeShellScript "korri-show" ''
        if ! ${systemctl} is-active --quiet korri-compositor.service; then
          ${systemctl} reset-failed korri-compositor.service 2>/dev/null || true
          exec ${systemctl} start korri-compositor.service
        fi
        if { /run/current-system/sw/bin/korri status 2>/dev/null || true; } \
          | ${pkgs.gnugrep}/bin/grep -q 'no host launch is active'; then
          ${systemctl} restart korri-compositor.service
        fi
      '';
      desktopItem = pkgs.makeDesktopItem {
        name = "korri";
        desktopName = "Korri";
        comment = "Show Korri's window";
        exec = "${systemctl} start --no-block korri-show.service";
        icon = "applications-games";
        categories = [ "Game" ];
        # Korri's nested Sway names its window `korri` (Korri
        # sway-nested-app-id.patch), so Denial can match this icon to it.
        startupWMClass = "korri";
      };
    in
    {
      systemd.services.korri-parent-audio = {
        description = "Lend simon's PipeWire to Korri's game audio";
        after = [
          "user@${toString config.users.users.simon.uid}.service"
          "user@${korriUid}.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = lendAudio;
          ExecStop = unlendAudio;
        };
      };
      # Started from simon's session, once his PipeWire runs. It lends audio
      # only; Korri's window opens from the icon alone.
      systemd.user.services.korri-parent-wayland-access.serviceConfig.ExecStartPost = [
        "${systemctl} start --no-block korri-parent-audio.service"
      ];
      # Korri's product wants the compositor from multi-user.target, so every
      # boot and every switch that finds it stopped opened Korri's window.
      # Nothing wants it here: the icon (korri-show) or a game launch
      # (korrid) starts it, and it lends simon's audio as it starts.
      systemd.services.korri-compositor.wantedBy = lib.mkForce [ ];
      systemd.services.korri-compositor.wants = [ "korri-parent-audio.service" ];
      # Closing Korri's window ends its Sway with status 0 (Korri
      # sway-nested-close-exit.patch). Only a failure restarts it; the Korri
      # icon starts it again.
      systemd.services.korri-compositor.serviceConfig.Restart = lib.mkForce "on-failure";
      # The ready compositor starts the shell (its ExecStartPost, Korri's
      # shell module). The shell's Requires= starts the compositor, so
      # nothing else may want the shell: not multi-user.target, and not
      # korri-shell-credentials, which a switch restarts.
      systemd.services.korri-shell.wantedBy = lib.mkForce [ ];
      # The shell fails when its window closes and restarts after 5 s; its
      # Requires= then started the compositor again, so Korri reopened by
      # itself. Bound to the compositor, the shell stops with it instead.
      systemd.services.korri-shell.bindsTo = [ "korri-compositor.service" ];

      systemd.services.korri-show = {
        description = "Show Korri's window in Denial";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = show;
        };
      };

      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              subject.user == "simon") {
            var unit = action.lookup("unit") || "";
            var verb = action.lookup("verb") || "";
            if (verb == "start" &&
                (unit == "korri-parent-audio.service" ||
                 unit == "korri-compositor.service" ||
                 unit == "korri-show.service")) {
              return polkit.Result.YES;
            }
          }
        });
      '';

      services.udev.extraRules = ''
        KERNEL=="udmabuf", RUN+="${pkgs.acl}/bin/setfacl -m u:korri:rw /dev/udmabuf"
      '';

      environment.systemPackages = [ desktopItem ];
    };
}
