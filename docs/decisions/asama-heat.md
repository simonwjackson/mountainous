# asama heat policy

Status (2026-12-19): on linux-perpetua the heat policy is the branch
pr/nx809j-case-thermal of the integration fork recompithecus/perpetuum
(denialwm/linux-perpetua#211), checked in the build by nixos-nx809j
pkgs/kernel/perpetua/check-thermal-dtb.sh. Silent mode (decision 9) is
nixos-nx809j's nx809j-fan-mode. The dock heat test is still pending.

## Purpose
Let asama work hard (builds, games, anything) without harm to the battery or to the hand that holds it. The policy reacts to temperature, not to which program runs.

## What is at risk, and what already protects it
Measured and read on 2026-12-01:

- **CPU.** Stock firmware pauses a core at 112 °C, takes it offline at 114 °C and shuts down at 115 °C. asama's kernel throttles at 90 °C, shuts down at 125 °C, and the SoC resets itself at 130 °C. A 38-minute on-phone build reached 106 °C, inside stock limits. Silicon wear at 90–106 °C is small (TI SPRABX4C: 105 °C continuous is a 10-year design point). The CPU is not the problem.
- **Battery.** The charger firmware (SoCCP `charger_cfg`) stops charging above 55 °C and faults at 70 °C. Android shut down at 60 °C; Linux does not. The same build took the battery from 43 °C to 54 °C while it charged at 87 %. Heat at a high charge level is what ages a Li-ion cell fastest. `charge_control_end_threshold` reads 80 but the battery charged past it; the driver does not check that the firmware obeyed.
- **Case.** Stock Android steers by the case thermistor (`skin-msm-therm`, PMH0101 ADC channel 0x144): CPU caps in six steps from 43 °C, GPU caps from 40 °C, charge current in ten steps from 40 °C. Linux cannot read that sensor: its ADC is the Gen4 type, and the Gen4 driver is an unmerged series (Jishnu Prakash, v2, 2026-11-20).

## Decisions
1. **The policy is built on the case temperature, as stock Android's is.** The case sensor comes first; the policy (what to slow, the fan, charging, how far games may go) is designed after Linux reads it. Rejected: a policy on battery and CPU temperature now, because those only roughly track the case, and a build-only guard that freezes `nix-daemon`, because heat comes from any work.
2. **The sensor work is written to mainline standards**, so it could go upstream, and carried as patches until then.
   - asama carries the Gen4 ADC series at v2 now and moves to the merged version when it lands.
   - The patches live in mountainous, as a short asama patch list applied after the port's (`Reixo0/nx809j-mainline`, not Simon's repository). They are offered to the port later.
   - The first step exposes the case (0x144), crystal (`xo-therm`, 0x44) and camera-flash (0x145) thermistors as thermal zones, and gives the PMIC temp-alarm zones real die readings in place of their fixed 37 °C estimate.
   - Before any policy relies on the case reading, it is compared with stock Android: `skin-msm-therm` read in Android and in Linux, both idle and cool, minutes apart.
     Done 2026-12-01, phone idle on a USB cable to zao (RedMagic OS 11.5.9_GB, then the sensor kernel at fdc29de7). Android 15:28-15:29: case 34.3-35.3 °C, xo 34.2-35.1 °C, camera flash 33.3-33.6 °C, battery 33 °C; its thermal service's own `skin` value was 33.2 °C, so Android adds no large offset. Linux 15:31-15:32: case 34.7-35.2 °C, xo 34.5-34.9 °C, camera flash 33.5-33.6 °C, battery 32 °C. The readings agree within 0.5 °C.
3. **asama does not build again since 2026-12-14** (owner: "just don't build on the phone anymore"). Its `max-jobs` is 0; fuji and yari are its builders. From 2026-12-13 to 2026-12-14 it built (`max-jobs = auto`, two cores a job). The dock heat test below has not run yet; the kernel heat policy (decision 5) is what limits the case temperature meanwhile. The original decision: **Until the policy exists, asama does not build.** Its `max-jobs` is 0; aarch64 work goes to fuji and yari in equal share (one job of four cores each). Measured on 2026-12-01 with the same nixpkgs: asama builds one package 2.2–2.35 times faster than fuji (zstd 18 s vs 40 s, openssl 129 s vs 303 s), and the battery rose 6 °C in the two minutes of the openssl build. aka cannot build aarch64.
4. **The policy caps CPU and GPU clock speeds and drives the fan, keyed on the case temperature, with stock Nubia's steps** (owner, 2026-12-01). CPU: six steps from 43 °C. GPU: four steps from 40 °C. Games get the same steps as any other work, as they did on Android. The fan leans quiet and must not swing between loud and soft in short bursts. Lowering the charge current is investigated before it is chosen; the display refresh rate is not part of the policy.
5. **The policy lives in the kernel devicetree** (owner, 2026-12-01): trips on the case zone with cooling maps to the CPU clusters, the GPU and the fan. It needs no daemon and holds from early boot. Rejected: a userspace service, which can stop, and a split with the fan in userspace.
6. **The fan follows the case temperature, with one backstop: full speed when any CPU core passes 90 °C** (owner, 2026-12-01). The case changes temperature slowly, so the fan changes speed rarely. Today's fan steps on the prime cores and the GPU (every 1.5 °C from 50 to 80 °C) go, because those cores swing by tens of degrees in seconds. The fan level for each case temperature comes from a listening test of the fan's levels.
   Listening test, 2026-12-01, phone on its dock in a room with two desktops compiling (owner's ratings): level 3 (pwm 44, ~4200 RPM) and level 7 (pwm 91, ~8600 RPM) audible only with an ear next to the phone; level 12 (pwm 149, ~14000 RPM) heard only when listening; level 16 (pwm 196, ~18400 RPM) and level 21 (pwm 255, ~24000 RPM) noticeable but fine. Noise is not the limit in that room; frequent changes of speed are. The same day, after a build stopped, the CPU-driven fan went through levels 7, 2, 5, 5, 1 in 90 seconds.
7. **Fan curve, by case temperature: 35 °C → level 7, 39 °C → 12, 42 °C → 16, 45 °C → 21**, each with 2 °C hysteresis (owner, 2026-12-01). Rejected: a curve that stays off until 38 °C (the CPU caps would start before the fan is fast) and a two-speed curve (a large jump in sound).
8. **Lowering the charge current is a later, separate phase**, after the CPU, GPU and fan policy is proven on the phone (owner, 2026-12-01). The candidate is Joonhoe Kim's `charge_control_limit` series (v2, 2026-11-12, lore 20261112134927.95-3-26rote@gmail.com), with a cooling device on top that steps through stock row 1 (16, 13, 10, 8, 6, 4, 3, 2, 1.5, 1.0 A) from a case temperature of 40 to 52 °C and never sets a limit below 500 mA: a limit of 0 stops charging, and this firmware does not resume by itself.

## Linux sensor bring-up

The PMK8850 ADC SDAM addresses (`0x9000`, `0x9100`) and IRQ tuples
(`<0 0x90 1 1>`, `<0 0x91 1 1>`) come from stock `dtbo_a-26.dts`.
`vendor_boot_a-07.dts` confirms the PMK8850 and PMH0101 SPMI slave IDs;
the board overlay supplies the ADC and its channels. Do not infer new
SDAM addresses from adjacent devices: the driver writes to those banks.

| Stock zone | Linux zone | Channel | Linux critical trip |
| --- | --- | --- | --- |
| `skin-msm-therm` | `skin-msm-thermal` | `0x144` | 95 °C, 5 °C above the final stock passive trip |
| `xo-therm` | `xo-thermal` | `0x44` | 95 °C, 5 °C above the stock hot trip |
| `cam-flash-therm` | `cam-flash-thermal` | `0x145` | 125 °C, matching the stock passive sentinel |

The `-thermal` suffix is required by the upstream thermal-zone binding.
These trips are shutdown backstops, not cooling policy. The zones have no
cooling maps. The PMH0101 alarm uses die channel `0x103`, as in stock.
PMK8850's channel `0x3` is available over IIO; stock and the port have no
PMK8850 alarm to link. The stock GPIO2 and GPIO3 high-impedance states are
for the QTM and PA thermistors, which this patch stack does not expose.

## Building the policy

Whoever builds the next asama kernel adds this to the asama patch list (`lib/nx809j/kernel/`), as devicetree in the nx809j board file:

- **Case zone (`skin-msm-thermal`, 0x144) trips and cooling maps**, from stock `/vendor/etc/thermal-engine.conf`:
  - CPU, `[SKIN_CPU_MONITOR]`: trips at 43/45/47/49/51/53 °C (clear 42/43/45/47/49/51 °C). Each trip caps cpu0-5 and cpu6-7 at stock's speeds, in kHz: 3187200+3648000, 2496000+2668800, 2227200+2438400, 1996800+2227200, 1670400+1977600, 1440000+1632000. Map each trip to the cpufreq cooling state that equals that frequency's OPP index, minimum and maximum the same, so a trip gives one exact cap.
  - GPU, `[SKIN_GPU_MONITOR]`: trips at 40/42/44/48 °C cap the GPU at 826, 646, 578, 382 MHz, by devfreq cooling state.
  - Fan: active trips at 35/39/42/45 °C set pwm-fan levels 7/12/16/21, with 2 °C hysteresis.
- **Fan backstop**: one trip at 90 °C on each CPU zone sets the fan to level 21.
- **Remove** the fan's current cooling maps on `cpu-1-0-0-thermal` and `gpuss-0-thermal` (active trips every 1.5 °C from 50 to 80 °C).
- Keep the existing 90 °C passive CPU trips and every critical trip.

Built 2026-12-01 as `lib/nx809j/kernel/patches/0012-nx809j-heat-policy.patch`; `check-thermal-dtb.sh` fails the kernel build if a trip or map differs. The GPU clear temperatures (2 °C below each trip) and the 1 s sampling come from the same stock `thermal-engine.conf`.

Check, still pending (decision 3; it matters again only if the phone builds again): a sustained load on the dock (for example a kernel build) holds the case at or below about 48 °C, the fan changes speed no more than every few minutes, and the battery stays below 45 °C. Record the result here.


## On linux-perpetua (2026-12-19)

Perpetua had none of this: its fan followed the prime-core and GPU sensors
from 40 °C in 2 °C steps, so with idle die temperatures of 37-41 °C a short
burst started the fan. The port to Perpetua:

- **Sensors.** Perpetua already has a Gen4 ADC (in `qcom-spmi-adc5-gen3`),
  so the v2 series (patches 0001-0007) is not needed. The thermistors read
  through `generic-adc-thermal`, as Perpetua's iceland does, with stock's
  channels and the same zone names. The PMH0101 alarm's die channel
  (`0x103`) is not ported.
- **A Gen4 overflow.** Codes `0xfffc`-`0xfffe` (an open thermistor) read
  125 °C on Perpetua's Gen4 scaling: pr/vadc-gen4-therm-clamp (#210), the
  same fix as patch 0008.
- **Policy.** Decisions 4-7 as on Mu, with two corrections from the phone's
  own tables: cpu6's 1977600 and 1632000 kHz are cooling states 18 and 21
  (the Mu patch had 17 and 20, one frequency too high), and Perpetua's GPU
  table has 18 OPPs, so 382 MHz is state 12.
- **fan0**, a level-3 trip at 35 °C beside fan1. It changes nothing while
  fan1 is there; Silent mode uses it.
- **The backstop moved to the LLC sensors** (owner, 2026-12-19, amends
  decision 6). On Perpetua one busy thread at boost clock takes a core
  sensor past 100 °C within 3 s, so the core-zone backstop ran the fan at
  full speed for every 3, 5 or 10 s single-thread burst, in Silent mode
  too. Peaks measured on asama: one thread for 10 s, core 103.5 °C, LLC
  77.5 °C, QMX 84.1 °C; eight threads for 60 s, core 105.8 °C, LLC
  91.5 °C, QMX 88.8 °C. The backstop is now one 90 °C trip on each of the
  four `cpullc-*` zones; the cores' own 90 °C passive trips stay.

9. **Silent mode** (owner, 2026-12-19): a mode the user turns on, in which
   the fan stays at level 3 at most and the CPU and GPU throttle earlier. One
   state, owned by `nx809j-fan-mode` (nixos-nx809j `modules/fan-mode.nix`,
   `org.nx809j.FanMode` on the system bus, polkit action
   `org.nx809j.fan-mode.set`, kept in `/var/lib/nx809j-fan-mode`). The
   quick-settings tile and the status-bar mark (simonwjackson/denial-plugins
   `silent_mode`) and the game slider (each move inverts it,
   `hardware.nx809j.slider.action = "silent-mode"`) all change and show that
   state.
   - **Mechanism: the case zone's writable trip temperatures.** Every DT
     trip is writable on this kernel (`thermal_of` sets
     `THERMAL_TRIP_FLAG_RW_TEMP`). Silent mode parks fan1-fan4 1 °C below
     the case zone's critical trip (94 °C), a valid temperature the case
     does not reach, so step_wise clears their levels and fan0's level 3 is
     the most the case asks for; and it moves every case CPU and GPU step 4 °C earlier. It never
     writes the CPU zones' 90 °C passive trips, the LLC zones' fan backstop
     or any critical trip, so the backstop overrides Silent mode. When the service
     stops, the trips return to the kernel's values. Rejected: the
     user_space or bang_bang governor (the kernel would stop governing the
     case zone itself), writing `cur_state` (the governor overwrites it),
     a new kernel knob (not needed), and `THERMAL_TEMP_INVALID` for the
     fan trips (the first version, 2026-12-19: step_wise skips an invalid
     trip, so its cooling instance kept its last target, and Silent mode
     left a fast fan at level 21).
   - **Level 3** because the listening test (decision 6) rated it audible
     only with an ear next to the phone; level 4 was never rated.
   - **4 °C earlier** is an estimate, not a measurement: at level 3 instead
     of up to 21 the case sheds heat slower. The dock heat test should check
     it in Silent mode too.

## The watched build on the dock

`scripts/dock-heat/run.sh <device> <minutes@degrees>[,...] <folder on it> <curve.csv> -- <command>` starts a long build on asama
or daisen and brings the curve of its battery. The device ends the build by itself (`device.sh`, which lists every reason).
Nothing is installed; a restart of the device ends all of it.

- **Two sensors.** The battery's own, and the case (asama, with a limit of its own, `DOCK_CASE`) or the coolest zone of the chip
  (daisen, which has nothing nearer). When the second one is 5 degrees warmer than at the start for 5 minutes and the battery
  has moved by less than one, the battery's sensor is stuck and the build ends. The zones of the power chips always say 37.
- **Stages.** `5@30,15@38,60@45`: a short load with a low limit first. The next stage begins only when the battery's sensor has
  moved by a degree under it.
- **The load cannot leave.** It has no way to a user's systemd, to D-Bus or to Nix's daemon and gets no new rights, and the
  watcher measures that the processors' work is in its group. `load.sh` compiles on the device itself, since a `nix build`
  goes to another machine; it is made ready before (`load.sh prepare`).

In a VM with sensors made of files (`checks.dock-heat-vm`, 2026-12-27) the build was gone within 5 s of a wrong or too hot
reading, 11 s after the network or the asker was gone (limit there 15 s, in life 60), and 15 s after the watcher was frozen.
`load.sh` and the devices themselves are untried. Begin with a cool and charged device.

It needs Simon's word: decision 3 still holds.
