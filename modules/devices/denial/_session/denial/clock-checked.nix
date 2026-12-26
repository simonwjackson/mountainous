# Clock (clock.nix), checked: the same files, and only when all of this holds.
# A derivation of its own, so that a change here never compiles Clock again.
# Each check says what is wrong, and all of them run.
{
  lib,
  runCommand,
  patchelf,
  clock,
}:
runCommand "${clock.pname}-${clock.version}-checked"
  {
    inherit (clock) pname version;
    nativeBuildInputs = [ patchelf ];
    # checks.asama-denial-gpui reads the source it was built from.
    passthru = {
      inherit (clock) src;
      unchecked = clock;
    };
    meta = { inherit (clock.meta) description mainProgram platforms; };
  }
  ''
    clock=${clock}
    apps=$clock/lib/denial-apps
    bad=0
    wrong() { echo "clock: $*" >&2; bad=1; }

    # What it opens at run time is on its RUNPATH.
    rpath=$(patchelf --print-rpath $apps/clock)
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" $apps/clock || continue
      found=
      for dir in ''${rpath//:/ }; do
        if [ -e "$dir/$library" ]; then found=1; break; fi
      done
      [ -n "$found" ] || wrong "$apps/clock opens $library, not on its RUNPATH $rpath"
    done

    # Every program that a unit, a bus file or the launcher starts is there.
    # The fixup phase leaves lib/systemd/user as a link to share/systemd/user.
    for file in \
      lib/systemd/user/denial-clockd.service \
      lib/systemd/system/denial-clock-wake.service \
      share/dbus-1/services/org.denialwm.Clock1.service \
      share/dbus-1/system-services/org.denialwm.ClockWake1.service \
      share/applications/org.denialwm.Clock.desktop; do
      if [ ! -f $clock/$file ]; then wrong "no $file"; continue; fi
      program=$(sed -nE 's/^Exec(Start)?=([^ ]+).*/\2/p' $clock/$file)
      case $program in
      $apps/*) [ -x "$program" ] || wrong "$file starts $program, which is not there" ;;
      *) wrong "$file starts '$program', not a program of this package" ;;
      esac
      if grep -nE '/usr/lib|/home/' $clock/$file >&2; then wrong "$file names a place that asama lacks"; fi
    done
    [ -f $clock/share/dbus-1/system.d/org.denialwm.ClockWake1.conf ] || wrong "no bus policy for denial-clock-wake"

    # The three find each other beside themselves.
    for program in clock denial-clockd denial-clock-wake; do
      [ -x $apps/$program ] || wrong "no $program in lib/denial-apps"
    done

    # The world clock's zones, the player that rings at the alarm volume, and
    # local/clock-alarm-is-heard: a notification when no player could play.
    holds() { grep -qaF -- "$2" $apps/$1 || wrong "$1 does not hold '$2'"; }
    holds clock /etc/zoneinfo
    holds denial-clockd denial-sounds
    holds denial-clockd 'the alarm makes no sound'
    [ -s $clock/share/icons/hicolor/512x512/apps/org.denialwm.Clock.png ] || wrong "no icon"

    [ $bad = 0 ] || exit 1
    echo "clock: all checks passed"
    mkdir $out
    ln -s $clock/* $out/
  ''
