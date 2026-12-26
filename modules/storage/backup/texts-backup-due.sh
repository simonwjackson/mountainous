# Whether it is time for a backup of the texts:
#   texts-backup-due STORE STAMP HOST [PORT]
#
# STORE is the folder of dmail's messages.db.
#
# Yes (0) when the store changed since the last good backup began, whose time
# STAMP has, or when that is 20 hours ago. No (1) when nothing is new, and when
# HOST does not answer: a phone is often out of reach, and that is no failure.
# The machine with the backups notices when it lasts for days.
#
# Without a messages.db it fails (255), before it looks at anything else. dmail
# makes one at its first start, so then the backup looks in the wrong place or
# the texts are lost, and neither may pass for "nothing new". systemd takes 255
# from an ExecCondition as a failure of the unit, and 1 to 254 as "skip".
store=$1
stamp=$2
host=$3
port=${4:-22}

# Where dmail had it until Denial 0.7.12: in the folder above.
old=$(dirname "$store")/messages.db
if [ ! -s "$store/messages.db" ]; then
  echo "NO BACKUP OF THE TEXTS: there is no $store/messages.db" >&2
  if [ -s "$old" ]; then
    echo "the texts are in $old: dmail has not moved them, or an older dmail runs" >&2
  fi
  exit 255
fi
# dmail uses the store alone then, and so does the backup.
if [ -s "$old" ]; then
  echo "warning: $old is there too; its texts are neither shown nor backed up" >&2
fi
if [ -e "$stamp" ] && [ -n "$(find "$stamp" -mmin -1200)" ]; then
  # Every read touches the shared memory file.
  changed=$(find "$store" -maxdepth 1 \( -name messages.db -o -name messages.db-wal \) -newer "$stamp")
  [ -n "$changed" ] || exit 1
fi
# shellcheck disable=SC2016 # the inner shell expands them
timeout 10 bash -c 'exec 3<>"/dev/tcp/$1/$2"' - "$host" "$port" 2>/dev/null || exit 1
