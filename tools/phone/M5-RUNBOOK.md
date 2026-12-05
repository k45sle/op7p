# M5 runbook: first Linux boots on rop7p (owner home, 2026-12-05)

Revised 2026-12-05 06:20 after attempt 1: U-Boot runs from slot a (boot_a = U-Boot, dtbo_a erased, active a);
slot b keeps Android + the stack untouched; return = `fastboot --set-active=b`. Owner home and approved
(2026-12-05); the night music on the phone may stop.

Why (attempt 1, 06:06 and 06:13): `fastboot boot` U-Boot from slot b answered "Booting OKAY" but ABL never
handed off (the fastboot USB device stayed up 60 s; /boot/failures untouched since mkfs). ABL applies the active
slot's dtbo to the image's DTB: all 10 dtbo_b overlays carry board-id 8/0 and every one fails on our U-Boot DTB
(`fdtoverlay`: FDT_ERR_BADOFFSET, no __symbols__). Upstream (doc/board/qualcomm/board.rst:146) and the kit's
flash-uboot.ps1 erase dtbo first; dtbo_b cannot go (Android needs it). Slot a's boot chain (xbl, abl, tz,
hyp, aop, devcfg, modem, dsp, bluetooth, dtbo ...) is byte-identical to slot b's; only boot and vbmeta
differ. A one-shot `fastboot boot` from slot a would send any reset into slot a's stale LineageOS boot
(boot loop: slot a is marked successful, so ABL never falls back to b); with U-Boot on boot_a every reset
lands in U-Boot (the M7 layout).

## State before
- OnePlus 7 Pro, LineageOS 24.0 userdebug, active slot _b (Android). ABL retry counters: slot b 6, slot a 5.
- system_a = sda13 (8:13), 3640655872 bytes, unmounted, slot a's old system (not needed: rollback for slot a
  is the official LineageOS zip). system_b = sda14 mounted as /system.
- Partition snapshot 4bb02d6b (boot chains of both slots, firmware, persist, modemst) recorded on m1 (location
  not found 2026-12-05); fresh copies of boot_a 47881a6972a6, dtbo_a ccd8e4a40041, vbmeta_a 36b8c1d229e7 in
  ~/op7p-build/out/m5-diag (SHA256SUMS). ABL: slot a successful=yes retry 5, slot b successful=yes retry 6.
- USB from m1, adb authorized; fastboot on m1 (/opt/homebrew/bin/fastboot).
- Battery held at 66-70 % by tools/phone/battery-hold.sh under Android. Linux has only the DT float
  voltage backstop (M2 measured) during M5; we watch capacity and stop at 75 %.

## Steps
1. Pre-flight: `adb reboot bootloader`; `fastboot devices` lists the phone; `fastboot getvar current-slot` = b;
   `fastboot reboot`; adb back within 3 min; stack sites answer.
2. Deploy image: `tools/build/deploy-image.sh` = packaged rootfs f495026241c96218 (M4 green) + iwd profile
   from the Keychain. zstd copy pushed with `adb push` to /data/local/tmp, then
   `tools/phone/write-system-a.sh` in the chroot: refuses unless slot _b, PARTNAME system_a, exact size,
   unmounted (PID 1 and self mountinfo, /proc/mounts, no holders); checks the decompressed stream size and
   sha256 before writing; dd conv=fsync; drops caches; reads back the sha256.
3. Pinned host key: the image's ssh_host_ed25519 public key is in m1 known_hosts as alias rop7p-linux
   (ssh config hosts rop7p-usb = 192.0.2.1, rop7p-lan, StrictHostKeyChecking yes).
4. Boot (from Android): `adb reboot bootloader`; `fastboot erase dtbo_a`;
   `fastboot flash boot_a ~/op7p-build/out/uboot/8bbb1c5d3069bf03/u-boot-op7p.img`; `fastboot --set-active=a`;
   getvar current-slot = a, record slot-successful:a and slot-retry-count:a; `fastboot reboot` while logging
   USB enumeration every 0.25 s (ABL fastboot device -> gone -> NCM gadget = handoff happened).
   ABL slot a -> U-Boot: scsi scan, bootcount bump in /boot/failures on system_a, watchdog armed (30 s),
   extlinux main -> Image.gz + our DTB, root=PARTLABEL=system_a.
5. Watch: macOS sees a CDC-NCM interface (DHCP 192.0.2.2-11); `ssh rop7p-usb`; the FIRST command is
   `od -An -tx1 /boot/failures` (boot-ok zeroes it 2 min after boot; expect bd 01 01 01 = magic, version,
   count 1, upgrade_available: proves the bootcount target is system_a). If no USB network in 5 min: look for the phone on the LAN (iwd joins SP500) via arp; if neither
   within 10 min: owner holds Vol Up + Vol Down + Power -> ABL fastboot -> `fastboot --set-active=b`;
   `fastboot reboot` -> Android; there `debugfs -R "cat /boot/failures"` on sda13 (count 1 = U-Boot ran and
   the failure is in extlinux/kernel/network; count 0 = no handoff) and read pstore.
6. Boot 1 checks (M5 done-when), non-destructive: Wi-Fi joins and holds 30 min under load (ath10k no crash);
   dmesg `limiting HS gear to G3`; charger + fuel gauge + inhibit (dmesg `charge limits: float=` equals DT float);
   rmtfs phys_addr 0xfa501000; thermal zones sane; RAM used; boot-ok zeroed /boot/failures after 2 min.
   Linux battery: stop at 75 %. Then a clean `reboot` -> ABL slot a -> U-Boot -> Linux again (count 0 -> 1).
7. Watchdog: `sysctl -w kernel.panic=0 kernel.sysrq=1`; `echo s > /proc/sysrq-trigger; echo u > /proc/sysrq-trigger` (sync +
   remount ro, so U-Boot's next ext4 write meets a clean journal); `echo c > /proc/sysrq-trigger`; nobody pets
   the hardware watchdog -> reset within 30 s -> ABL slot a -> U-Boot -> Linux back over USB = pass.
8. Return: `reboot bootloader` from Linux lands in ABL fastboot (PON mode-bootloader; else owner key combo);
   `fastboot --set-active=b`; getvar current-slot = b; `fastboot reboot` -> Android on slot b.
9. After: in Android, `e2fsck -fn` system_a (if not clean: `e2fsck -p` then `-fn`) and `e2fsck -fn` system_b;
   stack sites up, battery-hold running; delete ~/op7p-build/out/deploy (Wi-Fi secret); record results in
   PLAN.md M5 row and commit. State left: boot_a = U-Boot, dtbo_a erased, active b (an ABL fallback to slot a
   now lands in U-Boot/Debian instead of a broken Android).

## Risks I see
- U-Boot has not yet run on this hardware. A hang before it arms the watchdog, or a Linux that never reaches
  the network, needs the owner's key combo (Vol Up + Vol Down + Power) to reach fastboot: slot a is marked
  successful, so ABL will not fall back to b on its own.
- vbmeta_a no longer matches boot_a: unlocked device -> orange-state notice only (the kit flashes boot_a/b the
  same way).
- U-Boot writes /boot/failures on journaled ext4 at every boot. After a real crash (unreplayed journal) that
  write can conflict with Linux's later journal replay. Step 7 avoids it with sysrq u; M7 must move the
  bootcount off a journaled filesystem (finding for M7).
- Linux battery: no hold daemon yet; float voltage in DT caps charge.

## Pause 2026-12-05 10:03 (owner leaving; stack restored)
- Wi-Fi load: 14 of 30 min done (09:44-09:58), 80/80 pings, ~2.5 GB streamed, no ath10k crash: partial pass; finish the remaining time on the next boot.
- Step 8 return done early: `systemctl --reboot-argument=bootloader reboot` (NOT `systemctl reboot bootloader`: this systemd says "Too many arguments") -> ABL fastboot in 8 s -> set-active b -> Android adb in 18 s, boot_completed 10:00:32, stack all up 10:00:59, 6 sites 200/302, Panel 200 over tailnet.
- Left as is: boot_a = DIAG U-Boot (production image not flashed yet), system_a still holds t1-t4/diag confs + Image.diag.gz.
- Resume at handoff Next step 2 (flash production U-Boot to boot_a, set-active a), then steps 3, 7, 8, 9 (owner home for step 7).

## Staged 2026-12-05 10:40 (from Android, no Linux boot)
- Cause of the crashdump hangs found: the boot firmware arms a download-mode cookie (TCSR 0x1fd3000) and our DTB
  gave qcom_scm no way to clear it (`qcom,dload-mode` missing; the SCM-call fallback does not clear it on SM8150).
  Kernel d99d5ea0 adds the TCSR node + property (kcheck requires it). With the cookie cleared at probe, a panic or
  a watchdog bite should reset normally instead of sitting in 05c6:900e.
- system_a: main DTB = d99d5ea0's (Image.gz stays 3012f983, same code); rescue keeps the proven 3012f983 DTB;
  Image.diag.gz, ramoops.bin and diag/t1-t4 confs deleted; e2fsck -fn clean (put-boot-files.sh with RM).

## Next window (owner home, daytime; stack down about 40 min)
1. Android: stack 6/6 up, battery <= 70 %. `adb reboot bootloader`; `fastboot getvar current-slot` = b.
2. `fastboot flash boot_a ~/op7p-build/out/uboot/3a9b1c93e28b2f2a/u-boot-op7p.img` (sha256 6375e195...);
   `fastboot --set-active=a`; record `fastboot getvar slot-successful:a` (reconciles PLAN.md L102 vs M5-RUNBOOK.md L14)
   and `getvar slot-retry-count:a`; `fastboot reboot`. Pass: `ping 192.0.2.1` within
   60 s with no oem run (production U-Boot autoboots extlinux main).
3. `ssh rop7p-usb`: `od -An -tx1 /boot/failures` = bd 01 01 01; `dmesg | grep -i scm` has no "download mode"
   error; `cat /sys/module/qcom_scm/parameters/download_mode` = off. Start the Wi-Fi load (16 min still owed)
   and during it: `cat /sys/class/power_supply/*/charge_behaviour`, write `inhibit-charge` to the charger's,
   expect status Not charging and current ~0 within a minute, write `auto` back (the M6 hold daemon needs this).
   Mandatory power-budget check (10-15 min, charge_behaviour=auto on USB power, Wi-Fi under load): watch
   capacity, status, and current_now over 10-15 min to verify the 500 mA USB input limit powers phone + lit OLED
   + Wi-Fi without slowly draining the battery (record start/end capacity and current_now; a steady fall means
   the budget fails and M6 must assume a higher-current supply).
4. After 2 min: /boot/failures = bd 01 00 01. `systemctl reboot` -> back over USB, count 1 then 0 again.
5. Panic path (7a): `sysctl kernel.sysrq=1`; `echo s >/proc/sysrq-trigger; echo u >/proc/sysrq-trigger;
   echo c >/proc/sysrq-trigger` (kernel.panic=10 from PANIC_TIMEOUT). Note: s + u remounts system_a read-only
   so U-Boot sees a clean ext4 journal — this hides the dirty-journal ext4 bug a real power loss hits when
   U-Boot writes /boot/failures (tracked for M7 unjournaled /boot). Pass: back over USB within ~90 s;
   /sys/fs/pstore or /var/lib/systemd/pstore holds the panic log (record either way).
6. Watchdog path (7b): `sysctl kernel.panic=0 kernel.sysrq=1`; sysrq s, u, c as above (s + u remounts
   system_a read-only so U-Boot sees a clean ext4 journal — this hides the dirty-journal ext4 bug a real
   power loss hits when U-Boot writes /boot/failures; tracked for M7 unjournaled /boot). Nothing pets the
   hardware watchdog (systemd armed it for 30 s) -> bite -> back within ~2 min = pass.
   If 5 or 6 shows a black screen and `ioreg -p IOUSB` lists 05c6:900e: the cookie fix failed. Owner holds
   Vol Up + Vol Down + Power until fastboot; record it; `fastboot --set-active=b`; `fastboot reboot`.
7. Return: `systemctl --reboot-argument=bootloader reboot` -> ABL fastboot -> `fastboot --set-active=b` ->
   `fastboot reboot` -> Android. Then step 9 above (e2fsck -fn system_a, stack 6/6, cleanup deploy/, PLAN row):
   `rm -rf ~/op7p-build/out/deploy/` (deletes the 3.4 GB image holding the Wi-Fi secret) then
   `test ! -e ~/op7p-build/out/deploy`.
   After a pass, copy the d99d5ea0 DTB to the .rescue name too (both entries then carry the fix).

## Result 2026-12-05 12:22 (M5 PASS)
1. Pre-flight: stack 6/6 up (200/302), battery 69 % (`battery-hold.sh` running), `current-slot: b`.
2. Flashed `u-boot-op7p.img` (`6375e195`) to `boot_a`; `set-active=a` -> `slot-successful:a: no`,
   `slot-retry-count:a: 7` (reconciles PLAN.md L102); autobooted with no `oem run`, `ping 192.0.2.1` OK in 17 s.
3. `/boot/failures` = `bd 01 01 01`; `dmesg | grep -i scm` clean (no download-mode error);
   `qcom_scm/parameters/download_mode` = `off`. Wi-Fi 5 GHz (SP500) 16 min load: +4049 MiB RX, +39 MiB TX,
   96/96 pings (0 % loss), 0 ath10k crashes (30/30 min total across boots). `charge_behaviour=inhibit-charge` ->
   `Not charging` / `0` mA within 10 s (held 60 s), restored to `auto`. 15 min power-budget check under Wi-Fi
   load (`charge_behaviour=auto`, USB `input_current_limit=1500000`): capacity 69 % -> 69 % (0 drain, `bat_i`
   0 to -13 mA around 4.015 V float cap).
4. `/boot/failures` = `bd 01 00 01` at 2 min; clean `systemctl reboot` back over USB in 19 s (`01` -> `00` at 132 s).
5. Panic path (7a, `kernel.panic=10`, sysrq s/u/c): back over USB in 30 s, no `05c6:900e` hang; `/sys/fs/pstore`
   and `/var/lib/systemd/pstore` empty.
6. Watchdog path (7b, `kernel.panic=0`, sysrq s/u/c, 30 s WDT): back over USB in 42 s, no `05c6:900e` hang,
   `/boot/failures` = `bd 01 02 01`, battery 69 %.
7. Copied `sm8150-oneplus-guacamole-op7p.dtb` (`5b65b9be`) to `.rescue.dtb`; returned via
   `systemctl --reboot-argument=bootloader reboot` (fastboot in 9 s) -> `set-active=b` -> Android (`boot_completed=1`
   in 24 s). `e2fsck -fn` rc=0 on both `system_a` and `system_b`; stack 6/6 up; `battery-hold.sh` running (69 %);
   `~/op7p-build/out/deploy/` removed and verified absent.
