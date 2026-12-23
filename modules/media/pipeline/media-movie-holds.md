# Historical movie re-request receipts

The pipeline only reads Scryer. It never resumes a title. The pinned
`resume_wanted_item` in `acquisition/workflow/wanted_sync.rs` checks library
permission, sets the wanted state and wakes acquisition. It does not bind
that change to an authorized re-request receipt. A search can also change
`updated_at`. Neither the timestamp nor a request, status or download proves
consent. A trusted operator must verify both the request and the manual result.

Keep `movie-holds.json` and `movie-holds.db` private (worker-owned, 0600 under
0700 ROOT). Never remove a registered entry. The separate `request_receipts`
table in that database preserves each full registration, event, attestation,
local observation time and native timestamp. The monitor creates the table
for older ledgers without changing registrations. It never appends receipts.

## Operator-only library contract

`media_movie_holds.attest(root, uri, hold, event, statement, updated)` is a
local receipt writer, not a production command or a native action. Use the
same absolute ROOT and trusted read-only Scryer URI as the monitor. Supply
the entire previously registered hold, including the original submission,
import event, wanted ID, creation and historical timestamps, library, title
and null episode. Use one fresh canonical UUID per re-request. There is no
listener, automatic caller, retry, cancellation or cleanup protocol.

1. Confirm a new explicit authorized human request for this exact movie.
   Keep the independent evidence under the event UUID. While still paused,
   attest `AUTHORIZED` with the exact native `wanted_items.updated_at`.
   Wait for a successful local commit. A pending receipt alerts and leaves
   the hold in force. Never proceed on an ambiguous return.
2. A supported manual action is outside this contract. Independently confirm
   its successful result for that event. Only then attest `COMPLETED` with
   the same event and hold and the new native `updated_at`. The monitor must
   still see the exact row as `wanted`, with no conflicting activity. Both
   attestations require strict idle checks. The transition must follow the
   authorization and precede or equal completion, within 15 minutes of
   authorization (a bounded operator session, not a native guarantee).
3. On failure, interruption, replay, stale data, clock doubt or acquisition
   racing ahead of confirmation, stop for manual review. Do not manufacture
   a receipt or repeat a native action. A committed pair permits subsequent
   acquisition for that registration only. The monitor still checks the
   original owner, wanted and import identities, monitoring, and registration.
   A new pause needs separate review. Orphan import alerts remain independent.

SQLite transactions protect local writes, not the gap between native snapshots.
The two attestations rely on operator honesty, a trusted clock and filesystem,
not cryptographic proof. Back up the input and ledger consistently. Privileged
rewrites, rollback of both records and changes between polls cannot be ruled
out. Loss of both files looks like a fresh installation.
