#!/usr/bin/env bash
# Read a built toplevel, without starting services or opening anyone's photos.
set -euo pipefail
system=$(realpath "${1:?asama toplevel}")
sw=$system/sw
user=$system/etc/systemd/user
name=org.denialwm.PhotoSearch1
unit=denial-photo-search.service
bin=/run/current-system/sw/bin/denial-photo-search
shell=$(dirname "$(dirname "$(realpath "$sw/bin/deniald")")")/lib/denial/flutter/lib/libapp.so
for marker in HomeDrawerPhotoSearch DBusPhotoSearchService /org/denialwm/PhotoSearch1; do
  grep -aFq "$marker" "$shell"
done
for reader in "$(dirname "$(realpath "$sw/bin/denial-markup")")/.denial-markup-wrapped" "$sw/bin/denial-redact" "$sw/bin/denial-photo-search"; do
  test -x "$reader"
  grep -aFq denial-npu-foreground "$reader"
done
grep -aFq 'clip-v1.db' "$sw/bin/denial-photo-search"
# Search by Name, including registrations under unexpected filenames.
mapfile -t registrations < <(
  { grep -o '<servicedir>[^<]*' "$system/etc/dbus-1/session.conf" | cut -d'>' -f2
    echo "$sw/share/dbus-1/services"
  } | sort -u | while read -r dir; do
    for file in "$dir"/*.service; do
      if test -f "$file" && grep -Fxq "Name=$name" "$file"; then echo "$file"; fi
    done
  done
)
test "${#registrations[@]}" = 1
grep -Fx "SystemdService=$unit" "${registrations[0]}"
grep -Fx "Exec=$bin" "${registrations[0]}"
test "$user/graphical-session.target.wants/$unit" -ef "$user/$unit"
for field in Type=dbus BusName=$name ExecStart=$bin RestrictAddressFamilies=AF_UNIX; do
  grep -Fx "$field" "$user/$unit"
done
execLine=$(grep '^ExecStart=' "$system/etc/systemd/system/npud.service")
mapfile -t dirs < <(grep -oE -- '--models [^ ]+' <<<"$execLine" | cut -d' ' -f2)
test "${#dirs[@]}" = 2
[[ ${dirs[0]} == */*-npud-ocr-models-*/share/npud/models ]]
[[ ${dirs[1]} == */*-npud-photo-models-*/share/npud/models ]]
for dir in "${dirs[@]}"; do test -d "$dir"; done
for file in "$sw"/share/{npud/models/clip-vit-base-patch32-{text,vision}.bin,denial-photo-search/{vocab.json,merges.txt}}; do
  test -s "$file"
  test "$file" -ef "${dirs[1]%/share/npud/models}/${file#"$sw/"}"
  stat -Lc '%s %n' "$file"
done
