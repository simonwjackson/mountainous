# Unzen import custody

Apply `scryer-import.patch` **after** `scryer-nzbfast.patch`. Before switching,
back up Scryer and Jellyfin including their WAL state. Keep one Scryer writer.
Test `scryer-application` with
`--lib nzbfast_`. Run `media-custody-test.py` beside `media-custody.py`.

## Review only

As root, run `python3 media-custody.py /path/to/media-scryer-common.py audit`
with umask 077 and redirect stdout to a private report. The audit never opens
a writable connection. Pause library writes for a consistent cross-service
snapshot. Do not use a missing path or an old report to authorize deletion.

* `staging` distinguishes a matching checkpoint path from a name-only hint.
  Neither proves that a folder has not been reused. Existing settled jobs
  are not replayed. Failed nzbfast jobs never authorize payload removal.
  Imported jobs do not authorize a directory sweep. Recovery donors and their
  journal and manifest stay on disk, including after checkpoint recovery.
  Unknown content, legacy staging and incomplete packs need
  review against original job identity, library owner and exact file evidence.
* On restart, inspect interrupted automatic imports in failed history. A
  `finalizing` transfer may already have landed; compare every artifact,
  destination size, ownership and exact mappings first. Use native retryImport
  only on a verified, still available job. Never resubmit a download. Durable
  retry claims recover separately. The execution retry limit is per tracked
  instance, not a wall-clock guarantee across restarts or service outages.
* `stale` contains old Jellyfin IDs, counts of UserData rows, and possible
  exact-path-tail matches with equal kind and episode numbers. These are
  proposals only. Check ownership, provider IDs, playability and all users'
  history before changing library roots. Preserve both IDs and a backup of
  `UserData` until played, favorite, play count, last played and resume values
  have been compared for every user. Do not merge conflicting progress or
  remove old items with DELETE. No history or library changes run here.
* `missingMappings` is not a download list. Never borrow another owner's
  episode even when the provider ID matches.

## Jellyfin deletion boundary

**Check only.** No plugin installation, listener, recovery timer or CLI route.
Run `checks.x86_64-linux.media-custody` to compile both controller signatures
and exercise the single-episode session against disposable fixtures.

The MVC filter requires an authenticated non-API-key user with delete rights,
one episode and one delete path. The helper checks primary roles, provider ID,
numbering, library, current file and monitored parents. It pins the inode on
one connection, returns a one-use preview, saves every UserData key, publishes
a hold, then calls `setEpisodeMonitored(false)` and verifies the persisted
state. The controller may run only after `ready`. This is a machine preview,
not a user-facing confirmation dialog.

On NoContent, require the original descriptor to report zero links and both
path and Jellyfin item to be absent. A rename, interrupted connection, changed
mapping or lost suspension keeps the hold. Never replay deletion. A confirmed
refusal with the original target intact restores the previous episode setting.
Recheck parents: Scryer `apply_episode_monitoring_change` can enable a title
and collection when enabling an episode. `recover_sessions` retries only
verified restorations, at most five times. Supply Unix seconds and inspect
`custody-alerts.json` for `retry` and `review`. Lost pre-admission responses
require review. Keep `session-<ID>.json` and `jellyfin-<ID>.json` private.

Block activation until a disposable native Scryer service proves acquisition
and outstanding job behavior, and a Jellyfin host proves the complete MVC
path and exact delete paths. Monitoring alone is not a transaction with queue
dispatch. The descriptor detects same-filesystem renames, not copy-and-unlink
moves. A path replacement race remains between preview and Jellyfin's own
path-based delete. A production listener needs trusted peer enforcement,
a recovery scheduler and alert delivery. The fixture does not provide them.

## Operator recovery and non-Jellyfin requests

For explicit requests outside these controller actions, use the manual path.
Do not infer intent from missing files, scans or upgrades. This path does not
intercept Scryer UI deletions. Never expose the helper directly as a webhook.

Run `python3 media-custody.py /path/to/media-scryer-common.py ACTION` with one
JSON object on stdin: `{"libraryId":"…","titleId":"…","episodeId":"…","eventId":"…"}`.
Use a unique stable event ID per exact scope; `episodeId:null` only for explicit
whole-title or movie deletion. For a pack attest each requested episode before
starting. Wait for `intent` to succeed before the destructive operation.
On confirmed success send `success` with identical scope; it checks ownership,
uses native setEpisodeMonitored or setTitleMonitored and verifies the result.
An absent title cannot be changed; keep its hold for review. Use `failure` only
on confirmed failure and `request` only for an explicit new request. Ambiguous
results stay held. After interruption replay the same event. Pending and
successful holds are published atomically to `/var/lib/media-pipeline/deletion-holds.json`.
Releasing a hold does not itself enable monitoring or start acquisition.

## Offline Jellyfin reconciliation

The planner accepts a **complete** custody audit on stdin and a standalone,
consistent Jellyfin SQLite backup from the same point in time. Never give it
a running database, a filtered report or an untrusted plan. Output includes
private history fields. Use a private directory and umask 077.

```sh
python3 media-custody-reconcile.py before.db /srv/range/media/tv <before.json >plan.json
python3 media-custody-reconcile.py after.db /srv/range/media/tv --verify plan.json <after.json
```

It opens the backup read-only and immutable. It never calls Jellyfin. Exact
owner-path insertion, season, episode, a matching TVDB or TMDB episode ID,
no conflicting provider ID, and a unique primary binding are required.
A season/episode-only match is protected. For each `(UserId, CustomDataKey)`,
compare every column except `ItemId`. Preserve both complete rows. A missing
or different destination row blocks the item. No maximum play count, newest
resume position, or favorite flag is silently selected. There is no supported
lossless per-key import in this plan.

**Operations are proposals only.** Any protected item or incomplete TV audit
blocks the whole batch. Jellyfin can rescan siblings. Do not trim the report
to bypass this check. For an isolated, fully covered disposable library:

1. Keep both backups. Check each replacement with `GET /Items/{itemId}`
   under each affected user's permissions. Verify playback, identity and
   visibility. Stop on any difference. Confirm the old path is absent and
   both the media volume and owner roots are mounted.
2. `POST /Library/Media/Updated` with the proposed `Updates` reports already
   absent paths to `ILibraryMonitor`. A 204 acknowledges the report, not
   removal. Do not use `DELETE /Items`, write user state, edit SQLite, or
   fall back to a global scan. If the report does not work, stop.
3. Wait for monitoring to settle. Take fresh matching snapshots. `--verify`
   requires old IDs and paths gone, unchanged replacement identity, binding
   and every destination row unchanged, including destination-only keys.
   A nonzero exit means stop and review. Repeat playback checks. The fixture
   tests the DTO and catalog postcondition, not actual rescan behavior.

### Optional Sunny visibility, one tag per reviewed batch

`media-custody-sunny.py` is not installed or scheduled. It does not repair
history, change paths or stop a scan from dropping a stale record. Use it only
in an exclusive maintenance window with scans, metadata writers and imports
quiescent. It locks the retained connection file against other runs, not
against independent Jellyfin clients. Jellyfin item and policy POSTs are not
an atomic transaction. Reserve the `custody-sunny-` tag prefix for this tool.

Run alongside `media-custody-reconcile.py` on the host that sees the real
`/srv/range/media/tv` mount. Check that the mount is healthy first. Supply a
fresh private custody **audit**, not a reconciliation plan (15-minute mtime
limit). Use an unused receipt path in a private directory. The audit and
`/var/lib/media-migration/credentials/library-refresh.json` must be owned by
the caller with mode 0600. No token goes on the command line. Use a trusted
connection; the tool honors the configured URL, including HTTP.

```bash
args=(--database "$jellyfin_db" --series "$series_id"
      --audit "$audit" --admin "$admin_id" --item "$old_id" --item "$other_old_id"
      --user "$viewer_id" --user "$admin_id" --backup "$receipt")
python3 modules/media-custody-sunny.py "${args[@]}"                  # GET only
# Only after reviewing all paths, users and digest:
python3 modules/media-custody-sunny.py "${args[@]}" --apply "$digest"
# Reverse only this run's marker, including after an interrupted apply:
python3 modules/media-custody-sunny.py --database "$jellyfin_db" --backup "$receipt" --undo
```

`--admin` supplies the item read context. Only explicit `--user` IDs get
the policy, including administrators. The planner requires an absent legacy
file, owned single primary replacement, matching episode number and shared
provider identity. A missing provider match is not permission to tag. Existing
NFO/XML sidecars and configured metadata savers block the edit. The API writes
a full DTO, not an individual tag. Keep receipts private. If verification
fails after a POST, inspect the before-image and current state; undo removes
only this marker, not unexpected changes to other metadata. Never rescan to
recover. Run `python3 tests/media-custody-sunny.py` for the isolated test with
the dependencies described in `tests/media-custody-history.py`.

Repeat `--item` for each explicit stale ID. One unsafe pair rejects the plan.
Use the full report with `savedUserData` and `destinationUserData`. One private
file contains the policy before-images and a `receipts` entry per item with
both sets of audit rows. These rows reflect audit time, not an atomic snapshot.
Apply verifies the entire tagged set before adding one block per user. Undo
works on the whole batch. If a scan removed an item, do not expect undo to
recreate it. The tag does **not** stop a scheduled library scan. The test
restores overlapping history by starting an isolated server from a stopped
server's data and config copy. This is whole-server rollback, not selective
history import. It would lose newer changes. The receipt is not that backup.

Detached paths have a stricter rule. When no active root contains the stale
file, its entire legacy Sunny directory must be absent. No root may overlap
that directory. The real replacement must be under exactly one active TV
location at the verified owner root. Every configured library must have no
metadata savers. Do not move anything or change any library to satisfy this
check. `tests/media-custody-orphan.py` removes a synthetic root without a
refresh and checks media paths, sizes and change times through apply,
restart and undo. This test does not establish safety across a later scan.

Use the **current** 10.11.6 Jellyfin database on the same host, with its WAL,
not a backup. SQLite opens it in read-only mode. Supply the displayed merged
series ID with `--series`; without it, the tool checks the backing series IDs.
Both plan and apply require all targets in the admin Shows/Episodes listing
and matching database paths. Before policy writes the marker must match the
exact target set in Shows, BaseItems and the ItemValuesMap/ItemValues join.
Recursive Items is not authoritative for detached records. A lost response or
failed scope check can leave tags applied. Use that run's private receipt for
`--undo`; the tool checks marker absence after restoring admin visibility.

Artwork guard (`tests/media-custody-art.py`): a POST can change the Primary
cache key when Jellyfin truncates a fractional database timestamp to the
JPEG's exact whole-second mtime. Accept that re-key only with identical blur
hash, path, dimensions, type, device/inode, size, timestamps and SHA-256.
The receipt binds the planned proof. Apply and undo verify the file on both
sides of each edit. Missing artwork, multiple images or unrelated changes
block verification. A cache key and save timestamp are not restored by undo.
The guard detects unexpected POST effects; it cannot make them atomic.
