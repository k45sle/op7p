# put-boot-files.sh: runs as root in the phone's chroot (via tools/p) while Android runs on slot b.
# Copies files already pushed to Android's /data/local/tmp into system_a's filesystem with debugfs -w
# (no mount), reads each back and compares sha256, then e2fsck -fn. Prepend the file map, and optionally
# RM, files to delete first (each must exist):
#   { echo 'PUT="Image.diag.gz:/boot/Image.diag.gz diag.conf:/boot/extlinux/diag.conf"'; cat tools/phone/put-boot-files.sh; } | tools/p
#   { echo 'RM="/boot/Image.diag.gz" PUT=""'; cat tools/phone/put-boot-files.sh; } | tools/p
# Refuses unless: active slot is _b, system_a resolves to a partition named system_a that nothing mounts.
set -euo pipefail
log() { echo "put: $*" >&2; }
die() { log "ERROR: $*"; exit 1; }
: "${PUT?}" "${RM:=}"
[ -n "$PUT$RM" ] || die "nothing to do: set PUT and/or RM"
A=/proc/1/root
[ "$(chroot $A /system/bin/getprop ro.boot.slot_suffix)" = _b ] || die "active slot is not _b"
L=$(readlink -f $A/dev/block/bootdevice/by-name/system_a); DEV=${L##*/}
[ "$(sed -n 's/^PARTNAME=//p' $A/sys/class/block/$DEV/uevent)" = system_a ] || die "$DEV is not system_a"
MM=$(cat $A/sys/class/block/$DEV/dev)
for mi in /proc/1/mountinfo $A/proc/self/mountinfo; do
  awk -v mm="$MM" '$3==mm' "$mi" | grep -q . && die "$DEV ($MM) is mounted ($mi)"
done
[ -z "$(ls $A/sys/class/block/$DEV/holders 2>/dev/null)" ] || die "$DEV has holders"
B=$A/dev/block/$DEV
e2fsck -fn "$B" >/dev/null 2>&1 || die "$DEV fails e2fsck -fn before writing"
for f in $RM; do
  debugfs -R "stat $f" "$B" 2>&1 | grep -q "Inode:" || die "RM: no $f"
  debugfs -w -R "rm $f" "$B" 2>&1 | grep -iE "error|fail" && die "rm $f"
  debugfs -R "stat $f" "$B" 2>&1 | grep -q "Inode:" && die "RM: $f still there"
  log "removed: $f"
done
for m in $PUT; do
  src=$A/data/local/tmp/${m%%:*} dst=${m#*:}
  [ -f "$src" ] || die "no $src"
  debugfs -w -R "rm $dst" "$B" >/dev/null 2>&1 || true
  debugfs -w -R "write $src $dst" "$B" 2>&1 | grep -iE "error|fail|exist" && die "write $dst"
  debugfs -R "dump $dst /tmp/.put" "$B" >/dev/null 2>&1
  [ "$(sha256sum </tmp/.put | cut -c1-64)" = "$(sha256sum <"$src" | cut -c1-64)" ] || die "read-back of $dst differs"
  rm -f /tmp/.put "$src"
  log "ok: $dst ($(debugfs -R "stat $dst" "$B" 2>/dev/null | sed -n 's/.*Size: \([0-9]*\).*/\1/p' | head -1) bytes)"
done
e2fsck -fn "$B" >/dev/null 2>&1 || die "$DEV fails e2fsck -fn after writing"
log "e2fsck -fn clean"
