# Aka

## `/home/simon/zao-rescue-20261224`: never clear it

263 GiB that were recovered on Zao after the accident of 2026-12-24. For many of these files it is the **only copy**, and it lies on one
machine. Aka's data is RAID0 over two disks, so either disk dying takes all of it. It is no cache and no build output, whatever its names look like.

- Do not delete, move, thin out, compress or "tidy" it, and do not count it as room that can be won when Aka's disk gets short.
- Only Simon decides when it goes, and only after a second copy was made and compared.
- No clean-up may ever cover it. As of 2026-12-27 none does: `place`'s clean-up works in `~/build` alone, and `store-room` and
  `nix-gc` in the Nix store. A new one, or a change that widens one of these to `/home`, has to leave this folder out by name, with a
  test that says so.
- Only the user `simon` may enter it (mode 0700). Keep that: nobody has looked at what private things are in it.

Aka also keeps Fuji's nightly copy, `/var/lib/home-copy` (`docs/operations/home-copy.md`), and the copies of Matrix and the texts. Those
are thinned out only with their own commands.
