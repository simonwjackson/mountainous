# Tablet monitor (Moreland, Iris HEVC)

`../tablet-monitor.nix` streams a Denial output to Simon's Galaxy Tab S11
Ultra (SM-X930) over USB, and returns the tablet's touch and S Pen. Every
step that touches a picture runs in hardware:

```
Denial output --ext-image-copy-capture, LINEAR XR24 DMA-BUF--> Adreno 840
GLES shader (RGB -> BT.709 NV12, into a V4L2 buffer exported with EXPBUF)
--> Iris HEVC encoder (/dev/video1, VPU4x) --> ADB over USB
--> tablet MediaCodec HEVC decoder
```

The CPU does not map, copy or convert a frame. The wrapper sets
`MORELAND_ENCODER=iris` and gives GStreamer no plugins, so the x264/x265
paths that the patches keep for other hosts cannot load.

## Sources

- Moreland: flake input `moreland` (github adiimanav/moreland e333374), plus
  `patches/` from the nx809j-denial-vm spikes (2026-11-26/27), in the order
  that `package.nix` applies them.
- Kernel: `../../kernel/patches/0015` and `0016`, Neil Armstrong's Iris gen2
  encoder series (linux-media, v2, 2026-11-25). Without 0015 the VPU4x
  encoder never sets `V4L2_BUF_FLAG_KEYFRAME`, and Moreland stops with
  "first packet is not a keyframe".

## Use

1. On the tablet: turn on USB debugging; the Moreland app must be installed.
2. Plug the tablet into the dock, or straight into the phone. Straight in,
   the tablet takes the USB host role; run `nx809j-usb-host` (it uses sudo)
   to take it back.
3. The first time, allow simon's ADB key on the tablet ("Always allow").

udev starts `moreland.service` when a Samsung USB device with an ADB
interface appears, and the unit stops on unplug. Logs: `journalctl -u
moreland`. On the tablet: `adb logcat -s Moreland`.

By default it mirrors DSI-1. `mountainous.nx809j.tabletMonitor.virtualOutput`
(`../denial-virtual-output.nix`) switches to Denial's extended output
HEADLESS-1, with Moreland's touchscreen and pen bound to it. Moreland leases
the output for the stream; unplugging the tablet or exiting Moreland removes
it and moves its windows back to a remaining display.

## Measured on asama (2026-12-02)

Iris encoder alone, 2960x1848, 16 frames replayed from memory
(`asama-encbench.sh`): HEVC 629 fps flat out, 3.25 / 3.51 ms per frame
(median / p95) paced at 120 fps; H.264 609 fps, 4.06 / 4.40 ms.

Mirror of DSI-1 (1216x2688) to the tablet over USB 5 Gbit/s, vkcube on the
phone for 40 s, HEVC at 150 Mbit/s requested:

| Measure | Result |
| --- | --- |
| Frames captured / acked | 5685 / 5685 (about 142 fps while vkcube ran; the panel runs at 144 Hz) |
| Encode (capture to coded packet) | 3.99 ms median, 4.18 p95 |
| Send to tablet to ACK | 13.84 ms median, 15.15 p95, 53.07 max |
| Tablet decode | 8.11 ms median, 10.24 p95 |
| Late frames at the tablet | 124 of 5683 (2.2 %) |
| Bitrate | 1.65 Mbit/s (simple content) |
| Moreland CPU | 3.0 % of one core |
| SoC temperature | 48 -> 52 C peak, 49 C after |

The ACK comes when the decoder releases the frame, not at panel scanout.
