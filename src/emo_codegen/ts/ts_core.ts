// The Emo runtime's core: tagged values, the stringification rule,
// builtins, and method dispatch. It holds no host dependency — the
// platform-specific half is a host object installed by the file this
// one is concatenated with, ts_node.ts for a Node program. Emitted
// programs are self-contained; everything lives in one namespace, E.

// The host seam. A Node program runs each task under an async-local
// store carrying its pid and can host the networking section.
// `method` answers _hostMethodMiss for every receiver the host does not
// own, which leaves the core's own dispatch table in charge.
interface EHost {
  write(text: string): void;
  runAs<T>(pid: number, f: () => T): T;
  currentPid(): number | null;
  shutdownOnRootEnd(): boolean;
  shutdown(): void;
  method(recv: any, name: string, args: any[]): any;
  runtimeImpl(name: string, args: any[]): any;
}
let _host: EHost;

// The builtin-method arms inside [method] await the async rendering —
// `to_string` on a container dispatches through its elements' own
// `to_string` — so [method] itself is async; every call site already
// awaits it.
const _hostMethodMiss = Symbol("host method miss");

// The timing half of the time package: the sleep both hosts share. The
// timer rides the event loop, so the parked task yields to every other
// task while it waits; the active-timer set is what a Node shutdown
// clears, so a task parked past the root's end never holds the loop
// open. Node clamps one timer at 2^31-1 ms, so a longer sleep re-arms
// in slices and the contract holds.
const _sleepTimers = new Set<ReturnType<typeof setTimeout>>();

async function sleepMs(ms: number): Promise<void> {
  if (!(ms >= 0) || !Number.isFinite(ms)) {
    throw new Error("`time_sleep_ms` expects a non-negative millisecond count");
  }
  if (ms === 0) return;
  const slice = ms > 2147483647 ? 2147483647 : ms;
  await new Promise<void>((resolve) => {
    const t = setTimeout(() => {
      _sleepTimers.delete(t);
      resolve();
    }, slice);
    _sleepTimers.add(t);
  });
  if (ms > slice) await sleepMs(ms - slice);
}

const _mailboxes = new Map<number, any[]>();
const _waiters = new Map<number, (msg: any) => void>();
const _spawnTimers = new Set<ReturnType<typeof setTimeout>>();
let _nextPid = 1;
let _rootPid = 0;

class EHalt {}
class EReturn {
  value: any;
  constructor(value: any) {
    this.value = value;
  }
}

// A break or continue written inside a receive branch binds to the loop
// around the receive, which sits outside the dispatch callback's
// function boundary: the branch throws the jump and the loop's catch
// turns it back into its own `break`/`continue`.
class EBreak {
  id: number;
  constructor(id: number) {
    this.id = id;
  }
}
class EContinue {
  id: number;
  constructor(id: number) {
    this.id = id;
  }
}

// The root process is the program: once it ends, every task still
// parked is dropped. Closing the handles they were parked on is what
// wakes them, so each resumption point calls _endIfShutdown before it
// continues — unwinding the task instead of running it past the root.
// A handle the task owns by then is passed in, so it is released too.
class EProgramEnd {}
let _shutdown = false;

function _endIfShutdown(handle?: any): void {
  if (!_shutdown) return;
  if (handle) {
    try {
      if (handle.destroy) handle.destroy();
      else if (handle.close) handle.close();
    } catch (e) {}
  }
  throw new EProgramEnd();
}

// Processes end cleanly on EHalt/EReturn and on the program's end. Any
// other exception leaves the entry on purpose: the emitted wrapper's
// own catch reports it and sets exit 70 — reporting it here instead
// printed the sentence and then exited 0 (found 2026-11-25: an Emo
// exception raised inside a receive branch). A spawned process's
// exception ends that process silently, in _taskEnd.
function _taskError(e: any): any {
  if (e instanceof EHalt || e instanceof EReturn || e instanceof EProgramEnd)
    return undefined;
  throw e;
}

function _taskEnd(e: any): void {
  if (e instanceof EProgramEnd) return;
  if (e instanceof EHalt || e instanceof EReturn) return;
  if (e instanceof EEmoException) return;
  throw e;
}

// The root body has ended. On Node that means the program has ended —
// see the host's shutdownOnRootEnd.
function _markRootEnd(): void {
  if (_host.shutdownOnRootEnd()) _shutdown = true;
}

function endRoot(): void {
  _markRootEnd();
  _host.shutdown();
}

// A spawned task resumes from an await only while the root still lives;
// once the root has ended the task is dropped. The root's own awaits
// stay live after markRootEnd so its wrapper can finish normally.
function guardValue<T>(v: T): T {
  if (_shutdown && _host.currentPid() !== _rootPid) throw new EProgramEnd();
  return v;
}

// Node runs emitted programs in strip-only mode: plain field
// declarations and explicit assignments only — no parameter
// properties, no enums, no decorators.

class EFloat {
  v: number;
  constructor(v: number) {
    this.v = v;
  }
}

class EChar {
  c: number; // a Unicode scalar value
  constructor(c: number) {
    this.c = c;
  }
}

class EBox {
  v: any;
  constructor(v: any) {
    this.v = v;
  }
}

// The Atomic cell — Box's synchronized sibling (CHECK.md, the atomic
// memory model). Every Emo process here cooperates on one event loop and
// switches only at defined points, so the exact no-op is a correct
// lowering: the reads and writes are plain field access.
class EAtomic {
  v: any;
  constructor(v: any) {
    this.v = v;
  }
}

class EBytes {
  data: Uint8Array;
  constructor(n: number) {
    this.data = new Uint8Array(n);
  }
}

// The List deque: a doubly-linked chain with O(1) push and pop at both
// ends. The identity is the object, so mutation is visible through every
// alias — the same shape a Box takes. Dispatch goes through E.method's
// EList arms, so the class carries no methods of its own (an `is`
// interface check stays false, like Box and Bytes).
class EListNode {
  v: any;
  prev: EListNode | null;
  next: EListNode | null;
  constructor(v: any) {
    this.v = v;
    this.prev = null;
    this.next = null;
  }
}

class EList {
  head: EListNode | null;
  tail: EListNode | null;
  size: number;
  constructor() {
    this.head = null;
    this.tail = null;
    this.size = 0;
  }
}

function listPushFront(l: EList, v: any): EList {
  const node = new EListNode(v);
  node.next = l.head;
  if (l.head) l.head.prev = node;
  else l.tail = node;
  l.head = node;
  l.size++;
  return l;
}

function listPushBack(l: EList, v: any): EList {
  const node = new EListNode(v);
  node.prev = l.tail;
  if (l.tail) l.tail.next = node;
  else l.head = node;
  l.tail = node;
  l.size++;
  return l;
}

function listPopFront(l: EList): any {
  if (!l.head) throw new Error("`pop_front` on an empty List");
  const node = l.head;
  l.head = node.next;
  if (l.head) l.head.prev = null;
  else l.tail = null;
  l.size--;
  return node.v;
}

function listPopBack(l: EList): any {
  if (!l.tail) throw new Error("`pop_back` on an empty List");
  const node = l.tail;
  l.tail = node.prev;
  if (l.tail) l.tail.next = null;
  else l.head = null;
  l.size--;
  return node.v;
}

function listToArray(l: EList): any[] {
  const items: any[] = [];
  for (let n = l.head; n; n = n.next) items.push(n.v);
  return items;
}

// The ArrayBuilder: a growable array under construction. JS's own
// Array.push is already amortized O(1), so the class holds the buffer and
// nothing else; `to_array` hands out a copy through EArray's own slice.
// Dispatch goes through E.method's EBuilder arms, so the class carries no
// methods of its own (an `is` interface check stays false, like Box and
// Bytes).
class EBuilder {
  items: any[];
  constructor() {
    this.items = [];
  }
}

class ETuple {
  items: any[];
  constructor(items: any[]) {
    this.items = items;
  }
}

class EArray {
  items: any[];
  constructor(items: any[]) {
    this.items = items;
  }
}

// The Map: a mutable, insertion-ordered hash table. JS's own Map keeps
// insertion order; the keys cross it normalized to tagged strings, so
// the primitive Emo key types hash and compare per Emo's rule (Int64
// 1n, Byte 1, and Float64 1.0 are three distinct keys).
class EMap {
  entries: Map<string, [any, any]>;
  constructor() {
    this.entries = new Map();
  }
}

function isMapKey(k: any): boolean {
  return (
    typeof k === "string" ||
    typeof k === "bigint" ||
    typeof k === "number" ||
    typeof k === "boolean" ||
    isFloat(k) ||
    isChar(k)
  );
}

function emoMapKey(k: any): string {
  if (typeof k === "string") return "s:" + k;
  if (typeof k === "bigint") return "i:" + k.toString();
  if (typeof k === "number") return "y:" + k;
  if (typeof k === "boolean") return "b:" + k;
  if (isFloat(k)) return "f:" + k.v;
  if (isChar(k)) return "c:" + k.c;
  throw new Error(
    "a map key must be a String, Int64, Byte, Bool, Char, or Float64"
  );
}

class EEnum {
  type: string;
  member: string;
  constructor(type: string, member: string) {
    this.type = type;
    this.member = member;
  }
}

class EPid {
  id: number;
  constructor(id: number) {
    this.id = id;
  }
}

// Void's own value: a singleton distinct from undefined/null, so the
// not-yet-run const cache keeps `undefined` as its sentinel while a Void
// result renders, compares, and answers `is(Void)` like every target's.
class EVoid {}
const E_VOID = new EVoid();

// A message crosses a process boundary by copy: the receiver must not
// observe a write the sender makes after the send. The rule is the
// interpreter's `snapshot` (emo_eval.ml) — every mutable aggregate is
// rebuilt, while primitive data (Int64, Float64, String, Char, Bool),
// an Enum, a Pid, and a Closure pass through as-is (the closure is an
// identity the boundary deliberately shares).
function deepCopy(v: any): any {
  if (v instanceof EBox) return new EBox(deepCopy(v.v));
  // The one declared exception: an Atomic copies as the handle to the
  // same cell — every operation on it is synchronized.
  if (v instanceof EAtomic) return v;
  if (v instanceof EBytes) {
    const copy = new EBytes(v.data.length);
    copy.data.set(v.data);
    return copy;
  }
  if (v instanceof ETuple) return new ETuple(v.items.map(deepCopy));
  if (v instanceof EArray) return new EArray(v.items.map(deepCopy));
  if (v instanceof EList) {
    const copy = new EList();
    for (let n = v.head; n; n = n.next) listPushBack(copy, deepCopy(n.v));
    return copy;
  }
  if (v instanceof EBuilder) {
    const copy = new EBuilder();
    copy.items = v.items.map(deepCopy);
    return copy;
  }
  if (v instanceof EMap) {
    const copy = new EMap();
    for (const [key, pair] of v.entries)
      copy.entries.set(key, [pair[0], deepCopy(pair[1])]);
    return copy;
  }
  // An Emo class instance: the class stays, the fields are copied.
  // Emitted classes carry their display name as a static `__emo`.
  const proto =
    v !== null && typeof v === "object" ? Object.getPrototypeOf(v) : null;
  const ctor = proto ? proto.constructor : null;
  if (ctor && typeof ctor.__emo === "string") {
    const copy = Object.create(proto);
    for (const key of Object.keys(v)) copy[key] = deepCopy(v[key]);
    return copy;
  }
  return v;
}

class EEmoException extends Error {
  messageValue: any;
  dataValue: any;
  constructor(messageValue: any, dataValue: any = null) {
    super("uncaught exception");
    this.messageValue = messageValue;
    this.dataValue = dataValue;
  }
}

function isFloat(x: any): x is EFloat {
  return x instanceof EFloat;
}

function isChar(x: any): x is EChar {
  return x instanceof EChar;
}

// The sort's compare, the `<`-twice three-way shape every target
// speaks, a NaN float sorting after every number; a string answers in
// UTF-8 byte order — code point order, never UTF-16 unit order (a
// supplementary character sorts above U+E000..FFFF, as the
// interpreter's bytes do). Code point order is byte order for every
// valid sequence; a string carrying escaped bytes compares through the
// codec instead, whose bytes are the ones the interpreter orders.
function emoStrLt(a: string, b: string): boolean {
  if (carriesEscaped(a) || carriesEscaped(b)) {
    const ha = utf8Encode(a);
    const hb = utf8Encode(b);
    const n = Math.min(ha.length, hb.length);
    for (let i = 0; i < n; i++) {
      if (ha[i] !== hb[i]) return ha[i] < hb[i];
    }
    return ha.length < hb.length;
  }
  let ia = 0;
  let ib = 0;
  while (ia < a.length && ib < b.length) {
    const ca = a.codePointAt(ia)!;
    const cb = b.codePointAt(ib)!;
    if (ca !== cb) return ca < cb;
    ia += ca > 0xffff ? 2 : 1;
    ib += cb > 0xffff ? 2 : 1;
  }
  return a.length - ia < b.length - ib;
}

function carriesEscaped(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c >= 0xdc80 && c <= 0xdcff) return true;
  }
  return false;
}

function emoScalarLt(a: any, b: any): boolean {
  if (typeof a === "bigint") return a < b;
  if (typeof a === "number") return a < b;
  if (typeof a === "boolean") return Number(a) < Number(b);
  if (typeof a === "string") return emoStrLt(a, b);
  if (isFloat(a)) {
    if (a.v < b.v) return true;
    if (b.v < a.v) return false;
    const an = a.v !== a.v;
    const bn = b.v !== b.v;
    return !an && bn; // a NaN sorts after every number, two NaNs equal
  }
  if (isChar(a)) return a.c < b.c;
  return false; // incomparable elements never move; the checker refused them
}

// Bottom-up merge sort: stable (the right element moves only when it
// is strictly smaller), value semantic — a fresh array, the input's
// items untouched, even when nothing moves.
function emoArraySort(items: any[]): any[] {
  const n = items.length;
  const start = items.slice();
  const scratch: any[] = new Array(n);
  let from = start;
  let to = scratch;
  for (let width = 1; width < n; width *= 2) {
    for (let i = 0; i < n; i += 2 * width) {
      const mid = Math.min(i + width, n);
      const end = Math.min(i + 2 * width, n);
      let l = i;
      let r = mid;
      let k = i;
      while (l < mid && r < end) {
        if (emoScalarLt(from[r], from[l])) to[k++] = from[r++];
        else to[k++] = from[l++];
      }
      while (l < mid) to[k++] = from[l++];
      while (r < end) to[k++] = from[r++];
    }
    const swap = from;
    from = to;
    to = swap;
  }
  const result: any[] = new Array(n);
  for (let i = 0; i < n; i++) result[i] = from[i];
  return result;
}

function isInt(x: any): boolean {
  return typeof x === "number" && Number.isInteger(x);
}

// The integer value is an Int64 (BigInt) everywhere; JS-native
// collections and APIs take numbers — this is the boundary.
function num(x: any): number {
  return typeof x === "bigint" ? Number(x) : (x as number);
}

function isI64(x: any): boolean {
  return typeof x === "bigint";
}

// The exact decimal value of a finite non-zero double, num / 10^scale:
// a subnormal is frac × 5^1074 over 10^1074, a normal one sig × 2^e.
const f64view = new Float64Array(1);
const u64view = new BigUint64Array(f64view.buffer);

function fiveTo(n: number): bigint {
  let r = 1n;
  let b = 5n;
  while (n > 1) {
    if (n & 1) r *= b;
    n >>= 1;
    b *= b;
  }
  return r * b;
}

function decimalOf(x: number): [bigint, number] {
  f64view[0] = x;
  const bits = u64view[0];
  const biased = Number((bits >> 52n) & 0x7ffn);
  const frac = bits & ((1n << 52n) - 1n);
  if (biased === 0) return [frac * fiveTo(1074), 1074];
  const sig = frac | (1n << 52n);
  const e = biased - 1075;
  if (e >= 0) return [sig << BigInt(e), 0];
  return [sig * fiveTo(-e), -e];
}

// OCaml's %g — the rule the interpreter's `emo_to_string` follows, and
// the same one the wasm host's `g6` implements: six significant
// digits, exponent form when the rounded value's exponent is below -4
// or at 6 and above, exponent spelled with a sign and two digits. It
// walks the exact decimal expansion: `toFixed` rounds a tie at the
// sixth digit away from zero (789200.5 as 789201, where the
// interpreter spells 789200) and judging the form before rounding
// spells 999999.5 as 1000000, where the interpreter spells 1e+06.
function g6(x: number): string {
  if (Number.isNaN(x)) return "nan";
  if (x === Infinity) return "inf";
  if (x === -Infinity) return "-inf";
  const negative = Object.is(x, -0) || x < 0;
  const a = Math.abs(x);
  if (a === 0) return negative ? "-0" : "0";
  const [n, scale] = decimalOf(a);
  const dropped = n.toString().length - 6;
  let q: bigint;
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
  let out: string;
  if (e >= -4 && e < 6) {
    if (e >= 0) {
      out =
        kept.length <= e + 1
          ? kept + "0".repeat(e + 1 - kept.length)
          : kept.slice(0, e + 1) + "." + kept.slice(e + 1);
    } else {
      out = "0." + "0".repeat(-e - 1) + kept;
    }
    if (out.includes(".")) out = out.replace(/0+$/, "").replace(/\.$/, "");
  } else {
    const rest = kept.slice(1).replace(/0+$/, "");
    out =
      kept[0] +
      (rest ? "." + rest : "") +
      "e" +
      (e < 0 ? "-" : "+") +
      String(Math.abs(e)).padStart(2, "0");
  }
  return (negative ? "-" : "") + out;
}

function floatStr(f: number): string {
  if (Object.is(f, -0)) return "-0.0";
  if (Number.isInteger(f) && Math.abs(f) < 1e16) return f.toFixed(1);
  return g6(f);
}

// Strings are byte strings on every target (`net.md`: write sends bytes,
// not characters), so `to_bytes` and `Bytes.to_string` are the codec,
// written out like `%g` above. A JS string cannot hold a raw non-UTF-8
// byte, so an invalid byte rides the one free lane the representation
// leaves — the unpaired surrogate U+DC80..U+DCFF, Python's
// surrogateescape — and the encoder maps each one back to exactly the
// byte it came from. A byte stream read on this target keeps its bytes
// through `length`, `substring`, `==`, `to_bytes`, and `write`, the way
// the byte targets memcpy them; `chars()` refuses the string instead,
// as the interpreter refuses malformed UTF-8. Lone surrogates outside
// the escape lane (unreachable from this codec) still repair to U+FFFD.

function utf8Encode(s: string): Uint8Array {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    let cp = s.charCodeAt(i);
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < s.length) {
      const lo = s.charCodeAt(i + 1);
      if (lo >= 0xdc00 && lo <= 0xdfff) {
        cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
        i++;
      } else {
        cp = 0xfffd;
      }
    } else if (cp >= 0xdc80 && cp <= 0xdcff) {
      // An escaped byte rides back out as the byte it came in as.
      out.push(cp & 0xff);
      continue;
    } else if (cp >= 0xdc00 && cp <= 0xdfff) {
      cp = 0xfffd;
    }
    if (cp < 0x80) out.push(cp);
    else if (cp < 0x800)
      out.push(0xc0 | (cp >> 6), 0x80 | (cp & 63));
    else if (cp < 0x10000)
      out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
    else
      out.push(
        0xf0 | (cp >> 18),
        0x80 | ((cp >> 12) & 63),
        0x80 | ((cp >> 6) & 63),
        0x80 | (cp & 63)
      );
  }
  return Uint8Array.from(out);
}

function utf8Decode(d: Uint8Array): string {
  let s = "";
  for (let i = 0; i < d.length; ) {
    const b = d[i];
    if (b < 0x80) {
      s += String.fromCharCode(b);
      i++;
      continue;
    }
    const len = b < 0xe0 ? 2 : b < 0xf0 ? 3 : 4;
    let cp = 0;
    let ok = i + len <= d.length;
    if (ok && len === 2) {
      cp = b & 0x1f;
      ok = b >= 0xc2;
    } else if (ok && len === 3) {
      cp = b & 0x0f;
      ok = b >= 0xe0 && b < 0xf0;
    } else if (ok) {
      cp = b & 0x07;
      ok = b >= 0xf0 && b < 0xf5;
    }
    for (let k = 1; ok && k < len; k++) {
      const c = d[i + k];
      if ((c & 0xc0) !== 0x80) ok = false;
      else cp = (cp << 6) | (c & 0x3f);
    }
    if (
      !ok ||
      (len === 3 && cp < 0x800) ||
      (len === 4 && cp < 0x10000) ||
      (cp >= 0xd800 && cp <= 0xdfff) ||
      cp > 0x10ffff
    ) {
      // The byte itself rides the escape lane, one byte per refusal —
      // the byte targets keep the raw bytes, and so does this lane.
      s += String.fromCharCode(0xdc00 | b);
      i++;
      continue;
    }
    if (cp > 0xffff) {
      cp -= 0x10000;
      s += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
    } else {
      s += String.fromCharCode(cp);
    }
    i += len;
  }
  return s;
}

// A String is a UTF-8 byte sequence on every target, so `length`,
// `substring`, and `index_of` count bytes, never UTF-16 code units. An
// all-ASCII string is its own encoding and takes the JS fast path; any
// other goes through the codec, where an escaped byte counts its one
// byte — a substring cut inside a multi-byte sequence answers the raw
// bytes here, the way the byte targets keep them.
const ASCII_ONLY = /^[\x00-\x7f]*$/;

function utf8Length(s: string): number {
  if (ASCII_ONLY.test(s)) return s.length;
  let n = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 0x80) n += 1;
    else if (c >= 0xdc80 && c <= 0xdcff) n += 1;
    else if (c < 0x800) n += 2;
    else if (
      c >= 0xd800 &&
      c <= 0xdbff &&
      i + 1 < s.length &&
      (s.charCodeAt(i + 1) & 0xfc00) === 0xdc00
    ) {
      n += 4;
      i++;
    } else n += 3;
  }
  return n;
}

function utf8Substring(s: string, start: number, len: number): string {
  const total = utf8Length(s);
  if (start < 0 || len < 0 || start + len > total)
    throw new Error(
      "substring (" + start + ", " + len + ") is out of bounds for a length-" +
        total + " String"
    );
  if (ASCII_ONLY.test(s)) return s.substr(start, len);
  return utf8Decode(utf8Encode(s).subarray(start, start + len));
}

function utf8IndexOf(s: string, needle: string): number {
  if (ASCII_ONLY.test(s) && ASCII_ONLY.test(needle)) return s.indexOf(needle);
  const h = utf8Encode(s);
  const n = utf8Encode(needle);
  outer: for (let i = 0; i + n.length <= h.length; i++) {
    for (let k = 0; k < n.length; k++) if (h[i + k] !== n[k]) continue outer;
    return i;
  }
  return -1;
}

// `trim` strips the interpreter's five whitespace bytes — space, tab,
// newline, carriage return, form feed — and `lower` folds A–Z only. The
// methods see bytes, so neither reaches past ASCII the way the JS
// `trim` (every Unicode space) and `toLowerCase` (every script) do.
function isTrimSpace(c: number): boolean {
  return c === 32 || c === 9 || c === 10 || c === 13 || c === 12;
}

function asciiTrim(s: string): string {
  let a = 0;
  let b = s.length;
  while (a < b && isTrimSpace(s.charCodeAt(a))) a++;
  while (b > a && isTrimSpace(s.charCodeAt(b - 1))) b--;
  return s.slice(a, b);
}

function asciiLower(s: string): string {
  return s.replace(/[A-Z]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 32));
}

function asciiUpper(s: string): string {
  return s.replace(/[a-z]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 32));
}

// Deep equality: primitives by value, compounds element-wise,
// instances through their class-declared content (__eq).
function isVoid(v: any): boolean {
  return v === null || v === undefined || v instanceof EVoid;
}

function deepEq(a: any, b: any): boolean {
  if (isVoid(a) && isVoid(b)) return true;
  if (a === b) return true;
  if (isFloat(a) && isFloat(b)) return a.v === b.v;
  if (isChar(a) && isChar(b)) return a.c === b.c;
  if (a instanceof ETuple && b instanceof ETuple)
    return (
      a.items.length === b.items.length &&
      a.items.every((x: any, i: number) => deepEq(x, b.items[i]))
    );
  if (a instanceof EArray && b instanceof EArray)
    return (
      a.items.length === b.items.length &&
      a.items.every((x: any, i: number) => deepEq(x, b.items[i]))
    );
  if (a instanceof EMap && b instanceof EMap) {
    if (a.entries.size !== b.entries.size) return false;
    for (const [key, kv] of a.entries) {
      const other = b.entries.get(key);
      if (!other || !deepEq(kv[1], other[1])) return false;
    }
    return true;
  }
  if (a instanceof EEnum && b instanceof EEnum)
    return a.type === b.type && a.member === b.member;
  if (a instanceof EBytes && b instanceof EBytes)
    return (
      a.data.length === b.data.length &&
      a.data.every((x: number, i: number) => x === b.data[i])
    );
  if (a instanceof EList && b instanceof EList) {
    if (a.size !== b.size) return false;
    let na = a.head;
    let nb = b.head;
    while (na && nb) {
      if (!deepEq(na.v, nb.v)) return false;
      na = na.next;
      nb = nb.next;
    }
    return true;
  }
  if (a instanceof EBuilder && b instanceof EBuilder) {
    if (a.items.length !== b.items.length) return false;
    return a.items.every((x: any, i: number) => deepEq(x, b.items[i]));
  }
  if (a instanceof EPid && b instanceof EPid) return a.id === b.id;
  if (a instanceof EBox && b instanceof EBox)
    return deepEq(a.v, b.v); // the values the cells hold now
  if (a instanceof EAtomic && b instanceof EAtomic)
    return deepEq(a.v, b.v); // the values the cells hold now
  if (
    a &&
    b &&
    typeof a === "object" &&
    typeof b === "object" &&
    typeof a.__eq === "function"
  )
    return a.__eq(b);
  return false;
}

// Inside a map's rendering, strings show quoted — the debug form the
// interpreter's Map rendering uses.
// The synchronous rendering, for the paths that cannot await (error
// messages, NoMethodError, the host's crash report). An instance
// renders as its structure dump, like every other target's.
function toStr(v: any): string {
  if (typeof v === "number") return String(v);
  if (typeof v === "bigint") return v.toString();
  if (typeof v === "string") return v;
  if (typeof v === "boolean") return v ? "true" : "false";
  if (isVoid(v)) return "void";
  if (isFloat(v)) return floatStr(v.v);
  if (isChar(v)) return String.fromCodePoint(v.c);
  if (v instanceof EBox) return "<box>";
  if (v instanceof EAtomic) return "<atomic>";
  if (v instanceof EBytes) return "Bytes[" + v.data.length + "]";
  if (v instanceof EList) {
    const items: string[] = [];
    for (let n = v.head; n; n = n.next) items.push(toStr(n.v));
    return "List[" + items.join(", ") + "]";
  }
  if (v instanceof EBuilder)
    return "ArrayBuilder[" + v.items.map(toStr).join(", ") + "]";
  if (v instanceof ETuple) return "(" + v.items.map(toStr).join(", ") + ")";
  if (v instanceof EArray) return "[" + v.items.map(toStr).join(", ") + "]";
  if (v instanceof EMap)
    return (
      "{" +
      [...v.entries.values()]
        .map((kv: [any, any]) => toStrDbg(kv[0]) + ": " + toStrDbg(kv[1]))
        .join(", ") +
      "}"
    );
  // The bare tag — the interpreter's form, and every other target's
  // (CHECK.md, the enum display entry): the qualified spelling is the
  // vocabulary's written form, not a value's.
  if (v instanceof EEnum) return v.member;
  if (v instanceof EPid) return "<pid " + v.id + ">";
  if (v instanceof EEmoException) return toStr(v.messageValue);
  if (v && typeof v === "object" && v.constructor && v.constructor.__emo) {
    const fields: string[] = v.constructor.__emoFields ?? [];
    return (
      "#" +
      classDisplayName(v.constructor.__emo) +
      "(" +
      fields.map((n: string) => n + ": " + toStrDbg(v[n])).join(", ") +
      ")"
    );
  }
  return String(v);
}

// The debug form's quoted string — Utf8.str_quote's rule: backslash and
// quote escaped, \n \t \r spelled, every other control byte (< 0x20) as
// three-digit octal, every other byte (UTF-8 included) raw. Walking the
// JS code units leaves multi-byte characters and surrogateescape bytes
// untouched, so utf8Encode writes the exact original bytes back out.
function quoteDbg(s: string): string {
  let out = '"';
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c === 34) out += '\\"';
    else if (c === 92) out += "\\\\";
    else if (c === 10) out += "\\n";
    else if (c === 9) out += "\\t";
    else if (c === 13) out += "\\r";
    else if (c < 32) out += "\\0" + (c >> 3) + (c & 7);
    else out += s.charAt(i);
  }
  return out + '"';
}

function toStrDbg(v: any): string {
  if (typeof v === "string") return quoteDbg(v);
  if (v instanceof EList) {
    const items: string[] = [];
    for (let n = v.head; n; n = n.next) items.push(toStrDbg(n.v));
    return "List[" + items.join(", ") + "]";
  }
  if (v instanceof EBuilder)
    return "ArrayBuilder[" + v.items.map(toStrDbg).join(", ") + "]";
  if (v instanceof ETuple) return "(" + v.items.map(toStrDbg).join(", ") + ")";
  if (v instanceof EArray) return "[" + v.items.map(toStrDbg).join(", ") + "]";
  if (v instanceof EMap)
    return (
      "{" +
      [...v.entries.values()]
        .map((kv: [any, any]) => toStrDbg(kv[0]) + ": " + toStrDbg(kv[1]))
        .join(", ") +
      "}"
    );
  return toStr(v);
}

// A bounded rendering for diagnostics — the interpreter's brief_value:
// a String past 40 bytes is cut on a UTF-8 scalar boundary, a container
// past four elements collapses to its size, and an enum member keeps
// its `Enum.member` spelling.
function briefStr(v: any): string {
  const container = (what: string, open: string, close: string, items: any[]) =>
    items.length > 4
      ? "a " + items.length + "-element " + what
      : open + items.map(briefStr).join(", ") + close;
  if (v instanceof ETuple) return container("Tuple", "(", ")", v.items);
  if (v instanceof EArray) return container("Array", "[", "]", v.items);
  if (v instanceof EList) {
    const items: any[] = [];
    for (let n = v.head; n; n = n.next) items.push(n.v);
    return container("List", "List[", "]", items);
  }
  if (v instanceof EBuilder)
    return container("ArrayBuilder", "ArrayBuilder[", "]", v.items);
  if (typeof v === "string") {
    if (utf8Length(v) <= 40) return quoteDbg(v);
    const bytes = utf8Encode(v);
    let cut = 40;
    while (cut > 0 && (bytes[cut - 1] & 0xc0) === 0x80) cut--;
    return quoteDbg(utf8Decode(bytes.subarray(0, cut))) + "...";
  }
  if (v instanceof EEnum) return v.type + "." + v.member;
  if (
    typeof v === "number" ||
    typeof v === "bigint" ||
    typeof v === "boolean" ||
    isFloat(v) ||
    isChar(v) ||
    isVoid(v)
  )
    return toStrDbg(v);
  if (v instanceof EBox) return "Box";
  if (v instanceof EAtomic) return "Atomic";
  if (v instanceof EMap) return "Map";
  if (v instanceof EBytes) return "Bytes";
  if (v instanceof EPid) return "Pid";
  if (typeof v === "function") return "an arrow block";
  return tag(v);
}

// The entry module renders bare — the interpreter names the entry
// file's module nothing, so "main.Local" renders as "#Local(...)";
// a class in a main/ subdirectory keeps its full path.
function classDisplayName(full: string): string {
  return full.startsWith("main.") && !full.slice(5).includes(".")
    ? full.slice(5)
    : full;
}

// The one stringification rule: interpolation, println, and `.to_string()`
// share it. An instance renders as its structure dump on every target; a
// class's own `to_string` answers only an explicit call, never a rendered
// value. A plain value answers a string with no promise, so the emitted
// `instanceof Promise ? await : ...` keeps the scheduler's turn order
// byte-for-byte.
function joinP(
  parts: (string | Promise<string>)[],
  open: string,
  sep: string,
  close: string,
): string | Promise<string> {
  if (parts.every((p) => typeof p === "string"))
    return open + parts.join(sep) + close;
  return Promise.all(parts).then(
    (ps: string[]) => open + ps.join(sep) + close,
  );
}

function toStrP(v: any): string | Promise<string> {
  if (typeof v === "number") return String(v);
  if (typeof v === "bigint") return v.toString();
  if (typeof v === "string") return v;
  if (typeof v === "boolean") return v ? "true" : "false";
  if (isVoid(v)) return "void";
  if (isFloat(v)) return floatStr(v.v);
  if (isChar(v)) return String.fromCodePoint(v.c);
  if (v instanceof EBox) return "<box>";
  if (v instanceof EAtomic) return "<atomic>";
  if (v instanceof EBytes) return "Bytes[" + v.data.length + "]";
  if (v instanceof EList) {
    const items: (string | Promise<string>)[] = [];
    for (let n = v.head; n; n = n.next) items.push(toStrP(n.v));
    return joinP(items, "List[", ", ", "]");
  }
  if (v instanceof EBuilder) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrP(it));
    return joinP(items, "ArrayBuilder[", ", ", "]");
  }
  if (v instanceof ETuple) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrP(it));
    return joinP(items, "(", ", ", ")");
  }
  if (v instanceof EArray) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrP(it));
    return joinP(items, "[", ", ", "]");
  }
  if (v instanceof EMap) {
    const items: (string | Promise<string>)[] = [];
    for (const kv of [...v.entries.values()])
      items.push(joinP([toStrDbgP(kv[0]), toStrDbgP(kv[1])], "", ": ", ""));
    return joinP(items, "{", ", ", "}");
  }
  // The bare tag — the interpreter's form, and every other target's
  // (CHECK.md, the enum display entry): the qualified spelling is the
  // vocabulary's written form, not a value's.
  if (v instanceof EEnum) return v.member;
  if (v instanceof EPid) return "<pid " + v.id + ">";
  if (v instanceof EEmoException) return toStrP(v.messageValue);
  if (v && typeof v === "object" && v.constructor && v.constructor.__emo) {
    const fields: string[] = v.constructor.__emoFields ?? [];
    const items: (string | Promise<string>)[] = [];
    for (const n of fields)
      items.push(joinP([n + ": ", toStrDbgP(v[n])], "", "", ""));
    return joinP(
      items,
      "#" + classDisplayName(v.constructor.__emo) + "(",
      ", ",
      ")",
    );
  }
  return String(v);
}

function toStrDbgP(v: any): string | Promise<string> {
  if (typeof v === "string") return quoteDbg(v);
  if (v instanceof EList) {
    const items: (string | Promise<string>)[] = [];
    for (let n = v.head; n; n = n.next) items.push(toStrDbgP(n.v));
    return joinP(items, "List[", ", ", "]");
  }
  if (v instanceof EBuilder) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrDbgP(it));
    return joinP(items, "ArrayBuilder[", ", ", "]");
  }
  if (v instanceof ETuple) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrDbgP(it));
    return joinP(items, "(", ", ", ")");
  }
  if (v instanceof EArray) {
    const items: (string | Promise<string>)[] = [];
    for (const it of v.items) items.push(toStrDbgP(it));
    return joinP(items, "[", ", ", "]");
  }
  if (v instanceof EMap) {
    const items: (string | Promise<string>)[] = [];
    for (const kv of [...v.entries.values()])
      items.push(joinP([toStrDbgP(kv[0]), toStrDbgP(kv[1])], "", ": ", ""));
    return joinP(items, "{", ", ", "}");
  }
  return toStrP(v);
}

function println(v: any): any {
  _host.write(toStr(v) + "\n");
  return E_VOID;
}

function printlnP(v: any): any {
  const r = toStrP(v);
  if (typeof r === "string") {
    _host.write(r + "\n");
    return E_VOID;
  }
  return r.then((s: string) => {
    _host.write(s + "\n");
    return E_VOID;
  });
}

// ---- printf ----

// C17 §7.21.6.1 on the JS primitives. bigint Int64s format through
// two's-complement masking; floats take a BigInt-exact decimal
// expansion with round-half-to-even, matching the C targets' snprintf
// where `toFixed` (half away from zero) would not. `%s` measures width
// and precision in UTF-8 bytes; a cut landing mid-codepoint answers the
// raw bytes, the way the byte targets keep them.

class PFSpec {
  minus: boolean = false;
  plus: boolean = false;
  space: boolean = false;
  hash: boolean = false;
  zero: boolean = false;
  width: number | "*" | null = null;
  prec: number | "*" | null = null;
  conv: string = "d";
}

function pfParse(fmt: string): any[] {
  const parts: any[] = [];
  let text = "";
  const flush = () => {
    if (text) {
      parts.push(text);
      text = "";
    }
  };
  let i = 0;
  while (i < fmt.length) {
    if (fmt[i] !== "%") {
      text += fmt[i];
      i++;
      continue;
    }
    flush();
    i++;
    if (i >= fmt.length)
      throw new Error("printf: the format ends with a lone `%`");
    if (fmt[i] === "%") {
      parts.push("%");
      i++;
      continue;
    }
    const s = new PFSpec();
    while (i < fmt.length && "-+ #0".includes(fmt[i])) {
      const f = fmt[i];
      if (f === "-") s.minus = true;
      else if (f === "+") s.plus = true;
      else if (f === " ") s.space = true;
      else if (f === "#") s.hash = true;
      else s.zero = true;
      i++;
    }
    if (i < fmt.length && fmt[i] === "*") {
      s.width = "*";
      i++;
    } else if (i < fmt.length && fmt[i] >= "0" && fmt[i] <= "9") {
      let digits = "";
      while (i < fmt.length && fmt[i] >= "0" && fmt[i] <= "9") {
        digits += fmt[i];
        i++;
      }
      s.width = Math.min(Number(digits), 999999999);
    }
    if (i < fmt.length && fmt[i] === ".") {
      i++;
      if (i < fmt.length && fmt[i] === "*") {
        s.prec = "*";
        i++;
      } else {
        let digits = "";
        while (i < fmt.length && fmt[i] >= "0" && fmt[i] <= "9") {
          digits += fmt[i];
          i++;
        }
        // `%.f` spells an explicit precision of zero in C.
        s.prec = Math.min(Number(digits || "0"), 999999999);
      }
    }
    if (i < fmt.length && "hlLzjt".includes(fmt[i]))
      throw new Error(
        "printf: length modifiers (`h`, `l`, `ll`, `z`, ...) have no meaning in Emo"
      );
    if (i >= fmt.length)
      throw new Error("printf: the format ends with a bare `%`");
    s.conv = fmt[i];
    i++;
    if ("diuoxXcsfFeEgG".includes(s.conv)) parts.push(s);
    else if (s.conv === "a" || s.conv === "A")
      throw new Error(
        "printf: hex-float conversion `%" + s.conv + "` is not supported"
      );
    else if (s.conv === "n")
      throw new Error("printf: `%n` is not supported (it writes through pointers)");
    else if (s.conv === "p")
      throw new Error("printf: `%p` is not supported (Emo has no pointers)");
    else throw new Error("printf: unknown conversion `%" + s.conv + "`");
  }
  flush();
  return parts;
}

function pfSlots(parts: any[]): number {
  let n = 0;
  for (const p of parts) {
    if (typeof p === "string") continue;
    const s = p as PFSpec;
    n += (s.width === "*" ? 1 : 0) + (s.prec === "*" ? 1 : 0) + 1;
  }
  return n;
}

function pfDecompose(x: number): { neg: boolean; mant: bigint; exp: number } {
  const view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, x);
  const hi = view.getUint32(0);
  const lo = view.getUint32(4);
  const neg = (hi >>> 31) === 1;
  const rawExp = (hi >>> 20) & 0x7ff;
  const frac = (BigInt(hi & 0xfffff) << 32n) | BigInt(lo);
  if (rawExp === 0) return { neg, mant: frac, exp: -1074 };
  return { neg, mant: frac | (1n << 52n), exp: rawExp - 1075 };
}

// Round q+r/d to nearest, ties to even.
function pfRound(q: bigint, r: bigint, d: bigint): bigint {
  const twice = r * 2n;
  if (twice > d) return q + 1n;
  if (twice === d) return q + (q & 1n);
  return q;
}

// sign(mant × 2^exp − 10^x), exact, over positive integers.
function pfCmpPow10(mant: bigint, exp: number, x: number): number {
  let lnum = mant;
  let lden = 1n;
  let rnum = 1n;
  let rden = 1n;
  if (exp >= 0) lnum <<= BigInt(exp);
  else lden <<= BigInt(-exp);
  if (x >= 0) {
    rnum = pfPow10(x);
  } else {
    rden = pfPow10(-x);
  }
  const l = lnum * rden;
  const r = rnum * lden;
  return l < r ? -1 : l > r ? 1 : 0;
}

function pfPow10(n: number): bigint {
  let r = 1n;
  const fives = 5n ** BigInt(n);
  // 10^n = 2^n × 5^n; the shift is cheap, the power is the work.
  return fives << BigInt(n);
}

function pfTwoDigit(n: number): string {
  return (n < 10 ? "0" : "") + n;
}

// The (Q, X) rendering of a positive value with exactly `digits`
// significant figures: value ≈ Q × 10^(X − digits + 1), Q carrying
// `digits` digits, correctly rounded (half to even). X adjusts up when
// the rounding bumps the leading digit (9.99… → 1.0…).
function pfSignificant(
  mant: bigint,
  exp: number,
  digits: number
): { q: bigint; x: number } {
  let x = Math.floor(Math.log10(Number(mant) * Math.pow(2, exp)));
  while (pfCmpPow10(mant, exp, x) < 0) x--;
  while (pfCmpPow10(mant, exp, x + 1) >= 0) x++;
  const shift = digits - 1 - x;
  let num = mant;
  let den = 1n;
  if (exp >= 0) num <<= BigInt(exp);
  else den <<= BigInt(-exp);
  if (shift >= 0) num *= pfPow10(shift);
  else den *= pfPow10(-shift);
  let q = pfRound(num / den, num % den, den);
  if (q >= pfPow10(digits)) {
    q = pfPow10(digits - 1);
    x += 1;
  }
  return { q, x };
}

// Fixed notation from a (Q, X) significant rendering.
function pfFixedFromSig(q: bigint, digits: number, x: number): string {
  const d = String(q).padStart(digits, "0");
  const point = x + 1; // digits before the decimal point
  if (point <= 0) return "0." + "0".repeat(-point) + d;
  if (point >= digits) return d + "0".repeat(point - digits);
  return d.slice(0, point) + "." + d.slice(point);
}

// Scientific notation: d.ddd…e±XX, `digits` − 1 fraction digits.
function pfSciFromSig(
  q: bigint,
  digits: number,
  x: number,
  upper: boolean,
  hash: boolean
): string {
  const d = String(q).padStart(digits, "0");
  let frac = digits > 1 ? d.slice(1) : "";
  let point = "";
  if (frac !== "") point = ".";
  else if (hash) point = ".";
  return (
    d[0] +
    point +
    frac +
    (upper ? "E" : "e") +
    (x < 0 ? "-" : "+") +
    pfTwoDigit(Math.abs(x))
  );
}

// Fixed notation for the value |x| with `prec` digits after the point,
// correctly rounded; the integer part never loses a digit.
function pfFixedPrec(mant: bigint, exp: number, prec: number): string {
  if (mant === 0n) return prec > 0 ? "0." + "0".repeat(prec) : "0";
  if (exp >= 0) {
    const int = String(mant << BigInt(exp));
    return prec > 0 ? int + "." + "0".repeat(prec) : int;
  }
  let num = mant * pfPow10(prec);
  const den = 1n << BigInt(-exp);
  const q = pfRound(num / den, num % den, den);
  const s = String(q).padStart(prec + 1, "0");
  return prec > 0
    ? s.slice(0, s.length - prec) + "." + s.slice(s.length - prec)
    : s.slice(0, s.length - prec);
}

// The padded rendering of one float conversion (f/F/e/E/g/G).
function pfFloat(
  x: number,
  s: PFSpec,
  minus: boolean,
  zero: boolean,
  width: number,
  prec: number | null
): string {
  const upper = s.conv === "F" || s.conv === "E" || s.conv === "G";
  const neg = pfDecompose(x).neg;
  let sign = neg ? "-" : s.plus ? "+" : s.space ? " " : "";
  let body: string;
  if (!Number.isFinite(x)) {
    body = Number.isNaN(x) ? "nan" : "inf";
    if (upper) body = body.toUpperCase();
    // The 0 flag has no effect on inf and nan.
    const total = sign + body;
    if (width > total.length) {
      if (minus) return total + " ".repeat(width - total.length);
      return " ".repeat(width - total.length) + total;
    }
    return total;
  }
  const { mant, exp } = pfDecompose(x);
  if (s.conv === "f" || s.conv === "F") {
    const p = prec === null ? 6 : prec;
    body = pfFixedPrec(mant, exp, p);
    // '#' keeps the decimal point even with an explicit precision of
    // zero.
    if (s.hash && p === 0 && !body.includes(".")) body += ".";
  } else if (s.conv === "e" || s.conv === "E") {
    const p = prec === null ? 6 : prec;
    const sig = pfSignificant(mant, exp, p + 1);
    body = pfSciFromSig(sig.q, p + 1, sig.x, upper, s.hash);
  } else {
    let p = prec === null ? 6 : prec;
    if (p === 0) p = 1; // C: a %g precision of zero is taken as one.
    if (mant === 0n) {
      // %g of zero: style f, all fraction digits stripped unless #.
      body = s.hash ? "0." + "0".repeat(p - 1) : "0";
    } else {
      const sig = pfSignificant(mant, exp, p);
      if (sig.x >= -4 && sig.x < p) {
        body = pfFixedFromSig(sig.q, p, sig.x);
        if (!s.hash) {
          const dot = body.indexOf(".");
          if (dot >= 0) {
            body = body.replace(/0+$/, "");
            if (body.endsWith(".")) body = body.slice(0, -1);
          }
        }
      } else {
        body = pfSciFromSig(sig.q, p, sig.x, upper, s.hash);
        if (!s.hash) {
          const eAt = body.indexOf(upper ? "E" : "e");
          let mantissa = body.slice(0, eAt);
          const expPart = body.slice(eAt);
          if (mantissa.includes(".")) {
            mantissa = mantissa.replace(/0+$/, "");
            if (mantissa.endsWith(".")) mantissa = mantissa.slice(0, -1);
          }
          body = mantissa + expPart;
        }
      }
    }
  }
  const total = sign + body;
  if (width > total.length) {
    if (minus) return total + " ".repeat(width - total.length);
    if (zero) return sign + "0".repeat(width - total.length) + body;
    return " ".repeat(width - total.length) + total;
  }
  return total;
}

function printf(fmt: any, data: any): any {
  if (typeof fmt !== "string")
    throw new Error("`printf` expects (format String, data Tuple)");
  if (!(data instanceof ETuple))
    throw new Error(
      "`printf` expects (format String, data Tuple), got " + tag(data) + " as data"
    );
  const parts = pfParse(fmt);
  const items = data.items;
  if (pfSlots(parts) !== items.length)
    throw new Error(
      "printf: the format consumes " +
        pfSlots(parts) +
        " argument(s), the tuple has " +
        items.length +
        " element(s)"
    );
  let idx = 0;
  const pull = (): any => items[idx++];
  const pullI64 = (conv: string): any => {
    const v = pull();
    if (typeof v === "bigint") return v;
    if (typeof v === "number" && Number.isInteger(v)) return BigInt(v);
    throw new Error(
      "printf: `%" +
        conv +
        "` expects " +
        (conv === "c"
          ? "a Char, Byte, or Int64"
          : conv === "s"
          ? "a String"
          : "fFeEgG".includes(conv)
          ? "a Float64"
          : "an Int64") +
        ", got " +
        tag(v)
    );
  };
  let out = "";
  for (const p of parts) {
    if (typeof p === "string") {
      out += p;
      continue;
    }
    const s = p as PFSpec;
    let minus = s.minus;
    let width: number;
    if (s.width === "*") {
      width = pfStarWidth(pull());
      // C: a negative width via `*` means left-align with the absolute
      // value.
      if (width < 0) {
        minus = true;
        width = -width;
      }
    } else width = s.width === null ? 0 : (s.width as number);
    let prec: number | null =
      s.prec === "*" ? pfStarPrec(pull()) : (s.prec as number | null);
    if (s.conv === "%") {
      out += "%";
      continue;
    }
    const v = pull();
    if ("diuoxX".includes(s.conv)) {
      if (typeof v !== "bigint" && !(typeof v === "number" && Number.isInteger(v)))
        throw new Error(
          "printf: `%" + s.conv + "` expects an Int64, got " + tag(v)
        );
      const n: bigint = typeof v === "bigint" ? v : BigInt(v);
      let body: string;
      if (s.conv === "d" || s.conv === "i") {
        body = BigInt.asIntN(64, n).toString();
      } else if (s.conv === "u") {
        body = BigInt.asUintN(64, n).toString();
      } else if (s.conv === "o") {
        body = BigInt.asUintN(64, n).toString(8);
      } else if (s.conv === "x") {
        body = BigInt.asUintN(64, n).toString(16);
      } else {
        body = BigInt.asUintN(64, n).toString(16).toUpperCase();
      }
      // '#' prefixes 0, 0x, 0X on o/x/X when the value is nonzero.
      if (s.hash && n !== 0n) {
        if (s.conv === "o") body = "0" + body;
        else if (s.conv === "x") body = "0x" + body;
        else if (s.conv === "X") body = "0X" + body;
      }
      let sign = "";
      if (s.conv === "d" || s.conv === "i") {
        const neg = body.startsWith("-");
        if (neg) {
          sign = "-";
          body = body.slice(1);
        } else if (s.plus) sign = "+";
        else if (s.space) sign = " ";
      }
      out += pfPad(sign, body, minus, s.zero, width);
    } else if (s.conv === "c") {
      let ch: string;
      // A Byte or Int64 makes one raw byte of it (`n land 255` on the
      // byte targets), so a value at or past 0x80 rides the escape
      // lane — not its UTF-8 encoding.
      const byteOf = (n: number): string =>
        n < 0x80
          ? String.fromCharCode(n)
          : String.fromCharCode(0xdc00 | n);
      if (v instanceof EChar) ch = String.fromCodePoint(v.c);
      else if (typeof v === "number" && Number.isInteger(v))
        ch = byteOf(v & 0xff);
      else if (typeof v === "bigint") ch = byteOf(Number(v & 0xffn));
      else
        throw new Error(
          "printf: `%c` expects a Char, Byte, or Int64, got " + tag(v)
        );
      const chlen = utf8Length(ch);
      if (width > chlen) {
        if (minus) out += ch + " ".repeat(width - chlen);
        else out += " ".repeat(width - chlen) + ch;
      } else out += ch;
    } else if (s.conv === "s") {
      if (typeof v !== "string")
        throw new Error("printf: `%s` expects a String, got " + tag(v));
      let bytes = utf8Encode(v);
      if (prec !== null && prec < bytes.length) bytes = bytes.slice(0, prec);
      const missing = width - bytes.length;
      if (missing > 0 && !minus) out += " ".repeat(missing);
      out += utf8Decode(bytes);
      if (missing > 0 && minus) out += " ".repeat(missing);
    } else {
      if (!(v instanceof EFloat))
        throw new Error(
          "printf: `%" + s.conv + "` expects a Float64, got " + tag(v)
        );
      out += pfFloat(v.v, s, minus, s.zero, width, prec);
    }
  }
  _host.write(out);
  return E_VOID;
}

function pfStarWidth(v: any): number {
  if (typeof v === "bigint") return Number(v);
  if (typeof v === "number" && Number.isInteger(v)) return v;
  throw new Error("printf: `%*` expects an Int64, got " + tag(v));
}

function pfStarPrec(v: any): number | null {
  const n = pfStarWidth(v);
  // C17: a negative precision through `*` is treated as omitted.
  return n < 0 ? null : n;
}

// Numeric padding with sign and zero-fill (integers and floats).
function pfPad(
  sign: string,
  body: string,
  minus: boolean,
  zero: boolean,
  width: number
): string {
  const total = sign + body;
  if (width <= total.length) return total;
  const fill = width - total.length;
  if (minus) return total + " ".repeat(fill);
  if (zero) return sign + "0".repeat(fill) + body;
  return " ".repeat(fill) + total;
}


function tag(v: any): string {
  if (typeof v === "number") return Number.isInteger(v) ? "Byte" : "Float64";
  if (typeof v === "bigint") return "Int64";
  if (typeof v === "string") return "String";
  if (typeof v === "boolean") return "Bool";
  if (isVoid(v)) return "Void";
  if (isFloat(v)) return "Float64";
  if (isChar(v)) return "Char";
  if (v instanceof ETuple) return "Tuple";
  if (v instanceof EArray) return "Array";
  if (v instanceof EMap) return "Map";
  if (v instanceof EEnum) return "Enum";
  if (v instanceof EBox) return "Box";
  if (v instanceof EAtomic) return "Atomic";
  if (v instanceof EBytes) return "Bytes";
  if (v instanceof EList) return "List";
  if (v instanceof EBuilder) return "ArrayBuilder";
  return "an instance";
}

// Predicate-method and interface names arrive sanitized (? → _q) at
// the definition site; dispatch tries the plain name first, then the
// sanitized one.
function sanitize(name: string): string {
  return name.split("?").join("_q");
}

function unfloat(x: any): number {
  return isFloat(x) ? x.v : (x as number);
}

function bothInt(a: any, b: any): boolean {
  if (isI64(a) && isI64(b)) return true;
  return isInt(a) && isInt(b);
}

// The gradual operator keeps the static rule: two values of one
// fixed-width kind, never a coercion across kinds — `to_float64()`
// names the conversion, and the runtime is not a place to skip it.
function bothFloat(a: any, b: any): boolean {
  return isFloat(a) && isFloat(b);
}

function numMix(op: string, expects: string, a: any, b: any): never {
  throw new EEmoException(
    `operator \`${op}\` expects ${expects}, got ${tag(a)} and ${tag(b)}`,
  );
}

function wrap64(x: bigint): bigint {
  return BigInt.asIntN(64, x);
}

// The selective receive's no-match sentinel. It must never be a value a
// branch body could produce: a `false` sentinel once swallowed a branch
// whose def returned the Bool false, requeueing the message and parking
// the process forever. A unique symbol is out of the value model's
// reach.
const E_NO_MATCH = Symbol("emo: no branch matched");

const E: any = {
  checkParam,
  noMatch: E_NO_MATCH,
  VOID: E_VOID,
  float: (v: number) => new EFloat(v),
  char: (c: number) => new EChar(c),
  tuple: (...items: any[]) => new ETuple(items),
  array: (items: any[]) => new EArray(items),
  box: (v: any) => new EBox(v),
  atomic: (v: any) => new EAtomic(v),
  fence: (): any => E_VOID,
  bytesNew: (n: any) => {
    const len = num(n);
    if (!Number.isInteger(len) || len < 0)
      throw new Error("`Bytes.new` needs a non-negative Int64 length");
    return new EBytes(len);
  },
  listNew: (arr: any) => {
    if (!(arr instanceof EArray))
      throw new Error("`List.new` expects an Array, got " + tag(arr));
    const l = new EList();
    for (const item of arr.items) listPushBack(l, item);
    return l;
  },
  builderNew: () => new EBuilder(),
  enum_: (type: string, member: string) => new EEnum(type, member),

  eq: deepEq,
  ne: (a: any, b: any) => !deepEq(a, b),
  truthy: (b: any) => b === true,
  // Rendering stays synchronous: every rendered value answers a plain
  // string, and the emitter's conditional await (against E._r) is a
  // no-op unless an answer is a promise.
  _r: null as any,
  println: printlnP,
  printf,
  builtin(name: string, _args: any[]): never {
    throw new Error(
      "builtin `" + name + "` is not available on the typescript target",
    );
  },
  interpolate: (items: any[]) => joinP(items.map(toStrP), "", "", ""),
  toStr,

  // The Map's constructor: (key, value) tuple pairs, in insertion
  // order; a later pair overwrites an earlier one.
  mapNew(pairs: any[]): EMap {
    const m = new EMap();
    for (const p of pairs) {
      if (!(p instanceof ETuple) || p.items.length !== 2)
        throw new Error("`Map.new` takes (key, value) pairs of two elements");
      m.entries.set(emoMapKey(p.items[0]), [p.items[0], p.items[1]]);
    }
    return m;
  },

  // The float answers: every float operation hands back a finite
  // binary64 or the program refuses — an infinity or a NaN is not a
  // value in Emo (the BEAM cannot hold one), so IEEE hardware never
  // gets the last word. A zero divisor refuses with the evaluator's
  // own sentence; arithmetic that leaves the range refuses with the
  // overflow sentence. -0.0 compares equal to 0.0, the evaluator's own
  // test. The remainder never leaves the range, so it checks the
  // divisor alone.
  floatAnswer(r: number): number {
    if (!Number.isFinite(r)) throw new EEmoException("float overflow");
    return r;
  },
  add(a: any, b: any) {
    if (typeof a === "string" && typeof b === "string") return a + b;
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) + (b as bigint));
    if (bothInt(a, b)) return E.byteAdd(a as number, b as number);
    if (bothFloat(a, b)) return new EFloat(E.floatAnswer(unfloat(a) + unfloat(b)));
    return numMix("+", "two numbers or two strings", a, b);
  },
  sub(a: any, b: any) {
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) - (b as bigint));
    if (bothInt(a, b)) return E.byteSub(a as number, b as number);
    if (bothFloat(a, b)) return new EFloat(E.floatAnswer(unfloat(a) - unfloat(b)));
    return numMix("-", "two numbers", a, b);
  },
  mul(a: any, b: any) {
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) * (b as bigint));
    if (bothInt(a, b)) return E.byteMul(a as number, b as number);
    if (bothFloat(a, b)) return new EFloat(E.floatAnswer(unfloat(a) * unfloat(b)));
    return numMix("*", "two numbers", a, b);
  },
  div(a: any, b: any) {
    if (isI64(a) && isI64(b)) return E.i64Div(a as bigint, b as bigint);
    if (bothInt(a, b)) return E.byteDiv(a as number, b as number);
    if (bothFloat(a, b)) {
      const y = unfloat(b);
      if (y === 0) throw new EEmoException("division by zero");
      return new EFloat(E.floatAnswer(unfloat(a) / y));
    }
    return numMix("/", "two numbers", a, b);
  },
  mod(a: any, b: any) {
    if (isI64(a) && isI64(b)) return E.i64Mod(a as bigint, b as bigint);
    if (bothInt(a, b)) return E.byteMod(a as number, b as number);
    if (bothFloat(a, b)) {
      if (unfloat(b) === 0) throw new EEmoException("division by zero");
      return new EFloat(unfloat(a) % unfloat(b));
    }
    return numMix("%", "two numbers", a, b);
  },
  // `~` is the one bitwise operator with one operand to name.
  requireInt(v: any, op: string): number {
    if (!isInt(v)) throw new EEmoException(`operator \`${op}\` expects an Int64, got ${tag(v)}`);
    return v as number;
  },
  // Bitwise work is integer work: two Int64s or two Bytes, never a
  // coercion across kinds — a mixed pair refuses with the interpreter's
  // own sentence, where a JS TypeError about BigInt stood. JS bitwise
  // ops run on int32, so the Byte pair stays exact only because a byte
  // is below 256; the width family (Int64/Byte) carries the contract.
  bitAnd(a: any, b: any) {
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) & (b as bigint));
    if (bothInt(a, b)) return (a as number) & (b as number);
    return numMix("&", "two Int64s or two Bytes", a, b);
  },
  bitOr(a: any, b: any) {
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) | (b as bigint));
    if (bothInt(a, b)) return (a as number) | (b as number);
    return numMix("|", "two Int64s or two Bytes", a, b);
  },
  bitXor(a: any, b: any) {
    if (isI64(a) && isI64(b)) return wrap64((a as bigint) ^ (b as bigint));
    if (bothInt(a, b)) return (a as number) ^ (b as number);
    return numMix("^", "two Int64s or two Bytes", a, b);
  },
  shl(a: any, b: any) {
    if (isI64(a) && isI64(b)) return E.i64Shl(a as bigint, b as bigint);
    if (bothInt(a, b)) return E.byteShl(a as number, b as number);
    return numMix("<<", "two Int64s or two Bytes", a, b);
  },
  shr(a: any, b: any) {
    if (isI64(a) && isI64(b)) return E.i64Shr(a as bigint, b as bigint);
    if (bothInt(a, b)) return E.byteShr(a as number, b as number);
    return numMix(">>", "two Int64s or two Bytes", a, b);
  },
  bitNot(a: any) {
    if (isI64(a)) return wrap64(~(a as bigint));
    if (isInt(a)) return E.byteBitNot(a as number);
    return ~this.requireInt(a, "~");
  },
  // The evaluator's rule: `!` takes a Bool, and `&&`/`||` check each
  // side the run actually evaluates — the refusal names the operator
  // and the kind it met.
  boolOf(v: any, op: string): boolean {
    if (v === true || v === false) return v as boolean;
    throw new EEmoException(
      `operator \`${op}\` expects two Bools, got ${tag(v)}`,
    );
  },
  not(v: any): boolean {
    if (v === true) return false;
    if (v === false) return true;
    throw new EEmoException(`operator \`!\` expects a Bool, got ${tag(v)}`);
  },
  // The evaluator's rule: an Int64 or a Float64 negates, and a Byte
  // does not — the refusal names the kind.
  neg(a: any) {
    if (isI64(a)) return E.i64Neg(a as bigint);
    if (isFloat(a)) return new EFloat(-a.v);
    throw new EEmoException(`operator \`-\` expects a number, got ${tag(a)}`);
  },
  lt(a: any, b: any) {
    if (typeof a === "string" && typeof b === "string") return emoStrLt(a, b);
    if (bothInt(a, b) || bothFloat(a, b)) return unfloat(a) < unfloat(b);
    return numMix("<", "two numbers", a, b);
  },
  le(a: any, b: any) {
    if (typeof a === "string" && typeof b === "string")
      return !emoStrLt(b, a);
    if (bothInt(a, b) || bothFloat(a, b)) return unfloat(a) <= unfloat(b);
    return numMix("<=", "two numbers", a, b);
  },
  gt(a: any, b: any) {
    if (typeof a === "string" && typeof b === "string") return emoStrLt(b, a);
    if (bothInt(a, b) || bothFloat(a, b)) return unfloat(a) > unfloat(b);
    return numMix(">", "two numbers", a, b);
  },
  ge(a: any, b: any) {
    if (typeof a === "string" && typeof b === "string")
      return !emoStrLt(a, b);
    if (bothInt(a, b) || bothFloat(a, b)) return unfloat(a) >= unfloat(b);
    return numMix(">=", "two numbers", a, b);
  },

  // The fixed-width family. Int64 values are BigInts — arithmetic wraps
  // in two's complement at 64 bits; Byte values are numbers that wrap
  // modulo 256. Comparisons reuse lt/le/gt/ge: JS reads BigInts and
  // numbers natively, so only the producing operators need a path.
  i64Add: (a: bigint, b: bigint) => BigInt.asIntN(64, a + b),
  i64Sub: (a: bigint, b: bigint) => BigInt.asIntN(64, a - b),
  i64Mul: (a: bigint, b: bigint) => BigInt.asIntN(64, a * b),
  i64Div: (a: bigint, b: bigint) => {
    if (b === 0n) throw new EEmoException("division by zero");
    return BigInt.asIntN(64, a / b);
  },
  i64Mod: (a: bigint, b: bigint) => {
    if (b === 0n) throw new EEmoException("division by zero");
    return BigInt.asIntN(64, a % b);
  },
  i64BitAnd: (a: bigint, b: bigint) => BigInt.asIntN(64, a & b),
  i64BitOr: (a: bigint, b: bigint) => BigInt.asIntN(64, a | b),
  i64BitXor: (a: bigint, b: bigint) => BigInt.asIntN(64, a ^ b),
  i64Shl: (a: bigint, b: bigint) => {
    if (b < 0n) throw new EEmoException("shift count must be non-negative");
    return b >= 64n ? 0n : BigInt.asIntN(64, a << b);
  },
  i64Shr: (a: bigint, b: bigint) => {
    if (b < 0n) throw new EEmoException("shift count must be non-negative");
    return b >= 64n ? (a < 0n ? -1n : 0n) : a >> b;
  },
  i64BitNot: (a: bigint) => BigInt.asIntN(64, ~a),
  i64Neg: (a: bigint) => BigInt.asIntN(64, -a),

  byteAdd: (a: number, b: number) => (a + b) & 0xff,
  byteSub: (a: number, b: number) => (a - b) & 0xff,
  byteMul: (a: number, b: number) => (a * b) & 0xff,
  byteDiv: (a: number, b: number) => {
    if (b === 0) throw new EEmoException("division by zero");
    return (a / b) | 0;
  },
  byteMod: (a: number, b: number) => {
    if (b === 0) throw new EEmoException("division by zero");
    return a % b;
  },
  byteBitAnd: (a: number, b: number) => a & b,
  byteBitOr: (a: number, b: number) => a | b,
  byteBitXor: (a: number, b: number) => a ^ b,
  byteShl: (a: number, b: number) => (b >= 8 ? 0 : (a << b) & 0xff),
  byteShr: (a: number, b: number) => (b >= 8 ? 0 : a >> b),
  byteBitNot: (a: number) => ~a & 0xff,

  index(coll: any, i: any): any {
    const items: any[] =
      coll instanceof EArray ? coll.items : (coll as ETuple).items;
    // The index is an Int64 (BigInt); the collection is JS-native.
    const n = typeof i === "bigint" ? Number(i) : (i as number);
    if (n < 0 || n >= items.length)
      throw new Error("index " + i + " is out of bounds");
    return items[n];
  },

  // `arr[i] = v` mutates the EArray in place; a bare JS write would
  // extend the array past its length instead of refusing, so the
  // bounds rule is spelled here — the interpreter's E3004 text.
  setIndex(coll: any, i: any, v: any): void {
    if (!(coll instanceof EArray))
      throw new Error("`a[i] = v` assigns into an Array");
    const n = typeof i === "bigint" ? Number(i) : (i as number);
    if (n < 0 || n >= coll.items.length)
      throw new Error(
        "index " + i + " is out of bounds for a length-" +
          coll.items.length + " Array"
      );
    coll.items[n] = v;
  },

  callValue(f: any, args: any[]): any {
    return f(...args);
  },

  // Method dispatch: instances by property, builtins by shape — one
  // table, like the native runtime's method_call.
  async method(recv: any, name: string, args: any[]): Promise<any> {
    if (recv && typeof recv === "object") {
      const direct = recv[name] ?? recv[sanitize(name)];
      if (typeof direct === "function") return direct.apply(recv, args);
      // A field can shadow a prototype method (same name): when the
      // own property is not a function, try the prototype's.
      const proto = Object.getPrototypeOf(recv) as any;
      const protoM = proto ? proto[name] ?? proto[sanitize(name)] : undefined;
      if (typeof protoM === "function") return protoM.apply(recv, args);
      if (name === "read" && recv instanceof EBox) return recv.v;
      if (name === "replace" && recv instanceof EBox) {
        recv.v = args[0];
        return args[0];
      }
      if (name === "load" && recv instanceof EAtomic) return recv.v;
      if (name === "to_string" && recv instanceof EAtomic) return "<atomic>";
      if (name === "to_string" && recv instanceof EPid)
        return "<pid " + recv.id + ">";
      if (name === "to_string" && recv instanceof EBox) return "<box>";
      if (name === "store" && recv instanceof EAtomic) {
        recv.v = args[0];
        return E_VOID;
      }
      if (name === "exchange" && recv instanceof EAtomic) {
        const old = recv.v;
        recv.v = args[0];
        return old;
      }
      if (name === "compare_exchange" && recv instanceof EAtomic) {
        // A mismatch is a value, not an error: the pair (Bool, previous).
        const old = recv.v;
        const swapped = deepEq(old, args[0]);
        if (swapped) recv.v = args[1];
        return new ETuple([swapped, old]);
      }
      if (
        (name === "fetch_add" || name === "fetch_sub" ||
          name === "fetch_and" || name === "fetch_or" ||
          name === "fetch_xor") &&
        recv instanceof EAtomic
      ) {
        // The single cooperative context makes the read-compute-write
        // exact; the checker refuses the rest by name, and the arm
        // refuses what a gradual call could still reach.
        const old = recv.v;
        if (typeof old === "bigint" && typeof args[0] === "bigint") {
          // the Int64 rule: fetch_add and fetch_sub wrap at 64 bits
          recv.v = BigInt.asIntN(
            64,
            name === "fetch_add" ? old + (args[0] as bigint)
              : name === "fetch_sub" ? old - (args[0] as bigint)
              : name === "fetch_and" ? old & (args[0] as bigint)
              : name === "fetch_or" ? old | (args[0] as bigint)
              : old ^ (args[0] as bigint),
          );
        } else if (typeof old === "boolean" && typeof args[0] === "boolean") {
          if (name === "fetch_add" || name === "fetch_sub")
            throw new Error("`" + name + "` expects an Int64");
          recv.v = name === "fetch_and" ? old && (args[0] as boolean)
            : name === "fetch_or" ? old || (args[0] as boolean)
            : old !== (args[0] as boolean);
        } else {
          throw new Error(
            "`" + name + "` expects an Int64 or Bool cell, got " + tag(recv.v),
          );
        }
        return old;
      }
      if (recv instanceof EBytes) {
        const d = recv.data;
        const idx = (mname2: string) => {
          const i = num(args[0]);
          if (!Number.isInteger(i))
            throw new Error("`" + mname2 + "` expects an Int64 index");
          if (i < 0 || i >= d.length)
            throw new Error(
              "index " + i + " is out of bounds for a length-" + d.length + " Bytes"
            );
          return i;
        };
        if (name === "length") return BigInt(d.length);
        if (name === "get") return BigInt(d[idx(name)]);
        if (name === "set") {
          const i = idx(name);
          const v = num(args[1]);
          if (!Number.isInteger(v) || v < 0 || v > 255)
            throw new Error("`set` expects a byte value in 0-255");
          d[i] = v;
          return BigInt(v);
        }
        if (name === "get_u16_le" || name === "get_u32_le") {
          const w = name === "get_u16_le" ? 2 : 4;
          const i = idx(name);
          let acc = 0;
          for (let k = w - 1; k >= 0; k--) acc = (acc << 8) | d[i + k];
          // the shifts run in int32, so a four-byte value with its high
          // bit set lands negative — `>>> 0` reads it back unsigned
          // (chacha20's words flushed this).
          return BigInt(acc >>> 0);
        }
        if (name === "set_u16_le" || name === "set_u32_le") {
          const w = name === "set_u16_le" ? 2 : 4;
          const i = idx(name);
          let v = num(args[1]);
          if (!Number.isInteger(v))
            throw new Error("`" + name + "` expects an Int64 value");
          v = v >>> 0;
          for (let k = 0; k < w; k++) d[i + k] = (v >>> (8 * k)) & 0xff;
          return BigInt(w === 2 ? v & 0xffff : v >>> 0);
        }
        if (name === "get_u64_le" || name === "set_u64_le") {
          const i = num(args[0]);
          if (typeof i !== "number" || i < 0 || i + 8 > d.length)
            throw new Error(
              "index " + args[0] + " is out of bounds for a " + name + " " +
                (name === "get_u64_le" ? "read" : "write")
            );
          if (name === "get_u64_le") {
            let acc = 0n;
            for (let k = 7; k >= 0; k--)
              acc = (acc << 8n) | BigInt(d[i + k]);
            return BigInt.asIntN(64, acc);
          }
          const v = args[1];
          if (typeof v !== "bigint")
            throw new Error("`set_u64_le` expects an Int64 value");
          const w = BigInt.asUintN(64, v);
          for (let k = 0; k < 8; k++)
            d[i + k] = Number((w >> BigInt(8 * k)) & 0xffn);
          return BigInt.asIntN(64, v);
        }
        if (name === "to_string") {
          return utf8Decode(d);
        }
        if (name === "to_hex") {
          const digits = "0123456789abcdef";
          let out = "";
          for (let i = 0; i < d.length; i++)
            out += digits[d[i] >> 4] + digits[d[i] & 15];
          return out;
        }
      }
      if (isChar(recv)) {
        if (name === "to_int64") return BigInt(recv.c);
        if (name === "to_string") return String.fromCodePoint(recv.c);
      }
      if (isFloat(recv) && name === "to_bits") {
        const buf = new ArrayBuffer(8);
        const dv = new DataView(buf);
        dv.setFloat64(0, recv.v, true);
        return dv.getBigInt64(0, true);
      }
      if (isFloat(recv)) {
        // The Float64 method surface: the libm root/rounding functions,
        // the truncating Int64 conversion, and to_string.
        if (name === "sqrt")
          return new EFloat(E.floatAnswer(Math.sqrt(recv.v)));
        if (name === "floor") return new EFloat(Math.floor(recv.v));
        if (name === "ceil") return new EFloat(Math.ceil(recv.v));
        if (name === "trunc") return new EFloat(Math.trunc(recv.v));
        if (name === "to_int64") return BigInt(Math.trunc(recv.v));
        if (name === "to_string") return floatStr(recv.v);
      }
      if (recv instanceof EList) {
        if (name === "push_front") return listPushFront(recv, args[0]);
        if (name === "push_back") return listPushBack(recv, args[0]);
        if (name === "pop_front") return listPopFront(recv);
        if (name === "pop_back") return listPopBack(recv);
        if (name === "to_array") return new EArray(listToArray(recv));
        if (name === "length") return BigInt(recv.size);
        if (name === "to_string") return toStrP(recv);
      }
      if (recv instanceof EBuilder) {
        if (name === "push") {
          recv.items.push(args[0]);
          return recv;
        }
        if (name === "get") {
          const i = Number(args[0]);
          if (!Number.isInteger(i) || i < 0 || i >= recv.items.length)
            throw new Error(
              "index " +
                args[0] +
                " is out of bounds for a length-" +
                recv.items.length +
                " ArrayBuilder",
            );
          return recv.items[i];
        }
        if (name === "to_array") return new EArray(recv.items.slice());
        if (name === "length") return BigInt(recv.items.length);
        if (name === "to_string") return toStrP(recv);
      }
      if (name === "length" && recv instanceof ETuple)
        return BigInt(recv.items.length);
      if (name === "length" && recv instanceof EArray)
        return BigInt(recv.items.length);
      if (name === "append" && recv instanceof EArray)
        return new EArray(recv.items.concat([args[0]]));
      if (name === "sort" && recv instanceof EArray)
        return new EArray(emoArraySort(recv.items));
      // An Array and a Tuple render through the shared rule `println` reads.
      if (
        name === "to_string" &&
        (recv instanceof EArray || recv instanceof ETuple)
      )
        return toStrP(recv);
      if (recv instanceof EMap) {
        if (name === "get") {
          const hit = recv.entries.get(emoMapKey(args[0]));
          if (!hit)
            throw new Error("no key " + toStrDbg(args[0]) + " in this Map");
          return hit[1];
        }
        if (name === "set") {
          recv.entries.set(emoMapKey(args[0]), [args[0], args[1]]);
          return recv;
        }
        if (name === "has") {
          if (!isMapKey(args[0])) return false;
          return recv.entries.has(emoMapKey(args[0]));
        }
        if (name === "remove") {
          if (isMapKey(args[0])) recv.entries.delete(emoMapKey(args[0]));
          return recv;
        }
        if (name === "length") return BigInt(recv.entries.size);
        if (name === "keys")
          return new EArray(
            [...recv.entries.values()].map((kv: [any, any]) => kv[0])
          );
        if (name === "values")
          return new EArray(
            [...recv.entries.values()].map((kv: [any, any]) => kv[1])
          );
        if (name === "to_string") return toStrP(recv);
      }
      // The host's own receivers — connections, listeners and datagram
      // sockets on Node.
      const hostResult = _host.method(recv, name, args);
      if (hostResult !== _hostMethodMiss) return hostResult;
      if (name === "is") return isType(recv, args[0] as string);
    }
    if (typeof recv === "number") {
      if (name === "to_string") return String(recv);
      // A Byte receiver is a plain number; to_int64 widens to Int64.
      if (name === "to_int64") return BigInt(recv);
      if (name === "is") return isType(recv, args[0] as string);
    }
    if (typeof recv === "bigint") {
      if (name === "to_string") return recv.toString();
      if (name === "to_byte") return Number(BigInt.asUintN(8, recv));
      if (name === "to_float64") return new EFloat(Number(recv));
      if (name === "is") return isType(recv, args[0] as string);
    }
    if (typeof recv === "boolean") {
      if (name === "to_string") return recv ? "true" : "false";
      if (name === "is") return isType(recv, args[0] as string);
    }
    if (typeof recv === "string") {
      if (name === "length") return BigInt(utf8Length(recv));
      if (name === "chars") {
        // One Char per scalar, in order (`Array.from` walks surrogate
        // pairs whole). A string carrying escaped bytes is malformed
        // UTF-8: refused the way the interpreter refuses it, naming the
        // byte — nothing is repaired into U+FFFD.
        let at = 0;
        for (let i = 0; i < recv.length; i++) {
          const c = recv.charCodeAt(i);
          if (c >= 0xd800 && c <= 0xdbff) {
            if (
              i + 1 < recv.length &&
              (recv.charCodeAt(i + 1) & 0xfc00) === 0xdc00
            ) {
              at += 4;
              i++;
              continue;
            }
            throw new Error("the String is not valid UTF-8 at byte " + at);
          }
          if (c >= 0xdc00 && c <= 0xdfff)
            throw new Error("the String is not valid UTF-8 at byte " + at);
          at += c < 0x80 ? 1 : c < 0x800 ? 2 : 3;
        }
        return new EArray(
          Array.from(recv, (ch) => new EChar(ch.codePointAt(0) as number))
        );
      }
      if (name === "to_string") return recv;
      if (name === "is") return isType(recv, args[0] as string);
      if (name === "substring")
        return utf8Substring(recv, num(args[0]), num(args[1]));
      if (name === "split") {
        const sep = args[0] as string;
        if (sep === "")
          throw new Error("`split` expects a non-empty String separator");
        return new EArray(recv.split(sep));
      }
      // Every occurrence swapped, left to right — the split rule
      // rejoined with the replacement.
      if (name === "replace") {
        const needle = args[0] as string;
        if (needle === "")
          throw new Error("the needle must not be empty");
        return recv.split(needle).join(args[1] as string);
      }
      if (name === "trim") return asciiTrim(recv);
      if (name === "lower") return asciiLower(recv);
      if (name === "upper") return asciiUpper(recv);
      if (name === "index_of")
        return BigInt(utf8IndexOf(recv, args[0] as string));
      if (name === "starts_with") return recv.startsWith(args[0] as string);
      if (name === "to_int64") {
        const body = recv.startsWith("-") ? recv.slice(1) : recv;
        if (body === "" || !/^[0-9]+$/.test(body))
          throw new Error("cannot parse `" + recv + "` as an Int64");
        const v = BigInt(recv);
        if (BigInt.asIntN(64, v) !== v)
          throw new Error("cannot parse `" + recv + "` as an Int64");
        return v;
      }
      if (name === "to_bytes") {
        const enc = utf8Encode(recv);
        const out = new EBytes(enc.length);
        out.data.set(enc);
        return out;
      }
      // Static constructors: a type name is a bare string in value
      // position, told apart from a String by the method asked for.
      if (name === "from_int64") {
        if (recv === "Int64") return args[0];
        if (recv === "Byte") {
          const n = args[0] as bigint;
          if (n < 0n || n > 255n)
            throw new EEmoException(
              "`Byte.from_int64` needs a value in 0-255, got " + n
            );
          return Number(n);
        }
      }
      if (name === "from_bits" && recv === "Float64") {
        const bits = args[0] as bigint;
        if (((bits >> 52n) & 0x7ffn) === 0x7ffn)
          throw new EEmoException("from_bits met a NaN payload");
        const buf = new ArrayBuffer(8);
        const dv = new DataView(buf);
        dv.setBigInt64(0, bits, true);
        return new EFloat(dv.getFloat64(0, true));
      }
    }
    // A Void value met none of the receiver blocks above; `is` answers
    // by kind and `to_string` renders it, like every other value.
    if (isVoid(recv) && name === "to_string") return "void";
    if (name === "is") return isType(recv, args[0] as string);
    throw new Error(
      "NoMethodError: `" + toStr(recv) + "` has no method `" + name + "`"
    );
  },

  caseError(v: any): never {
    throw new Error("no `case` branch matched this " + tag(v) + " value");
  },

  bindingError(msg: string, v: any): never {
    throw new Error(msg + ": the value is " + briefStr(v));
  },

  throwException(msg: any, data: any = E.mapNew([])): never {
    throw new EEmoException(msg, data);
  },

  renderError(e: any): string {
    if (e instanceof EEmoException) {
      let msg = "error[E3010]: uncaught exception: " + toStr(e.messageValue);
      if (e.dataValue instanceof EMap && e.dataValue.entries.size > 0)
        msg += " (data: " + toStr(e.dataValue) + ")";
      return msg;
    }
    return "error[E3010]: uncaught exception: " + (e && e.message);
  },

  runtimeImpl(name: string, args: any[]): any {
    return _host.runtimeImpl(name, args);
  },

  // Registered by the emitted program: interface name → method/arity
  // list, for `is` narrowing against interfaces.
  interfaces: {} as Record<string, [string, number][]>,

  // ---- Processes ----

  spawn(task: () => Promise<any>): EPid {
    const pid = new EPid(_nextPid++);
    _mailboxes.set(pid.id, []);
    const timer = setTimeout(() => {
      _spawnTimers.delete(timer);
      if (_shutdown) return;
      _host.runAs(pid.id, () => {
        (async () => task())().catch((e) => _taskEnd(e));
      });
    }, 0);
    _spawnTimers.add(timer);
    return pid;
  },

  self(): EPid {
    const pid = _host.currentPid();
    if (pid === null) throw new Error("self_pid() outside a process");
    return new EPid(pid);
  },

  send(to: any, msg: any): any {
    const id = to instanceof EPid ? to.id : to;
    const snapshot = deepCopy(msg);
    const waiter = _waiters.get(id);
    const q = _mailboxes.get(id) || [];
    if (waiter) {
      _waiters.delete(id);
      waiter(snapshot);
    } else {
      q.push(snapshot);
    }
    return snapshot;
  },

  // Selective receive: the dispatch runs each branch's body for the
  // first message it matches (returning E.noMatch when none does); non-
  // matching messages stay in the mailbox in order; no match means the
  // task waits for the next delivery. A branch that RETURNS A VALUE
  // from its enclosing def throws EReturn(value), which propagates past
  // this receive to the function's wrapper; a jump out of a branch
  // throws EBreak/EContinue the enclosing loop catches. The no-match
  // test compares against the unique sentinel, never a value.
  async receive(dispatch: (msg: any) => Promise<any>): Promise<any> {
    const pid = _host.currentPid();
    if (pid === null) throw new Error("receive() outside a process");
    for (;;) {
      const q = _mailboxes.get(pid)!;
      let i = 0;
      while (i < q.length) {
        const msg = q[i];
        q.splice(i, 1);
        const r = await dispatch(msg);
        if (r !== E_NO_MATCH) return r;
        q.splice(i, 0, msg);
        i++;
      }
      // Queue drained: the next delivery resolves us directly with the
      // message (send hands it to the waiter, not to the mailbox).
      const fresh = await new Promise<any>((res) => _waiters.set(pid, res));
      _endIfShutdown();
      const r = await dispatch(fresh);
      if (r !== E_NO_MATCH) return r;
      // No branch took it: keep it at the head so FIFO order holds.
      q.unshift(fresh);
    }
  },

  halt(): never {
    throw new EHalt();
  },

  // Runs the entry under the main process (pid 1, the metal kernel's
  // convention). Spawned tasks run on the event loop; the program ends
  // when the entry ends.
  runMain(entry: () => Promise<any>): Promise<void> {
    const pid = _nextPid++;
    _rootPid = pid;
    _mailboxes.set(pid, []);
    return _host
      .runAs(pid, async () => {
        try {
          await entry();
        } catch (e) {
          _taskError(e);
        }
      })
      .finally(endRoot);
  },

  // Called by the emitted root body as it finishes — see endRoot above.
  endRoot,

  guardValue,

  // The root body's final receive marks the program ended synchronously
  // as its branch returns, before the microtasks a branch's send queued
  // run; the wrapper's finally reaches endRoot only after the receive's
  // await hops (BUG-06).
  markRootEnd(): void {
    _markRootEnd();
  },
};

// The built-in names that name a runtime kind: `v.is(T)` answers them by
// the receiver's own kind, never by a declared shape. The list mirrors
// the compiler's builtin_value_kind_names less Ref — this runtime
// carries no Ref value.
const BUILTIN_KIND_NAMES = new Set([
  "Int64", "Byte", "Float64", "Bool", "Char", "String", "Bytes", "Pid",
  "TcpConn", "TcpListener", "UdpSocket", "Void", "Array", "Map", "Box",
  "Atomic", "List", "ArrayBuilder",
]);

// The kind the receiver is of — "" for a value of no builtin kind (a
// class instance, an enum member, a tuple).
function kindName(recv: any): string {
  if (typeof recv === "bigint") return "Int64";
  if (typeof recv === "number") return "Byte";
  if (typeof recv === "boolean") return "Bool";
  if (typeof recv === "string") return "String";
  if (isVoid(recv)) return "Void";
  if (recv instanceof EFloat) return "Float64";
  if (recv instanceof EChar) return "Char";
  if (recv instanceof EBytes) return "Bytes";
  if (recv instanceof EPid) return "Pid";
  if (recv instanceof EArray) return "Array";
  if (recv instanceof EMap) return "Map";
  if (recv instanceof EBox) return "Box";
  if (recv instanceof EAtomic) return "Atomic";
  if (recv instanceof EList) return "List";
  if (recv instanceof EBuilder) return "ArrayBuilder";
  return "";
}

// `is` narrowing: a builtin kind name by the receiver's own kind, an
// interface check when one is registered under the name, a class-name
// compare otherwise.
function isType(recv: any, typeName: string): boolean {
  if (BUILTIN_KIND_NAMES.has(typeName)) return kindName(recv) === typeName;
  if (isVoid(recv)) return false;
  const sigs = E.interfaces[typeName];
  if (sigs) {
    // The registry carries the written names, the class the sanitized
    // ones (`is_null?` lands as `is_null_q`) — the same both-forms
    // lookup E.method's own dispatch rides.
    return sigs.every(([m, arity]) => {
      const f = recv[m] ?? recv[sanitize(m)];
      return typeof f === "function" && f.length === arity;
    });
  }
  const cls = recv.constructor && recv.constructor.__emo;
  return cls === typeName;
}

function paramTypeName(v: any): string {
  const k = kindName(v);
  if (k) return k;
  if (v instanceof ETuple) return "Tuple";
  if (v !== null && v !== undefined) {
    if (_host.method(v, "is", ["TcpConn"]) === true) return "TcpConn";
    if (_host.method(v, "is", ["TcpListener"]) === true) return "TcpListener";
    if (_host.method(v, "is", ["UdpSocket"]) === true) return "UdpSocket";
  }
  return tag(v);
}

function paramKindIs(v: any, kind: string): boolean {
  if (kind === "TcpConn" || kind === "TcpListener" || kind === "UdpSocket") {
    return v !== null && v !== undefined && _host.method(v, "is", [kind]) === true;
  }
  return kindName(v) === kind;
}

// The bind-time half of a parameter's promise on a gradual value:
// [arity] >= 0 asks for a tuple of that length, [arity] === -1 asks for
// the builtin kind [kind]. Returns [v] unchanged on a pass.
function checkParam(
  v: any,
  pname: string,
  expected: string,
  kind: string,
  arity: number
): any {
  if (arity >= 0) {
    if (v instanceof ETuple && v.items.length === arity) return v;
    const got =
      v instanceof ETuple
        ? "a tuple of " + v.items.length + " elements"
        : paramTypeName(v);
    throw new Error("argument `" + pname + "` expects " + expected + ", got " + got);
  }
  if (paramKindIs(v, kind)) return v;
  throw new Error(
    "argument `" + pname + "` expects " + expected + ", got " + paramTypeName(v)
  );
}
