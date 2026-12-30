# Alarms when Rakku is dead

`modules/monitoring/notifications/alarm-relay.nix` says how it works. It runs on Yari:
`journalctl -u alarm-relay`. What it has told lies in `/var/lib/alarm-relay/state.json`.

Aka looks once a day whether an alarm would arrive: `alarm-relay-look.service`. By hand,
on any server: `NOTIFY_TOKEN_FILE=/run/secrets/notify-agent-token notify second-way`.

## When the setup failed

`alarm-relay-setup` tries three times a day. Look at `journalctl -u alarm-relay-setup`,
mend it, then `systemctl reset-failed alarm-relay-setup; systemctl start alarm-relay-setup`.
It goes on with the account and the room that it has, and starts the relay. When
`/var/lib/alarm-relay/helper` is still there, an admin account that it names may still work:
the next good run switches it off.

## When Unzen is back

Unzen's storage and media alarms do not use the second way yet. They show ntfy tokens of
their own (`storage-alerts-token`, `media-subscriber-token`), and the relay takes only the
agents' token, `notify-agent-token`. So with Rakku dead they are lost. Give those services
the agents' token for the relay, or let the relay know theirs.

The relay knows an alarm by its sender and title, not by its text. So `storage-alert` must
name the disk or the problem in the title, or a second problem is taken for the first one.
