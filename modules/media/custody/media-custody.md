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

**Check only.** No host installs the plugin, listener, recovery timer or CLI route.
Run `checks.x86_64-linux.media-custody` to compile both controller signatures
and exercise the single-episode session against disposable fixtures.

The check-only plugin returns HTTP 403 for both `LibraryController.DeleteItem`
and `DeleteItems`, including a single episode. It neither contacts custody nor
runs Jellyfin's delete action. This costs all deletion through those routes
when the test plugin is loaded. No host installs it. The socket exchange is
only in the test client, not in the plugin DLL.

Jellyfin deletes a path, not the inode that custody authorized. A new check
of that path cannot close the interval before unlink. At `f380271a`, the
synthetic copy-unlink probe returned 204 and committed success although a
copy survived. The replacement probe returned 500 **after** the unrelated
replacement was deleted. A pinned descriptor can detect some wrong outcomes
but cannot prevent them. Do not grant deletion without a controller that
atomically protects the authorized file and accounts for concurrent moves.

Run `modules/media/custody/_tests/media-custody-integration.py` in the disposable sandbox with the
arguments in its header. Append `copy-unlink` or `replace` for the original
race probes. On refusal, each verifies no connection, unchanged file and
monitoring, and no new hold. Passing means the path never ran; it does not
prove safe deletion. The VM exercises the journal and wire protocol through
a test peer, **not** permission for Jellyfin to delete media.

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

## Offline Jellyfin history guard (check only)

A scheduled `RefreshLibrary` can erase stale items and their `UserData`
before the next audit. Missing rows cannot be reconstructed from that audit.
Use complete, trusted standalone SQLite backups from **one** Jellyfin 10.11.6
catalog, in order. Never use a running database or a raw copy without its WAL.
Use a trusted private parent on durable storage. The guard has no API client,
scheduler, restore or scan operation. It does not prevent a scan.

```sh
umask 077
mkdir -m 700 history-state
python3 media-custody-guard.py before.db history-state --initialize
python3 media-custody-guard.py later.db history-state
```

Initialize only once, while history still exists. Each changed version in
`history.json` records UTC capture time, item ID, path, type, episode coordinates,
TVDB/TMDB IDs and every `UserData` column for every `(UserId, CustomDataKey)`.
Never merge items by provider, path or viewer. Payload changes alone can mean
playback: retain both versions and count changes without declaring loss.

* Exit 0: no missing keys or identity drift in the archive. This cannot detect
  changes between captures or prove that an input was not selectively exported.
* Exit 1: keep both backups. The JSON alert gives one-based version numbers
  and counts only. Privately inspect the later `delta.missing` and
  `delta.identityDrift`, then compare both snapshots, including any replacement
  item's rows. Do not rescan or overwrite conflicting state. Alerts persist.
* Exit 2: unknown. Check the error, preserve backups and retry with complete
  inputs. Do not reinitialize over an error. The guard locks the 0700 directory,
  checks the archive checksum and publishes via fsync and atomic replacement
  (0600). Inspect any interrupted temporary file privately. It stops at 32
  versions or 32 MiB rather than evict history. Allow another 32 MiB during
  replacement. Retain the old archive and review incidents before starting
  a separate directory from the last verified backup.

`modules/media/custody/_tests/media-custody-guard.py` uses the history test's bubblewrap sandbox
and dependencies. Only the disposable server runs the scheduled scan.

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

### Sunny: no metadata edits

`media-custody-sunny.py --apply` is disabled. Jellyfin 10.11.6 rewrites
PeopleBaseItemMap.SortOrder even when a POST changes only Tags. Neither the
item DTO nor a compensating POST restores that order. Only legacy recovery
retains `--undo --backup RECEIPT --database CURRENT_DB`; it can also change
actor order. It is not a lossless rollback. Never rescan to recover history.

`packages.x86_64-linux.custody-shows` contains only `CustodyShows.dll`.
`mountainous.features.media-jellyfin.custodyShows.enable` defaults off. The
opt-in unit uses a private runtime directory for the plugin's writable
meta.json and mounts only the DLL read-only. Other plugin paths are unchanged.
The service sees `/var/lib/custody-shows` as read-only at `/run/custody-shows`.
The directory is 0700 jellyfin:media; provision manifest.json privately with
mode 0600 owned by jellyfin. No manifest means no filtering. Test with
`python3 modules/media/custody/_tests/media-custody-shows.py /path/to/CustodyShows.dll`.
An API key plus userId is an unfiltered control, not an admin login. Compare
with the same GET in the designated admin's existing authenticated web UI.
Never export that session's credentials or substitute an API key for it.

For a GET-only review use `media-custody-sunny.py --audit AUDIT --database DB
--admin ADMIN --series DISPLAYED_SERIES --item OLD_ID` and repeat `--item`
for each exact target. Use the fresh private custody report, current local DB
and retained connection. `--manifest UNUSED_FILE --digest REVIEWED_DIGEST`
exports only server, admin, series and verified pairs. No item or policy POST.
The test uses `/run/custody-shows/manifest.json` (0600, private 0700 parent).
Protect this trusted input. Missing, invalid or stale scope leaves the listing
unfiltered. Removing the file disables filtering on the next request.

Only the named authenticated admin's own episode lists change. Android uses
`Season.SeriesId`, which can differ from the merged show's ID. Accept a
physical series ID only when an audited episode belongs to it. Apply the same
rule to both Items routes with a season or series parent. Hide a stale ID only
when that response contains exactly the verified pair for the episode.
The filter requests the full controller result before paging. This costs more
per request. It is not access control, does not change search or playback,
and cannot prevent a library scan from removing stale history.

**Response-only exceptions:** use `--alternate OLD_ID` instead of `--item` for
an explicitly reviewed Simon replacement with a different relative path. If
there is no Scryer file record, also pass `--unbound OLD_ID`. This is only
accepted for a uniquely unmanaged path in the fresh audit under an owned Simon
series. A conflicting or invalid file binding is not an unbound exception.
The plan reports `missing-scryer-binding` and the manifest records
`Alternate.MissingScryerBinding`. Neither creates a Scryer mapping or grants
custody, deletion, scan or acquisition authority.

The full controller result must show a unique old/new pair with the same
season, episode, positive TVDB episode ID, name and runtime and no conflicting
shared providers. The planner also checks the real file size against Jellyfin
and the audit. The plugin keeps the old item visible if the unpaged response
lacks the exact pair or has a competing episode in its slot. Run the same
plugin test with `--alternate` after the DLL path for exception coverage.

**Replacing an active manifest:** the connection field `api_key` can hold an
admin session. `/Users/Me` identifies that case. The admin's filtered listing
is not a complete controller result. Do not bypass the scope check. Keep the
old file private. Atomically rename it aside in the same directory, verify the
full listing, then plan and export all pairs to a **different** file. Restore
the original on exit, including failure. Review the staged file against the
old pairs. Before activating it, verify the running DLL supports `Alternate`;
the earlier DLL rejects unfamiliar fields and shows the unfiltered listing.
Keep a rollback copy. Atomically replace the file with the reviewed 0600
jellyfin-owned file, then check IDs and counts for the series and seasons.
Test this sequence with `--alternate --transition` on the disposable fixture.

### Sunny S18E4–6: disputed binding, display only

`media-custody-display.py` accepts private, reviewed Jellyfin identities and
content hashes. `inspect` checks the full static streams against the files and
returns an evidence digest and the episode response. Review the exact pairs
and the trusted 173-entry v1 input together. `export_digest(inspected_digest,
baseline)` binds both. Pass that approved digest to `export` with the same
GET adapters, database, review and baseline. Export repeats inspection, requires
exact runtimes and zero history on all six items, and returns a new v2 object.
It does not write or install anything. The 173 entries are copied, not replanned.

Each added pair has `DisplayOnly.ScryerBinding = "disputed"`, never `Alternate`.
Neither value of `MissingScryerBinding` represents this case. This proof grants
no mapping, scan, deletion, playback or history transfer authority. The plugin
checks the manifest and files before and after the query and requires both
items in a unique visible slot. It does not hash or stream video per request.
A same-size substitution after export is not ruled out by the size check.
The earlier plugin rejects v2 and returns the unfiltered listing.

`checks.media-custody` runs the export contract tests. Run the isolated full
fixture with `python3 modules/media/custody/_tests/media-custody-display-plugin.py /path/to/CustodyShows.dll`
and the separate preview fixture with `python3 modules/media/custody/_tests/media-custody-display.py`.

### Scryer episode roles (0.21.15)

`episodeRoleReview` is diagnostic only. A series file can be title-primary
but additional for every episode. `files[path].episodes` only counts primary
links. Check all links, their season and episode, and the elected `primary`
file ID before concluding a file is unlinked. Review multiple primaries on
one file against the actual release: genuine multi-episode files exist.
Neither additional-only nor unlinked is an absent file record.

For ordinary single-episode imports check the source member identity, not
only pack scope. Compare each target with the catalog episode ID, the parsed
season/number, the destination file ID and the reverse primary link. Hold
unexpected fan-out, secondary-only and missing links for review. Repeat the
check after role normalization; a completed wanted row is not proof of the
correct file. Compare original paths, grab and import artifacts before
attributing an incorrect association to a specific writer.

`scanTitleLibrary` walks the full title. In `library/scan/title_scan.rs`
`SCAN_RELINK_ENABLED` is false and `select_primary_episodic_media_file`
keeps the sole incumbent. Scanning can add links but cannot be relied on to
remove wrong ones. `mapMediaFileDiscEpisodes` is ISO only. There is no
ordinary in-place GraphQL remap here. Catalog-only `deleteMediaFile` with
`deleteFromDisk: false` followed by a title scan is **not** equivalent: it
removes dependent records, may promote other files and may recreate the
wrong links. Test on an isolated copy only. Never use a Jellyfin rescan for
this. Keep disputed pairs out of the manifest.

### Offline role rehearsal only

In a disposable offline directory on aka, put the pinned Scryer 0.21.15
`crates/scryer/src/db/baselines/0254_baseline.sql` and
`crates/scryer-infrastructure-library/src/media/search/media_file_store.rs`
next to `modules/media/custody/_tests/media-custody-rehearsal.py` and `modules/media/scryer/_tests/scryer_fixture.py`.
Run `timeout 28 python3 -B media-custody-rehearsal.py` with rustc and a C
linker on PATH. The tests verify both source hashes. They accept no database
argument. Byte markers stand in for independently verified episode contents.
They are not media detection. The comparison covers all synthetic table rows,
not SQLite page layout. No service, real files, or current schema migrations
are involved.

The isolated native predicate accepts a superset on destination reuse.
Both the import and title-scan link inserts can add wrong secondary links.
`library/filename_parser.rs` uses a stored episode on a matching snapshot;
fresh parsing and `import/workflow/series.rs` can expand season-pack metadata
without explicit numbers. These paths do not prove which writer ran or which
metadata it saw. Verify member-level identity before accepting expansion.
The test-only temporary trigger freezes known synthetic pairs. It would block
legitimate new associations too and is not a supported production control.

## Check-only socket units

`checks.x86_64-linux.media-custody-activation` renders the socket, accepted
service and recovery timer in a separate NixOS evaluation. Do not import the
fixture into a host. The socket service requires the Jellyfin UID and MainPID,
a read-only database connection and native acquisition explicitly disabled.
The admission checks reject nonterminal title or pack work, unscoped jobs
and unsettled imports. A new job observed after suspension blocks dispatch;
uncertain results remain held. Recovery runs separately and returns nonzero
when `custody-alerts.json` contains retry or review records. Reconcile the
event journal before retrying; never drop a conflicting hold.

These checks do not serialize with native dispatch. Manual submissions can
race a check. An enabled acquisition service is not supported. Full service
manager execution, runtime credential visibility, plugin bind mounts, and
operator notification still require isolated verification before rollout.

## Check-only alternative: hold this episode, do not delete it

Run the offline integration probe with `quarantine` appended. The disposable
fixture reads the signed-in user's `CanDelete` for the exact item, verifies
provider, file, episode, library, active work and parent monitoring, and pins
the original inode. A separate authorized operator is needed for native
monitoring and user policy changes. Jellyfin rights do not grant Scryer rights.

The probe keeps a private independent copy from the descriptor, suspends the
exact Scryer episode, and hides the tagged episode in one user's catalog via
Jellyfin's `BlockedTags`. An explicit request for that scope turns monitoring
back on and restores catalog visibility. No delete, rename or library unlink
is involved. The other user retains visibility. Monitoring is shared, not a
per-user preference. The snapshot consumes another file's worth of space.

This is **not playback isolation**. Jellyfin 10.11.6 returned 404 for playback
information but 200 for the existing stream. No disk space is reclaimed. The
test uses disposable single-writer policy and metadata snapshots. It does not
validate crash recovery, concurrent edits or persistence across rescans. Do
not connect this experiment to DELETE, install it, or replay full policy or
metadata snapshots on a live service.
