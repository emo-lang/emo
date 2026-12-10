#!/bin/sh
# The chart proof's gate: the milestone's application, driven by the
# browser entry beside the corpus that pins it.
#
#   ./check.sh
#
# `emo/ui_chart` is the application — a model, a pure `update`, a pure
# `view` and a pure `subs` that name no platform. `../chart_app_corpus/`
# is the umbrella gate's proof: it steps the chart through a drag, a zoom,
# a crosshair and a tick and pins the debug form on the interpreter and
# all five compiled targets. This gate builds the backend entry here —
# the browser page — so the same application is shown to render where a
# host can drive it.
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

# --- the browser entry ----------------------------------------------------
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
