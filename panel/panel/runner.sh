#!/bin/bash
# runner.sh <name> <label> <cmd...> - run one panel action under the lock, log output, record result.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
D=/root/stack/panel; name=$1; label=$2; shift 2
exec 9>>$D/action.lock
flock -n 9 || exit 75
w() { python3 -c 'import json,sys; print(json.dumps(dict(zip(["name","label","status","started","ended","code"],sys.argv[1:]))))' "$@" >$D/last-action.json.tmp && mv $D/last-action.json.tmp $D/last-action.json; }
t0=$(date -Iseconds)
w "$name" "$label" running "$t0" "" ""
{ echo "### $label  ($t0)"; } >$D/action.log
"$@" </dev/null >>$D/action.log 2>&1 9>&-
rc=$?
t1=$(date -Iseconds)
echo "### finished: exit $rc  ($t1)" >>$D/action.log
[ $rc = 0 ] && s=ok || s=failed
w "$name" "$label" $s "$t0" "$t1" "$rc"
