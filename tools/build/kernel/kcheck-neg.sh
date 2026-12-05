#!/usr/bin/env bash
# kcheck-neg.sh: tools/kcheck must refuse each mutation below with the named FAIL, and pass the
# unmutated inputs. Run in the builder after build.sh config (it reads the built DTB and tree):
#   tools/build/b sh < tools/build/kernel/kcheck-neg.sh
# Prints one row per case ("ok" or "MISS", then kcheck's FAIL lines) and exits 1 on any MISS.
set -u
. /repo/tools/build/sources.lock
KC=/repo/tools/kcheck K=/repo/tools/build/kernel S=/repo/tools/build/kernel/stock/live-fdt.dtb
O=/src/build/linux-op7p B=/src/build/linux-op7p/arch/arm64/boot/dts/qcom/sm8150-oneplus-guacamole-op7p.dtb
command -v fdtput >/dev/null || { echo "no fdtput"; exit 1; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
miss=0

expect() { # case name, FAIL text it must cause ("" = none); kcheck output on stdin
	local fails r
	fails=$(grep '^FAIL' || true)
	if [ -z "$2" ]; then [ -z "$fails" ] && r=ok || r=MISS; else grep -qF -- "$2" <<<"$fails" && r=ok || r=MISS; fi
	[ $r = ok ] || miss=$((miss + 1))
	printf '%-4s %-26s %s\n' $r "$1" "$(cut -c7-80 <<<"$fails" | paste -sd'|' -)"
}
dtb() { # case name, FAIL text, fdtput argument lists separated by ';'
	local name=$1 want=$2 c
	shift 2
	cp $B $W/m.dtb
	IFS=';' read -ra cmds <<<"$*"
	for c in "${cmds[@]}"; do
		[ -z "$c" ] || eval "fdtput $W/m.dtb $c" || { echo "MISS $name: fdtput $c failed"; miss=$((miss + 1)); return; }
	done
	python3 $KC dtb $W/m.dtb $S $K/needs.lock | expect "$name" "$want"
}

echo "== dtb"
RM=/reserved-memory MPSS=/reserved-memory/memory@8d800000 RMT=/reserved-memory/memory@fa500000
PMIC2=/soc@0/spmi@c440000/pmic@2 USB=/soc@0/usb@a6f8800
dtb baseline ""
dtb rmtfs-at-f2901000 "rmtfs buffer where stock" "-t x $RMT reg 0 0xf2901000 0 0x200000;-d $RMT qcom,use-guard-pages"
dtb rmtfs-no-guard "rmtfs buffer where stock" "-d $RMT qcom,use-guard-pages"
dtb rmtfs-no-vmid "rmtfs buffer where stock" "-d $RMT qcom,vmid"
dtb tz-overlaps-next "pairwise disjoint" "-t x $RM/memory@86200000 reg 0 0x86200000 0 0x5600000"
dtb region-in-ram-hole "inside the 3 stock RAM banks" "-t x $RM/memory@ac300000 reg 0 0xbc000000 0 0x100000"
dtb mpss-smaller "stock fixed reserved regions covered" "-t x $MPSS reg 0 0x8dc00000 0 0x9000000"
dtb ramoops-disabled "ramoops region as stock" "-t s $RM/ramoops@a9800000 status disabled"
dtb ramoops-zones-too-big "ramoops zones fit" "-t x $RM/ramoops@a9800000 console-size 0x300000"
dtb region-reusable "stay reserved" "$MPSS reusable"
dtb region-cma "stay reserved" "-t s $MPSS compatible shared-dma-pool;$MPSS reusable"
dtb region-restricted-pool "stay reserved" "-t s $MPSS compatible restricted-dma-pool"
dtb rmem-no-ranges "as the kernel reads it" "-d $RM ranges"
dtb rmem-size-cells-1 "as the kernel reads it" "-t i $RM '#size-cells' 1"
dtb ufs-other-compat "UFS host enabled as" "-t s /soc@0/ufshc@1d84000 compatible qcom,sm8250-ufshc qcom,ufshc jedec,ufs-2.0"
dtb pmic2-disabled "charger (programs" "-t s $PMIC2 status disabled"
dtb charger-adc-disabled "charger (programs" "-t s $PMIC2/adc@3100 status disabled"
dtb gauge-qup-disabled "fuel gauge (the hold" "-t s /soc@0/geniqup@ac0000 status disabled"
dtb wifi-regulators-disabled "Wi-Fi (remote access) can" "-t s /soc@0/rsc@18200000/pm8150l-rpmh-regulators status disabled"
dtb modem-disabled "modem (runs" "-t s /soc@0/remoteproc@4080000 status disabled"
dtb scm-disabled "SCM (the modem" "-t s /firmware/scm status disabled"
dtb wdt-sleep-clk-disabled "watchdog (hang recovery)" "-t s /clocks/sleep-clk status disabled"
dtb usb-glue-disabled "USB controller (gadget" "-t s $USB status disabled"
dtb usb-host-mode "peripheral mode" "-t s $USB/usb@a600000 dr_mode host"
dtb typec-enabled "Type-C port controller disabled" "-t s $PMIC2/typec@1500 status okay"
dtb pon-bootloader-1 "PON reboot modes" "-t x /soc@0/spmi@c440000/pmic@0/pon@800 mode-bootloader 1"
dtb battery-float-high "battery float voltage" "-t i /battery constant-charge-voltage-max-microvolt 4010000"
TCSR=$(printf %x "$(fdtget $B /soc@0/syscon@1fc0000 phandle)")
dtb dload-mode-deleted "download-mode cookie" "-d /firmware/scm qcom,dload-mode"
dtb dload-mode-offset-wrong "download-mode cookie" "-t x /firmware/scm qcom,dload-mode $TCSR 0x6100"
dtb dload-tcsr-moved "download-mode cookie" "-t x /soc@0/syscon@1fc0000 reg 0 0x1f60000 0 0x30000"
WDT=/soc@0/watchdog@17c10000 MSS=/soc@0/remoteproc@4080000 RSC=/soc@0/rsc@18200000
WIFIRM=$(printf %x "$(fdtget $B $RM/memory@8bc00000 phandle)")
dtb wdt-clocks-deleted "as needs.lock records" "-d $WDT clocks"
dtb wdt-reg-deleted "as needs.lock records" "-d $WDT reg"
dtb charger-io-channels-deleted "as needs.lock records" "-d $PMIC2/charger@1000 io-channels"
dtb modem-region-is-wifis "as needs.lock records" "-t x $MSS memory-region $WIFIRM"
dtb modem-region-deleted "as needs.lock records" "-d $MSS memory-region"
dtb wifi-ldo11-max-raised "as needs.lock records" "-t i $RSC/pm8150l-rpmh-regulators/ldo11 regulator-max-microvolt 3600000"
dtb bcm-voter-disabled "USB controller (gadget" "-t s $RSC/bcm-voter status disabled"
dtb unmodeled-iommu-map "watchdog (hang recovery) can" "-t x $WDT iommu-map 0 1 0 1"
dtb unmodeled-interrupt-map "watchdog (hang recovery) can" "-t x /soc@0/interrupt-controller@17a00000 interrupt-map 0"

echo "== tree"
cp -r $K $W/k
P=$(ls $W/k/patches/0003-*)
cp $P $W/p.bak
tree() { python3 ${KC2:-$KC} tree /src/linux-op7p $KERNEL_COMMIT $W/k/patches | expect "$1" "$2"; }
tree baseline ""
sed -i 's/limiting HS gear to G3 (was G%u)/limiting HS gear to G3 (was gear %u)/' $P
tree patch-0003-text-edited "patches applied verbatim"
cp $W/p.bak $P
sed -i '0,/^+\t\thost_params->hs_tx_gear = host_params->hs_rx_gear = UFS_HS_G3;/s//+        host_params->hs_tx_gear = host_params->hs_rx_gear = UFS_HS_G3;/' $P
tree patch-0003-whitespace-only "patches applied verbatim"
cp $W/p.bak $P
echo '/* extra */' >>$W/k/sm8150-oneplus-guacamole-op7p.dts
tree dts-differs-from-tree "op7p commit: our DTS"
cp $K/sm8150-oneplus-guacamole-op7p.dts $W/k/
sed 's/^RMEM_INERT = (/RMEM_INERT = ("shared-dma-pool", /' $KC >$W/kc
KC2=$W/kc tree region-compat-has-handler "no reserved-memory handler claims"
sed 's/, "remote_endpoint": "UNMODELED"}/}/' $KC >$W/kc
KC2=$W/kc tree fw-devlink-parser-unread "supplier parsers"
sed 's/"iommus": "#iommu-cells"/"iommus": "#iommu-cellz"/' $KC >$W/kc
KC2=$W/kc tree supplier-cells-differ "supplier parsers"

echo "== config"
cfg() { python3 $KC config $O/.config $W/f.config /src/linux-op7p | expect "$1" "$2"; }
cp $K/op7p.config $W/f.config
cfg baseline ""
echo 'CONFIG_OP7P_NOT_A_SYMBOL=n' >>$W/f.config
cfg fragment-unknown-symbol-n "op7p.config:"
cp $K/op7p.config $W/f.config
sed 's/^# CONFIG_QCOM_SCM_DOWNLOAD_MODE_DEFAULT is not set$/CONFIG_QCOM_SCM_DOWNLOAD_MODE_DEFAULT=y/' $O/.config >$W/dl.config
grep -q '^CONFIG_QCOM_SCM_DOWNLOAD_MODE_DEFAULT=y' $W/dl.config || echo 'CONFIG_QCOM_SCM_DOWNLOAD_MODE_DEFAULT=y' >>$W/dl.config
python3 $KC config $W/dl.config $W/f.config /src/linux-op7p | expect dload-default-on "forbidden CONFIG_QCOM_SCM_DOWNLOAD_MODE_DEFAULT"

echo "== firmware"
G=/out/firmware/guacamole FW=$W/fw0
cp -r $G $FW
fw() { # name, FAIL it must cause ("" = none), mutation run in the pack copy
  local name=$1 want=$2 mut=${3:-}
  rm -rf $W/fw; cp -r $FW $W/fw
  [ -z "$mut" ] || eval "$mut"
  python3 $KC firmware $W/fw $B | expect "$name" "$want"
}
M7=$W/fw/usr/lib/firmware/qcom/sm8150/oneplus7 B2=$W/fw/usr/lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin
fw baseline ""
fw modem-seg-missing "every modem segment" "rm $M7/modem.b00"
fw wlanmdsp-missing "wlanmdsp" "rm $M7/wlanmdsp.mbn"
fw mdt-corrupt "parses as ELF32-LE" "printf 'XXXX' | dd of=$M7/modem.mdt bs=1 seek=0 conv=notrunc status=none"
fw board2-truncated "board-2.bin parses" "head -c 100 $B2 > $W/b && mv $W/b $B2"
fw extra-unlisted "pack matches its MANIFEST" "touch $W/fw/rogue.bin"
rm -rf $W/fw $FW $W/b

echo "$miss missed"
[ $miss = 0 ]
