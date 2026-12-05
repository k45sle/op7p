#!/usr/bin/env bash
# screenshot.sh [OUT_PATH] [--os android|linux] [--record SEC]
# Capture a screenshot (or short Android recording) from rop7p on m1.
# - Android (adb): screencap -p -> PNG (or screenrecord -> MP4 with --record SEC)
# - Linux (ssh rop7p-usb / rop7p-lan): op7p-statusd --screenshot -> PPM -> PNG via sips
set -euo pipefail

SERIAL=${OP7P_SERIAL:?Set OP7P_SERIAL}
OUT_DIR=${OP7P_OUT:-$HOME/op7p-build/out}/screenshots
OS=""
RECORD=""
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --os) OS=${2:?}; shift 2 ;;
    --record) RECORD=${2:?}; shift 2 ;;
    -h|--help)
      echo "usage: screenshot.sh [OUT_PATH] [--os android|linux] [--record SEC]"
      exit 0
      ;;
    *) OUT=$1; shift ;;
  esac
done

ssh_host() {
  for h in rop7p-usb rop7p-lan; do
    if ssh -o BatchMode=yes -o ConnectTimeout=3 "$h" true </dev/null 2>/dev/null; then
      echo "$h"
      return 0
    fi
  done
  return 1
}

if [ -z "$OS" ]; then
  if command -v adb >/dev/null && [ "$(adb -s "$SERIAL" get-state 2>/dev/null || true)" = device ]; then
    OS=android
  elif ssh_host >/dev/null; then
    OS=linux
  else
    echo "screenshot: phone not reachable via adb or ssh (rop7p-usb/rop7p-lan)" >&2
    exit 1
  fi
fi

mkdir -p "$OUT_DIR"
TS=$(date +%Y%m%d-%H%M%S)

case "$OS" in
  android)
    if [ -n "$RECORD" ]; then
      OUT=${OUT:-$OUT_DIR/${TS}-android.mp4}
      TMP=/data/local/tmp/op7p-rec.mp4
      adb -s "$SERIAL" shell "screenrecord --time-limit '$RECORD' '$TMP'"
      adb -s "$SERIAL" pull "$TMP" "$OUT" >/dev/null
      adb -s "$SERIAL" shell "rm -f '$TMP'"
    else
      OUT=${OUT:-$OUT_DIR/${TS}-android.png}
      adb -s "$SERIAL" exec-out screencap -p > "$OUT"
    fi
    ;;
  linux)
    HOST=$(ssh_host) || { echo "screenshot: cannot reach rop7p-usb or rop7p-lan" >&2; exit 1; }
    if [ -n "$RECORD" ]; then
      echo "screenshot: --record is Android-only; Linux uses static status cards" >&2
      exit 2
    fi
    OUT=${OUT:-$OUT_DIR/${TS}-linux.png}
    TMP_PPM=$(mktemp /tmp/op7p-shot-XXXXXX.ppm)
    trap 'rm -f "$TMP_PPM"' EXIT
    ssh -o BatchMode=yes "$HOST" '/usr/local/sbin/op7p-statusd --screenshot /tmp/op7p-shot.ppm && cat /tmp/op7p-shot.ppm && rm -f /tmp/op7p-shot.ppm' > "$TMP_PPM"
    sips -s format png "$TMP_PPM" --out "$OUT" >/dev/null
    ;;
  *)
    echo "screenshot: unknown --os '$OS' (use android or linux)" >&2
    exit 2
    ;;
esac

echo "$OUT"
