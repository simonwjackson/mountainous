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

**Disabled.** The check compiles the prototype, but the layer does not install
it or start a socket. The CLI refuses Jellyfin requests. A pipeline hold cannot
suspend native Scryer acquisition. Do not activate before proving native scope
suspension before deletion, restoration on failure, and durable retries and alerts.

The prototype uses `IPluginServiceRegistrator` and an MVC action filter, not
library change notifications. It admits authenticated non-API-key users with
`CanDelete` permission, for one mapped local episode or movie at a time.
LibraryController.DeleteItem and DeleteItems share this gate. A bulk action,
folder, pack, stale path or ambiguous ownership is refused, not passed through.
A single scope is held before the controller runs. After NoContent the helper
requires unchanged primary file and episode bindings, confirmed provider and
episode numbers, and an open descriptor proving the original inode was unlinked.
The socket prototype cannot supply this descriptor. Missing evidence retains
the hold; do not enable it.
An explicit controller refusal releases only an unchanged target. A timeout,
exception, restart or uncertain result keeps the hold for review. The event ID
in the journal identifies `jellyfin-<ID>.json` in the pipeline state directory.
This private receipt contains every UserData key before the cascading delete.
Keep the receipt with the backups. The audit also exports source and candidate
history separately. Neither silently assigns progress to another library.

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
