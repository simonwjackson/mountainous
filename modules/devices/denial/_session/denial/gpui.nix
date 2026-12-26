# The GPUI that each of Denial's apps is built with, said here and nowhere
# else: device.nix, clock-messages.nix, asama's denial.nix and
# modules/devices/asama/asama-denial-gpui-check.nix read it.
#
# Denial's settings lock names one GPUI commit, and gpui-source is that
# commit (settings.nix asserts it). The apps build with the same commit plus
# fixes for a finger and an on-screen keyboard, from the fork
# recompithecus/fenestra (docs/asama.md, "Copying with a finger").
# checks.asama-denial-gpui compares the trees: a pin may differ from the
# locked GPUI only in the files listed for it here, so that the lock still
# says which GPUI runs.
inputs:
let
  wayland = "crates/gpui_platform_linux/src/linux/wayland";
in
{
  # What the lock names. No app is built with it as it is.
  locked = inputs.gpui-source;
  # Every app: Settings, the Polkit agent and its dialogs, Tasks, Clock,
  # Phone, Vector5, Markup, Clip and photo search.
  apps = {
    source = inputs.gpui-apps-source;
    differs = [
      # A finger's press counts for a copy and for each request that names a
      # press, a copy needs no focus, and a keyboard may come before its
      # keymap (local/touch-selection, press-serial, late-seat-state).
      "${wayland}/client"
      "${wayland}/client.rs"
      "${wayland}/serial.rs"
      "${wayland}/window.rs"
      "release_notes/fixed/wayland-copy-without-focus.md"
      "release_notes/fixed/wayland-keyboard-before-keymap.md"
      "release_notes/fixed/wayland-window-requests-by-touch.md"
      # Two fingers also turn (local/touch-turn): the pinch event has one more
      # field, which each platform fills. Upstream has the pinch itself.
      "crates/gpui/src/gestures.rs"
      "crates/gpui/src/interactive.rs"
      "crates/gpui/src/window.rs"
      "crates/gpui_platform_linux/src/linux/x11/client.rs"
      "crates/gpui_platform_macos/src/events.rs"
      "crates/gpui_platform_windows/src/window/direct_manipulation.rs"
      # An app hands the renderer a texture of its own (local/external-texture).
      "crates/gpui/src/atlas.rs"
      "crates/gpui_renderer_wgpu/src/external_texture.rs"
      "crates/gpui_renderer_wgpu/src/gpui_renderer_wgpu.rs"
      "crates/gpui_renderer_wgpu/src/wgpu_context.rs"
      "crates/gpui_renderer_wgpu/src/wgpu_renderer.rs"
      # The status page of the fork's integration branch.
      ".github/README.md"
      ".github/assets"
      ".github/icons"
    ];
  };
}
