# checks.matrix-bridges: every mautrix bridge goes through the shared helper
# (modules/matrix/_lib/matrix-bridge.nix), so a fix there reaches all of them.
#
# - No file under modules/ or lib/ sets an appservice registration's sender
#   localpart except the helper and the double-puppet appservice.
#   A hand-copied bridge module fails here.
# - On every host, each mautrix-<name> unit has its router entry
#   (mountainous.features.matrix.bridges.<name>) and its registration
#   (sops template mautrix-<name>-registration.yaml) loaded by Synapse.
# - On every host, each router entry has its mautrix-<name> unit, so the
#   well-known never lists a bridge that does not run, and no two bridges
#   share a loopback port.
{ self, ... }:
let
  # Split, so this file does not match itself.
  needle = "sender_" + "localpart =";
  allowed = [
    "modules/matrix/_lib/matrix-bridge.nix"
    "modules/matrix/matrix-double-puppet.nix"
  ];
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      root = ../../.;
      # Every .nix file under a directory, as paths relative to the root.
      nixFiles =
        dir:
        lib.concatLists (
          lib.mapAttrsToList (
            entry: type:
            let
              rel = "${dir}/${entry}";
            in
            if type == "directory" then
              nixFiles rel
            else
              lib.optional (type == "regular" && lib.hasSuffix ".nix" entry) rel
          ) (builtins.readDir (root + "/${dir}"))
        );
      copies = lib.filter (
        f: !(lib.elem f allowed) && lib.hasInfix needle (builtins.readFile (root + "/${f}"))
      ) (nixFiles "modules" ++ nixFiles "lib");

      hostProblems =
        host: system:
        let
          c = system.config;
          units = lib.filter (lib.hasPrefix "mautrix-") (lib.attrNames c.systemd.services);
          one =
            unit:
            let
              name = lib.removePrefix "mautrix-" unit;
              tpl = c.sops.templates."${unit}-registration.yaml" or null;
            in
            lib.optional (!(c.mountainous.features.matrix.bridges or { } ? ${name}))
              "${host}: ${unit} has no router entry (mountainous.features.matrix.bridges.${name}); use modules/matrix/_lib/matrix-bridge.nix"
            ++ lib.optional (
              tpl == null || !(lib.elem tpl.path c.services.matrix-synapse.settings.app_service_config_files)
            ) "${host}: Synapse does not load ${unit}-registration.yaml; use modules/matrix/_lib/matrix-bridge.nix";
        in
        lib.concatMap one units ++ orphans c ++ sharedPorts c;

      # Router entries with no bridge unit behind them.
      orphans =
        c:
        lib.concatMap (
          name:
          lib.optional (
            !(c.systemd.services ? "mautrix-${name}")
          ) "${c.networking.hostName}: the router lists ${name}, but no mautrix-${name} unit runs"
        ) (lib.attrNames (c.mountainous.features.matrix.bridges or { }));

      # Two bridges on one listener address. The registration's url is the
      # listener of every bridge, a legacy one (provisioning = null) too.
      sharedPorts =
        c:
        let
          address =
            name: b:
            let
              tpl = c.sops.templates."mautrix-${name}-registration.yaml" or null;
            in
            if tpl != null then (builtins.fromJSON tpl.content).url else b.provisioning;
          byUrl = lib.groupBy (b: b.address) (
            lib.filter (b: b.address != null) (
              lib.mapAttrsToList (name: b: {
                inherit name;
                address = address name b;
              }) (c.mountainous.features.matrix.bridges or { })
            )
          );
        in
        lib.concatLists (
          lib.mapAttrsToList (
            url: bs:
            lib.optional (
              lib.length bs > 1
            ) "${c.networking.hostName}: ${toString (map (b: b.name) bs)} share ${url}"
          ) byUrl
        );

      problems =
        map (
          f: "${f} writes an appservice registration; build the bridge with modules/matrix/_lib/matrix-bridge.nix"
        ) copies
        ++ lib.concatLists (lib.mapAttrsToList hostProblems self.nixosConfigurations);
    in
    {
      checks.matrix-bridges =
        if problems == [ ] then
          pkgs.runCommand "matrix-bridges" { } "touch $out"
        else
          throw "matrix-bridges:\n  ${lib.concatStringsSep "\n  " problems}";
    };
}
