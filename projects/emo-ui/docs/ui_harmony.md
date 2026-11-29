# The harmony backend

The HarmonyOS (ArkTS) page is EmoUI's seventh host: the framebuffer's
pixel route onto the `harmony` compilation target. One declarative tree
runs through the Elm loop and the `ui_fb` backend, and the frame the
walk paints crosses to the page as bytes; the page's taps cross back as
tags through the framebuffer's own hit table. There is no native widget
mapping yet — v1 is the pixel surface, the browser backend's shape with
an ArkUI `Canvas` under it.

## The target

`emo build main.emo --target harmony` emits one self-contained
TypeScript file: the shared runtime core (`ts_core.ts`), the program,
and the harmony host half (`ts_harmony.ts`) — the same concatenation
the browser target makes, with the types kept, because the ArkTS
runtime compiles plain `.ts`. No Node strip, no tool beyond the
compiler.

The host half is the browser's single-pid shape: `console.log` for the
output (hilog on the device), one process context, and the `hm_*`
capability family:

- `hm_present(frame Bytes, w Int64, h Int64)` — the present bridge. The
  frame is the surface's own `Bytes` (XRGB8888, little-endian), which
  the host translates to RGBA8888 and hands the page.
- `hm_poll() Int64` — the touch queue: one packed word per call,
  `1<<56 | kind<<48 | x<<24 | y`, `0` when the queue is empty.

Two exports are the seam the page drives:

- `emoInstall(page)` — the page half: an `onFrame(rgba, w, h)` callback
  the host calls on every present. Installing replays the last frame,
  because the bundle's own `main` mounts before the page's
  `aboutToAppear` runs.
- `emoTouch(kind, x, y)` — one tap, packed into the queue.

The family gate mirrors the DOM family's: harmony admits `hm_*` and
`time_*`, refuses `dom_*`/`cv_*`/`clock_*` and the net/file/os halves;
processes and `receive` stay admitted, node-style. The checker types
`hm_present`/`hm_poll` in every frame.

## The backend

`emo/ui_harmony` (targets `["harmony"]`) holds the two pieces the
framebuffer core leaves to the host:

- `HarmonySurface` wraps the hosted canvas; every verb delegates, and
  `present` pushes `canvas.bytes()` through `hm_present` — a frame
  reaches the page exactly when the walk paints one.
- `HarmonyInput` implements the framebuffer's pull input
  (`next() (R, Int64)`): it polls `hm_poll` at 16 ms (`time.sleep`
  parks the task, so the page's own timers carry the wait), decodes the
  word, and reads the tag off the backend's button rect table through
  `ui_fb.Fb.tag_at` — the one read-only accessor the backend grew. Only
  a press (kind 0) delivers; a move or release wakes the poll and is
  dropped.

`ui_harmony.backend(w, h, strike)` wires the three: surface, input, and
the `ui_fb.Fb` over both, the input's resolver armed with the backend's
hit test. The application hands the result to `ui.run` and keeps
nothing else — `apps/calculator/harmony/main.emo` is the whole of it.

## The page

The DevEco probe project (a plain empty-ability app) imports the bundle
(`emoruntime/emo_app.ts`) and drives it from one page
(`pages/EmoCalc.ets`): an ArkUI `Canvas` sized in px units so its
drawing buffer is the frame's own geometry, `onReady` drawing the last
frame, `onTouch` (Down only) converting the viewport point through
`vp2px` and calling `emoTouch`. `projects/emo-ui/harmony/stage.sh`
builds the bundle, copies it into the probe project, and with `--hap`
assembles the HAP. The emulator does not start on macOS 27; a real
device (DevEco Run, or `hdc install` of the signed HAP) is the run.

## Limits

- Event-driven frames: a present happens on a paint; nothing animates
  until the clock round wires `clock_frame` to a vsync source.
- Press-only touches; no text input, no IME, no keyboard, no scroll
  physics — the model-owned pieces the core already carries are
  reachable, the toolkit-owned ones wait for the native-widget round.
- The 16 ms poll stands in for a parked wait; the processes/receive
  machinery is admitted on this target and can replace it.
- No accessibility, no IME, no system fonts — the strike's bitmap face
  is the type.
