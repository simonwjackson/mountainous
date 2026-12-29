# Stop a backup before its store runs full.
#
#   state-backup-room FLOOR_GB PATH... <"what sftp says to: df /repo"
#
# Fails when the store would have less than FLOOR_GB free after a run that sends
# all of PATH once more, without what LEAVE_OUT names. A run sends far less, so this speaks early.
floor=$1
shift
free=$(awk '$1 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { free = $3 } END { print free }')
[ -n "$free" ] || { echo "the store does not say how much room it has" >&2; exit 1; }
skip=()
while read -r pattern; do skip+=("--exclude=$pattern"); done < <(grep . <<<"${LEAVE_OUT:-}" || true)
most=$(du -skc "${skip[@]}" "$@" 2>/dev/null | tail -n 1 | cut -f1)
if [ $((free - most)) -lt $((floor * 1024 * 1024)) ]; then
  echo "STOPPED: the store has $((free / 1024 / 1024)) GB free, and $floor GB must stay free. Nothing was sent, no old copy was deleted." >&2
  exit 1
fi
