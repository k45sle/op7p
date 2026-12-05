#!/usr/bin/env bash
# build.sh: op7p Debian 13 rootfs for system_a, built in the builder:
#   mkdir -p ~/op7p-build/out/keys && cp ~/.ssh/*.pub ~/op7p-build/out/keys/   # once, on m1
#   tools/build/b runp bash /repo/tools/build/rootfs/build.sh   # privileged: mounts
# debootstrap trixie (privileged container: customize.sh mounts /dev,/proc,/sys for a chroot
# apt-get update) + op7p config; kernel/modules/firmware from /out. The tree is built in the
# op7p-src volume (real ext4: device nodes, ownership, case-sensitive names), never on /out
# (a macOS bind mount). Writes /out/rootfs/<id>/ with an ext4
# image exactly system_a-sized (3640655872 bytes, read from the phone 2026-12-04),
# VERSIONS and MANIFEST. The image must stay >=25% free (M4 done-when).
set -euo pipefail
K=/repo/tools/build/rootfs
KL=$(readlink -f /out/kernel/latest)
FW=/out/firmware/guacamole
KEYS=/out/keys OUT=/out/rootfs
TR=/src/build/rootfs-tree TX=/src/build/rootfs.ext4
SYSTEMA_BYTES=3640655872
PKGS=systemd,systemd-sysv,udev,dbus,systemd-resolved,openssh-server,iwd,wireless-regdb,chrony,qrtr-tools,rmtfs,tqftpserv,protection-domain-mapper,qbootctl,firmware-atheros,systemd-zram-generator,debian-archive-keyring
log() { printf "%s %s\n" "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
KREL=$(basename "$KL")
[ -f "$KL/Image.gz" ] || die "no kernel in $KL"
[ -f "$KL/modules.tar.zst" ] || die "no modules in $KL"
RESCUE_KERNEL=${RESCUE_KERNEL:-6.17.0-sm8150-op7p-d99d5ea0}
if [ -n "$RESCUE_KERNEL" ]; then
  case "$RESCUE_KERNEL" in
    /*) RK=$(readlink -f "$RESCUE_KERNEL") ;;
    *) RK=$(readlink -f "/out/kernel/$RESCUE_KERNEL") ;;
  esac
  [ -f "$RK/Image.gz" ] || die "no rescue kernel in $RK"
  [ -f "$RK/modules.tar.zst" ] || die "no rescue modules in $RK"
  RKREL=$(basename "$RK")
else
  RK=$KL
  RKREL=$KREL
fi
if [ "$RKREL" = "$KREL" ] && [ "${ALLOW_SAME_RESCUE:-0}" != 1 ]; then die "rescue kernel ($RKREL) equals main kernel ($KREL); set RESCUE_KERNEL to a proven headless release or ALLOW_SAME_RESCUE=1"; fi
[ -d "$FW/usr/lib/firmware" ] || die "no firmware pack in $FW"
[ -n "$(ls "$KEYS"/*.pub 2>/dev/null)" ] || die "no ssh keys in $KEYS (copy them on m1 first)"
[ $((SYSTEMA_BYTES % 4096)) = 0 ] || die "system_a is not a whole number of blocks"
ID=$( { echo "rootfs $KREL"; echo "rescue $RKREL"; cat "$FW/VERSIONS"; sha256sum "$K/build.sh" "$K/customize.sh" "$K"/extlinux-*.conf "$K/usb-gadget-net" "$K/10-usb-gadget.network" "$K/boot-ok" "$K/statusd.c"; echo "$PKGS"; } | sha256sum | cut -c1-16 )
D=$OUT/$ID
if [ -e "$D/system_a.ext4" ] && [ -e "$D/rootfs.tar.zst" ]; then log "rootfs $ID already packaged"; exit 0; fi
mkdir -p "$OUT"
rm -rf "$OUT/tmp-rootfs" "$OUT/tmp-ext4" "$TR" "$TX"
mkdir -p /src/build
log "strapping trixie arm64 ($PKGS)"
export K KL KREL RK RKREL FW KEYS
# The archive signs trixie InRelease with three keys (bookworm-auto, trixie-auto, trixie-stable);
# the full bundle holds all three (gpgv: 3x Good, 2026-12-04). debootstrap needs one VALIDSIG.
DEBIAN_FRONTEND=noninteractive debootstrap --arch=arm64 --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
  --components=main,contrib,non-free,non-free-firmware \
  --include="$PKGS" trixie "$TR" http://deb.debian.org/debian
"$K/customize.sh" "$TR"
log "packing $((SYSTEMA_BYTES / 1024 / 1024)) MiB ext4"
# U-Boot writes /boot/failures (bootcount) here: its ext4 writer refuses metadata_csum_seed
# (incompat) and metadata_csum (ro_compat), trixie mke2fs defaults; orphan_file can set an
# ro_compat bit it does not know either. Only features in U-Boot's write set are allowed.
mkfs.ext4 -q -b 4096 -L op7p-a -O ^metadata_csum,^metadata_csum_seed,^orphan_file -d "$TR" "$TX" $((SYSTEMA_BYTES / 4096))
FEAT=$(dumpe2fs -h "$TX" 2>/dev/null | sed -n "s/^Filesystem features: *//p")
for f in $FEAT; do
  case $f in has_journal|ext_attr|resize_inode|dir_index|filetype|extent|64bit|flex_bg|sparse_super|large_file|huge_file|dir_nlink|extra_isize|uninit_bg|needs_recovery) ;;
    *) die "ext4 feature $f is outside U-Boot's write set" ;; esac
done
log "ext4 features: $FEAT"
e2fsck -fn "$TX" >/dev/null || die "fresh image does not fsck clean"
FREE=$(tune2fs -l "$TX" | awk "/^Free blocks:/ {print \$NF}")
TOTAL=$(tune2fs -l "$TX" | awk "/^Block count:/ {print \$NF}")
[ $((TOTAL * 4096)) = "$SYSTEMA_BYTES" ] || die "image is $((TOTAL * 4096)) bytes, system_a is $SYSTEMA_BYTES"
[ "$(stat -c %s "$TX")" = "$SYSTEMA_BYTES" ] || die "image file size differs from system_a"
[ "$FREE" -ge $((TOTAL / 4)) ] || die "only $FREE of $TOTAL blocks free (< 25%)"
log "$FREE of $TOTAL blocks free"
T=$D.tmp; rm -rf "$T"; mkdir -p "$T"
mv "$TX" "$T/system_a.ext4"
{ echo "kernel $KREL"; grep -E "^(meta|modem|wlan) " "$FW/VERSIONS"; echo "packages $PKGS"; echo "system_a $SYSTEMA_BYTES bytes"; if [ "$RKREL" != "$KREL" ]; then echo "rescue $RKREL"; fi; } > "$T/VERSIONS"
tar --numeric-owner --acls --xattrs -C "$TR" -cf - . | zstd -T0 -3 -o "$T/rootfs.tar.zst"
(cd "$T" && sha256sum system_a.ext4 rootfs.tar.zst > MANIFEST)
rm -rf "$TR" "$D"; mv "$T" "$D"
log "done: $D"
ls -l "$D"