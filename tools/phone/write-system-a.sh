# write-system-a.sh: runs as root in the phone's chroot (via tools/p) while Android runs on slot b.
# Writes a zstd-compressed ext4 image, already pushed to Android's /data/local/tmp, to system_a
# (slot a's system: inactive, unmounted) and reads it back. Prepend the two variables:
#   { echo "IMG=system_a.ext4.zst SHA=<sha256 of the raw image>"; cat tools/phone/write-system-a.sh; } | tools/p
# DRY=1 checks the partition only.
# Refuses unless: active slot is _b, system_a is exactly 3640655872 bytes, nothing mounts it,
# and the decompressed stream is exactly that size with the expected sha256.
set -euo pipefail
log() { echo "write-a: $*" >&2; }
die() { log "ERROR: $*"; exit 1; }
: "${IMG:?}" "${SHA:?}"
DRY=${DRY:-0}   # DRY=1: partition checks only, writes nothing
A=/proc/1/root
SIZE=3640655872
F=$A/data/local/tmp/$IMG
# The image holds the Wi-Fi passphrase: it leaves /data/local/tmp on every exit, not just success.
[ "$DRY" = 1 ] || trap 'rm -f "$F" /tmp/.wa_n' EXIT
[ "$DRY" = 1 ] || [ -f "$F" ] || die "no $F"
command -v zstd >/dev/null || die "no zstd in the chroot"
SLOT=$(chroot $A /system/bin/getprop ro.boot.slot_suffix)
[ "$SLOT" = _b ] || die "active slot is '$SLOT', not _b"
L=$(readlink -f $A/dev/block/bootdevice/by-name/system_a); DEV=${L##*/}
LB=$(readlink -f $A/dev/block/bootdevice/by-name/system_b); DEVB=${LB##*/}
[ -n "$DEV" ] && [ "$DEV" != "$DEVB" ] || die "system_a resolves to '$DEV' (system_b is '$DEVB')"
[ -n "$(cat $A/sys/class/block/$DEV/partition 2>/dev/null)" ] || die "$DEV is not a partition"
[ "$(cat $A/sys/class/block/$DEV/uevent | sed -n 's/^PARTNAME=//p')" = system_a ] || die "$DEV PARTNAME is not system_a"
B=$(( $(cat $A/sys/class/block/$DEV/size) * 512 ))
[ "$B" = $SIZE ] || die "$DEV is $B bytes, expected $SIZE"
MM=$(cat $A/sys/class/block/$DEV/dev)
for mi in /proc/1/mountinfo $A/proc/self/mountinfo; do
  awk -v mm="$MM" '$3==mm' "$mi" | grep -q . && die "$DEV ($MM) is mounted ($mi)"
done
grep -qw "$DEV" $A/proc/mounts && die "$DEV appears in /proc/mounts"
[ -z "$(ls $A/sys/class/block/$DEV/holders 2>/dev/null)" ] || die "$DEV has holders (dm/loop)"
log "slot $SLOT; system_a=$DEV ($MM, $B bytes, unmounted); system_b=$DEVB"
[ "$DRY" = 1 ] && { log "dry run: partition checks pass, nothing written"; exit 0; }
log "checking the image before writing"
GOT=$(zstd -dc "$F" | tee >(wc -c > /tmp/.wa_n) | sha256sum | cut -d' ' -f1); sleep 1
[ "$(cat /tmp/.wa_n)" = $SIZE ] || die "image is $(cat /tmp/.wa_n) bytes"
[ "$GOT" = "$SHA" ] || die "image sha256 $GOT != $SHA"
log "writing $DEV"
zstd -dc "$F" | dd of=$A/dev/block/$DEV bs=4M iflag=fullblock conv=fsync status=none
sync; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || echo 3 > $A/proc/sys/vm/drop_caches 2>/dev/null || log "warn: could not drop caches (read-back may hit cache)"
BACK=$(head -c $SIZE $A/dev/block/$DEV | sha256sum | cut -d' ' -f1)
[ "$BACK" = "$SHA" ] || die "read-back sha256 $BACK != $SHA"
rm -f "$F" /tmp/.wa_n
log "ok: system_a ($DEV) = $SHA, image removed from /data/local/tmp"
