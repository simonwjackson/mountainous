# Alarms when Rakku is dead

`modules/monitoring/notifications/alarm-relay.nix` says how it works. It runs on Yari:
`journalctl -u alarm-relay`. What it has told lies in `/var/lib/alarm-relay/state.json`.

## When Unzen is back

Unzen's storage and media alarms do not use the second way yet. They show ntfy tokens of
their own (`storage-alerts-token`, `media-subscriber-token`), and the relay takes only the
agents' token, `notify-agent-token`. So with Rakku dead they are lost. Give those services
the agents' token for the relay, or let the relay know theirs.
