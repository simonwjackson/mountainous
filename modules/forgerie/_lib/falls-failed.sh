# forgerie-falls-failed (falls.nix): tells Simon why forgerie-falls failed. That one runs every 5 min and fails as long as the trouble goes on.
# Each of the two messages comes once, again after a day, and at once when the trouble was away for an hour.
# Wants HOST, STATE_DIRECTORY and notify. FORGERIE_ALERT_PREFIX: "TEST: " for a test.
cd "$STATE_DIRECTORY"
# systemd names the exit code only when the count starts this, not when it tries again after a message that did not go out.
if [ -n "${MONITOR_EXIT_STATUS:-}" ]; then
  if [ "$MONITOR_EXIT_STATUS" = 3 ]; then echo falls >reason; else echo count >reason; fi
fi
why=$(cat reason 2>/dev/null || echo falls)
case $why in
  count) summary="Nobody counts Forgerie's falls" body="The count failed." ;;
  *) summary="Forgerie keeps falling" body="Its server fell at least three times in 30 minutes. It starts again by itself each time." ;;
esac
fresh() { [ -n "$(find "$1" -mmin "-$2" 2>/dev/null)" ]; }
known=
if fresh "seen-$why" 60 && fresh "said-$why" 1435; then known=1; fi
touch "seen-$why"
if [ -z "$known" ]; then
  # Before the message: with no mark it would come again every 5 min.
  touch "said-$why"
  timeout 60 notify send --name "forgerie-falls-$HOST" --summary "${FORGERIE_ALERT_PREFIX:-}$summary" \
    --body "${FORGERIE_ALERT_PREFIX:-}$body On $HOST: journalctl -u forgerie-falls." || {
    rm -f "said-$why"
    exit 1
  }
fi
rm -f reason
