#!/usr/bin/env bash
# tools/stack/restore-seed.sh: restore a seed tar (see tools/phone/snapshot-stack.sh).
#
# Usage: restore-seed.sh [--mode twin|phone] [--force] <seed.tar>
set -euo pipefail

log() { printf 'restore-seed: %s\n' "$*"; }
die() { printf 'restore-seed: ERROR: %s\n' "$*" >&2; exit 1; }

MODE=""
# Tailnet address the Android-era nginx sites listened on. This tree ships an RFC 6598
# placeholder; set OP7P_TAILNET_IP to your own tailnet IP (or 127.0.0.1) before restoring
# a seed that was captured from a live phone.
TAILNET_IP="${OP7P_TAILNET_IP:-100.64.0.1}"
TAILNET_IP_RE="$(printf '%s' "$TAILNET_IP" | sed 's/[.[\*^$]/\\&/g')"
FORCE=0
FORCE_TS=0
REVERSE=0
SEED=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode)
      [ "$#" -ge 2 ] || die "usage: restore-seed.sh [--mode twin|phone] [--force] [--force-ts] [--reverse] <seed.tar>"
      MODE="$2"; shift 2 ;;
    --mode=*)
      MODE="${1#--mode=}"; shift ;;
    --force)
      FORCE=1; FORCE_TS=1; shift ;;
    --force-ts)
      FORCE_TS=1; shift ;;
    --reverse)
      REVERSE=1; shift ;;
    -h|--help|help)
      echo "Usage: restore-seed.sh [--mode twin|phone] [--force] [--force-ts] [--reverse] <seed.tar>"; echo "  --reverse: dump live Postgres/app-data/nginx into /var/lib/op7p/syncback/op7p-syncback-<ts>.tar.zst(.gz); no seed needed"; exit 0 ;;
    --*)
      die "unknown arg '$1' (usage: restore-seed.sh [--mode twin|phone] [--force] [--force-ts] [--reverse] <seed.tar>)" ;;
    *)
      if [ -n "$SEED" ]; then
        die "usage: restore-seed.sh [--mode twin|phone] [--force] [--force-ts] [--reverse] <seed.tar>"
      fi
      SEED="$1"; shift ;;
  esac
done

case "$MODE" in
  ""|twin|phone) ;;
  *) die "--mode must be twin|phone (got '$MODE')" ;;
esac

[ "$(id -u)" = "0" ] || die "run as root"

# 2b. Reverse sync-back mode: dump live state for return to Android slot b.
# No seed required; exits after writing the tarball.
if [ "$REVERSE" = "1" ]; then
  umask 077
  TS=$(date -u +%Y%m%dT%H%M%SZ)
  mkdir -p -m 0700 /var/lib/op7p/syncback
  RSYNC_STAGE=$(mktemp -d)
  log "reverse sync-back: staging in $RSYNC_STAGE (ts=$TS)"
  mkdir -p "$RSYNC_STAGE/seed/db" "$RSYNC_STAGE/seed/chroot/etc/nginx" "$RSYNC_STAGE/seed/chroot/root/stack" "$RSYNC_STAGE/seed/chroot/srv"
  su - postgres -s /bin/sh -c "pg_dumpall --globals-only" > "$RSYNC_STAGE/seed/db/pg-globals.sql"
  su - postgres -s /bin/sh -c "pg_dump -Fc aiometadata" > "$RSYNC_STAGE/seed/db/aiometadata.pgdump"
  log "reverse sync-back: postgres dumped"
  python3 - "$RSYNC_STAGE/seed/db" <<'PY'
import os, sqlite3, sys
out = sys.argv[1]
pairs = [("/var/lib/op7p/aiostreams/db.sqlite", "aiostreams-db.sqlite"),
         ("/var/lib/op7p/aiometadata/db.sqlite", "aiometadata-db.sqlite"),
         ("/var/lib/op7p/aiometadata/metacache.sqlite", "aiometadata-metacache.sqlite")]
for src, name in pairs:
    try:
        s = sqlite3.connect(f"file:{src}?mode=ro", uri=True, timeout=30)
        d = sqlite3.connect(os.path.join(out, name))
        s.backup(d)
        s.close(); d.close()
        print(f"restore-seed: reverse sync-back: {name} from {src}")
    except Exception as e:
        print(f"restore-seed: reverse sync-back: skip {src}: {e}")
PY
  for d in instance-id engine id-mappings scene-mappings seadex; do
    if [ -e "/var/lib/op7p/aiostreams/$d" ]; then
      mkdir -p "$RSYNC_STAGE/seed/chroot/root/stack/aiostreams/data"
      cp -a "/var/lib/op7p/aiostreams/$d" "$RSYNC_STAGE/seed/chroot/root/stack/aiostreams/data/"
    fi
  done
  if [ -d /var/lib/op7p/crosswatch ]; then
    mkdir -p "$RSYNC_STAGE/seed/chroot/root/stack/crosswatch-config"
    cp -a /var/lib/op7p/crosswatch "$RSYNC_STAGE/seed/chroot/root/stack/crosswatch-config/config"
  fi
  for f in /etc/op7p/env.aiostreams /etc/op7p/env.aiometadata; do
    [ -f "$f" ] && cp -a "$f" "$RSYNC_STAGE/seed/chroot/root/stack/"
  done
  for n in sites-enabled conf.d snippets nginx.conf; do
    [ -e "/etc/nginx/$n" ] && cp -a "/etc/nginx/$n" "$RSYNC_STAGE/seed/chroot/etc/nginx/"
  done
  # Do NOT ship twin 127.0.0.1 rewrites back over Android's tailnet listeners.
  NGINX_ORIG_DIR="/var/lib/op7p/.nginx-android-orig"
  if [ -f "$NGINX_ORIG_DIR/REWRITTEN" ]; then
    log "reverse sync-back: restoring untouched Android nginx originals from $NGINX_ORIG_DIR (NOT shipping listen 127.0.0.1 rewrites)"
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      if [ -f "$NGINX_ORIG_DIR/$rel" ]; then
        mkdir -p "$RSYNC_STAGE/seed/chroot/etc/nginx/$(dirname "$rel")"
        cp -a "$NGINX_ORIG_DIR/$rel" "$RSYNC_STAGE/seed/chroot/etc/nginx/$rel"
        log "reverse sync-back: restored Android original nginx $rel"
      fi
    done < "$NGINX_ORIG_DIR/REWRITTEN"
  elif [ -d "$NGINX_ORIG_DIR" ]; then
    log "reverse sync-back: restoring untouched Android nginx originals from $NGINX_ORIG_DIR (NOT shipping listen 127.0.0.1 rewrites)"
    for sub in sites-enabled conf.d snippets; do
      if [ -d "$NGINX_ORIG_DIR/$sub" ] && ls "$NGINX_ORIG_DIR/$sub/"* >/dev/null 2>&1; then
        mkdir -p "$RSYNC_STAGE/seed/chroot/etc/nginx/$sub"
        cp -a "$NGINX_ORIG_DIR/$sub/." "$RSYNC_STAGE/seed/chroot/etc/nginx/$sub/"
        log "reverse sync-back: restored Android original nginx $sub/ from $NGINX_ORIG_DIR"
      fi
    done
  elif grep -rq "listen 127\\.0\\.0\\.1:" "$RSYNC_STAGE/seed/chroot/etc/nginx" 2>/dev/null; then
    log "WARNING: reverse sync-back: staged nginx configs contain listen 127.0.0.1 (twin rewrite); removing them so Android tailnet listeners are preserved"
    grep -rl "listen 127\\.0\\.0\\.1:" "$RSYNC_STAGE/seed/chroot/etc/nginx" 2>/dev/null | while IFS= read -r f; do
      rm -f "$f"
      log "reverse sync-back: skipped rewritten nginx file $f"
    done
  fi
  [ -d /srv/www ] && cp -a /srv/www "$RSYNC_STAGE/seed/chroot/srv/www" || true
  date -u +"syncback %FT%TZ host=$(hostname)" > "$RSYNC_STAGE/seed/MANIFEST.txt" 2>/dev/null || true
  if command -v zstd >/dev/null 2>&1; then
    OUT="/var/lib/op7p/syncback/op7p-syncback-${TS}.tar.zst"
    tar -C "$RSYNC_STAGE" -cf - seed | zstd -T0 -o "$OUT"
  else
    OUT="/var/lib/op7p/syncback/op7p-syncback-${TS}.tar.gz"
    tar -C "$RSYNC_STAGE" -czf "$OUT" seed
  fi
  chmod 600 "$OUT"
  rm -rf "$RSYNC_STAGE"
  log "reverse sync-back wrote $OUT (0600)"
  exit 0
fi

[ -n "$SEED" ] || die "usage: restore-seed.sh [--mode twin|phone] [--force] [--force-ts] [--reverse] <seed.tar>"
[ -f "$SEED" ] || die "seed tar not found: $SEED"

# 1. Auto-detect mode when --mode is omitted.
if [ -z "$MODE" ]; then
  if systemd-detect-virt -c >/dev/null 2>&1; then
    MODE="twin"
  elif [ -f /proc/device-tree/compatible ] && grep -qa "oneplus,guacamole" /proc/device-tree/compatible 2>/dev/null; then
    MODE="phone"
  else
    die "cannot auto-detect mode on this host; pass explicit --mode twin or --mode phone"
  fi
  log "auto-detected mode=$MODE"
fi
log "mode=$MODE seed=$SEED force=$FORCE"

# 2. Hard twin safety lockout.
if [ "$MODE" = "twin" ]; then
  if [ -e /etc/cloudflared/token ] || [ -e /root/.cloudflared-token ]; then
    die "refusing: cloudflared token present in twin (/etc/cloudflared/token or /root/.cloudflared-token exists)"
  fi
  systemctl mask --now cloudflared 2>/dev/null || true
fi

# 3. Extract seed.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xf "$SEED" -C "$TMP"
[ -d "$TMP/seed/db" ] || die "bad seed: $TMP/seed/db missing (expected seed/db in $SEED)"
[ -d "$TMP/seed/chroot" ] || die "bad seed: $TMP/seed/chroot missing (expected seed/chroot in $SEED)"
log "extracted seed to $TMP"

# 4. Ensure dirs.
mkdir -p /etc/op7p
chmod 700 /etc/op7p
mkdir -p /var/lib/op7p/aiostreams /var/lib/op7p/aiometadata /var/lib/op7p/crosswatch

# Stop app services BEFORE touching PostgreSQL or SQLite.
systemctl stop aiostreams.service 2>/dev/null || true
systemctl stop aiometadata.service 2>/dev/null || true
systemctl stop crosswatch.service 2>/dev/null || true
log "stopped app services (aiostreams, aiometadata, crosswatch)"

# 5. Restore PostgreSQL 18.
systemctl is-active --quiet 'postgresql@18-main' \
  || die "postgresql@18-main must be running (systemctl start postgresql@18-main)"
[ -f "$TMP/seed/db/pg-globals.sql" ] || die "bad seed: seed/db/pg-globals.sql missing"
[ -f "$TMP/seed/db/aiometadata.pgdump" ] || die "bad seed: seed/db/aiometadata.pgdump missing"
su - postgres -c "psql -v ON_ERROR_STOP=0" < "$TMP/seed/db/pg-globals.sql" \
  || log "WARNING: pg-globals restore returned non-zero (existing roles are OK)"
su - postgres -c "psql -v ON_ERROR_STOP=1 -c \"DROP DATABASE IF EXISTS aiometadata WITH (FORCE)\""
su - postgres -c "psql -v ON_ERROR_STOP=1 -c \"CREATE DATABASE aiometadata ENCODING='UTF8' LC_COLLATE='C.UTF-8' LC_CTYPE='C.UTF-8' TEMPLATE=template0\""
su - postgres -c "psql -v ON_ERROR_STOP=0 -d aiometadata -c \"ALTER DATABASE aiometadata OWNER TO aiometadata; ALTER SCHEMA public OWNER TO aiometadata; GRANT ALL ON SCHEMA public TO aiometadata;\""
su - postgres -c "pg_restore -d aiometadata" < "$TMP/seed/db/aiometadata.pgdump"
log "postgres aiometadata restored"

# 6. Restore SQLite DBs & app data.
# Remove stale WAL/SHM sidecars before copying (never replay seed WAL over fresh DBs).
rm -f /var/lib/op7p/aiostreams/*.sqlite-wal /var/lib/op7p/aiostreams/*.sqlite-shm 2>/dev/null || true
rm -f /var/lib/op7p/aiometadata/*.sqlite-wal /var/lib/op7p/aiometadata/*.sqlite-shm 2>/dev/null || true
[ -f "$TMP/seed/db/aiostreams-db.sqlite" ] || die "bad seed: seed/db/aiostreams-db.sqlite missing"
cp -f "$TMP/seed/db/aiostreams-db.sqlite" /var/lib/op7p/aiostreams/db.sqlite
for d in instance-id engine id-mappings scene-mappings seadex; do
  src="$TMP/seed/chroot/root/stack/aiostreams/data/$d"
  if [ -e "$src" ]; then
    cp -a "$src" /var/lib/op7p/aiostreams/
    log "restored aiostreams data/$d"
  fi
done
[ -f "$TMP/seed/db/aiometadata-db.sqlite" ] || die "bad seed: seed/db/aiometadata-db.sqlite missing"
cp -f "$TMP/seed/db/aiometadata-db.sqlite" /var/lib/op7p/aiometadata/db.sqlite
if [ -f "$TMP/seed/db/aiometadata-metacache.sqlite" ]; then
  cp -f "$TMP/seed/db/aiometadata-metacache.sqlite" /var/lib/op7p/aiometadata/metacache.sqlite
fi
if [ -d "$TMP/seed/chroot/root/stack/crosswatch-config/config" ]; then
  cp -a "$TMP/seed/chroot/root/stack/crosswatch-config/config/." /var/lib/op7p/crosswatch/
  log "restored crosswatch config"
fi
if [ "$MODE" = "twin" ] && [ -f /var/lib/op7p/crosswatch/config.json ]; then
  python3 - <<'PY'
import json
p = "/var/lib/op7p/crosswatch/config.json"
try:
    with open(p) as f:
        cfg = json.load(f)
except Exception as e:
    print(f"restore-seed: WARNING: cannot parse crosswatch config.json: {e}")
else:
    changed = False
    for section in ("scheduling", "sync"):
        v = cfg.get(section)
        if isinstance(v, dict) and "enabled" in v and v["enabled"] is not False:
            v["enabled"] = False
            changed = True
    if changed:
        with open(p, "w") as f:
            json.dump(cfg, f, indent=2)
            f.write("\n")
        print("restore-seed: disabled scheduled syncs in twin crosswatch config.json")
    else:
        print("restore-seed: twin crosswatch config.json needs no scheduling change")
PY
  log "twin mode: disabled scheduled Trakt/Plex syncs in crosswatch config"
fi
# Strip POSIX shell quotes around values (podman --env-file passes quotes literally).
clean_env_file() {
  python3 - "$1" <<'PY'
import sys
p = sys.argv[1]
out = []
with open(p) as f:
    for line in f:
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
            v = v[1:-1]
        out.append(f"{k}={v}\n")
with open(p, "w") as f:
    f.writelines(out)
PY
}
if [ -f "$TMP/seed/chroot/root/stack/env.aiostreams" ]; then
  cp -f "$TMP/seed/chroot/root/stack/env.aiostreams" /etc/op7p/env.aiostreams
  chmod 600 /etc/op7p/env.aiostreams
  clean_env_file /etc/op7p/env.aiostreams
  sed -i '/^DATABASE_URI=/d; /^NODE_OPTIONS=/d' /etc/op7p/env.aiostreams
fi
if [ -f "$TMP/seed/chroot/root/stack/env.aiometadata" ]; then
  cp -f "$TMP/seed/chroot/root/stack/env.aiometadata" /etc/op7p/env.aiometadata
  chmod 600 /etc/op7p/env.aiometadata
  clean_env_file /etc/op7p/env.aiometadata
fi

# 7. Restore Nginx + /srv/www.
rm -f /etc/nginx/sites-enabled/default
mkdir -p /etc/nginx/sites-enabled /etc/nginx/conf.d /etc/nginx/snippets
if [ -d "$TMP/seed/chroot/etc/nginx/sites-enabled" ]; then
  if ls "$TMP/seed/chroot/etc/nginx/sites-enabled/"*.conf >/dev/null 2>&1; then
    cp -f "$TMP/seed/chroot/etc/nginx/sites-enabled/"*.conf /etc/nginx/sites-enabled/
    chmod 644 /etc/nginx/sites-enabled/*.conf
    log "restored nginx sites"
  else
    log "WARNING: no *.conf in seed etc/nginx/sites-enabled; skipping"
  fi
fi
if [ -d "$TMP/seed/chroot/etc/nginx/conf.d" ]; then
  cp -a "$TMP/seed/chroot/etc/nginx/conf.d/." /etc/nginx/conf.d/
  log "restored nginx conf.d"
fi
if [ -d "$TMP/seed/chroot/etc/nginx/snippets" ]; then
  cp -a "$TMP/seed/chroot/etc/nginx/snippets/." /etc/nginx/snippets/
  log "restored nginx snippets"
fi
if grep -rq "$TAILNET_IP" /etc/nginx/sites-enabled /etc/nginx/conf.d /etc/nginx/snippets 2>/dev/null; then
  if ip -4 addr show 2>/dev/null | grep -qw "$TAILNET_IP"; then
    log "$TAILNET_IP is assigned locally; keeping nginx listen directives untouched"
  else
  log "WARNING: $TAILNET_IP is not assigned locally (mode=$MODE); rewriting listen $TAILNET_IP: -> listen 127.0.0.1:"
  NGINX_ORIG_DIR="/var/lib/op7p/.nginx-android-orig"
  rm -rf "$NGINX_ORIG_DIR"
  mkdir -p -m 0700 "$NGINX_ORIG_DIR/sites-enabled" "$NGINX_ORIG_DIR/conf.d" "$NGINX_ORIG_DIR/snippets"
  : > "$NGINX_ORIG_DIR/REWRITTEN"
  for f in /etc/nginx/sites-enabled/*.conf; do
    [ -f "$f" ] || continue
    if grep -q "listen ${TAILNET_IP_RE}:" "$f" 2>/dev/null; then
      cp -a "$f" "$NGINX_ORIG_DIR/sites-enabled/$(basename "$f")"
      echo "sites-enabled/$(basename "$f")" >> "$NGINX_ORIG_DIR/REWRITTEN"
    fi
    sed -i "s/listen ${TAILNET_IP_RE}:/listen 127.0.0.1:/g" "$f" || true
  done
  for d in conf.d snippets; do
    for f in "/etc/nginx/$d"/*; do
      [ -f "$f" ] || continue
      if grep -q "listen ${TAILNET_IP_RE}:" "$f" 2>/dev/null; then
        cp -a "$f" "$NGINX_ORIG_DIR/$d/$(basename "$f")"
        echo "$d/$(basename "$f")" >> "$NGINX_ORIG_DIR/REWRITTEN"
      fi
      sed -i "s/listen ${TAILNET_IP_RE}:/listen 127.0.0.1:/g" "$f" || true
    done
  done
  log "saved untouched Android nginx originals in $NGINX_ORIG_DIR (marker $NGINX_ORIG_DIR/REWRITTEN) so reverse sync-back does not ship 127.0.0.1 rewrites"
  if grep -rq "$TAILNET_IP" /etc/nginx/sites-enabled /etc/nginx/conf.d /etc/nginx/snippets 2>/dev/null; then
    log "WARNING: $TAILNET_IP still present in nginx configs (non-listen use); review manually"
  fi
  fi
fi
if [ -e "$TMP/seed/chroot/srv/www" ]; then
  mkdir -p /srv/www
  cp -a "$TMP/seed/chroot/srv/www/." /srv/www/
  chmod -R a+rX /srv/www
  log "restored /srv/www"
fi
if command -v nginx >/dev/null 2>&1; then
  nginx -t
else
  log "WARNING: nginx not installed; skipping nginx -t"
fi
if systemctl reload nginx 2>/dev/null; then
  log "nginx reloaded"
else
  systemctl restart nginx
  log "nginx restarted"
fi

# 8. Phone-only secrets (ONLY when mode == phone; never in twin).
if [ "$MODE" = "phone" ]; then
  if [ -e "$TMP/seed/chroot/root/.cloudflared-token" ]; then
    mkdir -p /etc/cloudflared
    install -m 0600 "$TMP/seed/chroot/root/.cloudflared-token" /etc/cloudflared/token
    log "installed /etc/cloudflared/token"
  else
    log "no .cloudflared-token in seed; skipping"
  fi
  if [ -e "$TMP/seed/chroot/root/.ts-panel" ]; then
    log "WARNING: sharing rop7p-panel state with Android slot b can rotate the Tailscale node key (/var/lib/tailscale/tailscaled.state)"
    if [ -e /var/lib/tailscale/tailscaled.state ] && [ "$FORCE_TS" != "1" ]; then
      log "NOT overwriting /var/lib/tailscale/tailscaled.state (pass --force-ts to replace)"
    else
      systemctl stop tailscaled.service 2>/dev/null || true
      if [ -f /var/lib/tailscale/tailscaled.state ]; then
        TSBAK="/var/lib/tailscale/tailscaled.state.bak-$(date +%Y%m%d-%H%M%S)"
        cp -a /var/lib/tailscale/tailscaled.state "$TSBAK"
        log "backed up existing tailscaled.state to $TSBAK"
      fi
      mkdir -p /var/lib/tailscale
      if [ -d "$TMP/seed/chroot/root/.ts-panel" ]; then
        cp -a "$TMP/seed/chroot/root/.ts-panel/." /var/lib/tailscale/
      else
        cp -a "$TMP/seed/chroot/root/.ts-panel" /var/lib/tailscale/
      fi
      systemctl start tailscaled.service 2>/dev/null || true
      log "restored tailscale state to /var/lib/tailscale/"
    fi
  else
    log "no .ts-panel in seed; skipping"
  fi
else
  log "twin mode: skipping phone-only secrets (.cloudflared-token, .ts-panel)"
fi

# 9. Reload systemd and restart app services (best-effort).
systemctl daemon-reload
for svc in aiostreams.service aiometadata.service crosswatch.service; do
  if systemctl restart "$svc" 2>/dev/null; then
    log "restarted $svc"
  else
    log "skip $svc (not installed or restart failed)"
  fi
done

log "done mode=$MODE"
