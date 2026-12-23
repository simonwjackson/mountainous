# Explicit file deletion is not reversible in Scryer 0.21.15

Do not use `deleteMediaFile` as a recycle operation. Even with the recycle bin enabled (seven days, default paths), the disk job removed the fake file and produced **zero** `recycledItems`. The series bin in `effectivePaths` contained no files before, after or after restart and refresh. There was no item ID to restore.

## What the official binary did

`modules/media/scryer/_tests/media-scryer-delete.py` seeds one seven-byte MKV linked only to E02 as primary, a separate witness, three monitored episodes and a monitored title. Each case starts fresh. The test previews exactly one media file and no directories, submits the file ID, fingerprint and returned confirmation, then waits for the specific job to complete. It checks the catalog and disk separately. In all four cases the file row and episode mapping disappeared. The title, episode monitoring and witness survived. A restart and `BACKGROUND_LIBRARY_REFRESH_SERIES` did not change the observed wanted state. This is not a full rescan.

| Case | Disk and E02 after job and refresh | Next native acquisition |
| --- | --- | --- |
| `deleteFromDisk:false` | File still present, `completed` | Not exercised. This is catalog removal, not a move. |
| `true`, no pause | File absent, `completed` | Resuming E01 woke a walk. It searched E02 and submitted the single episode without a new E02 request. |
| `true`, pause E02 first | File absent, `paused` | The sibling wake skipped the E02 query and made no submission. Explicit `resumeWantedItem` on E02 then led to an E02 search, one submission and `grabbed`. |
| `true`, paused with retained season pack | File absent, `paused` | Resuming E01 submitted the saved standby pack with no new recorded provider search. E02 became `grabbed` without its own resume. |

The standby case first lets Scryer rank two releases and submit one. As in `scryer_routing.retained_pack`, a second synthetic snapshot clears submission links and submissions, reopens siblings and marks E02 complete. It keeps the native runner-up and coverage. This models a starting state, **not** a tested import or failure transition. SQL is for fixture construction and observation only; the connection becomes query-only before pause and deletion. The worker and loopback SAB stub prove dispatch, not download or import. Resume wakes work; this does not prove a time bound, coverage reset or unconditional new search.

## Missing API contract

- Live `DeleteMediaFileInput` has `fileId`, `deleteFromDisk`, `previewFingerprint` and `typedConfirmation`. The matching source (`scryer-application/src/library/user_delete.rs`, `build_delete_manifest_fingerprint`) binds intent, target ID and path kinds/categories/paths, not file content, inode or the complete owner graph. `apply_delete_manifest` calls `delete_single_path`, which removes a regular file directly. The preview is not a compare-and-move of a specific physical object. The test never swaps or removes files by path.
- `deleteEpisodeFiles` selects linked files, potentially shared. `deleteTitle` removes a title. `StartLocationOperationInput` selects titles or a root, not an individual media file. Moving a folder would also take unrelated contents. None is a single-file quarantine with a restore receipt.
- A safe contract needs an atomic check of object identity and all affected owners, a recoverable move with a conflict-checked inverse for bytes and links, and durable suppression through search **and** dispatch, including overlapping packs and retained standby. Only a scoped explicit re-request should clear that suppression and make the target eligible again. Pause and resume alone do not supply it. Keep destructive automation disabled; this leaves storage reclamation unresolved.

## Reproduce only in isolation

Copy the executable Nix-shebang test, `tests/{media-scryer-background,scryer_routing}.py`, `modules/media/reliability/media-reliability/{acquisition,daily,fixture}.py` and `scripts/media-scryer-common.py` preserving layout into a new private `/var/tmp` directory on aka. Use `scp -F /dev/null` then one `ssh -F /dev/null simon@aka` to run `timeout 175 /var/tmp/<copy>/modules/media/scryer/_tests/media-scryer-delete.py`. No arguments. The test creates a fresh `unshare -Urn` loopback-only VPN analogue, checks the official store path and 102 GiB reserve, and uses disposable `/var/tmp` homes and TMPDIRs. No live service, real providers or publication required.
