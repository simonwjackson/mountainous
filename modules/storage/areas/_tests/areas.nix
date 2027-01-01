# Two machines: one with the areas and Forgerie's module, one that keeps the copies. A stand-in for the server; the rest is the real thing.
{
  lib,
  pkgs,
  layer,
  forgerie,
  backups,
  accounts,
}:
let
  server = pkgs.writeShellScriptBin "forgerie-server" ''
    [ -d "$FORGERIE_DATA_DIR/sessions" ] || mkdir "$FORGERIE_DATA_DIR/sessions"
    echo "serving $FORGERIE_DATA_DIR on $FORGERIE_LISTEN as $(id -un), home $HOME"; exec sleep infinity
  '';
  key = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  options =
    { lib, ... }:
    let
      any = lib.mkOption {
        type = lib.types.anything;
        default = null;
      };
    in
    {
      # What these modules set in others that are not in the test.
      options.mountainous.buildsThere.users = any;
      options.mountainous.storeRoom.floorGiB = any;
    };
  sub = at: device: {
    ${at} = {
      inherit device;
      fsType = "btrfs";
      options = [ "subvol=/@${lib.last (lib.splitString "/" at)}" ];
    };
  };
  places = [
    "/permafrost"
    "/home"
    "/var/lib/forgerie"
    "/var/lib/forgerie/workspaces"
    "/var/lib/agents"
    "/var/lib/agents/code"
  ];
  area =
    path: more:
    {
      inherit path;
      owner = "forgerie";
    }
    // more;
in
pkgs.testers.runNixOSTest {
  name = "areas";
  nodes.chat =
    { config, ... }:
    {
      imports = [
        layer
        forgerie
        options
      ];
      virtualisation.emptyDiskImages = [ 30000 ];
      virtualisation.memorySize = 2048;
      virtualisation.fileSystems = lib.mkMerge (map (p: sub p "/dev/vdb") places);
      # The disk is made before anything mounts it.
      systemd.services.make-disk = {
        before = [
          "local-fs-pre.target"
          "permafrost.mount"
        ];
        wantedBy = [ "local-fs-pre.target" ];
        unitConfig.DefaultDependencies = false;
        path = [
          pkgs.btrfs-progs
          pkgs.util-linux
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          blkid /dev/vdb && exit 0
          mkfs.btrfs -q /dev/vdb; mkdir -p /run/top; mount /dev/vdb /run/top
          for v in ${
            toString (map (p: "@${lib.last (lib.splitString "/" p)}") places)
          }; do btrfs subvolume create /run/top/$v; done
          umount /run/top; udevadm settle || true
        '';
      };
      services.openssh.enable = true;
      services.openssh.hostKeys = [
        {
          type = "ed25519";
          path = "/etc/test-key";
        }
      ];
      environment.etc."test-key" = {
        source = key.snakeOilEd25519PrivateKey;
        mode = "0600";
      };
      users.groups.github = { };
      mountainous.areas = {
        chats = area "/var/lib/forgerie" {
          snapshots = { };
          copy = "often";
        };
        workspaces = area "/var/lib/forgerie/workspaces" {
          copy = "night";
          uncommitted = true;
        };
        agents = area "/var/lib/agents" {
          mode = "0700";
          snapshots.every = 60;
          copy = "night";
        };
        code = area "/var/lib/agents/code" { copy = "night"; };
      };
      mountainous.areasCopy = {
        store = "store";
        passwordFile = "${pkgs.writeText "password" "test"}";
        storeKey = key.snakeOilEd25519PublicKey;
      };
      mountainous.forgerie.package = server;
      # What is looked at here is the unit's asserts, not which server the guard lets start (modules/forgerie/_tests/update-vm.nix).
      systemd.user.services.forgerie-rs-server.serviceConfig.ExecStart =
        lib.mkForce "${server}/bin/forgerie-server";
      # Its drop-ins in the home would put the guard before it again.
      systemd.services.forgerie-guard.enable = lib.mkForce false;
      environment.systemPackages = [
        pkgs.git
        pkgs.sqlite
        pkgs.jq
        pkgs.e2fsprogs
      ];
      # By hand, each at its moment.
      systemd.timers = lib.genAttrs [ "areas-often" "areas-snapshots" "home-copy" "home-copy-work" ] (_: {
        enable = lib.mkForce false;
      });
    };
  nodes.store = {
    services.openssh.enable = true;
    services.openssh.hostKeys = [
      {
        type = "ed25519";
        path = "/etc/test-key";
      }
    ];
    environment.etc."test-key" = {
      source = key.snakeOilEd25519PrivateKey;
      mode = "0600";
    };
    environment.systemPackages = [
      pkgs.restic
      pkgs.sqlite
    ];
    users.groups = lib.genAttrs (lib.attrValues accounts) (_: { });
    users.users = lib.genAttrs (lib.attrValues accounts) (a: {
      isSystemUser = true;
      group = a;
      home = backups.homeOf a;
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = [
        "restrict,command=\"${backups.serveOf pkgs a}\" ${key.snakeOilEd25519PublicKey}"
      ];
    });
    systemd.tmpfiles.rules = lib.concatMap (a: [
      "d ${backups.homeOf a} 0755 root root -"
      "d ${backups.homeOf a}/repo 0700 ${a} ${a} -"
    ]) (lib.attrValues accounts);
  };
  testScript = ''
    start_all(); store.wait_for_unit("sshd.service"); chat.wait_for_unit("multi-user.target")
    print(chat.succeed("bash ${./areas.sh} here 2>&1"))
    store.succeed("systemctl stop sshd.service"); store.wait_until_fails("ss -ltn | grep -q :22")
    print(chat.succeed("bash ${./areas.sh} store-gone 2>&1"))
    store.succeed("systemctl start sshd.service")
    print(chat.succeed("bash ${./areas.sh} store-back 2>&1"))
    print(store.succeed("bash ${./areas.sh} trial 2>&1"))
    chat.shutdown(); chat.start(); chat.wait_for_unit("multi-user.target")
    print(chat.succeed("bash ${./areas.sh} restarted 2>&1"))
  '';
}
