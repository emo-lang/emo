# The ecall gate — the user/kernel ABI

The contract between a user image and the EmoOS kernel: what crosses
the privilege boundary, how it is spelled in registers, and what the
supervisor checks before it acts. Fixed as of T4.2 (2026-10-27); the
verb set grows with the services, but the numbering, the marshaling,
and the answer convention do not move.

Chinese translation: [`syscalls.zh-CN.md`](syscalls.zh-CN.md).

## The crossing

A user program issues the machine's `ecall`. On the Emo side that is
the raw builtin `ecall(verb, r0, r1, r2, r3, r4, r5)` — `riscv64`
alone admits it, the rest of the raw-machine family's admission rule
(E4028 elsewhere) — which lowers to the instruction with the verb in
`a7` and the six words in `a0`..`a5`.

The trap lands in the kernel's shim, which marshals the verb and the
six words into the gate's dispatcher (`gate.dispatch`, ordinary typed
Emo running inside the trap on the caller's own stack — it allocates
nothing) and srets home with the answer in `a0`. Everything else about
the caller's register file round-trips untouched.

## The answer

One register, `a0`:

- **`a0 >= 0` — answered.** The payload: for `write`, the number of
  bytes taken.
- **`a0 < 0` — refused.** The reason is `-a0`:

| Reason | Meaning |
| --- | --- |
| 1 | the verb is not in the gate's set |
| 2 | a pointer argument lies outside the caller's memory |
| 3 | a pointer argument's memory does not carry the permission the access needs |
| 4 | a non-pointer argument is out of range |
| 5 | the kernel is out of a resource (`spawn` with no free block left for the new process's stack and arena; a filesystem verb with no request slot free, or no name-table entry or data run left) |
| 6 | no such file (the filesystem verbs, T7.2) |

A refusal is an answer, not a fault: the caller's registers are intact
and execution resumes after the `ecall`. What a program does with a
refusal is the program's business; the gate's business is that nothing
undocumented ever acts.

## The verbs

| Verb | Spelling | Answer |
| --- | --- | --- |
| 0 | `exit(code)` | never returns — the root's exit ends the machine (the SBI poweroff); a spawned process's exit answers its parent's `wait` with the status word `code << 8` (T1.6) |
| 1 | `write(buf, len)` | the `len` bytes at `buf` ride the kernel's console; answers `len` — `len` beyond the gate's staging capacity (2048 bytes) is reason 4. The source segment needs `R` only: the image's own text and rodata serve (T1.0) |
| 2 | `read()` | the next input byte, blocking until one exists; answers it (0–255) — the input service's (T8.3), the serial console's bytes |
| 3 | `spawn()` | a new process enters this image's top level on a fresh stack; answers the child's pid number |
| 4 | `wait(pid)` | the child's pid in the answer's high 32 bits and its status word in the low — the code above the low byte for an exit, the signal's number for a signal death (T1.6) — blocking; a positive pid names the child, 0 or a negative one any child of the caller's (the exit table's parent cells). A hit consumes the entry; a miss parks until the child exits (EmoOS plan B, T1.4b2) |
| 5 | *(the allocator's)* | never returns for the caller — the arena exhaustion report |
| 6 | `file_write(name, name_len, buf, len)` | the file named by the `name_len` bytes at `name` becomes the `len` bytes at `buf` (at most 2048); answers `len` |
| 7 | `file_read(name, name_len, buf, cap)` | the file's bytes land at `buf`, at most `cap` of them; answers the file's size |
| 8 | `file_list(buf, cap)` | the names, each followed by a newline, land at `buf`; answers the bytes written |
| 9 | `file_remove(name, name_len)` | the file is gone; answers 0 |
| 10 | `present(grant, x, y, w, h)` | the buffer the grant names lands whole — the damage rect is what the device takes and what the scanout shows; answers 0 when the commit completed (T8.4, below) |
| 11 | `output_info(index)` | the index-th output's rectangle, packed; an index no output answers is reason 4 (T8.4, below) |
| 12 | `input_read()` | the next event of the machine's merged input stream, blocking until one exists; answers it packed (T8.3, below) |
| 13 | `win_new(w, h)` | a window buffer of the given size: a contiguous run of the allocator's blocks mapped into the caller's own table; answers the buffer's frame number and the grant id packed (T8.5, below) |
| 14 | `win_close(grant)` | the buffer's release: the run back to the allocator, the grant gone; answers 0 (T8.5, below) |
| 15 | `win_focus(grant)` | the compositor's stack records the window as the focused one; answers 0 (T8.6, below) |
| 16 | `win_move(grant, x, y)` | the compositor's blit puts the window's frame at that position; answers 0 (T8.6, below) |
| 17 | `win_role(grant, role)` | the buffer becomes a surface of that role on the compositor's stack — 0 toplevel, 1 popup, 2 subsurface, 3 panel, 4 wallpaper (the desktop's own canvas under every window, one to a machine; T8.27, emo-desktop A13). Every role is implemented: toplevel is free-standing, popup and subsurface bind a parent (verb 19), a panel stands alone as the topmost strip, and the wallpaper takes no focus. A second declaration, a second wallpaper, and a grant with no surface behind it are reason 4; a full stack is reason 5 (T8.13, T8.15, T8.27, below) |
| 18 | `input_info(index)` | the index-th pointer's axes, the maxima the device's own config states, packed (the X's above the Y's); an index no device answers is reason 4 (T8.13, below) |
| 19 | `win_parent(grant, parent)` | a popup or a subsurface names the toplevel it hangs from — its coordinates the parent's from the binding on, the walk painting it immediately above the parent, the parent's death taking it; the caller must own both grants, a surface with no entry, a role that takes no parent (toplevel, panel), a parent that is no live toplevel, all reason 4 (T8.15, below) |
| 20 | `win_format(grant, format)` | the buffer's format recorded on its row — XRGB8888 (0) the first accepted value, ARGB8888 (1) the second (emo-desktop M30, A30.1: the walk composites an ARGB row per pixel, source-over, the buffer's alpha bytes the shape); the format binds at the declaration and a second call is reason 4; a format the compositor does not carry is reason 4, by its number (T8.15, below) |
| 21 | `win_scale(grant, scale)` | the surface's scale recorded on its row — 1 was the first accepted value; a whole number past one (emo-desktop A16.4, EmoOS T10.4) is the walk's own multiple, nearest neighbor, the repaint riding the move paired beside it; a scale below 1 is reason 4, and so is a scale on an ARGB row (the blend and the scaling are not yet one walk) (T8.15, below) |
| 22 | `win_frame()` | the frame callback: the caller parks, and the answer is the next composition's completion — the flush that put a frame on the display; a ring of four parks full is reason 5 (T8.15, below) |
| 23 | `desktop_version()` | the desktop protocol's version word; answers 1 (T8.15, below) |
| 25 | `win_minimize(grant)` | the toplevel off the compositor's walk: the pixels the hide unmakes are the damage the answer's own composition repaints, the entry kept (the restore's memory), the focus it held fallen; a grant that is no toplevel, or one already hidden, is reason 4, a grant another process owns is reason 3 (emo-desktop A16.3, EmoOS T10.3) |
| 26 | `win_desk_open(pid)` | the desktop's open: the window owned by that pid raised to the top and named the focused one, the hidden one unhidden first, the answer's composition carrying the reappearance whole; the caller must own a panel (the desktop's authority — it names its apps by pid), a pid with no window is reason 4, a caller with no panel is reason 3 (emo-desktop A16.3, EmoOS T10.3) |
| 27 | `notify(title, title_len, body, body_len)` | a notification raised: the title's `title_len` bytes at `title` (1 to 64) and the body's `body_len` at `body` (0 to 192) go into the notification service's pending queue (eight entries, nothing evicted) and the answer is the notification's id, the service's monotonic number (1 or more; 0 the empty sentinel). A full queue is reason 5; an out-of-bounds, unwritable or oversized buffer is reason 4, 2 or 3 (emo-desktop M25, EmoOS T11.2, below) |
| 28 | `notify_take(buf, cap)` | one packed notification lands at `buf` and the answer is its packed size — the 24-byte head (the id at 0, the title's length at 8, the body's at 16) then the bytes; 0 is the empty queue, the cheap poll, a `cap` under 24 bytes reason 4, and a `cap` under the first entry's packed size reason 4 without consuming (the caller retries with a bigger buffer). The first taker names the notification center's owner; every later taker another pid is reason 3 (emo-desktop M25, EmoOS T11.2, below) |
| 29 | `time()` | the wall clock: the seconds since the Unix epoch (UTC), the board's goldfish RTC read by the gate itself — no service between, one register page and two loads; the gate never refuses it (emo-desktop M26, EmoOS T12.1, below) |
| 30 | `win_workspace(grant, desk)` | the owner's toplevel carries another desk: the walk paints it only on the desk it now names, the shown desk's painted rect the pixels the move unmakes, the arrival's desk the pixels it makes, the focused one moved off losing the focus the minimize's fall answers. The desk's bounds are 0..3; a grant that is no toplevel is reason 4, a grant another process owns is reason 3 (emo-desktop M27, EmoOS T13.2, below) |
| 31 | `desk_show(desk)` | the shell's switch: the named desk's windows on the display, the outgoing desk's focus remembered, the incoming desk's own restored — falling to its top toplevel when it remembers none — the whole mode the damage the switch's composition repaints. The caller must own a panel (the desktop's authority, the desktop's open's own rule); a desk past the bound is reason 4, an app's call reason 3; showing the shown desk answers plainly, nothing composed (emo-desktop M27, EmoOS T13.2, below) |
| 32 | `desk_workspace()` | the desks asked: one packed word, the active desk in the low byte and the occupancy above it — a bit set while a live toplevel carries the desk, the minimized alive where they are. The gate never refuses it (emo-desktop M27, EmoOS T13.2, below) |
| 33 | `win_shape(grant, radius, softness)` | the surface's shape recorded on its row — the radius and the softness the compositor's mask and shadow wear, the toplevels' 10 and 16 the rows carry unset and zero the bare rectangle every other role wears. Zero the radius is the words' own meaning (a toplevel stripped, a panel shaped), and a softness of zero is the mask without the ring; a value past 255 is reason 4, and the shape binds at its declaration — the second call is reason 4, the format's own rule (emo-desktop M30, A30.2, below) |
| 34 | `clip_set(buf, len)` | the `len` bytes at `buf` replace the clipboard whole (0 clears it). The writer must be the focused surface's owner — the app the stream's copy key reaches; a background caller is reason 3. `len` past the clipboard page's 4096 is reason 4, a buffer outside the caller's memory reason 2, one in a segment that is not writable reason 3; the gate copies inside the trap, so the clipboard never holds half a selection (emo-desktop M34, EmoOS T15.1, below) |
| 35 | `clip_get(buf, cap)` | as many of the clipboard's bytes as fit land at `buf`, at most `cap`; answers the count copied. Reading is any process's: a paste is the focused app's by the stream's routing, and the bytes are no secret (emo-desktop M34, EmoOS T15.1, below) |
| 36 | `fd_open(fd, name, name_len, flags)` | the open-file table's open (EmoOS plan B, T1.1k): the caller's fd 3..15 names the handle the filesystem service records — the flag word (0 read, 1 write, 2 read+write; `O_CREAT` 64, `O_TRUNC` 512, `O_APPEND` 1024), the offset and the size, the name. A read of a missing name is reason 6; a bad fd, name or flag reason 4; a full table reason 5 |
| 37 | `fd_close(fd)` | the handle is gone; a fd this process does not hold is reason 4 |
| 38 | `fd_read(fd, buf, cap)` | the file's bytes at the handle's offset land at `buf`, at most `cap`; answers the bytes copied (0 at the end). The offset advances by the answer; a handle that is not this process's is reason 4 |
| 39 | `fd_write(fd, buf, len)` | the `len` bytes at `buf` (at most 2048, the gate's staging) land at the handle's offset; answers `len`. `O_APPEND` writes at the size; a read-only handle is reason 4; a full disk reason 5 |
| 40 | `fd_lseek(fd, off, whence)` | the handle's offset becomes `base + off` — `base` 0, the current offset (1) or the size (2); answers the new offset. A negative result or a whence past 2 is reason 4 |
| 41 | `fd_fstat(fd)` | the handle's size and flags packed: the size in the high 32 bits, the flag word in the low; a handle that is not this process's is reason 4 |
| 42 | `path_type(name, name_len)` | 1 a directory (a type entry or an implicit directory's prefix), 0 a file, reason 6 a missing name; a bad name reason 4 (EmoOS plan B, T1.2k) |
| 43 | `mkdir(name, name_len)` | the name becomes an explicit directory — the type word at the entry's `+56`; the parent must be a directory, an existing name (file, directory or implicit prefix) is refused; answers 0 |
| 44 | `rmdir(name, name_len)` | the explicit directory removed; it must be empty — a name under its prefix refuses; answers 0 |
| 45 | `list_dir(name, name_len, buf, cap)` | the named directory's immediate children, each a type byte (0 file, 1 directory), a length byte and the name, deduped in the name table's order; the implicit directories are included, the root is the empty name; answers the bytes written (EmoOS plan B, T1.2d) |
| 46 | `arena_info()` | the caller's arena, the base and end as page numbers — base in the high 20 bits, end in the low 20, the physical identities the image's own table maps; 0 for a process with none (the boot pass). The library's `brk`/`mmap` live inside it (EmoOS plan B, T1.3) |
| 47 | `arena_grow(bytes)` | the caller's arena extends past its run by whole 64 KiB blocks, mapped at the pages after the cell's end; the answer is the new end's page number, a negative the refusal (a full growth list or no frames). The death reclaim walks the pid's rows home (EmoOS plan B, T1.3v) |
| 48 | `exec_args(name, name_len, args, args_len)` | the name and the arguments' text (at most 512 bytes, split at spaces) on the execargs page; the child's first stack gets argc, argv (the name then the words), the argv's NULL and the envp's NULL; the same busy cell as `exec`. Answers the child's pid or a reason (EmoOS plan B, T1.4a) |
| 49 | `getpid()` | the caller's own pid (EmoOS plan B, T1.4b1) |
| 50 | `setpgid(pid, pgid)` | the target 0 is the caller and the group 0 the target; only the caller or its child, the parent cell the authority; the group lives in the pid's byte on the growth page's tail; answers 0 (EmoOS plan B, T1.4b1) |
| 51 | `getpgid(pid)` | the group the pid carries, its own pid when the byte is 0; the same authority as `setpgid`; answers the group (EmoOS plan B, T1.4b1) |
| 52 | `fork(ctx, entry)` | the caller's saved context and resume entry; the child's image, stack, arena and grown blocks are copied and mapped at the caller's virtual bases, and the child returns from `fork` with 0 — the parent with the child's pid. Only an exec'd image may fork; the entry must sit in an executable segment (EmoOS plan B, T1.4b2) |
| 54 | `execve(name, name_len, args, args_len, env, env_len)` | the caller's image replaced in place: the name and both texts (args at most 512 bytes, env at most 256, split at spaces) stage, the process service loads the new image on a fresh stack and arena, and the runtime reaps the old image, stack, arena and grown blocks and starts the same pid at the new entry. `argv[0]` is the name; the envp is the text's words. Never returns on success; a refusal is a reason (EmoOS plan B, T1.4b3b) |
| 55 | `pipe_bind(rfd, wfd)` | two fresh ends of a new pipe, bound to the caller's descriptors — `rfd` the read end, `wfd` the write end; whatever bindings the two fds carried are dropped first. Answers the pipe's id, or a reason (a full table); the library's `pipe` picks the numbers (EmoOS plan B, T1.5) |
| 56 | `pipe_read(fd, buf, cap)` | the ring's bytes into the caller's buffer, at most `cap` (2048 the gate's bound); blocks on an empty ring a writer may still fill, and answers 0 the moment no writer is left — the last writer's close is EOF. A descriptor that is no read end is reason 4 (EmoOS plan B, T1.5) |
| 57 | `pipe_probe(fd)` | 0 when the descriptor is no pipe, 1 the read end, 2 the write end — the gate's own peek of the binding map, no service between. The library asks once per fd and caches the answer, so an exec'd image's fresh table finds the low ends its predecessor redirected (EmoOS plan B, T1.5) |
| 58 | `pipe_write(fd, buf, len)` | the caller's bytes into the ring, what its room takes this pass (the partial answer POSIX gives past a buffer); a full ring parks the writer until a read or a close frees room, and no reader at all raises SIGPIPE on the caller and answers reason 32 (the broken pipe, EPIPE) — default disposition kills on return before the caller sees the answer (EmoOS plan B, T1.5, T1.6) |
| 59 | `pipe_dup(oldfd, newfd)` | the pipe end the old fd names, the new fd's — the binding at `newfd` dropped first, the pipe's count one higher. The library's `dup2` has already dropped whatever file the new fd held; answers 0 or a reason (EmoOS plan B, T1.5) |
| 60 | `pipe_close(fd)` | one end's holder gone: the last writer's close is the readers' EOF, the last reader's the writers' broken pipe, and both ends' the pipe's own end. A descriptor that is no pipe end is reason 4 (EmoOS plan B, T1.5) |
| 61 | `kill(pid, sig)` | the signal's pending bit raised on the target: a positive pid one process, 0 the caller's own group, a negative one the group it names; the authority is the caller's own body, its child, or a group it carries. Signal 0 is the permission probe; a signal outside the vocabulary is reason 4 (EmoOS plan B, T1.6) |
| 62 | `sig_action(sig, disp)` | the disposition recorded — 0 the default, 1 ignored, an address inside one of the caller's executable segments; answers the old one. SIGKILL cannot be caught or ignored: its number is reason 4 (EmoOS plan B, T1.6) |
| 63 | `sig_mask(how, set)` | the blocked word: 0 blocks the set, 1 unblocks it, 2 replaces the mask whole; answers the old mask. The bits are the signal numbers themselves (bit 2 is SIGINT); SIGKILL's bit and the vocabulary's outsiders are dropped (EmoOS plan B, T1.6) |
| 64 | `sig_return()` | the trampoline's verb: the process slot's saved frame goes back into the caller's own — the one the handler interrupted — and the mask with it; the answer is the shim's special -105, so the frame resumes as it stands, no answer into a0 and no sepc bump. Outside a handler there is nothing to return to: reason 4 (EmoOS plan B, T1.6) |
| 65 | `sig_pending()` | the caller's pending word, the signals a mask or a running handler still holds back (EmoOS plan B, T1.6) |
| 69 | `pipe_watch(fd)` | the caller becomes the pipe's one watch (emo-desktop M38): a write that lands bytes in the ring the fd reads posts a ready event the input service answers for the caller's held reads — the parked terminal's wake, the event word `0x5052` ("PR") with the watched fd in the code and the pipe's id in the value. One pending event a watched fd (A38.2): the reader drains the whole ring on one event, so a seat already standing stands for the new bytes too. The fd must be a read end (reason 4 otherwise); the latest arming names the pipe; a ring that holds bytes already posts at once; the watch clears when the watched end drops — the close, the exec's high-fd walk and the death's walk through the one binding drop, the death's own purging the unclaimed events |
| 70 | `win_resize(grant, w, h)` | the toplevel's new run (emo-desktop M39, EmoOS T20.1): the compositor takes it the `win_new` allocator path, swaps the stack entry's run and size words, remaps the owner's table (the caller's space word the staged root — the owner's own grant is the authority; the panel's cross-grant shape is the named follow-up), marks the old rect and the new the damage, composes, and answers the `win_new`-shaped pair — the new base's frame number above the grant, the grant the surface keeps. The fresh run goes out blank: the client re-lays and repaints, its first present the new size's own, and the resize event (0x5253 "RS", above) rides the stream to the owner's next read. The size's halves pin at sixteen bits each and `win_new`'s product bound stands (reason 4); a grant this process does not own is reason 3; a surface whose role takes no resize — the toplevels' own, a popup's, a subsurface's, a panel's own — is reason 4, the caller naming what it asked for; an id no grant holds reason 4 |
| 71 | `poweroff()` | the desktop's power-off (emo-desktop M40, EmoOS T-48): the machine ends through the root's own exit route — the DMA proof and the frames account, then the SBI poweroff — and a granted call never returns. The caller must be the panel's owner (the desktop's own line and the Control Center's row), the root pass, or the focused surface's owner — the window the user's keyboard is in, so the terminal window's `poweroff` command reaches the machine instead of closing the window; a background caller is reason 3 |
| 72 | `win_stack(buf, cap)` | the stack's export to the shell (emo-desktop M39's A39.3, EmoOS T20.2): as many 64-byte records as `cap` holds, the stack's order bottom to top — grant, owner pid, absolute x, y, painted width and height, role, flags (bit 0 hidden, bits 8..11 the workspace). Dead grants and orphaned children are skipped; answers the records written. The caller is the shell — the root pass or the wallpaper's owner; any other caller is reason 3. A negative `cap` is reason 4 |

The fd and path verbs share the filesystem's four request slots; the
slot's `+88` marker selects the open-file table and the path calls,
the whole-file verbs' own path otherwise.

The process door's arguments ride per-pid cells on `.emo_procargs`
(0x8700a000): the wait's target in the first half, the exit's code in
the second (T1.4b2). A request staged behind another cannot overwrite
its argument before the process service reads it.

The exec doors' texts live on the execargs page's tail and the free
tail at 0x8700b900: verb 48's args at the page's `+64` (512 bytes),
verb 54's env at 0x8700b900 (256 bytes) — clear of the console's
per-pid cells. The exec's use flag names the door: 0 plain, 1 args,
2 replace. The doors that start a new process (verbs 24 and 48)
hand the child the caller's pipe ends on 0..2 — the standard streams
— while the caller's higher ends stay behind; verb 54 replaces in
place and keeps the process's own low ends. A windowed session's
`exec` child therefore writes its fd 1 and 2 bytes into the
session's pipe (T-46).

The pipe family (verbs 55..60, EmoOS plan B, T1.5) is the process
service's second arm: the gate stages each request in the calling
pid's record on `.emo_pipe`'s request page (op, fd, the second fd, the
buffer, the length, the caller's space word) and routes op 40..44; the
service — the one green thread that mutates the pipe tables — serves
it, or holds the caller in gate-wait until a peer's read, write or
close makes it servable. The verbs 55 and 57 answer inside the gate
(the bind and the probe need no wake); 56, 58, 59 and 60 ride the route
because every one of them can wake a parked peer, and the reply
that wakes it is the service's to give. The binding map is one byte a
descriptor: 0 no pipe, `0x10 | id` a read end, `0x20 | id` a write
end; eight pipe blocks carry the two ends' counts, the ring's cursors
and 768 bytes, and the four parked readers and four parked writers a
block keeps.

The watch is the family's second routing number (verb 69, emo-desktop
M38): the same staging, op 45 — the shim's pipe band grew the one
number — and the service's serve answers it without a park. The ready
events live on the pipes' seventh page (`.emo_pipe`'s tail,
`0x87016000`): a head, a tail and eight seats, a seat the watcher's
pid above the fd and the pipe's id; a write to a watched pipe pushes a
seat and kicks the input service the way `input_kick` kicks it — the
posted word and the device world's wake — and the held reads' judgment
answers the event beside the exit ring's own, whatever window holds
the focus. One watch a pipe (the latest arming names it); one pending
seat a watched fd (A38.2) — a seat already standing stands for the new
bytes too, because the reader drains the whole ring on one event — and
a full ring drops the newcomer; the death's walk purges the events
its watcher never claimed.

The signals are the gate's own (T1.6): no service sits between, the
state is the fixed pages' and the trap that carries the verb does the
work. The vocabulary is eight signals — SIGINT 2, SIGQUIT 3, SIGKILL
9, SIGUSR1 10, SIGSEGV 11, SIGPIPE 13, SIGTERM 15, SIGCHLD 17 — with
one disposition word a pid and signal slot (0 default, 1 ignored, an
address a handler), one pending and one blocked word a pid, and one
saved frame a process slot.

Every return into U-mode asks the pending word before the anchor is
armed: the lowest unmasked signal whose disposition is a handler
rewrites the frame the resume is about to restore — `ra` to the
trampoline page at `0x87ffd000` (every user table maps it RX with U),
`a0` to the signal, `sepc` to the handler — after copying the
interrupted frame and its sp slot to the slot's saved record. The
handler runs with every signal masked, and its return is the
trampoline's `sig_return` ecall, which puts the saved frame and mask
back. A default disposition ends the process with the signal's number
as its status (SIGCHLD's default is to ignore), and that death goes
through the process service as any exit's does — the wait's answer,
the parent's event, the pipe ends' walk. A signal raised on a parked
process waits for its park to resolve: `kill` does not interrupt a
blocked read yet.

The `syscall.emo` package wraps 61, 62, 63 and 65 as `kill`, `sig_action`,
`sig_mask` (`(R.ok, old)` or `(R.error, why)`) and `sig_pending()`
(`Int64`); verb 64 `sig_return` belongs to the trampoline alone and has
no wrapper. `pipe_write` answers the broken pipe as `(R.error, "broken
pipe")` (reason `-32` in `why_of`). A caller writing to a pipe a peer
may close — the terminal session's line writes — ignores SIGPIPE with
`sig_action(13, 1)` (SIG_IGN) in the parent after `fork` (so the child
keeps the default): SIG_IGN consumes the pending bit at delivery on
return to U-mode and leaves the write's `R.error` pair for the caller,
where merely blocking SIGPIPE with `sig_mask` holds the bit pending and
delivers it once unblocked unless the disposition changed meanwhile.

Verbs 10 to 16 are **reserved for the desktop segment** (the gate's
numbering rule holds: reserved numbers carry no meaning until their
verb lands, frozen from that day) — `present`, `output_info`,
`input_read`, `win_new`, `win_close`, `win_focus`, `win_move`, per
[`docs/desktop-abi.md`](desktop-abi.md). Verbs 10 to 16 have landed
(T8.3, T8.4, T8.5, T8.6) — `win_focus` and `win_move` are the
compositor's stack's verbs. Verbs 17 and 18 (T8.13,
emo-desktop A9.1) grew the segment under the same rule — additions
under new numbers, never rewrites — and the route numbers they ride
are the mailbox's, not the verb's: the composition request a window
present posts holds op 17 (a derivative of verb 10, T8.6) and the
pointer's notice holds op 18 (T8.11), so win_role's request rides op
19 and input_info's op 18 lands in the input service's mailbox, where
2 and 12 were the only residents. Verbs 19 to 23 (T8.15, emo-desktop
A9.3) grew it again — 19's binding riding mailbox op 20, 22's callback
op 21, the gate answering 20, 21 and 23 itself (the negotiation's
fields and the version are the protocol's front door's to state, no
service between). Verbs 25 and 26 (emo-desktop A16.3, EmoOS T10.3)
grew it once more — the minimize and the desktop's open, both riding
the compositor's mailbox (ops 22 and 23), the desktop's open by pid
under the panel's authority the stack alone knows. And the merged
stream grew an event of its own (emo-desktop A16.2, EmoOS T10.2): the
pointer driver's left-button press is followed, on the ring, by a
**press-at** — type 4, the button's code, the position the axes last
named packed raw (x in the value's high half, y in its low) — served
to the focused window's reader by the focus's own verdict, the bar's
button the app's to judge. And while the hand holds the button and
the axes move, the driver pushes one more word beside each report's
end — the **move-at** (type 5, the position packed the press-at's
way) — the focused window's reader again, the drag the seat speaks:
the window following the hand by the reader's own `win_move`, one
present per step (emo-desktop A16.5, EmoOS T10.5).

Verbs 27 and 28 (emo-desktop M25, EmoOS T11.2) are the notification
service's, the filesystem's own shape: the title and the body copied
into a request slot inside the trap that checked their bounds (the
title 1..64 bytes, the body 0..192), the slot's index riding the route
(`-1027` the raise, `-1028` the take), and the take's bytes landing in
the caller's buffer through the space word. The service keeps the
pending queue only — eight raised and not yet taken, a full queue the
resource refusal and nothing evicted — and the take names the first
taker the notification center's owner, every later taker's pid the
permission refusal; the rest of the center, the history and
do-not-disturb, is the shell's own memory and no verb's business.

Verb 29 (`time`, emo-desktop M26, EmoOS T12.1) is the gate's own: the
board's goldfish RTC (`google,goldfish-rtc` at `0x101000`, one register
page beside the UART's) is two registers — the seconds' low word at the
page's head, the high word at +4 — and the answer is the seconds since
the Unix epoch, UTC. No service, no slot, no route: the read is two
loads inside the trap, and the page is mapped with the UART's own
alias.

Verbs 30, 31 and 32 (emo-desktop M27, EmoOS T13.2) are the
workspaces', the compositor's own feature: the assignment and the
switch ride the compositor's mailbox at ops 30 and 31, and the query
rides op 29 — 32 itself would decode as seat 1's op 0, the request
word packing the seat at thirty-two, so the query's request carries
the one number the compositor's own arm answers. The trap's decode
passes the family's ops to the compositor's arm the
notification-maybe shape test already reads (3, 4 and 2 — nobody's
notification), and each verb's composition is on the wire before the
answer, the walk's news the pixels already carry when the caller
wakes.

Verbs 6 to 9 (T7.2) are the filesystem service's; the format, the
name rules (1 to 24 bytes, no NUL, no newline — reason 4 otherwise),
and the service's own state discipline are
[`docs/fs.md`](fs.md). Every pointer argument among them is checked
like `write`'s buffer and copied at the gate: the name and the write's
bytes land in one of four request slots on the filesystem's pages
inside the trap that checked them (a fifth caller while four are
parked is reason 5), and the slot's index rides the route, so the
service's request word names it (`slot << 36 | op << 32 | pid`). The
read's and the list's bytes land in the caller's buffer through the
supervisor's low window while the caller is parked.

Verb 1's bytes stage whole too (T8.15): the console grew the same
request-slot shape — four slots on the console's own page
(`.emo_console` at 0x87009000, a pending length at the head, the bytes
after), one per parked writer, a fifth concurrent writer reason 5. The
slot's index does not ride the route — the route stays −1001, and the
compositor's mailbox ops 15 to 21 share the number space the fs's
`op + 16 × slot` seats would collide with — it sits in a per-pid cell
the gate writes and the service reads and clears: a process parks per
ecall, so one cell per pid is the whole of the race. Two writers parked
at once were print-the-last-stager's-bytes wrong before this; the frame
callback's beat (A9.3) parked two at once and named it.

Verb 5 (T5.1) is not a service request but the user image's runtime
speaking: when the running pass's own arena — the contiguous run of
blocks the kernel's spawn took from its frame allocator (T5.3, T8.9;
a user pass's 16 blocks, the kernel services' 4) — is full, `emo_alloc`
says verb 5 instead of failing the machine, and so does `emo_fail`: a
runtime error and an exhausted arena ride the one verb, and the report
says which. The gate answers it with the caller's death: the loud
report — `user heap <pid> gone: <the error's message> | free <K> of
<K>` (an arena death's message empty, the runtime error's text whole),
printed by the supervisor on the kernel's trap stack, the slot ending
done, and the machine continuing without the process — the fault
route's reclamation, reached through the gate instead of a trap.
Nothing stops a program from saying verb 5 of itself, and the answer
is the same: the program wanted out. The root riding verb 5 ends the
machine, as its exit does.

Verb 0 never returns, so it has no returning handler to marshal: the
trap entry takes it before the dispatcher. The verbs the services own
(1 to the console service, 2 and 12 to the input service, 10, 11, 13
and 14 to the display service, 15, 16 and the window present to the
compositor, 0, 3 and 4
to the process service, 6 to 9 to the filesystem service)
ride the gate's routing — the request reaches its service, the caller
parks, and the service's answer lands in the parked frame as if
the `ecall` had answered directly. The exit is the routing's one
exception: its transaction is the caller's own death, so the caller's
slot ends done instead of parked — a send to the exited pid drops, and
the exit table's entry is the only thing left of the process.
(The language's `halt` builtin is
the kernel profile's own shutdown ecall — on a user image it reaches
the gate as verb 8 — the filesystem's list since T7.2, which it
reaches with a zero buffer and a zero capacity, refused as a range
the caller's memory does not cover.)

Verbs 10 and 11 (T8.4) are the display's, and the authorization
table's first entry rides them. **Verb 10, `present(grant, x, y, w,
h)`**, commits the buffer the grant names: the damage rect is what
the device transfers and what the scanout shows, the transfer and the
flush both completing before the answer — a frame lands whole, or the
machine ends loudly, and the scanout shows the old frame until the
flush's own completion. The grant id 0 is the screen carve's — the
authorization table's first entry, the holder's pid the process
service parked the moment it handed the carve out; a caller that is
not the holder is reason 3 (the slots are never reused, so a dead
holder's pid can never match a new caller). A grant id the table does
not hold is reason 4 — the window grants are T8.5's. An empty rect,
or one outside the display, is reason 4: the sanity is the gate's,
the bounds the display service's to judge against the mode.
**Verb 11, `output_info(index)`**, is the outputs list's verb — the
protocol's second seam: the list is not a constant, and the index is
the enumeration's shape. The answer packs the output's rectangle (the
width in bits 32..63, the height in bits 0..31); an index no output
answers is reason 4. One display is the first answer, not the only
shape.

Verbs 13 and 14 (T8.5) are the window buffer's lifecycle. **Verb 13,
`win_new(w, h)`**, hands the caller its own display memory: a
contiguous run of the allocator's blocks (`frames.take_run` — the
run's base is block-aligned and its blocks consecutive, the range a
device and a compositor can name), mapped into the **caller's own
table** at the identity of the run's physical addresses, RW with U —
the mapping into a table a `satp` already names is the live-table's
own act, the new entries whole words and the `sfence` (the raw family's
address-translation fence, `docs/raw-memory.md`) after them. The
grant — the row the kernel's authorization table gains (id, owner,
base, extent) — is the capability the buffer is named by ever after:
`present` and `win_close` take the id, never an address. The answer
packs the buffer's frame number (the byte address this program paints,
shifted left by 12 at the client — the frame number keeps the word's
sign bit true) above the grant id. A size past a window's bound (four
megapixels) is reason 4; a run or a table row the machine cannot back
is reason 5. **Verb 14, `win_close(grant)`**, is the release: the run
back to the allocator block by block, the row to the table. The gate
checks the caller against the row's owner (reason 3) and the id
against the table (reason 4) before anything moves. A window whose
owner dies without a close leaks its run until the compositor's
reclamation (T8.6) — the stated bound, M9's killed-and-restarted
acceptance is where the death-side reclamation earns its place. A
window's `present` (verb 10, the grant id nonzero) is checked against
the row — the owner and the damage rect within the buffer's extent —
and routes to the **compositor** (T8.6): the stack's entry holds the
position, the composition **blits** the window's frame into the screen
carve at it (word stores), the display service's flush puts it on the
display, and the answer follows the flush — the frame lands whole (the
protocol's sixth seam). The row's ready flag and the recorded rect are
the compositor's state; the requests that arrive while a flush is in
flight are stashed and served after. **Verbs 15 and 16 (T8.6)** are the
compositor's stack's verbs: `win_focus(grant)` records the focused
window and — since T8.13 — raises it to the stack's top, the next
composition painting it over the rest; `win_move(grant, x, y)` sets
the blit's position — the x even (the blit's word granularity, reason
4), the bounds against the display's mode the compositor's to judge
(reason 4 outside). The owner and the id are the gate's checks on
both, and — since T8.13 — every stack verb answers reason 4 for a
grant that declared no role: the surface a role makes is the only
thing the stack acts on. **Verb 17 (T8.13, emo-desktop A9.1)** is the
role declaration the surface is: `win_role(grant, role)` makes the
buffer a surface of that role on the compositor's stack, at the
origin, until a move places it. The vocabulary is the gate's bounds
(0 toplevel, 1 popup, 2 subsurface, 3 panel, 4 wallpaper — past it
reason 4) and the owner and the id are its checks; which roles the
compositor implements is the compositor's answer — toplevel always,
popup, subsurface and panel since T8.15 (a popup or a subsurface binds
a parent with verb 19; a panel stands alone as the walk's topmost
strip), and the wallpaper since T8.27 (the desktop's own canvas under
every window, one to a machine, refused to `win_focus`). The protocol
carries no text (the seventh seam), so the caller, who chose the role,
is the one to name what it asked for. A second
declaration for one surface is reason 4 (a surface's role does not
change); a stack already holding eight surfaces is reason 5. The
composition a window present posts walks the whole stack bottom to
top over a carve cleared to the compositor's own background — the
last entry over the rest, a moved window's old place the background
again — carrying every surface whose row is ready, so the frame the
client presented lands whole with the rest of the stack in it (the
sixth seam). The death-side reclamation: a window whose owner dies
without a close has its run reclaimed, its row emptied and its
surface taken off the stack by the compositor's supervisor (T8.6's
death-notice flow, T8.13's prune).

**Verb 18 (T8.13, emo-desktop A9.1)** is the input side of the second
seam: `input_info(index)` answers the index-th pointer's axes — the
maxima the device's own config states, packed the way the display's
mode is (the X's in bits 32..63, the Y's in bits 0..31) — the range a
program scales the stream's absolute reports to the display by, as
the compositor scales its cursor. One pointer is the first answer,
not the only shape; an index past it is reason 4, the input service's.

Verb 12 (T8.3, `input_read`) is the machine's input beyond the serial:
the next event of the input service's merged stream, blocking until
one exists. The answer packs the event into one word — the type in
bits 48..63, the code in bits 32..47, the value in bits 0..31 — the
virtio-input device's own event types riding verbatim (0 the
separator, 1 a key, 2 a relative move, 3 an absolute one) and one
machine type beside them: 0x454D ("EM") is the serial console's byte,
the byte in the value, the code 0. The stream merges three sources in
the one order they can name without a clock — the serial's bytes
first, then the keyboard's events, then the pointer's (T8.11: the
tablet's absolute reports — ABS_X and ABS_Y, codes 0 and 1, in the
device's own range — and its buttons, through the pointer driver's
ring, the way the serial's bytes reach the merge through theirs) —
and the machine's standing discipline holds: one reader at a time
(the service's mailbox is the wait queue; a read parks the caller and
the service until the stream has something). The device halves are
wired: each eventq's completion rides the PLIC (each input driver sets
its transport's IRQ number as a bit of the shim's mask cell), so the
devices' events wake the machine the serial's bytes do; an event the
sixteen pre-posted buffers of a device cannot hold at the moment it
fires is the one event that device loses. The pointer's reports also
move the compositor's cursor plane, which is no part of this verb: the
plane reads the driver's position cells and the stream carries the
events unchanged — a reader that wants the pointer reads it here, and
the sprite on the display is the compositor's (T8.11, the desktop ABI's
sprite memory). The wheel's relative events (type 2, codes 8
REL_WHEEL and 6 REL_HWHEEL) are the focused window's like the
press-at: the era's poll leaves them to the focused reader while the
ground's focus takes and drops them (T-47), and the terminal's grid
reads them as its scrollback offset.

The stream's third machine type is the global shortcut (emo-desktop
M36, EmoOS T16.1): 0x5343 ("SC"), the code 0, the value the chord's
id. The input service parses the chords itself — Alt is the layer's
modifier, Ctrl and Shift stay the applications' — and a chord's key is
**consumed** at the head, whatever reader the head was meant for; the
service's one pending shortcut cell then answers the **panel's owner's**
held read, the shell hearing the chord whatever window holds the focus.
The first row is Alt+1..4, the desks: the value is the desk (0..3). A
shortcut no panel's owner waits on stays pending, and the next chord
replaces it; a second chord before the shell reads is the one the
layer drops. The vocabulary's growth is the table's: a new chord is a
code range and a value, and the delivery — this event, the panel
owner's read — is the same.

The stream's fourth machine type is the resize (emo-desktop M39,
EmoOS T20.1): 0x5253 ("RS"), the code the grant, the value the new
size packed `w << 16 | h`. A `win_resize` pushes it beside the exits'
and the pipes' own side-channel words — the events on the compositor
page's ring, one seat an owner's word — and the input service answers
it for the **resized surface's owner's** held read, whatever window
holds the focus: the surface's own new size is its owner's news, the
re-lay's trigger. A full ring drops the event (the verb's answer named
the new base; the event is the poll's news, the bound the seats').

The disk ELFs' verb (T8.16, emo-desktop A11.1, verb 24) is
`exec(name, name_len)`: the program the filesystem names becomes a
process of its own. The name is judged like the filesystem's — inside
one readable segment of the caller's own (the per-process check: a
disk ELF's caller is judged by its image's segments, the boot image's
by its own) — copied into the exec page inside the trap, and routed to
the process service, which reads the volume through the filesystem
service, parses the image the boot loader's way (the magic, the
class, the machine, the program-header table's shape), copies its
loadable segments into a contiguous run of allocator blocks, builds
the child's table off the image's own segments at the addresses it
was linked to, and enters it at the ELF's entry. The answer is the
child's pid number, `wait`'s argument; the child's exit answers it.
"no such file" (reason 6) for a name the volume does not hold;
reason 5 while another exec request is staged, past the image cells'
256-pid bound, or when the machine cannot back the image or its
scratch. The per-image world is the round's substance: the boot
image's own segment table stays the global one it has always been,
every exec'd image carries a record of its own (the count, the rows,
the entry, the run), the gate's checks and the table builder read the
caller's record by a per-pid cell (one write per pid ever — the
dead-owners' discipline), and the death walks the image's run home
block by block, the record and the cell cleared behind it. One exec
request at a time (the busy cell, held from the staging to the
pickup); one exec'd image's arena rides the shared cells at a time
(the bound A11.2's two-desktop acceptance grows).

The clipboard (T15.1, emo-desktop M34) is the gate's own pair — no
service between. The bytes ride one page above the notification
service's (`.emo_clip`, `0x87007000`), the length rides the
compositor's page past the shape pads (`0x87008DC8`, the compositor's
`+3528`), so the clipboard outlives every app and the compositor's
instances both. The write is the focused surface's owner's — the app
the stream's copy key reaches — and a background caller is refused
(reason 3); the read is any process's, because a paste is the focused
app's by the same routing and the bytes are no secret. The gate copies
in and out inside the trap, one byte a volatile load and store
through the caller's own table (the console's staging's discipline),
and a trap does not yield: no reader sees half a selection. The bound
is the page's 4096 bytes; a longer write is the argument refusal. The
clipboard is RAM — it survives every process and the compositor's
restarts, and ends with the machine.

## The user surface

User code does not spell the raw ecall. The `syscall` package — its
own package, distinct from the hosted `os` — is the gate's user side: the
typed Emo surface, and the only thing user code sees of the boundary.
It admits the `riscv64` target alone; the raw `ecall` lives in its own
bodies and nowhere else a user program writes.

- `syscall.exit(code)` — the exit verb; never returns. The root's exit
  ends the machine; a spawned process's exit answers its parent's
  `wait`.
- `syscall.poweroff()` — the desktop's power-off (verb 71, T-48): the
  machine ends through the root's exit route and a granted call never
  returns; the caller must be the panel's owner, the root pass, or the
  focused surface's owner, and a background caller answers
  `(R.error, "not writable")`.
- `syscall.write(buf, len)` — the write verb, answering
  `(R.ok, the byte count)` or `(R.error, why)` by the error
  convention — the gate's refusal reasons as the message that names
  them (`"outside the caller's memory"`, `"not writable"`,
  `"bad argument"`, `"the kernel is out of a resource"`,
  `"unknown verb"`).
- `syscall.read()` — the next input byte, blocking until one exists.
- `syscall.input_read()` — the next event of the merged input stream
  (T8.3, verb 12), blocking until one exists; the packed word the
  verb's section above describes.
- `syscall.present(grant, x, y, w, h)` — the desktop segment's commit
  (T8.4, verb 10), answering `(R.ok, 0)` or `(R.error, why)`.
- `syscall.output_info(index)` — the desktop segment's enumeration
  (T8.4, verb 11), answering `(R.ok, the packed rect)` or
  `(R.error, why)`.
- `syscall.win_new(w, h)` — the window buffer's creation (T8.5,
  verb 13), answering `(R.ok, the packed frame number and grant id)`
  or `(R.error, why)`.
- `syscall.win_close(grant)` — the window buffer's release (T8.5,
  verb 14), answering `(R.ok, 0)` or `(R.error, why)`.
- `syscall.win_focus(grant)` — the compositor's focus (T8.6, verb 15),
  answering `(R.ok, 0)` or `(R.error, why)`.
- `syscall.win_move(grant, x, y)` — the compositor's move (T8.6,
  verb 16), answering `(R.ok, 0)` or `(R.error, why)`.
- `syscall.win_role(grant, role)` — the surface's role declaration
  (T8.13, verb 17): the buffer becomes a toplevel (0) surface on the
  compositor's stack, or `(R.error, "bad argument")` for the roles the
  compositor refuses — popup (1), subsurface (2), panel (3), each by
  its number; the caller who chose the role names it — as for a second
  declaration, a role past the vocabulary, a grant that declared no
  surface at any stack verb or present, or a roleless stack slot left
  by `"the kernel is out of a resource"` at the ninth.
- `syscall.input_info(index)` — the pointer devices' enumeration
  (T8.13, verb 18): `(R.ok, the axes packed)` — the X's maximum in
  bits 32..63, the Y's in bits 0..31, the device's own answer a client
  scales the stream's absolute reports by — or `(R.error, "bad
  argument")` for an index no device answers.
- `syscall.spawn()` — a new process enters this image's top level on a
  fresh stack, answering `(R.ok, the child's pid number)`; the child
  knows it is the child by what the image's own memory holds (the
  spawned pass re-enters the program sharing the image), and the pair
  coordinates through raw cells or the console.
- `syscall.wait(pid)` — the exit of the child with that pid number,
  blocking until it happens, answering `(R.ok, the exit code)`.
- `syscall.file_write(name, name_len, buf, len)`,
  `syscall.file_read(name, name_len, buf, cap)`,
  `syscall.file_list(buf, cap)`, `syscall.file_remove(name, name_len)`
  — the filesystem verbs (T7.2), each answering `(R.ok, the answer)`
  or `(R.error, why)`; the reasons the earlier verbs name, plus
  `"no such file"` for reason 6. The names and the bytes are raw
  addresses in the program's own memory, like `write`'s buffer.
- `syscall.clip_set(buf, len)` — the clipboard's write (T15.1,
  verb 34): the bytes at `buf` replace the clipboard whole, answering
  `(R.ok, 0)`; a caller that is not the focused surface's owner is
  `(R.error, "not writable")`.
- `syscall.clip_get(buf, cap)` — the clipboard's read (T15.1, verb
  35): as many bytes as fit land at `buf`, answering
  `(R.ok, the count)`.

Programs pin it like any package (`deps { "syscall" = "0.1.0" }`) and
resolve it from the bundled registry. The kernel profile refuses it
along with the rest of the standard library — the kernel builds on
`core` alone and never requires its own userland; the user profile is
an ordinary program, and the packages' own target declarations govern
what it may require.

## The supervisor checks

Every pointer argument is checked before the gate acts, against the
segment table the loader parked when it staged this image (each
`PT_LOAD`'s range and ELF `p_flags`): the whole range
`[buf, buf + len)` must lie inside **one** segment — a call that spans
segments is refused, not split — and that segment must carry the
permission the access needs: a destination the gate writes into (a
read's buffer, the listing's) needs `W`, a source it lifts (the
write's bytes, a name, the exec's texts) needs `R` only — since T1.0
the image's own text and rodata serve `write`, and the C library's
bounce copy is the stack buffer's fallback, not every write's road.
The range check is written overflow-safe (`len > end - buf`, never
`buf + len > end`), a zero length inside a segment that carries the
permission answers 0, and the range-versus-permission distinction is
honest: a range that some segment covers but no segment with the
needed permission covers is reason 3, a range nothing covers is
reason 2. A write longer than the gate's staging
page carries (2048 bytes) is reason 4 before anything is copied.

Since SV39's per-process tables (T6.2) the check and the use are one
trap: the write's bytes are copied into the kernel's staging page by
the same trap that checked the range — the gate reads the caller's
memory exactly once, through the caller's own table with SUM — and the
console service prints from that copy on the kernel's own table, which
maps none of the caller's memory. Before the per-process tables the
service read the caller's buffer directly through the window's alias;
the copy-in at the gate is the honest form the tables make necessary
(and closes the read-after-check race the direct read carried).

The checks remain the supervisor's word on top of the mapping — a
refusal is an answer, not a fault — and the mapping is the hardware's:
since T6.2 a pass's own table maps its image's segments with U and
nothing else, so a wild pointer that slipped every check would still
be the hardware's page fault, not a landing.

## The fixed addresses

The kernel-side layout the loader and the gate share (the kernel's
`link.ld` gives the `.emo_user` section its page):

| Address | Contents |
| --- | --- |
| `0x87002000` | the embedded user image's start (the boot stub parks it) |
| `0x87002008` | its end |
| `0x87002010` | the staged entry (0 = nothing staged) |
| `0x87002018` | the segment count |
| `0x87002020` | the segment table: eight slots of (start, end, flags), 24 bytes each |

The frame allocator's page (T5.3, `.emo_frames`, a page above) is the
kernel's own — its freelist head, the free and total block counts, the
region's bounds, the take and give tallies, and the claimed bitmap —
written by `frames.emo` alone; the account the machine prints as its
last line (`frames <taken> <given>`) reads the two tallies.

| Address | Contents |
| --- | --- |
| `0x87003000` | the freelist head (a free block's base; 0 = the region is spent) |
| `0x87003008` | free blocks |
| `0x87003010` | blocks the region holds |
| `0x87003018` | the region's base (the image's end, rounded up to a block) |
| `0x87003020` | the region's end (`0x87000000`, the tick ring's page) |
| `0x87003028` | blocks taken so far |
| `0x87003030` | blocks given back so far |
| `0x87003040` | the claimed bitmap: one bit per block, eight words |

The user side of the page (T5.1) sits in the user profile's own cell
page at the top of RAM — three words the user stub parks and the
kernel's trap shim reads and writes at every U-mode boundary crossing,
so the user image's own allocator charges whichever pass is running:

| Address | Contents |
| --- | --- |
| `0x87fff000` | the user image's `emo_program` entry (the process service starts spawned passes here) |
| `0x87fff008` | the address of the user image's arena cursor (its root slot's word) |
| `0x87fff010` | the address of its arena end |
| `0x87fffff0` | the dash word (emo-desktop M38's A38.2) — the loader's second word, the user image's to read: `0x44415348454D4F21` ("DASHEMO!") runs `dash-test.sh`'s acceptance at the root's shell stage, zero leaves the volume's dash to the terminal's own session |
| `0x87fffff8` | the boot word (T18.4's re-cut) — the machine's loader writes it before the boot, no stub and no shim touches it, and the kernel and the user image each read it at their entry: zero is the plain boot, `0x50524F4F46454D4F` asks the proof chain (the kernel's five readers' proof, then the user image's chain), any other word is the kernel's loud end (`boot word 0x…`, then the poweroff) |

For a user pass the arena cursor and end crossing this boundary (between
the user root slot's words and kernel slot words `576`/`584`) are physical
addresses, never `koff`-shifted high-alias ones: U-mode `emo_alloc` links
and reads freelist nodes in the physical domain its page tables map, and
the trap shim saves and restores the pair without shifting it. Kernel S-mode
green threads keep their high-alias slot words.

The boot word is the page's last word on purpose: the stub's and the
shim's cells grow up from the page's base, and the two never meet; the
dash word sits right below it, out of the kernel's own read (the
kernel judges the last word alone, so a dash tag beside it is no
refusal). The loader is QEMU's generic device — `-device loader,addr=0x87fffff8,
data=0x50524f4f46454d4f,data-len=8`, `run.sh`'s own line and
`start.sh --proof`'s; the dash ride adds the second device at
`0x87fffff0` (`start.sh --dash`); a plain boot carries no device and
the words are RAM's zero.

The filesystem's pages (T7.2, `.emo_fs`, three pages from
`0x87005000`) hold the service's pid cell the gate routes by, the
supervisor's pid cell the runtime's death notice posts to, the stash,
and the four request slots the gate fills; the layout is in
[`docs/fs.md`](fs.md).

The signals' pages (T1.6, `.emo_sig`, nineteen pages from
`0x87018000`): the trap shim's two staged cells (the ecall's frame base
and slot index), the pending and blocked words, the dispositions, the
active marks, and the saved frames (576 bytes a process slot). The
trampoline page is not a section of its own: the boot stub writes its
three words at `0x87ffd000`, and every table maps it RX with U.

The pipes' pages (T1.5, `.emo_pipe`, seven pages from `0x87010000`):
the binding map (one byte per pid and fd, 256 pids of sixteen), the
per-pid request records the gate stages (48 bytes each), the eight
pipe blocks of 1024 bytes (the counts, the cursors, the parked ends'
pids, the watch's two words, the 768-byte ring), and the ready ring
the watch posts (M38: a head, a tail and eight seats).

The clipboard's page (T15.1, `.emo_clip`) sits a page above the
notification service's at `0x87007000`, its bytes up to the page's
end; the length rides the compositor's page at `0x87008DC8` — the
state that outlives the compositor's instances keeps the clipboard's
claim with it.

The user window is `[0x87100000, 0x88000000)`; the user profile links
at its base.
