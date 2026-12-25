# Calculator

The first application under `apps/`: a four-function calculator, written
once in Emo and run on every EmoUI backend — an AppKit window, a GTK 4
window, the browser DOM, a HarmonyOS page and the framebuffer. EmoUI's
design moves forward one application at a time, and each is a project of
its own under `projects/emo-ui/apps/`; this is the first, and the
smallest application that is still one a person uses.

It is a calculator because it needs the one event every backend already
delivers — a click on a button — so nothing in the way of input stands
between the application and six platforms. What did stand in the way
is recorded below, in
[what the calculator could not say](#what-the-calculator-could-not-say).

```
        0

 [ < ]  [ AC ]  [ % ]  [ / ]
 [ 7 ]  [ 8 ]  [ 9 ]  [ * ]
 [ 4 ]  [ 5 ]  [ 6 ]  [ - ]
 [ 1 ]  [ 2 ]  [ 3 ]  [ + ]
 [ +/- ] [ 0 ]  [ . ]  [ = ]
```

## The directory

```
apps/calculator/
  package.emo  main.emo  number.emo  test.emo    the application, emo/ui_calculator
  expected.txt                                    the trace: the display after every frame
  check.sh                                        the gate
  debug/  fb/                                     entries the session is replayed into
  macos/  gtk/  browser/  harmony/                entries a person drives, and a session twin
```

The application is `emo/ui_calculator`, pinned against `emo/ui` alone.
`main.emo` is the calculator a person operates — a model, a pure `update`
and a pure `view` — and `number.emo` is the arithmetic underneath it.
Neither names a platform.

Every other directory is one platform's entry: a package of its own with
the application and that platform's backend as dependencies, so only an
entry ever names the platform. An entry is a few lines — an `import`, a
`view` that passes the platform's unit, and one `ui.run` — and the two
window packages and the browser's hold two: `main.emo`, which a person
drives, and `session.emo`, which prints each frame's display for the gate.
What the two share — the window and the unit — is `mount.emo`.

## The application

**The keys.** Twenty messages, in the order the keypad shows them:
`back`, `clear`, `percent`, `div`, the ten digits, `mul`, `sub`, `add`,
`sign`, `dot`, `equals`. A chain evaluates from left to right (`7 + 8 * 2 =` is
30); an operator pressed while another is waiting means the later one
(`5 + - 3 =` is 2); `=` repeats the operation that made the result
(`2 + 2 = = =` is 8), and with an operator waiting takes the display as
both sides (`5 + =` is 10). The sign key negates the number being typed,
starts a negative right-hand side after an operator, and flips a result.
Backspace shortens an entry and leaves a result alone. The percent key
makes a number its own hundredth — after an operator, the typed hundredth
of the value waiting, so `200 + 10% =` is 220. An entry takes
fifteen digits — as many as a double carries exactly.

**The display.** Twelve significant digits, rounded, trailing zeros
gone: `0.333333333333` for a third, `3.3` for `1.1 + 2.2`, `10000000000.5`
for that number and a half. A number is written in a power of ten when its
plain form would not fit — `1e+15`, `9.99e+15`, `3.33333333333e-6` — and
never with a superscript: the framebuffer draws ASCII certain. A failure
puts `Error` on the display, and no key but `AC` reaches it.

**The range.** A result outside `1e100` is that failure, which is where a
ten-digit pocket calculator overflows too — and the bound is what keeps
the arithmetic inside what every target can do. Emo's targets disagree
about a float that leaves the finite: `x / 0.0` is a runtime error on the
interpreter and `ocaml` (E3005) and an infinity on `c`, `typescript` and
`wasm`, and a float that overflows raises on `beam`. Emo has no catch, so
one unguarded `1 ÷ 0` would end the application instead of putting a word
on its display. `number.emo` therefore checks each operation before the
arithmetic that could raise and answers `(R.ok, value)` or `(R.error,
why)`; `update` turns an error into the display's word. The digits of the
display are `Int64` arithmetic rather than `printf`, which `wasm` and
`riscv64` do not carry, or `Float64.to_string()`, which prints six
significant digits.

**The tags.** A key's tag is its place on the keypad: `view` registers
the twenty messages in the keypad's order before it builds anything, and
`tag_of("7")` is what that order makes it. A session is named by what is
on the keys — `["7", "+", "8", "*", "2", "="]` — and never by a number,
in an entry or in the gate's scripts.

**The look.** The style is the rich one (step 108), and every number in
it derives from the unit the entry chose: a key is a circle — a fixed
square and a radius half its side — the operators' glyphs sit larger than
the digits', the card is one dark ground with a quiet ramp down it, a
soft shadow under it and per-edge insets that give the display more room
above the pad. What a backend paints is what its painter honors: the Web
backend draws the circles, the ramp and the shadow; the framebuffer
paints the squares flat in the same colours with the ramp, the shadow,
the per-edge insets and the run's seat; the native shims paint the
squares flat in the same colours and carry the ramp, the shadow, the
italic face and the run's seat through their toolkit's own verbs. The
radius is the Web backend's alone, the same tree read at whatever
fidelity a platform gives.

`test.emo` is the application's own test, eighty-six assertions the
interpreter runs: the display's digits, the typed decimal, the guarded
operations, what each key does (the percent key included), and the
keypad's tags as the tree carries them.

## Running it

**The compiler.** The `emo` that builds it is the one built from this
checkout: the application's packages are in the tree, and so is the
language they are written in. On a machine that has none yet — Debian and
Ubuntu's names; Fedora's are `gcc make pkgconf-pkg-config openssl-devel
gtk4-devel opam`:

```sh
sudo apt-get install -y build-essential pkg-config libssl-dev libgtk-4-dev git opam
opam init -a
opam switch create 5.5.2
opam install -y dune cmdliner eio_main ssl yojson digestif
eval $(opam env --switch 5.5.2)
cd <the repository>
dune build src/emo_cli/emo.exe
```

The last line is the compiler, at `_build/default/src/emo_cli/emo.exe`;
`just build` builds the release profile of the same file, and `just
install` links it onto the PATH as `emo`. `libgtk-4-dev` is the GTK 4
half — the headers, the pkg-config file and the library — and is all the
GTK entry needs: `emo build -t c` finds GTK 4 through the backend's manifest.
A released `emo`, from the one-line installer, is no substitute: it may
not speak the tree's language yet.

**The registry.** The application's packages are reached through a
registry staged from the sources under test, the way every gate stages
one:

```sh
scripts/stage-registry.sh <registry-dir>
cd projects/emo-ui/apps/calculator
```

| Platform | Entry | What a person can do today |
|---|---|---|
| macOS | `macos/main.emo` | Click the keys in an AppKit window |
| GTK 4 | `gtk/main.emo` | Click the keys in a GTK window |
| Browser | `browser/main.emo` | Click the keys in `index.html`'s page |
| HarmonyOS | `harmony/main.emo` | Tap the keys on a device's page — `harmony/stage.sh` stages the bundle |
| Framebuffer | `fb/main.emo` | Watch the window session paint a hosted canvas |

Each block below starts from the application's directory, and an entry is
built from its own: `emo build` reads the package rooted where it stands,
and answers E5011 — naming the directory to run from — when the entry
belongs to another. The window entries, built for `c`:

```sh
cd macos                                  # or gtk
EMO_REGISTRY=<registry-dir> emo build main.emo --target c -o calculator
./calculator
```

And the page, built for `browser`:

```sh
cd browser
EMO_REGISTRY=<registry-dir> emo build main.emo --target browser -o out.js
```

The page is `browser/index.html` with `out.js` beside it; the tree mounts
into its `#emo-root`. The application prints nothing — `./check.sh` leaves
the builds under `.emo-build/check/`, ready to run.

**Without a display** — or to see it work rather than look at it — the
window's session entry clicks itself. Built like the application and run
with `EMO_GUI_AUTOTEST=1`, it replays the window session and leaves; under
`xvfb-run -a` it needs no desktop:

```sh
cd gtk
EMO_REGISTRY=<registry-dir> emo build session.emo --target c -o session
EMO_GUI_AUTOTEST=1 xvfb-run -a ./session
```

It prints `display <what it shows>` once a frame — the first lines of
`expected.txt` — and nothing else.

## The sessions and the gate

One session, 164 keys long, exercises every key and every state the
display has. The backends that print a line a frame replay it whole; the
others replay its first keys:

| Session | Keys | Replayed by |
|---|---|---|
| the hosted session | 164 | the headless entry and the page |
| the window session | the first 54 | the framebuffer and the two windows |
| the page session | the first 6 | the framebuffer on `beam` |

The window session is as long as a native shim takes — at most sixty-four
tags, a click apart — and the page session is as long as `beam`'s pixel
store is worth copying. Every entry prints the display once a frame, as
`display <what it shows>`, so the shorter sessions' bytes are the hosted
session's first lines and `expected.txt` — the headless entry's output on
the interpreter — is the one file every entry is pinned to.

```sh
./check.sh
```

The gate stages its own registry, then:

- the application type-checks, its eighty-six assertions pass, and it lowers
  for `riscv64`, the metal's target;
- the headless entry is byte-identical on all five hosted targets and the
  framebuffer entry on four — on `beam` for the page session, because a
  frame of pixels costs seconds there ([below](#on-the-targets));
- the framebuffer golden carries the trace beside its own frames, and
  what it carries of it is the head of `expected.txt`;
- the page is clicked through the hosted session by the browser backend's
  stub page, and prints `expected.txt`;
- each window replays the window session under `EMO_GUI_AUTOTEST`, prints
  its lines, and reports having made twenty-one widgets — the display and
  the twenty keys — and not one more in fifty-four keys, which is the
  retained diff seen from a real toolkit.

`projects/emo-ui/check.sh` runs it with the backends' gates, so the
project keeps one entry point.

## What the calculator could not say, and what the core grew to say

This is what the application was for. Each item below is something the
first calculator needed, EmoUI had no word for then, and the application
worked around; each became a step of the core, and the restyle here — the
look of the reference screenshot, said in the rich style — is what the
words look like used.

1. **A `Style` number has no unit.** Still true, and still the
   application's own number: `view_at`'s `unit` scales the keys, the
   gaps and the insets, and the entry chooses it.
2. **A node cannot ask for an equal share.** `grow` still divides what
   is left after each child's own width, but the keys no longer ask:
   step 108's fixed frames give every key the same square, and the
   circle comes from the radius.
3. **A leaf has no height of its own.** `with_height` landed, and the
   display's frame is its own.
4. **`Style` says layout and nothing else.** Colour, type, radius,
   opacity, placement, a theme — step 100 and step 106 — and step
   108's gradients, shadows, insets, bounds and text alignment are what
   this look is drawn with. The card around the tree is the
   application's own style now, not `index.html`'s stylesheet.
5. **A label is bytes.** Still true: the framebuffer walks a button's
   label a byte at a time, so `×`, `÷`, `±` and `⌫` would paint missing
   glyphs there. The keys are ASCII — `*`, `/`, `+/-`, `<`, `%` — and
   the display's powers of ten are `e+15`.
6. **There is no keyboard.** A window takes clicks and nothing else; no
   backend carries a key source yet. Which key means `AC` is the
   application's to say, and the core's event carries a tag and nothing
   else — the first question in
   [`docs/emo-ui-missing.md`](../../../../docs/emo-ui-missing.md).
7. **A kept widget keeps its focus.** AppKit draws the first key's focus
   ring when the window opens, which is the retained diff doing its job on
   a button nobody has tabbed to.
8. **A display that shrinks its type to fit.** The one gap the restyle
   met and could not close: a real calculator drops its readout's point
   size as the digits fill the row, and the portable vocabulary has no
   measurement door a `view` could read to choose the size. The display
   is one size — the largest the estimate promises for fifteen digits in
   the pad's width — and a longer number would wait for the door.

## On the targets

Facts about Emo the calculator met and worked with; `CHECK.md` carries
them with the probes.

- A float divided by zero and a float that overflows are not the same
  value on every target — the range and the guarded operations are the
  answer, above.
- `riscv64` does not lower `String.chars()`, so an entry is walked by
  byte; `test.emo` keeps to the same set so the whole package lowers for
  the metal.
- On `beam` a pixel store copies the canvas's whole `Bytes`: the same
  46,080 stores take 2.0 s into a 368 KB canvas and 18.7 s into one ten
  times its size. A frame of the calculator cost 8.2 s on a 384x240
  canvas there, against 0.03 s for its layout, so the framebuffer entry
  paints one of 256x208 — the size the calculator measures to — and its
  `beam` leg is the page session's seven frames.

## What is not done

- **The metal and Wayland.** The application lowers for `riscv64`, but no
  EmoOS pass runs it in a window of its own, and the Wayland client has
  no tile for it. The desktop's app window is 128 pixels tall; the
  calculator measures 208 at the type's size, its five rows of keys 168.
- **A keyboard.** A window that takes a typed digit is its own piece of
  work in the core or a backend.
- **The keys a larger calculator has** — memory, a history, a display
  that shrinks its type — and a second application under `apps/`.
