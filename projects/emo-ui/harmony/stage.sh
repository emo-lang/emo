#!/bin/sh
# The harmony target's bridge to the DevEco probe project: build the
# calculator's bundle, copy it beside the probe's page, and optionally
# assemble the HAP.
#
#   projects/emo-ui/harmony/stage.sh [--hap]
#
# EMO picks the compiler (default: the tree's own build), PROBE the
# probe project (default: ~/DevEcoStudioProjects/emo-calculator-probe).
# The device run itself is DevEco Studio's Run or `hdc install`; the
# emulator does not start on macOS 27, so a real device is the way.

set -e

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
EMO=${EMO:-$ROOT/_build/default/src/emo_cli/emo.exe}
PROBE=${PROBE:-$HOME/DevEcoStudioProjects/emo-calculator-probe}
HERE=$(cd "$(dirname "$0")" && pwd)
APP=$HERE/../apps/calculator/harmony

[ -x "$EMO" ] || { echo "stage.sh: build the compiler first (dune build)" >&2; exit 64; }
[ -d "$PROBE" ] || { echo "stage.sh: the probe project is missing at $PROBE" >&2; exit 64; }

REG=$ROOT/.emo-build/registry-harmony-v1
"$ROOT/scripts/stage-registry.sh" "$REG"

cd "$APP"
EMO_REGISTRY="$REG" "$EMO" build main.emo --target harmony -o .emo-build/out
mkdir -p "$PROBE/entry/src/main/ets/emoruntime"
cp .emo-build/out.ts "$PROBE/entry/src/main/ets/emoruntime/emo_app.ts"
echo "staged $(wc -c < "$PROBE/entry/src/main/ets/emoruntime/emo_app.ts" | tr -d ' ') bytes into $PROBE"

if [ "$1" = "--hap" ]; then
  NODE_HOME=/Applications/DevEco-Studio.app/Contents/tools/node
  export NODE_HOME
  export PATH="$NODE_HOME/bin:$PATH"
  export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
  (cd "$PROBE" && /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw \
    --mode module -p module=entry@default -p product=default assembleHap \
    --no-daemon)
fi
