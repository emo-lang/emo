#!/bin/sh
# Builds and tests the release archives on this machine — the release
# pipeline's build farm is local. macOS arm64 builds natively; both
# Linux archives build in Lima VMs running Ubuntu 22.04 (the oldest
# supported glibc), the amd64 one under QEMU emulation. Every Linux
# archive is then smoke-run in a clean Ubuntu 22.04 VM before it ships;
# the macOS archive is smoke-run on the host.
# Intel Macs are not a shipping target — there is no macOS x86_64.
#
# Usage: build-release.sh <tag> [dist-dir]
#
# The Linux builds need the local builder VMs — created once and
# reused across releases:
#
#   just release-image arm64
#   just release-image amd64
#
# EMO_OCAML_SWITCH overrides the host opam switch (default 5.5.2).
set -e

tag=$1
dist=${2:-dist}
switch=${EMO_OCAML_SWITCH:-5.5.2}
if [ -z "$tag" ]; then
  echo "usage: build-release.sh <tag> [dist-dir]" >&2
  exit 64
fi
case "$(uname -s)/$(uname -m)" in
Darwin/arm64) ;;
*)
  echo "build-release.sh: run this on an Apple Silicon Mac — the macOS archive is arm64-only" >&2
  exit 64
  ;;
esac
if ! command -v limactl >/dev/null 2>&1; then
  echo "build-release.sh: Lima is not installed — brew install lima" >&2
  exit 64
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
mkdir -p "$dist"
dist=$(CDPATH= cd -- "$dist" && pwd)
for f in "$dist"/emo-"$tag"-*; do
  [ -e "$f" ] || continue
  echo "build-release.sh: $f already exists — clear it or use a fresh dist dir" >&2
  exit 65
done

echo "build: macOS arm64 (native)"
opam exec --switch "$switch" -- dune build --profile release src/emo_cli/emo.exe
# A hard ceiling: a hung suite must fail the release, not stall it.
perl -e 'alarm shift; exec @ARGV' 2700 \
  opam exec --switch "$switch" -- dune test --profile release
"$root/devtools/package-release.sh" _build/default/src/emo_cli/emo.exe \
  "$tag" macos arm64 "$dist"

work=$(mktemp -d "${TMPDIR:-/tmp}/emo-release-verify.XXXXXX")
trap 'rm -rf "$work"' EXIT
unzip -q "$dist/emo-$tag-macos-arm64.zip" -d "$work"
EMO_RELEASE_TAG="$tag" sh "$root/devtools/smoke-verify.sh" \
  "$work/emo-$tag-macos-arm64"
echo "build: macOS arm64 verified"

build_linux() {
  arch=$1
  # Archive names follow the Linux convention (aarch64); Lima and the
  # builder VMs follow their own (arm64, x86_64).
  case $arch in
  aarch64)
    imgarch=arm64
    limaarch=aarch64
    vmtype=vz
    ;;
  amd64)
    imgarch=amd64
    limaarch=x86_64
    vmtype=qemu
    ;;
  esac
  vm=emo-release-ubuntu2204-$imgarch
  if ! limactl list --format '{{.Name}} {{.Arch}}' |
    grep -qx "$vm $limaarch"; then
    echo "build-release.sh: missing builder VM $vm — run: just release-image $imgarch" >&2
    exit 65
  fi

  # Boot every leg from a stopped builder: the qemu builder mounts the
  # host tree through 9p fscache, which never revalidates against the
  # host — a VM left running by an aborted run would keep serving the
  # source it cached at boot and ship stale code in the archive.
  limactl stop "$vm" >/dev/null 2>&1 || true

  echo "build: linux $arch (Lima VM $vm)"
  guest=$(limactl shell --start --workdir=/ "$vm" -- mktemp -d)
  # The VM mounts the host home read-only at its host path; the build
  # script copies what it needs into the VM's own writable root.
  limactl shell --workdir=/ "$vm" -- env EMO_RELEASE_TAG="$tag" \
    EMO_RELEASE_SRC="$root" EMO_RELEASE_OUT="$guest" \
    sh "$root/devtools/build-linux-release.sh" "$arch"
  limactl copy --backend=scp \
    "$vm:$guest/emo-$tag-linux-$arch.tar.gz" "$dist/"
  limactl stop "$vm" >/dev/null

  # A fresh Ubuntu with no mounts and no toolchain: the proof that the
  # archive is self-contained. Scripts and the archive go in over SSH.
  verify=emo-verify-ubuntu2204-$imgarch
  if ! limactl list -q | grep -qx "$verify"; then
    echo "build: creating clean Ubuntu 22.04 verifier $verify"
    limactl start --tty=false --name="$verify" --arch="$limaarch" \
      --vm-type="$vmtype" --mount-none --containerd=none \
      template:ubuntu-22.04 >/dev/null
  else
    limactl start --tty=false "$verify" >/dev/null
  fi
  vguest=$(limactl shell --workdir=/ "$verify" -- mktemp -d)
  limactl copy --backend=scp "$root/devtools/clean-verify.sh" \
    "$verify:$vguest/clean-verify.sh"
  limactl copy --backend=scp "$root/devtools/smoke-verify.sh" \
    "$verify:$vguest/smoke-verify.sh"
  limactl copy --backend=scp "$dist/emo-$tag-linux-$arch.tar.gz" \
    "$verify:$vguest/"
  limactl shell --workdir=/ "$verify" -- env EMO_RELEASE_TAG="$tag" \
    EMO_RELEASE_ARCH="$arch" \
    EMO_RELEASE_ARCHIVE="$vguest/emo-$tag-linux-$arch.tar.gz" \
    EMO_RELEASE_SMOKE="$vguest/smoke-verify.sh" \
    sh "$vguest/clean-verify.sh"
  limactl stop "$verify" >/dev/null
  echo "build: linux $arch verified"
}

build_linux aarch64
build_linux amd64

(
  cd "$dist" &&
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum emo-*.zip emo-*.tar.gz >SHA256SUMS
    else
      shasum -a 256 emo-*.zip emo-*.tar.gz >SHA256SUMS
    fi
)
cat "$dist/SHA256SUMS"
echo "build: $dist holds the $tag release set (1 macOS zip, 2 Linux tar.gz)"
