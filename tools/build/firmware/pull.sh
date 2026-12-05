#!/usr/bin/env bash
# pull.sh: copy the firmware Linux needs from the phone's own modem partition to m1 (M3). Read-only on the phone.
#   tools/build/firmware/pull.sh        -> ~/op7p-build/out/firmware/phone/<meta build>/ (files as on the phone)
# Source: /vendor/firmware_mnt = the active slot's modem partition (modem_a and modem_b are identical,
# checked 2026-12-04). Taken: the modem (modem.mdt, modem.bNN), the WLAN firmware the modem fetches over
# TFTP (wlanmdsp.mbn), its MCFG configs (modem_pr/), every WCN3990 board file (bdwlan.*), ver_info.txt.
# Not taken: ADSP, CDSP, SLPI, venus, TZ apps (disabled in our DT or Android-only); Bluetooth (CONFIG_BT off).
# Every file is checked against a sha256 list computed on the phone; a mismatch removes the copy. The partition
# is FAT: modem_pr has 8.3-truncated duplicate entries (5g_defau/...), so paths are deduplicated; a lookup
# by path returns one content, which is what the modem gets and what we copy.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); P=$HERE/../../p
OUT=${OP7P_OUT:-$HOME/op7p-build/out}/firmware/phone
FILES='image/modem.mdt image/modem.b[0-9][0-9] image/wlanmdsp.mbn image/bdwlan.* image/modem_pr verinfo/ver_info.txt'

meta=$("$P" -c "sed -n 's/.*\"Meta_Build_ID\": \"\\([^\"]*\\)\".*/\\1/p' /proc/1/root/vendor/firmware_mnt/verinfo/ver_info.txt")
[[ $meta =~ ^SM8150\.[A-Za-z0-9._-]+$ ]] || { echo "pull: unexpected meta build '$meta'" >&2; exit 1; }
D=$OUT/$meta
{ [ ! -e "$D.tmp" ] || chmod -R u+w "$D.tmp"; } && rm -rf "$D.tmp" && mkdir -p "$D.tmp"
# The phone side: hash list first (on its own channel), then the tar stream.
"$P" >"$D.tmp/phone.sha256" <<EOF
cd /proc/1/root/vendor/firmware_mnt && find $FILES -type f | LC_ALL=C sort -u | xargs -d '\n' sha256sum
EOF
"$P" <<EOF | tar -xf - -C "$D.tmp"
cd /proc/1/root/vendor/firmware_mnt && tar --hard-dereference -cf - $FILES
EOF
chmod -R u+w "$D.tmp" # the phone's modes are read-only
n=$(wc -l <"$D.tmp/phone.sha256" | tr -d ' ')
(cd "$D.tmp" && shasum -a 256 -c --quiet phone.sha256) || { rm -rf "$D.tmp"; echo "pull: sha256 mismatch" >&2; exit 1; }
[ "$(cd "$D.tmp" && find image verinfo -type f | wc -l | tr -d ' ')" = "$n" ] || { rm -rf "$D.tmp"; echo "pull: file count differs" >&2; exit 1; }
rm -rf "$D" && mv "$D.tmp" "$D"
echo "pull: $n files from the phone, sha256 verified: $D"
