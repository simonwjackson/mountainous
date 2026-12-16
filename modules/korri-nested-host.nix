# The host side of Korri as a guest window (Korri ADR 0124), beside
# modules/korri-nested.nix: what simon's session lends Korri, and how simon
# starts Korri's games from his own desktop.
#
# - Audio: the phone runs PipeWire only in simon's session, which owns the
#   speakers. Korri's game audio (korrid's korri-game-audio units) reads the
#   korri account's pulse/native and pipewire-0 sockets with ProtectHome, so
#   simon's two sockets are bind-mounted onto those paths. Korri's own
#   PipeWire sockets stay stopped.
# - /dev/udmabuf for the korri account: Turnip has no
#   VK_EXT_external_memory_host, so Switch recompilations import dma-bufs
#   (the Thor does the same, korri nix/devices/thor/hardware.nix).
# - Display wake: Korri's Home tap runs inputd's `display-wake` action as the
#   korri account, which cannot reach simon's session bus, where
#   denial-portal serves org.freedesktop.ScreenSaver. A relay socket lends
#   it one fixed SimulateUserActivity call there (docs/asama.md, Korri).
# - Desktop icons: each starts korri-play@<game>.service (`korri play`), and
#   a "Korri" icon brings Korri's window back when it was closed. polkit lets
#   simon start exactly these units.
{ ... }:
{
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
      games = {
        mario-kart-world = {
          name = "Mario Kart World";
          icon = "mario-kart-world.png";
        };
        super-mario-bros-wonder = {
          name = "Super Mario Bros. Wonder";
          icon = "wondershot.png";
        };
      };
      # The relay never reads what the client sends, and only the action
      # user's group can traverse its directory, so nothing else on simon's
      # bus opens up.
      wakeActionUser = config.services.korriLinuxInput.inputd.actionUser;
      wakeDirectory = "/run/korri-display-wake";
      wakeSocket = "${wakeDirectory}/wake.sock";
      wakeRelay = pkgs.writeShellApplication {
        name = "korri-display-wake-relay";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.systemd
          pkgs.util-linux
        ];
        text = ''
          state="$XDG_RUNTIME_DIR/korri-display-wake"
          exec 9>"$state.lock"
          flock --nonblock 9 || exit 0
          # At most one call per 500 ms, so a stuck button cannot flood the
          # bus. /proc/uptime counts hundredths of a second since boot.
          now=$(cut -d ' ' -f 1 /proc/uptime | tr -d .)
          last=$(cat "$state.last" 2>/dev/null || echo 0)
          if [ "$now" -ge "$last" ] && [ $((now - last)) -lt 50 ]; then
            exit 0
          fi
          echo "$now" >"$state.last"
          timeout 3 busctl --user --timeout=2 call org.freedesktop.ScreenSaver \
            /org/freedesktop/ScreenSaver org.freedesktop.ScreenSaver SimulateUserActivity
        '';
      };
      icons = "/home/simon/.local/share/icons";
      desktopItems =
        lib.mapAttrsToList (
          id: g:
          pkgs.makeDesktopItem {
            name = "korri-${id}";
            desktopName = g.name;
            comment = "Play in Korri";
            exec = "${systemctl} start --no-block korri-play@${id}.service";
            icon = "${icons}/${g.icon}";
            categories = [ "Game" ];
          }
        ) games
        ++ [
          (pkgs.makeDesktopItem {
            name = "korri";
            desktopName = "Korri";
            comment = "Show Korri's window";
            exec = "${systemctl} start --no-block korri-show.service";
            icon = "applications-games";
            categories = [ "Game" ];
            # Korri's nested Sway names its window `korri` (Korri
            # sway-nested-app-id.patch), so Denial can match this icon to it.
            startupWMClass = "korri";
          })
        ];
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
      # Started from simon's session, once his PipeWire runs.
      # Also starts Korri's compositor when Denial's session (re)starts: the
      # compositor no longer restarts itself after a clean exit.
      systemd.user.services.korri-parent-wayland-access.serviceConfig.ExecStartPost = [
        "${systemctl} start --no-block korri-parent-audio.service"
        "${systemctl} start --no-block korri-compositor.service"
      ];
      # Closing Korri's window ends its Sway with status 0 (Korri
      # sway-nested-close-exit.patch). Only a failure restarts it; the Korri
      # icon or a new Denial session starts it again at once.
      systemd.services.korri-compositor.serviceConfig.Restart = lib.mkForce "on-failure";
      # The shell fails when its window closes and restarts after 5 s; its
      # Requires= then started the compositor again, so Korri reopened by
      # itself. Bound to the compositor, the shell stops with it instead.
      systemd.services.korri-shell.bindsTo = [ "korri-compositor.service" ];

      systemd.tmpfiles.rules = [
        "d ${wakeDirectory} 0710 simon ${config.users.users.${wakeActionUser}.group} -"
      ];
      systemd.user.sockets.korri-display-wake = {
        description = "Let Korri's Home tap wake Denial's dark screen";
        wantedBy = [ "sockets.target" ];
        unitConfig.ConditionUser = "simon";
        socketConfig = {
          ListenStream = wakeSocket;
          # simon cannot give the socket to group korri; the directory
          # (0710 simon:korri) decides who may connect.
          SocketMode = "0666";
          Accept = true;
          MaxConnections = 2;
        };
      };
      systemd.user.services."korri-display-wake@" = {
        description = "Wake Denial's screen for Korri's Home tap";
        unitConfig.ConditionUser = "simon";
        serviceConfig = {
          ExecStart = lib.getExe wakeRelay;
          RuntimeMaxSec = 5;
        };
      };
      services.korriLinuxInput.inputd.actions.display-wake.command = [
        "${pkgs.socat}/bin/socat"
        "-u"
        "OPEN:/dev/null"
        "UNIX-CONNECT:${wakeSocket}"
      ];

      systemd.services."korri-play@" = {
        description = "Play %I in Korri";
        serviceConfig = {
          Type = "oneshot";
          ExecStartPre = show;
          ExecStart = "/run/current-system/sw/bin/korri play %I";
        };
      };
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
                 unit == "korri-show.service" ||
                 /^korri-play@[a-z0-9-]+\.service$/.test(unit))) {
              return polkit.Result.YES;
            }
          }
        });
      '';

      services.udev.extraRules = ''
        KERNEL=="udmabuf", RUN+="${pkgs.acl}/bin/setfacl -m u:korri:rw /dev/udmabuf"
      '';

      environment.systemPackages = desktopItems;
    };
}
