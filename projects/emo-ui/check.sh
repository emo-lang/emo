#!/bin/sh
# The package's gate: what type-checks, what runs, and which hosted
# targets can compile the loop today.
#
#   ./check.sh
#
# Every expectation is stated before it is compared, so a change that
# moves one shows up as a FAIL here rather than as a silently stale
# paragraph in README.md. The loop's own shape — the application's
# `update` and `view` arriving as `Block` values — lowers on every
# target: `wasm` closed it in T48.6 and `c` in T48.8 (`probe/def_shape`
# is the shape in miniature).
#
# Usage: ./check.sh

set -e
cd "$(dirname "$0")"
EMO=${EMO:-../../_build/default/src/emo_cli/emo.exe}
case "$EMO" in /*) ;; *) EMO="$PWD/$EMO" ;; esac

mkdir -p .emo-build/check
OUT=$PWD/.emo-build/check/out
fail=0

# expect <want> <description> <got>
expect() {
  if [ "$1" = "$3" ]; then
    printf 'ok   %s\n' "$2"
  else
    printf 'FAIL %s: expected [%s], got [%s]\n' "$2" "$1" "$3" >&2
    fail=1
  fi
}

# build <dir> <file> <target> — status in $rc, log in $OUT.log. The
# subshell keeps the `cd` from leaking; the `&&`/`||` keeps `set -e` from
# ending the run.
build() {
  ( cd "$1" && "$EMO" build "$2" --target "$3" -o "$OUT" ) >"$OUT.log" 2>&1
}

# --- the package type-checks, and its test runs ---------------------------
#
# `emo check ui.emo` checks the whole package, `test.emo` included. The
# test raises on a failed assertion, so its exit status is the result and
# the `ok` lines are the count of what ran.

"$EMO" check ui.emo >/dev/null 2>&1 && rc=0 || rc=$?
expect 0 "the core and its test type-check" "$rc"

"$EMO" run test.emo >"$OUT.run" 2>&1 && rc=0 || rc=$?
expect 0 "the loop's test runs to the end" "$rc"
n=$(grep -c '^ok ' "$OUT.run" || true)
expect 233 "all two hundred thirty-three assertions pass" "$n"

# --- which targets can compile the package -------------------------------
#
# The package is `ui.emo` plus `test.emo`, and the test is what calls
# `ui.run` with two bare defs. Every hosted target lowers it since `c`
# grew def-as-value (T48.8), so the whole table builds. The manifest
# names `riscv64` too (emo-desktop A7.2: the fb backend's metal
# consumer requires the core), and that claim is for the modules a
# consumer reaches — `ui.emo` and `debug.emo` lower for a riscv64 user
# program, `test.emo` does not (the emitter has no program-wide def
# values yet, `CHECK.md`) — so it is pinned where a consumer stands:
# `projects/emo-desktop/fb/check.sh` builds one through its metal probe,
# and `projects/emo-os/run.sh` runs the real one.

for t in ocaml c typescript wasm beam; do
  build . ui.emo "$t" && rc=0 || rc=$?
  expect 0 "package --target $t builds" "$rc"
done

# --- the loop's shape as a minimal pair ----------------------------------
#
# `def_shape` is the landed shape in miniature — two defs handed over as
# `Block` values — and it is the case the `c` target used to refuse.
# `handler_shape` is the same loop with those two functions behind an
# interface; every target compiles that too. Neither is a package of the
# core: each has its own `package.emo`, so the walk leaves them out of
# `ui`'s package.

# Only stdout is the program's bytes. The first run of a dependency-carrying
# package also writes a missing `package.lock` and says so on stderr; that
# notice must not join the output a target is compared against.
run_of() {
  ( cd "$1" && "$EMO" run "$2" ) >"$OUT.run" 2>"$OUT.err" && rc=0 || rc=$?
  expect "$3" "$1 -- emo run prints what the test expects" "$(cat "$OUT.run")"
  expect 0 "$1 -- emo run exits 0" "$rc"
}

run_of probe/def_shape main.emo "count 1"

for t in ocaml c typescript wasm beam; do
  build probe/def_shape main.emo "$t" && rc=0 || rc=$?
  expect 0 "def_shape --target $t builds" "$rc"
done

# The `c` half is the T48.8 gate: the same def-as-value the backend needs
# must also print the interpreter's line, not merely link.
build probe/def_shape main.emo c && rc=0 || rc=$?
got=$("$OUT" 2>&1 || true)
expect "count 1" "def_shape --target c prints what emo run prints" "$got"

run_of probe/handler_shape main.emo "count 1"

for t in ocaml c typescript wasm beam; do
  build probe/handler_shape main.emo "$t" && rc=0 || rc=$?
  expect 0 "handler_shape --target $t builds" "$rc"
done

# A build is not a result: the two targets that can run it have to print
# what the interpreter prints, so a miscompiled loop cannot pass here.
for t in ocaml c; do
  build probe/handler_shape main.emo "$t" && rc=0 || rc=$?
  got=$("$OUT" 2>&1 || true)
  expect "count 1" "handler_shape --target $t prints what emo run prints" "$got"
done

# --- the divergence the golden is written around, and a fixed one --------
#
# Both were found while building the golden and both were silent: nothing
# refused, nothing failed, and the program still computed the same values —
# only the order of its side effects, or the bytes it printed, differed by
# target. Operand order is fixed now — pinned below — while the enum's
# display form remains open. `CHECK.md` records both; these pins are what
# keep its paragraphs from going stale.

# A side effect in an operand position lands in the order the target
# evaluates operands in. Every target, `ocaml` included, now evaluates
# left to right and prints the interpreter's line.
run_of probe/eval_order main.emo "12 = 3"

build probe/eval_order main.emo ocaml && rc=0 || rc=$?
expect 0 "eval_order --target ocaml builds" "$rc"
got=$("$OUT" 2>&1 || true)
expect "12 = 3" "eval_order -- ocaml evaluates operands left to right" "$got"

# An enum's display form: the interpreter's bare-tag form on every
# target since the 2026-10-19 fix (`CHECK.md`) — `typescript` once
# qualified the tag and `beam` once raised for want of a conversion, and
# the probe pins that neither does now.
run_of probe/enum_print main.emo "red (ok, 12.5)"

build probe/enum_print main.emo typescript && rc=0 || rc=$?
got=$(node "$OUT.ts" 2>&1 || true)
expect "red (ok, 12.5)" "enum_print -- typescript prints the bare tag" "$got"

build probe/enum_print main.emo beam && rc=0 || rc=$?
( cd "$(dirname "$OUT")" && ERL_CRASH_DUMP=/dev/null erl -noshell -pa . \
    -eval 'out:main(), erlang:halt(0).' ) >"$OUT.run" 2>&1 && rc=0 || rc=$?
expect 0 "enum_print -- beam prints rather than raising" "$rc"
got=$(cat "$OUT.run" || true)
expect "red (ok, 12.5)" "enum_print -- and prints the bare tag" "$got"

# --- the golden: one screen, the same bytes from every target ------------
#
# `golden/` is a consumer of the core — a package of its own, with
# `emo/ui` as a dependency — so it is built the way an application
# is: through a registry, out of `require`-d code. It is the build that
# proves the bytes, so it is the one the gate runs on every target.
#
# The registry is staged from the sources under test into a directory
# named for their content, so a run can never serve a module the package
# no longer has: `emo build` verifies the copy it materializes against
# the digest it fetched, and a stale file left in a fixed directory would
# be inside that digest on both sides.
#
# `expected.txt` is the interpreter's own output. Every target below has
# to produce those bytes exactly, so a backend that renders a tree
# differently — a float that prints short, an enum that prints qualified,
# a field order that drifts — fails here rather than in a screenshot.

sum=$(cat package.emo ui.emo scene.emo debug.emo widgets.emo | cksum | awk '{print $1}')
REG=$PWD/.emo-build/registry-$sum
mkdir -p "$REG/emo/ui/0.1.0"
cp package.emo ui.emo scene.emo debug.emo widgets.emo "$REG/emo/ui/0.1.0/"
# The chart proof (step 103) is a package of its own, so the umbrella
# gate stages it beside the core for its corpus.
mkdir -p "$REG/emo/ui_chart/0.1.0"
cp apps/chart/package.emo apps/chart/main.emo "$REG/emo/ui_chart/0.1.0/"

G=$PWD/.emo-build/check/golden
mkdir -p "$G"

# golden_build <target> <outdir> — status in $rc, log in $OUT.log.
golden_build() {
  ( cd golden && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$1" -o \
      "$2/out" ) >"$OUT.log" 2>&1
}

# run_golden <target> — the target's bytes land in $G/<target>.txt, status
# in $rc. Each hosted target runs its artifact its own way.
run_golden() {
  case $1 in
    ocaml)      "$G/ocaml/out" >"$G/$1.txt" 2>&1 && rc=0 || rc=$? ;;
    c)          "$G/c/out" >"$G/$1.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$G/typescript/out.ts" >"$G/$1.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$G/wasm/out.wasm" >"$G/$1.txt" \
                  2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$G/beam" \
                  -eval 'out:main(), erlang:halt(0).' >"$G/$1.txt" 2>&1 && rc=0 || rc=$? ;;
  esac
}

# expect_same_file <want> <got> <description>
expect_same_file() {
  if cmp -s "$1" "$2"; then
    printf 'ok   %s\n' "$3"
  else
    printf 'FAIL %s: %s and %s differ\n' "$3" "$1" "$2" >&2
    diff "$1" "$2" >&2 || true
    fail=1
  fi
}

( cd golden && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$G/interp.txt" \
  2>"$G/interp.err" && rc=0 || rc=$?
expect 0 "the golden runs on the interpreter" "$rc"
expect_same_file golden/expected.txt "$G/interp.txt" \
  "and prints the file it is pinned to"

# Every hosted target, `c` and `wasm` included: this golden calls the
# renderer directly rather than handing `ui.run` two defs, so it never
# depended on the loop's spelling lowering. The wasm artifact runs under
# the host boundary in `wasm-runner.mjs`; the loop's own spelling —
# which `c` refused until T48.8 — is what `probe/` pins separately.
for t in ocaml c typescript wasm beam; do
  mkdir -p "$G/$t"
  golden_build "$t" "$G/$t" && rc=0 || rc=$?
  expect 0 "the golden builds for $t" "$rc"
  run_golden "$t"
  expect 0 "the golden exits 0 on $t" "$rc"
  expect_same_file golden/expected.txt "$G/$t.txt" \
    "the golden's bytes on $t are the interpreter's"
done

# --- the chart corpus: one scene, every target (step 96) -----------------
#
# A candlestick chart through the debug form. It is the milestone's own
# shape — the data-to-pixel mapping in the application, the scene as
# data, the canvas node carrying it — and its bytes are pinned on every
# hosted target, so a painter or a float that drifts fails here rather
# than in a screenshot.
#
# The registry is the family one (`stage-registry.sh`), which stages the
# core beside its family packages.

STAGE=$(cd ../.. && pwd)/scripts/stage-registry.sh
CHREG=$PWD/.emo-build/check/chart-registry
"$STAGE" "$CHREG"

CH=$PWD/chart_corpus
CG=$PWD/.emo-build/check/chart
mkdir -p "$CG"

( cd "$CH" && EMO_REGISTRY="$CHREG" "$EMO" run main.emo ) >"$CG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the chart corpus runs on the interpreter" "$rc"
expect_same_file "$CH/expected.txt" "$CG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$CG/$t"
  ( cd "$CH" && EMO_REGISTRY="$CHREG" "$EMO" build main.emo --target "$t" \
      -o "$CG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the chart corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$CG/$t/out" >"$CG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$CG/$t/out.ts" >"$CG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$CG/$t/out.wasm" >"$CG/$t.txt" \
                  2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$CG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$CG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the chart corpus exits 0 on $t" "$rc"
  expect_same_file "$CH/expected.txt" "$CG/$t.txt" \
    "the chart's bytes on $t are the interpreter's"
done

# --- the pointer corpus: one event, every target (step 97) ---------------
#
# A canvas's pointer events through the tagged loop, with the reference
# backend stepping them: the same transition bytes on every hosted
# target. The factory takes one `PointerEvent`, so the `c` target's
# four-argument dynamic call carries it.

PC=$PWD/pointer_corpus
PCG=$PWD/.emo-build/check/pointer
mkdir -p "$PCG"

( cd "$PC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$PCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the pointer corpus runs on the interpreter" "$rc"
expect_same_file "$PC/expected.txt" "$PCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$PCG/$t"
  ( cd "$PC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$PCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the pointer corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$PCG/$t/out" >"$PCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$PCG/$t/out.ts" >"$PCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$PCG/$t/out.wasm" \
                  >"$PCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$PCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$PCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the pointer corpus exits 0 on $t" "$rc"
  expect_same_file "$PC/expected.txt" "$PCG/$t.txt" \
    "the pointer's bytes on $t are the interpreter's"
done

# --- the focus corpus: one move, every target (step 98) ------------------
#
# Two fields whose focus Tab and Shift-Tab move by the application's
# order, stepped on the reference backend: the same transitions on every
# hosted target.

FC=$PWD/focus_corpus
FCG=$PWD/.emo-build/check/focus
mkdir -p "$FCG"

( cd "$FC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$FCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the focus corpus runs on the interpreter" "$rc"
expect_same_file "$FC/expected.txt" "$FCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$FCG/$t"
  ( cd "$FC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$FCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the focus corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$FCG/$t/out" >"$FCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$FCG/$t/out.ts" >"$FCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$FCG/$t/out.wasm" \
                  >"$FCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$FCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$FCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the focus corpus exits 0 on $t" "$rc"
  expect_same_file "$FC/expected.txt" "$FCG/$t.txt" \
    "the focus's bytes on $t are the interpreter's"
done

# --- the effects corpus: one clock, every target (step 99) ---------------
#
# A manual clock steps a timer, a frame and a one-shot; the subscription
# set is pinned after each delivery, so a model that drops one stops it.

EC=$PWD/effects_corpus
ECG=$PWD/.emo-build/check/effects
mkdir -p "$ECG"

( cd "$EC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$ECG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the effects corpus runs on the interpreter" "$rc"
expect_same_file "$EC/expected.txt" "$ECG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$ECG/$t"
  ( cd "$EC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$ECG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the effects corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$ECG/$t/out" >"$ECG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$ECG/$t/out.ts" >"$ECG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$ECG/$t/out.wasm" \
                  >"$ECG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$ECG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$ECG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the effects corpus exits 0 on $t" "$rc"
  expect_same_file "$EC/expected.txt" "$ECG/$t.txt" \
    "the effects' bytes on $t are the interpreter's"
done

# --- the style corpus: one look, every target (step 100) -----------------
#
# A tree that sets every look field prints through the debug backend, and
# `debug.brief` appends only what is set: the first leaf is the pre-step-100
# shape, the rest carry the fragment. The bytes are the interpreter's on
# every target, so a colour that prints differently — or a fragment that
# leaks onto an unstyled leaf — fails here.

SC=$PWD/style_corpus
SCG=$PWD/.emo-build/check/style
mkdir -p "$SCG"

( cd "$SC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$SCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the style corpus runs on the interpreter" "$rc"
expect_same_file "$SC/expected.txt" "$SCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$SCG/$t"
  ( cd "$SC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$SCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the style corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$SCG/$t/out" >"$SCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$SCG/$t/out.ts" >"$SCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$SCG/$t/out.wasm" \
                  >"$SCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$SCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$SCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the style corpus exits 0 on $t" "$rc"
  expect_same_file "$SC/expected.txt" "$SCG/$t.txt" \
    "the style's bytes on $t are the interpreter's"
done

# --- the layout corpus: overlay, split, viewport (step 101) --------------
#
# The three new nodes print through the debug backend, so their names, the
# split's axis and ratio, and the viewport's offset are byte-identical on
# every target — a node the core knows that a target renders differently
# fails here.

LC=$PWD/layout_corpus
LCG=$PWD/.emo-build/check/layout_corpus
mkdir -p "$LCG"

( cd "$LC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$LCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the layout corpus runs on the interpreter" "$rc"
expect_same_file "$LC/expected.txt" "$LCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$LCG/$t"
  ( cd "$LC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$LCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the layout corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$LCG/$t/out" >"$LCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$LCG/$t/out.ts" >"$LCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$LCG/$t/out.wasm" \
                  >"$LCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$LCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$LCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the layout corpus exits 0 on $t" "$rc"
  expect_same_file "$LC/expected.txt" "$LCG/$t.txt" \
    "the layout's bytes on $t are the interpreter's"
done

# --- the window corpus: facts, resize and scroll (step 104) --------------
#
# The debug backend answers a `Window`, a stepped resize replaces it, and
# the scroll helpers move and clamp a viewport's offset; the lines are the
# interpreter's on every target.

WN=$PWD/window_corpus
WNG=$PWD/.emo-build/check/window_corpus
mkdir -p "$WNG"

( cd "$WN" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$WNG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the window corpus runs on the interpreter" "$rc"
expect_same_file "$WN/expected.txt" "$WNG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$WNG/$t"
  ( cd "$WN" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$WNG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the window corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$WNG/$t/out" >"$WNG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$WNG/$t/out.ts" >"$WNG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$WNG/$t/out.wasm" \
                  >"$WNG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$WNG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$WNG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the window corpus exits 0 on $t" "$rc"
  expect_same_file "$WN/expected.txt" "$WNG/$t.txt" \
    "the window's bytes on $t are the interpreter's"
done

# --- the text corpus: the wrap mode (step 105) ---------------------------
#
# A fixed-width card holds a wrapped paragraph and an ellipsized caption;
# the debug form names each mode, so the text's bytes are identical on
# every target.

TX=$PWD/text_corpus
TXG=$PWD/.emo-build/check/text_corpus
mkdir -p "$TXG"

( cd "$TX" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$TXG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the text corpus runs on the interpreter" "$rc"
expect_same_file "$TX/expected.txt" "$TXG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$TXG/$t"
  ( cd "$TX" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$TXG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the text corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$TXG/$t/out" >"$TXG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$TXG/$t/out.ts" >"$TXG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$TXG/$t/out.wasm" \
                  >"$TXG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$TXG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$TXG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the text corpus exits 0 on $t" "$rc"
  expect_same_file "$TX/expected.txt" "$TXG/$t.txt" \
    "the text's bytes on $t are the interpreter's"
done

# --- the theme, placement and rich-style corpora (steps 106, 108) -------
#
# One card under the light and dark themes, one floated tip over a
# base, and one tree that sets every rich-style field — each through
# the debug form.

for pair in "theme_corpus" "placement_corpus" "rich_style_corpus"; do
  CD=$PWD/$pair
  CG=$PWD/.emo-build/check/$pair
  mkdir -p "$CG"
  ( cd "$CD" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$CG/interp.txt" \
    2>&1 && rc=0 || rc=$?
  expect 0 "the $pair runs on the interpreter" "$rc"
  expect_same_file "$CD/expected.txt" "$CG/interp.txt" \
    "and prints the file it is pinned to"
  for t in ocaml c typescript wasm beam; do
    mkdir -p "$CG/$t"
    ( cd "$CD" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
        -o "$CG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
    expect 0 "the $pair builds for $t" "$rc"
    case $t in
      ocaml|c)    "$CG/$t/out" >"$CG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
      typescript) node "$CG/$t/out.ts" >"$CG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
      wasm)       node "$PWD/wasm-runner.mjs" "$CG/$t/out.wasm" \
                    >"$CG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
      beam)       erl -noshell -pa "$CG/$t" \
                    -eval 'out:main(), erlang:halt(0).' >"$CG/$t.txt" 2>&1 \
                    && rc=0 || rc=$? ;;
    esac
    expect 0 "the $pair exits 0 on $t" "$rc"
    expect_same_file "$CD/expected.txt" "$CG/$t.txt" \
      "the $pair's bytes on $t are the interpreter's"
  done
done

# --- the widget corpus: every control, every target (step 102) ----------
#
# Each control is a tree of primitives, so the debug form reads the whole
# vocabulary; a control that grew a node the core does not know would print
# `Unknown` and fail here. The bytes are the interpreter's on every target.

WC=$PWD/widgets_corpus
WCG=$PWD/.emo-build/check/widgets_corpus
mkdir -p "$WCG"

( cd "$WC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$WCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the widget corpus runs on the interpreter" "$rc"
expect_same_file "$WC/expected.txt" "$WCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$WCG/$t"
  ( cd "$WC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$WCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the widget corpus builds for $t" "$rc"
  case $t in
    ocaml|c)    "$WCG/$t/out" >"$WCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$WCG/$t/out.ts" >"$WCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$WCG/$t/out.wasm" \
                  >"$WCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$WCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$WCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the widget corpus exits 0 on $t" "$rc"
  expect_same_file "$WC/expected.txt" "$WCG/$t.txt" \
    "the widget's bytes on $t are the interpreter's"
done

# --- the chart proof: the whole surface in one app (step 103) ------------
#
# The milestone's application — pan, zoom, crosshair and a live tick —
# stepped through `update` and printed as the debug form. The raster
# backends paint the same scene through their own primitives.

CC=$PWD/chart_app_corpus
CCG=$PWD/.emo-build/check/chart_app
mkdir -p "$CCG"

( cd "$CC" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$CCG/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the chart proof runs on the interpreter" "$rc"
expect_same_file "$CC/expected.txt" "$CCG/interp.txt" \
  "and prints the file it is pinned to"

for t in ocaml c typescript wasm beam; do
  mkdir -p "$CCG/$t"
  ( cd "$CC" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$t" \
      -o "$CCG/$t/out" ) >"$OUT.log" 2>&1 && rc=0 || rc=$?
  expect 0 "the chart proof builds for $t" "$rc"
  case $t in
    ocaml|c)    "$CCG/$t/out" >"$CCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$CCG/$t/out.ts" >"$CCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    wasm)       node "$PWD/wasm-runner.mjs" "$CCG/$t/out.wasm" \
                  >"$CCG/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$CCG/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$CCG/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the chart proof exits 0 on $t" "$rc"
  expect_same_file "$CC/expected.txt" "$CCG/$t.txt" \
    "the chart's bytes on $t are the interpreter's"
done

# --- the diff's two refusals --------------------------------------------
#
# Both are raises — an uncaught exception ends the program — so each is
# pinned by its exit status and its message rather than by output bytes,
# on the interpreter and on the `c` target: a refusal only one of them
# makes is not a rule.

# expect_refusal <entry> <message> — the entry raises with the message.
expect_refusal() {
  ( cd golden && EMO_REGISTRY="$REG" "$EMO" run "$1.emo" ) >"$G/$1.interp" \
    2>&1 && rc=0 || rc=$?
  expect 1 "$1 -- emo run exits on the raise" "$rc"
  got=$(grep -o -m1 -F "$2" "$G/$1.interp" || true)
  expect "$2" "$1 -- and says why" "$got"

  mkdir -p "$G/$1"
  ( cd golden && EMO_REGISTRY="$REG" "$EMO" build "$1.emo" --target c -o \
      "$G/$1/out" ) >"$G/$1.log" 2>&1 && rc=0 || rc=$?
  expect 0 "$1 --target c builds" "$rc"
  "$G/$1/out" >"$G/$1.c.txt" 2>&1 && rc=0 || rc=$?
  expect 1 "$1 -- the c binary exits on the raise" "$rc"
  got=$(grep -o -m1 -F "$2" "$G/$1.c.txt" || true)
  expect "$2" "$1 -- and the c binary says why" "$got"
}

expect_refusal dup_key 'ui.diff: two children of one node share the key "k"'
expect_refusal foreign_key \
  "ui.keyed: this node class is not one of the core's"
expect_refusal text_on_click \
  "ui: the event at tag 0 carries a payload, and no field registered it"
expect_refusal raw_text \
  "ui.run_raw: the event at tag 0 carries a payload, and the raw loop's messages are the tags themselves"
expect_refusal key_on_click \
  "ui: the event at tag 0 carries a payload, and no field registered it"
expect_refusal key_and_text \
  "ui: the event at tag 0 carries text and a key, and a delivery carries one"
expect_refusal pointer_on_click \
  "ui: the event at tag 0 is a canvas's pointer tag, and a delivery is not a pointer"
expect_refusal click_on_pointer "ui: the pointer at tag 0 names no canvas"

# The rich style's refusals (step 108): a contradiction or a nonsense
# domain surfaces where it is written, the same rule the diff's
# refusals follow.
expect_refusal crossed_bounds \
  "ui.style: min_width 200.0 sits above the style's max_width 100.0"
expect_refusal zero_aspect \
  "ui.style: the aspect ratio must be above zero, not 0.0"
expect_refusal negative_insets \
  "ui.insets: the left inset cannot be negative"
expect_refusal negative_radius \
  "ui.shadow: the shadow's radius cannot be negative"

# --- the backends' package gates ----------------------------------------
#
# `macos/`, `gtk/` and `browser/` are packages of their own — they carry
# a renderer or a shim the core does not — and each has its own gate
# (T48.8, T48.9, T48.11). Run them here too, so the project keeps one
# entry point. The macOS gate needs a Darwin host and a logged-in
# session; it says so and passes on any other host. The GTK gate needs
# GTK 4 or Docker; it says so and passes with neither. The browser gate
# needs Node >= 22.13 for the bundling step. `harmony/` has no gate of
# its own — the device run is DevEco's — and the calculator's gate builds
# its bundle. `corpus/` is the convergence corpus's gate (T48.12): the
# shared application on the debug backend on every hosted target; the
# macOS, GTK 4 and browser entries are run by their packages' gates
# above. `apps/calculator/` is the first application's gate: the same
# displays from every backend, each through its own entry.
EMO="$EMO" ./macos/check.sh || fail=1
EMO="$EMO" ./gtk/check.sh || fail=1
EMO="$EMO" ./browser/check.sh || fail=1
EMO="$EMO" ./corpus/check.sh || fail=1
EMO="$EMO" ./apps/calculator/check.sh || fail=1
EMO="$EMO" ./apps/chart/check.sh || fail=1

exit $fail
