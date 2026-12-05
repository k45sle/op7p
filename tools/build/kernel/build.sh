#!/usr/bin/env bash
# build.sh: build the op7p kernel in the builder:  tools/build/b run bash /repo/tools/build/kernel/build.sh [MODE]
#   config  patch the tree, make .config and the DTB, run every tools/kcheck check, stop
#   all     (default) config, then Image, Image.gz and modules, packaged in /out/kernel/<release>/
# /src/kernel stays at its pin (fetch-sources.sh keeps it); we patch the worktree /src/linux-op7p and build
# out of tree in /src/build/linux-op7p. Same inputs give the same commits, release string and stamps. The
# release string carries a hash of every build input; a release already packaged is not rebuilt.
set -euo pipefail
MODE=${1:-all}
case $MODE in config | all) ;; *) sed -n '2,8p' "$0"; exit 2 ;; esac

. /repo/tools/build/sources.lock
K=/repo/tools/build/kernel
SRC=/src/kernel WT=/src/linux-op7p O=/src/build/linux-op7p STAGE=/src/build/linux-op7p-stage OUT=/out/kernel
DTS=sm8150-oneplus-guacamole-op7p.dts DTB=qcom/sm8150-oneplus-guacamole-op7p.dtb
STAMP=2026-12-04T00:00:00Z # date of our commits and the kernel's build stamp
export ARCH=arm64 LOCALVERSION= KBUILD_BUILD_USER=op7p KBUILD_BUILD_HOST=op7p
export KBUILD_BUILD_TIMESTAMP=$STAMP KBUILD_BUILD_VERSION=1
export GIT_COMMITTER_NAME=op7p GIT_COMMITTER_EMAIL=op7p@invalid
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
kmake() { make -C "$WT" O="$O" "$@"; }

# Input hashes: TREE covers what goes into the patched tree, BUILD adds this script and the toolchain.
cd "$K"
TREE_ID=$({ echo "kernel $KERNEL_COMMIT"; sha256sum "$DTS" op7p.config patches/*.patch; } | sha256sum | cut -c1-64)
BUILD_ID=$({ echo "tree $TREE_ID"; sha256sum build.sh; gcc --version | head -1; ld --version | head -1; } |
	sha256sum | cut -c1-64)
cd /

# 1. Pinned tree back at its pin; worktree patched (skipped when it already holds these inputs).
git -C "$SRC" cat-file -e "$KERNEL_COMMIT^{commit}" 2>/dev/null || die "$SRC lacks $KERNEL_COMMIT: run tools/build/b fetch"
if [ "$(git -C "$SRC" rev-parse HEAD)" != "$KERNEL_COMMIT" ]; then
	[ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] || die "$SRC has local changes"
	git -C "$SRC" checkout -q --detach "$KERNEL_COMMIT"
	log "$SRC back at the pin"
fi
git -C "$SRC" worktree prune
if [ "$(git -C "$WT" rev-parse --show-toplevel 2>/dev/null)" != "$WT" ]; then
	rm -rf "$WT"
	git -C "$SRC" worktree add -q --detach "$WT" "$KERNEL_COMMIT"
	log "worktree $WT created"
fi
GD=$(git -C "$WT" rev-parse --absolute-git-dir)
if [ "$(cat "$GD/op7p-tree" 2>/dev/null)" = "$TREE_ID" ] && [ -z "$(git -C "$WT" status --porcelain)" ]; then
	log "tree ${TREE_ID:0:12} ready"
else
	log "patching the tree (inputs ${TREE_ID:0:12})"
	rm -f "$GD/op7p-tree"
	git -C "$WT" am --abort >/dev/null 2>&1 || true
	git -C "$WT" checkout -q -f --detach "$KERNEL_COMMIT"
	git -C "$WT" clean -q -fdx
	git -C "$WT" am -q --committer-date-is-author-date "$K"/patches/*.patch
	cp "$K/$DTS" "$WT/arch/arm64/boot/dts/qcom/"
	cp "$K/op7p.config" "$WT/arch/arm64/configs/op7p.config"
	sed -i '/sm8150-oneplus-guacamole\.dtb/a dtb-$(CONFIG_ARCH_QCOM)\t+= sm8150-oneplus-guacamole-op7p.dtb' \
		"$WT/arch/arm64/boot/dts/qcom/Makefile"
	git -C "$WT" add -A
	GIT_AUTHOR_NAME=op7p GIT_AUTHOR_EMAIL=op7p@invalid GIT_AUTHOR_DATE=$STAMP GIT_COMMITTER_DATE=$STAMP \
		git -C "$WT" commit -q -m "op7p: board DTS and config fragment"
	echo "$TREE_ID" >"$GD/op7p-tree"
fi

# 2. Config: defconfig + sm8150.config + ARCH_QCOM only + op7p.config + the release string, in that order.
mkdir -p "$O"
kmake -s defconfig
awk '/^[[:space:]]*(menu)?config ARCH_/ {print $2}' "$WT/arch/arm64/Kconfig.platforms" | sort -u |
	awk '{ print ($1 == "ARCH_QCOM") ? "CONFIG_ARCH_QCOM=y" : "# CONFIG_" $1 " is not set" }' >"$O/op7p-qcom-only.config"
printf 'CONFIG_LOCALVERSION="-sm8150-op7p-%s"\n# CONFIG_LOCALVERSION_AUTO is not set\n' "${BUILD_ID:0:8}" \
	>"$O/op7p-release.config"
(cd "$WT" && scripts/kconfig/merge_config.sh -m -O "$O" "$O/.config" arch/arm64/configs/sm8150.config \
	"$O/op7p-qcom-only.config" arch/arm64/configs/op7p.config "$O/op7p-release.config") >"$O/merge.log" 2>&1 ||
	{ tail -20 "$O/merge.log"; die "merge_config failed"; }
kmake -s olddefconfig

# 3. DTB (its build writes include/config/auto.conf, which kernelrelease reads), then every check:
#    config, tree, DTB against the phone's own FDT.
kmake -s "$DTB"
REL=$(kmake -s kernelrelease)
[[ $REL =~ ^[0-9]+\.[0-9]+\.[0-9]+-sm8150-op7p-${BUILD_ID:0:8}$ ]] || die "unexpected release '$REL'"
log "release $REL"
rc=0
{
	python3 /repo/tools/kcheck config "$O/.config" "$WT/arch/arm64/configs/op7p.config" "$WT" || rc=1
	python3 /repo/tools/kcheck tree "$WT" "$KERNEL_COMMIT" "$K/patches" || rc=1
	python3 /repo/tools/kcheck dtb "$O/arch/arm64/boot/dts/$DTB" "$K/stock/live-fdt.dtb" "$K/needs.lock" || rc=1
} >"$O/kcheck.txt"
grep -v '^ok ' "$O/kcheck.txt" || true
echo "$(grep -c '^ok ' "$O/kcheck.txt") checks ok, $(grep -c '^FAIL ' "$O/kcheck.txt" || true) failed"
[ $rc = 0 ] || die "kcheck failed (full list: $O/kcheck.txt)"
[ "$MODE" = config ] && { log "config done: $O/.config"; exit 0; }

# 4. Build and package (skipped when this release is already packaged from these inputs).
D=$OUT/$REL
if [ -s "$D/MANIFEST" ] && [ "$(cat "$O/op7p-built" 2>/dev/null)" = "$BUILD_ID" ]; then
	log "$REL already packaged in $D"
else
	log "building Image.gz, modules, DTB with $(nproc) jobs (log: $O/build.log)"
	kmake -j"$(nproc)" Image.gz modules "$DTB" >"$O/build.log" 2>&1 || { tail -40 "$O/build.log"; die "build failed"; }
	log "built; $(grep -c 'warning:' "$O/build.log" || true) warning lines in the log"
	rm -rf "$STAGE"
	kmake -s INSTALL_MOD_PATH="$STAGE" INSTALL_MOD_STRIP=1 modules_install >"$O/modules_install.log" 2>&1 ||
		{ tail -20 "$O/modules_install.log"; die "modules_install failed"; }
	rm -f "$STAGE/lib/modules/$REL/build" "$STAGE/lib/modules/$REL/source"
	mkdir -p "$STAGE/usr/lib" && mv "$STAGE/lib/modules" "$STAGE/usr/lib/" && rmdir "$STAGE/lib" # merged /usr
	rm -rf "$D.tmp" && mkdir -p "$D.tmp"
	cp "$O/arch/arm64/boot/Image" "$O/arch/arm64/boot/Image.gz" "$O/arch/arm64/boot/dts/$DTB" "$O/System.map" \
		"$O/kcheck.txt" "$D.tmp/"
	cp "$O/.config" "$D.tmp/config"
	tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="$STAMP" -C "$STAGE" -cf - usr |
		zstd -q -3 -T0 -o "$D.tmp/modules.tar.zst"
	{
		echo "release   $REL"
		echo "source    $KERNEL_URL $KERNEL_TAG $KERNEL_COMMIT"
		echo "tree      $(git -C "$WT" rev-parse HEAD) ($(git -C "$WT" rev-list --count "$KERNEL_COMMIT..HEAD") commits on the pin)"
		echo "inputs    tree $TREE_ID build $BUILD_ID"
		echo "toolchain $(gcc --version | head -1)"
		echo "modules   $(find "$STAGE" -name '*.ko*' | wc -l)"
		echo "built     $(date -u +%FT%TZ), stamped $STAMP"
		echo
		(cd "$D.tmp" && sha256sum Image Image.gz "$(basename "$DTB")" config System.map modules.tar.zst kcheck.txt)
	} >"$D.tmp/MANIFEST"
	rm -rf "$D" && mv "$D.tmp" "$D"
	echo "$BUILD_ID" >"$O/op7p-built"
fi
ln -sfn "$REL" "$OUT/latest"
log "done: $D"
ls -l "$D"
