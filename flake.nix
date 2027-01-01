{
  description = "mountainous";

  nixConfig = {
    extra-substituters = "https://github.com/simonwjackson/nix-extras/releases/download/cache/";
    extra-trusted-public-keys = "nix-extras-ci-1:+Vcq7i6dPWOsOZjQwOduCEZOZZJznS/XfOcNUhFmg3Q=";
  };

  inputs = {
    gts9u-mkbootimg = { url = "github:LineageOS/android_system_tools_mkbootimg/lineage-22.2"; flake = false; };
    gts9u-avb = { url = "github:LineageOS/android_external_avb/lineage-22.2"; flake = false; };
    # The port with our charging fix, until upstream has it: Simon's fork of
    # agcarbajo/ubuntu-galaxy-tab-s9-ultra, branch pr/pps-source-limit (docs/tabs9u.md).
    gts9u = { url = "github:recompithecus/pugillar/7b4a21b99cf5f51edca5936f91dee5d7ac189cb0"; flake = false; };
    # daisen's kernel: branch local/gts9uwifi-daisen of Simon's fork of
    # denialwm/linux-perpetua. It is perpetua/v7.4 with the two pull requests for the
    # tablet and, on top, what only daisen uses (docs/tabs9u-perpetua.md).
    gts9u-perpetua = { url = "github:recompithecus/perpetuum/8a77393cbbf752653fd1f91391f875e77b833bc3"; flake = false; };
    gts9u-base = { url = "github:agcarbajo/ubuntu-galaxy-tab-s9-ultra/5046f92f507d80b13d2e25c53a5d743861ba5a97"; flake = false; };
    gts9u-linux = { url = "github:gregkh/linux/5fce161649b4d779d1b76d9fcd52dc77779774b8"; flake = false; };
    # Keep upstream's nixpkgs: Unzen already built these exact store paths.
    sparkyfitness.url = "github:CodeWithCJ/SparkyFitness/59a812e5d7c091bbb97f18c859ca1e51d82df679";
    # asama, the NX809J: its hardware support (modules/devices/asama/nx809j.nix).
    nixos-nx809j = {
      url = "github:simonwjackson/nixos-nx809j/b5b980d319f0dea1e2c4b59b734873921b3ed4a1";
      inputs.nixpkgs.follows = "korri/nixpkgs";
      inputs.nx809j-perpetua.follows = "nx809j-perpetua";
    };
    # rokko's kernel. Local board patches apply to this exact base.
    gts6-perpetua = {
      url = "github:denialwm/linux-perpetua/75caa529bfc2369362f183344b711a365db77f79";
      flake = false;
    };
    # asama's kernel: denialwm/linux-perpetua, branch perpetua/v7.4, its tip on
    # 2026-12-28. Our three fixes that nixos-nx809j's own pin (the fork
    # recompithecus/perpetuum, 7.3.7) carried are in it, all but the heat caps
    # (modules/devices/asama/_kernel).
    nx809j-perpetua = {
      url = "github:denialwm/linux-perpetua/bdc940b883a5bd2cdf11ffcbb0ca7bb5fea84801";
      flake = false;
    };
    # Phonewave through Simon's integration fork, for every Denial device: tag
    # integration/2026-12-26-dde88ac9fba6, upstream 193ee39 with the fork's 13
    # local/* branches. Its README lists them. One pin for all that comes from
    # it: dmail, the data count (divergence), calls-manager, denial-sounds,
    # screen-record, speechd, and what Markup, Clip, Tasks, Clock, Phone and
    # Vector5 find beside denial-apps. Pin an integration/* tag's commit; the
    # branch is rebuilt nightly. nixos-nx809j keeps its own pin.
    # Staging only: replace these with the combined integration pin before landing.
    netgate-source = {
      url = "github:recompithecus/phonewave/28ffebe5cb71c1f8c1bcb608633cd38163d4c907";
      flake = false;
    };
    divergence-source = {
      url = "github:recompithecus/phonewave/e2987de2945d609f985aff72c552038ff53823d8";
      flake = false;
    };
    nx809j-phonewave = {
      url = "github:recompithecus/phonewave/dde88ac9fba6147741034fefffbcdfc679387efc";
      flake = false;
    };
    # The Camera app's braun client matches the braun daemon nixos-nx809j
    # runs: the Reixo0 fork, which alone has braun-loopback. So it stays apart
    # from the pin above.
    nx809j-phonewave-camera.follows = "nixos-nx809j/nx809j-phonewave-camera";
    # Check-only Scryer candidate: integration/2026-12-20-18de6a843858.
    # Production keeps the signed release until the client migration passes.
    scryer-integration = {
      url = "github:recompithecus/speculum/18de6a843858de1acb702f1bcf662245607dcdfa";
      flake = false;
    };
    nx809j-denial-apps-upstream = {
      url = "github:denialwm/denial-apps/8a1c4bef5354effdbcd8de344e75aca5fc839c1a";
      flake = false;
    };
    # Denial Apps 8a1c4be uses this revision's app zoom API and Cargo graph.
    nx809j-gpui-touch = {
      url = "github:denialwm/gpui-touch/442f7f6ef8e3813aac8e5f66afedb330600df063";
      flake = false;
    };
    # Moreland: a Wayland output streamed to an Android tablet over ADB
    # (modules/devices/asama/_system/tablet-monitor). Patched there for the Iris encoder.
    moreland = {
      url = "github:adiimanav/moreland/e333374e2fdefc4bade456de8169621e18db76ce";
      flake = false;
    };
    # Denial's signed aarch64 Pacman packages (modules/devices/denial/_session/denial).
    denial-arch-denial = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-0.7.15-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-engine = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-flutter-engine-1%3A0.7.15-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-plugin-manager = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-plugin-manager-0.7.15-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    # The one extension seeded into ungoogled-chromium's profile on first
    # start (modules/desktop/browser/ungoogled-chromium.nix). A seed only: the extension
    # updates itself from then on, so this pin never needs to move.
    chromium-web-store-crx = {
      url = "file+https://github.com/NeverDecaf/chromium-web-store/releases/download/v1.5.5.4/Chromium.Web.Store.crx";
      flake = false;
    };
    # The 1Password extension's store CRX, seeded once into asama's
    # ungoogled-chromium (modules/desktop/browser/onepassword.nix). The Chrome Web Store
    # serves it at this version-named blob; chromium-web-store updates the
    # extension after the seed, so this pin never needs to move.
    onepassword-extension-crx = {
      url = "file+https://clients2.googleusercontent.com/crx/blobs/AVFY1MMiROnsf3JLtiGvPtRkavsuPrxSnsNvuFhI50KiAiSdxA-cPGgMkRg9yJXZEF5GLrOe2oDpVig2K7BrlOEa5Vbtw6rv5kOdMsobjRn5o1CEoG4o-9Px_rEBeKffPliLAMZSmuWPHg6vi-iXs8ogYSjiElyCqwgqlg/AEBLFDKHHHDCDJPIFHHBDIOJPLFJNCOA_8_12_48_25.crx";
      flake = false;
    };
    # Asama only: the runtime and image from the same filum integration tag.
    # Its Android base and Google apps still come from upstream below.
    asama-droidloom-runtime = {
      url = "file+https://github.com/recompithecus/filum/releases/download/integration/2026-12-19-35168ea593ee/droidloom-runtime-0.1.0-68-aarch64.pkg.tar.zst";
      flake = false;
    };
    asama-droidloom-image = {
      url = "file+https://github.com/recompithecus/filum/releases/download/integration/2026-12-19-35168ea593ee/droidloom-image-0.1.0-68-aarch64.pkg.tar.zst";
      flake = false;
    };
    # Droidloom's aarch64 Pacman packages (modules/devices/asama/_system/droidloom).
    # Unsigned: release.json there holds the SHA-256 of each from the
    # aarch64 droidloom.db, and the build checks them. Move all four together.
    droidloom-arch-runtime = {
      url = "file+https://github.com/denialwm/droidloom/releases/download/packages/droidloom-runtime-0.1.0-66-aarch64.pkg.tar.zst";
      flake = false;
    };
    droidloom-arch-image = {
      url = "file+https://github.com/denialwm/droidloom/releases/download/packages/droidloom-image-0.1.0-66-aarch64.pkg.tar.zst";
      flake = false;
    };
    droidloom-arch-base = {
      url = "file+https://github.com/denialwm/droidloom/releases/download/packages/droidloom-base-0.1.0-49-aarch64.pkg.tar.zst";
      flake = false;
    };
    droidloom-arch-gapps = {
      url = "file+https://github.com/denialwm/droidloom/releases/download/packages/droidloom-gapps-4.9.20260513-49-aarch64.pkg.tar.zst";
      flake = false;
    };
    # Every Denial device's Denial (device.nix): the integration fork
    # recompithecus/denial, tag integration/2027-01-01-781312c1cee4: upstream
    # v0.7.15 (1d77c018) with 48 branches. Its README lists them, and each
    # branch says what it is for. Its settings lock names the nutus and gpui
    # commits below.
    denial-source = {
      url = "github:recompithecus/denial/781312c1cee4f102ca4a42e60d3f1907acca7ecd";
      flake = false;
    };
    # The apps of every Denial device (device.nix; clock-messages.nix for
    # asama's Clock and Phone): the integration fork recompithecus/nutus, tag
    # integration/2027-01-01-cff2b2cb7381, on denial-apps 862ba2c, with all 46
    # branches. Its README lists them.
    denial-apps-source = {
      url = "github:recompithecus/nutus/cff2b2cb7381937efaf28feeafd5b668473289da";
      flake = false;
    };
    # GPUI, the commit that denial-source's settings/SOURCE_LOCK.json names
    # (settings.nix asserts it). No app is built with it as it is: which one
    # each app gets is in modules/devices/denial/_session/denial/gpui.nix.
    gpui-source = {
      url = "github:denialwm/gpui/cf418255c608d73013e38f0253680156c48b0ff9";
      flake = false;
    };
    # GPUI for every app of a Denial device: gpui-source plus the fork's
    # branches, an integration/* tag of recompithecus/fenestra (docs/asama.md,
    # "Copying with a finger" and "Two-finger pan and pinch"). When Denial's
    # lock moves to another GPUI, this moves too. checks.asama-denial-gpui
    # keeps it to the files that gpui.nix lists.
    # Now integration/2026-12-30-8669f0e1e33c: all 5 branches on cf418255.
    gpui-apps-source = {
      url = "github:recompithecus/fenestra/8669f0e1e33c717af7591ab900cb32a3f08e33c6";
      flake = false;
    };
    # Settings alone: the commit that denial-source's settings/SOURCE_LOCK.json
    # names (settings.nix asserts it). An input of its own, so that Settings can
    # move with Denial and no other app is built again. Naming it gives Settings
    # its AI providers.
    denial-keyring-apps = {
      url = "github:recompithecus/nutus/cff2b2cb7381937efaf28feeafd5b668473289da";
      flake = false;
    };
    # Clock and Phone on asama (modules/devices/denial/_session/denial/clock-messages.nix),
    # a phone's own: Phone needs the modem, and Clock an alarm that wakes the
    # device. phone.nix refuses a commit without local/messages-read-when-seen
    # or local/phone-unsent-states.
    asama-clock-messages-apps = {
      url = "github:recompithecus/nutus/cff2b2cb7381937efaf28feeafd5b668473289da";
      flake = false;
    };
    # The shell from source (modules/devices/denial/_session/denial/shell.nix): the
    # plugin collection that dart_shell/pubspec.lock pins (a dev dependency),
    # and the Dart SDK the plugin build kit's kit.json names.
    denial-plugins-source = {
      url = "github:denialwm/denial-plugins/4b7adf998852b09b9a91c1cfab48be58debf2e80";
      flake = false;
    };
    # Simon's own Denial plugins (Builds, Caffeine, Power, Dark mode, Tailscale),
    # compiled into the device shells:
    # lib.localPlugins.<name> is the shape shell.nix takes in localPlugins
    # (from-inputs.nix). nixosModules.dark-mode runs Dark mode's schedule
    # service (modules/devices/denial/_session/denial/dark-mode.nix).
    simon-denial-plugins = {
      url = "github:simonwjackson/denial-plugins/2f82becda5fab9332fc4e022292bbae88d35412b";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Simon's theme, Acceptance (appearance.theme: design-language): the
    # shell's plugin (lib.localPlugins.acceptance) and denial-look's
    # contributed.rs (lib.denialLookThemes), compiled into the shell and the
    # apps (modules/devices/denial/_session/denial/acceptance.nix). The forks keep only
    # the theming capability. The same theme as a package
    # (lib.themePackages.design-language) is what asama's shell, Settings,
    # Polkit agent and Phone take; the compiled one is their fallback.
    # A flake with no inputs.
    acceptance.url = "github:simonwjackson/acceptance/8387ce66a41732ca8ecc5b925ec20bce6275b908";
    denial-dart-sdk = {
      url = "file+https://storage.googleapis.com/dart-archive/channels/stable/release/3.14.3/sdk/dartsdk-linux-arm64-release.zip";
      flake = false;
    };
    denial.url = "github:denialwm/denial/01b588ec50831bce9e57aed623901f49846ec791";

    # Release packaging and its locked npm closure; ARM uses our runtime below.
    nix-openclaw = {
      url = "github:openclaw/nix-openclaw/f9b0cf9974a3cb6fa2c68949ba790bfd0ad3cc5c";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    openclaw-basic-react-src = {
      url = "https://registry.npmjs.org/@modelcontextprotocol/server-basic-react/-/server-basic-react-2.0.4.tgz";
      flake = false;
    };
    openclaw-budget-allocator-src = {
      url = "https://registry.npmjs.org/@modelcontextprotocol/server-budget-allocator/-/server-budget-allocator-2.0.4.tgz";
      flake = false;
    };
    openclaw-node-arm64 = {
      url = "https://nodejs.org/dist/v24.24.0/node-v24.24.0-linux-arm64.tar.xz";
      flake = false;
    };

    # Non-flake release files: no OAuth or Google calls during a build.
    gogcli-x86_64-linux-src = {
      url = "file+https://github.com/openclaw/gogcli/releases/download/v0.11.0/gogcli_0.11.0_linux_amd64.tar.gz";
      flake = false;
    };
    gogcli-aarch64-linux-src = {
      url = "file+https://github.com/openclaw/gogcli/releases/download/v0.11.0/gogcli_0.11.0_linux_arm64.tar.gz";
      flake = false;
    };
    # Shared plain Qt Quick drawing. The shell owns persistence and surfaces.
    hensou = {
      # Track main; flake.lock holds the exact commit. Public repo, no key needed.
      url = "github:hensou-desktop/hensou/main";
      # Keep the kit's tested Qt/font nixpkgs pin, independently of fleet hosts.
    };

    # Private source: use SSH, not the token-based GitHub flake fetcher.
    # Only enabled gateway instances on Rakku force this input.
    ai-gateway = {
      url = "git+ssh://git@github.com/simonwjackson/ai-gateway?ref=main&rev=027a106fd7329994ed110f3b42ca3319e842db39";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Forgerie's server and runner for the chat server: exactly what runs there. To change it, change the commit after `rev=` and run
    # `nix flake lock`; nothing else names it. The commit has to be on a branch of that repository.
    forgerie-rs.url = "git+ssh://forgerie@fuji.hummingbird-lake.ts.net/var/lib/agents/code/sandbox/forgerie-rs?ref=main&rev=a88c0f8963a2e3b4c496d8a751c6755680553ba9";
    # The chat server's launcher and forgerie-back (`check-rollback` is in it from d5d3aa73e on), apart from the server.
    forgerie-tools.url = "git+ssh://forgerie@fuji.hummingbird-lake.ts.net/var/lib/agents/code/sandbox/forgerie-rs?ref=main&rev=d5d3aa73e6726c93a00b97dc436904a0f37664c5";
    # A separate pin: updating Denial builders must not upgrade the chat server.
    device-launch.url = "git+ssh://forgerie@fuji.hummingbird-lake.ts.net/var/lib/agents/code/sandbox/forgerie-rs?ref=main&rev=e0e5a43086a406bd66f6215f7dd30fcb7210cac7";
    # Simon's own apps: bare repositories on Unzen, two copies on the pool
    # (docs/operations/apps-off.md). Only Pyxis runs; the inputs of the apps that
    # are off are locked and not fetched, so that one line brings an app back.
    # Three of them name proseql on Zao in their own flake.nix; the lines below
    # them name its copy on Unzen.
    pyxis.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/pyxis.git?ref=service-apps-unzen";
    pyxis.inputs.proseql.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/proseql.git?ref=service-apps-unzen&rev=0f9c9cc46fe2a1219dc4efccaa75092518dd7724";
    ossicle.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/ossicle.git?ref=service-apps-unzen";
    ossicle.inputs.proseql = { url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/proseql.git?ref=service-apps-unzen&rev=0f9c9cc46fe2a1219dc4efccaa75092518dd7724"; flake = false; };
    youtube.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/youtube.git?ref=service-apps-unzen";
    groceries.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/groceries.git?ref=main";
    knowledge.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/knowledge.git?ref=service-app-version";
    meetings.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/meetings.git?ref=service-app-rakku";
    meetings.inputs.proseql = { url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/proseql.git?ref=meetings-source-pin"; flake = false; };
    storia.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/no-evil.git?ref=service-app-rakku";
    synth.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/synth.git?ref=service-app-rakku";
    pace-service.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/pace-service.git?ref=main&rev=46fad12be5a140c678a3a49f1e9658139ec921dc";
    pace.url = "git+ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/pace.git?ref=service-app-rakku";

    pi.url = "github:lukasl-dev/pi.nix";
    # Pi extensions, each loaded with -e by the pi wrapper (modules/pi/pi.nix).
    pi-durable-processes = {
      url = "github:simonwjackson/pi-durable-processes/v0.1.0";
      flake = false;
    };
    pi-harness = {
      url = "github:felipeadeildo/pi-harness";
      flake = false;
    };
    # eBay seller tools for Simon's assistant on Rakku.
    ebay.url = "git+ssh://git@github.com/simonwjackson/ebay?ref=main&rev=aae1854bf09c1f2eee375287e29c1533f00aeb2c";
    pi-ebay-seller = {
      url = "git+ssh://git@github.com/simonwjackson/pi-ebay-seller?ref=main";
      flake = false;
    };
    pi-cliproxyapi-provider = {
      url = "github:router-for-me/pi-cliproxyapi-provider";
      flake = false;
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Bootvine, the boot and shutdown screen (modules/desktop/boot/boot-screen.nix): a live
    # tree of systemd jobs on the console. Only its NixOS module is used;
    # each host builds the package from its own nixpkgs.
    bootvine = {
      url = "git+https://codeberg.org/wvhulle/bootvine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Wayfare uses its own tested GPUI, wgpu, MapLibre and nixpkgs pins.
    wayfare.url = "git+ssh://git@github.com/simonwjackson/wayfare?ref=main&rev=0dcb1eefb56bd0423bfb5d4f940d8293b7f2093f";

    # Vela, the car dashboard (modules/navigation/vela.nix).
    vela = {
      url = "github:simonwjackson/vela";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # OSM Scout Server's support for Valhalla 3.6 and 3.8 (modules/navigation/maps.nix).
    # Release 3.1.5 knows only Valhalla 3.4's configuration, and nixpkgs
    # builds it against Valhalla 3.8. Drop this once a release carries it.
    osmscout-server-valhalla38 = {
      url = "github:rinigus/osmscout-server/3cd99385a4ca6dc6dc49f4790c3bfb23e9bdba80";
      flake = false;
    };

    # Keep the reviewed runtime's own nixpkgs (Quickshell 0.3.2).
    pyxamp.url = "github:simonwjackson/pyxamp/1d774e700b5e02a16373a0aeaa3b8218f8a96e9b";

    # Native desktop themes. Keep Apple-derived art in inputs, not this tree.
    platinum-gtk-src = {
      url = "github:B00merang-Project/Mac-OS-9";
      flake = false;
    };
    chicago95-src = {
      url = "github:grassmunk/Chicago95";
      flake = false;
    };
    # Stable fork of opendesktop 1766812, with an explicit GPLv3 licence.
    platinum-kvantum-src = {
      url = "github:kdha200501/Mac9KvantumClassic";
      flake = false;
    };
    # Platinum icons: Chi-Nata, CC BY-SA 4.0 (LICENSE in the repo). Some
    # icons start from Mac OS originals; they stay in this input.
    chi-nata-src = {
      url = "github:DawnVespero/Chi-Nata";
      flake = false;
    };
    # Platinum cursors: Retrosmart X11 cursors, GPL-3.0 (LICENSE, COPYING).
    retrosmart-cursors-src = {
      url = "github:mdomlop/retrosmart-x11-cursors";
      flake = false;
    };

    # ChicagoFLF 2.1: the font and README declare it Public Domain.
    chicagoflf-src = {
      url = "https://fontlibrary.org/assets/downloads/chicagoflf/a2e4a3d14e40fa7076a0a1bc06f3de43/chicagoflf.zip";
      flake = false;
    };

    # W95FA 1.002, SIL OFL 1.1. Upstream OFL.txt still has the template
    # "Copyright (c) <dates>, <Copyright Holder>"; no actual Reserved Font Name.
    # The derived font is renamed W95FA Grid and ships that OFL text unchanged.
    w95fa-src = {
      url = "https://fontsarena.com/wp-content/uploads/2020/01/W95FA.zip";
      flake = false;
    };

    # Terminal-only faces. UI text continues to use ChicagoFLF / W95FA Grid.
    fixedsys-src = {
      url = "github:kika/fixedsys";
      flake = false;
    };
    profont-src = {
      url = "https://tobiasjung.name/downloadfile.php?file=profontiix.zip";
      flake = false;
    };

    # Keep its package pin: following ours would change the signed cache path.
    nix-extras.url = "github:simonwjackson/nix-extras";

    # Preserve Yari's deployed media releases during its ARM -> x86 move.
    # Application/database upgrades are separate from relocation.
    nixpkgs-media = {
      url = "github:NixOS/nixpkgs/c06b4ae3d6599a672a6210b7021d699c351eebda";
      flake = false;
    };

    # gomod2nix-rakku and modules/fleet/sync/_tests/fleet-sync-external.nix use this pin.
    nixpkgs-rakku.url = "github:NixOS/nixpkgs/1306659b587dc277866c7b69eb97e5f07864d8c4";
    # Z-Wave JS server for Home Assistant (modules/home/home-automation.nix). It must
    # support the API schema that the pinned Home Assistant image asks for, so
    # it moves with the image, not with nixpkgs.
    zwave-js-server-src = {
      url = "github:zwave-js/zwave-js-server/3.12.0";
      flake = false;
    };
    # Read-only MCP server for the Beszel hub. Bun app; see modules/monitoring/beszel/beszel-mcp.nix.
    beszel-mcp = {
      url = "github:maxbth/beszel-mcp/v1.0.0";
      flake = false;
    };
    # The Google Voice bridge on Yari (modules/matrix/matrix-gvoice.nix). Not in
    # nixpkgs; modules/matrix/_packages/mautrix-gvoice builds the release tag. Move the tag
    # and the vendorHash there together.
    mautrix-gvoice-src = {
      url = "github:mautrix/gvoice/v0.2612.0";
      flake = false;
    };
    # The Telegram bridge on Yari (modules/matrix/matrix-telegram.nix): the Go
    # (bridgev2) rewrite. nixpkgs' mautrix-telegram is the old Python 0.15;
    # modules/matrix/_packages/mautrix-telegram builds this release tag. Move the tag and the
    # vendorHash there together.
    mautrix-telegram-src = {
      url = "github:mautrix/telegram/v0.2612.0";
      flake = false;
    };
    # The Signal bridge on Yari (modules/matrix/matrix-signal.nix). nixpkgs has
    # 26.09 on libsignal 0.102.2; modules/matrix/_packages/mautrix-signal builds this tag
    # with the libsignal tag below, the one its pkg/libsignalgo submodule
    # pins. Move both tags, the vendorHash and the cargo hash together.
    mautrix-signal-src = {
      url = "github:mautrix/signal/v0.2612.0";
      flake = false;
    };
    libsignal-src = {
      url = "github:signalapp/libsignal/v0.109.3";
      flake = false;
    };
    # The WhatsApp bridge on Yari (modules/matrix/matrix-whatsapp.nix). nixpkgs has
    # 26.09; modules/matrix/_packages/mautrix-whatsapp builds this tag. Move the tag and the
    # vendorHash together.
    mautrix-whatsapp-src = {
      url = "github:mautrix/whatsapp/v0.2612.0";
      flake = false;
    };
    # The Microsoft Teams bridge on Yari (modules/matrix/matrix-teams.nix): a
    # community mautrix-go (bridgev2) bridge, not in nixpkgs.
    # modules/matrix/_packages/mautrix-teams builds this release tag. Move the tag, the
    # version and the vendorHash there together.
    mautrix-teams-src = {
      url = "github:YourSandwich/mautrix-teams/v34.1";
      flake = false;
    };
    # The Discord bridge on Yari (modules/matrix/matrix-discord.nix): the legacy
    # (pre-bridgev2) mautrix-go bridge. A commit of its main branch, not a
    # release: modules/matrix/_packages/mautrix-discord says why, and when to go back to a
    # tag. Move the commit there too, with the vendorHash.
    mautrix-discord-src = {
      url = "github:mautrix/discord/49b87fa6389ba8443e209f24abc7ab3a79b0e962";
      flake = false;
    };
    # The LinkedIn bridge on Yari (modules/matrix/matrix-linkedin.nix). Not in
    # nixpkgs; modules/matrix/_packages/mautrix-linkedin builds this release tag. Move the
    # tag and the vendorHash there together.
    mautrix-linkedin-src = {
      url = "github:mautrix/linkedin/v0.2611.0";
      flake = false;
    };
    # The Instagram bridge on Yari (modules/matrix/matrix-instagram.nix). nixpkgs has
    # 26.09; modules/matrix/_packages/mautrix-instagram builds the Instagram program of this
    # tag. Move the tag and the vendorHash there together.
    mautrix-meta-src = {
      url = "github:mautrix/meta/v0.2612.0";
      flake = false;
    };
    airconnect-src = {
      url = "https://github.com/philippe44/AirConnect/releases/download/1.9.2/AirConnect-1.9.2.zip";
      flake = false;
    };
    impermanence-rakku = {
      url = "github:nix-community/impermanence/4b3e914cdf97a5b536a889e939fb2fd2b043a170";
      flake = false;
    };
    gomod2nix-rakku = {
      url = "github:nix-community/gomod2nix/02e63a239d6eabd595db56852535992c898eba72";
      inputs.nixpkgs.follows = "nixpkgs-rakku";
    };

    # Sunshine tracks its newest release apart from the system pin, so a
    # Sunshine security fix does not wait on a whole-fleet nixpkgs bump.
    # `nix flake update nixpkgs-sunshine` moves it. See modules/desktop/session/sunshine.nix.
    nixpkgs-sunshine = {
      url = "github:NixOS/nixpkgs/nixos-unstable";
      flake = false;
    };

    # The password server and its web vault follow their newest release apart
    # from the system pin: Bitwarden's apps update by themselves, and a new app
    # can need a new server. `nix flake update nixpkgs-vaultwarden` moves only
    # this. See modules/vault/vault.nix and docs/operations/vault.md.
    nixpkgs-vaultwarden = {
      url = "github:NixOS/nixpkgs/nixos-unstable";
      flake = false;
    };

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    import-tree.url = "github:denful/import-tree";

    # The permafrost layer imports only nixos.nix, so none of this flake's own
    # inputs (home-manager, nixpkgs) are needed.
    impermanence = {
      url = "github:nix-community/impermanence";
      flake = false;
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Source-only inputs keep installer modules/tools pinned to this flake.
    nixos-images-src = {
      url = "github:nix-community/nixos-images";
      flake = false;
    };
    nixos-anywhere-src = {
      url = "github:nix-community/nixos-anywhere";
      flake = false;
    };

    hjem = {
      url = "github:feel-co/hjem";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Korri keeps its own nixpkgs. Its product patches packages for exact
    # upstream versions, and its binary cache holds builds from that pin, so
    # a host that runs Korri is built from korri's nixpkgs, not ours.
    korri.url = "github:korri-os/korri";
    # asama runs Korri nested in Denial (Korri ADR 0124), which is not on
    # Korri's main yet: the branch is Korri main plus the nested commits. Only
    # the `korri-guest` layer reads it, so no other Korri host moves with it.
    korri-asama.url = "github:korri-os/korri";
    # rokko (Galaxy Tab S6) moves ahead of asama and daisen: the order in which
    # Wi-Fi and modem stop, and korrid's idle CPU. Point rokko back at
    # korri-asama (modules/hosts/rokko.nix) once that pin has both.
    korri-rokko.url = "github:korri-os/korri";

    # Opensky (modules/desktop/opensky/opensky.nix): voice and text desktop control, an
    # Electron app with no aarch64 release; built from source.
    opensky = {
      url = "github:saadkamal/opensky/4bed6b40cbf648816212bfc828b3fadd8fa1e202";
      flake = false;
    };
    # v0.9.10, for Hyprland hosts. The Denial driver is still on 0.6.3.
    opensky-hyprland = {
      url = "github:saadkamal/opensky/507f4405883fc726b03998ecbee3a0716af8ca1d";
      flake = false;
    };

    # herdr is not in nixpkgs. These are the upstream release binaries, taken
    # as inputs rather than fetchurl so `nix flake update` can move them and
    # flake.lock records what shipped. file+https keeps Nix from trying to
    # unpack a bare executable as an archive.
    #
    # One input per architecture keeps the release asset explicit.
    # modules/desktop/apps/herdr.nix picks between them on the host platform.
    herdr-bin-x86_64 = {
      url = "file+https://github.com/herdrdev/herdr/releases/download/v0.9.0/herdr-linux-x86_64";
      flake = false;
    };

    herdr-bin-aarch64 = {
      url = "file+https://github.com/herdrdev/herdr/releases/download/v0.9.0/herdr-linux-aarch64";
      flake = false;
    };
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = import ./lib/registered-modules.nix { inherit inputs; };
    };
}
