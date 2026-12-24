#!/usr/bin/env bash
# On the tablet, as root: does the audio DSP live on its own bus path?
# (docs/tabs9u-perpetua.md, "The audio DSP and the bus votes")
#
#   dsp-path.sh look            reads only: is the path there, who holds the votes
#   dsp-path.sh prepare         the next boot leaves the DSP off. Then reboot
#   dsp-path.sh start           starts the DSP and shows its votes. With all votes
#                               of the boot still there: no risk, the usual start
#   dsp-path.sh start icc_bwmon [videocc_sm8550]
#                               loads these first, so the votes of the boot go when
#                               the DSP's driver binds. A wrong path resets the
#                               tablet; the next boot then leaves the DSP off
#
# Use systemd-run --unit dsp-path, and read the result with journalctl -u dsp-path.
set -euo pipefail
export PATH=/run/current-system/sw/bin
summary=/sys/kernel/debug/interconnect/interconnect_summary
trace=/sys/kernel/tracing
skip=/var/lib/tabs9u/adsp-started
nodes='qxm_lpinoc_dsp_axim|qns_lpi_aon_noc|qnm_lpass_lpinoc|qns_lpass_aggnoc'
say() { echo "dsp-path: $*"; echo "dsp-path: $*" > /dev/kmsg; }
stop() { say "STOP: $*"; exit 1; }
dsp() { cat /sys/class/remoteproc/remoteproc*/state 2> /dev/null || echo "no driver"; }

look() {
  local rows
  say "DSP: $(dsp)"
  rows=$(awk -v nodes="^($nodes)$" '/^[^ ]/ { split($1, name, "@"); on = name[1] ~ nodes } on' $summary)
  echo "$rows"
  # One row for each of the four buses, with the name of the DSP's device.
  say "the DSP's path: $(grep -c '^  6800000.remoteproc' <<< "$rows" || true) of 4 buses"
  if [ "$(awk '$1 == "qns_lpass_aggnoc" { print $3 }' $summary)" = 0 ]; then say "votes of the boot: GONE"
  else say "votes of the boot: held"; fi
  # A link SUPPLIER--USER that is not active: this user has no driver, and so all
  # buses keep the votes of the boot.
  for link in /sys/class/devlink/*interconnect*--*; do
    case "$(cat "$link/status" 2> /dev/null)" in
      available | dormant | "consumer probing") echo "  held by ${link##*--}, for ${link##*/}" ;;
    esac
  done
  lsmod | grep -E '^(icc_bwmon|videocc_sm8550|qcom_q6v5_pas) ' | sed 's/^/  /' || true
}

case "${1:-}" in
  look) look ;;
  prepare)
    touch $skip
    sync
    say "the next boot leaves the DSP off; dsp-path.sh start brings it back"
    ;;
  start)
    shift
    [ "$(dsp)" = "no driver" ] || stop "the DSP has its driver already. First: dsp-path.sh prepare, then reboot"
    for module in "$@"; do
      case "$module" in icc_bwmon | videocc_sm8550) ;; *) stop "not a module of this test: $module" ;; esac
      modprobe "$module"
      say "loaded $module"
    done
    sleep 5
    look
    # The driver votes before it starts the DSP and takes the vote back when the
    # DSP votes for itself. Both are over in a second, so record them.
    echo 0 > $trace/tracing_on
    echo > $trace/trace
    echo 'dev == "6800000.remoteproc"' > $trace/events/interconnect/icc_set_bw/filter || true
    echo 1 > $trace/events/interconnect/icc_set_bw/enable
    echo 1 > $trace/tracing_on
    rm -f $skip /run/tabs9u-adsp
    systemctl reset-failed tabs9u-adsp.service || true
    say "starting the DSP with: ${*:-the votes of the boot}"
    journalctl --sync || true
    sync
    code=0
    systemctl restart tabs9u-adsp.service || code=$?
    echo 0 > $trace/tracing_on
    echo 0 > $trace/events/interconnect/icc_set_bw/enable
    grep 'icc_set_bw:.*6800000.remoteproc' $trace/trace || say "NO VOTE of the DSP's driver"
    look
    [ "$code" = 0 ] || stop "tabs9u-adsp.service failed"
    say "the DSP runs"
    ;;
  *) sed -n '2,16p' "$0"; exit 1 ;;
esac
