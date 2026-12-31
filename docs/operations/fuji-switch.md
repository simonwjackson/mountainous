# fuji, a switch by hand

Since 2026-12-30 a timer puts new versions of Forgerie in by itself: every five minutes `forgerie-install` looks whether one waits
(`forgerie-install --help`). So a switch by hand says `off` first. The claims alone are not enough: the timer looks at them only right before
its restart, and may build meanwhile.

1. `forgerie-install off "why"`, then `forgerie-install status`: it has to say off.
2. `systemctl is-active forgerie-install forgerie-update`: neither may be active. `off` does not break off a restart that has begun, so wait for
   its end.
3. Build from the newest `main-candidate`. The timer lands its pins there, so an older commit brings an older Forgerie back. Look at the dry run.
   When sshd, the firewall or Tailscale change, Forgerie has to stay the one that runs.
4. When `forgerie-back trial --from RUNNING --to NEW` says long: `forgerie-install built` (step 5), then `forgerie-install long SYSTEM`. It has
   to end with ALL GOOD.
5. `forgerie-install built SYSTEM MOUNTAINOUS FORGERIE`, with both commits. It says when it does not know one: push it to a branch and fetch
   that in the checkout on fuji first. Without this step the timer puts nothing in after the switch, and says so once.
6. Claim `device:fuji` and `vault-votes`, right before the switch. No other machine that votes may be in a switch, and all three votes have to be
   healthy (fleet-switch.md). `forgerie-update` takes the claim `server` itself.
7. `SYSTEM/sw/bin/forgerie-update go SYSTEM`, with the new system's own program. `forgerie-update status` says how it goes.
8. After GOOD: `forgerie-install status` has to name the new system. `forgerie-server deployed forgerie-rs fuji COMMIT`. Land what fuji runs
   on `main-candidate`. Give the claims back.
9. `forgerie-install on`. **Nobody says this for you**: while it is off, nothing new goes in, and no message comes. The timer waits an hour after
   any restart.

When the switch went back, leave it off until the cause is known, and put the pin on `main-candidate` right by a commit.
