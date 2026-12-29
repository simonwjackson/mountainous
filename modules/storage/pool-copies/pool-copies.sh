# pool-copies < lines "USER GROUP MODE PATH"; STEAM: patterns of steamapps folders, one a line. See pool-copies.nix.
one() { # Only when it is not so yet: setting it walks through all that is inside.
  [ "$(getfattr --only-values -n bcachefs.data_replicas "$1" 2>/dev/null || true)" = 1 ] ||
    bcachefs set-file-option --data_replicas=1 "$1"
}
failed=0
while read -r user group mode path; do
  [ -n "$path" ] || continue
  if [ -L "$path" ] || { [ -e "$path" ] && [ ! -d "$path" ]; }; then
    echo "$path is no folder" >&2; failed=1; continue
  fi
  if [ ! -d "$path" ]; then
    mkdir -p "$(dirname "$path")"
    bcachefs subvolume create "$path"
    chown "$user:$group" "$path"; chmod "$mode" "$path"
  fi
  one "$path" || failed=1
done
while read -r pattern; do
  [ -n "$pattern" ] || continue
  # shellcheck disable=SC2086 # a pattern without spaces, to be filled in here
  for library in $pattern; do
    # Its owner is no root: follow no link of theirs.
    [ -d "$library" ] && [ "$(realpath "$library")" = "$library" ] || continue
    for name in downloading temp shadercache common; do
      folder=$library/$name
      if [ -L "$folder" ]; then continue; fi
      [ -d "$folder" ] || install -d -o "$(stat -c %u "$library")" -g "$(stat -c %g "$library")" -m "$(stat -c %a "$library")" "$folder"
      one "$folder" || failed=1
    done
  done
done <<<"${STEAM:-}"
exit "$failed"
