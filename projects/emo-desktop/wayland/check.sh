#!/bin/sh
# The face's gate (emo-desktop M20): the wayland demo rides the fb
# gate's staged-registry pattern — the emo-ui core and the fb
# packages staged from source beside the stdlib's wayland/net/os —
# and the demo builds on the c target.
#
# Usage: ./check.sh

set -e
cd "$(dirname "$0")"
EMO=${EMO:-../../../_build/default/src/emo_cli/emo.exe}
case "$EMO" in /*) ;; *) EMO="$PWD/$EMO" ;; esac

STAGE=$(cd ../../.. && pwd)/scripts/stage-registry.sh

mkdir -p .emo-build
REG=$(mktemp -d "$PWD/.emo-build/registry.XXXXXX")
"$STAGE" "$REG"

# EMO_REGISTRY names the one registry a build resolves from, and the
# staged tree carries the family packages and the whole stdlib. The
# lock rides beside the manifest.
EMO_REGISTRY="$REG" "$EMO" deps resolve >/dev/null
EMO_REGISTRY="$REG" "$EMO" check main.emo
echo "the face type-checks"
