# No private models in the check output or cache. Inspect the built system
# separately with modules/devices/denial/_session/denial/check-photo-profile.sh.
{ self, inputs, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      npud = c.hardware.nx809j.npu.npud;
      package = name: lib.findFirst (p: (p.pname or "") == name) null c.environment.systemPackages;
      watcher = package "denial-photo-search";
      markup = package "denial-markup";
      models = m: "--models ${m.package}/share/npud/models";
    in
    {
      checks.asama-photo-search =
        assert watcher.src == markup.src && watcher.cargoDeps == markup.cargoDeps;
        assert watcher.version == inputs.markup-source.shortRev;
        assert (package "denial").shell.version == inputs.asama-denial-source.shortRev;
        assert lib.elem watcher c.systemd.packages;
        assert lib.elem watcher.activation c.services.dbus.packages;
        assert lib.elem "graphical-session.target" c.systemd.user.services.denial-photo-search.wantedBy;
        assert npud.photoModels.enable && npud.ocrModels.enable;
        assert lib.all (path: lib.elem path c.environment.pathsToLink) [
          "/share/denial-photo-search"
          "/share/npud/models"
        ];
        assert lib.hasSuffix "${models npud.ocrModels} ${models npud.photoModels}"
          c.systemd.services.npud.serviceConfig.ExecStart;
        pkgs.runCommand "asama-photo-search-check" { } "touch $out";
    };
}
