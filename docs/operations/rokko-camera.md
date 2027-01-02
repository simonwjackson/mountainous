# rokko: the first picture from a camera

Three cameras: rear main S5K3M5, front S5K4HA, rear ultra-wide S5K5E9. The first step is
the ultra-wide. Its kernel part is the branch `local/tabs6-camera`: Andrew Gigena's
CAMSS series v3 for SM8150, and our nodes. **Nothing of it has run on the tablet yet.**

The four modules (`i2c_qcom_cci`, `s5k5e9`, `phy_qcom_mipi_csi2`, `qcom_camss`) are on
the blacklist, so no start of the tablet loads them
(`modules/devices/tabs6/_lib/tabs6/camera`). The script loads them, looks, and unloads
them, in a unit of its own: it goes on when SSH goes away, and ends after 3 minutes.

```sh
try=$(nix build --no-link --print-out-paths .#nixosConfigurations.rokko.config.system.build.tabs6CameraTry)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@rokko "$try"
r() { ssh -F /dev/null root@rokko "$try" "$@"; }
```

## Visit 1: bus and sensor

| Step | Command | Expect |
| --- | --- | --- |
| 1 | `r state` | Processors `running`, Wi-Fi `up`, `cam_vio: disabled`, `cam_uw_avdd: disabled`, no `loaded:` line |
| 2 | `r id` | `CHIP ID READ`, `id passed`, `as before: ...` |

This proves the two supplies, the 19.2 MHz clock, the reset, the bus and the address. It
says nothing about the way of the picture.

| The kernel says | Most likely |
| --- | --- |
| `failed to read chip id: -6` or `-110` | The sensor does not answer: supply, clock, reset or bus pins |
| `chip id mismatch` | Another sensor, or a bad bus |
| `MCLK clock frequency ... is not supported` | The clock is not at 19.2 MHz |

## Visit 2: one frame

| Step | Command | Expect |
| --- | --- | --- |
| 1 | Restart the tablet, uncover the back, `r state` | As in visit 1 |
| 2 | `r frame` | `the frame is there: ... bytes`, `picture: ...`, `frame passed`, `as before` |
| 3 | `scp -F /dev/null root@rokko:/run/tabs6-camera-try/frame.png .` | A picture of 1296 x 972 |
| 4 | `r forget` | The picture and the log are gone from the tablet |

Restart before each new `frame`. On another SM8150 phone (LG G8X) a second load by hand
left the camera's power domain on, and the results misled.

The picture has a grey-world white balance and no focus to set. `FLAT` means that data
comes, but no picture. `NO FRAME` prints what the kernel said. Then the suspects are, in
this order:

1. The PHY's rails. A Qualcomm engineer says that it must also ask for MX and MMCX
   (review of v3, 2026-11-25). v3 does not. MMCX has a vote from the camera clock
   controller already, at the level that Samsung's clock driver wants for the PHY's
   400 MHz (`LOWER`). For MX nothing asks: Samsung wants `LOW_L1` there, because PLL0
   runs at 1200 MHz. No other SM8150 port asks for them at the PHY, and one
   took MX away from the clock controller again, because its front camera then failed.
2. The settle count of the PHY: v3 calculates 21 here, Samsung's table has 14.
3. The link rate: our driver's settings are a Xiaomi phone's, 438.4 MHz. Samsung's are
   448.8 MHz.

## When it goes wrong

- **The script says `CHANGED` or `restart the tablet`:** `systemctl reboot`.
- **SSH is gone:** wait 3 minutes, then `r log` and `r after`.
- **The tablet hangs:** hold power and volume-down until it restarts. The next start loads
  nothing of the camera. `r stage` shows the last step before the hang.
- **It does not start:** volume-down at power-on, then LAST KNOWN GOOD
  (docs/operations/rokko-perpetua.md).

## A cost to look at after the kernel is installed

Buses and power domains wait for the driver of each device in the device tree before they
slow down. With `qcom_camss` on the blacklist that driver does not come. `r state` lists
them as `waits: ...`. Compare the list with the one of the kernel before. New names there
mean more power in use, as long as the nodes are on and the modules are not loaded.
