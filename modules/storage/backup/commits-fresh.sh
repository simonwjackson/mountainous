# On the store: do all commits arrive, and is all uncommitted work looked at? Tells it once in 4 hours, and fails as long as it is so.
# Wants TOP, STATE_DIRECTORY and `notify`. The marks are made by commits-store.sh.
fail=0
for m in .good .whole; do [ -e "$TOP/$m" ] || touch "$TOP/$m"; done # a new store: the time counts from now
old() { [ -z "$(find "$TOP/$1" -mmin "-$2" 2>/dev/null)" ]; }
tell() { # NAME SUMMARY BODY
  fail=1; [ -z "$(find "$STATE_DIRECTORY/$1" -mmin -240 2>/dev/null)" ] || return 0
  notify send --name "commits-store-$1" --summary "$2" --body "$3"; touch "$STATE_DIRECTORY/$1"
}
some() { # FILE: the first names in it, and how many more
  local n; n=$(wc -l <"$TOP/$1"); echo "$(head -n 3 "$TOP/$1" | paste -sd ' ')$([ "$n" -le 3 ] || echo " and $((n - 3)) more")"
}
if ! old .good 30; then rm -f "$STATE_DIRECTORY/commits"
elif old .bad 30; then tell commits "Commits on fuji have no second copy" "No run came to its end for 30 minutes. On fuji: journalctl -u commits-copy."
else
  tell commits "Commits of $(wc -l <"$TOP/.bad") repositories on fuji have no second copy" "These fail, all others are copied: $(some .bad). On fuji: journalctl -u commits-copy."
fi
if ! old .whole 180; then rm -f "$STATE_DIRECTORY/work"
elif ! old .part 180; then tell work "Not all uncommitted work on fuji is copied" "This could not be read for 3 hours, all else is copied: $(some .part). On fuji: journalctl -u home-copy-work."
else tell work "Not all uncommitted work on fuji is copied" "For 3 hours no run looked at all of it, so new files can be missing. On fuji: journalctl -u home-copy-work."; fi
# One that has lost objects: once, for good.
touch "$TOP/.lost" "$STATE_DIRECTORY/lost"
sort -u "$TOP/.lost" | { grep -vxFf "$STATE_DIRECTORY/lost" || true; } | while IFS= read -r one; do
  notify send --name commits-store-lost --summary "A repository on fuji has lost objects" --body "$one: what is there is copied as a file. On fuji: git fsck."; printf '%s\n' "$one" >>"$STATE_DIRECTORY/lost"
done
exit "$fail"
