{ lib, ... }:
{
  options.mountainous.nx809j.tabletMonitor.virtualOutput = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.strMatching "[1-9][0-9]{0,3}x[1-9][0-9]{0,3}(@[1-9][0-9]{0,2})?"
    );
    default = null;
    example = "2960x1848@120";
    description = ''
      Enable Denial's static HEADLESS-1 output and bind Moreland's touchscreen
      and pen to it. Null uses the unmodified release compositor.
    '';
  };
}
