# Step 99 — Effects and subscriptions

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 98 (focus; the loop and the two sinks) · **Related:**
`docs/emo-ui.md` (Layer 5, "Two event loops"), `docs/emo-ui-missing.md`
(§4), `projects/emo-ui/` · **Status:** landed (2026-11-29) — T99.1–T99.8.
The effects corpus is byte-identical on the interpreter and all five
compiled targets, the browser golden pins `setInterval`/`setTimeout`/
`requestAnimationFrame` through the stub page, and the macOS and GTK gates
run a one-shot through their real toolkits' loops (AppKit `NSTimer`, GTK
`g_timeout`). The `channel` kind is modeled but has no transport.

## Why this step exists

An Elm loop whose `update` and `view` are pure has no way to *start*
anything: a tick, a frame, a message from a socket. A dashboard needs a
tick; a chart needs a frame; a live feed needs a channel. The loop's
only input today is a person's event.

The assessment named the reason under "Two event loops"
(`docs/emo-ui.md`, Layer 5): the toolkit's `ui_run()` blocks, and Emo's
own scheduler does not own that thread. This step does not try to move
the scheduler into the toolkit. It gives the loop a **clock** — a value a
backend owns — that delivers tags into the same sink the events use, so
a timer is a message and a frame is a message.

## Goal

`ui.run_subs` takes a fourth function, `subs(model) -> Array[Sub]`,
and a clock; after every render the loop hands the current
subscriptions to the clock, and the clock delivers their tags into the
loop. Timers, one-shot delays, animation frames and a channel are the
four kinds; a manual clock lets a test or a corpus step them without a
real clock.

## Decisions settled here

- **A subscription is a value: a kind, a tag and a period.** The kinds
  are `timer` (recurring), `once`, `frame` (the next animation frame, a
  recurring delivery behind the scenes) and `channel` (the backend's
  live source). The tag is a registry tag — a tick is the application's
  own message, exactly as a click is.
- **The clock is the backend's, behind one method.**
  `Clock.schedule(subs, events)` replaces the active set. The browser
  uses its timers and `requestAnimationFrame`, AppKit an `NSTimer`, GTK
  a `g_timeout`, and a **manual clock** in the core records the set and
  delivers a tag on demand for a test or a corpus. The clock delivers
  through the same `Events` sink, so nothing about `update` changes.
- **The loop re-schedules after every delivery, not on every model
  change.** `subs(model)` is pure; the loop calls it after an event
  (the model it just produced) and after the initial mount. A
  subscription the model no longer names stops because the clock's set
  is replaced whole, not by diffing.
- **Additive entry points.** `ui.run` and `ui.run_raw` keep their
  signatures; `ui.run_subs` and `ui.run_subs_raw` add the `subs`
  function and the clock. An application without effects pays nothing
  and changes nothing.
- **The channel is the model's, the transport is the backend's.** A
  `channel` sub names a tag the backend will deliver whenever its source
  produces; wiring a WebSocket into each backend is transport work (the
  browser host has no network calls yet), and the clock contract is
  what lets it land later without touching the loop.
- **The clock owns the clock.** A `once` is not re-armed by the loop; a
  `timer` is the clock's interval; a `frame` is its animation cycle. The
  loop's only job is to hand over the current set.

## The surface

```emo
enum SubKind { timer, once, frame, channel }

class Sub {
  def init(kind SubKind, tag Int64, ms Int64)
  def kind() SubKind
  def tag() Int64
  def ms() Int64
}

def every(tag Int64, ms Int64) Sub
def after(tag Int64, ms Int64) Sub
def on_frame(tag Int64) Sub
def on_channel(tag Int64) Sub

interface Clock {
  def schedule(subs Array[Sub], events Events) Void
}

def run_subs(view Block, update Block, subs Block, model Block,
             backend Backend, clock Clock) Void
def run_subs_raw(view Block, update Block, subs Block, model Block,
                 backend Backend, clock Clock) Void

// The manual clock: records the set and fires a tag on demand.
class ManualClock { def schedule(subs, events); def fire(tag); def tags() }
```

## Acceptance

- The loop schedules the initial model's subscriptions and re-schedules
  after every delivery; a model that drops a sub stops it.
- `ManualClock` fires a tag into `update`; a timer tick is the
  application's message, not a special event.
- The effects corpus (a counter that advances on a manual tick and on
  demand) is byte-identical on the interpreter and all five compiled
  targets.
- The browser clock schedules real timers and frames, and a stub-page
  golden pins the delivery.
- AppKit and GTK compile with their clocks; their window legs run on
  their hosts.
- The existing goldens are byte-unchanged; `dune build` and `@fmt`
  clean.

## Tasks

- [x] **T99.1** — The vocabulary and the manual clock: `Sub`, the four
      constructors, `Clock`, `ManualClock`, `NullClock`, and the
      assertions for the set, `fire` and `tags`.
- [x] **T99.2** — The loop: the `subs`/`clock` slots on `App` and
      `RawApp`, `reschedule` after every delivery, and the additive
      `run_subs`/`run_subs_raw` entry points.
- [x] **T99.3** — The effects corpus: a counter advanced by a manual
      timer, a one-shot and a frame, pinned on all five targets and
      wired into the umbrella gate.
- [x] **T99.4** — The terminal and debug: the manual clock is the test
      source; the terminal's scripted input keeps its place.
- [x] **T99.5** — The DOM: `clock_clear`, `clock_timer`, `clock_after`
      and `clock_frame` in the browser host, a `DomClock`, and a
      stub-page golden.
- [x] **T99.6** — AppKit: an `NSTimer` clock behind a `UiClock` class.
- [x] **T99.7** — GTK: a `g_timeout` clock behind the same class.
- [x] **T99.8** — Docs and trackers: `docs/ui.md`,
      `docs/emo-ui-missing.md`, the plan and task trackers and their zh
      mirrors, and `CHECK.md`'s settle record.

## Risks

- **Time in a golden.** A real timer makes a golden flaky; the corpus
  uses the manual clock, and a backend's clock is pinned by its own
  host's record, not by wall time.
- **The event loop still belongs to the toolkit.** A clock that delivers
  from another thread would need the sink marshaled across threads; the
  v1 clocks are the toolkit's own (a main-loop timer), which is why the
  contract is a clock and not a scheduler.
- **The channel has no transport yet.** The kind is in the model and the
  clock can deliver it; the browser's network calls are a later rung.
