#!/bin/bash
# runner.sh <name> <label> <cmd...> - run one panel action under the lock, log output, record result.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export OP7P_IN_RUNNER=1
D="${PANEL_STATE_DIR:-/var/lib/op7p/panel}"; name=$1; label=$2; shift 2
mkdir -p "$D"
exec 9>>"$D/action.lock"
flock -n 9 || exit 75
w() {
  local f="$1"; shift
  python3 -c 'import json,sys; print(json.dumps(dict(zip(["name","label","status","started","ended","code"],sys.argv[1:]))))' "$@" >"$D/$f.tmp" && mv "$D/$f.tmp" "$D/$f"
}
is_upd=0
case "$name" in daily-update|update-stack|update-cloudflared) is_upd=1 ;; esac
t0=$(date -Iseconds)
w last-action.json "$name" "$label" running "$t0" "" ""
[ "$is_upd" = 1 ] && w last-update.json "$name" "$label" running "$t0" "" ""
{ echo "### $label  ($t0)"; } >"$D/action.log"
"$@" </dev/null >>"$D/action.log" 2>&1 9>&-
rc=$?
t1=$(date -Iseconds)
echo "### finished: exit $rc  ($t1)" >>"$D/action.log"
[ $rc = 0 ] && s=ok || s=failed
w last-action.json "$name" "$label" "$s" "$t0" "$t1" "$rc"
if [ "$is_upd" = 1 ]; then
  w last-update.json "$name" "$label" "$s" "$t0" "$t1" "$rc"
  printf '%s\t%s\t%s\t%s\n' "$t1" "$label" "$s" "$rc" >>"$D/update-history.log"
  tail -n 30 "$D/update-history.log" >"$D/update-history.log.tmp" && mv "$D/update-history.log.tmp" "$D/update-history.log"
fi
exit "$rc"
