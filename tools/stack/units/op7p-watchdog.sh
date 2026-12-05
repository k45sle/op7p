#!/usr/bin/env bash
# op7p-watchdog: check stack health, battery temp/level, ping dead-man switch, and push alerts on state change.
# Optional config in /etc/op7p/alerts.env (chmod 600):
#   HEALTHCHECKS_URL=https://hc-ping.com/<uuid>
#   ALERT_WEBHOOK_URL=https://ntfy.sh/<topic>   (or any HTTP POST endpoint accepting text/plain)
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

STATE_DIR="${PANEL_STATE_DIR:-/var/lib/op7p/panel}"
STATE_FILE="$STATE_DIR/watchdog-state"
mkdir -p "$STATE_DIR"

if [ -f /etc/op7p/alerts.env ]; then
  # shellcheck disable=SC1091
  set -a; . /etc/op7p/alerts.env; set +a
fi

msg=""
ok=1

doc_out=$(/usr/local/bin/op7p doctor 2>&1) || {
  ok=0
  msg="$doc_out"
}

# Check battery temp (< 45 C) and capacity (> 20%) on real phone hardware.
for bdir in /sys/class/power_supply/battery /sys/class/power_supply/qcom-battery; do
  [ -d "$bdir" ] || continue
  if [ -r "$bdir/temp" ]; then
    t_raw=$(cat "$bdir/temp" 2>/dev/null || echo 0)
    if [ "${t_raw:-0}" -ge 450 ] 2>/dev/null; then
      ok=0
      msg="${msg}
battery hot: $((t_raw / 10)).$((t_raw % 10)) C (>= 45 C)"
    fi
  fi
  if [ -r "$bdir/capacity" ]; then
    cap=$(cat "$bdir/capacity" 2>/dev/null || echo 100)
    if [ "${cap:-100}" -le 20 ] 2>/dev/null; then
      ok=0
      msg="${msg}
battery low: ${cap}% (<= 20%)"
    fi
  fi
  break
done

prev="ok"
[ -f "$STATE_FILE" ] && prev=$(cat "$STATE_FILE" 2>/dev/null || echo ok)

send_webhook() {
  local title="$1" body="$2"
  [ -n "${ALERT_WEBHOOK_URL:-}" ] || return 0
  curl -fsS -m 10 -H "Title: $title" --data-binary "$body" "$ALERT_WEBHOOK_URL" >/dev/null 2>&1 || true
}

if [ "$ok" = 1 ]; then
  printf 'ok\n' > "$STATE_FILE"
  if [ -n "${HEALTHCHECKS_URL:-}" ]; then
    curl -fsS -m 10 --retry 2 "$HEALTHCHECKS_URL" >/dev/null 2>&1 || true
  fi
  if [ "$prev" != "ok" ]; then
    send_webhook "op7p RECOVERED" "All stack checks are green again on $(hostname) at $(date -Iseconds)."
  fi
  echo "watchdog: ok"
  exit 0
else
  printf 'fail\n' > "$STATE_FILE"
  if [ -n "${HEALTHCHECKS_URL:-}" ]; then
    curl -fsS -m 10 --retry 2 --data-raw "$msg" "${HEALTHCHECKS_URL%/}/fail" >/dev/null 2>&1 || true
  fi
  if [ "$prev" = "ok" ]; then
    send_webhook "op7p ALERT: stack check failed" "$msg"
  fi
  printf 'watchdog: FAIL\n%s\n' "$msg" >&2
  exit 1
fi
