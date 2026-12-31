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
# A rerun skips any leg whose archive already sits in dist beside a
# matching .sha256 (macOS .zip.sha256 is written at packaging; a Linux
# .tar.gz.sha256 is written once its clean-VM verify has passed). A Linux
# archive without a matching .sha256 rebuilds and writes one.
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
archive_verified() {
  name=$1
  [ -f "$dist/$name" ] && [ -f "$dist/$name.sha256" ] || return 1
  (
    cd "$dist" &&
      if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -c "$name.sha256" >/dev/null 2>&1
      else
        shasum -a 256 -c "$name.sha256" >/dev/null 2>&1
      fi
  )
}

mac_zip=emo-"$tag"-macos-arm64.zip
mac_done=false
if archive_verified "$mac_zip"; then
  mac_done=true
elif [ -e "$dist/$mac_zip.sha256" ]; then
  echo "build-release.sh: $dist/$mac_zip does not match $mac_zip.sha256 — clear it and rerun" >&2
  exit 65
elif [ -e "$dist/$mac_zip" ]; then
  echo "build-release.sh: $dist/$mac_zip exists without $mac_zip.sha256 — clear it and rerun" >&2
  exit 65
fi

for f in "$dist"/emo-"$tag"-*; do
  [ -e "$f" ] || continue
  case ${f##*/} in
  "$mac_zip" | "$mac_zip.sha256" | emo-"$tag"-linux-*.tar.gz | \
    emo-"$tag"-linux-*.tar.gz.sha256) ;;
  *)
    echo "build-release.sh: $f already exists — clear it or use a fresh dist dir" >&2
    exit 65
    ;;
  esac
done

if [ "$mac_done" = true ]; then
  echo "build: macOS arm64 ($mac_zip and matching .sha256 present) — skipping"
else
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
fi

build_linux() {
  arch=$1
  archive=emo-"$tag"-linux-$arch.tar.gz
  if archive_verified "$archive"; then
    echo "build: linux $arch ($archive and matching .sha256 present) — skipping"
    return 0
  fi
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
    "$vm:$guest/$archive" "$dist/"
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
  limactl copy --backend=scp "$dist/$archive" \
    "$verify:$vguest/"
  limactl shell --workdir=/ "$verify" -- env EMO_RELEASE_TAG="$tag" \
    EMO_RELEASE_ARCH="$arch" \
    EMO_RELEASE_ARCHIVE="$vguest/$archive" \
    EMO_RELEASE_SMOKE="$vguest/smoke-verify.sh" \
    sh "$vguest/clean-verify.sh"
  limactl stop "$verify" >/dev/null
  # Written only after clean-verify passed: a matching .sha256 on a rerun
  # marks the whole leg, build and verification alike, as done.
  (
    cd "$dist" &&
      if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$archive" >"$archive.sha256"
      else
        shasum -a 256 "$archive" >"$archive.sha256"
      fi
  )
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
