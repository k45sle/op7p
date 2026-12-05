# op7p builder: Debian 13 arm64, native on Apple silicon. Builds the kernel, U-Boot and the rootfs.
FROM debian:trixie@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential bc bison flex libssl-dev libelf-dev cpio kmod rsync file \
      python3 python3-dev python3-setuptools python3-pyelftools python3-libfdt swig \
      libgnutls28-dev uuid-dev device-tree-compiler \
      git ca-certificates curl xz-utils zstd lz4 \
      debootstrap e2fsprogs mkbootimg android-sdk-libsparse-utils debian-archive-keyring gnupg gpgv \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
