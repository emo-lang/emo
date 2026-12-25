#!/bin/sh
# Run emo-crond in the foreground (user mode).
#
#   ./run-fg.sh [jobs-file]
#
# Defaults: ./emo-crond (else emo-crond on PATH) and
# ~/.config/emo-crond/jobs.emo.

set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ -n "${EMO_CROND_BIN:-}" ]; then
  BIN=$EMO_CROND_BIN
elif [ -x "$DIR/emo-crond" ]; then
  BIN="$DIR/emo-crond"
else
  BIN=$(command -v emo-crond 2>/dev/null || true)
fi

if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
  echo "run-fg.sh: emo-crond binary not found; build it first:" >&2
  echo "  emo build -t c main.emo -o emo-crond" >&2
  exit 1
fi

CONFIG_BASE=${XDG_CONFIG_HOME:-"$HOME/.config"}
JOBS=${1:-"$CONFIG_BASE/emo-crond/jobs.emo"}

if [ ! -f "$JOBS" ]; then
  echo "run-fg.sh: jobs file not found: $JOBS" >&2
  echo "install the default config first (install-macos.sh) or pass a jobs file" >&2
  exit 1
fi

exec "$BIN" run "$JOBS"
