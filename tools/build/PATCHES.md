# Kernel patch review (M1, M2), tree v6.17.0-sm8150 @ 379d8fe3

The kept patches live in `tools/build/kernel/patches/0001-0015`. `tools/build/kernel/build.sh` applies them
in that order with `git am` onto the pin in the worktree `/src/linux-op7p`, then adds the board DTS and the
config fragment as one more commit (re-done whenever the hash of those inputs changes). `tools/kcheck tree`
checks that exactly these patches (by subject) and that commit sit on the pin, that the key code markers
(HS-G3 cap among them) are present and that the tree is clean. Every patch carries
its source's code changes verbatim (changed lines compared 2026-12-04; only the format-patch headers and
hunk offsets differ). Sources: nura `device/testing/linux-postmarketos-qcom-sm8150` @ 5b2241bb (it has only
0001-0024: no 0048/0049), kit `patches-kernel` @ 677763d1, sm8150-mainline `sm8150/6.17-wifi-fix` @ c22201bb.

| Ours | Source | Verdict | Why |
|---|---|---|---|
| - | nura 0002 enable-ufs | drop | patches `sm8150-xiaomi-cepheus.dts`, not guacamole (shared pmOS package); guacamole UFS nodes are in `sm8150-oneplus-common.dtsi` |
| - | nura 0003 fix-llvm-build | drop | LLVM fix for a touchscreen driver; we build with GCC, headless |
| 0001 | nura 0006 i2c-qcom-geni FIFO | keep | SE-DMA wedges at >= 32 bytes on SM8150; FIFO only costs CPU |
| 0002 | nura 0009 ath10k skip quiet mode | keep | WCN3990 firmware crashes on quiet mode (thermal throttling path) |
| 0003 | nura 0010 ufs-qcom HS-G3 cap | keep, required | HS-G4 loses writes on SM8150; match on `qcom,sm8150-ufshc`; `tools/kcheck` refuses a tree without it |
| 0004 | nura 0011 smbx SMB5 limits | keep, required | unpatched driver programs PM8150B float voltage and charge current with PMI8998 scaling (about 4.8 V and 3.9 A for 4.4 V / 1.95 A, computed, not measured); patch reads both from the DT battery node, range-checks, rounds down, charging off while configuring |
| 0005 | nura 0012 bq27xxx Full only while supplied | keep | our DTS uses the bq27411 gauge with the charger as its supplier |
| 0006-0008, 0010 | nura 0018, 0019, 0020, 0022 smbx | keep | USB3 SDP 900 mA; ICL property; PD voltage window; follow Type-C/PD current, never below 500 mA (0006, 0008, 0010 need 0004 first) |
| 0009, 0011, 0012 | nura 0021, 0023, 0024 pmic-typec | keep | PD voltage steps no longer look like a detach; 0011 is logging only |
| 0013 | kit 0105 smbx charge_behaviour | keep | `inhibit-charge` clears CHARGING_ENABLE_CMD; probe re-enables, so the battery daemon must set it after boot |
| 0014 | sm8150-mainline c22201bb, revert of upstream c256a94d "ath10k: shutdown driver when hardware is unreliable" | keep | upstream shuts ath10k down after repeated failed recoveries; WCN3990 firmware crashes recur, and a driver that has given up needs a reboot. With the revert it keeps recovering; the planned network watchdog (PLAN.md, Risks) is the backstop |
| 0015 | nura 0004 drm-msm-enable-native-guacamole-dsc-panel (driver hunks only) | keep (M5b) | Samsung OnePlus DSC command-mode panel driver + dsi_host/drm_dsc.h 2-slice-per-packet support; DT hunks omitted (display nodes added in board DTS, fb_mem kept, touchscreen left off) |

M5b display notes: `panel_avdd_1p8` omits `regulator-boot-on`, `panel-samsung-oneplus-dsc` asserts reset at probe (clearing ABL's frozen splash at boot without a prior DCS sleep-in), and `mdss` in `sm8150.dtsi` carries `DISP_CC_MDSS_CORE_BCR`.

Board DT (was open at M1): `tools/build/kernel/sm8150-oneplus-guacamole-op7p.dts` enables `pm8150b_charger`
with a `simple-battery` node (0004 needs it to probe) and adds the bq27411 gauge on i2c8 at 0x55, read-only
(no `monitored-battery`, so its data memory is never written). The float voltage there, 4.0 V, is the
hardware backstop for the 70 % cap until the cell's voltage at 70 % is measured.
