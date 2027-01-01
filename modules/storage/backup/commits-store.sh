# What the account for commits answers, and nothing else (commits-copy.nix): a push into TOP, a file of commits, and a few words. No read, no delete.
# As the hook `update` (REF OLD NEW) it keeps the old tip of all that is rewritten or deleted, below refs/kept/, which nobody there can see or change.
if [ "${1:-}" = update ]; then
  ref=$2 old=$3 new=$4
  case $ref in refs/kept/*) echo "refs/kept is only for this side" >&2; exit 1 ;; esac
  case $old in *[!0]*) ;; *) exit 0 ;; esac
  case $new in *[!0]*) if git merge-base --is-ancestor "$old" "$new" 2>/dev/null; then exit 0; fi ;; esac
  exec git update-ref "refs/kept/${ref#refs/}/${old:0:16}" "$old"
fi
umask 077
case ${SSH_ORIGINAL_COMMAND:-} in
id) # Of this store. A new or empty one has another, and then everything is sent again.
  [ -s "$TOP/.id" ] || { head -c 16 /dev/urandom | sha256sum | cut -c1-32 >"$TOP/.id.new"; mv "$TOP/.id.new" "$TOP/.id"; }
  exec cat "$TOP/.id" ;;
good) rm -f "$TOP/.bad"; exec touch "$TOP/.good" ;;
bad) head -c 65536 >"$TOP/.bad.new"; exec mv "$TOP/.bad.new" "$TOP/.bad" ;; # which repositories failed
lost) head -c 4096 >>"$TOP/.lost"; exit 0 ;; # one that has lost objects
whole) rm -f "$TOP/.part"; exec touch "$TOP/.whole" ;; # home-copy-work.sh looked at all of the uncommitted work
part) head -c 65536 >"$TOP/.part.new"; exec mv "$TOP/.part.new" "$TOP/.part" ;; # what it could not read
esac
if [[ "${SSH_ORIGINAL_COMMAND:-}" =~ ^git-receive-pack\ \'(/[^\'[:cntrl:]]+\.git)\'$ ]] && [[ "${BASH_REMATCH[1]}/" != *"/../"* ]]; then
  at=$TOP${BASH_REMATCH[1]}
  [ -e "$at/HEAD" ] || { mkdir -p "$at"; git init -q --bare -b main "$at"; }
  # So that a clone of it checks something out: some were made with another first branch.
  if ! git -C "$at" rev-parse -q --verify HEAD >/dev/null && git -C "$at" rev-parse -q --verify refs/heads/main >/dev/null; then git -C "$at" symbolic-ref HEAD refs/heads/main; fi
  # Nothing is ever cleaned away here, and the hook is this script, whatever a repository says.
  exec git -c core.hooksPath="$HOOKS" -c receive.shallowUpdate=true -c receive.denyDeletes=false -c receive.denyNonFastForwards=false -c receive.denyCurrentBranch=ignore \
    -c transfer.hideRefs=refs/kept -c core.logAllRefUpdates=always -c gc.reflogExpire=never -c gc.reflogExpireUnreachable=never -c gc.pruneExpire=never receive-pack "$at"
fi
# Apparent bytes; neither preflight nor quota enforcement reads pack contents.
room() {
  local used=0 left
  if [ -e "$1" ]; then used=$(du -sb "$1") || return 1; used=${used%%$'\t'*}; fi
  left=$((${LIMIT:-4294967296}-used))
  if [ "$left" -le 0 ]; then echo 0; else echo "$left"; fi
}
if [[ "${SSH_ORIGINAL_COMMAND:-}" =~ ^room\ \'(/[^\'[:cntrl:]]+\.git)\'$ ]] && [[ "${BASH_REMATCH[1]}/" != *"/../"* ]]; then
  free=$(room "$TOP${BASH_REMATCH[1]}.files") || exit 1
  printf 'room %s\n' "$free"
  [ "$free" != 0 ] || exit 3
  exit 0
fi
# What cannot be pushed: one file, named by what is in it, so that none is ever written over.
if [[ "${SSH_ORIGINAL_COMMAND:-}" =~ ^file\ \'(/[^\'[:cntrl:]]+\.git)\'\ ([0-9a-f]{64})(\ ([1-9][0-9]{0,17}))?$ ]] && [[ "${BASH_REMATCH[1]}/" != *"/../"* ]]; then
  at=$TOP${BASH_REMATCH[1]}.files name=${BASH_REMATCH[2]}
  size=${BASH_REMATCH[4]}
  free=$(room "$at") || exit 1
  if [ -n "$size" ]; then
    if [ "$free" -eq 0 ] || [ "$size" -gt "$free" ]; then printf 'file too large\n'; exit 3; fi
  elif [ "$free" -eq 0 ]; then
    echo "the files of this repository are over the limit: look, and delete old ones by hand" >&2; exit 1
  fi
  mkdir -p "$at"; new=$(mktemp "$at/.new.XXXXXX"); trap 'rm -f "$new"' EXIT
  if [ -n "$size" ]; then
    head -c "$size" >"$new"
    [ "$(wc -c <"$new")" -eq "$size" ] && [ "$(head -c 1 | wc -c)" -eq 0 ] || exit 1
  else cat >"$new"; fi
  [ "$(sha256sum <"$new")" = "$name  -" ] || { echo "it did not arrive whole" >&2; exit 1; }
  [ -e "$at/$name" ] || mv "$new" "$at/$name"
  exit 0
fi
echo "only a push of commits is answered here" >&2; exit 1
