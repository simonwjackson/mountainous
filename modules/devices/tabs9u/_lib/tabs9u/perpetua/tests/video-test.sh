# Does the hardware video decoder work, and is it really the hardware?
# (docs/tabs9u-perpetua.md, "Video").
#
#   tabs9u-video-test look         reads only: drivers, firmware, votes, DSP
#   tabs9u-video-test check FILE   every picture, compared with the software decoder
#   tabs9u-video-test speed FILE   as fast as it can, without a screen
#   tabs9u-video-test play FILE    at the speed of the film, without a screen
#   tabs9u-video-test show FILE    the same on the screen: as the user of the session
#   tabs9u-video-test cpu FILE     at the speed of the film with the processor, to compare
#   tabs9u-video-test ffmpeg FILE  FFmpeg's V4L2 decoder, 8 bit only
#
# FILE is HEVC, H.264 or VP9 in an MP4. As root the report also has the clock of the decoder.
stop() { echo "STOP: $*" >&2; exit 1; }
codec=/sys/bus/platform/devices/aa00000.video-codec
node() { grep -lx qcom-iris-decoder /sys/class/video4linux/video*/name 2> /dev/null | cut -d/ -f5; }
interrupts() { awk '$NF == "iris" { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+$/ && i < 10) n += $i } END { print n + 0 }' /proc/interrupts; }
busy() { awk '/^cpu / { print $2 + $3 + $4 + $7 + $8, $2 + $3 + $4 + $5 + $6 + $7 + $8 }' /proc/stat; }
hottest() { for z in /sys/class/thermal/thermal_zone*; do echo "$(cat "$z/temp" 2> /dev/null || echo 0) $(cat "$z/type")"; done | grep -E " ($1)" | sort -n | tail -1; }
clock() { awk '$1 == "video_cc_mvs0_clk" { print $5 }' /sys/kernel/debug/clk/clk_summary 2> /dev/null || true; }

look() {
  echo "decoder: ${1:-/dev/$(node)}, $(cat $codec/power/runtime_status 2> /dev/null || echo 'no device'), $(interrupts) interrupts"
  lsmod | grep -E '^(qcom_iris|videocc_sm8550|icc_bwmon|qcom_q6v5_pas) ' || true
  ls -l /lib/firmware/qcom/vpu/ 2>&1 || true
  echo "DSP: $(cat /sys/class/remoteproc/remoteproc*/state 2> /dev/null || echo 'no driver')"
  for f in /sys/bus/platform/devices/*/state_synced; do
    [ "$(cat "$f")" = 1 ] || echo "still has the votes of the boot: $(basename "$(dirname "$f")")"
  done
}

# measure COMMAND...: run it, and say what it cost.
measure() {
  local before after start end irq pid rates="" code=0 seen=no
  irq=$(interrupts); read -r -a before <<< "$(busy)"; start=$(date +%s%N)
  "$@" &
  pid=$!
  while kill -0 $pid 2> /dev/null; do
    rates="$rates $(clock)"
    if [ "$seen" = no ] && [ -n "$(node)" ] && find "/proc/$pid/fd" -lname "/dev/$(node)" 2> /dev/null | grep -q .; then seen=yes; fi
    sleep 1
  done
  wait $pid || code=$?
  end=$(date +%s%N); read -r -a after <<< "$(busy)"
  awk -v b="${before[*]}" -v a="${after[*]}" -v s="$start" -v e="$end" -v n="$(nproc)" 'BEGIN {
    split(b, x); split(a, y); part = (y[1] - x[1]) / (y[2] - x[2])
    printf "time: %.2f s\nprocessor: %.0f %% of all %d cores, %.0f %% of one core\n", (e - s) / 1e9, part * 100, n, part * 100 * n }'
  echo "the program had the decoder open: $seen"
  echo "interrupts of the decoder: $(($(interrupts) - irq))"
  echo "clock of the decoder in Hz: $(tr ' ' '\n' <<< "$rates" | grep . | sort -n | uniq -c | awk '{ printf "%s (%s s) ", $2, $1 }')"
  echo "hottest: processor $(hottest cpu), decoder $(hottest video), battery $(hottest sm5714)"
  [ "$code" = 0 ] || stop "the program ended with code $code"
}

if [ "${1:-}" = look ]; then look; exit; fi
[ $# = 2 ] || stop "use: tabs9u-video-test look | check, speed, play, show, cpu or ffmpeg FILE"
file=$(realpath "$2")
[ -f "$file" ] || stop "there is no $file"
# A registry of its own: the elements depend on the devices that exist now.
GST_REGISTRY=$(mktemp); export GST_REGISTRY
trap 'rm -f "$GST_REGISTRY"' EXIT
read -r codec_name format frames <<< "$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=codec_name,pix_fmt,nb_read_packets -of csv=p=0 "$file" | tr , ' ')"
case "$format" in
  yuv420p) hardware=NV12 plain=I420 ;;
  yuv420p10le) hardware=P010_10LE plain=I420_10LE ;;
  *) stop "$format is not 4:2:0 with 8 or 10 bit" ;;
esac
case "$codec_name" in
  hevc) elements=(h265parse ! v4l2h265dec) wrapper=hevc_v4l2m2m ;;
  h264) elements=(h264parse ! v4l2h264dec) wrapper=h264_v4l2m2m ;;
  vp9) elements=(vp9parse ! v4l2vp9dec) wrapper=vp9_v4l2m2m ;;
  *) stop "$codec_name is not HEVC, H.264 or VP9" ;;
esac
echo "$(basename "$file"): $frames pictures, $codec_name, $format"
if [ "$1" != cpu ]; then
  [ -n "$(node)" ] || stop "there is no decoder. See: systemctl status tabs9u-video-decoder"
fi
source=(filesrc "location=$file" ! qtdemux ! "${elements[@]}" name=decoder)
# The last line of fpsdisplaysink has the counts: rendered, dropped, average.
shown() { grep -oE 'rendered: [0-9]+, dropped: [0-9]+.*' "$1" | tail -1; rm -f "$1"; }

case "$1" in
  check)
    # Without dither=none videoconvert adds noise to the 10 bit pictures.
    hard=$(gst-launch-1.0 -q "${source[@]}" ! "video/x-raw,format=$hardware" ! videoconvert dither=none ! "video/x-raw,format=$plain" ! fdsink fd=1 | sha256sum)
    soft=$(ffmpeg -v error -i "$file" -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt "$format" - | sha256sum)
    echo "decoder:  $hard"
    echo "software: $soft"
    [ "$hard" = "$soft" ] || stop "the pictures differ"
    echo "all pictures are the same"
    ;;
  speed)
    measure gst-launch-1.0 -q "${source[@]}" ! "video/x-raw,format=$hardware" ! fakesink sync=false
    echo "pictures per second: $frames divided by the time"
    ;;
  play)
    log=$(mktemp)
    measure gst-launch-1.0 -v "${source[@]}" ! "video/x-raw,format=$hardware" ! fpsdisplaysink text-overlay=false video-sink=fakesink sync=true > >(tee "$log" | grep -E '^(time|processor|the program|interrupts|clock|hottest|ERROR)')
    sleep 1; shown "$log"
    ;;
  show)
    log=$(mktemp)
    measure gst-launch-1.0 -v "${source[@]}" ! fpsdisplaysink text-overlay=false "video-sink=waylandsink fullscreen=true" sync=true > >(tee "$log" | grep -E '^(time|processor|the program|interrupts|clock|hottest|ERROR)')
    sleep 1; grep -oE 'waylandsink.*caps = .*' "$log" | tail -1 || true; shown "$log"
    ;;
  cpu) measure ffmpeg -v error -stats -re -i "$file" -f null - ;;
  ffmpeg)
    [ "$format" = yuv420p ] || stop "FFmpeg's V4L2 decoder has no 10 bit format"
    measure ffmpeg -v error -stats -c:v "$wrapper" -i "$file" -fps_mode passthrough -f null -
    ;;
  *) stop "unknown: $1" ;;
esac
