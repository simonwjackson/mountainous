# Unzen import custody

Apply `scryer-import.patch` **after** `scryer-nzbfast.patch`. Before switching,
back up Scryer and Jellyfin including their WAL state. Keep one Scryer writer.
Test both `scryer-application` and `scryer-infrastructure-acquisition` with
`--lib nzbfast_`. Run `media-custody-test.py` beside `media-custody.py`.

## Review only

As root, run `python3 media-custody.py /path/to/media-scryer-common.py audit`
with umask 077 and redirect stdout to a private report. The audit never opens
a writable connection. Pause library writes for a consistent cross-service
snapshot. Do not use a missing path or an old report to authorize deletion.

* `staging` distinguishes a matching checkpoint path from a name-only hint.
  Neither proves that a folder has not been reused. Existing settled jobs
  are not replayed. Unknown content, legacy staging and incomplete packs need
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

## Verified deletion events

The event source is an explicit operator attestation, not a filesystem watcher.
Jellyfin scan removals, SQLite errors, path changes, Scryer upgrades, policy
cleanup and historical events without exact owner and episode identity do not
prove user intent. This adapter does not intercept Jellyfin or Scryer UI actions.
Only a trusted root caller may feed verified events. Never give the CLI to a
webhook directly.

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
