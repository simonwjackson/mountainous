# The password vault: restore, accounts, updates

The vault is Vaultwarden on Unzen, at `https://vault.hummingbird-lake.ts.net`, on the tailnet
only. Every three hours Unzen sends an encrypted copy to Yari, an Oracle server.
`modules/vault/vault.nix`, `vault-backup.nix` and `vault-watch.nix` say how and why.

| | |
| --- | --- |
| Copy | Yari, `/var/lib/vault-backup/repo`, a restic repository; this page lies beside it |
| Runs | 00:35 UTC and every three hours: `restic-backups-vault.timer` on Unzen |
| Password | the recovery kit; also sops, `secrets/hosts/unzen.yaml`, `vault-backup-password` |
| In it | logins, attachments, Sends, the server's keys and settings, the tailnet identity of `vault` |
| Kept | every copy. Unzen can add one and never delete one |

The logins inside a copy are encrypted once more, with each person's master password. A
restore without the master password shows nothing.

## Everything at home is gone

You need the recovery kit and any computer with Docker or Nix. You need no machine at home, no
Zao, no sops and no SSH key from before.

### What the kit must hold

1. The password of the copy (`vault-backup-password`).
2. The way into Yari, at least one of:
   - **Oracle**: the sign-in for the Oracle Cloud account that owns Yari (account name, user,
     password, second factor or its recovery code), and the login password of the machines
     (`root` and `simon` have the same one).
   - **Tailscale**: the sign-in for the account that owns the tailnet (with its second factor
     or recovery code), and an SSH private key that Yari accepts.
3. Each person's email address and master password for the vault, and the recovery code of
   their two-step login if they use one.
4. This page, on paper.

### 1. Get into Yari

**With Oracle.** This is the only way when Tailscale and every SSH key are lost: Yari answers
SSH on the tailnet only.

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

### 3. Restore it

With Nix. The first command asks for nothing: type the kit's password and press Enter.

```sh
nix run github:simonwjackson/mountainous/main-candidate#vault-restore -- ./repo ./vault
nix run github:simonwjackson/mountainous/main-candidate#vault-serve -- ./vault
```

With Docker:

```sh
docker run --rm -it -v "$PWD:/w" restic/restic -r /w/repo --no-lock \
  restore latest:/var/lib/vault-backup-dump --target /w/vault
docker run --rm -p 127.0.0.1:8222:80 -v "$PWD/vault/data:/data" \
  -e SIGNUPS_ALLOWED=false vaultwarden/server:$(cat vault/vaultwarden-version)
```

Yari has `vault-restore` and `vault-serve` installed, so both also work there with no download.

### 4. Read the passwords

Open <http://localhost:8222> on the same computer and sign in with the email address and the
master password. To take everything out: Tools, Export vault. Do that for each person.

To run the vault for the household again, install a new host from this repository with the
`vault` layer, put `vault/data/` in `/var/lib/vaultwarden` (owner `vaultwarden`) and
`vault/tailnet-identity/` in `/var/lib/tsnet-proxy-vault/tailnet` (owner `tsnet-proxy`)
before the first start. The apps then find it at the same address. Never run two servers with
the same tailnet identity.

## Only Unzen's vault is broken

As root on Unzen; `restic-vault` is restic with the repository and the password set.

```sh
restic-vault snapshots
restic-vault restore <ID>:/var/lib/vault-backup-dump --target /var/lib/vault-restore
systemctl stop restic-backups-vault.timer vaultwarden
mv /var/lib/vaultwarden /var/lib/vaultwarden.before
cp -a /var/lib/vault-restore/data /var/lib/vaultwarden
chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
systemctl start vaultwarden restic-backups-vault.timer
```

Look at the vault with an app, then remove `/var/lib/vault-restore` and
`/var/lib/vaultwarden.before`. Both hold the vault.

## Prove that a copy restores

As root on Yari. It reads the copy and writes only the new folder:

```sh
vault-restore /var/lib/vault-backup/repo /permafrost/vault-drill
vault-serve /permafrost/vault-drill 8333
rm -r /permafrost/vault-drill
```

## Accounts

Sign-up is closed and there is no admin page. To let somebody make an account, as root on
Unzen: `vault-invite <email>`. The vault is away for a few seconds, twice. The person opens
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
nix eval --raw .#nixosConfigurations.unzen.config.services.vaultwarden.package.version
nix build .#checks.x86_64-linux.{vault,vault-backup}
```

When the version is still the old one, nixpkgs does not have the new one yet; it took less
than two days for 1.38.0. Land it and deploy Unzen and Yari. Before the deploy, make a copy on
Unzen: `systemctl start restic-backups-vault`.

An update can change the database so that the version before cannot read it. To go back, use
the generation before **and** the copy from before the update.

## Alerts

| The phone says | It means | Who says it |
| --- | --- | --- |
| The password vault is down | no answer over the tailnet for 15 minutes | Yari, `vault-watch` |
| The password vault is open to strangers | sign-up is not refused | Yari, `vault-watch` |
| The password vault needs an update | a newer release is out | Yari, `vault-watch` |
| Failed services on unzen | a backup failed three times, if it names `restic-backups-vault` | Beszel |
| No new vault backup from unzen | the newest copy is older than 7 hours; asked at 03:30 and 15:30 UTC | Yari, `vault-backup-fresh` |

All of them go through ntfy on Rakku, at home. When the whole home is offline, no alert
arrives until it is back.

To back up now: `systemctl reset-failed restic-backups-vault; systemctl start
restic-backups-vault`. Without the reset, systemd refuses a fourth start in two hours.

## The repository is made once, by hand

A run never makes it. When a run finds none, or cannot reach it, the run fails and Beszel
reports it. First find out where the old one went. Only for a new machine that keeps the
copy, as root on Unzen: `restic-vault init`.

## Thin out old copies

Nothing does this by itself: Unzen must not be able to delete, and Yari does not have the
password. Once a year is enough; `du -sh /var/lib/vault-backup/repo` on Yari shows the size.
As root on Yari, not within five minutes of a run, type this, then the password and Enter:

```sh
vault-thin
```

It keeps every copy of the last 30 days, one a day for a year, and one a month from before
that. It only shows what would go, until `--really` is added. **Never use `restic forget`
directly.** Somebody who took over Unzen could send copies with dates in the future, and those
push the good ones out; `vault-thin` stops at such a date.
