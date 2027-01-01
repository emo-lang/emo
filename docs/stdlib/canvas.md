# The `canvas` Package

The wasm target's drawing surface: seven doors the browser host
answers with Canvas 2D calls, one Emo function each. The package is
the seam itself, not a layer over it — a call draws, and nothing else.
The compiler's Node host accepts the doors as no-ops (a headless run
of an artifact that draws stays a run), and every other target refuses
the package at the resolution gate.

## Using the package

```emo
import "canvas"
```

The package is `["wasm"]`-only: a manifest that declares it resolves
on the wasm target alone. `import "canvas"` needs
`"canvas" = "0.1.0"` in the manifest's `deps` block.

```emo
canvas.clear(0xFF131722)
canvas.rect(10.0, 20.0, 100.0, 50.0, 4.0, 0xFF336699)
canvas.text("BTCUSD", 8.0, 16.0, 13.0, 400, 0xFFD1D4DC)
```

## The units

- **A colour is the packed RGBA word** the scene's `Color.to_int`
  answers: `a << 24 | r << 16 | g << 8 | b` — `0xFF131722` is the
  opaque `#131722`. The same packing the ui core's `Look` carries, so
  a look's ink rides through as the door's word unchanged.
- **A dash is a code**: `canvas.dash_solid` (0), `canvas.dash_dotted`
  (1), `canvas.dash_dashed` (2). Anything else rides as its number.
- **A weight is 400 or 700**, the two faces a host honestly carries.
- **A coordinate is `Float64`**, CSS pixels in the canvas's own
  space: `x` grows right, `y` grows down, a text pen's `y` is the
  baseline.

## The doors

- `canvas.clear(color)` — fills the frame; the first call a frame
  makes.
- `canvas.rect(x, y, w, h, radius, color)` — a filled rectangle,
  `radius` rounding the corners (0.0 is the sharp corner).
- `canvas.line(x1, y1, x2, y2, width, dash, color)` — a stroked
  segment.
- `canvas.text(body, x, y, size, weight, color)` — a run of text at a
  pen; the family is what `canvas.set_font` last set.
- `canvas.set_clip(x, y, w, h)` / `canvas.clear_clip()` — clips every
  later op to the rectangle, then lifts the clip. Calls nest like
  saves and restores: every `set_clip` needs its `clear_clip`.
- `canvas.set_font(family)` — the family the text door renders with.
  An unknown family is not an error; the host answers with what it
  carries.

## The event half

Events re-enter through two exports the module always carries:
`deliver(tag, text, key)` for clicks, typed text, keys and ticks, and
`pointer(tag, code, x, y, dx, dy)` for the pointer — the code the ui
core packs (the kind in the low byte, the modifier bits above it: 1
shift, 2 ctrl, 4 alt, 8 meta). The sinks are the module's own
closures:

- `canvas.event_sink(f)` — registers the deliver sink; the host's
  deliver entry invokes it with `(tag, text, key)`.
- `canvas.pointer_sink(f)` — registers the pointer sink; invoked with
  `(tag, code, x, y, dx, dy)`.

The host delivers raw events under the host tag `-1` — no registration
  can hold it, so a raw event never collides with an application's tag;
  the backend maps them. The
scheduling doors ask the host for time:

- `canvas.frame_request(tag)` — one animation frame; the tag comes
  back through the deliver entry when the frame does.
- `canvas.timer_request(tag, ms)` / `canvas.timer_cancel(tag)` — the
  tag's periodic timer; a re-request replaces, the cancel stops.
- `canvas.input_focus()` — focuses the host's text affordance (the
  hidden input the typed text and the keys ride through).
- `canvas.input_caret(x, y, w, h)` — anchors the IME candidate window
  at the canvas rectangle the painted caret sits in.
- `canvas.image(src, x, y, w, h)` — draws the picture at `src` into
  the rectangle, scaled to fit. A relative `src` resolves against the
  module's own URL, so a program ships its pictures beside its wasm.
  A picture not yet loaded draws nothing this frame; the host repaints
  when it lands.
- `canvas.size(w, h)` — names the canvas's size in CSS pixels; the
  host sizes its element to match, so a canvas pixel is a CSS pixel and
  the frame the module paints is the frame the page shows. A later
  call resizes — the host clears the element, and the module repaints
  on its next frame.

## The streams

A stream is a WebSocket the host holds: `canvas.stream_open(tag, url)`
connects, and every text message arrives as a deliver event on the tag
with the message as its text — the module never sees the socket. Binary
frames are dropped (a tick is text); a close or an error ends the
stream silently, a protocol that wants them carrying them in its own
messages. A relative url resolves against the module's, like a
picture's src. Naming a tag's stream again with the same url is naming
it once; a different url replaces it. `canvas.stream_close(tag)` closes
it. The `ui_web` backend drives these through `ui.on_stream` — the
subscription is the model's, and the stream opens and closes with it.

The interpreter has no host to fire events, so the stepping doors
invoke the registered sinks by hand — the golden's path:

- `canvas.event_deliver(tag, text, key)` / `canvas.event_pointer(tag,
  code, x, y, dx, dy)` — invoke the stored sink now; a sink that was
  never registered is an error naming the door.

## Where the pixels are

The browser host ([`devtools/browser-host`](../../devtools/browser-host))
supplies the surface: an `<canvas>` element the doors paint through a
2D context. The interpreter has no surface, so each door renders its
own op as one text line through the same output channel `println`
uses — the op stream is the interpreter's golden form, the browser's
pixels are the compiled targets'.
