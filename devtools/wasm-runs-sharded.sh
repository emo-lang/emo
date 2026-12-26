#!/bin/sh
# The full wasm run corpus, split across parallel shards.
#
#   wasm-runs-sharded.sh <emo> <package-dir> <shards>
#
# The corpus is 83 `.wast` files (25,135 commands) and the ocaml target
# runs it in one process, about a minute. The script copies the package
# into a scratch tree, writes a driver whose corpus part is the trailing
# argument (the driver's one build is shared by every shard), splits the
# list at `.wast` boundaries — a file's instances are its own, so a part
# never begins mid-file — runs the parts concurrently, and prints the
# merged output: every shard's value lines in corpus order and one
# summary line with the counts summed. The diff against
# runs.all.expected.txt is the caller's.
emo=${1:?usage: wasm-runs-sharded.sh <emo> <package-dir> <shards>}
pkg=${2:?usage: wasm-runs-sharded.sh <emo> <package-dir> <shards>}
shards=${3:-8}

# Resolve both before anything changes directory: dune hands the emo
# executable as a path relative to the action's working directory, and
# the driver build runs from its own copy.
abspath() {
  case $1 in
  /*) printf '%s\n' "$1" ;;
  *) printf '%s/%s\n' "$(pwd)" "$1" ;;
  esac
}
emo=$(abspath "$emo")
pkg=$(abspath "$pkg")
corpus="$pkg/testdata/runs.all.txt"
[ -f "$corpus" ] || {
  echo "wasm-runs-sharded: missing $corpus" >&2
  exit 1
}

work=$(mktemp -d "${TMPDIR:-/tmp}/emo-wasm-runs.XXXXXX") || exit 1
cleanup() { rm -rf "$work"; }
trap cleanup EXIT INT TERM

mkdir -p "$work/pkg/internal" "$work/parts" "$work/out"
cp "$pkg"/*.emo "$work/pkg/"
if [ -f "$pkg/package.lock" ]; then cp "$pkg/package.lock" "$work/pkg/"; fi
cp "$pkg"/internal/*.emo "$work/pkg/internal/"

cat > "$work/pkg/runs_shard.emo" <<'EMO'
const args = emo.os_argv()
var path = "testdata/runs.all.txt"
if args.length() > 1 {
  path = args[args.length() - 1]
}
internal.runlist.run(path)
EMO

# Split the list into contiguous parts at `.wast` boundaries, so the
# parts' outputs concatenate back into corpus order. Most files cost a
# fraction of a second; a handful carry the interpreter's slow loops
# (the page-zeroing and call/branch chains), and are weighted so each
# lands in a part of its own instead of piling into the tail. The
# weights are centiseconds measured on a laptop — only their ratios
# matter.
awk -v dir="$work/parts" -v maxn="$shards" '
  function weight(f, n) {
    if (f == "memory_grow.wast") return 2400
    if (f == "memory_copy.wast") return 1300
    if (f == "memory_fill.wast") return 1300
    if (f == "call_indirect.wast") return 550
    if (f == "br_table.wast") return 540
    if (f == "call.wast") return 140
    return (n / 80) + 1
  }
  {
    lines[NR] = $0
    file = $1
    sub(/:.*/, "", file)
    files[NR] = file
    if (!(file in count)) { count[file] = 0; order[++ng] = file }
    count[file]++
  }
  END {
    total = 0
    for (g = 1; g <= ng; g++) total += weight(order[g], count[order[g]])
    target = total / maxn
    if (target < 1) target = 1
    p = 1; load = 0
    for (g = 1; g <= ng; g++) {
      f = order[g]
      w = weight(f, count[f])
      if (load > 0 && load + w > target) { p++; load = 0 }
      part[f] = p
      load += w
    }
    for (i = 1; i <= NR; i++) {
      f = files[i]
      print lines[i] > (dir "/part." part[f] ".txt")
    }
  }
' "$corpus"

# The driver's build chatter would land in the merged output; hold it on
# stderr, where it only matters when the build fails.
if ! (cd "$work/pkg" &&
  EMO_CACHE_DIR="$work/deps-cache" env -u EMO_REGISTRY "$emo" build \
    runs_shard.emo --target ocaml -o "$work/runs_bin") >&2; then
  echo "wasm-runs-sharded: the driver build failed" >&2
  exit 1
fi

k=0
for f in "$work"/parts/part.*.txt; do
  [ -f "$f" ] || continue
  k=$((k + 1))
  (
    "$work/runs_bin" "$f" > "$work/out/$k.out" 2> "$work/out/$k.err"
    echo $? > "$work/out/$k.rc"
  ) &
done
wait

status=0
i=1
while [ "$i" -le "$k" ]; do
  rc=$(cat "$work/out/$i.rc" 2>/dev/null || echo 1)
  if [ "$rc" -ne 0 ]; then
    echo "wasm-runs-sharded: shard $i exited $rc" >&2
    cat "$work/out/$i.err" >&2 2>/dev/null || true
    status=1
  fi
  i=$((i + 1))
done

# Merge: each shard's output is its value lines and its one summary
# line. The summary is last: print everything before it in part order,
# sum the counts, and print one summary at the end. `println` renders a
# String in the debug form, so the summary (and every value line) is
# quoted; the merged summary keeps that form to match the golden. A
# shard missing its summary (a crash with exit 0) prints all its lines
# and fails.
merged=$(awk -v nshards="$k" '
  BEGIN { claimed = 0; pending = 0; failed = 0; ok = 1; f = 0 }
  FNR == 1 { f++; lines[f] = 0 }
  { text[f, ++lines[f]] = $0 }
  function unquote(s) {
    if (s ~ /^".*"$/) return substr(s, 2, length(s) - 2)
    return s
  }
  END {
    if (f != nshards) ok = 0
    for (i = 1; i <= f; i++) {
      n = lines[i]
      if (n == 0) { ok = 0; continue }
      last = text[i, n]
      body = unquote(last)
      if (body ~ /^claimed [0-9]+, pending [0-9]+, failed [0-9]+$/) {
        split(body, w, " ")
        claimed += w[2]; pending += w[4]; failed += w[6]
        for (j = 1; j < n; j++) print text[i, j]
      } else {
        ok = 0
        for (j = 1; j <= n; j++) print text[i, j]
      }
    }
    print "\"claimed " claimed ", pending " pending ", failed " failed "\""
    if (!ok) exit 1
  }
' "$work"/out/*.out)
merge_rc=$?
printf '%s\n' "$merged"
if [ "$merge_rc" -ne 0 ]; then
  echo "wasm-runs-sharded: a shard printed no summary" >&2
  status=1
fi
exit "$status"
