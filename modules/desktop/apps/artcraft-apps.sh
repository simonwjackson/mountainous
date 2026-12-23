# Installs the declared ArtCraft apps as release AppImages in ~/Applications,
# where ArtCraft Launcher finds and updates them (modules/desktop/apps/artcraft.nix).
#
# Input, from the unit's environment:
#   ARTCRAFT_APPS    one app per line: "<id> <owner/repo> <mode>". mode is
#                    "install" (install when missing; the launcher updates it)
#                    or "follow" (also install a newer release when one exists).
#   ARTCRAFT_ARCH    the release asset's architecture, e.g. aarch64.
#   ARTCRAFT_GITHUB  the release site, https://github.com unless a test serves one.
#
# It never replaces a file and never installs an older version than one that
# is there. A failed app does not stop the others; the exit status is 1 when
# any app failed, so systemd retries the unit.

github=${ARTCRAFT_GITHUB:-https://github.com}
arch=$ARTCRAFT_ARCH
apps_dir=$HOME/Applications
data=${XDG_DATA_HOME:-$HOME/.local/share}
entries=$data/applications
# The launcher's mark on menu entries it owns (craft-launcher desktop_entry.rs).
# With it, the launcher points the entry at each AppImage it updates to.
marker=X-ArtCraft-Launcher=true

curl_() { curl --fail --silent --show-error --location --max-time 1800 --retry 3 --connect-timeout 30 "$@"; }

log() { printf '%s\n' "$*" >&2; }

# The newest AppImage of an app the launcher would detect, as "<version> <path>".
# A bare "<id>.AppImage" (Gear Lever's rename) has no version: "unknown <path>".
installed() {
  local id=$1 dir path name version best="" best_path=""
  for dir in "$apps_dir" "$HOME/AppImages" "$HOME/.local/bin"; do
    [ -d "$dir" ] || continue
    for path in "$dir"/*; do
      [ -f "$path" ] || continue
      name=${path##*/}
      shopt -s nocasematch
      if [[ $name == "$id.appimage" ]]; then
        shopt -u nocasematch
        echo "unknown $path"
        return
      fi
      if [[ $name =~ ^$id-([0-9][^-]*)-linux-[^.]+\.appimage$ ]]; then
        version=${BASH_REMATCH[1]}
        if [ -z "$best" ] || [ "$(printf '%s\n%s\n' "$best" "$version" | sort -V | tail -1)" = "$version" ]; then
          best=$version
          best_path=$path
        fi
      fi
      shopt -u nocasematch
    done
  done
  [ -n "$best" ] && echo "$best $best_path"
  return 0
}

# The latest release's tag, read from where /releases/latest redirects.
latest_tag() {
  local url
  url=$(curl_ --head --output /dev/null --write-out '%{url_effective}' "$github/$1/releases/latest") || return 1
  case $url in
  */releases/tag/*) echo "${url##*/releases/tag/}" ;;
  *)
    log "$1: no latest release ($url)"
    return 1
    ;;
  esac
}

# Writes the menu entry and icon from the AppImage's own entry, with Exec
# pointing at the AppImage. An entry without the launcher's mark belongs to
# someone else and is left alone.
desktop_entry() {
  local appimage=$1 id=$2 shoff entsize count offset tmp entry icon file target
  # An AppImage is an ELF runtime followed by its squashfs; the squashfs
  # starts where the section headers end.
  if [ "$(head -c 4 "$appimage" | od -An -c | tr -d ' ')" != '177ELF' ]; then
    log "$id: $appimage is not an AppImage"
    return 1
  fi
  shoff=$(od -An -t u8 -j 40 -N 8 "$appimage" | tr -d ' ')
  entsize=$(od -An -t u2 -j 58 -N 2 "$appimage" | tr -d ' ')
  count=$(od -An -t u2 -j 60 -N 2 "$appimage" | tr -d ' ')
  offset=$((${shoff:-0} + ${entsize:-0} * ${count:-0}))
  tmp=$(mktemp -d)
  unsquashfs -quiet -no-progress -o "$offset" -d "$tmp/root" "$appimage" '*.desktop' '*.png' '*.svg' >/dev/null || {
    rm -rf "$tmp"
    log "$id: cannot read the AppImage's menu entry"
    return 1
  }
  # Tauri and linuxdeploy AppImages link the root entry and icon into usr/share;
  # extract what each link points to.
  for file in "$tmp/root"/*; do
    [ -L "$file" ] || continue
    unsquashfs -quiet -no-progress -follow -f -o "$offset" -d "$tmp/root" "$appimage" "${file##*/}" >/dev/null || true
  done
  entry=$(find "$tmp/root" -maxdepth 1 -name '*.desktop' | head -1)
  if [ -z "$entry" ] || [ ! -f "$entry" ] || ! grep -q '^Name=' "$entry"; then
    rm -rf "$tmp"
    log "$id: the AppImage has no menu entry"
    return 1
  fi
  target=$entries/${entry##*/}
  # Someone else's entry, or ours already pointing at this AppImage.
  if [ -e "$target" ] && { ! grep -qx "$marker" "$target" || grep -qxF "Exec=\"$appimage\" %F" "$target"; }; then
    rm -rf "$tmp"
    return 0
  fi
  icon=$(sed -n 's/^Icon=//p' "$entry" | head -1)
  for file in "$tmp/root/$icon.png" "$tmp/root/$icon.svg"; do
    [ -f "$file" ] || continue
    mkdir -p "$data/icons"
    [ -e "$data/icons/${file##*/}" ] || cp "$file" "$data/icons/"
  done
  mkdir -p "$entries"
  {
    sed -e '/^Exec=/d' -e '/^TryExec=/d' -e "/^$marker\$/d" -e '/^X-AppImage-/d' "$entry" |
      sed -e "/^\[Desktop Entry\]\$/a Exec=\"$appimage\" %F"
    echo "$marker"
  } >"$target.tmp"
  mv -f "$target.tmp" "$target"
  rm -rf "$tmp"
}

# Downloads the release AppImage of version $3 and checks it against the
# release's SHA256SUMS.txt when the release has one.
download() {
  local id=$1 repo=$2 tag=$3 version=$4 name url sums want got part
  name=$id-$version-linux-$arch.AppImage
  url=$github/$repo/releases/download/$tag
  part=$apps_dir/.$name.part
  mkdir -p "$apps_dir"
  log "$id: downloading $name"
  curl_ --output "$part" "$url/$name" || {
    rm -f "$part"
    return 1
  }
  if sums=$(curl_ "$url/SHA256SUMS.txt" 2>/dev/null); then
    want=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' <<<"$sums")
    got=$(sha256sum "$part" | cut -d' ' -f1)
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
      log "$id: SHA-256 of $name is $got; SHA256SUMS.txt says '${want:-nothing}'"
      rm -f "$part"
      return 1
    fi
  else
    log "$id: the release has no SHA256SUMS.txt; installed unchecked"
  fi
  chmod 755 "$part"
  # No clobber: a copy that appeared meanwhile wins.
  mv -n "$part" "$apps_dir/$name"
  rm -f "$part"
  echo "$apps_dir/$name"
}

# One app: install it if missing; in follow mode, also move to a newer release.
ensure() {
  local id=$1 repo=$2 mode=$3 have version path tag latest new
  have=$(installed "$id")
  if [ -n "$have" ]; then
    version=${have%% *}
    path=${have#* }
    if [ "$mode" != follow ] || [ "$version" = unknown ]; then
      log "$id: $version at $path"
      desktop_entry "$path" "$id"
      return
    fi
  fi
  tag=$(latest_tag "$repo") || return 1
  latest=${tag#"${tag%%[0-9]*}"}
  if [ -n "$have" ] && [ "$(printf '%s\n%s\n' "$latest" "$version" | sort -V | tail -1)" = "$version" ]; then
    log "$id: $version at $path (latest $latest)"
    desktop_entry "$path" "$id"
    return
  fi
  new=$(download "$id" "$repo" "$tag" "$latest") || return 1
  log "$id: installed $latest"
  desktop_entry "$new" "$id" || return 1
  # A followed app's older release copies are replaced by the newer one,
  # as the launcher does when it updates an app.
  if [ -n "$have" ] && [ "$path" != "$new" ] && [[ ${path##*/} == "$id-"*"-linux-$arch.AppImage" ]]; then
    rm -f "$path"
  fi
}

failed=0
while read -r id repo mode; do
  [ -n "$id" ] || continue
  ensure "$id" "$repo" "$mode" || {
    log "$id: failed"
    failed=1
  }
done <<<"$ARTCRAFT_APPS"
exit "$failed"
