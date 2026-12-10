#!/bin/sh
# The `ui_tui_term` package's gate: the real terminal's input path,
# pinned through a pipe.
#
#   ./check.sh
#
# `term` is a c-target package, so this gate builds for c only. Its
# probe is the interactive path driven without a terminal: the gate
# feeds SGR mouse reports and key bytes into stdin, the input decodes
# the same bytes a terminal sends (raw mode refuses on a pipe and the
# input keeps reading), and the frames the backend paints — the click
# through the hit table, the typing on the focused field, the wheel on
# the scroll — are the run's stdout, compared byte for byte.
#
# Usage: ./check.sh

set -e
cd "$(dirname "$0")"
EMO=${EMO:-../../../../_build/default/src/emo_cli/emo.exe}
case "$EMO" in /*) ;; *) EMO="$PWD/$EMO" ;; esac
STAGE=$(cd ../../../.. && pwd)/scripts/stage-registry.sh

UP=$(cd .. && pwd)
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

# --- the registry: the family packages and the standard library --------
REG=${REG:-/Users/$(whoami)/.local/emo-registry}
"$STAGE" "$REG"

# --- the package type-checks, and builds for c --------------------------

EMO_REGISTRY="$REG" "$EMO" check ui_tui_term.emo >/dev/null 2>&1 && rc=0 || rc=$?
expect 0 "the input source type-checks" "$rc"

EMO_REGISTRY="$REG" "$EMO" build ui_tui_term.emo --target c -o "$OUT" \
  >"$OUT.log" 2>&1 && rc=0 || rc=$?
expect 0 "the input source builds for c" "$rc"

# --- the probe: the real path, driven through a pipe --------------------

cd probe
EMO_REGISTRY="$REG" "$EMO" build main.emo --target c \
  -o ../.emo-build/check/probe >"$OUT.log" 2>&1 && rc=0 || rc=$?
expect 0 "the probe builds for c" "$rc"

"$PWD/../.emo-build/check/probe" < feed.bin \
  >../.emo-build/check/probe-out.txt 2>"$OUT.probe.err" && rc=0 || rc=$?
expect 0 "the probe exits 0" "$rc"
if cmp -s expected.txt ../.emo-build/check/probe-out.txt; then
  printf 'ok   %s\n' "the real path's frames are the pinned bytes"
else
  printf 'FAIL the real path'"'"'s frames differ\n' >&2
  diff expected.txt ../.emo-build/check/probe-out.txt >&2 || true
  fail=1
fi

exit $fail
