# The password vault: restore, accounts, updates

The vault is Vaultwarden at `https://vault.hummingbird-lake.ts.net`, on the tailnet only. It runs on
one of Aka, Yari and Fuji, usually Aka: `vault status` on any of them says where.
[vault-stand-ins.md](vault-stand-ins.md) says how to move it and how to go back to a plain server. Every
30 minutes Aka sends an encrypted copy to Yari, an Oracle server.
`modules/vault/vault-keeper.nix`, `vault.nix`, `vault-backup.nix` and `vault-watch.nix` say how and why.

| | |
| --- | --- |
| Copy | Yari, `/var/lib/vault-backup/repo`, a restic repository; this page lies beside it |
| Second copy | Yakushi and Aka each pull from Yari daily at 04:15 UTC into `/var/lib/vault-pull/repo`; it never removes old files |
| Runs | at :05 and :35: `restic-backups-vault.timer` on Aka |
| Password | the recovery kit; also sops, `vault-backup-password` in `secrets/hosts/aka.yaml` and `unzen.yaml` |
| In it | logins, attachments, Sends, the server's keys and settings; in copies from before the stand-ins also the tailnet identity of `vault` |
| Kept | every copy, those from Unzen too. The vault's host can add one and never delete one |

The logins inside a copy are encrypted once more, with each person's master password. A
restore without the master password shows nothing.

## Everything at home is gone

**Look first whether the vault still runs.** Yari and Fuji are at Oracle, and one of them takes over by itself. On a
device that is signed in to the tailnet, open <https://vault.hummingbird-lake.ts.net>. If it opens, nothing has to be
restored: sign in there.

Else you need the recovery kit and any computer with Docker or Nix. You need no machine at home, no
Zao, no sops and no SSH key from before.

### What the kit must hold

1. The password of the copy (`vault-backup-password`).
2. The way into Yari, at least one of:
   - **Oracle**: the sign-in for the Oracle Cloud account that owns Yari (account name, user,
     password, and the second factor's recovery code), and the login password of the machines
     (`root` and `simon` have the same one).
   - **Tailscale**: the sign-in for the account that owns the tailnet (likely Simon’s Google account
     **Simon to confirm**) and its second-factor recovery code, and an SSH private key that Yari accepts.
3. Each person's email address and master password for the vault, and the recovery code of
   their two-step login if they use one.
4. This page, on paper.

Items 1 and 3 have to come from the kit. The vault itself is what is lost.

### 1. Get into Yari

**With Oracle.** This is the only way when Tailscale and every SSH key are lost: Yari answers
SSH on the tailnet only. Nobody has tried this way with nothing but the kit yet. What is known:
Yari has a login on its serial console, `root` has a password there, and in October 2026 the
console was reached from Zao with an API key.

1. Sign in at <https://cloud.oracle.com>. Open Compute, Instances, the instance `yari`, and
   under "Console connection" launch the Cloud Shell connection. It is a serial console.
2. Press Enter. At `yari login:` sign in as `root` with the login password of the machines.

**With Tailscale.** Install Tailscale on the computer, sign in, then
`ssh -i <key> root@yari.hummingbird-lake.ts.net`.

### 2. Bring the copy to your computer

It is encrypted, so it may travel over a public service. On Yari:

```sh
nix run nixpkgs#magic-wormhole -- send /var/lib/vault-backup/repo
```

It prints a code of a number and two words. On the computer, with Nix, or with
`magic-wormhole` from the system's package manager:

```sh
nix run nixpkgs#magic-wormhole -- receive <code>
```

With SSH, `scp -r root@yari.hummingbird-lake.ts.net:/var/lib/vault-backup/repo .` does the same.

### 3. Restore it and start it

Work in the folder that holds `repo`. restic asks for the kit's password. These commands use
nothing of this repository, because parts of it come from Zao.

If `latest` is bad, list the snapshots first. Pick the ID from before the problem.
Replace only `latest` in the restore command with that ID. Start in a fresh folder
with the encrypted `repo`, so files from the bad restore cannot remain.

```sh
# Docker
sudo docker run --rm -it -v "$PWD:/w" docker.io/restic/restic -r /w/repo --no-lock snapshots
# Or Nix
nix run github:NixOS/nixpkgs/nixos-unstable#restic -- -r ./repo --no-lock snapshots
```

With Docker on Linux, use a new, private working folder for each restore. Root owns
the restored files. Use `sudo` throughout. Keep `$PWD` here: the shell expands it
before Docker runs.

```sh
sudo docker run --rm -it -v "$PWD:/w" docker.io/restic/restic -r /w/repo --no-lock \
  restore latest:/var/lib/vault-backup-dump --target /w/vault
V=docker.io/vaultwarden/server:$(sudo cat vault/vaultwarden-version) || exit 1
sudo docker run --rm -v "$PWD/vault/data:/data" --entrypoint openssl "$V" \
  req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout /data/local-key.pem -out /data/local-cert.pem
sudo docker run --rm -p 127.0.0.1:8222:80 -v "$PWD/vault/data:/data" \
  -e DOMAIN=https://localhost:8222 -e SIGNUPS_ALLOWED=false \
  -e ROCKET_TLS='{certs="/data/local-cert.pem",key="/data/local-key.pem"}' "$V"
```

With Nix. Name the branch as here: a computer's own `nixpkgs` can hold a Vaultwarden that is
older than the copy.

```sh
N=github:NixOS/nixpkgs/nixos-unstable
nix run $N#restic -- -r ./repo --no-lock \
  restore latest:/var/lib/vault-backup-dump --target ./vault
export WEB_VAULT_FOLDER=$(nix build --no-link --print-out-paths $N#vaultwarden.webvault)/share/vaultwarden/vault
export DATA_FOLDER=$PWD/vault/data ROCKET_ADDRESS=127.0.0.1 ROCKET_PORT=8222
nix run $N#openssl -- req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost \
  -keyout $DATA_FOLDER/local-key.pem -out $DATA_FOLDER/local-cert.pem
export ROCKET_TLS="{certs=\"$DATA_FOLDER/local-cert.pem\",key=\"$DATA_FOLDER/local-key.pem\"}"
export DOMAIN=https://localhost:8222 SIGNUPS_ALLOWED=false
nix run $N#vaultwarden
```

When Nix says that `nix-command` or `flakes` is off, first run
`export NIX_CONFIG="experimental-features = nix-command flakes"`.

### 4. Read the passwords

Open <https://localhost:8222> on the same computer. The browser warns that it does not know
the certificate; that is the one you just made, so go on (Advanced, Proceed). Sign in with
the email address and the master password. Use exactly this address: over `http` the vault
opens but refuses to sign in, and at another port attachments do not load.

To take everything out: Tools, Export vault. Do that for each person.

### 5. The household again

This makes one plain server, without stand-ins.

1. No keeper may run any more. On Yari and Fuji, when they can still be reached, as root:
   `systemctl stop vault-keeper-vault && vault leave`.
2. In this repository take the layers `vault` and `vault-stand-in` away from Aka, Yari and Fuji, and install a new host
   with the layer `vault` alone.
3. Follow "Move the vault to another host", with your folder `vault` in the place of `/var/lib/vault-restore`. Its step 1
   needs the main key, for the new host's secrets.

The apps then find it under the same name. Never run two servers with the same tailnet identity.

## Move the vault to another host

Between Aka, Yari and Fuji: `vault move HOST`, nothing else. This is for a host outside of them, with a plain server.

Two servers must never have the tailnet identity `vault` at the same time. So the old host is off,
or its `tsnet-proxy-vault` is stopped, before the new one starts.

1. Put `vault-backup-password` into `secrets/hosts/<new host>.yaml`. Give the new host the layer
   `vault` and the old one `vault-away`. Deploy the store (Yari) first, then the new host.
2. The server and the tailnet name do not start yet: there are no files. As root on the new host,
   with a copy from `vault-pull`, or one that you brought from Yari:

```sh
umask 077
vault-restore /var/lib/vault-pull/repo /var/lib/vault-restore </run/secrets/vault-backup-password
ls /var/lib/vault-restore /var/lib/vaultwarden
```

   When `/var/lib/vaultwarden` has a `db.sqlite3` already, stop here: this host has a vault. Else:

```sh
mkdir -p /var/lib/vaultwarden /var/lib/tsnet-proxy-vault/tailnet
cp -a /var/lib/vault-restore/data/. /var/lib/vaultwarden/
chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
systemctl start vaultwarden
```

3. The name. **With a folder `tailnet-identity`** in the copy (all from before the stand-ins), take it along:

```sh
cp -a /var/lib/vault-restore/tailnet-identity/. /var/lib/tsnet-proxy-vault/tailnet/
chown -R tsnet-proxy:tsnet-proxy /var/lib/tsnet-proxy-vault
systemctl start tsnet-proxy-vault
```

   **Without that folder**, the copy comes from the stand-ins, where each machine has a node of its own. The proxy
   signs up as a new one. First delete the nodes `vault`, `vault-aka`, `vault-yari` and `vault-fuji` that
   exist at <https://login.tailscale.com/admin/machines>, or the name is not free. A keeper that still runs
   somewhere must be stopped before. Then:

```sh
chown -R tsnet-proxy:tsnet-proxy /var/lib/tsnet-proxy-vault
mkdir -p /run/systemd/system/tsnet-proxy-vault.service.d
printf '[Unit]\nConditionPathExists=\n' >/run/systemd/system/tsnet-proxy-vault.service.d/sign-up.conf
systemctl daemon-reload
systemctl start tsnet-proxy-vault
rm -r /run/systemd/system/tsnet-proxy-vault.service.d
systemctl daemon-reload
```

   The address in the tailnet is new then, and a person in another tailnet needs a new share.
4. Check, and send the first backup:

```sh
systemctl is-active vaultwarden tsnet-proxy-vault
systemctl start restic-backups-vault
```

5. Look at the vault with an app, then remove `/var/lib/vault-restore`.

## Unzen comes back

Its disk still has the old server and the identity `vault`, and it boots the system from before the
move. **Nobody may switch it on without the words below.** Else two servers answer at one address,
and what somebody saves in the old one is lost. Pulling the network cable is not enough: it also
has Wi-Fi.

1. With a screen and a keyboard on Unzen: in the GRUB menu, which waits 5 seconds, press `e`. At the
   end of the line that starts with `linux`, add this, then press Ctrl-X:

```text
systemd.mask=tsnet-proxy-vault.service systemd.mask=vaultwarden.service systemd.mask=restic-backups-vault.service systemd.mask=restic-backups-vault.timer
```

   This holds for one start only. Check, as root on Unzen: `systemctl is-active tsnet-proxy-vault
   vaultwarden` says `inactive` twice.
2. Switch Unzen to the current configuration before anything restarts it. Its layer `vault-away`
   masks the four units in `/etc/systemd/system.control`, for the old generations too. Check:
   `systemctl is-enabled tsnet-proxy-vault` says `masked`.
3. The old files stay in `/var/lib/vaultwarden`. The copy that Aka started from is from 06:38 UTC on
   2026-12-29 and Unzen was last seen at 06:50 UTC. Look there if something saved in those 12
   minutes is missing.

## Only the vault's files are broken

A keeper copies bad data to the others as it does good data. So go back to a plain server first ("Back to the plain
server" in [vault-stand-ins.md](vault-stand-ins.md)), and in its step 4 put a restored backup in the place of
`/var/lib/vault-back/data`. As root on Aka; `restic-vault` is restic with the repository and the password set.

```sh
restic-vault snapshots
restic-vault restore <ID>:/var/lib/vault-backup-dump --target /var/lib/vault-restore
```

## Prove that a copy restores

As root on Yari. It reads the copy and writes only the new folder:

```sh
vault-restore /var/lib/vault-backup/repo /permafrost/vault-drill
vault-serve /permafrost/vault-drill 8333
rm -r /permafrost/vault-drill
```

`vault-restore` reads the password from its input. To sign in from another computer, while
`vault-serve` runs: `ssh -L 8333:127.0.0.1:8333 root@yari`, then <https://localhost:8333>. The
port must be the same on both sides.

On 2026-12-28 this worked with a test account: two logins, an attachment and a one-time code
came back equal, read with `bw` and in the browser. The commands of step 3 worked too, those
with Nix on the real copy and those with Docker on a made-up one (rootful Podman on Aka,
Vaultwarden 1.38.0 over HTTPS). The test ran as root, so it did not test ordinary-user `sudo`. Not tried
yet: the Oracle console, sending the copy with magic-wormhole, and starting a new host with
the old tailnet identity.

## Accounts

Sign-up is closed and there is no admin page. To let somebody make an account, as root on
the vault's host: `vault-invite <email>`. The vault is away for a few seconds, twice. The person opens
the site, chooses "Create account" with that address, and sets a master password that nobody
else sees. No mail goes out.

An account in another tailnet reaches the vault only after Simon shares the machine `vault`
with it, in Tailscale's admin console: Machines, `vault`, Share.

There is no mail server, so these do not work: mails for invitations, a mail when a new device
signs in, a password hint by mail, two-step login by mail, Sends for named people, and
mails about emergency access. A forgotten master password cannot be reset in any case.

## Updates

Vaultwarden has its own nixpkgs input, because an old server can stop the Bitwarden apps, and
they update by themselves. The phone gets "The password vault needs an update" within six
hours of a release, and again every week until it runs. In a checkout of this repository:

```sh
nix flake update nixpkgs-vaultwarden
nix eval --raw .#nixosConfigurations.aka.config.services.vaultwarden.package.version
nix build .#checks.x86_64-linux.{vault,vault-backup}
```

When the version is still the old one, nixpkgs does not have the new one yet; it took less
than two days for 1.38.0. Land it and deploy Aka and Yari. Before the deploy, make a copy on
Aka: `systemctl start restic-backups-vault`.

An update can change the database so that the version before cannot read it. To go back, use
the generation before **and** the copy from before the update.

## Alerts

| The phone says | It means | Who says it |
| --- | --- | --- |
| The password vault is down | no answer over the tailnet for 15 minutes | Yari, `vault-watch` |
| The password vault is open to strangers | sign-up is not refused | Yari, `vault-watch` |
| The password vault needs an update | a newer release is out | Yari, `vault-watch` |
| The password vault's backup failed | three tries failed | Aka, `vault-backup-failed` |
| No new vault backup from yari | the second copy has no snapshot newer than 48 hours | Aka or Yakushi, `vault-pull-fresh` |
| No new vault backup from aka | the newest copy is older than 7 hours; asked at 03:30 and 15:30 UTC | Yari, `vault-backup-fresh` |

All of them go through ntfy on Rakku, at home. When the whole home is offline, no alert
arrives until it is back.

To test the one for a failed backup, as root on Aka: `systemctl edit --runtime
vault-backup-failed`, add `[Service]` and `Environment="VAULT_ALERT_PREFIX=TEST: "`, then
`systemctl start vault-backup-failed` and `systemctl revert vault-backup-failed`. The watch
has `--prefix`, `--after 0` and `--state` for the same.

To back up now: `systemctl start restic-backups-vault`, as often as you like. A run that fails tries
three times, 5 minutes apart, and stops; the timer comes again at :05 and :35. The alert comes once, until a run was good.

## The repository is made once, by hand

A run never makes it. When a run finds none, or cannot reach it, the run fails and the
phone gets "The password vault's backup failed". First find out where the old one went. Only for a new machine that keeps the
copy, as root on the vault's host: `restic-vault init`.

On the first deploy of such a machine the folder `repo` can be missing, because its disk is
mounted after the folders are made. As root on that machine, before the `init`:
`systemd-tmpfiles --create --prefix=/var/lib/vault-backup`.

## If Yari loses the repository

As root on Yakushi or Aka, stop `vault-pull.timer` and wait for any `vault-pull.service` run to end.
Use `/var/lib/vault-pull/repo` in place of Yari’s repository in step 2. The kit password
works for both. Yakushi has no password for the copy. Check it with `restic --no-cache
--no-lock -r /var/lib/vault-pull/repo check --read-data` before you rely on it.
Both keep old files even after a prune on Yari. Allow for extra space and duplicate packs.
When Yari works again, start `vault-pull.timer`.

## Thin out old copies

Nothing does this by itself: the vault's host must not be able to delete, and Yari does not have the
password. Once a year is enough; `du -sh /var/lib/vault-backup/repo` on Yari shows the size.
First stop `restic-backups-vault.timer` on Aka, and start it again at the end. As root on Yari,
type this, then the password and Enter:

```sh
vault-thin
```

It keeps every copy of the last 30 days, one a day for a year, and one a month from before
that. It only shows what would go, until `--really` is added. **Never use `restic forget`
directly.** Somebody who took over the vault's host could give a new copy a false date to replace a good one.
`vault-thin` stops if a snapshot’s date differs from its arrival on Yari by more than
20 minutes, the time allowed for a backup. A smaller change can still pass. Investigate
the clock and the upload before proceeding. Do not change the files’ times to bypass the check.

Copying or restoring a repository can reset its file times. If the original arrival times
are lost, `vault-thin` can keep refusing to run. This is expected and safe. Leave the
copies in place and watch the disk space.

Someone who controls the vault's host can still send bad copies with honest dates. When thinning
keeps one copy per day, a bad one can replace a good one on a day they controlled that host.
The date check cannot tell whether the contents are good.
