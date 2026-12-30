# The password vault on one of several machines

**Not in use for the real vault yet.** Today only `vault-test`, with made-up logins, runs this way.
The real vault runs on Aka as [vault.md](vault.md) says. For the test, type `vault-test` where this
page says `vault`.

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

What `vault here` can answer instead:

- **"has the vault's name and is connected to Tailscale"**: another machine still seems to run it.
  Wait two minutes and try again.
- **"lacks changes"**, **"has started again since"** or **"was online after that"**: another machine has
  newer changes, or may have them. It says how old this copy is. If that machine is only just gone, wait two
  minutes. When it is lost for good, or you cannot wait: `vault here anyway`. The missing changes are not
  thrown away. When the other machine returns, it puts them aside and your phone says so.
- **"have no record of the vault"**: the voters lost their data. Go to the machine it names, or look at
  `vault status` on each one, and type `vault here` where the newest copy is.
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

Take it out of `order`, and delete its certificate and its node `vault-HOST` in Tailscale.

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

When the keepers themselves are the trouble: one Vaultwarden on Aka, as before the move.

1. Bring the vault to Aka: `vault here` there (or `vault here anyway`, see above).
2. Stop the keepers, Aka's last, each with `systemctl stop vault-keeper-vault`: on Fuji, on Yari, on Aka. Aka
   stops in order, so its copy has everything. A restart of a machine starts its keeper again, so do the
   last step soon.
3. Take the copy and look at it. As root on Aka:

```sh
set -eu; umask 077
C=$(systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*json')
K=$(systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*/bin/vault-keeper')
mkdir -p /var/lib/vault-back/data
$K copy $C /var/lib/vault-back/data
vault-serve /var/lib/vault-back 8333
```

   `ssh -L 8333:127.0.0.1:8333 root@aka` on your own computer, then <https://localhost:8333>. Ctrl-C ends it.
4. Put it in its place:

```sh
rm -f /var/lib/vault-back/data/local-key.pem /var/lib/vault-back/data/local-cert.pem
[ ! -e /var/lib/vaultwarden ] || mv /var/lib/vaultwarden "/var/lib/vaultwarden.before-$(date +%s)"
cp -a /var/lib/vault-back/data /var/lib/vaultwarden
chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
```

5. Delete the nodes `vault-aka`, `vault-yari` and `vault-fuji` in Tailscale, so that the name is free, and switch
   Aka to a configuration that has the layer `vault` and no `vaultKeepers.vault`, and Yari and Fuji to one without
   the keeper. The proxy joins as `vault`, with a new certificate and a new address. Laure needs one new share.

## Before the real vault moves in

Nobody has done these yet. A fresh reviewer looks first.

1. **The node `vault` in Tailscale.** A keeper refuses to start while another machine has the name. So the
   proxy on Aka stops and its node is deleted. That also ends the copy of its key on Unzen. The credential
   that the keepers use can delete it. The address changes, the name does not.
2. **Shares.** Each machine has a node of its own, `vault-aka`, `vault-yari` and `vault-fuji`. A person in
   another tailnet needs a share of each one, once.
3. **The certificate.** Take the one of the proxy along (`/var/lib/tsnet-proxy-vault/tailnet/certs`), because
   Let's Encrypt makes only five a week for one name.
4. **`vault-invite`** is ready. With a keeper it runs only on the machine that holds the vault, and the
   invitation goes through the vault's address, so it waits for a copy as every change does.
5. **The backup** is ready. Once `mountainous.vaultKeepers.vault` exists, the same timer on Aka sends Aka's own
   copy (`vault-keeper export`), whoever holds the vault. It fails when that copy lacks a saved change, when the
   voters do not answer, or when the keeper on Aka does not run; the two alerts of `vault-backup` follow.
   Without Oracle it fails in any case, because the store is on Yari. Start it once by hand right after the
   move: `systemctl start restic-backups-vault`.
6. **The units that a switch watches.** `mountainous.switch.units` in `modules/hosts/aka.nix` names
   `vaultwarden.service` and `tsnet-proxy-vault.service`. They leave that list **in the same commit** that stops
   them. Else every later `fleet switch` of Aka undoes itself. Each machine that gets the keeper has
   `vault-keeper-vault.service` in its list from that commit on.
7. **The first copy** comes from the stopped server's folder with `vault-keeper import`, as in the VM test. Then
   type `vault here` on Aka: the voters do not know the vault yet, so nobody starts it unasked.
8. **The old folder** gets another name, `/var/lib/vaultwarden.before`, in the same step. Then an older generation
   of Aka starts no second server, and its backup fails and does not send old data as new. It stays until
   a restore from the new backup was checked.
