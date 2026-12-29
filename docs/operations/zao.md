# zao: its fresh installation, one dead SSD, and what ran there before

`modules/hosts/zao.nix` and `disks/zao.nix` describe the new zao. **It is not installed.** Until then the old one runs, from the branch `unified`. The installation erases both SSDs and needs the owner's own yes, for that day.

Checks: `zao-storage` (the disks, in a VM), `zao-boot`, `korri-saves`, `korri-saves-vm`.

## Where things lie, and how many copies

| Copies | What |
| --- | --- |
| 2, one on each SSD | all that nobody named: system, `/nix`, `/home`, Korri's saves, settings and identity |
| 1 | `mountainous.poolCopies.one`: `/nix/var/nix/builds`, `/home/simonwjackson/build`, `/home/simonwjackson/.cache`, `/var/cache`, Korri's `games`, `roms`, `cache` and `programs`, `/srv/games`, `/srv/models`; and the games inside a Steam library |
| 2 | the pool's own metadata |

**One copy means: gone when either SSD dies.** bcachefs spreads the pieces of a file over both SSDs. In the VM all 80 of 80 files of 1.5 MB were unreadable with one disk away, whichever it was. A save must never lie in such a folder.

Another layout was tried in a VM and left out: each game folder tied to one SSD (`foreground_target`, `background_target`). Then the games on the living SSD were whole, 40 of 40 files each, in one shared space. It costs a job that ties each new game and writes part of its data twice, a game reads from one SSD only, and a folder cannot be renamed between the two (`EXDEV`), which Steam may do.

Look: `bcachefs fs usage /` and `getfattr -n bcachefs_effective.data_replicas PATH` (nothing there: the pool's 2).

## One SSD is dead

zao starts by itself from the other one, within about a minute more than usual, and works. `storage-alert` looks every 5 minutes and sends "SSD ssd.890 of the root pool is missing" to the phone, on the same path as unzen's storage alerts, and once more when it is back. A zao that is off sends nothing.

By hand, all as root:

1. Which one is away: `bcachefs fs usage /` names the missing device and its number, 0 or 1.
2. Until a new SSD is in, change nothing of the system: a switch writes both start partitions, and one is not there.
3. With the new SSD in, `NEW=/dev/disk/by-id/nvme-...`. For the first SSD the name is `zao-725`, for the second `zao-890`:

   ```sh
   printf 'label: gpt\nsize=2G, type=U, name=disk-zao-725-ESP\ntype=L, name=disk-zao-725-pool\n' | sfdisk $NEW
   udevadm settle; mkfs.vfat $NEW-part1
   bcachefs device add --label=ssd.new / $NEW-part2
   bcachefs device remove --force NUMBER /
   bcachefs reconcile wait /
   mount /boot    # /boot-secondary for zao-890
   /run/current-system/bin/switch-to-configuration boot
   ```

   `--force` gives up what had one copy on the dead SSD. Never use it while the old SSD could still come back.
4. Delete the broken files of the one-copy folders and fetch them again. `bcachefs damage ls -R /srv/games` names them.
5. Put the new SSD's name into `disks/zao.nix`.

An SSD that was only loose needs nothing: it comes back at the next start with all its files, tried in the VM after writes without it.

## An older generation

The menu has the last 10, each with its own kernel and the bcachefs and NVIDIA modules built for it. Korri hides the menu's messages, not the menu. Seeing it takes a monitor on the dock: the panel of the laptop does not answer. Never set `version_upgrade=incompatible` on the pool; after that an older bcachefs could not read it.

## Korri's saves

`korri-snapshots` takes `/var/lib/korri`, `/var/lib/korrid` and `/home/korri` every hour in one moment and keeps 48, in `/var/lib/korri-snapshots`. Get something back: stop `korrid`, copy it from there with `cp -a`.

The encrypted copy on unzen (`korri-saves`, every 6 hours) is off. To turn it on, in this order:

1. `korri-saves-password` into `secrets/hosts/zao.yaml`, a random value.
2. `mountainous.korriSaves.copy.enable = true` in `modules/hosts/zao.nix`. It turns on both ends.
3. Switch unzen, then zao. On zao, once: `restic-korri init`, then `systemctl start korri-saves`.
4. Read one save back: `restic-korri restore latest --target /root/back`.

zao can add to that store and never delete. So nothing thins it by itself; that takes the password, on unzen.

## Secrets, by name

zao's new host key does not exist. The secrets are read and changed on unzen, as `simon`: the agents' key there opens every file. That key never leaves unzen.

**The store of all host keys, `~/.local/share/mountainous/hostkeys`, is on the old zao.** A copy, locked, lies on unzen and aka: `~/keys/zao-machine-keys.tar.age`, all 38 files compared on 2026-12-28. The master key lies there too, locked (`.sops.yaml`).

| Where | Names | What to do |
| --- | --- | --- |
| store of host keys | zao's ssh host key | `./scripts/host-key zao`; it prints the age form |
| `.sops.yaml` | `zao` | add it to the keys, to the rules of `secrets/fleet.yaml` and `secrets/notify/fleet.yaml`, and a new rule for `secrets/hosts/zao.yaml` with `*master`, `*agents` and `*zao`. `*agents` stays in every rule |
| `secrets/fleet.yaml`, `secrets/notify/fleet.yaml` | `tailscale-oauth-id`, `tailscale-oauth-secret`, `user-password`, `github-token`, `oci-config`, `oci-key-fuji`, `oci-key-yari`, `notify-agent-token`, `notify-button-token` | no new values; `./scripts/secrets --rekey`, on unzen, encrypts them to zao too |
| `secrets/hosts/zao.yaml`, new | `beszel-token` | new, random |
| `secrets/hosts/zao.yaml`, new | `voice-gateway-ai-key` | the value of `ai-gateway-key-voice-zao` in `secrets/hosts/rakku.yaml`; no line break at its end |
| `secrets/notify/storage-unzen.yaml` | `storage-alerts-token` | no new value: `*zao` joins its rule in `.sops.yaml`, then `--rekey` |
| `secrets/beszel/hub.yaml` | `beszel-token-zao` | the same value |
| `secrets/hosts/zao.yaml`, later | `korri-saves-password`, `nix-results-key` | with the copy of the saves; when zao offers its builds |
| `secrets/hosts/rakku.yaml` | `ai-gateway-key-voice-zao` | stays: the voice gateway uses it; `ai-gateway-key-pi-zao`, `-storia-zao` and `-korri-zao` were for the old zao's programs and can go when nothing else uses them |

The public half of the new key goes into `hostKey` in `modules/hosts/zao.nix` and into `deploy/known_hosts`. In the same commit: `enrolled = true`.

## Steps of the installation

Before:

1. The copy of the old zao on unzen is compared, and one restore of it was opened. The host keys are safe in `~/keys/zao-machine-keys.tar.age` on unzen and aka; the new key of zao joins them.
2. The one thing in the list below that moves, the agents' Syncthing, runs on fuji, and the other machines have fuji as its peer. This branch takes the old zao out of their peers. The apps know fuji's address.
3. The flake no longer fetches from the old zao. Check: `grep zao.hummingbird flake.nix` finds none. Without this no host with those apps can be updated once the SSDs are erased.
4. The secrets, `enrolled = true`, all of it landed; rakku switched (its Beszel hub lists zao). Build zao's system on aka.
5. In the Tailscale console, remove the old nodes `caliper`, `reader` and `storybook`, whose programs do not come back. Remove `dictate`, `voice` and `forgerie` just before the installation, `forgerie` after its last stop. Else the new ones are called `dictate-1` and so on. From here until step 10, dictation on the desktops, the speech of the assistants and Talk in Vela do not work.
6. A monitor and a keyboard on the dock, for this day.

The last stop, on the same day:

- The original Forgerie: the section below, up to the last copy.
- `systemctl --user stop syncthing-fleet`, and `systemctl --user is-active syncthing-fleet` says `inactive`, before anything on zao is erased. Until then delete and move nothing in `~/.agents`: zao is a peer, and a delete there goes to every machine. The new zao never joins that sync, and never gets the old device identity.

The installation, from aka:

7. A trial that erases nothing: `MOUNTAINOUS_INSTALL_PHASES=kexec nix run .#install -- zao simonwjackson@zao`. zao comes back in RAM at its own Tailscale address. Look: both SSDs under `/dev/disk/by-id`, the network over the dock. Then `reboot`: the old zao comes back.
8. **From here the old data is gone.** All in one run, from the running old zao: `MOUNTAINOUS_INSTALL_KEEP_TAILSCALE=1 MOUNTAINOUS_INSTALL_PHASES=kexec,disko,install nix run .#install -- zao simonwjackson@zao`. The tool takes zao's Tailscale identity along only when the machine still calls itself `zao`. Started from the installer it would not, and the new zao could not join under its name.
9. Still in the installer: `bcachefs fs usage /mnt`, both `EFI/BOOT/BOOTX64.EFI`, and an entry in the firmware for each SSD: `efibootmgr -c -d /dev/disk/by-id/nvme-WD_Blue_SN570_2TB_22343V800725 -p 1 -L zao-725 -l '\EFI\BOOT\BOOTX64.EFI'`, then the same with `...890` and `zao-890`.
10. Restart. Look: no failed unit, `nvidia-smi`, a take of dictation, `/health` at `https://dictate.hummingbird-lake.ts.net` and `https://voice.hummingbird-lake.ts.net`, one sentence from `/v1/audio/speech`, `systemctl start storage-alert` ends well, `getfattr` on `/srv/games` says 1.
11. The Beszel hub refuses the new machine until its old fingerprint is deleted (`modules/monitoring/beszel/beszel.nix`).
12. `forgerie-launch` from forgerie-rs (`packaging/launch`), as `simonwjackson`: Forgerie on fuji signs in under that name. The account has no root now; root work goes through `root@zao`.
13. The original Forgerie: restore and start, the section below. Then Korri: pair, add the plugins, play one game over the stream, with a controller. Mouse and keyboard over a stream need a dummy plug in an output of the graphics card; zao starts without one (`modules/hosts/zao.nix`).
14. The copy of the saves on, as above.
15. When zao is to take builds: remove `rests = true`, and switch every host. That lets the fleet's build keys in, for the build gate only.
16. Remove `zaoLegacyKey` from `modules/fleet/builds/build-federation.nix`, and switch aka and myoko. Then zao's Nix builds there with the new host key alone, and that key may only build.

## The original Forgerie

It runs on zao as before, at `https://forgerie.hummingbird-lake.ts.net`; the new one stays on fuji. `modules/forgerie-original` builds it from a fixed commit. Its data come from the copy of the old zao. Until `~/.local/share/forgerie/.restored` exists, it does not start and makes nothing. All of it has two copies on the SSDs.

### Last stop and last copy

1. Let its running chats finish or stop them. Work that is not finished goes on by itself at the next start, on the new zao.
2. Write down three numbers, on zao:

   ```sh
   cd ~/.local/share/forgerie
   curl -s http://127.0.0.1:8504/api/sessions/all | jq '.sessions | length'
   jq '.sessions | length' archived-sessions.json
   find agent/sessions archived-sessions -name '*.jsonl' | wc -l
   ```

   Open one chat and one archived chat, and write down their names and last lines.
3. `systemctl --user stop forgerie-tsnet forgerie-web forgerie-sessiond`, then `systemctl --user is-active` for the three: `inactive`. The third number once more: that one counts.
4. The last pass of the copy, with its own tools (`since.py`, then `second.py`; `tools/docs/zao-lean-copy.md` beside the packs). It has to run after the stop, and again until it finds nothing in `~/.local/share/forgerie`. The new list of names goes to aka.
5. On aka, `restore.py LEAVE-OUT TO --count`, as below: the two counts of chats together are the third number. **Only then erase zao.**

### Restore

The copy lies packed and locked on unzen, `/srv/lakes/towada/zao-lean-20261228`. aka has the key, the names and `get.py`, in `/root/keys`, and room to unpack. As root on aka, with `LEAVE-OUT`, the private list of folders that stay in the copy:

```sh
nix shell nixpkgs#python3 nixpkgs#zstd -c python3 modules/forgerie-original/restore.py LEAVE-OUT /root/zao-back
rsync -aH --chown=simonwjackson:users /root/zao-back/files/home/simonwjackson/ root@zao:/home/simonwjackson/
```

These come back, below `/home/simonwjackson`:

| Path | What |
| --- | --- |
| `.local/share/forgerie/` | all chats, archived ones too, their index files, `session-search.sqlite`, and the agents' profile with its keys. Not what LEAVE-OUT names |
| `.config/forgerie/` | settings, and the key for web search |
| `code/` | the projects of `projects.json`, without their worktrees. Another one: `get.py` with its folder |
| `.agents/` | the agents' skills, as they were at the last copy. They do not follow the other machines any more |
| `.pi/packages/`, `.pi/patches/` | extensions that the profile names |
| `.ssh/`, `.azure/`, `.config/git/`, `.config/gh/` | keys and sign-ins of the agents, without the master key and without who may sign in |

Not `.config/systemd/user`: a unit there would win over the new ones. Not `.config/forgerie-tsnet`: the address joins anew.

Then, as `simonwjackson` on zao:

```sh
export PATH=$(systemctl --user show forgerie-sessiond -p Environment --value | tr ' ' '\n' | sed -n 's/^PATH=//p'):$PATH
# Installed packages: complete them from their lock file, and keep what the copy brought of them, files changed by hand among it.
for d in npm extensions; do (
  cd ~/.local/share/forgerie/agent/$d || exit
  npm ls --all >/dev/null 2>&1 && exit
  mkdir -p node_modules && mv node_modules ../$d.came
  npm ci --ignore-scripts --legacy-peer-deps && cp -a ../$d.came/. node_modules/ && rm -r ../$d.came
); done
cd ~/.local/share/forgerie; find agent/sessions archived-sessions -name '*.jsonl' | wc -l
```

The number is the third one from the last stop. When it is not, stop here and compare. Then:

```sh
touch ~/.local/share/forgerie/.restored
systemctl --user start forgerie-sessiond forgerie-web
```

### Look

1. The first two numbers are the same as at the last stop.
2. The chat and the archived chat that you wrote down open, with the same last lines.
3. A new message in the old chat is answered. That proves the model sign-in too.
4. `https://forgerie.hummingbird-lake.ts.net` opens on another machine.
5. Restart zao once: both units come up by themselves.

### What the agents in it do not have after that

- Programs that were only in the old account's Nix profile or Bun folder, a browser for `agent-browser` among them. `nix shell` brings one when it is needed.
- Worktrees of the projects, and Azure sign-ins that have run out.
- `~/.ssh/config` pointed into the old system. `ssh simon@HOST` names the account.
- A copy of what is written from then on: nothing copies the new chats yet.

## What ran on the old zao

Read on 2026-12-28 at 2:19 PM: every unit that was running, active or waiting, every timer, and every address of `tailscale serve`.

| Unit | Kind | Verdict | Where | Why |
| --- | --- | --- | --- | --- |
| `Nix builds of zao on aka` | builds | stays | aka | with the new host key, which may only build; the old key goes |
| `account simonwjackson` | account | stays | zao | Forgerie signs in as simonwjackson@zao; no root any more |
| `key agents@fuji` | key | stays | zao | Forgerie on fuji signs in with it |
| `the fleet's own sign-in key` | key | stays | zao | the fleet has it everywhere |
| `dictation-backend.service` | system service | stays | zao | needs the graphics card |
| `korri-bundle-selector.service` | system service | stays | zao | part of Korri |
| `korri-compositor.service` | system service | stays | zao | part of Korri |
| `korri-input-seat-receiver.service` | system service | stays | zao | part of Korri |
| `korri-input-source-guard.service` | system service | stays | zao | part of Korri |
| `korri-local-signer.service` | system service | stays | zao | part of Korri |
| `korri-plugin-host.service` | system service | stays | zao | part of Korri |
| `korrid.service` | system service | stays | zao | part of Korri |
| `systemd-fsck@dev-disk-by\x2dpartlabel-disk\x2dnvme0\x2dESP.service` | system service | stays | zao | the same check for the new start partitions |
| `tsnet-proxy-dictate.service` | system service | stays | zao | the address of dictation; joins with the fleet credentials now |
| `forgerie-launch.service` | user service | stays | zao | places builds; comes from its own install script, after the installation |
| `forgerie-sessiond.service` | user service | stays | zao | the original Forgerie; starts when its data are restored |
| `forgerie-tsnet.service` | user service | stays | zao | the address forgerie; joins with the fleet credentials now |
| `forgerie-web.service` | user service | stays | zao | the original Forgerie; starts when its data are restored |
| `voice-gateway.service` | user service | stays | zao | its speech runs on the graphics card, and dictation on the desktops goes through it; declared in the new host |
| `voice-tsnet.service` | user service | stays | zao | the address voice; dictation, the assistants and Vela use it; declared in the new host |
| `syncthing-fleet.service` | user service | moves | fuji | shares the agents' skills with the other machines |
| `app sources that flake.nix reads` | files | goes | - | flake.nix names other addresses before the installation |
| `app sources that the updates on unzen read` | files | goes | - | those apps are switched off |
| `key app-deploy@unzen` | key | goes | - | read-only, for the updates on unzen |
| `key bandai-root` | key | goes | - | not used any more |
| `key kamoi@SM-X930` | key | goes | - | not used any more |
| `key korri-bandai-to-zao` | key | goes | - | not used any more |
| `key korri-sobo-guest-to-zao` | key | goes | - | not used any more |
| `key korri-sobo-to-zao` | key | goes | - | not used any more |
| `avahi-daemon.service` | system service | goes | - | only announced the printer |
| `bolt.service` | system service | goes | - | the Thunderbolt ports let every dock in without it |
| `cups-browsed.service` | system service | goes | - | belongs to cups |
| `cups.service` | system service | goes | - | the printer is not on zao any more; tate has the queue |
| `ensure-office-printer.service` | system service | goes | - | belongs to cups; tate makes the same queue |
| `fail2ban.service` | system service | goes | - | sign-in is by key only |
| `fwupd-refresh.timer` | system timer | goes | - | belongs to fwupd |
| `fwupd.service` | system service | goes | - | desktop service; firmware by hand when needed |
| `home-manager-simonwjackson.service` | system service | goes | - | the fleet does this with hjem |
| `network-setup.service` | system service | goes | - | part of the old way to set up the network |
| `nix-gc.timer` | system timer | goes | - | store-room cleans by need, within 1 GB of memory |
| `resolvconf.service` | system service | goes | - | systemd-resolved does this now |
| `udisks2.service` | system service | goes | - | desktop service for USB sticks |
| `zao-retire-korri.service` | system service | goes | - | only cleaned up an older Korri |
| `zao.hummingbird-lake.ts.net:443` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8443` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8444` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8445` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8446` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8447` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8448` | tailscale serve | goes | - | not used any more; no device that answered has the address |
| `zao.hummingbird-lake.ts.net:8449` | tailscale serve | goes | - | the folder is gone |
| `zao.hummingbird-lake.ts.net:8450` | tailscale serve | goes | - | not used any more; aka still has the address, see below |
| `zao.hummingbird-lake.ts.net:8451` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8452` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8460` | tailscale serve | goes | - | not used any more |
| `zao.hummingbird-lake.ts.net:8772` | tailscale serve | goes | - | no program listens there |
| `zao.hummingbird-lake.ts.net:8790` | tailscale serve | goes | - | no program listens there |
| `atuin-daemon.service` | user service | goes | - | history of the old shell |
| `atuin-daemon.socket` | user socket | goes | - | belongs to atuin-daemon |
| `caliper-proxy.service` | user service | goes | - | the address caliper; not used any more |
| `caliper.service` | user service | goes | - | not used any more |
| `coach-oura.timer` | user timer | goes | - | has no next run |
| `coach-withings.timer` | user timer | goes | - | has no next run |
| `comics-library-sync.service` | user service | goes | - | belongs to comics |
| `comics-library-sync.timer` | user timer | goes | - | belongs to it |
| `comics.service` | user service | goes | - | not used any more |
| `forgerie-rs-to-fuji.service` | user service | goes | - | passes the apps on to fuji; goes when every app knows the address of fuji |
| `forgerie-two-servers.service` | user service | goes | - | belongs to it |
| `forgerie-two-servers.timer` | user timer | goes | - | watch of the move; does not come back |
| `fuji-layer-copy.service` | user service | goes | - | belongs to it |
| `fuji-layer-copy.timer` | user timer | goes | - | rescue of Dec 27; does not come back |
| `podman.socket` | user socket | goes | - | test databases only, none is running |
| `reader-proxy.service` | user service | goes | - | the address reader, of comics; not used any more |
| `sparkslide-hold-end.service` | user service | goes | - | a job for one day; it failed on Dec 25 |
| `sparkslide-web.service` | user service | goes | - | not used any more |
| `storybook-proxy.service` | user service | goes | - | the address storybook; not used any more |
| `storybook.service` | user service | goes | - | not used any more |
| `zao-answers.service` | user service | goes | - | a measurement that ends by itself within a day |
| `zao-chats.service` | user service | goes | - | belongs to it |
| `zao-chats.timer` | user timer | goes | - | copied the chats while they lived on zao; does not come back |
| `zao-names.service` | user service | goes | - | a measurement that ends by itself within a day |

Stay as part of NixOS or of the fleet base (47): `acpid.service`, `dbus.service`, `firewall.service`, `getty@tty1.service`, `kmod-static-nodes.service`, `logrotate-checkconf.service`, `NetworkManager-wait-online.service`, `NetworkManager.service`, `nix-daemon.service`, `nscd.service`, `polkit.service`, `post-boot.service`, `reload-systemd-vconsole-setup.service`, `sshd.service`, `systemd-backlight@leds:dell::kbd_backlight.service`, `systemd-boot-random-seed.service`, `systemd-journal-flush.service`, `systemd-journald.service`, `systemd-logind.service`, `systemd-modules-load.service`, `systemd-oomd.service`, `systemd-random-seed.service`, `systemd-remount-fs.service`, `systemd-sysctl.service`, `systemd-timesyncd.service`, `systemd-tmpfiles-resetup.service`, `systemd-tmpfiles-setup-dev-early.service`, `systemd-tmpfiles-setup-dev.service`, `systemd-tmpfiles-setup.service`, `systemd-udev-trigger.service`, `systemd-udevd.service`, `systemd-update-utmp.service`, `systemd-user-sessions.service`, `systemd-vconsole-setup.service`, `systemd-zram-setup@zram0.service`, `tailscaled.service`, `thermald.service`, `tpm2-udev-trigger.service`, `user-runtime-dir@1000.service`, `user@1000.service`, `wpa_supplicant.service`, `logrotate.timer`, `systemd-tmpfiles-clean.timer`, `fstrim.timer`, `dbus.service` (user), `systemd-tmpfiles-setup.service` (user), `systemd-tmpfiles-clean.timer` (user).

### Korri devices that still have the plugin addresses

Read on 2026-12-28 on aka, ibuki, asama, tabs6, daisen and myoko, in Korri's own folders. **Only aka has one**, `:8450`, in `/var/lib/korri-plugin-host/sources/list.json`. None of them has `:8448`. hiyori, rpminiv2 and the devices that were off were not read.

Read from Korri's code, not tried, once zao is erased:

- The plugins that aka has from there stay installed and start: their files and programs lie in aka's own store.
- The list of that source ends with an error, and so does an update or a new installation of one of them. One that is removed cannot come back from there.
- Plugins from other sources do not notice: each source is read by itself.

To take the address off aka: `korri-plugin repository remove URL`, with the URL from that file.
