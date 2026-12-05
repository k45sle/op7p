#!/usr/bin/env bash
# tools/stack/install.sh: idempotent installer for chroot | twin | phone.
#
# Usage:
#   install.sh [--target chroot|twin|phone] [--with-ma] [--without-ma]
#
# Defaults:
#   --target auto-detects: systemd container -> twin,
#     /proc/device-tree/compatible containing oneplus,guacamole -> phone,
#     else chroot.
#   Music Assistant quadlet: OFF by default (opt-in via --with-ma).
#     Skipped by default on the M6 system_a 3.39 GiB trial;
#     ready for M7 userdata btrfs. When --with-ma is passed,
#     require >= 4096 MiB free on /var/lib/containers.
# Quadlets/units are copied from $HERE/quadlets and $HERE/units.
set -euo pipefail

log() { printf 'install: %s\n' "$*"; }
die() { printf 'install: ERROR: %s\n' "$*" >&2; exit 1; }

TARGET=""
WITH_MA="auto"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --target)
      [ "$#" -ge 2 ] || die "usage: install.sh [--target chroot|twin|phone] [--with-ma] [--without-ma]"
      TARGET="$2"; shift 2 ;;
    --target=*)
      TARGET="${1#--target=}"; shift ;;
    --with-ma)
      WITH_MA="yes"; shift ;;
    --without-ma|--no-ma)
      WITH_MA="no"; shift ;;
    --ma-tmpfs)
      die "--ma-tmpfs was removed (broken /run/podman-ma tmpfs hack); use --with-ma on M7 userdata btrfs instead" ;;
    -h|--help|help)
      sed -n '2,16p' "$0"; exit 0 ;;
    *)
      die "unknown arg '$1' (usage: install.sh [--target chroot|twin|phone] [--with-ma] [--without-ma])" ;;
  esac
done

case "$TARGET" in
  ""|chroot|twin|phone) ;;
  *) die "--target must be chroot|twin|phone (got '$TARGET')" ;;
esac

# Auto-detect when --target omitted.
if [ -z "$TARGET" ]; then
  if systemd-detect-virt -c >/dev/null 2>&1; then
    TARGET="twin"
  elif [ -f /proc/device-tree/compatible ] && tr '\0' '\n' < /proc/device-tree/compatible 2>/dev/null | grep -q 'oneplus,guacamole'; then
    TARGET="phone"
  elif grep -q 'oneplus,guacamole' /proc/device-tree/compatible 2>/dev/null; then
    TARGET="phone"
  else
    TARGET="chroot"
  fi
  log "auto-detected target=$TARGET"
fi

if [ "$TARGET" = "twin" ]; then
  if [ -e /etc/cloudflared/token ] || [ -e /root/.cloudflared-token ]; then
    die "refusing: cloudflared token present in twin (/etc/cloudflared/token or /root/.cloudflared-token exists)"
  fi
fi

# Music Assistant: opt-in via --with-ma only (off by default everywhere).
# Skipped by default on the M6 system_a 3.39 GiB trial; ready for M7 userdata btrfs.
case "$WITH_MA" in
  yes) WANT_MA=1 ;;
  no|auto) WANT_MA=0 ;;
esac

HERE=$(cd "$(dirname "$0")" && pwd)

[ "$(id -u)" = "0" ] || die "run as root"
log "target=$TARGET with_ma=$WANT_MA"

if [ "$TARGET" = "chroot" ]; then
  printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
  chmod +x /usr/sbin/policy-rc.d
  trap 'rm -f /usr/sbin/policy-rc.d' EXIT
  log "chroot: policy-rc.d installed (daemons disabled)"
fi

# --- prerequisites -----------------------------------------------------------
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg lsb-release apt-transport-https

# --- vendor apt repos (idempotent; keyrings in /usr/share/keyrings) -----------
mkdir -p /usr/share/keyrings /etc/apt/sources.list.d

# 1. PGDG (postgresql-18): ASCII-armored key -> dearmor to .gpg
curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
  | gpg --batch --yes --dearmor -o /usr/share/keyrings/postgresql.gpg
chmod 644 /usr/share/keyrings/postgresql.gpg
printf 'Types: deb\nURIs: https://apt.postgresql.org/pub/repos/apt\nSuites: trixie-pgdg\nComponents: main\nSigned-By: /usr/share/keyrings/postgresql.gpg\n' \
  > /etc/apt/sources.list.d/pgdg.sources
rm -f /etc/apt/sources.list.d/pgdg.list /etc/apt/sources.list.d/postgresql.list

# 2. Cloudflare (cloudflared): binary keyring as shipped
curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
  -o /usr/share/keyrings/cloudflare-main.gpg
chmod 644 /usr/share/keyrings/cloudflare-main.gpg
printf 'Types: deb\nURIs: https://pkg.cloudflare.com/cloudflared\nSuites: any\nComponents: main\nSigned-By: /usr/share/keyrings/cloudflare-main.gpg\n' \
  > /etc/apt/sources.list.d/cloudflared.sources
rm -f /etc/apt/sources.list.d/cloudflared.list

# 3. Tailscale: noarmor keyring as shipped
curl -fsSL https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg \
  -o /usr/share/keyrings/tailscale-archive-keyring.gpg
chmod 644 /usr/share/keyrings/tailscale-archive-keyring.gpg
printf 'Types: deb\nURIs: https://pkgs.tailscale.com/stable/debian\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/tailscale-archive-keyring.gpg\n' \
  > /etc/apt/sources.list.d/tailscale.sources
rm -f /etc/apt/sources.list.d/tailscale.list

# --- host packages ------------------------------------------------------------
# Debian 13: `passt` ships /usr/bin/pasta; the transitional `pasta` package
# does not exist, so install `passt` there.
NET_PASTA="pasta"
if apt-cache show passt >/dev/null 2>&1; then
  NET_PASTA="passt"
fi
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  postgresql-18 redis-server nginx podman slirp4netns "$NET_PASTA" uidmap \
  cockpit cockpit-podman restic rsync cloudflared tailscale sqlite3 jq python3 btrfs-progs \
  unattended-upgrades

# --- PostgreSQL 18: localhost only --------------------------------------------
mkdir -p /etc/postgresql/18/main/conf.d
printf "listen_addresses = '127.0.0.1'\nshared_buffers = 128MB\nmax_connections = 100\n" \
  > /etc/postgresql/18/main/conf.d/10-op7p.conf
chmod 644 /etc/postgresql/18/main/conf.d/10-op7p.conf

# --- Redis: bind 127.0.0.1, protected-mode yes, cache-only -------------------------
set_redis_conf() {
  local key="$1" val="$2" f=/etc/redis/redis.conf
  if grep -qE "^[[:space:]]*$key([[:space:]]|$)" "$f"; then
    sed -i -E "s|^[[:space:]]*$key([[:space:]].*)?$|$key $val|" "$f"
  else
    printf '%s %s\n' "$key" "$val" >> "$f"
  fi
}
if [ -f /etc/redis/redis.conf ]; then
  if grep -qE '^[[:space:]]*bind[[:space:]]' /etc/redis/redis.conf; then
    sed -i -E 's/^[[:space:]]*bind[[:space:]].*/bind 127.0.0.1/' /etc/redis/redis.conf
  else
    printf 'bind 127.0.0.1\n' >> /etc/redis/redis.conf
  fi
  if grep -qE '^[[:space:]]*protected-mode[[:space:]]' /etc/redis/redis.conf; then
    sed -i -E 's/^[[:space:]]*protected-mode[[:space:]].*/protected-mode yes/' /etc/redis/redis.conf
  else
    printf 'protected-mode yes\n' >> /etc/redis/redis.conf
  fi
  set_redis_conf maxmemory 256mb
  set_redis_conf maxmemory-policy allkeys-lru
  set_redis_conf appendonly no
  set_redis_conf save '""'
else
  log "WARNING: /etc/redis/redis.conf missing after install; skipping redis bind"
fi

# --- Nginx: no default site on port 80 -----------------------------------------
rm -f /etc/nginx/sites-enabled/default

# --- data/config dirs ----------------------------------------------------------
mkdir -p /etc/op7p
chmod 700 /etc/op7p
for ef in /etc/op7p/env.aiostreams /etc/op7p/env.aiometadata; do
  [ -f "$ef" ] || { : > "$ef"; chmod 600 "$ef"; }
done
mkdir -p /var/lib/op7p/aiostreams /var/lib/op7p/aiometadata \
  /var/lib/op7p/crosswatch /var/lib/op7p/music-assistant
mkdir -p /etc/containers/systemd

# --- quadlets -------------------------------------------------------------------
install_quadlet() {
  local name="$1"
  local src="$HERE/quadlets/$name.container"
  if [ -f "$src" ]; then
    cp -f "$src" "/etc/containers/systemd/$name.container"
    chmod 644 "/etc/containers/systemd/$name.container"
    log "quadlet installed: $name.container"
  else
    log "WARNING: quadlet source missing, skipping: $src"
  fi
}

install_quadlet aiostreams
install_quadlet aiometadata
install_quadlet crosswatch
if [ "$WANT_MA" = "1" ]; then
  mkdir -p /var/lib/containers
  MA_FREE_MB=$(df -Pm /var/lib/containers | awk 'NR==2 {print $4}')
  if [ -z "${MA_FREE_MB:-}" ] || [ "$MA_FREE_MB" -lt 4096 ]; then
    die "--with-ma needs >= 4096 MiB free on /var/lib/containers (got ${MA_FREE_MB:-unknown} MiB)"
  fi
  install_quadlet music-assistant
else
  rm -f /etc/containers/systemd/music-assistant.container
fi

# Extra units shipped alongside quadlets (optional, idempotent).
if [ -d "$HERE/units" ]; then
  for u in "$HERE"/units/*.service "$HERE"/units/*.timer; do
    [ -e "$u" ] || continue
    bn=$(basename "$u")
    if [ "$TARGET" = "twin" ] && { [ "$bn" = "cloudflared.service" ] || [ "$bn" = "tailscale-serve.service" ] || [ "$bn" = "op7p-daily-update.timer" ] || [ "$bn" = "op7p-backup.timer" ] || [ "$bn" = "op7p-watchdog.timer" ]; }; then
      log "twin: skipping phone-only unit $bn"
      continue
    fi
    cp -f "$u" "/etc/systemd/system/$bn"
    chmod 644 "/etc/systemd/system/$bn"
    log "unit installed: $bn"
  done
fi

# --- op7p CLI + Panel -----------------------------------------------------------
REPO_ROOT=$(cd "$HERE/../.." && pwd)
if [ -f "$HERE/op7p" ]; then
  install -Dm755 "$HERE/op7p" /usr/local/bin/op7p
  log "installed /usr/local/bin/op7p"
fi
if [ -d "$HERE/panel" ]; then
  mkdir -p /opt/op7p/panel/static /var/lib/op7p/panel
  install -Dm755 "$HERE/panel/server.py" /opt/op7p/panel/server.py
  install -Dm755 "$HERE/panel/runner.sh" /opt/op7p/panel/runner.sh
  if [ -d "$REPO_ROOT/panel/panel/static" ]; then
    cp -a "$REPO_ROOT/panel/panel/static/." /opt/op7p/panel/static/
    rm -rf /opt/op7p/panel/static/.handoffs
  fi
  log "installed Panel to /opt/op7p/panel"
fi

# --- cache caps (prevent unbounded app cache growth) ---------------------------
printf '%s\n' \
  '# op7p: cap app cache growth (tmpfiles age-based cleanup)' \
  '# note: app data caches like metacache.sqlite live under /var/lib/op7p (not cleaned here)' \
  'd /var/cache/op7p 0755 root root 30d' \
  > /etc/tmpfiles.d/op7p-caches.conf
chmod 644 /etc/tmpfiles.d/op7p-caches.conf
log "installed /etc/tmpfiles.d/op7p-caches.conf"

# --- battery hold + M8 auto-updates (snapshot + unattended-upgrades) ---
if [ -f "$HERE/units/op7p-battery-hold.sh" ]; then
  install -Dm755 "$HERE/units/op7p-battery-hold.sh" /usr/local/sbin/op7p-battery-hold
  log "installed /usr/local/sbin/op7p-battery-hold"
fi
if [ -f "$HERE/units/op7p-snapshot.sh" ]; then
  install -Dm755 "$HERE/units/op7p-snapshot.sh" /usr/local/sbin/op7p-snapshot
  log "installed /usr/local/sbin/op7p-snapshot"
fi
if [ -f "$HERE/units/51op7p-unattended-upgrades" ]; then
  install -Dm644 "$HERE/units/51op7p-unattended-upgrades" /etc/apt/apt.conf.d/51op7p-unattended-upgrades
  log "installed /etc/apt/apt.conf.d/51op7p-unattended-upgrades"
fi
if [ -f "$HERE/units/op7p-watchdog.sh" ]; then
  install -Dm755 "$HERE/units/op7p-watchdog.sh" /usr/local/sbin/op7p-watchdog
  log "installed /usr/local/sbin/op7p-watchdog"
fi

# --- per-target systemd wiring ---------------------------------------------------
if [ "$TARGET" = "twin" ]; then
  # No real tunnel/exit-node in the twin: never run these here.
  for _u in cloudflared.service tailscale-serve.service; do
    _p="/etc/systemd/system/$_u"
    if [ -L "$_p" ] && [ "$(readlink "$_p")" = "/dev/null" ]; then
      log "twin: $_u already masked, keeping mask"
    else
      rm -f "$_p"
    fi
  done
  systemctl mask --now cloudflared tailscaled
fi

if [ "$TARGET" = "chroot" ]; then
  # Image/chroot build: enable only, do not start (no live systemd).
  systemctl enable postgresql redis-server nginx cockpit.socket op7p-panel.service op7p-battery-hold.service cloudflared.service tailscale-serve.service op7p-daily-update.timer op7p-backup.timer op7p-watchdog.timer >/dev/null
fi

if [ "$TARGET" = "twin" ] || [ "$TARGET" = "phone" ]; then
  systemctl daemon-reload
  systemctl enable --now postgresql@18-main redis-server nginx cockpit.socket op7p-panel.service op7p-battery-hold.service
  systemctl restart redis-server
  if [ "$TARGET" = "phone" ]; then
    systemctl enable cloudflared.service tailscale-serve.service >/dev/null
    systemctl enable --now op7p-daily-update.timer op7p-backup.timer op7p-watchdog.timer >/dev/null
  fi
fi

# Keep /var/cache/apt from wasting space on every target (incl. system_a).
apt-get clean

log "done target=$TARGET with_ma=$WANT_MA"
