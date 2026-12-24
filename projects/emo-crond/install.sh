#!/bin/sh
# Install emo-crond on Linux (system mode).
#
#   ./install.sh [path-to-built-binary]
#
# Build the binary first from projects/emo-crond:
#   emo build -t c main.emo -o emo-crond
#
# Installs the binary to $PREFIX/bin (default /usr/local/bin), the sample
# jobs file to /etc/emocrond/jobs.emo (only when none exists), and the
# systemd unit when systemctl is present. Run as root.

set -eu

PREFIX=${PREFIX:-/usr/local}
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BIN=${1:-"$DIR/emo-crond"}

if [ ! -x "$BIN" ]; then
  echo "install.sh: binary not found or not executable: $BIN" >&2
  echo "build it first: emo build -t c main.emo -o emo-crond" >&2
  exit 1
fi

install -d "$PREFIX/bin" /etc/emocrond
install -m 0755 "$BIN" "$PREFIX/bin/emocrond"

if [ ! -f /etc/emocrond/jobs.emo ]; then
  install -m 0644 "$DIR/examples/jobs.conf" /etc/emocrond/jobs.emo
  echo "installed sample /etc/emocrond/jobs.emo"
fi

if command -v systemctl >/dev/null 2>&1; then
  install -m 0644 "$DIR/packaging/systemd/emocrond.service" /etc/systemd/system/emocrond.service
  systemctl daemon-reload
  echo "installed /etc/systemd/system/emocrond.service"
  echo "edit /etc/emocrond/jobs.emo, then: systemctl enable --now emocrond"
else
  echo "systemctl not found; unit left at $DIR/packaging/systemd/emocrond.service"
  echo "run manually: emocrond run --system"
fi
