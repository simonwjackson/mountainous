# rokko: screen rotation and light

The accelerometer (LSM6DSO) and the light sensor (VEML3328) belong to the sensor
DSP (SLPI), not to the kernel. `modules/devices/tabs6/_lib/tabs6/sensors` starts
them for Denial. It is off: `mountainous.tabs6.sensors.enable = true;` in
`modules/hosts/rokko.nix` turns it on. Not tried on the tablet yet.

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
| 4 | `r accel`, standing in landscape | Y about **+9.8** |
| 5 | `r accel`, left edge up | X about **-9.8** |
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

## With the option on

| When | What happens |
| --- | --- |
| Each start, after `tabs6-boot-good` has accepted the system | `tabs6-sensors` copies Samsung's files from `vendor` and `persist` to `/run/tabs6-sensors`, gives them to the DSP, waits for a reading, then starts iio-sensor-proxy |
| Denial's screen is on | Denial claims the orientation, and the DSP sends readings |
| Screen off | Denial releases it, and the DSP stops sending. The two programs sleep |
| The light sensor does not answer | Rotation works, without light |
| The DSP crashes | The kernel starts it again. `tabs6-sensors` follows after 15 s, three starts a day in all. Then the sensors stay away until the next restart |
| The tablet dies in the first seconds of the sensors | The next start leaves them out. To try again: `rm /var/lib/tabs6-sensors/started`, then `systemctl start tabs6-sensors` |

Each partition is opened only through a read-only loop device, with `ro,noload`.
The DSP cannot write the copy either.

Denial turns the screen by itself when its rotation lock is off. Its switch for
automatic brightness asks only for `steinerd` and stays hidden here; the setting
is `display.automaticBrightness` in `~/.config/denial/settings.json`.

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-sensors -u iio-sensor-proxy -o cat; timeout 10 monitor-sensor --accel'
```

Do not restart `tabs6-sensors` by hand while the DSP runs, for the reason above.
`nix build .#checks.x86_64-linux.tabs6-sensors` tests the service, with stand-ins
for the DSP and the programs.
