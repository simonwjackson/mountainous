#!/usr/bin/env bash
# The Memphis taskbar and session parity items (the approved parity mock,
# /tmp/tandem/memphis-parity-mock, items 3 to 9), against the real Memphis
# Desktop in a private headless sway session: a virtual pointer and
# keyboard for what a person does, the harness's IPC for what the
# compositor sends (the windows menu call, chrome cycle messages, a volume
# or brightness change).
#
#   - minimized windows keep their raised button; a click on the active
#     button minimizes it, on a minimized one restores it alone;
#   - a button's right click: Restore, Move to, Minimize, Maximize, Close;
#     Move to names each page by its apps (never a number) and, on a
#     minimized window, changes its home only;
#   - no page number anywhere: drawn strings, menu rows, tooltips; a page
#     divider is a plain groove: no head, no tooltip, no keyboard stop and
#     no text on it;
#   - the taskbar's own right click: Minimize All, Minimize Other, Restore
#     All, Find...;
#   - the windows menu IPC: an address or the focused window, at a point or
#     at its own corner; anything else is ignored;
#   - held Super+Tab: the Cool Switch, its order, stale messages, commit
#     and cancel, a minimized window restored by a commit;
#   - Start: Lock at once, Shut Down Myoko (remembered choice, the warning
#     line, modal checker, the same commands), Log Off's confirmation,
#     System Properties, Documents and Favorites through Launcher, (Empty);
#   - the volume and brightness pop-up: placement, 1.5 s, Muted, and no
#     pop-up while a window is open or for values a state sheet loads.
#
# Session commands and Launcher's scopes are logging stubs (session.sh):
# nothing locks, sleeps, reboots, powers off, logs out or starts an app.
# checks.memphis-desktop runs it; by hand:
#
#   modules/desktop/shell/quickshell/theme-dev/memphis/taskbar.sh <shell dir> [work dir]
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
shell_dir=$(realpath "${1:?shell dir}")
work=$(realpath -m "${2:-$(mktemp -d "${TMPDIR:-/tmp}/memphis-taskbar.XXXXXX")}")
# shellcheck source=session.sh
. "$here/session.sh" "$shell_dir" "$work" 2880x1800
trap 'echo quit >&3 2>/dev/null; session_stop' EXIT

fail=0
pass=0
for _ in $(seq 50); do memphis current | grep -q '"loaded":"memphis"' && break; sleep 0.2; done
memphis set tb-normal >/dev/null
for _ in $(seq 100); do memphis places | grep -q '"vol"' && memphis places | grep -q '"clock"' && break; sleep 0.2; done
sleep 1

mkfifo "$work/pointer"
python3 "$here/pointer.py" "$work/pointer" 1920 1200 > "$work/pointer.log" 2>&1 &
session_pids+=($!)
exec 3>"$work/pointer"
for _ in $(seq 50); do grep -q ready "$work/pointer.log" && break; sleep 0.1; done
grep -q ready "$work/pointer.log" || { cat "$work/pointer.log" >&2; echo "no virtual pointer" >&2; exit 1; }

at() { echo "move $1 $2" >&3; sleep 0.25; }
centre() {
  for _ in $(seq 30); do memphis places | grep -q "\"$1\"" && break; sleep 0.1; done
  memphis places | python3 -c 'import json,sys; d=json.load(sys.stdin); p=d[sys.argv[1]]; print(round(p["x"]+p["w"]/2), round(1200 - d["barHeight"]/2))' "$1"
}
click_at() { at "$1" "$2"; echo down >&3; sleep 0.05; echo up >&3; sleep 0.35; }
click() { click_at $(centre "$1"); }
right() { at $(centre "$1"); echo right >&3; sleep 0.35; }
settle() { for _ in $(seq 30); do memphis menu | grep -q "open=$1\$" && break; sleep 0.1; done; sleep 0.2; }
item() { local r=""; for _ in $(seq 20); do r=$(memphis item "$1" "$2"); [ -n "$r" ] && break; sleep 0.1; done; echo "$r"; }
key() { wtype -k "$1"; sleep 0.25; }
# Click a cascade row. A cascade can come up dead to a pointer that jumps
# into it (no hover, no press; seen 1 to 2 times in 100, also before this
# work); re-open it (hover another top row, then the parent) until its row
# takes the hover, at most three times, and say so.
pick() {  # pick <parent row> <other top row> <row text>
  local x y n
  for n in 1 2 3; do
    at $(item 0 "$1")
    read -r x y <<< "$(item 1 "$3")"; at "$x" "$y"; at $((x + 2)) "$y"
    memphis menu | grep -qF "cursor=$3 " && break
    echo "NOTE the $1 cascade re-opened before it took the hover"
    at $(item 0 "$2")
  done
  click_at "$x" "$y"
}
letter() { wtype "$1"; sleep 0.25; }
ok() { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=1; }
# check <label> <python expression over T (tasks), L (the harness log), C (commands.log), M (menu line), P (popup), Y (cycle)>
check() {
  local out
  out=$(python3 - "$2" <<EOF 2>&1
import json, sys
T = json.loads('''$(memphis tasks)''')
L = '''$(memphis commands)'''.split("|")
C = open("$work/commands.log").read() if __import__("os").path.exists("$work/commands.log") else ""
M = '''$(memphis menu)'''
P = json.loads('''$(memphis popup)''')
Y = json.loads('''$(memphis cycleState)''')
ok = eval(sys.argv[1])
print("ok" if ok else "no: tasks=%s menu=%s log=%s popup=%s cycle=%s" % (json.dumps([[t["i"], t["page"], t["min"], t["active"]] for t in T]), M, L[-6:], P, Y))
EOF
)
  if [ "$out" = ok ]; then ok "$1"; else bad "$1 -> $out"; fi
}
# Pages are never numbered (Simon): no drawn string, menu row or tooltip
# says "page 3", no page has a head, and no text is drawn on a divider.
nonumbers() {
  local out
  out=$(memphis strings | python3 -c '
import json, re, sys
d = json.load(sys.stdin)
bad = [t for t in d["drawn"] + d["tips"] if re.search(r"\bpage\s*\d", t, re.I)]
marked = [v for v in d["dividers"] if v["text"]]
print("ok" if not bad and not d["pages"] and not marked else "no: %s %s %s" % (bad[:5], d["pages"][:3], marked[:3]))')
  if [ "$out" = ok ]; then ok "$1: no page number drawn"; else bad "$1: $out"; fi
}
mins() { memphis tasks | python3 -c 'import json,sys; print(" ".join(str(t["i"]) for t in json.load(sys.stdin) if t["min"]))'; }
reset() { memphis set tb-normal >/dev/null; sleep 0.8; }
# Open Start by its button and wait until its surface has the keyboard (a
# loaded machine maps it a moment after MenuState opens it).
startmenu() { click start; settle start; sleep 0.5; }

# ---------------------------------------------------------------- minimize and restore
reset
click win0;  check 'a click on the active button minimizes it (shared hide)' 'T[0]["min"] and not T[0]["active"] and "hide 0" in L'
check 'the minimized window keeps its button in its home band' '[t["i"] for t in T] == [0, 1, 2, 3, 4] and T[0]["page"] == 1'
memphis places | grep -q '"win0"' && ok 'its button is still on the taskbar' || bad 'no win0 button'
click win0;  check 'a click on a minimized button restores it, focused' 'not T[0]["min"] and T[0]["active"] and L[-1] == "show 0 1"'
click win1;  check 'a click on another button brings it forward' 'T[1]["active"] and not T[1]["min"] and "activate 1" in L'
reset
nonumbers 'the taskbar'
# Three pages: two dividers, each a 2-u groove in the gap between two
# pages' buttons (3 u, the groove, 3 u). Drawn only: no place (so no
# click, hover or tooltip) and no stop in the taskbar's keyboard order
# (Start, Quick Launch's Show Desktop, then the windows).
divs=$(memphis places | python3 -c '
import json, sys
g = json.load(sys.stdin)
u, e = 2 / g["dpr"], 0.01
wins = [p for k, p in g.items() if k.startswith("win") and isinstance(p, dict)]
def groove(v):
    before = any(abs(p["x"] + p["w"] + 3 * u - v["x"]) < e for p in wins)
    after = any(abs(v["x"] + v["w"] + 3 * u - p["x"]) < e for p in wins)
    return abs(v["w"] - 2 * u) < e and before and after
d = g["dividers"]
order = g["focusOrder"]
ok = len(d) == 2 and all(groove(v) for v in d) and not any(k.startswith("page") for k in g) \
    and not any(k.startswith("page") for k in order) and order[:7] == ["start", "quick", "win0", "win1", "win2", "win3", "win4"]
print("ok" if ok else "no: %s %s" % (json.dumps(d), order))')
[ "$divs" = ok ] && ok "two dividers between three pages: a groove in the gap, no head, no keyboard stop" || bad "dividers: $divs"
startmenu; letter w; settle start
nonumbers 'Start > Windows'
memphis menu | grep -q 'path=Windows ' && ok 'Start > Windows opens' || bad "Windows: $(memphis menu)"
key Escape; key Escape; settle ''

# ---------------------------------------------------------------- the window menu
reset
right win2; settle winmenu
check 'a right click on a button opens its window menu' 'M.endswith("open=winmenu")'
at $(item 0 "Move to"); check 'Move to cascades' 'M.startswith("path=Move to ")'
nonumbers 'the window menu and Move to'
[ -n "$(item 1 "Beside Ghostty and Chromium")" ] && [ -n "$(item 1 "Beside Zed")" ] && [ -n "$(item 1 "New page")" ] \
  && ok 'Move to names each page by its other apps, then New page' || bad 'Move to rows'
pick "Move to" Minimize "Beside OBS Studio";  settle ''
check 'Move to > Beside OBS Studio moves the window, the menu closes' 'L[-1] == "move 2 3" and M.endswith("open=")'
right win1; settle winmenu; letter n; settle ''
check 'Mi&nimize from the window menu' 'T[1]["min"] and L[-1] == "hide 1"'
right win1; settle winmenu
pick "Move to" Minimize "Beside Zed"; settle ''
check 'Move to on a minimized window changes only its home' 'L[-1] == "home 1 2" and [t for t in T if t["i"] == 1][0]["page"] == 2 and [t for t in T if t["i"] == 1][0]["min"]'
right win1; settle winmenu; letter r; settle ''
check 'Restore from the window menu: back on its new home page' 'L[-1] == "show 1 2" and not [t for t in T if t["i"] == 1][0]["min"]'
reset
right win3; settle winmenu; letter x; settle ''
sleep 0.3
grep -q 'hl.dsp.focus({ window = "address:0x1003" }) ; dispatch hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })' "$work/commands.log" \
  && ok 'Ma&ximize focuses that window and maximizes it' || bad "Maximize: $(tail -2 "$work/commands.log")"
right win4; settle winmenu; key Up; key Return; settle ''
check 'Close (Up from nothing reaches the last item, Enter)' 'L[-1] == "close 4"'
right win0; settle winmenu; key Escape; settle ''
check 'Esc closes the window menu' 'M.endswith("open=")'

# ---------------------------------------------------------------- the taskbar's own menu
reset
click_at 1500 1185; sleep 0.2
check 'a left click on the empty taskbar opens nothing' 'M.endswith("open=")'
at 1500 1185; echo right >&3; sleep 0.4; settle tbmenu
check 'a right click on the empty taskbar opens its menu' 'M.endswith("open=tbmenu")'
nonumbers 'the taskbar menu'
click_at $(item 0 "Minimize Other Windows"); settle ''
check 'Minimize Other Windows keeps the front window' 'sorted(t["i"] for t in T if t["min"]) == [1, 2, 3, 4] and not T[0]["min"]'
at 1500 1185; echo right >&3; sleep 0.4; settle tbmenu
click_at $(item 0 "Minimize All Windows"); settle ''
check 'Minimize All Windows: every window, every button stays' 'all(t["min"] for t in T) and len(T) == 5'
at 1500 1185; echo right >&3; sleep 0.4; settle tbmenu
click_at $(item 0 "Restore All Windows"); settle ''
check 'Restore All Windows (Show All) brings every one back to its page' 'not any(t["min"] for t in T) and [t["page"] for t in T] == [1, 1, 2, 2, 3]'
at 1500 1185; echo right >&3; sleep 0.4; settle tbmenu
click_at $(item 0 "Find..."); settle ''
settle find
check 'Find... opens Super+P (the Find window)' 'M.endswith("open=find")'
key Escape; settle ''

# ---------------------------------------------------------------- the windows menu IPC
reset
memphis windowMenu "" -1 -1 >/dev/null; settle winmenu
pos=$(memphis geometry | python3 -c 'import json,sys; p=json.load(sys.stdin)["panels"][0]; print(round(p["x"]), round(p["y"]))')
[ "$pos" = "4 40" ] && ok "windows menu '' -1 -1: the focused window's menu at its corner ($pos)" || bad "windows menu '' -1 -1 at $pos"
memphis windowMenu 1002 700 300 >/dev/null; sleep 0.4
pos=$(memphis geometry | python3 -c 'import json,sys; p=json.load(sys.stdin)["panels"][0]; print(round(p["x"]), round(p["y"]))')
[ "$pos" = "700 300" ] && ok "windows menu 1002 700 300: at the point" || bad "windows menu at a point: $pos"
memphis windowMenu 0x1003 1915 1190 >/dev/null; sleep 0.4
memphis geometry | python3 -c '
import json,sys; g=json.load(sys.stdin); p=g["panels"][0]
sys.exit(0 if p["x"] + p["w"] <= g["w"] + 0.5 and p["y"] + p["h"] <= g["h"] - g["places"]["barHeight"] + 0.5 else 1)' \
  && ok 'windows menu at the screen corner: moved up and left, inside' || bad 'windows menu at the corner: outside'
memphis closeAll >/dev/null; sleep 0.3
[ "$(memphis windowMenu zz 10 10)" = invalid ] && ok 'windows menu with a non-hex address: ignored' || bad 'non-hex address accepted'
[ "$(memphis windowMenu ffff 10 10)" = none ] && ok 'windows menu for no live window: ignored' || bad 'unknown address accepted'
check 'nothing opened for them' 'M.endswith("open=")'

# ---------------------------------------------------------------- held Super+Tab
reset
seq=$(( $(date +%s) % 100000 * 10 ))
memphis cycle step 2 $((seq + 1)) >/dev/null; sleep 0.4
check 'step 2: the Cool Switch opens on the window after the quick press' 'Y["open"] and Y["box"] is not None and Y["target"] == Y["order"][2 % len(Y["order"])]'
memphis geometry | python3 -c '
import json,sys; g=json.load(sys.stdin); c=g["cool"]; W,H=g["w"],g["h"]-g["places"]["barHeight"]
sys.exit(0 if abs(c["x"] + c["w"]/2 - W/2) <= 1 and abs(c["y"] + c["h"]/2 - H/2) <= 1 else 1)' \
  && ok 'the Cool Switch stands in the middle above the taskbar' || bad 'Cool Switch not centred'
memphis cycle step 3 $((seq + 2)) >/dev/null; sleep 0.2
[ "$(memphis cycle step 2 $((seq + 1)))" = stale ] && ok 'an older step is dropped' || bad 'stale step accepted'
check 'step 3 holds' 'Y["target"] == Y["order"][3]'
nonumbers 'the Cool Switch'
t3=$(memphis cycleState | python3 -c 'import json,sys; print(json.load(sys.stdin)["target"])')
memphis cycle commit 3 $((seq + 4)) >/dev/null; sleep 0.4
check 'commit: the box closes and the window comes forward' 'not Y["open"] and L[-1] == "activate %d" % (int("'"$t3"'") - 1000)'
[ "$(memphis cycle step 3 $((seq + 3)))" = stale ] && ok 'a step that arrives after its commit is dropped' || bad 'late step accepted'
check 'the late step opened nothing' 'not Y["open"]'
memphis cycle step 2 $((seq + 5)) >/dev/null; sleep 0.2
memphis cycle cancel 0 $((seq + 6)) >/dev/null; sleep 0.3
check 'cancel closes it and switches nothing' 'not Y["open"] and L[-1] == "activate %d" % (int("'"$t3"'") - 1000)'
# A minimized window takes part; a commit on it restores it alone.
reset
right win3; settle winmenu; letter n; settle ''
memphis cycle step 2 $((seq + 7)) >/dev/null; sleep 0.2
n=1; for _ in 1 2 3 4 5 6; do
  t=$(memphis cycleState | python3 -c 'import json,sys; print(json.load(sys.stdin)["target"])')
  [ "$t" = 1003 ] && break
  n=$((n + 1)); memphis cycle step $((n + 1)) $((seq + 7 + n)) >/dev/null; sleep 0.15
done
memphis at cool rect:coolSwitchTitle | grep -q '(minimized)' && ok 'the title box says the window is minimized' || bad "title: $(memphis at cool rect:coolSwitchTitle)"
memphis cycle commit $((n + 1)) $((seq + 20)) >/dev/null; sleep 0.4
check 'a commit on a minimized window restores it' 'L[-1] == "show 3 2" and not T[3]["min"]'

# ---------------------------------------------------------------- Start: session
reset
startmenu; letter k; settle ''
sleep 0.3
grep -q '^loginctl lock-session$' "$work/commands.log" && ok 'Start > Lock Myoko locks at once (stubbed)' || bad "no lock: $(cat "$work/commands.log")"
startmenu; letter u; settle shutdown
check 'Start > Shut Down... opens Shut Down Myoko' 'M.endswith("open=shutdown")'
nonumbers 'Shut Down Myoko'
[ "$(memphis shutChoice)" = standby ] && ok 'it opens on Stand by the first time' || bad "first choice $(memphis shutChoice)"
memphis at shutdown rect:shutDownWarning | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["text"].strip() == "" else 1)' \
  && ok 'Stand by: no warning line' || bad 'warning under Stand by'
click_at 300 300; sleep 0.3
check 'a click on the checker does nothing (modal)' 'M.endswith("open=shutdown")'
letter r; sleep 0.2
[ "$(memphis shutChoice)" = restart ] && ok 'R chooses Restart' || bad "R chose $(memphis shutChoice)"
memphis at shutdown rect:shutDownWarning | grep -q 'Open windows close without saving.' && ok 'Restart: the red warning line' || bad 'no warning under Restart'
key Down; [ "$(memphis shutChoice)" = logoff ] && ok 'Down moves the choice' || bad "Down chose $(memphis shutChoice)"
key Up
click_at $(memphis at shutdown shutDownOk); settle ''
sleep 0.3
grep -q '^systemctl reboot$' "$work/commands.log" && ok 'OK runs Restart (stubbed)' || bad "no reboot: $(tail -3 "$work/commands.log")"
[ "$(cat "$XDG_STATE_HOME/mountainous/memphis-shut-down")" = restart ] && ok 'the choice is remembered on disk' || bad 'not remembered'
startmenu; letter u; settle shutdown
[ "$(memphis shutChoice)" = restart ] && ok 'the dialog opens on the last choice OK'"'"'d' || bad "reopened on $(memphis shutChoice)"
before=$(wc -l < "$work/commands.log")
key Escape; settle ''
[ "$(wc -l < "$work/commands.log")" = "$before" ] && ok 'Esc cancels and runs nothing' || bad 'Esc ran something'
startmenu; letter u; settle shutdown; letter b; click_at $(memphis at shutdown shutDownCancel); settle ''
[ "$(wc -l < "$work/commands.log")" = "$before" ] && ok 'Cancel runs nothing and keeps the old choice' || bad 'Cancel ran something'
[ "$(cat "$XDG_STATE_HOME/mountainous/memphis-shut-down")" = restart ] && ok 'Cancel does not change the remembered choice' || bad 'Cancel changed it'
startmenu; letter u; settle shutdown; letter b; key Return; settle ''; sleep 0.3
grep -q '^systemctl suspend$' "$work/commands.log" && ok 'Stand by, Enter: suspends (stubbed)' || bad 'no suspend'
startmenu; letter u; settle shutdown; letter l; key Return; settle ''; sleep 0.3
grep -q 'hyprctl --instance 0 dispatch hl.dsp.exit()' "$work/commands.log" && ok 'Log off simon: the session exit (stubbed)' || bad 'no exit'
startmenu; letter l; settle logoff
check 'Start > Log Off simon... keeps its confirmation' 'M.endswith("open=logoff")'
letter n; settle ''

# ---------------------------------------------------------------- System Properties
click start; settle start; pick Settings Programs System...; settle sysprops
check 'Start > Settings > System... opens System Properties' 'M.endswith("open=sysprops")'
memphis geometry | python3 -c '
import json,sys; g=json.load(sys.stdin); w=g["window"]
sys.exit(0 if w and w.get("systemOk") and w.get("systemFacts") else 1)' && ok 'General: the facts and OK' || bad 'System Properties parts missing'
nonumbers 'System Properties'
key Return; settle ''
check 'Enter closes it' 'M.endswith("open=")'

# ---------------------------------------------------------------- Documents and Favorites
startmenu; letter d; settle start
check 'Documents opens with its first item' 'M.startswith("path=Documents cursor=Zed")'
key Return; settle ''; sleep 0.3
grep -q 'systemd-run --user --scope.* -- zeditor$' "$work/commands.log" && ok 'Documents > Zed launches through Launcher' || bad "no zeditor launch: $(grep systemd-run "$work/commands.log" | tail -1)"
startmenu; letter v; settle start
check 'Favorites lists the web apps by name' 'M.startswith("path=Favorites cursor=GitHub")'
key Return; settle ''; sleep 0.3
grep -q 'systemd-run .*--unit=app-webapp-github-.* -- chromium --app=https://github.com$' "$work/commands.log" && ok 'Favorites > GitHub launches the web app through Launcher' || bad "no web app launch: $(grep systemd-run "$work/commands.log" | tail -1)"
memphis lists empty >/dev/null; sleep 0.3
startmenu; letter d; settle start
check 'no recent applications: Documents holds (Empty), nothing selected' 'M.startswith("path=Documents cursor=- ")'
[ -n "$(item 1 "(Empty)")" ] && ok '(Empty) is shown' || bad 'no (Empty)'
key Escape; key Escape; settle ''
memphis lists full >/dev/null

# ---------------------------------------------------------------- the pop-up
reset
sleep 0.2
memphis setVolume 30 >/dev/null; sleep 0.3
check 'no pop-up for a value a state sheet just loaded (disarmed for 2 s)' 'P["id"] == ""'
sleep 2.2
memphis setVolume 55 >/dev/null; sleep 0.4
check 'a volume change shows the pop-up' 'P["id"] == "vol" and P["box"] is not None'
nonumbers 'the pop-up'
memphis geometry | python3 -c '
import json,sys; g=json.load(sys.stdin); b=g["popup"]; v=g["places"]["vol"]; top=g["h"]-g["places"]["barHeight"]
sys.exit(0 if b["y"] + b["h"] <= top + 0.5 and b["x"] >= 0 and b["x"] + b["w"] <= g["w"] + 0.5 and abs(b["x"] + b["w"]/2 - min(max(v["x"] + v["w"]/2, b["w"]/2), g["w"] - b["w"]/2)) <= 3 else 1)' \
  && ok 'the pop-up stands above the volume icon, inside the screen' || bad 'pop-up misplaced'
memphis at popup rect:volumePopupValue | grep -q '"55%"' && ok 'it shows the value' || bad "value: $(memphis at popup rect:volumePopupValue)"
sleep 1.6
check 'it goes after 1.5 s' 'P["id"] == ""'
memphis setMuted true >/dev/null; sleep 0.3
memphis at popup rect:volumePopupValue | grep -q '"Muted"' && ok 'mute shows Muted' || bad "muted: $(memphis at popup rect:volumePopupValue)"
memphis setMuted false >/dev/null
memphis setBrightness 35 >/dev/null; sleep 0.3
check 'a brightness change shows the brightness pop-up' 'P["id"] == "bri"'
click vol; settle vol
memphis setVolume 70 >/dev/null; sleep 0.3
check 'no pop-up while the Sound window is open' 'P["id"] == "" and M.endswith("open=vol")'
key Escape; settle ''

if grep -E "WARN scene|TypeError|ReferenceError" "$work/qs.log" >&2; then bad "QML warnings"; fi
echo "$pass checks passed"
[ $fail = 0 ] && echo MEMPHIS_TASKBAR_PASSED || { echo MEMPHIS_TASKBAR_FAILED; exit 1; }
