# The source of Simon's own apps: bare repositories on Unzen, in a folder of
# which the pool keeps two copies (docs/operations/apps-off.md). flake.nix names
# them as git+ssh://simon@unzen..., one address for every machine that
# evaluates this flake. Simon's and the agents' own keys open it already.
#
# The nightly updater runs on Unzen itself, as root, with its own key. That key
# may read these repositories here and do nothing else.
{ self, ... }:
{
  nixos.modules.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      read = pkgs.writeShellScript "app-source-read" ''
        if [[ "''${SSH_ORIGINAL_COMMAND:-}" =~ ^git-upload-pack\ \'?(/srv/lakes/towada/code/git/[a-z0-9-]+\.git)\'?$ ]]; then
          exec ${pkgs.git}/bin/git-upload-pack --strict "''${BASH_REMATCH[1]}"
        fi
        echo 'app-source-read: only reads of the app repositories' >&2
        exit 1
      '';
    in
    lib.mkIf (config.networking.hostName == "unzen") {
      users.users.simon.openssh.authorizedKeys.keys = [
        ''restrict,command="${read}" ${config.mountainous.appDeployment.deployPublicKey}''
      ];
    };

  perSystem =
    { pkgs, lib, ... }:
    let
      lock = builtins.fromJSON (builtins.readFile ../../flake.lock);
      home = "ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/";
      root = lock.nodes.${lock.root}.inputs;
      apps = [
        "groceries"
        "knowledge"
        "meetings"
        "ossicle"
        "pace"
        "pace-service"
        "pyxis"
        "storia"
        "synth"
        "youtube"
      ];
      # An app's own inputs by git+ssh too: proseql hid there on Zao.
      nodes = lib.concatMap (
        app:
        let
          node = lock.nodes.${root.${app}};
        in
        [ node ]
        ++ map (name: lock.nodes.${name}) (lib.filter lib.isString (lib.attrValues (node.inputs or { })))
      ) apps;
      strays = lib.filter (
        node: lib.hasPrefix "ssh://" (node.locked.url or "") && !(lib.hasPrefix home node.locked.url)
      ) nodes;
      keys = self.nixosConfigurations.unzen.config.users.users.simon.openssh.authorizedKeys.keys;
      forced = lib.findFirst (lib.hasInfix "app-source-read") null keys;
      script = builtins.appendContext (builtins.head (
        builtins.match ".*command=\"([^\"]*)\".*" forced
      )) (builtins.getContext forced);
    in
    {
      checks.app-sources =
        assert lib.assertMsg (strays == [ ])
          "app-sources: not on Unzen: ${toString (map (node: node.locked.url) strays)}";
        assert lib.hasPrefix "restrict,command=" forced;
        pkgs.runCommand "app-sources" { } ''
          for refused in "" "bash" "git-receive-pack '/srv/lakes/towada/code/git/pyxis.git'" \
            "git-upload-pack '/srv/lakes/towada/code/git/../../x.git'" \
            "git-upload-pack '/srv/lakes/towada/code/git/pyxis.git'; id"; do
            if SSH_ORIGINAL_COMMAND="$refused" ${script} 2>err; then echo "allowed: $refused"; exit 1; fi
            grep -q 'only reads' err
          done
          # Allowed: gets as far as git, which has no such folder in this sandbox.
          SSH_ORIGINAL_COMMAND="git-upload-pack '/srv/lakes/towada/code/git/pyxis.git'" ${script} 2>err && exit 1
          grep -q 'does not appear to be a git repository' err
          touch $out
        '';
    };
}
