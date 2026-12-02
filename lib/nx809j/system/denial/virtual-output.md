# Static tablet output

On NX809J, opt in with:

```nix
mountainous.nx809j.tabletMonitor.virtualOutput = "2960x1848@120";
```

This selects the rebuilt Denial 0.6.12 compositor in the existing release
package. Denial opens the same prebuilt Flutter engine and AOT shell at
runtime; neither the engine nor the plugin manager is rebuilt.

The login script sets `DENIAL_VIRTUAL_OUTPUT=2960x1848@120` and
`DENIAL_INPUT_OUTPUTS='moreland-touchscreen=HEADLESS-1;moreland-pen=HEADLESS-1'`.
Input bindings use exact libinput device and connector names. A binding takes
precedence over libinput's output association and normal fallback. An unbound
phone touchscreen still uses the internal panel. Denial applies the same
logical-coordinate conversion to touch and pen. The output is static; attaching
or disconnecting Moreland does not create or destroy it.

`HEADLESS-1` is laid out to the right of the physical outputs unless its
position is set in Denial's `outputs.conf`. The same file accepts
`scale=HEADLESS-1,2` and `transform=HEADLESS-1,90`, for example. The mode comes
from the environment, not KMS. The renderer still needs a working scene GPU
and at least one physical output at startup. Independent virtual-output DPMS
is not supported. The static output uses the existing secure session routing,
not a separate seat or unlock flow. Disable the Nix option to return to the
upstream release compositor at the next session start.
