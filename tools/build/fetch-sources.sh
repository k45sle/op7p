#!/usr/bin/env bash
# fetch-sources.sh: runs inside the builder (tools/build/b fetch). Fetches each source in sources.lock
# into /src/<name> at its pinned commit and fails on any mismatch. A tree already at its pin is kept.
set -euo pipefail
. /repo/tools/build/sources.lock
fetch() { # name url ref commit
  local name=$1 url=$2 ref=$3 want=$4 dir=/src/$1 got
  if [ -d "$dir/.git" ] && git -C "$dir" cat-file -e "$want^{commit}" 2>/dev/null; then
    # The commit id is the content hash, so a tree that has it needs no fetch: check it out, never wipe
    # (branches and worktrees such as /src/linux-op7p live in this repo).
    [ -z "$(git -C "$dir" status --porcelain --untracked-files=no)" ] \
      || { echo "$name: local changes in $dir, left alone" >&2; exit 1; }
    git -C "$dir" checkout -q --detach "$want"
    echo "$name: $want ok (kept)"; return
  fi
  rm -rf "$dir"; git init -q "$dir"
  git -C "$dir" fetch -q --depth 1 "$url" "$ref"
  got=$(git -C "$dir" rev-parse 'FETCH_HEAD^{commit}')
  [ "$got" = "$want" ] || { echo "$name: MISMATCH want $want got $got" >&2; exit 1; }
  git -C "$dir" checkout -q --detach "$got"
  echo "$name: $got ok"
}
fetch kernel "$KERNEL_URL" "refs/tags/$KERNEL_TAG" "$KERNEL_COMMIT"
fetch u-boot "$UBOOT_URL"  "$UBOOT_COMMIT" "$UBOOT_COMMIT"
fetch nura   "$NURA_URL"   "$NURA_COMMIT"  "$NURA_COMMIT"
fetch kit    "$KIT_URL"    "$KIT_COMMIT"   "$KIT_COMMIT"
