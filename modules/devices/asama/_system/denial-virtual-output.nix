{ lib, ... }:
{
  options.mountainous.nx809j.tabletMonitor.virtualOutput = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.strMatching "[1-9][0-9]{0,3}x[1-9][0-9]{0,3}(@[1-9][0-9]{0,2})?"
    );
    default = null;
    example = "2960x1848@120";
    description = ''
      Give Moreland a leased Denial output while it streams and bind its
      touchscreen and pen to it. This sets the default stream mode.
      Null uses the unmodified release compositor and mirrors the panel.
    '';
  };
}
