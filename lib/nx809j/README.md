# Nubia RedMagic 11 Pro (NX809J): asama's own layer

The phone's hardware support moved to the public flake
[nixos-nx809j](https://github.com/simonwjackson/nixos-nx809j) on
2026-12-16 (flake input `nixos-nx809j`): the kernel and its 25 patches, the
firmware import, Canoe, Mu-Silicium, the ESP and root images, the LUN 0
GPT tool, audio, modem, sensors, cameras, the CDSP (FastRPC), sleep, the USB lifeline. Its
`docs/` explain the boot chain, the install, the firmware and how it
tracks Reixo0/nx809j-mainline. Change device support there, then
`nix flake update nixos-nx809j` here.

What stays here is Simon's: `system/` (Denial, the lifeline's SSH keys,
Tailscale, the T-Mobile profile and 464XLAT, Droidloom, the tablet
monitor, the audio policy, asama's `nx809j-sleep` with Korri's frozen
games). `modules/devices/asama/nx809j.nix` enables `hardware.nx809j` with this phone's
firmware hash and boot-chain files, and keeps the old package names
(`nx809j-kernel`, `nx809j-esp-image`, `checks.x86_64-linux.nx809j-gpt`, ...).

Before the move this directory held the boot chain itself; see git history
before the commit that added `nixos-nx809j` (last at f82bab54).
