#!/usr/bin/env bash
# op7p-battery-hold.sh: Linux-side 70% battery hold via charge_behaviour.
# Hysteresis: >= 70 inhibit-charge, <= 66 auto, else keep current state.
# Any exit restores 'auto' so stopping never leaves charging disabled.
set -euo pipefail

HI=${HOLD_HI:-70}
LO=${HOLD_LO:-66}
SYSFS_PS_DIR=${SYSFS_PS_DIR:-/sys/class/power_supply}

BEH=""
for f in "$SYSFS_PS_DIR"/*/charge_behaviour; do
  [ -f "$f" ] && { BEH=$f; break; }
done

CAP=""
for f in "$SYSFS_PS_DIR"/*/capacity; do
  [ -f "$f" ] || continue
  t=$(cat "$(dirname "$f")/type" 2>/dev/null || echo "")
  t=$(printf '%s' "$t" | tr -d '[:space:]')
  if [ "$t" = "Battery" ]; then
    CAP=$f
    break
  fi
done

log() { echo "$(date '+%F %T') op7p-battery-hold: $*"; }

if [ -z "$BEH" ]; then
  log "no charge_behaviour node found, nothing to do"
  exit 0
fi

if [ -z "$CAP" ]; then
  log "no Battery capacity node found, nothing to do"
  exit 0
fi

SLEEP_PID=""
restore() {
  [ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null || true
  echo auto > "$BEH" 2>/dev/null || true
}
trap restore EXIT
trap 'exit 0' INT TERM

log "holding $(dirname "$BEH" | xargs basename) at ${LO}-${HI}% via $BEH"

while :; do
  c=$(cat "$CAP" 2>/dev/null || echo "")
  case $c in ''|*[!0-9]*) log "unreadable capacity '$c', no change" ;;
  *)
    cur_raw=$(cat "$BEH" 2>/dev/null || echo "")
    cur=$(printf '%s' "$cur_raw" | sed -n 's/.*\[\(.*\)\].*/\1/p')
    if [ -z "$cur" ]; then
      cur=$(printf '%s' "$cur_raw" | tr -d '[:space:]')
    fi
    if [ "$c" -ge "$HI" ]; then
      if [ "$cur" != "inhibit-charge" ]; then
        echo inhibit-charge > "$BEH"
        log "$c% -> inhibit-charge"
      fi
    elif [ "$c" -le "$LO" ]; then
      if [ "$cur" != "auto" ]; then
        echo auto > "$BEH"
        log "$c% -> auto"
      fi
    fi
    ;;
  esac
  sleep 30 &
  SLEEP_PID=$!
  wait "$SLEEP_PID" || true
  SLEEP_PID=""
done
