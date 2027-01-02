# rokko: GPS

The GNSS engine is in the modem's firmware, which also runs Wi-Fi. It answers as QMI
LOC, QRTR service 16 (seen on the tablet on 2027-01-01: version 2, node 0, port 83).
`modules/devices/tabs6/_lib/tabs6/gnss` talks to it. ModemManager cannot: it drops a
modem without a network port. dmail, asama's service, wants a SIM and mobile data, so
`tabs6-gnss` takes only its five files for QRTR, QMI, LOC, NMEA and orbits, from
asama's pin (`nx809j-phonewave`).

**Not proven on the tablet yet.** All of it is off. In `modules/hosts/rokko.nix`:

| Option | Gives | Asks outside |
| --- | --- | --- |
| `mountainous.tabs6.gnss.enable = true;` | GPS for apps, through GeoClue | Nothing |
| `mountainous.tabs6.gnss.xtra.enable = true;` | Predicted orbits, for a faster first fix | `path1`, `path2` or `path3.xtracloud.net` (Qualcomm), at most once a day and only while an app asks. They see the public IP address and the time, not the position |

The engine gets the time from the tablet's own clock, when that is synchronized. This
asks no server. GeoClue's IP source is another thing, and is on already, from Korri's
module: it asks `api.beacondb.net`, which sees the public IP address. GPS positions do
not go there: that source has no way to submit any, and GeoClue's Wi-Fi source is off.

## First try, by hand

Nothing of it starts by itself. It opens one session, and ends it after the time given,
also when Wi-Fi and SSH go away.

```sh
try=$(nix build --no-link --print-out-paths .#nixosConfigurations.rokko.config.system.build.tabs6GnssTry)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@rokko "$try"
r() { ssh -F /dev/null root@rokko "$try" "$@"; }
```

| Step | Command | Expect |
| --- | --- | --- |
| 1 | `r state` | The remote processors `running`, Wi-Fi `up`, the number of crashes so far |
| 2 | `r look` | `location service: node 0, port ...`, the lock, and `predicted orbits: none`. Starts nothing |
| 3 | `r gps 2`, indoors | `session open`, a line every 10 s, `session closed`, `modem and Wi-Fi: as before`. No satellites is fine here |
| 4 | `r gps 20`, outside | `FIRST FIX`, and the accuracy gets better |
| 5 | `r gps 5` at the same place | A much faster first fix: the engine still has the orbits |

Stop after step 3 when it says `CHANGED`. Restart the tablet then.

- `r stop` ends a session early. `r log` shows it again after a lost connection, and then
  `r after` compares the modem and Wi-Fi with before.
- The position is rounded to about 1 km. `r gps 20 exact` prints all of it. The log is in
  `/run`, for root only; `r forget` removes it, and so does a restart.
- `r gps 20 xtra` fetches the orbits from Qualcomm's servers (see above).

### Where the tablet must lie

Outside, on its back with the screen up, away from walls, with nothing on it. Under a
window is second best, and indoors away from windows is no test. Wi-Fi must reach there
to see the lines; the session itself does not need it.

### How long it takes

Each GPS satellite sends its orbit in 18 of every 30 seconds, so a cold start takes at
least that, and the signal must hold without a gap. Below about 30 dB-Hz that fails
often. What dmail's notes measured, on other phones:

| Phone, place | First fix |
| --- | --- |
| OnePlus 12R, old orbits | 4.7 min, ±535 m |
| OnePlus 12R, fresh XTRA, all else wiped | 191 s, ±10 m |
| OnePlus 12R by a window, when it asked for high accuracy | None final in 8 min |
| asama indoors, with time and XTRA | 18 s, ±6.5 m |

So give it 20 minutes outside before "no fix" means something. `hears N` tells more than
the fix: four or more satellites over 30 dB-Hz and no fix is a fault of ours; `hears 0`
under open sky is the antenna, its amplifier or the firmware's settings.

rmtfs runs read-only here (`-r`), so the modem most likely forgets its orbits at a restart
of the tablet (inferred). Then each first fix after a restart is a cold one.

## As a service

- GeoClue connects to `/run/tabs6-gnss/nmea.sock` while an app asks for an *exact* position,
  and only then a session is open. The time zone and dark mode ask for the city, and do
  not start it.
- With nobody asking there is no session, the engine has its lock again, and the program
  does not wake at all (20 s without one context switch in the test).
- When the modem goes away during a session, GPS stays off until the next start of the
  tablet or `systemctl restart tabs6-gnss`. A session that does not start is tried again
  once a minute.
- The program never closes the socket on GeoClue: GeoClue 2.8.2 then reads it in a loop
  (95 % of a processor in the test). So an update does not restart it, and stopping it by
  hand while an app asks has this effect until the app stops asking.
- The journal says `first fix`, never where.
- GeoClue guesses the accuracy from HDOP, in coarse steps, so apps see a better number
  than the engine's own.
- It sets no operating mode, neither the modem's (DMS) nor the engine's (LOC).

`nix build .#checks.x86_64-linux.tabs6-gnss` runs all this against a stand-in modem. It
proves the program and GeoClue, not the engine or the antenna.
