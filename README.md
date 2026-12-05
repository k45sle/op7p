# op7p: a retired OnePlus 7 Pro running headless Debian 13

This is a 2019 OnePlus 7 Pro (GM1911, `guacamole`) that boots mainline Linux 6.17 and Debian 13 arm64
from its own A/B slots, with no Android underneath, and runs as an always-on home media server. What
makes it practical is the battery held at 66-70 % in hardware, Btrfs snapshots for rollback, Podman
Quadlets with health-gated updates, and an OLED status card you press a button to see.

The stack is AIOStreams, AIOMetadata, CrossWatch and Music Assistant as Podman Quadlets, behind nginx and a
Cloudflare Tunnel, with the dashboard and Cockpit reachable over the tailnet only.

![Stack dashboard on the phone](panel/hud-live.png)

![OLED status card on the phone](panel/oled-status-card.png)

`op7p-statusd` draws the card. The image above is the frame it writes to the panel, taken from the daemon's own
screenshot path on the live phone, with the addresses replaced by placeholders.

## Measured numbers

Every number was measured on the one phone that runs this build. Nothing here is an estimate.

| Metric | Value | How it was measured |
| --- | --- | --- |
| Cold boot to SSH over USB | 17 s | U-Boot autoboot, USB ping, sshd |
| Reboot to the full stack | 40 s | `systemctl reboot`, then `op7p doctor` |
| Battery hold under Wi-Fi load | 66-70 % at 33.6-34.7 C | 15 min at 1.5 A USB input: 69 % to 69 %, 0 to -13 mA at float |
| 1080p stream | 50-65 Mbps RX, 4.8 GB RAM free | Live playback, 0 errors |
| Wi-Fi soak, 30 min under load | +4,049 MiB RX, 96/96 pings, 0 crashes | `wifi-load.sh` with a ping log |
| Status card daemon | 1.4 MB RSS idle, 1.5 MB lit | `VmRSS` of `op7p-statusd` |
| Kernel acceptance gate | 109/109 checks, 0 missed negatives | `tools/kcheck` and its negative suite |
| Docker twin | verify 7/7, sites 9/9 | `tools/twin/twin` on arm64 |
| Nightly restic backup | 102 MB in 3 s, restore test passes | `op7p backup`, `op7p restore-test` |

## How it avoids swelling or bricking

- Charging stops at 66-70 %. Five `qcom_smbx` patches expose `charge_behaviour=inhibit-charge`, and a
  device tree float-voltage cap stops the charge even if the daemon dies.
- Root and data live on Btrfs (`@`, `@data`, `@snapshots`), and each update takes a read-only snapshot
  first, so a rollback is a subvolume swap and not a reinstall.
- Each app is a Podman Quadlet with `AutoUpdate=registry` and `Notify=healthy`, so `podman auto-update`
  puts the previous image back when a new one fails its health check.
- `statusd.c` keeps the OLED dark and lights a card for 30 s on a power button press, shifted a few
  pixels each time to spread burn-in.
- A USB CDC-NCM/ECM gadget adds a fixed point-to-point network on the cable, so a wedged Wi-Fi driver or
  a dead tunnel never locks you out.
- `tools/twin/twin` boots the same rootfs in an arm64 Docker container with systemd as PID 1, so
  installer and unit changes get tested before the phone sees them.

## Repo layout

Two layers. The hardware layer only makes sense on this phone. The stack layer runs on any Debian 13
host with systemd and Podman.

| Path | Layer | What it is |
| --- | --- | --- |
| `tools/build/kernel` | hardware | Pinned `sm8150-mainline/linux` 6.17 tree, 15 patches, board DTS, config fragment |
| `tools/build/uboot` | hardware | U-Boot with the hardware watchdog armed and a bootcount fallback |
| `tools/build/rootfs` | hardware | Debian 13 rootfs for slot `system_a`, `statusd.c`, USB gadget network |
| `tools/kcheck` | hardware | 109 assertions on the kernel, DTB and firmware pack |
| `tools/phone` | hardware | Slot flashing, partition snapshots, battery hold, screenshots |
| `tools/stack` | reusable | `install.sh`, Quadlets, systemd units, `op7p` CLI |
| `panel` | reusable | The dashboard as it appears on the phone (HTML/CSS/JS) |
| `tools/twin` | reusable | arm64 Docker twin: `verify`, `sites`, `exec` |

The reusable layer assumes Debian 13, systemd and Podman, and nothing else. Its only hardware hooks are
guarded with `ConditionFirmware=device-tree-compatible(oneplus,guacamole)`, so it also runs on a
Raspberry Pi 5, an N100 mini PC or another Debian 13 arm64 board.

## Quick start

Appliance layer on any Debian 13 host:

```sh
sudo tools/stack/install.sh --target chroot      # or twin / phone
op7p doctor                                      # sites, tunnel, disk, failed units
```

Hardware layer, built in an arm64 container so the host stays clean:

```sh
tools/build/b image
tools/build/b fetch
tools/build/b run  bash /repo/tools/build/kernel/build.sh all
tools/build/b run  bash /repo/tools/build/uboot/build.sh
tools/build/b runp bash /repo/tools/build/rootfs/build.sh
tools/kcheck config .config
```

Test the stack before flashing: `tools/twin/twin import && twin up && twin verify && twin sites`.

Set your own identifiers first. Hostnames, domains, overlay and LAN addresses and device IDs in this
tree are RFC 5737 and RFC 6598 placeholders (`example.com`, `192.0.2.x`), and the DTS carries a
locally-administered placeholder MAC:

```sh
export OP7P_SERIAL=<adb-or-fastboot-serial>
export OP7P_DOMAIN=example.com
export OP7P_TAILNET_HOST=op7p.tailnet.ts.net
export OP7P_TAILNET_IP=100.64.0.1
```

The timers default to `America/Chicago`. Change that to your own zone.

## Docs

- `ASSESSMENT.md`: what the Android plus chroot setup got wrong, with evidence, and why the platform
  changed.
- `PLAN.md`: the slice plan M1 to M10, with the verification recorded for each slice.
- `RUNBOOK.md`: everyday control, the update and backup schedule, rollback, boot and disaster
  recovery.

## Caveats

The port is a community effort (`sm8150-mainline/linux`), and the display driver comes from a community
patch. A hard hang before the watchdog is armed still needs hands on the phone: hold Vol Up, Vol Down
and Power to reach fastboot.

## License and support

MIT license, except the 15 kernel patches and the board DTS in `tools/build/kernel/`, which are
`GPL-2.0-only` to match upstream Linux. See `LICENSE` and `tools/build/kernel/LICENSE-NOTE.md`.

Prebuilt kernel, DTB and U-Boot images, with a `SHA256SUMS` file, are on the
[Releases page](https://github.com/k45sle/op7p/releases).

If this saves you a weekend, you can sponsor the work at <https://github.com/sponsors/k45sle>.
If you want paid help porting another phone or SBC to mainline Linux, or standing up a Btrfs and
Podman appliance, open a discussion or an issue and we can talk.
