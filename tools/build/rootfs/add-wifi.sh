#!/usr/bin/env bash
# add-wifi.sh: per-deploy copy of a packaged rootfs plus one iwd network profile (in the builder).
#   tools/build/deploy-image.sh [ID]   # on m1: reads the Keychain item op7p-wifi, runs this
# stdin: line 1 SSID, line 2 passphrase (never argv/env: those show in ps and docker inspect).
# Writes /out/deploy/system_a.ext4 (0600) + MANIFEST. The packaged image in /out/rootfs/<id>
# stays credential-free; the deploy copy is deleted once it is on the phone (M5).
set -euo pipefail
ID=${1:?usage: add-wifi.sh ROOTFS_ID < ssid-and-passphrase}
S=/out/rootfs/$ID
W=/src/build/deploy
D=/out/deploy
log() { printf "add-wifi: %s\n" "$*"; }
die() { log "ERROR: $*" >&2; [ -f "${P:-}" ] && shred -u "$P"; rm -rf "$W"; exit 1; }
[ -f "$S/system_a.ext4" ] || die "no packaged rootfs $ID"
(cd "$S" && sha256sum -c --quiet MANIFEST) || die "packaged rootfs $ID fails its MANIFEST"
IFS= read -r SSID || die "no SSID on stdin"
IFS= read -r PASS || die "no passphrase on stdin"
# iwd stores a plain-named profile only for [A-Za-z0-9_-] SSIDs (others are =hex encoded).
[[ $SSID =~ ^[A-Za-z0-9_-]{1,32}$ ]] || die "SSID needs iwd hex file naming (not handled)"
# WPA2 passphrase: 8..63 printable ASCII. iwd's settings parser unescapes backslashes.
[ ${#PASS} -ge 8 ] && [ ${#PASS} -le 63 ] || die "passphrase length ${#PASS} is outside 8..63"
[[ $PASS =~ ^[[:print:]]+$ ]] || die "passphrase has non-printable characters"
[[ $PASS != *\\* ]] || die "passphrase has a backslash (iwd would unescape it)"
[[ $PASS != " "* && $PASS != *" " ]] || die "passphrase has leading/trailing spaces"
umask 077
rm -rf "$W"; mkdir -p "$W"
cp "$S/system_a.ext4" "$W/system_a.ext4"
P=$W/$SSID.psk
printf "[Security]\nPassphrase=%s\n" "$PASS" > "$P"
I=$W/system_a.ext4
debugfs -R "stat /var/lib/iwd" "$I" 2>/dev/null | grep -q "Type: directory" || {
  debugfs -w -R "mkdir /var/lib/iwd" "$I" >/dev/null 2>&1
  debugfs -w -f - "$I" >/dev/null 2>&1 <<EOF
set_inode_field /var/lib/iwd mode 040700
EOF
}
debugfs -w -f - "$I" >/dev/null 2>&1 <<EOF
rm /var/lib/iwd/$SSID.psk
write $P /var/lib/iwd/$SSID.psk
set_inode_field /var/lib/iwd/$SSID.psk mode 0100600
set_inode_field /var/lib/iwd/$SSID.psk uid 0
set_inode_field /var/lib/iwd/$SSID.psk gid 0
EOF
# Checks: same bytes inside, root-only, fs clean, ext4 features unchanged (U-Boot writes here).
[ "$(debugfs -R "cat /var/lib/iwd/$SSID.psk" "$I" 2>/dev/null | sha256sum)" = "$(sha256sum < "$P")" ] \
  || die "profile in the image differs from the one written"
debugfs -R "stat /var/lib/iwd/$SSID.psk" "$I" 2>/dev/null | grep -qE "Mode: +0600" || die "profile is not mode 0600"
debugfs -R "stat /var/lib/iwd/$SSID.psk" "$I" 2>/dev/null | grep -qE "User: +0 +Group: +0 " || die "profile is not root:root"
debugfs -R "stat /var/lib/iwd" "$I" 2>/dev/null | grep -qE "Type: directory" || die "no /var/lib/iwd directory"
e2fsck -fn "$I" >/dev/null 2>&1 || die "deploy image does not fsck clean"
f() { dumpe2fs -h "$1" 2>/dev/null | sed -n "s/^Filesystem features: *//p"; }
[ "$(f "$I")" = "$(f "$S/system_a.ext4")" ] || die "ext4 features changed"
[ "$(stat -c %s "$I")" = "$(stat -c %s "$S/system_a.ext4")" ] || die "image size changed"
shred -u "$P"
mkdir -p "$D"; chmod 700 "$D"
rm -f "$D/system_a.ext4" "$D/MANIFEST"
mv "$I" "$D/system_a.ext4"; chmod 600 "$D/system_a.ext4"
(cd "$D" && sha256sum system_a.ext4 > MANIFEST && echo "from rootfs $ID + iwd profile $SSID" >> MANIFEST)
rm -rf "$W"
log "ok: $D/system_a.ext4 (rootfs $ID + /var/lib/iwd/$SSID.psk, 0600 root), fsck clean, features unchanged"
