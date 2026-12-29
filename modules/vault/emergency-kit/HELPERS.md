# What a helper sets up on aka

The tool runs as `simon` and fetches four things by itself, besides the vault itself (`bw`). Each comes from one small
program in the folder `sources`, next to `kit.py`. It gets no input and no arguments, writes
the thing to stdout, and ends with 0. When it cannot, it ends with another number. The tool
throws its stderr away. None of them may write a secret to a file or print one to stderr.
When one fails, the window names it and offers to try again.

`KIT_SOURCES=/other/folder` uses another folder.

| Program | Writes to stdout | Needs |
| --- | --- | --- |
| `sources/vault-repo` | a tar of the restic repository | root on aka: the folder is `0700 vault-pull` |
| `sources/vault-password` | the password of the copy, one line | the agents' key on unzen, through `scripts/secret-value` |
| `sources/main-key` | `~/keys/zao-master-key.age`, as it is | nothing |
| `sources/vault-guide` | `docs/operations/vault.md` | a copy of the file |

## vault-repo

The tar holds only `config`, `keys`, `snapshots`, `index` and `data`, at its top. Anything
else is refused. Keep this order: a pull that runs at the same time puts snapshots in place
last, so when they are read first, all that they need is there.

```sh
#!/bin/sh
exec /run/wrappers/bin/sudo -n -u vault-pull /run/current-system/sw/bin/vault-kit-repo
```

It needs this in aka's configuration (`modules/vault/vault-pull.nix` has it):

```nix
environment.systemPackages = [ (pkgs.writeShellScriptBin "vault-kit-repo" ''
  exec ${pkgs.gnutar}/bin/tar -C /var/lib/vault-pull/repo -cf - config keys snapshots index data
'') ];
security.sudo.extraRules = [ {
  users = [ "simon" ];
  runAs = "vault-pull";
  commands = [ { command = "/run/current-system/sw/bin/vault-kit-repo \"\""; options = [ "NOPASSWD" ]; } ];
} ];
```

The rule gives simon
read access to the locked repository and nothing else.

## vault-password

`secrets/hosts/unzen.yaml` is encrypted, so a copy of it and of `scripts/secret-value` may lie
beside the tool. `simon` on aka must be able to log in to `simon@unzen` without a question.

```sh
#!/bin/sh
cd "$(dirname "$0")/../from-mountainous" && exec ./scripts/secret-value secrets/hosts/unzen.yaml vault-backup-password
```

## main-key

```sh
#!/bin/sh
exec cat "$HOME/keys/zao-master-key.age"
```

The tool refuses a key that is not locked with a passphrase.

## vault-guide

```sh
#!/bin/sh
exec cat "$(dirname "$0")/../from-mountainous/docs/operations/vault.md"
```

Refresh `from-mountainous` before each renewal, so the guide is today's and a changed password
is found:

```sh
cd <a checkout of mountainous, main-candidate>
rsync -aR docs/operations/vault.md scripts/secret-value secrets/hosts/unzen.yaml simon@aka:.local/share/emergency-kit/from-mountainous/
```

## The computer

`./setup` needs Nix. The window needs a Wayland display: `waypipe ssh simon@aka` gives one.
`bw` needs user namespaces and the tailnet, to reach the vault.
