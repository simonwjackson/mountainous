"""The words in the kit, outside the page itself."""

READ_FIRST = """\
This folder is the opened emergency kit. It is not locked, so delete it when you
are done.

The easy way to read the passwords is the page OPEN-ME.html on the stick.

all-passwords.json      every password, as Bitwarden exports it. Any Bitwarden
                        app or website can take it in: Tools, Import data,
                        "Bitwarden (json)".
bitwarden-sign-in.txt   Simon's sign-in for Bitwarden
for-the-helper.txt      how somebody technical brings the server back
"""

HELPER_TEXT = """\
You do not need this to read the passwords: the page shows them all.

This brings back Simon's whole Bitwarden server (Vaultwarden), with the files
that are attached to passwords and with other people's accounts. You need nothing
from the old home. You need a computer with Docker or Nix, and the internet to
fetch the programs.

1. Save the whole kit: choose kit.age on the page, or run
       age -d -o emergency-kit.tar kit.age
2. Unpack it and go into the folder:
       tar -xf emergency-kit.tar
       cd emergency-kit
3. Open vault-guide.md. Skip its steps 1 and 2: they fetch the copy, and you
   have it already, as the folder "repo". Start at
       3. Restore it and start it
   When restic asks for a password, it is the line in vault-copy-password.txt.
4. Do its step 4 with the sign-in in bitwarden-sign-in.txt.
5. Delete the unpacked files when you are done. They are not locked.

zao-master-key.age is Simon's main key. It has a passphrase of its own. It opens
the other secrets of the machines at home (the project mountainous on GitHub).

state-backup.md says how the data of the other servers comes back. Its passwords
are in state-backup-yari.yaml and state-backup-rakku.yaml, which the main key opens.
"""


def read_me(made):
    return f"""\
EMERGENCY KIT, made on {made}

Double-click OPEN-ME.html. It opens in your web browser and asks for the
passphrase. It works without the internet.

Keep the three files together in this folder.


When the page does not work

kit.age holds everything, locked in the public "age" format.

1. Get the program age: https://github.com/FiloSottile/age/releases
2. In a terminal, in this folder:
       age -d -o emergency-kit.tar kit.age
       tar -xf emergency-kit.tar
3. Open the new folder emergency-kit and read read-first.txt.
""".replace("\n", "\r\n")
