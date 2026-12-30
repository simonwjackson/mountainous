# The password vault on one of several machines

The household's vault runs this way from the day that "Move the real vault in" was done. `vault-test` is the same
with made-up logins: type `vault-test` where this page says `vault`. Backups, restore and accounts: [vault.md](vault.md).

The vault runs on one machine at a time, always at the same address. When that machine is gone,
another one takes over by itself in about a minute.

| | |
| --- | --- |
| May run it, the preferred one first | Aka, Yari, Fuji |
| Vote on who runs it | Rakku, Yari, Fuji. Two of the three must answer |
| Your phone hears | a stand-in or a voter away for 6 minutes, changes on one machine alone for 5, saves that fail for 1 |
| Copies | the machine that runs it sends each change to the others before the app hears "saved" |
| Fuji | no web page there, and it gives the vault back as soon as Aka or Yari is ready |
| Settings | `modules/vault/vault-keeper.nix`; why there is one writer: `modules/vault/_packages/vault-keeper/README.md` |

## See how it is

On Aka, Yari or Fuji:

```sh
vault status
```

It says who runs the vault, what is saved, and which machines could take over.

## Move it

```sh
vault move yari     # to a machine
vault here          # to this one
```

People notice a pause of a few seconds. The vault stays where it is until somebody moves it, or
until its machine is gone. Only Fuji sends it away by itself.

Restarting or updating a machine needs no move first: the vault waits a minute for its machine,
and then another one takes over.

## Oracle is away and the vault does not answer

Yari and Fuji are both at Oracle. Without them there is no majority, so the vault stops within
half a minute, also on Aka. On Aka, type:

```sh
vault here
```

It cuts the other machines off in Tailscale and starts the vault on Aka. This needs the internet at
home, because Tailscale has to agree.

**When Oracle returns, do nothing.** Yari and Fuji do not start the vault: Tailscale tells them that
it was started by hand. Within some seconds the voters know Aka as the machine that runs it, the
others take a fresh copy, and your phone says that all is back to normal.

Type it when the vault has stopped. It is not at once ready to start: until Tailscale has noticed that Yari and Fuji are
gone it says no. In the rehearsal it said yes about a minute and a half after they went.

What `vault here` can answer instead:

- **"is on aka already"**, and the voters do not answer: Aka held it and has not stopped yet. Type it again after half a
  minute.
- **"has the vault's name and is connected to Tailscale"**: another machine still seems to run it.
  Wait two minutes and try again.
- **"lacks changes"**, **"has started again since"** or **"was online after that"**: another machine has
  newer changes, or may have them. It says how old this copy is. If that machine is only just gone, wait two
  minutes. When it is lost for good, or you cannot wait: `vault here anyway`. The missing changes are not
  thrown away. When the other machine returns, it puts them aside and your phone says so.
- **"have no record of the vault"**: the voters lost their data. Go to the machine it names, or look at
  `vault status` on each one, and type `vault here` where the newest copy is.
- **"an import was refused here"**: an `import` on this machine did not go through, so its copy may be the older one.
  Follow "A second try" below. `anyway` does not go past that.
- **"is older than the vault"**: update this machine first. Nothing goes past that, also not `anyway`.

## Changes were set aside

Your phone says so when a machine has changes that the running vault does not have. **Somebody may have been
told that they are saved.** It happens after `vault here anyway`, or when a machine stopped in the middle of a
change. Nothing deletes these folders and nothing brings the changes back by itself.

They lie on the machine that the message names, in `/var/lib/vault-keeper-vault/aside`:

- `copy-TERM-NUMBER`: a whole copy, with all that was saved up to then.
- `live-TERM-TIME`: what the server worked on when it stopped. The last change in it may be half told.

To look, as root on that machine, with the folder's name in the place of `NAME`:

```sh
mkdir -m 700 /var/lib/vault-look
cp -a /var/lib/vault-keeper-vault/aside/NAME /var/lib/vault-look/data
vault-serve /var/lib/vault-look 8333
```

Then on your own computer `ssh -L 8333:127.0.0.1:8333 root@MACHINE`, open
<https://localhost:8333>, sign in, sort by the date of change, and type what is missing into the running
vault. After that delete `/var/lib/vault-look` and the folder in `aside`: both hold the vault.

## Update Vaultwarden

A machine with an older version never takes a vault that a newer one has written. So update the
machines that wait first, and the one that runs the vault last. `vault status` shows a machine that
is behind.

## Another voter

One more voter alone does not help: with four, still only one may be away. So add two.

1. On the new machine make its key, and put what it prints into `modules/vault/_certificates/HOST.crt`:
   `vault-certificate HOST ADDRESS /var/lib/vault-keys` (`modules/vault/_lib/certificate.sh`; on a machine
   with a tmpfs root, the folder under its persistent volume).
2. Add its address to `machines`, and switch the voters that exist, one after the other. Now they trust it.
3. On a voter: `vault-voters member add HOST --peer-urls https://ADDRESS:2380`.
4. Add it to `voters` and to `newcomers`, give the host the layer `vault-voter`, and switch it first and
   the others after it.
5. `vault-voters endpoint status --cluster -w table` shows it with the same raft index as the others.
   Then do the second one.

A voter that lost its disk comes back the same way, after `vault-voters member remove ID`.

## A machine is given up

1. When it holds the vault: `vault move OTHER`.
2. On it, as root: `systemctl stop vault-keeper-vault`, then `vault leave`. That deletes its node in Tailscale and
   puts its copy into `/var/lib/vault-keeper-vault/left-DATE`.
3. Take it out of `order` and `layers`, delete its certificate, and switch all machines.

When it is lost: delete its node `vault-HOST` in Tailscale's admin console, then step 3.

## A machine is stolen or somebody else was root on it

It has a copy of the whole vault. The passwords in it are encrypted with each person's master password, which
is not on it. These things it has in the clear, so change them in this order:

1. **Its nodes in Tailscale**: delete `HOST` and `vault-HOST` in the admin console. It is cut off at once.
2. **Tailscale's credential**: `/run/secrets/tailscale-oauth-*` can manage every node of the tailnet. Revoke
   that OAuth client in the admin console, make a new one, and put it into `secrets/fleet.yaml`.
3. **Its certificate**: delete `modules/vault/_certificates/HOST.crt`, take it out of `order` (and `voters`),
   and switch the other machines. Until then it can read and write the voters and the copies, from inside the
   tailnet only.
4. **Its SSH host key** opens its secrets in this repository: take it out of `.sops.yaml` and change what it
   could read. On Aka that is the backup's password too: make a new repository with a new one.
5. **The key that signs logins**: with it somebody can act as a person without a password, and could change or
   delete what is there. On the machine that runs the vault, as root: `vault new-key`. The vault is away
   for some seconds, and everybody has to sign in again.
6. **Master passwords**: whoever has a weak one changes it, and changes the passwords in the vault that matter
   most: the old copy opens with the old master password for ever.

Unzen has an old copy and the old identity. It stays off, or masked as `vault.md` says ("Unzen comes back").

## Back to the plain server

When the keepers themselves are the trouble: one Vaultwarden on Aka, as before the move. The vault is away from
step 2 to step 6. `MOVE` is the commit that moved the vault in.

1. In a checkout of this repository, build the way back first:

```sh
git revert --no-edit MOVE
git push git@github.com:simonwjackson/mountainous.git HEAD:refs/heads/main-candidate
python3 modules/fleet/switch/fleet.py switch aka $(git rev-parse HEAD) --prepare
```

2. On Aka: `vault here` (or `vault here anyway`, see above). Then stop the keepers, Aka's last: on Fuji, on Yari,
   on Aka, as root: `systemctl stop vault-keeper-vault`. Aka stops in order, so its copy has everything.
   Your phone then says that changes were set aside on Aka. That belongs to this: somebody saved while the others had
   stopped already, and was not told that it is saved. Go on. `vault leave` in step 5 keeps that folder in `left-DATE`.
3. As root on Aka, take the copy and look at it:

```sh
umask 077
mkdir -p /var/lib/vault-back/data
vault copy /var/lib/vault-back/data
vault-serve /var/lib/vault-back 8333
```

   `ssh -L 8333:127.0.0.1:8333 root@aka` on your own computer, then <https://localhost:8333>. Ctrl-C ends it.
4. As root on Aka, put it in its place. The proxy gets a new identity, because Tailscale does not know the old one
   any more; the drop-in lets it start without one, until the next start of the machine. It keeps the certificate.

```sh
rm -f /var/lib/vault-back/data/local-key.pem /var/lib/vault-back/data/local-cert.pem
[ ! -e /var/lib/vaultwarden ] || mv /var/lib/vaultwarden "/var/lib/vaultwarden.old-$(date +%s)"
cp -a /var/lib/vault-back/data /var/lib/vaultwarden
chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
P=/var/lib/tsnet-proxy-vault
mkdir -p $P
[ ! -e $P/tailnet ] || mv $P/tailnet "$P/tailnet.old-$(date +%s)"
mkdir -p $P/tailnet/certs
cp /var/lib/vault-keeper-vault/tailnet/certs/* $P/tailnet/certs/
chown -R tsnet-proxy:tsnet-proxy $P
mkdir -p /run/systemd/system/tsnet-proxy-vault.service.d
printf '[Unit]\nConditionPathExists=\n' >/run/systemd/system/tsnet-proxy-vault.service.d/sign-up.conf
```

5. As root on Fuji, on Yari and on Aka, Aka last: `vault leave`. It deletes the machine's node in Tailscale, so that
   the name is free, and puts its copy aside. It waits up to some minutes until Tailscale has noticed that the keeper
   stopped. **The last one must say "the voters have no record of the vault any more".** When it says something else,
   type it there again after 20 seconds: with a record the vault cannot be moved in again later.
6. From the checkout, Aka: `python3 modules/fleet/switch/fleet.py switch aka $(git rev-parse HEAD)`
7. As root on Aka:

```sh
systemctl is-active vaultwarden tsnet-proxy-vault
rm -r /run/systemd/system/tsnet-proxy-vault.service.d
systemctl daemon-reload
systemctl start restic-backups-vault
```

8. Sign in with an app. Then delete `/var/lib/vault-back`, and switch Yari and Fuji. The name is the same, the address
   in the tailnet is new, and Laure needs one new share.

## Move the real vault in

The commit that does it is on the branch `vault-move`. The vault is away from step 4 to `vault here` in step 5, some
minutes. Until `vault free` nothing of the old server has changed: to stop before that, switch Aka back to the
system from before (`fleet.py switch aka --system /nix/store/…`), and the old server runs again.

After it, each machine has a node of its own in Tailscale: `vault-aka`, `vault-yari`, `vault-fuji`. The address
changes, the name does not. A person in another tailnet needs a share of each one, once.

Before it begins, tick this, or do not begin:

- [ ] `fleet switch` checks the votes: `grep -c 'missing=$(votes_missing)' modules/fleet/switch/machine.sh` in the checkout says 1.

1. Land the commit, and in a checkout of it bring the systems to Yari and Aka:

```sh
python3 modules/fleet/switch/fleet.py switch yari COMMIT --prepare
python3 modules/fleet/switch/fleet.py switch aka COMMIT --prepare
```

2. As root on Aka, one more backup, and then none until the move is done. The last line must say `success`. With
   `start-limit-hit` (a system from before January 2027 refuses a fourth start in 80 minutes):
   `systemctl reset-failed restic-backups-vault`, and once more. The same holds for step 7:

```sh
systemctl start restic-backups-vault
systemctl stop restic-backups-vault.timer
systemctl show -p Result --value restic-backups-vault
```

3. Switch Yari, with the claim `vault-votes` in Forgerie; give it back when the switch has ended. The old vault goes on.
   Aka needs one other machine for a second copy, and that is Yari. Fuji comes last, in step 8.

```sh
python3 modules/fleet/switch/fleet.py switch yari COMMIT
ssh root@yari 'vault-voters endpoint health --cluster && vault status'    # three healthy, and no record of the vault
```

4. Stop the old server first, as root on Aka: before the switch, never during its trial. From here the vault is away.

```sh
systemctl stop tsnet-proxy-vault vaultwarden
```

   Then `python3 modules/fleet/switch/fleet.py switch aka --system /nix/store/…`, and wait until the command says that it is
   confirmed. Give the system that `--prepare` named in step 1 ("built in … s: /nix/store/…"), not COMMIT: with COMMIT it
   builds first, which took 5 minutes once, and the vault would be away for that long too.
   The old server and its proxy are gone then. **When it went back instead**, nothing of the old server has changed, but
   look whether it runs: `systemctl is-active vaultwarden tsnet-proxy-vault`. If not:
   `systemctl start vaultwarden tsnet-proxy-vault`.
5. As root on Aka, count what is there, and write it down. Take no count from before:

```sh
T=$(mktemp -d); mkdir $T/old $T/new    # counted in copies: nothing else opens the vault's own files
count() { nix shell nixpkgs#sqlite -c sqlite3 "$1/db.sqlite3" "select 'accounts', count(*) from users union all select 'items', count(*) from ciphers union all select 'folders', count(*) from folders union all select 'attachments', count(*) from attachments union all select 'sends', count(*) from sends"; }
cp /var/lib/vaultwarden/db.sqlite3* $T/old && count $T/old
```

   Then the move, in the same shell. The first line must say `inactive` twice. The rest is one command: what fails stops it.

```sh
systemctl is-active vaultwarden tsnet-proxy-vault
systemctl stop vault-keeper-vault &&
  vault import /var/lib/vaultwarden /var/lib/tsnet-proxy-vault/tailnet/certs &&
  systemctl start vault-keeper-vault &&
  vault free &&
  vault here &&
  vault status
```

   Count again at once: `vault copy $T/new && count $T/new; rm -r "$T"`. No number may be smaller; a bigger one is
   something that an app has saved since.

   `import` works on a copy, so the old folder stays as it was. `free` deletes the old proxy's node in Tailscale, when
   Tailscale has noticed that it is gone. `here` starts the vault: the voters do not know it yet, so nobody else does.

   **A second try.** When the move was broken off after `import` and the old server ran again, Aka still has the copy
   from the first try, without what was saved since. As root on Aka, before the command above:

```sh
systemctl stop vault-keeper-vault && vault leave
```

   It must say "the voters have no record of the vault any more"; if not, type it again after 20 seconds. Without this
   `import` refuses. **Do not type `vault here` before the new `import`:** the keeper does not know that its copy is the old
   one, and tries to start it. Only the old proxy's node, which still has the name, stops it then ("another machine in
   Tailscale has the name vault"). If `here` was typed too early and step 5 now says that another machine has a newer
   copy, type `vault here anyway` on Aka. Never type `here` on the other machine.
6. Sign in with an app, and save something. `vault status` names Yari as ready. Go on only then. Fuji is away until step 8;
   after 6 minutes your phone says that it has no fresh copy.
7. As root on Aka, the first backup from the new copy, which must say `success`, and the old folder out of the way.
   Then an older generation of Aka starts no second server:

```sh
systemctl start restic-backups-vault
systemctl show -p Result --value restic-backups-vault
systemctl start restic-backups-vault.timer
mv /var/lib/vaultwarden /var/lib/vaultwarden.before
```

   It stays until a restore from a new backup was checked.
8. Switch Fuji, once Yari is ready. It is the chat server, so its switch is fleet's: `forgerie-update`, with the claim
   `vault-votes` and the same COMMIT. Fuji votes, and so does Yari: never both at once. After it:

```sh
ssh root@fuji 'vault-voters endpoint health --cluster && vault status'    # three healthy, and Yari and Fuji are ready
```

9. **`vault-invite`** runs only on the machine that holds the vault from now on. **The backup** is Aka's own copy,
   whoever holds the vault. It fails when that copy lacks a saved change, when the voters do not answer or when Aka's
   keeper does not run. Without Oracle it fails in any case, because the store is on Yari.
