# restic whose `backup` also takes --record-path: the paths that a version names, instead of each file of --files-from-raw. Stock restic names
# every file: 295 562 of them made 39 MB for each version, and listing 309 versions took more than 6 GB (fuji, 2026-12-31).
# Only the name on a version is another one: the files in it lie at the same paths, and every restic reads it.
# When a new restic does not take the patch, the build fails; never leave the patch out without another way to keep the records small.
pkgs:
pkgs.restic.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./restic-record-path.patch ];
  # Its tests run where the checks of this repository do; for fuji they would run in emulation.
  doCheck = pkgs.stdenv.hostPlatform.isx86_64;
})
