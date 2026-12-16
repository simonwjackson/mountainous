# The boot and shutdown screen of every host (Simon, 2026-12-16).
#
# bootvine is the default: a live tree of systemd jobs on the console, from
# the systemd initrd through stage 2, the shutdown and a resume from
# hibernation. It answers LUKS prompts in place and shows a failed unit with
# its last journal lines. A host without a systemd initrd shows stage 2 only.
#
# A host sets `mountainous.bootScreen.screen = "plymouth"` to keep Plymouth:
# the Platinum theme of modules/desktop-boot.nix, the phone's twin theme or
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
  # kmscon, a greetd login, then the shutdown (tests/boot-screen.nix).
  perSystem =
    { pkgs, ... }:
    {
      checks.boot-screen = pkgs.testers.runNixOSTest (
        import ../tests/boot-screen.nix { inherit bootScreen; }
      );
    };

  # A desktop's GPU driver (i915 on myoko and hiyori) loads in the initrd.
  nixos.modules.desktop-shared =
    { lib, ... }:
    {
      mountainous.bootScreen.kmscon = lib.mkDefault true;
    };
}
