#!/bin/sh
# Runs one Alcotest suite as N concurrent shards: each child gets
# EMO_TEST_SHARD=i/N and keeps the cases whose suite-wide position is
# i - 1 mod N (Emo_test_support.sharded). The children share the dune
# sandbox; the suites that build an example in place isolate the build
# in a private copy under the child's own scratch, so the shards never
# race on the example tree.
#
#   sharded-test.sh <shards> <command> [args...]
#
# A passing shard's output is held back; a failing one is printed whole
# with its shard number, so a red run names its cases without N streams
# interleaving. With ALCOTEST_VERBOSE=1 (just test-verbose) the suite
# runs unsharded and streams as before — that mode exists to watch one
# case at a time.
set -u

shards=${1:?usage: sharded-test.sh <shards> <command> [args...]}
shift
[ -n "${1:-}" ] || {
  echo "usage: sharded-test.sh <shards> <command> [args...]" >&2
  exit 64
}
case ${ALCOTEST_VERBOSE:-} in
1 | true | yes)
  exec "$@"
  ;;
esac

work=$(mktemp -d "${TMPDIR:-/tmp}/emo-shards.XXXXXX") || exit 1
cleanup() { rm -rf "$work"; }
trap cleanup EXIT INT TERM

i=1
while [ "$i" -le "$shards" ]; do
  (
    EMO_TEST_SHARD="$i/$shards" "$@" >"$work/$i.out" 2>&1
    echo $? >"$work/$i.rc"
  ) &
  i=$((i + 1))
done
wait

status=0
i=1
while [ "$i" -le "$shards" ]; do
  rc=$(cat "$work/$i.rc" 2>/dev/null || echo 1)
  if [ "$rc" -ne 0 ]; then
    echo "sharded-test: shard $i/$shards failed (exit $rc):" >&2
    cat "$work/$i.out" >&2 2>/dev/null || true
    status=1
  fi
  i=$((i + 1))
done
exit "$status"
