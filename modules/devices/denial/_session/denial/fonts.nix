# The system fonts of a Denial device (asama, the Tab S6).
#
# Noto Sans is the UI font because Denial's native apps ask for it: with
# no fontFamily in the settings (settings-defaults.json has ""),
# denial-look's Look::font_family takes the first installed of Noto Sans,
# Adwaita Sans, Inter, Cantarell, DejaVu Sans (nutus
# libraries/denial-look/src/lib.rs, FALLBACK_FONTS). The "IBM Plex Sans" in
# the Settings binary is GPUI's own alias for Zed's fonts, not a Denial
# choice. The shell's Roboto Flex stays a Flutter asset of the package.
#
# fontconfig's sans-serif and system-ui then match the same face, so GTK
# apps and GPUI apps that ask for the system font (.SystemUIFont) look like
# Settings. JetBrains Mono is the monospace face, as in Denial's wallpaper
# page. DejaVu stays as the last fallback in denial-look's list and as
# Tasks' first monospace choice. Apps load the new fonts at their next
# start; nothing restarts.
{ pkgs, ... }:
{
  fonts = {
    packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      jetbrains-mono
      dejavu_fonts
    ];
    fontconfig.defaultFonts = {
      sansSerif = [ "Noto Sans" ];
      serif = [ "Noto Serif" ];
      monospace = [ "JetBrains Mono" ];
      emoji = [ "Noto Color Emoji" ];
    };
  };
}
