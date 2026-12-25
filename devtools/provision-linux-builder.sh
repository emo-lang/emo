#!/bin/sh
# Provisions the release builder VM: the C toolchain the archive is
# built with, Node for the goldens, and the OCaml 5.5 switch with the
# toolchain's opam dependencies. Also carries the tools the full test
# suite needs beyond a release build — `just test-full-vm` runs here:
# erlc for the beam legs, qemu-system-riscv64 and the riscv64 cross gcc
# for the metal legs. Run by `just release-image` over SSH after the VM
# boots — not as a Lima provision script, because building the switch
# under QEMU outlasts Lima's 10-minute cloud-init wait. Idempotent:
# rerunning it brings an existing VM up to date.
set -e

echo "provision: apt packages"
sudo -n env DEBIAN_FRONTEND=noninteractive apt-get update
sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y \
  --no-install-recommends \
  build-essential m4 pkg-config zlib1g-dev libgmp-dev libssl-dev \
  bubblewrap rsync curl ca-certificates git unzip bzip2 patch gnupg \
  binutils-riscv64-unknown-elf gcc-riscv64-unknown-elf \
  qemu-system-misc ninja-build libglib2.0-dev libpixman-1-dev python3-venv

# qemu 11's configure builds meson in a non-isolated venv, and jammy's
# python 3.10 wants tomli — the distro package when present, a pip
# install otherwise.
sudo -n apt-get install -y --no-install-recommends python3-tomli 2>/dev/null || {
  sudo -n apt-get install -y --no-install-recommends python3-pip
  python3 -m pip install --user tomli
}

# The TypeScript and wasm goldens run their output on Node. The
# TypeScript target emits .ts files, which Node only executes natively
# since 23.6 (type stripping) — Ubuntu 22.04's own nodejs is 12, and
# even 20 refuses the extension.
echo "provision: node"
curl -fsSL https://deb.nodesource.com/setup_24.x |
  sudo -n env DEBIAN_FRONTEND=noninteractive bash -
sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y \
  --no-install-recommends nodejs

# Erlang/OTP from the hex.pm bob precompiled builds. Ubuntu 22.04's own
# Erlang is 24, and the beam goldens hang under it — the compiled
# programs never return — where OTP 29 runs them green, so the builder
# carries the 29.x line the reference host runs. The archive installs
# beside the dist packages and its bin links shadow apt's erl on PATH.
# The latest 29.x build is read off bob's index with its sha256 on every
# run, so a rerun picks up the newest patch release.
echo "provision: erlang otp 29"
case "$(uname -m)" in
aarch64) otparch=arm64 ;;
x86_64) otparch=amd64 ;;
*)
  echo "provision-linux-builder.sh: unsupported arch: $(uname -m)" >&2
  exit 1
  ;;
esac
line=$(curl -fsSL "https://builds.hex.pm/builds/otp/$otparch/ubuntu-22.04/builds.txt" |
  grep "^OTP-29" | tail -1)
otp=$(echo "$line" | cut -d " " -f1)
sha=$(echo "$line" | cut -d " " -f4)
if [ -z "$otp" ] || [ -z "$sha" ]; then
  echo "provision-linux-builder.sh: no OTP-29 build on bob's index" >&2
  exit 1
fi
curl -fsSL "https://builds.hex.pm/builds/otp/$otparch/ubuntu-22.04/$otp.tar.gz" \
  -o /tmp/otp.tar.gz
echo "$sha  /tmp/otp.tar.gz" | sha256sum -c - >/dev/null
sudo -n mkdir -p /usr/local/lib/erlang
sudo -n tar -xzf /tmp/otp.tar.gz -C /usr/local/lib/erlang --strip-components=1
sudo -n /usr/local/lib/erlang/Install -minimal /usr/local/lib/erlang >/dev/null
for b in erl erlc escript; do
  sudo -n ln -sf "/usr/local/lib/erlang/bin/$b" "/usr/local/bin/$b"
done

# QEMU from source. Ubuntu 22.04 ships 6.2, whose riscv virt drops the
# flattened device tree at RAM base + 0x07000000 — exactly the page
# peek_poke's corpus uses as its playground — and that red the riscv64
# goldens before the corpus pre-zeroed its word (TOFIX T-31). The
# reference host runs 11.1.4, which places the DTB elsewhere and boots
# a newer OpenSBI; build that exact release once into /usr/local, where
# it shadows apt's on PATH. The tarball bundles meson and dtc; only the
# riscv64 system emulator is configured, so the build stays minutes.
echo "provision: qemu 11.1.4"
if /usr/local/bin/qemu-system-riscv64 --version 2>/dev/null | grep -q "11.1.4"; then
  echo "provision: qemu 11.1.4 already built"
else
  curl -fsSL https://download.qemu.org/qemu-11.1.4.tar.xz -o /tmp/qemu.tar.xz
  mkdir -p /tmp/qemu-build
  tar -xJf /tmp/qemu.tar.xz -C /tmp/qemu-build --strip-components=1
  cd /tmp/qemu-build
  ./configure --target-list=riscv64-softmmu --disable-docs --disable-tools \
    --disable-guest-agent --disable-bochs --disable-cloop --disable-dmg \
    --disable-qcow1 --disable-vmdk --disable-vvfat --disable-qed \
    --disable-parallels --prefix=/usr/local
  make -j"$(nproc)"
  sudo -n make install
  cd /
  sudo -n mv /tmp/qemu.tar.xz "/tmp/qemu-$(date +%Y%m%d-%H%M%S).tar.xz"
fi

# GNU binutils from source. Ubuntu 22.04's riscv64 cross binutils are
# 2.35, which predates the Sstc CSR names (`stimecmp`) the metal
# kernel's trap.S assembles — the emo_os suite reds at the assembler
# (`unknown CSR 'stimecmp'`) where the reference host's 2.47 assembles
# clean. Build that exact release into /usr/local, shadowing apt's on
# PATH; gdb, sim, and gprofng stay out, so gas, ld, and the binutils
# are the minutes this needs.
echo "provision: binutils 2.47"
if /usr/local/bin/riscv64-unknown-elf-as --version 2>/dev/null | grep -q "2.47"; then
  echo "provision: binutils 2.47 already built"
else
  curl -fsSL https://ftp.gnu.org/gnu/binutils/binutils-2.47.tar.xz \
    -o /tmp/binutils.tar.xz
  mkdir -p /tmp/binutils-build
  tar -xJf /tmp/binutils.tar.xz -C /tmp/binutils-build --strip-components=1
  cd /tmp/binutils-build
  ./configure --target=riscv64-unknown-elf --prefix=/usr/local \
    --disable-gdb --disable-sim --disable-gprofng --disable-werror \
    --with-system-zlib
  make -j"$(nproc)"
  sudo -n make install
  cd /
  sudo -n mv /tmp/binutils.tar.xz "/tmp/binutils-$(date +%Y%m%d-%H%M%S).tar.xz"
fi

# opam from the official binary release — Ubuntu 22.04's opam 2.1
# predates repository features the switch needs. The download honors
# the proxy Lima propagates from the host.
echo "provision: opam"
case "$(uname -m)" in
aarch64) arch=arm64 ;;
x86_64) arch=x86_64 ;;
*)
  echo "provision-linux-builder.sh: unsupported arch: $(uname -m)" >&2
  exit 1
  ;;
esac
curl -fsSL "https://github.com/ocaml/opam/releases/download/2.6.1/opam-2.6.1-${arch}-linux" \
  -o /tmp/opam
sudo -n install -m 755 /tmp/opam /usr/local/bin/opam

echo "provision: ocaml 5.5.2 switch"
if [ ! -d "${OPAMROOT:-$HOME/.opam}" ]; then
  opam init -y --bare --disable-sandboxing
fi
opam repository set-url default https://opam.ocaml.org
opam update -y
if ! opam switch list --short | grep -qx '5.5.2'; then
  opam switch create 5.5.2 -y
fi
opam install -y dune cmdliner alcotest eio_main ssl yojson digestif
opam clean
echo "provision: ready"
