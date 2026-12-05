#!/usr/bin/env bash
# pull-backup.sh: pull the phone's restic backup repo to M1 (~/op7p-backups/phone-restic).
# Tries USB SSH (rop7p-usb) first, falls back to Tailscale SSH (rop7p-panel).
set -euo pipefail

DEST="${OP7P_M1_BACKUP_DIR:-$HOME/op7p-backups/phone-restic}"
mkdir -p "$DEST"
chmod 700 "$DEST"

HOST=""
for candidate in rop7p-usb rop7p-panel; do
  if ssh -o ConnectTimeout=5 -o BatchMode=yes "$candidate" true 2>/dev/null; then
    HOST="$candidate"
    break
  fi
done

if [ -z "$HOST" ]; then
  echo "pull-backup: cannot reach rop7p-usb or rop7p-panel" >&2
  exit 1
fi

echo "pull-backup: syncing from $HOST:/var/backups/op7p/restic/ -> $DEST/"
rsync -a --delete "${HOST}:/var/backups/op7p/restic/" "$DEST/"
echo "pull-backup: done ($(du -sh "$DEST" | awk '{print $1}'))"
