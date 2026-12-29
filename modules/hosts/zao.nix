# Dell XPS 17 9710 (i9-11900H, 32 GB, RTX 3060 Laptop with 6 GB): dictation on the graphics card, Korri's games, and
# builds. Installed fresh, with nothing of the system that ran here before (`unified`).
#
# Not installed yet, and not enrolled: its new host key does not exist, so no secret can be encrypted to it. The steps
# and the secrets by name: docs/operations/zao.md. Until then the old zao runs, from `unified`.
#
# Two facts about the machine that the code cannot show:
# - The built-in panel does not answer (i915: "failed to retrieve link info, disabling eDP"), so there is no console
#   without a monitor on the dock. What can start by itself has to.
# - The only network is the USB adapter in the Dell WD19TB dock. No dock, no way in.
{ inputs, config, ... }:
let
  inherit (config.mountainous) sshKey;
  # The old zao's key, which its builds and its SSH still show. The new one takes its place here in the commit that
  # enrolls the host.
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICuVfNwnDbfncfJn0rmxnpbuI4AuwwTINc864esSjmqv";
in
{
  fleet.builders.zao = {
    # Off until zao takes builds: nobody lists it, and it accepts no build key. This line goes when it does.
    rests = true;
    cpus = 16;
    speedFactor = 2;
    features = [
      "big-parallel"
      "benchmark"
      "kvm"
      "nixos-test"
    ];
    inherit hostKey;
    # Room for a stream and its game before builds.
    memoryHigh = "50%";
    memoryMax = "60%";
  };
  fleet.hostKeys.zao = hostKey;

  nixos.hosts.zao = {
    # To true with the secrets, in one commit.
    enrolled = false;
    system = "x86_64-linux";
    # modules/devices/korri/korri.nix: the Korri product needs Korri's own nixpkgs.
    nixpkgs = inputs.korri.inputs.nixpkgs;
    layers = [
      "server"
      "launch"
      "launch-behind-services"
      "store-room"
      # Only Korri's server part: with no panel, other devices bring the UI.
      "korri-server"
      "korri-pc"
      "korri-builder"
      "korri-saves"
      "korri-saves-secrets"
      "pool-copies"
      "tailnet-names"
      "dictation-backend"
      "voice-gateway"
      "forgerie-original"
      "storage-alerts-pool"
    ];

    module =
      {
        config,
        enrolled,
        lib,
        ...
      }:
      {
        imports = [
          inputs.disko.nixosModules.disko
          ../../disks/zao.nix
        ];

        # The kernel is Korri's, 7.2 (modules/devices/korri/korri.nix). The bcachefs and NVIDIA modules are built for the
        # kernel of the same generation, so an older generation in the boot menu starts with its own three.
        boot.supportedFilesystems = [ "bcachefs" ];
        boot.kernelModules = [ "kvm-intel" ];

        # One copy for what can be had again. All else keeps two (disks/zao.nix).
        mountainous.poolCopies = {
          one =
            let
              forgerie = {
                user = "simonwjackson";
                group = "users";
              };
              korrid = group: mode: {
                user = "korrid";
                inherit group mode;
              };
            in
            {
              # Builds, and what programs fill again.
              "/nix/var/nix/builds" = { };
              "/home/simonwjackson/build" = forgerie;
              "/home/simonwjackson/.cache" = forgerie // {
                mode = "0700";
              };
              "/var/cache" = { };
              # Korri's games.
              "/var/lib/korri/games" = korrid "korrid" "0710";
              "/var/lib/korri/roms" = korrid "korri" "2750";
              "/var/lib/korri/cache" = korrid "korri" "2755";
              "/var/lib/korri/programs" = { };
              "/srv/games" = forgerie // {
                mode = "2775";
              };
              # AI models.
              "/srv/models" = forgerie // {
                mode = "2775";
              };
            };
          # Where the Steam plugin keeps a person's library, as on Aka.
          steamLibraries = [
            "/var/lib/korri/users/*/steam/steamapps"
            "/var/lib/korri/users/*/steam-engine/steam/steamapps"
          ];
        };
        # The rest of zao's own data: snapshots now, the copy to Unzen when its secret is there.
        mountainous.korriSaves.copy.enable = false;

        # zao starts without a dead SSD and says nothing, so this does.
        mountainous.features.storage-alerts.rootMembers = [
          "ssd.725"
          "ssd.890"
        ];

        # The store gives way when less than this is free: 500 of 3,700 GiB, counted as the pool does, both copies.
        mountainous.storeRoom.floorGiB = 500;

        # The graphics card, for CUDA, NVENC and games. No X server: this names the driver and nothing else.
        services.xserver.videoDrivers = [ "nvidia" ];
        nixpkgs.config.allowUnfree = true;
        hardware.nvidia = {
          # NVIDIA's own open module, which it recommends from Turing on.
          open = true;
          modesetting.enable = true;
        };
        mountainous.features.dictation-backend.cudaArchitecture = "86";

        # The Intel graphics switched itself off and on, and that hung the start (2026-10-23, kernel 6.18). Always on.
        services.udev.extraRules = ''
          ACTION=="add|bind|change", SUBSYSTEM=="pci", KERNEL=="0000:00:02.0", DRIVER=="i915", TEST=="power/control", ATTR{power/control}="on"
        '';
        services.thermald.enable = true;

        # Korri hardware facts. Nothing is plugged into the RTX 3060, so the compositor makes a screen of its own, as it
        # did on the old zao. Such a screen takes controllers, and no mouse or keyboard of a stream: Korri lets those in
        # on a real output only. With a dummy plug in an output of the card, copy the drm block of aka.nix.
        services.korriProduct.usbGadget = {
          name = "zao";
          product = "Zao NixOS";
        };
        services.korriLinuxHost.compositor = {
          backend = "headless";
          renderDevice = "/dev/dri/by-path/pci-0000:01:00.0-render";
          allowedInputIdentifiers = lib.mkForce [ ];
          displays = [
            {
              name = "HEADLESS-1";
              mode = "1920x1080@60Hz";
              x = 0;
              y = 0;
              touch = null;
              unwatched = true;
            }
          ];
        };

        # Forgerie on fuji signs in under this name, and its launcher runs builds in this account. The old zao had only
        # this one. It is no admin here: that is `simon`, as on every host.
        users.users.simonwjackson = {
          isNormalUser = true;
          # 1000 is simon, on every host.
          uid = 1001;
          description = "Forgerie's builds";
          linger = true;
          # Of the seven keys that the old account took in, only the one that is in use from fuji. docs/operations/zao.md
          # names the others.
          openssh.authorizedKeys.keys = [
            sshKey
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINDzqhOonn70cDXLTn2/habmYo6N1lzLzu2HqwlC6s/W agents@fuji"
          ];
        };

        # The original Forgerie runs in that account, at the paths its chats have in them.
        mountainous.forgerieOriginal.user = "simonwjackson";
        users.users.simonwjackson.extraGroups = [ "github" ];

        mountainous.launch.builds = true;
        # What Nix is asked for here goes to the fleet's builders first, with zao's own host key, which may only build there
        # (modules/fleet/builds/build-federation.nix). Korri's device policy turns that off with mkForce (50).
        nix.distributedBuilds = lib.mkOverride 49 true;
        nix.settings.builders = lib.mkOverride 49 "@/etc/nix/machines";
        # Its token is a secret.
        mountainous.beszel.enable = enrolled;
        mountainous.beszel.alarm = true;
        # Nobody works at this machine, so it carries no coding agent and needs no AI gateway key.
        mountainous.appProfiles.pi.enable = false;

        assertions = [
          {
            assertion = !config.systemd.targets.hibernate.enable && !config.systemd.targets.sleep.enable;
            message = "zao must not sleep: nobody is there to wake it.";
          }
        ];
      };
  };
}
