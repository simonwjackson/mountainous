# rokko: screen rotation and light

The accelerometer (LSM6DSO) and the light sensor (VEML3328) belong to the sensor
DSP (SLPI), not to the kernel. `modules/devices/tabs6/_lib/tabs6/sensors` starts
them for Denial. All of it is off. In `modules/hosts/rokko.nix`:

| Option | Gives | State |
| --- | --- | --- |
| `mountainous.tabs6.sensors.enable = true;` | Rotation alone. No regulator changes, and nothing asks for light | The accelerometer worked by hand on 2027-01-01. The mount matrix waits for step 4 of the fourth try |
| `mountainous.tabs6.sensors.light.enable = true;` | Light too, and its supplies L13A and L8C always on | Not proven: three tries without L13A found no light sensor |

## First try, without an install

Nothing of it starts by itself, and a restart of the tablet ends it. Copy the
programs (aarch64, built on x86_64; about 2 KB of script and 8 small packages):

```sh
try=$(nix build --no-link --print-out-paths .#nixosConfigurations.rokko.config.system.build.tabs6SensorsTry)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@rokko "$try"
r() { ssh -F /dev/null root@rokko "$try" "$@"; }
```

| Step | Command | Expect |
| --- | --- | --- |
| 1 | `r files` | `copied N configuration files and M registry entries`. A `note:` line is only a hint |
| 2 | `r attach`, wait 10 s, `r state` | `hexagonrpcd: active`, slpi still `running`, no `fatal error`, no `context fault` |
| 3 | `r accel`, flat on the table | Z about 9.8, X and Y near 0 |
| 4 | `r accel`, standing in landscape | See the table of revisions below |
| 5 | `r accel`, left edge up | The same |
| 6 | `r light`, in light, then covered | Which of the two streams gives lux, and that it changes |
| 7 | `r state` | slpi `running`, sound and Wi-Fi still there |

Stop at step 2 when slpi is not `running`. **Attach only once per start of the
tablet.** The DSP has one session, and it keeps it after hexagonrpcd has ended: a
second attach says `No session available`. Restart the tablet to try again.

Steps 4 and 5 decide the mount matrix in `default.nix`. Other numbers there mean
another matrix, not a broken sensor.

Denial cannot turn the screen in this try: it asks iio-sensor-proxy on the system
bus, and the bus lets nobody take that name without the installed policy.

For the cost: cable out, screen off, `r power` before step 2 and again after step
7. The sensors do not run between the commands, so the two should be equal.

## Second try, 2027-01-01: the supply alone is not it

`rail` turned on L8C, the supply that Samsung's kernel gives the DSP. No light
sensor, also not with a registry copy that the DSP may change. But without the
refused writes the log showed what else the DSP asks for:

| The DSP asks for | On Android | Here now |
| --- | --- | --- |
| `/sys/class/sensors/ssc_core/ssc_hw_rev` | `androidboot.revision`, 31 at most. Samsung's bootloader gives it to Samsung's kernel; ours does not see it | Served. `files.py` finds the number in Android's own registry in `persist` |
| `/sys/class/sensors/ssc_core/ssc_mode` | Not there: `SUPPORT_SSC_MODE` is off in Samsung's gts6lwifi kernel | Not served |
| `oemconfig.so` | Unknown | `files oemconfig` looks in `vendor` and `dsp`, and serves it if it is there |

**The revision picks the axes of the accelerometer.** Without it the DSP most
likely took revision 0: it changed just the two entries that differ for that one.

| Revision | File | Sensor x, y, z goes to | Standing in landscape | Left edge up |
| --- | --- | --- | --- | --- |
| 0 | `msmnile_lsm6dso_0` | -y, +x, -z: a mirror | Y +9.8 | X +9.8 |
| 1 to 3 | `msmnile_lsm6dso_1` | -y, -x, -z | Y +9.8 | X -9.8 |
| 4 to 31 | `msmnile_lsm6dso_4` | -x, +y, -z | **X +9.8** | **Y +9.8** |

The last row is what [SputnikRocket's AOSP for the SM-T860](https://github.com/SputnikRocket/AOSP-android_device_samsung_gts6lwifi)
found by turning the tablet; the others follow from the files. The mount matrix in
`default.nix` is for the last row.

## Third try, 2027-01-01: the revision is right, still no light

With revision 6 the flat readings changed from X 0.165, Y 0.249 to X 0.247, Y 0.172:
X and Y changed places, as from row 0 to row 4. None of 79 names was a light sensor.

**The supply was most likely the wrong one.** The VEML3328 needs 2.6 to 3.6 V
(datasheet), and L8C has 1.8 V. Samsung's overlay for this tablet keeps another one
always on without naming its user: PM8150 L13, 2.8 V. Ours defines it, nothing uses
it. SputnikRocket's kernel keeps L13 on and leaves L8C alone, and lists the light
sensor. The DSP itself asks for `sensor_vddio` and `sensor_vdd`; on a OnePlus with
the same chip these are L8C and L7C.

## Fourth try: L13A, and the two poses

Before another kernel is installed: `rail` loads only into the one it was built for.
Start with a tablet that was restarted after the last attach. `try` and `r` as above,
with the new program.

| Step | Command | Read |
| --- | --- | --- |
| 1 | `r rail` | `ldo13 on, 2704000 uV` and `ldo8 on, 1800000 uV`. That is what Linux asked for, not a measurement |
| 2 | `r files`, `r attach`, wait 20 s, `r types` | The line `light:` |
| 3 | `r watch ambient_light`, in light, then covered | The numbers fall |
| 4 | `r accel` standing in landscape, then left edge up | X about +9.8, then Y about +9.8 |
| 5 | `r state` | slpi `running` |

Only when there is no light: restart the tablet, then `r rail`, `r files oemconfig
writable`, `r attach`, wait 30 s, `r types`, `r changes`, `r state`.

## With the option on

| When | What happens |
| --- | --- |
| Each start, after `tabs6-boot-good` has accepted the system | `tabs6-sensors` copies Samsung's files from `vendor` and `persist` to `/run/tabs6-sensors`, gives them to the DSP, waits for a reading, then starts iio-sensor-proxy |
| Denial's screen is on | Denial claims the orientation, and the DSP sends readings |
| Screen off | Denial releases it, and the DSP stops sending. The two programs sleep |
| `light.enable` is on, and the light sensor does not answer | Rotation works, without light |
| The DSP crashes | The kernel starts it again. `tabs6-sensors` follows after 15 s, three starts a day in all. Then the sensors stay away until the next restart |
| The tablet dies in the first seconds of the sensors | The next start leaves them out. To try again: `rm /var/lib/tabs6-sensors/started`, then `systemctl start tabs6-sensors` |

Each partition is opened only through a read-only loop device, with `ro,noload`.
The DSP cannot write the copy either. The journal says which board revision it got.

Denial turns the screen by itself when its rotation lock is off. Its switch for
automatic brightness asks only for `steinerd` and stays hidden here, so
`sensors.light.enable` also makes `display.automaticBrightness` the default. To turn
it off: `"display": { "automaticBrightness": false }` in `~/.config/denial/settings.json`,
which wins over the default.

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-sensors -u iio-sensor-proxy -o cat; timeout 10 monitor-sensor --accel'
```

Do not restart `tabs6-sensors` by hand while the DSP runs, for the reason above.
`nix build .#checks.x86_64-linux.tabs6-sensors` tests the service, with stand-ins
for the DSP and the programs.
