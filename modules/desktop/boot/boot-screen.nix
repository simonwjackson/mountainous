# The boot and shutdown screen of every host (Simon, 2026-12-16).
#
# bootvine is the default: a live tree of systemd jobs on the console, from
# the systemd initrd through stage 2, the shutdown and a resume from
# hibernation. It answers LUKS prompts in place and shows a failed unit with
# its last journal lines. A host without a systemd initrd shows stage 2 only.
#
# A host sets `mountainous.bootScreen.screen = "plymouth"` to keep Plymouth:
# the Platinum theme of modules/desktop/boot/desktop-boot.nix, the phone's twin theme or
# Korri's splash. Then bootvine is off and Plymouth is as it was before.
#
# `mountainous.bootScreen.kmscon` draws bootvine in kmscon with a Nerd Font
# (icons, a spinner, powerline segments) instead of the kernel's bitmap font.
# It adds tens of MB to the initramfs. It is on for the desktop layer, whose
# GPU driver loads in the initrd; a server, or a host whose display driver
# replaces simpledrm only in stage 2 (asama), keeps the plain console.
# docs/boot-screen.md has the details.
{ inputs, ... }:
let
  font = "JetBrainsMono Nerd Font Mono";
  bootScreen =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.bootScreen;
      bootvine = cfg.screen == "bootvine";
      systemctl = "${config.systemd.package}/bin/systemctl";
      # bootvine hands the console over only to display-manager.service or at
      # the default target. A compositor that a tty login starts (Denial on
      # asama and tabs6) has neither: its logind session stays inactive while
      # bootvine holds tty12, and deniald gives up after 5 s. Stopping
      # bootvine switches back to the earlier terminal, the login's tty1, so
      # logind activates the session at once. bootvine-shutdown.service is a
      # separate unit, so the shutdown view stays. A tty login exists only in
      # stage 2, after the initrd; a pending password prompt keeps bootvine.
      handOver = pkgs.writeShellScript "boot-screen-hand-over" ''
        ${systemctl} is-active --quiet bootvine.service || exit 0
        for ask in /run/systemd/ask-password/ask.*; do
          [ -e "$ask" ] && exit 0
        done
        ${pkgs.coreutils}/bin/timeout 10 ${systemctl} stop bootvine.service \
          || echo "boot-screen-hand-over: bootvine.service did not stop" >&2
      '';
    in
    {
      imports = [ inputs.bootvine.nixosModules.default ];

      options.mountainous.bootScreen = {
        screen = lib.mkOption {
          type = lib.types.enum [
            "bootvine"
            "plymouth"
          ];
          default = "bootvine";
          description = "What the console shows while the host boots and shuts down.";
        };
        handOverUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            Users whose tty login starts a compositor without a display
            manager. Polkit lets them stop bootvine.service, and their login
            runs `handOverCommand` just before the compositor starts.
          '';
        };
        handOverCommand = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = if bootvine then "${handOver}" else ":";
          description = ''
            Run by a tty login before its compositor starts: ends bootvine's
            boot view so the login's terminal comes to the front. A no-op
            when bootvine is off or the boot has ended.
          '';
        };
        kmscon = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Draw bootvine in kmscon with ${font}, instead of the kernel's
            bitmap console font. Needs a display driver that the initrd
            loads and that stays for the whole boot.
          '';
        };
      };

      config = lib.mkIf bootvine (
        lib.mkMerge [
          {
            services.bootvine = {
              enable = true;
              # Built from the host's own nixpkgs (Korri's pin on asama and
              # tabs6), so the initrd does not carry a second glibc.
              package = pkgs.callPackage "${inputs.bootvine}/nix/package.nix" { };
              kmscon.enable = cfg.kmscon;
            };
            # The hand-over below is a polkit rule; without polkit, systemctl stop fails.
            security.polkit.enable = lib.mkIf (cfg.handOverUsers != [ ]) true;
            security.polkit.extraConfig = lib.mkIf (cfg.handOverUsers != [ ]) ''
              // modules/desktop/boot/boot-screen.nix: a tty login takes the console from bootvine.
              polkit.addRule(function(action, subject) {
                if (action.id == "org.freedesktop.systemd1.manage-units" &&
                    action.lookup("unit") == "bootvine.service" &&
                    action.lookup("verb") == "stop" &&
                    ${builtins.toJSON cfg.handOverUsers}.indexOf(subject.user) >= 0) {
                  return polkit.Result.YES;
                }
              });
            '';
            # Kernel lines from before bootvine starts: errors only.
            boot.consoleLogLevel = lib.mkDefault 3;
            assertions = [
              {
                assertion = !config.boot.plymouth.enable;
                message = ''
                  ${config.networking.hostName}: bootvine and Plymouth both draw the boot.
                  Set mountainous.bootScreen.screen = "plymouth", or turn Plymouth off.
                '';
              }
            ];
          }
          (lib.mkIf cfg.kmscon {
            fonts.packages = [ pkgs.nerd-fonts.jetbrains-mono ];
            services.kmscon.config.font-name = font;
          })
        ]
      );
    };
in
{
  nixos.modules.base = bootScreen;

  # A real QEMU boot of a host like myoko: systemd initrd, bootvine in
  # kmscon, a greetd login, then the shutdown (modules/desktop/boot/_tests/boot-screen.nix).
  perSystem =
    { pkgs, ... }:
    {
      checks.boot-screen = pkgs.testers.runNixOSTest (
        import ./_tests/boot-screen.nix { inherit bootScreen; }
      );
      # A tty1 autologin takes the console before the default target (asama).
      checks.boot-screen-tty-login = pkgs.testers.runNixOSTest (
        import ./_tests/boot-screen-tty-login.nix { inherit bootScreen; }
      );
    };

  # A desktop's GPU driver (i915 on myoko and hiyori) loads in the initrd.
  nixos.modules.desktop-shared =
    { lib, ... }:
    {
      mountainous.bootScreen.kmscon = lib.mkDefault true;
    };
}
