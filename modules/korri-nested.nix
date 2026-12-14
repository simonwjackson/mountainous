# The `korri-nested` layer: Korri as one window in the user's Denial session
# (Korri ADR 0124). Korri's own Sway runs as the korri account with the
# wlroots Wayland backend, a client of simon's Denial socket. It never takes
# Denial's DRM seat. Use it with the `korri` layer on a host whose shell is
# Denial (asama; asama-vm through `phone`).
{ ... }:
{
  nixos.modules.korri-nested =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      parentUid = toString config.users.users.simon.uid;
      parentRuntime = "/run/user/${parentUid}";
      # Denial names its listener with Smithay's first free wayland-N, and
      # it is the first compositor in simon's session.
      parentDisplay = "wayland-1";
      parentSocket = "${parentRuntime}/${parentDisplay}";
      setfacl = "${pkgs.acl}/bin/setfacl";
      # Grants the compositor-only group exactly two things: traverse on
      # simon's runtime directory and read/write on Denial's socket. Korri's
      # module creates the group and gives it to korri-compositor.service
      # only (never to the korri account, games or plugins).
      grant = pkgs.writeShellScript "korri-parent-wayland-grant" ''
        set -eu
        if [ "''${WAYLAND_DISPLAY:-}" != ${lib.escapeShellArg parentDisplay} ]; then
          echo "Denial published WAYLAND_DISPLAY=''${WAYLAND_DISPLAY:-unset}; Korri expects ${parentDisplay}" >&2
          exit 1
        fi
        socket=${lib.escapeShellArg parentSocket}
        if [ ! -S "$socket" ] || [ -L "$socket" ]; then
          echo "$socket is not Denial's socket" >&2
          exit 1
        fi
        ${setfacl} -m g:korri-parent-wayland:x -- ${lib.escapeShellArg parentRuntime}
        ${setfacl} -m g:korri-parent-wayland:rw -- "$socket"
      '';
      revoke = pkgs.writeShellScript "korri-parent-wayland-revoke" ''
        ${setfacl} -x g:korri-parent-wayland -- ${lib.escapeShellArg parentRuntime} || true
        if [ -S ${lib.escapeShellArg parentSocket} ]; then
          ${setfacl} -x g:korri-parent-wayland -- ${lib.escapeShellArg parentSocket} || true
        fi
      '';
    in
    {
      # The parent session owns the power key (Denial handles a short press;
      # Korri ADR 0124). Korri's product would power the phone off.
      services.logind.settings.Login.HandlePowerKey = lib.mkForce "ignore";
      # Power policy is the parent's too: Denial holds its own GPU floor, and
      # Korri's loop would rewrite the devfreq governor and cpuidle states.
      services.korri.clockGovernor.enable = lib.mkForce false;
      # Screen blanking is the parent's too. Korri's idle timer powers its
      # nested output off after 5 minutes without Korri input, and a
      # powered-off nested output leaves Denial no window to show.
      systemd.services.korri-display-idle.enable = lib.mkForce false;

      # Korri's default runtime UID is 1000, which simon holds.
      services.korriProduct.runtimeAccount.uid = 56774;

      # deniald publishes WAYLAND_DISPLAY to the user manager and only then
      # starts denial-session.target. When deniald restarts (also in the same
      # login) it stops the graphical session first and the socket is new,
      # so the grant follows the target and needs no polling.
      systemd.user.services.korri-parent-wayland-access = {
        description = "Let Korri's compositor reach Denial's Wayland socket";
        wantedBy = [ "denial-session.target" ];
        partOf = [ "denial-session.target" ];
        unitConfig.ConditionUser = "simon";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = grant;
          ExecStop = revoke;
          # No filesystem sandboxing: in a user unit it needs a user
          # namespace, where the compositor group is unmapped and setfacl
          # fails with EINVAL. The scripts touch only the two paths above.
        };
      };

      services.korriLinuxHost.compositor = {
        backend = "wayland";
        inherit parentSocket;
        # Keyboard and pointer reach Korri's Sway through Denial's seat;
        # controllers keep InputPlumber -> inputd -> korrid.
        allowedInputIdentifiers = lib.mkForce [ ];
        localInput.enable = false;
        renderDevice = lib.mkDefault "/dev/dri/renderD128";
        mainDisplay = "WL-1";
        # Denial sizes the nested output; the mode is not applied.
        displays = [
          {
            name = "WL-1";
            mode = "1216x2688@60Hz";
            x = 0;
            y = 0;
            touch = null;
            # Korri's wlroots follows Denial's fractional scale (2.5 on the
            # panel) and renders at full resolution; scale 1 lays Korri out at the
            # panel's 2688x1215 (Simon, 2026-12-14: "it matches the phone").
            # A user setting for this comes later.
            scale = 1;
          }
        ];
      };
    };
}
