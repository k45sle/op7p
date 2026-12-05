# op7p runbook

Debian 13 on mainline Linux, OnePlus 7 Pro. Everyday control, the daily schedule, updates, rollback and
recovery.

## Everyday control

- Stack dashboard, tailnet only: `https://op7p.tailnet.ts.net/`. Live CPU, RAM, temperature, battery,
  network, service state, one-tap restarts, and the update log.
- Music Assistant: `https://op7p.tailnet.ts.net:8443` or `http://192.0.2.10:8095`.
- SSH: `ssh rop7p-usb` over the USB cable from m1, or `ssh rop7p-panel` over the tailnet.
- `op7p doctor` checks all six sites, the tunnel, Music Assistant, the panel, disk space and failed
  units.
- `op7p <service> restart` for one service: `db`, `aiostreams`, `meta`, `cw`, `nginx`, `tunnel`, `ma`,
  `panel`, `all`.

## Daily schedule (America/Chicago)

- 03:30 `op7p-backup.timer`: encrypted restic backup to `/var/backups/op7p/restic`, about 102 MB,
  keeping 7 daily, 4 weekly and 3 monthly.
- 03:45 on m1: `tools/stack/pull-backup.sh` pulls an off-phone copy to `~/op7p-backups/phone-restic`.
- 04:00 `op7p-daily-update.timer`:
  1. Takes a read-only btrfs snapshot of `/` in `/.snapshots/` and keeps the newest 7.
  2. Runs `podman auto-update` on all four containers, which rolls back any container that fails its
     health check.
  3. Runs `unattended-upgrade` for Debian security, cloudflared and tailscale.
  4. Runs `op7p doctor` and writes the result to the dashboard update log.
- Every 5 minutes `op7p-watchdog.timer`: checks `op7p doctor`, battery temperature under 45 C and charge
  above 20 %, and pings Healthchecks.io with the URL from `/etc/op7p/alerts.env`.

## Updates and rollback

- Manual update, logged to the dashboard: the **Update stack** button, or `op7p update` /
  `op7p daily-update` over SSH.
- Container rollback without pulls: `op7p rollback` restarts failed units and prints the pinned-digest
  steps.
- OS rollback: snapshots live in `/.snapshots/root-YYYYMMDD-HHMMSS-*` on the `@snapshots` subvolume.
- Restore test: `op7p restore-test` runs `restic check`, `pg_restore --list` and SQLite integrity
  checks.

## Boot and recovery

- Bootcount: U-Boot increments `/boot/failures` on each boot. Two minutes after a healthy boot,
  `boot-ok.timer` resets the count and runs `qbootctl -m 0`. Three failed boots fall back to
  `rescue.conf` on `system_a`.
- Kernel updates: copy the known-good `/boot/Image.gz` and `.dtb` to `.rescue.gz` and `.rescue.dtb`
  before replacing the main kernel.
- Return to Android: the original partition snapshots (boot chains, firmware, persist) and the stack
  seeds are in restic at `~/op7p-backups/` on m1, and can be restored with fastboot from m1 plus the
  official LineageOS zip.
