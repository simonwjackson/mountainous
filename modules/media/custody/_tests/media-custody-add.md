# Jellyfin 10.11.6: a file report can remove other history

`POST /Library/Media/Updated` accepted a single new file. It did **not** limit
reconciliation to that file. Do not substitute it unconditionally for
`/Library/Refresh` after handoff. Neither preserves all missing items.

Run `python3 modules/media/custody/_tests/media-custody-add.py` on aka with the history fixture's
PATH and Jellyfin 10.11.6. Pass one or more labels below to select cases.
Each starts a fresh server inside bubblewrap, with loopback only, generated
MP4s and scratch under `/var/tmp`. Real-time monitoring is off. The fixture
sets `LibraryMonitorDelay` to 2 seconds instead of 60 to bound the test.

After indexing, two users seed history on each item. The test renames the
videos out of the libraries, leaving directories and metadata. It places a
new file, waits four seconds and checks all old IDs and complete `UserData`
rows immediately before the action. `created` sends only:

```json
{"Updates":[{"Path":"/probe/before/Local Signals/Season 01/Local Signals S01E02.mp4","UpdateType":"Created"}]}
```

The path varies by case. After 16 half-second task samples, every reported
file appeared at its exact path in recursive Items. Every static stream
returned HTTP 200 and matched all 10,942 bytes. Neither no-report control
found the new file. `RefreshLibrary` stayed Idle with unchanged last end
time for controls and file reports. Full scans advanced that timestamp.

## Observed unchanged rows by missing item

A and B are Local Signals S01E01 in separate TV libraries, with the same
TVDB identity but distinct Jellyfin series IDs. C is Separate Signals in
B's library, a third series ID. D is an old movie in a movies library.
Zero means both the path and every history row for that old ID disappeared.

| Case | New file | A /4 | B /4 | C /4 | D /2 |
|---|---|---:|---:|---:|---:|
| same:none | A's S01E02 | 4 | 4 | 4 | 2 |
| same:created | A's S01E02 | 0 | 4 | 4 | 2 |
| season:created | A's S02E01 | 0 | 4 | 4 | 2 |
| show:created | New show in A's library | 0 | 4 | 4 | 2 |
| movie:created | New movie directory | 4 | 4 | 4 | 0 |
| same:full | A's S01E02 | 0 | 0 | 0 | 0 |
| moved:none | Replacement B | 4 | 4 | 4 | 2 |
| moved:created | Replacement B | 4 | 0 | 0 | 2 |
| moved:full | Replacement B | 0 | 4 | 4 | 0 |

For `moved`, the same virtual library switches from `/probe/after` to
`/probe/after/simon` without scanning. The replacement copies B's NFOs.
An immediate file report grouped it under **simon** and removed both old
parent histories. The full scan grouped it under **Local Signals**. It hid
B and C from recursive Items but retained their rows on the original IDs.
That does not imply that users can access or resume them.

After that full scan, a second add (S01E02, file report only) preserved
**8/8** detached rows, kept S01E01's ID and used its Local Signals series
ID. The second stream also matched exactly. This is not a reason to run a
preparatory scan: it already lost A and D. These checks cover this topology
and wait interval, not later scheduled work or any production server.
