# Denial's apps on asama run on GPUI (modules/devices/denial/_session/denial/gpui.nix says
# which one each gets). Denial's settings lock names a GPUI commit, and the
# apps are built with that commit plus a few fixes from Simon's fork. This
# keeps the lock's word true: each app is built with the pin gpui.nix gives
# it and no other, and each pin differs from the locked GPUI only in the
# files listed there. A pin that brings anything else, or a listed file that
# is no longer changed, fails here.
{ self, inputs, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      gpui = import ../denial/_session/denial/gpui.nix inputs;
      named = pname: lib.findFirst (p: (p.pname or "") == pname) null c.environment.systemPackages;
      denial = named "denial";
      apps = {
        "Settings" = denial.passthru.settings or null;
        "the Polkit agent" = denial.passthru.polkitAgent or null;
        "Tasks" = named "denial-tasks";
        "Calls" = named "denial-calls";
        "Clock" = named "denial-clock";
        "Messages" = named "denial-messages";
        "Vector5" = (named "vector5").program or null;
      };
      markup = {
        "Markup" = named "denial-markup";
        "Clip" = named "denial-clip";
        "photo search" = named "denial-photo-search";
      };
      plain = builtins.unsafeDiscardStringContext;
      # The GPUI trees that a package's source copies in beside denial-apps.
      copied =
        drv:
        lib.filter (source: lib.hasInfix (plain "cp -R ${source} $out/gpui") (plain (drv.src.buildCommand or ""))) [
          gpui.locked
          gpui.apps.source
          gpui.markup.source
        ];
      builtWith =
        source:
        lib.mapAttrsToList (
          name: drv:
          lib.assertMsg (
            drv != null && map (s: s.rev) (copied drv) == [ source.rev ]
          ) "asama: ${name} is not installed, or not built with the GPUI that gpui.nix gives it (${source.rev})"
        );
      # What differs between two trees, a folder that only one has as one name.
      compare = pin: ''
        diff -rq ${gpui.locked} ${pin.source} | sed -E \
          -e 's#^Files ${gpui.locked}/(.*) and .* differ$#\1#' \
          -e 's#^Only in (${gpui.locked}|${pin.source})/?([^:]*): (.*)$#\2/\3#' | sort >found || true
        sort ${pkgs.writeText "expected" (lib.concatMapStrings (file: "${file}\n") pin.differs)} >expected
        if ! diff -u expected found; then
          echo "${pin.source.rev} differs from the locked GPUI ${gpui.locked.rev} in other files than gpui.nix says" >&2
          exit 1
        fi
      '';
    in
    {
      checks.asama-denial-gpui =
        assert lib.all lib.id (builtWith gpui.apps.source apps);
        assert lib.all lib.id (builtWith gpui.markup.source markup);
        pkgs.runCommand "asama-denial-gpui" { } ''
          ${compare gpui.apps}
          ${compare gpui.markup}
          touch $out
        '';
    };
}
