#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

elf='main.elf'

if [ ! -f "$elf" ]; then
  echo "run.sh: $elf not found; build both images first — start.sh does it" >&2
  echo "  (it stages the desktop's packages into a registry the user image" >&2
  echo "  requires, then builds the user image and the kernel; by hand, see" >&2
  echo "  docs/how-to-start-emoos.md)" >&2
  exit 1
fi

# The corpus leg (emo-desktop A7.3, A8.3): the frames' digests are the
# hosted corpus's numbers, never this file's. The fb backend's frame
# golden (projects/emo-desktop/fb/frame/golden) runs the counter the
# screen pass runs — the same loop, the same three keys — on the hosted
# canvas, and pins one `frame <digest>` line per presented frame in
# `expected.txt`: four lines, the mount's frame and one per key, the
# same bytes from the interpreter and every hosted target, the fb
# gate's own assertion. The assertions below read that file: the lines
# the pass prints as its carve presents, in the file's order, and the
# folds over the display's two screendumps — the first frame's and the
# session's last. The metal and the corpus cannot drift apart, because
# the numbers live in one place and it is the corpus. The dune smoke
# runs this script from a scratch tree that carries no fb tree and
# points FRAME_EXPECTED at the repository's file; a missing file is the
# loud end, never a default.
frame_expected=${FRAME_EXPECTED:-../emo-desktop/fb/frame/golden/expected.txt}
if [ ! -f "$frame_expected" ]; then
  echo "run.sh: the frames' corpus file is missing: $frame_expected" >&2
  echo "  (the hosted golden under projects/emo-desktop/fb/frame/golden pins the" >&2
  echo "  digests this run asserts; FRAME_EXPECTED names the file)" >&2
  exit 1
fi
frame_digests=$(awk '$1 == "frame" { print $2 }' "$frame_expected")
for d in $frame_digests; do
  case $d in
    ''|*[!0-9]*)
      echo "run.sh: $frame_expected carries a 'frame' line that is not a digest" >&2
      exit 1
      ;;
  esac
done
if [ "$(echo "$frame_digests" | wc -w | tr -d ' ')" -ne 4 ]; then
  echo "run.sh: $frame_expected must carry four 'frame <digest>' lines — the" >&2
  echo "  counter's session is the mount's frame and one per key (add, add, sub)" >&2
  exit 1
fi
frame_digest=$(echo "$frame_digests" | head -1)
frame_last=$(echo "$frame_digests" | tail -1)

# The window shell's corpus file (emo-desktop A9.1): the fb window
# golden (projects/emo-desktop/fb/win/golden) paints the shell pass's
# two windows through the session the pass runs — up, a focus, a key,
# a drag's focus and release, a drag back, a key — on the hosted canvas
# and pins one `frame <digest>` line per present: nine lines, the same
# bytes from every hosted target. The assertions below read that file
# the way they read the frames': the lines the pass prints as its
# windows present, in the file's order, and the folds over each
# window's rectangle of the display's screendumps at the beats the
# pointer is parked away. WIN_EXPECTED names the file; the dune smoke
# points it at the repository's.
win_expected=${WIN_EXPECTED:-../emo-desktop/fb/win/golden/expected.txt}
dock_expected=${DOCK_EXPECTED:-../emo-desktop/fb/desktop/golden/expected.txt}
if [ ! -f "$dock_expected" ]; then
  echo "run.sh: the dock's corpus file is missing: $dock_expected" >&2
  exit 1
fi
dock_digests=$(awk '$1 == "frame" { print $2 }' "$dock_expected")
if [ "$(echo "$dock_digests" | grep -c .)" -ne 11 ]; then
  echo "run.sh: $dock_expected must carry eleven 'frame <digest>' lines — the dock's" >&2
  echo "  strip with no app focused, alpha's tile lit, beta's (the desk era's" >&2
  echo "  three), then the launcher's residency: the empty strip, the counter's" >&2
  echo "  dot, two, all three, the quits' way back down, the empty strip" >&2
  echo "  again and the terminal's own dot at the fourth app tile (emo-desktop" >&2
  echo "  A12.1, T-49)" >&2
  exit 1
fi
dock_line() {
  echo "$dock_digests" | sed -n "${1}p"
}
desk_dock_digests=$(echo "$dock_digests" | head -3)
desktop_dock_digests=$(echo "$dock_digests" | tail -8)
if [ ! -f "$win_expected" ]; then
  echo "run.sh: the windows' corpus file is missing: $win_expected" >&2
  echo "  (the hosted golden under projects/emo-desktop/fb/win/golden pins the" >&2
  echo "  digests this run asserts; WIN_EXPECTED names the file)" >&2
  exit 1
fi
win_digests=$(awk '$1 == "frame" { print $2 }' "$win_expected")
for d in $win_digests; do
  case $d in
    ''|*[!0-9]*)
      echo "run.sh: $win_expected carries a 'frame' line that is not a digest" >&2
      exit 1
      ;;
  esac
done
if [ "$(echo "$win_digests" | wc -w | tr -d ' ')" -ne 15 ]; then
  echo "run.sh: $win_expected must carry fifteen 'frame <digest>' lines — the" >&2
  echo "  window shell's session is two windows up, a focus's sweep (the" >&2
  echo "  motion layer's four frames, M32), a key, a drag's focus and" >&2
  echo "  release, a drag back, a key" >&2
  exit 1
fi
win_line() {
  echo "$win_digests" | sed -n "${1}p"
}

# The first apps' corpus file (emo-desktop A10.3, the launcher's
# replay A12.1, the terminal's M38): the apps golden
# (projects/emo-desktop/fb/apps/golden)
# runs the counter, the file browser, the editor and the terminal
# through the
# sessions the metal's passes run — the launcher's exec order now: the
# counter's tile (its session whole), the browser's tile, the editor's
# the REPL's own exec command, the terminal's the same — on the hosted
# canvas, one `frame
# <digest>` line per present: forty-four lines, the counter's mount
# and keys, the browser's mount and keys, the editor's mount and its
# twenty-three keys (a, Enter, b, Left, Backspace, End, c, Home,
# Delete, Copy, End, Paste, Home, Cut, d, Paste, Home, Shift+End,
# Copy, Left, Shift+Home, x, Paste — the copy repeating the frame
# before it, no pixel of its own), the terminal's mount and its
# thirteen events (h, i, the drain, Enter, the drain, the four line
# keys, and the wheel's two-up two-down scrollback walk, T-47); the
# exits close
# the block as
# the desktop hears them (`desktop <name> exit 0`). The
# assertions below read that file the way they read the windows': the
# frames in the file's order and the folds over each app's rectangle
# of the display's screendumps at the beats the pointer is parked
# away. APPS_EXPECTED names the file; the dune smoke points it at the
# repository's.
apps_expected=${APPS_EXPECTED:-../emo-desktop/fb/apps/golden/expected.txt}
if [ ! -f "$apps_expected" ]; then
  echo "run.sh: the apps' corpus file is missing: $apps_expected" >&2
  echo "  (the hosted golden under projects/emo-desktop/fb/apps/golden pins the" >&2
  echo "  digests this run asserts; APPS_EXPECTED names the file)" >&2
  exit 1
fi
apps_digests=$(awk '$1 == "frame" { print $2 }' "$apps_expected")
for d in $apps_digests; do
  case $d in
    ''|*[!0-9]*)
      echo "run.sh: $apps_expected carries a 'frame' line that is not a digest" >&2
      exit 1
      ;;
  esac
done
if [ "$(echo "$apps_digests" | wc -w | tr -d ' ')" -ne 44 ]; then
  echo "run.sh: $apps_expected must carry forty-four 'frame <digest>' lines — the" >&2
  echo "  launcher's session is the counter's mount and its keys (add, sub)," >&2
  echo "  the browser's mount and keys (down, open), the editor's mount" >&2
  echo "  and its twenty-three keys (a, Enter, b, Left, Backspace, End, c," >&2
  echo "  Home, Delete, Copy, End, Paste, Home, Cut, d, Paste, Home, Shift+End," >&2
  echo "  Copy, Left, Shift+Home, x, Paste), and the terminal's mount and its" >&2
  echo "  thirteen events (h, i, the drain, Enter, the drain, the four line" >&2
  echo "  keys, and the wheel's two-up two-down scrollback walk), M38/T-47" >&2
  exit 1
fi
# The terminal window's own fold (emo-desktop M38, re-pinned by the
# T-47 round's banner-in-the-ring and SGR paint): the session's end
# state — the grid the machine's own line filled, the hosted script's
# grouping a different one, so the digest is this run's own pin, not
# the corpus golden's. The resized window's fold (emo-desktop M39):
# the same discipline, the grid the new size's own derivation laid,
# now after the caret beat and the scrollback's echo fill. `scroll` is
# the wheel-up frame the grid paints one row back (T-47); `live` is
# the frame the glass returns to on wheel-down; `pipe` is the in-place
# exec child's line in the grid (T-46).
term_digest=${TERM_DIGEST:-3060888271}
term_resized_digest=${TERM_RESIZED_DIGEST:-1589536191}
term_scroll_digest=${TERM_SCROLL_DIGEST:-2128679085}
term_live_digest=${TERM_LIVE_DIGEST:-281265992}
term_pipe_digest=${TERM_PIPE_DIGEST:-478125039}
# The child session's folds (A38.2's forked dash, T-45's ride): the
# same window, the glass showing dash's prompt and the command's
# answer beside the terminal's local echo — each fold its own pin.
term_dash_digest=${TERM_DASH_DIGEST:-2029428700}
term_dash_resized_digest=${TERM_DASH_RESIZED_DIGEST:-2148826752}
term_dash_scroll_digest=${TERM_DASH_SCROLL_DIGEST:-1866100398}
term_dash_live_digest=${TERM_DASH_LIVE_DIGEST:-268045833}
app_line() {
  echo "$apps_digests" | sed -n "${1}p"
}

# The notification center's corpus file (emo-desktop M25, A25.3): the
# hosted twin's whole-window digests — the card's own window (the card
# is the card's size) and the panel's (the display's height between the
# header and the dock), both the round fold the walk's mask takes. The
# metal's surfaces are the package's drawings through the carve, so the
# display's rectangle folds to these numbers; NOTIFY_EXPECTED names the
# file, the dune smoke points it at the repository's.
notify_expected=${NOTIFY_EXPECTED:-../emo-desktop/fb/notify/golden/expected.txt}
if [ ! -f "$notify_expected" ]; then
  echo "run.sh: the notification center's corpus file is missing: $notify_expected" >&2
  exit 1
fi
notify_card=$(awk '$1 == "card" { print $2 }' "$notify_expected")
notify_panel=$(awk '$1 == "center" { print $2 }' "$notify_expected")
notify_panel_dnd=$(awk '$1 == "center_dnd" { print $2 }' "$notify_expected")
notify_panel2=$(awk '$1 == "center2" { print $2 }' "$notify_expected")
for d in "$notify_card" "$notify_panel" "$notify_panel_dnd" "$notify_panel2"; do
  case $d in
    ''|*[!0-9]*)
      echo "run.sh: $notify_expected must carry card, center, center_dnd and center2 digests" >&2
      exit 1
      ;;
  esac
done

# The pointer's drawing (emo-desktop A8.2, T8.11): the sprite the
# compositor's cursor plane composites is the desktop's, drawn in
# `pointer.emo` as rows of cells (`#` ink, `o` paper, `.` clear), and
# the model of the display below reads those rows off the same file —
# the display's pixels and the drawing cannot drift apart, for the
# reason the frame's digest cannot: one drawing, one file. POINTER_SPRITE
# names the file; the dune smoke points it at the repository's.
pointer_sprite=${POINTER_SPRITE:-../emo-desktop/fb/pointer.emo}
if [ ! -f "$pointer_sprite" ]; then
  echo "run.sh: the pointer sprite's drawing is missing: $pointer_sprite" >&2
  echo "  (projects/emo-desktop/fb/pointer.emo draws the sprite the compositor" >&2
  echo "  composites and this run's display model reads; POINTER_SPRITE names it)" >&2
  exit 1
fi
# The desktop's header and the icons' names ink the type's glyphs, and
# the display model inks the same coverage from the same tables
# (emo-desktop A13, A14.2) — one drawing, one file, the sprite's rule.
glyphs_dir=${GLYPHS_DIR:-../emo-desktop/fb/glyphs}
if [ ! -f "$glyphs_dir/reference.py" ]; then
  echo "run.sh: the type's rasterizer is missing: $glyphs_dir/reference.py" >&2
  echo "  (projects/emo-desktop/fb/glyphs/reference.py strikes the glyphs the" >&2
  echo "  desktop inks at the sizes the display reads; GLYPHS_DIR names it)" >&2
  exit 1
fi

# The block device's backing (T7.1): a raw 4 MiB image, written zero
# before the first boot (T7.2) — so the two boots below are one story:
# the first finds a blank disk, the filesystem formats it, and the
# machine installs its own apps onto the volume (emo-desktop A11.1:
# three disk ELFs, the disk their home); the second finds the volume
# the first left and mounts it. A dirty image from an earlier run
# changes nothing.
img='.blk.img'
dd if=/dev/zero of="$img" bs=8388608 count=1 status=none

# One boot: the named CPU config, the serial input on a named pipe
# written only after the kernel is ready — the tick proof's checksum is
# the gate, so the reader's request beats the input and the console
# sleeps in its device-wait before a byte exists — and the -d int
# trace on its own stream (the guest's console bytes are written one
# by one, and a dump woven between them would split the lines the
# assertions read; on stderr the trace never touches the serial). The
# assertions: the greeting, the Sv39 line (the kernel paged on the
# table it built), the checksum, the tick verdict, the filesystem's
# mount lines (the first instance's, then the one the supervisor
# restarted), the five console deliveries in order, the user program's
# proof chain — the kill report included, the machine surviving its
# offender — the screen carve's proof (T8.2: the first full-screen
# pass paints the carve its spawn was granted, the pattern read back
# through the kernel's half, the second screen spawn refused) with the
# desktop's first frame on it (emo-desktop A7.2: the pass lays the fb
# core's tree into the carve before the pattern, its own digest of the
# carve on the wire as `frame <n>`, and the display's screendump at the
# present digests to the same number — the number the hosted twin
# prints) — the
# desktop segment's verbs (T8.4: `output 1920x1080`, the mode the
# device's own answer, and `present ok`, the grant's commit — the
# transfer and the flush complete before the line; the unauthorized
# `present r3` the input pass's refusal) — the
# input merge's proof (T8.3: the pass parked on the merged stream —
# `keys?` — the monitor's sendkey delivering the device's key event,
# the serial's byte riding the same stream after it, the bytes first)
# and the unknown grant's refusal (`close r4`) — the window buffer's
# proof (T8.5: the run handed, the mapping painted and read back, the
# commit recorded, the release home — the lifecycle's four lines and
# the clean exit) — the
# compositor's compositions (T8.6: the stack's blit answering the
# present, the move a second blit at (16,32), the focus, the close —
# the death notice's restart reclaiming the first instance's arena) —
# the golden's eyes (T8.8: the monitor's screendump takes the
# display's PPM once the moved copy's flush has landed, and every
# pixel reads back against the composition history's union — the
# gradient, the first copy's surviving rows, the moved copy on top) —
# the shell's line taking the foreground, the desktop behind it (T7.3,
# T18.4: the prompt,
# the help line, the echo, the list, the boot file read back, the
# refusal after the remove, the unknown word named, and `poweroff`
# reaching the exit route) with the counter command starting the
# machine's program from the prompt (T7.4/T7.5: the console renderer's
# frames, the keys through the Elm loop, the quit key bringing the
# prompt back), the frame allocator's account as the last
# line, and the machine's own exit, the SBI poweroff. Those proof-chain
# and desktop assertions run on the sstc proof leg; the legacy leg
# branches out below to its plain-boot timer, shell and preemption
# assertions. The filesystem's lines differ per boot (T7.2): the first
# boot's first mount formats the blank disk (`files 0`), its restarted
# instance counts the ten files after install and the boot file; the
# second boot's instances count the eleven files the first left.
boot() {
  local cpu="$1" mode="$2" log="$3" mount1="$4" mount2="$5" formats="$6" inst="$7"
  local fifo
  fifo=$(mktemp -u /tmp/emoos-serial.XXXXXX)
  mkfifo "$fifo"
  local mon qmp
  mon=$(mktemp -u /tmp/emoos-mon.XXXXXX)
  qmp=$(mktemp -u /tmp/emoos-qmp.XXXXXX)

  : > "$log"
  : > "$log.trace"
  # force-legacy=false: the transports report version 2 (the modern
  # register layout the driver speaks — 64-bit queue addresses, no
  # guest page size); a transitional device would answer version 1
  # and the driver's loud end names it. The display's mode is the
  # assessment's decided baseline (1920x1080 XRGB8888) — the device
  # property is where that decision lives, and the driver still reads
  # whatever the device answers (T8.1; this QEMU's own default is
  # 1280x800, the golden would name it). The display itself has no
  # window on the asserted leg (`-display none`): its truth is the
  # monitor's screendump (T8.8); the ride's window is start.sh's. The
  # keyboard (T8.3) is the merged input stream's device half and the
  # tablet (T8.11) the pointer's — absolute axes, so the position the
  # monitor's mouse_move names is the position the device reports; the
  # monitor socket is the run's hand — the sendkey and the mouse_move
  # the input beat waits for. The boot word is the golden's own (T18.4's
  # re-cut): the proof chain is the explicit mode's, and the generic
  # loader writes its tag on the user cells page's last word before the
  # machine starts — the kernel's five readers' proof and the user
  # image's chain both read it; a plain boot, the ride's, carries no
  # device and runs neither. The legacy leg below omits the device so
  # it runs that plain boot; the sstc leg writes the proof tag and runs
  # the full proof chain and desktop goldens.
  local loader_dev=''
  if [ "$mode" != legacy ]; then
    loader_dev='-device loader,addr=0x87fffff8,data=0x50524f4f46454d4f,data-len=8'
  fi
  qemu-system-riscv64 -machine virt -nographic -display none -d int -cpu "$cpu" \
    -global virtio-mmio.force-legacy=false \
    -drive file="$img",format=raw,if=none,id=emoos-blk \
    -device virtio-blk-device,drive=emoos-blk \
    -device virtio-gpu-device,xres=1920,yres=1080 \
    -device virtio-keyboard-device \
    -device virtio-tablet-device \
    $loader_dev \
    -monitor unix:"$mon",server,nowait \
    -qmp unix:"$qmp",server,nowait \
    -kernel "$elf" <"$fifo" >"$log" 2>"$log.trace" &
  local qemu_pid=$!
  exec 3>"$fifo"

  local found=0
  if [ "$mode" != legacy ]; then
    for _ in $(seq 1 200); do
      if grep -qF -- '4999999950000000' "$log" 2>/dev/null; then
        found=1
        break
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done

    if [ "$found" -eq 1 ]; then
      printf 'abcde' >&3
    fi

    # The user program's read blocks on the console until a byte exists:
    # feed one once its gate line is on the wire, then wait for the rest
    # of the proof chain.
    for _ in $(seq 1 100); do
      if grep -qF 'gate 500500 w0 r2' "$log" 2>/dev/null; then
        break
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    printf 'X' >&3
  fi

  # The shell (T7.3, docs/shell.md): its line is the machine's
  # foreground once the proof chain is done, the desktop era dressing
  # behind it (T18.4) — the first prompt is the
  # sync point, and every command waits for its answer before the next
  # feed. A line goes out in chunks no longer than the UART's receive
  # FIFO (16 bytes): QEMU delivers a burst before the guest's ISR
  # drains it, and an overrun drops bytes, so the pauses keep the
  # delivery boring. The exchange rides the same assertions as the
  # chain below; the poweroff command is what reaches the exit route
  # now.
  feed() {
    local s="$1" i=0
    while [ "$i" -lt "${#s}" ]; do
      printf '%s' "${s:i:12}" >&3
      sleep 0.05
      i=$((i + 12))
    done
    printf '\n' >&3
  }
  await() {
    local pat="$1"
    for _ in $(seq 1 300); do
      if grep -qF -- "$pat" "$log" 2>/dev/null; then
        return 0
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    echo "run.sh: the shell never delivered '$pat'" >&2
    # The machine dies with the assertion, or the survivor poisons the
    # next run: its fifo, its log, and its disk are this run's.
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  }
  # A line that must land below line $1 — whole-file await() matches a
  # copy the ride already printed when beats run back to back (T-30).
  await_after() {
    local n="$1" pat="$2"
    for _ in $(seq 1 300); do
      if awk -v n="$n" 'NR > n' "$log" 2>/dev/null | grep -qF -- "$pat"; then
        return 0
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    echo "run.sh: the shell never delivered '$pat' after line $n" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  }
  # The run's hand (T8.3): one HMP command over the monitor socket —
  # connect, take the banner, send the line, close. The sendkey is how
  # the merged input stream's device half gets its event; the serial
  # feed above is how the byte half does.
  hmp() {
    python3 - "$mon" "$1" <<'PYEOF'
import socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(15.0)
s.connect(sys.argv[1])

def read_prompt():
    buf = b''
    while not buf.endswith(b'(qemu) '):
        chunk = s.recv(4096)
        if not chunk:
            sys.exit('run.sh: HMP monitor closed before the prompt')
        buf += chunk
    return buf

read_prompt()
s.sendall((sys.argv[2] + "\n").encode())
r = read_prompt()
if sys.argv[2].startswith('screendump'):
    s.close()
    sys.exit(0)
time.sleep(0.15)
s.close()
PYEOF
  # The screendump's file lands a beat behind the monitor's answer on a
  # loaded host — the readers' own size checks stay the assertion, the
  # wait here only keeps the race from biting (the trio beat's ENOENT,
  # 2026-11-18).
  case "$1" in
    screendump*)
      local f="${1#screendump }"
      local n=0
      # The file's byte size: BSD stat spells it `-f %z` (the macOS
      # host), GNU stat `-c %s` (the Linux builder VM).
      file_size() {
        stat -f %z "$1" 2>/dev/null || stat -c %s "$1" 2>/dev/null || echo 0
      }
      while [ "$n" -lt 40 ]; do
        if [ -f "$f" ] && [ "$(file_size "$f")" -eq 6220817 ]; then
          return 0
        fi
        sleep 0.25
        n=$((n + 1))
      done
      ;;
  esac
  }
  # The run's other hand (T8.11): one QMP command over the second
  # socket — the capabilities handshake, the command, the answer read,
  # the socket closed. The pointer's events ride it: the monitor's
  # mouse_move queues relative motion, which an absolute device — the
  # tablet — has no handler for and QEMU drops, so the absolute report
  # is input-send-event's, the one hand that names a position.
  qmp() {
    python3 - "$qmp" "$1" <<'PYEOF'
import json, socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
f = s.makefile('rw')
f.readline()
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n")
f.flush()
f.readline()
f.write(sys.argv[2] + "\n")
f.flush()
answer = json.loads(f.readline())
if "error" in answer:
    sys.exit(f"run.sh: QMP refused {sys.argv[2]}: {answer['error']}")
s.close()
PYEOF
  }
  abs() {
    qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"abs","data":{"axis":"x","value":'"$1"'}},{"type":"abs","data":{"axis":"y","value":'"$2"'}}]}}'
  }
  # The preemption proof (EmoOS T8.21): the spinner is a busy U-mode app
  # with no window, no message and no yield. Its slice is five 10 ms
  # ticks (50 ms); its 6e8-iteration loop runs ~6 s (page-aligned) to
  # ~40 s (page-straddled) under TCG, outlasting the shell's turn by
  # several slices on every placement.
  # The shell's `spin still` output must land on the wire while `spin
  # done` is not there, and `spin done` only after it — a cooperative
  # hart would hold the echo until the loop was out. Byte offsets pin
  # the order; `spin still` searches past the echoed `echo spin still`
  # command line (which contains the same words), while `spin done`
  # occurs in no command's echo. Prompt text (`emo-os> `) shares the
  # line with both words, so the match is a substring, not ^...$.
  spin_preempt() {
    feed 'exec spin.elf'
    feed 'echo spin still'
    local still_pos=''
    local echo_end
    echo_end=0
    local sp ep
    for _ in $(seq 1 300); do
      ep=$(LC_ALL=C grep -aboF -- 'echo spin still' "$log" 2>/dev/null | head -1 | cut -d: -f1 || true)
      if [ -n "$ep" ]; then
        echo_end=$((ep + 14))
      fi
      sp=$(LC_ALL=C grep -aboF -- 'spin still' "$log" 2>/dev/null | cut -d: -f1 | awk -v e="$echo_end" '$1 >= e { print; exit }' || true)
      if [ -n "$sp" ]; then
        still_pos=$sp
        break
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    if [ -z "$still_pos" ]; then
      echo "run.sh: the shell never delivered 'spin still' after the command echo" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
    if LC_ALL=C grep -qF -- 'spin done' "$log" 2>/dev/null; then
      echo "run.sh: the spinner's done preceded the REPL's echo — the hart was never preempted" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
    local spin_done=0
    for _ in $(seq 1 1800); do
      if LC_ALL=C grep -qF -- 'spin done' "$log" 2>/dev/null; then
        spin_done=1
        break
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    if [ "$spin_done" -ne 1 ]; then
      echo "run.sh: the spinner never finished its loop" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
    local dp
    dp=$(LC_ALL=C grep -aboF -- 'spin done' "$log" | head -1 | cut -d: -f1)
    if [ -z "$dp" ] || [ "$dp" -le "$still_pos" ]; then
      echo "run.sh: spin done ($dp) did not land after spin still ($still_pos)" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }

  # The legacy leg (SBI set_timer transport): the plain boot runs the
  # kernel's tick proof (checksum and tick verdict), the fs format and
  # install train, its restart proof and the desktop shell without the
  # proof-chain GUI choreography. It proves SBI timer ticks, preemption
  # and the shell roundtrip, writes hello.txt so the volume carries the
  # 11 files the sstc proof boot expects to mount, and powers off
  # through the shell's exit verb.
  if [ "$mode" = legacy ]; then
    local tick_ok=0
    for _ in $(seq 1 600); do
      if grep -A1 '^4999999950000000' "$log" 2>/dev/null | grep -q '^true'; then
        tick_ok=1
        break
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    if [ "$tick_ok" -ne 1 ]; then
      echo "run.sh: legacy boot's tick proof never delivered its checksum and verdict" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
    await "$mount1"
    await 'fs restart ok'
    # The dash-carrying volume (emo-desktop M38's A38.2): the serial's
    # install train names dash.elf where the default build does not,
    # and the volume's two extra files (dash.elf and its acceptance
    # script) move the restarted mount's count from twelve to fourteen.
    if grep -qE "^\"?installed dash\.elf [0-9]+\"?$" "$log"; then
      mount2='fs gen 2 files 14'
    fi
    await "$mount2"
    await 'user: staged'
    await 'emo-os>'
    feed 'help'
    await 'commands: help echo ls cat write rm counter exec passwd lock poweroff'
    local p0
    p0=$(grep -oF 'emo-os>' "$log" | wc -l | tr -d ' ')
    feed 'write hello.txt legacy sbi leg'
    local wrote_ok=0
    for _ in $(seq 1 300); do
      if [ "$(grep -oF 'emo-os>' "$log" | wc -l | tr -d ' ')" -gt "$p0" ]; then
        wrote_ok=1
        break
      fi
      sleep 0.1
    done
    if [ "$wrote_ok" -ne 1 ]; then
      echo "run.sh: the legacy shell never answered its write" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
    local lls
    lls=$(wc -l < "$log" | tr -d ' ')
    feed 'ls'
    await_after "$lls" 'hello.txt'
    await_after "$lls" 'boot.txt'
    spin_preempt
    feed 'poweroff'

    local exited=0
    for _ in $(seq 1 300); do
      if ! kill -0 "$qemu_pid" 2>/dev/null; then
        exited=1
        break
      fi
      sleep 0.1
    done
    if kill -0 "$qemu_pid" 2>/dev/null; then
      kill "$qemu_pid" 2>/dev/null || true
    fi
    wait "$qemu_pid" 2>/dev/null || true
    exec 3>&-
    cat "$log"

    if [ "$exited" -ne 1 ]; then
      echo "run.sh: QEMU did not exit on its own on the legacy leg" >&2
      exit 1
    fi
    if ! grep -qE '^dma 0x[0-9a-f]+0000 ok$' "$log"; then
      echo "run.sh: legacy leg's DMA block was not block-aligned" >&2
      exit 1
    fi
    local formatted
    formatted=$(grep -c 'fs formatted' "$log" || true)
    if [ "$formatted" -ne "$formats" ]; then
      echo "run.sh: expected 'fs formatted' $formats time(s) on legacy, saw $formatted" >&2
      exit 1
    fi
    local ecalls
    ecalls=$(grep -c 'supervisor_ecall' "$log.trace" || true)
    if [ "$ecalls" -le 1 ]; then
      echo "run.sh: expected the SBI set_timer rearms on legacy, saw $ecalls ecalls" >&2
      exit 1
    fi
    return 0
  fi

  # The first frame (emo-desktop A7.2, A8.3): the screen pass's loop
  # mounted the counter — the fb core laid its tree into the carve and
  # the carve presented it, its own digest of its words on the wire
  # (`frame <n>`) before the present. The monitor's screendump takes the
  # display's PPM, and the same fold over its pixels — `d = (d * 31 +
  # word) mod 2^32`, the word the pixel's XRGB, row-major — has to
  # answer the same number, which is the corpus's first number read
  # above (the hosted twin's `expected.txt`, A7.3): the carve the core
  # painted, the display the device scanned out, the canvas on the host
  # — three readings, one number, one file. The dump is taken here, with
  # the loop parked on the merged stream for its first key: nothing
  # presents until a byte arrives, so the display holds the first frame
  # alone.
  await 'present ok'
  hmp 'screendump .frame.ppm'
  digest_is() {
    local ppm="$1" want="$2" what="$3"
    if ! PPM="$ppm" WANT="$want" WHAT="$what" python3 - <<'PYEOF'
import os
import sys

data = open(os.environ['PPM'], 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit(f"run.sh: the {os.environ['WHAT']}'s screendump is not the mode's P6 1920x1080")
px = data[17:]
d = 0
for i in range(0, len(px), 3):
    d = (d * 31 + ((px[i] << 16) | (px[i + 1] << 8) | px[i + 2])) & 0xFFFFFFFF
want = int(os.environ['WANT'])
if d != want:
    sys.exit(f"run.sh: the display's {os.environ['WHAT']} digests to {d}; the corpus's is {want}")
PYEOF
    then
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }
  digest_is .frame.ppm "$frame_digest" 'first frame'
  # The Elm loop's session (emo-desktop A8.3): the counter's three keys
  # through the serial line — each a byte on the merged stream the
  # pass's `Keys` maps onto a tag (`byte <n>` on the wire), through
  # `update` into the next model, through `view` into the next tree,
  # painted and presented from scratch, the frame before it reclaimed
  # through the pool — add, add, sub, one `present ok` each, counted
  # because the lines repeat; then the display at the session's end
  # folds to the corpus's last number, the counter at one, and the quit
  # key ends the loop, whose exit the pattern words and the parent's
  # wait follow.
  await_count() {
    local pat="$1" n="$2"
    for _ in $(seq 1 300); do
      if [ "$(grep -caF -- "$pat" "$log" 2>/dev/null || true)" -ge "$n" ]; then
        return 0
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    echo "run.sh: the shell never delivered '$pat' $n times" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  }
  printf 'a' >&3
  await_count 'present ok' 2
  printf 'a' >&3
  await_count 'present ok' 3
  printf 'b' >&3
  await_count 'present ok' 4
  hmp 'screendump .counter.ppm'
  digest_is .counter.ppm "$frame_last" "session's last frame"
  printf 'q' >&3
  await 'byte 113'
  # The input merge's beat (T8.3): the pass parks on the merged stream
  # (`keys?` on the wire), the monitor's hand answers it — one sendkey,
  # the device's key event — and the serial's byte rides the same
  # stream after it: one stream, two sources, the bytes first.
  await 'keys?'
  hmp 'sendkey q'
  await 'key 1 16 1'
  printf 'K' >&3
  await 'byte 75'
  # The pointer's beat (T8.11, emo-desktop A8.2): the monitor's hand
  # moves the tablet to the display's center — input-send-event's
  # absolute coordinates on the device's 0..32767 axes — and two things
  # happen from the one report: the pointer driver's events ride the merged stream after
  # the keyboard's (the pass prints the X and the Y as `move <axis>
  # <value>`), and the driver's notice reaches the compositor, whose
  # cursor plane scales the position to the mode, composites the
  # desktop's sprite into the carve, presents the rectangle, and says
  # so once (`pointer 512 384`, the hotspot's place). The two lines'
  # order is the scheduler's, so each is awaited on its own; the
  # sprite's pixels are the second screendump's below.
  qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"abs","data":{"axis":"x","value":16384}},{"type":"abs","data":{"axis":"y","value":16384}}]}}'
  await 'move 1 16384'
  await 'pointer 960 540'
  # The golden's eyes (T8.8, T8.13): the compositor's compositions
  # carried the window's frame into the carve and flushed — the monitor's
  # screendump takes the display's PPM and every pixel is read back
  # against the model of the composition: since the stack's walk
  # (T8.13) every composition clears the carve to the desktop's
  # background before it blits the stack, so the counter's last frame
  # and the screen carve's proof pattern are gone from the display the
  # moment the window pass first presents, and the moved copy's
  # composition leaves the window's frame at (16,32) alone — its first
  # copy at (0,0) is background again (the paint carries its row in the
  # blue lane, 0x57494E00 + row) — with the pointer's sprite over it all
  # at the center the beat put it at, hidden around the walk and shown
  # again. The roles' substance (emo-desktop A9.3) rides the same walk:
  # the popup hangs from the window at its (48,32) offset — (64,64) on
  # the display after the parent's move, the parent-relative binding
  # the model's arithmetic — the subsurface at (416,64), the panel the
  # bottom strip the walk paints last over everything. A wrong pixel
  # anywhere is the loud end — and a dead check kills the machine
  # first, the survivor poisons the next run.
  await 'comp 16 32'
  # The hold (emo-desktop M39's ride, the vanish's own): the closes'
  # vanish composes each disappearance, and a screendump racing them
  # reads the state after — the probe parks on its read before the
  # closes, the byte below the go, so the screendump takes the state
  # while every surface stands.
  await 'hold open'
  hmp 'screendump .screen.ppm'
  if ! POINTER_SPRITE="$pointer_sprite" python3 - <<'PYEOF'
import sys
import math

data = open('.screen.ppm', 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit("run.sh: the screendump is not the mode's P6 1920x1080")
px = data[17:]

# The pointer sprite (T8.11, emo-desktop A8.2): the drawing's rows read
# off pointer.emo — the quoted strings of `.`, `#` and `o` — composited
# over everything at the hotspot the beat put it at, (960, 540): ink
# black, paper white, a clear cell the pixel beneath. The compositor hid
# it around the walk and showed it again, so it lies over the background
# untouched by the blit.
import os
import re

rows = re.findall(r'^\s*"([.#o1-9ab]+)",?\s*$', open(os.environ['POINTER_SPRITE']).read(), re.M)
if len(rows) != 17 or any(len(r) != 12 for r in rows):
    sys.exit(f"run.sh: {os.environ['POINTER_SPRITE']} does not draw the 12x17 sprite")

def sprite(x, y):
    # the sprite's word at the pixel, 0 for clear: `#` and `o` whole,
    # the digits and letters the outline's ink at its coverage (the
    # pointer's own decode) — the model blends it over what the pixel
    # would show without it
    r, c = y - 540, x - 960
    if 0 <= r < 17 and 0 <= c < 12:
        cell = rows[r][c]
        if cell == '#':
            return (0, 0, 0), 255
        if cell == 'o':
            return (255, 255, 255), 255
        if cell != '.':
            n = int(cell, 16) if cell.isdigit() else ord(cell) - 87
            return (0, 0, 0), n * 17
    return None, 0

def with_sprite(x, y, base):
    sp = sprite(x, y)
    if sp is None or sp[0] is None:
        return base
    (sr, sg, sb), a = sp
    if a <= 0:
        return base
    return tuple((sr * a + base[i] * (255 - a) + 127) // 255 for i in range(3))

# The toplevel's corners and shadow (T9.2, emo-desktop A14.1): the
# coverage arithmetic the walk carries, in the model's own copy — the
# signed distance to a rounded rectangle's edge, the fill's and the
# shadow's coverage of a pixel, the shadow's ink 0x80000000 at 16
# pixels' softness under every toplevel, the corners masked at 10.
RAD, SOFT = 10, 16
PAD = SOFT // 2 + 1

def isqrt(n):
    return math.isqrt(n)

def shape_sd(px, py, x, y, w, h, rad):
    cx, cy, rr = px * 256 + 128, py * 256 + 128, rad * 256
    sx = max(x * 256 + rr - cx, cx - ((x + w) * 256 - rr))
    sy = max(y * 256 + rr - cy, cy - ((y + h) * 256 - rr))
    if sx > 0 and sy > 0:
        outside = isqrt(sx * sx + sy * sy)
    elif sx > 0:
        outside = sx
    else:
        outside = max(sy, 0)
    inside = min(max(sx, sy), 0)
    return outside + inside - rr

def fill_cover(sd):
    return (min(max(128 - sd, 0), 256) * 255 + 128) // 256

def shadow_cover(sd, soft):
    s = max(soft, 1)
    span = s * 256
    c = s * 128 - sd
    if c <= 0:
        return 0
    if c >= span:
        return 255
    t = (c * 4096) // span
    return (255 * t * t * (12288 - 2 * t) + 34359738368) // 68719476736

def shadowed(base, c):
    # the shadow's ink over `base` at its coverage: the channels are 0,
    # so each channel sinks by the alpha the coverage carries
    if c <= 0:
        return base
    a = (0x80 * c + 127) // 255
    return tuple((d * (255 - a) + 127) // 255 for d in base)

def shadow_at(x, y, wx, wy, w, h, base):
    return shadowed(base, shadow_cover(shape_sd(x, y, wx, wy, w, h, RAD), SOFT))

def base_want(x, y):
    if 0 <= x < 1920 and 1048 <= y < 1080:
        return (78, 76, y - 1048)
    base = (48, 48, 56)
    if 16 <= x < 528 and 32 <= y < 160:
        # the window's own pixel at its coverage of this one — whole
        # the window's word, partial the word over what the shadow
        # left, clear the shadow alone
        c = fill_cover(shape_sd(x, y, 16, 32, 512, 128, RAD))
        if c >= 255:
            base = (73, 78, y - 32)
        else:
            sb = shadow_at(x, y, 16, 32, 512, 128, (48, 48, 56))
            if c == 0:
                base = sb
            else:
                base = tuple(((73, 78, y - 32)[i] * c + sb[i] * (255 - c) + 127) // 255 for i in range(3))
    elif 16 - PAD <= x < 528 + PAD and 32 - PAD <= y < 160 + PAD:
        base = shadow_at(x, y, 16, 32, 512, 128, (48, 48, 56))
    if 416 <= x < 480 and 64 <= y < 128:
        base = (85, 66, y - 64)
    # The popup's own ring and mask (emo-desktop M30, A30.2): the
    # shape's words the popup declares — the ring's ramp beneath its
    # rect's arcs and past its edges, the word at the mask's coverage
    # over that
    if 48 <= x < 208 and 48 <= y < 144:
        rc = shadow_cover(shape_sd(x, y, 64, 64, 128, 64, 6), 6)
        if rc > 0:
            base = shadowed(base, rc)
        if 64 <= x < 192 and 64 <= y < 128:
            c = fill_cover(shape_sd(x, y, 64, 64, 128, 64, 6))
            if c >= 255:
                base = (79, 80, y - 64)
            elif c > 0:
                base = tuple(((79, 80, y - 64)[i] * c + base[i] * (255 - c) + 127) // 255 for i in range(3))
    return base

def want(x, y):
    return with_sprite(x, y, base_want(x, y))

for y in range(1080):
    row = px[y * 5760:(y + 1) * 5760]
    for x in range(1920):
        got = (row[x * 3], row[x * 3 + 1], row[x * 3 + 2])
        if got != want(x, y):
            sys.exit(f'run.sh: the pixel at ({x},{y}) is {got}, the model says {want(x, y)}')
PYEOF
  then
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  fi
  # The hold's go (emo-desktop M39's ride): the key event the probe's
  # read waits on — a device event rides the merged stream to the
  # focused window's owner (the parent's era-gate read parks the byte
  # lane through this era, so a serial byte would never reach the
  # probe) — the closes proceed, the vanishes the machine's own.
  hmp 'sendkey f5'
  await 'win 0'
  # The window era's display beat is done; the desk pass parks before its
  # first frame (the counter's shape), so every era below waits for this
  # run's byte at its own gate.
  printf 'c' >&3
  # The client's kill and rebirth (emo-desktop A9.2): a client pass of
  # its own opens a toplevel surface at (96,320), presents it — the
  # composition `comp 96 320` carries the client's frame alone, the
  # T8.5 window's entry pruned — and dies without closing: a store its
  # table maps nothing, the fault the death-side reclaim waits for, the
  # run back to the allocator, the row emptied, the surface off the
  # stack (`comp reclaim` names the dead owner). The hand opens the
  # rebirth: a fresh pass, a fresh grant (3), a different place
  # (512,320) and a different pattern — the comp carries the reborn
  # frame alone, which is the reclaim's arithmetic proof: a stuck
  # surface would double the carried sum. The screendump is the visual
  # one: the reborn window's rows where it stands, the dead client's
  # old rect background — the walk cleared the carve and the surface is
  # off the stack — the pointer parked at (16,16) out of both rects.
  await 'comp 96 320 168531364'
  await 'client up 5'
  await 'user fault 29 cause 15'
  await 'addr 0x20000000'
  printf 'c' >&3
  await 'comp reclaim 29'
  await 'client up 6'
  await 'comp 512 320 129906084'
  # The reborn client's hold (emo-desktop M39's ride, the vanish's
  # own): the close's vanish composes the disappearance, and the
  # display beat's screendump races it — the client parks before its
  # clean close, the key below the go. The probe's hold said the
  # first; this is the second.
  await_count 'hold open' 2
  abs 274 486
  sleep 1
  hmp 'screendump .client.ppm'
  if ! POINTER_SPRITE="$pointer_sprite" python3 - <<'PYEOF2'
import os
import math
import re
import sys

e = os.environ
data = open('.client.ppm', 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit("run.sh: the client screendump is not the mode's P6 1920x1080")
px = data[17:]

rows = re.findall(r'^\s*"([.#o1-9ab]+)",?\s*$', open(e['POINTER_SPRITE']).read(), re.M)
if len(rows) != 17 or any(len(r) != 12 for r in rows):
    sys.exit(f"run.sh: {e['POINTER_SPRITE']} does not draw the 12x17 sprite")

def sprite(x, y):
    r, c = y - 16, x - 16
    if 0 <= r < 17 and 0 <= c < 12:
        cell = rows[r][c]
        if cell == '#':
            return (0, 0, 0), 255
        if cell == 'o':
            return (255, 255, 255), 255
        if cell != '.':
            n = int(cell, 16) if cell.isdigit() else ord(cell) - 87
            return (0, 0, 0), n * 17
    return None, 0

def with_sprite(x, y, base):
    sp = sprite(x, y)
    if sp is None or sp[0] is None:
        return base
    (sr, sg, sb), a = sp
    if a <= 0:
        return base
    return tuple((sr * a + base[i] * (255 - a) + 127) // 255 for i in range(3))

# The toplevel's corners and shadow (T9.2): the same arithmetic the
# window era's model carries — the reborn client's window masked and
# shadowed, the dead client's old rect the bare slate.
RAD, SOFT = 10, 16
PAD = SOFT // 2 + 1

def isqrt(n):
    return math.isqrt(n)

def shape_sd(px, py, x, y, w, h, rad):
    cx, cy, rr = px * 256 + 128, py * 256 + 128, rad * 256
    sx = max(x * 256 + rr - cx, cx - ((x + w) * 256 - rr))
    sy = max(y * 256 + rr - cy, cy - ((y + h) * 256 - rr))
    if sx > 0 and sy > 0:
        outside = isqrt(sx * sx + sy * sy)
    elif sx > 0:
        outside = sx
    else:
        outside = max(sy, 0)
    inside = min(max(sx, sy), 0)
    return outside + inside - rr

def fill_cover(sd):
    return (min(max(128 - sd, 0), 256) * 255 + 128) // 256

def shadow_cover(sd, soft):
    s = max(soft, 1)
    span = s * 256
    c = s * 128 - sd
    if c <= 0:
        return 0
    if c >= span:
        return 255
    t = (c * 4096) // span
    return (255 * t * t * (12288 - 2 * t) + 34359738368) // 68719476736

def shadowed(base, c):
    if c <= 0:
        return base
    a = (0x80 * c + 127) // 255
    return tuple((d * (255 - a) + 127) // 255 for d in base)

def shadow_at(x, y, wx, wy, w, h, base):
    return shadowed(base, shadow_cover(shape_sd(x, y, wx, wy, w, h, RAD), SOFT))

def base_want(x, y):
    if 512 <= x < 896 and 320 <= y < 448:
        c = fill_cover(shape_sd(x, y, 512, 320, 384, 128, RAD))
        if c >= 255:
            return (69, 66, y - 320)
        base = shadow_at(x, y, 512, 320, 384, 128, (48, 48, 56))
        if c == 0:
            return base
        return tuple(((69, 66, y - 320)[i] * c + base[i] * (255 - c) + 127) // 255 for i in range(3))
    if 512 - PAD <= x < 896 + PAD and 320 - PAD <= y < 448 + PAD:
        return shadow_at(x, y, 512, 320, 384, 128, (48, 48, 56))
    return (48, 48, 56)

def want(x, y):
    return with_sprite(x, y, base_want(x, y))

for y in range(1080):
    row = px[y * 5760:(y + 1) * 5760]
    for x in range(1920):
        got = (row[x * 3], row[x * 3 + 1], row[x * 3 + 2])
        if got != want(x, y):
            sys.exit(f'run.sh: the pixel at ({x},{y}) is {got}, the model says {want(x, y)}')
PYEOF2
  then
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  fi
  # The client's hold's go (emo-desktop M39's ride): the key event the
  # client's read waits on — the close proceeds, the vanish the
  # machine's own.
  hmp 'sendkey f5'
  printf 'c' >&3
  await 'client back'
  printf 'z' >&3
  abs 16384 16384
  sleep 1
  # The window shell (emo-desktop A9.1, T8.13): the desk pass puts two
  # toplevel windows up — alpha at (64,128), beta at (576,384), each
  # 384x128, their grants 2 and 3, the pointer's range the device's own
  # answer through verb 18 (`desk range 32767 32767`) — and the display
  # is read three ways at every parked beat: the pixels outside the two
  # windows are the background with the sprite where the hand left it,
  # and each window's rectangle folds to the digest the hosted twin's
  # file names for that frame (the same fold the carve's frames use,
  # over the rectangle alone), or does not when another window covers
  # it — the stack's order on the display. The beats: both windows up
  # (the first two lines of the file); a press on alpha's body focusing
  # it (`desk focus 2`), a key routed to alpha (`desk key 2 1`); a press
  # on beta's bar focusing beta and beginning a drag (`desk focus 3`),
  # the pointer walked to where beta lands over alpha, the release
  # presenting it there (`desk drag 3 96 160`) — beta on top, alpha's
  # rectangle no longer its own frame; the drag back (`desk drag 3 576
  # 384`); a key routed to beta (`desk key 3 1`); the quit byte ending
  # the shell, its windows closed, the parent's wait answered (`desk
  # 0`). The hand is QMP's input-send-event: absolute reports on the
  # tablet's axes (a display position P is P*32 on x and the first value
  # at or past P*128/3 on y, the mode over the range) and the left
  # button's press and release; before each screendump the pointer is
  # parked at (16,700), off both windows, so no window's fold carries the
  # sprite — the plane says its one line at the first placement only, so
  # the park waits a beat and the model's sprite is the check.
  desk_is() {
    local ppm="$1" ax="$2" ay="$3" bx="$4" by="$5" want_a="$6" not_a="$7" want_b="$8" cx="$9" cy="${10}" want_d="${11}" what="${12}" here_a="${13:-1}" here_b="${14:-1}"
    if ! PPM="$ppm" AX="$ax" AY="$ay" BX="$bx" BY="$by" WANT_A="$want_a" NOT_A="$not_a" WANT_B="$want_b" CX="$cx" CY="$cy" WANT_D="$want_d" WHAT="$what" HERE_A="$here_a" HERE_B="$here_b" POINTER_SPRITE="$pointer_sprite" python3 - <<'PYEOF'
import os
import math
import re
import sys

e = os.environ
data = open(e['PPM'], 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit(f"run.sh: the {e['WHAT']}'s screendump is not the mode's P6 1920x1080")
px = data[17:]
ax, ay, bx, by = int(e['AX']), int(e['AY']), int(e['BX']), int(e['BY'])
cx, cy = int(e['CX']), int(e['CY'])
W, H = 384, 128
# The desks (emo-desktop M27, A27.3): a window whose desk is not the
# shown one paints nothing — no frame and no shadow ring — its
# rectangle the bare ground the walk cleared. HERE_A/HERE_B say which
# windows this beat's desk carries; an absent window's rectangle is
# checked against the flat background like any other ground pixel.
a_here = int(e['HERE_A'])
b_here = int(e['HERE_B'])
# The dock (emo-desktop A10.2): the shell's strip at the bottom edge,
# the walk's topmost — no window over it, the sprite parked out of it.
DX, DY, DW, DH = 0, 1040, 1920, 40

rows = re.findall(r'^\s*"([.#o1-9ab]+)",?\s*$', open(e['POINTER_SPRITE']).read(), re.M)
if len(rows) != 17 or any(len(r) != 12 for r in rows):
    sys.exit(f"run.sh: {e['POINTER_SPRITE']} does not draw the 12x17 sprite")

def sprite(x, y):
    r, c = y - cy, x - cx
    if 0 <= r < 17 and 0 <= c < 12:
        cell = rows[r][c]
        if cell == '#':
            return (0, 0, 0), 255
        if cell == 'o':
            return (255, 255, 255), 255
        if cell != '.':
            n = int(cell, 16) if cell.isdigit() else ord(cell) - 87
            return (0, 0, 0), n * 17
    return None, 0

def with_sprite(x, y, base):
    sp = sprite(x, y)
    if sp is None or sp[0] is None:
        return base
    (sr, sg, sb), a = sp
    if a <= 0:
        return base
    return tuple((sr * a + base[i] * (255 - a) + 127) // 255 for i in range(3))

def inside(x, y, wx, wy):
    return wx <= x < wx + W and wy <= y < wy + H

# The toplevels' corners and shadow (T9.2): the coverage arithmetic the
# walk carries — the windows masked at 10, the shadow's ink 0x80000000
# at 16 pixels' softness laid beneath each, the later window's shadow
# over the earlier's. The rectangles themselves are the windows' own
# canvases (the corpus's digests, corner squares aside), so the walk
# reads the ring around them and the folds skip the corners the mask
# leaves to what is beneath.
RAD, SOFT = 10, 16
PAD = SOFT // 2 + 1

def isqrt(n):
    return math.isqrt(n)

def shape_sd(px, py, x, y, w, h, rad):
    cx, cy, rr = px * 256 + 128, py * 256 + 128, rad * 256
    sx = max(x * 256 + rr - cx, cx - ((x + w) * 256 - rr))
    sy = max(y * 256 + rr - cy, cy - ((y + h) * 256 - rr))
    if sx > 0 and sy > 0:
        outside = isqrt(sx * sx + sy * sy)
    elif sx > 0:
        outside = sx
    else:
        outside = max(sy, 0)
    inside = min(max(sx, sy), 0)
    return outside + inside - rr

def shadow_cover(sd, soft):
    s = max(soft, 1)
    span = s * 256
    c = s * 128 - sd
    if c <= 0:
        return 0
    if c >= span:
        return 255
    t = (c * 4096) // span
    return (255 * t * t * (12288 - 2 * t) + 34359738368) // 68719476736

def shadowed(base, c):
    if c <= 0:
        return base
    a = (0x80 * c + 127) // 255
    return tuple((d * (255 - a) + 127) // 255 for d in base)

def shadow_at(x, y, wx, wy, base):
    return shadowed(base, shadow_cover(shape_sd(x, y, wx, wy, W, H, RAD), SOFT))

for y in range(1080):
    row = px[y * 5760:(y + 1) * 5760]
    for x in range(1920):
        if a_here and inside(x, y, ax, ay):
            continue
        if b_here and inside(x, y, bx, by):
            continue
        if DX <= x < DX + DW and DY <= y < DY + DH:
            continue
        got = (row[x * 3], row[x * 3 + 1], row[x * 3 + 2])
        want = (48, 48, 56)
        if a_here and ax - PAD <= x < ax + W + PAD and ay - PAD <= y < ay + H + PAD:
            want = shadow_at(x, y, ax, ay, want)
        if b_here and bx - PAD <= x < bx + W + PAD and by - PAD <= y < by + H + PAD:
            want = shadow_at(x, y, bx, by, want)
        want = with_sprite(x, y, want)
        if got != want:
            sys.exit(f"run.sh: at the {e['WHAT']} the pixel at ({x},{y}) is {got}, the model says {want}")

def fold(wx, wy, fw, fh):
    # the round fold (T9.2): the four corner squares of the walk's own
    # radius set aside — the corners the mask leaves to what is beneath
    d = 0
    for ly in range(fh):
        o = ((wy + ly) * 1920 + wx) * 3
        for x in range(fw):
            if (x < RAD or x >= fw - RAD) and (ly < RAD or ly >= fh - RAD):
                o += 3
                continue
            d = (d * 31 + ((px[o] << 16) | (px[o + 1] << 8) | px[o + 2])) & 0xFFFFFFFF
            o += 3
    return d

def fold_strip():
    # the dock is a panel — the walk masks toplevels only — so the
    # strip's fold is the plain one, the corpus's own digest
    d = 0
    for y in range(DY, DY + DH):
        o = (y * 1920 + DX) * 3
        for x in range(DW):
            d = (d * 31 + ((px[o] << 16) | (px[o + 1] << 8) | px[o + 2])) & 0xFFFFFFFF
            o += 3
    return d

fa = fold(ax, ay, W, H)
fb = fold(bx, by, W, H)
fd = fold_strip()
if e['WANT_A'] and fa != int(e['WANT_A']):
    sys.exit(f"run.sh: at the {e['WHAT']} alpha's rectangle digests to {fa}; the corpus's is {e['WANT_A']}")
if e['NOT_A'] and fa == int(e['NOT_A']):
    sys.exit(f"run.sh: at the {e['WHAT']} alpha's rectangle still digests to its own frame {fa}; beta should cover it")
if e['WANT_B'] and fb != int(e['WANT_B']):
    sys.exit(f"run.sh: at the {e['WHAT']} beta's rectangle digests to {fb}; the corpus's is {e['WANT_B']}")
if fd != int(e['WANT_D']):
    sys.exit(f"run.sh: at the {e['WHAT']} the dock's strip digests to {fd}; the corpus's is {e['WANT_D']}")
PYEOF
    then
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }
  # The desktop era's eye (emo-desktop A12.1, A13): the display at a
  # parked beat of the launcher's desktop — the wallpaper whole (the
  # gradient's rows and the three ribbons' spans, the exact integers
  # the typed paint stores), the header bar's paper, wordmark and
  # running count, the view's icons with their names inked from the
  # type's own tables, the sprite where the beat parked it —
  # everything but the apps' own rectangles (each folded to the corpus
  # digest its window presents, up to three of them; an empty want is
  # no window's) and the dock's strip (folded to the corpus's
  # residency digest, the dots the tiles wear). A wrong pixel anywhere
  # is the loud end.
  apps_is() {
    local ppm="$1" ax="$2" ay="$3" wa="$4" bx="$5" by="$6" wb="$7" cx="$8" cy="$9" wc="${10}" sx="${11}" sy="${12}" wd="${13}" what="${14}" icons="${15}" running="${16}" cal="${17}"
    if ! PPM="$ppm" AX="$ax" AY="$ay" WA="$wa" BX="$bx" BY="$by" WB="$wb" CX="$cx" CY="$cy" WC="$wc" SX="$sx" SY="$sy" WD="$wd" WHAT="$what" ICONS="$icons" RUNNING="$running" CAL="$cal" POINTER_SPRITE="$pointer_sprite" GLYPHS_DIR="$glyphs_dir" WW="${WW:-384}" WH="${WH:-128}" python3 - <<'PYEOF'
import os
import math
import re
import sys

e = os.environ
data = open(e['PPM'], 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit(f"run.sh: the {e['WHAT']}'s screendump is not the mode's P6 1920x1080")
px = data[17:]
# the first window's own size (WW/WH, the 384x128 default the three
# apps' windows carry): the terminal's grid is its own, the model's
# geometry the caller's to name
W = int(e.get('WW', '384'))
H = int(e.get('WH', '128'))
# The dock (emo-desktop A10.2): the launcher's strip at the bottom
# edge, the walk's topmost — no window over it, the sprite parked out
# of it. Folded below, skipped in the walk.
DX, DY, DW, DH = 0, 1040, 1920, 40

rows = re.findall(r'^\s*"([.#o1-9ab]+)",?\s*$', open(e['POINTER_SPRITE']).read(), re.M)
if len(rows) != 17 or any(len(r) != 12 for r in rows):
    sys.exit(f"run.sh: {e['POINTER_SPRITE']} does not draw the 12x17 sprite")

# The type (emo-desktop A17): the runtime strikes — the reference
# rasterizer's own integers, the algorithm whose bytes the metal's
# carve walks and the type golden pin — struck here at the interface
# size, the names, the wordmark and the count inked from the same
# coverage the metal walks.
sys.path.insert(0, e['GLYPHS_DIR'])
import reference

_face = reference.faces()['face_inter.emo']
_ap = reference.ceil_scale(_face.ascent_fu, 16, _face.units_per_em)
_dp = reference.ceil_scale(_face.descent_fu, 16, _face.units_per_em)
LINE = _ap + _dp
STRIKE = {}
for gid in range(96):
    if gid == 0:
        pts, adv = _face.glyph_points(0)
    else:
        pts, adv = _face.glyph_points(_face.cmap_lookup(0x20 + gid - 1))
    a, l, t, w, h, words = reference.rasterize(pts, adv, 16, _face.units_per_em, _ap)
    STRIKE[gid] = (a, l, t, w, h, words)

def glyph_index(b):
    i = b - 31
    return i if 1 <= i <= 95 else 0

def glyph_meta(gi):
    a, l, t, w, h, words = STRIKE[gi]
    return {'advance': a, 'left': l, 'top': t, 'w': w, 'h': h,
            'words': words}

def advance(label):
    return sum(glyph_meta(glyph_index(ord(ch)))['advance'] for ch in label)

# The wallpaper (emo-desktop A13): the gradient between the package's
# two anchors and the three ribbons' spans, the blend the surface's
# own `over` does, channel by channel.
TR, TG, TB = 0x10, 0x1C, 0x3C
BR, BG, BB = 0x40, 0x30, 0x6A
DEN = 1079
RIBBONS = [(0, (5 * 1080) // 8, 3, 4, -((25 * 1920) // 128), (115 * 1920) // 256, 0x2830B8C8),
           ((5 * 1080) // 24, (15 * 1080) // 16, 1, 2, (15 * 1920) // 256, (25 * 1920) // 64, 0x20E86890),
           ((85 * 1080) // 192, 1080, -1, 4, (225 * 1920) // 256, (135 * 1920) // 256, 0x188868E8)]

def mix(s, d, a):
    return (s * a + d * (255 - a) + 127) // 255

def tdiv(a, b):
    # the metal's division truncates toward zero (the ribbon slopes run
    # negative), python's floors — the model divides the metal's way
    q = abs(a) // abs(b)
    return -q if (a < 0) != (b < 0) else q

def over(src, dst):
    a = (src >> 24) & 0xFF
    if a >= 255:
        return src & 0xFFFFFF
    if a <= 0:
        return dst & 0xFFFFFF
    r = mix((src >> 16) & 0xFF, (dst >> 16) & 0xFF, a)
    g = mix((src >> 8) & 0xFF, (dst >> 8) & 0xFF, a)
    b = mix(src & 0xFF, dst & 0xFF, a)
    return (r << 16) | (g << 8) | b

def wall(x, y):
    r = (TR * (DEN - y) + BR * y) // DEN
    g = (TG * (DEN - y) + BG * y) // DEN
    b = (TB * (DEN - y) + BB * y) // DEN
    p = (r << 16) | (g << 8) | b
    for y0, y1, m, d, c, w, ink in RIBBONS:
        if y0 <= y < y1:
            x0 = c + tdiv(m * y, d)
            w0 = w
            if x0 < 0:
                w0 += x0
                x0 = 0
            if x0 + w0 > 1920:
                w0 = 1920 - x0
            if x0 <= x < x0 + w0:
                p = over(ink, p)
    return ((p >> 16) & 255, (p >> 8) & 255, p & 255)

# The icons (emo-desktop A13, drawn A14.4): the cells from the display's
# top-right corner down, the columns leftward — the shapes and the names
# the paint lays, stamped over the wallpaper. The shapes are the
# package's own rounded rectangles, the model carrying the same
# coverage arithmetic the walk does (T9.2).
def icon_cell(i):
    rws = (1080 - 32 - 48) // 76
    col, row = i // rws, i % rws
    return 1920 - 8 - (col + 1) * 96, 32 + row * 76

overlay = {}

RAD, SOFT = 10, 16
PAD = SOFT // 2 + 1

def isqrt(n):
    return math.isqrt(n)

def shape_sd(px, py, x, y, w, h, rad):
    cx, cy, rr = px * 256 + 128, py * 256 + 128, rad * 256
    sx = max(x * 256 + rr - cx, cx - ((x + w) * 256 - rr))
    sy = max(y * 256 + rr - cy, cy - ((y + h) * 256 - rr))
    if sx > 0 and sy > 0:
        outside = isqrt(sx * sx + sy * sy)
    elif sx > 0:
        outside = sx
    else:
        outside = max(sy, 0)
    inside = min(max(sx, sy), 0)
    return outside + inside - rr

def fill_cover(sd):
    return (min(max(128 - sd, 0), 256) * 255 + 128) // 256

def shadow_cover(sd, soft):
    s = max(soft, 1)
    span = s * 256
    c = s * 128 - sd
    if c <= 0:
        return 0
    if c >= span:
        return 255
    t = (c * 4096) // span
    return (255 * t * t * (12288 - 2 * t) + 34359738368) // 68719476736

def shadowed(base, c):
    # the metal's own pair (comp_cover's scale, comp_mix's blend)
    if c <= 0:
        return base
    t = 0x80 * c + 128
    a = (t + (t >> 8)) >> 8
    out = []
    for d in base:
        m = d * (255 - a) + 128
        out.append((m + (m >> 8)) >> 8)
    return tuple(out)

def radius_clamp(rad, w0, h0):
    r = max(rad, 0)
    if r * 2 > w0:
        r = w0 // 2
    if r * 2 > h0:
        r = h0 // 2
    return r

def grade_row(top, bottom, i, n):
    if n <= 1 or top == bottom:
        return top
    d = n - 1
    def lerp(a, b):
        return ((a & 255) * (d - i) + (b & 255) * i + d // 2) // d
    return (lerp(top >> 24, bottom >> 24) << 24) | (lerp(top >> 16, bottom >> 16) << 16) | (lerp(top >> 8, bottom >> 8) << 8) | lerp(top, bottom)

def stamp_rounded(x0, y0, w0, h0, rad, top, bottom):
    r = radius_clamp(rad, w0, h0)
    for yy in range(max(y0, 0), min(y0 + h0, 1080)):
        col = grade_row(top, bottom, yy - y0, h0)
        ca = (col >> 24) & 255
        for xx in range(max(x0, 0), min(x0 + w0, 1920)):
            c = fill_cover(shape_sd(xx, yy, x0, y0, w0, h0, r))
            if c <= 0:
                continue
            xy = (xx, yy)
            if xy in overlay:
                under = overlay[xy]
            else:
                r0, g0, b0 = wall(*xy)
                under = (r0 << 16) | (g0 << 8) | b0
            a = (ca * c + 127) // 255
            overlay[xy] = over((a << 24) | (col & 0xFFFFFF), under)

def stamp_text(label, x0, y0, color, s=0):
    # each glyph's ink composited over what the pixel already shows —
    # the overlay's stamp, or the wallpaper's art — at its coverage,
    # the pen moving on by the glyph's own advance
    pen = x0
    for ch in label:
        g = glyph_meta(glyph_index(ord(ch)))
        for m in range(g['w'] * g['h']):
            c = (g['words'][m // 8] >> (8 * (m % 8))) & 255
            if c:
                xy = (pen + g['left'] + m % g['w'], y0 + g['top'] + m // g['w'])
                if xy in overlay:
                    under = overlay[xy]
                else:
                    r0, g0, b0 = wall(*xy)
                    under = (r0 << 16) | (g0 << 8) | b0
                overlay[xy] = over((c << 24) | (color & 0xFFFFFF), under)
        pen += g['advance']

def stamp_doc(cx, cy, name):
    ix, iy = cx + 26, cy + 4
    stamp_rounded(ix + 8, iy + 2, 28, 40, 4, 0xFFF2F2F8, 0xFFD8DAE4)
    stamp_rounded(ix + 28, iy + 2, 8, 8, 2, 0xFFC2C8D4, 0xFFC2C8D4)
    stamp_rounded(ix + 14, iy + 16, 16, 3, 1, 0xFF98A0B0, 0xFF98A0B0)
    stamp_rounded(ix + 14, iy + 24, 16, 3, 1, 0xFF98A0B0, 0xFF98A0B0)
    stamp_rounded(ix + 14, iy + 32, 10, 3, 1, 0xFF98A0B0, 0xFF98A0B0)
    stamp_text(name[:10], cx + 8, cy + 56, 0xF8F8F0)

def stamp_folder(cx, cy, name):
    ix, iy = cx + 26, cy + 4
    stamp_rounded(ix + 6, iy + 8, 16, 9, 3, 0xFF4098E0, 0xFF4098E0)
    stamp_rounded(ix + 4, iy + 13, 36, 25, 4, 0xFF5FA8E8, 0xFF327FC2)
    stamp_text(name[:10], cx + 8, cy + 56, 0xF8F8F0)

for k, spec in enumerate(e['ICONS'].split(',')):
    if spec:
        kind, name = spec.split(':', 1)
        cx, cy = icon_cell(k)
        if kind == 'doc':
            stamp_doc(cx, cy, name)
        else:
            stamp_folder(cx, cy, name)

# The header (emo-desktop A13, the material A14.4): the wallpaper's own
# formula under the header's scrim — D8's chrome, recomputed pixel by
# pixel — then the wordmark one pad in, the running count ending one
# pad short of the right edge, the text centered on the bar's height by
# the line box's own.
HEADER_SCRIM = 0xB41E1E26
for yy in range(24):
    for xx in range(1920):
        r0, g0, b0 = wall(xx, yy)
        overlay[(xx, yy)] = over(HEADER_SCRIM, (r0 << 16) | (g0 << 8) | b0)
ty = (24 - LINE) // 2

# The palette's accent (emo-desktop M31, A31.2): the machine's own walk
# over the volume's runs — the file the shell read at boot, the walk
# the shell's `desk_palette_accent` and the package's `palette_accent`
# mirror — the most chromatic run's hue at the chrome's ink energy, the
# brightest channel scaled to 232, the ribbons' own peak. No chroma
# past the floor: the constant the failure keeps.
import struct as _struct

def extract_accent(path):
    best, best_hi, best_sat = -1, 0, 47
    blob = open(path, 'rb').read()
    at = 16
    while at + 8 <= len(blob):
        count, color = _struct.unpack_from('<II', blob, at)
        r, g, b = (color >> 16) & 255, (color >> 8) & 255, color & 255
        hi, lo = max(r, g, b), min(r, g, b)
        if hi - lo > best_sat:
            best_sat, best_hi, best = hi - lo, hi, color
        at += 8
    if best < 0:
        return -1
    r, g, b = (best >> 16) & 255, (best >> 8) & 255, best & 255
    return ((r * 232 // best_hi) << 16) | ((g * 232 // best_hi) << 8) | (b * 232 // best_hi)

ACCENT = extract_accent('wallpaper.rle')
stamp_text('EmoOS', 8, ty, 0x40C8C8 if ACCENT < 0 else ACCENT)
# The notification bell (emo-desktop M25, A25.2): the header's panel
# toggle after the wordmark — a 16x16 rounded square, the panel's state
# its color (the dim ink while the panel is shut; the accent while it
# is open, which no asserted beat does).
stamp_rounded(8 + advance('EmoOS') + 12, 4, 16, 16, 4, 0xFFB8BCC4,
              0xFFB8BCC4)
# The wall clock (emo-desktop M26, A26.1): the bar's right edge — the
# five bytes the machine's own minutes fill, the model's one skip (the
# wire's `clock <epoch>` line and T12.2's host check are its truth).
# The count it displaces the model draws where the paint puts it.
CW0 = advance('00:00')
rn = str(int(e['RUNNING']))
x0 = 1912 - CW0 - 16 - advance(rn) - advance(' apps')
stamp_text(rn, x0, ty, 0xC8C8D0)
stamp_text(' apps', x0 + advance(rn), ty, 0xC8C8D0)

# The calendar panel (emo-desktop M26, A26.2): the clock's door — the
# model's second skip, the panel's own ring when the beat has it open.
# Its bytes the hosted golden pins at fixed epochs; the metal's beat
# the comp lines and the frame line name.
CALX, CALY, CALW, CALH = 1920 - 276 - 8, 32, 276, 220
calopen = e['CAL'] == '1'

# The pager (emo-desktop M27, A27.2): the bar's four desk cells, the
# machine's desks word painted there — the hosted desktop golden pins
# the cells, the metal's press beat the switch — so the model skips the
# cells' box, the clock's three-byte margin around it.
PX0 = 8 + advance('EmoOS') + 40
PY0 = (24 - 14) // 2
PX1 = PX0 + 4 * 14 + 3 * 6

sx, sy = int(e['SX']), int(e['SY'])

def sprite(x, y):
    r, c = y - sy, x - sx
    if 0 <= r < 17 and 0 <= c < 12:
        cell = rows[r][c]
        if cell == '#':
            return (0, 0, 0), 255
        if cell == 'o':
            return (255, 255, 255), 255
        if cell != '.':
            n = int(cell, 16) if cell.isdigit() else ord(cell) - 87
            return (0, 0, 0), n * 17
    return None, 0

def with_sprite(x, y, base):
    sp = sprite(x, y)
    if sp is None or sp[0] is None:
        return base
    (sr, sg, sb), a = sp
    if a <= 0:
        return base
    return tuple((sr * a + base[i] * (255 - a) + 127) // 255 for i in range(3))

rects = []
for name in ('A', 'B', 'C'):
    if e[name + 'X'] and int(e[name + 'X']) != 0:
        # a live window's rect (the digest its fold) casts the shadow
        # the walk paints; a closed window's freed rect (the digest
        # empty) is the wallpaper again and casts none — the model walks
        # every pixel, no skip (T-50)
        if e['W' + name]:
            rects.append((int(e[name + 'X']), int(e[name + 'Y'])))

# The toplevels' corners and shadow (T9.2): a pixel a window covers
# whole is the window's own (the folds' business); a pixel the shadow
# reaches — the ring past every rect, a corner square's clear pixels —
# is the wallpaper or the overlay under each shadow in the stack's
# order; a pixel a window covers partly is its word over the shadow,
# the round fold's aside.
def wall_row(y):
    r = (TR * (DEN - y) + BR * y) // DEN
    g = (TG * (DEN - y) + BG * y) // DEN
    b = (TB * (DEN - y) + BB * y) // DEN
    grad = (r << 16) | (g << 8) | b
    row = [grad] * 1920
    for y0, y1, m, d, c, w, ink in RIBBONS:
        if y0 <= y < y1:
            x0 = c + tdiv(m * y, d)
            w0 = w
            if x0 < 0:
                w0 += x0
                x0 = 0
            if x0 + w0 > 1920:
                w0 = 1920 - x0
            row[x0:x0 + w0] = [over(ink, q) for q in row[x0:x0 + w0]]
    cache = {}
    out = []
    for p in row:
        rgb = cache.get(p)
        if rgb is None:
            rgb = cache[p] = ((p >> 16) & 255, (p >> 8) & 255, p & 255)
        out.append(rgb)
    return out

overlays_by_y = {}
for (ox, oy), oc in overlay.items():
    overlays_by_y.setdefault(oy, []).append((ox, (oc >> 16) & 255, (oc >> 8) & 255, oc & 255))

BASE_ROWS = []
for _y in range(1080):
    _r = wall_row(_y)
    for _ox, _rr, _gg, _bb in overlays_by_y.get(_y, ()):
        _r[_ox] = (_rr, _gg, _bb)
    BASE_ROWS.append(_r)

def base_at(x, y):
    return BASE_ROWS[y][x]

def window_want(x, y):
    base = None
    own = False
    for wx, wy in rects:
        if not (wx - PAD <= x < wx + W + PAD and wy - PAD <= y < wy + H + PAD):
            continue
        sd = shape_sd(x, y, wx, wy, W, H, RAD)
        fc = fill_cover(sd)
        if fc >= 255:
            return None
        if base is None:
            base = base_at(x, y)
        base = shadowed(base, shadow_cover(sd, SOFT))
        if fc > 0:
            own = True
    if own:
        return None
    return base if base is not None else base_at(x, y)

for y in range(1080):
    row = px[y * 5760:(y + 1) * 5760]
    for x in range(1920):
        if DX <= x < DX + DW and DY <= y < DY + DH:
            continue
        # The two skips (emo-desktop M26): the clock's box in the bar —
        # the machine's own minutes, three each way for the antialias —
        # and, while the beat holds it open, the calendar panel's ring —
        # the walk's own toplevel shadow (soft sixteen, the pad nine).
        if y < 24 and 1912 - CW0 - 3 <= x < 1915:
            continue
        if calopen and CALX - 9 <= x < CALX + CALW + 9 and \
           CALY - 9 <= y < CALY + CALH + 9:
            continue
        # The pager's box (emo-desktop M27): the machine's desks word —
        # the hosted desktop golden pins the cells, the metal's press
        # the switch; the model's third skip.
        if PY0 - 3 <= y < PY0 + 14 + 3 and PX0 - 3 <= x < PX1 + 3:
            continue
        got = (row[x * 3], row[x * 3 + 1], row[x * 3 + 2])
        want = window_want(x, y)
        if want is None:
            continue
        want = with_sprite(x, y, want)
        if got != want:
            sys.exit(f"run.sh: at the {e['WHAT']} the pixel at ({x},{y}) is {got}, the model says {want}")

def fold(wx, wy):
    # the round fold (T9.2): the four corner squares of the walk's own
    # radius set aside — the corners the mask leaves to what is beneath
    d = 0
    for ly in range(H):
        o = ((wy + ly) * 1920 + wx) * 3
        for x in range(W):
            if (x < RAD or x >= W - RAD) and (ly < RAD or ly >= H - RAD):
                o += 3
                continue
            d = (d * 31 + ((px[o] << 16) | (px[o + 1] << 8) | px[o + 2])) & 0xFFFFFFFF
            o += 3
    return d

def fold_strip():
    d = 0
    for y in range(DY, DY + DH):
        o = (y * 1920 + DX) * 3
        for x in range(DW):
            d = (d * 31 + ((px[o] << 16) | (px[o + 1] << 8) | px[o + 2])) & 0xFFFFFFFF
            o += 3
    return d

for name in ('A', 'B', 'C'):
    if e['W' + name]:
        f = fold(int(e[name + 'X']), int(e[name + 'Y']))
        if f != int(e['W' + name]):
            sys.exit(f"run.sh: at the {e['WHAT']} the {name}'s rectangle digests to {f}; the corpus's is {e['W' + name]}")

fd = fold_strip()
if fd != int(e['WD']):
    sys.exit(f"run.sh: at the {e['WHAT']} the dock's strip digests to {fd}; the corpus's is {e['WD']}")
PYEOF
    then
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }
  btn() {
    qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"btn","data":{"down":'"$1"',"button":"left"}}]}}'
  }
  # The wheel (T-47): the relative event the focused window's reader
  # takes as its scrollback offset — QEMU's wheel button posts REL_WHEEL.
  wheel() {
    qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"btn","data":{"down":true,"button":"'"$1"'"}}]}}'
  }
  # The notification surface's fold (emo-desktop M25, A25.3): a
  # screendump's rectangle folded the round way (radius 10, the walk's
  # mask), the number the surface's own `frame` line printed and the
  # hosted twin pins. The card and the panel are the shell's own
  # toplevels, their surfaces the package's drawings through the carve
  # — so the fold is the corpus's number, the rectangles the face's
  # own places.
  notice_fold() {
    local ppm="$1" x="$2" y="$3" w="$4" h="$5" want="$6" what="$7"
    if ! PPM="$ppm" X="$x" Y="$y" FW="$w" FH="$h" WANT="$want" WHAT="$what" python3 - <<'PYEOF'
import os
import sys

e = os.environ
data = open(e['PPM'], 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit(f"run.sh: the {e['WHAT']}'s screendump is not the mode's P6 1920x1080")
px = data[17:]
x, y, w, h = int(e['X']), int(e['Y']), int(e['FW']), int(e['FH'])
rad = 10
d = 0
for ly in range(h):
    for lx in range(w):
        if (lx < rad or lx >= w - rad) and (ly < rad or ly >= h - rad):
            continue
        o = ((y + ly) * 1920 + (x + lx)) * 3
        d = (d * 31 + ((px[o] << 16) | (px[o + 1] << 8) | px[o + 2])) & 0xFFFFFFFF
if d != int(e['WANT']):
    sys.exit(f"run.sh: the {e['WHAT']} folds to {d}; the corpus's is {e['WANT']}")
PYEOF
    then
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }
  # The lock's face read whole (emo-desktop M28, A28.3): the opaque
  # scrim every pixel but the wordmark's ink and the blind caret — the
  # face's own stamp the model walks, the sprite parked where the beat
  # left it composited over.
  lock_is() {
    local ppm="$1" what="$2"
    if ! PPM="$ppm" WHAT="$what" POINTER_SPRITE="$pointer_sprite" GLYPHS_DIR="$glyphs_dir" python3 - <<'PYLOCK'
import os
import re
import sys

e = os.environ
data = open(e['PPM'], 'rb').read()
if data[:17] != b'P6\n1920 1080\n255\n' or len(data) != 17 + 1920 * 1080 * 3:
    sys.exit(f"run.sh: the {e['WHAT']}'s screendump is not the mode's P6 1920x1080")
px = data[17:]

rows = re.findall(r'^\s*"([.#o1-9ab]+)",?\s*$', open(e['POINTER_SPRITE']).read(), re.M)
if len(rows) != 17 or any(len(r) != 12 for r in rows):
    sys.exit(f"run.sh: {e['POINTER_SPRITE']} does not draw the 12x17 sprite")

sys.path.insert(0, e['GLYPHS_DIR'])
import reference

_face = reference.faces()['face_inter.emo']
_ap = reference.ceil_scale(_face.ascent_fu, 16, _face.units_per_em)
_dp = reference.ceil_scale(_face.descent_fu, 16, _face.units_per_em)
LINE = _ap + _dp
STRIKE = {}
for gid in range(96):
    if gid == 0:
        pts, adv = _face.glyph_points(0)
    else:
        pts, adv = _face.glyph_points(_face.cmap_lookup(0x20 + gid - 1))
    a, l, t, w, h, words = reference.rasterize(pts, adv, 16, _face.units_per_em, _ap)
    STRIKE[gid] = (a, l, t, w, h, words)

def glyph_index(b):
    i = b - 31
    return i if 1 <= i <= 95 else 0

# The face's own ink: the wordmark's glyph coverages at their place —
# ((1920 - lw) / 2, (1080 - LINE) / 2 - 12) — and the blind caret's
# two-wide box at ((1920 / 2) - 1, (1080 - LINE) / 2 + 24), 18 tall.
ink = {}
pen = (1920 - sum(STRIKE[glyph_index(ord(c))][0] for c in 'locked')) // 2
wy = (1080 - LINE) // 2 - 12
for ch in 'locked':
    gi = glyph_index(ord(ch))
    a, l, t, gw, gh, words = STRIKE[gi]
    for m in range(gw * gh):
        c = (words[m // 8] >> (8 * (m % 8))) & 255
        if c:
            ink[(pen + l + m % gw, wy + t + m // gw)] = c
    pen += a
cx = 1920 // 2 - 1
cy = (1080 - LINE) // 2 + 24
for yy in range(cy, cy + 18):
    for xx in range(cx, cx + 2):
        ink[(xx, yy)] = 255

sx, sy = 16, 700
def sprite(x, y):
    r, c = y - sy, x - sx
    if 0 <= r < 17 and 0 <= c < 12:
        cell = rows[r][c]
        if cell == '#':
            return (0, 0, 0), 255
        if cell == 'o':
            return (255, 255, 255), 255
        if cell != '.':
            n = int(cell, 16) if cell.isdigit() else ord(cell) - 87
            return (0, 0, 0), n * 17
    return None

SC = (0x14, 0x14, 0x1C)
def want(x, y):
    base = SC
    c = ink.get((x, y))
    if c:
        base = tuple((s * c + d * (255 - c) + 127) // 255 for s, d in zip((0xF8, 0xF8, 0xF0), base))
    sp = sprite(x, y)
    if sp is not None:
        (sr, sg, sb), a = sp
        if a > 0:
            base = tuple((s * a + d * (255 - a) + 127) // 255 for s, d in zip((sr, sg, sb), base))
    return base

for y in range(1080):
    row = px[y * 5760:(y + 1) * 5760]
    for x in range(1920):
        got = (row[x * 3], row[x * 3 + 1], row[x * 3 + 2])
        w = want(x, y)
        if got != w:
            sys.exit(f"run.sh: at the {e['WHAT']} the pixel at ({x},{y}) is {got}, the model says {w}")
PYLOCK
    then
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  }
  await 'desk range 32767 32767' 
  await 'desk b 8'
  await 'comp 576 384'
  # The dock's first frame (emo-desktop A10.2): the strip's own
  # present, its composition the walk's carrying of it — the panel
  # over everything, the model's bottom strip skipped for it.
  await 'comp 0 1040'
  hmp 'screendump .desk1.ppm'
  desk_is .desk1.ppm 64 128 576 384 "$(win_line 1)" '' "$(win_line 2)" 960 540 "$(dock_line 1)" 'windows up'
  abs 1707 6069
  btn true
  btn false
  await 'desk focus 7'
  await 'comp 0 1040'
  printf 'a' >&3
  await 'desk key 7 1'
  # The beta focus rides the dock's tile (emo-desktop A10.2): a press
  # on the strip names the tile, the tile names its app, the dock
  # repaints with the tile lit.
  abs 16725 32160
  btn true
  btn false
  await 'desk focus 8'
  await 'comp 0 1040'
  abs 10240 12015
  btn true
  abs 6144 8617
  abs 2048 5219
  btn false
  await 'desk drag 8 96 160'
  abs 274 21239
  sleep 1
  hmp 'screendump .desk2.ppm'
  desk_is .desk2.ppm 64 128 96 160 '' "$(win_line 8)" "$(win_line 12)" 16 700 "$(dock_line 3)" 'drag'
  abs 2390 5219
  btn true
  abs 6400 6827
  abs 10582 12015
  btn false
  await 'desk drag 8 576 384'
  printf 'a' >&3
  await 'desk key 8 1'
  abs 274 21239
  sleep 1
  hmp 'screendump .desk3.ppm'
  desk_is .desk3.ppm 64 128 576 384 "$(win_line 8)" '' "$(win_line 15)" 16 700 "$(dock_line 3)" 'drag back'
  # The close-and-reopen beat (EmoOS T9.3): the `c` byte closes beta and
  # opens another window in the same life — the run's blocks back to the
  # allocator, the owner's table keeping their leaves was the machine's
  # end (`sv39: an address mapped twice`, found by A14.1's metal probe,
  # latent since T8.5); the close's unmap is the other half, and the
  # reopened window's map over the very blocks the close gave back is
  # the proof it happened. Beta comes back where it stood, unfocused,
  # its keys count the fresh window's own; the dock's tiles go dark.
  printf 'c' >&3
  await 'desk b 10'
  abs 274 21239
  sleep 1
  hmp 'screendump .reopen.ppm'
  desk_is .reopen.ppm 64 128 576 384 "$(win_line 8)" '' "$(win_line 2)" 16 700 "$(dock_line 1)" 'reopen'
  # The workspace beats (emo-desktop M27, EmoOS T13.2, A27.3): the desk
  # pass's own hand walks the assignment one `w` at a time — alpha to
  # desk 1, desk 1 shown, alpha back to desk 0, desk 0 shown — each
  # phase its verb (the owner's and the panel authority's, the strip's
  # grant the panel check answers), the verb's composition on the wire
  # before the answer, then the assign's own line and the packed word
  # the query answers. The screendumps are the four states' eyes: beta
  # alone (alpha's rect the bare ground, no shadow ring — the walk
  # paints the shown desk's stack only), alpha alone on its new desk,
  # the empty desk 1, and both home. The pass owns no bar, so no minute
  # repaint says the word here — the phases' own lines are the only
  # news, each unique, no tick can answer an await early. The state is
  # restored before the quit.
  printf 'w' >&3
  await 'desk assign a 1'
  await 'desk word 768'
  sleep 0.1
  hmp 'screendump .deskw1.ppm'
  desk_is .deskw1.ppm 64 128 576 384 '' '' "$(win_line 2)" 16 700 "$(dock_line 1)" 'alpha on desk one' 0 1
  printf 'w' >&3
  await 'desk word 769'
  sleep 0.1
  hmp 'screendump .deskw2.ppm'
  desk_is .deskw2.ppm 64 128 576 384 "$(win_line 8)" '' '' 16 700 "$(dock_line 1)" 'desk one shown' 1 0
  printf 'w' >&3
  await 'desk assign a 0'
  await 'desk word 257'
  sleep 0.1
  hmp 'screendump .deskw3.ppm'
  desk_is .deskw3.ppm 64 128 576 384 '' '' '' 16 700 "$(dock_line 1)" 'desk one empty' 0 0
  printf 'w' >&3
  await 'desk word 256'
  sleep 0.1
  hmp 'screendump .deskw4.ppm'
  desk_is .deskw4.ppm 64 128 576 384 "$(win_line 8)" '' "$(win_line 2)" 16 700 "$(dock_line 1)" 'both home' 1 1
  printf 'q' >&3
  await 'desk 0'
  # The shell's line and the desktop (T7.3, T18.4): the desk pass's
  # exit lands the boot on the desktop — the banner and the prompt are
  # the console's face, and the era dresses behind the prompt at once,
  # no word asking for it (the line's `desktop` word answers `already
  # up`).
  await 'emo-os>'
  # The desktop era (emo-desktop A12.1): the launcher's dock is up
  # from the era's first composition — the panel the walk paints over
  # everything. The presses are the tiles': the counter's first, the browser's
  # second, each exec answered by `desktop <name> up`, the mount's
  # frame, the window's composition; the sessions the keys, each to
  # the window its mount focused. The exits are the stream's (EmoOS
  # T8.19): the click raises a window, the Ctrl+Q byte ends its pass,
  # and the death rides the ring to the parent's ear — the dot out, the
  # dock repainted, `desktop <name> exit 0` on the wire. The REPL beats
  # ride the dock's gap: a press there is the panel's focus and the
  # serial's bytes are the shell's — the focus the gate they pass, an
  # application's when its window holds it. The pointer parks at
  # (16,700) off every rectangle for every dump; the era's eye folds
  # the windows' rectangles and the dock's, and reads the background
  # around them.
  # The desktop's own canvas (emo-desktop A13): the wallpaper's first
  # present — `desktop icons 2`, the volume's two documents — the
  # header bar's first, the dock's re-present over the wallpaper: the
  # three surfaces the composition carries from here on.
  await 'desktop icons 2'
  await 'comp 0 0 884125748'
  await 'comp 0 0'
  await 'comp 0 1040'
  # The wall clock (emo-desktop M26, EmoOS T12.2): the machine's own
  # seconds — the board's RTC through the gate's verb 29 — against the
  # host's, two minutes the run's own travel. The RTC is the same wall
  # the host reads; a drifted answer names the page, the alias, or the
  # high word.
  await 'clock '
  guest_now=$(grep -ao 'clock [0-9]*' "$log" | tail -1 | awk '{print $2}')
  host_now=$(date +%s)
  if [ -z "$guest_now" ] || [ "$guest_now" -lt "$((host_now - 120))" ] || [ "$guest_now" -gt "$((host_now + 120))" ]; then
    echo "run.sh: the machine's clock says '${guest_now}'; the host's is ${host_now}" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  fi
  abs 15702 32160
  btn true
  btn false
  await 'desktop counter up'
  await 'comp 0 1040'
  hmp 'screendump .cnt.ppm'
  await 'comp 0 0'
  await "frame $(app_line 1)"
  await 'comp 768 508'
  await 'comp 768 500'
  await 'comp 768 494'
  await 'comp 768 488'
  await 'comp 768 484'
  await 'comp 768 480'
  await 'comp 768 478'
  await 'comp 768 476'
  sleep 0.3
  printf 'a' >&3
  await 'add 1'
  await "frame $(app_line 2)"
  sleep 0.3
  printf 'b' >&3
  await 'sub 0'
  await "frame $(app_line 3)"
  # the second launch, the REPL's own exec: the dock's gap press
  # hands the panel the focus (the compositor's raise) and the serial
  # bytes are the shell's
  abs 8534 32101
  btn true
  btn false
  sleep 0.5
  feed 'exec files.elf'
  await 'desktop files up'
  await 'comp 0 1040'
  await 'comp 0 0'
  await "frame $(app_line 4)"
  await 'comp 374 270'
  await 'comp 374 262'
  await 'comp 374 256'
  await 'comp 374 250'
  await 'comp 374 246'
  await 'comp 374 242'
  await 'comp 374 240'
  await 'comp 374 238'
  # the browser's session rides the panel's focus: the press named it
  printf 'j' >&3
  await 'sel files.emo'
  await "frame $(app_line 5)"
  printf 'o' >&3
  await 'open files.emo'
  await "frame $(app_line 6)"
  abs 274 21239
  sleep 1
  hmp 'screendump .duo1.ppm'
  apps_is .duo1.ppm 768 476 "$(app_line 3)" 374 238 "$(app_line 6)" 0 0 '' 16 700 "$(dock_line 6)" 'two up' 'doc:boot.txt,doc:hello.txt' 2 ''
  # the editor's exec, the REPL's own command: the dock's gap press
  # hands the panel the focus and the serial bytes are the shell's
  abs 8534 32101
  btn true
  btn false
  sleep 0.5
  feed 'exec editor.elf'
  await 'desktop editor up'
  await 'comp 0 1040'
  await 'comp 0 0'
  await "frame $(app_line 7)"
  await 'comp 374 508'
  await 'comp 374 500'
  await 'comp 374 494'
  await 'comp 374 488'
  await 'comp 374 484'
  await 'comp 374 480'
  await 'comp 374 478'
  await 'comp 374 476'
  sleep 0.3
  printf 'a' >&3
  await 'put a'
  await "frame $(app_line 8)"
  printf '\n' >&3
  await 'newline'
  await "frame $(app_line 9)"
  sleep 0.3
  printf 'b' >&3
  await 'put b'
  await "frame $(app_line 10)"
  abs 274 21239
  sleep 1
  hmp 'screendump .trio.ppm'
  apps_is .trio.ppm 768 476 "$(app_line 3)" 374 238 "$(app_line 6)" 374 476 "$(app_line 10)" 16 700 "$(dock_line 7)" 'three up' 'doc:boot.txt,doc:hello.txt' 3 ''
  # The editing kernel (A33.1): the caret's moves and the erasures —
  # Left to the row's seam, Backspace joining the rows there, End, an
  # in-line insert, Home, Delete — each state the hosted twin pins.
  # The arrows and Home/End are the monitor's sendkey (the device half
  # of the merged stream); the byte keys are the serial's.
  hmp 'sendkey left'
  await 'left'
  await "frame $(app_line 11)"
  printf '\b' >&3
  await 'back'
  await "frame $(app_line 12)"
  hmp 'sendkey end'
  await 'end'
  await "frame $(app_line 13)"
  printf 'c' >&3
  await 'put c'
  await "frame $(app_line 14)"
  hmp 'sendkey home'
  await 'home'
  await "frame $(app_line 15)"
  printf '\177' >&3
  await 'del'
  await "frame $(app_line 16)"
  # The clipboard (emo-desktop M34, EmoOS T15.1): the caret's row
  # copied through the gate's verbs, pasted at the row's end, then cut
  # and pasted behind a fresh byte — each changing state the hosted
  # twin pins. The copy itself changes no pixel (the same frame the
  # delete left), so only its transition is awaited; the chords are
  # the serial's control bytes, the same the seat's translation
  # produces.
  printf '\003' >&3
  await 'copy'
  hmp 'sendkey end'
  await 'end'
  await "frame $(app_line 18)"
  printf '\026' >&3
  await 'paste'
  await "frame $(app_line 19)"
  hmp 'sendkey home'
  await 'home'
  await "frame $(app_line 20)"
  printf '\030' >&3
  await 'cut'
  await "frame $(app_line 21)"
  printf 'd' >&3
  await 'put d'
  await "frame $(app_line 22)"
  printf '\026' >&3
  await 'paste'
  await "frame $(app_line 23)"
  # The selection (emo-desktop M35): Home, Shift+End selecting the row,
  # Copy, Left collapsing to a caret, Shift+Home selecting the head, a
  # byte replacing that selection, Paste behind it — the highlight the
  # marked span the framebuffer blends behind the bytes. The shifted
  # movements are the monitor's chords; the copy is the serial's.
  hmp 'sendkey home'
  await_count 'home' 2
  await "frame $(app_line 24)"
  hmp 'sendkey shift-end'
  await 'sel end'
  await "frame $(app_line 25)"
  printf '\003' >&3
  await_count 'copy' 2
  hmp 'sendkey left'
  await_count 'left' 2
  await "frame $(app_line 27)"
  hmp 'sendkey shift-home'
  await 'sel home'
  await "frame $(app_line 28)"
  printf 'x' >&3
  await 'put x'
  await "frame $(app_line 29)"
  printf '\026' >&3
  await_count 'paste' 3
  await "frame $(app_line 30)"
  # The global shortcut layer (emo-desktop M36, EmoOS T16.1): Alt+2
  # switches the desk from under the *editor's* focus — the chord
  # parsed by the input service and the shell's held read answered,
  # the layer's whole point — desk one quiet's picture (the dock's
  # three dots, no tile lit); Alt+1 returns, the desk's remembered
  # focus the editor's again. The three apps keep running throughout.
  # The chrome's own desk word (desk 0 occupied, desk 1 active) is
  # awaited rather than the pre-switch shortcut line, so the picture
  # waits for the switch's compose even on a slow guest (BUG-05).
  hmp 'sendkey alt-2'
  await 'desk 257'
  abs 274 21239
  sleep 1
  hmp 'screendump .chord.ppm'
  apps_is .chord.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 7)" 'chord under focus' 'doc:boot.txt,doc:hello.txt' 3 ''
  hmp 'sendkey alt-1'
  await 'shortcut desk 0'
  abs 274 21239
  sleep 1
  # The bar's own hand (emo-desktop A16.5): a press beside the button
  # arms the drag, and the move-at's steps move the window with the
  # pointer — the seat's own win_move per step, the even x the blit's
  # word pairs keep, the present the live frame — there and back, the
  # release disarming, the window standing at its landing seat again.
  # The press point's offset (132, 12) is what the steps keep to the
  # hand: the window at the pointer less it, x forced to the pairs.
  abs 15360 14806
  btn true
  abs 17083 18235
  abs 15360 14806
  btn false
  await 'comp 868 590'
  await 'comp 768 476'
  # The window's own menu (emo-desktop A16.2, D13): the one button the
  # bar wears is the seat's to judge — the press-at's word the type-4
  # event rides — and the three items are the window manager's verbs
  # the app's own grant may call. The counter's button first: the menu
  # up at the button's side, the maximize the scale's whole multiple
  # that fills the work area and the move beside it, the restore the
  # pair again, the minimize the hidden entry and the focus's fall,
  # the dock's tile the way back (the desktop's open by pid), and the
  # quit the session's own end — the sink and the close the app
  # already spoke. The device's 0..32767 axes: the screen position the
  # value's own scaling answers for, the guest's `(v * mode) / (max + 1)`
  # the inverse.
  abs 13346 14810
  btn true
  btn false
  await 'comp 772 500'
  # the maximize: the menu's own item — the scale's five, the window
  # the work area's whole width at the buffer's five-fold height
  abs 13926 15659
  btn true
  btn false
  await 'comp 0 212'
  # the restore: the button at the carried seat, the menu's first item
  # the Restore word now
  abs 1194 8254
  btn true
  btn false
  await 'comp 4 236'
  abs 819 7647
  btn true
  btn false
  await 'comp 768 476'
  # the minimize: the hidden entry, the focus fallen to the editor,
  # the wallpaper the window's rect again — the composition the
  # minimize's own reply rode
  abs 13346 14810
  btn true
  btn false
  await 'comp 772 500'
  abs 13926 16384
  btn true
  btn false
  await 'comp 768 476'
  # the dock's tile on a live pid is the desktop's open: the window
  # unhidden, raised, and focused — the way back the minimize spoke of
  abs 15702 32160
  btn true
  btn false
  await 'comp 768 476'
  # the menu's own Quit: the session's end the Ctrl+Q byte speaks in
  # the seats, the sink and the close behind it
  abs 13346 14810
  btn true
  btn false
  await 'comp 772 500'
  abs 13926 17117
  btn true
  btn false
  # the pointer back to its park: the quit's session ends, the sink's
  # frames and the close and the exit ride the wire, and the desktop's
  # exit lines follow the move the way a user's hand leaves the button
  abs 274 21239
  sleep 1
  await 'desktop counter exit 0'
  await 'comp 0 1040'
  await 'comp 0 0'
  abs 7100 7950
  btn true
  btn false
  sleep 1
  printf '\021' >&3
  await 'desktop files exit 0'
  await 'comp 0 0'
  abs 6827 15171
  btn true
  btn false
  sleep 1
  printf '\021' >&3
  await 'desktop editor exit 0'
  await 'comp 0 0'
  abs 274 21239
  sleep 1
  hmp 'screendump .deskout.ppm'
  apps_is .deskout.ppm 768 476 '' 374 238 '' 0 0 '' 16 700 "$(dock_line 10)" 'all out' 'doc:boot.txt,doc:hello.txt' 0 ''
  # The workspace beats (emo-desktop M27, A27.3): the pager's switch
  # and the windows' desks — desk 1 shown quiet, the counter launched
  # onto it (win_new lands the new toplevel on the shown desk, the
  # word's occupancy bit set), desk 2 shown without it (the dock's tile
  # lit on — the dock knows residency, not desks), the strip's tile on
  # a live pid the desktop's open (the way back to the window's own
  # desk, the switch and the focus the verb's own), the quit emptying
  # desk 1, and the pager walking home to desk 0 for the beats below.
  # The words the chrome says per paint are the verbs' provenance —
  # the active desk in the low byte, the occupancy above — and every
  # one this dance says is unique, so the minute's tick (whose own
  # paint says the word of where it woke) can never answer an await
  # early; the one word that repeats (`desk 0` at the walk home) is
  # pinned in the sequence only, the state's truth the screendumps'.
  abs 2236 364
  btn true
  btn false
  await 'desk 1'
  abs 274 21239
  sleep 1
  hmp 'screendump .deskp1.ppm'
  apps_is .deskp1.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'desk one quiet' 'doc:boot.txt,doc:hello.txt' 0 ''
  abs 15702 32160
  btn true
  btn false
  await_count 'desktop counter up' 2
  await 'desk 513'
  await_count "frame $(app_line 1)" 2
  abs 274 21239
  sleep 1
  hmp 'screendump .deskp2.ppm'
  apps_is .deskp2.ppm 768 476 "$(app_line 3)" 0 0 '' 0 0 '' 16 700 "$(dock_line 5)" 'counter on desk one' 'doc:boot.txt,doc:hello.txt' 1 ''
  abs 2577 364
  btn true
  btn false
  await 'desk 514'
  abs 274 21239
  sleep 1
  hmp 'screendump .deskp3.ppm'
  apps_is .deskp3.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 5)" 'desk two, counter on one' 'doc:boot.txt,doc:hello.txt' 1 ''
  abs 15702 32160
  btn true
  btn false
  sleep 1
  printf '\021' >&3
  await_count 'desktop counter exit 0' 2
  sleep 1
  abs 1895 364
  btn true
  btn false
  sleep 1
  # The calendar's beat (emo-desktop M26, A26.2): the clock's press
  # opens the month's panel at the display's right edge — the model's
  # skip its ring, the pixels' truth the hosted golden's fixed epochs.
  # The second press closes it, the popover's way; the pointer parked
  # off both before each picture.
  abs 32220 364
  btn true
  btn false
  abs 274 21239
  sleep 1
  hmp 'screendump .cal.ppm'
  apps_is .cal.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'the calendar open' 'doc:boot.txt,doc:hello.txt' 0 1
  abs 32220 364
  btn true
  btn false
  abs 274 21239
  sleep 1
  hmp 'screendump .calshut.ppm'
  apps_is .calshut.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'the calendar shut' 'doc:boot.txt,doc:hello.txt' 0 ''
  # ---- the motion layer (emo-desktop M32, A32.3) ----
  #
  # The workspace's slide (D13): the pager's second cell pressed, the
  # cut the compositor's own recomposition, the chrome's seven frames
  # the accent rides (`motion desk 1` through `motion desk 7`, the
  # vocabulary's decay, each frame the bar's whole paint), the settle
  # the bar's own; the first cell pressed, the slide home. The dock's
  # hover is parked on the metal this milestone — the walk's painter
  # and its pins stand in the corpus's tile rows, and the walk's strip
  # the metal printed was one digest off the corpus's, the byte the
  # carve and the canvas disagree on unfound (found-not-fixed). The
  # accent's frames are the hosted golden's `barw` rows.
  abs 2236 364
  btn true
  btn false
  await 'motion desk 7'
  sleep 1
  abs 1894 364
  btn true
  btn false
  await_count 'motion desk 7' 2
  sleep 1
  # ---- the launcher and the lock (emo-desktop M28, A28.3) ----
  #
  # The account first: `passwd noctalia` writes the file — 32 raw bytes
  # of the hash package's digest, the secret itself nowhere on the
  # volume — `passwd ok` on the wire, the listing's third doc the
  # icons' own news. The launcher: the strip's first tile opens the
  # panel (the comp at the panel's place, the fold the hosted golden's
  # state), the bytes narrow the catalog, Enter hands the row to the
  # slots' own launch — the counter's third life. The lock: `lock`
  # takes the session behind the opaque face, a wrong secret clears the
  # line and stays, the right one lifts it — the desktop back, the
  # third doc among the icons.
  feed 'passwd noctalia'
  await 'passwd ok'
  # the refresh's own frame line, the wallpaper's third doc its news
  await 'frame '
  sleep 1
  abs 15020 32160
  btn true
  btn false
  # the face's spring (emo-desktop M32, A32.2): the eight frames the
  # vocabulary's own curve rides, the dip past the seat and the settle
  await 'motion spring 8'
  await 'comp 680 772'
  abs 274 21239
  sleep 1
  hmp 'screendump .launch1.ppm'
  notice_fold .launch1.ppm 680 772 560 256 "$(awk '$1 == "launchr" { print $2; exit }' "$dock_expected")" 'the launcher whole'
  # Count launcher comps from the post-spring baseline, not from zero:
  # the spring's dip and settle both land on y=772, so the curve itself
  # contributes two `comp 680 772` lines — absolute counts treated those
  # as key frames and let later states race the screendump (T-30's family).
  lc0=$(grep -caF -- 'comp 680 772' "$log")
  printf 'e' >&3
  await_count 'comp 680 772' $((lc0 + 1))
  printf 'd' >&3
  await_count 'comp 680 772' $((lc0 + 2))
  abs 274 21239
  sleep 1
  hmp 'screendump .launch2.ppm'
  notice_fold .launch2.ppm 680 772 560 256 "$(awk '$1 == "launchr" { print $2 }' "$dock_expected" | sed -n 2p)" 'the launcher narrowed'
  # the line cleared first: the blank state the golden's own — the two
  # backspaces the 'ed' came from, the caret the only witness; each
  # backspace's frame is awaited so blank precedes the first z
  printf '\010\010' >&3
  await_count 'comp 680 772' $((lc0 + 4))
  printf 'z' >&3
  await_count 'comp 680 772' $((lc0 + 5))
  printf 'z' >&3
  await_count 'comp 680 772' $((lc0 + 6))
  abs 274 21239
  sleep 1
  hmp 'screendump .launch3.ppm'
  notice_fold .launch3.ppm 680 772 560 256 "$(awk '$1 == "launchr" { print $2 }' "$dock_expected" | sed -n 3p)" 'the launcher blank'
  printf '\010\010' >&3
  await_count 'comp 680 772' $((lc0 + 8))
  abs 274 21239
  sleep 1
  hmp 'screendump .launch4.ppm'
  notice_fold .launch4.ppm 680 772 560 256 "$(awk '$1 == "launchr" { print $2; exit }' "$dock_expected")" 'the launcher whole again'
  printf 'c' >&3
  await_count 'comp 680 772' $((lc0 + 9))
  printf 'o' >&3
  await_count 'comp 680 772' $((lc0 + 10))
  printf '\n' >&3
  await_count 'desktop counter up' 3
  sleep 0.3
  printf 'a' >&3
  await_count 'add 1' 2
  sleep 0.3
  printf 'b' >&3
  await_count 'sub 0' 2
  abs 274 21239
  sleep 1
  printf '\021' >&3
  await_count 'desktop counter exit 0' 3
  # The launcher's keyboard half on the metal's own keys (emo-desktop
  # M38, the keyboard's half): the panel reopened and the physical
  # keys the era's poll takes — the comps per key the wire's proof —
  # 'ter' narrowing the catalog to the terminal's row, Enter launching
  # it, the window's mount the wire's proof, the quit the trace's.
  # The reopen (T-51): an absolute `comp 680 772` count was already
  # spent by the first panel's spring frames and keys, so the old beat
  # sent `sendkey t` before this click opened the panel and the key
  # landed on the shell's line instead. Count the spring line from a
  # pre-press baseline — the click must produce a fresh one — then key
  # from the reopened panel's own settled comp baseline.
  sp0=$(grep -caF -- 'motion spring 8' "$log")
  abs 15020 32160
  btn true
  btn false
  await_count 'motion spring 8' $((sp0 + 1))
  lc1=$(grep -caF -- 'comp 680 772' "$log")
  hmp 'sendkey t'
  await_count 'comp 680 772' $((lc1 + 1))
  hmp 'sendkey e'
  await_count 'comp 680 772' $((lc1 + 2))
  hmp 'sendkey r'
  await_count 'comp 680 772' $((lc1 + 3))
  hmp 'sendkey m'
  await_count 'comp 680 772' $((lc1 + 4))
  hmp 'sendkey ret'
  await 'comp 250 270'
  await_count 'desktop terminal up' 1
  await "frame $(app_line 31)"
  printf '\021' >&3
  await 'terminal down'
  await_count 'desktop terminal exit 0' 1
  abs 274 21239
  sleep 1
  # the lock's session: the face the whole display, the wrong secret
  # the line's clear, the right one the lift
  feed 'lock'
  await 'lock on'
  abs 274 21239
  sleep 1
  hmp 'screendump .lock1.ppm'
  lock_is .lock1.ppm 'the lock taken'
  printf 'x' >&3
  sleep 1
  printf '\n' >&3
  await 'lock miss'
  sleep 1
  feed 'noctalia'
  await 'lock ok'
  abs 274 21239
  sleep 1
  hmp 'screendump .lock2.ppm'
  apps_is .lock2.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'the lock lifted' 'doc:boot.txt,doc:hello.txt,doc:lock.hash' 0 ''
  # the account file goes before the run ends (the editor save's own
  # rule): the volume the second boot mounts must be the one the
  # older pins expect, and the second boot's passwd writes it again
  feed 'rm lock.hash'
  await 'comp 0 0'
  sleep 1

  # The terminal (emo-desktop M38): the session's window — the dock's
  # fourth app tile (T-49) launches it, the spawn the token names, the
  # shell as the child over the two pipes. The watch's wake is the
  # point: the child's echo arrives as the ready event's drain whatever
  # the focus holds, and each typed byte the seat hands the corpus's
  # key. The frames this section pins are the metal's own fold, not the
  # hosted script's — the session's bytes are the pipes' timing (the
  # child echoes per byte where the golden's script bursts), the
  # corpus's logic the golden pins, the wiring these lines do. The
  # window's seat is the right half's upper quarter: (250, 130),
  # 880x560, the grid 80 by 22 — the shell's longest line its whole
  # self, the close's restoration band clear of the launcher's panel.
  # The dash-carrying volume (T-45's ride) tells the two sessions
  # apart: the install train named dash.elf — the child session's
  # drain counts (the tty-less warning and dash's prompt, then the
  # seven local echoes, then the child's answer and prompt) and its
  # own folds; the default build keeps the in-place line's.
  local dash_path=no
  if grep -qE "^\"?$inst dash\.elf [0-9]+\"?$" "$log"; then
    dash_path=yes
  fi
  local term_pin="$term_digest" termr_pin="$term_resized_digest" d56=0
  local scroll_pin="$term_scroll_digest" live_pin="$term_live_digest"
  local pipe_pin="$term_pipe_digest"
  if [ "$dash_path" = yes ]; then
    term_pin="$term_dash_digest"
    termr_pin="$term_dash_resized_digest"
    scroll_pin="$term_dash_scroll_digest"
    live_pin="$term_dash_live_digest"
    d56=$(grep -caF -- 'drain 56' "$log")
  fi
  # The terminal's dock tile (T-49): the fourth app tile pressed — the
  # launcher's own `desk_launch` path, `desktop terminal up` on the
  # wire, the strip's terminal dot lit while the session runs, the
  # mount frame the next word.
  local tu0
  tu0=$(grep -caF -- 'desktop terminal up' "$log" || true)
  abs 17752 32160
  btn true
  btn false
  # the pointer back to its park: the screendumps' model carries the
  # sprite there, the dock tile only the press's road
  abs 274 21239
  await_count 'desktop terminal up' $((tu0 + 1))
  # the launcher's session above left the same lines on the wire — the
  # mount's opening frame twice, its seat once — so the mounts are
  # awaited by count, this instance's own: the third opening, the second
  # seat. A plain await matched the earlier session at once and the
  # line below reached the console while this instance still mounted:
  # the shell's line took `ech`, the seat the rest.
  await_count 'comp 250 270' 3
  await_count 'comp 250 130' 2
  sleep 0.3
  if [ "$dash_path" = yes ]; then
    # the child's first words: the tty-less warning and dash's prompt
    # land as the mount's last frame awaits its seat
    await_count 'drain 56' $((d56 + 1))
  fi
  # the line: `echo x` — the line echoes each key into the ring (six
  # one-byte drains), the newline ends the line and the command's
  # answer rides the same beat: `x`, the newline, the prompt — one
  # eleven-byte drain. In the child session the seven typed keys echo
  # one byte each (the newline's too), and dash's answer and prompt
  # ride the watch's drain beside them.
  printf 'echo x\n' >&3
  await_count 'type ' 7
  if [ "$dash_path" = yes ]; then
    await_count 'drain 1' 7
    await 'drain 4'
  else
    await_count 'drain 1' 6
    await 'drain 11'
  fi
  sleep 0.5
  hmp 'screendump .term.ppm'
  WW=880 WH=560 apps_is .term.ppm 250 130 "$term_pin" 0 0 '' 0 0 '' 16 700 "$(dock_line 11)" 'terminal session' 'doc:boot.txt,doc:hello.txt' 0 ''
  # The line's caret kernel (T-47, A33.1's road): `echo acb`, Left twice
  # to the line's middle, an inserted `x` (the redraw's 17-byte echo),
  # Delete of the byte under the caret (18), Home back to the line's
  # head (7), End to its tail (8), and the newline's command answer —
  # `echo axb` — every drain the same in both session shapes, the
  # answer's drain the shape's own (the in-place line's output and
  # prompt 13; dash's local newline echo and the child's `axb\n# ` 6).
  local t0 d1_0 kl0 d17 d18 d7 d8
  t0=$(grep -caF -- 'type ' "$log" || true)
  d1_0=$(grep -caF -- 'drain 1' "$log" || true)
  printf 'echo acb' >&3
  await_count 'type ' $((t0 + 8))
  await_count 'drain 1' $((d1_0 + 8))
  kl0=$(grep -caF -- 'key left' "$log" || true)
  hmp 'sendkey left'
  await_count 'key left' $((kl0 + 1))
  hmp 'sendkey left'
  await_count 'key left' $((kl0 + 2))
  await_count 'drain 1' $((d1_0 + 10))
  d17=$(grep -caF -- 'drain 17' "$log" || true)
  printf 'x' >&3
  await_count 'drain 17' $((d17 + 1))
  d18=$(grep -caF -- 'drain 18' "$log" || true)
  hmp 'sendkey delete'
  await_count 'drain 18' $((d18 + 1))
  d7=$(grep -caF -- 'drain 7' "$log" || true)
  hmp 'sendkey home'
  await_count 'drain 7' $((d7 + 1))
  d8=$(grep -caF -- 'drain 8' "$log" || true)
  hmp 'sendkey end'
  await_count 'drain 8' $((d8 + 1))
  if [ "$dash_path" = yes ]; then
    d6=$(grep -caF -- 'drain 6' "$log" || true)
    printf '\n' >&3
    await_count 'drain 6' $((d6 + 1))
  else
    d13=$(grep -caF -- 'drain 13' "$log" || true)
    printf '\n' >&3
    await_count 'drain 13' $((d13 + 1))
  fi
  # The scrollback ring and the wheel behind the glass (T-47): ten
  # `echo lN` lines fill the screen past its rows and push the oldest
  # rows into the history; the wheel-up words walk the repaint offset
  # back two rows (the first one rendered: `scroll_pin`) and the
  # wheel-downs return the live glass (`live_pin`), the dash build
  # waiting each command's `lN\n# ` five-byte answer as well.
  local i nl0 d50 live_n scroll_n
  for i in 0 1 2 3 4 5 6 7 8 9; do
    nl0=$(grep -caF -- 'type newline' "$log" || true)
    if [ "$dash_path" = yes ]; then
      d50=$(grep -caF -- 'drain 5' "$log" || true)
    fi
    printf 'echo l%s\n' "$i" >&3
    await_count 'type newline' $((nl0 + 1))
    if [ "$dash_path" = yes ]; then
      await_count 'drain 5' $((d50 + 1))
    fi
  done
  sleep 0.5
  live_n=$(grep -caF -- "frame $live_pin" "$log" || true)
  scroll_n=$(grep -caF -- "frame $scroll_pin" "$log" || true)
  wheel wheel-up
  await 'wheel 1 1'
  await_count "frame $scroll_pin" $((scroll_n + 1))
  wheel wheel-up
  await 'wheel 1 2'
  wheel wheel-down
  await 'wheel -1 1'
  wheel wheel-down
  await 'wheel -1 0'
  await_count "frame $live_pin" $((live_n + 1))
  # The window's resize (emo-desktop M39): the shifted arrows grow the
  # session's window — the ask the verb's (the compositor's run swap,
  # the comp lines the blank frame's and the repaint's own), the event
  # the authoritative size the re-lay reads back, the glass the same
  # corpus at the new size's own fold. Wider one beat, taller the
  # next: the cols' and the rows' derivations both ride.
  # The device keys' route to a session's seat is the newer path;
  # the serial's byte the seat's own — the ride's road.
  printf '\002' >&3
  await 'resize ask 960 560'
  await 'resize 960 560'
  printf '\005' >&3
  await 'resize ask 960 608'
  await 'resize 960 608'
  sleep 0.5
  hmp 'screendump .termr.ppm'
  WW=960 WH=608 apps_is .termr.ppm 250 130 "$termr_pin" 0 0 '' 0 0 '' 16 700 "$(dock_line 11)" 'terminal resized' 'doc:boot.txt,doc:hello.txt' 0 ''
  # The in-place line's exec child (T-46): the child inherits the
  # session's low pipe ends, so its write(1) bytes ride the watch's
  # ready event into the grid (`drain 14` for chello's one-line
  # `pipechild` mode) and never reach the serial log; the window's
  # next fold pins the child's line on the glass. The dash build's
  # session runs dash, whose inherited pipes the A38.2 pins cover.
  if [ "$dash_path" = no ]; then
    feed 'exec chello.elf pipechild'
    await 'drain 14'
    await "frame $pipe_pin"
    if grep -qF -- 'pipe greeting' "$log"; then
      echo "run.sh: the in-place session's child reached the serial console" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  fi
  # The bar's double press (emo-desktop M39, A39.2): the two presses
  # inside the double-click's window — no move-at between — the menu's
  # Maximize toggle's second trigger; the window the work area's whole
  # seat (the scale the height's arithmetic keeps at one), the double
  # press again the seat back.
  abs 5973 4308
  btn true
  btn false
  abs 5973 4308
  btn true
  btn false
  await 'seat max 1'
  await 'comp 480 228 '
  await 'comp 480 228 '
  # the restore's presses the maximized window's own bar: the pair's
  # move carried the window to (480, 228) — the old (350, 142) is the
  # bare desktop now, the background press the focus's thief (T8.27's
  # own rule) and the press-ats the terminal's reads never hear. The
  # bar's same (100, 12) offset: (580, 240) — the axes' 9901/7282.
  abs 9901 7282
  btn true
  btn false
  abs 9901 7282
  btn true
  btn false
  await 'seat reset'
  await 'comp 250 130 '
  await 'comp 250 130 '
  # The window's edge resize (emo-desktop M39, A39.2): the press on
  # the window's right edge arms the seat's resize — the move-at's
  # step the verb's (the run swap's comp the blank's, the re-lay's the
  # repaint's own), the release the disarm — the glass wider one step.
  abs 20589 13176
  btn true
  abs 21846 13176
  await 'resize 1030 608'
  await 'comp 250 130 '
  await 'comp 250 130 '
  btn false
  # The window's edge snap (emo-desktop M39, A39.2): the bar's drag to
  # the display's left edge — the preview's card the threshold's
  # crossing shows (the panel's comp the walk's), the release the
  # snap: the window the left half's rect, the pre-snap geometry the
  # cells keep for the restore.
  abs 5973 4308
  btn true
  abs 187 4308
  abs 85 4308
  await 'comp 0 24 '
  btn false
  await 'resize 960 1016'
  await 'comp 0 24 '
  await 'comp 0 24 '
  # The snap's way back (M39, A39.2): the bar's press on the snapped
  # window restores the pre-snap size and seat, the tag the app's loop
  # re-lays from — the window where the resize beats left it: the edge
  # resize's 1030 the pre-snap the cells saved (the toggle's restore
  # moved the seat, never the size).
  # Whole-file greps name pre-snap lines if the counts are absolute:
  # the edge resize already printed 'resize 1030 608' twice (the
  # restore's own tag and its resize event do the same), and the
  # session's earlier 'terminal down' already stands in the log. Wait
  # on the increments from here so the lift and Ctrl+Q cannot outrun
  # the restore and hand the next focus to the dock gap (T-30 family).
  rs0=$(grep -caF -- 'resize 1030 608' "$log")
  abs 1706 1092
  btn true
  await_count 'resize 1030 608' $((rs0 + 2))
  btn false
  # the session's own end: Ctrl+Q ends the loop, the sink and the
  # close behind it, the exit the desktop's line — the terminal's dock
  # slot empties and the strip's dot goes out (T-49)
  td0=$(grep -caF -- 'terminal down' "$log")
  te0=$(grep -caF -- 'desktop terminal exit 0' "$log" || true)
  printf '\021' >&3
  await_count 'terminal down' $((td0 + 1))
  await_count 'desktop terminal exit 0' $((te0 + 1))
  abs 274 21239
  sleep 1
  # The closed window's restoration (T-50): the freed rect the
  # wallpaper's formula whole, walked with no skip — the sink's
  # seat, the damage's pad and the interior all the desktop's ground.
  hmp 'screendump .termout.ppm'
  apps_is .termout.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'terminal out' 'doc:boot.txt,doc:hello.txt' 0 ''
  # The REPL beats: the dock's gap focuses the panel, the serial's
  # bytes the shell's line — the commands the file work needs, the
  # launcher's own refusals among them. The `exec` command's success
  # was the editor's mount above; the refusals are the strictness.
  abs 8534 32101
  btn true
  btn false
  sleep 0.5
  feed 'help'
  await 'commands: help echo ls cat write rm counter exec passwd lock poweroff'
  feed 'echo repl answers'
  await 'echo repl answers'
  feed 'ls'
  await 'hello.txt'
  feed 'write note.txt shell wrote this'
  # the icons' refresh (emo-desktop A13): the re-list's fold moved, the
  # wallpaper repainted — note.txt the third document on the desktop
  await 'frame 624477878'
  await 'comp 0 0'
  feed 'ls'
  feed 'cat boot.txt'
  await 'EmoOS boots from disk'
  feed 'rm note.txt'
  await 'comp 0 0'
  feed 'cat note.txt'
  await 'cat: no such file'
  feed 'bogus'
  await 'bogus: unknown command'
  feed 'exec'
  await 'exec: bad argument'
  feed 'exec bogus.elf'
  await 'desktop: no such file'
  # The C door (EmoOS plan B, M0): its image arrives on the volume with
  # the apps above (`installed chello.elf`), and the metal proof of its
  # run is the tracker's own beat — the golden's frame ledger keeps
  # the install alone until a run re-pins the exec's blocks.
  # The desktop's folders (emo-desktop A13): a prefixed name the view
  # shows as the folder it names — `a/one.txt` the folder `a` on the
  # cells' third place — entered by a press, left by the `..` cell's,
  # the wallpaper repainting each way and the rm folding the view back
  # to the volume's two documents. The screendump is the entered
  # state's eye: the `..` and the file, the header's zero, the sprite
  # parked off the cells.
  feed 'write a/one.txt first inside'
  # the refresh's own frame line the press anchors on (emo-desktop
  # M26's metal runs): a minute's turn repaints the bar between the
  # command and the press, and the bare `comp 0 0` the bar's comp
  # satisfies — the press then lands before the view's rebuild and the
  # folder never opens. The wallpaper's digest is the listing's own.
  await 'frame 1586168726'
  abs 31574 6493
  btn true
  btn false
  # The press's own wallpaper repaint and present come well after the
  # press under TCG (list_dir, view rebuild, the pixel digest): the
  # old whole-file 'comp 0 0' await matched a pre-press line at once.
  # Anchor on the entered view's frame line and the present's comp
  # below it — comp_compose (the display flush) precedes the print.
  await 'frame 3561773338'
  fln=$(awk '$0 == "frame 3561773338" { n = NR } END { print n + 0 }' "$log")
  await_after "$fln" 'comp 0 0 '
  abs 274 21239
  sleep 1
  hmp 'screendump .folder.ppm'
  apps_is .folder.ppm 0 0 '' 0 0 '' 0 0 '' 16 700 "$(dock_line 10)" 'inside the folder' 'folder:..,doc:one.txt' 0 ''
  lup=$(wc -l < "$log" | tr -d ' ')
  abs 31574 2124
  btn true
  btn false
  await_after "$lup" 'frame 1586168726'
  ufr=$(awk -v s="$lup" 'NR > s && $0 == "frame 1586168726" { print NR; exit }' "$log")
  await_after "$ufr" 'comp 0 0 '
  lrm=$(wc -l < "$log" | tr -d ' ')
  feed 'rm a/one.txt'
  await_after "$lrm" 'comp 0 0 '
  # ---- the notification center (emo-desktop M25, A25.3) ----
  #
  # The editor's `Ctrl+S` byte is its save: the buffer's rows onto the
  # volume, then the gate's verb 27. The editor's own quit is the wake
  # the shell's take rides — the desk loop's poll runs before the exit
  # is handled, so the card (the shell's toplevel, the card's own size)
  # presents and says its digest before the exit's dock and chrome
  # repaints. The card's rectangle folds to the hosted twin's card
  # digest. The bell's press opens the panel (the display's height
  # between the header and the dock), the card going with it; the
  # do-not-disturb row's press flips the flag and the panel repaints
  # with its word on; the second save, the door shut, records and shows
  # nothing — the panel's two rows are the record, and the card is not
  # painted again. The awaited counts are the sessions' own: the trio
  # beat above already said its `put a` and its exit.
  feed 'exec editor.elf'
  await_count 'desktop editor up' 2
  printf 'a' >&3
  await_count 'put a' 2
  printf '\023' >&3
  await_count 'save' 1
  printf '\021' >&3
  await_count 'desktop editor exit 0' 2
  await "frame $notify_card"
  await 'comp 1584 32'
  # the sprite parked off the card's rect — the model's eye folds the
  # window alone, the cursor plane's pixels beside it
  abs 274 21239
  sleep 1
  hmp 'screendump .card.ppm'
  notice_fold .card.ppm 1584 32 320 72 "$notify_card" 'card'
  abs 1433 364
  btn true
  btn false
  await "frame $notify_panel"
  await 'comp 1588 24'
  abs 274 21239
  sleep 1
  hmp 'screendump .panel.ppm'
  notice_fold .panel.ppm 1588 24 320 1016 "$notify_panel" 'panel'
  abs 29013 2427
  btn true
  btn false
  await "frame $notify_panel_dnd"
  await 'comp 1588 24'
  abs 274 21239
  sleep 1
  hmp 'screendump .dnd.ppm'
  notice_fold .dnd.ppm 1588 24 320 1016 "$notify_panel_dnd" 'panel, dnd on'
  feed 'exec editor.elf'
  await_count 'desktop editor up' 3
  printf 'a' >&3
  await_count 'put a' 3
  printf '\023' >&3
  await_count 'save' 2
  printf '\021' >&3
  await_count 'desktop editor exit 0' 3
  await "frame $notify_panel2"
  await 'comp 1588 24'
  abs 274 21239
  sleep 1
  hmp 'screendump .supp.ppm'
  notice_fold .supp.ppm 1588 24 320 1016 "$notify_panel2" 'panel, two rows'
  if [ "$(grep -caF -- "frame $notify_card" "$log")" -ne 1 ]; then
    echo "run.sh: the suppressed raise painted a card; the count is not 1" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  fi
  # the panel shuts: the toast comes back with the door
  abs 1433 364
  btn true
  btn false
  # the save's file goes before the run ends: the volume the second
  # boot mounts must be the one the goldens' beats left (the two
  # documents the launcher's view names), or the notification beats'
  # own trace would move the next boot's icons
  feed 'rm editor.txt'
  sleep 1
  spin_preempt
  # The counter command (T7.5, docs/ui.md): the machine's program —
  # the console renderer pass (T7.4) — begun from the prompt, the
  # full-boot golden's beat between the shell and the filesystem
  # roundtrip. The desktop spawns and parks at the wait; the first
  # frame is on the wire the moment the pass is spawned — no input
  # needed — then the keys, one byte at a time: `a` through update
  # into `count 001`, `b` back to `000`, `q` ending the pass, whose
  # exit answers the desktop's wait and brings the prompt back. The
  # frame rides the write verb whole; nothing echoes — the frame is
  # the answer. The `poweroff` fed after `q` queues behind it in the
  # console's ring: the child's read takes the `q` and quits, the
  # desktop's read takes the rest — the FIFO order is the whole
  # handoff, and the death rides the ring to a parent that never
  # waits for it twice.
  # The counter's session was the boot pass's own command (emo-desktop
  # M10); the desktop era refuses it — the loop's freeze the M38-era
  # guard names — and the session's road is the launcher's now, the
  # beats above. The machine's end (T-48): the default build opens the
  # terminal and types `poweroff` in its window — the corpus's command
  # now reaches the desktop's power-off verb (71), the focused window's
  # authority allowed, and the machine ends through the root's exit
  # route rather than the window closing. The dash-carrying volume's
  # session is dash's own (no `poweroff` command), so that leg keeps
  # the REPL's poweroff.
  local exitwire='poweroff'
  if [ "$dash_path" = no ]; then
    local tc_mount tc_seat nl0
    tc_mount=$(grep -caF -- 'comp 250 270' "$log" || true)
    tc_seat=$(grep -caF -- 'comp 250 130' "$log" || true)
    feed 'exec terminal.elf'
    await_count 'comp 250 270' $((tc_mount + 1))
    await_count 'comp 250 130' $((tc_seat + 1))
    sleep 0.3
    nl0=$(grep -caF -- 'type newline' "$log" || true)
    printf 'poweroff\n' >&3
    await_count 'type newline' $((nl0 + 1))
    exitwire='type newline'
  else
    feed 'poweroff'
  fi

  local exited=0
  for _ in $(seq 1 150); do
    if ! kill -0 "$qemu_pid" 2>/dev/null; then
      exited=1
      break
    fi
    sleep 0.1
  done

  if kill -0 "$qemu_pid" 2>/dev/null; then
    kill "$qemu_pid" 2>/dev/null || true
  fi
  wait "$qemu_pid" 2>/dev/null || true
  exec 3>&-

  cat "$log"

  if [ "$found" -ne 1 ]; then
    echo "run.sh: the tick proof's checksum never came" >&2
    exit 1
  fi
  if ! grep -qF -- 'Hello, EmoOS!' "$log"; then
    echo "run.sh: expected 'Hello, EmoOS!' in the serial output" >&2
    exit 1
  fi
  if [ "$(grep -c 'true' "$log" || true)" -lt 1 ]; then
    echo "run.sh: the tick verdict is missing; the tick is not running" >&2
    exit 1
  fi
  # The Sv39 line first (T6.1): mode 8 and the root the kernel built,
  # printed by the program after it compared the live satp against its
  # own table — the kernel is linked in the high half, so nothing after
  # the stub's first instructions could even run untranslated; the line
  # says the table running is the Emo-built one, not the stub's. Then
  # the block device's line (T7.1: the driver scanned the virtio-mmio
  # slots, negotiated the modern layout, built its queue on one
  # allocator block, and the capacity reads 2048 sectors — the 1 MiB
  # image below), then the display driver's two lines (T8.1: the
  # virtio-gpu on the blk_service's shape — the slot scan, the modern
  # negotiation, the control queue on one allocator block, the 2D path
  # whole: the resource created at the format the baseline decided, the
  # screen carve attached as the backing, scanout 0 pointed at it — and
  # the mode is the device's own answer, 1920x1080, never a constant),
  # then the root's flush smoke (`gpu flush ok`: the paint rode the
  # mode the driver answered, the device's transfer and flush both came
  # back OK — the pixels left the carve's physical bytes and reached
  # the display), then the filesystem's first mount line (T7.2: the
  # service read sector 0 through the driver, formatted the blank disk
  # on the first boot or found the volume on the second, wrote the
  # generation back, read the name table, rebuilt its free map), then
  # the five console deliveries, in request order, then the restarted
  # instance's mount line (the root wrote a file through the first
  # instance and stopped it; the runtime's death hook told the
  # supervisor, which spawned the next — the generation one higher,
  # the file counted: the mount table durable on the disk, the cache
  # rebuilt from it) and `fs restart ok` (the file read back through
  # the restarted instance, byte for byte), then the user image's proof
  # chain: staged, the U-mode greeting (T6.2: every byte out of U-mode
  # rides the gate — the pass's own table maps nothing else), the gate
  # line, the byte the read waited for, the filesystem roundtrip
  # through the gate (T7.2: a 600-byte file written and read back byte
  # for byte, a second file written and removed, the list naming two),
  # the misbehaving
  # child's line (the pids are the spawn order's: the pointer driver,
  # T8.11, is one more kernel process ahead of every user pass, so the
  # four offenders are 18 to 21 now), the supervisor's kill report (the faulting load is
  # the one the pass's own table maps nothing — the load page fault,
  # cause 13; the epc moves per build and is not asserted, but T6.4's
  # stval names the address and is asserted), then the runaway's line
  # and its allocator's exhaustion report (T5.1: the pass's own 64 KiB
  # arena, announced through the gate, the pid the spawn order fixes),
  # then the store-fault pass's line and its report (T6.4: a store
  # where the pass's own table maps nothing — the store page fault,
  # cause 15, the address named), then the reach pass's line and its
  # report (T6.5: a store at a kernel address, mapped without U — the
  # walk reaches the leaf and the permission fails, the same cause 15,
  # the kernel's high-half address named in full), then the good
  # child's line and the spawn/wait round trip answering after the
  # four deaths: the machine survived its offenders. Then the screen
  # carve's proof (T8.2): the machine's first full-screen pass — the
  # cells-page token poked, the spawn's kernel side handing the carve
  # into the child's table, the child's pattern painted across the
  # whole 4 MiB and read back through the kernel's half (`screen
  # 0x86c00000 ok`, the base asserted in full) — and the second screen
  # spawn refused, the carve handed once (`screen r5`, the resource
  # refusal's number). Then the desktop segment's verbs (T8.4):
  # `output 1920x1080` — the mode the device's own answer through verb
  # 11 — and `present ok`, the grant's commit through verb 10 (the
  # gate checked the carve's holder, the display service judged the
  # rect, the transfer and the flush completed before the line); the
  # input pass's `present r3` is the authorization table's edge, the
  # permission refusal a non-holder meets. Then the shell
  # (T7.3, docs/shell.md): the first prompt — the shell's line took the
  # foreground when the proof chain ended — and the counter command
  # (T7.5, docs/ui.md) starting the machine's program from it (T7.4's
  # console renderer pass): the title line, the count's 000, the
  # buttons row, `count 001` after the first key, the quit key ending
  # the pass (the second `count 000` unasserted — the first occurrence
  # already proves the frame), its exit answering the shell's wait and
  # the prompt back — the full-boot golden's beat: a user program
  # begun from the shell. The desktop era composes at once behind the
  # prompt (emo-desktop A12.1, T18.4): the wallpaper, the header, the
  # dock and the icons, the launcher's tiles the apps' door, and the
  # line's `desktop` word answers `already up`. Then the shell's
  # filesystem roundtrip: the
  # help line
  # (the twelve commands), the echo
  # command's echo, the list naming hello.txt, the boot file's bytes
  # read back through the gate (`cat boot.txt`; the file the kernel
  # root wrote through the first instance, read by a user program —
  # nothing staged by the test), the refusal after the remove
  # (`cat: no such file`), the unknown word naming itself — the
  # machine's foreground answering, every byte through the gate. Then
  # the DMA
  # proof at the machine's end (T6.5): after everything this boot
  # took, split, and gave back, the allocator still answers one whole
  # 64 KiB block — block-aligned, one pattern word per frame, every
  # one read back — and returns it. Last, the frame allocator's
  # account at the root's exit (T5.3): fifty-three blocks taken — the
  # kernel's page tables' block (T6.1), the fourteen green spawns'
  # arenas (the five services', the compositor supervisor's, the
  # compositor's two instances', the supervisor's, the filesystem's
  # two instances', and the four readers'), the filesystem's cache
  # block (the supervisor's, held across the instances) and the root's
  # scratch block for its proof, a stack and an arena for each of the
  # eleven user passes (the screen pass's, the input pass's, and the
  # window pass's, T8.2, T8.3, and T8.5, beside the six, and the two
  # clients', A9.2), the
  # eleven blocks the per-process tables' frames split (the store-fault
  # pass's frames from the splits' leftovers, the reach pass's table
  # splitting the fifth, the counter pass's the sixth, the screen
  # pass's the seventh, the input pass's the eighth, the window pass's
  # the ninth, the clients' the tenth and the eleventh), the window
  # buffer's four-block run (T8.5, taken at
  # win_new and given back at its win_close), the clients' two (A9.2:
  # each spawn's arena and table and each win_new's run, the dead
  # one's every block back through the compositor's reclaim, the
  # reborn one's through its close), the desktop's own surfaces
  # (emo-desktop A13: the wallpaper's 48-block run and the header
  # bar's two, held for the machine's life beside the dock's three),
  # the spinner's exec (T8.21: the
  # image's 99-block run, the spawn's four-block arena run, the stack,
  # and the file's scratch all home at the exit — the handoff page the
  # exec's documented leak, a frame never rejoins its block, the +1
  # held), the counter's second exec (emo-desktop M27, A27.3: the
  # workspace beats' own launch, the same shape all home at its exit,
  # the handoff page's +1 held with the first's), the lock face's run
  # (emo-desktop M28: the full-screen panel's 127-block run taken at
  # the lock and home at the lift, beside the search face's smaller
  # one at its opens and closes) and the counter's third exec (the
  # launcher's own launch, the handoff's +1 held with the other two's),
  # the DMA check's block,
  # and the block driver's
  # queue block (T7.1) beside the display driver's (T8.1), the input
  # driver's (T8.3) and the pointer driver's (T8.11 — its two-block
  # arena run and its queue block are the three the count grew by),
  # each held
  # for the service's life like the services' arenas — and
  # thirty given back, twelve of them the clients' (A9.2) — the four readers' arenas at
  # their deaths, the first filesystem instance's arena at its stop,
  # the first compositor instance's arena at its stop (T8.6's restart
  # proof), the root's scratch block after its proof, both blocks of
  # each user pass at its kill or exit (the counter pass's, the screen
  # pass's, the input pass's, and the window pass's at their clean
  # exits, and the clients': the dead one's to the fault's reap and
  # the compositor's reclaim, the reborn one's to its exit), the
  # spinner's run and stack at its exit, the counter's second and
  # third execs' runs and stacks at their exits, the lock face's run
  # at the lift, the search face's at its closes, the
  # window buffer's run at its close, and the DMA check's
  # block home; the services, the supervisors, the live filesystem and
  # compositor instances, every table, the cache block, and the queues
  # keep theirs. The byte offsets are the serial order.
  local prev=0 pos line
  # The dash-carrying volume (T-45's ride): the serial's install train
  # named dash.elf — the default build's does not — and its two extra
  # files (dash.elf and its acceptance script) move the proof's list
  # and the two mounts, and the terminal's child session leaves its
  # forks' frames in the ledger (T-46's terminal image geometry moved
  # T-45's pair, and the T-47 round's terminal beats add ten balanced
  # takes and returns). The default build
  # keeps its own mounts and list, its ledger net the one below.
  local dm1="$mount1" dm2="$mount2" dfsls='fs ls 13' dnet=489
  if [ "$dash_path" = yes ]; then
    dm1='fs gen 3 files 15'
    dm2='fs gen 4 files 15'
    dfsls='fs ls 15'
    dnet=295
  fi
  # The search for each line starts past the previous match's byte (the
  # frames' checks' rule): a line the wire says twice — the desk pass's
  # beta window and the duo's counter both mounted where the old mode's
  # center put them ('comp 576 384' twice) — is two beats, each in its
  # era's place; A14.3's centered places split the pair.
  # The ledger's gross pair re-pinned for HEAD's block sizes (T-14's
  # numeric/string claims changed the arena carve cadence; '3038 2747'
  # was the Dec 12 compiler's pair): the pre-T-46 pair was '3054 2763'
  # (live net 291). The default build's in-place exec child (the
  # `pipechild` beat) adds 39 takes and 38 returns (net +1), so the
  # pre-T-47 pair was '3093 2801' (net 292); the T-47 round's caret,
  # scrollback and wheel beats add eight balanced takes and returns,
  # so the pre-T-48 pair was '3101 2809' (net 292). The T-48 round's
  # terminal-window poweroff leaves the second terminal launch, its
  # window and its session live at the machine's end — the taken
  # count grows by 215 and the given by 18, net 489 — so the pair was
  # '3316 2827'. The struct and class compiler rounds grow every Emo
  # image's code (the apps +31 KiB each, the user image +40 KiB, the
  # spinner doubled) without moving a pinned digest or beat; the pair
  # moves one balanced take and give, net 489 still. The moved pair
  # is a single-frame take and give the host's wake pacing decides,
  # not the program's own account — the same binary answers '3316
  # 2827' and '3317 2828' in different regimes, and a dead forty-byte
  # kernel edit flips it the same way — so the literal pair retired
  # for the net: the leak detector's own number, the same in every
  # regime, and the check below asserts it in the account's place.
  for line in 'sv39 8 0x8' 'blk 16384 ready' 'gpu 1920x1080 ready' 'input ready' 'pointer ready' 'gpu flush ok' 'gpu 1920x1080 ready' 'gpu restart ok' "$dm1" '0:97' '1:98' '2:99' '3:100' '4:101' "$dm2" 'fs restart ok' 'user: staged' 'U-MODE 500500' 'gate 500500 w0 r2' 'echo 88' 'fs rw ok' "$dfsls" 'doomed' 'user fault 21 cause 13' 'addr 0x80000000' 'greedy' 'user heap 22 gone' 'smash' 'user fault 23 cause 15' 'addr 0x40000000' 'reach' 'user fault 24 cause 15' 'addr 0xffffffc080200000' 'born' 'wait 7' 'output 1920x1080' 'present ok' 'byte 97' 'byte 98' 'byte 113' 'screen 0x86800000 ok' 'screen r5' 'keys?' 'key 1 16 1' 'byte 75' 'move 0 16384' 'move 1 16384' 'present r3' 'close r4' 'win 1' 'present r4' 'role toplevel r4' 'win ok' 'win sum 2803875840' 'format 0 ok' 'format 1 r4' 'scale 1 ok' 'scale 2 ok' 'scale 0 r4' 'shape 10 16 ok' 'shape r4' 'protocol 1' 'comp 0 0 765722774' 'win shown' 'comp 48 32 879805928' 'popup up' 'comp 400 32 4030835270' 'sub up' 'parent panel r4' 'comp 0 1048 3014083584' 'panel up' 'parent gone r4' 'resize role r4' 'win moved' 'comp 16 32 2015241062' 'win focused' 'comp 16 32 ' 'resize 576 160 ok' 'resize map ok' 'comp 16 32 ' 'resize shown' 'resize event 576 160' 'resize r4' 'comp 16 32 ' 'resize 512 128 ok' 'resize map ok' 'comp 16 32 ' 'resize shown' 'popup closed' 'sub closed' 'panel closed' 'win closed' 'win 0' 'comp 96 320 168531364' 'client up 5' 'user fault 29 cause 15' 'addr 0x20000000' 'comp reclaim 29' 'comp 512 320 129906084' 'client up 6' 'client back' 'desk range 32767 32767' 'desk a 7' 'desk b 8' 'comp 64 128' 'comp 576 384' 'desk focus 7' 'desk key 7 1' 'desk focus 8' 'desk drag 8 96 160' 'desk drag 8 576 384' 'desk key 8 1' 'desk b 10' 'comp 64 128' 'desk assign a 1' 'desk word 768' 'comp 0 0' 'desk word 769' 'comp 64 128' 'desk assign a 0' 'desk word 257' 'comp 0 0' 'desk word 256' 'desk 0' ' _____                   ' $'\033[36m   ____     ____  ' 'emo-os>' 'clock ' 'comp 0 0 884125748' 'desktop icons 2' 'comp 0 0' 'comp 0 1040' 'desktop counter up' 'comp 0 1040' 'comp 0 0' 'comp 768 476' 'add 1' 'sub 0' 'desktop files up' 'comp 0 1040' 'comp 0 0' 'comp 374 238' 'sel files.emo' 'open files.emo' 'desktop editor up' 'comp 0 1040' 'comp 0 0' 'comp 374 476' 'put a' 'newline' 'put b' 'shortcut desk 1' 'shortcut desk 0' 'comp 868 590' 'comp 768 476' 'comp 772 500' 'comp 0 212' 'comp 4 236' 'comp 768 476' 'desktop counter exit 0' 'comp 0 1040' 'comp 0 0' 'desktop files exit 0' 'comp 0 1040' 'comp 0 0' 'desktop editor exit 0' 'comp 0 1040' 'comp 0 0' 'desk 1' 'comp 0 0' 'desktop counter up' 'comp 0 1040' 'desk 513' 'comp 0 0' 'desk 514' 'comp 0 0' 'comp 768 476' 'desktop counter exit 0' 'comp 0 1040' 'desk 1' 'comp 0 0' 'desk 0' 'comp 0 0' 'comp 1636 32' 'comp 0 0' 'comp 0 0' 'commands: help echo ls cat write rm counter exec passwd lock poweroff' 'echo repl answers' 'hello.txt' 'comp 0 0' 'EmoOS boots from disk' 'comp 0 0' 'cat: no such file' 'bogus: unknown command' 'exec: bad argument' 'desktop: no such file' 'comp 0 0' 'comp 0 0' 'comp 0 0' 'comp 0 0' 'desktop editor up' 'put a' 'save' 'desktop editor exit 0' "frame $notify_panel" "frame $notify_panel_dnd" 'desktop editor up' 'put a' 'save' 'desktop editor exit 0' "frame $notify_panel2" 'spin still' 'spin done' "$exitwire" 'dma 0xffffffc08'; do
    pos=$(grep -aboF -- "$line" "$log" | cut -d: -f1 | awk -v p="$prev" '$1 > p { print; exit }' || true)
    if [ -z "$pos" ]; then
      echo "run.sh: the console never delivered '$line' after byte $prev; a reader's byte is lost" >&2
      exit 1
    fi
    prev=$pos
  done
  # The ledger's account (T18.3), the machine's last line: placed
  # after the dma proof's line and judged by its net — the leak
  # detector's own number, the same in every host regime. The literal
  # pair was the host's to jiggle (one balanced take-and-give rides
  # the wake pacing; 2026-12-30's probe watched the same binary
  # answer '3316 2827' and '3317 2828'), so the net is what this
  # check pins — 489 the default build's, the dash volume's the
  # forks' smaller one. The ui-core batch after the first 489 pin (the
  # class objects, the scene's corner/dash/picture/stream fields,
  # Sub's url) grew every desktop app's image ~13 KiB — the terminal
  # 1169488→1183232, spin and chello untouched — and the teardown
  # reaped one frame more: the 2027-01-01 runs answered 3322 2834
  # (net 488). The riscv64 `is` tag/kind guard then gave each
  # `is` site the receiver-kind check before reading offset 8 (an
  # immediate `P.none` faulted on address 0x8, and an Int64 cell
  # could read as an id): four apps' images crossed one page each
  # (counter 1112752→1116848, files 1112688→1116784, editor
  # 1119168→1123264, terminal 1183232→1187328, +4096 each), moving
  # the pair to 3330 2841 — net 489 again, every frame digest and
  # every other beat green through the walk.
  local acct acct_pos dma_pos taken given net
  acct=$(grep '^frames ' "$log" | tail -1)
  acct_pos=$(grep -abo '^frames ' "$log" | tail -1 | cut -d: -f1)
  dma_pos=$(grep -aboF -- 'dma 0xffffffc08' "$log" | tail -1 | cut -d: -f1)
  if [ -z "$acct" ] || [ -z "$acct_pos" ] || [ "$acct_pos" -le "$dma_pos" ]; then
    echo "run.sh: the ledger's account never landed after the dma proof" >&2
    exit 1
  fi
  taken=${acct#frames }; taken=${taken%% *}
  given=${acct##* }
  net=$((taken - given))
  if [ "$net" -ne "$dnet" ]; then
    echo "run.sh: the ledger's net is $net; the account's own is $dnet" >&2
    exit 1
  fi
  # The disk ELFs' install lines (emo-desktop A11.1): the four images,
  # the C door's first program (EmoOS plan B, M0), the wallpaper's
  # art (emo-desktop M31, A31.1) and the photo wallpapers' EMOWALL2
  # files (the picker's candidates) named on the wire
  # between the console deliveries and the restart's mount —
  # `installed <name> <size>` on the boot that formats (the machine
  # writes its own apps onto the blank volume), `kept <name>
  # <size>` on the boot that finds the volume (the size the name table
  # holds, the disk's copy whole). The sizes are the build's, so the
  # lines are matched by their shape and placed, never by literal.
  local rstart rpos m2pos appname appnames
  rstart=$(grep -aboF -- '4:101' "$log" | head -1 | cut -d: -f1)
  m2pos=$(grep -aboF -- "$dm2" "$log" | head -1 | cut -d: -f1)
  appnames='counter.elf files.elf editor.elf spin.elf chello.elf wallpaper.rle beijing.rle beijing.thumb.rle dark-road.rle dark-road.thumb.rle'
  if [ "$dash_path" = yes ]; then
    appnames='counter.elf files.elf editor.elf spin.elf chello.elf dash.elf dash-test.sh wallpaper.rle beijing.rle beijing.thumb.rle dark-road.rle dark-road.thumb.rle'
  fi
  for appname in $appnames; do
    rpos=$(grep -aboE -- "^\"?$inst $appname [0-9]+\"?$" "$log" | cut -d: -f1 | awk -v p="$rstart" '$1 > p { print; exit }' || true)
    if [ -z "$rpos" ]; then
      echo "run.sh: the install never said '$inst $appname <size>' after byte $rstart" >&2
      exit 1
    fi
    if [ "$rpos" -gt "$m2pos" ]; then
      echo "run.sh: '$inst $appname' arrived after the restart's mount" >&2
      exit 1
    fi
    rstart=$rpos
  done
  # The exec's load lines (emo-desktop A11.1): the process service's
  # `image <bytes> <blocks>` as each disk ELF comes off the volume —
  # one per launch, the size the file on the disk carries. The shape
  # and the place, never a literal: each between its era's start and
  # the app's first frame. The searches carry no line anchors: the
  # desktop's REPL echoes share the serial with the launches, an
  # `image` line riding the prompt's own (emo-desktop A12.1).
  image_line_between() {
    local a="$1" b="$2" apos bpos ipos
    apos=$(grep -aboF -- "$a" "$log" | head -1 | cut -d: -f1)
    bpos=$(grep -aboE -- "$b" "$log" | head -1 | cut -d: -f1)
    ipos=$(grep -aboE -- 'image [0-9]+ bytes, [0-9]+ blocks' "$log" | cut -d: -f1 | awk -v p="$apos" '$1 > p { print; exit }' || true)
    if [ -z "$ipos" ]; then
      echo "run.sh: no 'image' line came after '$a'" >&2
      exit 1
    fi
    if [ "$ipos" -gt "$bpos" ]; then
      echo "run.sh: the 'image' line arrived after '$b'" >&2
      exit 1
    fi
  }
  image_line_between 'desk 0' "frame $(app_line 1)"
  image_line_between "frame $(app_line 1)" "frame $(app_line 4)"
  image_line_between "frame $(app_line 6)" "frame $(app_line 7)"
  # The frame callback's line (emo-desktop A9.3): the win pass's answer
  # to its park — the composition the client's frame rode, so the line
  # is the callback's proof. Its order against the dying client's lines
  # is the scheduler's (the reply wakes both), so it is placed here,
  # not in the list above: after the park's marker, before the era's
  # end.
  cbstart=$(grep -aboF -- 'win 0' "$log" | head -1 | cut -d: -f1)
  cbend=$(grep -aboF -- 'client back' "$log" | head -1 | cut -d: -f1)
  cbpos=$(grep -aboF -- 'cb ok' "$log" | head -1 | cut -d: -f1 || true)
  if [ -z "$cbpos" ]; then
    echo "run.sh: the console never delivered 'cb ok'; the frame callback never answered" >&2
    exit 1
  fi
  if [ "$cbpos" -lt "$cbstart" ] || [ "$cbpos" -gt "$cbend" ]; then
    echo "run.sh: 'cb ok' arrived outside its era (after byte $cbstart, before byte $cbend)" >&2
    exit 1
  fi
  # The loop's frames (emo-desktop A7.2, A7.3, A8.3): the pass's own
  # digest of the carve at every present, whole lines, in the corpus's
  # order — the four of `$frame_expected`, never a literal of this
  # file's, so the metal asserts the corpus leg's file directly. The
  # first lies between the mode's line and the first present's (the
  # mount's frame, before any key); each later one after the one before
  # it — the second and the fourth are the same number, the counter at
  # one both times, so the search for each starts past the last — and
  # the last before the carve's read-back, which is the loop's end.
  local fprev=-1 fpos opos ppos spos d
  opos=$(grep -aboF -- 'output 1920x1080' "$log" | head -1 | cut -d: -f1)
  ppos=$(grep -aboF -- 'present ok' "$log" | head -1 | cut -d: -f1)
  spos=$(grep -aboF -- 'screen 0x86800000 ok' "$log" | head -1 | cut -d: -f1)
  for d in $frame_digests; do
    fpos=$(grep -aboE -- "^frame $d\$" "$log" | cut -d: -f1 | awk -v p="$fprev" '$1 > p { print; exit }' || true)
    if [ -z "$fpos" ]; then
      echo "run.sh: the screen pass never delivered 'frame $d' after byte $fprev (the corpus's frames, $frame_expected)" >&2
      exit 1
    fi
    if [ "$fprev" -lt 0 ] && { [ "$fpos" -lt "$opos" ] || [ "$fpos" -gt "$ppos" ]; }; then
      echo "run.sh: 'frame $d' arrived out of order" >&2
      exit 1
    fi
    fprev=$fpos
  done
  if [ "$fprev" -gt "$spos" ]; then
    echo "run.sh: the loop's last frame arrived after the carve's read-back" >&2
    exit 1
  fi
  if [ "$(grep -c '^present ok$' "$log" || true)" -ne 4 ]; then
    echo "run.sh: expected the loop's four presents, one per frame" >&2
    exit 1
  fi
  # The windows' frames (emo-desktop A9.1): the desk pass's own digest
  # of each window's buffer at every present, whole lines, in the
  # corpus's order — the nine of `$win_expected`, never a literal of
  # this file's. The first lies after the window pass's exit and the
  # last before the desk pass's; a frame presented twice is two lines,
  # so the search for each starts past the last; and a window's present
  # says no `present ok` — the count above stays the loop's.
  local wprev wstart wend
  wstart=$(grep -aboF -- 'win 0' "$log" | head -1 | cut -d: -f1)
  wend=$(grep -aboF -- 'desk 0' "$log" | head -1 | cut -d: -f1)
  wprev=$wstart
  for d in $win_digests; do
    fpos=$(grep -aboE -- "^frame $d\$" "$log" | cut -d: -f1 | awk -v p="$wprev" '$1 > p { print; exit }' || true)
    if [ -z "$fpos" ]; then
      echo "run.sh: the desk pass never delivered 'frame $d' after byte $wprev (the corpus's windows, $win_expected)" >&2
      exit 1
    fi
    wprev=$fpos
  done
  if [ "$wprev" -gt "$wend" ]; then
    echo "run.sh: the windows' last frame arrived after the desk pass's exit" >&2
    exit 1
  fi
  # The dock's frames (emo-desktop A10.2): the desk era's three — none
  # focused, alpha's tile lit, beta's — in the corpus's order,
  # interleaved with the windows' (the search for each starts past the
  # last, seeded past the desk era's first line), the last before the
  # desk pass's exit. The launcher's eight (emo-desktop A12.1) are the
  # desktop era's, checked after it: the empty strip, the residency's
  # way up (the counter's dot, two, all three), the quits' way down,
  # the empty strip again, and the terminal's own dot at the fourth app
  # tile (T-49) — the last before the REPL's help line.
  local dprev dpos dstart
  dstart=$(grep -aboF -- 'desk range 32767 32767' "$log" | head -1 | cut -d: -f1)
  dprev=$dstart
  for d in $desk_dock_digests; do
    dpos=$(grep -aboE -- "^frame $d\$" "$log" | cut -d: -f1 | awk -v p="$dprev" '$1 > p { print; exit }' || true)
    if [ -z "$dpos" ]; then
      echo "run.sh: the desk pass never delivered 'frame $d' after byte $dprev (the corpus's dock, $dock_expected)" >&2
      exit 1
    fi
    dprev=$dpos
  done
  if [ "$dprev" -gt "$wend" ]; then
    echo "run.sh: the dock's last frame arrived after the desk pass's exit" >&2
    exit 1
  fi
  local xprev xpos xstart xend
  xstart=$(grep -aboF -- 'desk 0' "$log" | head -1 | cut -d: -f1)
  xprev=$xstart
  xend=$(grep -aboF -- 'commands: help echo ls cat write rm counter exec passwd lock poweroff' "$log" | head -1 | cut -d: -f1)
  for d in $desktop_dock_digests; do
    xpos=$(grep -aboF -- "frame $d" "$log" | cut -d: -f1 | awk -v p="$xprev" '$1 > p { print; exit }' || true)
    if [ -z "$xpos" ]; then
      echo "run.sh: the launcher never delivered 'frame $d' after byte $xprev (the corpus's dock, $dock_expected)" >&2
      exit 1
    fi
    xprev=$xpos
  done
  if [ "$xprev" -gt "$xend" ]; then
    echo "run.sh: the launcher's last dock frame arrived after the REPL's help" >&2
    exit 1
  fi
  # The apps' frames (emo-desktop A10.3): the three passes' own digests
  # of their windows' buffers at every present, whole lines, in the
  # corpus's order — the ten of `$apps_expected`, never a literal of
  # this file's. The first lies after the desk pass's exit and the last
  # before the terminal's second era's quit (`terminal down`, M38's
  # session — the corpus's thirty-first frame, the mount, both eras
  # present and the last era's the anchor's); the corpus's last five
  # are the hosted script's own session (`type h`, M38's golden) the
  # metal's terminal never runs — the session's section pins the
  # metal's own fold (`term_digest`), so the sweep stops at the mount.
  # A frame presented twice is two lines (the counter's sub returns
  # its mount's frame), so the search for each starts past the last; a
  # window's present says no `present ok` — the count above stays the
  # loop's. No line anchors, the image lines' own reason: the REPL's
  # echo can share the line a frame rides (emo-desktop A12.1).
  local aprev astart aend
  astart=$(grep -aboF -- 'desk 0' "$log" | head -1 | cut -d: -f1)
  aend=$(grep -aboF -- 'terminal down' "$log" | tail -1 | cut -d: -f1)
  aprev=$astart
  for d in $(echo "$apps_digests" | sed -n '1,31p'); do
    fpos=$(grep -aboF -- "frame $d" "$log" | cut -d: -f1 | awk -v p="$aprev" '$1 > p { print; exit }' || true)
    if [ -z "$fpos" ]; then
      echo "run.sh: the apps never delivered 'frame $d' after byte $aprev (the corpus's apps, $apps_expected)" >&2
      exit 1
    fi
    aprev=$fpos
  done
  if [ "$aprev" -gt "$aend" ]; then
    echo "run.sh: the apps' last frame arrived after the terminal's quit" >&2
    exit 1
  fi
  # The cursor plane's line (T8.11): the compositor's one `pointer`
  # line — the hotspot at the display's center, the position the beat's
  # mouse_move named scaled to the mode — after the byte the input pass
  # read and before the window pass began: its order against the pass's
  # own `move` lines is the scheduler's, so it is placed here, not in
  # the list above.
  local qpos bpos wpos
  qpos=$(grep -aboF -- 'pointer 960 540' "$log" | head -1 | cut -d: -f1 || true)
  if [ -z "$qpos" ]; then
    echo "run.sh: the compositor never delivered 'pointer 960 540'" >&2
    exit 1
  fi
  bpos=$(grep -aboF -- 'byte 75' "$log" | head -1 | cut -d: -f1)
  wpos=$(grep -aboF -- 'win 1' "$log" | head -1 | cut -d: -f1)
  if [ "$qpos" -lt "$bpos" ] || [ "$qpos" -gt "$wpos" ]; then
    echo "run.sh: 'pointer 960 540' arrived out of order" >&2
    exit 1
  fi
  if [ "$(grep -c '^pointer ' "$log" || true)" -ne 2 ]; then
    echo "run.sh: expected the plane's one 'pointer' line beside 'pointer ready'" >&2
    exit 1
  fi
  # The shell's write, proven by the list that followed it: the second
  # `ls` answered `note.txt` on the line right after `hello.txt` — a
  # pair the write's own echo cannot produce (the first `ls` ran
  # before the write, so the line after its `hello.txt` is the
  # prompt). The check runs here, after the poweroff, because by then
  # both lists are on the wire.
  if ! grep -A1 '^hello.txt$' "$log" | grep -q '^note.txt$'; then
    echo "run.sh: the shell's write never made the list" >&2
    exit 1
  fi
  # the disk ELFs in the shell's list (emo-desktop A11.1): the volume's
  # five images named beside the boot file and hello's — the C door's
  # first program among them — and the wallpaper's art between them
  # (emo-desktop M31, A31.1, the install train's own order) — the ls's
  # own order, whole lines
  for f in files.elf editor.elf spin.elf chello.elf wallpaper.rle \
    beijing.rle beijing.thumb.rle dark-road.rle dark-road.thumb.rle \
    boot.txt hello.txt; do
    if ! grep -A16 '^counter.elf$' "$log" | grep -q "^$f\$"; then
      echo "run.sh: the shell's list never named $f beside counter.elf" >&2
      exit 1
    fi
  done
  # The DMA proof's line, whole: the block the allocator answered at the
  # machine's end was block-aligned (the tail 0000) and named by its
  # kernel alias. The fragments above pin the line's place — its start
  # only, because the screen carve's line (T8.2) ends the same way —
  # this pins the tail.
  if ! grep -qE '^dma 0x[0-9a-f]+0000 ok$' "$log"; then
    echo "run.sh: the dma proof's block was not block-aligned" >&2
    exit 1
  fi
  # The screen carve's line, whole (T8.2): the base is the carve's
  # physical address, asserted in full — stable across builds, unlike
  # the dma block's.
  if ! grep -qE '^screen 0x86800000 ok$' "$log"; then
    echo "run.sh: the screen carve's line is not the carve's base" >&2
    exit 1
  fi
  # The format happens exactly once, on the blank disk: the first boot's
  # first mount says so before its mount line; the second boot's never
  # does — the volume the first boot left is what it mounts.
  local formatted
  formatted=$(grep -c 'fs formatted' "$log" || true)
  if [ "$formatted" -ne "$formats" ]; then
    echo "run.sh: expected 'fs formatted' $formats time(s), saw $formatted" >&2
    exit 1
  fi
  if [ "$exited" -ne 1 ]; then
    echo "run.sh: QEMU did not exit on its own; the SBI poweroff is gone" >&2
    exit 1
  fi

  local ecalls
  ecalls=$(grep -c 'supervisor_ecall' "$log.trace" || true)
  if [ "$mode" = legacy ]; then
    # The SBI set_timer fallback: one ecall per re-arm, one for the
    # poweroff — many, and every one of them the tick working.
    if [ "$ecalls" -le 1 ]; then
      echo "run.sh: expected the SBI set_timer rearms, saw $ecalls ecalls" >&2
      exit 1
    fi
  else
    # The sstc transport: stimecmp writes need no ecall; the boot's
    # only one is the poweroff.
    if [ "$ecalls" -ne 1 ]; then
      echo "run.sh: expected exactly 1 ecall (the SBI poweroff), saw $ecalls" >&2
      exit 1
    fi
  fi
}

# The SBI fallback drives the tick when the CPU has no Sstc to delegate.
# The first boot is the plain boot on a blank disk: the filesystem formats
# it, the kernel installs its apps and the boot file (ten files after the
# restart's mount), and the host adds hello.txt as the eleventh. The leg
# proves tick ticks and preemption under SBI set_timer; the full proof
# choreography runs once on the sstc leg.
boot 'rv64,sstc=false' legacy '.qemu.log' 'fs gen 1 files 0' 'fs gen 2 files 12' 1 installed
echo "run.sh: legacy SBI set_timer ticks: tick proof, fs format, install, fs restart, shell roundtrip, spinner preemption, dma, SBI set_timer ecalls"
# The stimecmp transport when it does. The second boot is the proof
# boot: it meets the eleven-file volume the first left, keeps the
# images (`kept` naming each), formats nothing (the mount table came off
# the disk), and runs the full GUI, desktop, corpus and ledger goldens.
boot 'rv64,sstc=true' sstc '.qemu-sstc.log' 'fs gen 3 files 13' 'fs gen 4 files 13' 0 kept
echo "run.sh: sstc stimecmp ticks: greeting, sv39, proof, fs mount, install kept, console, gpu, input, pointer, fs restart, user, fs roundtrip, kill, screen, frame, keys, pointer plane, win, comp restart, desk, desktop, exits, spinner, frames, self-exit, 1 ecall"
