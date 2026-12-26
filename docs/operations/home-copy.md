# Get back files that were deleted on the chat server

Fuji keeps two ways back. `modules/storage/home-snapshots/home-snapshots.nix` and
`modules/storage/backup/home-copy.nix` say how and why.

| | Snapshots | Daily copy |
| --- | --- | --- |
| Where | the same disk, `/snapshots` on Fuji | another machine, `mountainous.features.home-copy.store`: Aka |
| When | every 15 minutes, kept two days; the oldest go earlier below 20 GiB free | 10:05 UTC, kept 7 daily and 4 weekly |
| For | a deleted or overwritten tree | a lost disk or machine |
| Not in it | caches, `~/build`, `node_modules`, `target`, `/tmp` | the same |

## From a snapshot

No root is needed. Find the last snapshot from before the accident:

```sh
ls -d /snapshots/home.*/simonwjackson/code/sandbox/<project>
cp -a --reflink=auto /snapshots/home.<time>/simonwjackson/code/sandbox/<project> ~/code/sandbox/
```

## From the daily copy, with Fuji running

As root on Fuji, `restic-home` is restic with the repository and password set:

```sh
restic-home snapshots
restic-home restore <ID> --target /permafrost/restore --include /simonwjackson/code/sandbox/<project>
```

## From the daily copy, with Fuji gone

The password lies encrypted in `secrets/hosts/fuji.yaml`, `home-copy-password`, in this
repository on GitHub. Simon's master key, `~/.ssh/id_ed25519` on Zao, opens it. Without that
key and without Fuji nobody can read the copy. From a checkout on Zao, this lists it on Aka;
put `restore <ID> --target <folder>` in place of `snapshots` to get files:

```sh
nix shell nixpkgs#sops nixpkgs#ssh-to-age -c sh -c '
  SOPS_AGE_KEY=$(ssh-to-age -private-key -i ~/.ssh/id_ed25519) \
    sops -d --extract "[\"home-copy-password\"]" secrets/hosts/fuji.yaml' |
  ssh -F /dev/null root@aka \
    'read -r RESTIC_PASSWORD; export RESTIC_PASSWORD; nix run nixpkgs#restic -- -r /var/lib/home-copy/repo --no-lock snapshots'
```
