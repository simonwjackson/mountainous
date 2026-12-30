# On the store, once a week: can the copies of the commits still be read? Writes the damaged ones to TOP/.broken; commits-fresh.sh tells them.
# Only what is missing or cannot be read counts (2 and 4 of git's code): old histories have commits that git finds badly written, and those are whole.
cd "$TOP"; : >.broken.new; n=0
while IFS= read -r -d '' head; do
  at=${head%/HEAD}; n=$((n + 1)); code=0
  git --git-dir="$at" fsck --full --no-dangling --no-progress >/dev/null 2>&1 || code=$?
  if [ "$((code & 6))" != 0 ] || [ "$code" -ge 128 ]; then printf '%s\n' "${at//$'\n'/?}" >>.broken.new; fi
done < <(find . -name '*.git' -prune -print0 | sed -z 's|$|/HEAD|')
echo "$n looked at, $(wc -l <.broken.new) damaged"; mv .broken.new .broken; [ ! -s .broken ]
