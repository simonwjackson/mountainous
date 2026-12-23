# Clip (GPUI, Rust), the screen recording editor of nutus's local/clip:
# `denial-clip`. Denial's preview card (denial's local/screen-record) runs
# it from deniald's PATH for Edit and Share after a recording; the launcher
# lists it for video/mp4. The package is the one the branch carries,
# apps/clip/package.nix, so it moves with denial-apps-source; this file
# only names asama's sources and its ffmpeg. gpuiSource is Markup's GPUI
# (gpui-markup-source: two-finger pan and pinch), as the branch expects.
#
# ffmpeg is the session's ffmpeg (../../../asama/_system/denial.nix), not nixpkgs'
# ffmpeg-headless that the package defaults to: Clip plays a recording's
# sound through ffmpeg's pulse output, which the headless build lacks.
{
  callPackage,
  ffmpeg,
  denialAppsSource,
  gpuiSource,
  phonewaveSource,
}:
callPackage "${denialAppsSource}/apps/clip/package.nix" {
  inherit denialAppsSource gpuiSource phonewaveSource;
  ffmpeg-headless = ffmpeg;
}
