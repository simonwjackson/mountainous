# Emergency kit

Makes one folder for a USB stick. With it and its passphrase, Simon or Laure read every
password in Simon's Bitwarden after a fire at home. Any computer with a web browser is enough.

    ./setup      once, and after a change of programs.nix: links the pinned programs as ./tools
    ./run        the tool's window; also renews a kit. Over waypipe: waypipe ssh simon@aka .../run

First set up `sources`, as HELPERS.md says. The kit goes to `~/kit`. The window asks for the
Bitwarden master password and a passphrase, and for a two-step code only when one is needed.
When `~/kit` holds a kit, it asks for that one's passphrase and tries it there, so the paper
stays valid; "Use a new one" asks for a new one twice. An older kit stays until the new one has
passed its check.

    ./to-stick new ~/kit STICK       copies it beside the old kit on the stick and reads it back
    ./to-stick finish ~/kit STICK    after somebody opened it there: takes the old one's place

## What it makes

| File | What it is |
| --- | --- |
| `OPEN-ME.html` | the page, with every item of the vault, locked. Search, passwords, one-time codes |
| `kit.age` | the whole export, the master password, and the server's restic repository with its password, guide and the locked main key: one tar, locked with `age` and the same passphrase |
| `READ-ME.txt` | how to open it, also without the page. No secret in it |

Not in the page: files attached to items (they are in the server's copy) and the trash. The page
shows SSH keys. It only names passkeys: they are in `all-passwords.json`, and
`for-the-helper.txt` says how to use them.

## Where the secrets go

- `bw` runs in a user, mount and process namespace of its own (`vault.py`, `vault_inside.py`). Its
  data folder, home and temp folder are a tmpfs there. The kernel removes it with the last
  process, and that ends when the tool does, also when it is killed.
- Three of its outputs hold secrets: `login --raw` prints the session key, `export --raw` and
  `list items --raw` print the vault. All go to pipes. Without `--raw`, `export` writes a plain
  file into the current folder; that folder is the tmpfs too. stderr is read to tell errors
  apart, never shown.
- The master password goes to `bw` through a pipe (`--passwordfile /dev/fd/N`), the session key in
  its environment. A two-step code is an argument: `bw` takes it no other way. It works once.
- `run` forbids swap for the tool and all it starts. Crash dumps are off.

## Where things are

`window.py` the window, `kit.py` the steps, `vault.py` the export, `sources.py` the server's
copy, `sealed.py` writing and opening the kit, `content.py` the text files. `page/` is the source
of `page.html`; after a change: `cd page && npm ci --ignore-scripts && node build.mjs`.

For a try with a made-up account: `KIT_SERVER`, `KIT_EMAIL`, `KIT_SOURCES` and another `HOME`.
