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
- **"lacks changes"**: this copy is not the newest. It says how old it is and where the newest is. When
  that machine is lost for good, or you cannot wait: `vault here anyway`. The missing changes are not
  thrown away. When the other machine returns, it puts them aside and your phone says so.

## Changes were set aside

A machine stopped in the middle of a change, or had changes that no other machine has. The app that
made the change was never told that it is saved, so the person most likely did it again. The files are
in `/var/lib/vault-keeper-vault/aside` on that machine. Nothing deletes them and nothing merges them.

To look, start that folder on a computer of your own (vault.md, "Restore it and start it") and compare.
Then delete the folder by hand.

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
6. **The first copy** comes from the stopped server's folder with `vault-keeper import`, as in the VM test.
   The old folder stays until a restore from the new backup was checked.
