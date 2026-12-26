# emo-desktop

The desktop above the gate: a composited-window GUI for EmoOS, written in Emo — the screen, the pointer, the glyphs, the windows, the dock, the desktop's own face (the wallpaper, the header bar, the icons on it), and the apps, one language from power-on to the desktop. It is the continuation of EmoOS's single-language closure into the last layer the machine has: after the kernel, the services, the shell, and the console UI, the desktop is the proof's next mile.

emo-desktop is a project of its own beside [`projects/emo-os`](../emo-os) and [`projects/emo-ui`](../emo-ui), and the boundary between them is the machine's own: **the gate.** Everything below the gate — device drivers, the compositor's mechanism, gate verbs, address-space and frame plumbing, the ABI's stability contract, the smoke's display leg — is EmoOS's and lives in the EmoOS tree. Everything above the gate — the framebuffer backend, the fonts, the desktop shell, the apps, their hosted corpus — is this project's.

Chinese translation: [`README.zh-CN.md`](README.zh-CN.md).

## Position

- **Wayland/Quartz shape, QNX Screen lineage.** A compositor owns the scanout; clients render into authorized buffers and present them; input is a unified event stream. This is the same lineage EmoOS's microkernel already claims, applied to pixels.
- **A package collection, not a second image.** The kernel embeds exactly one user image; through M7–M10 the desktop rides that image as packages (`import`ed by the boot image, the `syscall` stub package's precedent). At M11, when programs load as ELFs from the filesystem, the apps become disk ELFs in place — the structure does not change.
- **Hosted core, metal shell.** The fb backend's logic (measure, place, clip, blend against a buffer interface) is portable Emo that runs hosted in the corpus and on the metal; only the thin raw shim (`peek`/`poke`) is riscv64's alone. The dual-run discipline EmoOS proved carries up. The core is landed as [`fb/`](fb/) — the packages `emo/ui_fb` (the core, carrying its pointer sprite since A8.2 and, since A14.2, its type — Inter and JetBrains Mono rasterized from the faces in `fb/fonts/`, which ship beside their SIL Open Font License texts — in place of the bitmap font A8.1 drew), `emo/ui_fb_canvas` (the hosted surface), `emo/ui_fb_frame` (the first frame) and — since A9.1 — `emo/ui_fb_win` (the window shell's windows), with their tests, goldens and gate (`fb/check.sh`); beside them the first apps (`fb/apps/`, `emo/ui_apps` — the counter, the file browser and the editor, each a corpus package the desktop's own gate runs beside the family's), the apps' own program trees (`fb/apps/counter/` and its siblings — the disk ELFs' sources, one `main.emo` session each; since EmoOS T8.21 also `fb/apps/spin/`, the busy no-window app the kernel's preemption proof execs) and their shared metal package (`fb/winbuf/`, `emo/ui_fb_winbuf` — the window buffer's raw shim, the input's seat in its table and raw modes), and the shell's chrome (`fb/desktop/`, `emo_desktop`); the carve surface behind the shim lives with EmoOS's user image, and the first frame the core paints through it is what the machine's screen shows at boot — one digest read off the carve, the hosted canvas and the display alike.

## Naming — decided

- The project directory: **`projects/emo-desktop`** (not `emo-gui` — two `ui`-headed top-level projects would be a chronic confusion; decided 2026-10-31).
- The framebuffer backend package: **`emo/ui_fb`** — EmoUI's sixth backend, joining the interpreter, TypeScript, wasm, BEAM, and console families.
- The desktop shell package: **`emo_desktop`** — a flat system name, the `emo_os` precedent.
- The first apps' package: **`emo/ui_apps`** — one family package, the three apps its submodules, each a corpus package in `emo/ui_corpus`'s discipline.
- The directory names the project; the package names name the family.

## The roadmap

| Milestone | Scope | Status |
| --- | --- | --- |
| M7 — The screen | the virtio-gpu path, the screen carve, the first full-screen frame, present | complete |
| M8 — Glyphs & pointer | bitmap fonts, the pointer sprite, the input merge, the Elm loop on metal | complete |
| M9 — Windows | the composited window loop, drag, focus, kill-and-restart, the growth contract's five increments | complete |
| M10 — The desktop | the EmoUI fb backend whole, the dock, the first apps | complete |
| M11 — Honest multi-app | ELFs from the filesystem, per-image segment tables, per-process gate checks, two images on one desktop | complete |
| M12 — The desktop shell era | the dock's tiles launching the disk ELFs, the exits riding the merged stream to a shell that never waits, the REPL's feed and `exec` | complete |
| M13 — The macOS face | the wallpaper's art, the header bar, the desktop's icons, the machine's desktop reads as one | complete |
| M14 — The HD desktop | 1920×1080, real typefaces, the rounded-and-shadowed primitives, the translucent chrome, the drawn icons, the shared title bar and the antialiased pointer | complete |
| M15 — Motion | the composition measured (~230 ms whole-screen, ~36 ms window-sized), the damage rectangle, the first animation: the apps' windows rise on open and sink on close | complete |
| M16 — The window's own menu | the bar's one round button and the dropdown it opens — Maximize, Minimize, Quit — on the press-at wire, the bar a drag handle, the minimized entry with the dock tile's way back, the maximize the scale's whole multiple | complete |
| M17 — The type at any size | outlines from the faces, the rasterizer, the strike at any pixel size, the ink migrated | complete |
| M18 — The Wayland gate | the pure-Emo `wayland` client package on `c`: the wire codec, the fd passage, the shm tier, the first frame on a real compositor | complete |
| M19 — The seat | `wl_seat`, `wl_pointer`, `wl_keyboard`, the virtual-device injection, the graded keymap fd | complete |
| M20 — The face rides Wayland | `LiveEye`/`LiveInput`, the corpus application live under headless sway | complete |
| M21 — The dock clicks | the pointer's click path, the desktop face painted per frame | complete |
| M22 — The tree takes the pointer | the paint walk's rect export, the launched app's tree painted in-frame, a click driving the app's update | complete |
| M23 — The keymap decodes | the compiled xkb keymap parsed, keys delivered by keysym name | complete |
| M24 — The apps become windows | a launch stands the app up as its own toplevel, the seat's focus routes its words | complete |
| M25 — Notifications | the `notify` verb family and the notification service, the shell as the center — the toast, the history, do-not-disturb | complete |
| M26 — The clock | the board's RTC as the time verb, the bar's clock and the calendar panel reading wall time in UTC | complete |
| M27 — Workspaces | four desks the compositor's own: the window's assignment verb, the shell's switch, the bar's pager reading the packed state per paint | complete |
| M28 — The launcher and the lock | the dock's first tile the search face's door — the volume's `.elf` packages enumerated, filtered, launched — and the session the lock takes behind the opaque face, the account file crypto's own digest | complete |
| M30 — The skin's ground | `win_format`'s ARGB8888 and the walk's per-pixel source-over (the launcher's panel the first ARGB surface), and the shape's words — `win_shape`'s radius and softness per surface, the toplevels' 10 and 16 the defaults, every role wearing the corners and the ring | complete |
| M31 — The wallpaper's art and the icons | the wallpaper the volume's own RLE file (`gen-wallpaper.py`'s render, decoded at boot), the palette's extraction feeding the chrome its accent and materials, and the icon family's strikes dressing the dock's tiles, the launcher's rows and the notification rows from the shapes file | complete |
| M32 — The motion layer | the easing's vocabulary (`emo_motion.emo` — the square's decay, the mirror, the spring) in the desktop package, the focus's arrival the sweep (four frames on the window's bar), the launcher's face sprung home, the workspace's pager accent sliding cell to cell across the bar (D13: the cut stays hard, the chrome animates); the dock's hover and the toast's slide-in parked on the metal, their painters and pins standing (found-not-fixed: the walk's digest off by one, the toplevel's off-mode seat hangs the walk) | complete |
| M33 — The text kernel | the editor's buffer and caret — insert at the caret, Backspace and Delete with the rows' join, the arrows, Home and End — the raw Elm loop (`ui.run_raw`) so a keystroke needs no tag table, and the seat's US layout at Shift's and Ctrl's levels (`Ctrl+Q` quits, `Ctrl+S` saves an editor) | complete |
| M34 — The clipboard | the machine's clipboard above the gate: `clip_set`/`clip_get` as the gate's own pair (the bytes on `.emo_clip`, the length on the compositor's page, the write the focused app's, no service between), the corpus's `Clipper` seam, and the editor's `Ctrl+C`/`Ctrl+X`/`Ctrl+V` over the caret's row | complete |
| M35 — The selection | Shift with the movements extends a selection from the anchored caret, the framebuffer's marked span blends the highlight behind the bytes (`ui.marked_text`, the one property a backend may ignore), and the editor's copy, cut, typing, Backspace/Delete and paste honor or replace it | complete |
| M36 — The global shortcut layer | Alt+1..4 parsed by the input service below every app and delivered as the stream's 0x5343 event to the panel owner, whatever window holds the focus; the shell's dispatch switches the desk and repaints the chrome — the layer Alt-Tab and the overview will ride | complete |
| M37 — The dark face | the skin's tokens (a Geist-like neutral ramp, the wallpaper's accent tokenized, 8 px spacing, radii 6/10/16, the shadow/opacity/motion recipes over `emo_motion`), Inter Semibold, kerning for the chrome's pairs, the unified window chrome (title bar, controls, the tab strip's base), the dock's and launcher's geometry, the top bar's status area and the cursor family — iterated on the hosted canvas first; zero new verbs (the working list: [`../../docs/unkernel-plan-list.md`](../../docs/unkernel-plan-list.md)) | planned |
| M38 — The terminal | a session over the pipes (verbs 55–60) and fork/exec's 0..2 inheritance, the shell as the child; the terminal window's mono cell grid (the emo-terminal evaluation's approach B), tabs, scrollback, selection, copy/paste, cursor blink, the ANSI subset; multiple sessions | in progress (A38.1 and A38.2 complete, A38.2's metal pins captured; the window's `poweroff` rides verb 71 and the dock's terminal tile rides `t`, A38.3's caret, scrollback and SGR subset landed, tabs, selection/copy-paste and cursor blink open) |
| M39 — The chrome's behavior | `win_resize` and the resize event, edge snap with the preview and double-click maximize, dock stacks and popovers with context menus, the Control Center's v1 (volume and brightness absent under D15), `sys_stats` and the top bar's meters, the in-window menu primitive | in progress (A39.1 complete; A39.2's machinery landed — the maximize toggle on the wire, the press-at delivery after it pending, docs/TASKS.md; A39.3–A39.6 open) |
| M40 — The system apps | Settings, System Info and About as disk ELFs — providers behind the D14 seam with fixtures — and the Files/Editor reskin with the wallpaper picker over the volume's RLEs | planned |
| M41 — The motion budget | the composition re-profiled after alpha and the RLE wallpaper, the optimizations the numbers name (the opaque fast path, the caches, damage-only repaint, direct scanout), M32's parked pair landed, the minimize genie, the dock's hover and bounce, the toast's slide, the Control Center's spring, Overview (B7) and Alt-Tab (B8) | planned |
| M42 — The materials | the cached blur (computed once at boot, the panels reusing it, a window moving underneath invalidating) and the glass's tint, noise and edge light — within the budget M41 measures, or the absence recorded under D15 and alpha plus scrim ship | planned |

The compiler track (the literal-width fix, the N-block arena, the frame-scoped pool) runs beside the ladder, not inside it — its tasks are the Emo tree's and the EmoOS tracker's.

## What the experience is — and is not

Reachable: composited windows, drag, focus, the mouse, real typefaces with antialiased glyphs, rounded and shadowed shapes, translucent chrome over the volume's own wallpaper art (emo-desktop M31's RLE file, decoded at boot), a dock, real apps (a counter, a file browser, an editor that edits at a caret, selects with Shift, and copies and pastes through the machine's clipboard; keyboard shortcuts switch desks from any window). Not reachable on this stack: GPU acceleration, blur, animation-grade frame pacing, hard real time. The honest feel is an early-90s workstation that grew a modern face. The architecture's growth path beyond that is part of the record: [`docs/assessment.md`](docs/assessment.md) carries the scalability contract (what is frozen, what may move, what may be added) and the full research discussion, including the decision points, decided ahead of M7 (2026-10-31).

Per-task checklists live in [`docs/TASKS.md`](docs/TASKS.md). The kernel-side half of every milestone lives in [EmoOS's tracker](../emo-os/docs/TASKS.md); the ABI's stability contract is [EmoOS's document](../emo-os/docs/desktop-abi.md).
