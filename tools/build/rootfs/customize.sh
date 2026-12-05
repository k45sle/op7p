#!/usr/bin/env bash
# customize.sh: op7p config on a debootstrapped tree (run by build.sh). $1 = the tree.
# Env from build.sh: K (this dir), KL (kernel out dir), KREL, FW (firmware pack),
# KEYS (dir of root *.pub). Everything op7p-specific; Debian defaults elsewhere.
set -euo pipefail
R=$1
log() { printf "customize: %s\n" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
[ -d "$R/etc" ] || die "no rootfs at $R"
[ -n "$(ls "$KEYS"/*.pub 2>/dev/null)" ] || die "no ssh keys in $KEYS"
# chroot needs /dev,/proc,/sys (systemctl, apt); unmounted before the static checks.
trap 'umount "$R/sys" "$R/proc" "$R/dev" 2>/dev/null || true' EXIT
mount -o bind /dev "$R/dev" || die "cannot bind /dev"
mount -t proc proc "$R/proc" || die "cannot mount proc"
mount -t sysfs sys "$R/sys" || die "cannot mount sys"

# --- identity, mounts. system_a only: slot b stays Android until M7.
echo rop7p > "$R/etc/hostname"
printf "127.0.0.1 localhost\n127.0.1.1 rop7p\n::1 localhost ip6-localhost ip6-loopback\n" > "$R/etc/hosts"
printf "PARTLABEL=system_a / ext4 defaults 0 1\ntmpfs /tmp tmpfs defaults 0 0\n" > "$R/etc/fstab"
grep -riE "userdata|super|boot_|sda1[4-9]|sda[2-9]" "$R/etc/fstab" && die "fstab touches phone partitions"
[ "$(grep -cv "^#" "$R/etc/fstab")" = 2 ] || die "unexpected fstab content"

# --- headless: power key ignored, no console getty (no console= on cmdline, no VT in kernel).
mkdir -p "$R/etc/systemd/logind.conf.d"
printf "[Login]\nHandlePowerKey=ignore\n" > "$R/etc/systemd/logind.conf.d/op7p.conf"
chroot "$R" systemctl mask getty@tty1.service >/dev/null

# --- DNS through systemd-resolved (DHCP-provided servers just work); the stub symlink is
# set after the chroot apt-get update below, which needs the builder's resolver.

# --- units (each must exist and enable cleanly).
for u in ssh systemd-networkd systemd-resolved iwd chrony rmtfs tqftpserv qrtr-ns; do
  [ -e "$R/usr/lib/systemd/system/$u.service" ] || [ -e "$R/lib/systemd/system/$u.service" ] || die "no unit $u"
  chroot "$R" systemctl enable "$u" >/dev/null || die "cannot enable $u"
done
# --- hardware guard: Qualcomm userspace and iwd only on guacamole hardware.
for u in rmtfs tqftpserv qrtr-ns iwd; do
  mkdir -p "$R/etc/systemd/system/$u.service.d"
  printf "[Unit]\nConditionFirmware=device-tree-compatible(oneplus,guacamole)\n" > "$R/etc/systemd/system/$u.service.d/10-op7p-hw.conf"
done
# The kernel's own PD mapper (QCOM_PD_MAPPER) serves the domains; the userspace one finds no maps
# and crash-loops (M5 boot 1).
chroot "$R" systemctl mask pd-mapper >/dev/null || die "cannot mask pd-mapper"
# Slot a is never marked successful before M7 (ABL retry fallback stays active); M7 calls qbootctl -m from boot-ok.
chroot "$R" systemctl mask qbootctl >/dev/null || die "cannot mask qbootctl"
# iwd does DHCP itself (no wpa_supplicant on the image).
mkdir -p "$R/etc/iwd"
printf "[General]\nEnableNetworkConfiguration=true\n" > "$R/etc/iwd/main.conf"

# --- root ssh keys (public only). Debian locks root by default: keys are the only way in.
mkdir -p "$R/root/.ssh"
chmod 700 "$R/root/.ssh"
cat "$KEYS"/*.pub > "$R/root/.ssh/authorized_keys"
chmod 600 "$R/root/.ssh/authorized_keys"
[ -s "$R/root/.ssh/authorized_keys" ] || die "empty authorized_keys"

# --- kernel, dtb, modules.
DTB=sm8150-oneplus-guacamole-op7p.dtb
mkdir -p "$R/boot/extlinux"
cp "$KL/Image.gz" "$R/boot/Image.gz"
cp "$RK/Image.gz" "$R/boot/Image.rescue.gz"
cp "$KL/$DTB" "$R/boot/$DTB"
cp "$RK/$DTB" "$R/boot/${DTB%.dtb}.rescue.dtb"
# Both entries carry clk_ignore_unused: ABL leaves the splash scanning out of RAM, and gating the
# "unused" display AXI clock (gcc_disp_hf_axi_clk) at late init hangs the SoC before root mounts
# (M5: a plain cmdline hung; clk_ignore_unused alone boots, pd_ignore_unused alone hangs).
cp "$K/extlinux-main.conf" "$R/boot/extlinux/main.conf"
cp "$K/extlinux-rescue.conf" "$R/boot/extlinux/rescue.conf"
tar --use-compress-program=unzstd -xf "$KL/modules.tar.zst" -C "$R"
/sbin/depmod -b "$R" "$KREL"
[ -f "$R/usr/lib/modules/$KREL/modules.dep" ] || die "depmod produced nothing"
if [ "$RKREL" != "$KREL" ]; then
  tar --use-compress-program=unzstd -xf "$RK/modules.tar.zst" -C "$R"
  /sbin/depmod -b "$R" "$RKREL"
  [ -f "$R/usr/lib/modules/$RKREL/modules.dep" ] || die "rescue depmod produced nothing"
fi

# --- firmware: ours over the packages. firmware-5.bin must come from firmware-atheros.
cp -r "$FW/usr/lib/firmware/." "$R/usr/lib/firmware/"
[ -f "$R/usr/lib/firmware/ath10k/WCN3990/hw1.0/firmware-5.bin" ] || die "no firmware-5.bin (firmware-atheros?)"

# --- USB gadget network to m1 (phone 192.0.2.1/24, DHCP for the host).
install -Dm755 "$K/usb-gadget-net" "$R/usr/local/sbin/usb-gadget-net"
install -Dm644 "$K/10-usb-gadget.network" "$R/etc/systemd/network/10-usb-gadget.network"
printf "[Unit]\nDescription=USB NCM gadget network (192.0.2.1)\nConditionFirmware=device-tree-compatible(oneplus,guacamole)\nAfter=sys-kernel-config.mount systemd-udevd.service\n\n[Service]\nType=oneshot\nExecStart=/usr/local/sbin/usb-gadget-net\nRemainAfterExit=yes\n\n[Install]\nWantedBy=multi-user.target\n" > "$R/etc/systemd/system/usb-gadget.service"
chroot "$R" systemctl enable usb-gadget >/dev/null || die "cannot enable usb-gadget"

# --- zram, capped (a drop-in activates the generator; nothing to enable).
mkdir -p "$R/etc/systemd/zram-generator.conf.d"
printf "[zram0]\nzram-size = min(ram / 2, 2048)\n" > "$R/etc/systemd/zram-generator.conf.d/op7p.conf"

# --- bootcount: U-Boot bumps /boot/failures each boot; boot-ok zeroes it 2 min after a
# healthy boot. Start at 0 so U-Boot never has to create the file.
printf '\275\001\000\001' > "$R/boot/failures"
install -Dm755 "$K/boot-ok" "$R/usr/local/sbin/boot-ok"
printf "[Unit]\nDescription=Zero the U-Boot bootcount after a healthy boot\n\n[Service]\nType=oneshot\nExecStart=/usr/local/sbin/boot-ok\n" > "$R/etc/systemd/system/boot-ok.service"
printf "[Unit]\nDescription=Zero the U-Boot bootcount 2 min after boot\nConditionFirmware=device-tree-compatible(oneplus,guacamole)\n\n[Timer]\nOnBootSec=2min\n\n[Install]\nWantedBy=timers.target\n" > "$R/etc/systemd/system/boot-ok.timer"
chroot "$R" systemctl enable boot-ok.timer >/dev/null || die "cannot enable boot-ok.timer"

# --- watchdog: U-Boot arms it, the kernel pets it until opened (HANDLE_BOOT_ENABLED), then
# systemd pets it: a hung kernel or PID 1 resets the phone and U-Boot counts the boot.
mkdir -p "$R/etc/systemd/system.conf.d"
printf "[Manager]\nRuntimeWatchdogSec=30s\nRebootWatchdogSec=2min\n" > "$R/etc/systemd/system.conf.d/op7p-watchdog.conf"

# --- coprocessors down before reboot/poweroff: resetting with the modem running lands the phone
# in Qualcomm crash-dump mode (M5: hung there; with the modem stopped first, reboot was clean).
# After=rmtfs, so on shutdown this stops first, while rmtfs still serves the modem.
printf "[Unit]\nDescription=Stop Qualcomm remote processors before shutdown\nConditionFirmware=device-tree-compatible(oneplus,guacamole)\nAfter=rmtfs.service qrtr-ns.service\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/bin/true\nExecStop=/bin/sh -c 'for r in /sys/class/remoteproc/remoteproc*; do [ \"\$\$(cat \$\$r/state)\" = running ] && echo stop > \$\$r/state; done; true'\nTimeoutStopSec=30s\n\n[Install]\nWantedBy=multi-user.target\n" > "$R/etc/systemd/system/remoteproc-stop.service"
chroot "$R" systemctl enable remoteproc-stop >/dev/null || die "cannot enable remoteproc-stop"

# --- status screen: OLED daemon compiled on the arm64 builder host (trixie glibc matches).
gcc -O2 -Wall -Wextra -Werror -o "$R/usr/local/sbin/op7p-statusd" "$K/statusd.c"
printf "[Unit]\nDescription=op7p OLED status screen daemon\nConditionFirmware=device-tree-compatible(oneplus,guacamole)\nAfter=systemd-udevd.service\n\n[Service]\nType=simple\nExecStart=/usr/local/sbin/op7p-statusd\nRestart=on-failure\nRestartSec=3\n\n[Install]\nWantedBy=multi-user.target\n" > "$R/etc/systemd/system/op7p-statusd.service"
chroot "$R" systemctl enable op7p-statusd >/dev/null || die "cannot enable op7p-statusd"

# --- machine-id: empty, so the phone makes its own on first boot.
: > "$R/etc/machine-id"; rm -f "$R/var/lib/dbus/machine-id"

# --- apt sources: deb822, all four pockets, pinned to the archive keyring bundle.
rm -f "$R/etc/apt/sources.list"
KEY=/usr/share/keyrings/debian-archive-keyring.gpg
[ -f "$R$KEY" ] || die "no $KEY in the rootfs"
mkdir -p "$R/etc/apt/sources.list.d"
printf "Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates\nComponents: main contrib non-free non-free-firmware\nSigned-By: %s\n\nTypes: deb\nURIs: http://deb.debian.org/debian-security\nSuites: trixie-security\nComponents: main contrib non-free non-free-firmware\nSigned-By: %s\n" "$KEY" "$KEY" > "$R/etc/apt/sources.list.d/debian.sources"

# --- independent proof the archive metadata verifies: apt re-checks every pocket.
rm -f "$R/etc/resolv.conf"; cp /etc/resolv.conf "$R/etc/resolv.conf"
chroot "$R" apt-get -o APT::Update::Error-Mode=any update || die "apt-get update failed in the rootfs"
chroot "$R" apt-get clean
rm -rf "$R/var/lib/apt/lists/"*
log "apt-get update passed in the rootfs (4 pockets)"
ln -sf ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"

umount "$R/sys" "$R/proc" "$R/dev"; trap - EXIT

# --- static checks: the M4 done-when, enforced.
[ -f "$R/boot/extlinux/main.conf" ] || die "no main.conf"
[ -f "$R/boot/extlinux/rescue.conf" ] || die "no rescue.conf"
for f in /boot/Image.gz /boot/Image.rescue.gz "/boot/$DTB" "/boot/${DTB%.dtb}.rescue.dtb"; do
  [ -f "$R$f" ] || die "missing $f"
done
grep -q "root=PARTLABEL=system_a rootwait" "$R/boot/extlinux/main.conf" || die "main.conf root="
grep -q "^  APPEND .* clk_ignore_unused" "$R/boot/extlinux/main.conf" || die "main.conf lacks clk_ignore_unused"
grep -q "^  APPEND .* clk_ignore_unused" "$R/boot/extlinux/rescue.conf" || die "rescue.conf lacks clk_ignore_unused"
[ "$(chroot "$R" systemctl is-enabled pd-mapper 2>/dev/null)" = masked ] || die "pd-mapper not masked"
[ "$(chroot "$R" systemctl is-enabled qbootctl 2>/dev/null)" = masked ] || die "qbootctl not masked"
grep -q "root=PARTLABEL=system_a rootwait" "$R/boot/extlinux/rescue.conf" || die "rescue.conf root="
grep -q "^  LINUX /boot/Image.gz$" "$R/boot/extlinux/main.conf" || die "main.conf kernel"
grep -q "^  LINUX /boot/Image.rescue.gz$" "$R/boot/extlinux/rescue.conf" || die "rescue.conf kernel"
grep -q "^  FDT /boot/$DTB$" "$R/boot/extlinux/main.conf" || die "main.conf FDT"
grep -q "^  FDT /boot/${DTB%.dtb}.rescue.dtb$" "$R/boot/extlinux/rescue.conf" || die "rescue.conf FDT"
for u in ssh systemd-networkd systemd-resolved iwd chrony rmtfs tqftpserv qrtr-ns usb-gadget boot-ok.timer remoteproc-stop op7p-statusd; do
  [ "$(chroot "$R" systemctl is-enabled "$u" 2>/dev/null)" = enabled ] || die "$u not enabled"
done
[ "$(readlink "$R/etc/resolv.conf")" = ../run/systemd/resolve/stub-resolv.conf ] || die "resolv.conf is not the resolved stub"
[ "$(od -An -tx1 "$R/boot/failures" | tr -d " ")" = bd010001 ] || die "bad bootcount record"
[ ! -s "$R/etc/machine-id" ] || die "machine-id baked in"
grep -q "^RuntimeWatchdogSec=30s" "$R/etc/systemd/system.conf.d/op7p-watchdog.conf" || die "no runtime watchdog"
for f in qcom/sm8150/oneplus7/modem.mdt qcom/sm8150/oneplus7/wlanmdsp.mbn ath10k/WCN3990/hw1.0/board-2.bin ath10k/WCN3990/hw1.0/firmware-5.bin; do
  [ -f "$R/usr/lib/firmware/$f" ] || die "missing firmware $f"
done
[ -n "$(ls "$R/usr/lib/modules/$KREL/kernel" 2>/dev/null)" ] || die "no modules"
[ -s "$R/root/.ssh/authorized_keys" ] || die "no root keys"
for u in rmtfs tqftpserv qrtr-ns iwd; do
  grep -q "ConditionFirmware=device-tree-compatible(oneplus,guacamole)" "$R/etc/systemd/system/$u.service.d/10-op7p-hw.conf" || die "$u hw guard missing"
done
for f in /etc/systemd/system/usb-gadget.service /etc/systemd/system/boot-ok.timer /etc/systemd/system/remoteproc-stop.service /etc/systemd/system/op7p-statusd.service; do
  grep -q "ConditionFirmware=device-tree-compatible(oneplus,guacamole)" "$R$f" || die "$f hw guard missing"
done
[ -x "$R/usr/local/sbin/op7p-statusd" ] || die "no op7p-statusd"
log "rootfs checks pass, $(du -sx "$R" | cut -f1) KiB"