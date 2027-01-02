# rokko: ten cold starts

Some first starts after a power-off die (2026-12-19, 2026-12-31, 2027-01-01).
`modules/devices/tabs6/_lib/tabs6/start-trace/` leaves a trace of each start.
This page is the plan to catch the next death. It was written off the tablet;
nothing in it has run there yet.

## What Simon does

1. Unplug the tablet. A cable switches it on and changes the PMIC's reasons.
2. Put it down and leave it until the agent says it is done.
3. Only when the agent asks: say whether the screen is black or shows something,
   then press the power key for a moment. Do not plug it in first.

That works if the tablet can switch itself on by its clock alarm. Step 1 below
tests it. If it cannot, Simon presses the power key once for each of ten starts.

## What the agent does

Battery above 50 %, Simon is not using the tablet, `device:rokko` is claimed
(the claim was `device:tabs6` before), and the system with the trace runs and is
accepted (`tabs6-esp status`).

1. One try of the alarm. It must come back by itself, and the new line of
   `starts.tsv` should have `04` (RTC alarm) as its first PON byte:

   ```sh
   ssh -F /dev/null root@rokko 'rtcwake -m no -s 150 && systemctl poweroff'
   ```

   Not back after 5 minutes: ask Simon for the power key, and go on by hand.
2. Ten times: wait for ssh, wait 45 s more so that the trace ends, note the real
   time, run the same command. It is off for about two minutes each time.
3. A start that does not answer after 5 minutes: wait 7 minutes more, because a
   hung start restarts itself at 120 s, twice. Then ask Simon what he sees.
4. Copy the result before anything else:

   ```sh
   ssh -F /dev/null root@rokko 'tabs6-start-trace list; cat /var/lib/tabs6-start-trace/starts.tsv'
   scp -F /dev/null root@rokko:/var/lib/tabs6-start-trace/ring .
   ```

The ring keeps 16 starts: copy it before the 16th start after a death.

## How to read it

| In `starts.tsv` or the list | It means |
| --- | --- |
| `starting`, and the trace stops | the start died there; its last lines are in `show` |
| `forced` | it hung; `stuck:` and `job:` lines say on what |
| `left` | no restart: two did not help, or a `no restart:` line says why |
| `cut` | it was switched off in an orderly way before the login was ready |
| no slot, and `not_traced_s` much larger than the time off | perhaps a start that died before its first unit; compare with the noted real times |
| `ps_hold_85a_85b` begins with `04` | a watchdog reset would switch the tablet off |
| the same with `01` | a watchdog reset would restart it |

Stop at the first death: one trace says more than the rest of the ten. No death
in ten does not clear it: a fault in one start of four still passes ten starts
about one time in eighteen. Starts by alarm may also differ from starts by key.

## Costs, and the way back

A normal start writes about 0.2 MB (measured in a VM), the first one 8 MB more.
No unit waits for it. A start that is not ready after 120 s is restarted, also when
it would still have come; five good ones were ready after 14 to 19 s. It is left
alone while Denial or a repair shell runs, and when the count of restarts cannot be
written. With less than 64 MB free there is no first file, so no trace.

To stop the trace and its restarts until the next power-off:
`systemctl stop tabs6-start-trace`. To remove it, install the system from before
it again. `tabs6-esp rollback` is not that: it goes back to Korri 7.3.4.
