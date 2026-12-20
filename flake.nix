{
  description = "mountainous";

  nixConfig = {
    extra-substituters = "https://github.com/simonwjackson/nix-extras/releases/download/cache/";
    extra-trusted-public-keys = "nix-extras-ci-1:+Vcq7i6dPWOsOZjQwOduCEZOZZJznS/XfOcNUhFmg3Q=";
  };

  inputs = {
    # Keep upstream's nixpkgs: Unzen already built these exact store paths.
    sparkyfitness.url = "github:CodeWithCJ/SparkyFitness/59a812e5d7c091bbb97f18c859ca1e51d82df679";
    # asama, the NX809J: its hardware support (modules/nx809j.nix).
    nixos-nx809j = {
      url = "github:simonwjackson/nixos-nx809j";
      inputs.nixpkgs.follows = "korri/nixpkgs";
    };
    # Phonewave main, as nixos-nx809j pins it: Markup and Tasks find it
    # beside denial-apps (lib/nx809j/system/denial.nix).
    nx809j-phonewave.follows = "nixos-nx809j/nx809j-phonewave";
    # The Camera app's braun client matches the braun daemon nixos-nx809j
    # runs: the Reixo0 fork, which alone has braun-loopback.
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
    # (lib/nx809j/system/tablet-monitor). Patched there for the Iris encoder.
    moreland = {
      url = "github:adiimanav/moreland/e333374e2fdefc4bade456de8169621e18db76ce";
      flake = false;
    };
    # Denial's signed aarch64 Pacman packages (lib/nx809j/system/denial).
    denial-arch-denial = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-0.7.5-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-engine = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-flutter-engine-1%3A0.7.5-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-plugin-manager = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-plugin-manager-0.7.5-1-aarch64.pkg.tar.zst";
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
    # v0.7.5 (denialwm ea1385fe, 2026-12-18: the split keyboard in wide
    # views (#441), system settings defaults under the user's
    # ($XDG_CONFIG_DIRS/denial/settings.json, #443; the user's file holds
    # only what differs), windows.get and `denialctl windows` (#449), sound
    # holds sleep and full-screen motion holds the screen, with no setting
    # (#446), a display dialog on a long press of the shade's brightness bar
    # (#445), a tty login waits for its VT (#453)),
    # plus Monitor only (Settings > Monitor > Phone
    # screen; the panel turns off only after the monitor has shown a frame;
    # a monitor that shows none is turned off and tried again twice, 3 s
    # apart),
    # only the home button wakes a dark screen on gamepad input
    # (power.gamepadWakesDisplay: Settings > Power > Controller wakes the
    # screen), extra dim on the brightness slider (the bar goes on below
    # the backlight into upstream's software dimming; the display dialog's
    # Extra dim bar shows the same level; lifted when the screen turns on
    # in 1,000 lux or more), X11 window-manager hints (no frame for
    # Motif decorations = 0, no focus for the ICCCM No Input model),
    # wlr-virtual-pointer,
    # the screenshot preview card (Edit and Share open denial-markup,
    # lib/nx809j/system/denial/markup.nix; Delete) and screen recording
    # (Record screen, Power plus Volume Up; needs screen-record and ffmpeg
    # on the session PATH, lib/nx809j/system/denial/screen-record.nix; the
    # card opens denial-clip, lib/nx809j/system/denial/clip.nix) and the
    # long-press app menu on home (shortcuts, App info, Remove from
    # home with Undo, Uninstall for Flatpak, Droidloom and AppImage apps,
    # Open in store or Open website, Remove from folder), a hold in the
    # drawer (Add to home, Hide app) and right-click in the desk launcher;
    # home holds only what the user placed, and new apps go on it only
    # with Add new apps to home (home's editor):
    # the integration fork recompithecus/denial, tag
    # integration/2026-12-20-5008926b3588 (local/app-long-press-menu,
    # local/app-menu-stores (an AppImage in the home goes to the trash
    # with its entry and icons; store pages from Flatpak's remote or
    # appstream handler, Droidloom's market handler, AppImage releases),
    # local/drawer-search (a search field at the top of the phone's app
    # drawer: name, generic name and keywords, through the launcher search
    # the desk launcher shares; launcher sources under the apps; the drawer
    # sits below the status bar, opaque with transparency off),
    # local/extra-dim, local/file-chooser (denial-portal serves the
    # FileChooser portal through the Polkit agent's --file-chooser,
    # polkit-source; lib/nx809j/system/denial/portal.nix),
    # local/gamepad-idle, local/home-holds-placed-only
    # (the drawer and search list every app; layout.json v6 keeps the
    # apps home has seen; Undo and Add to home put an item back where
    # each orientation had it; saves land whole), local/lock-portrait (the
    # opt-in lockScreen.portrait, off by default), local/monitor-only,
    # local/orientation-before-wake (a dark panel claims the orientation
    # sensor and wakes the way the phone is held, without the turn),
    # local/overlay-own-entrance (a dev.denial.* overlay's namespace
    # may say own-entrance, no fade of the shell's, and fills-screen,
    # the whole screen and the taps around its card: the file picker's
    # drawer), local/osk-refined-look (the sheet keyboard's refined look on
    # upstream's split board: two tiers, no outlines, accent only on Shift,
    # balloon popup, the layout's name on the space bar; only letters
    # tick under a swipe, a long press clicks),
    # local/phone-fullscreen-survives-desktop (a window keeps its own
    # full-screen request across the desktop presentation: Korri),
    # local/phone-split-layout and local/phone-split-shell (two apps
    # from Recents share the phone. Desktops keep separate windows),
    # local/recents-stats-action (the recents load panel opens Tasks),
    # local/rotation-suggestion (rotation locked and the phone turned: a
    # round button at the holder's bottom right for 5 s; a tap turns the
    # screen and the lock holds the new way; the app under it gets no
    # touch),
    # local/screen-record, local/screenshot-preview, local/settings-lock
    # (Settings locked to nutus integration/2026-12-20-6e99e39ef35a),
    # local/shade-clock-room (the open shade's clock and date stop before
    # the header buttons and shrink to fit; the shade fills screens under
    # 1220/3 lp),
    # local/theme-layer and local/design-language-theme (the shell's
    # appearance.theme, design-language on asama),
    # local/split-cluster-gap (the split board's number pad and shortcut
    # keys stand a wing gap clear of the letter halves), local/status-indicators,
    # local/virtual-pointer and local/x11-window-hints on denialwm
    # ea1385fe, v0.7.5). local/auto-idle-inhibit, local/settings-defaults,
    # local/split-keyboard and local/window-info are retired for
    # upstream's #446, #443, #441 and #449 (docs/asama.md).
    denial-source = {
      url = "github:recompithecus/denial/5008926b358853898f5794acea178668866bdfe4";
      flake = false;
    };
    # Settings from source (lib/nx809j/system/denial/settings.nix): the
    # commits denial-source's settings/SOURCE_LOCK.json names. 6e99e39e is
    # recompithecus/nutus integration/2026-12-20-6e99e39ef35a: denial-apps
    # 133dc4a (d4481cb, v0.7.5's lock, plus the new logo) plus
    # local/app-info-page (`settings android-app:<package>`,
    # the app menu's App info for an Android app),
    # local/clip (Clip, denial-clip,
    # lib/nx809j/system/denial/clip.nix, built with gpui-markup-source),
    # local/droidloom-unit-path,
    # local/extra-dim, local/gamepad-idle, local/markup (Markup,
    # denial-markup, lib/nx809j/system/denial/markup.nix, built with
    # gpui-markup-source), local/monitor-only,
    # local/process-data (reads 0.7.5's windows.get), local/recents-stats-action
    # (Settings > Display > Recents), local/system-plugins and
    # local/task-manager (Tasks, denial-tasks,
    # lib/nx809j/system/denial/tasks.nix), local/look-theme-layer
    # (denial-look's values are a theme, picked by appearance.theme; every
    # GPUI app reads it) and local/settings-design-language (Settings in
    # the design language: the theme design-language, home at rest without
    # summaries, menus at the row, the accent picker, Display's Schedule
    # row; a dialog's buttons answer it, so Keep keeps a display change).
    # local/auto-idle-inhibit,
    # local/settings-defaults and local/split-keyboard left with 0.7.5.
    # denial-apps 6eb5c86 and later need gpui f81e0d23
    # (Window::system_insets).
    denial-apps-source = {
      url = "github:recompithecus/nutus/6e99e39ef35ad85cab3411961335afacd6a2a851";
      flake = false;
    };
    # GPUI for Settings and Tasks: the revision
    # denial-source's settings/SOURCE_LOCK.json names (settings.nix asserts
    # it). Markup does not use it (gpui-markup-source).
    gpui-source = {
      url = "github:denialwm/gpui/f81e0d23052e3ed1448949299afc8da5ac9549f0";
      flake = false;
    };
    # GPUI for Markup and Clip (lib/nx809j/system/denial/markup.nix,
    # clip.nix): the
    # integration fork recompithecus/fenestra, tag
    # integration/2026-12-17-a0868024aa82, is denialwm/gpui f81e0d23 (the
    # same as gpui-source) plus local/touch-pinch: two fingers on a
    # touchscreen pan and pinch, and a second finger just after a touch
    # drag began cancels the drag (docs/asama.md).
    # checks.asama-denial-markup and checks.asama-denial-clip keep it theirs
    # only.
    gpui-markup-source = {
      url = "github:recompithecus/fenestra/a0868024aa826dae12184ad095c70ffcfd2b6a37";
      flake = false;
    };
    # Tasks alone (lib/nx809j/system/denial/tasks.nix): recompithecus/nutus
    # integration/2026-12-19-72b7d0199099 (denial-apps-source's later
    # commits change nothing in Tasks): Tasks reads upstream's windows.get
    # (sleep holds for sound and recording, inactive inhibitors left out).
    tasks-source = {
      url = "github:recompithecus/nutus/72b7d0199099c89573bdc6d64d33a00ba190cae0";
      flake = false;
    };
    # The Polkit agent and its dialogs alone
    # (lib/nx809j/system/denial/polkit.nix): recompithecus/nutus
    # integration/2026-12-20-210f1d8e4923: the nutus branches as they were
    # then with local/file-chooser (`--file-chooser`, Denial's file
    # picker, which denial-portal starts; places, search, filters and
    # choices, Save, tiles and thumbnails, UDisks2 drives; on the phone a
    # drawer, a modal_sheet that rises and is dragged or tapped away, with
    # denial-source's local/overlay-own-entrance; no close glyph). It may run ahead
    # of denial-apps-source, which moves with Settings' lock. Built with
    # gpui-source.
    polkit-source = {
      url = "github:recompithecus/nutus/210f1d8e492318a6b232da03ef2796b8e04effcc";
      flake = false;
    };
    # The shell from source (lib/nx809j/system/denial/shell.nix): the
    # plugin collection that dart_shell/pubspec.lock pins (a dev dependency),
    # and the Dart SDK the plugin build kit's kit.json names.
    denial-plugins-source = {
      url = "github:denialwm/denial-plugins/4b7adf998852b09b9a91c1cfab48be58debf2e80";
      flake = false;
    };
    # Simon's own Denial plugins (Caffeine, Silent mode, Dark mode), compiled
    # into asama's shell:
    # lib.localPlugins.<name> is the shape shell.nix takes in localPlugins
    # (from-inputs.nix). nixosModules.dark-mode runs Dark mode's schedule
    # service (lib/nx809j/system/denial/dark-mode.nix).
    simon-denial-plugins = {
      url = "github:simonwjackson/denial-plugins/b50674606a3acf25c661ee16967f2c68e29f5777";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    denial-dart-sdk = {
      url = "file+https://storage.googleapis.com/dart-archive/channels/stable/release/3.14.3/sdk/dartsdk-linux-arm64-release.zip";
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

    # Wayfare uses its own tested GPUI, wgpu, MapLibre and nixpkgs pins.
    wayfare.url = "git+ssh://git@github.com/simonwjackson/wayfare?ref=main&rev=780ba50effd566ba44497fdf2adf995f62254be8";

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
    # The Google Voice bridge on Yari (modules/matrix-gvoice.nix). Not in
    # nixpkgs; packages/mautrix-gvoice builds the release tag. Move the tag
    # and the vendorHash there together.
    mautrix-gvoice-src = {
      url = "github:mautrix/gvoice/v0.2612.0";
      flake = false;
    };
    # The Telegram bridge on Yari (modules/matrix-telegram.nix): the Go
    # (bridgev2) rewrite. nixpkgs' mautrix-telegram is the old Python 0.15;
    # packages/mautrix-telegram builds this release tag. Move the tag and the
    # vendorHash there together.
    mautrix-telegram-src = {
      url = "github:mautrix/telegram/v0.2612.0";
      flake = false;
    };
    # The Signal bridge on Yari (modules/matrix-signal.nix). nixpkgs has
    # 26.09 on libsignal 0.102.2; packages/mautrix-signal builds this tag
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
    # The WhatsApp bridge on Yari (modules/matrix-whatsapp.nix). nixpkgs has
    # 26.09; packages/mautrix-whatsapp builds this tag. Move the tag and the
    # vendorHash together.
    mautrix-whatsapp-src = {
      url = "github:mautrix/whatsapp/v0.2612.0";
      flake = false;
    };
    # The Microsoft Teams bridge on Yari (modules/matrix-teams.nix): a
    # community mautrix-go (bridgev2) bridge, not in nixpkgs.
    # packages/mautrix-teams builds this release tag. Move the tag, the
    # version and the vendorHash there together.
    mautrix-teams-src = {
      url = "github:YourSandwich/mautrix-teams/v34.1";
      flake = false;
    };
    # The Discord bridge on Yari (modules/matrix-discord.nix): the legacy
    # (pre-bridgev2) mautrix-go bridge, its latest release. Move the tag and
    # the vendorHash in packages/mautrix-discord together.
    mautrix-discord-src = {
      url = "github:mautrix/discord/v0.7.7";
      flake = false;
    };
    # The LinkedIn bridge on Yari (modules/matrix-linkedin.nix). Not in
    # nixpkgs; packages/mautrix-linkedin builds this release tag. Move the
    # tag and the vendorHash there together.
    mautrix-linkedin-src = {
      url = "github:mautrix/linkedin/v0.2611.0";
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
