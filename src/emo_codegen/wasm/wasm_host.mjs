// The canonical wasm host: the Node program an Emo WasmGC module runs
// under. It supplies every `emo` import the compiler emits — the three
// the module always needs (println, abort, float_str), the
// file-system syscalls the file/os packages lower to, and the canvas
// package's seven drawing doors as no-ops (a headless run has no
// surface to paint; the browser host answers them for real) — then
// calls the exported main. `emo run --target wasm` writes this file
// beside a temp copy of the artifact; a hand-rolled host implements
// exactly the imports below (docs/demo-targets.md keeps the table).
//
// The grants: the file-system doors are gated the way the Emo twin
// (the `wasm` package's internal/wasi.emo preopen table) gates them —
// `--dir HOST[::GUEST]` flags name the directories the module may
// touch, HOST a same-place mount and HOST::GUEST the redirect. No
// grant, no file system: every path door refuses with `not granted`
// before Node is touched, and an open descriptor is the only road
// back (`emo run --target wasm` passes only the `--dir` flags its caller
// gave it; without any, `emo run` grants nothing either). Resolution is
// lexical — the
// guest's path joins the process cwd, normalizes (a `..` climb past
// the root refuses), and the longest guest-name prefix carries it
// onto its host root; a reason the real fs formatted with the mapped
// path spells the path the module asked for.
//
// The exchange protocol: string arguments cross as (ptr, len) into the
// exported linear memory; each syscall answers (tag, size) — tag 0 ok,
// tag 1 error — and the answer (the contents, or the reason text the
// host formatted whole) waits in `pending` for the guest's fetch call,
// which copies it into a buffer the guest bump-allocated. A
// count-bearing syscall answers (tag, i64 count) with the payload size
// riding the count on the error path (i64s cross as BigInt).
//
// Memory layout: the guest's bump allocator starts at 65536, so page 0
// below it stays the host's — float_str writes its answer at the fixed
// scratch 60000 and the guest copies it back out.
import { readFile } from "node:fs/promises";
import { readFileSync, writeFileSync, writeSync, readSync, openSync, closeSync, readdirSync, mkdirSync, rmdirSync, unlinkSync, renameSync, realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { resolve as pathResolve } from "node:path";
import { randomBytes } from "node:crypto";

// stdout through writeSync: the abort path exits mid-stream, and a
// buffered write lost to process.exit would truncate a program's own
// final lines.
const out = (s) => writeSync(1, s);

// The strerror texts the goldens pin — Node's error codes spelled the
// way C's strerror spells them. Codes outside the table fall back to
// the code name, the honest answer for an errno the golden set never
// reaches.
const STRERROR = {
  ENOENT: "No such file or directory",
  EISDIR: "Is a directory",
  ENOTDIR: "Not a directory",
  EACCES: "Permission denied",
  EPERM: "Operation not permitted",
  ELOOP: "Too many levels of symbolic links",
  ENAMETOOLONG: "File name too long",
  EROFS: "Read-only file system",
  ENOSPC: "No space left on device",
  EIO: "Input/output error",
  EMFILE: "Too many open files",
  EFBIG: "File too large",
  EINVAL: "Invalid argument",
  EINTR: "Interrupted system call",
  EAGAIN: "Resource temporarily unavailable",
  EEXIST: "File exists",
  EBADF: "Bad file descriptor",
  ENOTEMPTY: "Directory not empty",
  ESPIPE: "Illegal seek",
};

// The os syscalls answer `os: <what> <arg>: <strerror>` — the shape the
// c runtime's emo_os_fail spells, with the arg omitted for the calls
// that take none.
const osFail = (what, arg, err) => {
  const msg = STRERROR[err.code] || String(err.code || err.message || err);
  return "os: " + what + (arg ? " " + arg : "") + ": " + msg;
};

// The host's open files: fds count from 3, stdio keeps 0/1/2 (stdin is
// readable, stdout writable through the same surface os.write uses).
const fds = new Map();
let nextFd = 3;
const strerror = (err) =>
  STRERROR[err.code] || String(err.code || err.message || err);

let mem = null;
let pending = null;
const dec = new TextDecoder();
const enc = new TextEncoder();

// ---- the grant gate ----

// The grants — the host sides as the flags spelled them (the
// refusal's note, the twin's own rule) and as pinned pairs [guest,
// host], both absolutized against the startup cwd — a chdir must not
// move what the flag meant.
const grantsGiven = [];
const grants = [];

// The argv walk: `--dir HOST[::GUEST]` (or `--dir=…`) flags collect
// the grants, the first flag-free word is the module. Flags must
// precede the module, the runner's own spelling.
const moduleArg = (() => {
  const argv = process.argv.slice(2);
  let module_ = undefined;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dir" || a.startsWith("--dir=")) {
      const spec = a === "--dir" ? argv[++i] : a.slice("--dir=".length);
      if (spec === undefined) {
        console.error("wasm_host: --dir requires HOST[::GUEST]");
        process.exit(64);
      }
      const cut = spec.indexOf("::");
      const host = cut < 0 ? spec : spec.slice(0, cut);
      const guest = cut < 0 ? spec : spec.slice(cut + 2);
      if (host.trim() === "" || (cut >= 0 && guest.trim() === "")) {
        console.error("wasm_host: --dir requires non-empty HOST and GUEST (HOST[::GUEST])");
        process.exit(64);
      }
      grantsGiven.push(host);
      grants.push([pathResolve(guest), pathResolve(host)]);
    } else if (module_ === undefined) {
      module_ = a;
    }
  }
  return module_;
})();

// The absolute lexical form of an absolute path: "." and empty parts
// drop, ".." climbs — past the root is no path at all. Answers a
// string, or null.
const absolutize = (path) => {
  const parts = [];
  for (const p of path.split("/")) {
    if (p === "" || p === ".") continue;
    if (p === "..") {
      if (parts.length === 0) return null;
      parts.pop();
      continue;
    }
    parts.push(p);
  }
  return "/" + parts.join("/");
};

// The guest's path through the mounts — the longest guest-name prefix
// carries it onto its host root. Nothing covers it: null. A relative
// path joins the module's own cwd — the guest spelling of the process
// cwd, the answer os.getcwd gives — so a run under a root mount
// resolves relative paths where it stands.
const guestResolve = (path) => {
  if (grants.length === 0) return null;
  let full = path;
  if (!full.startsWith("/")) {
    const cwd = guestOfHost(process.cwd());
    if (cwd === null) return null;
    full = cwd === "/" ? "/" + path : cwd + "/" + path;
  }
  const norm = absolutize(full);
  if (norm === null) return null;
  let best = null;
  let bestLen = -1;
  for (const [g, h] of grants) {
    let cand = null;
    let len = 0;
    if (norm === g) {
      cand = h;
      len = g.length;
    } else if (g === "/") {
      cand = h === "/" ? norm : h + norm;
      len = 1;
    } else if (norm.startsWith(g + "/")) {
      cand = h + norm.slice(g.length);
      len = g.length;
    }
    if (cand !== null && len > bestLen) {
      best = cand;
      bestLen = len;
    }
  }
  return best;
};

// The inverse: a host path — the process cwd after a chdir, most of
// all — back into the guest's own spelling, or null.
const guestOfHost = (host) => {
  if (grants.length === 0) return null;
  let best = null;
  let bestLen = -1;
  for (const [g, h] of grants) {
    let cand = null;
    let len = 0;
    if (host === h) {
      cand = g;
      len = h.length;
    } else if (h === "/") {
      cand = g === "/" ? host : g + host;
      len = 1;
    } else if (host.startsWith(h + "/")) {
      cand = g + host.slice(h.length);
      len = h.length;
    }
    if (cand !== null && len > bestLen) {
      best = cand;
      bestLen = len;
    }
  }
  return best;
};

// The refusal's tail, spelling what the grants do cover — the same
// sentence the twin's refusals carry.
const grantsNote = () =>
  grantsGiven.length === 0
    ? "not granted (no grant was given)"
    : "not granted (the grants cover " + grantsGiven.join(", ") + ")";

// The import object, exported for drivers that instantiate the module
// themselves (the benchmark driver times fresh instantiations of one
// compiled module — node's startup and the compile stay out of its
// numbers). The closures close over this module's `mem`, assigned
// through setMemory after each instantiate resolves.
export const emoImports = () => ({
  println: (ptr, len) => {
    out(dec.decode(new Uint8Array(mem.buffer, ptr, len)) + "\n");
  },
  abort: (ptr, len) => {
    const msg = len ? dec.decode(new Uint8Array(mem.buffer, ptr, len)) : "";
    console.error("ABORT: " + msg);
    process.exit(1);
  },
  float_str: (f) => {
    const encoded = enc.encode(floatStr(f));
    new Uint8Array(mem.buffer, 60000, encoded.length).set(encoded);
    return [60000, encoded.length];
  },
  file_read: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("file: cannot read " + path + ": " + grantsNote());
      return [1, pending.length];
    }
    try {
      pending = readFileSync(mapped);
      return [0, pending.length];
    } catch (err) {
      pending = enc.encode("file: cannot read " + path + ": " + strerror(err));
      return [1, pending.length];
    }
  },
  file_write: (ptr, len, dptr, dlen) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const data = new Uint8Array(mem.buffer, dptr, dlen);
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("file: cannot write " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      writeFileSync(mapped, data);
      return [0, BigInt(data.length)];
    } catch (err) {
      pending = enc.encode("file: cannot write " + path + ": " + strerror(err));
      return [1, BigInt(pending.length)];
    }
  },
  fetch: (buf, cap) => {
    if (pending === null) throw new Error("fetch without a pending answer");
    const n = Math.min(pending.length, cap);
    new Uint8Array(mem.buffer, buf, n).set(pending.subarray(0, n));
    pending = null;
    return n;
  },
  os_open: (ptr, len, mode) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: open " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      const flags = mode === 0 ? "r" : mode === 1 ? "w" : "a";
      const fd = openSync(mapped, flags, 0o644);
      const n = nextFd++;
      fds.set(n, fd);
      return [0, BigInt(n)];
    } catch (err) {
      pending = enc.encode(osFail("open", path, err));
      return [1, BigInt(pending.length)];
    }
  },
  os_read: (fd, n) => {
    const f = fd === 0n ? 0 : fds.get(Number(fd));
    if (f === undefined) {
      pending = enc.encode("os: read: Bad file descriptor");
      return [1, pending.length];
    }
    if (n <= 0n) return [0, 0];
    try {
      const buf = Buffer.alloc(Number(n));
      const got = readSync(f, buf);
      pending = buf.subarray(0, got);
      return [0, got];
    } catch (err) {
      pending = enc.encode(osFail("read", "", err));
      return [1, BigInt(pending.length)];
    }
  },
  os_write: (fd, dptr, dlen) => {
    const f = fd === 1n ? 1 : fd === 2n ? 2 : fds.get(Number(fd));
    if (f === undefined) {
      pending = enc.encode("os: write: Bad file descriptor");
      return [1, BigInt(pending.length)];
    }
    try {
      writeSync(f, new Uint8Array(mem.buffer, dptr, dlen));
      return [0, BigInt(dlen)];
    } catch (err) {
      pending = enc.encode(osFail("write", "", err));
      return [1, BigInt(pending.length)];
    }
  },
  os_close: (fd) => {
    const f = fds.get(Number(fd));
    if (f === undefined) {
      pending = enc.encode("os: close: Bad file descriptor");
      return [1, BigInt(pending.length)];
    }
    try {
      closeSync(f);
      fds.delete(Number(fd));
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("close", "", err));
      return [1, BigInt(pending.length)];
    }
  },
  os_list_dir: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: opendir " + path + ": " + grantsNote());
      return [1, pending.length];
    }
    try {
      const names = readdirSync(mapped, { withFileTypes: false })
        .filter((name) => name !== "." && name !== "..")
        .sort((a, b) => Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8")));
      pending = enc.encode(names.join("\0"));
      return [0, pending.length];
    } catch (err) {
      pending = enc.encode(osFail("opendir", path, err));
      return [1, pending.length];
    }
  },
  os_mkdir: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: mkdir " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      mkdirSync(mapped, 0o755);
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("mkdir", path, err));
      return [1, BigInt(pending.length)];
    }
  },
  os_rmdir: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: rmdir " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      rmdirSync(mapped);
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("rmdir", path, err));
      return [1, BigInt(pending.length)];
    }
  },
  os_unlink: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: unlink " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      unlinkSync(mapped);
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("unlink", path, err));
      return [1, BigInt(pending.length)];
    }
  },
  os_rename: (optr, olen, nptr, nlen) => {
    const oldPath = dec.decode(new Uint8Array(mem.buffer, optr, olen));
    const newPath = dec.decode(new Uint8Array(mem.buffer, nptr, nlen));
    const oldMapped = guestResolve(oldPath);
    if (oldMapped === null) {
      pending = enc.encode("os: rename " + oldPath + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    const newMapped = guestResolve(newPath);
    if (newMapped === null) {
      pending = enc.encode("os: rename " + newPath + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      renameSync(oldMapped, newMapped);
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("rename", oldPath, err));
      return [1, BigInt(pending.length)];
    }
  },
  os_getcwd: () => {
    const g = guestOfHost(process.cwd());
    if (g === null) {
      pending = enc.encode("os: getcwd: " + grantsNote());
      return [1, pending.length];
    }
    pending = enc.encode(g);
    return [0, pending.length];
  },
  os_chdir: (ptr, len) => {
    const path = dec.decode(new Uint8Array(mem.buffer, ptr, len));
    const mapped = guestResolve(path);
    if (mapped === null) {
      pending = enc.encode("os: chdir " + path + ": " + grantsNote());
      return [1, BigInt(pending.length)];
    }
    try {
      process.chdir(mapped);
      return [0, 0n];
    } catch (err) {
      pending = enc.encode(osFail("chdir", path, err));
      return [1, BigInt(pending.length)];
    }
  },
  // The entropy the os half's host can actually supply: Node's CSPRNG,
  // the same source the typescript target reads. A refused source is
  // the (R.error, "rand: getentropy: …") value, the c runtime's text.
  rand_bytes: (n) => {
    try {
      pending = randomBytes(n < 0n ? 0 : Number(n));
      return [0, pending.length];
    } catch (err) {
      pending = enc.encode("rand: getentropy: " + String(err.message || err));
      return [1, pending.length];
    }
  },
  // The clock half of the time package. The wall clock answers UTC
  // epoch milliseconds — Date.now is exactly that — and the monotonic
  // clock answers nanoseconds floor'd from performance.now()'s
  // milliseconds, the reading binary64 can carry. The timing half has
  // no import: the driver runs the whole program synchronously inside
  // one call to main, so a sleep cannot park, and the guest raises at
  // the call instead.
  time_now_ms: () => {
    return BigInt(Date.now());
  },
  time_mono_ns: () => {
    return BigInt(Math.trunc(performance.now() * 1e6));
  },
  // The canvas package's drawing doors: the browser host answers them
  // with Canvas 2D calls, and a headless Node run has no surface to
  // paint — the doors accept and the run continues, so an artifact
  // that draws still runs for everything that is not the pixels.
  canvas_clear: (_color) => {},
  canvas_rect: (_x, _y, _w, _h, _radius, _color) => {},
  canvas_line: (_x1, _y1, _x2, _y2, _width, _dash, _color) => {},
  canvas_text: (_ptr, _len, _x, _y, _size, _weight, _color) => {},
  canvas_set_clip: (_x, _y, _w, _h) => {},
  canvas_clear_clip: () => {},
  canvas_set_font: (_ptr, _len) => {},
  // The event half's scheduling and affordance doors: a headless Node
  // run has no frame to animate and no text affordance to focus — the
  // browser host answers these for real.
  canvas_frame_request: (_tag) => {},
  canvas_timer_request: (_tag, _ms) => {},
  canvas_timer_cancel: (_tag) => {},
  canvas_input_focus: () => {},
  canvas_input_caret: (_x, _y, _w, _h) => {},
  canvas_size: (_w, _h) => {},
  canvas_image: (_ptr, _len, _x, _y, _w, _h) => {},
  canvas_stream_open: (_tag, _ptr, _len) => {},
  canvas_stream_close: (_tag) => {},
});
export const setMemory = (m) => {
  mem = m;
};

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

// OCaml's %g — the rule the interpreter's `emo_to_string` follows, and
// the same one the TS runtime's `g6` implements: six significant
// digits, exponent form when the rounded value's exponent is below -4
// or at 6 and above, exponent spelled with a sign and two digits. It
// walks the exact decimal expansion: `toFixed` rounds a tie at the
// sixth digit away from zero (789200.5 as 789201, where the
// interpreter spells 789200) and judging the form before rounding
// spells 999999.5 as 1000000, where the interpreter spells 1e+06.
// NaN and the infinities answer the special spellings first.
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
  // q × 10^unit is the rounded value; e is its leading digit's power.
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

// Executed directly (node wasm_host.mjs [--dir HOST[::GUEST]]...
// <module.wasm>): compile the artifact, supply the imports, run the
// entry. Imported (the benchmark driver): only the exported factory
// and setter are used. The argv path may differ from the specifier
// through a symlink (/tmp on macOS resolves to /private/tmp), so both
// spellings count.
const direct =
  process.argv[1] !== undefined &&
  moduleArg !== undefined &&
  (import.meta.url === pathToFileURL(process.argv[1]).href ||
    import.meta.url ===
      pathToFileURL(realpathSync(process.argv[1])).href);
if (direct) {
  const bytes = await readFile(moduleArg);
  const module_ = await WebAssembly.compile(bytes);
  const instance = await WebAssembly.instantiate(module_, { emo: emoImports() });
  setMemory(instance.exports.mem);
  instance.exports.main();
}
