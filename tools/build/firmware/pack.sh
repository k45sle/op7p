#!/usr/bin/env bash
# pack.sh: assemble the M3 firmware pack from the phone pull (M3). Inputs read-only.
#   tools/build/b run bash /repo/tools/build/firmware/pack.sh [meta]
# Reads /out/firmware/phone/<meta>/ (pull.sh output; meta defaults to the only entry),
# writes /out/firmware/guacamole/ (atomic replace):
#   usr/lib/firmware/qcom/sm8150/oneplus7/{modem.mdt, modem.bNN, wlanmdsp.mbn, modem_pr/}
#   usr/lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin (all 34 bdwlan, nura board2 format)
#   VERSIONS (meta, modem/WLAN versions, board name + crc32 per bdwlan), MANIFEST (sha256).
# Not packed: ADSP/CDSP/SLPI, venus, TZ apps, Bluetooth (CONFIG_BT off), .jsn (in-kernel
# PD mapper covers sm8150). firmware-5.bin comes from Debian firmware-atheros (M4).
set -euo pipefail
PHONE=/out/firmware/phone OUT=/out/firmware/guacamole
META=${1:-}
if [ -z "$META" ]; then
  META=$(ls "$PHONE")
  [ "$(printf "%s\\n" "$META" | wc -l)" = 1 ] || { echo "pack: which meta? $META" >&2; exit 1; }
fi
S=$PHONE/$META
[ -f "$S/image/modem.mdt" ] || { echo "pack: no pull at $S" >&2; exit 1; }

T=$OUT.tmp
rm -rf "$T"
mkdir -p "$T/usr/lib/firmware/qcom/sm8150/oneplus7" "$T/usr/lib/firmware/ath10k/WCN3990/hw1.0"
cp "$S/image/modem.mdt" "$S/image/modem.b"[0-9][0-9] "$S/image/wlanmdsp.mbn" \
  "$T/usr/lib/firmware/qcom/sm8150/oneplus7/"
cp -r "$S/image/modem_pr" "$T/usr/lib/firmware/qcom/sm8150/oneplus7/"

# board-2.bin: one entry per bdwlan; the name is the board id ath10k asks for
# (drivers/net/wireless/ath/ath10k/core.c: "bus=%s,qmi-board-id=%x").
python3 - "$S/image" "$T/usr/lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin" "$T/VERSIONS" "$META" "$S/verinfo/ver_info.txt" <<'PYEOF'
import json, os, re, struct, sys, zlib
srcdir, outbin, outver, meta, verinfo = sys.argv[1:6]
def ie(ie_id, body):
    return struct.pack("<II", ie_id, len(body)) + body + b"\0" * ((4 - len(body) % 4) % 4)
def board_name(fn):
    if fn == "bdwlan.bin":
        return b"bus=snoc,qmi-board-id=ff"
    assert fn.startswith("bdwlan."), fn
    s = fn[len("bdwlan."):]
    if s.startswith("b"):
        s = s[1:]
    assert re.fullmatch(r"[0-9a-f]{2}|1[0-9]{2}", s), fn
    return ("bus=snoc,qmi-board-id=%x" % int(s, 16)).encode()
files = ["bdwlan.bin"] + sorted(f for f in os.listdir(srcdir)
                                  if f.startswith("bdwlan.") and f != "bdwlan.bin")
assert len(files) == 34, (len(files), files)
magic = b"QCA-ATH10K-BOARD\0"
blob = magic + b"\0" * ((4 - len(magic) % 4) % 4)
rows = []
for fn in files:
    data = open(os.path.join(srcdir, fn), "rb").read()
    name = board_name(fn)
    blob += ie(0, ie(0, name) + ie(1, data))
    rows.append((fn, name.decode(), zlib.crc32(data) & 0xffffffff))
open(outbin, "wb").write(blob)
def ver_string(path, prefix):
    m = re.search(rb"QC_IMAGE_VERSION_STRING=(" + re.escape(prefix) + rb"[\x21-\x7e]*)",
                  open(path, "rb").read())
    return m.group(1).decode() if m else "unknown"
with open(outver, "w") as v:
    v.write("meta %s\n" % meta)
    v.write("modem %s\n" % json.load(open(verinfo))["Image_Build_IDs"]["modem"])
    v.write("wlan %s\n" % ver_string(os.path.join(srcdir, "wlanmdsp.mbn"), b"WLAN"))
    v.write("boards %d\n" % len(rows))
    for fn, name, crc in rows:
        v.write("%s %s crc32=%08x\n" % (fn, name, crc))
for fn, name, crc in rows:
    print("%s %s crc32=%08x" % (fn, name, crc))
PYEOF
[ "$(ls "$T/usr/lib/firmware/qcom/sm8150/oneplus7" | grep -c 'modem\.b')" = "$(ls "$S/image" | grep -c 'modem\.b')" ] \
  || { echo "pack: modem segment count differs" >&2; exit 1; }

mapfile -t files < <(cd "$T" && find usr VERSIONS -type f | LC_ALL=C sort)
(cd "$T" && sha256sum "${files[@]}" > MANIFEST)
rm -rf "$OUT" && mv "$T" "$OUT"
echo "pack: $(wc -l <"$OUT/MANIFEST" | tr -d ' ') files -> $OUT"
