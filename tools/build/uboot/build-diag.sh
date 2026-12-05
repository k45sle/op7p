#!/usr/bin/env bash
# build-diag.sh: M5 diagnostic U-Boot = the kit's tested recipe (same pins, its 3 patches,
# qcom_defconfig + qcom-phone.config) + op7p-diag.config; same control DTB and ABL packing as build.sh.
#   tools/build/b run bash /repo/tools/build/uboot/build-diag.sh
# Writes /out/uboot-diag/<id>/u-boot-op7p-diag.img. Leaves /src/u-boot (the production pin) untouched.
set -euo pipefail
. /repo/tools/build/sources.lock
K=/repo/tools/build/uboot
W=/src/u-boot-diag O=/src/build/u-boot-diag OUT=/out/uboot-diag
log() { printf "%s %s\n" "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
ID=$( { echo "uboot $UBOOT_COMMIT"; echo "kit $KIT_COMMIT"; sha256sum "$K/op7p-diag.config" "$K/build-diag.sh" /src/kit/patches/*.patch; } | sha256sum | cut -c1-16 )
D=$OUT/$ID
[ -e "$D/u-boot-op7p-diag.img" ] && { log "diag $ID already packaged"; exit 0; }
rm -rf "$W" "$O"
git clone -q --shared /src/u-boot "$W"
git -C "$W" checkout -q --detach "$UBOOT_COMMIT"
for p in /src/kit/patches/*.patch; do git -C "$W" apply "$p" || die "patch $p"; log "applied $(basename "$p")"; done
make -C "$W" O="$O" -s qcom_defconfig qcom-phone.config
"$W/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$K/op7p-diag.config" >/dev/null
make -C "$W" O="$O" -s olddefconfig
for s in USB_FUNCTION_FASTBOOT CONSOLE_RECORD FASTBOOT_CMD_OEM_CONSOLE FASTBOOT_OEM_RUN USE_BOOTCOMMAND CMD_SYSBOOT FS_EXT4 WDT_QCOM; do
  grep -q "^CONFIG_$s=y" "$O/.config" || die "lost CONFIG_$s"
done
for s in USE_PREBOOT BOOTCOUNT_LIMIT WATCHDOG_AUTOSTART PANIC_HANG BOOT_RETRY; do
  grep -q "^CONFIG_$s=y" "$O/.config" && die "CONFIG_$s still set"
done
grep -q 'BOOTCOMMAND="fastboot' "$O/.config" || die "bootcommand lost"
make -C "$W" O="$O" -j"$(nproc)" -s u-boot-nodtb.bin
DTB=/out/uboot/$(ls /out/uboot | head -1)/uboot.dtb
[ -s "$DTB" ] || die "no control DTB from build.sh"
gzip -9 -n -c "$O/u-boot-nodtb.bin" > "$O/u-boot-nodtb.bin.gz"
: > "$O/empty"
mkbootimg --kernel "$O/u-boot-nodtb.bin.gz" --ramdisk "$O/empty" --dtb "$DTB" \
  --pagesize 4096 --base 0x0 --kernel_offset 0x8000 --ramdisk_offset 0x01000000 \
  --second_offset 0x00f00000 --tags_offset 0x100 --dtb_offset 0x01f00000 \
  --header_version 2 --os_version 12.0.0 --os_patch_level 2022-12-01 \
  -o "$O/u-boot-op7p-diag.img"
mkdir -p "$D"; cp "$O/u-boot-op7p-diag.img" "$O/.config" "$D/"; (cd "$D" && sha256sum u-boot-op7p-diag.img > MANIFEST)
log "done: $D"; ls -l "$D"
