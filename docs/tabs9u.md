# tabs9u — SM-X910 Wi-Fi only (gts9uwifi, SM8550), host `daisen`

`tabs9u` is the hardware: the layer (`modules/tabs9u.nix`), the packages, and every
name on the tablet itself. `daisen` is the one machine that has it: the host file,
its keys, its secrets and its network name.

The hardware support is the flake
[nixos-gts9uwifi](https://github.com/simonwjackson/nixos-gts9uwifi): both kernels, the
boot images, the TWRP installer, the switch hook, the panel, USB, Bluetooth and sound.
Its docs describe the boot chain, the firmware, the installation and the recovery.
This page has only what is about daisen.

> This branch (`daisen-from-flake`) must not land before the tablet has started with
> the system of `tabs9u-final`. The first change to it is
> `nixos-rebuild boot` and a restart. Do not use `switch` over the USB cable, because
> it stops the old USB gadget and starts the new one.

## What differs from the flake's own example

* Korri's product brings another USB gadget for the same port. It is off. Its login on
  the serial port signs in without a password, so it needs the file
  `/run/tabs9u-enable-serial`.
* The kernel is forced, because Korri's product chooses its own.
* The SSH host key is the one of the fleet (`deploy/known_hosts`).

The kernel and the four boot images have the same store paths as before the flake.
Against the system that was installed first only these things change: the new USB
gadget and its order in two units, a udev rule that keeps the speaker amplifiers
awake, and the command `tabs9u-panel-cycle`.

## Build

* The branch `tabs9u-final` is `tabs9u` plus one commit: `enrolled = true` in
  `modules/hosts/daisen.nix`. The system gets its fleet secrets only with that
  commit, so the installer ZIP does not build without it.
* Do not land that commit on `cairn` before the tablet runs. Unzen deploys
  application updates to each enrolled host, and it would fail on a host that does
  not exist.
* After the first successful boot, land it and deploy rakku and unzen. It also gives
  daisen its place on the AI gateway of rakku (`openskyHosts` and the `pi@daisen`
  key).
* `checks.x86_64-linux.daisen-secret-keys` compares every secret of daisen with the key
  names in its file. Run it with the enrolment: five of the fourteen secrets exist
  only there.
* `checks.x86_64-linux.tabs9u-kernel-needs` checks that the kernel has the modules and
  the firewall matches that daisen asks for. The flake checks only its example.

```
timeout 4h nix build .#tabs9u-installer -o tabs9u-erase-userdata.zip
timeout 30m nix run .#tabs9u-test-zip -- tabs9u-erase-userdata.zip
```

## Private material

The firmware and the SSH host key are never in the store, a cache, the repository or
the ZIP. The flashing kit in `~/gts9u` on zao has the firmware, and the key is
`~/.local/share/mountainous/hostkeys/daisen/ssh_host_ed25519_key`. In TWRP both go to
`/tmp`, which is memory.

## Update and recover

```
NIX_SSHOPTS='-F /dev/null' nixos-rebuild boot --flake .#daisen --target-host root@daisen
```

Over the USB cable:

```
ssh -F /dev/null -o HostKeyAlias=daisen -o UserKnownHostsFile=deploy/known_hosts root@10.42.91.1
```

`docs/recovery.md` of the flake has the messages of the switch hook, the saved boot
sets, the logs after a failed start and the way back to an older kernel.

## Change the flake

Work in `~/code/github/simonwjackson/nixos-gts9uwifi`, push, and move the `rev` in
`flake.nix`. The input is `git+ssh`, because the repository is private until the
tablet has started. A machine without access to it, for example aka, needs
`--override-input nixos-gts9uwifi path:/nix/store/...-source`. When the repository is
public, change the URL to `github:simonwjackson/nixos-gts9uwifi`.
