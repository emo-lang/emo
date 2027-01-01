# The `ui_web` Package

The web backend: the portable tree laid out in points by the macOS
backend's box model and painted onto the wasm target's `canvas` doors,
running in a browser through `devtools/browser-host`. It is a package
of its own — `emo/ui_web`, pinned against `emo/ui` and the standard
library's `canvas` package — and declares the `wasm` target alone.

## Using the package

```emo
import "emo/ui"
import "emo/ui_web"
```

The package is `emo/ui_web` version `0.1.0`; a manifest pins it, `emo/ui`
and `canvas` in `deps`. It builds on the `wasm` target alone; the other
targets refuse it at resolution, and the interpreter runs it with every
door rendering its op as a text line.

## The backend

```emo
def backend(width Float64, height Float64) Web
def effects(b Web) ui.Effects

class Web {
  def init(width Float64, height Float64)
  def set_ground(color Int64)
  def resize(width Float64, height Float64)
  def window() ui.Window
  def mount(root ui.Node, events ui.Events, pointer ui.Pointer)
  def patch(old ui.Node, next ui.Node)
  def run()
  def deliver(tag Int64)
  def deliver_text(tag Int64, text String)
  def deliver_key(tag Int64, key Int64)
  def point(tag Int64, kind Int64, x Float64, y Float64, dx Float64, dy Float64, mods Int64)
}
```

`backend(width, height)` is the value an application passes to
`ui.run` — and, with `effects`, to `ui.run_subs`, the two entry points
taking the backend and the clock separately while both come from one
`Web`; `width` and `height` are the canvas's size in points, the frame
every layout starts from, named to the host through `canvas.size` at
the mount. `set_ground` names the colour `clear` fills before a frame
paints (the default is the dark page `#131722`), and `resize` reflows
the next frame into a new size and names it to the host.

A frame is a full repaint: `patch` lays out the diff, resets the focus,
clears, and paints every leaf — its look's fill rounded at the style's
radius, then its own paint. The scene's ops land through a `Painter`
that translates into the doors, the canvas frame's origin added to every
point; a `Line` paints solid, a `Text` at its anchor measured by
`ui.text_width`. An `Image` paints its source as a placeholder label
until the image door earns its place.

The step doors are the debug backend's own, spelled through the
`canvas` package's stepping doors: `deliver` a click, `deliver_text` a
field's typed text, `deliver_key` a key on the focused field, `point` a
pointer event. The interpreter has no host to fire events, so a corpus
scripts its run through them; the compiled artifact takes the same
events from the browser host for real.

## The events

The browser host delivers raw events under the host tag `-1` — no
registration can hold it, so a raw event never collides with an
application's own tag — and the backend maps them:

- a text or a key rides to the focused field's tag — the field the
  tree marks with `ui.focused_input`; with none marked there is
  nothing to receive them;
- a release on a button delivers the button's tag;
- a pointer over a canvas hands the canvas its own local point through
  the pointer sink, the code the ui core packs;
- a wheel over a viewport delivers on the viewport's tag.

The layout is the hit table; paint order is z order, so the scan runs
backwards. `run` drives nothing — the browser is the loop.

The effects clock (step 99) is `effects(backend)`: the loop hands it
the model's current set after every delivery, and it replaces the
host's schedule whole, so a subscription the model stops naming stops.
Each subscription translates by its own tag — a `timer` and a `once`
are the host's periodic timer at the subscription's period, a `frame`
the host's animation frame, asked for again each time it comes back so
it keeps ticking while the model names it. A `once` is the periodic
timer the application drops when it arrives (the manual clock's own
rule); a `resize` is recorded but never fires, a module-sized canvas
being the host's to size.

A **channel with a url** — `ui.on_stream(tag, url)` — is a WebSocket
the host holds open: every text message arrives as a deliver event on
the tag with the message as its text, so a tick reads the way a click
or a timer does. The stream opens when the model names the
subscription and closes when the model drops it, the channel set
replacing whole like the timers; a url that changes reopens. The
socket never crosses — the model named a url and reads what comes.
`web/stream/` is the proof: a feed of three ticks, the subscription
dropped on the third, the fourth message never heard and the close
frame seen at the server. A `channel` without a url is the backend's
own source, and this backend has none.

## The box model

`box.emo` is [`ui_macos`](ui_macos.md)'s box model verbatim — the core's
`Style` measured in points, every leaf placed at an absolute frame from
a diff:

```emo
def layout(root ui.Node, width Float64, height Float64) Array[Draw]
def layout_of(p ui.Patch, width Float64, height Float64) Array[Frame]
```

The text metric is the core's `ui.text_width` (0.6 of the size per
byte), the same number the layout measures with, so a label sits in the
box its measurement named on every host.

## The gate

The convergence corpus is the proof: `web/corpus/` runs the shared
application through the `0,0,1,3=hi,3^10,2` script and pins the same
`expected.txt` every other backend pins — byte-identical on the
interpreter, on the wasm artifact under the Node host, and in Chrome.
