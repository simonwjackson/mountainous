# One episode, one writer (guest only)

Private Scryer `949d2d87232f0acfbd14d48e77b04b6c7e0d7320` refuses both
operations. This tests a Linux filesystem precondition, **not** Scryer,
its catalog, crash recovery or the production mounts. Run only with aka as
the x86 builder and enough available memory for the disposable guest:

```sh
timeout 240 nix build --no-link -L --impure --expr 'import ./modules/media/scryer/_tests/media-scryer-sole-writer.nix { pkgs = (builtins.getFlake (toString ./.)).inputs.nixpkgs.legacyPackages.x86_64-linux; }'
```

`RENAME_NOREPLACE` protects the destination only. After preview, both reader
UIDs try to change the bytes, names and ancestors through retained directory
FDs before the writer issues each directory-relative rename. Only a fresh,
single-filesystem tree under a trusted anchor is in scope. No fallback.
Trust requires one serialized writer, no other processes with its UID,
no privileged bypass, writable aliases, shared ancestors or inherited ACLs.
Readers can see recycled content here; this tests integrity, not privacy.

The legacy control shows why chmod in place is insufficient. An old writable
FD still changes the moved inode. In contrast, the custodian copies the
importer's nine bytes into a new inode, checks its size and SHA-256 against
an independent fixture manifest, then publishes only that copy with
`RENAME_NOREPLACE`. The importer changes its donor through a retained FD;
the managed bytes survive. Retrying rejects the same-size digest mismatch
before rename. Neither rejection nor collision deletes the donor.

Real migration still needs a trusted manifest. Stop writers, account for handles and
mappings, copy verified bytes into new private inodes (not links or renames),
then reconcile catalog identities and previews. This costs space and downtime.

Unzen configuration, not live inspection:

- `modules/media/media-placement-unzen.nix` and `modules/media/applications/media-applications.nix`
  select Scryer, not the Arr pair. `scryer:media` (umask 0002) would lose
  direct imports, upgrades, renames and deletes. Download staging is separate.
  Jellyfin (`modules/media/jellyfin/media-jellyfin.nix`) could read with group access but
  not write sidecars or delete media.
- `modules/media/runtime/media-runtime.nix` sets 2775 root:media roots. The gated root
  `media-library-mover@` publishes copies and unlinks sources; DAC alone
  won't stop it. Exclude it or route handoff through the sole writer.
- `modules/media/runtime/_lib/media-storage-layout.nix` merges Basin and a bindfs view at
  `/srv/range/media/tv`. The view forces Sonarr ownership and creates as
  UID 0 by default. Neither that view nor the underlying Towada paths
  (`modules/hosts/unzen.nix`) prove exclusive access or same-mount rename.
