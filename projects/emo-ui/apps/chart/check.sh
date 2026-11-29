#!/bin/sh
# The chart proof's gate: the milestone's application, driven by every
# backend entry beside the corpus that pins it.
#
#   ./check.sh
#
# `emo/ui_chart` is the application — a model, a pure `update`, a pure
# `view` and a pure `subs` that name no platform. `../chart_app_corpus/`
# is the umbrella gate's proof: it steps the chart through a drag, a zoom,
# a crosshair and a tick and pins the debug form and the SVG on the
# interpreter and all five compiled targets. This gate builds each
# backend entry here — server-rendered, terminal and browser — and runs
# the pure ones, so the same application is shown to render on the
# backends a host can drive.
#
# The browser entry needs Node >= 22.13 to bundle; where Node is missing
# the page leg says so and is skipped.
#
# Usage: ./check.sh

set -e
cd "$(dirname "$0")"
EMO=${EMO:-../../../../_build/default/src/emo_cli/emo.exe}
case "$EMO" in /*) ;; *) EMO="$PWD/$EMO" ;; esac
ROOT=$(cd ../../../.. && pwd)
STAGE=$ROOT/scripts/stage-registry.sh

mkdir -p .emo-build/check
OUT=$PWD/.emo-build/check/out
fail=0

expect() {
  if [ "$1" = "$3" ]; then
    printf 'ok   %s\n' "$2"
  else
    printf 'FAIL %s: expected [%s], got [%s]\n' "$2" "$1" "$3" >&2
    fail=1
  fi
}

have_node() {
  command -v node >/dev/null 2>&1 &&
    node -e 'require("node:module").stripTypeScriptTypes' >/dev/null 2>&1
}

sum=$(cd ../.. && cat package.emo ui.emo scene.emo debug.emo widgets.emo \
  | cksum | awk '{print $1}')
REG=$PWD/.emo-build/registry-$sum
"$STAGE" "$REG"

build() {
  ( cd "$1" && EMO_REGISTRY="$REG" "$EMO" build main.emo --target "$3" \
      -o "$4" ) >"$OUT.log" 2>&1
}

# --- the server-rendered entry -------------------------------------------
#
# `ssr/` prints the whole page at `mount`; the first frame is the model's
# `describe` line and the SVG. It runs on the interpreter and every hosted
# target, so its bytes are pinned to the interpreter's.

S=$PWD/ssr
SOUT=$PWD/.emo-build/check/ssr
mkdir -p "$SOUT"
( cd "$S" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$SOUT/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the server-rendered entry runs on the interpreter" "$rc"
got=$(grep -c "describe\|<svg" "$SOUT/interp.txt" || true)
# The page carries the SVG and the chart's text; the canvas is inline SVG.
got=$(grep -o -m1 "<svg" "$SOUT/interp.txt" || true)
expect "<svg" "and the page carries the chart's canvas as SVG" "$got"

for t in ocaml c typescript beam; do
  mkdir -p "$SOUT/$t"
  build "$S" main.emo "$t" "$SOUT/$t/out" && rc=0 || rc=$?
  expect 0 "the server-rendered entry builds for $t" "$rc"
  case $t in
    ocaml|c)    "$SOUT/$t/out" >"$SOUT/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$SOUT/$t/out.ts" >"$SOUT/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    beam)       erl -noshell -pa "$SOUT/$t" \
                  -eval 'out:main(), erlang:halt(0).' >"$SOUT/$t.txt" 2>&1 \
                  && rc=0 || rc=$? ;;
  esac
  expect 0 "the server-rendered entry exits 0 on $t" "$rc"
  if cmp -s "$SOUT/interp.txt" "$SOUT/$t.txt"; then
    printf 'ok   %s\n' "the page's bytes on $t are the interpreter's"
  else
    printf 'FAIL %s: the page on %s differs from the interpreter\n' \
      "$t" "$t" >&2
    diff "$SOUT/interp.txt" "$SOUT/$t.txt" >&2 || true
    fail=1
  fi
done

# --- the terminal entry --------------------------------------------------
#
# `tui/` paints the chart as a cell screen; the interpreter's bytes are
# pinned and every target that writes stdout must match.

T=$PWD/tui
TOUT=$PWD/.emo-build/check/tui
mkdir -p "$TOUT"
( cd "$T" && EMO_REGISTRY="$REG" "$EMO" run main.emo ) >"$TOUT/interp.txt" \
  2>&1 && rc=0 || rc=$?
expect 0 "the terminal entry runs on the interpreter" "$rc"
for t in ocaml c typescript; do
  mkdir -p "$TOUT/$t"
  build "$T" main.emo "$t" "$TOUT/$t/out" && rc=0 || rc=$?
  expect 0 "the terminal entry builds for $t" "$rc"
  case $t in
    ocaml|c)    "$TOUT/$t/out" >"$TOUT/$t.txt" 2>&1 && rc=0 || rc=$? ;;
    typescript) node "$TOUT/$t/out.ts" >"$TOUT/$t.txt" 2>&1 && rc=0 || rc=$? ;;
  esac
  expect 0 "the terminal entry exits 0 on $t" "$rc"
  if cmp -s "$TOUT/interp.txt" "$TOUT/$t.txt"; then
    printf 'ok   %s\n' "the screen on $t is the interpreter's"
  else
    printf 'FAIL the screen on %s differs from the interpreter\n' "$t" >&2
    fail=1
  fi
done

# --- the browser entry ---------------------------------------------------
#
# The DOM backend's `run` returns; the entry is a page bundle. Where Node
# is missing the bundling step cannot run, so the leg says so and stops.

B=$PWD/browser
BOUT=$PWD/.emo-build/check/browser
mkdir -p "$BOUT"
if have_node; then
  build "$B" main.emo browser "$BOUT/out" && rc=0 || rc=$?
  expect 0 "the browser entry builds" "$rc"
  if [ -f "$BOUT/out.js" ]; then
    printf 'ok   %s\n' "and the bundle exists"
  else
    printf 'FAIL the bundle was not written\n' >&2
    fail=1
  fi
else
  printf 'skip the browser entry: Node >= 22.13 is missing\n'
fi

exit $fail
