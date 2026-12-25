#!/bin/sh
# Install emo-crond on macOS (user mode).
#
#   ./install-macos.sh [path-to-built-binary]
#
# Build the binary first from projects/emo-crond:
#   emo build -t c main.emo -o emo-crond
#
# Installs the binary to $PREFIX/bin (default ~/.local/bin), creates a default
# jobs file at ~/.config/emo-crond/jobs.emo (only when none exists), and loads
# a per-user LaunchAgent that runs the daemon at login.
#
# System mode (--system) and install-linux.sh do not apply on macOS: accounts
# live outside /etc/passwd, so jobs here cannot carry a `user` field.

set -eu

if [ "$(uname -s)" != "Darwin" ]; then
  echo "install-macos.sh: this installer is for macOS only" >&2
  exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
  echo "install-macos.sh: run as your own account, not root (user-mode install)" >&2
  exit 1
fi

PREFIX=${PREFIX:-"$HOME/.local"}
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BIN=${1:-"$DIR/emo-crond"}

if [ ! -x "$BIN" ]; then
  echo "install-macos.sh: binary not found or not executable: $BIN" >&2
  echo "build it first: emo build -t c main.emo -o emo-crond" >&2
  exit 1
fi

BIN_DST="$PREFIX/bin/emo-crond"
CONFIG_DIR=${XDG_CONFIG_HOME:-"$HOME/.config"}/emo-crond
JOBS="$CONFIG_DIR/jobs.emo"
STATE_DIR=${XDG_STATE_HOME:-"$HOME/.local/state"}/emo-crond
AGENTS_DIR="$HOME/Library/LaunchAgents"
LABEL="com.emo-lang.emo-crond"
PLIST="$AGENTS_DIR/${LABEL}.plist"
WRAPPER="$PREFIX/libexec/emo-crond-launchd"

ZONE=UTC
link=$(readlink /etc/localtime 2>/dev/null || true)
case "$link" in
  *zoneinfo/*)
    candidate=${link##*zoneinfo/}
    if [ -n "$candidate" ] && [ -f "/usr/share/zoneinfo/$candidate" ]; then
      ZONE=$candidate
    fi
    ;;
esac

install -d "$PREFIX/bin" "$PREFIX/libexec" "$CONFIG_DIR" "$STATE_DIR" "$AGENTS_DIR"
install -m 0755 "$BIN" "$BIN_DST"

if [ ! -f "$JOBS" ]; then
  cat > "$JOBS" <<EOF
// ~/.config/emo-crond/jobs.emo
// macOS user-mode jobs: entries run as your own account and carry no
// \`user\` field (system mode is not supported on macOS).
jobs(
  timezone: "${ZONE}",
  entries: [
    job(
      name: "boot-greeting",
      description: "run once when the daemon starts",
      schedule: "on boot",
      run: "echo emo-crond started"
    )
  ]
)
EOF
  chmod 0644 "$JOBS"
  echo "installed default $JOBS"
fi

if ! "$BIN_DST" check "$JOBS" >/dev/null; then
  echo "install-macos.sh: jobs file failed validation: $JOBS" >&2
  exit 1
fi

cat > "$WRAPPER" <<'WRAPPER_EOF'
#!/bin/sh
# LaunchAgent shim: macOS has no /proc, so emo-crond cannot tell a dead pid
# from a live one and would refuse to start on a stale pidfile. Remove the
# pidfile when its process is gone, then start the daemon.
state_dir=$1
jobs=$2
bin=$3
pid_file="$state_dir/emo-crond.pid"
if [ -f "$pid_file" ]; then
  pid=$(cat "$pid_file" 2>/dev/null || true)
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$pid_file"
  fi
fi
exec "$bin" run --state-dir "$state_dir" "$jobs"
WRAPPER_EOF
chmod 0755 "$WRAPPER"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${WRAPPER}</string>
    <string>${STATE_DIR}</string>
    <string>${JOBS}</string>
    <string>${BIN_DST}</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${HOME}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${STATE_DIR}/launchd.out.log</string>
  <key>StandardErrorPath</key>
  <string>${STATE_DIR}/launchd.err.log</string>
</dict>
</plist>
EOF
chmod 0644 "$PLIST"
plutil -lint "$PLIST" >/dev/null

DOMAIN="gui/$(id -u)"
LOADED=0
if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  LOADED=1
fi

if [ -f "$STATE_DIR/emo-crond.pid" ]; then
  live=$(cat "$STATE_DIR/emo-crond.pid" 2>/dev/null || true)
  if [ -n "$live" ] && kill -0 "$live" 2>/dev/null && [ "$LOADED" -eq 0 ]; then
    if ! "$BIN_DST" stop --state-dir "$STATE_DIR" >/dev/null 2>&1; then
      echo "install-macos.sh: emo-crond is already running (pid ${live}); stop it first:" >&2
      echo "  \"$BIN_DST\" stop --state-dir \"$STATE_DIR\"" >&2
      exit 1
    fi
  fi
fi

if [ "$LOADED" -eq 1 ]; then
  launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
fi

if ! launchctl bootstrap "$DOMAIN" "$PLIST"; then
  echo "install-macos.sh: could not load the LaunchAgent; load it manually:" >&2
  echo "  launchctl bootstrap \"${DOMAIN}\" \"${PLIST}\"" >&2
  exit 1
fi

echo "installed $BIN_DST"
echo "installed $PLIST and loaded LaunchAgent ${LABEL}"
echo "edit $JOBS, then:"
echo "  \"$BIN_DST\" check \"$JOBS\""
echo "  \"$BIN_DST\" status --state-dir \"$STATE_DIR\""
echo "  \"$BIN_DST\" stop --state-dir \"$STATE_DIR\""
