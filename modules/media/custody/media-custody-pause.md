# Exact episode pause experiment — no deletion authority

**Pause does not prevent reacquisition.** The fresh-search `--protect` probe
shows why removing a wanted row by unmonitoring is unsafe for sibling packs.
Commit `fd1ed3d6`, `modules/media/scryer/_tests/scryer_routing.py:retained_pack` (`--recovery`),
shows a second route: Scryer kept E01's standby season pack through restart
and refresh. E02 still read `paused`. Waking E01 submitted the pack without
new searches and E02 became `grabbed`. A row status is not a submission veto.

`media-custody-pause.py` is a separate experiment. No controller, listener,
CLI, timer or host calls it. Keep both controller refusals. Do not compose it
with `episode_session`, `set_monitor`, `recover_sessions` or the legacy
`deletion` result path: these can change monitoring or release holds.

Use a private disposable journal root and fresh, dedicated read connections.
`inspect_claim` snapshots an existing exact Jellyfin intent and completed
native row. A trusted harness passes that preview to `pause` with a single-send
GraphQL transport. The adapter refuses outstanding work across the title,
including sibling standby, and conservatively rejects grabbed release evidence,
other title holds and previous attempts. This may reject legitimate history.
It writes `episode-pauses.json` with a review alert before sending. Only an
exact response plus fresh paused readback and repeated identity and idle checks
clear that initial alert. `paused` records an observation, not permission.

Call `review` explicitly after restart or changes. New detected risks leave a
sticky alert in the journal. Nothing automatically retries, restores or resumes,
even on confirmed failure. Resume can grab immediately. It requires a new,
explicit authenticated request; this experiment implements no such endpoint.
Neither a receipt nor a caller-supplied actor authenticates a request.

The file lock cannot serialize Scryer's scheduler, other writers or filesystem
moves. Checks can miss work between samples. There is no continuous watcher,
atomic conditional mutation, pack submission guard or safe unlink mechanism.

## Focused check report

On aka, copied `media-custody{,-test,-pause,-pause-test}.py` to a private
home directory (703 MiB free in `/tmp`, 6.6 TiB free on `/home`, 21 GiB RAM
available). `TMPDIR=$PWD timeout 40 ./media-custody-pause-test.py` passed
14 tests using the Nix shebang, disposable SQLite and fake GraphQL. These
include sibling standby rejection and a late standby alert that persists after
expiry and module reload. Crash coverage simulates loss of control after commit,
not a power cut. No live services or deletion actions ran. The upstream
counterexample was read at the cited commit, not rerun here.
