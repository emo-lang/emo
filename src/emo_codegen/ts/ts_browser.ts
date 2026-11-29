// The browser host for the TypeScript runtime: line-buffered console
// output, the one process context the page's root runs under, and the
// `dom_*` capability family. The compiler concatenates this file after
// ts_core.ts and strips the types, so the bundle has no host imports
// and never touches `process`.

let _browserPid: number | null = null;
let _browserPending = "";

// A browser has no process: each line prints as it completes, and a
// trailing partial line is flushed when the root body ends.
function browserWrite(text: string): void {
  _browserPending += text;
  const cut = _browserPending.lastIndexOf("\n");
  if (cut < 0) return;
  const whole = _browserPending.slice(0, cut);
  _browserPending = _browserPending.slice(cut + 1);
  for (const line of whole.split("\n")) console.log(line);
}

function browserShutdown(): void {
  if (_browserPending.length === 0) return;
  console.log(_browserPending);
  _browserPending = "";
}

// One pid for the page: the root body runs under it, and an event
// delivered from a listener runs under the same id, so `self_pid()`
// stays meaningful across the browser's callbacks.
function browserRunAs<T>(pid: number, f: () => T): T {
  _browserPid = pid;
  return f();
}

function browserCurrentPid(): number | null {
  return _browserPid;
}

// ---- DOM ----

// A DOM node crosses into Emo as an Int64 handle into this table; the
// page's own objects stay on the host side, like the networking section's
// sockets. A node's handle is handed out once and answered again for as
// long as the node lives — the retained diff tells two references to one
// element apart from two elements by comparing handles — and is never
// given to another node. 0 is no node's handle: it is what `dom_child`
// answers for an index the parent does not reach, and what
// `dom_insert_before` takes for "at the end".
let _domNext = 1;
const _domNodes = new Map<number, any>();
const _domHandles = new WeakMap<object, bigint>();
let _domSink: ((tag: bigint, text: string, key: bigint) => any) | null = null;

function domHandle(node: any): bigint {
  if (typeof node === "object" && node !== null) {
    const known = _domHandles.get(node);
    if (known !== undefined) return known;
  }
  const id = _domNext++;
  _domNodes.set(id, node);
  // The handle is a BigInt like every Int64 the runtime carries: a
  // plain number in dynamic position is a Byte there, and a known
  // element's handle answered as one made `>=` against it refuse.
  if (typeof node === "object" && node !== null) _domHandles.set(node, BigInt(id));
  return BigInt(id);
}

function domNode(handle: any): any {
  const node = _domNodes.get(Number(handle));
  if (node === undefined)
    throw new Error("dom: handle " + handle + " names no live node");
  return node;
}

// The mount point: `#emo-root` when the page provides one, the body
// otherwise. There is no implicit document structure beyond this.
function domRoot(): bigint {
  const root = document.getElementById("emo-root") || document.body;
  if (!root)
    throw new Error(
      "dom: the page has neither an `#emo-root` element nor a body"
    );
  return domHandle(root);
}

function domElement(tag: any): bigint {
  return domHandle(document.createElement(String(tag)));
}

function domText(text: any): bigint {
  return domHandle(document.createTextNode(String(text)));
}

function domSetText(handle: any, text: any): void {
  domNode(handle).textContent = String(text);
}

// A CSS property by its CSS name (`background-color`, `font-size`),
// which is also how the ui core's Style keys are spelled.
function domSetStyle(handle: any, name: any, value: any): void {
  domNode(handle).style.setProperty(String(name), String(value));
}

// The display's own pixel density. A browser canvas without this is a
// bitmap at its CSS size, stretched by the compositor on a HiDPI screen
// and so blurred; scaling the backing store and the context by it makes
// a drawing in logical coordinates land on the screen's own pixels.
function pixelRatio(): number {
  const d =
    typeof window !== "undefined" ? (window as any).devicePixelRatio : 1;
  return typeof d === "number" && d > 0 ? d : 1;
}

function isCanvas(node: any): boolean {
  return (
    typeof node === "object" &&
    node !== null &&
    typeof node.tagName === "string" &&
    node.tagName.toLowerCase() === "canvas"
  );
}

// A size assignment resets the context's state, the scale included, so
// the scale is applied again after every one. A stub canvas without a 2D
// context or `setTransform` (the page harness) keeps its plain size.
function scaleCanvasContext(node: any): void {
  if (typeof node.getContext !== "function") return;
  const ctx = node.getContext("2d");
  if (ctx && typeof ctx.setTransform === "function") {
    const dpr = pixelRatio();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }
}

// A property or attribute by its DOM name (`type`, `value`, `disabled`,
// `class`). The value is the dynamic Emo value as the runtime carries
// it; the interface program passes strings and booleans. A canvas's
// `width`/`height` is its backing store, so those two are device pixels
// while the CSS box stays the style's logical size.
function domSetProp(handle: any, name: any, value: any): void {
  const node = domNode(handle);
  if (name === "class") {
    node.className = String(value);
    return;
  }
  if ((name === "width" || name === "height") && isCanvas(node)) {
    node[String(name)] = Math.round(Number(value) * pixelRatio());
    scaleCanvasContext(node);
    return;
  }
  node[String(name)] = value;
}

function domAppend(parent: any, child: any): void {
  domNode(parent).appendChild(domNode(child));
}

// The child at an index, as its handle; 0 when the parent has none there.
function domChild(handle: any, index: any): bigint {
  const node = domNode(handle).children[Number(index)];
  return node === undefined ? 0n : domHandle(node);
}

function domRemove(parent: any, child: any): void {
  domNode(parent).removeChild(domNode(child));
}

// The child under the parent, ahead of `before` — at the end when
// `before` is 0. A child that already sits under the parent moves.
function domInsertBefore(parent: any, child: any, before: any): void {
  const node = domNode(parent);
  const ref = Number(before) === 0 ? null : domNode(before);
  node.insertBefore(domNode(child), ref);
}

function domClear(handle: any): void {
  const node = domNode(handle);
  while (node.firstChild) node.removeChild(node.firstChild);
}

// Every event carries the tag the interface program chose for it; the
// listener hands that tag to the sink, which steps the Elm loop. An
// `input` event is a field's: the element's own value rides with the
// tag, the way a click's text is empty. A `keydown` the page maps into
// the core's key vocabulary — Enter and Escape; every other key is the
// toolkit's to consume, and the editing ones arrive as `input` events —
// is delivered as the key on the focused field's tag, never as both a
// text and a key.
function domConnect(handle: any, event: any, tag: any): void {
  domNode(handle).addEventListener(String(event), (e: any) => {
    if (String(event) === "keydown") {
      const key = domKeyNumber(
        e && e.key ? String(e.key) : "",
        !!(e && e.shiftKey)
      );
      if (key !== 0n) {
        // The application's focus move (step 98): the page's own Tab
        // traversal is consumed so the focus moves once.
        if (e && typeof e.preventDefault === "function") {
          e.preventDefault();
        }
        domDeliver(BigInt(tag), "", key);
      }
      return;
    }
    const text = String(event) === "input" ? domValue(handle) : "";
    domDeliver(BigInt(tag), text, 0n);
  });
}

// The core's key vocabulary, for the keys a page hands over.
function domKeyNumber(key: string, shift: boolean): bigint {
  if (key === "Enter") return 10n;
  if (key === "Escape") return 27n;
  if (key === "Tab") return shift ? 1017n : 9n;
  return 0n;
}

function domValue(handle: any): string {
  const node = domNode(handle);
  return node.value === undefined ? "" : String(node.value);
}

function domSetSink(sink: any): void {
  _domSink = sink;
}

function domSetTitle(title: any): void {
  document.title = String(title);
}

function domViewport(): any {
  return new ETuple([
    new EFloat(window.innerWidth),
    new EFloat(window.innerHeight),
  ]);
}

// An event's failure is the root's: report it and keep the page
// listening. A listener firing before the interface program installed
// its sink is a wiring mistake, said so once per event.
function domDeliver(tag: bigint, text: string, key: bigint): void {
  if (_domSink === null) {
    console.error(
      "dom: event " + tag + " fired before dom_sink registered a sink"
    );
    return;
  }
  Promise.resolve(_domSink(tag, text, key)).catch((e: any) => {
    try {
      _taskError(e);
    } catch (err) {
      console.error(err);
    }
  });
}

// ---- the canvas family (step 96) ----
//
// A `Canvas` node is a real `<canvas>`; the scene's ops are painted
// through its 2D context. Coordinates are the element's own pixels, so
// the interface program's numbers and the backing store agree; the
// backend sets the element's `width`/`height` from the node's style.
// Colours arrive as the scene's packed RGBA word.

function cvColor(word: any): string {
  const w = BigInt(word);
  const a = Number((w >> 24n) & 255n);
  const r = Number((w >> 16n) & 255n);
  const g = Number((w >> 8n) & 255n);
  const b = Number(w & 255n);
  return "rgba(" + r + "," + g + "," + b + "," + a / 255 + ")";
}

function cvContext(handle: any): any {
  const node = domNode(handle);
  if (typeof node.getContext !== "function") {
    throw new Error("cv: handle " + handle + " is not a canvas");
  }
  const ctx = node.getContext("2d");
  if (ctx === null) {
    throw new Error("cv: the canvas at " + handle + " has no 2d context");
  }
  return ctx;
}

function cvClear(handle: any): void {
  const node = domNode(handle);
  const ctx = cvContext(handle);
  // The store is device pixels; the context is scaled, so the clear is
  // stated in the logical size it actually covers.
  const dpr = pixelRatio();
  ctx.clearRect(
    0,
    0,
    Number(node.width ?? 0) / dpr,
    Number(node.height ?? 0) / dpr
  );
}

function cvRect(
  handle: any,
  x: any,
  y: any,
  w: any,
  h: any,
  color: any
): void {
  const ctx = cvContext(handle);
  ctx.fillStyle = cvColor(color);
  ctx.fillRect(unfloat(x), unfloat(y), unfloat(w), unfloat(h));
}

function cvLine(
  handle: any,
  x1: any,
  y1: any,
  x2: any,
  y2: any,
  width: any,
  color: any
): void {
  const ctx = cvContext(handle);
  ctx.strokeStyle = cvColor(color);
  ctx.lineWidth = unfloat(width);
  ctx.lineCap = "butt";
  ctx.beginPath();
  ctx.moveTo(unfloat(x1), unfloat(y1));
  ctx.lineTo(unfloat(x2), unfloat(y2));
  ctx.stroke();
}

// The pen is the baseline, which is what `textBaseline`'s default means;
// the anchor is the core's enum as a number (0 start, 1 middle, 2 end),
// and the weight as one (0 regular, 1 bold).
function cvText(
  handle: any,
  x: any,
  y: any,
  body: any,
  size: any,
  anchor: any,
  weight: any,
  color: any
): void {
  const ctx = cvContext(handle);
  ctx.fillStyle = cvColor(color);
  ctx.font =
    (num(weight) === 1 ? "bold " : "") +
    unfloat(size) +
    "px system-ui, sans-serif";
  const a = num(anchor);
  ctx.textAlign = a === 1 ? "center" : a === 2 ? "right" : "left";
  ctx.textBaseline = "alphabetic";
  ctx.fillText(String(body), unfloat(x), unfloat(y));
}

// ---- the pointer family (step 97) ----
//
// A canvas's listeners deliver a point to the loop's `ui.Pointer` sink.
// The point is the element's own (offsetX/offsetY), which is the canvas
// backing store's coordinate system; the modifiers are the event's four
// booleans mapped onto the core's bits; a wheel's deltas ride the event.
// Float64 crosses as `EFloat`, as every dynamic float does.

let _domPointSink:
  | ((
      tag: bigint,
      code: bigint,
      x: any,
      y: any,
      dx: any,
      dy: any
    ) => any)
  | null = null;

function domSetPointSink(sink: any): void {
  _domPointSink = sink;
}

function domPointDeliver(
  tag: bigint,
  kind: bigint,
  x: number,
  y: number,
  dx: number,
  dy: number,
  mods: bigint
): void {
  if (_domPointSink === null) {
    console.error(
      "dom: a pointer event fired before dom_point_sink registered a sink"
    );
    return;
  }
  // The kind and the modifier bits ride one integer: the metal's
  // dynamic call caps at eight arguments including the receiver, and
  // the sink is the same shape on every target.
  Promise.resolve(
    _domPointSink(
      tag,
      (mods << 8n) | kind,
      new EFloat(x),
      new EFloat(y),
      new EFloat(dx),
      new EFloat(dy)
    )
  ).catch((e: any) => {
    try {
      _taskError(e);
    } catch (err) {
      console.error(err);
    }
  });
}

function domModsOf(e: any): bigint {
  let mods = 0n;
  if (e && e.shiftKey) mods |= 1n;
  if (e && e.ctrlKey) mods |= 2n;
  if (e && e.altKey) mods |= 4n;
  if (e && e.metaKey) mods |= 8n;
  return mods;
}

function domConnectPoint(handle: any, tag: any): void {
  const node = domNode(handle);
  const t = BigInt(tag);
  node.emoPointTag = Number(t);
  const local = (e: any): [number, number] => {
    if (typeof e.offsetX === "number" && typeof e.offsetY === "number") {
      return [e.offsetX, e.offsetY];
    }
    const rect = node.getBoundingClientRect();
    return [e.clientX - rect.left, e.clientY - rect.top];
  };
  const listen = (type: string, kind: bigint, wheel: boolean): void => {
    node.addEventListener(type, (e: any) => {
      const at = local(e);
      const dx = wheel ? Number(e.deltaX ?? 0) : 0;
      const dy = wheel ? Number(e.deltaY ?? 0) : 0;
      domPointDeliver(t, kind, at[0], at[1], dx, dy, domModsOf(e));
    });
  };
  listen("mousemove", 1n, false);
  listen("mousedown", 2n, false);
  listen("mouseup", 3n, false);
  listen("wheel", 4n, true);
  listen("mouseenter", 5n, false);
  listen("mouseleave", 6n, false);
}

// ---- the focus half (step 98) ----
//
// The page's focus and a field's caret. Both are deferred one turn: a
// build hands an element over before its parent attaches it, and an
// element takes the focus only once it is in the document.

function domFocus(handle: any): void {
  const node = domNode(handle);
  setTimeout(() => {
    try {
      node.focus();
    } catch (e) {
      console.error(e);
    }
  }, 0);
}

function domSetSelection(handle: any, caret: any): void {
  const node = domNode(handle);
  const at = num(caret);
  setTimeout(() => {
    if (typeof node.setSelectionRange !== "function") {
      return;
    }
    const len = String(node.value ?? "").length;
    const p = at < 0 ? 0 : at > len ? len : at;
    node.setSelectionRange(p, p);
  }, 0);
}

// ---- the clock (step 99) ----
//
// The backend's clock over the page's own timers and frames. Every
// delivery is the loop's sink with the tag; `clock_clear` replaces the
// set, so a subscription the model drops stops.

let _clockTimers: any[] = [];
let _clockFrames: any[] = [];
// A frame re-arms itself after each delivery, so the callback has to know
// whether the set it belonged to is still the active one: `schedule`
// replaces the set whole, and a stale frame must stop rather than arm a
// new request into the array the replacement just emptied.
let _clockGeneration = 0;

function clockClear(): void {
  _clockGeneration += 1;
  for (const id of _clockTimers) {
    clearInterval(id);
    clearTimeout(id);
  }
  _clockTimers = [];
  for (const id of _clockFrames) {
    if (typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(id);
    }
  }
  _clockFrames = [];
}

function clockTimer(tag: any, ms: any): void {
  const t = BigInt(tag);
  _clockTimers.push(
    setInterval(() => domDeliver(t, "", 0n), Number(ms))
  );
}

function clockAfter(tag: any, ms: any): void {
  const t = BigInt(tag);
  _clockTimers.push(
    setTimeout(() => domDeliver(t, "", 0n), Number(ms))
  );
}

function clockFrame(tag: any): void {
  const t = BigInt(tag);
  const gen = _clockGeneration;
  const loop = (): void => {
    // The delivery replaces the whole set, which bumps the generation:
    // a frame the new set did not name has nothing left to re-arm.
    if (gen !== _clockGeneration) {
      return;
    }
    domDeliver(t, "", 0n);
    if (gen !== _clockGeneration) {
      return;
    }
    _clockFrames.push(requestAnimationFrame(loop));
  };
  _clockFrames.push(requestAnimationFrame(loop));
}

// The window's resize (step 104): the active subscription's tag, or -1
// when the model wants none. One listener for the page, installed lazily;
// a resize delivers the current tag into the loop's sink, and the
// application re-reads the window through `dom_viewport`/`dom_scale`.
let _resizeTag = -1;
let _resizeInstalled = false;

function domWatchResize(tag: any): void {
  _resizeTag = Number(tag);
  if (_resizeInstalled) return;
  if (typeof window === "undefined" || typeof window.addEventListener !== "function") {
    return;
  }
  _resizeInstalled = true;
  window.addEventListener("resize", () => {
    if (_resizeTag >= 0) domDeliver(BigInt(_resizeTag), "", 0n);
  });
}

function browserRuntimeImpl(name: string, args: any[]): any {
  switch (name) {
    case "dom_scale":
      return new EFloat(pixelRatio());
    case "dom_watch_resize":
      return domWatchResize(args[0]);
    case "time_now_ms":
      // The wall clock, UTC epoch milliseconds: Date.now is exactly
      // that, and the answer rides the Int64 shape.
      return BigInt(Date.now());
    case "time_mono_ns":
      // The monotonic clock, nanoseconds, floor'd from
      // performance.now()'s milliseconds — the reading binary64 can
      // carry.
      return BigInt(Math.trunc(performance.now() * 1e6));
    case "time_sleep_ms":
      // Park the task: the timer rides the event loop (sleepMs), and
      // the promise the emitter awaits is the park.
      return sleepMs(Number(args[0]));
    case "dom_root":
      return domRoot();
    case "dom_element":
      return domElement(args[0]);
    case "dom_text":
      return domText(args[0]);
    case "dom_set_text":
      return domSetText(args[0], args[1]);
    case "dom_set_style":
      return domSetStyle(args[0], args[1], args[2]);
    case "dom_set_prop":
      return domSetProp(args[0], args[1], args[2]);
    case "dom_append":
      return domAppend(args[0], args[1]);
    case "dom_child":
      return domChild(args[0], args[1]);
    case "dom_remove":
      return domRemove(args[0], args[1]);
    case "dom_insert_before":
      return domInsertBefore(args[0], args[1], args[2]);
    case "dom_clear":
      return domClear(args[0]);
    case "dom_connect":
      return domConnect(args[0], args[1], args[2]);
    case "dom_value":
      return domValue(args[0]);
    case "dom_sink":
      return domSetSink(args[0]);
    case "dom_point_sink":
      return domSetPointSink(args[0]);
    case "dom_connect_point":
      return domConnectPoint(args[0], args[1]);
    case "dom_focus":
      return domFocus(args[0]);
    case "dom_set_selection":
      return domSetSelection(args[0], args[1]);
    case "clock_clear":
      return clockClear();
    case "clock_timer":
      return clockTimer(args[0], args[1]);
    case "clock_after":
      return clockAfter(args[0], args[1]);
    case "clock_frame":
      return clockFrame(args[0]);
    case "dom_title":
      return domSetTitle(args[0]);
    case "dom_viewport":
      return domViewport();
    case "cv_clear":
      return cvClear(args[0]);
    case "cv_rect":
      return cvRect(args[0], args[1], args[2], args[3], args[4], args[5]);
    case "cv_line":
      return cvLine(
        args[0],
        args[1],
        args[2],
        args[3],
        args[4],
        args[5],
        args[6]
      );
    case "cv_text":
      return cvText(
        args[0],
        args[1],
        args[2],
        args[3],
        args[4],
        args[5],
        args[6],
        args[7]
      );
    default:
      throw new Error(
        "the `" +
          name +
          "` runtime implementation is not available on the browser target"
      );
  }
}

// The page's listeners outlive the root body — the interface program's
// `run` returns as soon as the browser owns the event loop — so ending
// the root only flushes the pending output line.
_host = {
  write: browserWrite,
  runAs: browserRunAs,
  currentPid: browserCurrentPid,
  shutdownOnRootEnd: () => false,
  shutdown: browserShutdown,
  method: () => _hostMethodMiss,
  runtimeImpl: browserRuntimeImpl,
};
