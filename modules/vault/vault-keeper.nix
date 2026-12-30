# Who may hold the password vault, and who votes on it.
#
# The vault runs on one machine at a time, at one address. The program and the
# reasons why there is one writer: _packages/vault-keeper/README.md. How to move
# it, start it by hand, or add a voter: docs/operations/vault-stand-ins.md.
#
# `vault-test` is the same with made-up logins, beside the real vault: layer
# `vault-test`.
{
  config,
  inputs,
  self,
  ...
}:
let
  hosts = config.nixos.hosts;
  # The voters. To let one more machine vote, add it here and follow "Another
  # voter" in the runbook. Aka is none: its builds could stop an election.
  voters = [
    "rakku"
    "yari"
    "fuji"
  ];
  # The preferred machine first. Unzen comes second when it is repaired.
  order = [
    "aka"
    "yari"
    "fuji"
  ];
  # Agents have an account on Fuji: the vault leaves it when it can, and there is
  # no web page there.
  visitors = [ "fuji" ];
  # Tailscale's addresses, which stay with a machine.
  machines = {
    aka = "100.117.97.45";
    fuji = "100.69.49.119";
    rakku = "100.88.212.117";
    yari = "100.65.213.32";
  };

  # Two layers bring it; the key makes it count once.
  machine = {
    key = "vault-machine";
    imports = [ machineModule ];
  };
  machineModule =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      keepers = lib.attrNames config.mountainous.vaultKeepers;
    in
    {
      imports = [
        ./_lib/voters.nix
        ./_lib/keeper.nix
      ];
      config = lib.mkMerge [
        {
          mountainous.vaultVoters = {
            inherit voters machines;
            certificates = ./_certificates;
          };
          mountainous.vaultKeeperPackage = self.packages.${pkgs.stdenv.hostPlatform.system}.vault-keeper;
        }
        # A tmpfs root forgets the files, and the ids that own them.
        (lib.optionalAttrs (options.environment ? persistence) {
          users.users = lib.mkMerge [
            (lib.mkIf config.services.etcd.enable { etcd.uid = 451; })
            (lib.mkIf (keepers != [ ]) { vault-keeper.uid = 452; })
          ];
          users.groups = lib.mkMerge [
            (lib.mkIf config.services.etcd.enable { etcd.gid = 451; })
            (lib.mkIf (keepers != [ ]) { vault-keeper.gid = 452; })
          ];
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
          [
            {
              directory = "/var/lib/vault-keys";
              mode = "0700";
            }
          ]
          ++ lib.optional config.services.etcd.enable {
            directory = config.services.etcd.dataDir;
            user = "etcd";
            group = "etcd";
            mode = "0700";
          }
          ++ map (name: {
            directory = "/var/lib/vault-keeper-${name}";
            user = "vault-keeper";
            group = "vault-keeper";
            mode = "0700";
          }) keepers;
        })
      ];
    };
  instance =
    {
      name,
      port,
      peerPort,
      alertPrefix ? "",
      quiet ? "",
    }:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      host = config.networking.hostName;
      secrets = config.sops.secrets;
      tailscale = config.mountainous.tailscale;
      tell = pkgs.writeShellApplication {
        name = "vault-keeper-tell";
        runtimeInputs = [ self.packages.${system}.notify-sync ];
        text = ''
          ${quiet}
          notify send --name vault-keeper-${host} --summary "$1" --body "$2"
        '';
      };
    in
    {
      # The runbook looks at a copy with it, on each of them.
      environment.systemPackages = [ self.packages.${system}.vault-serve ];
      # One machine looks, or each trouble is told by all of them.
      mountainous.certificateWatch = lib.mkIf (host == lib.head order) {
        "vault-keeper-${name}" = name;
      };
      mountainous.vaultKeepers.${name} = {
        inherit
          order
          visitors
          port
          peerPort
          alertPrefix
          ;
        package = (import inputs.nixpkgs-vaultwarden { inherit system; }).vaultwarden;
        webVault = !(lib.elem host visitors);
        settings.DOMAIN = "https://${name}.hummingbird-lake.ts.net";
        inherit (tailscale) tags;
        oauthIdFile = tailscale.oauthClientIdFile;
        oauthSecretFile = tailscale.oauthSecretFile;
        notify = lib.getExe tell;
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        credentials = [
          "token:${secrets.notify-agent-token.path}"
          "button:${secrets.notify-button-token.path}"
        ];
      };
    };
in
{
  nixos.modules.vault-voter = machine;

  # The household's vault itself. Aka also has the layer `vault`, for the backup.
  nixos.modules.vault-stand-in = {
    imports = [
      machine
      (instance {
        name = "vault";
        port = 8222;
        peerPort = 8223;
      })
    ];
    mountainous.switch.units = [ "vault-keeper-vault.service" ];
  };

  nixos.modules.vault-test.imports = [
    machine
    (instance {
      name = "vault-test";
      port = 8232;
      peerPort = 8233;
      alertPrefix = "TEST: ";
      # Only for this try-out: with that file its alerts stay in the journal, where
      # the keeper writes each one anyway. A restart of the machine ends it.
      quiet = "if [ -e /run/vault-test-quiet ]; then exit 0; fi";
    })
  ];

  perSystem =
    {
      pkgs,
      lib,
      system,
      ...
    }:
    let
      vaultwarden = (import inputs.nixpkgs-vaultwarden { inherit system; }).vaultwarden;
      # Always compiled on x86_64: the ARM machines take no builds, and emulated it
      # takes hours.
      arm = system == "aarch64-linux";
      keeper = inputs.gomod2nix-rakku.legacyPackages.x86_64-linux.buildGoApplication (
        {
          pname = "vault-keeper";
          version = "1.0.0";
          src = ./_packages/vault-keeper;
          # go.mod names the module letsencrypt by its path from here.
          pwd = ./_packages/vault-keeper;
          inherit (inputs.gomod2nix-rakku.inputs.nixpkgs.legacyPackages.x86_64-linux) go;
          modules = ./_packages/vault-keeper/gomod2nix.toml;
          CGO_ENABLED = "0";
          ldflags = [
            "-s"
            "-w"
          ];
          nativeCheckInputs = [ inputs.nixpkgs.legacyPackages.x86_64-linux.sqlite ];
          meta.mainProgram = "vault-keeper";
        }
        // lib.optionalAttrs arm {
          doCheck = false;
          # The builder sets its own processor; this comes after it.
          preBuild = "export GOARCH=arm64";
          # What comes out may lie under the name of the processor.
          postInstall = ''
            if [ -d $out/bin/linux_arm64 ]; then
              mv $out/bin/linux_arm64/* $out/bin/
              rmdir $out/bin/linux_arm64
            fi
          '';
          doInstallCheck = true;
          installCheckPhase = ''
            machine=$(od -An -tx1 -j18 -N2 $out/bin/vault-keeper | tr -d ' ')
            [ "$machine" = b700 ] || { echo "not a program for ARM: $machine"; exit 1; }
          '';
        }
      );
      withLayer = layer: lib.attrNames (lib.filterAttrs (_: h: lib.elem layer h.layers) hosts);
      want = ok: msg: lib.optional (!ok) msg;
      problems =
        want (
          withLayer "vault-voter" == lib.sort lib.lessThan voters
        ) "the layer vault-voter and the list of voters differ"
        ++ want (lib.all (h: lib.elem h order) (
          withLayer "vault-test"
        )) "a machine with the layer vault-test is not in the order"
        ++ want (
          withLayer "vault-stand-in" == lib.sort lib.lessThan order
        ) "the layer vault-stand-in and the order differ"
        ++ lib.concatMap (
          h:
          want (machines ? ${h}) "${h} has no address"
          ++ want (builtins.pathExists (./_certificates + "/${h}.crt")) "${h} has no certificate"
        ) (lib.unique (voters ++ order))
        ++ lib.concatMap (
          h:
          let
            c = self.nixosConfigurations.${h}.config;
            kept = lib.concatMap (root: map (d: d.directory) root.directories) (
              lib.attrValues (c.environment.persistence or { })
            );
          in
          want (
            c.fileSystems."/".fsType != "tmpfs"
            || lib.all (d: lib.elem d kept) [
              "/var/lib/etcd"
              "/var/lib/vault-keys"
            ]
          ) "${h} forgets its votes at a restart"
        ) voters;
    in
    {
      packages.vault-keeper = keeper;
      checks = lib.optionalAttrs (system == "x86_64-linux") (
        lib.genAttrs'
          [
            "main"
            "stale"
            "deadlock"
            "order"
            "wiped"
            "quiet"
            "again"
          ]
          (
            scenario:
            lib.nameValuePair (if scenario == "main" then "vault-keeper" else "vault-keeper-${scenario}") (
              import ./_tests/vault-keeper-vm.nix {
                inherit
                  pkgs
                  keeper
                  vaultwarden
                  scenario
                  ;
                dump = self.packages.${system}.vault-dump;
                restore = self.packages.${system}.vault-restore;
              }
            )
          )
        // {
          vault-machines =
            if problems != [ ] then
              throw "vault-machines:\n  ${lib.concatStringsSep "\n  " problems}"
            else
              pkgs.runCommand "vault-machines" { } "touch $out";
        }
      );
    };
}
