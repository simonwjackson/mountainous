{
  description = "mountainous";

  nixConfig = {
    extra-substituters = "https://github.com/simonwjackson/nix-extras/releases/download/cache/";
    extra-trusted-public-keys = "nix-extras-ci-1:+Vcq7i6dPWOsOZjQwOduCEZOZZJznS/XfOcNUhFmg3Q=";
  };

  inputs = {
    # Keep upstream's nixpkgs: Unzen already built these exact store paths.
    sparkyfitness.url = "github:CodeWithCJ/SparkyFitness/59a812e5d7c091bbb97f18c859ca1e51d82df679";
    # asama, the NX809J (lib/nx809j/sources.nix): the pins its boot chain
    # was proven on, 2026-11-30.
    # Reixo0/nx809j-mainline: device files, kernel config fragment, uefi/.
    nx809j-port = {
      url = "github:Reixo0/nx809j-mainline/6a674f02bc544e5d988c70c6d348151899d85f1b";
      flake = false;
    };
    # Reixo0/linux branch nx809j: linux-next 20261022 + the port's patches/.
    nx809j-linux = {
      url = "github:Reixo0/linux/8ad4fba4d52e822e997eee1aad66dc51bd5ac7fe";
      flake = false;
    };
    nx809j-canoe = {
      url = "github:1vivy/gbl_root_canoe/ae950bb4fb296e60f12db75d872cd20c796d7f99";
      flake = false;
    };
    nx809j-mu-silicium = {
      url = "github:Reixo0/mu-silicium-nx809j/1379a965ebc223f6dfd953465a3fb81b6fd917f6";
      flake = false;
    };
    nx809j-audioreach = {
      url = "github:infiniti-mainline/audioreach-topology/15fd4b67df44e413e03b10226ca2d7c0c1fed0c2";
      flake = false;
    };
    nx809j-hexagonrpc = {
      url = "github:linux-msm/hexagonrpc/da7a3742ab8d5273a281b70ee11f16fb2cb6a690";
      flake = false;
    };
    # The port builds the Reixo0 fork's unpinned main; lock that branch
    # here to the observed revision so a rebuild uses the same sensor API.
    nx809j-phonewave = {
      url = "github:Reixo0/phonewave/2d774032405b97f9294e21b15882702bd32362cc";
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
    # Qualcomm's FastRPC userspace for the CDSP (lib/nx809j/system/npu.nix),
    # tag v1.0.10.
    nx809j-fastrpc = {
      url = "github:qualcomm/fastrpc/84e3eff90ab902b39ec07eb1b4a87d796b507fcc";
      flake = false;
    };
    nx809j-tqftpserv = {
      url = "github:linux-msm/tqftpserv/b31de6db4f31d09119293203d39636b827f16321";
      flake = false;
    };
    # The Iris VA-API driver at the commit the port packages
    # (fedora/rpm/iris-vaapi.spec).
    nx809j-iris-vaapi = {
      url = "github:CFM880/iris-vaapi/9852479288b088699ae0c0b4c848dbda58bf7391";
      flake = false;
    };
    edk2-pytool-library = {
      url = "file+https://files.pythonhosted.org/packages/py3/e/edk2_pytool_library/edk2_pytool_library-0.23.18-py3-none-any.whl";
      flake = false;
    };
    edk2-pytool-extensions = {
      url = "file+https://files.pythonhosted.org/packages/py3/e/edk2_pytool_extensions/edk2_pytool_extensions-0.31.4-py3-none-any.whl";
      flake = false;
    };
    mu-onecrypto = {
      url = "file+https://github.com/microsoft/mu_crypto_release/releases/download/v1.1.2-OneCrypto/OneCrypto-Accelerated.zip";
      flake = false;
    };
    # Moreland: a Wayland output streamed to an Android tablet over ADB
    # (lib/nx809j/system/tablet-monitor). Patched there for the Iris encoder.
    moreland = {
      url = "github:adiimanav/moreland/e333374e2fdefc4bade456de8169621e18db76ce";
      flake = false;
    };
    # Denial's signed aarch64 Pacman packages (lib/nx809j/system/denial).
    denial-arch-denial = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-0.7.3-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-engine = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-flutter-engine-1%3A0.7.3-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-plugin-manager = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-plugin-manager-0.7.3-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    # The one extension seeded into ungoogled-chromium's profile on first
    # start (modules/ungoogled-chromium.nix). A seed only: the extension
    # updates itself from then on, so this pin never needs to move.
    chromium-web-store-crx = {
      url = "file+https://github.com/NeverDecaf/chromium-web-store/releases/download/v1.5.5.4/Chromium.Web.Store.crx";
      flake = false;
    };
    # The 1Password extension's store CRX, seeded once into asama's
    # ungoogled-chromium (modules/onepassword.nix). The Chrome Web Store
    # serves it at this version-named blob; chromium-web-store updates the
    # extension after the seed, so this pin never needs to move.
    onepassword-extension-crx = {
      url = "file+https://clients2.googleusercontent.com/crx/blobs/AVFY1MMiROnsf3JLtiGvPtRkavsuPrxSnsNvuFhI50KiAiSdxA-cPGgMkRg9yJXZEF5GLrOe2oDpVig2K7BrlOEa5Vbtw6rv5kOdMsobjRn5o1CEoG4o-9Px_rEBeKffPliLAMZSmuWPHg6vi-iXs8ogYSjiElyCqwgqlg/AEBLFDKHHHDCDJPIFHHBDIOJPLFJNCOA_8_12_48_25.crx";
      flake = false;
    };
    # Droidloom's aarch64 Pacman packages (lib/nx809j/system/droidloom).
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
    # v0.7.3 (denialwm bff99b71: Android's screen rotation, the status row on
    # one centre line), its GLES rotation fixed for straight-into-scanout
    # outputs (local/rotation-direct-scanout), plus Monitor only (Settings >
    # Monitor > Phone
    # screen; the panel turns off only after the monitor has shown a frame;
    # a monitor that shows none is turned off and tried again twice, 3 s
    # apart),
    # gamepad input that keeps the display awake (only the home button
    # wakes a dark one: Settings > Power > Controller wakes the screen),
    # extra dim on the brightness slider, system settings defaults
    # (/etc/xdg/denial/settings.json), Stay awake while media plays and in
    # full screen (Settings > Power), X11 window-manager hints (no frame for
    # Motif decorations = 0, no focus for the ICCCM No Input model),
    # wlr-virtual-pointer and the split keyboard (two halves in a wide
    # view, a cluster preset between them, a 36 lp key floor, the refined
    # look; Settings > Language and keyboard > Keys between the halves)
    # and the screenshot preview card (Edit and Share open denial-markup,
    # lib/nx809j/system/denial/markup.nix; Delete):
    # the integration fork recompithecus/denial, tag
    # integration/2026-12-16-ce0b97d2d3a4 (local/auto-idle-inhibit,
    # local/extra-dim, local/gamepad-idle, local/monitor-only,
    # local/rotation-direct-scanout, local/screenshot-preview,
    # local/settings-defaults, local/settings-lock, local/split-keyboard,
    # local/virtual-pointer, local/x11-window-hints on denialwm bff99b71,
    # v0.7.3). 0.7.2 brought
    # ScreenSaver inhibits, gesture pill switches and keyboard resize
    # (docs/asama.md).
    denial-source = {
      url = "github:recompithecus/denial/ce0b97d2d3a4885772788d161f46e8fc0eea7c90";
      flake = false;
    };
    # Settings from source (lib/nx809j/system/denial/settings.nix): the
    # commits denial-source's settings/SOURCE_LOCK.json names. 2f1c15f3 is
    # recompithecus/nutus integration/2026-12-16-2f1c15f33276: denial-apps
    # 364d2bf plus local/auto-idle-inhibit, local/droidloom-unit-path,
    # local/extra-dim, local/gamepad-idle, local/markup (Markup,
    # denial-markup, lib/nx809j/system/denial/markup.nix), local/monitor-only,
    # local/settings-defaults and local/split-keyboard. denial-apps 364d2bf
    # needs gpui f81e0d23 (Window::system_insets).
    denial-apps-source = {
      url = "github:recompithecus/nutus/2f1c15f33276caf47ba834cc10c7895810fffad5";
      flake = false;
    };
    gpui-source = {
      url = "github:denialwm/gpui/f81e0d23052e3ed1448949299afc8da5ac9549f0";
      flake = false;
    };
    # The shell from source (lib/nx809j/system/denial/shell.nix): the
    # plugin collection that dart_shell/pubspec.lock pins (a dev dependency),
    # and the Dart SDK the plugin build kit's kit.json names.
    denial-plugins-source = {
      url = "github:denialwm/denial-plugins/4b7adf998852b09b9a91c1cfab48be58debf2e80";
      flake = false;
    };
    denial-dart-sdk = {
      url = "file+https://storage.googleapis.com/dart-archive/channels/stable/release/3.13.4/sdk/dartsdk-linux-arm64-release.zip";
      flake = false;
    };
    denial.url = "github:denialwm/denial/01b588ec50831bce9e57aed623901f49846ec791";

    # Release packaging and its locked npm closure; ARM uses our runtime below.
    nix-openclaw = {
      url = "github:openclaw/nix-openclaw/412fc9f978072eac48c4dfe8cc77181e077696a6";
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
      url = "https://nodejs.org/dist/v24.22.1/node-v24.22.1-linux-arm64.tar.xz";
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

    # Groceries has no published remote. Follow its canonical Git source on Zao.
    pyxis.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/github/simonwjackson/pyxis?ref=service-apps-unzen";
    ossicle.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/ossicle?ref=service-apps-unzen";
    youtube.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/youtube?ref=service-apps-unzen";
    groceries.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/groceries?ref=main";
    knowledge.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/knowledge?ref=service-app-version";
    meetings.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/meetings?ref=service-app-rakku";
    storia.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/no-evil?ref=service-app-rakku";
    synth.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/synth?ref=service-app-rakku";
    pace-service.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/pace-service?ref=main&rev=46fad12be5a140c678a3a49f1e9658139ec921dc";
    pace.url = "git+ssh://simonwjackson@zao.hummingbird-lake.ts.net/home/simonwjackson/code/sandbox/pace?ref=service-app-rakku";

    pi.url = "github:lukasl-dev/pi.nix";
    # Pi extensions, each loaded with -e by the pi wrapper (modules/pi.nix).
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

    # Bootvine, the boot and shutdown screen (modules/boot-screen.nix): a live
    # tree of systemd jobs on the console. Only its NixOS module is used;
    # each host builds the package from its own nixpkgs.
    bootvine = {
      url = "git+https://codeberg.org/wvhulle/bootvine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Vela, the car dashboard (modules/vela.nix).
    vela = {
      url = "github:simonwjackson/vela";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # OSM Scout Server's support for Valhalla 3.6 and 3.8 (modules/maps.nix).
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

    # gomod2nix-rakku and tests/fleet-sync-external.nix use this pin.
    nixpkgs-rakku.url = "github:NixOS/nixpkgs/1306659b587dc277866c7b69eb97e5f07864d8c4";
    # Z-Wave JS server for Home Assistant (modules/home-automation.nix). It must
    # support the API schema that the pinned Home Assistant image asks for, so
    # it moves with the image, not with nixpkgs.
    zwave-js-server-src = {
      url = "github:zwave-js/zwave-js-server/3.12.0";
      flake = false;
    };
    # Read-only MCP server for the Beszel hub. Bun app; see modules/beszel-mcp.nix.
    beszel-mcp = {
      url = "github:maxbth/beszel-mcp/v1.0.0";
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
    # `nix flake update nixpkgs-sunshine` moves it. See modules/sunshine.nix.
    nixpkgs-sunshine = {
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

    # Opensky (modules/opensky.nix): voice and text desktop control, an
    # Electron app with no aarch64 release; built from source.
    opensky = {
      url = "github:saadkamal/opensky/4bed6b40cbf648816212bfc828b3fadd8fa1e202";
      flake = false;
    };

    # herdr is not in nixpkgs. These are the upstream release binaries, taken
    # as inputs rather than fetchurl so `nix flake update` can move them and
    # flake.lock records what shipped. file+https keeps Nix from trying to
    # unpack a bare executable as an archive.
    #
    # One input per architecture, each named after the asset it holds. A single
    # One input per architecture keeps the release asset explicit.
    # modules/herdr.nix picks between them on the host platform.
    herdr-bin-x86_64 = {
      url = "file+https://github.com/herdrdev/herdr/releases/download/v0.9.0/herdr-linux-x86_64";
      flake = false;
    };

    herdr-bin-aarch64 = {
      url = "file+https://github.com/herdrdev/herdr/releases/download/v0.9.0/herdr-linux-aarch64";
      flake = false;
    };
  };

  outputs = inputs: inputs.flake-parts.lib.mkFlake { inherit inputs; } (inputs.import-tree ./modules);
}
