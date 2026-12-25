{
  nixConfig = {
    warn-dirty = false;
  };

  description = "Mountainous — unified NixOS configurations";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-droid.url = "github:NixOS/nixpkgs/nixos-24.05";
    # Update Zao's Avahi recipe without moving the shared Nixpkgs pin.
    avahi-package-recipe = {
      url = "file+https://raw.githubusercontent.com/NixOS/nixpkgs/e63c96e6b5c1cd2b726895cef537fd7363fc5de6/pkgs/by-name/av/avahi/package.nix";
      flake = false;
    };
    # PR 366 is merged upstream but is not in the Avahi 0.8 release or Nixpkgs.
    avahi-timeout-fix = {
      url = "file+https://github.com/avahi/avahi/commit/b3ad387c74f20368f6dcf60f97d20a3bf8ba9782.patch";
      flake = false;
    };
    nix-on-droid = {
      url = "github:nix-community/nix-on-droid/release-24.05";
      inputs.nixpkgs.follows = "nixpkgs-droid";
    };
    dnshack = {
      url = "github:ettom/dnshack";
      flake = false;
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    impermanence.url = "github:nix-community/impermanence";
    gomod2nix = {
      url = "github:nix-community/gomod2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Cairn source for the notify CLI and storage probe used by Zao's storage
    # alerts. Pinned to a pushed cairn revision; move it with Zao's port.
    notify-sync-src = {
      url = "github:simonwjackson/mountainous/80f62a102c8ba53b0c0229335e12450f66f3646a";
      flake = false;
    };
    hyprdynamicmonitors = {
      url = "github:fiffeek/hyprdynamicmonitors";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-anywhere = {
      url = "github:nix-community/nixos-anywhere";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flexget-webui = {
      url = "github:Flexget/webui";
      flake = false;
    };
    taskwarrior-recurrence = {
      url = "github:lyz-code/taskwarrior_recurrence";
      flake = false;
    };
    # Fuji-specific inputs
    tsnsrv = {
      url = "github:boinkor-net/tsnsrv";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    cascade = {
      url = "github:cascadefox/cascade";
      flake = false;
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    jellyswarrm = {
      url = "github:LLukas22/Jellyswarrm/v0.2.1";
      flake = false;
    };
    whisper-large-v3-turbo-model = {
      url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin";
      flake = false;
    };
    korri = {
      url = "github:simonwjackson/korri";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Zao consumes Korri's Linux host profile and plugin host from korri-os/korri
    # without changing the Korri revision used by Aka and Sobo. It keeps Korri's
    # own locked Nixpkgs: Korri's packages are the ones its checks and cache
    # cover, and Zao's sway overlay reads that same Nixpkgs.
    korri-input-host.url = "github:korri-os/korri/591bd70ceb3e3118e6d46973bf49e445823e495b";
    # mountainous.features.korri-cache reads Korri's cache address and the keys
    # allowed to sign for it, so this repository keeps no second copy to drift.
    # It is pinned apart from the inputs above so that trusting a new builder
    # never moves the Korri revision any host's services are built from.
    korri-cache = {
      url = "github:korri-os/korri/698a57e3";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-rpcs3-v0-0-41.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Lukas's unofficial Nix flake for pi (earendil-works/pi), the terminal
    # coding agent. Exposes a NixOS module under programs.pi.coding-agent
    # and a package via inputs.pi.packages.<system>.coding-agent. We wrap
    # both behind mountainous.features.pi so every host gets the binary
    # without leaking the upstream option path into host files.
    pi = {
      url = "github:lukasl-dev/pi.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # ROCKNIX-on-SM8550 NixOS guest. Owns the device schema (rocknix.sm8550),
    # the main-space profile, and the Odin 2 Portal device profile. We compose
    # those modules into nixosConfigurations.sobo below and expose the rootfs
    # tarball via packages.aarch64-linux.sobo-rootfs.
    nix-on-rocks-guest = {
      url = "github:simonwjackson/nix-on-rocks?dir=guest";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    nixpkgs-droid,
    nix-on-droid,
    disko,
    home-manager,
    agenix,
    nixos-hardware,
    impermanence,
    gomod2nix,
    hyprdynamicmonitors,
    nixos-anywhere,
    flexget-webui,
    taskwarrior-recurrence,
    tsnsrv,
    cascade,
    nixos-wsl,
    ...
  } @ inputs: let
    lib = nixpkgs.lib;
    systems = [
      "x86_64-linux"
      "aarch64-linux"
    ];

    collectPackagePaths = prefix: dir: let
      entries = builtins.readDir dir;
      names = lib.sort (a: b: a < b) (builtins.attrNames entries);
    in
      lib.foldl' (
        acc: name: let
          type = entries.${name};
          path = dir + "/${name}";
          attrName =
            if prefix == ""
            then name
            else "${prefix}-${name}";
          current = lib.optionalAttrs (type == "directory" && builtins.pathExists (path + "/default.nix")) {
            "${attrName}" = path;
          };
          nested =
            if type == "directory"
            then collectPackagePaths attrName path
            else {};
        in
          acc // current // nested
      ) {}
      names;

    collectModulePaths = dir: let
      entries = builtins.readDir dir;
      names = lib.sort (a: b: a < b) (builtins.attrNames entries);
    in
      lib.concatMap (
        name: let
          type = entries.${name};
          path = dir + "/${name}";
        in
          if type != "directory"
          then []
          else lib.optional (builtins.pathExists (path + "/default.nix")) path ++ collectModulePaths path
      )
      names;

    collectPlatformModulePaths = dir: platformFile: let
      entries = builtins.readDir dir;
      names = lib.sort (a: b: a < b) (builtins.attrNames entries);
    in
      lib.concatMap (
        name: let
          type = entries.${name};
          path = dir + "/${name}";
          platformPath = path + "/${platformFile}";
          hasDefault = builtins.pathExists (path + "/default.nix");
          hasPlatform = type == "directory" && builtins.pathExists platformPath;
        in
          if hasPlatform
          then (lib.optional hasDefault path) ++ [platformPath]
          else if type == "directory"
          then collectPlatformModulePaths path platformFile
          else []
      )
      names;

    packagePaths = collectPackagePaths "" ./packages;
    # Keep non-derivation collections explicit. Filtering by isDerivation here
    # forces every package whenever Nix only needs the flake output names.
    derivationPackagePaths = builtins.removeAttrs packagePaths ["scripts"];
    nixosFeatureModulePaths = collectModulePaths ./features;
    nixosPresetModulePaths = collectModulePaths ./presets;
    droidFeatureModulePaths = collectPlatformModulePaths ./features "droid.nix";
    droidPresetModulePaths = collectPlatformModulePaths ./presets "droid.nix";

    packageOverlay = final: prev: let
      callPackage = lib.callPackageWith (final // {inherit inputs;});
    in
      lib.mapAttrs (_: path: callPackage path {}) derivationPackagePaths;

    extraOverlays = import ./overlays;
    projectOverlays = [packageOverlay] ++ extraOverlays;

    mkPkgs = system:
      import nixpkgs {
        inherit system;
        overlays = projectOverlays;
      };

    mkDroidPkgs = system:
      import nixpkgs-droid {
        inherit system;
        overlays = projectOverlays;
      };

    mkFlakePackages = system: let
      pkgs = mkPkgs system;
      callPackage = lib.callPackageWith (pkgs // {inherit inputs;});
    in
      lib.mapAttrs (_: path: callPackage path {}) derivationPackagePaths;

    mkHost = {
      system,
      hostPath,
      specialArgs ? {},
      extraModules ? [],
    }: let
      syncthingManifestPath = hostPath + "/syncthing.nix";
      syncthingManifest =
        if builtins.pathExists syncthingManifestPath
        then import syncthingManifestPath
        else null;
      # Host manifests are plain data. Keep the feature module as the schema
      # owner for runtime options by only forwarding option-shaped attrs here.
      hostAutoModules = lib.optional (syncthingManifest != null) {
        mountainous.features.syncthing =
          {
            enable = true;
          }
          // builtins.removeAttrs syncthingManifest ["deviceId"];
      };
    in
      nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs =
          {
            inherit
              self
              inputs
              cascade
              hyprdynamicmonitors
              tsnsrv
              ;
            mountainousPlatform = "nixos";
          }
          // specialArgs;
        modules =
          [
            disko.nixosModules.default
            ./hosts/disko-stable-names.nix
            agenix.nixosModules.default
            home-manager.nixosModules.home-manager
          ]
          ++ nixosFeatureModulePaths
          ++ nixosPresetModulePaths
          ++ [
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
            }
            (
              {lib, ...}: {
                nix.settings = {
                  experimental-features = [
                    "nix-command"
                    "flakes"
                  ];
                  trusted-users = [
                    "root"
                    "@wheel"
                    "simonwjackson"
                    "admin"
                  ];
                  warn-dirty = false;
                };
                users.users.simonwjackson.openssh.authorizedKeys.keyFiles = lib.mkDefault [
                  ./secrets/keys/users/id_rsa.pub
                  ./secrets/keys/users/id_ed25519.pub
                ];
                security.sudo.wheelNeedsPassword = lib.mkDefault false;
                networking.extraHosts = lib.mkDefault ''
                  127.0.0.1 amazesql01.database.windows.net
                  127.0.0.1 amazeportalsql.database.windows.net
                '';
                mountainous.features.tailscale.enable = lib.mkDefault true;
              }
            )
            {nixpkgs.overlays = projectOverlays;}
          ]
          ++ hostAutoModules
          ++ [hostPath]
          ++ extraModules;
      };

    mkDroidHost = {
      system ? "aarch64-linux",
      hostPath,
      specialArgs ? {},
      extraModules ? [],
    }: let
      syncthingManifestPath = hostPath + "/syncthing.nix";
      syncthingManifest =
        if builtins.pathExists syncthingManifestPath
        then import syncthingManifestPath
        else null;
      hostAutoModules = lib.optional (syncthingManifest != null) {
        mountainous.features.syncthing =
          {
            enable = true;
          }
          // builtins.removeAttrs syncthingManifest ["deviceId"];
      };
    in
      nix-on-droid.lib.nixOnDroidConfiguration {
        pkgs = mkDroidPkgs system;
        extraSpecialArgs =
          {
            inherit self inputs;
            mountainousPlatform = "droid";
          }
          // specialArgs;
        modules =
          droidFeatureModulePaths
          ++ droidPresetModulePaths
          ++ hostAutoModules
          ++ [hostPath]
          ++ extraModules;
      };

    usuDroid = mkDroidHost {
      hostPath = ./hosts/usu;
    };
  in {
    overlays = {
      packages = packageOverlay;
      default = lib.composeManyExtensions projectOverlays;
    };

    formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.alejandra);

    packages = lib.genAttrs systems (
      system:
        (mkFlakePackages system)
        // (lib.optionalAttrs (system == "aarch64-linux") {
          # Deployable rootfs tarball for the AYN Odin 2 Portal nspawn guest.
          # Reuses the upstream packaging plumbing so mountainous owns the
          # *contents* of the guest while nix-on-rocks owns the substrate
          # delivery channel.
          sobo-rootfs = inputs.nix-on-rocks-guest.lib.mkGuestRootfs "aarch64-linux" self.nixosConfigurations.sobo;
        })
    );

    checks.x86_64-linux.gogcli-platforms = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      x86 = self.packages.x86_64-linux.gogcli;
      arm = self.packages.aarch64-linux.gogcli;
    in
      assert lib.assertMsg (x86.meta.platforms == ["aarch64-linux" "x86_64-linux"]) "gogcli metadata must expose every packaged Linux release";
      assert lib.assertMsg (arm.meta.platforms == x86.meta.platforms) "gogcli metadata must stay platform-independent";
      assert lib.assertMsg (x86.releaseArch == "amd64") "gogcli must select the amd64 asset on x86_64-linux";
      assert lib.assertMsg (x86.releaseHash == "sha256-ypi6VuKczTcT/nv4Nf3KAK4bl83LewvF45Pn7bQInIQ=") "gogcli must retain the verified amd64 hash";
      assert lib.assertMsg (arm.releaseArch == "arm64") "gogcli must select the arm64 asset on aarch64-linux";
      assert lib.assertMsg (arm.releaseHash == "sha256-G/6YBUVkFQFIj+2Txm/HZnHHKkYFKF9XRXLaxwDv3TU=") "gogcli must retain the verified arm64 hash";
        pkgs.runCommand "gogcli-platforms" {nativeBuildInputs = [x86];} ''
          gog --version > "$out"
        '';

    checks.x86_64-linux.zao-avahi-package = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      avahi = self.nixosConfigurations.zao.config.services.avahi.package;
      securityFixes = ["CVE-2025-68276" "CVE-2025-68468" "CVE-2025-68471" "CVE-2026-24401" "CVE-2026-34933"];
      hasPatch = name: lib.any (patch: lib.hasSuffix "-${name}.patch" (toString patch)) avahi.patches;
      yari = self.nixosConfigurations.yari;
    in
      assert lib.assertMsg (avahi.version == "0.8") "Zao must retain the stable Avahi release";
      assert lib.assertMsg (avahi.doCheck && builtins.elem "--enable-tests" avahi.configureFlags) "Zao must run Avahi's upstream test suite";
      assert lib.assertMsg (lib.all hasPatch securityFixes) "Zao Avahi must include the current Nixpkgs security backports";
      assert lib.assertMsg (lib.any (patch: toString patch == inputs.avahi-timeout-fix.outPath) avahi.patches) "Zao Avahi must include PR 366";
      assert lib.assertMsg (avahi.outPath != pkgs.avahi.outPath) "Zao must run the patched Avahi package";
      assert lib.assertMsg (yari.config.services.avahi.package.outPath == yari.pkgs.avahi.outPath) "The Zao override must not change Yari's Avahi";
        pkgs.writeText "zao-avahi-package.json" (builtins.toJSON {
          inherit securityFixes;
          timeoutCleanupFixed = true;
          upstreamTestsEnabled = true;
          otherHostPreserved = true;
        });

    checks.x86_64-linux.storage-alert = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    in
      pkgs.runCommand "storage-alert" {nativeBuildInputs = [pkgs.python3 pkgs.bash];} ''
        python3 ${./tests/test_storage_alert.py} ${./features/storage-alerts/storage-alert.py}
        touch $out
      '';
    checks.x86_64-linux.storage-alert-vm = import ./tests/storage-alert-vm.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      notify = self.packages.x86_64-linux.notify-sync;
      alertModule = {
        imports = [./features/storage-alerts];
        _module.args.inputs = inputs;
      };
    };
    # Towada, media and Jellyfin moved to Unzen. Zao must not keep any of them.
    checks.x86_64-linux.zao-towada-handoff = let
      c = self.nixosConfigurations.zao.config;
    in
      assert !c.mountainous.features.disk-array.enable;
      assert !c.mountainous.features.media.enable;
      assert !c.mountainous.features.media-tiering.enable;
      assert !c.mountainous.features.jellyfin.enable;
      assert !c.mountainous.features.storage-alerts.enable;
      assert !c.services.nfs.server.enable;
      assert !(c.fileSystems ? "/srv/lakes/towada");
      assert c.environment.etc."towada-moved".text == "unzen\n";
        nixpkgs.legacyPackages.x86_64-linux.writeText "zao-towada-handoff" "ok";

    checks.x86_64-linux.zao-nscd = import ./tests/zao-nscd.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      config = self.nixosConfigurations.zao.config;
    };

    checks.x86_64-linux.zao-user-manager = import ./tests/zao-user-manager.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      config = self.nixosConfigurations.zao.config;
    };

    checks.x86_64-linux.disk-array-vm = import ./tests/disk-array-vm.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      storagePkgs = self.nixosConfigurations.zao.pkgs;
    };
    checks.x86_64-linux.disk-array-mover = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    in
      pkgs.runCommand "disk-array-mover-tests" {nativeBuildInputs = [pkgs.python3];} ''
        mkdir -p work/features work/tests
        cp -r ${./features/disk-array} work/features/disk-array
        cp ${./tests/test_disk_array_mover.py} work/tests/test_disk_array_mover.py
        cd work
        PYTHONPATH=tests python3 -m unittest test_disk_array_mover.PolicyTests
        touch "$out"
      '';

    checks.x86_64-linux.zao-avahi-timeout-cleanup = import ./tests/avahi-timeout-cleanup.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      avahi = self.nixosConfigurations.zao.config.services.avahi.package;
    };

    checks.x86_64-linux.zao-commitments = let
      commitments = self.nixosConfigurations.zao.config.mountainous.hosts.zao.commitments;
      failed = lib.filterAttrs (_: satisfied: !satisfied) commitments;
      failedNames = lib.concatStringsSep ", " (builtins.attrNames failed);
    in
      assert lib.assertMsg (failed == {}) "Zao has unsatisfied host commitments: ${failedNames}";
        nixpkgs.legacyPackages.x86_64-linux.writeText "zao-commitments.json" (builtins.toJSON commitments);

    checks.x86_64-linux.zao-syncthing-disabled = let
      zao = self.nixosConfigurations.zao.config;
      syncLib = import ./features/syncthing/lib.nix {inherit lib;};
      sync = syncLib.mkSyncConfig {
        hostsRoot = ./hosts;
        devicesRoot = ./devices;
        hostname = "zao";
        shares = zao.mountainous.features.syncthing.shares;
      };
    in
      assert lib.assertMsg (!zao.mountainous.features.syncthing.enable) "Zao must disable the Syncthing feature";
      assert lib.assertMsg (!zao.services.syncthing.enable) "Zao must not run Syncthing";
      assert lib.assertMsg (zao.services.syncthing.settings.folders == {}) "Zao must not configure Syncthing folders";
      assert lib.assertMsg (!(zao.systemd.services ? syncthing) && !(zao.systemd.services ? syncthing-init)) "Zao must not install Syncthing units";
      assert lib.assertMsg (!(builtins.elem "zao" (sync.hostsByShare.pi-config or []))) "Other hosts must not discover Zao as a Pi sync peer";
      assert lib.assertMsg zao.mountainous.features.pi.enable "Disabling Syncthing must preserve Zao's Pi feature";
        nixpkgs.legacyPackages.x86_64-linux.writeText "zao-syncthing-disabled.json" (builtins.toJSON {
          featureDisabled = true;
          serviceDisabled = true;
          foldersRemoved = true;
          unitsRemoved = true;
          peerDiscoveryRemoved = true;
          piPreserved = true;
        });

    checks.x86_64-linux.zao-korri-consumer = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      zao = self.nixosConfigurations.zao.config;
      retirement = zao.systemd.services.zao-retire-korri;
      retirementScript = pkgs.writeText "zao-retire-korri" retirement.script;
      packageNames = map lib.getName zao.environment.systemPackages;
      retiredPackages = ["gamescope" "gamemode" "mangohud" "protontricks"];
      retiredSystemUnits = [
        "greetd"
        "korri-bluetooth-power-on"
        "korri-setup"
        "seatd"
        "zao-korrid-unit-refresh"
      ];
      retiredUserUnits = [
        "korri-compositor"
        "korri-sunshine"
        "korrid"
      ];
      retiredUserTargets = ["korri-session" "sway-session"];
      korriProduct = (import "${inputs.korri-input-host}/nix/product/requirements.nix" {korri = inputs.korri-input-host;}).constants;
      korriPublishers = korriProduct.publishers;
      pluginHost = zao.services.korri.pluginHost;
    in
      assert lib.assertMsg zao.services.korriLinuxHost.enable "Zao must consume Korri's isolated Linux host profile";
      assert lib.assertMsg (zao.services.korriLinuxHost.runtimeUser == "simonwjackson" && zao.services.korriLinuxHost.runtimeUid == 1000 && zao.services.korriLinuxHost.runtimeGroup == "users" && zao.services.korriLinuxHost.runtimeGid == 100) "Zao must preserve its existing Korri runtime identity";
      assert lib.assertMsg (zao.services.korridLinuxDevice.address == "[::]:39217" && zao.services.korridLinuxDevice.moonlightAddress == "zao:47989") "Zao must serve korrid on its peer port and announce its Moonlight address";
      assert lib.assertMsg (zao.services.korridLinuxDevice.relays == korriProduct.relays) "Zao must use exactly Korri's product Nostr relays";
      assert lib.assertMsg (zao.services.korridLinuxDevice.stun == korriProduct.stun) "Zao must use exactly Korri's product STUN servers";
      assert lib.assertMsg (zao.services.korridLinuxDevice.ownerBindingFile != null) "Zao must import its owner binding";
      assert lib.assertMsg (!(zao.services ? korri) || builtins.attrNames zao.services.korri == ["pluginHost"]) "Zao must keep the legacy Korri source stack retired; only the plugin host may live under services.korri";
      assert lib.assertMsg pluginHost.enable "Zao must run Korri's plugin host, whose registry korrid reads";
      assert lib.assertMsg (pluginHost.publishers == korriPublishers) "Zao must bind exactly Korri's official publishers";
      assert lib.assertMsg (pluginHost.officialCatalogUrl == null) "Zao must not point at a plugin catalog";
      assert lib.assertMsg (zao.systemd.services.korrid.environment.KORRID_PLUGIN_ADMIN_SOCKET == pluginHost.adminSocket) "korrid must reach the plugin host through its admin socket";
      assert lib.assertMsg (zao.systemd.sockets.korri-plugin-admin.socketConfig.ListenStream == pluginHost.adminSocket) "The plugin admin socket must listen where korrid looks";
      assert lib.assertMsg (!zao.programs.sway.enable) "Zao must keep Sway retired";
      assert lib.assertMsg (!zao.programs.steam.enable) "Zao must keep Steam retired";
      assert lib.assertMsg (!zao.programs.gamemode.enable) "Zao must keep GameMode retired";
      assert lib.assertMsg (!zao.xdg.portal.enable) "Zao must keep its desktop portal retired";
      assert lib.assertMsg (!zao.services.greetd.enable) "Zao must keep its local desktop login retired";
      assert lib.assertMsg (!zao.services.seatd.enable) "Zao must keep seatd retired";
      assert lib.assertMsg (!zao.services.pipewire.enable) "Zao must keep the desktop audio session retired";
      assert lib.assertMsg (lib.intersectLists packageNames retiredPackages == []) "Zao must keep broad gaming packages retired";
      assert lib.assertMsg (lib.all (name: !(builtins.hasAttr name zao.systemd.services)) retiredSystemUnits) "Zao must keep legacy Korri system units retired";
      assert lib.assertMsg (lib.all (name: !(builtins.hasAttr name zao.systemd.user.services)) retiredUserUnits) "Zao must keep legacy Korri user services retired";
      assert lib.assertMsg (lib.all (name: !(builtins.hasAttr name zao.systemd.user.targets)) retiredUserTargets) "Zao must keep legacy Korri user targets retired";
      assert lib.assertMsg (builtins.elem "multi-user.target" retirement.wantedBy) "Zao must stop any loaded legacy Korri user services after activation";
      assert lib.assertMsg (retirement.serviceConfig.User == "simonwjackson") "Zao must retire legacy user services through their former owner";
        pkgs.runCommand "zao-korri-consumer" {} ''
          ${pkgs.bash}/bin/bash -n ${retirementScript}
          ${pkgs.gnugrep}/bin/grep -Fq 'stop korri-session.target' ${retirementScript}
          ${pkgs.gnugrep}/bin/grep -Fq 'korrid.service' ${retirementScript}
          ${pkgs.gnugrep}/bin/grep -Fq 'sunshine.service' ${retirementScript}
          ${pkgs.gnugrep}/bin/grep -Fq 'sunshine_backup="$legacy_sunshine.mountainous-retired"' ${retirementScript}
          touch "$out"
        '';

    # Korri owns the cache address and the keys allowed to sign for it. These
    # assertions fail if this repository ever grows its own copy, because a
    # second list means a builder revoked in Korri stays trusted here.
    checks.x86_64-linux.korri-cache = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      cache = inputs.korri-cache.cache;
      consumers = {
        inherit (self.nixosConfigurations) fuji zao;
      };
      reads = host: let
        settings = host.config.nix.settings;
      in
        builtins.elem cache.url settings.substituters
        && lib.all (key: builtins.elem key settings.trusted-public-keys) cache.publicKeys
        && (settings.require-sigs or true);
      unread = builtins.attrNames (lib.filterAttrs (_: host: !(reads host)) consumers);
      # Publishing belongs to Korri's build, not to these machines. A Nix
      # post-build hook is handed store paths with no idea which project asked
      # for them, so on a machine that builds anything else it would publish that
      # too, including the machine's own system closure.
      hooked =
        builtins.attrNames
        (lib.filterAttrs (_: host: (host.config.nix.settings.post-build-hook or null) != null) consumers);
    in
      assert lib.assertMsg (unread == [])
      "These hosts do not read Korri's cache on Korri's terms: ${lib.concatStringsSep ", " unread}";
      assert lib.assertMsg (cache.publicKeys != [])
      "Korri's cache identity lists no signing key, so nothing it serves could be trusted";
      assert lib.assertMsg (hooked == [])
      "These hosts would publish every build they do, not just Korri's: ${lib.concatStringsSep ", " hooked}";
        pkgs.runCommand "korri-cache" {} ''
          # The cache these hosts read, and the keys they accept for it.
          ${pkgs.gnugrep}/bin/grep -Fq '${cache.url}' \
            ${pkgs.writeText "substituters" (lib.concatStringsSep "\n" self.nixosConfigurations.fuji.config.nix.settings.substituters)}
          ${pkgs.gnugrep}/bin/grep -Fq 'korri-cache-fuji-1' \
            ${pkgs.writeText "keys" (lib.concatStringsSep "\n" cache.publicKeys)}
          touch "$out"
        '';

    # A builder matrix is only worth having if it is declared once and correct.
    checks.x86_64-linux.nix-builders = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      registry = import ./features/nix-builders/hosts.nix;
      zao = self.nixosConfigurations.zao.config;
      fuji = builtins.head (builtins.filter (m: m.hostName == "fuji") zao.nix.buildMachines);
      # Fuji has no /dev/kvm. Claiming otherwise sends it work it cannot run.
      virtualised = ["kvm" "nixos-test"];
    in
      assert lib.assertMsg zao.nix.distributedBuilds
      "Zao must dispatch builds it cannot do itself";
      # Korri's plugin host imports a device policy that forces max-jobs = 0 and
      # builders = ""; Zao overrides both because it is a build host.
      assert lib.assertMsg (zao.nix.settings.max-jobs != 0)
      "Zao must build its own x86_64 outputs";
      assert lib.assertMsg (zao.nix.settings.builders == "@/etc/nix/machines")
      "Zao must read its builders from /etc/nix/machines";
      assert lib.assertMsg (fuji.system == "aarch64-linux" && fuji.protocol == "ssh-ng" && fuji.sshUser == "simon")
      "Zao must reach Fuji as an aarch64 builder over ssh-ng";
      assert lib.assertMsg (fuji.publicHostKey == registry.fuji.publicHostKey)
      "A builder must carry its host key, or root's SSH stops to ask about it";
      assert lib.assertMsg (lib.intersectLists registry.fuji.supportedFeatures virtualised == [])
      "Fuji has no /dev/kvm, so it must not advertise virtualisation features";
      assert lib.assertMsg zao.nix.settings.builders-use-substitutes
      "A builder must fetch dependencies from the caches, not over the lossy link from here";
      assert lib.assertMsg (!(builtins.elem "zao" (map (m: m.hostName) zao.nix.buildMachines)))
      "Zao must not dispatch work to itself";
      assert lib.assertMsg (!(builtins.elem "unzen" (map (m: m.hostName) zao.nix.buildMachines)))
      "Unzen builds nothing (cairn modules/no-builds.nix); Zao must not send it builds";
        pkgs.runCommand "nix-builders" {} ''
          ${pkgs.gnugrep}/bin/grep -Fq 'ssh-ng://simon@fuji aarch64-linux' \
            ${zao.environment.etc."nix/machines".source}
          ${pkgs.gnugrep}/bin/grep -Fq 'ssh-ng://simon@yari aarch64-linux' \
            ${zao.environment.etc."nix/machines".source}
          touch "$out"
        '';

    checks.x86_64-linux.zao-workstation-retired = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      zao = self.nixosConfigurations.zao.config;
    in
      assert lib.assertMsg (!zao.mountainous.presets.workstation.enable) "Zao must not enable the generic workstation preset";
      assert lib.assertMsg zao.networking.networkmanager.enable "Zao must retain explicit NetworkManager ownership";
      assert lib.assertMsg zao.services.avahi.enable "Zao must retain Avahi for printer publication";
      assert lib.assertMsg (zao.services.avahi.nssmdns4 && zao.services.avahi.nssmdns6) "Zao must retain dual-stack mDNS resolution";
      assert lib.assertMsg zao.services.avahi.publish.enable "Zao must retain Avahi publication";
      assert lib.assertMsg zao.services.avahi.publish.userServices "Zao must retain user-service publication for the shared printer";
        pkgs.writeText "zao-workstation-retired" "Zao owns networking and printer discovery without the workstation preset.\n";

    checks.x86_64-linux.zao-runtime-commitments = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      zao = self.nixosConfigurations.zao.config;
      runtimeVerifier = zao.mountainous.hosts.zao.runtimeVerifier;
      script = lib.getExe runtimeVerifier;
      commitmentNames = builtins.attrNames zao.mountainous.hosts.zao.commitments;
      expectedNames = [
        "eval-memory-safety"
        "shared-office-printer"
        "tailnet-access"
      ];
      namesFile = pkgs.writeText "zao-runtime-commitment-names" (lib.concatLines commitmentNames);
    in
      assert lib.assertMsg (commitmentNames == expectedNames) "Zao must retain exactly its three non-Korri commitments";
      assert lib.assertMsg (builtins.elem runtimeVerifier zao.environment.systemPackages) "Zao must install its runtime commitment verifier";
        pkgs.runCommand "zao-runtime-commitments" {} ''
          ${pkgs.bash}/bin/bash -n ${script}

          while IFS= read -r name; do
            ${pkgs.gnugrep}/bin/grep -Fq "$name" ${script}
          done < ${namesFile}

          ${pkgs.gnugrep}/bin/grep -Fq 'Office_Printer' ${script}
          if ${pkgs.gnugrep}/bin/grep -Fq 'towada' ${script}; then
            echo "Zao runtime commitments must not check the moved Towada array" >&2
            exit 1
          fi
          ${pkgs.gnugrep}/bin/grep -Fq 'zramctl' ${script}
          ${pkgs.gnugrep}/bin/grep -Fq ' disabled ' ${script}

          if ${pkgs.gnugrep}/bin/grep -Eqi 'korri|sunshine|sway|steam|pipewire|wireplumber|seatd|uinput' ${script}; then
            echo "Zao runtime commitments must not retain retired Korri capabilities" >&2
            exit 1
          fi
          if ${pkgs.gnugrep}/bin/grep -Eq '(^|[^[:alnum:]_-])(ping|showmount|yari)([^[:alnum:]_-]|$)' ${script}; then
            echo "Zao runtime commitments must not depend on Yari or another peer" >&2
            exit 1
          fi

          touch "$out"
        '';

    checks.x86_64-linux.zao-esp-mirror = let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      script = self.nixosConfigurations.zao.config.system.build.installBootLoader;
    in
      pkgs.runCommand "zao-esp-mirror" {} ''
        ${pkgs.gnugrep}/bin/grep -Fq '${pkgs.coreutils}/bin/mkdir -p /boot/efi-backup' ${script}
        if ${pkgs.gnugrep}/bin/grep -Eq '^mkdir[[:space:]]' ${script}; then
          echo "Zao boot installer must not rely on PATH for mkdir" >&2
          exit 1
        fi
        ${pkgs.gnugrep}/bin/grep -Fq '/dev/disk/by-partlabel/disk-nvme1-ESP /boot/efi-backup' ${script}
        ${pkgs.gnugrep}/bin/grep -Fq -- "--exclude='/efi-backup' /boot/ /boot/efi-backup/" ${script}
        ${pkgs.gnugrep}/bin/grep -Fq '/bin/umount /boot/efi-backup' ${script}
        touch "$out"
      '';

    nixosConfigurations = {
      fuji = mkHost {
        system = "aarch64-linux";
        hostPath = ./hosts/fuji;
      };
      yari = mkHost {
        system = "aarch64-linux";
        hostPath = ./hosts/yari;
      };
      rakku = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/rakku;
        extraModules = [impermanence.nixosModules.default];
        specialArgs = {
          inherit gomod2nix;
        };
      };
      kita = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/kita;
      };
      yuki = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/yuki;
        specialArgs = {inherit nixos-hardware;};
      };
      myoko = mkHost {
        system = "aarch64-linux";
        hostPath = ./hosts/myoko;
      };
      aso = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/aso;
        extraModules = [nixos-wsl.nixosModules.default];
      };
      aka = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/aka;
        extraModules = [inputs.korri.nixosModules.korri-source-machine];
      };
      # AYN Odin 2 Portal: NixOS guest inside a systemd-nspawn container on
      # patched ROCKNIX. Device hostname is forced to "sobo" by the upstream
      # device profile. Module composition order: SM8550 options schema, then
      # the main-space profile, then the device profile (which overrides only
      # the measured per-device differences).
      sobo = mkHost {
        system = "aarch64-linux";
        hostPath = ./hosts/sobo;
        specialArgs = {
          korriHasKiosk = true;
        };
        extraModules = [
          inputs.nix-on-rocks-guest.nixosModules.sm8550
          inputs.nix-on-rocks-guest.nixosModules.main-space
          inputs.nix-on-rocks-guest.nixosModules.odin2portal
          inputs.korri.nixosModules.korri
          inputs.korri.nixosModules.korri-sessiond
          "${inputs.korri}/product/systems/nixos/images/kiosk.nix"
        ];
      };
      zao = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/zao;
        extraModules = [
          inputs.korri-input-host.nixosModules.korri-linux-host
          inputs.korri-input-host.nixosModules.korri-plugin-host
        ];
      };
      ibuki = mkHost {
        system = "x86_64-linux";
        hostPath = ./hosts/ibuki;
      };
    };

    nixOnDroidConfigurations = {
      usu = usuDroid;
      default = usuDroid;
    };

    devShells = lib.genAttrs systems (
      system: let
        pkgs = mkPkgs system;
      in {
        default = pkgs.mkShell {
          buildInputs = with pkgs; [
            gitleaks
          ];
        };
      }
    );
  };
}
