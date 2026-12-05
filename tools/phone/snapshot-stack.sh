# snapshot-stack.sh: runs as root in the phone's Kali chroot (via tools/p); writes one tar to stdout.
# Contents: consistent DB copies (pg_dump, SQLite backup API, both checked), secrets, configs, boot
# scripts, a manifest. Caches are left out (they rebuild). Progress and the tar's sha256 go to stderr.
main() {
  set -euo pipefail
  log() { echo "snap: $*" >&2; }
  # S and T stay global: the EXIT trap runs after main returns
  S=$(mktemp -d /root/.snap.XXXXXX); T="$S.tar"
  trap 'rm -rf "$S" "$T"' EXIT
  local R=$S/seed C=$S/seed/chroot A=$S/seed/android
  mkdir -p "$R/db" "$C" "$A"

  # Databases: online, consistent copies
  su postgres -s /bin/sh -c "pg_dump -Fc aiometadata" > "$R/db/aiometadata.pgdump"
  su postgres -s /bin/sh -c "pg_dumpall --globals-only" > "$R/db/pg-globals.sql"
  log "pg_restore --list: $(pg_restore --list "$R/db/aiometadata.pgdump" | grep -vc '^;') entries"
  python3 - "$R/db" <<'PY'
import os, sqlite3, sys
out = sys.argv[1]
for src, name in [("/root/stack/aiostreams/data/db.sqlite", "aiostreams-db.sqlite"),
                  ("/root/stack/aiometadata/addon/data/db.sqlite", "aiometadata-db.sqlite"),
                  ("/root/stack/aiometadata/addon/data/metacache.sqlite", "aiometadata-metacache.sqlite")]:
    s = sqlite3.connect(src, timeout=30); d = sqlite3.connect(os.path.join(out, name))
    s.backup(d); s.close()
    r = d.execute("pragma integrity_check").fetchone()[0]
    n = d.execute("select count(*) from sqlite_master where type='table'").fetchone()[0]; d.close()
    print(f"snap: {name} integrity_check={r} tables={n}", file=sys.stderr)
    if r != "ok": sys.exit(1)
PY

  # Files from the chroot; paths kept, caches and macOS ._ files dropped
  cd /
  local f files=()
  for f in root/stack/env.* root/stack/*.sh root/stack/*.py root/stack/panel \
           root/stack/aiostreams/data/{instance-id,engine,id-mappings,scene-mappings,seadex} \
           root/stack/crosswatch-config/config root/.cloudflared-token root/.ts-panel \
           root/.ssh/authorized_keys root/rop7p-tunnel-phone.sh \
           etc/nginx etc/redis etc/postgresql etc/ssh var/spool/cron srv/www; do
    [ -e "$f" ] && files+=("$f") || log "absent: /$f"
  done
  # the Postgres SysV-shm shim named in start-db.sh or postgresql.conf
  for f in $(grep -rohE '/[^ "'\'':]*shmshim[^ "'\'':]*' root/stack/start-db.sh etc/postgresql 2>/dev/null | sort -u); do
    f=${f#/}
    if [ -e "$f" ]; then files+=("$f"); fi
    if [ -e "${f%.so}.c" ]; then files+=("${f%.so}.c"); fi
  done
  # GNU tar exit 1 = a live file changed while read (CrossWatch state); only 2 is fatal
  { tar -cf - --warning=no-file-changed --exclude='._*' --exclude='*.lock' \
      --exclude='*-wal' --exclude='*-shm' --exclude='root/stack/crosswatch-config/config/cache' \
      --exclude='root/stack/crosswatch-config/config/.cw_cache' "${files[@]}" || [ $? -eq 1 ]; } | tar -C "$C" -xf -
  # Any SQLite file copied above may be torn (live WAL): replace it with a backup-API copy from the source
  python3 - "$C" <<'PY2'
import os, sqlite3, sys
root = sys.argv[1]
for dp, _, fs in os.walk(root):
    for f in fs:
        dst = os.path.join(dp, f)
        with open(dst, "rb") as h:
            if h.read(16) != b"SQLite format 3\x00":
                continue
        src = "/" + os.path.relpath(dst, root)
        os.remove(dst)
        s = sqlite3.connect(src, timeout=30); d = sqlite3.connect(dst)
        s.backup(d); s.close()
        r = d.execute("pragma integrity_check").fetchone()[0]; d.close()
        print(f"snap: {src} integrity_check={r} bytes={os.path.getsize(dst)}", file=sys.stderr)
        if r != "ok": sys.exit(1)
PY2
  # Android side: Magisk boot scripts and the moved .bak copies
  tar -C /proc/1/root -cf - data/adb/service.d data/adb/stack-backups | tar -C "$A" -xf -

  # Manifest: versions and where things came from
  {
    echo "snapshot $(date -u +%FT%TZ) host=$(hostname)"
    echo "kernel $(uname -r)"
    for a in "node --version" "python3 --version" "redis-server --version" "nginx -v" \
             "cloudflared --version" "/usr/lib/postgresql/18/bin/postgres --version"; do
      echo "$a: $($a 2>&1 | head -1)"
    done
    for d in aiostreams aiometadata crosswatch; do
      echo "$d: version=$(grep -m1 '"version"' /root/stack/$d/package.json 2>/dev/null | tr -dc '0-9.') git=$(git -C /root/stack/$d rev-parse --short HEAD 2>/dev/null || echo none)"
    done
    chroot /proc/1/root /system/bin/getprop | grep -E 'ro\.(lineage\.version|boot\.slot_suffix|build\.fingerprint|product\.model)\]' || true
    echo "--- android third-party packages"
    chroot /proc/1/root /system/bin/sh -c 'PATH=/system/bin:/system/xbin; pm list packages -3' 2>&1 | sort || true
    echo "--- files"
    (cd "$R" && find . -type f -printf '%s\t%p\n' | sort -k2)
  } > "$R/MANIFEST.txt" 2>&1

  tar -C "$S" -cf "$T" seed
  log "files=$(tar -tf "$T" | grep -vc '/$') bytes=$(stat -c %s "$T")"
  log "sha256 $(sha256sum "$T" | cut -d' ' -f1)"
  cat "$T"
}
main
