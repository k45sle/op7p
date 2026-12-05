# op7p assessment

Starting point, 2026-12-04. A OnePlus 7 Pro GM1911 (`rop7p`) on LineageOS 24.0 nightly, Android 17,
kernel 4.14.357-openela, with Magisk and a Kali NetHunter chroot at `/data/local/nhsystem/kali-arm64`.
The stack was AIOStreams, AIOMetadata, CrossWatch, Postgres 18, Redis 8, nginx, cloudflared on six
public hostnames, and a tailnet-only control panel.

## Verdict

The idea was sound. The implementation was fragile.

Sound: a spare phone as an always-on server, Cloudflare Tunnel so the router needs no open port,
key-only sshd, Postgres and Redis on loopback, a panel that serves only tailnet and loopback clients.

Fragile: no supervisor, apps built from source on the phone, `.bak` copies used as version control, no
backups, no alerts. All three incidents trace to those four gaps.

## Platform decision, revised 2026-12-04

Android stopped being a requirement, so the target became Debian 13 on our own mainline kernel. The
evidence behind that decision:

| Fact | Evidence |
| --- | --- |
| Android costs more RAM than the stack | Framework plus apps about 3 GB RSS (system_server 554 MB, SystemUI 292, Meld 371, DuckDuckGo 151, AirMusic 202, Tailscale 131); the stack about 1.3 GB; 7.6 GB total, 3.0 GB available |
| The first "no" for mainline was stale | It came from a wiki page for kernel 6.2-rc3 that listed Wi-Fi as broken |
| The community kernel supports this phone | `sm8150-mainline/linux` branch `sm8150/6.17` (2025-11-13) has `sm8150-oneplus-guacamole.dts` with modem and WLAN enabled, `qcom_smbx` SMB5 charger with charge disable, the PM8150B fuel gauge, and a `6.17-wifi-fix` branch that keeps ath10k recovering |
| Others run it on this model | guacamole_nura, guacamole-linux-kit and nethunter-pro-guacamole report Wi-Fi on 2.4 and 5 GHz, charging with a limit, and USB networking. All three are 2026 projects with 0 to 2 stars, used as reference only |
| Known hazards | UFS at HS-G4 silently corrupts writes, so the kernel caps it at HS-G3. There are reports of a hang after the boot menu. No RTC. Wi-Fi needs this phone's Android 12 firmware |
| The bootloader needs a chainloader | The community DTB has no `qcom,msm-id` or `board-id`, so stock ABL cannot boot it directly: upstream U-Boot goes in `boot_a` |
| Debian 13 packages what this needs | rmtfs 1.1, tqftpserv 1.1, qrtr-tools 1.1, qbootctl 0.2.2, podman 5.4.2, cockpit 337, cockpit-podman 108, firmware-atheros 20250410 |
| The firmware is on the phone | Modem and DSP partitions from the OOS 12 build plus the LineageOS vendor partition, all in seed snapshot 4bb02d6b except the vendor files, which were read live at M3 |
| A/B slots give a test bed | Android runs from slot `_b`. `boot_a` and `system_a` (3.4 GiB) hold an older build that nothing needs |
| ABL counts boot retries | GPT attributes show boot_b at priority 3, retry 6, and boot_a at retry 5. Counts below the reset value 7 mean ABL decrements them, so an unmarked slot falls back |
| Switching slots needs fastboot | No `bootctl` on this ROM. Android root has `reboot` and can enter the bootloader, fastboot on m1 over USB needs no adb authorization, and `qbootctl` 0.2.2 is in Debian |
| Not everything is packaged in Debian | cloudflared and tailscale are absent from Debian, so they come from the vendors' signed apt repos |

Second opinion (GLM-5.3, told to argue against, 2026-12-04): the plan falls on the boot chain, not on
the platform. Eight points, six confirmed and two partly confirmed (slot switching does have a remote
tool in fastboot from m1, and rescue is remote while any OS runs). Fixes went into `PLAN.md`: one-shot
`fastboot boot` until the cutover, a watchdog armed by U-Boot, bootcount with a rescue fallback,
`/boot` on ext4 `system_a`, a health check that marks the slot successful, USB networking as the M5
console, a space budget without caches, and the vendor repos.

The findings below still hold. Their fixes moved into the Debian design.

## Should the stack have stayed on Kali?

No. Keep the phone, but drop Kali as the base and use a minimal Debian 13 base with every service
running from its upstream image.

- Kali caused no incident, but it is the wrong base for a server: a rolling pentest distro with 2,178
  packages and 9.6 GB in `/usr`, serving about 8 programs.
- 792 package updates were pending. The old `update.sh` upgraded nodejs, nginx, redis and
  postgresql-client straight from kali-rolling, so a stack update could change a Node or Postgres major
  under the apps without warning.
- The real limit was the Android kernel, not the distro. `/proc/config.gz` shows `PID_NS`, `USER_NS`,
  `SYSVIPC` and `POSIX_MQUEUE` off, along with `CGROUP_PIDS` and `CGROUP_DEVICE`, and `/proc/self/ns`
  lists only cgroup, mnt, net and uts. No container runtime works on that kernel under any distro.

| Alternative | Verdict | Why |
| --- | --- | --- |
| Mainline Linux (postmarketOS, wiki now "Nura") | No | This phone is a testing port on kernel 6.2-rc3 with Wi-Fi listed as broken and battery untested |
| Custom LineageOS kernel with container options | Not now | Weekly nightlies replace the kernel on every OTA, so it needs a rebuild and re-patch each time, with bootloop risk and Docker iptables fighting Android netd |
| Android VM (AVF terminal) | Impossible | No `/dev/kvm`, hypervisor properties empty |
| Termux or proot | No | ptrace overhead, no gain over a chroot |
| Debian 13 minimal base, services from upstream OCI images | Yes | Stable with security fixes and no surprise majors, each app gets the userland its image ships, and Postgres data moves safely on `C.UTF-8` |
| A dedicated mini PC | Optional | Easiest to keep running, but it costs money, and the phone can be made solid |

## Findings

| # | Finding | Evidence | Fix |
| --- | --- | --- | --- |
| 1 | The stack started four times at every boot | Three executable `stack.sh.bak-*` files in `/data/adb/service.d`, so 4 AIOMetadata processes (3 orphans, 1.3 GB RSS) and 3 cloudflared | Fixed in S1 |
| 2 | No supervision, so a crashed or wedged service stays down | nohup and pkill scripts, one wedge on Dec 1 | S4 |
| 3 | Apps were built from source on the phone | Dec 3 incremental tsc left a stale `dist/` importing a deleted package, and `update.sh` had no `set -e`, no clean and no gate | S6, S7 |
| 4 | `.bak` files used as version control | service.d, `update.sh.bak-*`, `env.*.bak-m1` | S2, S6 |
| 5 | No backups | `db.sqlite`, the AIOMetadata Postgres, CrossWatch config, secrets | S2, S3 |
| 6 | No alerts, and the panel overwrote `action.log` per action | The Dec 3 update output was lost | S3, S7, S9 |
| 7 | Battery held at 100 % around the clock | capacity 100, Full, `charge_full` 3588 mAh against a 4000 mAh spec | S4 |
| 8 | Redis had no `maxmemory` and AOF on | 472 MB in `/var/lib/redis` | S5 |
| 9 | Unbounded caches | 9.5 GB usenet cache, 9.8 GB poster cache | S8 |
| 10 | Logs truncated on restart, cloudflared and panel logs never rotated | `>` redirects in the boot script | S4 |
| 11 | Secrets world-readable | `env.aiostreams` mode 644 | Fixed in S1, mode 600 |
| 12 | Apps listened on all interfaces | `*:2370`, `*:3232`, `0.0.0.0:8787` CrossWatch, nginx on 80 and 8089-8091 | S8, bind to loopback |
| 13 | `ctl.sh` read the tunnel metrics port out of the log | wrong whenever more than one replica ran | S4, the supervisor owns ports |
| 14 | The Kali rolling base drifts | see above | S5 |
| 15 | Management access only through m2 | m1's adb key was not authorized and its ssh key was not on the phone | S2, `tools/p` |
| 16 | The panel Tailscale node key expires 2027-05-30 | ts-panel node | S8, doctor warns 30 days ahead |
| 17 | A LineageOS OTA without reinstalling Magisk loses root, so service.d never runs (inferred) | weekly nightlies, Magisk boot patch | S2, S8 |
| 18 | Memory pressure | 293 MB free and 771 MB swap before S1, 3072 MB available after | S1, S8 |
| 19 | No suspend seen yet, but a charge limit may let the SoC sleep (inferred) | `CLOCK_BOOTTIME` minus `CLOCK_MONOTONIC` was 0 over 17 h | S4, hold a wakelock |

## Incidents

| Date | Symptom | Root cause | What prevents it now |
| --- | --- | --- | --- |
| Dec 1 | rmeta wedged and a stale AIOMetadata pid needed `kill -9` | A stale or duplicate node process held `:3232`, and nothing checked health | A liveness probe on `:3232/health`, a single instance, and doctor checks the port owner |
| Dec 3 | Update stack killed AIOStreams and restart did not help | The on-phone incremental build kept a stale `dist/`, there was no clean or health gate, the engine binary was missing and the log was overwritten | Upstream images, a health-gated update with rollback, and an append-only event log |
| Dec 4 | Four copies of the stack after boot, 183 MB free | Magisk runs every executable in service.d, including three `.bak` copies | One boot entry with a lock, and doctor checks that service.d holds exactly one executable |

## What was kept

Cloudflare Tunnel, key-only sshd, the panel's tailnet-only filter, `libshmshim.so` for Postgres (no
SysV shared memory on that kernel), upstream arm64 images for all three apps, and 176 GB free.
