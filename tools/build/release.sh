#!/usr/bin/env bash
# release.sh: publish a GitHub release from clean build outputs on this machine.
#
# usage: tools/build/release.sh <tag> [artifacts-dir] [options]
#
#   <tag>              release tag, for example v0.1.0
#   [artifacts-dir]    directory to scan for build outputs
#                      (default: ${OP7P_OUT:-$HOME/op7p-build/out})
#
# options:
#   --include-rootfs   also publish rootfs*.tar.zst, only after a scrubbed build
#   --repo OWNER/REPO  GitHub repository (default: k45sle/op7p)
#   --notes FILE       release body (default: a short generated body)
#   --dry-run          collect and check the artifacts, do not sign or upload
#   --allow-real-mac   do not refuse a DTB with a globally administered MAC
#
# Publishes: Image.gz, *.dtb, u-boot*.img or boot*.img, optionally
# rootfs*.tar.zst, plus SHA256SUMS (and SHA256SUMS.bundle / SHA256SUMS.asc when
# cosign or gpg is installed). Refuses to run when a manifest or an artifact
# carries personal data: personal domains, tailnet hosts, home directory paths,
# email addresses, private IP ranges or a real device MAC.
set -euo pipefail

TAG=""
ARTIFACTS=""
INCLUDE_ROOTFS=0
REPO="k45sle/op7p"
NOTES=""
DRY_RUN=0
ALLOW_REAL_MAC=0

die() { printf 'release: %s\n' "$*" >&2; exit 1; }
log() { printf 'release: %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --include-rootfs) INCLUDE_ROOTFS=1 ;;
    --allow-real-mac) ALLOW_REAL_MAC=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --repo) shift; REPO=${1:-} ;;
    --notes) shift; NOTES=${1:-} ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *)
      if [ -z "$TAG" ]; then TAG=$1
      elif [ -z "$ARTIFACTS" ]; then ARTIFACTS=$1
      else die "unexpected argument: $1"
      fi
      ;;
  esac
  shift
done

[ -n "$TAG" ] || die "missing tag (usage: release.sh <tag> [artifacts-dir])"
printf '%s' "$TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+' || die "tag must look like v0.1.0: $TAG"
[ -z "$NOTES" ] || [ -f "$NOTES" ] || die "notes file not found: $NOTES"
case "$REPO" in */*) ;; *) die "--repo needs OWNER/REPO: $REPO" ;; esac

ARTIFACTS=${ARTIFACTS:-${OP7P_OUT:-$HOME/op7p-build/out}}
[ -d "$ARTIFACTS" ] || die "artifact directory not found: $ARTIFACTS"
command -v gh >/dev/null || die "gh CLI not found"
gh auth status >/dev/null 2>&1 || die "gh is not logged in"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/dist"
mkdir -p "$STAGE"

mtime() {
  stat -f '%m' "$1" 2>/dev/null || stat -c '%Y' "$1"
}

# newest <find-args...>: print the newest file that matches, one path per line.
newest() {
  find "$ARTIFACTS" -type f ! -path '*diag*' "$@" -print 2>/dev/null |
    while IFS= read -r f; do printf '%s %s\n' "$(mtime "$f")" "$f"; done |
    sort -rn | head -n 1 | cut -d' ' -f2-
}

copy_in() {
  local src="$1" base
  base=${src##*/}
  cp -p "$src" "$STAGE/$base"
  log "collected $base from $src"
}

# --- collect ---------------------------------------------------------------
IMG=$(newest -name 'Image.gz')
[ -n "$IMG" ] || die "no Image.gz under $ARTIFACTS"
copy_in "$IMG"

DTB=$(newest -name '*.dtb' ! -name 'uboot.dtb')
if [ -n "$DTB" ]; then copy_in "$DTB"; else log "no board DTB found, publishing without one"; fi

BOOT=$(newest \( -name 'u-boot*.img' -o -name 'boot*.img' \))
if [ -n "$BOOT" ]; then copy_in "$BOOT"; else log "no U-Boot image found, publishing without one"; fi

if [ "$INCLUDE_ROOTFS" = 1 ]; then
  ROOTFS=$(newest -name 'rootfs*.tar.zst')
  [ -n "$ROOTFS" ] || die "--include-rootfs given but no rootfs*.tar.zst under $ARTIFACTS"
  copy_in "$ROOTFS"
else
  log "rootfs images are not published (pass --include-rootfs after a scrubbed build)"
fi

# --- PII gate --------------------------------------------------------------
# A smoke check over the staged files. Gzip payloads are scanned decompressed.
clean=1
scan() {
  local label="$1" pat="$2" excl="${3:-^$}" f line
  while IFS= read -r f; do
    case "$f" in
      *.gz) line=$(gzip -dc -- "$f" 2>/dev/null | strings -n 5 | grep -E "$pat" | grep -vE "$excl" | head -n 1 || true) ;;
      *)    line=$(strings -n 5 "$f" 2>/dev/null | grep -E "$pat" | grep -vE "$excl" | head -n 1 || true) ;;
    esac
    if [ -n "$line" ]; then
      printf 'release: %s found in %s\n' "$label" "$f" >&2
      clean=0
    fi
  done < <(find "$STAGE" -type f -print)
}

scan "tailnet hostname" '[a-zA-Z0-9_-]+\.ts\.net'
scan "personal domain"  '[a-zA-Z0-9_-]+\.xyz'
scan "home directory"   '/Users/[A-Za-z0-9._-]+'
# Upstream kernel and project addresses are expected inside a compiled kernel.
scan "email address"    '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
  '@(vger\.kernel\.org|kvack\.org|lists\.|kernel\.org|linux\.dev|openssl\.org|linux\.it|one-eyed-alien\.net|example\.(com|org))'
scan "private IP"       '\b(192\.168|10)\.[0-9]+\.[0-9]+'
scan "tailnet IP"       '\b100\.(6[5-9]|[7-9][0-9]|1[0-2][0-9])\.[0-9]+\.[0-9]+'
[ "$clean" = 1 ] || die "PII found in the artifacts, nothing was uploaded"

# --- DTB MAC gate ----------------------------------------------------------
check_dtb_mac() {
  python3 - "$1" <<'PY'
import struct, sys

path = sys.argv[1]
data = open(path, "rb").read()
if len(data) < 40:
    sys.exit(2)
magic, total, off_struct, off_strings = struct.unpack(">4I", data[:16])
if magic != 0xD00DFEED:
    sys.exit(2)
pos, mac = off_struct, None
while pos < total:
    (tok,) = struct.unpack(">I", data[pos:pos + 4])
    pos += 4
    if tok == 1:                                  # FDT_BEGIN_NODE
        pos = (data.index(b"\0", pos) + 4) & ~3
    elif tok == 3:                                # FDT_PROP
        length, nameoff = struct.unpack(">2I", data[pos:pos + 8])
        pos += 8
        end = data.index(b"\0", off_strings + nameoff)
        pname = data[off_strings + nameoff:end].decode("ascii", "replace")
        value = data[pos:pos + length]
        pos = (pos + length + 3) & ~3
        if pname == "local-mac-address" and length == 6 and any(value):
            mac = value
    elif tok == 9:                                # FDT_END
        break
if mac is None:
    print("no local-mac-address")
    sys.exit(1)
print(":".join("%02x" % b for b in mac))
sys.exit(0 if mac[0] & 0x02 else 3)
PY
}

for dtb in "$STAGE"/*.dtb; do
  [ -f "$dtb" ] || continue
  rc=0
  mac=$(check_dtb_mac "$dtb") || rc=$?
  case "$rc" in
    0) log "$dtb carries a placeholder MAC ($mac)" ;;
    1) log "warn: $dtb has no local-mac-address" ;;
    2) die "$dtb is not a flattened device tree" ;;
    3)
      if [ "$ALLOW_REAL_MAC" = 1 ]; then
        log "warn: $dtb carries a globally administered MAC ($mac), --allow-real-mac given"
      else
        die "$dtb carries a globally administered MAC ($mac): rebuild it from a DTS with a placeholder MAC, or pass --allow-real-mac"
      fi
      ;;
  esac
done

# --- checksums -------------------------------------------------------------
if command -v sha256sum >/dev/null; then
  SHA="sha256sum"
else
  SHA="shasum -a 256"
fi
( cd "$STAGE" && rm -f SHA256SUMS && $SHA * > SHA256SUMS && cat SHA256SUMS )
[ -s "$STAGE/SHA256SUMS" ] || die "checksum file is empty"

# --- body ------------------------------------------------------------------
if [ -z "$NOTES" ]; then
  NOTES="$WORK/notes.md"
  {
    printf '%s\n\n' "$TAG"
    printf 'Prebuilt artifacts, built from the source tree at this tag.\n'
    printf 'Verify the download with:\n\n'
    printf '    sha256sum -c SHA256SUMS\n\n'
    printf 'The board DTB ships with a placeholder, locally administered Wi-Fi MAC\n'
    printf '(02:00:00:00:00:01). Put your own device MAC into\n'
    printf 'tools/build/kernel/sm8150-oneplus-guacamole-op7p.dts and rebuild the DTB before\n'
    printf 'flashing, or accept a new DHCP lease.\n'
  } > "$NOTES"
fi

if [ "$DRY_RUN" = 1 ]; then
  log "dry run: staged artifacts in $STAGE, nothing uploaded"
  ls -l "$STAGE"
  exit 0
fi

# --- sign ------------------------------------------------------------------
if command -v cosign >/dev/null; then
  log "signing SHA256SUMS with cosign (keyless)"
  ( cd "$STAGE" && cosign sign-blob --yes --bundle SHA256SUMS.bundle SHA256SUMS )
elif command -v gpg >/dev/null && gpg --list-secret-keys 2>/dev/null | grep -q '^sec'; then
  log "signing SHA256SUMS with gpg"
  ( cd "$STAGE" && gpg --detach-sign --armor --output SHA256SUMS.asc SHA256SUMS )
else
  log "cosign and a gpg secret key are both missing, publishing unsigned checksums"
fi

# --- upload ----------------------------------------------------------------
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  log "release $TAG exists, uploading with --clobber"
  gh release upload "$TAG" "$STAGE"/* --repo "$REPO" --clobber
else
  log "creating release $TAG"
  gh release create "$TAG" "$STAGE"/* --repo "$REPO" --title "$TAG" --notes-file "$NOTES"
fi
gh release view "$TAG" --repo "$REPO" --json url --jq .url
