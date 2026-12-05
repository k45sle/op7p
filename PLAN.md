# op7p plan: Debian 13 on a mainline kernel

Goal: turn a spare OnePlus 7 Pro into a media server that is easy to control and update remotely, light
on RAM and fast. Any OS was allowed. Android, LineageOS, Kali and NetHunter are not needed, and the
phone stays on power.

Done when: the stack runs on Debian 13 with our mainline kernel, all six sites and the admin panel come
back unaided after a reboot, OS and apps and kernel update with rollback, backups are nightly and
restore-tested, and a failure raises an alert. Every slice ends with the check recorded in its commit.

## Why the platform changed

- On Android the framework and apps held about 3 GB RSS of the 7.6 GB. The whole stack needs about
  1.3 GB, and a mainline Debian base needs about 0.2 GB.
- The Android 4.14 kernel cannot run containers: no PID, IPC or user namespaces, no SysV IPC. Our own
  mainline kernel can, so the apps run as upstream images under Podman, the usual way.
- The first verdict against mainline rested on a wiki page for kernel 6.2-rc3 that listed Wi-Fi as
  broken. The community tree `sm8150-mainline/linux`, branch `sm8150/6.17`, has a device tree for this
  phone with modem and Wi-Fi enabled, plus the PM8150B charger (`qcom_smbx` with charge disable) and
  the fuel gauge. Three independent 2026 projects report working Wi-Fi, charging with a limit and USB
  networking on this model. Each item was checked on this phone before anything was wiped (M5).

## Target

```
stock ABL (unlocked) -> U-Boot (upstream) -> extlinux on system_a -> Linux 6.17-sm8150 (our build)
Debian 13 arm64, headless
  systemd, sshd, iwd + systemd-networkd, chrony, zram, watchdog
  qrtr, rmtfs, pd-mapper, tqftpserv          modem DSP services that Wi-Fi needs
  Podman + quadlets                          aiostreams, aiometadata, crosswatch, music-assistant
                                             upstream images, auto-update with health rollback
  host packages                              PGDG postgresql-18 (the data is PG18), redis-server,
                                             nginx, cloudflared, tailscaled, cockpit + cockpit-podman
  op7p CLI                                   status, update, rollback, backup, doctor
  battery care                               70 % cap via a device tree float-voltage backstop plus
                                             a hold daemon on the charger's charge_behaviour

Disks after the cutover:
  system_a  3.4 GiB ext4     /boot (kernels, DTBs, extlinux) + rescue OS
  userdata  232 GiB btrfs    root and data subvolumes, zstd, checksums, snapshot before each upgrade
  boot_a    U-Boot           default entry: main system
  boot_b    U-Boot           default entry: rescue OS (ABL's fallback lands here, never a dead Android)

Boot safety: U-Boot arms the hardware watchdog before Linux starts. Its bootcount falls back to the
previous kernel and then to rescue, and a health check marks a boot good (bootcount reset, `qbootctl -m`).
Before the cutover Linux runs only from a one-shot `fastboot boot` of U-Boot from m1 over USB: no slot
is switched, slot b keeps Android and the stack, and any reset returns to Android.
```

## Slices

| Slice | Work | Done when |
| --- | --- | --- |
| S2a done | Seed snapshot: stack data and secrets, raw device partitions (persist, modemst, fsg, boot chains, firmware) into restic on m1 | sha256 of the phone matches restic, `pg_restore` and SQLite checks pass, `restic check --read-data` clean (2026-12-04) |
| M1 done | Build box on m1: arm64 Debian builder in Docker, pinned and hash-checked sources (kernel tag tarball, U-Boot commit, guacamole_nura ref), patch subset reviewed and recorded | builder runs, every source matches its pin in `tools/build/sources.lock` (kernel 379d8fe3, u-boot 62c9805d, nura 5b2241bb, kit 677763d1), review in `tools/build/PATCHES.md` |
| M2 done | Kernel: reviewed patches (UFS on with HS-G3 cap, ath10k, smbx charger and charge inhibit, fuel gauge, type-C, watchdog), server config (namespaces, cgroup v2, btrfs, nftables, WireGuard, zram, BBR, ramoops/pstore, USB gadget NCM/ECM, no camera or audio or GPU) | `tools/kcheck` passes on the built config; Image, DTB and modules build: 6.17.0-sm8150-op7p, 15 patches plus board commit, GCC 14.2, 0 compiler warnings, Image.gz 9.6 MiB, 586 modules, sha256s in its MANIFEST; review rounds 1-3 in `tools/build/kernel/REVIEW.md` |
| M3 done | Firmware read from the phone itself, packaged outside git (`tools/build/firmware/pull.sh` and `pack.sh`), MAC addresses read for the DTB | the pack holds modem plus 30 modem segments, wlanmdsp, modem_pr, the ath10k board file with 34 boards, VERSIONS and MANIFEST sha256; `kcheck firmware` 11 of 11 pass |
| M4 done | U-Boot and DTB (msm-id, stock reserved-memory map, MACs, ramoops) as an ABL boot image, with the watchdog armed and a bootcount fallback; Debian rootfs for `system_a` with USB gadget network, sshd, iwd | images build and static checks pass (fstab, units, firmware paths, extlinux LINUX+FDT, bootcount record, watchdog): `uboot/build.sh` asserts USE_PREBOOT, WDT_QCOM and WATCHDOG_AUTOSTART, `rootfs/build.sh` produces `system_a` at 3640655872 B, `e2fsck` clean, U-Boot sandbox at the pin read, bumped and wrote `/boot/failures` on the real image; OS 546 MiB plus seed 337 MiB is 25 % of the slot |
| M5 done | Hardware gate on the real phone, one-shot and slot-a boots | Wi-Fi held 30 min under load (+4049 MiB RX, 96/96 pings, 0 ath10k crashes), UFS at HS-G3 with a clean fsck, `charge_behaviour=inhibit-charge` gives `Not charging` and 0 mA in 10 s, 15 min power budget on USB held 69 % to 69 %, `qcom_scm` `download_mode=off`, panic reset back in 30 s and watchdog reset back in 42 s with no `05c6:900e` hang, clean reboot back in 19 s, return to Android with the stack 6/6 up |
| M5b done | Status card: msm DPU/DSI plus a panel driver from guacamole_nura patch 0004 (reference only, read and applied by us), screen off by default, a power press shows sites up n/6, battery, temp and IP for 30 s, position shifted each time | kernel booted in 17 s with `panel-samsung-oneplus-dsc` at 60 Hz and 0 DRM or backlight errors, panel `disabled/Off` after boot, `--show 5` lit it and it returned to off, idle `VmRSS` 1368 kB, a listener on `127.0.0.1:2370` flipped the card 0/6 to 1/6 and back, and `panel/oled-status-card.png` is the live card captured through the daemon's own `--screenshot` path at 1440x3120, cropped to 1032x776, with the WLAN, tailnet and USB addresses replaced by RFC 5737 and RFC 6598 placeholders (the capture matches the raw frame pixel for pixel everywhere else); the physical power-key press and a photo of the lit panel are still open |
| M6 done | Trial: the stack on Linux by slot-a boot, with Music Assistant replacing Meld and AirMusic; host packages for infra; Podman Quadlets on loopback for the four apps; one idempotent `tools/stack/install.sh` (`--target chroot`, `twin`, `phone`); the panel ported to systemd and Podman plus the `op7p` CLI | Docker twin green on the rebuilt rootfs (verify 7/7, sites 9/9: six sites at HTTP 200, panel live action 202 to ok, `op7p doctor` exit 0, 0 failed units), Quadlet `HealthCmd` quoting fixed across all four, installer passes a second run, then 24 h on the phone with every panel button working |
| M7 done | Cutover: userdata to btrfs with btrfs-progs, root and data moved, `system_a` becomes `/boot` plus rescue, `qbootctl -m 0` persisted in boot-ok | `sda19` (226.8 GiB) formatted btrfs with `@`, `@data`, `@snapshots` and `compress=zstd:3`, root and `/var/lib/op7p` migrated, `/mnt/system_a/boot` bind-mounted on `/boot`, 2.1 GiB freed on `system_a`, slot a marked successful, Music Assistant live, 1080p stream at 50-65 Mbps with 4.8 GB RAM free (2026-12-05) |
| M8 done | Updates and rollback: `op7p-daily-update.timer` at 04:00 runs `op7p daily-update` through `runner.sh`: read-only btrfs snapshot with 7 kept, `podman auto-update` across the four Quadlets with health rollback, unattended-upgrades for Debian security plus cloudflared and tailscale, then `op7p doctor` | a live run created a read-only snapshot, installed 5 Debian security updates and passed doctor; an isolated `op7p-rbtest` with a broken image rolled back by itself; both manual and scheduled runs log to the dashboard |
| M9 done | Backups and alerts: `op7p-backup.timer` at 03:30 runs restic to `/var/backups/op7p/restic` (7 daily, 4 weekly, 3 monthly), `op7p restore-test` checks restic, `pg_restore --list`, SQLite integrity and env files, m1 pulls a copy at 03:45, and `op7p-watchdog.timer` checks health, battery temp and level every 5 min | backup in 3 s at 102 MB, restore test passes, m1 pull synced, a stopped site fired the fail ping, the alert and the recovery message (2026-12-05) |
| M10 done | Acceptance: reboot test, runbook, recovery to Android, second opinion | a clean reboot returned SSH in 40 s, `op7p doctor` 10/10 green (six sites, tunnel with 4 edge connections, Music Assistant, panel, disk 93 % free, 0 failed units), the three btrfs subvolumes mounted, Tailscale Serve up unaided, four timers active, dead-man switch live |

## Risks

| Risk | Mitigation |
| --- | --- |
| UFS at HS-G4 silently corrupts writes on this phone | The kernel caps it at HS-G3, `tools/kcheck` refuses a kernel without the cap, and btrfs checksums expose anything that slips through |
| The ath10k Wi-Fi firmware crashes | A community revert keeps ath10k recovering, a network watchdog and an alert report it, and the USB gadget network is the way back in |
| A hang after the boot menu | M5 kernels stay headless, the status card adds msm DRM only after M5 passed and its fallback kernel is headless, the watchdog armed by U-Boot resets, and before M7 any reset returns to Android |
| A hang before the watchdog is armed | Only a long press helps, so first boots and the hang test happen with the owner present, and pstore keeps the log |
| ABL retry counters | No slot switch before M7. After it the health check marks slot a successful and ABL's fallback goes to the rescue U-Boot on `boot_b` |
| No RTC | chrony plus fake-hwclock, and TLS services wait for time sync |
| The phone was also the house music player | M5 boots ran in daytime with the owner home, M6 added Music Assistant before M7 removed Android, so music works on Linux |
| Always on the charger | 70 % cap at all times: the hold script on Android, then the device tree float cap plus a hold daemon on Linux, with temperature and level alerts |
| We maintain the kernel | Pinned community branch, rebuild only for fixes, bootcount falls back to the previous kernel |
| Rescue needs hands | Remote while any OS runs: `reboot bootloader`, then fastboot from m1 over USB. A hang and EDL need hands |
| Rollback after the cutover | Partition snapshot of boot chains, firmware and persist plus the official LineageOS zip, flashed by fastboot from m1, with the MSM tool as a last resort |

## Decisions

- Debian 13 on mainline replaces the earlier Android plus chroot design. Android is not needed.
- Sources: kernel from `sm8150-mainline/linux`, U-Boot upstream, Debian packages, cloudflared and
  Tailscale from the vendors' signed apt repos with pinned keyrings, since neither is in Debian
  (checked 2026-12-04). Third-party repos (guacamole_nura, guacamole-linux-kit) are reference only:
  patches were read and applied by us, nothing of theirs is executed.
- Slot tool: fastboot from m1 over USB. This ROM has no `bootctl`, and `qbootctl` runs only on our
  Linux.
- Remote access: `tools/p` tries adb over USB from m1 first, then ssh over the tailnet, then ssh via
  m2.
- Secrets stay out of git and out of packaged images: Wi-Fi credentials live in the m1 Keychain and are
  added to a per-deploy copy only, from stdin.
- Tailscale stays for ssh, the panel and Cockpit. Debian reuses the chroot node's state, so the tailnet
  name, IP and ACLs carry over with no re-login.
- Redis is cache only, Postgres uses `C.UTF-8`, and the restic repo sits on m1 outside git with its
  password in the Keychain.
- The panel and Cockpit are tailnet only. The stack must not depend on Tailscale, m1 or m2.
- Control never uses the phone's screen. The panel in a browser is the primary UI, Cockpit and ssh are
  fallbacks. The phone has no LED and no vibrator (only `pm8941_pwrkey`), and the panel is a
  command-mode OLED with its own frame memory, so a frozen splash shows nothing. The status card is the
  honest local signal and the watchdog is the remote one.
- A second opinion on the plan ran on 2026-12-04 (8 points, all acted on, see `ASSESSMENT.md`), and
  another before the first write to the phone's partitions.
- Keep the ABL to U-Boot to extlinux chain with bootcount: U-Boot arms the watchdog and falls back to a
  USB fastboot rescue console.
- Host packages for infra, Podman Quadlets only for the four apps.
- The Docker twin runs on m1, no QEMU, 8 GB RAM. The real cloudflared token never runs in the twin,
  because it would split live traffic.
- Slot a is not marked successful before M7, so ABL falls back to Android after about 7 Linux boots.
