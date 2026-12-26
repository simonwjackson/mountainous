{
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.mountainous.features.nix-builders;
  registry = import ./hosts.nix;
in {
  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.use != [];
        message = "mountainous.features.nix-builders names no builders on ${config.networking.hostName}; leave the feature off instead of enabling an empty matrix.";
      }
      {
        assertion = !(builtins.elem config.networking.hostName cfg.use);
        message = "${config.networking.hostName} cannot be its own remote builder; Nix would dispatch work to itself over SSH.";
      }
    ];

    # A second entry for one machine needs a name of its own.
    programs.ssh.extraConfig = lib.concatMapStrings (name:
      lib.optionalString (registry.${name} ? host) ''
        Host ${name}
          HostName ${registry.${name}.host}
          HostKeyAlias ${registry.${name}.host}
      '')
    cfg.use;

    nix = {
      distributedBuilds = true;
      buildMachines =
        map (
          name:
            {
              hostName = name;
              protocol = "ssh-ng";
            }
            // removeAttrs registry.${name} ["host"]
        )
        cfg.use;

      settings = {
        # Without this a builder receives every dependency from this host. That is
        # the expensive direction; let the builder fetch from the caches.
        builders-use-substitutes = true;
      };
    };
  };
}
