# The machine's half of `fleet switch` (fleet.py sends it there and calls it as root). docs/operations/fleet-switch.md
#
# The rule that all rests on: a new system runs, but is entered nowhere, until somebody outside has confirmed it. Neither the
# boot loader nor the system profile knows it before. So any start of the machine, for whatever reason, brings the system
# before, without a line of this file. The timer here is for a machine that still runs.
#
# Only bash and what every NixOS has: the machine may be small, and the way back must not need anything new. The units run
# with the programs of the system BEFORE. Nothing here deletes a system, a generation, a snapshot or data.
#
#   fetch NEW [STORE KEY]            the system comes into the store, and is held there
#   compare NEW                      what changes
#   begin ID NEW SECONDS RESTART START BY COMMIT PATIENCE VOTES-AWAY [UNIT...]
#                                    writes down what is here, arms the timer, and then switches, in a unit of the machine's own
#                                    RESTART: yes, or no: this machine never restarts by itself. START: same, or any: also a
#                                    system whose next start has something in it that this command cannot try
#                                    VOTES-AWAY: why it is switched although another vote for the vault is away, or nothing
#   votes_missing                    the other votes for the vault that do not answer
#   look ID                          for the caller: what runs, what failed since
#   confirm ID                       the caller found it well: from now on the machine starts with it too
#   back ID WHY                      back now
#   status                           for a person
set -u
export LC_ALL=C
[ -n "${PATH:-}" ] || export PATH=/run/current-system/sw/bin
R=/run/fleet-switch # gone after a start, as the switch itself
L=/nix/var/fleet-switch # beside the profiles: some machines have / in RAM, and what is needed after a start must not be there
P=/nix/var/nix/profiles/system
ROOTS=/nix/var/nix/gcroots/fleet-switch
BUS="org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager RuntimeWatchdogUSec"
# What systemd gives the two steps before it ends them, and in it what they give themselves: they end first, and in order.
CONFIRM=600 CONFIRM_ITSELF=440
BACK=1980 # as long as a confirmation can take, then 14 min of its own (`back`), and a rest; its PATIENCE comes on top
UNCHECKED="What runs was NOT checked"
HANG=120 # seconds without a sign of life from systemd, and the machine is restarted

refuse() { echo "$*" >&2; exit 2; }
running() { readlink -f /run/current-system; }
starts() { readlink -f $P; }
state() { cat $R/state 2>/dev/null; }
note() { mkdir -p $L; echo "$(date -u +%FT%TZ) $*" | tee -a $L/log; }
of_record() { sed -n "s/^$1=//p" $L/record 2>/dev/null; }

# record STATE WHY: on the disk, so that a person finds it after a restart. The state in /run says whether somebody is still at
# it: a step that begins is there before it is on the disk, and an end only after all is done (`ended`). So whoever looks in
# between sees a switch under way, and leaves the record alone.
record() {
  case $1 in trying | confirming | going-back) echo "$1" >$R/state ;; esac
  mkdir -p $L
  {
    for k in id from to generation entered commit by began boot; do echo "$k=$(cat $R/$k)"; done
    [ ! -e $R/votes-away ] || echo "votes-away=$(cat $R/votes-away)"
    echo "state=$1"
    echo "why=$2"
    echo "at=$(date -u +%FT%TZ)"
  } >$L/record.new || return 1
  timeout 20 sync $L/record.new # a slow disk holds nothing up
  mv $L/record.new $L/record || return 1
  timeout 20 sync $L || true
}

# of_account NAME WORDS...: its own systemd. One that hangs must hold nothing up, the way back least of all.
of_account() {
  local name=$1; shift
  timeout -k 5 20 systemctl --user -M "$name@" "$@"
}
# life UNIT, or ACCOUNT:UNIT for one of an account's own: its state, and the id of this one start of it.
life() {
  local ask=(show -p ActiveState -p InvocationID)
  case $1 in *:*) of_account "${1%%:*}" "${ask[@]}" "${1#*:}" ;; *) systemctl "${ask[@]}" "$1" ;; esac 2>/dev/null </dev/null |
    awk -F= '{ v[$1] = $2 } END { print (v["ActiveState"] ? v["ActiveState"] : "unknown"), v["InvocationID"] }'
}
# unsteady SECONDS UNIT...: those that do not run on: not active, or begun anew within that time. One look is not enough: a unit that
# crashes and starts again and again is active in between.
unsteady() {
  local u wait=$1
  shift
  local -A first
  for u; do first[$u]=$(life "$u"); done
  sleep "$wait"
  for u; do [[ ${first[$u]} == "active "* && ${first[$u]} == "$(life "$u")" ]] || echo "$u"; done
}
armed() { systemctl is-active -q fleet-switch-back.timer; }
at_work() { # a step runs right now
  local u
  for u in back confirm; do
    case $(systemctl show "fleet-switch-$u.service" -p ActiveState --value) in active | activating | deactivating) return 0 ;; esac
  done
  return 1
}
# Between two steps, one unit has ended and the next has not begun: so it is asked twice.
under_way() {
  local n
  case $(state) in trying | confirming | going-back) ;; *) return 1 ;; esac
  for n in 1 2; do
    armed && return 0
    at_work && return 0
    [ $n = 2 ] || sleep 2
  done
  return 1
}

# pending: a switch that has not come to its end, whether or not something still brings it there.
pending() { case $(state) in trying | confirming | going-back) ;; *) return 1 ;; esac; }

# loader_starts SYSTEM: what the boot loader starts next, read the way that system's own loader is. 1: an entry that is not there. 2: it cannot be read. 3: the firmware decides.
loader_starts() {
  local d f entry found
  for d in /sys/firmware/efi/efivars/LoaderEntryDefault-* /sys/firmware/efi/efivars/LoaderEntryOneShot-*; do
    [ -e "$d" ] && { echo "a choice that the firmware holds, ${d##*/}"; return 3; }
  done
  # The system itself says which one it uses: a disk can still hold the files of another.
  case $(grep -o 'INSTALL_BOOTLOADER=.*' "$1/bin/switch-to-configuration") in
    *systemd-boot*)
      for d in /boot /efi /boot/efi; do
        [ -f $d/loader/loader.conf ] || continue
        entry=$(awk '$1 == "default" { print $2 }' $d/loader/loader.conf)
        found=$(grep -o -m1 'init=[^ ]*/init' "$d/loader/entries/$entry" 2>/dev/null) || { echo "an entry that is not there, $entry"; return 1; }
        for f in $(awk '$1 == "linux" || $1 == "initrd" { print $2 }' "$d/loader/entries/$entry"); do
          [ -s "$d$f" ] || { echo "an entry whose file is not there, $f"; return 1; }
        done
        break
      done ;;
    *grub*) found=$(grep -o -m1 'init=[^ ]*/init' /boot/grub/grub.cfg 2>/dev/null | head -n 1) ;;
  esac
  [ -n "${found:-}" ] || { echo "something that I cannot read"; return 2; }
  found=${found#init=}
  echo "${found%/init}"
}
# entered SYSTEM: the profile and the boot loader both name it, so the next start brings it. Else it says what they name.
entered() {
  local loader
  loader=$(loader_starts "$1")
  [ "$loader" = "$1" ] && [ "$(starts)" = "$1" ] && return 0
  echo "the boot loader starts $loader, the profile names $(starts)"
  return 1
}

# third WHAT: the system that somebody else chose since this switch began; 1 when nobody did. Whatever writes asks it first, and
# again after each wait. WHAT: test: the one that runs. boot: what the next start brings, which is this switch's own doing only
# when it names the system before or, once `confirm` has begun to enter it, the new one.
third() {
  local from to it
  from=$(of_record from) to=$(of_record to)
  if [ "$1" = test ]; then set -- "$(running)"
  else
    [ "$(of_record entered)" = yes ] || to=$from
    it=$(loader_starts "$from")
    case $? in 1 | 2) it= ;; esac # nobody's choice
    set -- "$(starts)" "$it"
  fi
  for it; do case $it in "" | "$from" | "$to") ;; *) echo "$it"; return 0 ;; esac; done
  return 1
}

# One deadline for all that a step does, waits included: `within SECONDS` sets it, and whatever takes time asks `left`.
now_s() { cut -d. -f1 /proc/uptime; }
within() { UNTIL=$(($(now_s) + $1)); }
left() { local n=$((UNTIL - $(now_s))); echo $((n > 0 ? n : 0)); }

# act SYSTEM ACTION OUTPUT: its switch-to-configuration, until the deadline. Code 11: somebody else holds its lock, if only to
# compare; that passes. Returns 12 when somebody else chose a system meanwhile, 124 when the time is up.
act() {
  local code
  while :; do
    third "$2" >/dev/null && return 12
    [ "$(left)" -gt 0 ] || return 124
    timeout -k 10 "$(left)" "$1/bin/switch-to-configuration" "$2" </dev/null >"$3" 2>&1 9>&-
    code=$?
    cat "$3" >>$L/output
    [ $code = 11 ] || return $code
    sleep 3
  done
}
profile() { [ "$(left)" -gt 0 ] && timeout -k 10 "$(left)" nix-env -p $P "$@" 2>>$L/output; }

# The generation from before is taken again, and the boot loader told. The new generation stays in the list.
# When it is not entered then, it says what is: 3: a system that somebody else chose, which is left; 1: something else.
enter_before() { # OLD GENERATION
  local why it
  entered "$1" >/dev/null && return 0
  if ! third boot >/dev/null; then
    profile --switch-generation "$2" && act "$1" boot $L/output.boot
    timeout 20 sync
  fi
  why=$(entered "$1") && return 0
  if it=$(third boot); then echo "$it, which somebody chose meanwhile"; return 3; fi
  echo "$why"
  return 1
}

# What the last switch left when the machine restarted, or was killed, in the middle.
settle() {
  local s from to now why
  s=$(of_record state)
  case $s in trying | confirming | going-back) ;; *)
    # It ended, but its last step was killed before /run said so too. The end counts: only the rest of that step is done.
    if pending && [ "$(cat $R/id)" = "$(of_record id)" ] && ! at_work && pending; then
      unguard
      systemctl stop fleet-switch-back.timer 2>/dev/null
      echo "$s" >$R/state
      note "that it ended, $s, stood only on the disk: put right"
    fi
    return 0 ;;
  esac
  under_way && return 0
  [ "$(of_record state)" = "$s" ] || return 0 # it ended while we looked
  from=$(of_record from) to=$(of_record to) now=$(running)
  end() { note "$2"; sed -i "s|^state=.*|state=$1|; s|^why=.*|why=$2|" $L/record; [ ! -d $R ] || echo "$1" >$R/state; }
  if [ "$(of_record boot)" = "$(cat /proc/sys/kernel/random/boot_id)" ]; then
    # Its state is still in /run: `fleet back` can end it.
    pending && [ "$(cat $R/id)" = "$(of_record id)" ] && return 0
    end left "the switch to ${to##*/} was cut without a restart; ${now##*/} runs. $UNCHECKED"
  elif [ "$now" = "$from" ]; then
    within 240
    why=$(enter_before "$from" "$(of_record generation)")
    case $? in
      0) end back "the machine restarted before the switch was confirmed: it has the system before" ;;
      3) end left "the machine restarted before the switch was confirmed: it has the system before, and the next start brings $why: I leave that. $UNCHECKED" ;;
      *) end alarm "the machine restarted and has the system before, but the next start would bring another one: $why" ;;
    esac
  elif [ "$now" = "$to" ] && [ "$s" != confirming ]; then
    end alarm "the machine restarted with the new system, which nobody has confirmed. A person has to look"
  elif [ "$now" = "$to" ] && ! why=$(entered "$to"); then
    end left "the machine restarted in the very last step and has the new system, but $why: I leave that. The caller had found it well; since the restart nobody checked it"
  elif [ "$now" = "$to" ]; then
    end good "the machine restarted in the very last step, after it was found well: it has the new system"
  else end left "the machine restarted, and somebody installed another system: ${now##*/}. $UNCHECKED"; fi
}

failed() { systemctl list-units --state=failed --all --plain --no-legend --full | awk '$2 != "not-found" { print $1 }' | sort -u; }
newly_failed() { failed | comm -13 <(sort -u $R/failed $R/looping) -; }
# Both by the clock: systemd's other times stand still while a machine sleeps, and /proc/uptime does not.
# lasting SECONDS: the services and sockets that a target starts and that run for so long at least. So not a one-shot, nor what
# only a timer, a socket, a path or a person started.
lasting() {
  systemctl show --timestamp=unix '*.service' '*.socket' -p Id,Type,ActiveState,SubState,WantedBy,RequiredBy,FragmentPath,ActiveEnterTimestamp | awk -F= -v now="$(date +%s)" -v for_s="$1" '
    function out() { if (v["FragmentPath"] ~ "^/etc/systemd/system/" && v["Type"] != "oneshot" && (v["WantedBy"] " " v["RequiredBy"]) ~ /\.target/ \
      && v["ActiveState"] == "active" && (v["Id"] ~ /\.socket$/ || v["SubState"] == "running") \
      && now - substr(v["ActiveEnterTimestamp"], 2) >= for_s) print v["Id"]; split("", v) }
    $0 == "" { out(); next } { v[$1] = $2 } END { out() }' | sort -u
}
# has SYSTEM UNIT: 0: it has it, and a target there starts it to stay. 1: it does not have it (a masked one is a link to nothing).
# 2: it has it, but nothing there starts it by itself. 3: it has it as a one-shot.
has() {
  local d=$1/etc/systemd/system f file=
  for f in "$2" "${2%%@*}@.${2##*.}"; do [ -z "$file" ] && [ -s "$d/$f" ] && file=$f; done
  [ -n "$file" ] || return 1
  ! cat "$d/$file" "$d/$file".d/*.conf 2>/dev/null | grep -q '^Type=oneshot' || return 3
  for f in "$d"/*.target.wants/"$2" "$d"/*.target.requires/"$2"; do [ ! -e "$f" ] || return 0; done
  sed -nE 's/^(Wants|Requires)=//p' "$d"/*.target "$d"/*.target.d/*.conf 2>/dev/null | tr ' ' '\n' | grep -qxF "$2" || return 2
}
# units_of SYSTEM: what has to go on in it. What began only just now may be about to end.
units_of() { lasting 120 | while read -r u; do has "$1" "$u" && echo "$u"; done; }
# others SECONDS: the services that run for so long at least and are there to stay, whoever started them: also what came over D-Bus
# or by hand. Not a job, which would run a second time: what a timer or a path starts and no target wants, and what is neither
# started again by systemd when it ends nor called over D-Bus. Nor an account's manager, which comes and goes with its sessions.
others() {
  systemctl show --timestamp=unix '*.service' -p Id,Type,ActiveState,SubState,CanStart,FragmentPath,ActiveEnterTimestamp,TriggeredBy,WantedBy,RequiredBy,Restart,BusName | awk -F= -v now="$(date +%s)" -v for_s="$1" '
    function out() { target = (v["WantedBy"] " " v["RequiredBy"]) ~ /\.target/
      if (v["FragmentPath"] ~ "^/etc/systemd/system/" && v["Type"] != "oneshot" && v["CanStart"] == "yes" && v["Id"] !~ /^user@/ \
      && (target || (v["TriggeredBy"] !~ /\.(timer|path)/ && (v["Restart"] != "no" || v["Type"] == "dbus" || v["BusName"] != ""))) \
      && v["ActiveState"] == "active" && v["SubState"] == "running" && now - substr(v["ActiveEnterTimestamp"], 2) >= for_s) print v["Id"]; split("", v) }
    $0 == "" { out(); next } { v[$1] = $2 } END { out() }' | sort -u
}
# others_of SYSTEM: those that it has too, as something that stays. What stops with something it needs does not come back by itself.
others_of() { others 120 | while read -r u; do has "$1" "$u"; case $? in 0 | 2) echo "$u" ;; esac; done; }
# bring_back LIST: what ran before and has only stopped is started, once. LIST gets the names; what cannot start goes to notback.
bring_back() {
  local u time
  : >"$1"; : >$R/notback
  for u in $(sort -u $R/ran $R/others); do
    [[ $(life "$u") == inactive* ]] || continue
    echo "$u" >>"$1"
    time=$(left); [ "$time" -le 60 ] || time=60
    timeout -k 5 $((time + 1)) systemctl start "$u" </dev/null >>$L/output 2>&1 9>&- || echo "$u" >>$R/notback
  done
  [ ! -s "$1" ] || note "did not come back by itself, and was started: $(paste -sd' ' "$1")$([ ! -s $R/notback ] || echo ". Could not be started: $(paste -sd' ' $R/notback)")"
}
# dropped SYSTEM: what runs now and is not to run there. Said before the switch: afterwards it would be no sign of trouble.
dropped() {
  local u gone='' idle=''
  while read -r u; do has "$1" "$u"; case $? in 1) gone+=" $u" ;; 2 | 3) ! has "$(running)" "$u" || idle+=" $u" ;; esac; done < <(lasting 0)
  while read -r u; do has "$1" "$u" || [ $? != 1 ] || [[ "$gone " == *" $u "* ]] || gone+=" $u"; done < <(others 0)
  [ -z "$gone" ] || echo "runs now, and the new system does NOT have it any more:$gone"
  [ -z "$idle" ] || echo "runs now, and the new system has it but does not start it by itself:$idle"
}
# looping: what starts again and again already: it waits for its next start, or began anew within the last two minutes.
looping() {
  systemctl show --timestamp=unix '*.service' -p Id,NRestarts,SubState,ActiveEnterTimestamp | awk -F= -v now="$(date +%s)" '
    function out() { if (v["SubState"] == "auto-restart" || (v["NRestarts"] > 0 && now - substr(v["ActiveEnterTimestamp"], 2) < 120)) print v["Id"]; split("", v) }
    $0 == "" { out(); next } { v[$1] = $2 } END { out() }' | grep . | sort -u
}
# ends_with SYSTEM: what its dry run stops and does not start again.
ends_with() {
  timeout 120 "$1/bin/switch-to-configuration" dry-activate </dev/null 2>&1 | awk '
    sub(/^would stop the following units: /, "") { n = split($0, a, ", "); for (i = 1; i <= n; i++) stops[a[i]] = 1 }
    sub(/^would (re)?start the following units: /, "") { n = split($0, a, ", "); for (i = 1; i <= n; i++) starts[a[i]] = 1 }
    END { for (u in stops) if (!(u in starts)) print u }' | sort -u
}
# gone: what ran before, should still run, and has only stopped. What failed is told by `newly_failed`.
gone() {
  local u
  # One that needed longer than its start was waited for, or a second try, may be there by now.
  for u in $(cat $R/notback 2>/dev/null); do [[ $(life "$u") == "active "* ]] || echo "$u"; done
  [ -s $R/ran ] || return 0
  systemctl show $(cat $R/ran) -p Id,ActiveState | awk -F= '$1 == "Id" { i = $2 } $1 == "ActiveState" { s = $2 }
    function out() { if (i != "" && (s == "inactive" || s == "deactivating")) print i; i = "" } $0 == "" { out() } END { out() }'
}
# Asked of others, by the kernel's own way: tailscaled says "online" for minutes after the network is gone, and its own ping
# goes past a firewall that lets nothing in. That others reach THIS machine it cannot see; the caller does.
reached() { timeout 6 ping -c 1 -W 4 "$1" >/dev/null 2>&1; }
neighbours() { # those that answer now, the caller first
  local at
  for at in ${CALLER:-} $(timeout 10 tailscale status 2>/dev/null | awk 'NR > 1 && $1 ~ /^100\./ && !/offline/ { print $1 }' | head -n 5); do
    ! reached "$at" || echo "$at"
  done | awk '!seen[$0]++'
}
on_tailnet() { # one of them is enough; when none answered before, nothing can be said
  local at
  [ -s $R/neighbours ] || return 0
  while read -r at; do reached "$at" </dev/null && return 0; done <$R/neighbours
  return 1
}

unit() { # NAME ACTION ARGS...: a unit of the machine's own, which no switch knows and so none stops
  local name=$1; shift
  systemd-run --quiet --collect --unit="fleet-switch-$name" -E PATH="$(cat $R/from)/sw/bin" -p Type=oneshot "${EXTRA[@]}" \
    "$(cat $R/from)/sw/bin/bash" $R/machine.sh "$@"
}

# When systemd itself hangs, or the kernel does: the machine's watchdog, or the kernel's own when it has none (that one does
# not see a kernel that hangs). And a kernel that panics restarts instead of standing still.
guard() {
  local before
  before=$(busctl get-property $BUS | awk '{ print $2 }')
  if [ "$before" = 0 ]; then
    [ -e /dev/watchdog0 ] || { modprobe softdog 2>/dev/null && touch $R/softdog; }
    if [ -e /dev/watchdog0 ] && busctl set-property $BUS t $((HANG * 1000000)); then echo "$before" >$R/watchdog; fi
  fi
  [ "$(cat /proc/sys/kernel/panic)" != 0 ] || { echo 10 >/proc/sys/kernel/panic; touch $R/panic; }
  if [ -e $R/softdog ]; then echo "no hardware watchdog: when the kernel itself hangs, a person has to press the button; it then starts the system before"
  elif [ ! -e $R/watchdog ] && [ "$before" = 0 ]; then echo "no watchdog: when the machine hangs, a person has to press the button; it then starts the system before"; fi
}
unguard() { # only what is still as `guard` set it
  [ ! -e $R/panic ] || { [ "$(cat /proc/sys/kernel/panic)" != 10 ] || echo 0 >/proc/sys/kernel/panic; rm $R/panic; }
  [ ! -e $R/watchdog ] || { [ "$(busctl get-property $BUS)" != "t $((HANG * 1000000))" ] || busctl set-property $BUS t "$(cat $R/watchdog)"; rm $R/watchdog; }
  [ ! -e $R/softdog ] || { modprobe -r softdog 2>/dev/null; rm $R/softdog; }
}

ended() { # STATE WHY [COMMAND]: the command still belongs to this switch
  record "$1" "$2"
  note "$1: $2"
  ${3:-}
  systemctl stop fleet-switch-back.timer 2>/dev/null
  echo "$1" >$R/state # the last: from now on another switch may begin
}
finish() { ended "$1" "$2" unguard; } # STATE WHY

# room NEEDS...: whether there is room before anything changes. Each NEEDS is PLACE:BYTES:WHAT-FOR; places on one disk add up,
# also when each is a mount of its own, as with btrfs.
room() {
  local it at needs free
  for it; do echo "$(df --output=source "${it%%:*}" | tail -n 1):$it"; done | awk -F: '
    { n[$1] += $3; w[$1] = w[$1] (w[$1] ? ", and " : "") sprintf("%.1f GiB for %s", $3 / 2^30, $4); p[$1] = p[$1] (p[$1] ? " and " : "") $2 }
    END { for (d in n) printf "%s:%.0f:%s:%s\n", d, n[d], p[d], w[d] }' | while IFS=: read -r _ needs place why; do
      free=$(df -B1 --output=avail "${place%% *}" | tail -n 1)
      [ "$free" -ge "$needs" ] || awk -v p="$place" -v f="$free" -v n="$needs" -v w="$why" 'BEGIN { printf "too little room on %s: %.1f GiB free, %.1f GiB needed (%s). ", p, f / 2^30, n / 2^30, w }'
    done
}
GIB=1073741824
# What the boot loader needs for it: kernel and initrd, when they are others, and 50 MiB to write its files anew.
boot_room() {
  local f it needs=52428800
  for f in kernel initrd; do
    it=$(readlink -f "$1/$f")
    [ "$it" = "$(readlink -f "/run/current-system/$f")" ] || needs=$((needs + $(stat -c %s "$it")))
  done
  echo "/boot:$needs:the boot files"
}
enough_room() { # SYSTEM, which is there
  local why
  why=$(room "/:$GIB:the machine itself" "$(boot_room "$1")")
  [ -z "$why" ] || refuse "$why"
}

# full_names URL...: a short name of a machine may mean another way to it: at home the one past the tailnet, where its firewall
# keeps the port closed. So each gets the tailnet's own ending.
full_names() {
  local suffix
  suffix=$(timeout 10 tailscale status --self --peers=false --json 2>/dev/null | sed -n 's/.*"MagicDNSSuffix": "\([^"]*\)".*/\1/p' | head -n 1)
  tr ' ' '\n' <<<"$*" | sed -E "${suffix:+s,^(https?://[a-z0-9-]+)(:|/|\$),\1.$suffix\2,}" | awk 'NF && !seen[$0]++' | paste -sd' '
}

fetch() {
  local from key=${3:-} size why
  mkdir -p $ROOTS
  [ -e "$1" ] || echo "fetches ${1##*/}"
  # The builders, which every machine of the fleet trusts already (modules/fleet/builds/build-results.nix).
  # One that takes no part in the builds knows none, so the caller names the store it was built in, and its public key.
  from="$(nix --extra-experimental-features nix-command config show trusted-substituters) ${2:-}"
  from=$(full_names "$from")
  if [ ! -e "$1" ]; then
    size=$(nix-store --realise --dry-run "$1" --option extra-substituters "$from" --option extra-trusted-public-keys "$key" --option connect-timeout 5 2>&1 |
      awk '{ if (match($0, /[0-9.]+ [KMGT]?i?B unpacked/)) { split(substr($0, RSTART, RLENGTH), a, " "); u = index("KMGT", substr(a[2], 1, 1)); s += a[1] * 1024 ^ u; known = 1 } } END { if (known) printf "%.0f", s }')
    [ -n "$size" ] || echo "size unknown: only 256 MiB on /nix are made sure of"
    why=$(room "/:$GIB:the machine itself" "/nix:$((size + 268435456)):the new system")
    [ -z "$why" ] || refuse "${why}Nothing was fetched"
  fi
  nix-store --realise "$1" --add-root "$ROOTS/${1##*/}" --option extra-substituters "$from" --option extra-trusted-public-keys "$key" --option connect-timeout 5 >/dev/null
}

# free SYSTEM: whether a switch may begin at all. Prints "already" when that system runs, and is entered.
free() {
  local why
  under_way && refuse "another switch is under way: $(cat $R/by), to $(cat $R/to)"
  settle >&2
  pending && refuse "the last switch, to $(cat $R/to), was cut, and nothing brings the machine back by itself: fleet back"
  [ "$(running)" = "$1" ] || return 0
  why=$(entered "$1") || refuse "it runs that system already, but the next start brings another one: $why"
  echo already
}

compare() { # it takes the lock of every switch, so not while one is under way
  local it
  pending && refuse "another switch is under way: $(cat $R/by), to $(cat $R/to)"
  enough_room "$1"
  nix --extra-experimental-features nix-command store diff-closures "$(running)" "$1" | sed 's/\x1b\[[0-9;]*m//g' | head -n 40
  timeout 120 "$1/bin/switch-to-configuration" dry-activate 2>&1 | grep -E '^would ' || true
  dropped "$1"
  accounts_units "$1"
  it=$(start_changes "$(running)" "$1")
  [ -z "$it" ] || echo "WILL BE REFUSED without --untried-start: it changes what only a start can try: $it"
  untried
}

# unit_text SYSTEM UNIT: what a switch compares, for an account's unit. Nothing when the system does not have it.
unit_text() {
  local f
  for f in "$2" "${2%%@*}@.${2##*.}"; do
    [ ! -s "$1/etc/systemd/user/$f" ] || cat "$1/etc/systemd/user/$f" "$1/etc/systemd/user/$f".d/*.conf 2>/dev/null
  done
}
# accounts_units NEW: what a switch does to the units of accounts whose manager runs. Its dry run does not name them.
accounts_units() {
  local d name all u from text restarts goes own
  for d in /run/user/*; do
    [ -S "$d/systemd/private" ] && name=$(id -nu "${d##*/}" 2>/dev/null) || continue
    restarts='' goes='' own=''
    if ! all=$(of_account "$name" show '*.service' '*.socket' '*.timer' -p Id,ActiveState,FragmentPath 2>/dev/null) || [ -z "$all" ]; then
      echo "could not ask $name: what the switch does to the units of that account is not known"
      continue
    fi
    while read -r u from; do
      case $from in /etc/systemd/user/*) ;; */.config/systemd/user/*) own+=" $u"; continue ;; *) continue ;; esac
      [ "$u" != nixos-activation.service ] || continue # it runs once at each switch
      text=$(unit_text "$1" "$u")
      if [ -z "$text" ]; then goes+=" $u"
      elif [ "$text" != "$(unit_text "$(running)" "$u")" ] && ! grep -qE '^X-(RestartIfChanged=(false|no|0)|ReloadIfChanged=(true|yes|1))$' <<<"$text"; then restarts+=" $u"; fi
    done < <(awk -F= '
      function out() { if (v["ActiveState"] == "active") print v["Id"], v["FragmentPath"]; split("", v) }
      $0 == "" { out(); next } { v[$1] = $2 } END { out() }' <<<"$all")
    [ -z "$restarts" ] || echo "would restart these units of $name, which the dry run does not say:$restarts"
    [ -z "$goes" ] || echo "would stop these units of $name, which the new system does not have:$goes"
    [ -z "$own" ] || echo "not looked at, since they are in the own folder of $name:$own"
  done
}

start_parts() { # what only a start tries
  local f
  for f in kernel initrd kernel-modules; do echo "$f $(readlink -f "$1/$f")"; done
  for f in kernel-params etc/crypttab; do echo "$f $(cat "$1/$f" 2>/dev/null | cksum)"; done
  # A folder that is bound to another place is tried by the switch itself: with / in RAM each service with state has one.
  echo "etc/fstab $(awk '!/^#/ && $4 !~ /(^|,)r?bind(,|$)/' "$1/etc/fstab" 2>/dev/null | cksum)"
}

# start_changes FROM TO: the parts in which their starts differ.
start_changes() { diff <(start_parts "$1") <(start_parts "$2") | awk '/^>/ { print $2 }' | paste -sd' '; }
# Said by a machine whose last way back, a restart, would be the first start of its own system.
untried() {
  local parts
  parts=$(start_changes "$(readlink -f /run/booted-system)" "$(running)")
  [ -z "$parts" ] || echo "this machine has not started since its $parts changed: a restart as the last way back would be the first one with them"
}

# votes_missing: on a machine that votes on who holds the vault, the names of the OTHER votes that do not answer. Two of three
# make a majority, and this machine's own goes for a moment when its etcd starts again. Its own does not count: a switch may be
# what mends it. An election takes as long as one question may, so only a vote that is missing three times counts.
# It cannot see a switch elsewhere that is not confirmed yet, nor one that begins in the same second: against that there is the
# claim `vault-votes`. Only a new switch asks. The way back never does: a machine that is not well goes back whoever is away.
votes_missing() {
  local words me others one try out missing still
  command -v vault-voters >/dev/null || return 0
  words=$(systemctl show etcd.service -p Environment --value | tr -d '"' | tr ' ' '\n')
  me=$(sed -n 's/^ETCD_NAME=//p' <<<"$words")
  others=$(sed -n 's/^ETCD_INITIAL_CLUSTER=//p' <<<"$words" | tr , '\n' | grep -v "^$me=" | sed 's/:2380$/:2379/')
  [ -n "$others" ] || { echo "nobody knows which: etcd's settings name no others"; return 0; }
  missing=$others
  for try in 1 2 3; do
    [ $try = 1 ] || sleep 10
    out=$(timeout 30 vault-voters endpoint health --endpoints "$(cut -d= -f2- <<<"$others" | paste -sd,)" 2>&1)
    still=''
    for one in $missing; do grep -qF "${one#*=} is healthy" <<<"$out" || still+="$one"$'\n'; done
    missing=$still
    [ -n "$missing" ] || return 0
  done
  cut -d= -f1 <<<"${missing%$'\n'}" | paste -sd' '
}

begin() {
  local id=$1 new=$2 seconds=$3 restart=$4 start=$5 by=$6 commit=$7 old why other
  local patience=$8 repair=$9 missing
  shift 9
  old=$(running)
  [ -x "$new/bin/switch-to-configuration" ] || refuse "$new is no system on this machine"
  [ "$(cat "$new/etc/hostname" 2>/dev/null)" = "$(cat /proc/sys/kernel/hostname)" ] || refuse "that system is for $(cat "$new/etc/hostname"), not for this machine"
  why=$(free "$new" 2>&1) || refuse "$why"
  [ "$old" != "$new" ] || refuse "it runs that system already"
  why=$(entered "$old") || refuse "the system that runs is not the one the machine starts with: $why. There would be no sure way back. A restart, or a switch by hand to the one you want, settles that"
  other=$(start_changes "$old" "$new")
  if [ -n "$other" ] && [ "$start" != any ]; then refuse "that system changes what only a start of the machine can try: $other. This command cannot take that back (--untried-start takes it all the same)"; fi
  if [ -e /run/nixos/switch-to-configuration.lock ] && ! flock -w 30 /run/nixos/switch-to-configuration.lock true; then refuse "somebody else switches this machine right now"; fi

  enough_room "$new"
  missing=$(votes_missing)
  [ -z "$missing" ] || [ -n "$repair" ] || refuse "this machine votes on who holds the vault, and other votes do not answer: $missing. The vault would have no majority until etcd is back here. Try again when they answer; for a repair that cannot wait: --votes-away \"why\""

  rm -rf $R; mkdir -m 700 $R
  cp "$0" $R/machine.sh
  echo "$id" >$R/id; echo "$old" >$R/from; echo "$new" >$R/to; echo "$by" >$R/by; echo "$commit" >$R/commit; echo "$restart" >$R/restart; echo "$patience" >$R/patience; echo no >$R/entered
  readlink $P | grep -o '[0-9]*' >$R/generation
  [ -z "$missing" ] || echo "$missing: $repair" >$R/votes-away
  date -u +%FT%TZ >$R/began; cp /proc/sys/kernel/random/boot_id $R/boot
  failed >$R/failed
  looping >$R/looping
  [ ! -s $R/looping ] || echo "starts again and again already, so it does not count against the new system: $(paste -sd' ' $R/looping)"
  # The door stays in the list whatever happens: one that began anew by chance just now is no reason to forget it later.
  { comm -13 <(unsteady 10 "$@" | sort) <(printf '%s\n' "$@" | sort -u); printf '%s\n' sshd.service tailscaled.service; } | sort -u >$R/units
  ends_with "$new" >$R/ends
  units_of "$new" | comm -23 - $R/ends >$R/ran
  others_of "$new" | comm -23 - <(sort -u $R/ends $R/ran) >$R/others
  neighbours >$R/neighbours
  [ -s $R/neighbours ] || echo "no neighbour in the tailnet answers: after going back, the machine cannot tell by itself whether its network works"
  mkdir -p $ROOTS; ln -sfn "$new" "$ROOTS/${new##*/}"; ln -sfn "$old" "$ROOTS/${old##*/}"
  for f in "$ROOTS"/*; do case ${f##*/} in "${new##*/}" | "${old##*/}") ;; *) rm "$f" ;; esac; done # the links, not the systems
  record trying "not confirmed yet" || { echo left >$R/state; refuse "I cannot write down what a person would need later: $L"; }

  # First the way back, then the switch.
  EXTRA=(--on-active="${seconds}s" --timer-property=AccuracySec=1s -p TimeoutStartSec=$((BACK + patience)))
  [ "$restart" = no ] || EXTRA+=(-p FailureAction=reboot)
  echo "not confirmed within $seconds s" >$R/why
  if ! unit back back || ! armed; then finish left "the timer could not be armed, nothing was changed. $UNCHECKED"; exit 2; fi
  note "from ${old##*/} to ${new##*/}, commit $commit, by $by; back in $seconds s unless confirmed"
  [ -z "$missing" ] || echo "the vault has NO MAJORITY until etcd is back here; votes that do not answer: $missing"
  [ -z "$missing" ] || note "votes for the vault were away, $missing, and it was switched all the same: $repair"
  [ "$restart" = no ] || guard
  untried
  EXTRA=(--no-block)
  unit try try "$seconds" || { go_back "the switch could not be started"; exit 2; }
}

try() {
  local code
  within $(($1 * 2 / 3))
  act "$(cat $R/to)" test $R/output
  code=$?
  case $code in 0 | 4) bring_back $R/started ;; esac
  echo $code >$R/code
  # 4: some unit did not start. Whether it did before, `look` says.
  case $code in 0 | 4) ;; *) go_back "the switch itself ended with $code: $(tail -n 3 $R/output | tr '\n' ' ')" ;; esac
}

go_back() { # when the timer is gone, its unit is too, and is made anew
  echo "$1" >$R/why
  systemctl start --no-block fleet-switch-back.service 2>/dev/null && return 0
  EXTRA=(--no-block -p TimeoutStartSec=$((BACK + $(cat $R/patience))))
  [ "$(cat $R/restart)" = no ] || EXTRA+=(-p FailureAction=reboot)
  unit back back
}

look() {
  [ "$(cat $R/id 2>/dev/null)" = "$1" ] || refuse "this switch is not here any more: $(of_record state): $(of_record why)"
  echo "state $(state)"
  echo "running $(running)"
  echo "code $(cat $R/code 2>/dev/null)"
  [ "$(state)" != trying ] || armed || under_way || echo "timer gone"
  newly_failed | sed 's/^/failed /'
  [ -z "$(cat $R/code 2>/dev/null)" ] || gone | sort -u | sed 's/^/gone /'
  sed 's/^/started /' $R/started 2>/dev/null
  systemctl show '*.service' -p Id,NRestarts,SubState | awk -F= '$1 == "Id" { i = $2 } $1 == "NRestarts" { n = $2 } $1 == "SubState" { s = $2 }
    $0 == "" { if (n > 0 || s == "auto-restart") print i, n; i = "" } END { if (i != "" && (n > 0 || s == "auto-restart")) print i, n }' |
    while read -r u n; do grep -qxF "$u" $R/looping || echo "restarts $u $n"; done
  shift
  for u; do echo "unit $u $(life "$u")"; done
}

confirm() {
  local old new why limit
  exec 9>$R/step; flock -n 9 || refuse "it goes back already"
  [ "$(cat $R/id)" = "$1" ] && [ "$(state)" = trying ] || refuse "there is nothing to confirm: $(state)"
  old=$(cat $R/from) new=$(cat $R/to)
  [ "$(running)" = "$new" ] || refuse "another system runs: $(running)"
  why=$(entered "$old") || refuse "somebody entered another system meanwhile: $why"
  [ -s $R/code ] || refuse "the switch has not ended yet"
  echo yes >$R/entered
  record confirming "found well, and entered now" || { echo no >$R/entered; echo trying >$R/state; refuse "I cannot write down what a restart would need: $L"; }
  limit=$(cat $R/limit 2>/dev/null || echo $CONFIRM_ITSELF) # the file: for the test
  within $((limit / 2)) # the other half is for taking it back
  if profile --set "$new" && act "$new" boot $L/output.boot && { timeout 20 sync || true; } && why=$(entered "$new"); then
    finish good "confirmed; the machine starts with it too"
    return 0
  fi
  echo "the new system could not be entered for the next start${why:+: $why}" >$R/why
  within $((limit / 2))
  why=$(enter_before "$old" "$(cat $R/generation)") && echo no >$R/entered || note "the next start does not bring the system before, but: $why"
  record trying "$(cat $R/why)"
  go_back "$(cat $R/why)"
  return 1
}

well() { # the machine's own view of the system before
  local u
  [ "$(running)" = "$old" ] || { echo "it does not run"; return 1; }
  u=$(unsteady 30 $(cat $R/units) | paste -sd' ')
  [ -z "$u" ] || { echo "$u does not run, or starts again and again"; return 1; }
  on_tailnet || { echo "it is not on the tailnet"; return 1; }
}

# reachable: whether a person can still get in from outside, as far as the machine itself can tell. Else it says why not.
reachable() {
  local u
  u=$(unsteady 10 $(grep -xE '(sshd|tailscaled)\.service' $R/units) | paste -sd' ')
  [ -z "$u" ] || { echo "$u does not run, or starts again and again"; return 1; }
  on_tailnet || { echo "no neighbour in the tailnet answers"; return 1; }
}
# restart_into: the system that a restart would bring, when that is sure and it is there. Else it says why not.
restart_into() {
  local it
  it=$(loader_starts "$old") || { echo "the next start brings $it"; return 1; }
  # Another kind of boot loader may have come with the other system: both have to read the same.
  [ "$(loader_starts "$(starts)")" = "$it" ] || { echo "it is not sure what the next start brings"; return 1; }
  [ -e "$it/init" ] || { echo "the next start names $it, which is not there"; return 1; }
  echo "$it"
}

back() {
  local old why code bad next it cut # `well` reads `old`
  exec 9>$R/step
  flock -w $CONFIRM 9 || { note "ALARM: the confirmation hangs"; exit 1; }
  [ "$(state)" = trying ] || return 0
  old=$(cat $R/from) why=$(cat $R/why)
  if it=$(third test); then finish left "ALARM: $why, but somebody installed another system meanwhile, $it: I leave it. $UNCHECKED"; return 0; fi
  record going-back "$why"
  note "goes back: $why"
  systemctl kill -s KILL fleet-switch-try.service 2>/dev/null
  within 180
  enter_before "$old" "$(cat $R/generation)" >>$L/output
  within 360
  act "$old" test $R/output.back
  code=$?
  if [ $code = 12 ]; then finish left "ALARM: $why, but somebody installed another system meanwhile, $(third test): I leave it. $UNCHECKED"; return 0; fi
  bad="its switch ended with $code"
  within 180
  case $code in 0 | 4) bring_back $R/started.back ;; esac
  [ ! -s $R/started.back ] || why="$why. Started again, also if somebody stopped it on purpose meanwhile: $(paste -sd' ' $R/started.back)"
  within "$(cat $R/patience)" # as long as its slowest unit may take: a restart too early would be the worse way
  case $code in 0 | 4) while ! bad=$(well) && [ "$(left)" -gt 0 ]; do sleep 5; done ;; esac
  # What the next start brings counts as much as what runs. A restart would only make it worse.
  within 180
  next=$(enter_before "$old" "$(cat $R/generation)"); code=$?
  if [ $code = 3 ] && [ -z "$bad" ]; then
    bad=$(newly_failed | paste -sd' ')
    it="its units run$([ -s $R/neighbours ] && echo ", and a neighbour in the tailnet answers" || echo "; whether its network works, it cannot tell")"
    finish left "$why. The system before runs again and was checked: $it${bad:+. These units failed since: $bad}. The next start brings $next: I leave that"
    return 0
  fi
  if [ $code != 0 ]; then
    if [ -z "$bad" ]; then finish alarm "$why. The system before is back and well, but the next start would bring another one: $next. Do not restart; a person has to look"; return 0; fi
    why="$why. The system before is not well: $bad. The next start would bring another one: $next"
    # One lost round of pings is no reason to restart: only when nobody answers for the whole time.
    within 120
    while ! cut=$(reachable) && [ "$(left)" -gt 0 ]; do sleep 5; done
    if [ -z "$cut" ]; then finish alarm "$why. $([ -s $R/neighbours ] && echo "It can still be reached" || echo "sshd and tailscaled run, but whether it can be reached it cannot tell"), so it does not restart; a person has to look"; return 0; fi
    if [ "$(cat $R/restart)" = no ]; then finish alarm "$why. It cannot be reached: $cut. This machine never restarts by itself: a person has to look"; return 0; fi
    if ! it=$(restart_into); then finish alarm "$why. It cannot be reached: $cut. A restart would not help for sure: $it. A person has to look"; return 0; fi
    # Better another system than a machine that nobody reaches. Only once: the switch ends here, before the restart, and nothing
    # of this command runs by itself after a start. The watchdog stays on, for a shutdown that hangs.
    ended alarm "$why. It could not be reached: $cut. So the machine restarted, once, into $it. What runs since then was NOT checked: a person has to look"
    exit 1
  fi
  if [ -z "$bad" ]; then
    bad=$(newly_failed | paste -sd' ')
    finish back "$why${bad:+. These units failed since: $bad}"
    return 0
  fi
  if [ "$(cat $R/restart)" = no ]; then finish alarm "$why, and the system before is not well: $bad. This machine never restarts by itself: a person has to look"; exit 1; fi
  # FailureAction of this unit restarts the machine, and the boot loader knows only the system before.
  note "the system before is not well: $bad. The machine restarts, and starts with it"
  exit 1
}

status() {
  settle
  if [ ! -e $L/record ]; then echo "no switch yet"; return 0; fi
  sed 's/=/: /' $L/record
  if under_way; then echo "goes back by itself: $(systemctl list-timers fleet-switch-back.timer --no-legend | awk '{ print $1, $2, $3, $4 }')"; fi
  echo "runs: $(running)"
  [ "$(of_record boot)" = "$(cat /proc/sys/kernel/random/boot_id)" ] || echo "the machine has started anew since that switch began"
  pending && ! under_way && echo "NOTHING brings it back by itself any more: fleet back"
  echo "starts with: $(loader_starts "$(running)")"
  echo "profile: $(starts)"
  tail -n 8 $L/log
}

main() {
  local what=$1 id
  shift
  case $what in
    fetch | free | compare | votes_missing | begin | try | back | look | status) ;;
    confirm) ;;
    ask-confirm) # the caller's word; the work is a unit, so that it ends also when the caller is gone
      [ "$(cat $R/id 2>/dev/null)" = "$1" ] || refuse "this switch is not here any more: $(of_record state): $(of_record why)"
      EXTRA=(--wait --pipe -p TimeoutStartSec=$CONFIRM); unit confirm confirm "$1"; return ;;
    ask-back)
      id=$1; shift
      [ "$(cat $R/id 2>/dev/null)" = "$id" ] || [ "$id" = any ] || refuse "this switch is not here any more: $(of_record state): $(of_record why)"
      settle >&2
      pending || refuse "it does not go back, nothing is under way: $(of_record state): $(of_record why)"
      if at_work; then case $(state) in
        confirming) refuse "it is being confirmed right now: it goes back only if that fails" ;;
        going-back) refuse "it goes back already" ;;
      esac; fi
      if ! under_way && [ "$(state)" != trying ]; then record trying "$*"; fi # cut in a step that nobody goes on with
      go_back "$*"; return ;;
    ask-begin) # two at once: systemd lets only one unit of that name run
      systemd-run --quiet --collect --wait --pipe --unit=fleet-switch-begin -E PATH="$PATH" -E CALLER="$(set -- ${SSH_CLIENT:-}; echo "${1:-}")" -p TimeoutStartSec=10min "$(readlink -f /run/current-system)/sw/bin/bash" "$0" begin "${@//\$/\$\$}" # systemd takes $ for a variable
      return ;;
    *) refuse "machine.sh: what is $what?" ;;
  esac
  "$what" "$@"
}
main "$@"
exit
