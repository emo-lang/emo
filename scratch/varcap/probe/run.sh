#!/bin/bash
# Runs a var-capture probe on the interpreter (the reference) and on the
# named target, then diffs the answers byte for byte.
#   usage: run.sh TARGET FILE
#     (target: beam | c | ocaml | typescript | wasm | riscv64)
#
# The ocaml leg needs the opam switch that carries `ssl` on PATH
# (OPAM_SWITCH_PREFIX=~/.opam/<switch>); `emo build` names the missing
# toolchain otherwise.
set -u
cd "$(dirname "$0")" || exit 1
EMO=../../../_build/default/src/emo_cli/emo.exe
target=$1
file=$2
stem=${file%.emo}
metal_filter="grep -v -e '^Boot HART' -e '^built ' -e '^\$' -e '^|' -e '^ ' -e '^_' \
  -e Platform -e Firmware -e Domain -e SBI"
ref=$("$EMO" run "$file" 2>/dev/null | grep -v '^built ')
case $target in
  beam) out=$("$EMO" run --target beam "$file" 2>/dev/null | grep -v '^built ') ;;
  wasm) out=$("$EMO" run --target wasm "$file" 2>/dev/null | grep -v '^built ') ;;
  riscv64)
    out=$(timeout 120 "$EMO" run --target riscv64 "$file" 2>/dev/null \
      | tr -d '\r' | eval "$metal_filter") ;;
  c)
    "$EMO" build --target c "$file" >/dev/null 2>&1 || { echo "build failed"; exit 1; }
    out=$(./"$stem" 2>/dev/null)
    ;;
  ocaml)
    "$EMO" build --target ocaml -o "$stem.ocaml" "$file" >/dev/null 2>&1 \
      || { echo "build failed"; exit 1; }
    out=$(./"$stem.ocaml" 2>/dev/null)
    ;;
  typescript)
    "$EMO" build --target typescript "$file" >/dev/null 2>&1 || { echo "build failed"; exit 1; }
    out=$(node "$stem.ts" 2>/dev/null)
    ;;
  *) echo "unknown target $target"; exit 1 ;;
esac
if [ "$ref" = "$out" ]; then
  printf 'ok    %-10s %-22s %s\n' "$target" "$(basename "$file")" "$(echo "$ref" | tr '\n' ' ')"
else
  printf 'FAIL  %-10s %-22s\n  interp:    %s\n  %-10s %s\n' "$target" "$(basename "$file")" \
    "$(echo "$ref" | tr '\n' ' ')" "$target" "$(echo "$out" | tr '\n' ' ')"
  exit 1
fi
