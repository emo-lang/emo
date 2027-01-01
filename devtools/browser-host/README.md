# Emo browser host

The browser twin of the compiler's Node wasm host
([`src/emo_codegen/wasm/wasm_host.mjs`](../../src/emo_codegen/wasm/wasm_host.mjs)):
a static page that loads a WasmGC module `emo build --target wasm`
emits, supplies the same twenty `emo` imports, and prints what the
module prints into the page.

## Run it

Serve this directory (ES modules do not load from `file://`), build an
artifact, and open the page with the artifact's URL:

```console
$ emo build main.emo --target wasm -o demo-wasm.wasm
$ python3 -m http.server 8090 &
$ open 'http://127.0.0.1:8090/index.html?wasm=demo-wasm.wasm'
```

The `wasm` query parameter is any URL; the default is `module.wasm`
beside the page. The status line tracks the run (`loading` → `running`
→ `exited`, or the trap / abort in red), and the pane below carries
every line the module prints.

## What the browser answers

The import object is the Node host's, protocol and sentences alike —
`(ptr, len)` strings into the exported linear memory, syscalls
answering `(tag, size)` with the payload waiting for the guest's
`fetch`, `float_str` writing at the fixed scratch 60000. The doors a
browser can actually honor:

- `println`, `abort`, `float_str` — the pane, byte-identical with the
  Node host's output (the `%g` formatter is the same rule);
- `rand_bytes` — `crypto.getRandomValues`, the browser's CSPRNG;
- `time_now_ms`, `time_mono_ns` — `Date.now` and `performance.now`;
- `os.write` to stdout or stderr — through to the pane;
- the `canvas` package's drawing doors — Canvas 2D calls on the
  `<canvas>` element above the pane (`canvas.clear`, `rect`, `line`,
  `text`, `set_clip`/`clear_clip`, `set_font`; a colour is the packed
  RGBA word the scene's `Color.to_int` answers), and `canvas.size`,
  which takes the module's canvas in CSS pixels: the element's CSS
  size follows it and the backing store is the CSS size times the
  device's pixel ratio, so a retina screen paints at its own
  resolution while a scene pixel stays a CSS pixel to every
  coordinate the doors take;
- the `canvas` package's event doors — `frame_request` as one
  `requestAnimationFrame` per tag, `timer_request`/`timer_cancel` as
  one `setInterval` per tag, `input_focus`/`input_caret` on a hidden
  `<input>` the typed text and the keys ride through. The page wires
  the canvas's pointer events and the input's text and keys to the
  module's `deliver` and `pointer` exports, raw events under the host
  tag `-1`.

Everything else refuses the way the Node host refuses with no
`--dir`: a browser grants no file system, so every path door answers
`not granted (no grant was given)` and every descriptor but stdout and
stderr is bad. A program that needs the file system has no business in
a browser; the refusal is the honest answer, not a silent substitute.

## Host requirements

The module is WasmGC, so the browser needs garbage collection:
Chrome/Edge 119+, Firefox 119+, Safari 18.2+ all enable it by default.
Node 22+ runs the same artifacts through the compiler's own host.

The two hosts are independent files on purpose: the Node host carries
`node:` imports at its top, so a page cannot import from it, and the
shared pieces (the exchange protocol, the `%g` formatter) are small,
pinned by goldens on both sides, and copied with a pointer back to the
rule's reasoning.
