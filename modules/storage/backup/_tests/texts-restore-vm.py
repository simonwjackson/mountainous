import json

STORE = "/var/lib/dmail/store"
COPY = "/var/lib/texts-backup/copy"


def sql(words, db=f"{STORE}/messages.db"):
    return phone.succeed(f'sqlite3 -cmd ".timeout 9000" {db} "{words}"').strip()


def text(id, words, picture=None, folder=STORE):
    sql(f"insert into messages (id, peer, outgoing, text, time, state, read) values ({id}, '+15550100001', 0, '{words}', {id}, 'received', 1)", f"{folder}/messages.db")
    if picture:
        path = f"{folder}/mms/{picture}/0-a.jpg"
        phone.succeed(f"install -D /dev/null {path}; echo {picture} >{path}")
        sql(f"insert into message_parts values ({id}, 0, 'image/jpeg', 'a.jpg', '{path}', 1)", f"{folder}/messages.db")


def texts():
    return sql("select group_concat(text, ' ') from (select text from messages order by id)")


def newest():
    return json.loads(phone.succeed("restic-texts snapshots --json"))[-1]["short_id"]


def everything():
    """What a refused restore must leave as it was: the files, and dmail's process."""
    files = phone.succeed("cd /var/lib/dmail; find . -type f ! -name '*-shm' | sort | xargs sha256sum")
    return files + phone.succeed("systemctl show dmail -p MainPID -p ActiveState")


def snapshot_of(change):
    """A snapshot of the last copy with something wrong in it."""
    phone.succeed(f"rm -rf {COPY}; restic-texts restore {good}:{COPY} --target {COPY}; cd {COPY}; {change}; restic-texts backup --quiet {COPY}")
    return newest()


phone.wait_for_unit("dmail.service")
phone.wait_until_succeeds(f"test -s {STORE}/messages.db")
text(1, "one", "first")
text(2, "two")
phone.succeed("systemctl start restic-backups-texts")
good = newest()

with subtest("a good snapshot comes back, and what was there is kept"):
    sql("delete from messages")
    text(7, "later", "seventh")
    said = phone.succeed(f"texts-restore {good} 2>&1")
    assert "released: dmail runs" in said and "restored" in said, said
    assert texts() == "one two", texts()
    assert phone.succeed(f"cat {STORE}/mms/first/0-a.jpg").strip() == "first"
    phone.fail(f"test -e {STORE}/mms/seventh")
    before = phone.succeed("ls -d /var/lib/texts-backup/before-*/store").strip()
    assert sql("select text from messages", f"{before}/messages.db") == "later"
    phone.succeed(f"test -s {before}/mms/seventh/0-a.jpg", "systemctl is-active dmail restic-backups-texts.timer", "test ! -e /run/dmail-hold")

with subtest("a snapshot that is missing, empty or damaged changes nothing"):
    bad = {
        "missing": "deadbeef",
        "empty": snapshot_of("rm -r *"),
        "without its database": snapshot_of("rm messages.db"),
        "with a cut database": snapshot_of("truncate -s 9000 messages.db"),
        "with a picture less": snapshot_of("rm mms/first/0-a.jpg"),
    }
    was = everything()
    for what, id in bad.items():
        code, said = phone.execute(f"texts-restore {id} 2>&1")
        print(f"{what}: {said.strip().splitlines()[-1]}")
        assert code != 0, f"a snapshot {what} is restored"
        assert everything() == was, f"a snapshot {what} changed something"
    phone.fail("texts-restore")
    assert everything() == was

with subtest("while it is held, nothing starts dmail or the backup"):
    phone.succeed("dmail-state hold")
    phone.execute("busctl call org.dmail /org/dmail org.freedesktop.DBus.Peer Ping --timeout=3")
    phone.succeed("systemctl start dmail restic-backups-texts; sleep 1")
    phone.fail("systemctl is-active dmail")
    assert newest() == bad["with a picture less"]
    phone.succeed("dmail-state backup /var/lib/dmail-copy", "diff -r /var/lib/dmail /var/lib/dmail-copy", "dmail-state release")

with subtest("texts in two places: a unit fails, the backup goes on, and join makes them one"):
    phone.succeed("systemctl start texts-one-store")
    phone.succeed("sqlite3 /var/lib/dmail/messages.db < /etc/dmail-schema.sql")
    text(1, "elsewhere", "other", "/var/lib/dmail")
    phone.fail("systemctl start texts-one-store")
    phone.succeed("journalctl -u texts-one-store | grep -F 'TWO STORES OF TEXTS'", "systemctl is-failed texts-one-store")
    was = everything()
    phone.fail(f"texts-restore {good}")
    assert everything() == was
    phone.succeed("systemctl start restic-backups-texts")
    assert newest() not in bad.values()
    phone.succeed("dmail-state hold", "dmail-state join /var/lib/dmail-before-join", "dmail-state release")
    assert texts() == "one two elsewhere", texts()
    phone.succeed(f"test -s {STORE}/mms/other/0-a.jpg", "systemctl start texts-one-store")
