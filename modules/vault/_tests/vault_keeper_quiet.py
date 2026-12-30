# What must reach Simon's phone although the vault answers.
aka.succeed("vault here")
with subtest("a machine is gone for good: a stand-in and a voter"):
    off(fuji, "fuji")
    save("fuji-gone", 3)
    time.sleep(450)
    save("later", 3)
    look()
    assert alerts(aka, "has no fresh copy") and alerts(aka, "A voter")
with subtest("changes lie on one machine alone, and nobody saves after them"):
    aka.succeed(f"iptables -N cut; iptables -I OUTPUT -j cut; iptables -A cut -d {IP['yari']} -p tcp --dport 8223 -j DROP")
    time.sleep(25)
    save("alone", 2)
    time.sleep(400)
    look()
    assert alerts(aka, "on one machine only")
    aka.succeed("iptables -F cut")
    wait_ready("yari")
with subtest("the disk is full"):
    aka.execute("dd if=/dev/zero of=/var/lib/fill bs=1M")
    time.sleep(150)
    look()
    assert alerts(aka, "cannot save")
