# Protected stale Jellyfin history (off by default)

Use this instead of feeding normal playback changes into the 32-version
[offline guard](media-custody.md#offline-jellyfin-history-guard-check-only).
This detects loss after the fact. It cannot prevent a scan, recover data,
protect keys added later, or detect a loss reversed between checks.

## Operator setup

1. Retain a verified private standalone Jellyfin SQLite backup from **before**
   loss. Never use a copy of just the live DB file. The initializer uses the
   offline guard (no WAL, SHM or journal alongside the backup). Keep backups,
   scope and baseline out of Git, the Nix store and logs.
2. As root, create a fresh `/var/lib/media-history-baseline` (0700) on
   trusted storage. Its only file must be root-owned `scope.json` (0600): a
   nonempty JSON array of reviewed `{ "item": "exact DB ID", "path":
   "/exact/old/path", "history": 4 }` records. Select these three fields
   from the matching custody audit's `stale` entries with positive history.
   Check paths and counts against the backup. This program does not decide
   which items are stale or inspect the media filesystem.
3. As root in a trusted checkout, with umask 077, run once:

   ```sh
   modules/media/jellyfin/media-history-watch.py /var/lib/media-history-baseline --initialize /private/before.db
   ```

   Success creates `baseline.json` (0400, SHA-256 for corruption detection,
   not authentication). Preserve both files. Each is limited to 32 MiB.
   Initialization reads the whole backup but retains only selected identities
   and all columns of every selected UserData row. There is no overwrite,
   reset or rotation. On failure preserve the inputs and any partial file for
   review. Do not replace a baseline to clear an alert.
4. Only after checking the baseline, enable
   `mountainous.features.media-jellyfin.historyWatch.enable` on the Jellyfin
   placement. Unzen opts in with `custodyShows` when Towada is local.
   Requires SQLite WAL with existing
   readable DB, `-wal` and `-shm` files. The service uses a read-only mount,
   `mode=ro`, query-only and a single read transaction, **not** immutable
   mode on the live DB. Its UserData integrity check costs I/O and may delay
   WAL checkpointing. The unit is limited to 90 seconds and 512 MiB.

## Monitor contract

`media-history-watch.timer` runs five minutes after boot then 15 minutes
from completion. Check the timer and `media-history-watch.service` result
**and** `/var/lib/media-history-watch/status.json` (root, 0700 directory,
0600 file). Only this atomic current result and one scratch file are needed.
No paths, keys, users or playback values go into status or alerts.

| Exit | `state` | Meaning |
| --- | --- | --- |
| 0 | `ok` | All protected keys present; identities match. |
| 1 | `alert` | Missing keys or identity drift. Preserve both snapshots and investigate privately. |
| 2 | `unknown` | In progress or incomplete. Check permissions, DB, scope, baseline and space. |

JSON has `version: 1`, `checkedAt` (Unix seconds), and `state`. Completed
checks add integer `protectedKeys`, `missingKeys` and `identityDrift`.
Keys are `(ItemId, UserId, CustomDataKey)`. Drift counts surviving items
with changed path, type, season, episode or TVDB/TMDB identity. Removed items
count as missing keys. New keys and changed playback fields do not alert.

Treat absent, malformed, unsafe, future or stale (>35 minutes) results,
inactive timer, timeout or failed publication as unknown, never healthy.
An old file can survive a write failure. On the opted-in placement,
`media-reliability` polls independently. Only a fresh, private `ok` with
an active timer and successful inactive service clears the fault. A poll
before the first result can therefore fault. The monitor orders itself
after concurrent checks without starting them.

If a check starts during a poll, the monitor can see the previous fresh
`ok` or the temporary `unknown`. With an active timer and an activating
service inside its 90-second monotonic start deadline, it waits up to two
seconds, polling every 100 ms. A successful exit and verified final `ok`
can still earn a clean sample. If the wait expires, the monitor records
pending and polls again next minute. Pending earns no clean-day credit,
opens no incident and does not clear an existing incident. An `unknown`
aged 90 seconds, interrupted service or unverifiable start fails closed.
If the service finishes during the poll, `unknown` requires a second read
of the completed publication; service success alone is not evidence.

All failures share one `media-history-watch` incident. Its onset is the
alert or unknown timestamp, the first stale second for an expired `ok`,
or the observation time for invalid or unavailable evidence. Later polls
do not reset it. Notifications and samples contain no status details.
Investigate the private result locally. There is no automatic repair or
Jellyfin API access.

`checks.x86_64-linux.media-history-watch` runs the synthetic WAL tests.
`modules/media/custody/_tests/media-custody-guard.py` additionally requires bubblewrap, unprivileged
user namespaces, Jellyfin 10.11.6, ffmpeg and 3 GiB free in `/var/tmp`.
Only this disposable network-isolated fixture runs a scheduled library scan.
