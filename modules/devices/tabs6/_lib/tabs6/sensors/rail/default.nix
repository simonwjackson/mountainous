# The trial module for the kernel that rokko runs: that kernel's own recipe, stopped
# after its headers. It compiles no kernel.
{ kernel }:
kernel.overrideAttrs (old: {
  pname = "tabs6-sensor-rail";
  outputs = [ "out" ];
  buildPhase = builtins.replaceStrings
    [ "kmake Image qcom/sm8150-samsung-gts6lwifi.dtb modules" ]
    [ ''
      kmake modules_prepare
      cp -r ${./.} "$NIX_BUILD_TOP/rail"
      chmod -R u+w "$NIX_BUILD_TOP/rail"
      # No Module.symvers without a whole build: the symbols are looked up at load.
      kmake M="$NIX_BUILD_TOP/rail" KBUILD_MODPOST_WARN=1 modules
      mkdir -p $out
      cp "$NIX_BUILD_TOP/rail/tabs6_sensor_rail.ko" $out/
      modinfo $out/tabs6_sensor_rail.ko
      exit 0
    '' ]
    old.buildPhase;
})
