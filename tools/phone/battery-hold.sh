#!/bin/bash
# battery-hold.sh: Android-side battery cap until the Linux cutover (M7).
# User, 2026-12-04: limit charging to 70 % at all times; the phone runs on wired power after that.
#   above HI (70 %)   USB input suspended: the phone runs on its battery down to HI
#   LO..HI (66-70 %)  USB powers the phone, battery charging off (LineageOS charging-control node)
#   below LO          charging on until HI
# Any exit restores normal charging, so a dead script never leaves the phone running down its battery.
# Holds a kernel wake lock: the server must never suspend.
# Runs in the Kali chroot, single instance (flock). Started at boot by /data/adb/service.d/stack.sh.
# Deploy: { echo "cat > /root/stack/battery-hold.sh <<'EOF'"; cat tools/phone/battery-hold.sh; echo EOF; } | tools/p
set -u
S=/proc/1/root/sys
B=$S/class/power_supply/battery
MMI=$S/class/oplus_chg/battery/mmi_charging_enable
LOG=/root/stack/battery-hold.log
HI=${HOLD_HI:-70} LO=${HOLD_LO:-66}
exec 9>/run/battery-hold.lock
flock -n 9 || { echo "battery-hold: already running"; exit 0; }
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
put() { [ "$(cat "$1")" = "$2" ] || echo "$2" > "$1"; }
restore() { put "$B/input_suspend" 0; put "$MMI" 1; log "exit: normal charging restored"; }
trap 'exit 0' TERM INT HUP
trap restore EXIT
echo op7p_server > "$S/power/wake_lock"
charging=0 last=
while :; do
  c=$(cat "$B/capacity" 2>/dev/null)
  case $c in ''|*[!0-9]*) log "unreadable capacity '$c', no change"; sleep 60 9>&- & wait $!; continue ;; esac
  if [ "$c" -gt "$HI" ]; then mode=discharge charging=0
  elif [ "$c" -lt "$LO" ] || { [ "$charging" = 1 ] && [ "$c" -lt "$HI" ]; }; then mode=charge charging=1
  else mode=hold charging=0
  fi
  case $mode in
    discharge) put "$MMI" 0; put "$B/input_suspend" 1 ;;
    hold)      put "$B/input_suspend" 0; put "$MMI" 0 ;;
    charge)    put "$B/input_suspend" 0; put "$MMI" 1 ;;
  esac
  [ "$mode" = "$last" ] || { log "$c % -> $mode"; last=$mode; }
  sleep 60 9>&- & wait $!
done
