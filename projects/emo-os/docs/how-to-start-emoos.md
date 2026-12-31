# How to start EmoOS

The steps from a clean checkout to the machine's prompt, and the
commands the prompt answers. The machine itself is the README's
subject and the design notes' ([`shell.md`](shell.md),
[`ui.md`](ui.md), [`fs.md`](fs.md), [`sv39.md`](sv39.md)); this page
is only how to drive it.

Chinese translation: [`how-to-start-emoos.zh-CN.md`](how-to-start-emoos.zh-CN.md).

## Prerequisites

- **`qemu-system-riscv64`** — QEMU's RISC-V system emulator. On macOS
  the Homebrew `qemu` formula carries it; on Linux the distribution's
  `qemu-system-misc` (or equivalent) does.
- **OCaml + dune** — to build the compiler once. The repository pins
  the opam switch `5.5.2`.
- **`riscv64-elf-gcc`** — the cross C compiler the C door builds
  with (macOS: the Homebrew `riscv64-elf-gcc` formula; Linux: the
  distribution's `riscv64-unknown-elf-gcc` or equivalent). The Emo
  builds still need the RISC-V binutils the compiler already
  probes for.

The compiler is one self-contained binary. From the repository root:

```console
$ export PATH="$HOME/.opam/5.5.2/bin:$PATH"
$ eval "$(opam env --switch=5.5.2 --set-switch)"
$ dune build src/emo_cli/emo.exe
```

The binary lands at `_build/default/src/emo_cli/emo.exe`; the steps
below call it by path. Put it on your `PATH` if you prefer the
README's shorter `emo` spelling.

## The two images

EmoOS is two Emo programs built by the one compiler: the user image —
the shell and the machine's program live in it — and the kernel image,
which embeds the user ELF at its own build. The user image requires
the desktop's packages beside the syscall stub (emo-desktop A7.2:
EmoUI's core, the fb backend's core and the first frame), and a build
resolves its dependencies from one registry, so those packages and the
stub are staged into a directory first — `start.sh` does this itself
before it builds (its `registry` function is the list of files); by
hand, stage the same files and point `EMO_REGISTRY` at the directory.
From `projects/emo-os/`:

```console
$ (cd hello && EMO_REGISTRY=<the staged registry> \
     ../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o ../hello.elf)
$ (cd ../emo-desktop/fb/apps/counter && EMO_REGISTRY=<the registry> \
     ../../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/counter.elf")
$ (cd ../emo-desktop/fb/apps/files && EMO_REGISTRY=<the registry> \
     ../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/files.elf")
$ (cd ../emo-desktop/fb/apps/editor && EMO_REGISTRY=<the registry> \
     ../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/editor.elf")
$ bash c/build.sh
$ ../../_build/default/src/emo_cli/emo.exe build main.emo --target riscv64 \
     -o main.elf
```

The user image builds first: the kernel's build assembles `user.S`,
which embeds `hello.elf`, the three apps' ELFs (emo-desktop A11.1),
and the C door's first program (`chello.elf`, EmoOS plan B, M0) —
they all have to exist before the kernel links. After any change to
`hello/`, to the apps' trees, to `c/`, to the kernel's own modules,
or to the staged packages, rebuild all of them, in that order.

## The golden smoke

```console
$ ./run.sh
```

`run.sh` is the verification, not the ride. It zeroes the disk image
and boots the machine twice — the first boot meets a blank disk and
formats it, the second mounts the volume the first left, so the two
boots are one story — the first with the SBI `set_timer` fallback
driving the tick, the second with the `stimecmp` transport. The two
legs divide the work. The `legacy` boot is a plain boot (no loader
tag): it asserts the tick proof's checksum and verdict, the
filesystem format/install and restart mounts, the shell roundtrip,
the spinner's preemption order and the exit route's DMA line, and
verifies `set_timer`'s many SBI ecalls; it writes `hello.txt` so the
volume holds the eleven files the second boot expects. The `sstc`
boot carries the proof loader tag and runs the whole serial chain
(bring-up, the proofs, the shell exchange starting the machine's
program, the filesystem roundtrip, the desktop sessions, the spinner
and the exit route) and asserts every line's presence and order; a
missing or misordered line fails the run, and its trace shows exactly
one SBI ecall (`supervisor_ecall`) for the poweroff. Once the compositor's moved copy has
landed, the monitor's screendump takes the display's PPM and every
pixel is read back against the composition history's union — the
golden has eyes as well as ears (T8.8). Three consecutive runs
byte-identical is the bar the tracker's tasks are held to.

## Driving it

`start.sh` is this section in one command: it builds the images when
they are missing or stale, creates the disk when it is missing
(`--fresh` trades the volume for a blank one), and boots to the desktop
(T18.4) with no key on the way — the banner and the prompt arrive on
the terminal, the era composes by itself, no word asks for it, and the
terminal is the shell's line. **The proof chain is the explicit
mode's:** `./start.sh --proof` runs it before the desktop and feeds its
windows automatically — the same beats the golden asserts. `--hand`
keeps the raw ride (QEMU on the terminal, no feeder and no relay),
with or without `--proof`; the raw steps follow for anyone driving by
hand. **The dash ride is the second word's:** `./start.sh --dash`
builds the first POSIX program onto the volume and runs its acceptance
script before the desktop (the dash word at `0x87fffff0` asks it);
`EMO_DASH=1 ./start.sh` without `--dash` builds the same image and
leaves it to the terminal's own session — `exec terminal.elf` at the
prompt forks dash over the pipes, and the window is the session's
glass (emo-desktop M38's A38.2).

The ride's extras go one at a time: `EMO_DASH=1`, `EMO_UTILS=1` or
`EMO_TCC=1` before `./start.sh` names the boot's extra, and the build
grows it — the mode's port builds for real before the kernel embeds
it, and the musl sysroot it compiles through builds itself when
missing, so a fresh checkout never runs a port script by hand. The
modeless ride boots with the extra slots empty.

The disk is a raw 8 MiB image. The filesystem formats a blank one at
its first mount and keeps its files across boots, so create it once
and re-create it whenever a fresh volume is wanted:

```console
$ dd if=/dev/zero of=.blk.img bs=8388608 count=1
$ qemu-system-riscv64 -machine virt -display cocoa -serial mon:stdio \
    -global virtio-mmio.force-legacy=false \
    -drive file=.blk.img,format=raw,if=none,id=emoos-blk \
    -device virtio-blk-device,drive=emoos-blk \
    -device virtio-gpu-device,xres=1024,yres=768 \
    -device virtio-keyboard-device \
    -device virtio-tablet-device \
    -kernel main.elf
```

The machine's screen is the cocoa window — the same display the
golden's screendump asserts (T8.8), the keyboard aboard because the
input service's scan ends loudly without a DeviceID 18 — and the
serial console stays the terminal (`-serial mon:stdio` holds the mux
`-nographic` used to keep; Ctrl-A C reaches the QEMU monitor).
OpenSBI's banner goes by, the kernel boots paged on the table it built
(the `sv39 8 0x…` line), the block device and the filesystem report,
the user image is staged (`user: staged`) — and the banner and the
prompt arrive. The plain boot stops for nothing. **Until the desktop
composes, the screen holds the boot's own gradient flush** — the banded
colors are the machine between its kernel's first pixels and the era's
first frame, not a fault — and the era composes by itself: the
wallpaper, the header bar, the dock and the volume's icons on it
(emo-desktop A13), the dock's tiles becoming the apps' launcher and the
line staying the shell's, the terminal's; no word asks for it.

    _____                      ____     ____
   | ____|  __  __    ____    / __ \   / ___|
   |  _|   |  \/  |  / __ \  | |  | |  \___ \
   | |___  | |\/| | | |  | | | |__| |   ___) |
   |_____| |_|  |_|  \____/   \____/   |____/

    emo-os>

### The proof chain (`--proof`)

The chain is the machine's own self-test, grown rung by rung from the
first gate proof to the window shell (T1.0 … emo-desktop A9.2), and it
is asked for, never assumed. The switch is one word of memory — the
boot word — written before the machine starts: QEMU's generic loader
puts the proof tag on the user cells page's last word,

```console
-device loader,addr=0x87fffff8,data=0x50524f4f46454d4f,data-len=8
```

and the kernel reads it at its entry — its five readers' proof (T3.7)
is the chain's first beat — as the user image does at its own first
statement (its chain). Without the device the word is RAM's zero: the
plain boot, no proof run. `run.sh`'s `sstc` leg carries the device (the
full chain's golden) while its `legacy` leg omits it for a plain boot,
and `start.sh` adds it for `--proof` alone; by hand,
add it to the command above. A word that is neither zero nor the tag
is nobody's: the kernel names it (`boot word 0x…`) and the machine
powers off — a flag typed wrong is not a plain boot in disguise.

With the chain asked for, it stops for keys on its way up. The
windows, in order:

- **five keys once the filesystem's mount line has gone by** — the
  kernel's five readers' proof: four spawned readers and the root take
  one byte each off the input service (`0:97` … `4:101` is what an
  `abcde` answers);
- **one key when the `gate 500500 w0 r2` line appears** — the read
  proof blocks on the console until a byte exists (`echo 88` is the
  answer to an X);
- **the counter's keys once its panel is on the window** — the screen
  pass runs the desktop's counter through EmoUI's Elm loop
  (emo-desktop A8.3): `a` adds, `b` subtracts, each key repaints the
  frame and says its digest on the serial line (`frame …`,
  `present ok`), and `q` ends the loop; the keys are the serial
  console's, not the window's, and any other byte is dropped;
- **two keys when `keys?` appears** — the merged stream's proof: `q`
  then `K` (the first answers the key beat, the second the byte's —
  `byte 75` on the wire);
- **one move of the mouse across the QEMU window** — the pointer
  plane's first placement (`pointer 512 384` on the wire);
- **`c` when the window compositions settle** (`win 0` on the wire);
- **`c` after the client fault's beats** (`addr 0x20000000` on the
  wire, the reborn client's frame a few seconds later);
- **`c` once more, then `z` after `client back`**;
- **`q` in the desk era** — two windows (`alpha`, `beta`) on the
  screen; the shell's quit is `desk 0` on the wire.

The four kill reports before the counter are the proof chain doing
its job — misbehaving passes dying alone (one of them by its own
allocator's exhaustion) while the machine goes on — not trouble. Then
the banner and the prompt arrive (the `O` and `S` in ANSI cyan) and
the machine is the desktop — the one the plain boot lands on, none of
the chain's windows left on it.

Keys typed outside the chain's windows are not simply lost. OpenSBI
drains the UART while it runs, and whatever it leaves sits in the FIFO
until the kernel's driver picks it up — the bytes surface later, in
order, feeding whichever reader comes next: the proof chain's answers
come out wrong, and the shell's first command arrives prefixed with
them. Type only in the windows, and only what they ask for.

The prompt answers twelve commands, lowercase and exact:

| Command | Effect |
| --- | --- |
| `help` | names the twelve |
| `echo TEXT` | prints the text back |
| `ls` | lists the volume's files, one per line |
| `cat NAME` | prints a file's bytes |
| `write NAME TEXT` | makes the file the text's bytes; quiet on success |
| `rm NAME` | removes the file; quiet on success |
| `desktop` | the desktop is already up when the boot lands on it (T18.4) — the word answers `desktop: already up` |
| `counter` | starts the machine's program — the console renderer: the frames paint on the console, `a`/`b` add and subtract, `q` returns to the prompt |
| `exec NAME.elf [ARGS…]` | starts a disk ELF on the desktop with the rest of the line as its arguments — the dock's tiles are the same door by click |
| `passwd SECRET` | writes the secret's digest to `lock.hash`; 1 to 64 bytes |
| `lock` | locks the session behind the full-screen face; the next line is the secret's check |
| `poweroff` | ends the machine — the exit route's `dma` line and frames account, then QEMU exits on its own |

`write`/`ls`/`cat`/`rm` are the filesystem's roundtrip — the files
are on the disk and survive the poweroff. A session that ends
otherwise: **Ctrl-A X** kills QEMU.

The default QEMU CPU has no Sstc to delegate, so the tick rides the
SBI `set_timer` fallback — nothing to configure; `run.sh` is what
pins both timer transports.

## Where to read on

- [`docs/TASKS.md`](TASKS.md) — the tracker: what the machine does, task by task, each with its pins.
- [`docs/shell.md`](shell.md) — the REPL: the line, the commands, the strictness the surface carries.
- [`docs/ui.md`](ui.md) — the console renderer the `counter` command starts.
- [`docs/fs.md`](fs.md) — the filesystem: the disk's layout, the restart semantics.
- [`docs/sv39.md`](sv39.md) — the address spaces, the trampoline, the page-fault kill.
- [`docs/syscalls.md`](syscalls.md) — the gate: the verbs every byte above rides.
