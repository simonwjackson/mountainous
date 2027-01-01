# Korri's service bundle: after an update, look which korrid runs

An update of a Korri host (aka, asama, daisen, ibuki, rokko) does not change
which korrid runs. Korri keeps korrid, InputPlumber, inputd and the signer in a
bundle that outlives the system. A new system names one, and Korri takes it only
on a device that has none. That is Korri's decision (its
`services/inputd/deploy/README.md`): a restart during a game once locked the
game's session ([korri#723](https://github.com/korri-os/korri/issues/723)). The
gap is [korri#400](https://github.com/korri-os/korri/issues/400).

So after each update of such a host, as root on it:

```sh
korri-bundle-follow check    # SAME or DIFFERENT; changes nothing
korri-bundle-follow switch   # restarts Korri's services on the system's bundle
```

`switch` refuses while a game runs. It waits up to 30 s for the services, and
takes the old bundle back when they do not come up. Nothing runs it by itself.

- **From outside**, on a system that does not have the command yet:
  `ssh -F /dev/null root@HOST bash -s -- check < modules/devices/korri/_lib/korri-bundle-follow.sh`
- **After a return to an older system**, korrid is still the newer one. Run
  `switch` there too: it takes the bundle of the system that runs.
- **With `fleet switch`**, run `switch` only after GOOD: a system that goes back
  does not take the bundle back.

## Where the hosts stand

| Host | 2027-01-01 |
| --- | --- |
| aka | DIFFERENT: active `ds9kp421…`, the system names `zar9vqxf…`. Left as it is: other chats build and test there |
| rokko | found with the korrid of 2026-12-17 under the system of 2027-01-01, whose bundle is `38wkyci2…` |
| asama, daisen, ibuki | not looked at |
