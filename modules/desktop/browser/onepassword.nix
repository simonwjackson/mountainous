# The `onepassword` layer: the 1Password desktop app, its CLI, and its
# extension in ungoogled-chromium, connected to the app (asama, 2026-12-14;
# Simon: "1password installed with chrome"). docs/asama.md "1Password" has
# the how and why. Simon signs in himself; nothing here holds an account.
#
#   - nixpkgs' programs._1password-gui (aarch64-linux and x86_64-linux) and
#     programs._1password (the `op` CLI). Both are unfree; only these two are
#     allowed. The GUI's polkit policy names simon, so system authentication
#     can unlock it.
#   - The extension (ID aeblfdkhhhdcdjpifhhbdiojplfjncoa) is seeded once from
#     a pinned store CRX, the same way modules/desktop/browser/ungoogled-chromium.nix seeds
#     chromium-web-store. ExtensionInstallForcelist cannot work here:
#     ungoogled's disable-webstore-urls.patch removes every update check
#     (ExtensionDownloader::DoStartAllPending), and a forcelist install is
#     an update check.
#   - Browser integration: 1Password-BrowserSupport trusts a browser only by
#     its binary name, from a built-in list or /etc/1password/custom_allowed_browsers
#     (root-owned, not writable by others). ungoogled-chromium's binary is
#     `chromium`. The native messaging manifest goes to Chromium's system
#     directory, /etc/chromium/native-messaging-hosts, and names the setgid
#     wrapper that programs._1password-gui makes.
{ inputs, self, ... }:
let
  extension = {
    id = "aeblfdkhhhdcdjpifhhbdiojplfjncoa";
    version = "8.12.48.25";
  };

  # The extension IDs that 1Password-BrowserSupport 8.12.34 accepts (the
  # chrome-extension:// origins in the binary): the stable store extension
  # (aeblfdkhhhdcdjpifhhbdiojplfjncoa), its beta, the Edge store build and
  # the older 1Password extensions. Same list as the manifest the app writes.
  allowedOrigins = map (id: "chrome-extension://${id}/") [
    "hjlinigoblmkhjejkmbegnoaljkphmgo"
    "bkpbhnjcbehoklfkljkkbbmipaphipgl"
    "gejiddohjgogedgjnonbofjigllpkmbf"
    "khgocmkkpikpnmmkgmdnfckapcdkgfaf"
    "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    "dppgmdbiimibapkepcbdbmkaabgiofem"
  ];

  # ungoogled-chromium runs as .../libexec/chromium/chromium.
  allowedBrowsers = [ "chromium" ];
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      host =
        builtins.fromJSON
          c.environment.etc."chromium/native-messaging-hosts/com.1password.1password.json".text;
      seed = builtins.fromJSON (builtins.unsafeDiscardStringContext c.mountainous.onepassword.seedJson);
      browsers = c.environment.etc."1password/custom_allowed_browsers";
    in
    {
      checks.onepassword =
        assert lib.assertMsg c.programs._1password-gui.enable "asama: 1Password is off";
        assert lib.assertMsg (
          c.programs._1password-gui.polkitPolicyOwners == [ "simon" ]
        ) "asama: 1Password's polkit owners are not [ simon ]";
        assert lib.assertMsg (
          host.path == "${c.security.wrapperDir}/1Password-BrowserSupport"
        ) "asama: the native messaging host does not name the setgid wrapper";
        assert lib.assertMsg (lib.elem "chrome-extension://${extension.id}/" host.allowed_origins)
          "asama: the native messaging host does not allow the extension";
        assert lib.assertMsg (lib.elem "1Password-BrowserSupport" (
          lib.attrNames c.security.wrappers
        )) "asama: no 1Password-BrowserSupport wrapper";
        assert lib.assertMsg (
          browsers.mode == "0755" && browsers.user == "root"
        ) "asama: custom_allowed_browsers must be a root-owned copy";
        assert lib.assertMsg (lib.hasInfix "\nchromium\n" "\n${browsers.text}")
          "asama: chromium is not an allowed browser";
        # The browser must still run as `chromium`, the name allowed above.
        assert lib.assertMsg
          (lib.hasInfix "libexec/chromium/chromium" c.mountainous.ungoogledChromium.package.buildCommand)
          "asama: the browser binary is no longer named chromium";
        assert lib.assertMsg (lib.elem "/share/chromium" c.environment.pathsToLink)
          "asama: the seed is not linked";
        assert lib.assertMsg (
          seed.external_version == extension.version
          && lib.hasSuffix "-1password-extension-${extension.version}.crx" seed.external_crx
        ) "asama: the seed descriptor does not name the pinned CRX";
        pkgs.runCommand "onepassword"
          {
            nativeBuildInputs = [ pkgs.python3 ];
            CRX = inputs.onepassword-extension-crx;
            EXPECTED_ID = extension.id;
            EXPECTED_VERSION = extension.version;
          }
          ''
            python3 ${./_tests/test_crx_seed.py}
            touch "$out"
          '';
    };

  nixos.modules.onepassword =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      crx = pkgs.runCommand "1password-extension-${extension.version}.crx" { } ''
        cp ${inputs.onepassword-extension-crx} "$out"
      '';
      seedJson = builtins.toJSON {
        external_crx = "${crx}";
        external_version = extension.version;
      };
      seed = pkgs.writeTextDir "share/chromium/extensions/${extension.id}.json" seedJson;
    in
    {
      options.mountainous.onepassword.seedJson = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        internal = true;
        default = seedJson;
        description = "The extension's external descriptor, for checks.onepassword.";
      };

      config = {
        nixpkgs.config.allowUnfreePredicate =
          pkg:
          lib.elem (lib.getName pkg) [
            "1password"
            "1password-cli"
          ];

        programs._1password-gui = {
          enable = true;
          polkitPolicyOwners = [ "simon" ];
        };
        programs._1password.enable = true;

        environment.systemPackages = [ seed ];
        environment.pathsToLink = [ "/share/chromium" ];

        # A copy, not a store symlink: BrowserSupport ignores the file unless
        # root owns it and only root can write it (its log line: "custom
        # browser list file was not writable only by root, ignoring it").
        # 0755 is the mode the NixOS wiki's 1Password page uses.
        environment.etc."1password/custom_allowed_browsers" = {
          text = lib.concatLines allowedBrowsers;
          mode = "0755";
          user = "root";
          group = "root";
        };

        environment.etc."chromium/native-messaging-hosts/com.1password.1password.json".text =
          builtins.toJSON
            {
              name = "com.1password.1password";
              description = "1Password BrowserSupport";
              path = "${config.security.wrapperDir}/1Password-BrowserSupport";
              type = "stdio";
              allowed_origins = allowedOrigins;
            };
      };
    };
}
