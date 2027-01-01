# emo/ui_web

The web backend: the `ui` core's tree painted onto the wasm target's
`canvas` doors, running in a browser through
[`devtools/browser-host`](../../../devtools/browser-host). It is the
fifth painter beside AppKit, GTK 4, the framebuffer and the headless
debug form, and it declares the `wasm` target alone.

## What it is

- **The box model is the macOS backend's walk**, verbatim (`box.emo`):
  the core's arithmetic in points, every leaf placed at an absolute
  frame from a diff. The browser has a layout engine, but a tree
  rebuilt on every event is not what CSS layout is for.
- **The paint is a full repaint per frame.** The canvas holds no
  widgets, so `patch` lays out the diff and paints the whole tree: the
  page ground, then each leaf — its look's fill (rounded at the
  style's radius), then its own paint. The scene's ops land through a
  `Painter` that translates into the doors, the canvas frame's origin
  added to every point.
- **The text metric is the core's `ui.text_width`** (0.6 of the size
  per byte) — the same number the layout measures with, so a label
  sits in the box its measurement named on every host. A browser's
  real type is wider or narrower than that estimate; the estimate is
  what keeps layout deterministic across backends.
- **The events follow the toolkit backends' shape.** The browser host
  delivers raw events under the host tag `-1` — no registration can
  hold it, so a raw event never collides with an application's own
  tag — and the backend maps them: a text or a key rides to the
  focused field's tag, a release on a button delivers the button's
  tag, a pointer over a canvas hands the canvas its own local point
  through the pointer sink, a wheel over a viewport delivers on the
  viewport's tag. The layout is the hit table; paint order is z order,
  so the scan runs backwards.
- **`run` drives nothing**: the browser is the loop. A frame the
  application asks for comes back through `canvas.frame_request`, a
  heartbeat through `canvas.timer_request`, both as deliver events on
  the application's own tag.

## The convergence corpus

`corpus/` is the web entry into the convergence corpus (`emo/ui_corpus`)
— the same shared application, the same `0,0,1,3=hi,3^10,2` script,
pinned to the same `expected.txt` as every other backend. The
interpreter has no host to fire events, so the entry steps the script
through the backend's step doors (`deliver`, `deliver_text`,
`deliver_key`), the debug entry's own spelling; the browser host fires
them for real from the compiled artifact.

The `update` lines are byte-identical on the interpreter, on the wasm
artifact under the Node host, and in Chrome.

## Building for the browser

```console
$ emo build main.emo --target wasm -o app.wasm
$ python3 -m http.server 8090 &
$ open 'http://127.0.0.1:8090/devtools/browser-host/index.html?wasm=/path/to/app.wasm'
```

The Chinese translation of this README is
[`README.zh-CN.md`](README.zh-CN.md).
