# aka is well, but does not reach Tailscale's API. yari holds the vault and stops.
yari.succeed("vault move yari")
wait_ready("aka")
wait_ready("fuji")
cut(aka, [CLOUD])
yari.succeed("systemctl stop vault-keeper-vault")
dead.add("yari")
print("TOOK", wait_holder("fuji", 100))
