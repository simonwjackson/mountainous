# vault-keeper

Runs the password vault on one machine at a time, at one address. Each machine
that may run it has a keeper. How to use it: `docs/operations/vault-stand-ins.md`.

## Why there can never be two writers

A change counts only when the person's app was told that it is saved. So the
question is who can say "saved". Three things stand between a machine that
wrongly believes it holds the vault and that answer. Only the third looks at a
clock.

1. **The voters.** Vaultwarden is not reachable: the gate in front of it holds
   back every answer to a change (`gate.go`) until the voters have written the new
   state down in one transaction that says "if this machine still is the holder of
   this very term" (`Voters.Saved`). etcd refuses it to a machine whose term is
   over, and cannot decide at all without a majority. A holder that was frozen for
   an hour can write into its own files. It cannot tell anybody that this is saved,
   and those files go aside.
2. **Tailscale.** Each machine has a node and a key of its own. Before a new
   holder answers, Tailscale's control server has cut off the nodes of all others
   and given the name to the new one (`Front.Take`). People and apps cannot reach
   the old holder by name or by address.
3. **Time.** The voters' lease is 45 s. The holder counts 25 s from *before* its
   last renewal, on a clock that runs on while the machine sleeps. After that the
   gate is shut, also for reading, and the keeper kills Vaultwarden. This needs no
   network. When the keeper itself hangs, systemd's watchdog kills both 5 s later;
   Vaultwarden is a child in the same unit and dies with the keeper in any case.

Time alone protects one thing only: that nobody *reads* an old state for more than
25 s.

## Why nothing that was saved is lost

"Saved" also means: on another machine. The holder sends each new state to all
others and waits for the first (`Term.publish`). The voters keep the number of the
newest saved state, and a machine starts by itself only when its copy has that
state (`Covers`). When no other machine is there, the holder goes on alone and
the voters know that too: then nobody takes over by himself.

A state is the whole database (SQLite's online backup; only changed pages
travel), the attachments, the Sends, the key that signs logins, and the
certificate of the name.

Every term has a random id, and every state carries its line: the terms it was
made from, each with its last number (`State.Line`). So a machine can tell
whether a new state contains its own copy. If not, the copy goes to `aside/`
first, however many terms later that is, and only the machine that the voters
name as the holder may send such a state. Files beside the database are kept by
their contents, so a renewed certificate never changes a copy from before.

Voters without a record of the vault start nothing: somebody types `vault here`
where the newest copy is. A machine says that it is ready only while Tailscale
would let it take the name. The holder checks every 10 s what nobody would notice
(`watch.go`): changes on one machine alone, a stand-in or a voter that is away, a
disk that takes nothing.

A machine never starts from the files that Vaultwarden worked on. It starts from
the last whole copy, in a new folder. What an ended holder has beyond that copy
goes to `aside/`, Simon hears of it, and nothing is merged or deleted. Somebody may
have been told that it is saved, and the message says so.

## By hand

Without a majority of the voters no machine may hold the vault. `vault here`
starts it all the same, with Tailscale as the judge in the place of the voters:
the others are cut off there and marked `-stopped`, and every "saved" asks
Tailscale first. A machine that is marked, or that cannot ask, does not start the
vault. When the voters answer again, the machine becomes the holder in the usual
way, with a term higher than any before, and takes the marks off.

## What it trusts

- etcd, Tailscale's control server, and that a disk keeps what it said it wrote.
- Every machine in the list. One of them with a bad root can read the vault's
  files and can take the vault.
- That Vaultwarden changes nothing on a GET that a person would miss. Such a
  change is published within a second, without anybody waiting for it.

`checks.vault-keeper` runs it on five virtual machines with a writer that never
pauses, and stops, freezes and cuts off the holder.
