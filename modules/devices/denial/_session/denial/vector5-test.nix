# Vector5 started as a user starts it: by its entry in the app list, on a
# compositor without a screen, with a page of this machine. It shows the
# page, in the page's own color, and its Firefox runs from its package. The
# page also draws with WebGL and plays an H.264 video, which need libraries
# that Firefox opens while it runs: Mesa's EGL (in software here) and FFmpeg.
# Firefox goes on without them and draws in software, so the picture alone
# does not show that they are missing (asama, 2026-12-25).
{
  runCommand,
  vector5,
  browser,
  dbus,
  desktop-file-utils,
  ffmpeg,
  fontconfig,
  dejavu_fonts,
  makeFontsConf,
  glib,
  grim,
  gtk3,
  imagemagick,
  mesa,
  procps,
  python3,
  sway,
  xdg-utils,
}:
runCommand "vector5-test"
  {
    nativeBuildInputs = [
      dbus
      desktop-file-utils
      ffmpeg
      fontconfig
      glib
      grim
      gtk3
      imagemagick
      procps
      python3
      sway
      xdg-utils
    ];
    FONTCONFIG_FILE = makeFontsConf { fontDirectories = [ dejavu_fonts ]; };
    # A software GPU, for the window.
    VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/lvp_icd.${mesa.stdenv.hostPlatform.parsed.cpu.name}.json";
    # And for Firefox, where a device has /run/opengl-driver.
    __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
    LIBGL_DRIVERS_PATH = "${mesa}/lib/dri";
    GBM_BACKENDS_PATH = "${mesa}/lib/gbm";
    LIBGL_ALWAYS_SOFTWARE = "1";
  }
  ''
    export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/run
    mkdir -p $HOME $out; mkdir -m 700 $XDG_RUNTIME_DIR

    # The app list as a system has it, with the browser that is there today.
    mkdir -p share/applications
    ln -s ${vector5}/share/applications/*.desktop ${browser}/share/applications/*.desktop share/applications/
    ln -s ${vector5}/share/icons share/icons
    update-desktop-database share/applications
    export XDG_DATA_DIRS=$PWD/share XDG_CONFIG_DIRS=$PWD/etc
    for kind in x-scheme-handler/http x-scheme-handler/https text/html; do
      default=$(xdg-mime query default $kind)
      echo "$kind opens in $default"
      case $default in chromium-browser.desktop) ;; *) echo "Vector5 changed the default browser" >&2; exit 1 ;; esac
    done

    mkdir site
    ffmpeg -v error -f lavfi -i color=c=blue:s=64x64:d=2 -c:v libx264 -pix_fmt yuv420p site/video.mp4
    cat > site/page.html <<'EOF'
    <!doctype html><title>Page of this machine</title>
    <body style="margin:0;height:100vh;background:#12a85c">
    <video id="video" src="video.mp4" muted style="position:absolute;width:1px;height:1px"></video>
    <script>
      const say = (what, answer) => fetch('/said/' + what + '/' + encodeURIComponent(answer));
      const canvas = document.createElement('canvas');
      let why = "";
      canvas.addEventListener('webglcontextcreationerror', event => why += ' ' + event.statusMessage);
      const gl = canvas.getContext('webgl');
      say('webgl', gl ? 'yes ' + gl.getParameter(gl.RENDERER) : 'no' + why);
      video.play().then(() => say('video', 'yes'), error => say('video', 'no ' + error.message));
    </script>
    EOF
    # Firefox takes no WebGL from a software GPU by itself.
    mkdir -p $HOME/.local/share/vector5/profile
    echo 'user_pref("webgl.force-enabled", true);' > $HOME/.local/share/vector5/profile/user.js
    python3 -u -m http.server 8000 --bind 127.0.0.1 --directory site > server.log 2>&1 &

    cat > sway.conf <<EOF
    output HEADLESS-1 resolution 1280x860
    default_border none
    exec sh -c 'gtk-launch org.denialwm.Vector5 http://127.0.0.1:8000/page.html > app.log 2>&1'
    EOF
    WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
      dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf sway -c sway.conf > sway.log 2>&1 &

    fail() {
      echo "FAILED: $1" >&2
      tail -n 40 app.log sway.log server.log >&2 || true
      ps -ef | cut -c1-150 >&2
      exit 1
    }
    shown=
    for _ in $(seq 1 90); do
      sleep 2
      socket=$(ls $XDG_RUNTIME_DIR | grep -m1 -E '^wayland-[0-9]+$' || true)
      [ -n "$socket" ] || continue
      WAYLAND_DISPLAY=$socket grim $out/screen.png 2> /dev/null || continue
      # Most of the window is the page.
      part=$(magick $out/screen.png -fill black +opaque '#12a85c' -fill white -opaque '#12a85c' -format '%[fx:mean]' info:)
      if [ "$(echo "$part" | awk '{ print ($1 > 0.5) }')" = 1 ]; then shown=$part; break; fi
    done
    pgrep -af vector5 > processes || true
    grep -q 'GET /page.html' server.log || fail "no request for the page"
    [ -n "$shown" ] || { cp $out/screen.png last.png || true; fail "the page does not show"; }
    pgrep -f '^${vector5}/lib/vector5/firefox/' > /dev/null || pgrep -f 'vector5/firefox/firefox' > /dev/null || fail "no Firefox of its own"
    for _ in $(seq 1 30); do
      grep -q /said/webgl/ server.log && grep -q /said/video/ server.log && break
      sleep 1
    done
    grep -oE '/said/[^ ]*' server.log | sort -u | tee $out/said
    if grep -E 'Failed to load EGL|FEATURE_FAILURE_EGL_LOAD' app.log $out/said; then fail "Firefox did not load EGL"; fi
    grep -q '^/said/webgl/yes' $out/said || fail "a page gets no WebGL"
    grep -q '^/said/video/yes' $out/said || fail "a page plays no H.264 video"
    grep -c . processes
    echo "the page fills $shown of the screen" | tee $out/result
    cut -c1-160 processes | tee -a $out/result
  ''
