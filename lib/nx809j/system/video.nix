# Hardware video decode for VA-API clients (Firefox, Chromium, mpv, FFmpeg):
# the port's Iris VA-API driver. Without it libva finds no driver for the
# msm render node and browsers decode in software, although the Iris V4L2
# decoder itself works (H.264 and HEVC 1080p bit-exact, 2026-12-01).
#
# Ported from Reixo0/nx809j-mainline 6a674f0: fedora/rpm/iris-vaapi.spec
# and device/rootfs/usr/lib/systemd/system/nx809j-denial.service.d/
# 50-vaapi.conf. The driver needs qcom_iris.decode_order_output=1 and the
# system DMA-BUF heap for the video group; denial-tuning.nix and
# denial-sleep.nix (70-nx809j-dma-heap.rules) already carry both.
{ pkgs, inputs, ... }:
let
  iris-vaapi = pkgs.callPackage ./iris-vaapi/package.nix { src = inputs.nx809j-iris-vaapi; };
in
{
  hardware.graphics.extraPackages = [ iris-vaapi ];
  # 50-vaapi.conf: libva cannot pick a driver for the msm render node.
  environment.sessionVariables.LIBVA_DRIVER_NAME = "vpu";
  environment.systemPackages = [ pkgs.libva-utils ];
}
