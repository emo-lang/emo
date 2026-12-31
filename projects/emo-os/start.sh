#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

# The ride, not the verification: start.sh boots the machine and hands
# it the terminal — the hand-driven boot of
# docs/how-to-start-emoos.md in one command. run.sh is the golden smoke
# that asserts the serial chain; this one asserts nothing and drives.
# The boot ends at the desktop, and the plain one takes no key on the
# way: the banner and the prompt arrive, and the era dresses beside
# them at once — no word asks it, no shell is spawned, no proof is run
# — the terminal the shell's line. The proof chain is `--proof`'s
# (T18.4's re-cut): the boot word asks it, and the ride feeds its
# windows. The display leg (T8.8): the machine's
# screen is a cocoa window — the same virtio-gpu and 1920x1080
# baseline the golden asserts through the monitor's screendump, here
# shown live — while the serial console stays the terminal
# (`-serial mon:stdio`, the mux `-nographic` used to keep). The
# keyboard rides along: without a DeviceID 18 on the buses the input
# service's scan ends loudly, so the ride's boot needs the device half
# of its input stream.
#
# The images are not committed. The user image builds first — the
# kernel's build assembles user.S, which embeds hello.elf, so the ELF
# has to exist before the kernel links — then the kernel. A source
# newer than an image rebuilds both, in that order; a fresh tree with
# both images present boots without the toolchain.
#
# The user image requires the desktop's packages beside the syscall stub
# (emo-desktop A7.2): EmoUI's core, the fb backend's core, the first
# frame with the counter the screen pass runs (A8.3), the window
# shell's windows (A9.1), the desktop shell's dock (A10.2), and the
# window buffer's metal side (A11.1), from their own trees. They are staged into a registry named for the sources' content
# — the way every gate in the tree stages one — and the build reads it
# through EMO_REGISTRY, which names the one registry a build resolves
# from, so the stub is staged beside them out of the compiler's own
# tree; a change in any of them is a stale user image. The apps' corpus
# (emo/ui_apps, A10.3) is staged for the three app programs, which are
# build roots of their own — the boot image execs them by name and no
# longer carries them (A11.1).

user_elf='hello.elf'
elf='main.elf'

ui_dir='../emo-ui'
fb_dir='../emo-desktop/fb'
syscall_dir='../../stdlib/registry/syscall/0.1.0'
syscall_src="$syscall_dir/package.emo $syscall_dir/syscall.emo"
ui_src="$ui_dir/package.emo $ui_dir/ui.emo $ui_dir/scene.emo $ui_dir/debug.emo $ui_dir/widgets.emo"
fb_src="$fb_dir/package.emo $fb_dir/ui_fb.emo $fb_dir/raster.emo $fb_dir/face_inter.emo $fb_dir/face_mono.emo $fb_dir/pointer.emo"
frame_src="$fb_dir/frame/package.emo $fb_dir/frame/ui_fb_frame.emo $fb_dir/frame/counter.emo"
win_src="$fb_dir/win/package.emo $fb_dir/win/ui_fb_win.emo"
desktop_src="$fb_dir/desktop/package.emo $fb_dir/desktop/emo_desktop.emo $fb_dir/desktop/emo_icons.emo $fb_dir/desktop/emo_motion.emo $fb_dir/desktop/emo_wall.emo"
apps_src="$fb_dir/apps/package.emo $fb_dir/apps/ui_apps.emo $fb_dir/apps/counter.emo $fb_dir/apps/files.emo $fb_dir/apps/editor.emo $fb_dir/apps/terminal.emo"
winbuf_src="$fb_dir/winbuf/package.emo $fb_dir/winbuf/ui_fb_winbuf.emo"
notify_src="$fb_dir/notify/package.emo $fb_dir/notify/emo_notify.emo"
crypto_dir='../../stdlib/registry/crypto/0.1.0'
# The line's corpus (emo-desktop M38): the shell's defs as their own
# package — the boot image's module once, the session image's now.
shell_corpus_src='shell/package.emo shell/shell.emo'
counter_src="$fb_dir/apps/counter/package.emo $fb_dir/apps/counter/main.emo"
files_src="$fb_dir/apps/files/package.emo $fb_dir/apps/files/main.emo"
editor_src="$fb_dir/apps/editor/package.emo $fb_dir/apps/editor/main.emo"
terminal_src="$fb_dir/apps/terminal/package.emo $fb_dir/apps/terminal/main.emo"
spin_src="$fb_dir/apps/spin/package.emo $fb_dir/apps/spin/main.emo"

registry() {
  local sum
  # shellcheck disable=SC2086
  sum=$(cat $syscall_src $ui_src $fb_src $frame_src $win_src $desktop_src $apps_src $winbuf_src $notify_src $shell_corpus_src "$crypto_dir"/package.emo "$crypto_dir"/*.emo "$crypto_dir"/internal/*.emo | cksum | awk '{print $1}')
  local reg="$PWD/.emo-build/registry-$sum"
  mkdir -p "$reg/syscall/0.1.0" "$reg/emo/ui/0.1.0" "$reg/emo/ui_fb/0.1.0" \
    "$reg/emo/ui_fb_frame/0.1.0" "$reg/emo/ui_fb_win/0.1.0" "$reg/emo/ui_apps/0.1.0" \
    "$reg/emo_notify/0.1.0" \
    "$reg/emo/ui_fb_winbuf/0.1.0" "$reg/emo/shell/0.1.0"
  # shellcheck disable=SC2086
  cp $syscall_src "$reg/syscall/0.1.0/"
  # shellcheck disable=SC2086
  cp $ui_src "$reg/emo/ui/0.1.0/"
  # shellcheck disable=SC2086
  cp $fb_src "$reg/emo/ui_fb/0.1.0/"
  # shellcheck disable=SC2086
  cp $frame_src "$reg/emo/ui_fb_frame/0.1.0/"
  # shellcheck disable=SC2086
  cp $win_src "$reg/emo/ui_fb_win/0.1.0/"
  mkdir -p "$reg/emo_desktop/0.1.0"
  cp $desktop_src "$reg/emo_desktop/0.1.0/"
  # shellcheck disable=SC2086
  cp $apps_src "$reg/emo/ui_apps/0.1.0/"
  # shellcheck disable=SC2086
  cp $winbuf_src "$reg/emo/ui_fb_winbuf/0.1.0/"
  # shellcheck disable=SC2086
  cp $notify_src "$reg/emo_notify/0.1.0/"
  # shellcheck disable=SC2086
  cp $shell_corpus_src "$reg/emo/shell/0.1.0/"
  # The crypto package whole (emo-desktop M28, A28.2): the lock's
  # digest and compare are the stdlib's own, and the staged copy's
  # file set must be the manifest's exactly — a partial copy digests
  # differently and the lock would refuse it.
  mkdir -p "$reg/crypto"
  cp -R "$crypto_dir" "$reg/crypto/0.1.0"
  printf '%s' "$reg"
}

if [ $# -gt 4 ]; then
  echo "usage: $0 [--fresh] [--hand] [--proof] [--dash]" >&2
  echo '  --fresh  re-create the disk before booting (a fresh volume loses its files)' >&2
  echo '  --proof  run the proof chain before the desktop (the boot word asks it)' >&2
  echo '  --dash   run dash'"'"'s acceptance script before the desktop (the second boot word asks it; builds dash)' >&2
  echo '  --hand   skip the auto-ride: with --proof the chain'"'"'s windows are typed by hand' >&2
  exit 2
fi

fresh=no
hand=no
proof=no
dash=no
# The ride's extras (T4.1, T4.2, T4.5): the DASH, UTILS and TCC builds
# each put their program on the volume for its own ride. The boot's
# destination is the desktop (T18.4) whatever they carry; a volume's
# dash is the terminal's session unless --dash asks the acceptance
# (A38.2).
: "${EMO_DASH:=0}"
: "${EMO_UTILS:=0}"
: "${EMO_TCC:=0}"
export EMO_DASH EMO_UTILS EMO_TCC
for arg in "$@"; do
  case $arg in
    --fresh) fresh=yes ;;
    --hand) hand=yes ;;
    --proof) proof=yes ;;
    --dash) dash=yes ;;
    *) echo "usage: $0 [--fresh] [--hand] [--proof] [--dash]" >&2; exit 2 ;;
  esac
done
if [ "$dash" = yes ]; then
  EMO_DASH=1
  export EMO_DASH
fi

# The proof chain is `--proof`'s (T18.4's re-cut): the boot word is the
# switch — QEMU's generic loader writes the proof tag on the user cells
# page's last word before the machine starts, and the kernel (its five
# readers' proof) and the user image (its chain) read it at their first
# statements. The plain boot carries no device: the word is RAM's zero.
# The variable expands unquoted below — the device's two words, or
# nothing.
proof_loader=''
if [ "$proof" = yes ]; then
  proof_loader='-device loader,addr=0x87fffff8,data=0x50524f4f46454d4f,data-len=8'
fi

# The dash ride's word (A38.2): the proof word's neighbour below it on
# the same page — the kernel reads the last word alone, the user image
# this one. `--dash` asks the acceptance; a volume that carries dash
# without the word keeps it for the terminal's session.
dash_loader=''
if [ "$dash" = yes ]; then
  dash_loader='-device loader,addr=0x87fffff0,data=0x44415348454d4f21,data-len=8'
fi

stale() {
  local img="$1"; shift
  if [ ! -f "$img" ]; then
    return 0
  fi
  local f
  for f in "$@"; do
    if [ -e "$f" ] && [ "$f" -nt "$img" ]; then
      return 0
    fi
  done
  return 1
}

# The wallpaper's art (emo-desktop M31, A31.1): the volume's RLE file,
# generated from the formula's render by the desktop's tool — the
# kernel embeds it (user.S) and the first boot installs it on the
# volume, the shell's boot decoding it into the wallpaper's surface. A
# file missing or older than the tool regenerates here, before the
# kernel's build can want it.
wall_src='../emo-desktop/fb/desktop/gen-wallpaper.py'
if [ ! -f wallpaper.rle ] || [ "$wall_src" -nt wallpaper.rle ]; then
  python3 "$wall_src" --out wallpaper.rle
fi

# The photo wallpapers (the picker's candidates): the volume's
# EMOWALL2 files, converted from the JPGs beside the tool — the kernel
# embeds them (user.S) and the first boot installs them on the volume,
# the picker's thumbnails and the wallpaper's own decode reading them.
# Each photo also gets its smaller thumbnail pass (`<name>.thumb.rle`).
# A file missing or older than its source regenerates here (one run
# covers the directory), before the kernel's build can want them.
wall_gen='wallpapers/gen-photo-wallpapers.py'
for jpg in wallpapers/*.jpg; do
  [ -e "$jpg" ] || continue
  rle="${jpg%.jpg}.rle"
  thumb="${jpg%.jpg}.thumb.rle"
  if [ ! -f "$rle" ] || [ ! -f "$thumb" ] || [ "$wall_gen" -nt "$rle" ] || [ "$jpg" -nt "$rle" ]; then
    python3 "$wall_gen"
    break
  fi
done

# The ride's mode is a build input (T3.4): switching the extras with
# every file older than the kernel would otherwise keep the previous
# image — user.S embeds the slots the mode fills or blanks.
mode_stale=no
if [ "$EMO_TCC" = 1 ]; then
  if [ ! -s tcc.elf ]; then mode_stale=yes; fi
  if [ -s dash.elf ] || [ -s uutils.elf ]; then mode_stale=yes; fi
elif [ "$EMO_UTILS" = 1 ]; then
  if [ ! -s uutils.elf ]; then mode_stale=yes; fi
  if [ -s dash.elf ] || [ -s tcc.elf ]; then mode_stale=yes; fi
elif [ "$EMO_DASH" = 1 ]; then
  if [ ! -s dash.elf ]; then mode_stale=yes; fi
  if [ -s uutils.elf ] || [ -s tcc.elf ]; then mode_stale=yes; fi
else
  if [ -s dash.elf ] || [ -s uutils.elf ] || [ -s tcc.elf ]; then mode_stale=yes; fi
fi

# shellcheck disable=SC2086
if [ "$mode_stale" = yes ] ||
   stale "$user_elf" hello/*.emo hello/package.emo hello/package.lock $syscall_src $ui_src $fb_src $frame_src $win_src $desktop_src $apps_src $winbuf_src $notify_src $shell_corpus_src "$crypto_dir"/package.emo "$crypto_dir"/*.emo "$crypto_dir"/internal/*.emo ||
   stale counter.elf $counter_src $syscall_src $ui_src $fb_src $apps_src $winbuf_src ||
   stale files.elf $files_src $syscall_src $ui_src $fb_src $apps_src $winbuf_src ||
   stale editor.elf $editor_src $syscall_src $ui_src $fb_src $apps_src $winbuf_src ||
   stale spin.elf $spin_src ||
   stale terminal.elf $terminal_src $syscall_src $ui_src $fb_src $apps_src $winbuf_src $shell_corpus_src ||
   stale chello.elf c/hello.c c/emo_syscall.h c/emo_posix.c c/emo_posix.h c/crt0.s c/fork.s c/chello.ld c/build.sh ||
   stale dash.elf ../c/dash-port/build.sh dash-test.sh ||
   stale uutils.elf ../c/utils/build.sh ||
   stale tcc.elf ../c/tcc-port/build.sh ../c/tcc-port/crt0.s ../c/tcc-port/tcc-test.c ||
   stale "$elf" *.emo *.S link.ld "$user_elf" counter.elf files.elf editor.elf spin.elf terminal.elf chello.elf dash.elf dash-test.sh uutils.elf tcc.elf tcc-libtcc1.a tcc-crt0.o tcc-libc.a tcc-test.c wallpaper.rle wallpapers/beijing.rle wallpapers/dark-road.rle wallpapers/beijing.thumb.rle wallpapers/dark-road.thumb.rle; then
  # The compiler comes from this tree first: a build inside the
  # compiler's own repository rides its own build, and a PATH `emo` may
  # name another tree's — one older than the packages this build stages
  # (a builtin the stub calls, refused as `not defined` at the use). The
  # PATH name answers only when no build lies above, the projects
  # checkout without the compiler tree beside it.
  emo=''
  dir="$(pwd)"
  while [ "$dir" != / ]; do
    if [ -x "$dir/_build/default/src/emo_cli/emo.exe" ]; then
      emo="$dir/_build/default/src/emo_cli/emo.exe"
      break
    fi
    dir="$(dirname "$dir")"
  done
  if [ -z "$emo" ] && command -v emo >/dev/null 2>&1; then
    emo=emo
  fi
  if [ -z "$emo" ]; then
    echo 'start.sh: the images are missing or stale and the compiler is nowhere to find.' >&2
    echo '  Build it once from the repository root (docs/how-to-start-emoos.md):' >&2
    echo '    export PATH="$HOME/.opam/5.5.2/bin:$PATH"' >&2
    echo '    eval "$(opam env --switch=5.5.2 --set-switch)"' >&2
    echo '    dune build src/emo_cli/emo.exe' >&2
    exit 1
  fi
  echo "start.sh: building the images with $emo" >&2
  reg=$(registry)
  here=$PWD
  (cd hello && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile user -o "../$user_elf")
  (cd ../emo-desktop/fb/apps/counter && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile app -o "$here/counter.elf")
  (cd ../emo-desktop/fb/apps/files && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile app -o "$here/files.elf")
  (cd ../emo-desktop/fb/apps/editor && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile app -o "$here/editor.elf")
  (cd ../emo-desktop/fb/apps/spin && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile app -o "$here/spin.elf")
  (cd ../emo-desktop/fb/apps/terminal && EMO_REGISTRY="$reg" "$emo" build main.emo --target riscv64 --profile app -o "$here/terminal.elf")
  # The C door (EmoOS plan B, M0): the cross compiler builds the one
  # program the kernel's own loader will start — the contract's first
  # proof, built before the kernel embeds it.
  bash c/build.sh
  "$emo" build main.emo --target riscv64 -o "$elf"
fi

# The disk is a raw 8 MiB image; the filesystem formats a blank one at
# its first mount, installs the apps' images and the wallpaper files on
# it (emo-desktop A11.1, the photos the picker's own), and keeps its
# files across boots. The volume is kept between sessions — the files
# survive the poweroff — and --fresh trades it for a blank one (the
# next boot installs the images again). A smaller volume from an older
# tree is the loud end below: the photos' installs need the room.
img='.blk.img'
if [ ! -f "$img" ] || [ "$fresh" = yes ]; then
  dd if=/dev/zero of="$img" bs=8388608 count=1 status=none
fi
if [ -f "$img" ] && [ "$(stat -f %z "$img" 2>/dev/null || echo 0)" -lt 8388608 ]; then
  echo "start.sh: $img is smaller than the volume's 8 MiB — the photo" >&2
  echo '  wallpapers need the room; run with --fresh to trade it for a blank' >&2
  echo '  one (a fresh volume loses its files, the next boot installs them).' >&2
  exit 1
fi

if ! command -v qemu-system-riscv64 >/dev/null 2>&1; then
  echo 'start.sh: qemu-system-riscv64 not found (macOS: brew install qemu)' >&2
  exit 1
fi

# The ride drives itself: the machine boots to the desktop hands-free
# and the terminal becomes the shell's line at the prompt, the era
# dressed beside it at once. `--proof` adds the proof chain, its
# windows fed their bytes automatically — the same beats `run.sh`
# asserts. `--hand` keeps the raw ride: QEMU on the terminal, no feeder
# and no relay. With `--proof` the chain stops for keys on the boot's
# way — the windows listed in docs/how-to-start-emoos.md under the
# proof chain, typed by you; alone, the boot takes no key.
if [ "$hand" = yes ]; then
  echo 'EmoOS: the machine'"'"'s screen is the window that opens; this terminal is the serial console.' >&2
  if [ "$proof" = yes ]; then
    echo '  the proof chain stops for keys on the boot'"'"'s way — the windows and' >&2
    echo '  their bytes are listed in docs/how-to-start-emoos.md (the proof chain)' >&2
    echo '  until the desktop composes, the screen holds the boot'"'"'s own gradient flush —' >&2
    echo '  the banded colors are the machine waiting, not a fault' >&2
    echo '  the kill reports on the way are the proof chain working, not trouble' >&2
  else
    echo '  the boot drives itself to the desktop — nothing to type on the way;' >&2
    echo '  the screen holds the boot'"'"'s gradient flush until the era composes.' >&2
  fi
  echo '  poweroff ends the machine; Ctrl-A X kills QEMU' >&2
  # shellcheck disable=SC2086
  exec qemu-system-riscv64 -machine virt -display cocoa -serial mon:stdio \
    -global virtio-mmio.force-legacy=false \
    -drive file="$img",format=raw,if=none,id=emoos-blk \
    -device virtio-blk-device,drive=emoos-blk \
    -device virtio-gpu-device,xres=1920,yres=1080 \
    -device virtio-keyboard-device \
    -device virtio-tablet-device \
    $proof_loader \
    $dash_loader \
    -kernel "$elf"
fi

echo 'EmoOS: the machine'"'"'s screen is the window that opens; the boot drives itself to' >&2
if [ "$proof" = yes ]; then
  echo '  the desktop through the proof chain — its windows are fed automatically,' >&2
else
  echo '  the desktop — no proof and no key on the way,' >&2
fi
echo '  the prompt arrives beside the era, poweroff ends the machine, Ctrl-A X kills QEMU.' >&2

# The serial rides a FIFO so the ride's feeder and, after the prompt,
# the terminal relay both write it; the serial's bytes land in
# .ride.log for the feeder's greps (the file, not a tee — a tee's block
# buffering would lag the greps) and `tail -f` shows them live on the
# terminal. The proof chain's pointer beat rides QMP's input-send-event
# (the absolute report the cocoa mouse also delivers, here without the
# grab).
log='.ride.log'
fifo=$(mktemp -u /tmp/emoos-serial.XXXXXX)
mkfifo "$fifo"
qmp_sock=$(mktemp -u /tmp/emoos-qmp.XXXXXX)
# The log starts empty here, not at QEMU's own redirect: the tail below
# opens it a moment later, and the last run's wire could be on the
# terminal before the truncation landed (run.sh's discipline).
: > "$log"
# shellcheck disable=SC2086
qemu-system-riscv64 -machine virt -display cocoa -serial mon:stdio \
  -global virtio-mmio.force-legacy=false \
  -drive file="$img",format=raw,if=none,id=emoos-blk \
  -device virtio-blk-device,drive=emoos-blk \
  -device virtio-gpu-device,xres=1920,yres=1080 \
  -device virtio-keyboard-device \
  -device virtio-tablet-device \
  -qmp unix:"$qmp_sock",server,nowait \
  $proof_loader \
  $dash_loader \
  -kernel "$elf" <"$fifo" >"$log" 2>&1 &
qemu_pid=$!
# The options come before the file: BSD's tail (macOS's) reads operands
# after the file as more files — two errors and a header before every
# batch of the wire — where GNU's permutes them.
tail -n +1 -f "$log" >&2 &
tail_pid=$!
# The hand-off reads the host terminal directly: its line discipline
# must stop echoing first, or every typed byte rides the serial twice —
# the host's cooked echo and the guest line's own echo. The saved
# settings go back on every exit path.
saved_tty=$(stty -g 2>/dev/null || true)
restore_tty() {
  if [ -n "$saved_tty" ]; then stty "$saved_tty" 2>/dev/null || true; fi
}
trap 'restore_tty; kill "$qemu_pid" "$tail_pid" 2>/dev/null || true' EXIT
exec 3>"$fifo"

ride_wait() {
  local pat="$1" n=0
  while [ "$n" -lt 400 ]; do
    if grep -qF -- "$pat" "$log" 2>/dev/null; then
      return 0
    fi
    kill -0 "$qemu_pid" 2>/dev/null || return 1
    sleep 0.25
    n=$((n + 1))
  done
  return 1
}

ride_type() {
  printf '%s' "$1" >&3
}

ride_move() {
  python3 - "$qmp_sock" <<'PYEOF'
import json, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1]); f = s.makefile('rw')
f.readline()
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": [
    {"type": "abs", "data": {"axis": "x", "value": 16384}},
    {"type": "abs", "data": {"axis": "y", "value": 16384}}]}}) + "\n")
f.flush()
json.loads(f.readline())
s.close()
PYEOF
}

# The proof chain's beats, run.sh's own feeding discipline: each window
# waited for on the log, its bytes fed when it asks. A beat that never
# comes (the machine wedged, or a beat the tree outgrew) is not the
# ride's death — the relay starts anyway and the hand-driven sequence
# takes over.
ride_proof() {
  ride_wait '4999999950000000' && ride_type 'abcde' || return 1
  ride_wait 'gate 500500 w0 r2' && ride_type 'X' || return 1
  ride_wait 'present ok' && ride_type 'a' || return 1
  sleep 1 && ride_type 'a'
  sleep 1 && ride_type 'b'
  sleep 1 && ride_type 'q'
  ride_wait 'keys?' && { ride_type 'q'; sleep 1; ride_type 'K'; } || return 1
  ride_wait 'byte 75' || return 1
  ride_move
  # The pointer's line is the compositor's *first* notice, printed
  # once: a hand that moves over the cocoa window (it opens under the
  # pointer) can take it before this move, and the wait then never
  # matches — the ride stalled on exactly this beat, the machine left
  # at the era gate's read. The move is fire-and-forget here; the
  # golden, which has no mouse (-display none), is the one that pins
  # the line.
  sleep 1
  ride_wait 'comp 16 32' || return 1
  ride_wait 'win 0' && ride_type 'c' || return 1
  ride_wait 'addr 0x20000000' && ride_type 'c' || return 1
  sleep 5 && ride_type 'c'
  ride_wait 'client back' && ride_type 'z' || return 1
  sleep 3
  ride_wait 'desk range 32767 32767' || return 1
  sleep 3 && ride_type 'q'
  ride_wait 'desk 0' || return 1
}

# The ride: `--proof`'s chain first, then the stage the mode rides to.
# The desktop era at boot (T18.4) dresses behind the shell's prompt with
# no word asking — the icons' line the tell on the wire.
ride() {
  if [ "$proof" = yes ]; then
    ride_proof || return 1
  fi
  if [ "$EMO_UTILS" = 1 ]; then
    ride_wait 'utils ok'
  else
    if [ "$dash" = yes ]; then
      ride_wait 'dash ok'
    else
      ride_wait 'desktop icons' || return 1
    fi
  fi
}

if ride; then
  if [ "$EMO_UTILS" = 1 ]; then
    echo 'EmoOS: the core utilities are up — the selftest is running;' >&2
    echo '  the machine powers off when it ends, Ctrl-A X kills QEMU.' >&2
  else
    if [ "$dash" = yes ]; then
      echo 'EmoOS: dash is up — the acceptance script is running;' >&2
      echo '  the machine powers off when it ends, Ctrl-A X kills QEMU.' >&2
    else
      echo 'EmoOS: the desktop is up — this terminal is the shell'"'"'s line at the prompt;' >&2
      echo '  its commands answer there, poweroff ends the machine,' >&2
      echo '  Ctrl-A X ends it too.' >&2
    fi
  fi
else
  if [ "$proof" = yes ]; then
    echo 'EmoOS: the auto-ride stalled — drive the remaining windows by hand;' >&2
    echo '  docs/how-to-start-emoos.md lists them in order.' >&2
  else
    echo 'EmoOS: the boot did not reach the desktop — .ride.log holds the wire;' >&2
    echo '  Ctrl-A X kills QEMU.' >&2
  fi
fi

# The hand-off: the terminal's bytes ride to the machine byte for byte
# (`cat`, not a `read -n1` loop — the read eats the newline that ends
# the REPL's line, and a poweroff without its newline never runs); the
# feeder is done, fd 3 is the terminal's alone from here. Raw mode
# turns the host's echo off so the guest's line is the only echo.
if [ -n "$saved_tty" ]; then
  # Raw input (the guest's line owns the keys) but cooked output: the
  # guest writes `\n`, and ONLCR is what returns the carriage so the
  # help text does not staircase.
  stty raw -echo 2>/dev/null || true
  stty opost onlcr 2>/dev/null || true
fi
cat >&3
restore_tty
kill "$qemu_pid" 2>/dev/null || true
wait "$qemu_pid" 2>/dev/null || true
