#!/bin/sh
# Extracts a Linux archive and smoke-runs it inside this clean Ubuntu
# VM — the proof that the archive is self-contained: no toolchain, no
# opam, nothing but the base image.
#
# Env: EMO_RELEASE_TAG, EMO_RELEASE_ARCH (aarch64 or amd64),
# EMO_RELEASE_ARCHIVE (the archive under test), EMO_RELEASE_SMOKE
# (devtools/smoke-verify.sh copied into this VM).
set -e
tag=${EMO_RELEASE_TAG:?EMO_RELEASE_TAG}
arch=${EMO_RELEASE_ARCH:?EMO_RELEASE_ARCH}
archive=${EMO_RELEASE_ARCHIVE:?EMO_RELEASE_ARCHIVE}
smoke=${EMO_RELEASE_SMOKE:?EMO_RELEASE_SMOKE}
work=$(mktemp -d)
cd "$work"
tar xzf "$archive"
sh "$smoke" "$work/emo-$tag-linux-$arch"
