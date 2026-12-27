#!/usr/bin/env bash
# The ten-minute soak (EmoOS T18.3): the plain boot's desktop era under
# the QEMU beats — the launcher's search launching the counter and the
# editor, the editing kernel's keys and the clipboard's chords, the
# calendar, the pager's slides, the notification panel — under both
# timer transports (the SBI set_timer fallback, then the sstc
# stimecmp), each for SOAK_MINUTES (10). The gate is the machine's own
# health: no `user heap ... gone` past the era's start, no beat the
# wire never answered (the wedge), the machine's self-exit on
# `poweroff`, and the frame allocator's ledger flat past the documented
# hold — one block per exec's handoff page, two execs a cycle, nothing
# else kept.
#
# The keys ride two lanes on purpose: the desktop's own line (the
# launcher's search, the shell's commands) reads the serial's bytes,
# and the applications read the merged stream's device half — the
# beats type at the launcher and command the shell through the serial,
# and drive the apps through the monitor's sendkey, the device events
# the focus serves. The ride's desktop era is the proof of both.
#
# The images are not built here: this gate refuses a stale or missing
# pair and names the build (start.sh's), the way run.sh does.
set -u

cd "$(dirname "$0")"

user_elf='hello.elf'
elf='main.elf'
MINUTES=${SOAK_MINUTES:-10}

if [ ! -f "$elf" ] || [ ! -f "$user_elf" ]; then
  echo "soak.sh: the images are missing; build them first — start.sh does it" >&2
  exit 1
fi

# The stale refusal (the boot race's own lesson: a soak riding an old
# image proves nothing): every source the images embed must be older
# than both.
for f in main.emo gate.emo frames.emo sv39.emo space.emo fs.emo exec.emo \
         pipe.emo sig.emo notify.emo user.emo runtime.S trap.S sv39.S user.S \
         link.ld hello/main.emo hello/shell.emo hello/console_ui.emo \
         hello/package.emo wallpaper.rle wallpapers/beijing.rle \
         wallpapers/dark-road.rle wallpapers/beijing.thumb.rle \
         wallpapers/dark-road.thumb.rle \
         ../emo-desktop/fb/apps/counter/main.emo \
         ../emo-desktop/fb/apps/files/main.emo \
         ../emo-desktop/fb/apps/editor/main.emo \
         ../emo-desktop/fb/apps/spin/main.emo \
         ../emo-desktop/fb/apps/terminal/main.emo; do
  if [ -e "$f" ] && [ "$f" -nt "$elf" ]; then
    echo "soak.sh: $f is newer than $elf — rebuild the images (start.sh's build) first" >&2
    exit 1
  fi
done
if [ ! -f counter.elf ] || [ ! -f editor.elf ] || [ ! -f terminal.elf ]; then
  echo "soak.sh: the apps' images are missing (counter.elf, editor.elf, terminal.elf); build them first" >&2
  exit 1
fi
if [ "$user_elf" -nt "$elf" ]; then
  echo "soak.sh: $user_elf is newer than $elf — the kernel embeds the user image; rebuild both (start.sh's build)" >&2
  exit 1
fi

# The block device's backing (T7.1): a raw 4 MiB image, written zero
# before the first boot — the first soak formats and installs, the
# second mounts the volume the first left, the ride's own story.
img='.blk.img'
dd if=/dev/zero of="$img" bs=8388608 count=1 status=none

soak() {
  local cpu="$1" mode="$2" log="$3"
  local fifo mon qmp
  fifo=$(mktemp -u /tmp/emoos-serial.XXXXXX)
  mkfifo "$fifo"
  mon=$(mktemp -u /tmp/emoos-mon.XXXXXX)
  qmp=$(mktemp -u /tmp/emoos-qmp.XXXXXX)

  : > "$log"
  : > "$log.trace"

  qemu-system-riscv64 -machine virt -nographic -display none -d int -cpu "$cpu" \
    -global virtio-mmio.force-legacy=false \
    -drive file="$img",format=raw,if=none,id=emoos-blk \
    -device virtio-blk-device,drive=emoos-blk \
    -device virtio-gpu-device,xres=1920,yres=1080 \
    -device virtio-keyboard-device \
    -device virtio-tablet-device \
    -monitor unix:"$mon",server,nowait \
    -qmp unix:"$qmp",server,nowait \
    -kernel "$elf" <"$fifo" >"$log" 2>"$log.trace" &
  local qemu_pid=$!
  exec 3>"$fifo"

  feed() {
    local s="$1" i=0
    while [ "$i" -lt "${#s}" ]; do
      printf '%s' "${s:i:12}" >&3
      sleep 0.05
      i=$((i + 12))
    done
    printf '\n' >&3
  }

  MARK=0
  mark() {
    MARK=$(wc -c < "$log")
  }
  await_after() {
    local pat="$1" n
    for n in $(seq 1 300); do
      if tail -c +$((MARK + 1)) "$log" 2>/dev/null | grep -qF -- "$pat"; then
        return 0
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    echo "soak.sh: the machine never delivered '$pat' after byte $MARK — the wedge, or the wire's loss" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  }
  await_count() {
    local pat="$1" want="$2" n got
    for n in $(seq 1 300); do
      got=$(grep -caF -- "$pat" "$log" 2>/dev/null || true)
      if [ "${got:-0}" -ge "$want" ]; then
        return 0
      fi
      kill -0 "$qemu_pid" 2>/dev/null || break
      sleep 0.1
    done
    echo "soak.sh: the machine never delivered '$pat' x$want (whole log) — the wedge, or the wire's loss" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  }

  hmp() {
    python3 - "$mon" "$1" <<'PYEOF'
import socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
time.sleep(0.3)
try:
    s.recv(4096)
except OSError:
    pass
s.sendall((sys.argv[2] + "\n").encode())
time.sleep(0.5)
try:
    s.recv(4096)
except OSError:
    pass
s.close()
PYEOF
  }

  qmp() {
    python3 - "$qmp" "$1" <<'PYEOF'
import json, socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
f = s.makefile('rw')
s.connect(sys.argv[1])
f.readline()
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n")
f.flush()
f.readline()
f.write(sys.argv[2] + "\n")
f.flush()
answer = json.loads(f.readline())
if "error" in answer:
    sys.exit(f"soak.sh: QMP refused {sys.argv[2]}: {answer['error']}")
s.close()
PYEOF
  }
  abs() {
    qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"abs","data":{"axis":"x","value":'"$1"'}},{"type":"abs","data":{"axis":"y","value":'"$2"'}}]}}'
  }
  btn() {
    qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"btn","data":{"down":'"$1"',"button":"left"}}]}}'
  }
  press() {
    abs "$1" "$2"
    btn true
    btn false
  }

  # The desktop era's start: the launcher's catalog names the installed
  # apps only once the filesystem's install is behind it, and the dock's
  # present means the chrome composed. The count is the volume's own (the
  # images the boot found beside start.sh), so the beat is the line's
  # shape. From the catalog's byte on, the log is the soak's: the
  # heap-gone watcher and the ledger's parse both read from here.
  local era_start n=0
  for n in $(seq 1 600); do
    if grep -qE -- 'desktop apps [0-9]+' "$log" 2>/dev/null; then
      break
    fi
    kill -0 "$qemu_pid" 2>/dev/null || {
      echo "soak.sh: the machine died before the desktop era" >&2
      exit 1
    }
    sleep 0.5
  done
  if ! grep -qE -- 'desktop apps [0-9]+' "$log" 2>/dev/null; then
    echo "soak.sh: the desktop era never dressed (no catalog in five minutes)" >&2
    kill "$qemu_pid" 2>/dev/null || true
    exit 1
  fi
  era_start=$(grep -aboE -- 'desktop apps [0-9]+' "$log" | head -1 | cut -d: -f1)
  await_after 'comp 0 1040'
  sleep 2

  # One cycle: the launcher's search launches the counter (the serial's
  # bytes, the panel's ear), the counter's keys and its quit (the
  # device's events), the launcher again for the editor, the editing
  # kernel's session — the caret's moves, the erasures, the clipboard's
  # chords, the save — the calendar's open and shut, the pager's slide
  # and back, the notification panel's open and shut, and the saved
  # file's remove (the volume the next cycle met is the one before).
  local cycles=0
  local quiet_samples=""
  local deadline=$((SECONDS + MINUTES * 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    cycles=$((cycles + 1))

    # ---- the counter, launched from the launcher's search ----
    # The launcher's tile is the dock pill's first (emo-desktop M32):
    # the shelf's old x 76 is gone; the pill's tiles sit at 890+.
    pre=$(grep -caF -- 'comp 680 772' "$log")
    mark
    press 15462 32160
    await_after 'motion spring 8'
    # the spring's dip and settle both land on y=772 — the curve's own
    # two comps before any key's frame.
    await_count 'comp 680 772' $((pre + 2))
    abs 274 21239
    sleep 1
    lc0=$(grep -caF -- 'comp 680 772' "$log")
    printf 'c' >&3
    await_count 'comp 680 772' $((lc0 + 1))
    printf 'o' >&3
    await_count 'comp 680 772' $((lc0 + 2))
    mark
    printf '\n' >&3
    await_after 'desktop counter up'
    await_after 'comp 768 476'
    sleep 0.3
    mark
    hmp 'sendkey a'
    await_after 'add 1'
    mark
    hmp 'sendkey b'
    await_after 'sub 0'
    abs 274 21239
    sleep 1
    mark
    hmp 'sendkey ctrl-q'
    await_after 'desktop counter exit 0'
    await_after 'comp 0 1040'
    await_after 'comp 0 0'

    # ---- the editor, launched from the launcher's search ----
    pre=$(grep -caF -- 'comp 680 772' "$log")
    mark
    press 15462 32160
    await_after 'motion spring 8'
    await_count 'comp 680 772' $((pre + 2))
    abs 274 21239
    sleep 1
    lc0=$(grep -caF -- 'comp 680 772' "$log")
    printf 'e' >&3
    await_count 'comp 680 772' $((lc0 + 1))
    printf 'd' >&3
    await_count 'comp 680 772' $((lc0 + 2))
    mark
    printf '\n' >&3
    await_after 'desktop editor up'
    await_after 'comp 374 476'
    sleep 0.3
    mark
    hmp 'sendkey a'
    await_after 'put a'
    mark
    hmp 'sendkey ret'
    await_after 'newline'
    mark
    hmp 'sendkey b'
    await_after 'put b'
    mark
    hmp 'sendkey left'
    await_after 'left'
    mark
    hmp 'sendkey backspace'
    await_after 'back'
    mark
    hmp 'sendkey end'
    await_after 'end'
    mark
    hmp 'sendkey c'
    await_after 'put c'
    mark
    hmp 'sendkey home'
    await_after 'home'
    mark
    hmp 'sendkey delete'
    await_after 'del'
    mark
    hmp 'sendkey ctrl-c'
    await_after 'copy'
    mark
    hmp 'sendkey end'
    await_after 'end'
    mark
    hmp 'sendkey ctrl-v'
    await_after 'paste'
    mark
    hmp 'sendkey home'
    await_after 'home'
    mark
    hmp 'sendkey ctrl-x'
    await_after 'cut'
    mark
    hmp 'sendkey d'
    await_after 'put d'
    mark
    hmp 'sendkey ctrl-v'
    await_after 'paste'
    # The save's card: the notification presents at the desk loop's
    # next wake — the ride's wake is the quit's death, the plain
    # boot's any input event. The pointer's park is the wake here,
    # sent before the wait: a wait with no input asks a sleeping loop
    # for a line it cannot print.
    mark
    hmp 'sendkey ctrl-s'
    await_after 'save'
    abs 274 21239
    await_after 'comp 1584 32'
    sleep 1
    mark
    hmp 'sendkey ctrl-q'
    await_after 'desktop editor exit 0'
    await_after 'comp 0 0'

    # ---- the shell's line: the listing's answer, the lane's proof ----
    mark
    feed 'ls'
    await_after 'boot.txt'
    # the cycle's quiet sample: the last ledger line past the mark, the
    # moment the panels are shut, the apps are out, and the allocator's
    # baseline is the soak's own. A line lands within twenty-four
    # wakes; bare pointer moves are wakes that allocate nothing, so a
    # few drive the ledger's line out if the cycle's own wakes left
    # the counter short of the quantum.
    local q n2=0
    q=$(tail -c +$((MARK + 1)) "$log" 2>/dev/null | grep -ao 'frames [0-9]* [0-9]*' | tail -1)
    while [ -z "$q" ] && [ "$n2" -lt 30 ]; do
      abs 400 $((20000 + n2 * 100))
      sleep 0.1
      n2=$((n2 + 1))
      q=$(tail -c +$((MARK + 1)) "$log" 2>/dev/null | grep -ao 'frames [0-9]* [0-9]*' | tail -1)
    done
    if [ -n "$q" ]; then
      quiet_samples="$quiet_samples$q
"
    fi

    # ---- the calendar's open and shut (the clock's press) ----
    press 32220 364
    abs 274 21239
    sleep 1
    press 32220 364
    abs 274 21239
    sleep 1

    # ---- the pager's slide and back ----
    mark
    press 2236 364
    await_after 'motion desk 7'
    sleep 1
    mark
    press 1894 364
    await_after 'motion desk 7'
    sleep 1

    # ---- the notification panel's open and shut ----
    mark
    press 1433 364
    await_after 'comp 1588 24'
    abs 274 21239
    sleep 0.5
    mark
    press 1433 364
    await_after 'comp 1584 32'
    abs 274 21239
    sleep 0.5
  done

  # The machine's end: the shell's poweroff — the pointer parked, the
  # serial's bytes the shell's line again — and the SBI's exit on its
  # own (the wedge's last face: a machine that ignores its poweroff).
  abs 274 21239
  sleep 1
  feed 'poweroff'
  local waited=0
  while kill -0 "$qemu_pid" 2>/dev/null; do
    sleep 1
    waited=$((waited + 1))
    if [ "$waited" -gt 60 ]; then
      echo "soak.sh: the machine ignored its poweroff" >&2
      kill "$qemu_pid" 2>/dev/null || true
      exit 1
    fi
  done
  exec 3>&-

  # ---- the gate's verdicts ----

  # The heap's loud end, past the era's start: the boot's own greedy
  # probe prints a deliberate `user heap 22 gone` long before the
  # desktop, and the soak's window begins at the catalog's byte.
  if tail -c +$((era_start + 1)) "$log" | grep -q 'heap gone'; then
    echo "soak.sh: a heap gone the soak did not cause" >&2
    tail -c +$((era_start + 1)) "$log" | grep 'heap gone' >&2
    exit 1
  fi

  # The transports' own proof (the ride's): the legacy boot re-arms the
  # SBI's set_timer — many ecalls; the sstc boot writes stimecmp — the
  # boot's one ecall is the poweroff.
  local ecalls
  ecalls=$(grep -c 'supervisor_ecall' "$log.trace" || true)
  if [ "$mode" = legacy ]; then
    if [ "$ecalls" -le 1 ]; then
      echo "soak.sh: expected the SBI set_timer rearms, saw $ecalls ecalls" >&2
      exit 1
    fi
  else
    if [ "$ecalls" -ne 1 ]; then
      echo "soak.sh: expected exactly 1 ecall (the SBI poweroff), saw $ecalls" >&2
      exit 1
    fi
  fi

  # The ledger: the desktop prints `frames <taken> <given>` every
  # twenty-fourth wake of its loop, the exit route prints its own last.
  # The pairs the soak compares are the quiet ones — the line the cycle
  # ends with, taken after the shell's listing when every panel is
  # shut and every app is out — the allocator's baseline, where the
  # panels' and windows' transient runs are home. The baseline moves
  # only by the holds the cycles explain: each exec's handoff page
  # splits a frame that never rejoins its block, two execs a cycle,
  # and the notification center's history keeps each save's row — a
  # block every few entries. The honest ceiling is the model the
  # cycles explain — two and a half blocks a cycle — and the floor is
  # a first sample taken a block or two ahead of the settle. Anything
  # past that names a leak the ledger saw, either way: a block kept
  # that the cycles did not explain, or a held block given back.
  if [ "$(echo "$quiet_samples" | grep -c .)" -lt 2 ]; then
    echo "soak.sh: fewer than two quiet ledger samples in ${MINUTES}m — the ledger's lines never landed at a cycle's end" >&2
    exit 1
  fi
  local held growth held_first held_last expect
  held_first=$(echo "$quiet_samples" | grep . | head -1 | awk '{print $2 - $3}')
  held_last=$(echo "$quiet_samples" | grep . | tail -1 | awk '{print $2 - $3}')
  growth=$((held_last - held_first))
  expect=$((cycles * 5 / 2))
  if [ "$growth" -gt "$expect" ] || [ "$growth" -lt -2 ]; then
    echo "soak.sh: the ledger is not flat past the holds the cycles explain: $cycles cycles, the quiet baseline moved $growth (allowed -2..$expect)" >&2
    echo "soak.sh: the quiet samples were:" >&2
    echo "$quiet_samples" | sed 's/^/  /' >&2
    exit 1
  fi

  echo "soak.sh: $mode green — $cycles cycles in ${MINUTES}m, $ecalls ecall(s), the ledger's quiet baseline held $held_first -> $held_last (growth $growth)"
}

echo "soak.sh: the legacy transport (the SBI set_timer's re-arms)"
soak 'rv64,sstc=false' legacy '.soak-legacy.log'
echo "soak.sh: the sstc transport (the stimecmp's writes)"
soak 'rv64,sstc=true' sstc '.soak-sstc.log'
echo "soak.sh: both transports green"
