#!/bin/sh
# Runs INSIDE the emo-release builder VM (see release-builder.yaml): the
# complete test suite — `just test-full`'s five legs (the fast `just
# test-fast` gate plus the minute-level opt-in gates and the full EmoOS
# smoke) — against the source as mounted from the host. EMO_TEST_SRC is
# the repository (read-only mount) and EMO_TEST_OUT a writable directory
# inside the VM; the tree is copied to OUT/src with the build outputs
# left behind, because the host mount is read-only.
#
# Needs the tools devtools/provision-linux-builder.sh installs: the
# release set (OCaml switch, node) plus erlc for the beam legs and
# qemu-system-riscv64 with the riscv64 cross gcc for the metal legs.
set -e
src=${EMO_TEST_SRC:?EMO_TEST_SRC}
out=${EMO_TEST_OUT:?EMO_TEST_OUT}
if [ ! -d "$src" ]; then
  echo "test-full-linux.sh: $src is not readable inside the VM — the builder must mount the host home" >&2
  exit 65
fi

build=$out/src
mkdir -p "$build"
cd "$src"
tar -cf - --exclude=./_build --exclude=./dist --exclude=./.git \
  --exclude='*/.emo-build' --exclude='*/_build' \
  --exclude=./editors/zed/target --exclude='*/node_modules' . |
  (cd "$build" && tar -xf -)
cd "$build"

# No EMO_CC here: the variable names the hosted c target's compiler too,
# and exporting it handed every hosted c build in the suite the riscv64
# cross compiler, which has no hosted libc headers (pid_render's c build
# died at `inttypes.h`; the emo_os suite's own pid_render case died the
# same way when the leg carried the variable). The hosted c target takes
# the system cc, the riscv64 target drives the cross binutils directly,
# and only @emo_os's musl-port builds compile C with the cross compiler
# — c/build.sh reads EMO_CROSS_CC ahead of EMO_CC, so that leg carries
# the cross compiler under the name only the port builds consult.
#
# A hard ceiling per leg: a hung suite must fail the run, not stall it.
echo "test-full-vm: leg 1/5 — dune test"
timeout 2700 opam exec -- dune test --stop-on-first-error
echo "test-full-vm: leg 2/5 — @beam"
timeout 2700 opam exec -- dune build --stop-on-first-error @beam
echo "test-full-vm: leg 3/5 — @bootstrap @ts_golden"
timeout 2700 opam exec -- dune build --stop-on-first-error @bootstrap @ts_golden
echo "test-full-vm: leg 4/5 — @wasm_spec @wasm_runs"
timeout 2700 opam exec -- dune build --stop-on-first-error @wasm_spec @wasm_runs
echo "test-full-vm: leg 5/5 — @emo_os"
EMO_CROSS_CC=riscv64-unknown-elf-gcc timeout 2700 opam exec -- dune build --stop-on-first-error @emo_os
echo "test-full-vm: all five legs green"
