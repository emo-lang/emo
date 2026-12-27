(* The other backends, re-exported: a wrapped library exposes only its
   eponymous module. *)
module Ts = Emo_ts
module Wasm = Emo_wasm
module Component = Emo_component
module Beam = Emo_beam
module C = Emo_c
module Riscv = Emo_riscv

(* The wasm host (src/emo_codegen/wasm — step 56): `emo run --target
   wasm` writes it beside a temp copy of the artifact, and the golden
   tests run it unchanged. *)
let wasm_host_mjs = Emo_wasm_host_data.wasm_host_mjs
