# M2 static gate review record (tools/kcheck + board DTS + patches + config)

Scope: static gate only. kcheck refuses a bad DTB/tree/config at build time; it proves
nothing that happens after power-on. Runtime proof (PON reboot lands in fastboot,
dmesg `charge limits: float=`, `limiting HS gear to G3`, rmtfs phys_addr, daemon band)
is M5, on the device. Reviews: round 1 `~/op7p-build/out/m2-second-opinion.txt` (45 lines),
round 2 `~/op7p-build/out/m2-fix/second-opinion.txt` (75 lines),
round 3 `~/op7p-build/out/m2-fix2/second-opinion.txt` (76 lines).
Status as of 2026-12-04 night: `build.sh config` 99 ok 0 failed
(release 6.17.0-sm8150-op7p-3012f983), `kcheck-neg.sh` 45 rows, 0 missed.

## Round 1

| # | Claim | Verdict | Evidence | Fix | Neg row |
|---|-------|---------|----------|-----|---------|
| C1 | rmtfs_mem hardcoded 0xf2901000, phone uses 0xfa501000; kcheck ignores dynamic node | Confirmed (address, guards); corruption mechanism rejected | rmtfs daemon hands the modem phys_addr; live FDT/uio0 0xfa501000 | /delete-node &rmtfs_mem + memory@fa500000 0x202000 + qcom,use-guard-pages | rmtfs-at-f2901000, rmtfs-no-guard, rmtfs-no-vmid |
| C2 | kcheck proves coverage, never disjointness or oversize | Confirmed | code logic review | pairwise-disjoint, inside-stock-RAM, exact-use checks | tz-overlaps-next, region-in-ram-hole, mpss-smaller |
| C3 | 4.0 V float unproven against 70 % | Confirmed | PATCHES.md: "4.0 V until measured" | measured 2026-12-04, see Float | battery-float-high |
| C4 | UFS HS-G3 cap keys on unverified compat | Rejected (DTB has qcom,sm8150-ufshc); blindness fixed | DTB compatible | UFS compat check | ufs-other-compat |
| W1 | PON mode-bootloader presence-only; rescue unproven | Statically correct; runtime open (M5) | stock store-hard-reset-reason; mainline writes 2<<1 to 0x8F | PON mode-bootloader 2 / mode-recovery 1 value check | pon-bootloader-1 |
| W2 | tree checks marker strings only, no external pin | Weakness confirmed; external pin rejected (patch files in git are the pin) | marker-kept-in-comment mutation passed | subject + patch-id --verbatim per position, op7p commit byte-for-byte | patch-0003-text-edited, patch-0003-whitespace-only, dts-differs-from-tree |
| W3 | stock FDT freshness unverified | Rejected | stock FDT byte-identical to live (sha256 1a1bf581) | none | none |
| W4 | ramoops zones unchecked; overflow beyond 0x400000 passes | Gap confirmed | code logic review | region equality + zones-fit checks | ramoops-disabled, ramoops-zones-too-big |
| W5 | Type-C disable unverified | Rejected | typec disabled in pm8150b.dtsi | explicit Type-C-off check | typec-enabled |
| S2 | GPT path, forbid modem/Wi-Fi =y, DTB compat + PON value | Already covered | existing checks | none | none |
| S3 | probe should default to inhibited charging | Rejected | probe must enable charging (a dead daemon must not leave the cell uncharged); the float is the hardware cap | none | none |

## Round 2

| # | Claim | Verdict | Evidence | Fix | Neg row |
|---|-------|---------|----------|-----|---------|
| C1 | charger liveness uses okay() (own node); disabling pmic@2 kills the probe but passes | Confirmed | ancestor-disable mutation passed; charger under pmic@2, PON under pmic@0 | NEEDED + Fdt.needs/unmet: transitive walk over ancestors, interrupt parents, fw_devlink suppliers | pmic2-disabled, charger-adc-disabled, gauge-qup-disabled, wifi-regulators-disabled, modem-disabled, scm-disabled, wdt-sleep-clk-disabled, usb-glue-disabled |
| C2 | markers presence-only; commit==file with no external pin | Weakness confirmed; external pin rejected (same reason as R1 W2) | marker-kept-while-logic-dead mutation passed | same as R1 W2 | patch-0003-text-edited, patch-0003-whitespace-only, dts-differs-from-tree |
| W1 | watchdog uses okay(), not enabled() | Confirmed (same class as C1) | code review | enabled() walk | wdt-sleep-clk-disabled |
| W2 | gauge + bus, Wi-Fi check own node only | Confirmed (same class as C1) | code review | enabled() incl. ancestors | gauge-qup-disabled, wifi-regulators-disabled |
| W3 | region identity is (base,size,no-map); reusable/compat ignored | Confirmed as suspicion | of_reserved_mem.c:588-594 (a failing handler releases the region) | RMEM_INERT allowlist (fails closed); tree check on RESERVEDMEM_OF_DECLARE; /reserved-memory form check | region-reusable, region-cma, region-restricted-pool, region-compat-has-handler, rmem-no-ranges, rmem-size-cells-1 |
| W4 | ramoops enabled/okay not checked | Rejected | region coverage already FAILs a disabled ramoops | none | ramoops-disabled (existing) |
| W5 | PON values static only, no runtime proof | Open, M5 | brief admits planned | none yet | none yet |
| W6 | op7p.config CONF lines skip the symbol check | Confirmed | code review | real-symbol check for =n lines too | fragment-unknown-symbol-n |
| + | USB mode not pinned (own hardening, no claim) | Fixed | code review | peripheral-mode check | usb-host-mode |
| - | cache skip, linux,phandle suggestions | Rejected | fails closed / unnecessary | none | none |

## Round 3

| # | Claim | Verdict | Evidence | Fix | Neg row |
|---|-------|---------|----------|-----|---------|
| C1 | deleting a required consumer property (wdt clocks, charger io-channels) shrinks the walked closure and passes | Confirmed | qcom-wdt.c:232 (clocks = sleep_clk); qcom_smbx.c:1285-1292 (usbin_v/usbin_i io-channels) | tools/build/kernel/needs.lock (kcheck lock <dtb> pins every property of every node the NEEDED walks reach, phandles as paths); kcheck dtb takes it as 3rd argument | wdt-clocks-deleted, wdt-reg-deleted, charger-io-channels-deleted |
| C2 | memory-region repointed at another stock region (or deleted) passes stock_exact | Confirmed | evidence D:113; memory-region resolved at probe | needs.lock (same) | modem-region-is-wifis, modem-region-deleted |
| W1 | unmet demands ancestors okay incl. /reserved-memory, but the kernel checks child own-status only | True; kept, fails closed | of_reserved_mem.c:263, of/platform.c:161 | none (strictness is fail-closed) | none |
| W2/W3 | iommu-map, interrupt-map, remote-endpoint unfollowed | Latent; UNMODELED (no map-using path in the walked set) | property.c's 40 supplier parsers | tree check against the 40 parsers; explicit UNMODELED markers | unmodeled-iommu-map, unmodeled-interrupt-map, fw-devlink-parser-unread, supplier-cells-differ |
| W4 | code requires 4 Wi-Fi supplies, driver bulk_gets 5 | Rejected | stock powers WCN3990 from ch0 only; the 5th is a dummy regulator (core.c:2233) | none | none |
| W5 | missing #cells FAILs unresolvable, maybe false positive | Rejected | consumers are strict (clk.c:5235) | none (fail-closed) | none |
| W6 | ramoops uses okay, not enabled | Rejected | the kernel's own rule (platform.c:161) | none | none |
| + | qcom,bcm-voters, gpio-ranges, monitored-battery unfollowed (own review) | Fixed | code review | supplier edges added | bcm-voter-disabled, wifi-ldo11-max-raised |

## Float

Measured 2026-12-04 night: the cell rests at 4009-4011 mV at 70 % (0 mA, ~50 min after
the hold engaged; the Mac minute-logger died at 22:32, so the 22:42-22:44 window it was
meant to capture is empty and the value comes from direct voltage_now reads at ~23:00).
Rounded down to 10 mV: 4000000, which the DTS already carried, so the value stands and
only the comment records the measurement. kcheck's upper bound is now that measured
value (3.60-4.00 V); 10 mV above it FAILs. needs.lock regen is byte-identical
(comment-only DTS change), so no lock change was needed.
