#!/bin/sh
# The second-engine check: every example that carries a wasm golden is
# compiled to wasm and fed to `wasmtime compile`, whose cranelift
# pipeline validates every byte — the GC type hierarchy, the multi-value
# signatures, the block nesting — against a second independent
# implementation. Node executes the artifacts (the canonical host);
# wasmtime vouches for their shape.
#
# Usage: devtools/wasmtime-smoke.sh   (from the repository root; needs a
# built emo toolchain, Node, and the wasmtime CLI on PATH)
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

EMO="$ROOT/_build/default/src/emo_cli/emo.exe"
REGISTRY="$ROOT/stdlib/registry"
OUT="$ROOT/.emo-build/wasmtime-smoke"
mkdir -p "$OUT"

command -v wasmtime >/dev/null || { echo "wasmtime-smoke: the wasmtime CLI is not on PATH" >&2; exit 69; }

# The wasm golden list, mirrored from test/emo_cli/emo_cli_test.ml —
# the examples a wasm build promises to run.
GOLDENS="hello_world if_expr fib objects field_types length_method
language_tour shop pipeline function_group showcase bit_ops fixed_width
list array_builder map base64_demo csv_demo json_demo yaml_demo
xml_demo toml_demo config_demo
slog_demo sync_demo loops error_matching float_methods string_methods
math_demo math_trig math_inverse_trig branch_var builtin_names
to_string_render typed_calls typed_sigs typed_methods plot_demo png_demo
sql_demo sql_edge atomic_cell crypto_hash crypto_aead crypto_sign
crypto_ecdh file_read bufio_demo os_fs_demo rand_demo uuid_demo"

pass=0
fail=0
for name in $GOLDENS; do
    dir="$ROOT/examples/$name"
    [ -d "$dir" ] || { echo "MISSING  $name"; fail=$((fail + 1)); continue; }
    art="$OUT/$name"
    if (cd "$dir" && EMO_REGISTRY="$REGISTRY" "$EMO" build main.emo \
            --target wasm -o "$art" > /dev/null 2>&1) \
        && wasmtime compile "$art.wasm" -o "$OUT/$name.cwasm" 2> "$OUT/$name.validate.log"
    then
        pass=$((pass + 1))
        echo "ok       $name"
    else
        fail=$((fail + 1))
        echo "FAIL     $name"
        sed -n '1,5p' "$OUT/$name.validate.log" 2>/dev/null || true
    fi
done

echo "wasmtime-smoke: $pass validated, $fail failed"
[ "$fail" -eq 0 ]

# ---- The wasi execution rung (step 85) ----
#
# The --wasi subset (the demos whose output rides pure string ops —
# no floats, no os file calls) builds into a WASI 0.3 command
# component and EXECUTES under wasmtime -S cli, byte-for-byte against
# expected.txt. The list mirrors wasi_goldens in
# test/emo_cli/emo_cli_test.ml.

WASI_GOLDENS="hello_world if_expr fib objects length_method
language_tour shop pipeline function_group showcase bit_ops
array_builder base64_demo csv_demo yaml_demo xml_demo dom_demo
dom_edge template_demo template_edge config_demo slog_demo sync_demo loops
error_matching string_methods branch_var builtin_names
to_string_render typed_sigs png_demo sql_demo sql_edge atomic_cell
crypto_hash crypto_aead crypto_sign crypto_ecdh rand_demo uuid_demo
clock_demo
file_read bufio_demo os_fs_demo field_types fixed_width list map
json_demo toml_demo float_methods math_demo math_trig
math_inverse_trig math_hyperbolic math_complex math_fft math_blas1
math_solve math_special math_elefunt typed_calls typed_methods
plot_demo trace_macro_demo memoize_macro_demo derive_eq_macro_demo
derive_shared_macro_demo"

wpass=0
wfail=0
for name in $WASI_GOLDENS; do
    dir="$ROOT/examples/$name"
    [ -d "$dir" ] || { echo "MISSING  wasi/$name"; wfail=$((wfail + 1)); continue; }
    # the guest root is a scratch directory of its own, not the example's
    # tree directory: a leftover of an earlier run riding the grant would
    # be the demo's own working file, and the demos write-then-read their
    # own files — a fresh root keeps the run hermetic and the tree clean.
    root="$OUT/wasi-roots/$name"
    mkdir -p "$root"
    if (cd "$dir" && EMO_REGISTRY="$REGISTRY" "$EMO" build main.emo \
            --target wasm --wasi > /dev/null 2>&1) \
        && out=$(wasmtime run -S cli \
            -W component-model-more-async-builtins=y --dir "$root"::/ \
            "$dir/main.wasm" 2>/dev/null) \
        && [ "$out" = "$(cat "$dir/expected.txt")" ]
    then
        wpass=$((wpass + 1))
        echo "ok       wasi/$name"
    else
        wfail=$((wfail + 1))
        echo "FAIL     wasi/$name"
    fi
done

echo "wasmtime-smoke: wasi rung $wpass matched, $wfail failed"
[ "$wfail" -eq 0 ]
