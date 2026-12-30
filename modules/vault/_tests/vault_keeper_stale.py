# aka is off while yari and fuji go on. Then both of those are away and aka comes
# back: its copy is old, and what the others confirmed must not get lost.
off(aka, "aka")
wait_holder("yari")
wait_ready("fuji")
log = save("on-yari")
oracle(False)
on_(aka, "aka")
time.sleep(12)
with subtest("an old copy does not start without a word"):
    print(aka.fail("vault here"))
    assert "anyway" in aka.fail("vault here")
    assert answers() == []
with subtest("what the others confirmed is set aside, also after a second term"):
    print(aka.succeed("vault here anyway"))
    assert lost(log) > 0
    aka.succeed("systemctl restart vault-keeper-vault")
    aka.wait_until_succeeds(f"curl -fs -m 2 http://{ADDRESS['aka']}/api/config", timeout=90)
    oracle(True)
    wait_holder("aka", 150)
    wait_ready("yari")
    wait_ready("fuji")
    time.sleep(5)
    look()
    for m in (yari, fuji):
        told, kept = aside(m, log)
        print("ASIDE", told, kept)
        assert told == kept > 0
        assert alerts(m, "may have been told")
