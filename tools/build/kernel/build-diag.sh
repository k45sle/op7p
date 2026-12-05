#!/usr/bin/env bash
# build-diag.sh: the DIAGNOSTIC kernel (M5 bring-up) = the packaged production kernel's .config (already
# kcheck'd by build.sh) + op7p-diag.config (panel console), built out of tree from the same patched worktree.
#   tools/build/b run bash /repo/tools/build/kernel/build-diag.sh
# Output: /out/kernel-diag/<release>/{Image.gz,config,MANIFEST}. Image only: no modules (Wi-Fi stays off;
# the USB back door and everything on the root path are built in).
set -euo pipefail
K=/repo/tools/build/kernel
WT=/src/linux-op7p O=/src/build/linux-op7p-diag PROD=/out/kernel/latest OUT=/out/kernel-diag
STAMP=2026-12-04T00:00:00Z
export ARCH=arm64 LOCALVERSION= KBUILD_BUILD_USER=op7p KBUILD_BUILD_HOST=op7p
export KBUILD_BUILD_TIMESTAMP=$STAMP KBUILD_BUILD_VERSION=1
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
kmake() { make -C "$WT" O="$O" "$@"; }

[ -s "$PROD/config" ] || die "no production kernel in $PROD: run build.sh first"
[ -z "$(git -C "$WT" status --porcelain)" ] || die "$WT has local changes"
PREL=$(sed -n 's/^release *//p' "$PROD/MANIFEST")
PTREE=$(sed -n 's/^tree *\([0-9a-f]*\).*/\1/p' "$PROD/MANIFEST")
[ "$(git -C "$WT" rev-parse HEAD)" = "$PTREE" ] || die "$WT is not at $PREL's tree $PTREE: run build.sh"
ID=$({ echo "$PREL"; sha256sum "$PROD/config" "$K/op7p-diag.config" "$K/build-diag.sh"; } | sha256sum | cut -c1-8)
REL_SUFFIX="-sm8150-op7p-diag-$ID"

mkdir -p "$O"
cp "$PROD/config" "$O/.config"
printf 'CONFIG_LOCALVERSION="%s"\n' "$REL_SUFFIX" >"$O/diag-release.config"
(cd "$WT" && scripts/kconfig/merge_config.sh -m -O "$O" "$O/.config" "$K/op7p-diag.config" \
	"$O/diag-release.config") >"$O/merge.log" 2>&1 || { tail -20 "$O/merge.log"; die "merge_config failed"; }
kmake -s olddefconfig
for s in VT VT_CONSOLE DRM DRM_SIMPLEDRM DRM_FBDEV_EMULATION FRAMEBUFFER_CONSOLE FONT_TER16x32 \
	SCSI_UFS_QCOM PHY_QCOM_QMP_UFS EXT4_FS USB_CONFIGFS_NCM QCOM_WDT; do
	grep -q "^CONFIG_$s=y" "$O/.config" || die "CONFIG_$s is not y"
done
for s in DRM_MSM FRAMEBUFFER_CONSOLE_DEFERRED_TAKEOVER; do
	grep -q "^CONFIG_$s=[ym]" "$O/.config" && die "CONFIG_$s is on"
done
REL=$(kmake -s kernelrelease)
[[ $REL == *"$REL_SUFFIX" ]] || die "unexpected release '$REL'"
D=$OUT/$REL
[ -s "$D/MANIFEST" ] && { log "$REL already packaged"; ln -sfn "$REL" "$OUT/latest"; exit 0; }
log "building $REL Image.gz with $(nproc) jobs (log: $O/build.log)"
kmake -j"$(nproc)" Image.gz >"$O/build.log" 2>&1 || { tail -40 "$O/build.log"; die "build failed"; }
rm -rf "$D" && mkdir -p "$D"
cp "$O/arch/arm64/boot/Image.gz" "$D/"
cp "$O/.config" "$D/config"
{ echo "release   $REL"; echo "base      $PREL + op7p-diag.config"; (cd "$D" && sha256sum Image.gz config); } >"$D/MANIFEST"
ln -sfn "$REL" "$OUT/latest"
log "done: $D"; ls -l "$D"
