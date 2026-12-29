# An app that is off runs nothing anywhere and keeps its account and state. An
# app that is on has its deploy profile and its nightly update.
{
  hosts,
  deploy,
  lib,
}:
let
  updates = hosts.unzen.mountainous.appUpdates;
  units = c: lib.attrNames c.systemd.services ++ lib.attrNames c.systemd.timers;
  persisted =
    c: map (entry: entry.directory) c.environment.persistence."/tundra/permafrost".directories;
  offOn =
    host: name:
    let
      c = hosts.${host};
      mine = lib.filter (unit: unit == name || lib.hasPrefix "${name}-" unit) (units c);
    in
    lib.assertMsg (mine == [ ]) "${host}: ${name} is off, but has ${toString mine}"
    && lib.assertMsg (
      !(lib.any (secret: secret.owner == name) (lib.attrValues c.sops.secrets))
    ) "${host}: ${name} is off, but a secret is decrypted for it"
    && !(updates ? ${name})
    && !(hosts.unzen.systemd.timers ? "app-update-${name}")
    && !(hosts.unzen.systemd.services ? "app-update-${name}")
    && !(deploy.nodes.${host}.profiles ? ${name})
    && c.users.users.${name}.home == "/var/lib/${name}"
    && c.users.users.${name}.group == name
    && c.users.groups ? ${name}
    && lib.elem "d /var/lib/${name} 0700 ${name} ${name} -" c.systemd.tmpfiles.rules
    && lib.assertMsg (
      host != "rakku" || lib.elem "/var/lib/${name}" (persisted c)
    ) "${host}: ${name} is off, and its data would lose its mount";
  onOn =
    host: name: app:
    deploy.nodes.${host}.profiles.${name}.profilePath == "/nix/var/nix/profiles/apps/${name}"
    && (
      app.package != null
      || (
        lib.elem host updates.${name}.hosts
        && updates.${name}.input == app.input
        &&
          hosts.unzen.systemd.services."app-update-${name}".unitConfig.ConditionPathExists
          == "/var/lib/app-updater/enabled-${name}"
      )
    );
in
assert lib.all (
  host:
  lib.all (name: if name.value.enable then onOn host name.name name.value else offOn host name.name) (
    lib.attrsToList hosts.${host}.mountainous.serviceApps
  )
) (lib.attrNames hosts);
true
