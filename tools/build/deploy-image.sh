#!/usr/bin/env bash
# deploy-image.sh [ROOTFS_ID]: on m1, make ~/op7p-build/out/deploy/system_a.ext4 = the packaged
# rootfs (newest if no ID) + the Wi-Fi profile from the Keychain item "op7p-wifi"
# (account = SSID, password = passphrase). Store or change it with:
#   security add-generic-password -U -s op7p-wifi -a SSID -w
# The passphrase goes to the builder on stdin only. Delete the deploy image after the write.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OP7P_OUT:-$HOME/op7p-build/out}
ID=${1:-$(ls -t "$OUT/rootfs" | grep -E '^[0-9a-f]{16}$' | head -1)}
[ -n "$ID" ] || { echo "deploy-image: no packaged rootfs in $OUT/rootfs" >&2; exit 1; }
SSID=$(security find-generic-password -s op7p-wifi 2>/dev/null | sed -n 's/^ *"acct"<blob>="\(.*\)"$/\1/p')
[ -n "$SSID" ] || { echo "deploy-image: no Keychain item op7p-wifi" >&2; exit 1; }
{ printf '%s\n' "$SSID"; security find-generic-password -s op7p-wifi -a "$SSID" -w; } \
  | "$HERE/b" run bash /repo/tools/build/rootfs/add-wifi.sh "$ID"
