# Double puppeting for every bridge on a Matrix host, the way mautrix's docs
# give it: one appservice with no URL whose namespace covers every local user,
# not exclusively. A bridge that holds its as_token can act as the Matrix user
# it bridges, so a message Simon sends from Google Voice itself shows in Matrix
# as his, not as a ghost's.
#
# A bridge sets double_puppet.secrets.<server> to doublePuppetSecret. That
# value is a sops placeholder: only a sops template can carry it.
#
# The tokens are random values in the host's sops file:
#   matrix-doublepuppet-as-token   the bridges send it; Synapse checks it
#   matrix-doublepuppet-hs-token   required by the format; never used (no URL)
{ ... }:
{
  nixos.modules.matrix =
    { config, lib, ... }:
    let
      cfg = config.mountainous.features.matrix;
      server = config.services.matrix-synapse.settings.server_name;
      hostSecrets = ../../secrets/hosts/${config.networking.hostName}.yaml;
      registration = "matrix-doublepuppet-registration.yaml";
      token = {
        sopsFile = hostSecrets;
        mode = "0400";
      };
    in
    {
      options.mountainous.features.matrix.doublePuppetSecret = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        default = "as_token:${config.sops.placeholder.matrix-doublepuppet-as-token}";
        description = "A bridge's double_puppet.secrets.<server> value, as a sops placeholder.";
      };

      config = lib.mkIf (cfg.bridges != { }) {
        sops.secrets = {
          matrix-doublepuppet-as-token = token;
          matrix-doublepuppet-hs-token = token;
        };
        # JSON is YAML; Synapse reads either.
        sops.templates.${registration} = {
          owner = "matrix-synapse";
          group = "matrix-synapse";
          mode = "0400";
          restartUnits = [ "matrix-synapse.service" ];
          content = builtins.toJSON {
            id = "doublepuppet";
            url = null;
            as_token = config.sops.placeholder.matrix-doublepuppet-as-token;
            hs_token = config.sops.placeholder.matrix-doublepuppet-hs-token;
            sender_localpart = "doublepuppet";
            rate_limited = false;
            namespaces = {
              users = [
                {
                  regex = "@.*:${lib.escapeRegex server}";
                  exclusive = false;
                }
              ];
              rooms = [ ];
              aliases = [ ];
            };
          };
        };
        services.matrix-synapse.settings.app_service_config_files = [
          config.sops.templates.${registration}.path
        ];
      };
    };
}
