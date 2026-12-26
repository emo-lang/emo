# The shell — the REPL over the console and the filesystem

How EmoOS ends its boot: the shell — the line the terminal reads
inside the desktop era and the commands it answers, and the
boundaries it states. Fixed as of T7.3 (2026-10-31); the desktop era
(emo-desktop A12.1, EmoOS T8.19, 2026-11-06) kept the line's assembly
driven by the merged stream's events, the `exec` command and the
launcher's tiles the way a program begins — and made the desktop the
line's own door. T18.4 (2026-12-04) turned the door's default and
then took the bare foreground away: the boot ends at the desktop —
the boot readies the shell's line itself, the banner and the prompt
on the console, the era composes unasked, and the line is the
terminal's for the machine's life; no ride lands on the bare prompt,
and the `desktop` word answers `already up`. The day's re-cut made the
proof chain the explicit mode's (`--proof`, asked by the boot word):
the plain boot runs none of it — the line follows the kernel's own
lines. Below it are the
services the gate routes to — the console
service (T3.7/T4.4) and the filesystem service (T7.2, its design in
[`fs.md`](fs.md)); the verbs it speaks are
[`syscalls.md`](syscalls.md)'s.

Chinese translation: [`shell.zh-CN.md`](shell.zh-CN.md).

## What the shell is

The shell is a **user process** — the boot pass of the user image
itself. The proof chain (the gate line, the echo, the filesystem
roundtrip, the four killed passes, the spawn/wait round trip, the
screen, the window, the client and the desk passes) was the top
level's preamble from T1.0 to T18.4's re-cut, and is the explicit
mode's now — the boot word asks it, `start.sh --proof` and the golden
set it, and the plain boot has no preamble. Either way the top level
readies the shell's line and takes the foreground as the desktop era
for its life instead of exiting, and the machine stops
ending by itself: the line is the terminal's — the keyboard's face —
and the way off it is the `poweroff` command, the boot pass's exit
verb, the same route that ended the machine when the proof was the
whole program. The era is up around the line from the first moment:
the dock's tiles are the launcher (the terminal's own tile among them,
T-49) and the line stays the keyboard's other face. The desktop never
returns to a bare prompt — its `poweroff` is the machine's end.

Everything the shell does crosses the gate: every byte it prints and
reads rides the write and read verbs through the console service, and
every file operation rides the filesystem verbs through the filesystem
service. The shell is ordinary typed Emo in U-mode on its own address
space, speaking the `syscall` package's stubs and nothing else — the
first resident of the machine that is neither kernel nor service, and
the standing demo that the user side of the system is the same
language as the supervisor underneath it.

The REPL allocates in the boot pass's arena, as every user pass does,
and no collector exists yet: the bound is the image heap above the
scratch's reservation (the 8 MiB span holds a bump-proof mebibyte for
the scratch's addresses, and the bump runs from the reservation's top
to the const region), a few dozen bytes per interaction, the same
lifetime bound every user pass lives under.

## The line

The console is raw bytes — no line discipline below the shell — so
the line builds in the shell itself, one byte at a time. The desktop
era (emo-desktop A12.1) moved the byte's source: the foreground loop
reads the serial console's bytes and, since T18.4-followup's keyboard
half, the machine keyboard's device events through the desktop era's
poll (verb 67) — the keys translated by the app seat's US layout —
and feeds each byte to the line's assembly (`feed`); the echo, the
erase, and the line's end are the shapes the blocking read rode,
unchanged. While a launched application's window holds the focus the
bytes are its, and the shell's line waits — a press on the dock hands
the panel the focus and the bytes are the shell's again, the missing
echo the tell.

The line keeps a caret column beside its length (T-47, the editor's
caret kernel from A33.1): the printable, the erasures and the
movement keys act at the caret, and the echo redraws the line so the
window's grid cursor stands where the caret does.

- **Printable ASCII (32–126)** joins the line at the caret and is
  echoed back — appending at the end echoes the byte alone, an insert
  inside the line rewrites the tail after backsteps to the caret.
- **Backspace (8)** erases the byte before the caret and **DEL (127)**
  the byte under it (at the line's end DEL erases the last byte, the
  serial console's DEL habit); the end's erasure is still the
  three-byte `\b \b` echo, an interior one rewrites the line.
- **Left, Right, Home and End** (the key vocabulary's numbers above
  255: 1001, 1002, 1005, 1006) move the caret — the window's seat
  hands them down, the desktop loop's translation answers the same
  numbers; Up and Down have no row to move to on the one line.
- **CR (13) and LF (10)** both end the line, echoed as a single LF —
  the kernel's own console discipline (`println` writes a bare LF,
  and the shell's output follows it).
- **Every other byte is dropped**, silently and by name in this note:
  the shell does not guess what a control byte meant.
- **The line is bounded at 120 bytes.** Bytes past the bound are
  dropped *and not echoed* — the missing echo is the tell, the same
  strictness the gate's staging bound uses (reason 4 there, visible
  silence here).

The REPL opens with the banner:

```
 _____                      ____     ____
| ____|  __  __    ____    / __ \   / ___|
|  _|   |  \/  |  / __ \  | |  | |  \___ \
| |___  | |\/| | | |  | | | |__| |   ___) |
|_____| |_|  |_|  \____/   \____/   |____/
```

On the wire the `O` and `S` ride in ANSI cyan (SGR 36, one
escape/reset pair per row); the art above is drawn plain. One blank
line parts the banner from the first prompt.

The prompt is `emo-os> `, printed before each line is read.

## The session

The line is a corpus of its own (`emo/shell`, the boot image's module
once, the terminal window's corpus now), and the terminal window
(emo-desktop M38) is its second consumer: the window is the line's
second paper. The corpus's write routes by the probe its `sh_init`
makes once — fd 1 a pipe's write end (the session shape), the ring
when the window names itself the paper (`route_grid`), the console
otherwise (the boot pass).

The terminal's session has two shapes (M38's A38.1 and A38.2). With
`dash.elf` on the volume (the `EMO_DASH` build), the window forks a
child: the child dups the pipes onto 0..2 and execs dash, and the
parent keeps the other ends and watches the output's read end — the
watch's ready event wakes the held read, the update drains the burst,
the keyboard's line is buffered and echoed by the terminal and written
to the child's stdin whole, and the exit event reads the last bytes
and says the session ended. The child's dash is the interactive shell:
over the pipes its first drain is the tty-less job-control warning
(`can't access tty; job control turned off`) and the `# ` prompt, and
a completed line's answer and the next prompt ride the watch's drain
beside the terminal's local echo. Without dash, the corpus's def set runs in
place: the seat's keys feed the line one byte at a time, the line's
echo and a command's answer land in the corpus's ring, and the
update's key beat drains the ring into the grid — `type` said, the
window answered. The in-place session also holds a pipe of its own:
fds 1 and 2 bound to the write end and the read end watched, so an
`exec` child — the fresh `exec_args` table, which inherits the
caller's low pipe ends 0..2 — writes its stdout and stderr into the
grid on the watch's ready event. A completed line dispatches as the
desktop loop's does: the `exec` word its own (the child spawned and
left running), the `desktop` word the era's own (`desktop: already
up`, the corpus's `desk_up`), the corpus's set otherwise, the prompt
after.

Three words mean what the boot pass's line cannot say:

- **`poweroff`** in the in-place window ends the *machine*: the
  corpus's command calls the desktop's power-off verb
  (`syscall.poweroff()`, verb 71), whose authority is the panel's
  owner, the root pass, or the focused surface's owner — the window
  the user's keyboard is in — and a granted call ends the machine
  through the root's exit route (the DMA proof, the frames account,
  then the SBI poweroff). The child session's dash knows no `poweroff`
  command; the window's own `Ctrl+Q` still ends the loop alone.
- **`exec`** in the child session is dash's own: its children inherit
  the session's 0..2 (the pipes), so their output lands in the window
  — the gap A38.1 carried closed. In the in-place line `exec` is the
  corpus's own door (`exec_args`): its child inherits the session's
  low pipe ends 0..2, so its stdout and stderr land in the window the
  same way, while the line's prompt follows at once and the child runs
  on.
- **`counter`** in the in-place window answers
  `counter: the boot pass's command` — the machine's one program is
  the boot pass's road, the spawn an exec'd image's child runs the
  caller's entry on the boot image's memory (the no-road gap
  CHECK.done.md's entry records; its first live face froze the
  machine's desktop behind a faulting child), and the window's session
  carries no console pass to run. The boot pass's line keeps the
  command whole.

The in-place line's grammar is the boot pass's, byte for byte: the
same feed, the same bounds, the same refusals. The child session's is
dash's own, the POSIX shell the C door brought to the machine.

The window's grid folds the bytes through a small terminal model of
its own (T-47): the ANSI SGR subset the banner speaks (`ESC [ <n> m`
for 0, 30..37 and 39) parses into per-cell colours so the banner's
cyan lands in the glass, and the rows that scroll off the top join a
128-row history ring a repaint offset walks — the wheel's relative
events (REL_WHEEL, routed to the focused window's stream by the
kernel as the seat's share) move the offset, the live glass at 0.
The in-place window opens with the banner in the grid ring and the
prompt after it; the child dash session keeps its own local line's
caret with the same movement keys.

## The commands

The line parses by one rule: leading spaces are skipped, the command
word ends at the first space (or the line's end), and what follows
after that one separating space is the argument — verbatim, spaces
included. Commands are lowercase and exact. Eleven:

| Command | Argument | Effect | Output |
| --- | --- | --- | --- |
| `help` | none | — | one line naming the eleven commands |
| `echo` | the text, verbatim | — | the text, then a newline; an empty argument is an empty line |
| `ls` | none | `file_list` | the names, one per line, as the service lists them; an empty volume lists nothing |
| `cat` | one name | `file_read` | the file's bytes, then a newline; the read's capacity is 2048, the write bound, so a whole file always fits |
| `write` | one name, then the text | `file_write` | the file named becomes the text's bytes (an absent text is an empty file); quiet on success |
| `rm` | one name | `file_remove` | the file is gone; quiet on success |
| `counter` | none | the machine's program: `spawn` + `wait` | the console renderer pass (T7.4) runs to its quit key, the frames its whole output; silence on success, the prompt's return saying it is done; the desktop era's lines (the era's own and the window's session) answer `counter: the boot pass's command` — the spawn there parks the era's poll or dies behind a faulting child, and the pass's road is the pre-era REPL's |
| `exec` | one file name, then its arguments | `exec_args`, the disk ELF's door (T8.16, T1.4a) | the named image starts on the desktop with the line's rest as its `argv[1..]` (the envp empty); a success the launcher's slots answer with `desktop <name> up`, a foreign image's with silence, a refusal with `desktop: <the reason>` |
| `passwd` | a secret, 1 to 64 bytes | the digest written to `lock.hash` | the account file's digest; quiet on success, `passwd: a secret of 1 to 64 bytes` outside the bound |
| `lock` | none | the session locked behind the full-screen face | `lock on`, the next line the secret's check; a missing account answers `lock: no account` |
| `poweroff` | none | `syscall.poweroff()` (verb 71, T-48) — the desktop's power-off; the boot pass's `exit` is its older road | the machine ends — the root's exit route's `dma` line and frames account, then the SBI poweroff |

Every ride lands in the desktop era (T18.4): `exec`/`passwd`/`lock`
are the desktop loop's commands, the rest the shell's own — all of
them answer at the one prompt.

The strictness is the platform's, carried to the surface:

- A command that takes no argument refuses one (`ls foo` is
  `ls: bad argument`) — nothing is silently ignored.
- A command that takes one name refuses a second, and refuses no name
  at all, with the same line.
- An unknown word answers `<word>: unknown command`.
- An empty line (or one of only spaces) answers nothing and re-prompts.

The file commands are quiet on success because silence is what the
Unix convention taught and the golden proves the effect through the
next command (`ls` sees what `write` wrote; `rm` is proven by the
`cat` that refuses after it). Every refusal the services answer comes
back as one line, `<command>: <message>`, with the message the
`syscall` package names — `no such file`, `bad argument`,
`the kernel is out of a resource`.

## The error messages

The stubs answer refusals as `(R.error, why)` with `why` a String, and
the riscv64 backend's String surface is equality only — the backend
refuses every String method by name. So the shell maps the message
back through string equality (the proof chain's `reason_num` shape)
and prints its own bytes: the four messages the file verbs can answer
are poked into the shell's scratch at REPL start, and anything outside
them prints as `refused`. The mapping is total over what the stubs
can say to a shell whose buffers are its own writable segment.

## The scratch

The shell keeps its own addresses in the user image's read-write
segment, above the proof chain's (the segment the loader zeroed and
the gate checks against — the ELF's RW segment runs megabytes past
these). The base is no ordinary heap byte: the image's `.bss` carves
a mebibyte reservation for it (`emo_scratch_base` … `emo_heap_start`)
and the bump allocator's own range starts above it, so no pass's
allocations can ever walk these words. The lesson is the counter
pass's death: the boot pass IS the desktop, the desktop's eager
strike construction (emo-desktop A17.4) bumped 385 KiB of glyph
coverage through the old single-span heap, the token cells at
buf+2048 read as coverage words, and the next boot-image spawn took
the doomed branch reading one as its token — found with the monitor's
physical-memory snapshot (2026-11-11), fixed by the reservation. The
addresses themselves keep their old values:

| Address (from the scratch base `0x87200000`) | Contents |
| --- | --- |
| `+6144` | the line, 128 bytes (the bound is 120) |
| `+6272` | the list's buffer, 256 bytes |
| `+6528` | the read's buffer, 2048 bytes |
| `+8576` … | the texts: the four refusal messages, `unknown command`, the help line, the prompt, the twelve command names, `: `, a LF — poked once at REPL start from byte-array literals, the only texts the shell prints |
| `+12272` | the line's caret column, 8 bytes |

The texts ride byte-array literals because strings cannot: the
riscv64 backend carries no String-to-bytes path, and the array literal
read one element at a time into raw memory is the honest form. No
array-element assignment is involved (the target refuses it): the
array is read, the destination is raw memory.

## The bounds

- The command set is the twelve above. Starting a program became one
  of them at T7.5, the decision the closure demo owed: `counter`
  starts the machine's one program — the console renderer pass — by
  the proof chain's own spawn discipline (the token cell poked, the
  child re-entering the top level, the exit answering the wait),
  because the spawn verb carries no arguments and the image is the
  one program the machine has. The command names what it runs; a
  program loaded from the disk reopened the name at the desktop era
  (A12.1): `exec` starts a disk ELF by name, the launcher's tiles the
  same door by click. The desktop itself is a command too — the
  era's door — and the shell is not the desktop's exit: opening it
  leaves the line in the same foreground loop, the dock's panel
  beside it.
- One volume, a flat namespace, whole files: the filesystem service's
  own bounds (T7.2). A name with a space in it is legal to the
  service and unreachable from the shell — the space is the
  separator.
- No flags, no paths, no environment, no job control: the console is
  the whole world and the line is the whole input.
- The shell is the boot's last thing running, and the desktop is its
  command: once opened the desktop is the foreground for the machine's
  life (its `poweroff` is the end), but the boot no longer waits for
  it.
- One reader at a time, the console service's oldest-request
  discipline (T3.7): the proof chain's readers are done before the
  shell starts, and while a launched application's window holds
  the focus its pass owns the stream's bytes — the exits reach the
  launcher another way (the exit event ring, EmoOS T8.19), a parent
  that never waits.

## The pins

`run.sh`'s chain grows the shell's exchange after the proof chain's
last line, under both timer transports: the banner and the prompt,
the era composing unasked behind them, the tile click launching the
counter (`desktop counter up`, the session, `desktop counter
exit 0` — the exit event ring's line), the REPL's `exec` launching
the other two, the quits' exit lines, the `help` line naming the
twelve commands, the echo command's echo, the
`ls` naming `hello.txt`, the `cat boot.txt` naming the kernel's boot
file's bytes (`EmoOS boots from disk`, written by the kernel root
through the first instance — the disk's content read back by a user
program through the gate, nothing staged by the test), the refusal
`cat: no such file` after `rm`, and `bogus: unknown command` — then
the exit route's lines as before, reached now by typing `poweroff` in
the in-place terminal window (verb 71, T-48) on the default build and
at the REPL on the dash build.
The write is proven by a line-order check on the list: the second
`ls` answers `hello.txt` and `note.txt` on consecutive lines, and the
write's echo cannot produce that pair. Three consecutive rounds green
on each leg, every pinned line and value identical; the one line that
moves is the prompt's seat among a REPL-launched app's own lines —
the desktop's repaint tail and the app's first slide end in the same
instant, and which writer's bytes reach the console first is the
scheduler's (the launch era's own race class, emo-desktop A15.2's
finding).
