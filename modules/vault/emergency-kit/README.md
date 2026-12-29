# Emergency kit

Makes one folder for a USB stick. With it and its passphrase, Simon or Laure get back into
their passwords after a fire at home. Any computer with a web browser is enough to read them.

    ./setup      once: links the pinned programs (age, python3, restic, foot) into ./tools
    ./run        the tool in its own window; also renews a kit
    ./make-kit   the same in the terminal you are in

First set up `sources`, as HELPERS.md says.

## What it makes

| File | What it is |
| --- | --- |
| `OPEN-ME.html` | the page. It holds a small locked part: sign-ins, guide, main key, password of the vault's copy |
| `kit.age` | everything, also the restic repository: one tar, locked with `age` and the same passphrase |
| `READ-ME.txt` | how to open it, also without the page. No secret in it |

The small part is there twice, because a page opened from a stick may not read the file beside
it, and because the page must stay small enough for a phone while the vault's copy grows.

## Where things are

`kit.py` the flow, `terminal.py` questions, `content.py` all texts and the list of sign-ins,
`sources.py` fetching and restic, `sealed.py` writing and opening the kit. `page/` is the source
of `page.html`; after a change: `cd page && npm ci --ignore-scripts && node build.mjs`.
Pinned: age-encryption 0.4.0, esbuild 0.27.2, @scure/bip39 2.0.1 (the word list) by
`page/package-lock.json`; the programs by one nixpkgs commit in `setup`.

## Try it with made-up data

    test/made-up                     # a made-up vault, needs the internet once
    python3 test/drive.py make renew # runs the tool in a pty and looks for leaks
    test/restore                     # restores from kit.age alone, with the guide's commands
