# License note for `tools/build/kernel/`

The repository is MIT-licensed, except for the Linux kernel material in this directory. See `LICENSE`
at the repo root.

## GPL-2.0-only

These files are GPL-2.0-only, to match upstream Linux, and carry
`SPDX-License-Identifier: GPL-2.0-only`:

- `patches/0001-*.patch` to `patches/0015-*.patch`: the 15 kernel patches applied on top of the pinned
  `sm8150-mainline/linux` 6.17 tree.
- `sm8150-oneplus-guacamole-op7p.dts`: the board device tree. Device trees ship under the kernel's own
  license.
- `op7p.config` and `op7p-diag.config`: kernel config fragments. Configuration data has no separate
  license, but they are distributed here under GPL-2.0-only for clarity.
- `needs.lock`: properties dumped from the phone's own FDT by `tools/kcheck`. The values come from the
  kernel and DT ecosystem.

The GPL-2.0 text is at <https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt>.

## MIT

Everything else stays MIT, including:

- `tools/`, meaning the build scripts, `tools/build/b`, `tools/build/uboot/`, `tools/build/rootfs/`,
  `tools/kcheck`, `tools/phone/`, `tools/stack/` and `tools/twin/`.
- `tools/build/rootfs/statusd.c`, the OLED status daemon. It is userspace C that links only against
  libc and the DRM UAPI headers.
- `panel/`, the dashboard front end.
- The `op7p` CLI, the Podman Quadlets and the systemd units.

## Upstream

The kernel patches are original work released under GPL-2.0-only, in the spirit of the kernel they
modify. Patch `0014` reverts an upstream ath10k commit and keeps the original `From:` and
`Signed-off-by:` trail. Patch `0015` is derived from a community panel driver, with attribution in the
patch header.

Nothing third-party is executed from this repository. The reference projects named in `ASSESSMENT.md`
and `tools/build/PATCHES.md` were read, not vendored.
