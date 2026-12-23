# Whether it is time for a backup of the texts:
#   texts-backup-due STATE STAMP HOST [PORT]
#
# Yes (0) when dmail's store changed since the last good backup began, whose
# time STAMP has, or when that is 20 hours ago. No (1) when nothing is new, and
# when HOST does not answer: a phone is often out of reach, and that is no
# failure. The store notices when it lasts for days.
state=$1
stamp=$2
host=$3
port=${4:-22}

[ -e "$state/messages.db" ] || exit 1
if [ -e "$stamp" ] && [ -n "$(find "$stamp" -mmin -1200)" ]; then
  # Every read touches the shared memory file.
  changed=$(find "$state" -maxdepth 1 \( -name messages.db -o -name messages.db-wal \) -newer "$stamp")
  [ -n "$changed" ] || exit 1
fi
# shellcheck disable=SC2016 # the inner shell expands them
timeout 10 bash -c 'exec 3<>"/dev/tcp/$1/$2"' - "$host" "$port" 2>/dev/null || exit 1
