// The browser host: the same import object the Node host
// (src/emo_codegen/wasm/wasm_host.mjs) supplies, in a page. The
// protocol is the one that host documents — (ptr, len) strings into
// the exported linear memory, syscalls answering (tag, size) with the
// payload waiting in `pending` for the guest's fetch call, float_str
// writing at the fixed scratch 60000, page 0 below the guest's bump
// allocator staying the host's — and the refusal sentences are the
// same. The browser grants nothing: a path door answers
// `not granted (no grant was given)`, the no-grant shape of the Node
// host run without --dir. What a browser does have, the host gives:
// crypto.getRandomValues for rand_bytes, Date.now and performance.now
// for the clocks.
//
// The module comes from the page's own query: index.html?wasm=URL
// (default `module.wasm` beside the page). Everything the module
// prints lands in the log pane below the status line.

let mem = null;
let pending = null;
const dec = new TextDecoder();
const enc = new TextEncoder();

const outEl = document.getElementById("out");
const statusEl = document.getElementById("status");
const say = (s, err) => {
  statusEl.textContent = s;
  statusEl.className = err ? "err" : "";
};

// The Node host prints through writeSync so an abort mid-stream
// cannot truncate; the browser never exits, so plain text appends.
const write = (s) => {
  outEl.textContent += s;
  outEl.scrollTop = outEl.scrollHeight;
};

// The refusal's tail — the host grants nothing, so this is the only
// spelling the path doors ever produce.
const grantsNote = () => "not granted (no grant was given)";

const refuse = (prefix, path) => {
  pending = enc.encode(prefix + path + ": " + grantsNote());
  return [1, pending.length];
};

// ---- the canvas surface ----

const canvas = document.getElementById("emo-canvas");
const ctx = canvas.getContext("2d");
let fontFamily = "system-ui";
// The canvas's CSS size the module declared (null before the first
// canvas_size) and the device pixel ratio the backing follows: a scene
// pixel is a CSS pixel, and the backing is CSS times the ratio, so a
// retina screen draws at its own resolution and the browser never
// stretches the module's 1x output over it.
let canvasCss = null;
let canvasDpr = 1;
const applyCanvasSize = () => {
  if (canvasCss === null) return;
  const dpr = window.devicePixelRatio || 1;
  const bw = Math.max(1, Math.round(canvasCss[0] * dpr));
  const bh = Math.max(1, Math.round(canvasCss[1] * dpr));
  if (canvas.width === bw && canvas.height === bh && canvasDpr === dpr) return;
  canvasDpr = dpr;
  canvas.width = bw;
  canvas.height = bh;
  // Assigning the backing size resets the context, transform included.
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  canvas.style.width = canvasCss[0] + "px";
  canvas.style.height = canvasCss[1] + "px";
};
// The ratio moves when the window crosses displays or the user zooms:
// re-scale the backing so the page stays sharp, at its unchanged CSS
// size and layout.
window.addEventListener("resize", applyCanvasSize);

// The packed RGBA word (a << 24 | r << 16 | g << 8 | b) as an i64
// BigInt, into the CSS form.
const cssColor = (word) => {
  const w = Number(BigInt.asUintN(32, word));
  return "rgba(" + ((w >>> 16) & 255) + "," + ((w >>> 8) & 255) + ","
    + (w & 255) + "," + (((w >>> 24) & 255) / 255) + ")";
};

const textAt = (ptr, len) =>
  dec.decode(new Uint8Array(mem.buffer, Number(ptr), Number(len)));

// The pictures the module has drawn: src -> the element, loaded or
// loading. A picture not yet loaded draws nothing and asks for a repaint
// when it arrives — through the frame the module already asked for, so
// the arrival costs no door of its own.
// A relative src is the module's own: it resolves against the
// artifact's URL, so a program ships its pictures beside its wasm and
// names them the way it names a file — never the page's directory,
// which is the host's and not the program's.
let moduleUrl = new URL("module.wasm", location.href);
const resolveSrc = (src) => new URL(src, moduleUrl).href;

// The streams the module opened: tag -> the WebSocket. Every text
// message is a deliver event on the tag with the message as its text;
// the socket itself never crosses — the module named a URL and reads
// what comes. Binary frames are dropped (a tick is text), and a close
// or an error ends the stream silently: the module asked to listen,
// not to be told the network's troubles — a protocol that wants them
// carries them in its own messages.
const streams = new Map();
const streamOpen = (tag, url) => {
  const t = Number(tag);
  const full = resolveSrc(url);
  // Naming the same stream again is naming it once: an application
  // calls the door on every render, and a socket that is already open
  // to the same URL stays open. A different URL replaces it.
  const old = streams.get(t);
  if (old !== undefined) {
    if (old.__url === full) return;
    old.onmessage = null;
    old.close();
  }
  const ws = new WebSocket(full);
  ws.__url = full;
  ws.onmessage = (e) => {
    if (typeof e.data === "string") deliverRaw(t, e.data, 0);
  };
  ws.onclose = () => {
    if (streams.get(t) === ws) streams.delete(t);
  };
  streams.set(t, ws);
};
const streamClose = (tag) => {
  const t = Number(tag);
  const ws = streams.get(t);
  if (ws !== undefined) {
    ws.onmessage = null;
    ws.close();
    streams.delete(t);
  }
};

const pictures = new Map();
let repaint = () => {};
const picture = (src) => {
  let img = pictures.get(src);
  if (img === undefined) {
    img = new Image();
    img.onload = () => repaint();
    img.src = resolveSrc(src);
    pictures.set(src, img);
  }
  return img;
};

// ---- the float formatter: the Node host's rule, byte for byte ----

// The exact decimal value of a finite non-zero double, num / 10^scale:
// a subnormal is frac × 5^1074 over 10^1074, a normal one sig × 2^e.
const f64view = new Float64Array(1);
const u64view = new BigUint64Array(f64view.buffer);
const fiveTo = (n) => {
  let r = 1n;
  let b = 5n;
  while (n > 1) {
    if (n & 1) r *= b;
    n >>= 1;
    b *= b;
  }
  return r * b;
};
const decimalOf = (x) => {
  f64view[0] = x;
  const bits = u64view[0];
  const biased = Number((bits >> 52n) & 0x7ffn);
  const frac = bits & ((1n << 52n) - 1n);
  if (biased === 0) return [frac * fiveTo(1074), 1074];
  const sig = frac | (1n << 52n);
  const e = biased - 1075;
  if (e >= 0) return [sig << BigInt(e), 0];
  return [sig * fiveTo(-e), -e];
};

// OCaml's %g — six significant digits, exponent form when the rounded
// value's exponent is below -4 or at 6 and above, exponent spelled
// with a sign and two digits. The comment in the Node host carries
// the reasoning; this copy answers the same bytes.
const g6 = (x) => {
  if (Number.isNaN(x)) return "nan";
  if (x === Infinity) return "inf";
  if (x === -Infinity) return "-inf";
  const negative = Object.is(x, -0) || x < 0;
  const a = Math.abs(x);
  if (a === 0) return negative ? "-0" : "0";
  const [n, scale] = decimalOf(a);
  const dropped = n.toString().length - 6;
  let q;
  if (dropped <= 0) {
    q = n * 10n ** BigInt(-dropped);
  } else {
    const d = 10n ** BigInt(dropped);
    const r = n % d;
    q = n / d;
    const half = d / 2n;
    if (r > half || (r === half && (q & 1n) === 1n)) q += 1n;
  }
  const kept = q.toString();
  const unit = dropped - scale;
  const e = kept.length - 1 + unit;
  let out;
  if (e >= -4 && e < 6) {
    if (e >= 0) {
      out = kept.length <= e + 1
        ? kept + "0".repeat(e + 1 - kept.length)
        : kept.slice(0, e + 1) + "." + kept.slice(e + 1);
    } else {
      out = "0." + "0".repeat(-e - 1) + kept;
    }
    if (out.includes(".")) out = out.replace(/0+$/, "").replace(/\.$/, "");
  } else {
    const rest = kept.slice(1).replace(/0+$/, "");
    out = kept[0] + (rest ? "." + rest : "") + "e" + (e < 0 ? "-" : "+") + String(Math.abs(e)).padStart(2, "0");
  }
  return (negative ? "-" : "") + out;
};
const floatStr = (f) => (Object.is(f, -0) ? "-0.0" : Number.isInteger(f) && Math.abs(f) < 1e16 ? f.toFixed(1) : g6(f));

// ---- the import object ----

// Exported for drivers that instantiate the module themselves; the
// closures close over this module's `mem`, assigned through setMemory
// after each instantiate resolves.
export const emoImports = () => ({
  println: (ptr, len) => {
    write(dec.decode(new Uint8Array(mem.buffer, ptr, len)) + "\n");
  },
  abort: (ptr, len) => {
    const msg = len ? dec.decode(new Uint8Array(mem.buffer, ptr, len)) : "";
    console.error("ABORT: " + msg);
    write("ABORT: " + msg + "\n");
    // The Node host exits; a browser tab cannot. The throw lands as a
    // trap at the driver's call site, so execution stops all the same.
    throw new Error("ABORT: " + msg);
  },
  float_str: (f) => {
    const encoded = enc.encode(floatStr(f));
    new Uint8Array(mem.buffer, 60000, encoded.length).set(encoded);
    return [60000, encoded.length];
  },
  file_read: (ptr, len) =>
    refuse("file: cannot read ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  file_write: (ptr, len, _dptr, _dlen) =>
    refuse("file: cannot write ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  fetch: (buf, cap) => {
    if (pending === null) throw new Error("fetch without a pending answer");
    const n = Math.min(pending.length, cap);
    new Uint8Array(mem.buffer, buf, n).set(pending.subarray(0, n));
    pending = null;
    return n;
  },
  os_open: (ptr, len, _mode) =>
    refuse("os: open ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  // No stdin in a browser: every descriptor is bad. stdout and stderr
  // write through to the pane, the one os door a browser can answer.
  os_read: (_fd, _n) => {
    pending = enc.encode("os: read: Bad file descriptor");
    return [1, pending.length];
  },
  os_write: (fd, dptr, dlen) => {
    if (fd !== 1n && fd !== 2n) {
      pending = enc.encode("os: write: Bad file descriptor");
      return [1, BigInt(pending.length)];
    }
    write(dec.decode(new Uint8Array(mem.buffer, dptr, dlen)));
    return [0, BigInt(dlen)];
  },
  os_close: (_fd) => {
    pending = enc.encode("os: close: Bad file descriptor");
    return [1, BigInt(pending.length)];
  },
  os_list_dir: (ptr, len) =>
    refuse("os: opendir ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  os_mkdir: (ptr, len) =>
    refuse("os: mkdir ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  os_rmdir: (ptr, len) =>
    refuse("os: rmdir ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  os_unlink: (ptr, len) =>
    refuse("os: unlink ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  os_rename: (optr, olen, _nptr, _nlen) =>
    refuse("os: rename ", dec.decode(new Uint8Array(mem.buffer, optr, olen))),
  os_getcwd: () => {
    pending = enc.encode("os: getcwd: " + grantsNote());
    return [1, pending.length];
  },
  os_chdir: (ptr, len) =>
    refuse("os: chdir ", dec.decode(new Uint8Array(mem.buffer, ptr, len))),
  // The entropy: the browser's CSPRNG, the same tier Node's
  // randomBytes supplies. A refused source is the (R.error,
  // "rand: getentropy: …") value, the c runtime's text.
  rand_bytes: (n) => {
    try {
      pending = crypto.getRandomValues(new Uint8Array(n < 0n ? 0 : Number(n)));
      return [0, pending.length];
    } catch (err) {
      pending = enc.encode("rand: getentropy: " + String(err.message || err));
      return [1, pending.length];
    }
  },
  // The wall clock answers UTC epoch milliseconds; the monotonic clock
  // answers nanoseconds floor'd from performance.now()'s milliseconds.
  time_now_ms: () => {
    return BigInt(Date.now());
  },
  time_mono_ns: () => {
    return BigInt(Math.trunc(performance.now() * 1e6));
  },
  // ---- the canvas package's drawing doors: Canvas 2D, one call each.
  // A colour is the packed word the scene's Color.to_int answers —
  // a << 24 | r << 16 | g << 8 | b — handed over as an i64 BigInt.
  canvas_clear: (color) => {
    ctx.fillStyle = cssColor(color);
    const w = canvasCss === null ? canvas.width : canvasCss[0];
    const h = canvasCss === null ? canvas.height : canvasCss[1];
    ctx.fillRect(0, 0, w, h);
  },
  canvas_rect: (x, y, w, h, radius, color) => {
    ctx.fillStyle = cssColor(color);
    if (radius > 0) {
      ctx.beginPath();
      ctx.roundRect(x, y, w, h, radius);
      ctx.fill();
    } else {
      ctx.fillRect(x, y, w, h);
    }
  },
  canvas_line: (x1, y1, x2, y2, width, dash, color) => {
    ctx.strokeStyle = cssColor(color);
    ctx.lineWidth = width;
    ctx.setLineDash(dash === 1n ? [1, 3] : dash === 2n ? [6, 4] : []);
    ctx.beginPath();
    ctx.moveTo(x1, y1);
    ctx.lineTo(x2, y2);
    ctx.stroke();
    ctx.setLineDash([]);
  },
  canvas_text: (ptr, len, x, y, size, weight, color) => {
    ctx.fillStyle = cssColor(color);
    ctx.font = Number(weight) + " " + Number(size) + "px " + fontFamily;
    ctx.fillText(textAt(ptr, len), x, y);
  },
  canvas_set_clip: (x, y, w, h) => {
    ctx.save();
    ctx.beginPath();
    ctx.rect(x, y, w, h);
    ctx.clip();
  },
  canvas_clear_clip: () => {
    ctx.restore();
  },
  canvas_set_font: (ptr, len) => {
    fontFamily = textAt(ptr, len);
  },

  // ---- the event half's scheduling and affordance doors ----

  // One pending rAF per tag: a re-request while the frame is pending
  // answers with the frame already asked for.
  canvas_frame_request: (tag) => {
    const t = Number(tag);
    if (frameTags.has(t)) return;
    frameTags.add(t);
    requestAnimationFrame(() => {
      frameTags.delete(t);
      deliverRaw(t, "", 0);
    });
  },
  // One interval per tag: a re-request replaces, the cancel stops.
  canvas_timer_request: (tag, ms) => {
    const t = Number(tag);
    const old = timers.get(t);
    if (old !== undefined) clearInterval(old);
    timers.set(t, setInterval(() => deliverRaw(t, "", 0), Number(ms)));
  },
  canvas_timer_cancel: (tag) => {
    const t = Number(tag);
    const old = timers.get(t);
    if (old !== undefined) {
      clearInterval(old);
      timers.delete(t);
    }
  },
  canvas_input_focus: () => {
    inputEl.focus();
  },
  // The hidden input moves to the painted caret's rectangle, so the
  // IME's candidate window anchors where the field looks.
  // The module names its canvas in CSS pixels: the element's CSS size
  // follows it exactly, and the backing store is the CSS size times the
  // device's pixel ratio, so the scene draws at the screen's own
  // resolution. The host forgets the module's size when the page
  // reloads and reads the element's attributes again — this door is the
  // one place the two agree from.
  canvas_size: (w, h) => {
    const cw = Math.max(1, Math.round(Number(w)));
    const ch = Math.max(1, Math.round(Number(h)));
    if (canvasCss !== null && canvasCss[0] === cw && canvasCss[1] === ch
        && canvas.width === Math.round(cw * (window.devicePixelRatio || 1))) {
      return;
    }
    canvasCss = [cw, ch];
    applyCanvasSize();
  },
  canvas_image: (ptr, len, x, y, w, h) => {
    const img = picture(textAt(ptr, len));
    if (img.complete && img.naturalWidth > 0) {
      ctx.drawImage(img, x, y, w, h);
    }
  },
  canvas_stream_open: (tag, ptr, len) => {
    streamOpen(tag, textAt(ptr, len));
  },
  canvas_stream_close: (tag) => {
    streamClose(tag);
  },
  canvas_input_caret: (x, y, w, h) => {
    const r = canvas.getBoundingClientRect();
    inputEl.style.left = r.left + Number(x) + "px";
    inputEl.style.top = r.top + Number(y) + "px";
    inputEl.style.width = Math.max(Number(w), 1) + "px";
    inputEl.style.height = Math.max(Number(h), 1) + "px";
  },
});
export const setMemory = (m) => {
  mem = m;
};

// ---- the event half ----

const inputEl = document.getElementById("emo-input");
const timers = new Map();
const frameTags = new Set();

// The instance the driver assigns after each instantiate resolves;
// the event callbacks close over it.
let instance = null;

// The host's own text cell, below the guest's bump allocator (page 0
// is the host's; float_str keeps 60000, the event text goes at 61000).
const eventCell = 61000;

// A picture arrived: the module repaints the frame it last laid out.
// The pointer entry carries the ask as kind 8 — the ui core's kinds
// stop at 6, and 7 is the resize's — with nothing else in the slots;
// the backend repaints from its own last frame, so a static screen
// shows its pictures too, with no frame subscription of its own.
const repaintNow = () => {
  const exp = instance && instance.exports;
  if (exp && exp.pointer) exp.pointer(-1n, 8n, 0.0, 0.0, 0.0, 0.0);
};
repaint = repaintNow;

const deliverRaw = (tag, text, key) => {
  const exp = instance && instance.exports;
  if (!exp || !exp.deliver) return;
  const bytes = enc.encode(text);
  new Uint8Array(mem.buffer, eventCell, bytes.length).set(bytes);
  exp.deliver(BigInt(tag), eventCell, bytes.length, BigInt(key));
};

const pointerRaw = (code, x, y, dx, dy) => {
  const exp = instance && instance.exports;
  if (!exp || !exp.pointer) return;
  exp.pointer(-1n, BigInt(code), x, y, dx, dy);
};

// The key contract the ui core spells: a printable key is its own
// byte, the chords are the ASCII control codes, the keyless keys ride
// above 255.
const keyOf = {
  Enter: 10,
  Tab: 9,
  Backspace: 8,
  Escape: 27,
  Delete: 127,
  ArrowLeft: 1001,
  ArrowRight: 1002,
  ArrowUp: 1003,
  ArrowDown: 1004,
  Home: 1005,
  End: 1006,
};

// Wire the canvas's pointer events and the hidden input's text and
// keys — raw events under the host tag -1 (no registration can hold
// it), the code the ui core packs (the kind
// in the low byte, the modifier bits above it).
const wireEvents = () => {
  const kindOf = {
    pointermove: 1,
    pointerdown: 2,
    pointerup: 3,
    wheel: 4,
    pointerenter: 5,
    pointerleave: 6,
  };
  const modsOf = (e) =>
    (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0)
    | (e.metaKey ? 8 : 0);
  const at = (e) => {
    // The pointer in the canvas's CSS pixels — the scene's own
    // coordinate space, whatever the backing store's ratio is.
    const r = canvas.getBoundingClientRect();
    return [
      ((e.clientX - r.left) * canvas.width) / (r.width * canvasDpr),
      ((e.clientY - r.top) * canvas.height) / (r.height * canvasDpr),
    ];
  };
  for (const [type, kind] of Object.entries(kindOf)) {
    canvas.addEventListener(type, (e) => {
      if (type === "wheel") e.preventDefault();
      // A press captures the pointer: the moves and the release keep
      // arriving at the canvas after it leaves the element, so a drag
      // is not cut at the edge.
      if (type === "pointerdown") canvas.setPointerCapture(e.pointerId);
      if (type === "pointerup") canvas.releasePointerCapture(e.pointerId);
      const [x, y] = at(e);
      const dx = type === "wheel" ? e.deltaX : e.movementX || 0;
      const dy = type === "wheel" ? e.deltaY : e.movementY || 0;
      pointerRaw((modsOf(e) << 8) | (kind & 255), x, y, dx, dy);
    });
  }
  inputEl.addEventListener("keydown", (e) => {
    if (keyOf[e.key] !== undefined) {
      deliverRaw(-1, "", keyOf[e.key]);
      e.preventDefault();
    } else if (e.key.length === 1 && (e.ctrlKey || e.metaKey)) {
      deliverRaw(-1, "", e.key.toUpperCase().charCodeAt(0) & 31);
      e.preventDefault();
    }
  });
  // An IME's composition is left alone until it ends: the pinyin a
  // person is still choosing from must not reach the field letter by
  // letter. `compositionend` carries the committed text.
  let composing = false;
  inputEl.addEventListener("compositionstart", () => {
    composing = true;
  });
  inputEl.addEventListener("compositionend", (e) => {
    composing = false;
    deliverRaw(-1, e.data, 0);
    inputEl.value = "";
  });
  inputEl.addEventListener("input", (e) => {
    if (composing || e.isComposing) return;
    deliverRaw(-1, inputEl.value, 0);
    inputEl.value = "";
  });
};

// ---- the driver ----

const params = new URLSearchParams(location.search);
const wasmUrl = params.get("wasm") ?? "module.wasm";
document.getElementById("module-url").textContent = wasmUrl;
moduleUrl = new URL(wasmUrl, location.href);

try {
  say("loading " + wasmUrl + "…");
  const bytes = await (await fetch(wasmUrl)).arrayBuffer();
  const module_ = await WebAssembly.compile(bytes);
  instance = await WebAssembly.instantiate(module_, {
    emo: emoImports(),
  });
  setMemory(instance.exports.mem);
  wireEvents();
  say("running…");
  instance.exports.main();
  say("exited");
} catch (err) {
  console.error(err);
  say(String(err.message || err), true);
}
