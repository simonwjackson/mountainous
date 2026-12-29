# forgerie-falls-failed (falls.nix): tells Simon why forgerie-falls failed. That one runs every 5 min and fails as long as the trouble goes on.
# Each of the two messages comes once, again after a day, and at once when the trouble was away for an hour.
# Wants HOST, STATE_DIRECTORY and notify. FORGERIE_ALERT_PREFIX: "TEST: " for a test.
cd "$STATE_DIRECTORY"
# systemd names the exit code only when the count starts this, not when it tries again after a message that did not go out.
if [ -n "${MONITOR_EXIT_STATUS:-}" ]; then
  if [ "$MONITOR_EXIT_STATUS" = 3 ]; then why=falls; else why=count; fi
else
  why=$(cat reason 2>/dev/null || echo falls)
fi
case $why in
  count) summary="Nobody counts Forgerie's falls" body="The count failed." ;;
  *) summary="Forgerie keeps falling" body="Its server fell at least three times in 30 minutes. It starts again by itself each time." ;;
esac
tell() {
  timeout 60 notify send --name "forgerie-falls-$HOST" --summary "${FORGERIE_ALERT_PREFIX:-}$summary" \
    --body "${FORGERIE_ALERT_PREFIX:-}$body On $HOST: journalctl -u forgerie-falls."
}
fresh() { [ -n "$(find "$1" -mmin "-$2" 2>/dev/null)" ]; }
known=
if fresh "seen-$why" 60 && fresh "said-$why" 1435; then known=1; fi
# Before the message: with no mark it would come again every 5 min.
if ! { echo "$why" >reason && touch "seen-$why" && { [ -n "$known" ] || touch "said-$why"; }; } 2>/dev/null; then
  # No mark can be written, and nobody else sees this unit fail: it starts again and again. So the clock is the limit, once an hour.
  echo "cannot write in $STATE_DIRECTORY: told only in the first 5 min of an hour" >&2
  if [ "$((10#$(date +%M)))" -lt 5 ]; then tell; fi
  exit 0
fi
if [ -z "$known" ]; then
  tell || {
    rm -f "said-$why"
    exit 1
  }
fi
rm -f reason
