#!/bin/sh
# Runs INSIDE the emo-release builder VM (see release-builder.yaml).
# EMO_RELEASE_SRC is the repository as mounted from the host (read-only)
# and EMO_RELEASE_OUT is a writable directory inside the VM;
# EMO_RELEASE_TAG names the release. Argument: the architecture name
# used in archive names (aarch64 or amd64).
#
# The source is copied to OUT/src with _build, dist, the git directory
# and the other build outputs left behind — the host's source tree only
# ever sees reads, and the caller fetches just the packaged archive.
set -e
tag=${EMO_RELEASE_TAG:?EMO_RELEASE_TAG}
src=${EMO_RELEASE_SRC:?EMO_RELEASE_SRC}
out=${EMO_RELEASE_OUT:?EMO_RELEASE_OUT}
arch=$1
case $arch in
aarch64 | amd64) ;;
*)
  echo "usage: build-linux-release.sh <aarch64|amd64>" >&2
  exit 64
  ;;
esac
if [ ! -d "$src" ]; then
  echo "build-linux-release.sh: $src is not readable inside the VM — the builder must mount the host home" >&2
  exit 65
fi

build=$out/src
mkdir -p "$build"
cd "$src"
tar -cf - --exclude=./_build --exclude=./dist --exclude=./.git \
  --exclude='*/.emo-build' --exclude='*/_build' \
  --exclude=./editors/zed/target --exclude='*/node_modules' . |
  (cd "$build" && tar -xf -)
cd "$build"

opam exec -- dune build --profile release src/emo_cli/emo.exe
# A hard ceiling: a hung suite must fail the release, not stall it.
# The amd64 leg runs the suite under QEMU emulation, several times
# slower than native — the ceiling has to clear the emulated suite,
# not just a hung one.
timeout 7200 opam exec -- dune test --profile release

sh devtools/package-release.sh _build/default/src/emo_cli/emo.exe \
  "$tag" linux "$arch" "$out"
