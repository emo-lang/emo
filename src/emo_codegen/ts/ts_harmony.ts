// The harmony host for the TypeScript runtime: the ArkUI page's half of
// the bundle. Line-buffered console output (hilog on the device), the
// one process context the page's root runs under, and the `hm_*`
// capability family — the frame present bridge and the touch queue the
// .ets page drives. The compiler concatenates this file after ts_core.ts
// and the program; the bundle keeps its TypeScript types, because the
// ArkTS runtime compiles plain .ts. The page imports the bundle's two
// exports and injects itself:
//
//   import { emoInstall, emoTouch } from "./emo_app";
//   emoInstall({ onFrame: (data, w, h) => ... });   // before emoStart
//   canvas.onTouch: emoTouch(kind, x, y)            // pixels, local
//
// `emoTouch` packs one touch into the word the `hm_poll` family hands
// the Emo input source; the frame's pixels leave as XRGB8888 bytes,
// little-endian, the framebuffer surface's own layout.

let _harmonyPid: number | null = null;
let _harmonyPending = "";

// A page has no process: each line prints as it completes, and a
// trailing partial line is flushed when the root body ends. console.log
// reaches the device log, so the loop's own traces stay readable.
function harmonyWrite(text: string): void {
  _harmonyPending += text;
  const cut = _harmonyPending.lastIndexOf("\n");
  if (cut < 0) return;
  const whole = _harmonyPending.slice(0, cut);
  _harmonyPending = _harmonyPending.slice(cut + 1);
  for (const line of whole.split("\n")) console.log(line);
}

function harmonyShutdown(): void {
  if (_harmonyPending.length === 0) return;
  console.log(_harmonyPending);
  _harmonyPending = "";
}

// One pid for the page: the root body runs under it, and a frame or
// touch delivered from the .ets side runs under the same id, so
// `self_pid()` stays meaningful across the page's callbacks.
function harmonyRunAs<T>(pid: number, f: () => T): T {
  _harmonyPid = pid;
  return f();
}

function harmonyCurrentPid(): number | null {
  return _harmonyPid;
}

// ---- the hm_ family ----
//
// The present bridge and the touch queue. The page installs itself
// before the program's first frame can reach it; a frame that arrives
// with no page installed is dropped, and a poll with no touches queued
// answers the empty word the Emo input source reads as "keep waiting".

// The page's half: the frame callback and nothing else for now — v2's
// native widget backend grows this interface, not the family's shape.
export interface EmoPageHost {
  onFrame?: (data: Uint8ClampedArray, w: number, h: number) => void;
}

let _page: EmoPageHost | null = null;

// The last frame the walk presented, kept so a page installing itself
// after the bundle's own main has mounted replays it: the first frame
// paints before the page's aboutToAppear runs, and without the replay
// the display would stay blank until the first touch.
let _lastFrame: Uint8ClampedArray | null = null;
let _lastW = 0;
let _lastH = 0;

// The touch queue: words the page pushed, oldest first. The word packs
// the sentinel bit, the kind (down/move/up/other) and the pixel point —
// `1<<56 | kind<<48 | x<<24 | y` — with 0 meaning "nothing queued".
const _touchQueue: bigint[] = [];

function hmPresent(frame: any, w: any, h: any): void {
  const src = frame.data as Uint8Array;
  const px = Number(w) * Number(h);
  // XRGB8888, little-endian (B G R X per pixel), into the RGBA8888 the
  // ImageData constructor speaks. The bridge owns the translation so
  // the page's half stays strict-mode clean.
  const rgba = new Uint8ClampedArray(px * 4);
  for (let i = 0; i < px; i++) {
    rgba[i * 4] = src[i * 4 + 2];
    rgba[i * 4 + 1] = src[i * 4 + 1];
    rgba[i * 4 + 2] = src[i * 4];
    rgba[i * 4 + 3] = 0xff;
  }
  _lastFrame = rgba;
  _lastW = Number(w);
  _lastH = Number(h);
  if (_page !== null && _page.onFrame !== undefined) {
    _page.onFrame(rgba, _lastW, _lastH);
  }
}

function hmPoll(): bigint {
  if (_touchQueue.length === 0) return 0n;
  return _touchQueue.shift() as bigint;
}

function harmonyRuntimeImpl(name: string, args: any[]): any {
  switch (name) {
    // The time family rides the page's own timers, the same doors the
    // browser host serves (the wall clock, the monotonic clock, the
    // sleep park). The monotonic reading guards the `performance`
    // global — not every ArkTS runtime carries it — and falls back to
    // the wall clock's milliseconds, which a duration only needs to
    // survive a v1 frame budget.
    case "time_now_ms":
      return BigInt(Date.now());
    case "time_mono_ns": {
      // The monotonic reading guards the `performance` global — not
      // every ArkTS runtime carries it, and the bare name does not
      // resolve in the bundle's type check — and falls back to the
      // wall clock's milliseconds.
      const perf = (globalThis as any).performance as
        | { now(): number }
        | undefined;
      if (perf !== undefined) {
        return BigInt(Math.trunc(perf.now() * 1e6));
      }
      return BigInt(Date.now() * 1000);
    }
    case "time_sleep_ms":
      return sleepMs(Number(args[0]));
    case "hm_present":
      return hmPresent(args[0], args[1], args[2]);
    case "hm_poll":
      return hmPoll();
    default:
      throw new Error(
        "the `" +
          name +
          "` runtime implementation is not available on the harmony target"
      );
  }
}

// The page's listeners outlive the root body — the application's `run`
// returns only when its input source says the session is over, and the
// poll parks the loop in the page's timers meanwhile — so ending the
// root only flushes the pending output line.
_host = {
  write: harmonyWrite,
  runAs: harmonyRunAs,
  currentPid: harmonyCurrentPid,
  shutdownOnRootEnd: () => false,
  shutdown: harmonyShutdown,
  method: () => _hostMethodMiss,
  runtimeImpl: harmonyRuntimeImpl,
};

// ---- the page seam ----
//
// The two exports the .ets page reaches. `emoInstall` hands in the page
// half before the program's first present; `emoTouch` queues one touch,
// packed, for the input source's next poll.

export function emoInstall(page: EmoPageHost): void {
  _page = page;
  if (_lastFrame !== null && _page.onFrame !== undefined) {
    _page.onFrame(_lastFrame, _lastW, _lastH);
  }
}

export function emoTouch(kind: number, x: number, y: number): void {
  const word =
    (1n << 56n) |
    (BigInt(Math.trunc(kind) & 0xff) << 48n) |
    (BigInt(Math.trunc(x) & 0xffffff) << 24n) |
    BigInt(Math.trunc(y) & 0xffffff);
  _touchQueue.push(word);
}
