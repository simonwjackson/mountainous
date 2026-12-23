# Simon's per-device SSH user keys: a device signs in to chosen hosts as
# simon with its own key, never with a copy of his master key.
#
# A host file adds one entry:
#
#   fleet.userKeys.asama = {
#     publicKey = "ssh-ed25519 ... simon@asama";
#     reaches = [ "unzen" "aka" ];
#   };
#
# and puts the private half in its own sops file, secrets/hosts/<host>.yaml,
# under `simon-ssh-key`. From that entry:
#   - each host in `reaches` accepts the key for simon;
#   - the device gets the private key at ~simon/.ssh/id_ed25519, so plain
#     `ssh simon@unzen` (and `waypipe ssh ...`) uses it with no config.
# Revoke a device by removing its entry and deploying the hosts it reached.
{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  fleet = config.fleet;
  hosts = config.nixos.hosts;
in
{
  options.fleet.userKeys = mkOption {
    default = { };
    description = "Per-device SSH keys that sign in as simon on the listed hosts.";
    type = types.attrsOf (
      types.submodule {
        options = {
          publicKey = mkOption {
            type = types.str;
            description = "The device's ed25519 public key.";
          };
          reaches = mkOption {
            type = types.listOf types.str;
            description = "Hosts that accept the key for simon.";
          };
        };
      }
    );
  };

  config = {
    nixos.modules.base =
      {
        config,
        lib,
        enrolled,
        ...
      }:
      let
        name = config.networking.hostName;
        home = config.users.users.simon.home;
        accepted = lib.filterAttrs (_: k: lib.elem name k.reaches) fleet.userKeys;
        own = fleet.userKeys.${name} or null;
      in
      lib.mkMerge [
        {
          users.users.simon.openssh.authorizedKeys.keys = lib.mapAttrsToList (
            _: k: k.publicKey
          ) accepted;
        }
        (lib.mkIf (own != null && enrolled) {
          sops.secrets.simon-ssh-key = {
            sopsFile = ../../../secrets/hosts + "/${name}.yaml";
            owner = "simon";
            mode = "0400";
            path = "${home}/.ssh/id_ed25519";
          };
          # sops-nix creates a missing parent as root; make ~/.ssh simon's
          # first, so ssh can still write known_hosts there.
          system.activationScripts.simonSshDir = {
            deps = [ "users" ];
            text = ''
              install -d -m 0700 -o simon -g users ${home}/.ssh
            '';
          };
          system.activationScripts.setupSecrets.deps = [ "simonSshDir" ];
          systemd.tmpfiles.rules = [ "d ${home}/.ssh 0700 simon users -" ];
          hjem.users.simon.files.".ssh/id_ed25519.pub".text = own.publicKey + "\n";
        })
      ];

    perSystem =
      { pkgs, ... }:
      {
        # A malformed key or a host name that does not exist fails here,
        # before a deploy silently grants nothing.
        checks.user-keys =
          let
            problems = lib.concatLists (
              lib.mapAttrsToList (
                n: k:
                lib.optional (!lib.hasPrefix "ssh-ed25519 " k.publicKey) "${n}: publicKey is not an ed25519 key"
                ++ lib.optional (!(hosts ? ${n})) "${n}: not a host in nixos.hosts"
                ++ map (h: "${n}: reaches unknown host ${h}") (lib.filter (h: !(hosts ? ${h})) k.reaches)
                ++ lib.optional (k.reaches == [ ]) "${n}: reaches no host"
              ) fleet.userKeys
            );
          in
          if problems == [ ] then
            pkgs.runCommand "user-keys" { } "touch $out"
          else
            throw "fleet.userKeys:\n  ${lib.concatStringsSep "\n  " problems}";
      };
  };
}
