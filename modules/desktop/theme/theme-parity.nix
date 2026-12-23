# The tandem rule (docs/plans/desktop-themes.md, "Tandem rule and parity
# ledger") as a check: Platinum and Memphis expose the same Desktop
# contract (every method or flag the shell routes to a Desktop, the omni
# view, web.css, the picker), or the ledger's parity-gaps block lists the
# gap with a reason. It also holds both themes to "no workspace numbers".
# Node only; it reads the QML, the models and the ledger as text.
{
  perSystem =
    { pkgs, ... }:
    {
      checks.theme-parity =
        pkgs.runCommand "theme-parity"
          {
            nativeBuildInputs = [ pkgs.nodejs ];
          }
          ''
            node ${../shell/quickshell}/theme-dev/theme-parity.test.js ${../shell/quickshell} ${../../../docs/plans/desktop-themes.md}
            # No workspace numbers in either theme: the rendered model labels
            # and the shipped sources (docs/plans/desktop-themes.md).
            node ${../shell/quickshell}/theme-dev/no-page-numbers.test.js ${../shell/quickshell}
            touch $out
          '';
    };
}
