# asama heat policy

Status (2026-12-01): sensor support is in the kernel patch stack, pending
on-device verification. Cooling policy is still being designed.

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
3. **Until the policy exists, asama does not build.** Its `max-jobs` is 0; aarch64 work goes to fuji and yari in equal share (one job of four cores each). Measured on 2026-12-01 with the same nixpkgs: asama builds one package 2.2–2.35 times faster than fuji (zstd 18 s vs 40 s, openssl 129 s vs 303 s), and the battery rose 6 °C in the two minutes of the openssl build. aka cannot build aarch64.
4. **The policy caps CPU and GPU clock speeds and drives the fan, keyed on the case temperature, with stock Nubia's steps** (owner, 2026-12-01). CPU: six steps from 43 °C. GPU: four steps from 40 °C. Games get the same steps as any other work, as they did on Android. The fan leans quiet and must not swing between loud and soft in short bursts. Lowering the charge current is investigated before it is chosen; the display refresh rate is not part of the policy.
5. **The policy lives in the kernel devicetree** (owner, 2026-12-01): trips on the case zone with cooling maps to the CPU clusters, the GPU and the fan. It needs no daemon and holds from early boot. Rejected: a userspace service, which can stop, and a split with the fan in userspace.
6. **The fan follows the case temperature, with one backstop: full speed when any CPU core passes 90 °C** (owner, 2026-12-01). The case changes temperature slowly, so the fan changes speed rarely. Today's fan steps on the prime cores and the GPU (every 1.5 °C from 50 to 80 °C) go, because those cores swing by tens of degrees in seconds. The fan level for each case temperature comes from a listening test of the fan's levels.
   Listening test, 2026-12-01, phone on its dock in a room with two desktops compiling (owner's ratings): level 3 (pwm 44, ~4200 RPM) and level 7 (pwm 91, ~8600 RPM) audible only with an ear next to the phone; level 12 (pwm 149, ~14000 RPM) heard only when listening; level 16 (pwm 196, ~18400 RPM) and level 21 (pwm 255, ~24000 RPM) noticeable but fine. Noise is not the limit in that room; frequent changes of speed are. The same day, after a build stopped, the CPU-driven fan went through levels 7, 2, 5, 5, 1 in 90 seconds.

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
