# DRV, an app built with a GPUI checkout beside it, with a Wayland loop that ends when
# the compositor ends the connection over a protocol error. Without it such an app stays
# for ever and takes a whole core: calloop-wayland-source 0.4.1 drops that error
# (daisen, 2026-12-24). As acceptance.nix's apps: after unpacking, so the Cargo lock is
# still read from the flake input. The crate was gpui_linux before 2026-12-09.
drv:
drv.overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    found=
    for crate in "$NIX_BUILD_TOP"/*/gpui*/crates/gpui_{platform_linux,linux}; do
      [ -d "$crate" ] || continue
      chmod -R u+w "$crate"
      sed "s,gpui_platform_linux,''${crate##*/},g" ${./patches/gpui-connection-end.patch} |
        patch -d "$crate/../.." -p1
      found=1
    done
    [ -n "$found" ] || { echo "no GPUI beside this app" >&2; exit 1; }
  '';
})
