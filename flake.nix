{
  description = "mountainous";

  nixConfig = {
    extra-substituters = "https://github.com/simonwjackson/nix-extras/releases/download/cache/";
    extra-trusted-public-keys = "nix-extras-ci-1:+Vcq7i6dPWOsOZjQwOduCEZOZZJznS/XfOcNUhFmg3Q=";
  };

  inputs = {
    gts9u-mkbootimg = { url = "github:LineageOS/android_system_tools_mkbootimg/lineage-22.2"; flake = false; };
    gts9u-avb = { url = "github:LineageOS/android_external_avb/lineage-22.2"; flake = false; };
    gts9u = { url = "github:agcarbajo/ubuntu-galaxy-tab-s9-ultra/dde87e426428f1b840d46f3729ca765de0e92445"; flake = false; };
    gts9u-base = { url = "github:agcarbajo/ubuntu-galaxy-tab-s9-ultra/5046f92f507d80b13d2e25c53a5d743861ba5a97"; flake = false; };
    gts9u-linux = { url = "github:gregkh/linux/5fce161649b4d779d1b76d9fcd52dc77779774b8"; flake = false; };
    # Keep upstream's nixpkgs: Unzen already built these exact store paths.
    sparkyfitness.url = "github:CodeWithCJ/SparkyFitness/59a812e5d7c091bbb97f18c859ca1e51d82df679";
    # asama, the NX809J: its hardware support (modules/devices/asama/nx809j.nix).
    nixos-nx809j = {
      url = "github:simonwjackson/nixos-nx809j/b5b980d319f0dea1e2c4b59b734873921b3ed4a1";
      inputs.nixpkgs.follows = "korri/nixpkgs";
    };
    # Phonewave through Simon's integration fork: upstream main plus the
    # fork's local/* branches (local/speechd: dictation). Pin an
    # integration/* tag's commit; the branch is rebuilt nightly. Markup,
    # Tasks, Clip and screen-record find it beside denial-apps
    # (modules/devices/asama/_system/denial.nix); speechd is built from it
    # (modules/devices/denial/_session/denial/speech.nix). nixos-nx809j keeps its own pin.
    # integration/2026-12-22-d6dbf7dbb00a (upstream dfbb300).
    nx809j-phonewave = {
      url = "github:recompithecus/phonewave/d6dbf7dbb00a56a9ddac59282563213fda73fab8";
      flake = false;
    };
    # dmail with NetworkManager setting up mobile data (option A of the Data
    # Saver design): recompithecus/phonewave local/dmail-nm-link, which sits
    # on local/dmail-qmi-ipv6, the same source as nixos-nx809j's dmail
    # (denialwm 452024e plus the IPv6 patch). modules/devices/asama/_system/mobile-data.nix.
    nx809j-phonewave-dmail = {
      url = "github:recompithecus/phonewave/009a004bd9d4a66599b2c0da76e41e2fb33420fe";
      flake = false;
    };
    # divergence, the mobile data count per SIM and billing cycle, with
    # the warning and the cut-off at the limit (slices 1 and 2 of the Data
    # Saver design): recompithecus/phonewave local/data-usage,
    # on local/dmail-nm-link, the branch asama's dmail comes from.
    # modules/devices/asama/_system/data-usage.nix.
    nx809j-phonewave-data-usage = {
      url = "github:recompithecus/phonewave/3403cb0bcc7318164258108accd6af98b3472327";
      flake = false;
    };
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
    # (modules/devices/asama/_system/tablet-monitor). Patched there for the Iris encoder.
    moreland = {
      url = "github:adiimanav/moreland/e333374e2fdefc4bade456de8169621e18db76ce";
      flake = false;
    };
    # Denial's signed aarch64 Pacman packages (modules/devices/denial/_session/denial).
    denial-arch-denial = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-0.7.10-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-engine = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-flutter-engine-1%3A0.7.10-1-aarch64.pkg.tar.zst";
      flake = false;
    };
    denial-arch-plugin-manager = {
      url = "file+https://packages.denialwm.org/arch/aarch64/denial-plugin-manager-0.7.10-1-aarch64.pkg.tar.zst";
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
    # denialwm/denial main 15b033b1 (2026-12-20, dev after v0.7.5: the
    # hold menu on home with App info and Remove from home (#452), New apps
    # on home (#472), a full-screen request survives Desktop view (#463),
    # only the home button wakes a dark screen (#464), virtual pointers and
    # keyboards behind automation.protocols (#466), frameless X11 windows
    # that draw their own shape (#467), Denial's file chooser (#471), the
    # wake in the way the phone is held (#473), plugin status-bar marks
    # (#474), home widgets (#459), osk.split and the animation speed) plus
    # the integration fork recompithecus/denial, tag
    # integration/2026-12-22-cb8abdbc007f: local/keyring-after-pin (offer keyring unlock
    # after the first PIN since restart), local/app-long-press-menu (Hide
    # app, Uninstall, Undo in every orientation, the desk launcher's menu,
    # on upstream's hold menu), local/app-menu-stores, local/drawer-search,
    # local/design-language-theme and local/theme-layer (the theme layer;
    # the design language itself is Acceptance, below),
    # local/design-language-surfaces (a phone's notification cards and
    # other shell surfaces read the theme), local/drawer-thumb (the phone
    # drawer as Simon designed it: search by the thumb, a Recent row, the
    # design language's denser grid, hidden apps by search, layout.json
    # keyboardOnOpen and showLabels), local/extra-dim,
    # local/file-chooser-provider (a second FileChooser backend,
    # denial-files: `denial-portal --denial-files` starts the Polkit
    # agent's --denial-files, Denial Files; upstream's denial backend and
    # its --file-chooser stay as upstream ships them; package.nix,
    # portals.nix),
    # local/gamepad-idle (power.gamepadWakesDisplay on upstream's watcher),
    # local/home-holds-placed-only (the fork's layout.json keeps what it
    # placed), local/landscape-strip-halves, local/lock-portrait,
    # local/monitor-only, local/osk-refined-look, local/osk-terminal-keys
    # (the shortcut keys fill the suggestion strip from its left edge to
    # the toggle; the keyboard keeps its height),
    # local/osk-app-size (the keyboard follows App size, apps.scale),
    # local/osk-dictation (the keyboard's mic dictates through the speech
    # provider), local/overlay-own-entrance, local/phone-split-layout,
    # local/phone-split-shell, local/phone-split-strip-halves,
    # local/recents-stats-action, local/recents-load-strip (the design
    # language's recents as Simon decided it: the load as one strip of
    # numbers under the card with a chevron to Tasks, red only past the bad
    # point, card names in the title step, the turned card shrinking so its
    # name clears the status bar; Denial's own theme unchanged),
    # local/rotation-suggestion,
    # local/speech-contract (docs only: the speech D-Bus contract),
    # local/screen-record and local/screenshot-preview,
    # local/auto-private-check (the preview card runs `denial-redact check`
    # on a new screenshot and offers Hide and Undo when it finds private
    # details; denial-redact comes from markup-source, on PATH),
    # local/settings-lock, local/shade-clock-room, local/split-cluster-gap,
    # local/ui-sheet (CI and tests only)
    # and local/x11-window-hints (frameless docks and splashes, ICCCM No
    # Input). local/file-chooser, local/orientation-before-wake,
    # local/phone-fullscreen-survives-desktop, local/status-indicators and
    # local/virtual-pointer are retired for upstream's #471, #473, #463,
    # #474 and #466 (docs/asama.md).
    # 2026-12-22: integration/2026-12-22-aa675dd66c82 (upstream main
    # b6e73218 with #495: mobile split groups, baa10f9a), 29 branches, none
    # left out (local/osk-app-size fe0431b0: App size, and the text
    # selection bar sizes the keyboard as the sheet does; the
    # local/phone-split-* branches are retired for upstream's split groups;
    # local/lock-notes-scroll: the lock's notifications scroll first).
    # 2026-12-24: integration/2026-12-24-07c55e501711, on upstream's release
    # v0.7.10 (ffdf3ffc): 33 branches, none left out. New since the pins
    # before it: local/theme-files and local/theme-files-data-usage (a theme
    # as a file). local/app-long-press-menu is part of local/app-menu-stores.
    # Its settings lock names nutus dce3b15a and gpui f16ae6b5. The photo
    # drawer, the keyring step after PIN unlock and the Mobile data tile,
    # which were asama's alone, are in it, so both inputs name it:
    # the Mobile data tile shows divergence's count ("6.8 GB left", a bar,
    # red at the limit) and a long press opens Settings' data-usage page;
    # Data Saver's tile and mark are built but not shown (Simon,
    # 2026-12-22: not until the per-app block exists).
    # Asama runs ahead with theme packages (share/denial/themes): that tag's
    # branches with local/theme-look and its siblings, 0e0f6f01.
    # 2026-12-24: 4ea88a48 plus local/quick-tile-detail (a4e87309: a plugin's
    # quick tile opens a detail panel on a long press, which can end with
    # More settings, for the Tailscale tile) and local/live-settings-page
    # (fce810db: a plugin's Settings page follows live state), merged on the
    # fork's scratch/asama-quick-tile-detail.
    asama-denial-source = {
      url = "github:recompithecus/denial/81bbf40a094496730a93f5937418a67357139db7";
      flake = false;
    };
    denial-source = {
      url = "github:recompithecus/denial/07c55e5017116a5bd3515e520b718a2f1f6b6cae";
      flake = false;
    };
    # Settings from source (modules/devices/denial/_session/denial/settings.nix): the
    # commits denial-source's settings/SOURCE_LOCK.json names. af8c5d3c is
    # recompithecus/nutus integration af8c5d3c: denial-apps
    # 3e7dd7e (99c7945's file chooser, a screen for each app, Remote
    # control, encryption state) plus local/clip, local/extra-dim,
    # local/file-chooser (upstream's files.rs as it ships; the fork's
    # dialog beside it as Denial Files, --denial-files),
    # local/file-picker-choice (Settings > Apps > File picker: every
    # installed FileChooser backend; the choice goes in
    # ~/.config/xdg-desktop-portal/denial-portals.conf and restarts
    # xdg-desktop-portal), local/gamepad-idle, local/look-theme-layer (the
    # theme takes spec lengths as shell lp at the reference App size, 1.25:
    # denial-look's shell_length),
    # local/markup, local/monitor-only, local/process-data,
    # local/recents-stats-action, local/settings-design-language (Settings
    # reads the theme; denial-look's contributed.rs slot, which Acceptance
    # fills), local/auto-private-check,
    # local/settings-slider-scroll (a scroll that starts on a slider
    # scrolls the page), local/system-plugins and local/task-manager.
    # local/app-info-page and local/droidloom-unit-path are retired for
    # denial-apps 8077188 and 4ceb423. denial-apps needs gpui f81e0d23
    # (Window::system_insets).
    # Now nutus integration/2026-12-23-dce3b15a303e, the commit denial
    # 07c55e50's settings lock names: 26 branches on denial-apps 8ddbc4a
    # (gpui f16ae6b5), none left out. New since af8c5d3c: the gated PIN
    # support in local/ai-settings and local/keyring-prompt,
    # local/data-usage, local/photo-search, local/clip-live-look,
    # local/theme-files and local/theme-files-picture-mark.
    # local/gamepad-idle and local/monitor-only were retired before it.
    denial-apps-source = {
      url = "github:recompithecus/nutus/dce3b15a303e428ac2e86887e8d6dfc8bc4f4e55";
      flake = false;
    };
    # GPUI, the commit that denial-source's settings/SOURCE_LOCK.json names
    # (settings.nix asserts it). No app is built with it as it is: which one
    # each app gets is in modules/devices/denial/_session/denial/gpui.nix.
    gpui-source = {
      url = "github:denialwm/gpui/f16ae6b54b9c06aca3525638fd655cce9a7a957f";
      flake = false;
    };
    # GPUI for Settings, Polkit, Tasks and Calls: gpui-source plus the fixes
    # for a finger and an on-screen keyboard (docs/asama.md, "Copying with a
    # finger"), without the two-finger gestures: branch pin/apps-2026-12-24
    # of the fork. When Denial's lock moves to another GPUI, make the pin
    # again on that commit. checks.asama-denial-gpui keeps it to the files of
    # the fixes, and the next one too.
    gpui-apps-source = {
      url = "github:recompithecus/fenestra/b054047c15d4d5621a5b659cd21ece86aac03ad2";
      flake = false;
    };
    # GPUI for Markup, Clip and photo search: the integration fork
    # recompithecus/fenestra, tag integration/2026-12-24-5e2805e76791, is
    # denialwm/gpui f16ae6b5 (the same as gpui-source) plus the same fixes
    # and local/touch-turn, which holds the commit of local/touch-pinch: two
    # fingers on a touchscreen pan and pinch, and a second finger just after
    # a touch drag began cancels the drag (docs/asama.md). Its status page
    # lists local/touch-pinch as left out for that reason.
    gpui-markup-source = {
      url = "github:recompithecus/fenestra/5e2805e76791eb503f2578f34897d06e7b1b8020";
      flake = false;
    };
    # Tasks alone (modules/devices/denial/_session/denial/tasks.nix): the same nutus tag
    # as denial-apps-source, whose lock fits gpui-source. Tasks reads
    # upstream's windows.get
    # (sleep holds for sound and recording, inactive inhibitors left out).
    tasks-source = {
      url = "github:recompithecus/nutus/dce3b15a303e428ac2e86887e8d6dfc8bc4f4e55";
      flake = false;
    };
    # The Polkit agent and its dialogs alone
    # (modules/devices/denial/_session/denial/polkit.nix): the same nutus tag as
    # denial-apps-source: upstream's `--file-chooser` (files.rs), and with
    # local/file-chooser `--denial-files`, Denial Files, which
    # denial-portal's denial-files backend starts: places, search, filters
    # and choices, Save, tiles and thumbnails, UDisks2 drives; on the phone
    # a drawer, with denial-source's local/overlay-own-entrance. It may run ahead of
    # denial-apps-source, which moves with Settings' lock. Built with
    # gpui-apps-source.
    polkit-source = {
      url = "github:recompithecus/nutus/dce3b15a303e428ac2e86887e8d6dfc8bc4f4e55";
      flake = false;
    };
    # Asama only: naming it gives Settings its AI providers and the agent the
    # keyring prompter (from-inputs.nix). The same nutus tag as
    # denial-apps-source since dce3b15a: the gated PIN support and Data usage
    # with its notifier, once the side branch asama/keyring-pin (4444fd70),
    # are local/ai-settings, local/keyring-prompt and local/data-usage there.
    # Ahead of it with the theme apps (local/theme-look-apps, on dce3b15a):
    # Settings, the Polkit agent and Calls read theme packages.
    # 2026-12-24: 8e772ff plus local/plugin-page-route (a1ec9a5: `settings
    # plugin:<page id>` opens one plugin's page, for the Tailscale panel's
    # More settings), merged on nutus's scratch/asama-plugin-page-route.
    asama-keyring-apps = {
      url = "github:recompithecus/nutus/34ee7bc16ae58b9fe478b0dc48e8567189018710";
      flake = false;
    };
    # Clock and Messages on asama (modules/devices/denial/_session/denial/clock-messages.nix):
    # asama-keyring-apps' commit with local/messages-read-when-seen (a text is
    # read in dmail, and so in Whomever, only when the user sees it) and
    # local/clock-alarm-is-heard (an alarm without sound says so).
    asama-clock-messages-apps = {
      url = "github:recompithecus/nutus/b3f858c43b2ab744c057d4a992c0f514862f3223";
      flake = false;
    };
    # Markup links the AI provider crate. Leave the speech service pin alone.
    markup-phonewave = {
      url = "github:recompithecus/phonewave/0e0bb4930131b5021bad30db84c2a7783ada1f8b";
      flake = false;
    };
    # Photo search, Markup and denial-redact: the same nutus tag as
    # denial-apps-source. Keep the foreground lease and background watcher on
    # one source. Settings and Polkit keep to the GPUI that Denial names.
    markup-source = {
      url = "github:recompithecus/nutus/dce3b15a303e428ac2e86887e8d6dfc8bc4f4e55";
      flake = false;
    };
    # The shell from source (modules/devices/denial/_session/denial/shell.nix): the
    # plugin collection that dart_shell/pubspec.lock pins (a dev dependency),
    # and the Dart SDK the plugin build kit's kit.json names.
    denial-plugins-source = {
      url = "github:denialwm/denial-plugins/4b7adf998852b09b9a91c1cfab48be58debf2e80";
      flake = false;
    };
    # Simon's own Denial plugins (Caffeine, Silent mode, Dark mode, Tailscale),
    # compiled into asama's shell:
    # lib.localPlugins.<name> is the shape shell.nix takes in localPlugins
    # (from-inputs.nix). nixosModules.dark-mode runs Dark mode's schedule
    # service (modules/devices/denial/_session/denial/dark-mode.nix).
    simon-denial-plugins = {
      url = "github:simonwjackson/denial-plugins/82ff7f2ce0df74d3b0467ea5e75d24901ade7611";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Simon's theme, Acceptance (appearance.theme: design-language): the
    # shell's plugin (lib.localPlugins.acceptance) and denial-look's
    # contributed.rs (lib.denialLookThemes), compiled into the shell and the
    # apps (modules/devices/denial/_session/denial/acceptance.nix). The forks keep only
    # the theming capability. The same theme as a package
    # (lib.themePackages.design-language) is what asama's shell, Settings,
    # Polkit agent and Calls take; the compiled one is their fallback.
    # A flake with no inputs.
    acceptance.url = "github:simonwjackson/acceptance/594ba9a30d12564784255a6d5b654c717ddcff4a";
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
