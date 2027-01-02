# The video decoder in daily use (docs/tabs9u-perpetua.md, "Video"). As root.
#
#   tabs9u-video-day boot             did it start by itself, in order, and is all well
#   tabs9u-video-day votes            bus votes and battery power, over 60 seconds. Screen on,
#                                     no app, no cable: then compare with another system
#   tabs9u-video-day chromium FILE [SWITCH...]
#                                     plays FILE in a visible Chromium for 20 seconds, with a
#                                     profile of its own and no extensions, and says what
#                                     decoded it. Somebody must be logged in, with the screen
#                                     unlocked. At the end nothing of it is left
#   tabs9u-video-day software FILE    the same with the processor, to compare
bad=0
good() { echo "  good    $*"; }
wrong() { bad=$((bad + 1)); echo "  WRONG   $*"; }
stop() { echo "STOP: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || stop "as root"
unit=tabs9u-video-decoder.service
node() { grep -lsx qcom-iris-decoder /sys/class/video4linux/video*/name | cut -d/ -f5 || true; }
property() { systemctl show -p "$2" --value "$1"; }
interrupts() { awk '$NF == "iris" { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+$/ && i < 10) n += $i } END { print n + 0 }' /proc/interrupts; }

boot() {
  echo "$(readlink -f /run/booted-system), $(uname -r), up $(cut -d. -f1 /proc/uptime) s"
  local dsp video steps name
  for name in tabs9u-adsp.service tabs9u-video-files.service $unit; do
    if [ "$(property "$name" ActiveState)" = active ]; then good "$name is active"; else wrong "$name: $(property "$name" ActiveState), $(property "$name" Result)"; fi
  done
  dsp=$(property tabs9u-adsp ActiveEnterTimestampMonotonic) video=$(property $unit ExecMainStartTimestampMonotonic)
  if [ "${video:-0}" -ge "${dsp:-0}" ] && [ "${dsp:-0}" -gt 0 ]; then
    good "the DSP was ready at $((dsp / 1000000)) s, the decoder began at $((video / 1000000)) s and was ready at $(($(property $unit ActiveEnterTimestampMonotonic) / 1000000)) s"
  else
    wrong "the decoder began at $video us and the DSP was ready at $dsp us"
  fi
  steps=$(journalctl -b -t tabs9u-video --no-pager -o cat || true)
  echo "$steps"
  if [ "$(grep -c '^[1-5] of 5' <<< "$steps" || true)" = 5 ]; then good "five steps"; else wrong "not five steps"; fi
  name=$(node)
  if [ -n "$name" ]; then good "the decoder is /dev/$name: $(stat -c '%A %U:%G' "/dev/$name")"; else wrong "there is no decoder"; fi
  if [ -e /var/lib/tabs9u/video-decoder-started ]; then wrong "the mark is still there"; else good "no mark"; fi
  if [ "$(cat /sys/class/remoteproc/remoteproc*/state)" = running ]; then good "the DSP runs"; else wrong "the DSP does not run"; fi
  name=$(grep -lx 0 /sys/bus/platform/devices/*/state_synced | cut -d/ -f6 | tr '\n' ' ' || true)
  if [ -n "$name" ]; then wrong "still votes of the boot: $name"; else good "all votes of the boot are gone"; fi
  if name=$(journalctl -b -k --no-pager -o cat | grep -iE 'arm-smmu.*fault|iris.*(error|fail|timeout)|aa00000.*(error|fail)|ufshcd.*(fail|error|timeout)|I/O error|EXT4-fs (error|warning)'); then
    wrong "kernel messages:"; tail -8 <<< "$name"
  else good "no kernel message about the decoder or the storage"; fi
  name=$(systemctl --failed --no-legend --plain | cut -d' ' -f1 | tr '\n' ' ')
  if [ -n "$name" ]; then wrong "failed units: $name"; else good "no failed unit"; fi
}

votes() {
  local f at=/sys/class/power_supply/sm5714-battery
  for f in /sys/bus/platform/devices/*/state_synced; do [ "$(cat "$f")" = 1 ] || echo "still has the votes of the boot: $(basename "$(dirname "$f")")"; done
  echo "bus, average kB/s, peak kB/s (2147483647 is the vote of the boot):"
  awk '$1 ~ /^(ebi|llcc_mc|qns_mem_noc_hf|qnm_video)@/ { print "  " $1, $2, $3 }' /sys/kernel/debug/interconnect/interconnect_summary
  echo "battery: $(cat $at/status), $(cat $at/capacity) %. 60 seconds ..."
  for _ in $(seq 30); do echo "$(cat $at/current_now) $(cat $at/voltage_now)"; sleep 2; done |
    awk '{ w = -$1 * $2 / 1e12; s += w; if (NR == 1 || w < lo) lo = w; if (w > hi) hi = w } END { printf "power from the battery: %.2f W on average, %.2f to %.2f W\n", s / NR, lo, hi }'
}

# The processes of the test's Chromium, also those that left its unit. Each has the folder
# in its environment or its command line, and nothing else has.
home="" user=""
ours() {
  { grep -lsz "^HOME=$home\$" /proc/[0-9]*/environ | cut -d/ -f3; pgrep -u "$user" -f -- "$home"; } | sort -un || true
}
clean() {
  [ -n "$home" ] || return 0
  systemctl stop tabs9u-video-chromium.service 2> /dev/null || true
  local signal pids
  for signal in TERM TERM KILL; do
    pids=$(ours); [ -n "$pids" ] || break
    # shellcheck disable=SC2086 # one process for each word
    kill -$signal $pids 2> /dev/null || true
    sleep 2
  done
  pids=$(ours); rm -rf "$home"
  if [ -n "$pids" ] || [ -e "$home" ]; then echo "LEFT BEHIND: $home, processes: $pids"; else echo "nothing is left of the test"; fi
  home=""
}

browser() { # FILE SWITCH...
  local file session uid env title="" says irq0 irq1 cpu0 cpu1 pid gpu="" outside open=no sandbox frames dropped cgroup began
  file=$(realpath "$1"); shift
  [ -f "$file" ] || stop "there is no $file"
  session=$(loginctl list-sessions --no-legend | awk '$4 == "seat0" { print $1; exit }')
  [ -n "$session" ] || stop "nobody is logged in at the screen"
  user=$(loginctl show-session "$session" -p Name --value); uid=$(id -u "$user")
  [ "$(loginctl show-session "$session" -p LockedHint --value)" != yes ] || stop "the screen is locked"
  home=$(mktemp -d /tmp/tabs9u-video-day.XXXXXX)
  trap clean EXIT
  cp "$file" "$home/film.mp4"
  cat > "$home/page.html" <<'HTML'
<!doctype html><title>{}</title><style>body{margin:0;background:#000}video{width:100vw;height:100vh}</style>
<video src="film.mp4" autoplay muted loop></video><script>
const v = document.querySelector("video"), says = {};
for (const [name, type] of Object.entries({H264: "avc1.64002A", HEVC: "hvc1.1.6.L150.B0", VP9: "vp09.00.41.08", AV1: "av01.0.09M.08"})) {
  const contentType = `video/mp4; codecs="${type}"`;
  navigator.mediaCapabilities.decodingInfo({type: "media-source", video: {contentType, width: 1920, height: 1080, bitrate: 12e6, framerate: 60}})
    .then(d => says[name] = !v.canPlayType(contentType) && !d.supported ? "no" : d.powerEfficient ? "hardware" : "software");
}
setInterval(() => {
  const q = v.getVideoPlaybackQuality();
  document.title = JSON.stringify({frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, size: v.videoWidth + "x" + v.videoHeight, time: v.currentTime, error: v.error && v.error.message, seen: document.visibilityState, says});
}, 500);
</script>
HTML
  chown -R "$user" "$home"; chmod 644 "$home/film.mp4"
  env=$(systemctl --user -M "$user@" show-environment | grep -E '^(WAYLAND_DISPLAY|DISPLAY|NIXOS_OZONE_WL|XDG_CURRENT_DESKTOP|XDG_SESSION_TYPE)=' | sed 's/^/--setenv=/')
  began=$(date +%s)
  # A unit, so that all its processes are in one group. Without the session bus, because there
  # Chromium asks for a group of its own, and an extension can start an app.
  # shellcheck disable=SC2086 # one switch for each line
  systemd-run --quiet --collect --unit tabs9u-video-chromium --uid "$user" $env --setenv="XDG_RUNTIME_DIR=/run/user/$uid" --setenv="DBUS_SESSION_BUS_ADDRESS=disabled:" --setenv="HOME=$home" \
    /run/current-system/sw/bin/chromium --user-data-dir="$home/profile" --no-first-run --remote-debugging-port=9335 \
    --enable-logging=stderr '--vmodule=*v4l2*=2,*video_decoder_pipeline*=2' --start-fullscreen --disable-extensions "$@" "file://$home/page.html"
  cgroup=/sys/fs/cgroup$(property tabs9u-video-chromium.service ControlGroup)
  read_title() { curl -s -m 3 http://127.0.0.1:9335/json/list | jq -r '[.[] | select(.url | endswith("/page.html")) | .title][0] // "{}" | gsub("&quot;"; "\"")' 2> /dev/null || echo '{}'; }
  for _ in $(seq 30); do
    title=$(read_title); [ "$(jq -r '.frames // 0' <<< "$title" 2> /dev/null || echo 0)" -gt 30 ] && break
    [ "$(jq -r '.error // ""' <<< "$title" 2> /dev/null)" = "" ] || break
    sleep 1
  done
  [ "$(jq -r '.frames // 0' <<< "$title" 2> /dev/null || echo 0)" -gt 0 ] ||
    { echo "Chromium says: $(jq -rc '.says // "nothing"' <<< "$title")"; journalctl -u tabs9u-video-chromium --since "@$began" --no-pager -o cat | tail -15; stop "no picture: $title"; }
  says=$(jq -r '.says | to_entries | map("\(.key) \(.value)") | join(", ")' <<< "$title")
  frames=$(jq .frames <<< "$title") dropped=$(jq .dropped <<< "$title")
  irq0=$(interrupts) cpu0=$(awk '$1 == "usage_usec" { print $2 }' "$cgroup/cpu.stat")
  sleep 20
  title=$(read_title); irq1=$(interrupts) cpu1=$(awk '$1 == "usage_usec" { print $2 }' "$cgroup/cpu.stat")
  while read -r pid; do
    grep -qz -- '--type=gpu-process' "/proc/$pid/cmdline" 2> /dev/null || continue
    gpu=$pid
    if [ -n "$(node)" ] && [ -n "$(find "/proc/$pid/fd" -lname "/dev/$(node)" 2> /dev/null)" ]; then open=yes; fi
  done < "$cgroup/cgroup.procs"
  if [ -z "$gpu" ]; then sandbox=unknown
  elif [ "$(awk '$1 == "Seccomp:" { print $2 }' "/proc/$gpu/status")" = 0 ]; then sandbox="NOT ACTIVE"
  else sandbox=active; fi
  outside=$(comm -23 <(ours | sort) <(sort "$cgroup/cgroup.procs") | wc -l)
  echo "$(basename "$file"): $(jq -r '"\(.size), \(.seen), error: \(.error)"' <<< "$title")"
  frames=$(($(jq .frames <<< "$title") - frames)) dropped=$(($(jq .dropped <<< "$title") - dropped)) irq1=$((irq1 - irq0))
  echo "pictures in 20 s: $frames, dropped: $dropped"
  echo "interrupts of the decoder: $irq1"
  echo "processor: $(((cpu1 - cpu0) / 200000)) % of one core, all of Chromium"
  [ "$outside" = 0 ] || echo "  but $outside of its processes left the unit, so that number is too low"
  echo "sandbox of Chromium's GPU process: $sandbox"
  echo "the GPU process (${gpu:-none}) has the decoder open: $open"
  echo "Chromium says it can play: $says"
  journalctl -u tabs9u-video-chromium --since "@$began" --no-pager -o cat | grep -v systemd-run | grep -iE 'v4l2|CAPTURE|video_decoder' | sed 's/^/  log: /' | cut -c1-200 | head -12 || true
  if [ "$open" = yes ] && [ "$irq1" -ge $((frames / 2)) ] && [ "$frames" -gt 0 ]; then echo "HARDWARE: the chip decoded this"
  elif [ "$open" = no ] && [ "$sandbox" = active ]; then echo "SOFTWARE. Chromium's sandbox for the GPU process lets no /dev/video through"
  else echo "SOFTWARE"; fi
}

case "${1:-}" in
  boot) boot; [ "$bad" = 0 ] || stop "$bad wrong" ;;
  votes) votes ;;
  chromium) [ $# -ge 2 ] || stop "which file?"; shift; browser "$@" ;;
  software) [ $# = 2 ] || stop "which file?"; browser "$2" --disable-accelerated-video-decode ;;
  *) stop "use: tabs9u-video-day boot | votes | chromium FILE [SWITCH...] | software FILE" ;;
esac
