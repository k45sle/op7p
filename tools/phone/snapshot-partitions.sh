# snapshot-partitions.sh: runs as root in the phone's chroot (via tools/p); writes one tar to stdout.
# Raw images of every partition up to 400 MiB: the device-unique ones (persist = Wi-Fi/BT MACs and
# sensor calibration; modemst1/2, fsg, fsc = radio NV; param, oem_*vbk), the boot chain of both slots
# (boot, dtbo, vbmeta) and the firmware (modem, dsp, bluetooth). Skips system, vendor, odm, userdata.
main() {
  set -euo pipefail
  log() { echo "part: $*" >&2; }
  S=$(mktemp -d /root/.part.XXXXXX); T="$S.tar"
  trap 'rm -rf "$S" "$T"' EXIT
  local B=/proc/1/root/dev/block/bootdevice/by-name n dev sz total=0 count=0
  mkdir -p "$S/partitions"
  for n in $(ls "$B"); do
    dev=$(readlink -f "$B/$n"); dev=${dev##*/}
    sz=$(( $(cat /proc/1/root/sys/class/block/$dev/size) * 512 ))
    [ "$sz" -le $((400 * 1024 * 1024)) ] || { log "skip $n ($((sz >> 20)) MiB)"; continue; }
    dd if="/proc/1/root/dev/block/$dev" of="$S/partitions/$n.img" bs=1M status=none
    total=$((total + sz)); count=$((count + 1))
  done
  (cd "$S/partitions" && sha256sum *.img > SHA256SUMS)
  chroot /proc/1/root /system/bin/getprop ro.boot.slot_suffix > "$S/partitions/ACTIVE_SLOT"
  log "images=$count bytes=$total"
  tar -C "$S" -cf "$T" partitions
  log "sha256 $(sha256sum "$T" | cut -d' ' -f1)"
  cat "$T"
}
main
