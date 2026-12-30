# patient COMMAND...: restic against a store that may be busy. When it could not open the store, nothing was done yet: then it tries again, after
# 20, 40 and 60 s. Every other end is its own. At load 180 the store did not answer for a while, and a whole look was lost (2026-12-29).
said=$(mktemp); trap 'rm -f "$said"' EXIT
for wait in ${WAITS-20 40 60} end; do
  code=0; { "$@" 2>&1 >&3 3>&- | tee "$said" >&2; } 3>&1 || code=$?
  if [ "$code" != 1 ] || [ "$wait" = end ] || ! grep -qE '^Fatal: unable to open (repository|config file)' "$said"; then exit "$code"; fi
  echo "the store does not answer; again in $wait s" >&2; sleep "$wait"
done
