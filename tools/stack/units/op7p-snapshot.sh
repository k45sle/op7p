#!/usr/bin/env bash
# op7p-snapshot: take a read-only btrfs snapshot of / into @snapshots and prune old ones.
# Safe no-op when / is not btrfs (e.g. twin container or ext4 rescue).
#
# Usage:
#   op7p-snapshot [reason]         Create snapshot (default reason: pre-update) and prune
#   op7p-snapshot list             List snapshots in /.snapshots
#   op7p-snapshot prune [keep]     Keep newest N root-* snapshots (default: 7)
set -euo pipefail

SNAP_DIR="/.snapshots"
KEEP="${OP7P_SNAPSHOT_KEEP:-7}"

is_btrfs_root() {
  [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" = "btrfs" ]
}

ensure_mount() {
  mkdir -p "$SNAP_DIR"
  if mountpoint -q "$SNAP_DIR"; then
    return 0
  fi
  local src dev
  src=$(findmnt -no SOURCE / 2>/dev/null || true)
  dev="${src%%\[*}"
  if [ -z "$dev" ]; then
    echo "snapshot: cannot determine btrfs device for /" >&2
    return 1
  fi
  mount -t btrfs -o subvol=@snapshots,compress=zstd:3,noatime "$dev" "$SNAP_DIR"
}

do_prune() {
  local keep="${1:-$KEEP}"
  local snaps=()
  while IFS= read -r s; do
    [ -n "$s" ] && snaps+=("$s")
  done < <(find "$SNAP_DIR" -maxdepth 1 -mindepth 1 -type d -name 'root-*' | sort -r)
  local total="${#snaps[@]}"
  if [ "$total" -le "$keep" ]; then
    echo "snapshot: $total snapshot(s) kept (limit $keep)"
    return 0
  fi
  local i
  for ((i = keep; i < total; i++)); do
    echo "snapshot: pruning ${snaps[$i]}"
    btrfs subvolume delete "${snaps[$i]}" >/dev/null
  done
  echo "snapshot: pruned $((total - keep)), kept $keep"
}

if ! is_btrfs_root; then
  echo "snapshot: / is not btrfs, skipping"
  exit 0
fi

ensure_mount

case "${1:-pre-update}" in
  list)
    find "$SNAP_DIR" -maxdepth 1 -mindepth 1 -type d -name 'root-*' | sort -r || true
    ;;
  prune)
    do_prune "${2:-$KEEP}"
    ;;
  *)
    reason=$(printf '%s' "$1" | tr -cd 'a-zA-Z0-9._-')
    reason="${reason:-pre-update}"
    ts=$(date +%Y%m%d-%H%M%S)
    dst="$SNAP_DIR/root-${ts}-${reason}"
    btrfs subvolume snapshot -r / "$dst" >/dev/null
    echo "snapshot: created $dst"
    do_prune "$KEEP"
    ;;
esac
