# Tells Simon when Forgerie's server keeps falling (layer forgerie-falls, on fuji).
#
# It answers in between, so the alarm on aka, which asks once a minute, can miss it (forgerie-alarm.nix). systemd here counts each fall.
# Three in 30 min fail the unit. Not when all came within 5 min: that is a start of the machine before Tailscale has its address, or a new
# version that forgerie-update takes back.
#
# It says so itself, as the vault's backup does: Beszel tells only the first failed unit of a host. One message, again after a day when it
# goes on, and a new one after an hour without falls. When the count itself fails, that is a message of its own.
{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks.forgerie-falls = pkgs.runCommand "forgerie-falls" { } ''
        bash ${./_tests/falls.sh} ${./_lib/falls-failed.sh} && touch $out
      '';
    };

  nixos.modules.forgerie-falls =
    { pkgs, ... }:
    {
      imports = [ ./_lib/falls.nix ];
      mountainous.forgerieFalls.notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
    };
}
