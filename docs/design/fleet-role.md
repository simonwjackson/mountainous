# The `fleet` role: agents run the machines, also while Simon sleeps

State: a plan, nothing built (Dec 28, 2026). Stage 2 of [fuji.md](fuji.md). *Measured* is said where it is so; times are estimates of my own work.

**What Simon gets:** no question per job or step. Agents build, switch and repair by themselves, at night too. A change that goes wrong goes back by itself. His chats and files have a copy that no agent can delete. In the morning there is one short summary. He is asked only for what cannot be undone, and such a step waits alone while all else goes on.

## How a change goes

1. An agent commits to mountainous. The machine's new system is built and compared with the one that runs: what stops, what restarts, what changes version.
2. A second agent, never the one who wrote it, reads it and says yes or no.
3. `fleet switch MACHINE COMMIT`. **One machine first**, the others only when its checks have passed. fuji and the machine with its copies never within the same hour.
4. The machine itself checks its health: its list of services, disk, Tailscale. Not healthy, or no answer within 10 minutes: it goes back to the system before. A new kernel gets one start only; when that start fails, the next one takes the old kernel. Neither needs an agent or the network.
5. A line in the log, on another machine.

## Who may do what

| Who | May | May not |
| --- | --- | --- |
| Ordinary agents | build on the build machines as `builder`; ask for a switch; install an app on Simon's devices by a named command; look | root anywhere, `sudo`, the secrets |
| `fleet`, a service on fuji with an account and key of its own | do the steps above, restart named services, open a repair shell for a set time | delete the locked copy; read the key of the secrets |
| Simon | all | - |

**No agent holds the key.** A small service holds it and does only what its rules allow, whoever asks. So any main agent may ask, day or night, and nobody has to judge who asks. **A free root shell is the exception:** only for a worker that was started for repairs, one at a time, one machine, one hour, everything written down.

**The honest gap:** Forgerie cannot yet tell such a worker from any other, since all run as one account. Until step 8 the shell is open to every agent who gives a reason, but logged. That is order, not a lock.

## What stays with Simon

Wiping a disk; deleting data for good; the last step of a key change; spending money. Everything else is made undoable: what would be deleted is set aside for 14 days, then goes.

## What exists, what is missing

| Part | Today | Missing | Does not protect against |
| --- | --- | --- | --- |
| Built and compared first | done by hand each time | as a fixed step | a mistake that a comparison does not show |
| Goes back by itself | only for single apps (60 s, `app-profiles`); one start for a new system: tried on fuji on Dec 28 | for whole systems | **data that a new version has changed**; so such services get a copy before the switch |
| One machine first | habit | a rule in the service | a fault that shows only on the second kind of machine |
| Second agent | in use (8d35) | the service asks for its yes | two agents with the same mistake |
| Copies nobody can delete | fuji can only add to the store on aka | aka: agents have root there. A copy with a lock | what was wrong before the copy |
| Trial restore | once, Dec 28, by hand: 99 of 99 databases | every week, by itself | - |
| Log and summary | none | both | - |

**The locked copy.** Any machine that `fleet` looks after can lose its copies to `fleet`. So the second copy goes to a place whose storage itself refuses to delete for 30 days, whoever asks. I recommend rented storage with such a lock, about 100 GB, encrypted before it leaves. The price has to be looked up; it is Simon's decision.

## Steps

| # | Step | Time | Can break |
| --- | --- | --- | --- |
| 1 | Count who signs in as root and as `simon`, by script, for a week. *Measured before the move, 7 days: unzen 3,344 times as root, fuji 2,135, yari 1,369, aka 910* | 30 min, then a week beside the rest | nothing |
| 2 | `switch` with the way back; tried on yakushi by a system that is broken on purpose | 2 to 3 h | yakushi, for some minutes |
| 3 | The service: rules, second yes, order of machines, log, morning summary | 3 to 4 h | nothing; the old way still works |
| 4 | The locked copy and a weekly trial restore | 2 h, after Simon chose the place | nothing |
| 5 | `builder` on the build machines, a key of its own for fuji's agents, named commands for the devices | 3 to 4 h | builds and app installs, if a script is forgotten |
| 6 | Agents out of root: one machine at a time, each after a quiet week. `id_rsa` leaves fuji with the last one | 20 min each | what step 1 did not see. Way back: one line, given by `fleet` |
| 7 | The new key for the secrets, six steps in [fuji.md](fuji.md), section 2 | 2 h, 10 min of Simon, then 2 to 3 h for the secrets themselves | a machine without its secrets; so one first |
| 8 | Forgerie: a worker of the role gets an account of its own | open: work in Forgerie, not looked at closely | - |

**Together 8 to 16 hours of mine for steps 1 to 5 and 7**, in pieces. The table adds up to about 16; stage 1 took about half of what I had estimated (3 to 4 hours, done in about 1.5). Reviews are not in it. Step 6 takes weeks by the calendar, because of the quiet weeks. The gain comes early: after step 3 agents switch machines by themselves, with a way back.

## What stays open

- **zao:** its agents' account has `sudo` without a password, the key of the secrets lies there, and the old Forgerie still runs. Until zao moves to main-candidate, it is the hole in all of this.
- **`simon@` on the build machines is as good as root**, and every build uses it. So step 5 has to come before step 6.
- **myoko is Simon's desktop:** it switches only at night or when nobody uses it, and never restarts by itself.
- **Whoever writes to main-candidate decides what the machines become.** Two agents that both want harm could do it. The locked copy is what remains then.
