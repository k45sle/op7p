#!/bin/bash
# ctl.sh - start/stop/restart/status for the phone stack (runs inside the Kali chroot).
# usage: ctl.sh <db|aiostreams|meta|cw|nginx|tunnel|panel|all> <start|stop|restart|status>
#        ctl.sh update-cloudflared
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ST=/root/stack
APPS="aiostreams meta cw"
ALL="db aiostreams meta cw nginx tunnel"   # panel is left out on purpose: restart-all must not kill it

pat() { case $1 in
  aiostreams) echo "packages/server/dist/server" ;;
  meta) echo "dist/server/server.js" ;;
  cw) echo "crosswatch --host" ;;
  tunnel) echo "cloudflared tunnel run" ;;
  panel) echo "stack/panel/server.py" ;;
esac; }
script() { case $1 in aiostreams) echo start-aiostreams.sh;; meta) echo start-meta.sh;; cw) echo start-cw.sh;; esac; }
logf() { case $1 in aiostreams) echo aio.log;; meta) echo meta.log;; cw) echo cw.log;; esac; }

# A process must not match its own pgrep; pgrep never matches itself, and our own cmdline holds only names.
is_running() { pgrep -f "$(pat "$1")" >/dev/null; }

tunnel_port() { grep -o 'metrics server on 127.0.0.1:[0-9]*' /root/.cloudflared.log 2>/dev/null | tail -1 | sed 's/.*://'; }

check() {  # prints "<svc> up|down <detail>"
  local s=$1 c
  case $s in
    db)
      local pg=down rd=down
      pg_isready -q -h 127.0.0.1 -p 5432 && pg=up
      [ "$(redis-cli -h 127.0.0.1 ping 2>/dev/null)" = PONG ] && rd=up
      [ $pg = up ] && [ $rd = up ] && echo "db up postgres+redis ok" || echo "db down postgres=$pg redis=$rd" ;;
    aiostreams) c=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:2370/api/v1/status)
      [ "$c" = 200 ] && echo "aiostreams up :2370 HTTP $c" || echo "aiostreams down :2370 HTTP $c" ;;
    meta) c=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:3232/health)
      [ "$c" = 200 ] && echo "meta up :3232/health $c" || echo "meta down :3232/health $c" ;;
    cw) c=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8787/healthz)
      [ "$c" = 200 ] && echo "cw up :8787/healthz $c" || echo "cw down :8787/healthz $c" ;;
    nginx) c=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8090/)
      pgrep -f "nginx: master" >/dev/null && [ "${c:-000}" != 000 ] && echo "nginx up :8090 HTTP $c" || echo "nginx down :8090 HTTP $c" ;;
    tunnel)
      if ! is_running tunnel; then echo "tunnel down not running"; return; fi
      local p r n; p=$(tunnel_port)
      r=$(curl -s -m 3 "http://127.0.0.1:${p:-20241}/ready")
      n=$(echo "$r" | grep -o '"readyConnections":[0-9]*' | cut -d: -f2)
      [ "${n:-0}" -gt 0 ] && echo "tunnel up ${n} edge connections" || echo "tunnel down process up, 0 edge connections" ;;
    panel) c=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8099/api/ping)
      [ "$c" = 200 ] && echo "panel up :8099" || echo "panel down :8099 HTTP $c" ;;
  esac
}

wait_up() {  # wait up to $2 seconds for a service to pass its check
  for i in $(seq 1 "${2:-60}"); do check "$1" | grep -q "^$1 up" && { check "$1"; return 0; }; sleep 1; done
  check "$1"; echo "$1: not healthy after ${2:-60}s" >&2; return 1
}

do_start() {
  local s=$1
  case $s in
    db) /bin/sh $ST/start-db.sh ;;
    aiostreams|meta|cw)
      is_running $s && { echo "$s already running"; return 0; }
      setsid nohup /bin/sh $ST/$(script $s) >$ST/$(logf $s) 2>&1 </dev/null &
      wait_up $s 120 ;;
    nginx) pgrep -f "nginx: master" >/dev/null || nginx; wait_up nginx 10 ;;
    tunnel) setsid /bin/bash /root/rop7p-tunnel-phone.sh start </dev/null 2>&1 | grep -v -i token; wait_up tunnel 30 ;;
    panel) is_running panel && { echo "panel already running"; return 0; }
      setsid nohup /usr/bin/python3 $ST/panel/server.py >>$ST/panel/panel.log 2>&1 </dev/null &
      wait_up panel 10 ;;
  esac
}

do_stop() {
  local s=$1
  case $s in
    db) redis-cli -h 127.0.0.1 shutdown 2>/dev/null
        su postgres -s /bin/sh -c "/usr/lib/postgresql/18/bin/pg_ctl stop -m fast -w -D /var/lib/postgresql/18/main" ;;
    aiostreams|meta|cw|panel)
      pkill -f "$(pat $s)"; for i in $(seq 1 15); do is_running $s || break; sleep 1; done
      is_running $s && pkill -9 -f "$(pat $s)"; echo "$s stopped" ;;
    nginx) nginx -s quit 2>/dev/null; for i in $(seq 1 10); do pgrep -f "nginx: master" >/dev/null || break; sleep 1; done
      pkill -f "nginx: master"; echo "nginx stopped" ;;
    tunnel) /bin/bash /root/rop7p-tunnel-phone.sh stop ;;
  esac
}

svc=$1; act=$2
case "$svc" in
  update-cloudflared)
    set -e
    echo "== cloudflared before: $(cloudflared --version)"
    apt-get update -o Dir::Etc::sourcelist=sources.list.d/cloudflared.list -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0
    DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade cloudflared
    echo "== cloudflared after: $(cloudflared --version)"
    set +e
    do_stop tunnel; do_start tunnel; exit $? ;;
  all)
    case $act in
      status) for s in $ALL panel; do check $s; done ;;
      stop) for s in tunnel nginx cw meta aiostreams db; do echo "== stop $s"; do_stop $s; done ;;
      start|restart)
        [ $act = restart ] && for s in tunnel nginx cw meta aiostreams db; do echo "== stop $s"; do_stop $s; done
        rc=0; for s in $ALL; do echo "== start $s"; do_start $s || rc=1; done; exit $rc ;;
    esac ;;
  db|aiostreams|meta|cw|nginx|tunnel|panel)
    case $act in
      status) check $svc ;;
      start) do_start $svc ;;
      stop) do_stop $svc ;;
      restart) do_stop $svc; sleep 1; do_start $svc ;;
      *) echo "bad action" >&2; exit 2 ;;
    esac ;;
  *) echo "usage: ctl.sh <db|aiostreams|meta|cw|nginx|tunnel|panel|all> <start|stop|restart|status> | update-cloudflared" >&2; exit 2 ;;
esac
