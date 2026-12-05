#!/usr/bin/env bash
# build.sh: op7p U-Boot + control DTB + ABL boot image, built in the builder:
#   tools/build/b run bash /repo/tools/build/uboot/build.sh
# Upstream U-Boot at the pin + the kit's patches, in a worktree clone; qcom_defconfig +
# qcom-phone.config + our fragment (the diag U-Boot's base, proven on hardware). The control DTB
# is the nura base + kit fixups (their tested recipe, same pins); Linux uses our own DTB,
# loaded by extlinux FDT. Layout values mirror kit mkbootimg_v2 (tested on guacamole).
# Writes /out/uboot/<id>/: u-boot-op7p.img, uboot.dtb, VERSIONS, MANIFEST.
set -euo pipefail
. /repo/tools/build/sources.lock
K=/repo/tools/build/uboot
SRC=/src/u-boot W=/src/u-boot-op7p O=/src/build/u-boot OUT=/out/uboot
log() { printf "%s %s\n" "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

ID=$( { echo "uboot $UBOOT_COMMIT"; echo "nura $NURA_COMMIT"; echo "kit $KIT_COMMIT";
        sha256sum "$K/op7p.config" "$K/build.sh" /src/kit/patches/*.patch; } | sha256sum | cut -c1-16 )
D=$OUT/$ID
if [ -e "$D/u-boot-op7p.img" ]; then log "uboot $ID already packaged"; exit 0; fi

git -C "$SRC" cat-file -e "$UBOOT_COMMIT^{commit}" 2>/dev/null || die "$SRC lacks $UBOOT_COMMIT"
[ "$(git -C "$SRC" rev-parse HEAD)" = "$UBOOT_COMMIT" ] || die "$SRC not at the pin"
[ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] || die "$SRC has local changes"
rm -rf "$W" "$O"; mkdir -p "$O"
git clone -q --shared "$SRC" "$W"
git -C "$W" checkout -q --detach "$UBOOT_COMMIT"
for p in /src/kit/patches/*.patch; do git -C "$W" apply "$p" || die "patch $p"; log "applied $(basename "$p")"; done
log "qcom_defconfig + qcom-phone.config + fragment"
make -C "$W" O="$O" -s qcom_defconfig qcom-phone.config
"$W/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$K/op7p.config" >/dev/null
make -C "$W" O="$O" -s olddefconfig
for s in EFI_PARTITION FS_EXT4 EXT4_WRITE CMD_PART CMD_GPT CMD_SYSBOOT BOOTCOUNT_LIMIT BOOTCOUNT_FS USE_BOOTCOMMAND USE_PREBOOT WDT_QCOM WATCHDOG_AUTOSTART USB_FUNCTION_FASTBOOT FASTBOOT_OEM_RUN; do
  grep -q "^CONFIG_$s=y" "$O/.config" || die "lost CONFIG_$s"
done
for s in PANIC_HANG BOOT_RETRY ENV_USE_DEFAULT_ENV_TEXT_FILE; do
  grep -q "^CONFIG_$s=y" "$O/.config" && die "CONFIG_$s still set"
done
grep -q '^CONFIG_SYS_BOOTCOUNT_FS_DEVPART="0:d"$' "$O/.config" || die "bootcount partition is not 0:d (system_a)"
grep -q '^CONFIG_BOOTDELAY=0$' "$O/.config" || die "bootdelay is not 0"
grep -q "BOOTCOMMAND=.part number scsi" "$O/.config" || die "bootcommand lost"
grep -q "BOOTCOUNT_ALTBOOTCMD=.part number scsi" "$O/.config" || die "altbootcmd lost"
grep -q "PREBOOT=.scsi scan" "$O/.config" || die "preboot lost"
log "building u-boot-nodtb.bin"
make -C "$W" O="$O" -j"$(nproc)" -s u-boot-nodtb.bin
log "control DTB (nura base + kit fixups)"
python3 -I /src/kit/scripts/make_dts.py /src/nura/base_guacamole_working.dts "$O/uboot.dts"
dtc -q -I dts -O dtb "$O/uboot.dts" -o "$O/uboot.dtb"
[ -n "$(fdtget "$O/uboot.dtb" / qcom,msm-id)" ] || die "control DTB lost msm-id"
gzip -9 -n -c "$O/u-boot-nodtb.bin" > "$O/u-boot-nodtb.bin.gz"
log "packing the ABL boot image"
: > "$O/empty"
mkbootimg --kernel "$O/u-boot-nodtb.bin.gz" --ramdisk "$O/empty" --dtb "$O/uboot.dtb" \
  --pagesize 4096 --base 0x0 --kernel_offset 0x8000 --ramdisk_offset 0x01000000 \
  --second_offset 0x00f00000 --tags_offset 0x100 --dtb_offset 0x01f00000 \
  --header_version 2 --os_version 12.0.0 --os_patch_level 2022-12-01 \
  -o "$O/u-boot-op7p.img"

T=$OUT.tmp; rm -rf "$T"; mkdir -p "$T"
cp "$O/u-boot-op7p.img" "$O/uboot.dtb" "$T/"
{ echo "uboot $UBOOT_COMMIT"; echo "nura $NURA_COMMIT"; echo "kit $KIT_COMMIT";
  echo "fragment $(sha256sum "$K/op7p.config" | cut -c1-16)"; } > "$T/VERSIONS"
(cd "$T" && sha256sum u-boot-op7p.img uboot.dtb > MANIFEST)
rm -rf "$D"; mkdir -p "$OUT"; mv "$T" "$D"
log "done: $D"
ls -l "$D"