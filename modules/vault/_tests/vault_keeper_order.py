# `vault here` on aka is interrupted by a loss of power. The order stays on its disk.
oracle(False)
aka.wait_until_fails(f"curl -fs -m 2 http://{ADDRESS['aka']}/api/config", timeout=60)
time.sleep(3)
print(aka.execute(f"(vault here >/tmp/h 2>&1 &) ; for i in $(seq 1500); do test -e {D}/by-hand && break; sleep 0.02; done; cat {D}/by-hand; sync"))
off(aka, "aka")
oracle(True)
time.sleep(60)
print(yari.execute("(vault here || true; vault here anyway) 2>&1"))
wait_holder("yari")
wait_ready("fuji")
log = save("on-yari")
assert lost(log) == 0
on_(aka, "aka")
with subtest("the old order does not take the vault from the machine that has it"):
    for i in range(9):
        time.sleep(10)
        assert answers() == ["yari"], answers()
    assert holder() == "yari"
    look()
    assert lost(log) == 0
