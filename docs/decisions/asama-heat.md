# asama heat policy

Status: being designed (2026-12-01). Nothing in this document is built yet.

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
3. **Until the policy exists, asama does not build.** Its `max-jobs` is 0; aarch64 work goes to fuji and yari in equal share (one job of four cores each). Measured on 2026-12-01 with the same nixpkgs: asama builds one package 2.2–2.35 times faster than fuji (zstd 18 s vs 40 s, openssl 129 s vs 303 s), and the battery rose 6 °C in the two minutes of the openssl build. aka cannot build aarch64.
