#!/bin/sh
# Runs the benchmark set against the compiled binaries and records the
# numbers in benchmarks/results.md.
#
# Usage: benchmarks/run.sh   (from the repository root; requires a built
# emo toolchain — `dune build` — plus curl, cc, and ocamlfind)
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

EMO="$ROOT/_build/default/src/emo_cli/emo.exe"
REGISTRY="$ROOT/stdlib/registry"
RESULTS="$ROOT/benchmarks/results.md"
BLD="$ROOT/benchmarks/baselines/build"
DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# build_c <dir> — the c target: emit C, compiled by the system cc into
# a standalone binary with no OCaml runtime.
build_c() {
    dir=$1
    (cd "benchmarks/$dir" && EMO_REGISTRY="$REGISTRY" \
        "$EMO" build main.emo --target c -o "$ROOT/benchmarks/$dir/main.c-bin" \
        > /dev/null)
}

# build_wasm <dir> — the wasm target: a WasmGC module run by Node.
build_wasm() {
    dir=$1
    (cd "benchmarks/$dir" && EMO_REGISTRY="$REGISTRY" \
        "$EMO" build main.emo --target wasm \
        -o "$ROOT/benchmarks/$dir/main.wasm-art.wasm" > /dev/null)
}

# wasm_ms <dir> — module execution alone: the driver compiles once and
# times fresh instantiations (node's startup and the compile excluded),
# the mean of 3 timed runs after one warmup.
wasm_ms() {
    node "$ROOT/benchmarks/wasm_driver.mjs" "$ROOT/benchmarks/$1/main.wasm-art.wasm" 2>&1 1>/dev/null
}

# time_ms <command...> — milliseconds per run over 3 timed runs (one
# warmup, excluded). A single python process does the timing, so python's
# own startup is not charged to short benchmarks.
time_ms() {
    python3 - "$@" <<'PY'
import subprocess, sys, time
cmd = sys.argv[1:]
run = lambda: subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
run()  # warmup
runs = 3
t = time.perf_counter()
for _ in range(runs):
    run()
print(int((time.perf_counter() - t) * 1000 / runs))
PY
}

# interp_ms <dir> — interpreter time, ms per run over 3 timed runs (one
# warmup, excluded).
interp_ms() {
    python3 - "$EMO" "$REGISTRY" "benchmarks/$1" <<'PY'
import os, subprocess, sys, time
emo, registry, cwd = sys.argv[1:4]
env = dict(os.environ, EMO_REGISTRY=registry)
cmd = [emo, "run", "main.emo"]
run = lambda: subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
run()  # warmup
runs = 3
t = time.perf_counter()
for _ in range(runs):
    run()
print(int((time.perf_counter() - t) * 1000 / runs))
PY
}

row() {
    printf '| %s | %s | %s |\n' "$1" "$2" "$3" >> "$RESULTS"
}

# --- reference baselines: the same work in C and plain OCaml ---
mkdir -p "$BLD"
cc -O3 benchmarks/baselines/tail_loop.c  -o "$BLD/tail_loop_c"
cc -O3 benchmarks/baselines/sqrt_loop.c  -o "$BLD/sqrt_loop_c" -lm
cc -O3 benchmarks/baselines/bytes_scan.c -o "$BLD/bytes_scan_c"
for src in tail_loop fib bytes_scan; do
    cp "benchmarks/baselines/$src.ml" "$BLD/$src.ml"
    (cd "$BLD" && ocamlfind ocamlopt "$src.ml" -o "${src}_ml" > /dev/null)
done

echo "# Benchmark results" > "$RESULTS"
echo "" >> "$RESULTS"
echo "Recorded $DATE by benchmarks/run.sh (native builds via \`emo build -t c\`)." >> "$RESULTS"
echo "Baselines do the same work with \`cc -O3\` and plain \`ocamlopt\`." >> "$RESULTS"
echo "The wasm rows run under Node's WasmGC — module execution only, node's own startup and the compile excluded (benchmarks/wasm_driver.mjs)." >> "$RESULTS"
echo "" >> "$RESULTS"
echo "| benchmark | metric | value |" >> "$RESULTS"
echo "| --- | --- | --- |" >> "$RESULTS"

# --- fib(30): the plain-OCaml baseline and every compiled target ---
build_c fib
row "fib(30)" "ms per run, c target (emo build --target c)" "$(time_ms "$ROOT/benchmarks/fib/main.c-bin")"
row "fib(30)" "ms per run, interpreter (emo run)" "$(interp_ms fib)"
row "fib(30)" "ms per run, plain OCaml baseline" "$(time_ms "$BLD/fib_ml")"
build_wasm fib
row "fib(30)" "ms per run, wasm target (Node WasmGC)" "$(wasm_ms fib)"

# --- tail-recursive loop: the language's only iteration idiom ---
build_c loops_tail
row "tail loop 10M" "ms per run, c target (emo build --target c)" "$(time_ms "$ROOT/benchmarks/loops_tail/main.c-bin")"
row "tail loop 10M" "ms per run, interpreter (emo run)" "$(interp_ms loops_tail)"
row "tail loop 10M" "ms per run, plain OCaml baseline" "$(time_ms "$BLD/tail_loop_ml")"
row "tail loop 10M" "ms per run, C baseline" "$(time_ms "$BLD/tail_loop_c")"
build_wasm loops_tail
row "tail loop 10M" "ms per run, wasm target (Node WasmGC)" "$(wasm_ms loops_tail)"

# --- plain for-loop: the iteration statement ---
build_c plain_loop
row "plain loop 10M" "ms per run, c target (emo build --target c)" "$(time_ms "$ROOT/benchmarks/plain_loop/main.c-bin")"
row "plain loop 10M" "ms per run, interpreter (emo run)" "$(interp_ms plain_loop)"
build_wasm plain_loop
row "plain loop 10M" "ms per run, wasm target (Node WasmGC)" "$(wasm_ms plain_loop)"

# --- foreign call overhead: 10M C sqrt calls through `foreign def` ---
build_c ffi_call
row "ffi sqrt 10M" "ms per run, c target (direct C ABI)" "$(time_ms "$ROOT/benchmarks/ffi_call/main.c-bin")"
row "ffi sqrt 10M" "ms per run, C baseline" "$(time_ms "$BLD/sqrt_loop_c")"

# --- Bytes read throughput: 20M bounds-checked reads ---
build_c bytes_scan
row "bytes get 20M" "ms per run, c target (emo build --target c)" "$(time_ms "$ROOT/benchmarks/bytes_scan/main.c-bin")"
row "bytes get 20M" "ms per run, plain OCaml baseline" "$(time_ms "$BLD/bytes_scan_ml")"
row "bytes get 20M" "ms per run, C baseline" "$(time_ms "$BLD/bytes_scan_c")"
build_wasm bytes_scan
row "bytes get 20M" "ms per run, wasm target (Node WasmGC)" "$(wasm_ms bytes_scan)"

# --- ping-pong: 40k messages between processes ---
build_c ping_pong
row "ping-pong 40k msgs" "wall ms, c target" "$(time_ms "$ROOT/benchmarks/ping_pong/main.c-bin")"

# --- json-ish scan ---
build_c json_parse
row "json-ish scan" "wall ms, c target" "$(time_ms "$ROOT/benchmarks/json_parse/main.c-bin")"
build_wasm json_parse
row "json-ish scan" "wall ms, wasm target (Node WasmGC)" "$(wasm_ms json_parse)"

# --- http echo: requests per second over loopback ---
build_c http_echo
"$ROOT/benchmarks/http_echo/main.c-bin" > /tmp/emo-bench-port &
SERVER=$!
sleep 1
port=$(cat /tmp/emo-bench-port)
reqs=200
http_start=$(python3 -c 'import time; print(time.time_ns())')
i=0
while [ $i -lt $reqs ]; do
    curl -s "http://127.0.0.1:$port/" > /dev/null
    i=$((i + 1))
done
http_end=$(python3 -c 'import time; print(time.time_ns())')
http_ms=$(( (http_end - http_start) / 1000000 ))
rps=$(( reqs * 1000 / (http_ms + 1) ))
kill $SERVER 2>/dev/null || true
row "http echo" "req/s, c target ($reqs requests in ${http_ms}ms)" "$rps"

echo "" >> "$RESULTS"
echo "Recorded into $RESULTS" >&2
