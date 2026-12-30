# When a node's Tailscale key ends

A node that signed in as a person has a key that ends after 180 days. Then it is off the tailnet until it signs in again. Tagged nodes never
end: all of the fleet's machines that join by themselves, and all names of `mountainous.tailnetNames`.

Aka looks once a day (`modules/fleet/network/tailnet-key-ends.nix`) and tells 14 days, 7 days and 1 day before, and when a key has ended, for
nodes that were seen within 30 days. By hand: `systemctl start tailnet-key-ends`, `journalctl -u tailnet-key-ends`.

## What to do

- **A phone, tablet or laptop:** sign in again on it.
- **A service in use:** switch the end date off, as root on aka: `tailnet-key-end off NAME`. Its name, address and sign-in stay. The key is then good
  until the node is removed from the tailnet, so not for something that nobody runs.
- **The way back:** `tailnet-key-end on NAME`. The day from before counts again. When that day is over the key has ended at once, and the
  service has to sign in anew: so it refuses then, unless you add `--ends-now`.
- `tailnet-key-end look NAME` only looks. It uses the fleet's OAuth client (`devices:core`) and stops at the first refusal.
- With several names it looks up all of them first; a wrong one changes nothing.

## Which ones

This repository is public, so names, days and folders are not in it. They are in `/var/lib/forgerie/private/tailnet-keys.md` on fuji and in
`/root/tailnet-keys.md` on aka. Whoever switches an end date off or on writes it there, with the day from before.
