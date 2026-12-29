# home-copy-thin [--doubles-seen] [--really]: thins out the old versions of home-copy, on the machine that keeps them, as root. The password
# comes on standard input. Without --really it only shows what would go.
# Wants restic, jq and REPO, OWNER. KEEP is for its test. vault-thin (modules/vault/vault-backup.nix) is this script too, with a TAG and
# a KEEP of its own.
#
# restic counts back from the newest version. So one with a date in the future (a wrong clock) makes the good ones go; and of two in one
# night only the last stays, which may be the one that is not whole. Both stop this before anything is chosen. Only versions of the nightly
# job count (tag home): a test copy of a few bytes, made later on the same day, would else stay in the place of the real one.
# sops ends the password without a line break, and `read` then says no though it has read it.
read -r RESTIC_PASSWORD || [ -n "$RESTIC_PASSWORD" ] || { echo "no password on standard input" >&2; exit 64; }
export RESTIC_PASSWORD RESTIC_REPOSITORY="$REPO"
seen='' really=''
for word in "$@"; do
  case $word in --doubles-seen) seen=1 ;; --really) really=1 ;; *) echo "home-copy-thin [--doubles-seen] [--really]" >&2; exit 64 ;; esac
done
versions=$(restic --no-lock snapshots --tag "${TAG:-home}" --json)
late=$(jq -r '.[] | .short_id + " " + .time' <<<"$versions" | while read -r id time; do
  [ "$(date -d "$time" +%s)" -le $(($(date +%s) + 3600)) ] || echo "$id $time"
done)
[ -z "$late" ] || { printf 'STOP: these versions have a date in the future. Nothing was changed.\n%s\n' "$late" >&2; exit 1; }
double=$(jq -r 'group_by(.time[0:10])[] | select(length > 1) | .[] | .short_id + " " + .time' <<<"$versions")
if [ -n "$double" ] && [ -z "$seen" ]; then
  printf 'STOP: more than one version on one day, and only the last of a day stays. Look which is whole, on Fuji: journalctl -u home-copy --since <that day> (NOT WHOLE stands there). Then again with --doubles-seen. Nothing was changed.\n%s\n' "$double" >&2
  exit 1
fi
# shellcheck disable=SC2206 # words on purpose
rule=(--tag "${TAG:-home}" --group-by host ${KEEP:---keep-daily 14 --keep-weekly 8 --keep-monthly 12})
if [ -n "${ARRIVAL_WINDOW:-}" ]; then
  # Validate the exact plan, including the versions that would stay. Do not
  # let a late upload influence a second calculation after this check.
  plan=$(restic --no-lock forget "${rule[@]}" --dry-run --json)
  rows=$(jq -r '.[] | (.keep[]?, .remove[]?) | [.id, .time] | @tsv' <<<"$plan")
  [ -n "$rows" ] || { echo "No snapshots to thin."; exit 0; }
  while read -r id time; do
    [[ $id =~ ^[0-9a-f]{64}$ ]] || exit 1
    # The append-only REST endpoint creates this file on the store; the
    # sender cannot set its mtime. chown after a prune changes ctime only.
    arrived=$(stat -c %Y -- "$REPO/snapshots/$id")
    declared=$(date -d "$time" +%s)
    delta=$((arrived - declared))
    if (( delta > ARRIVAL_WINDOW || delta < -ARRIVAL_WINDOW )); then
      echo "STOP: $id differs from its arrival by $delta seconds. Nothing was changed." >&2
      exit 1
    fi
  done <<<"$rows"
  remove=$(jq -r '.[].remove[]?.id' <<<"$plan")
  [ -n "$remove" ] || { echo "Nothing was changed. All snapshots stay."; exit 0; }
  mapfile -t rule <<<"$remove"
fi
restic --no-lock forget "${rule[@]}" --dry-run
[ -n "$really" ] || { echo "Nothing was changed. The same with --really does it."; exit 0; }
# What root writes has to belong to the account again, also when this breaks off: else the next night cannot write.
trap 'chown -R "$OWNER:" "$REPO"' EXIT
restic forget "${rule[@]}" --prune
