# Leased tablet output

On NX809J, opt in with:

```nix
mountainous.nx809j.tabletMonitor = {
  enable = true;
  virtualOutput = "2960x1848@120";
};
```

This selects deniald, the shell and Settings built from the denial and nutus
integration forks (0.7.1 base) with patches 0002–0005, in the release
package. Denial opens the release's Flutter engine at runtime. Patch 0001
(the VM's implicit GBM scanout) was dropped at 0.7.1: only the Venus test
guest set `DENIAL_VM_IMPLICIT_SCANOUT`, and the phone imports its scanout
directly. The
option sets the defaults for Moreland's width, height and frame rate. With the
option off, Moreland passes `--attach-output` to mirror the existing panel.

In extended mode, Moreland leases `HEADLESS-1` while setting up and streaming
to the tablet. It sends `outputs.virtual.lease` with `name` and `mode` in a
version-1 JSON request on Denial's existing user-private control socket. Denial
replies after publishing the output. Only one virtual output can exist. The
lease ends at socket EOF, including when the owning process exits or is killed.
The same topology transaction that handles DRM hotplug moves windows off the
removed output. That transaction rebuilds the render pools and can briefly
interrupt the shell on the physical display.

The login sets `DENIAL_INPUT_OUTPUTS` to bind `Moreland Touchscreen` and
`Moreland Pen` (the exact libinput names) to the configured output name. Bindings take precedence over
libinput's output association. An unbound phone touchscreen still uses the
internal panel. Denial applies the same logical-coordinate conversion to touch
and pen.

The new output goes to the right of the physical displays by default. Denial's
`outputs.conf` can set its position, scale and transform by name. Creation is
rejected while the session is locked. A working scene GPU and at least one
physical output are still required. Independent DPMS is not supported.

`DENIAL_VIRTUAL_OUTPUT` still works for standalone static use. The Nix option
no longer exports it. A static output occupies the one virtual slot, so use
Moreland's `--attach-output` if you intend to capture that static output.

The leased output defaults to `mountainous.nx809j.tabletMonitor.scale = 1.5`,
which Moreland sends using `--scale`. Denial rounds to the nearest 1/120. A
saved `scale=HEADLESS-1,...` in `outputs.conf` takes precedence. In Settings →
Display, select `Virtual display (HEADLESS-1)` while the stream is live to change
scale, position or rotation. Apply and keep the changes to save them by name
for the next stream. The mode comes from Moreland's lease; the virtual display
cannot be disabled or put into DPMS from Settings.

Settings reads only the global output capabilities, so it still offers mode
and enable/DPMS for the virtual display; Denial rejects those with
`unsupported`. A Settings change that reads per-output capabilities
(`apps/settings` in denial-apps, about 30 lines) is not in nutus yet.
