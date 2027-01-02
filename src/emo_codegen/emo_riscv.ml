(* The riscv64 target: emit RV64 assembly text for the GNU cross
   binutils to assemble and link into one freestanding ELF
   (plan/step-19-riscv64.md). Boot profile A: under
   `qemu-system-riscv64 -machine virt`, OpenSBI enters the payload at
   0x80200000 in S-mode with a0 = hart id and a1 = the DTB pointer, and
   the legacy ecalls (a7 = 1 console putchar, a7 = 8 shutdown) are the
   runtime's whole IO — the console one only until a kernel package's
   boot stub parks a driver entry in `emo_console_hook` (EmoOS T3.5);
   the shutdown ecall stays for every image, and the kernel profile's
   refusal (`emo_fail`) writes the virt machine's test finisher first,
   so a failed run ends QEMU with a failing exit status.

   The value model (T19.2/T19.3): a dynamic value is one tagged machine
   word. Heap pointers carry their kind in bits 4:1 (bit 0 clear) — 0
   Int64 cell, 1 Float64 cell, 2 String, 3 Tuple, 4 Array, 5 Box,
   6 Closure, 7 Instance, 8 Atomic, 9 Pid, 10 Bytes, 11 ArrayBuilder —
   so every block is 32-byte aligned
   and the five low bits are free; every block is [header word][payload],
   the header naming the payload size for a future precise GC:

     Int64/Float64  [header][bits]
     String         [header][length][bytes padded to 8]
     Bytes          [header][length][bytes padded to 8] (mutable, kind 10)
     Tuple/Array    [header][length][elements...]
     Box/Atomic     [header][value]
     Closure        [header][code][captures...]
     Instance       [header][struct id][fields...]
     ArrayBuilder   [header][size, raw][backing Array word][mark] (kind 11)

  Bool, Char, Byte, and enum members are immediates (bit 0 set; kind in
  bits 3:1: 0 Bool, 1 Char, 2 Enum — enum members carry a program-wide
  member id above bit 3 — 3 Byte, the eight bits in bits 11:4), so an
  immediate is never a valid pointer.
   Int64/Float64 are boxed: the decided wrap-around semantics need all
   2⁶⁴ bit patterns — a numeric literal is a static read-only cell in
   .rodata, so the heap holds computed values only. Equality is content
   equality (emo_eq_deep).
   Method dispatch: a struct-typed receiver calls its mangled method
   directly; an interface-typed receiver goes through a static
   per-interface table indexed by struct id; `is` compares struct ids or
   probes the table. The heap is a bump allocator over a fixed .bss
   region; exhaustion is a loud runtime failure.

   Correctness first: every local lives in a stack slot (the wasm
   target's implicit stack machine), the psABI is the internal calling
   convention (a closure's record rides in t0), and a call in return
   position lowers to `tail`/`jalr x0` after restoring sp — the
   guaranteed tail call. Expression temporaries are depth-indexed
   slots; field access always untags first (andi -32).

   The typed calling convention (EmoOS T2.1, Stage B's first half): a
   top-level def whose signature is fully typed takes raw-register
   params and results — Int64 as the raw payload in the integer bank
   (a0–a7), Float64 as the raw bits in the float bank (fa0–fa7), every
   other type the tagged word both conventions share — while bodies
   still emit dynamic, so boxing adapters stand at every
   typed↔dynamic boundary: the callee's entry boxes its raw params
   into cells, its exit unboxes the tagged result, and a call site
   unboxes its Int64/Float64 args and boxes a raw result back.
   Methods, constructors, and closures keep the dynamic convention —
   the runtime's name dispatch passes tagged words and cannot know a
   signature. T2.2's typed bodies are what melt the adapters away
   until a value truly escapes. *)

(* ---- The typed calling convention (EmoOS T2.1) ----

   The register structs a signature maps onto, and the conventions'
   agreement rule: only Int64 and Float64 change representation across
   the boundary — every other statically known type is the tagged word
   the dynamic convention already passes. *)

type param_kind =
  | P_int64 (* the raw payload, integer bank a0.. *)
  | P_float64 (* the raw double bits, float bank fa0.. *)
  | P_word (* the tagged word both conventions share, integer bank *)

type result_kind =
  | R_int64 (* the raw payload in a0 *)
  | R_float64 (* the raw double bits in fa0 *)
  | R_word (* the tagged word in a0 — the dynamic convention's result *)
  | R_void (* nothing *)

type conv = { cparams : param_kind list; cresult : result_kind }

let dynamic_conv (n : int) : conv =
  { cparams = List.init n (fun _ -> P_word); cresult = R_word }

(* A def qualifies when the checker pinned every parameter type and the
   result; an Unknown anywhere keeps the dynamic convention. *)
let conv_of (f : Emo_ir.func) : conv option =
  if f.Emo_ir.fforeign <> None then None
  else if
    List.exists (fun (_, t) -> t = Emo_check.Unknown) f.Emo_ir.fparams
    || f.Emo_ir.fresult = Emo_check.Unknown
  then None
  else
    Some
      {
        cparams =
          List.map
            (fun (_, t) ->
              match t with
              | Emo_check.Int64 -> P_int64
              | Emo_check.Float64 -> P_float64
              | _ -> P_word)
            f.Emo_ir.fparams;
        cresult =
          (match f.Emo_ir.fresult with
          | Emo_check.Int64 -> R_int64
          | Emo_check.Float64 -> R_float64
          | Emo_check.Void -> R_void
          | _ -> R_word);
      }

(* The kinds an interface's declared signature spells (T8.26): the
   receiver rides first as a word, the declared parameters and result
   follow conv_of's own rule. The vtable's slots and every interface
   call site share this one convention; an implementation whose own
   convention differs gets a per-slot adapter. *)
let declared_conv (params : (string * Emo_check.t) list) (result : Emo_check.t)
    : conv =
  {
    cparams =
      P_word
      :: List.map
           (fun (_, t) ->
             match t with
             | Emo_check.Int64 -> P_int64
             | Emo_check.Float64 -> P_float64
             | _ -> P_word)
           params;
    cresult =
      (match result with
      | Emo_check.Int64 -> R_int64
      | Emo_check.Float64 -> R_float64
      | Emo_check.Void -> R_void
      | _ -> R_word);
  }

(* Each parameter's bank register: the integer bank counts the
   non-float parameters, the float bank the Float64 ones, each from
   zero — the psABI's two independent banks. *)
let bank_assign (kinds : param_kind list) : (param_kind * int) list =
  let rec go kinds i f acc =
    match kinds with
    | [] -> List.rev acc
    | k :: rest ->
        let acc = (k, if k = P_float64 then f else i) :: acc in
        go rest
          (if k = P_float64 then i else i + 1)
          (if k = P_float64 then f + 1 else f)
          acc
  in
  go kinds 0 0 []

(* A tail call may replace this function's return only when the
   callee's result representation is the one this function's own
   caller expects; Void and the tagged word agree because nobody
   reads the register. *)
let result_compatible (a : result_kind) (b : result_kind) : bool =
  a = b || (a = R_word && b = R_void) || (a = R_void && b = R_word)

type frame = {
  fbuf : Buffer.t;
  mutable slots : (string * int) list; (* name -> slot index *)
  mutable named : int; (* the named slot count, fixed by the pre-pass *)
  mutable temps : int; (* the temp slot count (the expression-depth bound) *)
  ret : string; (* the epilogue label *)
  mutable size : int; (* the frame size in bytes *)
  fconv : conv; (* this function's calling convention (T2.1) *)
  mutable raw : (string * Emo_check.t) list;
      (* in a native body (T2.2): the locals whose slots hold raw
         Int64/Float64 payloads instead of tagged cells — typed params
         and numeric-typed bindings; a pattern binding holds the tagged
         scrutinee word and drops any name it rebinds *)
  mutable pool : int;
      (* the frame pool's item ceiling (T8.7's pool): the births that
         push between two drains, the maximum the emission-order walk
         finds; zero means no pool area at all *)
  fname : string; (* this function's own IR name — the self-tail's test *)
  mutable sregs : (string * int) list;
      (* the loop's hot raw Int64 locals in the callee-saved s6..s11
         seats (feat/modern-desktop): name -> seat index, the prologue
         saves and re-seats, the reads and the stores go direct *)
  body_start : string; (* the label past the prologue: the rebind's home *)
}

type struct_info = {
  cls_display : string;
  cls_id : int;
  cls_fields : string list; (* in init-assignment order *)
  cls_methods : (string * string) list; (* display name -> mangled fname *)
}

(* What a spawned process runs (T3.3): a def — mangled name and its
   calling convention, so the thunk hands over the psABI registers —
   or a closure value, the spawn's first argument, called like any
   first-struct block. *)
type spawn_callee =
  | Spawn_def of string * conv
  | Spawn_closure of int (* the argument count after the closure word *)

type env = {
  buf : Buffer.t;
  mutable fresh : int; (* the string-literal counter *)
  mutable strs : (string * string) list; (* label, bytes — newest first *)
  mutable str_cells : (string * string) list;
      (* the String literal cells: bytes, label — newest first; one
         static read-only String block per distinct literal *)
  mutable cells : (int64 * int * string) list;
      (* the numeric literal cells: bits, tag, label — newest first; one
         static read-only cell per distinct literal *)
  mutable arr_blobs : (string * string array) list;
      (* the constant arrays' pointer blobs: label, cell labels — newest
         first; one static word per element, the tagged cell its
         literal already has *)
  mutable labels : int; (* the fresh-label counter *)
  mutable cur : frame option;
  mutable fstruct : string option; (* the struct whose method is emitting *)
  mutable deferred :
    (string
    * (string * Emo_check.t) list
    * string list
    * string list
    * Emo_ir.stmt list)
    list;
  (* closure bodies queued for emission: label, params, capture names,
     the captures that are shared cells, body *)
  structs : (string * struct_info) list; (* display name -> info *)
  ifaces : (string * (string * int) list) list; (* display -> method/arity *)
  mutable enums : ((string * string) * int) list; (* (enum, member) -> id *)
  mutable loops : (string * string * int) list;
      (* each enclosing loop's (exit label, continue label, owned mark),
         innermost first: break jumps to the exit, continue to the head
         — or to the post label, on a `for`, so the post runs first —
         and both release what the loop's body bound before jumping *)
  fforeigns : string list;
      (* `foreign def` names: the binding is skipped, a call refuses *)
  fsigs : (string * conv) list;
      (* mangled def name -> its typed calling convention; a name absent
         here (a constructor, a closure, a dynamic-signature def) uses
         the dynamic convention (T2.1) — the typed methods joined it
         with T8.26 *)
  mfuncs : (string * Emo_ir.func) list;
      (* mangled method name -> its IR record (T8.26): the direct call
         site reads the callee's convention off it *)
  iface_sigs :
    (string * (string * (string * Emo_check.t) list * Emo_check.t) list) list;
      (* interface display -> each method's name, declared params and
         result (T8.26): the interface call site and its vtable slots
         share the declared convention *)
  mutable native : bool;
      (* emitting a typed body right now (T2.2): expressions follow the
         representation rule — Int64 raw in a0, Float64 raw in fa0,
         everything else the tagged word — and boxing happens only at
         the escape points. Outside, the dynamic rule holds: everything
         tagged in a0. *)
  mutable region : bool;
      (* the const region's build sites (emo-desktop A9.1): true on the
         user profile, whose passes die mid-run and whose consts must
         live where every pass's table maps; false on the kernel
         profile, whose spawn's carve is a live path and whose consts
         are scalar today — there the const bodies build the old way,
         in the builder's arena *)
  mutable spawns : (string * spawn_callee) list;
      (* the spawn entry thunks queued for emission (T3.3): label,
         callee — newest first *)
  mutable defvals : (string * conv) list;
      (* the typed defs taken as values whose convention needs the
         adapter thunk (emo-desktop A8.3): mangled name and convention,
         each once — newest first *)
  mutable owned : (string * int) list;
      (* the bindings holding their own claims (T8.7's pool): name and
         slot offset, innermost last — a scope's exit releases what its
         body bound; a re-binding of an outer name never enters here,
         its flat slot's claim rides the write barriers instead *)
  mutable bound : string list;
      (* the names bound so far, in emission order: a Let of a name
         already here re-binds the flat slot and takes the write
         barrier; a fresh one takes its own claim *)
  mutable pool_live : int;
      (* the births pooled since the last drain, the emission's own
         mirror of the pre-pass's sizing walk — the drain fires where
         this is positive *)
  mutable captured : string list;
      (* the names every closure in the current body takes free, at any
         depth (the c target's pre-pass): a `var` binding of one of
         these births a box the closures share, and every read and
         write of the name dereferences — the live cell, not a
         snapshot *)
  mutable cell_live : string list;
      (* the names whose innermost live binding is a shared cell,
         innermost first: a shadowing binding of the name (a const, a
         pattern) suspends the cell until its block exits — [block env]
         and the for header save and restore it *)
}

let gput env fmt = Printf.ksprintf (Buffer.add_string env.buf) fmt

let put env fmt =
  match env.cur with
  | Some f -> Printf.ksprintf (Buffer.add_string f.fbuf) fmt
  | None -> invalid_arg "riscv: no function frame"

(* Emission-time refusal, the wasm style: the checker admitted the
   program, this target cannot honor it yet, and the message names the
   construct. *)
let refuse what =
  raise
    (Emo_ir.Lower_error ("the riscv64 target does not support " ^ what ^ " yet"))

(* A bisect lever (T8.26's hunt): true forces every method back onto
   the dynamic convention while the rest of the typed-method machinery
   (the call arms, the tables' adapters) stays — never set in a real
   build. *)
module Clargs = struct
  let no_native_methods = ref false
  let no_typed_ifaces = ref false
end

(* ---- Tags and immediates ---- *)

let tag_float64 = 2
let tag_string = 4
let tag_tuple = 6
let tag_array = 8
let tag_box = 10
let tag_closure = 12
let tag_instance = 14
let tag_atomic = 16
let bool_false = 1 (* immediate: kind 0 in bits 3:1, payload bit 4 = 0 *)
let bool_true = 17 (* kind 0 in bits 3:1, payload bit 4 *)
let void_imm = 9 (* immediate: kind 4 in bits 3:1 — Void *)

(* The loop's hot seats (feat/modern-desktop): the callee-saved
   s6..s11, proven idle outside the scheduler's and the trap's own
   frames (both save the whole set), carry a native body's hottest raw
   Int64 locals — the walk's counters and the blits' pointers read and
   written without the stack round-trip. *)
let sreg_count = 6
let sreg_name (i : int) : string = "s" ^ string_of_int (6 + i)

(* A mapped local's seat register (feat/modern-desktop): the name the
   payload rides when the expression is the raw local itself — the
   folds read and store the seat straight, no spill. *)
let mapped_seat env (e : Emo_ir.expr) : string option =
  match e.Emo_ir.desc with
  | Var n -> (
      match env.cur with
      | Some f when List.mem_assoc n f.raw ->
          Option.map sreg_name (List.assoc_opt n f.sregs)
      | _ -> None)
  | _ -> None

(* A Char is a code point: the 21 bits ride above the kind bits. *)
let char_imm (cp : int) : int = (cp lsl 4) lor 0b0011

(* Bytes: kind 3 in bits 3:1, the eight bits in bits 11:4 — the lane
   `peek8` reads and `poke8` writes (docs/raw-memory.md). *)
let byte_imm (n : int) : int = (n lsl 4) lor 0b0111

(* Enum members: kind 2 in bits 3:1, the member id above bit 3. *)
let enum_imm env enum_name member =
  match List.assoc_opt (enum_name, member) env.enums with
  | Some id -> 0b0101 lor (id lsl 4)
  | None -> refuse (Printf.sprintf "the enum member `%s.%s`" enum_name member)

(* ---- Fresh names ---- *)

let string_label env (s : string) : string =
  let label = Printf.sprintf "emo_str_%d" env.fresh in
  env.fresh <- env.fresh + 1;
  env.strs <- (label, s) :: env.strs;
  label

(* A String literal is an immutable value, so it lives once in .rodata
   too — the String block's own layout, [header][length][bytes], on a
   32-byte line with the static marker in the height — and an evaluation
   is its address. A copy per evaluation was a block no count gave
   back: the desktop's churn spent its arenas on them (TOFIX T-14). *)
let string_cell env (s : string) : string =
  match
    List.find_opt (fun (bytes, _) -> String.equal bytes s) env.str_cells
  with
  | Some (_, label) -> label
  | None ->
      let label = Printf.sprintf "emo_strc_%d" (List.length env.str_cells) in
      env.str_cells <- (s, label) :: env.str_cells;
      label

(* An Int64 or Float64 literal is an immutable cell, so it lives once in
   .rodata — [header][bits], 32-byte aligned like every block — and an
   evaluation is its address, not an allocation. The heap is spent on
   computed values only. *)
let cell_label env (bits : int64) (tag : int) : string =
  match
    List.find_opt (fun (b, t, _) -> Int64.equal b bits && t = tag) env.cells
  with
  | Some (_, _, label) -> label
  | None ->
      let label = Printf.sprintf "emo_cell_%d" (List.length env.cells) in
      env.cells <- (bits, tag, label) :: env.cells;
      label

(* The values of an array literal whose every element is a plain
   integer literal — the constant fill's raw material — or None the
   moment anything else stands in the list. Below four elements the
   per-element path emits the shorter text. *)
let const_int_values (es : Emo_ir.expr list) : Int64.t array option =
  let n = List.length es in
  if n < 4 then None
  else
    let out = Array.make n 0L in
    let rec walk i = function
      | [] -> i = n
      | (e : Emo_ir.expr) :: tl -> (
          match e.Emo_ir.desc with
          | Const (Emo_ast.L_int v) when e.Emo_ir.ety = Emo_check.Int64 ->
              Array.set out i v;
              walk (i + 1) tl
          | _ -> false)
    in
    if walk 0 es then Some out else None

let fresh_label env base =
  env.labels <- env.labels + 1;
  Printf.sprintf ".L%s_%d" base env.labels

let func_label (fname : string) : string = "emo_" ^ fname

(* A def taken as a value (emo-desktop A8.3) is a capture-less closure
   record whose code is called with the dynamic convention — tagged
   words in a0.., the record in t0, which a def never reads — so a def
   whose signature is all tagged words is its own code. One with an
   Int64 or Float64 anywhere in it, or no result, takes the adapter
   thunk below instead: the caller's words unbox into the typed banks,
   the raw answer boxes back, and a Void answer is an immediate rather
   than whatever the body left — a caller that pools what a `Block`
   answered must never pool a stale word. *)
let defval_label (fname : string) : string = "emo_defval_" ^ fname

let needs_adapter (conv : conv) : bool =
  conv.cresult <> R_word || List.exists (fun k -> k <> P_word) conv.cparams

(* The current program's const thunks (mangled names); set by [emit].
   Each memoizes into a .data flag/value pair (see
   [emit_const_function]). *)
let const_thunks : string list ref = ref []

(* The image's const region demand, in words (the arena track's
   answer): every emission site that routes a block to the const
   region — a literal aggregate's [n+1] words — adds its static size
   here, and [emit] sizes the region off the sum. A String literal asks
   nothing: it is a static cell. The region is the heap's top slice every pass's
   table maps, the one memory a const's memoized block may live in
   (emo-desktop A9.1's find); it held a fixed 64 KiB until the faces'
   outline tables (3383 and 2973 words) landed in it and the first
   strike construction died at its floor — a death the spawn's
   arena-run lever could never reach, the region being per-image and
   the lever per-process. The sum is the static lower bound (a
   const-shaped ask computed at runtime can exceed it), so the region
   doubles the sum and adds 16 KiB of headroom, never shrinking below
   the 64 KiB the scalar consts' bound has always carried. *)
let const_region_words : int ref = ref 0

(* The const region's size, in bytes, from the tracked demand — the
   number [init_tail_asm]'s floor immediates carry. *)
let const_region_bytes () : int =
  max 65536 ((2 * !const_region_words * 8) + 16384)

(* Every needle occurrence becomes the replacement, left to right — the
   one post-pass [emit] runs over the finished assembly, swapping the
   const region's floor token for the image's own number. *)
let replace_token (hay : string) (needle : string) (with_ : string) : string =
  let n = String.length needle in
  let out = Buffer.create (String.length hay) in
  let i = ref 0 in
  let last = String.length hay - n in
  while !i <= String.length hay - 1 do
    if !i <= last && String.sub hay !i n = needle then begin
      Buffer.add_string out with_;
      i := !i + n
    end
    else begin
      Buffer.add_char out (String.unsafe_get hay !i);
      incr i
    end
  done;
  Buffer.contents out

(* ---- Struct metadata ---- *)

let struct_of env display =
  match List.assoc_opt display env.structs with
  | Some c -> c
  | None -> refuse (Printf.sprintf "the struct `%s`" display)

(* A struct field's index: the init-assignment order. *)
let field_index env obj_ety name =
  let display =
    match obj_ety with
    | Emo_check.StructType (d, _) | Emo_check.ClassType (d, _) -> d
    | _ -> (
        match env.fstruct with
        | Some d -> d
        | None -> refuse "a field access outside a struct body")
  in
  let c = struct_of env display in
  match List.find_index (fun f -> String.equal f name) c.cls_fields with
  | Some i -> i
  | None -> refuse (Printf.sprintf "the field `%s` of `%s`" name c.cls_display)

(* ---- Slots ---- *)

let slot_offset env name =
  match env.cur with
  | Some f -> (
      match List.assoc_opt name f.slots with
      | Some i -> 8 + (8 * i)
      | None ->
          refuse
            (Printf.sprintf
               "a reference to `%s` here (module-level constants shared with \
                defs land later)"
               name))
  | None -> invalid_arg "riscv: no function frame"

let temp_offset env depth =
  match env.cur with
  | Some f -> 8 + (8 * (f.named + depth))
  | None -> invalid_arg "riscv: no function frame"

(* The frame's sp adjust (CHECK.md 155): the 12-bit immediate carries
   frames up to 2048 bytes, and a wide literal's spill area pushes past
   it — the boot banner died on `addi sp,sp,-2144`. The big sizes ride
   a scratch register; t6 is the emitted code's to spend (no emitter
   path holds it across an instruction, and the runtime's helpers are
   free to clobber it — caller-saved). [module_buf] picks the buffer:
   the prologues write the module's (gput), the bodies and epilogues
   the frame's own (put) — the two-buffer order the function emitters
   keep. *)
let sp_frame_adjust env ~(module_buf : bool) ~(up : bool) (size : int) : unit =
  let emit s = if module_buf then gput env "%s" s else put env "%s" s in
  if size <= 2047 then
    emit
      (Printf.sprintf "    addi sp, sp, %s%d\n" (if up then "" else "-") size)
  else begin
    emit (Printf.sprintf "    li t6, %d\n" size);
    emit (Printf.sprintf "    %s sp, sp, t6\n" (if up then "add" else "sub"))
  end

(* A store at a sp-relative offset, the spill side of the same fix:
   the wide literal's slots sit past the immediate's reach. The body's
   own buffer (put) is the only context a spill lives in. *)
let sp_store env reg (off : int) : unit =
  if off <= 2047 then put env "    sd %s, %d(sp)\n" reg off
  else begin
    put env "    li t6, %d\n" off;
    put env "    add t6, t6, sp\n";
    put env "    sd %s, 0(t6)\n" reg
  end

(* ---- The identity reclamation's emitter side (T8.7's pool) ----

   The runtime owns the counts and the freelist; the emitter owns the
   discipline, the c target's shape (CHECK.md, the T23.5 gate): every
   identity birth pools its own claim, every read takes a claim of the
   reader's own, every escape into longer-lived storage retains, every
   binding releases at its scope's exit, and the statement boundary
   drains the frame's pool. The pre-pass below sizes each frame's pool
   by walking the body in emission order — a birth the emitter pools
   that the walk missed is a loud overflow, never a silent one. *)

(* Whether a value of this type may be an identity the claims track:
   the Unknown of a dynamic body, the struct and interface names, the
   Box, the closure, the Bytes, and — since the mailbox's accounting
   (EmoOS T18.1) — the tuple and the array. The value kinds count on
   the metal now (the c target's own model): a message's copy must
   come home, and a copy shared by value with no count could never.
   The enum family carries no claims still (immutable data the boundary
   shares), and the Atomic crosses processes, so its cell carries no
   count either. The Pid counts too (TOFIX T-55): its one-word cell is
   the identity the boundary carries, so a dropped cell returns to its
   arena's freelist. The Bytes counts (the crypto engines
   construct per operation and the bump never gave a byte back): the
   cargo is raw bytes, so its release is the freelist and no holdings
   walk. The String counts too (TOFIX T-14): a desktop's churn is
   interpolation and concatenation, and a built String nobody released
   was the twelve-minute wall. A literal is a static cell and every
   claim on it is a no-op; a built one is born with one claim, at every
   birth site. The Ref does count (step 91):
   its cell is the root registry's resident, and a dropped root leaves
   the table the moment its last claim releases — the same exactness
   the c runtime's EMO_REF gives the collector. A tuple or array born
   in a const thunk claims nothing (the region's blocks stay
   underflow-pinned, the memo's own claim the only one) — the birth
   sites skip the pool there. *)
let may_own (t : Emo_check.t) : bool =
  match t with
  | Emo_check.Unknown | Emo_check.StructType _ | Emo_check.ClassType _
  | Emo_check.OptionalType _ | Emo_check.PNone | Emo_check.InterfaceType _
  | Emo_check.BoxType _ | Emo_check.FuncType _ | Emo_check.Ref
  | Emo_check.MapType _ | Emo_check.Bytes | Emo_check.ArrayType _
  | Emo_check.BuilderType _ | Emo_check.TupleType _ | Emo_check.String
  | Emo_check.Pid ->
      true
  | _ -> false

(* A local slot's own claim: in a dynamic (non-native) body, Int64 and
   Float64 slots hold tagged heap cells and every Assign_var runs the
   write barrier, so Let and scope unwind must claim and release them
   symmetrically — otherwise an assignment or send drops a live cell's
   count to zero or underflows it. *)
let slot_owns env (t : Emo_check.t) : bool =
  may_own t
  || (not env.native)
     && match t with Emo_check.Int64 | Emo_check.Float64 -> true | _ -> false

(* The frame pool's count word: [count][items...] past the last slot. *)
let pool_offset (f : frame) : int = 8 + (8 * (f.named + f.temps))

(* Compute sp + off into [reg], using a temporary when off exceeds the
   12-bit signed immediate (wide literals push pool_offset past 2047). *)
let sp_addr env (reg : string) (off : int) : unit =
  if off <= 2047 then put env "    addi %s, sp, %d\n" reg off
  else begin
    put env "    li t0, %d\n" off;
    put env "    add %s, sp, t0\n" reg
  end

(* The pool push: a0 = the word, a1 = the count word's address, a2 the
   ceiling the pre-pass sized. *)
let pool_put env (f : frame) : unit =
  sp_addr env "a1" (pool_offset f);
  put env "    li a2, %d\n" f.pool;
  put env "    call emo_pool_put\n"

(* The statement boundary: the frame's pooled births release together. *)
let pool_drain env (f : frame) : unit =
  (* unconditional at the boundary: the runtime drain answers at once
     when the pool is empty, and the emission's live counter is a
     running estimate, never the gate (T8.7's pool) *)
  if f.pool > 0 then begin
    sp_addr env "a0" (pool_offset f);
    put env "    call emo_drain\n";
    env.pool_live <- 0
  end

(* The pooled birth: a0 holds a word whose claim the frame's pool now
   owns — the birth's own, transferred (T8.7's pool). The live counter
   rides the pre-pass's mirror. A const thunk's births pool nowhere:
   the memo's own claim (taken before the thunk's drain) is the only
   one a region block answers for, and a pool entry here would free
   the memo's block the day the tuple's birth claim drained to it
   (T18.1's accounting made the value kinds pinnable). *)
let adopt_live env : unit =
  match env.cur with
  | Some f ->
      env.pool_live <- env.pool_live + 1;
      pool_put env f
  | None -> ()

let adopt env : unit =
  match env.cur with
  | Some f when not (env.region && List.mem f.fname !const_thunks) ->
      env.pool_live <- env.pool_live + 1;
      pool_put env f
  | _ -> ()

let pool_result env (t : Emo_check.t) : unit =
  if may_own t then
    match t with
    | Emo_check.Pid ->
        (* a Pid cell lives in the process arena even in a const thunk
           (it is no const-region block), so its birth claim pools like
           any live frame's and the temporary cells return home *)
        adopt_live env
    | _ -> adopt env

(* The numeric kinds: Int64 and Float64. *)
let numeric (t : Emo_check.t) : bool =
  match t with Emo_check.Int64 | Emo_check.Float64 -> true | _ -> false

(* A numeric answer a site adopts whatever frame it sits in: a counted
   box born elsewhere (a dynamic callee's return, a runtime helper's
   answer) arrives with one claim, and this frame's pool holds it to
   the boundary — a native frame reads the payload and lets the drain
   give the cell back, a dynamic one keeps the tagged word (TOFIX
   T-14). *)
let pool_number env (t : Emo_check.t) : unit = if numeric t then adopt env

(* A dynamic door's answer — the runtime's emo_*_dyn family, which a
   gradual operand's arithmetic and unary take: a number arrives as a
   counted box, a String as a fresh block, and no door ever answers a
   container's word. The site adopts it without asking the type — the
   checker may know the answer's kind (`Unknown + "y"` is a String) or
   not, and the door's contract is the same (TOFIX T-14). *)
let pool_door env : unit = adopt env

(* A typed call's numeric answer on the word convention: a tagged cell
   already, carrying the callee's claim home whatever the frame — the
   site adopts it, and a native frame reads the payload off it. The raw
   banks are not words: their answer boxes at the call (emit_box_result,
   which adopts the box itself). (TOFIX T-14) *)
let pool_call_answer env (result : result_kind) (t : Emo_check.t) : unit =
  if numeric t then
    match result with R_word -> adopt env | R_int64 | R_float64 | R_void -> ()

(* The pre-pass's mirror of the escape point: a native frame boxes a
   numeric word where it crosses into the tagged world
   (box_if_numeric), and the box's birth claim pools — one entry per
   boxed word. *)
let pool_box env (ctr : int ref) (t : Emo_check.t) : unit =
  if env.native && numeric t then incr ctr

(* The read's claim: the reader takes a word of its own and pools it —
   the holder's claim never covered the reading statement (a barrier on
   the holder could land mid-statement). *)
let read_claim env (t : Emo_check.t) : unit =
  if may_own t then
    match env.cur with
    | Some f ->
        env.pool_live <- env.pool_live + 1;
        put env "    call emo_retain\n";
        pool_put env f
    | None -> ()

(* The write barrier: a0 arrives holding the new word, answers holding
   it again. The slot's new claim is taken before the old drops — a
   self-assignment keeps its word — and the store stays the caller's. *)
let emit_barrier env (old_off : int) : unit =
  put env "    mv a5, a0\n";
  put env "    call emo_retain\n";
  put env "    ld a0, %d(sp)\n" old_off;
  put env "    call emo_release\n";
  put env "    mv a0, a5\n"

(* A scope's exit: the bindings its body took claims for release them,
   innermost first. [mark] is the owned stack's depth at the entry. *)
let rec unwind_owned env (mark : int) : unit =
  if List.length env.owned > mark then begin
    let _, off = List.hd env.owned in
    env.owned <- List.tl env.owned;
    put env "    ld a0, %d(sp)\n" off;
    put env "    call emo_release\n";
    unwind_owned env mark
  end

(* Non-mutating unwind for early exits (return, break, continue, tail
   calls): releases only the bindings live at this control-flow point
   without popping env.owned for the sibling code that follows it. *)
let emit_unwind_owned env (mark : int) : unit =
  let rec go lst =
    if List.length lst > mark then begin
      let _, off = List.hd lst in
      put env "    ld a0, %d(sp)\n" off;
      put env "    call emo_release\n";
      go (List.tl lst)
    end
  in
  go env.owned

(* A nested block's names live no longer than the block. The claim stack
   unwinds at its exit (the caller's mark); the bound list has to come
   back with it. A name that stayed bound past its scope made a sibling
   block's same-named `const` a re-binding: the write barrier released
   the slot's word — a block the previous scope had already released —
   and the dead block entered the freelist twice, so two live
   allocations answered one address (the metal's Digest sum read a box
   the freelist had handed out again). *)
let block env (body : unit -> unit) : unit =
  let saved = env.bound in
  let saved_cells = env.cell_live in
  body ();
  env.bound <- saved;
  env.cell_live <- saved_cells

(* ---- The pre-pass ---- *)

(* The names a pattern binds, in binding order. *)
let rec pattern_bindings (p : Emo_ast.pattern) : string list =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Pattern_binding n -> [ n ]
  | Emo_ast.Tuple_pattern ps -> List.concat_map pattern_bindings ps
  | _ -> []

(* The slot key of a shared cell: a name no Emo identifier can spell,
   so a captured `var`'s box and a same-named plain binding hold two
   slots of one frame and neither overwrites the other. *)
let cell_key (name : string) : string = name ^ "\000cell"

(* The free names a closure body reads: everything referenced that the
   body does not bind itself, in first-reference order. An assignment's
   target is a reference like a read — the closure's write lands in the
   defining scope's binding (a shared cell), it binds nothing. A case
   or receive pattern's names bind inside their branch, so they are
   bound like a `let`'s. *)
let rec closure_free ~(cparams : (string * Emo_check.t) list)
    (body : Emo_ir.stmt list) : string list =
  let referenced = ref [] in
  let add n =
    if not (List.mem n !referenced) then referenced := n :: !referenced
  in
  let bound = ref (List.map fst cparams) in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Var n -> add n
    | Check_arg { arg; _ } -> ex arg
    | Unary (_, x) -> ex x
    | Binary (_, l, r) ->
        ex l;
        ex r
    | Cond { c; t; e } ->
        ex c;
        ex t;
        ex e
    | Interpolate es -> List.iter ex es
    | Tuple es | Array_lit es -> List.iter ex es
    | Map_lit pairs -> List.iter ex pairs
    | Index (b, i) ->
        ex b;
        ex i
    | Field_read { obj; _ } -> ex obj
    | Call { args; _ } -> List.iter ex args
    | Call_value { f; args } ->
        ex f;
        List.iter ex args
    | Method { self_; args; _ } ->
        ex self_;
        List.iter ex args
    | Builtin { args; _ } | Runtime_impl { args; _ } -> List.iter ex args
    | Box_new x | Atomic_new x | Bytes_new x | List_new x -> ex x
    | Builder_new | Void_value -> ()
    | Make_exception { message; data } ->
        ex message;
        Option.iter ex data
    | Do_spawn { args; _ } -> List.iter ex args
    | Spawn_value { f; args } ->
        ex f;
        List.iter ex args
    | Closure { cbody; _ } -> List.iter st cbody
    | Make_enum _ -> ()
    | Const _ | Type_ref _ | Global _ | Global_var _ -> ()
  and st (s : Emo_ir.stmt) =
    match s with
    | Effect e -> ex e
    | Let { name; init; _ } ->
        ex init;
        bound := name :: !bound
    | Assign_var { name; value } ->
        add name;
        ex value
    | Set_global_var { value; _ } -> ex value
    | Set_field { self_; value; _ } ->
        ex self_;
        ex value
    | Assign_index { target; index; value } ->
        ex target;
        ex index;
        ex value
    | If { cond; then_; else_ } ->
        ex cond;
        List.iter st then_;
        List.iter st else_
    | Case { scrutinee; branches } ->
        ex scrutinee;
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter
              (fun n -> bound := n :: !bound)
              (pattern_bindings b.Emo_ir.pattern);
            List.iter st b.Emo_ir.body)
          branches
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter
              (fun n -> bound := n :: !bound)
              (pattern_bindings b.Emo_ir.pattern);
            List.iter st b.Emo_ir.body)
          branches
    | Send { target; message } ->
        ex target;
        ex message
    | Raise v -> ex v
    | Return_stmt e -> ex e
    | While { cond; body; _ } ->
        ex cond;
        List.iter st body
    | For { init; cond; post; body; _ } ->
        ex cond;
        List.iter st [ init; post ];
        List.iter st body
    | Check_params _ | Break | Continue -> ()
  in
  List.iter st body;
  List.filter
    (fun n -> List.mem n !referenced && not (List.mem n !bound))
    (List.rev !referenced)

(* The names every closure literal in [body] — at any depth — takes
   free: the pre-pass that decides which `var` bindings become shared
   cells. A name no binding of this body owns simply never matches a
   binding site here; the deeper body's own emission runs the same pass
   over its own statements and catches its own. *)
let rec captured_names (body : Emo_ir.stmt list) : string list =
  let acc = ref [] in
  let add n = if not (List.mem n !acc) then acc := n :: !acc in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Closure { cparams; cbody } ->
        List.iter add (closure_free ~cparams cbody);
        List.iter st cbody
    | Check_arg { arg; _ } -> ex arg
    | Unary (_, x) -> ex x
    | Binary (_, l, r) ->
        ex l;
        ex r
    | Cond { c; t; e } ->
        ex c;
        ex t;
        ex e
    | Interpolate es -> List.iter ex es
    | Tuple es | Array_lit es -> List.iter ex es
    | Map_lit pairs -> List.iter ex pairs
    | Index (b, i) ->
        ex b;
        ex i
    | Field_read { obj; _ } -> ex obj
    | Call { args; _ } -> List.iter ex args
    | Call_value { f; args } ->
        ex f;
        List.iter ex args
    | Method { self_; args; _ } ->
        ex self_;
        List.iter ex args
    | Builtin { args; _ } | Runtime_impl { args; _ } -> List.iter ex args
    | Box_new x | Atomic_new x | Bytes_new x | List_new x -> ex x
    | Builder_new | Void_value -> ()
    | Make_exception { message; data } ->
        ex message;
        Option.iter ex data
    | Do_spawn { args; _ } -> List.iter ex args
    | Spawn_value { f; args } ->
        ex f;
        List.iter ex args
    | Make_enum _ -> ()
    | Const _ | Type_ref _ | Global _ | Global_var _ | Var _ -> ()
  and st (s : Emo_ir.stmt) =
    match s with
    | Effect e -> ex e
    | Let { init; _ } -> ex init
    | Assign_var { value; _ } -> ex value
    | Set_global_var { value; _ } -> ex value
    | Set_field { self_; value; _ } ->
        ex self_;
        ex value
    | Assign_index { target; index; value } ->
        ex target;
        ex index;
        ex value
    | If { cond; then_; else_ } ->
        ex cond;
        List.iter st then_;
        List.iter st else_
    | Case { scrutinee; branches } ->
        ex scrutinee;
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter st b.Emo_ir.body)
          branches
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter st b.Emo_ir.body)
          branches
    | Send { target; message } ->
        ex target;
        ex message
    | Raise v -> ex v
    | Return_stmt e -> ex e
    | While { cond; body; _ } ->
        ex cond;
        List.iter st body
    | For { init; cond; post; body; _ } ->
        ex cond;
        List.iter st [ init; post ];
        List.iter st body
    | Check_params _ | Break | Continue -> ()
  in
  List.iter st body;
  List.rev !acc

(* How many temp slots an expression needs: each node spills into its
   own depth region and evaluates its children one region deeper.
   Sequential forms (Cond arms, statement bodies) reuse the region, so
   they take a max, not a sum. *)
let rec expr_depth (e : Emo_ir.expr) : int =
  match e.Emo_ir.desc with
  | Binary (_, l, r) -> 1 + max (expr_depth l) (expr_depth r)
  | Check_arg { arg; _ } -> expr_depth arg
  | Unary (_, x) -> expr_depth x
  | Cond { c; t; e } -> max (expr_depth c) (max (expr_depth t) (expr_depth e))
  | Call { args; _ } ->
      let child =
        match args with
        | [] -> 0
        | args -> List.fold_left (fun acc a -> max acc (expr_depth a)) 0 args
      in
      List.length args + child
  | Call_value { f; args } ->
      1 + List.length args
      + List.fold_left (fun acc a -> max acc (expr_depth a)) 0 (f :: args)
  | Interpolate es -> (
      2 + List.length es
      +
      match es with
      | [] -> 0
      | es -> List.fold_left (fun acc a -> max acc (expr_depth a)) 0 es)
  | Closure { cparams; cbody } ->
      let caps = closure_free ~cparams cbody in
      List.length caps + 1
  | Builtin { args; _ } | Runtime_impl { args; _ } ->
      let child =
        match args with
        | [] -> 0
        | args -> List.fold_left (fun acc a -> max acc (expr_depth a)) 0 args
      in
      List.length args + child
  | Tuple es | Array_lit es ->
      let child =
        match es with
        | [] -> 0
        | es -> List.fold_left (fun acc a -> max acc (expr_depth a)) 0 es
      in
      List.length es + child
  | Index (b, i) -> 1 + max (expr_depth b) (expr_depth i)
  | Field_read { obj; _ } -> 1 + expr_depth obj
  | Method { self_; args; _ } ->
      1 + List.length args
      + List.fold_left (fun acc a -> max acc (expr_depth a)) 0 (self_ :: args)
  | Box_new x | Atomic_new x | Bytes_new x -> 1 + expr_depth x
  | Make_exception { message; data } ->
      1
      + max (expr_depth message)
          (match data with Some d -> expr_depth d | None -> 0)
  | Map_lit pairs ->
      1 + List.fold_left (fun acc pair -> max acc (expr_depth pair)) 0 pairs
  | Do_spawn { args; _ } ->
      List.length args
      + List.fold_left (fun acc a -> max acc (expr_depth a)) 0 args
  | Spawn_value { f; args } ->
      1 + List.length args
      + List.fold_left (fun acc a -> max acc (expr_depth a)) 0 (f :: args)
  | _ -> 0

let rec stmts_depth (stmts : Emo_ir.stmt list) : int =
  List.fold_left
    (fun acc (s : Emo_ir.stmt) ->
      max acc
        (match s with
        | Effect e -> expr_depth e
        | Let { init; _ } -> expr_depth init
        | Assign_var { value; _ } -> expr_depth value
        | Set_global_var { value; _ } -> expr_depth value
        | Set_field { self_; value; _ } ->
            1 + max (expr_depth self_) (expr_depth value)
        | Assign_index { target; index; value } ->
            (* the base, the index, and the value spill into slots of
               their own, and the value evaluates a region deeper *)
            2
            + List.fold_left
                (fun acc e -> max acc (expr_depth e))
                0 [ target; index; value ]
        | Raise e -> expr_depth e
        | If { cond; then_; else_ } ->
            max (expr_depth cond) (max (stmts_depth then_) (stmts_depth else_))
        | Return_stmt e -> expr_depth e
        | Case { scrutinee; branches } ->
            3
            + max (expr_depth scrutinee)
                (List.fold_left
                   (fun acc (b : Emo_ir.branch) ->
                     max acc
                       (match b.Emo_ir.guard with
                       | Some g ->
                           max (expr_depth g) (stmts_depth b.Emo_ir.body)
                       | None -> stmts_depth b.Emo_ir.body))
                   0 branches)
        | While { cond; body; _ } -> max (expr_depth cond) (stmts_depth body)
        | For { init; cond; post; body; _ } ->
            max (expr_depth cond) (stmts_depth (init :: post :: body))
        | Send { target; message } ->
            1 + max (expr_depth target) (expr_depth message)
        | Receive { branches } ->
            (* the scan keeps its index in s0; the pattern machinery
               owns slots 0-2 and guards evaluate at depth 3 *)
            3
            + List.fold_left
                (fun acc (b : Emo_ir.branch) ->
                  max acc
                    (match b.Emo_ir.guard with
                    | Some g -> max (expr_depth g) (stmts_depth b.Emo_ir.body)
                    | None -> stmts_depth b.Emo_ir.body))
                0 branches
        | Check_params _ -> 0
        | Break | Continue -> 0))
    0 stmts

(* The loop's hot reads (feat/modern-desktop): the names a body reads
   inside its while and for bodies, counted per name — the top six raw
   Int64 locals ride the callee-saved s6..s11 seats for the frame, the
   walk's counters and the blits' pointers. The traversal undercounts
   rather than miscounts: the reads it misses simply keep their slot. *)
let loop_hot_vars (body : Emo_ir.stmt list) : (string * int) list =
  let counts = ref [] in
  let bump n =
    match List.assoc_opt n !counts with
    | Some k -> counts := (n, k + 1) :: List.remove_assoc n !counts
    | None -> counts := (n, 1) :: !counts
  in
  let rec ex depth (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Var n -> if depth > 0 then bump n
    | Binary (_, l, r) | Index (l, r) ->
        ex depth l;
        ex depth r
    | Unary (_, x) | Box_new x | Atomic_new x | List_new x -> ex depth x
    | Cond { c; t; e } ->
        ex depth c;
        ex depth t;
        ex depth e
    | Call { args; _ }
    | Do_spawn { args; _ }
    | Builtin { args; _ }
    | Runtime_impl { args; _ } ->
        List.iter (ex depth) args
    | Call_value { f; args } | Spawn_value { f; args } ->
        ex depth f;
        List.iter (ex depth) args
    | Method { self_; args; _ } ->
        ex depth self_;
        List.iter (ex depth) args
    | Tuple es | Array_lit es | Interpolate es -> List.iter (ex depth) es
    | Field_read { obj; _ } -> ex depth obj
    | Make_exception { message; data } -> (
        ex depth message;
        match data with Some x -> ex depth x | None -> ())
    | _ -> ()
  in
  let rec st depth (s : Emo_ir.stmt) =
    match s with
    | Effect e -> ex depth e
    | Let { init; _ } -> ex depth init
    | Assign_var { value; _ } -> ex depth value
    | Set_global_var { value; _ } -> ex depth value
    | Set_field { self_; value; _ } ->
        ex depth self_;
        ex depth value
    | If { cond; then_; else_ } ->
        ex depth cond;
        List.iter (st depth) then_;
        List.iter (st depth) else_
    | Return_stmt e -> ex depth e
    | While { cond; body; _ } ->
        ex (depth + 1) cond;
        List.iter (st (depth + 1)) body
    | For { init; cond; post; body; _ } ->
        st depth init;
        ex (depth + 1) cond;
        List.iter (st (depth + 1)) body;
        st (depth + 1) post
    | Send { target; message } ->
        ex depth target;
        ex depth message
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            (match b.Emo_ir.guard with Some g -> ex depth g | None -> ());
            List.iter (st depth) b.Emo_ir.body)
          branches
    | Case { scrutinee; branches } ->
        ex depth scrutinee;
        List.iter
          (fun (b : Emo_ir.branch) ->
            (match b.Emo_ir.guard with Some g -> ex depth g | None -> ());
            List.iter (st depth) b.Emo_ir.body)
          branches
    | _ -> ()
  in
  List.iter (st 0) body;
  !counts

(* Register every binding of the body, in bind order: Let bindings and
   the case patterns' bindings (branches are exclusive but each keeps
   its own slot). [captured] names the body's captured names — a `var`
   of one keys its slot as the shared cell. *)
let rec collect_stmt ~(captured : string list) (f : frame) (s : Emo_ir.stmt) :
    unit =
  match s with
  | Let { mutable_; name; _ } ->
      (* a captured `var`'s slot keys as the shared cell, so a
         same-named plain binding keeps its own slot beside it *)
      let key =
        if mutable_ && List.mem name captured then cell_key name else name
      in
      if not (List.mem_assoc key f.slots) then begin
        f.slots <- (key, List.length f.slots) :: f.slots;
        f.named <- f.named + 1
      end
  | If { then_; else_; _ } ->
      collect_stmts ~captured f then_;
      collect_stmts ~captured f else_
  | Case { branches; _ } ->
      List.iter
        (fun (b : Emo_ir.branch) ->
          List.iter
            (fun n ->
              if not (List.mem_assoc n f.slots) then begin
                f.slots <- (n, List.length f.slots) :: f.slots;
                f.named <- f.named + 1
              end)
            (pattern_bindings b.Emo_ir.pattern);
          collect_stmts ~captured f b.Emo_ir.body)
        branches
  | Receive { branches } ->
      List.iter
        (fun (b : Emo_ir.branch) ->
          List.iter
            (fun n ->
              if not (List.mem_assoc n f.slots) then begin
                f.slots <- (n, List.length f.slots) :: f.slots;
                f.named <- f.named + 1
              end)
            (pattern_bindings b.Emo_ir.pattern);
          collect_stmts ~captured f b.Emo_ir.body)
        branches
  | While { body; _ } -> collect_stmts ~captured f body
  | For { init; post; body; _ } ->
      collect_stmts ~captured f (init :: post :: body)
  | _ -> ()

and collect_stmts ~(captured : string list) (f : frame)
    (stmts : Emo_ir.stmt list) : unit =
  match stmts with
  | [] -> ()
  | s :: rest ->
      collect_stmt ~captured f s;
      collect_stmts ~captured f rest

(* The pool pre-pass: the emission-order walk that sizes the frame's
   pool (T8.7's pool) — the births that push between two drains, the
   maximum over the whole body. The mirror of emit_stmt's order is the
   contract: a construct's own expressions count before its nested
   statements, a loop's test counts again at the back edge (the body's
   last births are still pooled when the test re-runs), the for's post
   drains before it runs, and the receive's scan drains before it
   parks. A drain fires wherever this walk resets, and once more at the
   function's exit. *)
let rec pool_expr env (ctr : int ref) (e : Emo_ir.expr) : unit =
  match e.Emo_ir.desc with
  | Check_arg { arg; _ } -> pool_expr env ctr arg
  | Call { func; args; _ } -> (
      List.iter (pool_expr env ctr) args;
      match List.assoc_opt func env.fsigs with
      | Some conv ->
          (* a numeric answer pools (TOFIX T-14): the typed convention's
             raw result boxes for a dynamic frame, a word answer carries
             the callee's claim home whatever the frame *)
          if numeric e.Emo_ir.ety then incr ctr
          else if conv.cresult = R_word && may_own e.Emo_ir.ety then incr ctr
      | None ->
          (* a dynamic callee's numeric arguments box at the boundary *)
          List.iter
            (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety)
            args;
          if may_own e.Emo_ir.ety || numeric e.Emo_ir.ety then incr ctr)
  | Method { self_; args; _ } ->
      pool_expr env ctr self_;
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      (* the numeric answer pools too: the arm's own box, or a helper's
         claimed one (TOFIX T-14) *)
      if may_own e.Emo_ir.ety || numeric e.Emo_ir.ety then incr ctr
  | Call_value { f; args; _ } ->
      pool_expr env ctr f;
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      if may_own e.Emo_ir.ety || numeric e.Emo_ir.ety then incr ctr
  | Box_new x ->
      pool_expr env ctr x;
      pool_box env ctr x.Emo_ir.ety;
      incr ctr
  | Atomic_new x ->
      pool_expr env ctr x;
      pool_box env ctr x.Emo_ir.ety (* the cell carries no count *)
  | Builtin { name; args }
    when match name with
         | "heap_new" | "heap_load" | "heap_carve" | "heap_rebind"
         | "heap_slide" | "heap_float_bits" | "heap_bits_float" | "struct_get"
         | "array_len" | "array_get" | "block_kind" | "block_size"
         | "float_array_get" | "ref_new" | "ref_read" | "ref_roots"
         | "heap_blocks" | "heap_words" ->
             true
         | _ -> false ->
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      (* the GC heap's doors (step 91): a door's answer pools like any
         call's when its type owns — ref_new's cell the one that does *)
      if may_own e.Emo_ir.ety then incr ctr
  | Closure _ | Global _ -> incr ctr (* a record's birth, captures or none *)
  | Field_read { obj; _ } ->
      pool_expr env ctr obj;
      if may_own e.Emo_ir.ety then incr ctr
  | Index (b, i) ->
      pool_expr env ctr b;
      pool_expr env ctr i;
      (* a raw-numbers array's element boxes at the read for a dynamic
         frame (TOFIX T-14) *)
      if may_own e.Emo_ir.ety || numeric e.Emo_ir.ety then incr ctr
  | Unary (_, x) ->
      pool_expr env ctr x;
      (* the typed arm's box for a dynamic frame, or the runtime door's
         claimed answer for a gradual operand (TOFIX T-14) *)
      if numeric e.Emo_ir.ety || x.Emo_ir.ety = Emo_check.Unknown then incr ctr
  | Binary (op, l, r) ->
      pool_expr env ctr l;
      pool_expr env ctr r;
      if l.Emo_ir.ety = Emo_check.Unknown || r.Emo_ir.ety = Emo_check.Unknown
      then begin
        (* a gradual operand's typed mate boxes at the dynamic door, and
           an arithmetic door's answer arrives claimed — a comparison's
           is an immediate *)
        pool_box env ctr l.Emo_ir.ety;
        pool_box env ctr r.Emo_ir.ety;
        match op with
        | Emo_ast.Eq | Emo_ast.Ne | Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt
        | Emo_ast.Ge | Emo_ast.And | Emo_ast.Or ->
            ()
        | _ -> incr ctr
      end
      else if numeric e.Emo_ir.ety then incr ctr
      else if e.Emo_ir.ety = Emo_check.String then incr ctr
  | Cond { c; t; e } ->
      pool_expr env ctr c;
      pool_expr env ctr t;
      pool_expr env ctr e
  | Interpolate es ->
      List.iter (pool_expr env ctr) es;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) es;
      (* each part's rendering and the joined block: one claim apiece
         (TOFIX T-14) *)
      incr ctr;
      List.iter (fun _ -> incr ctr) es
  | Tuple es | Array_lit es ->
      List.iter (pool_expr env ctr) es;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) es;
      (* the aggregate itself is the birth the pool holds (T18.1) *)
      if may_own e.Emo_ir.ety then incr ctr
  | Map_lit pairs ->
      List.iter (pool_expr env ctr) pairs;
      (* the map itself is the birth the pool holds *)
      if may_own e.Emo_ir.ety then incr ctr
  | Spawn_value { f; args } ->
      pool_expr env ctr f;
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      if may_own e.Emo_ir.ety then incr ctr
  | Do_spawn { args; _ } ->
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      if may_own e.Emo_ir.ety then incr ctr
  | Builtin { name = "self_pid"; args = [] } ->
      if may_own e.Emo_ir.ety then incr ctr
  | Builtin { name = "pid_at"; args = [ n ] } ->
      pool_expr env ctr n;
      if may_own e.Emo_ir.ety then incr ctr
  | Builtin { args; _ } | Runtime_impl { args; _ } ->
      List.iter (pool_expr env ctr) args;
      List.iter (fun (a : Emo_ir.expr) -> pool_box env ctr a.Emo_ir.ety) args;
      (* a dynamic frame's builtin answer is a box the arm adopts *)
      if numeric e.Emo_ir.ety then incr ctr
  | List_new x | Bytes_new x ->
      pool_expr env ctr x;
      (* a Bytes birth is a counted block: its claim pools like any
         identity's *)
      if
        (match e.Emo_ir.desc with Bytes_new _ -> true | _ -> false)
        && may_own e.Emo_ir.ety
      then incr ctr
  | Make_exception { message; data } ->
      pool_expr env ctr message;
      Option.iter (pool_expr env ctr) data
  | Global_var _ ->
      (* the module-level `var`'s read pools a claim of the word the
         cell owns (the emitter's read_claim) — the ceiling counts it *)
      if may_own e.Emo_ir.ety then incr ctr
  | Var n ->
      (* a captured cell's read pools the payload's claim (the emitter's
         read_claim). The test runs over the whole body's captured
         names on purpose — the scan runs before emission, so the
         shadowing [cell_live] keeps exact is not its to mirror; the
         overcount only widens the frame. *)
      if List.mem n env.captured && may_own e.Emo_ir.ety then incr ctr
  | Const _ | Void_value | Type_ref _ | Make_enum _ -> ()
  | Builder_new -> if may_own e.Emo_ir.ety then incr ctr

let rec pool_stmt env (ctr : int ref) (f : frame) (s : Emo_ir.stmt) : unit =
  (* the statement boundary: the drain fires where the pool holds births *)
  if !ctr > f.pool then f.pool <- !ctr;
  if !ctr > 0 then ctr := 0;
  match s with
  | Effect e -> pool_expr env ctr e
  | Let { mutable_; name; init; _ } ->
      pool_expr env ctr init;
      (* the shared cell's own birth pools beside its initializer's, and
         a native frame boxes the initializer at the cell's boundary *)
      if mutable_ && List.mem name env.captured then incr ctr;
      if mutable_ && List.mem name env.captured then
        pool_box env ctr init.Emo_ir.ety
  | Assign_var { value; _ } ->
      pool_expr env ctr value;
      (* a native frame's tagged slot boxes the new word at the store *)
      pool_box env ctr value.Emo_ir.ety
  | If { cond; then_; else_ } ->
      pool_expr env ctr cond;
      List.iter (pool_stmt env ctr f) then_;
      List.iter (pool_stmt env ctr f) else_
  | Case { scrutinee; branches } ->
      pool_expr env ctr scrutinee;
      (* the scrutinee boxes at the case boundary (TOFIX T-14) *)
      pool_box env ctr scrutinee.Emo_ir.ety;
      List.iter
        (fun (b : Emo_ir.branch) ->
          List.iter (pool_stmt env ctr f) b.Emo_ir.body)
        branches
  | Return_stmt e -> pool_expr env ctr e
  | Set_field { self_; value; _ } ->
      pool_expr env ctr self_;
      pool_expr env ctr value;
      pool_box env ctr value.Emo_ir.ety
  | Assign_index { target; index; value } ->
      pool_expr env ctr target;
      pool_expr env ctr index;
      pool_expr env ctr value;
      pool_box env ctr value.Emo_ir.ety
  | Send { target; message } ->
      pool_expr env ctr target;
      pool_expr env ctr message;
      pool_box env ctr message.Emo_ir.ety
  | Receive { branches } ->
      List.iter
        (fun (b : Emo_ir.branch) ->
          incr ctr;
          (* the copy-out's clone pools at the site *)
          List.iter (pool_stmt env ctr f) b.Emo_ir.body)
        branches;
      if !ctr > f.pool then f.pool <- !ctr;
      ctr := 0 (* the scan's drain, before the park *)
  | While { cond; body; _ } ->
      pool_expr env ctr cond;
      List.iter (pool_stmt env ctr f) body;
      pool_expr env ctr cond (* the back edge re-runs the test *)
  | For { init; cond; post; body; _ } ->
      pool_stmt env ctr f init;
      pool_expr env ctr cond;
      List.iter (pool_stmt env ctr f) body;
      if !ctr > f.pool then f.pool <- !ctr;
      ctr := 0;
      (* the post's drain *)
      pool_stmt env ctr f post;
      pool_expr env ctr cond (* the wrap back to the test *)
  | Break | Continue -> ()
  | Set_global_var { value; _ } ->
      pool_expr env ctr value;
      pool_box env ctr value.Emo_ir.ety
  | Check_params _ -> ()
  | Raise e ->
      (* the raise never returns, but its operand still births before
         emo_raise reads it, so the frame pool must size for it *)
      pool_expr env ctr e

let pool_scan env (f : frame) (body : Emo_ir.stmt list) : unit =
  let ctr = ref 0 in
  List.iter (pool_stmt env ctr f) body;
  if !ctr > f.pool then f.pool <- !ctr

(* Whether any return path ends in a call to this very function: the
   shape the rebind loop serves. The frame lives on, the parameters
   take the next pass's arguments through write barriers, and the
   entry's own claim discipline keeps the passes balanced. *)
let rec has_self_tail (fname : string) (stmts : Emo_ir.stmt list) : bool =
  List.exists
    (fun (s : Emo_ir.stmt) ->
      match s with
      | Return_stmt e -> (
          match e.Emo_ir.desc with
          | Call { func; _ } -> String.equal func fname
          | _ -> false)
      | If { then_; else_; _ } ->
          has_self_tail fname then_ || has_self_tail fname else_
      | Case { branches; _ } ->
          List.exists
            (fun (b : Emo_ir.branch) -> has_self_tail fname b.Emo_ir.body)
            branches
      | While { body; _ } | For { body; _ } -> has_self_tail fname body
      | _ -> false)
    stmts

(* ---- Expression emission: the result arrives in a0 ---- *)

(* [d] is the expression's temp-slot depth: this node's own spill
   region starts at slot d, its children evaluate at deeper regions. *)

let call_runtime env name = put env "    call %s\n" name

(* ---- The escape-point adapters (T2.2) ---- *)

(* Typed → dynamic: a raw numeric value boxes into the tagged cell the
   dynamic consumer reads. A no-op outside native bodies (where values
   are tagged already) and on every other type (whose tagged word is
   the value). Clobbers t0/ra through the helper — insert before the
   spill, never over a live t0. *)
(* The result box: every runtime call that allocates a tagged cell for
   the value in a0, picked const-aware — a const thunk's boxes join its
   build in the const region (emo_riscv's runtime), never in the arena
   of the process that happened to touch the memo first. *)
let box_result env (name : string) : unit =
  call_runtime env
    (match env.cur with
    | Some f when env.region && List.mem f.fname !const_thunks ->
        name ^ "_const"
    | _ -> name);
  (* a numeric box and a concatenated String are born with one claim
     (TOFIX T-14): the birth site's frame pool holds it to the
     statement's boundary, and a slot or a container that keeps the word
     takes its own claim over it *)
  if name = "emo_box_i64" || name = "emo_box_f64" || name = "emo_string_concat"
  then adopt env
(* a const thunk's boxes join its build in the const region; every
     other emitter context — the def-value thunks included, whose frame
     is not the record's to name — takes the arena's own helper *)

(* A module-level `var`'s static cell: one .bss word per global, the
   mangled name sanitized the program's own way. *)
let global_cell (g : string) : string =
  let n =
    String.split_on_char '.' g
    |> List.map Emo_ir.sanitize_component
    |> String.concat "__"
  in
  "emo_gv_" ^ Emo_ir.sanitize_ident n

let box_if_numeric env (t : Emo_check.t) : unit =
  if env.native then
    match t with
    | Emo_check.Int64 -> box_result env "emo_box_i64"
    | Emo_check.Float64 -> box_result env "emo_box_f64"
    | _ -> ()

(* Dynamic → typed: a dynamic producer left the tagged word in a0; the
   raw numeric consumer reads the payload. *)
let unbox_if_numeric env (t : Emo_check.t) : unit =
  if env.native then
    match t with
    | Emo_check.Int64 ->
        put env "    andi a0, a0, -32\n";
        put env "    ld a0, 8(a0)\n"
    | Emo_check.Float64 ->
        put env "    andi t0, a0, -32\n";
        put env "    fld fa0, 8(t0)\n"
    | _ -> ()

(* A native frame's raw result reconciled with the value it returns:
   the typed convention promised the bank register raw, but an
   Unknown-typed expression — a bare Atomic's method result, a dynamic
   call's answer — still reaches the exit tagged (T8.23's find: the
   annotated result made the def native while the body's own type
   stayed gradual). *)
let unbox_result_mismatch env (result : result_kind) (t : Emo_check.t) =
  if env.native then
    match (result, t) with
    | R_int64, Emo_check.Unknown -> unbox_if_numeric env Emo_check.Int64
    | R_float64, Emo_check.Unknown -> unbox_if_numeric env Emo_check.Float64
    | _ -> ()

let emit_param_check_call env (s : Emo_ir.param_check) : unit =
  put env "    la a1, %s\n" (string_cell env s.Emo_ir.pc_name);
  put env "    la a2, %s\n" (string_cell env s.Emo_ir.pc_expected);
  if String.equal s.pc_kind "" then put env "    li a3, 0\n"
  else put env "    la a3, %s\n" (string_cell env s.pc_kind);
  put env "    li a4, %d\n" s.pc_arity;
  put env "    call emo_check_param\n"

let emit_param_check_runtime (out : string -> unit) : unit =
  let p fmt = Printf.ksprintf out fmt in
  let uid = ref 0 in
  let lbl pfx =
    incr uid;
    Printf.sprintf ".Lcpc_%s_%d" pfx !uid
  in
  let span_loop () =
    let lp = lbl "span" and ld = lbl "spend" in
    p "%s:\n    beq t0, t1, %s\n" lp ld;
    p
      "    lbu t2, 0(t0)\n\
      \    sb t2, 0(s5)\n\
      \    addi t0, t0, 1\n\
      \    addi s5, s5, 1\n\
      \    j %s\n"
      lp;
    p "%s:\n" ld
  in
  let cell_span reg =
    p "    addi t0, %s, 16\n    ld t1, 8(%s)\n    add t1, t0, t1\n" reg reg;
    span_loop ()
  in
  let arg_s = ".Lcpc_msg_arg"
  and exp_s = ".Lcpc_msg_exp"
  and got_s = ".Lcpc_msg_got"
  and tup_s = ".Lcpc_msg_tup"
  and elem_s = ".Lcpc_msg_elem" in
  let lit (start_l : string) (end_l : string) =
    p "    la t0, %s\n    la t1, %s\n" start_l end_l;
    span_loop ()
  in
  let prefix () =
    lit arg_s (arg_s ^ "_end");
    cell_span "s1";
    lit exp_s (exp_s ^ "_end");
    cell_span "s2";
    lit got_s (got_s ^ "_end")
  in
  p "    .section .text\n    .globl emo_check_param\nemo_check_param:\n";
  p
    "    addi sp, sp, -512\n\
    \    sd ra, 0(sp)\n\
    \    sd s0, 8(sp)\n\
    \    sd s1, 16(sp)\n\
    \    sd s2, 24(sp)\n";
  p
    "    sd s3, 32(sp)\n\
    \    sd s4, 40(sp)\n\
    \    sd s5, 48(sp)\n\
    \    sd s6, 56(sp)\n\
    \    sd s7, 64(sp)\n";
  p
    "    mv s0, a0\n\
    \    mv s1, a1\n\
    \    mv s2, a2\n\
    \    mv s3, a3\n\
    \    mv s4, a4\n\
    \    addi s5, sp, 128\n";
  p
    "    beqz s3, .Lcpc_tup\n\
    \    mv a0, s0\n\
    \    call emo_type_name\n\
    \    mv s6, a0\n\
    \    mv s7, a1\n";
  p
    "    ld t0, 8(s3)\n\
    \    sub t1, s7, s6\n\
    \    bne t0, t1, .Lcpc_fail_type\n\
    \    addi t1, s3, 16\n\
    \    li t3, 0\n";
  p
    ".Lcpc_kcmp:\n\
    \    beq t3, t0, .Lcpc_ok\n\
    \    add a4, s6, t3\n\
    \    lbu a4, 0(a4)\n\
    \    add a5, t1, t3\n\
    \    lbu a5, 0(a5)\n\
    \    bne a4, a5, .Lcpc_fail_type\n\
    \    addi t3, t3, 1\n\
    \    j .Lcpc_kcmp\n";
  p
    ".Lcpc_tup:\n\
    \    andi t0, s0, 31\n\
    \    li t1, 6\n\
    \    bne t0, t1, .Lcpc_fail_tname\n\
    \    andi t0, s0, -32\n\
    \    ld t1, 8(t0)\n\
    \    bne t1, s4, .Lcpc_fail_arity\n\
    \    j .Lcpc_ok\n";
  p
    ".Lcpc_fail_tname:\n\
    \    mv a0, s0\n\
    \    call emo_type_name\n\
    \    mv s6, a0\n\
    \    mv s7, a1\n";
  p ".Lcpc_fail_type:\n";
  prefix ();
  p "    mv t0, s6\n    mv t1, s7\n";
  span_loop ();
  p "    j .Lcpc_fail_do\n";
  p ".Lcpc_fail_arity:\n    mv s6, t1\n";
  prefix ();
  lit tup_s (tup_s ^ "_end");
  p "    addi t2, sp, 480\n    mv t4, t2\n";
  let dl = lbl "dec" in
  p
    "%s:\n\
    \    li t5, 10\n\
    \    remu t6, s6, t5\n\
    \    divu s6, s6, t5\n\
    \    addi t6, t6, 48\n\
    \    addi t2, t2, -1\n\
    \    sb t6, 0(t2)\n\
    \    bnez s6, %s\n"
    dl dl;
  p "    mv t0, t2\n    mv t1, t4\n";
  span_loop ();
  lit elem_s (elem_s ^ "_end");
  p
    ".Lcpc_fail_do:\n\
    \    addi a0, sp, 128\n\
    \    mv a1, s5\n\
    \    call emo_fail\n\
     .Lcpc_hang:\n\
    \    j .Lcpc_hang\n";
  p
    ".Lcpc_ok:\n\
    \    mv a0, s0\n\
    \    ld ra, 0(sp)\n\
    \    ld s0, 8(sp)\n\
    \    ld s1, 16(sp)\n\
    \    ld s2, 24(sp)\n";
  p
    "    ld s3, 32(sp)\n\
    \    ld s4, 40(sp)\n\
    \    ld s5, 48(sp)\n\
    \    ld s6, 56(sp)\n\
    \    ld s7, 64(sp)\n\
    \    addi sp, sp, 512\n\
    \    ret\n";
  let raw_ascii label text =
    p "%s:\n    .ascii \"%s\"\n%s_end:\n" label text label
  in
  p "    .section .rodata\n    .balign 1\n";
  raw_ascii arg_s "argument `";
  raw_ascii exp_s "` expects ";
  raw_ascii got_s ", got ";
  raw_ascii tup_s "a tuple of ";
  raw_ascii elem_s " elements";
  p "    .section .text\n"

let rec emit_expr env d (e : Emo_ir.expr) : unit =
  match e.Emo_ir.desc with
  | Check_arg { arg; spec } ->
      emit_expr env d arg;
      (* The kernel profile's native P_int64/P_float64 slots take raw
         words as they stand (the kernel's ABI: its mailbox bindings hold
         gate posts and boxed pointers it bit-masks, so a tagged type-name
         test reads raw bits as tags). In the user and app profiles an
         Unknown word is tagged like any other dynamic body's, so the
         check runs before the native argument unboxes it. *)
      if
        (not env.native) || env.region
        || (spec.Emo_ir.pc_kind <> "Int64" && spec.Emo_ir.pc_kind <> "Float64")
      then emit_param_check_call env spec
  | Const (Emo_ast.L_int i) ->
      (* native: the raw payload; dynamic: the static read-only cell *)
      if env.native then put env "    li a0, %Ld\n" i
      else put env "    la a0, %s\n" (cell_label env i 0)
  | Const (Emo_ast.L_bool b) ->
      put env "    li a0, %d\n" (if b then bool_true else bool_false)
  | Void_value -> put env "    li a0, %d\n" void_imm
  | Const (Emo_ast.L_char c) -> put env "    li a0, %d\n" (char_imm c)
  | Const (Emo_ast.L_byte n) -> put env "    li a0, %d\n" (byte_imm n)
  | Const (Emo_ast.L_float f) ->
      let cell = cell_label env (Int64.bits_of_float f) tag_float64 in
      if env.native then begin
        (* the raw bits into fa0, straight out of the read-only cell *)
        put env "    la t0, %s\n" cell;
        put env "    ld t0, 8(t0)\n";
        put env "    fmv.d.x fa0, t0\n"
      end
      else begin
        put env "    la a0, %s\n" cell;
        put env "    ori a0, a0, %d\n" tag_float64
      end
  | Const (Emo_ast.L_string s) ->
      (* the literal's static String cell (the numeric literals' rule):
         immortal, so every frame, thunk, and pass reads the one block *)
      put env "    la a0, %s\n" (string_cell env s);
      put env "    ori a0, a0, %d\n" tag_string
  | Var name when List.mem name env.cell_live ->
      (* a captured `var` reads through its cell: the slot holds the
         box, the box the live payload — the Box read's own shape, the
         borrow the site claims (read_claim) *)
      let slot = slot_offset env (cell_key name) in
      put env "    ld a0, %d(sp)\n" slot;
      put env "    andi a0, a0, -32\n";
      if env.native then
        (* the payload rides the box tagged; a native body's numeric
           read takes it raw (a shape no body reaches today — a body
           with a closure literal is never native) *)
        match e.Emo_ir.ety with
        | Emo_check.Float64 ->
            put env "    ld t0, 8(a0)\n";
            put env "    andi t0, t0, -32\n";
            put env "    fld fa0, 8(t0)\n"
        | Emo_check.Int64 ->
            put env "    ld a0, 8(a0)\n";
            put env "    andi a0, a0, -32\n";
            put env "    ld a0, 8(a0)\n"
        | _ -> put env "    ld a0, 8(a0)\n"
      else begin
        put env "    ld a0, 8(a0)\n";
        read_claim env e.Emo_ir.ety
      end
  | Var name -> (
      let slot = slot_offset env name in
      match env.cur with
      (* Native bodies honor the representation rule on every read: a
         raw local loads its payload; a tagged one — a pattern binding
         holds the boxed scrutinee — unboxes here, so a raw Int64/Float64
         reaches every consumer that trusts the rule. *)
      | Some f when env.native -> (
          if List.mem_assoc name f.raw then
            match List.assoc name f.raw with
            | Emo_check.Float64 -> put env "    fld fa0, %d(sp)\n" slot
            | _ -> (
                (* the loop's hot seat (feat/modern-desktop): the payload
                   rides its callee-saved register *)
                match List.assoc_opt name f.sregs with
                | Some i -> put env "    mv a0, %s\n" (sreg_name i)
                | None -> put env "    ld a0, %d(sp)\n" slot)
          else
            match e.Emo_ir.ety with
            | Emo_check.Int64 ->
                put env "    ld a0, %d(sp)\n" slot;
                put env "    andi a0, a0, -32\n";
                put env "    ld a0, 8(a0)\n"
            | Emo_check.Float64 ->
                put env "    ld a0, %d(sp)\n" slot;
                put env "    andi t0, a0, -32\n";
                put env "    fld fa0, 8(t0)\n"
            | _ -> put env "    ld a0, %d(sp)\n" slot)
      | _ -> put env "    ld a0, %d(sp)\n" slot)
  | Binary (op, l, r) ->
      emit_binary env d e.Emo_ir.ety ~boxed:(not env.native) op l r
  | Unary (op, x) -> emit_unary env d e.Emo_ir.ety ~boxed:(not env.native) op x
  | Cond { c; t; e } ->
      let l_else = fresh_label env "else" in
      let l_end = fresh_label env "endif" in
      emit_expr env d c;
      put env "    andi t0, a0, 16\n";
      put env "    beqz t0, %s\n" l_else;
      emit_expr env d t;
      put env "    j %s\n" l_end;
      put env "%s:\n" l_else;
      emit_expr env d e;
      put env "%s:\n" l_end
  | Call { func; args } -> (
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the riscv64 target does not support a call to the foreign \
                 definition `%s` yet"
                func));
      match List.assoc_opt func env.fsigs with
      | Some conv ->
          emit_typed_call env d func conv args;
          pool_result env e.Emo_ir.ety;
          pool_call_answer env conv.cresult e.Emo_ir.ety
      | None ->
          emit_dynamic_call env d args ~from:0 ~invoke:(fun _area ->
              put env "    call %s\n" (func_label func));
          pool_result env e.Emo_ir.ety;
          pool_number env e.Emo_ir.ety;
          (* a dynamic callee answers the tagged word; a raw numeric
             consumer reads the payload *)
          unbox_if_numeric env e.Emo_ir.ety)
  | Call_value { f; args } ->
      let fslot = temp_offset env d in
      emit_expr env (d + 1) f;
      put env "    sd a0, %d(sp)\n" fslot;
      emit_dynamic_call env (d + 1) args ~from:0 ~invoke:(fun area ->
          put env "    ld t0, %d(sp)\n" (fslot + area);
          put env "    andi t0, t0, -32\n";
          put env "    ld t2, 8(t0)\n";
          put env "    jalr t2\n");
      pool_result env e.Emo_ir.ety;
      pool_number env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Spawn_value { f; args } ->
      (* `do f(...)` as a value: the closure word and the tagged
         arguments spill consecutively, and the thunk (queued below)
         calls the closure on the child's stack *)
      let fslot = temp_offset env d in
      emit_expr env (d + 1) f;
      put env "    sd a0, %d(sp)\n" fslot;
      List.iteri
        (fun i arg ->
          emit_expr env (d + 1 + List.length args) arg;
          box_if_numeric env arg.Emo_ir.ety;
          put env "    sd a0, %d(sp)\n" (temp_offset env (d + 1 + i)))
        args;
      let label = fresh_label env "spawn_thunk" in
      env.spawns <- (label, Spawn_closure (List.length args)) :: env.spawns;
      put env "    la a0, %s\n" label;
      put env "    li a1, %d\n" (List.length args + 1);
      put env "    addi a2, sp, %d\n" fslot;
      call_runtime env "emo_spawn";
      pool_result env e.Emo_ir.ety
  | Do_spawn { func; args } ->
      (* `do f(...)`: the arguments evaluate eagerly in the spawning
         process (the escape point boxes them), the thunk delivers them
         through the child's psABI registers or the dynamic words, and
         the answer is the child's Pid *)
      let n = List.length args in
      List.iteri
        (fun i arg ->
          emit_expr env (d + n) arg;
          box_if_numeric env arg.Emo_ir.ety;
          put env "    sd a0, %d(sp)\n" (temp_offset env (d + i)))
        args;
      let conv =
        match List.assoc_opt func env.fsigs with
        | Some conv -> conv
        | None -> dynamic_conv n
      in
      let label = fresh_label env "spawn_thunk" in
      env.spawns <- (label, Spawn_def (func, conv)) :: env.spawns;
      put env "    la a0, %s\n" label;
      put env "    li a1, %d\n" n;
      put env "    addi a2, sp, %d\n" (temp_offset env d);
      call_runtime env "emo_spawn";
      pool_result env e.Emo_ir.ety
  | Closure { cparams; cbody } -> emit_closure_creation env d cparams cbody
  | Global fname -> emit_def_value env fname
  | Interpolate parts -> emit_interpolate env d parts
  | Tuple es ->
      emit_seq env d es tag_tuple;
      pool_result env e.Emo_ir.ety
  | Array_lit es ->
      emit_seq env d es tag_array;
      pool_result env e.Emo_ir.ety
  | Index (b, i) ->
      (* the element answers in its own word when the array ran raw
         numbers (its header carries -1, a value no allocation writes);
         a tagged array's numeric cell is read out for the native frame
         and boxed for the dynamic one — the word a raw builder's
         to_array handed over is a payload, not a pointer (emo-desktop
         A8.1's raw-index rule, now reading both representations) *)
      if env.native then begin
        emit_index env d b i;
        match e.Emo_ir.ety with
        | Emo_check.Int64 ->
            let l = fresh_label env "rawel" in
            put env "    bltz t6, %s\n" l;
            put env "    andi a0, a0, -32\n";
            put env "    ld a0, 8(a0)\n";
            put env "%s:\n" l
        | Emo_check.Float64 ->
            let l = fresh_label env "rawelf" in
            put env "    bltz t6, %s\n" l;
            put env "    andi t0, a0, -32\n";
            put env "    fld fa0, 8(t0)\n";
            put env "%s:\n" l
        | _ ->
            (* a gradual element — a received message's, an untyped
               parameter's — is the tagged world's even in a native
               frame: a raw array's payload boxes before anything reads
               it as a word (the claim's call spends t6, so the box
               comes first). A raw 198 read as a pointer is a Tuple. *)
            let l = fresh_label env "rawboxn" in
            put env "    bgez t6, %s\n" l;
            put env "    call emo_box_i64\n";
            put env "%s:\n" l;
            read_claim env e.Emo_ir.ety
      end
      else begin
        emit_index env d b i;
        let l = fresh_label env "rawbox" in
        put env "    bgez t6, %s\n" l;
        (* the box is born claimed and pooled here (TOFIX T-14) *)
        box_result env "emo_box_i64";
        put env "%s:\n" l;
        read_claim env e.Emo_ir.ety
      end
  | Field_read { obj; name } -> (
      match obj.Emo_ir.ety with
      | Emo_check.StructType _ | Emo_check.ClassType _ ->
          emit_expr env d obj;
          put env "    andi a0, a0, -32\n";
          let idx = field_index env obj.Emo_ir.ety name in
          put env "    ld a0, %d(a0)\n" (16 + (8 * idx));
          read_claim env e.Emo_ir.ety;
          (* the field's word, read raw in a native frame as the element
             above is *)
          unbox_if_numeric env e.Emo_ir.ety
      | _ ->
          (* a dynamic receiver: the field resolves by name through the
             struct's field table (the c target's emo_field_by_name) *)
          let spill = temp_offset env d in
          emit_expr env (d + 1) obj;
          put env "    andi a0, a0, -32\n";
          put env "    sd a0, %d(sp)\n" spill;
          put env "    ld t0, 8(a0)\n";
          let nlabel = string_label env name in
          put env "    la a1, %s\n" nlabel;
          put env "    li a2, %d\n" (String.length name);
          put env "    call emo_field_index\n";
          put env "    ld t0, %d(sp)\n" spill;
          put env "    slli t1, a0, 3\n";
          put env "    add t0, t0, t1\n";
          put env "    ld a0, 16(t0)\n";
          read_claim env e.Emo_ir.ety)
  | Method { self_; name; args } -> (
      emit_method env d e.Emo_ir.ety ~boxed:(not env.native) self_ name args;
      (* every method answers a claimed word (T8.7's pool): the Emo
         methods retain at return, the Atomic helpers take their own,
         the Box accessors answer borrows the site claims — the Array's
         `sort` answers the receiver itself, a borrow *)
      match self_.Emo_ir.ety with
      | Emo_check.BoxType _ ->
          (* a static Box receiver's `read` and `replace` claim at their
             own site in emit_method; a second claim here, keyed on the
             payload's type, pooled a `Block` payload twice (the loud
             overflow) and pooled an instance or interface payload once
             more than it retained — the Elm loop's sink and tree, read
             per event, released one claim too many (emo-desktop A8.3) *)
          ()
      | Emo_check.ArrayType _ ->
          (* append answers a fresh array, born claimed (TOFIX T-14): the
             site pools it; sort and length answer the receiver itself, a
             borrow, or the raw count *)
          if name = "append" then adopt env
      | Emo_check.BuilderType elem ->
          if
            (* to_array answers a fresh array born claimed; to_string
               answers a fresh String born claimed; get answers a
               claimed word through the tagged entry (a dynamic frame's
               read, or a native frame's bare builder — its element type
               stays Unknown, so the value keeps the tagged word the
               representation rule promises); the raw entry's read in a
               native frame hands the value itself over, no claim owed
               (TOFIX T-14); push answers the builder itself, a borrow *)
            name = "to_array" || name = "to_string"
          then adopt env
          else if name = "get" then
            if env.native && elem <> Emo_check.Unknown then () else adopt env
      | Emo_check.Unknown -> (
          (* a dynamic receiver: the borrow answers (the Box accessors)
             claim at this site; everything else — the instance's
             methods and the Atomic's ops — answers a claim of its own
             (T8.7's pool). append answers a fresh array and length a
             fresh box, both born claimed (TOFIX T-14); sort answers
             the receiver itself *)
          match name with
          | "read" | "replace" -> read_claim env e.Emo_ir.ety
          | "sort" -> ()
          | "append" | "length" -> adopt env
          | _ -> pool_result env e.Emo_ir.ety)
      | _ -> pool_result env e.Emo_ir.ety)
  | Make_enum { enum_name; member } ->
      put env "    li a0, %d\n" (enum_imm env enum_name member)
  | Box_new arg ->
      emit_expr env (d + 1) arg;
      box_if_numeric env arg.Emo_ir.ety;
      put env "    call emo_box_new\n";
      pool_result env e.Emo_ir.ety
  | Atomic_new arg ->
      emit_expr env (d + 1) arg;
      box_if_numeric env arg.Emo_ir.ety;
      put env "    call emo_atomic_new\n"
  | Builtin { name = "println"; args = [ arg ] } ->
      emit_expr env d arg;
      box_if_numeric env arg.Emo_ir.ety;
      call_runtime env "emo_println"
  | Builtin { name = "halt"; args = [] } -> put env "    li a7, 8\n    ecall\n"
  | Builtin { name = "device_wait"; args = [] } ->
      (* T3.7: the kernel sleeps until the device world wakes it — the
         park is state 4 (device-wait), the resume is this call's own
         return, and the ISR's wake (emo_sched_wake_console) is what
         brings the process back. A send to a device-waiter does not
         wake it: requests queue in its mailbox for the next pump. *)
      call_runtime env "emo_park_console"
  | Builtin { name = "device_wake"; args = [] } ->
      (* EmoOS T8.11: a driver that filled a ring for another
         device-waiter wakes the device world itself — the ISR's wake,
         masked, from process context. *)
      call_runtime env "emo_device_wake"
  | Builtin { name = "ecall"; args = [ _; _; _; _; _; _; _ ] as args } ->
      (* T4.2: the machine's syscall instruction, raw — the user side of
         the gate. The verb and its six words ride a7 and a0..a5 across
         the instruction; the answer comes back in a0, the gate's own
         convention (>= 0 the payload, < 0 the refusal's reason). *)
      if env.native then begin
        (* inline: the seven words evaluate, spill, and load raw — no
           boxing, the instruction takes raw words and answers one —
           then shift into the ABI's places. Nothing allocated. *)
        List.iteri
          (fun i arg ->
            emit_expr env (d + 7) arg;
            put env "    sd a0, %d(sp)\n" (temp_offset env (d + i)))
          args;
        List.iteri
          (fun i _ ->
            put env "    ld a%d, %d(sp)\n" i (temp_offset env (d + i)))
          args;
        put env "    mv a7, a0\n";
        put env "    mv a0, a1\n";
        put env "    mv a1, a2\n";
        put env "    mv a2, a3\n";
        put env "    mv a3, a4\n";
        put env "    mv a4, a5\n";
        put env "    mv a5, a6\n";
        put env "    ecall\n"
      end
      else begin
        (* the tagged world boxes its way in: emo_sys_ecall decodes the
           seven cells, runs the instruction, and boxes the answer —
           born claimed, adopted here (TOFIX T-14) *)
        emit_args_from env d ~from:0 args;
        call_runtime env "emo_sys_ecall";
        pool_number env e.Emo_ir.ety
      end
  | Builtin { name = "ecall"; args } ->
      refuse
        (Printf.sprintf
           "the `ecall` builtin with %d arguments — it takes the verb and \
            exactly six words"
           (List.length args))
  | Builtin { name = "fork_self"; args = [] } ->
      (* emo-desktop M38's A38.2: the machine's fork with the compiler's
         own context — emo_fork_call spills the callee-saved set, hands
         the saved sp and the resume label to verb 52, and both worlds
         return through the one epilogue (the child with 0). A dynamic
         body boxes the raw answer. *)
      call_runtime env "emo_fork_call";
      if not env.native then box_result env "emo_box_i64"
  | Builtin { name = "fork_self"; args } ->
      refuse
        (Printf.sprintf "the `fork_self` builtin takes no arguments, got %d"
           (List.length args))
  | Builtin { name = "user_spawn"; args = [ entry; stack ] } ->
      (* T4.4: the process service's word — a new user process enters
         the image's program on the fresh stack, and the raw pid number
         comes back. The helper is raw in, raw out; the dynamic body
         converts at the call site. *)
      emit_expr env (d + 2) entry;
      put env "    sd a0, %d(sp)\n" (temp_offset env d);
      emit_expr env (d + 2) stack;
      if env.native then begin
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        call_runtime env "emo_user_spawn"
      end
      else begin
        (* the tagged words decode, the call runs, the answer boxes *)
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        put env "    andi t0, a0, -32\n";
        put env "    ld a0, 8(t0)\n";
        put env "    andi t0, a1, -32\n";
        put env "    ld a1, 8(t0)\n";
        call_runtime env "emo_user_spawn";
        box_result env "emo_box_i64"
      end
  | Builtin
      { name = "user_replace"; args = [ pid; entry; stack; arena; arena_end ] }
    ->
      (* T1.4b3b: the in-place exec — the process service reaps the
         calling slot and dresses it with the new image's entry, stack
         and arena; the same pid runs on. Native only; the interpreter
         refuses the name upstream. *)
      if not env.native then
        refuse "the `user_replace` builtin needs the native riscv64 profile"
      else begin
        let pid_slot = temp_offset env d in
        let entry_slot = temp_offset env (d + 1) in
        let stack_slot = temp_offset env (d + 2) in
        let arena_slot = temp_offset env (d + 3) in
        emit_expr env (d + 5) pid;
        put env "    sd a0, %d(sp)\n" pid_slot;
        emit_expr env (d + 5) entry;
        put env "    sd a0, %d(sp)\n" entry_slot;
        emit_expr env (d + 5) stack;
        put env "    sd a0, %d(sp)\n" stack_slot;
        emit_expr env (d + 5) arena;
        put env "    sd a0, %d(sp)\n" arena_slot;
        emit_expr env (d + 5) arena_end;
        put env "    mv a4, a0\n";
        put env "    ld a3, %d(sp)\n" arena_slot;
        put env "    ld a2, %d(sp)\n" stack_slot;
        put env "    ld a1, %d(sp)\n" entry_slot;
        put env "    ld a0, %d(sp)\n" pid_slot;
        call_runtime env "emo_user_replace"
      end
  | Builtin { name = "gate_reply"; args = [ target; answer ] } ->
      (* T4.4: a service's answer to the gate's parked caller — the
         target's raw pid names the waiter, the raw answer lands in
         that caller's own trap frame and the wake is this helper's
         alone. *)
      emit_expr env (d + 2) target;
      put env "    sd a0, %d(sp)\n" (temp_offset env d);
      emit_expr env (d + 2) answer;
      if env.native then begin
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        call_runtime env "emo_gate_reply"
      end
      else begin
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        put env "    andi t0, a0, -32\n";
        put env "    ld a0, 8(t0)\n";
        put env "    andi t0, a1, -32\n";
        put env "    ld a1, 8(t0)\n";
        call_runtime env "emo_gate_reply"
      end
  | Builtin { name = "gate_reply_waiting"; args = [ target; answer; verb ] } ->
      (* T18.4-followup: the reply that requires the wait — the input
         service's answers ride parked serves, the hold and the stash,
         so the word's addressee can be gone by the time the answer
         exists, or parked on a different verb entirely (a stale ask's
         serve would inject its event into another transaction's
         answer slot). The target still parked at its gate-wait ON
         THIS VERB gets the answer and the wake, exactly `gate_reply`'s;
         anything else takes the drop, the word unanswered, the machine
         going on. *)
      emit_expr env (d + 3) target;
      put env "    sd a0, %d(sp)\n" (temp_offset env d);
      emit_expr env (d + 3) verb;
      put env "    sd a0, %d(sp)\n" (temp_offset env (d + 1));
      emit_expr env (d + 3) answer;
      if env.native then begin
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        put env "    ld a2, %d(sp)\n" (temp_offset env (d + 1));
        call_runtime env "emo_gate_reply_checked"
      end
      else begin
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" (temp_offset env d);
        put env "    ld a2, %d(sp)\n" (temp_offset env (d + 1));
        put env "    andi t0, a0, -32\n";
        put env "    ld a0, 8(t0)\n";
        put env "    andi t0, a1, -32\n";
        put env "    ld a1, 8(t0)\n";
        call_runtime env "emo_gate_reply_checked"
      end
  | Builtin { name = "gate_post"; args = [ target; word ] } ->
      (* EmoOS T8.11: a request word into a service's mailbox by its raw
         pid — the shim's own post for a gate route, from a kernel
         process, masked around the mailbox's touch. *)
      emit_expr env (d + 2) target;
      put env "    sd a0, %d(sp)\n" (temp_offset env d);
      emit_expr env (d + 2) word;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" (temp_offset env d);
      if not env.native then begin
        put env "    andi t0, a0, -32\n";
        put env "    ld a0, 8(t0)\n";
        put env "    andi t0, a1, -32\n";
        put env "    ld a1, 8(t0)\n"
      end;
      call_runtime env "emo_kernel_post"
  | Builtin { name = "pid_num"; args = [ p ] } ->
      (* T4.4: the raw machine sees a pid as its number — the kernel's
         handoff cells carry numbers, not Pid words. The Pid word is
         tagged in both worlds; the answer boxes back in a dynamic
         body. *)
      emit_expr env (d + 1) p;
      call_runtime env "emo_pid_num";
      if not env.native then box_result env "emo_box_i64"
  | Builtin { name = "pid_at"; args = [ n ] } ->
      (* T8.16: the conversion's other half — the cell's number boxed
         into the Pid a send takes, the client that reads a service by
         its cell and speaks to it. The dynamic input is the tagged
         box; the helper takes the raw number. *)
      emit_expr env (d + 1) n;
      if not env.native then begin
        put env "    andi a0, a0, -32\n";
        put env "    ld a0, 8(a0)\n"
      end;
      call_runtime env "emo_pid_at";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "self_pid"; args = [] } ->
      call_runtime env "emo_self_pid";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "fence"; args = [] } ->
      (* the full sequential-consistency barrier, ordinary and volatile
         accesses alike; `fence` answers nothing, like `halt` *)
      put env "    fence rw, rw\n"
  | Builtin { name = "sfence"; args = [] } ->
      (* The address-translation fence (EmoOS T8.5): the whole TLB,
         every address space — what a live page table's new entries owe
         the hardware before its walks may be trusted. The switch's own
         fences cover the satp writes; this is the mapping-change
         leaf beside them. *)
      put env "    sfence.vma zero, zero\n"
  | Builtin { name = "peek8"; args = [ addr ] } ->
      emit_expr env (d + 1) addr;
      if env.native then begin
        (* the volatile byte load, inline: the raw address is already in
           a0, the answer is the Byte immediate — one instruction, in
           program order, nothing allocated (T2.3) *)
        put env "    lbu t0, 0(a0)\n";
        put env "    slli a0, t0, 4\n";
        put env "    ori a0, a0, 7\n"
      end
      else begin
        box_if_numeric env addr.Emo_ir.ety;
        call_runtime env "emo_peek8"
      end
  | Builtin { name = "peek64"; args = [ addr ] } -> (
      (* the volatile word load, inline: raw address in, raw payload
         out — an MMIO read allocates nothing. The address in a loop's
         hot seat reads straight off the seat (feat/modern-desktop). *)
      match (env.native, mapped_seat env addr) with
      | true, Some r -> put env "    ld a0, 0(%s)\n" r
      | true, None ->
          emit_expr env (d + 1) addr;
          put env "    ld a0, 0(a0)\n"
      | false, _ ->
          emit_expr env (d + 1) addr;
          box_if_numeric env addr.Emo_ir.ety;
          call_runtime env "emo_peek64";
          (* the helper's box is born claimed: the site adopts it *)
          pool_number env e.Emo_ir.ety;
          unbox_if_numeric env e.Emo_ir.ety)
  | Builtin { name = "poke8"; args = [ addr; value ] } ->
      let addr_slot = temp_offset env d in
      emit_expr env (d + 1) addr;
      if env.native then begin
        (* the volatile byte store, inline: raw address, the value's
           Byte immediate decodes with the shift *)
        put env "    sd a0, %d(sp)\n" addr_slot;
        emit_expr env (d + 1) value;
        put env "    srli t1, a0, 4\n";
        put env "    ld t0, %d(sp)\n" addr_slot;
        put env "    sb t1, 0(t0)\n"
      end
      else begin
        box_if_numeric env addr.Emo_ir.ety;
        put env "    sd a0, %d(sp)\n" addr_slot;
        emit_expr env (d + 1) value;
        box_if_numeric env value.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" addr_slot;
        call_runtime env "emo_poke8"
      end
  | Builtin { name = "poke64"; args = [ addr; value ] } ->
      let addr_slot = temp_offset env d in
      if env.native then
        (* the volatile word store, inline: raw address, raw payload —
           the seats store straight (feat/modern-desktop) *)
        match (mapped_seat env addr, mapped_seat env value) with
        | Some ra, Some rv -> put env "    sd %s, 0(%s)\n" rv ra
        | ra_seat, rv_seat -> (
            (match ra_seat with
            | Some r -> ()
            | None ->
                emit_expr env (d + 1) addr;
                put env "    sd a0, %d(sp)\n" addr_slot);
            (match rv_seat with
            | Some r -> put env "    mv a0, %s\n" r
            | None -> emit_expr env (d + 1) value);
            match ra_seat with
            | Some r -> put env "    sd a0, 0(%s)\n" r
            | None ->
                put env "    ld t0, %d(sp)\n" addr_slot;
                put env "    sd a0, 0(t0)\n")
      else begin
        (* the boxed road keeps the address's own emission — the seat
           road above is the only one that reads it off a register
           (feat/modern-desktop) *)
        emit_expr env (d + 1) addr;
        box_if_numeric env addr.Emo_ir.ety;
        put env "    sd a0, %d(sp)\n" addr_slot;
        emit_expr env (d + 1) value;
        box_if_numeric env value.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" addr_slot;
        call_runtime env "emo_poke64"
      end
  | Builtin { name = "peek32"; args = [ addr ] } ->
      emit_expr env (d + 1) addr;
      if env.native then
        (* the volatile 32-bit load, inline (T7.1): raw address in, the
           zero-extended word the raw payload — lwu, for lw would sign-
           extend the top bit and the word is unsigned (the wall clock's
           low half, emo-desktop M26, was the first word to catch it) *)
        put env "    lwu a0, 0(a0)\n"
      else begin
        box_if_numeric env addr.Emo_ir.ety;
        call_runtime env "emo_peek32";
        pool_number env e.Emo_ir.ety;
        unbox_if_numeric env e.Emo_ir.ety
      end
  | Builtin { name = "poke32"; args = [ addr; value ] } ->
      let addr_slot = temp_offset env d in
      emit_expr env (d + 1) addr;
      if env.native then begin
        (* the volatile 32-bit store, inline (T7.1): the value must fit
           the width — no Int32 type guards it yet, so the runtime check
           is the loud end, never a silent truncation (the Byte lane's
           rule) *)
        put env "    sd a0, %d(sp)\n" addr_slot;
        emit_expr env (d + 1) value;
        put env "    li t1, 0x100000000\n";
        put env "    bltu a0, t1, 1f\n";
        put env "    la a0, msg_poke32_range\n";
        put env "    la a1, msg_poke32_range_end\n";
        put env "    call emo_fail\n";
        put env "1:\n";
        put env "    ld t0, %d(sp)\n" addr_slot;
        put env "    sw a0, 0(t0)\n"
      end
      else begin
        box_if_numeric env addr.Emo_ir.ety;
        put env "    sd a0, %d(sp)\n" addr_slot;
        emit_expr env (d + 1) value;
        box_if_numeric env value.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" addr_slot;
        call_runtime env "emo_poke32"
      end
  | Bytes_new n ->
      (* the zero-filled byte buffer, a String-layout block of its own
         kind (T8.24). The length rides raw: a boxed one detags inline
         — the parity word's payload, two instructions, nothing
         allocated. The shared box_if_numeric spent a cell per
         construction, and the engines construct per operation —
         Ed25519's field elements alone walked a megabyte dry in two
         signatures. *)
      emit_expr env (d + 1) n;
      if not env.native then begin
        put env "    andi a0, a0, -32\n";
        put env "    ld a0, 8(a0)\n"
      end;
      call_runtime env "emo_bytes_new";
      pool_result env e.Emo_ir.ety
  | Builder_new ->
      (* the growing array's empty birth (T8.25): one backing Array of
         no elements, one cell holding zero and it; born claimed so the
         site's pool owns the birth and the frame's release brings the
         cell and backing home *)
      call_runtime env "emo_builder_new";
      pool_result env e.Emo_ir.ety
  | Make_exception { message; data } -> (
      (* the c host's own rule: no data passes the message cell through
         untouched; a data map renders its debug form beside the message
         when non-empty, through the runtime helper *)
      match data with
      | None -> emit_expr env (d + 1) message
      | Some data ->
          let msg_slot = temp_offset env d in
          emit_expr env (d + 1) message;
          put env "    sd a0, %d(sp)\n" msg_slot;
          emit_expr env (d + 1) data;
          put env "    mv a1, a0\n";
          put env "    ld a0, %d(sp)\n" msg_slot;
          call_runtime env "emo_make_exception_data")
  | Map_lit pairs ->
      (* the metal's Map (step 91): the empty table first, then each
         pair's insert — the map's word spilled across the pairs the
         Bytes family's way, the birth pooled once *)
      call_runtime env "emo_map_new_empty";
      pool_result env e.Emo_ir.ety;
      let m_slot = temp_offset env d in
      put env "    sd a0, %d(sp)\n" m_slot;
      List.iter
        (fun pair ->
          emit_expr env (d + 1) pair;
          put env "    mv a1, a0\n";
          put env "    ld a0, %d(sp)\n" m_slot;
          call_runtime env "emo_map_insert_pair";
          put env "    sd a0, %d(sp)\n" m_slot)
        pairs;
      put env "    ld a0, %d(sp)\n" m_slot
  | Global_var g ->
      (* the module-level `var`'s cell: the read takes one claim of the
         word the cell owns and pools it, the raw numeric consumer
         unboxing after — the c host's read *)
      put env "    la t0, %s\n" (global_cell g);
      put env "    ld a0, 0(t0)\n";
      read_claim env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  (* ---- The GC heap's doors (step 91, docs/gc-heap.md): the raw
     memory family's lowering shape — the numeric args box first, one
     `emo_gc_*` runtime helper per door answers tagged, the native
     consumer unboxes after. The guards live in the helpers; a refused
     door is `emo_fail`'s announce, the loud end every other runtime
     limit takes. ---- *)
  | Builtin { name = "heap_new"; args = [ n ] } ->
      emit_expr env (d + 1) n;
      box_if_numeric env n.Emo_ir.ety;
      call_runtime env "emo_gc_heap_new";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "heap_load"; args = [ addr ] } ->
      emit_expr env (d + 1) addr;
      box_if_numeric env addr.Emo_ir.ety;
      call_runtime env "emo_gc_heap_load";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "heap_store"; args = [ addr; value ] } ->
      let addr_slot = temp_offset env d in
      emit_expr env (d + 1) addr;
      box_if_numeric env addr.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" addr_slot;
      emit_expr env (d + 1) value;
      box_if_numeric env value.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" addr_slot;
      call_runtime env "emo_gc_heap_store"
  | Builtin { name = "heap_carve"; args = [ addr; n; kind ] } ->
      let a_slot = temp_offset env d in
      let n_slot = temp_offset env (d + 1) in
      emit_expr env (d + 2) addr;
      box_if_numeric env addr.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" a_slot;
      emit_expr env (d + 2) n;
      box_if_numeric env n.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" n_slot;
      emit_expr env (d + 2) kind;
      box_if_numeric env kind.Emo_ir.ety;
      put env "    mv a2, a0\n";
      put env "    ld a1, %d(sp)\n" n_slot;
      put env "    ld a0, %d(sp)\n" a_slot;
      call_runtime env "emo_gc_heap_carve";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "heap_release"; args = [ h ] } ->
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      call_runtime env "emo_gc_heap_release"
  | Builtin { name = "heap_rebind"; args = [ h; addr ] } ->
      let h_slot = temp_offset env d in
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 1) addr;
      box_if_numeric env addr.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_heap_rebind";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "heap_slide"; args = [ pairs ] } ->
      emit_expr env (d + 1) pairs;
      call_runtime env "emo_gc_heap_slide";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "heap_float_bits"; args = [ f ] } ->
      emit_expr env (d + 1) f;
      box_if_numeric env f.Emo_ir.ety;
      call_runtime env "emo_gc_float_bits";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "heap_bits_float"; args = [ w ] } ->
      emit_expr env (d + 1) w;
      box_if_numeric env w.Emo_ir.ety;
      call_runtime env "emo_gc_bits_float";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "struct_get"; args = [ h; i ] } ->
      let h_slot = temp_offset env d in
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 1) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_struct_get";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "struct_set"; args = [ h; i; w ] } ->
      let h_slot = temp_offset env d in
      let i_slot = temp_offset env (d + 1) in
      emit_expr env (d + 2) h;
      box_if_numeric env h.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 2) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" i_slot;
      emit_expr env (d + 2) w;
      box_if_numeric env w.Emo_ir.ety;
      put env "    mv a2, a0\n";
      put env "    ld a1, %d(sp)\n" i_slot;
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_struct_set"
  | Builtin { name = "array_len"; args = [ h ] } ->
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      call_runtime env "emo_gc_array_len";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "array_get"; args = [ a; i ] } ->
      let h_slot = temp_offset env d in
      emit_expr env (d + 1) a;
      box_if_numeric env a.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 1) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_array_get";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "array_set"; args = [ a; i; w ] } ->
      let h_slot = temp_offset env d in
      let i_slot = temp_offset env (d + 1) in
      emit_expr env (d + 2) a;
      box_if_numeric env a.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 2) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" i_slot;
      emit_expr env (d + 2) w;
      box_if_numeric env w.Emo_ir.ety;
      put env "    mv a2, a0\n";
      put env "    ld a1, %d(sp)\n" i_slot;
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_array_set"
  | Builtin { name = "block_kind"; args = [ h ] } ->
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      call_runtime env "emo_gc_block_kind";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "block_size"; args = [ h ] } ->
      emit_expr env (d + 1) h;
      box_if_numeric env h.Emo_ir.ety;
      call_runtime env "emo_gc_block_size";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "float_array_get"; args = [ a; i ] } ->
      let h_slot = temp_offset env d in
      emit_expr env (d + 1) a;
      box_if_numeric env a.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 1) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_float_array_get";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "float_array_set"; args = [ a; i; w ] } ->
      let h_slot = temp_offset env d in
      let i_slot = temp_offset env (d + 1) in
      emit_expr env (d + 2) a;
      box_if_numeric env a.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" h_slot;
      emit_expr env (d + 2) i;
      box_if_numeric env i.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" i_slot;
      emit_expr env (d + 2) w;
      box_if_numeric env w.Emo_ir.ety;
      put env "    mv a2, a0\n";
      put env "    ld a1, %d(sp)\n" i_slot;
      put env "    ld a0, %d(sp)\n" h_slot;
      call_runtime env "emo_gc_float_array_set"
  | Builtin { name = "ref_new"; args = [ w ] } ->
      emit_expr env (d + 1) w;
      box_if_numeric env w.Emo_ir.ety;
      call_runtime env "emo_gc_ref_new";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "ref_read"; args = [ r ] } ->
      emit_expr env (d + 1) r;
      call_runtime env "emo_gc_ref_read";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name = "ref_write"; args = [ r; w ] } ->
      let r_slot = temp_offset env d in
      emit_expr env (d + 1) r;
      put env "    sd a0, %d(sp)\n" r_slot;
      emit_expr env (d + 1) w;
      box_if_numeric env w.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" r_slot;
      call_runtime env "emo_gc_ref_write"
  | Builtin { name = "ref_roots"; args = [] } ->
      call_runtime env "emo_gc_ref_roots";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "heap_blocks"; args = [] } ->
      call_runtime env "emo_gc_heap_blocks";
      pool_result env e.Emo_ir.ety
  | Builtin { name = "heap_words"; args = [] } ->
      call_runtime env "emo_gc_heap_words";
      pool_result env e.Emo_ir.ety;
      unbox_if_numeric env e.Emo_ir.ety
  | Builtin { name; _ } -> refuse (Printf.sprintf "the `%s` builtin" name)
  | Runtime_impl { name; _ } ->
      refuse (Printf.sprintf "the `%s` runtime implementation" name)
  | _ -> refuse (describe_expr e)

(* Evaluate the args, each spilled to its own slot first — later args
   may call over earlier results — then load them into a[from].. A raw
   numeric arg boxes first: these registers feed dynamic callees, whose
   tagged-word contract is the escape point. *)
and emit_args_from env d ~(from : int) (args : Emo_ir.expr list) : unit =
  if from + List.length args > 8 then
    refuse "a call with more than eight arguments";
  List.iteri
    (fun i arg ->
      let spill = temp_offset env (d + i) in
      emit_expr env (d + List.length args) arg;
      box_if_numeric env arg.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" spill)
    args;
  List.iteri
    (fun i _ ->
      put env "    ld a%d, %d(sp)\n" (from + i) (temp_offset env (d + i)))
    args

and emit_args env d (args : Emo_ir.expr list) : unit =
  emit_args_from env d ~from:0 args

(* A dynamic call whose arguments may exceed the register bank: the
   first `8 - from` arguments ride a[from]..a7, the rest take the psABI's
   stack area — sp lowers by the 16-byte-aligned area just before the
   call and raises right after it. The window shifts every sp-relative
   address by the same constant, so the extras copy out of their spill
   slots through the shifted offsets, and the invoke thunk reads any
   state it kept in a slot the same way. Nesting is safe: a window
   closes around its one call before anything else can open one. *)
and emit_dynamic_call env d ~(from : int) (args : Emo_ir.expr list)
    ~(invoke : int -> unit) : unit =
  let n = List.length args in
  let regs = 8 - from in
  List.iteri
    (fun i arg ->
      let spill = temp_offset env (d + i) in
      emit_expr env (d + n) arg;
      box_if_numeric env arg.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" spill)
    args;
  let stack = if n > regs then n - regs else 0 in
  let area = ((8 * stack) + 15) / 16 * 16 in
  List.iteri
    (fun i _ ->
      if i < regs then
        put env "    ld a%d, %d(sp)\n" (from + i) (temp_offset env (d + i)))
    args;
  if stack = 0 then invoke 0
  else begin
    put env "    addi sp, sp, -%d\n" area;
    List.iteri
      (fun i _ ->
        if i >= regs then begin
          let src = temp_offset env (d + i) + area in
          if src <= 2047 then begin
            put env "    ld t6, %d(sp)\n" src;
            put env "    sd t6, %d(sp)\n" (8 * (i - regs))
          end
          else begin
            put env "    li t6, %d\n" src;
            put env "    add t6, t6, sp\n";
            put env "    ld t6, 0(t6)\n";
            put env "    mv t5, t6\n";
            put env "    li t6, %d\n" (8 * (i - regs));
            put env "    add t6, t6, sp\n";
            put env "    sd t5, 0(t6)\n"
          end
        end)
      args;
    invoke area;
    put env "    addi sp, sp, %d\n" area
  end

(* ---- The typed-convention adapters (T2.1) ----

   The caller side. Dynamic context: args evaluate left to right as
   tagged words, each spilled to its own temp slot (later args may call
   over earlier results), then the registers fill from the slots — an
   Int64 or Float64 arg unboxes into its bank register, every other arg
   loads its tagged word — and a raw result boxes back into a0.
   Native context (T2.2): the args already hold their rule-1
   representations (raw Int64 in a0, raw Float64 in fa0, tagged
   otherwise), so spill and fill are plain moves — the boundary
   disappears. *)

and emit_typed_regs env d (kinds : param_kind list) : unit =
  List.iteri
    (fun i (k, reg) ->
      let spill = temp_offset env (d + i) in
      match k with
      | P_int64 ->
          put env "    ld a%d, %d(sp)\n" reg spill;
          put env "    andi a%d, a%d, -32\n" reg reg;
          put env "    ld a%d, 8(a%d)\n" reg reg
      | P_word -> put env "    ld a%d, %d(sp)\n" reg spill
      | P_float64 ->
          put env "    ld t0, %d(sp)\n" spill;
          put env "    andi t0, t0, -32\n";
          put env "    fld fa%d, 8(t0)\n" reg)
    (bank_assign kinds)

and emit_typed_regs_native env d (kinds : param_kind list) : unit =
  List.iteri
    (fun i (k, reg) ->
      let spill = temp_offset env (d + i) in
      match k with
      | P_float64 -> put env "    fld fa%d, %d(sp)\n" reg spill
      | _ -> put env "    ld a%d, %d(sp)\n" reg spill)
    (bank_assign kinds)

and emit_box_result env (r : result_kind) : unit =
  match r with
  | R_int64 -> box_result env "emo_box_i64"
  | R_float64 -> box_result env "emo_box_f64"
  | R_word | R_void -> ()

(* The callee side, at the return label: the dynamic body leaves the
   tagged result in a0; a typed result unboxes to its raw register.
   Only dynamic bodies run this — a native body already holds the rule-1
   representation. *)
and emit_unbox_result env (r : result_kind) : unit =
  match r with
  | R_int64 ->
      put env "    andi a0, a0, -32\n";
      put env "    ld a0, 8(a0)\n"
  | R_float64 ->
      put env "    andi t0, a0, -32\n";
      put env "    fld fa0, 8(t0)\n"
  | R_word | R_void -> ()

(* An Unknown-typed argument reaching a native Int64/Float64 parameter in
   the user and app profiles (TOFIX T-16): the word is a tagged cell — a
   dynamic call's answer, a Map read — and the native slot wants the raw
   payload. The kernel profile's native slots take raw words as they
   stand (the kernel's ABI), so there is nothing to convert there. *)
and emit_typed_arg_native env (spill : int) (arg : Emo_ir.expr)
    (k : param_kind option) : unit =
  match arg.Emo_ir.ety with
  | Emo_check.Float64 -> put env "    fsd fa0, %d(sp)\n" spill
  | Emo_check.Unknown ->
      (match k with
      | Some (P_int64 | P_float64) when env.region ->
          put env "    andi a0, a0, -32\n";
          put env "    ld a0, 8(a0)\n"
      | _ -> ());
      put env "    sd a0, %d(sp)\n" spill
  | _ -> put env "    sd a0, %d(sp)\n" spill

and emit_typed_args env d (conv : conv) (args : Emo_ir.expr list) : unit =
  (* the spills and the bank loads of a typed call, without the call
     itself — the shared shape of a direct call and the interface
     dispatch's table walk (T8.26) *)
  let n = List.length args in
  if env.native then begin
    List.iteri
      (fun i arg ->
        let spill = temp_offset env (d + i) in
        emit_expr env (d + n) arg;
        emit_typed_arg_native env spill arg (List.nth_opt conv.cparams i))
      args;
    emit_typed_regs_native env d conv.cparams
  end
  else begin
    List.iteri
      (fun i arg ->
        let spill = temp_offset env (d + i) in
        emit_expr env (d + n) arg;
        put env "    sd a0, %d(sp)\n" spill)
      args;
    emit_typed_regs env d conv.cparams
  end

and emit_typed_call env d (func : string) (conv : conv)
    (args : Emo_ir.expr list) : unit =
  if List.length args > 8 then refuse "a call with more than eight arguments";
  emit_typed_args env d conv args;
  put env "    call %s\n" (func_label func);
  if not env.native then emit_box_result env conv.cresult

(* A Tuple or Array literal: one block, allocated and filled — from the
   elements' static cells when every element is a plain integer literal
   (`emit_seq_static`), else the elements evaluate first (each spilled —
   boxed at the container boundary first) and the fill walks the spills. *)
and emit_seq env d (es : Emo_ir.expr list) (tag : int) : unit =
  let n = List.length es in
  match const_int_values es with
  | Some values -> emit_seq_static env n values tag
  | None -> emit_seq_elements env d es n tag

(* The constant fill (emo-desktop A14.2's lever): an aggregate of plain
   integer literals fills from one .rodata blob of its elements' static
   cells — the cells `cell_label` already mints for the dynamic
   literals, one word of image per element and a dozen instructions of
   text whatever the count, and no box born at build time. The elements
   are the same tagged words the dynamic path spills; the block's alloc
   and shape are the per-element path's. The frame's element temps
   (expr_depth's count) stay reserved and simply go unused. *)
and emit_seq_static env n (values : Int64.t array) (tag : int) : unit =
  let cells = Array.map (fun v -> cell_label env v 0) values in
  let label = Printf.sprintf "emo_arr_%d" (List.length env.arr_blobs) in
  env.arr_blobs <- (label, cells) :: env.arr_blobs;
  let const_region =
    match env.cur with
    | Some f when env.region && List.mem f.fname !const_thunks ->
        const_region_words := !const_region_words + (n + 1);
        true
    | _ -> false
  in
  put env "    li a0, %d\n" (n + 1);
  if const_region then call_runtime env "emo_alloc_const"
  else call_runtime env "emo_alloc";
  put env "    li t0, %d\n" n;
  put env "    sd t0, 8(a0)\n";
  put env "    mv t5, a0\n";
  let l_fill = fresh_label env "cellfill" in
  put env "    la t1, %s\n" label;
  put env "    addi t2, t5, 16\n";
  put env "    li t3, %d\n" n;
  put env "%s:\n" l_fill;
  put env "    beqz t3, %s\n" (l_fill ^ "_done");
  put env "    ld a0, 0(t1)\n";
  put env "    sd a0, 0(t2)\n";
  put env "    addi t1, t1, 8\n";
  put env "    addi t2, t2, 8\n";
  put env "    addi t3, t3, -1\n";
  put env "    j %s\n" l_fill;
  put env "%s_done:\n" l_fill;
  put env "    mv a0, t5\n";
  put env "    ori a0, a0, %d\n" tag;
  if not const_region then
    (* the birth's own claim (T18.1): the site pools it, the boundary's
       drain brings the block home — a const region's block claims
       nothing, the memo's own claim the only one *)
    put env "    call emo_retain\n"

and emit_seq_elements env d (es : Emo_ir.expr list) (n : int) (tag : int) : unit
    =
  List.iteri
    (fun i el ->
      emit_expr env (d + n) el;
      box_if_numeric env el.Emo_ir.ety;
      sp_store env "a0" (temp_offset env (d + i)))
    es;
  let const_region =
    (* a const initializer's blocks come from the const region (emo_riscv's
       runtime: the memo they park in is the image's shared static memory,
       and a builder's arena dies with the builder); the block's words are
       the region demand's to count *)
    match env.cur with
    | Some f when env.region && List.mem f.fname !const_thunks ->
        const_region_words := !const_region_words + (n + 1);
        true
    | _ -> false
  in
  put env "    li a0, %d\n" (n + 1);
  if const_region then call_runtime env "emo_alloc_const"
  else call_runtime env "emo_alloc";
  put env "    li t0, %d\n" n;
  put env "    sd t0, 8(a0)\n";
  let last_fill = 16 + (8 * (n - 1)) in
  (* the block rides t5 across every fill path: the retain calls spend
     a0, and the tag lands on the block at the end *)
  put env "    mv t5, a0\n";
  if n = 0 || (last_fill <= 2047 && temp_offset env (d + n - 1) <= 2047) then
    (* the unrolled fill: the aggregate holds every word it stores
       (T8.7's pool) — every element, the numeric cells included since
       the mailbox's accounting (T18.1) made them count *)
    List.iteri
      (fun i el ->
        put env "    ld a0, %d(sp)\n" (temp_offset env (d + i));
        put env "    call emo_retain\n";
        put env "    sd a0, %d(t5)\n" (16 + (8 * i)))
      es
  else begin
    (* The literal's span leaves the 12-bit immediate's reach on both
       sides — the fill's offsets off a0 and the spill's off sp — so
       the spilled elements walk into the block through two pointers:
       the register-plus-addi address CHECK.md 155 names, O(1) text
       for any n. The walk's state rides s1–s3 across the retain call,
       saved and restored around it; the s1 slot address carries the
       24 bytes the saves added to sp. *)
    let l_fill = fresh_label env "seqfill" in
    put env "    addi sp, sp, -24\n";
    put env "    sd s1, 0(sp)\n";
    put env "    sd s2, 8(sp)\n";
    put env "    sd s3, 16(sp)\n";
    put env "    addi s2, t5, 16\n";
    put env "    li t2, %d\n" (temp_offset env d + 24);
    put env "    add s1, t2, sp\n";
    put env "    li s3, %d\n" n;
    put env "%s:\n" l_fill;
    put env "    beqz s3, %s\n" (l_fill ^ "_done");
    put env "    ld a0, 0(s1)\n";
    put env "    call emo_retain\n";
    put env "    sd a0, 0(s2)\n";
    put env "    addi s1, s1, 8\n";
    put env "    addi s2, s2, 8\n";
    put env "    addi s3, s3, -1\n";
    put env "    j %s\n" l_fill;
    put env "%s_done:\n" l_fill;
    put env "    ld s1, 0(sp)\n";
    put env "    ld s2, 8(sp)\n";
    put env "    ld s3, 16(sp)\n";
    put env "    addi sp, sp, 24\n"
  end;
  put env "    mv a0, t5\n";
  put env "    ori a0, a0, %d\n" tag;
  if not const_region then
    (* the birth's own claim (T18.1): the site pools it, the boundary's
       drain brings the block home — a const region's block claims
       nothing, the memo's own claim the only one *)
    put env "    call emo_retain\n"

and emit_index env d (b : Emo_ir.expr) (i : Emo_ir.expr) : unit =
  let spill = temp_offset env d in
  emit_expr env (d + 1) b;
  put env "    andi a0, a0, -32\n";
  put env "    sd a0, %d(sp)\n" spill;
  emit_expr env (d + 1) i;
  (* the index's payload into t2: a typed Int64 in a native frame is
     raw in a0 already — boxing it only to read the cell back was a
     16-byte birth per read that no pool reclaims, the leak the fb core's
     table lookups made visible on the metal (emo-desktop A8.1) — and
     every other shape is a tagged cell *)
  if env.native && i.Emo_ir.ety = Emo_check.Int64 then put env "    mv t2, a0\n"
  else begin
    put env "    andi a0, a0, -32\n";
    put env "    ld t2, 8(a0)\n"
  end;
  put env "    ld t0, %d(sp)\n" spill;
  put env "    ld t1, 8(t0)\n";
  put env "    ld t6, 0(t0)\n";
  let l_oob = fresh_label env "idxoob" in
  put env "    bgeu t2, t1, %s\n" l_oob;
  put env "    slli t2, t2, 3\n";
  put env "    add t0, t0, t2\n";
  put env "    ld a0, 16(t0)\n";
  let l_ok = fresh_label env "idx" in
  put env "    j %s\n" l_ok;
  put env "%s:\n" l_oob;
  let label = string_label env "index out of bounds" in
  put env "    la a0, %s\n" label;
  put env "    la a1, %s_end\n" label;
  call_runtime env "emo_fail";
  put env "%s:\n" l_ok

and emit_binary env d (ty : Emo_check.t) ~(boxed : bool) (op : Emo_ast.binop)
    (l : Emo_ir.expr) (r : Emo_ir.expr) : unit =
  let bool_of_t0 () =
    put env "    slli t0, t0, 4\n    addi t0, t0, 1\n    mv a0, t0\n"
  in
  (* Comparisons key on the operand type (their own result is Bool). *)
  let ty = if ty = Emo_check.Bool then l.Emo_ir.ety else ty in
  (* A dynamic operand: the runtime dispatches on the values (the c
     target's emo_*_dyn family). A raw numeric operand boxes at the
     dynamic boundary — the helper reads tagged words. *)
  if l.Emo_ir.ety = Emo_check.Unknown || r.Emo_ir.ety = Emo_check.Unknown then (
    match op with
    | Emo_ast.Eq | Emo_ast.Ne ->
        emit_expr env (d + 1) l;
        box_if_numeric env l.Emo_ir.ety;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        box_if_numeric env r.Emo_ir.ety;
        put env "    ld a1, %d(sp)\n" spill;
        call_runtime env "emo_eq_deep";
        if op = Emo_ast.Ne then put env "    xori a0, a0, 16\n"
    | Emo_ast.Add | Emo_ast.Sub | Emo_ast.Mul ->
        emit_expr env (d + 1) l;
        box_if_numeric env l.Emo_ir.ety;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        box_if_numeric env r.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        let helper =
          match op with
          | Emo_ast.Add -> "emo_add_dyn"
          | Emo_ast.Sub -> "emo_sub_dyn"
          | _ -> "emo_mul_dyn"
        in
        call_runtime env helper;
        (* the door's answer arrives claimed — a number as a counted box,
           a String as a fresh block (TOFIX T-14): the site adopts it, and
           an expression the checker types numeric keeps the
           representation rule — the raw payload in a0 — so a dynamic
           operand inside a native body unboxes here, the Call arm's
           rule, the drain giving the cell back *)
        pool_door env;
        if not boxed then unbox_if_numeric env ty
    | Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge ->
        (* the operands ride in the source order, left then right:
           `>` and `>=` have their own doors, so a mixed pair refuses
           with the operator's own words and both kinds in order *)
        emit_expr env (d + 1) l;
        box_if_numeric env l.Emo_ir.ety;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        box_if_numeric env r.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        call_runtime env
          (match op with
          | Emo_ast.Lt -> "emo_lt_dyn"
          | Emo_ast.Le -> "emo_le_dyn"
          | Emo_ast.Gt -> "emo_gt_dyn"
          | _ -> "emo_ge_dyn")
    | Emo_ast.Div | Emo_ast.Mod | Emo_ast.Bit_and | Emo_ast.Bit_or
    | Emo_ast.Bit_xor | Emo_ast.Shl | Emo_ast.Shr ->
        (* the dynamic lanes (item 7(f)): the runtime dispatches on the
           values, Int64 and Byte only, with the evaluator's count and
           zero rules *)
        emit_expr env (d + 1) l;
        box_if_numeric env l.Emo_ir.ety;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        box_if_numeric env r.Emo_ir.ety;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        let helper =
          match op with
          | Emo_ast.Div -> "emo_div_dyn"
          | Emo_ast.Mod -> "emo_mod_dyn"
          | Emo_ast.Bit_and -> "emo_band_dyn"
          | Emo_ast.Bit_or -> "emo_bor_dyn"
          | Emo_ast.Bit_xor -> "emo_bxor_dyn"
          | Emo_ast.Shl -> "emo_shl_dyn"
          | _ -> "emo_shr_dyn"
        in
        call_runtime env helper;
        pool_door env;
        if not boxed then unbox_if_numeric env ty
    | (Emo_ast.And | Emo_ast.Or) as sop ->
        (* the short-circuit on checked operands: the left decides or
           the right answers, each side through the runtime's check —
           the build used to refuse these on a dynamic value where the
           evaluator runs them *)
        let op_id = if sop = Emo_ast.And then 0 else 1 in
        let short_word =
          if sop = Emo_ast.And then "    li a0, 1\n" else "    li a0, 17\n"
        in
        let l_end = fresh_label env "sc" in
        emit_expr env d l;
        put env "    li a1, %d\n" op_id;
        call_runtime env "emo_bool_checked";
        if sop = Emo_ast.And then put env "    beqz a0, %s\n" l_end
        else put env "    bnez a0, %s\n" l_end;
        emit_expr env d r;
        put env "    li a1, %d\n" op_id;
        call_runtime env "emo_bool_checked";
        put env "    slli a0, a0, 4\n";
        put env "    ori a0, a0, 1\n";
        put env "    j 1f\n";
        put env "%s:\n" l_end;
        put env "%s" short_word;
        put env "1:\n")
  else
    match (op, ty) with
    | ( ( Emo_ast.Add | Emo_ast.Sub | Emo_ast.Mul | Emo_ast.Bit_and
        | Emo_ast.Bit_or | Emo_ast.Bit_xor | Emo_ast.Shl | Emo_ast.Shr ),
        Emo_check.Int64 ) ->
        (match int_imm r op with
        | Some imm ->
            (* the literal's own immediate form (feat/modern-desktop):
               the right side never evaluates — the left rides its seat
               or a0 straight into the one instruction. The dynamic
               body's operand is the tagged cell: unboxed in place
               first, the same discipline the spill road runs. *)
            let lr =
              match mapped_seat env l with
              | Some s -> s
              | None ->
                  emit_expr env (d + 1) l;
                  if not env.native then begin
                    put env "    andi a0, a0, -32\n";
                    put env "    ld a0, 8(a0)\n"
                  end;
                  "a0"
            in
            put env "    %s a0, %s, %s\n" (int_imm_mnemonic op) lr imm
        | None ->
            let lr, rr = int_operands env d l r in
            let mnemonic =
              match op with
              | Emo_ast.Add -> "add"
              | Emo_ast.Sub -> "sub"
              | Emo_ast.Mul -> "mul"
              | Emo_ast.Bit_and -> "and"
              | Emo_ast.Bit_or -> "or"
              | Emo_ast.Bit_xor -> "xor"
              | Emo_ast.Shl -> "sll"
              | Emo_ast.Shr -> "sra"
              | _ -> assert false
            in
            put env "    %s a0, %s, %s\n" mnemonic lr rr);
        if boxed then box_result env "emo_box_i64"
    | ( ( Emo_ast.Add | Emo_ast.Sub | Emo_ast.Mul | Emo_ast.Bit_and
        | Emo_ast.Bit_or | Emo_ast.Bit_xor ),
        Emo_check.Byte ) ->
        (* the byte lane: in-type, wrapping modulo 256 — Byte is
           unsigned, the family rule the hosted targets already run.
           Operands are immediates: decode, op, re-encode *)
        emit_byte_pair env d l r;
        let mnemonic =
          match op with
          | Emo_ast.Add -> "add"
          | Emo_ast.Sub -> "sub"
          | Emo_ast.Mul -> "mul"
          | Emo_ast.Bit_and -> "and"
          | Emo_ast.Bit_or -> "or"
          | Emo_ast.Bit_xor -> "xor"
          | _ -> assert false
        in
        put env "    %s t0, t0, t1\n" mnemonic;
        put env "    andi t0, t0, 255\n";
        put env "    slli a0, t0, 4\n";
        put env "    ori a0, a0, 7\n"
    | (Emo_ast.Shl | Emo_ast.Shr), Emo_check.Byte ->
        (* a count of eight or more saturates at the width: the Byte
           answers 0, the same rule every hosted target runs *)
        emit_byte_pair env d l r;
        let saturated = fresh_label env "bshift" in
        put env "    li t2, 8\n";
        put env "    bgeu t1, t2, %s\n" saturated;
        put env "    %s t0, t0, t1\n"
          (if op = Emo_ast.Shl then "sll" else "srl");
        put env "    j 1f\n";
        put env "%s:\n" saturated;
        put env "    li t0, 0\n";
        put env "1:\n";
        put env "    andi t0, t0, 255\n";
        put env "    slli a0, t0, 4\n";
        put env "    ori a0, a0, 7\n"
    | (Emo_ast.Div | Emo_ast.Mod), Emo_check.Int64 ->
        (* the divisor is checked first: RISC-V's div/rem define x/0
           instead of trapping, and the language raises. INT64_MIN / -1
           needs no check — the hardware's wrap matches the c runtime's
           saturation. *)
        let lr, rr = int_operands env d l r in
        put env "    bnez %s, 1f\n" rr;
        put env "    la a0, msg_divzero\n";
        put env "    la a1, msg_divzero_end\n";
        put env "    call emo_fail\n";
        put env "1:\n";
        put env "    %s a0, %s, %s\n"
          (if op = Emo_ast.Div then "div" else "rem")
          lr rr;
        if boxed then box_result env "emo_box_i64"
    | (Emo_ast.Div | Emo_ast.Mod), Emo_check.Byte ->
        (* unsigned, and the divisor is checked first — the Int64 arm's
           discipline *)
        emit_byte_pair env d l r;
        put env "    bnez t1, 1f\n";
        put env "    la a0, msg_divzero\n";
        put env "    la a1, msg_divzero_end\n";
        put env "    call emo_fail\n";
        put env "1:\n";
        put env "    %s t0, t0, t1\n"
          (if op = Emo_ast.Div then "divu" else "remu");
        put env "    slli a0, t0, 4\n";
        put env "    ori a0, a0, 7\n"
    | (Emo_ast.Add | Emo_ast.Sub | Emo_ast.Mul | Emo_ast.Div), Emo_check.Float64
      ->
        emit_float_pair env d l r;
        if op = Emo_ast.Div then begin
          (* the evaluator refuses a zero divisor for floats too (IEEE
             would answer an infinity) *)
          put env "    li t0, 0\n";
          put env "    fcvt.d.w fa2, t0\n";
          put env "    feq.d t0, fa1, fa2\n";
          put env "    beqz t0, 1f\n";
          let label = string_label env "division by zero" in
          put env "    la a0, %s\n" label;
          put env "    la a1, %s_end\n" label;
          call_runtime env "emo_fail";
          put env "1:\n"
        end;
        let mnemonic =
          match op with
          | Emo_ast.Add -> "fadd.d"
          | Emo_ast.Sub -> "fsub.d"
          | Emo_ast.Mul -> "fmul.d"
          | Emo_ast.Div -> "fdiv.d"
          | _ -> assert false
        in
        put env "    %s fa0, fa0, fa1\n" mnemonic;
        (* the answer's word: an all-ones exponent is an infinity or a
           NaN — not a value in Emo, so the arithmetic that leaves the
           range refuses with the other targets' sentence (E3015). The
           branch skips the fail when the exponent is anything else —
           a finite answer. *)
        put env "    fmv.x.d t0, fa0\n";
        put env "    srli t0, t0, 52\n";
        put env "    andi t0, t0, 2047\n";
        put env "    li t1, 2047\n";
        put env "    bne t0, t1, 1f\n";
        let label = string_label env "float overflow" in
        put env "    la a0, %s\n" label;
        put env "    la a1, %s_end\n" label;
        call_runtime env "emo_fail";
        put env "1:\n";
        if boxed then box_result env "emo_box_f64"
    | Emo_ast.Add, Emo_check.String ->
        emit_expr env (d + 1) l;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        box_result env "emo_string_concat"
    | (Emo_ast.Eq | Emo_ast.Ne), Emo_check.Int64 ->
        let lr, rr = int_operands env d l r in
        put env "    sub t0, %s, %s\n" lr rr;
        if op = Emo_ast.Eq then put env "    seqz t0, t0\n"
        else put env "    snez t0, t0\n";
        bool_of_t0 ()
    | (Emo_ast.Eq | Emo_ast.Ne), Emo_check.String ->
        emit_expr env (d + 1) l;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        call_runtime env "emo_string_eq";
        if op = Emo_ast.Ne then put env "    xori a0, a0, 16\n"
    | ( (Emo_ast.Eq | Emo_ast.Ne),
        (Emo_check.Bool | Emo_check.Char | Emo_check.Byte | Emo_check.EnumType _)
      ) ->
        (* immediates: equal iff the words are identical *)
        emit_expr env (d + 1) l;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        put env "    ld t0, %d(sp)\n" spill;
        put env "    xor t0, t0, a0\n";
        if op = Emo_ast.Eq then put env "    seqz t0, t0\n"
        else put env "    snez t0, t0\n";
        bool_of_t0 ()
    | (Emo_ast.Eq | Emo_ast.Ne), _ ->
        (* content equality: instances, tuples, arrays, boxes *)
        emit_expr env (d + 1) l;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) r;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        call_runtime env "emo_eq_deep";
        if op = Emo_ast.Ne then put env "    xori a0, a0, 16\n"
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Int64 ->
        let lr, rr = int_operands env d l r in
        (match op with
        | Emo_ast.Lt -> put env "    slt t0, %s, %s\n" lr rr
        | Emo_ast.Gt -> put env "    slt t0, %s, %s\n" rr lr
        | Emo_ast.Le ->
            put env "    slt t0, %s, %s\n" rr lr;
            put env "    xori t0, t0, 1\n"
        | Emo_ast.Ge ->
            put env "    slt t0, %s, %s\n" lr rr;
            put env "    xori t0, t0, 1\n"
        | _ -> assert false);
        bool_of_t0 ()
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Byte ->
        (* unsigned bytes, so the decoded pair compares as plain ints *)
        emit_byte_pair env d l r;
        (match op with
        | Emo_ast.Lt -> put env "    slt t0, t0, t1\n"
        | Emo_ast.Gt -> put env "    slt t0, t1, t0\n"
        | Emo_ast.Le ->
            put env "    slt t0, t1, t0\n";
            put env "    xori t0, t0, 1\n"
        | Emo_ast.Ge ->
            put env "    slt t0, t0, t1\n";
            put env "    xori t0, t0, 1\n"
        | _ -> assert false);
        bool_of_t0 ()
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Float64 ->
        emit_float_pair env d l r;
        (match op with
        | Emo_ast.Lt -> put env "    flt.d t0, fa0, fa1\n"
        | Emo_ast.Le -> put env "    fle.d t0, fa0, fa1\n"
        | Emo_ast.Gt -> put env "    flt.d t0, fa1, fa0\n"
        | Emo_ast.Ge ->
            put env "    flt.d t0, fa1, fa0\n";
            put env "    xori t0, t0, 1\n"
        | _ -> assert false);
        bool_of_t0 ()
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.String ->
        (* the strings' byte order, the dynamic compare's arm — the c
           target's Gt/Ge swap onto Lt/Le *)
        let a, b =
          if op = Emo_ast.Gt || op = Emo_ast.Ge then (r, l) else (l, r)
        in
        emit_expr env (d + 1) a;
        let spill = temp_offset env d in
        put env "    sd a0, %d(sp)\n" spill;
        emit_expr env (d + 1) b;
        put env "    mv a1, a0\n";
        put env "    ld a0, %d(sp)\n" spill;
        call_runtime env
          (if op = Emo_ast.Lt || op = Emo_ast.Gt then "emo_lt_dyn"
           else "emo_le_dyn")
    | (Emo_ast.And | Emo_ast.Or), _ ->
        let l_end = fresh_label env "sc" in
        emit_expr env d l;
        put env "    andi t0, a0, 16\n";
        if op = Emo_ast.And then put env "    beqz t0, %s\n" l_end
        else put env "    bnez t0, %s\n" l_end;
        emit_expr env d r;
        put env "%s:\n" l_end
    | Emo_ast.Mod, Emo_check.Float64 ->
        (* the evaluator refuses a zero divisor, and the remainder is
           the exact binary long division (emo_fmod_d) *)
        emit_float_pair env d l r;
        put env "    li t0, 0\n";
        put env "    fcvt.d.w fa2, t0\n";
        put env "    feq.d t0, fa1, fa2\n";
        put env "    beqz t0, 1f\n";
        let label = string_label env "division by zero" in
        put env "    la a0, %s\n" label;
        put env "    la a1, %s_end\n" label;
        call_runtime env "emo_fail";
        put env "1:\n";
        call_runtime env "emo_fmod_d";
        if boxed then box_result env "emo_box_f64"
    | Emo_ast.Div, _ | Emo_ast.Mod, _ -> refuse "this operator on this type"
    | _ -> refuse "this operator on this type"

(* The int pair's operands (feat/modern-desktop): a mapped local's
   payload lives in its callee-saved seat and survives the other side's
   evaluation — the operation reads it straight, no spill, and when
   both sides sit in seats the operands cost nothing. Anything else
   takes the spill road. Answers (left, right) as the registers the
   operation composes on. *)
and int_operands env d (l : Emo_ir.expr) (r : Emo_ir.expr) : string * string =
  let seat e = mapped_seat env e in
  match (seat l, seat r) with
  | Some ls, Some rs -> (ls, rs)
  | Some ls, None ->
      emit_expr env (d + 1) r;
      put env "    mv t1, a0\n";
      (ls, "t1")
  | None, Some rs ->
      emit_expr env (d + 1) l;
      put env "    mv t0, a0\n";
      ("t0", rs)
  | None, None ->
      emit_expr env (d + 1) l;
      let spill = temp_offset env d in
      if env.native then put env "    sd a0, %d(sp)\n" spill
      else begin
        put env "    andi a0, a0, -32\n";
        put env "    ld t0, 8(a0)\n";
        put env "    sd t0, %d(sp)\n" spill
      end;
      emit_expr env (d + 1) r;
      if env.native then begin
        put env "    mv t1, a0\n";
        put env "    ld t0, %d(sp)\n" spill
      end
      else begin
        put env "    andi a0, a0, -32\n";
        put env "    ld t1, 8(a0)\n";
        put env "    ld t0, %d(sp)\n" spill
      end;
      ("t0", "t1")

(* The immediate a Const right operand folds to (feat/modern-desktop):
   addi/andi/ori/xori carry a 12-bit signed immediate — the exact value
   the literal names, sign-extension and all — and the shifts a 6-bit
   count. Sub folds as the negated addend. Anything else, the register
   road. *)
and int_imm (e : Emo_ir.expr) (op : Emo_ast.binop) : string option =
  match e.Emo_ir.desc with
  | Const (Emo_ast.L_int v) -> (
      match op with
      | Emo_ast.Add when v >= -2048L && v <= 2047L -> Some (Int64.to_string v)
      | Emo_ast.Sub when v >= -2047L && v <= 2048L ->
          Some (Int64.to_string (Int64.neg v))
      | (Emo_ast.Bit_and | Emo_ast.Bit_or | Emo_ast.Bit_xor)
        when v >= -2048L && v <= 2047L ->
          Some (Int64.to_string v)
      | (Emo_ast.Shl | Emo_ast.Shr) when v >= 0L && v <= 63L ->
          Some (Int64.to_string v)
      | _ -> None)
  | _ -> None

(* The immediate mnemonic of an arithmetic op (feat/modern-desktop):
   Sub already folded its negation into the immediate. *)
and int_imm_mnemonic (op : Emo_ast.binop) : string =
  match op with
  | Emo_ast.Add | Emo_ast.Sub -> "addi"
  | Emo_ast.Bit_and -> "andi"
  | Emo_ast.Bit_or -> "ori"
  | Emo_ast.Bit_xor -> "xori"
  | Emo_ast.Shl -> "slli"
  | Emo_ast.Shr -> "srai"
  | _ -> assert false

(* The Byte twin: immediates both, so decoding is a shift. Leaves the
   payloads in t0 (left) and t1 (right). *)
and emit_byte_pair env d (l : Emo_ir.expr) (r : Emo_ir.expr) : unit =
  let spill = temp_offset env d in
  emit_expr env (d + 1) l;
  put env "    srli t0, a0, 4\n";
  put env "    sd t0, %d(sp)\n" spill;
  emit_expr env (d + 1) r;
  put env "    srli t1, a0, 4\n";
  put env "    ld t0, %d(sp)\n" spill

(* The Float64 twin: payloads ride fa0/fa1. Field reads untag first —
   every heap access runs on the untagged pointer (Int64's tag is 0 and
   hides any slip, so the discipline is checked on the float paths).
   Native: the operands are raw in fa0 already, so the left spill is an
   fsd and the right lands in fa0 via a register move. *)
and emit_float_pair env d (l : Emo_ir.expr) (r : Emo_ir.expr) : unit =
  let spill = temp_offset env d in
  emit_expr env (d + 1) l;
  if env.native then put env "    fsd fa0, %d(sp)\n" spill
  else begin
    put env "    andi a0, a0, -32\n";
    put env "    fld fa0, 8(a0)\n";
    put env "    fsd fa0, %d(sp)\n" spill
  end;
  emit_expr env (d + 1) r;
  if env.native then begin
    put env "    fmv.d fa1, fa0\n";
    put env "    fld fa0, %d(sp)\n" spill
  end
  else begin
    put env "    andi a0, a0, -32\n";
    put env "    fld fa1, 8(a0)\n";
    put env "    fld fa0, %d(sp)\n" spill
  end

and emit_unary env d (ty : Emo_check.t) ~(boxed : bool) (op : Emo_ast.unop)
    (x : Emo_ir.expr) : unit =
  (* A gradual operand's `-` and `~` take the runtime doors, which read
     the value's own kind. The typed arms below key on the result's
     static type, and a String read as an Int64 cell answered -1 for
     `-"s"` before the doors (found 2026-11-25). *)
  if
    x.Emo_ir.ety = Emo_check.Unknown
    && (op = Emo_ast.Neg || op = Emo_ast.Bit_not)
  then begin
    emit_expr env d x;
    call_runtime env
      (if op = Emo_ast.Neg then "emo_neg_dyn" else "emo_bnot_dyn");
    (* the door's answer arrives claimed: the site adopts it (TOFIX
       T-14) *)
    pool_door env;
    if not boxed then unbox_if_numeric env ty
  end
  else
    match (op, ty) with
    | Emo_ast.Neg, Emo_check.Int64 ->
        emit_expr env d x;
        if not boxed then put env "    sub a0, x0, a0\n"
        else begin
          put env "    andi a0, a0, -32\n";
          put env "    ld t0, 8(a0)\n";
          put env "    sub t0, x0, t0\n";
          put env "    mv a0, t0\n";
          box_result env "emo_box_i64"
        end
    | Emo_ast.Neg, Emo_check.Float64 ->
        emit_expr env d x;
        if not boxed then put env "    fneg.d fa0, fa0\n"
        else begin
          put env "    andi a0, a0, -32\n";
          put env "    fld fa0, 8(a0)\n";
          put env "    fneg.d fa0, fa0\n";
          box_result env "emo_box_f64"
        end
    | Emo_ast.Bit_not, Emo_check.Int64 ->
        emit_expr env d x;
        if not boxed then put env "    not a0, a0\n"
        else begin
          put env "    andi a0, a0, -32\n";
          put env "    ld t0, 8(a0)\n";
          put env "    not t0, t0\n";
          put env "    mv a0, t0\n";
          box_result env "emo_box_i64"
        end
    | Emo_ast.Bit_not, Emo_check.Byte ->
        emit_expr env d x;
        put env "    srli t0, a0, 4\n";
        put env "    not t0, t0\n";
        put env "    andi t0, t0, 255\n";
        put env "    slli a0, t0, 4\n";
        put env "    ori a0, a0, 7\n"
    | Emo_ast.Not, _ ->
        emit_expr env d x;
        if x.Emo_ir.ety = Emo_check.Unknown then call_runtime env "emo_not_dyn"
        else put env "    xori a0, a0, 16\n"
    | _ -> refuse "this unary operator"

and emit_interpolate env d (parts : Emo_ir.expr list) : unit =
  (* Every part becomes a String block through the runtime's to-string
     dispatch, then one block is allocated and the parts blit in. Each
     rendering and the joined block are born with a claim — the frame's
     pool holds all of them to the statement's boundary (TOFIX T-14). *)
  let k = List.length parts in
  List.iteri
    (fun i part ->
      emit_expr env (d + k) part;
      box_if_numeric env part.Emo_ir.ety;
      call_runtime env "emo_to_string";
      adopt env;
      put env "    sd a0, %d(sp)\n" (temp_offset env (d + i)))
    parts;
  put env "    li t2, 0\n";
  List.iteri
    (fun i _ ->
      put env "    ld t0, %d(sp)\n" (temp_offset env (d + i));
      put env "    andi t0, t0, -32\n";
      put env "    ld t1, 8(t0)\n";
      put env "    add t2, t2, t1\n")
    parts;
  put env "    mv a0, t2\n";
  call_runtime env "emo_alloc_string";
  adopt env;
  let block_slot = temp_offset env (d + k) in
  let cursor_slot = temp_offset env (d + k + 1) in
  put env "    sd a0, %d(sp)\n" block_slot;
  put env "    andi a0, a0, -32\n";
  put env "    addi a0, a0, 16\n";
  List.iteri
    (fun i _ ->
      put env "    ld a1, %d(sp)\n" (temp_offset env (d + i));
      call_runtime env "emo_blit";
      put env "    sd a0, %d(sp)\n" cursor_slot;
      put env "    ld a0, %d(sp)\n" cursor_slot)
    parts;
  put env "    ld a0, %d(sp)\n" block_slot

and emit_closure_creation env d (cparams : (string * Emo_check.t) list)
    (cbody : Emo_ir.stmt list) : unit =
  env.labels <- env.labels + 1;
  let label = Printf.sprintf "emo_closure_%d" env.labels in
  let caps = closure_free ~cparams cbody in
  (* the captures that are cells: the defining scope's live `var`s —
     the box itself rides the record, both ends dereference *)
  let cell_caps = List.filter (fun n -> List.mem n env.cell_live) caps in
  let k = List.length caps in
  List.iteri
    (fun i name ->
      put env "    ld a0, %d(sp)\n"
        (slot_offset env
           (if List.mem name env.cell_live then cell_key name else name));
      (* the record holds tagged words: a captured raw local boxes at
         the capture — the closure boundary is an escape point *)
      (match env.cur with
      | Some f when env.native -> (
          match List.assoc_opt name f.raw with
          | Some t -> box_if_numeric env t
          | None -> ())
      | _ -> ());
      (* the closure holds every word it captures (T8.7's pool) *)
      put env "    call emo_retain\n";
      put env "    sd a0, %d(sp)\n" (temp_offset env (d + i)))
    caps;
  (* the closure's birth: refcount 1, the frame pool's claim *)
  (match env.cur with
  | Some f ->
      put env "    li a0, %d\n" (1 + k);
      put env "    addi a1, sp, %d\n" (pool_offset f);
      put env "    li a2, %d\n" tag_closure;
      put env "    li a3, %d\n" f.pool;
      put env "    call emo_ident_new\n";
      env.pool_live <- env.pool_live + 1
  | None -> ());
  put env "    sd a0, %d(sp)\n" (temp_offset env (d + k));
  put env "    la t0, %s\n" label;
  put env "    ld t1, %d(sp)\n" (temp_offset env (d + k));
  put env "    andi t1, t1, -32\n";
  put env "    sd t0, 8(t1)\n";
  List.iteri
    (fun i _ ->
      put env "    ld t0, %d(sp)\n" (temp_offset env (d + i));
      put env "    ld t1, %d(sp)\n" (temp_offset env (d + k));
      put env "    andi t1, t1, -32\n";
      put env "    sd t0, %d(t1)\n" (16 + (8 * i)))
    caps;
  put env "    ld a0, %d(sp)\n" (temp_offset env (d + k));
  env.deferred <- (label, cparams, caps, cell_caps, cbody) :: env.deferred

(* A program-wide def as a value (emo-desktop A8.3): the closure record
   with no captures, born like a block literal's — refcount 1, the
   frame pool's claim — its code the def itself or the adapter thunk
   [needs_adapter] names, queued once per def for the module's end. The
   c target's shape: a capture-less closure over the def's dynamic
   thunk. *)
and emit_def_value env (fname : string) : unit =
  if List.mem fname env.fforeigns then
    refuse
      (Printf.sprintf "taking the value of the foreign definition `%s`" fname);
  let code =
    match List.assoc_opt fname env.fsigs with
    | Some conv when needs_adapter conv ->
        if not (List.mem_assoc fname env.defvals) then
          env.defvals <- (fname, conv) :: env.defvals;
        defval_label fname
    | _ -> func_label fname
  in
  (match env.cur with
  | Some f ->
      put env "    li a0, 1\n";
      put env "    addi a1, sp, %d\n" (pool_offset f);
      put env "    li a2, %d\n" tag_closure;
      put env "    li a3, %d\n" f.pool;
      put env "    call emo_ident_new\n";
      env.pool_live <- env.pool_live + 1
  | None -> ());
  (* the code lands through t0/t1; a0 keeps the tagged record *)
  put env "    la t0, %s\n" code;
  put env "    andi t1, a0, -32\n";
  put env "    sd t0, 8(t1)\n"

(* ---- Method dispatch ---- *)

and emit_method env d (ty : Emo_check.t) ~(boxed : bool) (self_ : Emo_ir.expr)
    (name : string) (args : Emo_ir.expr list) : unit =
  (* `is` takes a type reference, not a value. *)
  match (name, args) with
  | "is", [ { Emo_ir.desc = Type_ref target; _ } ]
    when Emo_support.builtin_value_kind target -> (
      emit_expr env d self_;
      match
        match target with
        | "Bool" -> Some (`Imm 0)
        | "Char" -> Some (`Imm 1)
        | "Byte" -> Some (`Imm 3)
        | "Void" -> Some (`Imm 4)
        | "Int64" -> Some (`Heap 0)
        | "Float64" -> Some (`Heap 1)
        | "String" -> Some (`Heap 2)
        | "Array" -> Some (`Heap 4)
        | "Box" -> Some (`Heap 5)
        | "Atomic" -> Some (`Heap 8)
        | "Pid" -> Some (`Heap 9)
        | "Bytes" -> Some (`Heap 10)
        | "ArrayBuilder" -> Some (`Heap 11)
        | "Ref" -> Some (`Heap 12)
        | "Map" -> Some (`Heap 13)
        | _ -> None
      with
      | Some (`Imm kind) ->
          (* An immediate kind tests only immediate words: bit 0 set, and
             bits 3:1 the kind (0 Bool, 1 Char, 3 Byte, 4 Void). *)
          let l_no = fresh_label env "isno" in
          let l_done = fresh_label env "isdone" in
          put env "    andi t2, a0, 1\n";
          put env "    beqz t2, %s\n" l_no;
          put env "    srli t3, a0, 1\n";
          put env "    andi t3, t3, 7\n";
          put env "    li t4, %d\n" kind;
          put env "    bne t3, t4, %s\n" l_no;
          put env "    li t3, 1\n";
          put env "    j %s\n" l_done;
          put env "%s:\n" l_no;
          put env "    li t3, 0\n";
          put env "%s:\n" l_done;
          put env "    slli t0, t3, 4\n";
          put env "    addi t0, t0, 1\n";
          put env "    mv a0, t0\n"
      | Some (`Heap kind) ->
          (* A heap kind tests only heap pointers: bit 0 clear, and bits
             4:1 the kind (0 Int64, 1 Float64, 2 String, 4 Array, 5 Box,
             8 Atomic, 9 Pid, 10 Bytes, 11 ArrayBuilder, 12 Ref, 13 Map). *)
          let l_no = fresh_label env "isno" in
          let l_done = fresh_label env "isdone" in
          put env "    andi t2, a0, 1\n";
          put env "    bnez t2, %s\n" l_no;
          put env "    srli t3, a0, 1\n";
          put env "    andi t3, t3, 15\n";
          put env "    li t4, %d\n" kind;
          put env "    bne t3, t4, %s\n" l_no;
          put env "    li t3, 1\n";
          put env "    j %s\n" l_done;
          put env "%s:\n" l_no;
          put env "    li t3, 0\n";
          put env "%s:\n" l_done;
          put env "    slli t0, t3, 4\n";
          put env "    addi t0, t0, 1\n";
          put env "    mv a0, t0\n"
      | None ->
          (* List and the socket handles have no cell or immediate in
             this model and no way to enter the image: no value here can
             have the kind, so the test answers false once the receiver
             has run. *)
          put env "    li a0, %d\n" bool_false)
  | "is", [ { Emo_ir.desc = Type_ref target; _ } ] ->
      emit_expr env d self_;
      (* Only an instance cell (tag tag_instance, kind its half) holds a
         struct/class id at offset 8: an immediate (`P.none`, Bool,
         Char) or another heap kind (`Int64`, `Array`) answers false
         before the tag bits are masked off and offset 8 is read. *)
      let l_no = fresh_label env "isno" in
      let l_done = fresh_label env "isdone" in
      put env "    andi t2, a0, 1\n";
      put env "    bnez t2, %s\n" l_no;
      put env "    srli t2, a0, 1\n";
      put env "    andi t2, t2, 15\n";
      put env "    li t3, %d\n" (tag_instance lsr 1);
      put env "    bne t2, t3, %s\n" l_no;
      (match List.assoc_opt target env.structs with
      | Some c ->
          put env "    andi t4, a0, -32\n";
          put env "    ld t0, 8(t4)\n";
          put env "    li t1, %d\n" c.cls_id;
          put env "    sub t0, t0, t1\n";
          put env "    seqz t3, t0\n"
      | None -> (
          match List.assoc_opt target env.ifaces with
          | Some sigs ->
              put env "    andi t4, a0, -32\n";
              put env "    ld t0, 8(t4)\n";
              put env "    la t1, emo_iface_%s\n" (Emo_ir.sanitize_ident target);
              put env "    li t3, %d\n" (List.length sigs);
              put env "    mul t0, t0, t3\n";
              put env "    slli t0, t0, 3\n";
              put env "    add t1, t1, t0\n";
              put env "    ld t2, 0(t1)\n";
              put env "    seqz t3, t2\n";
              put env "    xori t3, t3, 1\n"
          | None -> refuse (Printf.sprintf "`is(%s)`" target)));
      put env "    j %s\n" l_done;
      put env "%s:\n" l_no;
      put env "    li t3, 0\n";
      put env "%s:\n" l_done;
      put env "    slli t0, t3, 4\n";
      put env "    addi t0, t0, 1\n";
      put env "    mv a0, t0\n"
  | "from_int64", [ x ]
    when match self_.Emo_ir.desc with
         | Emo_ir.Type_ref "Byte" -> true
         | _ -> false ->
      (* the conversion the checker admits statically, the interpreter
         runs loudly: 0–255 or the named failure — the mask the c
         target applies silently is not the rule here *)
      emit_expr env (d + 1) x;
      box_if_numeric env x.Emo_ir.ety;
      put env "    andi a0, a0, -32\n";
      put env "    ld t0, 8(a0)\n";
      put env "    li t1, -256\n";
      put env "    and t1, t0, t1\n";
      put env "    beqz t1, 1f\n";
      put env "    la a0, msg_byte_range\n";
      put env "    la a1, msg_byte_range_end\n";
      put env "    call emo_fail\n";
      put env "1:\n";
      put env "    slli a0, t0, 4\n";
      put env "    ori a0, a0, 7\n"
  | "from_bits", [ x ]
    when match self_.Emo_ir.desc with
         | Emo_ir.Type_ref "Float64" -> true
         | _ -> false ->
      emit_expr env (d + 1) x;
      box_if_numeric env x.Emo_ir.ety;
      put env "    andi a0, a0, -32\n";
      put env "    ld t0, 8(a0)\n";
      put env "    srli t1, t0, 52\n";
      put env "    andi t1, t1, 2047\n";
      put env "    li t2, 2047\n";
      let ok = fresh_label env "bitsok" in
      put env "    bne t1, t2, %s\n" ok;
      put env "    la a0, msg_from_bits_nan\n";
      put env "    la a1, msg_from_bits_nan_end\n";
      call_runtime env "emo_fail";
      put env "%s:\n" ok;
      put env "    fmv.d.x fa0, t0\n";
      if boxed then box_result env "emo_box_f64"
  | _ -> (
      (* a dynamic receiver: the runtime dispatches by name — the
         instance's method table first, then the scalar builtins (the c
         target's emo_dynamic_builtin). a0.. carry self and the args as
         the impl wants them; t0/t1 name the method. *)
      let dynamic () =
        let nlabel = string_label env name in
        let self_slot = temp_offset env d in
        emit_expr env (d + 1) self_;
        put env "    sd a0, %d(sp)\n" self_slot;
        List.iteri
          (fun i arg ->
            emit_expr env (d + 1 + List.length args) arg;
            box_if_numeric env arg.Emo_ir.ety;
            put env "    sd a0, %d(sp)\n" (temp_offset env (d + 1 + i)))
          args;
        put env "    ld a0, %d(sp)\n" self_slot;
        List.iteri
          (fun i _ ->
            put env "    ld a%d, %d(sp)\n" (i + 1) (temp_offset env (d + 1 + i)))
          args;
        put env "    la t0, %s\n" nlabel;
        put env "    li t1, %d\n" (String.length name);
        call_runtime env "emo_dyn_method"
      in
      (* An Int64 argument's payload into a0: raw already in a native
         frame when the expression is typed so, the boxed cell's word
         otherwise (a dynamic frame, or a dynamic value in a native one). *)
      let raw_int64 (arg : Emo_ir.expr) =
        if not (env.native && arg.Emo_ir.ety = Emo_check.Int64) then begin
          put env "    andi a0, a0, -32\n";
          put env "    ld a0, 8(a0)\n"
        end
      in
      match self_.Emo_ir.ety with
      | Emo_check.Byte -> (
          match (name, args) with
          | "to_int64", [] ->
              emit_expr env d self_;
              put env "    srli a0, a0, 4\n";
              put env "    andi a0, a0, 255\n";
              if boxed then box_result env "emo_box_i64"
          | "to_string", [] ->
              emit_expr env d self_;
              call_runtime env "emo_to_string"
          | _ -> refuse (Printf.sprintf "the Byte method `%s`" name))
      | Emo_check.String -> (
          (* the character walk a bitmap font renderer makes (emo-desktop
             A8.1): a one-byte `substring` names each character of a
             label and `index_of` finds it in the font's alphabet — the
             two String methods the metal was first asked for beyond
             `length`, lowered as a runtime helper each over the block
             the runtime already keeps (the byte count at 8, the bytes
             from 16). The receiver is spilled across the arguments'
             evaluation, an Int64 argument is read raw, and a raw Int64
             answer boxes back for a dynamic frame; a String answer is
             a tagged word already. `length` reads its count here too,
             `to_string` keeps the dynamic dispatch, and the String
             methods the metal does not lower refuse by name at the
             build, not as a nameless runtime failure. *)
          match (name, args) with
          | "substring", [ start; len ] ->
              let self_slot = temp_offset env d in
              let start_slot = temp_offset env (d + 1) in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 1) start;
              raw_int64 start;
              put env "    sd a0, %d(sp)\n" start_slot;
              emit_expr env (d + 2) len;
              raw_int64 len;
              put env "    mv a2, a0\n";
              put env "    ld a1, %d(sp)\n" start_slot;
              put env "    ld a0, %d(sp)\n" self_slot;
              call_runtime env "emo_string_substring"
          | "index_of", [ needle ] ->
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 1) needle;
              put env "    mv a1, a0\n";
              put env "    ld a0, %d(sp)\n" self_slot;
              call_runtime env "emo_string_index_of";
              if boxed then box_result env "emo_box_i64"
          | "replace", [ needle; replacement ] ->
              let self_slot = temp_offset env d in
              let needle_slot = temp_offset env (d + 1) in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 1) needle;
              put env "    sd a0, %d(sp)\n" needle_slot;
              emit_expr env (d + 2) replacement;
              put env "    mv a2, a0\n";
              put env "    ld a1, %d(sp)\n" needle_slot;
              put env "    ld a0, %d(sp)\n" self_slot;
              call_runtime env "emo_string_replace"
          | "to_bytes", [] ->
              (* the raw reinterpretation: the same bytes as a fresh
                 Bytes block (T8.24); the answer is a tagged word both
                 conventions share *)
              emit_expr env d self_;
              call_runtime env "emo_string_to_bytes"
          | "length", [] ->
              (* the byte count, read on the block — the dynamic dispatch
                 answers the boxed cell the interpreter's convention wants,
                 which a typed frame took for the raw word it trusts (the
                 loop `i < s.length()` walked past the String's end); the
                 static receiver now reads the count itself *)
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 8(a0)\n";
              if boxed then box_result env "emo_box_i64"
          | "to_string", [] -> dynamic ()
          | _ -> refuse (Printf.sprintf "the String method `%s`" name))
      | Emo_check.Float64 when name = "sqrt" && args = [] ->
          emit_expr env d self_;
          if boxed then begin
            put env "    andi t0, a0, -32\n";
            put env "    fld fa0, 8(t0)\n"
          end;
          put env "    fsqrt.d fa0, fa0\n";
          let ok = fresh_label env "sqrtok" in
          put env "    fmv.x.d t0, fa0\n";
          put env "    srli t0, t0, 52\n";
          put env "    andi t0, t0, 2047\n";
          put env "    li t1, 2047\n";
          put env "    bne t0, t1, %s\n" ok;
          let label = string_label env "float overflow" in
          put env "    la a0, %s\n" label;
          put env "    la a1, %s_end\n" label;
          call_runtime env "emo_fail";
          put env "%s:\n" ok;
          if boxed then box_result env "emo_box_f64"
      | Emo_check.Float64 when name = "to_int64" && args = [] ->
          (* the truncating conversion every hosted target answers —
             toward zero, `rtz` — on the raw double: fa0 in a native
             frame, the boxed cell's bits otherwise (emo-desktop A7.2:
             the fb core's box model reads its pixel counts off the
             style's Float64 fields, and the first frame on the metal
             is where this conversion was first asked of this target) *)
          emit_expr env d self_;
          if boxed then begin
            put env "    andi t0, a0, -32\n";
            put env "    fld fa0, 8(t0)\n"
          end;
          put env "    fcvt.l.d a0, fa0, rtz\n";
          if boxed then box_result env "emo_box_i64"
      | Emo_check.Char when name = "to_int64" && args = [] ->
          (* the code point the kind-1 immediate carries *)
          emit_expr env d self_;
          put env "    srli a0, a0, 4\n";
          if boxed then box_result env "emo_box_i64"
      | Emo_check.Int64 when name = "to_string" && args = [] ->
          emit_expr env d self_;
          if not boxed then ()
          else begin
            put env "    andi a0, a0, -32\n";
            put env "    ld a0, 8(a0)\n"
          end;
          call_runtime env "emo_i64_to_string"
      | Emo_check.Int64 when name = "to_byte" && args = [] ->
          (* the low eight bits, the family's rule *)
          emit_expr env d self_;
          if boxed then begin
            put env "    andi a0, a0, -32\n";
            put env "    ld t0, 8(a0)\n";
            put env "    andi t0, t0, 255\n"
          end
          else put env "    andi t0, a0, 255\n";
          put env "    slli a0, t0, 4\n";
          put env "    ori a0, a0, 7\n"
      | Emo_check.BoxType _ -> (
          match (name, args) with
          | "read", [] ->
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 8(a0)\n";
              (* the read hands the reader its own claim, pooled (the
                 helper answers a borrow; the site claims) *)
              if boxed then read_claim env ty else unbox_if_numeric env ty
          | "replace", [ v ] ->
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 1) v;
              box_if_numeric env v.Emo_ir.ety;
              (* the cell takes the new claim before the old drops
                 (T8.7's pool); a value payload's barrier is the no-op
                 its kind carries. The retain and the release both spend
                 the t-registers, so neither word rides one across them:
                 the new word rides a5 — the register the runtime keeps
                 for its callers — and the old one is read off the cell
                 after the retain, the write barrier's own order. (The
                 old word sat in t1 across the retain and the new in t2
                 across the release: an identity payload's retain
                 overwrote t1 with the new header, whose even count read
                 as a pointer the release then decoded into t2 — the
                 cell held 3 afterwards; found at the Elm loop's first
                 frame on the metal, emo-desktop A8.3.) *)
              put env "    call emo_retain\n";
              put env "    mv a5, a0\n";
              put env "    ld t0, %d(sp)\n" self_slot;
              put env "    andi t0, t0, -32\n";
              put env "    ld a0, 8(t0)\n";
              put env "    call emo_release\n";
              put env "    ld t0, %d(sp)\n" self_slot;
              put env "    andi t0, t0, -32\n";
              put env "    sd a5, 8(t0)\n";
              put env "    ld a0, %d(sp)\n" self_slot;
              (* the answer is the box itself: the caller's claim *)
              if boxed then read_claim env ty
          | _ -> refuse (Printf.sprintf "the Box method `%s`" name))
      | Emo_check.AtomicType _ -> (
          (* Box's synchronized sibling: every access is a runtime
             helper over the cell's word (the psABI: a0 = cell, a1.. =
             the args), so the static and the dynamic paths share one
             implementation *)
          let helper =
            match (name, args) with
            | "load", [] -> Some "emo_atomic_load"
            | "store", [ _ ] -> Some "emo_atomic_store"
            | "exchange", [ _ ] -> Some "emo_atomic_exchange"
            | "compare_exchange", [ _; _ ] -> Some "emo_atomic_compare_exchange"
            | ( ( "fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or"
                | "fetch_xor" ),
                [ _ ] ) ->
                Some ("emo_atomic_" ^ name)
            | "to_string", [] -> Some "emo_to_string"
            | _ -> None
          in
          match helper with
          | Some helper ->
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_args_from env (d + 1) ~from:1 args;
              put env "    ld a0, %d(sp)\n" self_slot;
              call_runtime env helper;
              (* every helper answers a claimed word (T8.7's pool): a
                 numeric one is the caller's to hold — pooled here, the
                 drain gives it back (TOFIX T-14) *)
              pool_number env ty;
              if not boxed then unbox_if_numeric env ty
          | None -> refuse (Printf.sprintf "the Atomic method `%s`" name))
      | Emo_check.ArrayType _ -> (
          match (name, args) with
          | "length", [] ->
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 8(a0)\n";
              if boxed then box_result env "emo_box_i64"
          | "append", [ x ] ->
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 1) x;
              box_if_numeric env x.Emo_ir.ety;
              put env "    sd a0, %d(sp)\n" (temp_offset env (d + 1));
              put env "    ld a1, %d(sp)\n" (temp_offset env (d + 1));
              put env "    ld a0, %d(sp)\n" self_slot;
              call_runtime env "emo_array_append"
          | "sort", [] ->
              (* the static element type picks the compare mode the
                 runtime dispatches on; the checker has already
                 refused the incomparable *)
              let mode =
                match self_.Emo_ir.ety with
                | Emo_check.ArrayType Emo_check.Float64 -> 1
                | Emo_check.ArrayType Emo_check.String -> 2
                | Emo_check.ArrayType Emo_check.Byte -> 3
                | Emo_check.ArrayType Emo_check.Char -> 4
                | Emo_check.ArrayType Emo_check.Bool -> 5
                | _ -> 0
              in
              emit_expr env d self_;
              put env "    li a1, %d\n" mode;
              call_runtime env "emo_array_sort"
          | _ -> refuse (Printf.sprintf "the Array method `%s`" name))
      | Emo_check.MapType (_, vt) -> (
          (* the metal's Map (step 91): the receiver spills across the
             arguments' evaluation, every helper answering tagged — the
             c host's method set, the metal's own words. keys() walks
             the entries array, so the order is the insertion's. *)
          match (name, args) with
          | "length", [] ->
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 16(a0)\n";
              if boxed then box_result env "emo_box_i64"
          | "set", [ k; v ] ->
              let m_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" m_slot;
              emit_expr env (d + 2) k;
              box_if_numeric env k.Emo_ir.ety;
              put env "    sd a0, %d(sp)\n" (temp_offset env (d + 1));
              emit_expr env (d + 2) v;
              box_if_numeric env v.Emo_ir.ety;
              put env "    mv a2, a0\n";
              put env "    ld a1, %d(sp)\n" (temp_offset env (d + 1));
              put env "    ld a0, %d(sp)\n" m_slot;
              call_runtime env "emo_map_store";
              put env "    ld a0, %d(sp)\n" m_slot
          | "get", [ k ] ->
              let m_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" m_slot;
              emit_expr env (d + 1) k;
              box_if_numeric env k.Emo_ir.ety;
              put env "    mv a1, a0\n";
              put env "    ld a0, %d(sp)\n" m_slot;
              call_runtime env "emo_map_get";
              (* the answer is a tagged word (emo_map_get retains it):
                 a numeric value arrives boxed and is pooled here, the
                 native frame reading its payload raw *)
              pool_number env vt;
              if not boxed then unbox_if_numeric env vt
          | "has", [ k ] ->
              let m_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" m_slot;
              emit_expr env (d + 1) k;
              box_if_numeric env k.Emo_ir.ety;
              put env "    mv a1, a0\n";
              put env "    ld a0, %d(sp)\n" m_slot;
              call_runtime env "emo_map_has"
          | "remove", [ k ] ->
              let m_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" m_slot;
              emit_expr env (d + 1) k;
              box_if_numeric env k.Emo_ir.ety;
              put env "    mv a1, a0\n";
              put env "    ld a0, %d(sp)\n" m_slot;
              call_runtime env "emo_map_remove";
              put env "    ld a0, %d(sp)\n" m_slot
          | "keys", [] ->
              emit_expr env d self_;
              call_runtime env "emo_map_keys"
          | "to_string", [] ->
              emit_expr env d self_;
              call_runtime env "emo_to_string"
          | _ -> refuse (Printf.sprintf "the Map method `%s`" name))
      | Emo_check.Bytes -> (
          (* the mutable byte buffer (T8.24): every accessor is a
             runtime helper over the bounds-checked byte pointer, the
             receiver spilled across the arguments' evaluation the
             Atomic family's way. The word accessors answer — and the
             sets return — the masked value, the interpreter's own
             answers; a dynamic frame's boxed Int64 crosses back raw
             for a native one. The dynamic by-name dispatch keeps the
             String precedent's partial surface: only the static
             receiver reaches these, an Unknown one's ask fails by
             name at the run. *)
          let get_helper =
            match name with
            | "get" -> Some "emo_bytes_get"
            | "get_u16_le" -> Some "emo_bytes_get_u16_le"
            | "get_u32_le" -> Some "emo_bytes_get_u32_le"
            | "get_u64_le" -> Some "emo_bytes_get_u64_le"
            | _ -> None
          in
          let set_helper =
            match name with
            | "set" -> Some "emo_bytes_set"
            | "set_u16_le" -> Some "emo_bytes_set_u16_le"
            | "set_u32_le" -> Some "emo_bytes_set_u32_le"
            | "set_u64_le" -> Some "emo_bytes_set_u64_le"
            | _ -> None
          in
          match (name, args) with
          | "length", [] ->
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 8(a0)\n";
              if boxed then box_result env "emo_box_i64"
          | _, [ _ ] when get_helper <> None ->
              (* the index rides raw: the helper reads the register, and
                 a boxed one detags inline — the parity word's payload,
                 two instructions, nothing allocated. The shared
                 emit_args_from boxes every numeric argument, and a
                 crypto loop walks whole blocks byte-wise — the boxes
                 would walk the bump arena dry in twenty rounds. *)
              let self_slot = temp_offset env d in
              let arg_slot = temp_offset env (d + 1) in
              emit_expr env (d + 2) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 2) (List.hd args);
              if boxed then begin
                put env "    andi a0, a0, -32\n";
                put env "    ld a0, 8(a0)\n"
              end;
              put env "    sd a0, %d(sp)\n" arg_slot;
              put env "    ld a0, %d(sp)\n" self_slot;
              put env "    ld a1, %d(sp)\n" arg_slot;
              call_runtime env (Option.get get_helper);
              (* the helper answers raw — the byte or the word riding
                 the register — so the dynamic frame boxes here, the
                 native frame's word never leaving the register *)
              if boxed then box_result env "emo_box_i64"
          | _, [ _; _ ] when set_helper <> None ->
              let self_slot = temp_offset env d in
              let k_slot = temp_offset env (d + 1) in
              let v_slot = temp_offset env (d + 2) in
              emit_expr env (d + 3) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              emit_expr env (d + 3) (List.nth args 0);
              if boxed then begin
                put env "    andi a0, a0, -32\n";
                put env "    ld a0, 8(a0)\n"
              end;
              put env "    sd a0, %d(sp)\n" k_slot;
              emit_expr env (d + 3) (List.nth args 1);
              if boxed then begin
                put env "    andi a0, a0, -32\n";
                put env "    ld a0, 8(a0)\n"
              end;
              put env "    sd a0, %d(sp)\n" v_slot;
              put env "    ld a0, %d(sp)\n" self_slot;
              put env "    ld a1, %d(sp)\n" k_slot;
              put env "    ld a2, %d(sp)\n" v_slot;
              call_runtime env (Option.get set_helper);
              if boxed then box_result env "emo_box_i64"
          | "to_string", [] ->
              (* the reinterpretation back: the same bytes as a fresh
                 String *)
              emit_expr env d self_;
              call_runtime env "emo_bytes_to_string"
          | "to_hex", [] ->
              (* two lowercase hex characters per byte *)
              emit_expr env d self_;
              call_runtime env "emo_bytes_to_hex"
          | _ -> refuse (Printf.sprintf "the Bytes method `%s`" name))
      | Emo_check.StructType (display, _) | Emo_check.ClassType (display, _)
        -> (
          let c = struct_of env display in
          match List.assoc_opt (Emo_ir.sanitize_ident name) c.cls_methods with
          | Some mangled -> (
              match Option.bind (List.assoc_opt mangled env.mfuncs) conv_of with
              | Some conv ->
                  (* a typed callee (T8.26): the receiver and the
                     arguments ride its banks, the result its register —
                     raw across a native frame, boxed back for a dynamic
                     one *)
                  if 1 + List.length args > 8 then
                    refuse "a call with more than eight arguments";
                  emit_typed_call env d mangled conv (self_ :: args)
              | None ->
                  let self_slot = temp_offset env d in
                  emit_expr env (d + 1) self_;
                  put env "    sd a0, %d(sp)\n" self_slot;
                  emit_dynamic_call env (d + 1) args ~from:1
                    ~invoke:(fun area ->
                      put env "    ld a0, %d(sp)\n" (self_slot + area);
                      put env "    call %s\n" (func_label mangled));
                  (* the callee is a dynamic-convention body: its tagged
                     result crosses back through the boundary, a numeric
                     one carrying the callee's claim home — pooled here
                     (TOFIX T-14) *)
                  pool_number env ty;
                  if not boxed then unbox_if_numeric env ty)
          | None ->
              refuse (Printf.sprintf "the method `%s` of `%s`" name display))
      | Emo_check.InterfaceType display -> (
          match List.assoc_opt display env.ifaces with
          | Some sigs
            when List.exists
                   (fun (m, _) -> String.equal m (Emo_ir.sanitize_ident name))
                   sigs -> (
              let idx =
                let rec go i = function
                  | [] -> 0
                  | (m, _) :: rest ->
                      if String.equal m (Emo_ir.sanitize_ident name) then i
                      else go (i + 1) rest
                in
                go 0 sigs
              in
              let declared =
                (* the interface's own signature is the convention every
                   call site and every vtable slot share (T8.26); an
                   implementation that crosses differently carries a
                   per-slot adapter on the table *)
                match
                  if !Clargs.no_typed_ifaces then None
                  else List.assoc_opt display env.iface_sigs
                with
                | Some dsigs when idx < List.length dsigs ->
                    let _, params, result = List.nth dsigs idx in
                    Some (declared_conv params result)
                | _ -> None
              in
              match declared with
              | Some dconv ->
                  if 1 + List.length args > 8 then
                    refuse "a call with more than eight arguments";
                  emit_typed_args env d dconv (self_ :: args);
                  (* the receiver rides a0, its struct id walks the table
                     to the slot — the call itself the slot's jalr *)
                  put env "    mv t0, a0\n";
                  put env "    andi t0, t0, -32\n";
                  put env "    ld t1, 8(t0)\n";
                  put env "    la t2, emo_iface_%s\n"
                    (Emo_ir.sanitize_ident display);
                  put env "    li t3, %d\n" (List.length sigs);
                  put env "    mul t1, t1, t3\n";
                  put env "    slli t1, t1, 3\n";
                  put env "    add t2, t2, t1\n";
                  put env "    ld t2, %d(t2)\n" (idx * 8);
                  put env "    jalr t2\n";
                  (* the slot answers the declared convention: raw for a
                     native frame, boxed back for a dynamic one *)
                  if not env.native then emit_box_result env dconv.cresult
              | None ->
                  let self_slot = temp_offset env d in
                  emit_expr env (d + 1) self_;
                  put env "    sd a0, %d(sp)\n" self_slot;
                  emit_dynamic_call env (d + 1) args ~from:1
                    ~invoke:(fun area ->
                      put env "    ld a0, %d(sp)\n" (self_slot + area);
                      put env "    ld t0, %d(sp)\n" (self_slot + area);
                      put env "    andi t0, t0, -32\n";
                      put env "    ld t1, 8(t0)\n";
                      put env "    la t2, emo_iface_%s\n"
                        (Emo_ir.sanitize_ident display);
                      put env "    li t3, %d\n" (List.length sigs);
                      put env "    mul t1, t1, t3\n";
                      put env "    slli t1, t1, 3\n";
                      put env "    add t2, t2, t1\n";
                      put env "    ld t2, %d(t2)\n" (idx * 8);
                      put env "    jalr t2\n");
                  (* the slot answers a tagged word carrying the callee's
                     claim home: a numeric one pools here, and a native
                     frame reads the payload off it (TOFIX T-14) *)
                  pool_number env ty;
                  if not boxed then unbox_if_numeric env ty)
          | Some _ ->
              refuse (Printf.sprintf "the method `%s` of `%s`" name display)
          | None -> refuse (Printf.sprintf "the interface `%s`" display))
      | Emo_check.BuilderType elem -> (
          (* the growing array (T8.25): push answers the builder itself
             so the pushes chain, get is bounds-checked against the
             size, and to_array hands out an exact copy — the dynamic
             by-name dispatch keeps the partial surface the String and
             the Bytes set: an Unknown receiver's ask fails by name at
             the run *)
          match (name, args) with
          | "length", [] ->
              emit_expr env d self_;
              put env "    andi a0, a0, -32\n";
              put env "    ld a0, 8(a0)\n";
              if boxed then box_result env "emo_box_i64"
          | "push", [ v ] ->
              (* A native frame pushing an Int64 sends the payload raw:
                 the store marks an empty builder raw-numbers and boxes
                 for a started tagged builder, so no boxed cell is born
                 per pushed value (the strike construction's arena died
                 of exactly that churn). Every other value — pointers,
                 Unknown-typed words, a dynamic frame's numerics — rides
                 the tagged entry as it always has. *)
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              let raw = env.native && v.Emo_ir.ety = Emo_check.Int64 in
              if raw then emit_expr env (d + 2) v
              else begin
                emit_expr env (d + 2) v;
                box_if_numeric env v.Emo_ir.ety
              end;
              let vslot = temp_offset env (d + 1) in
              put env "    sd a0, %d(sp)\n" vslot;
              put env "    ld a1, %d(sp)\n" vslot;
              put env "    ld a0, %d(sp)\n" self_slot;
              if raw then call_runtime env "emo_builder_push_i64"
              else call_runtime env "emo_builder_push"
          | "get", [ _ ] ->
              (* A native frame reads through the raw entry when the
                 element type is known: the index rides raw and the
                 answer is the element's word under no claim — a raw
                 builder's payload and a tagged builder's Int64 cell
                 answer raw, every other kind answers as it is (a borrow;
                 the builder keeps the element's claim). A bare builder
                 (element type Unknown) keeps the tagged entry in a
                 native frame too, the index boxing first: the value
                 keeps the tagged word the representation rule promises,
                 so a dynamic call's argument check and unbox can take
                 the answer as any other gradual word (TOFIX T-16). A
                 dynamic frame always keeps the tagged entry, the
                 runtime boxing a raw builder's answer for it under a
                 claim the site pools. *)
              let self_slot = temp_offset env d in
              emit_expr env (d + 1) self_;
              put env "    sd a0, %d(sp)\n" self_slot;
              let idx_slot = temp_offset env (d + 1) in
              let raw = env.native && elem <> Emo_check.Unknown in
              emit_expr env (d + 2) (List.hd args);
              if env.native && not raw then
                box_if_numeric env (List.hd args).Emo_ir.ety;
              put env "    sd a0, %d(sp)\n" idx_slot;
              put env "    ld a1, %d(sp)\n" idx_slot;
              put env "    ld a0, %d(sp)\n" self_slot;
              if raw then call_runtime env "emo_builder_get_i64"
              else call_runtime env "emo_builder_get"
          | "to_array", [] ->
              emit_expr env d self_;
              call_runtime env "emo_builder_to_array"
          | "to_string", [] ->
              emit_expr env d self_;
              call_runtime env "emo_to_string"
          | _ -> refuse (Printf.sprintf "the ArrayBuilder method `%s`" name))
      | _ -> dynamic ())

(* ---- Statement emission ---- *)

(* A call in return position lowers to a guaranteed tail call: the
   frame is released first (nothing live rides in it — the args are
   already in registers), so the stack stays constant. `tail`/`jr`
   leave ra alone, so the original return address is loaded into ra
   first — it rides through the whole tail chain. A typed callee's
   result must match this function's own representation — the tail
   path bypasses the return label, so no adapter can convert a raw
   result into the tagged word the dynamic convention promises (or the
   reverse); a mismatching pair takes the plain call instead. *)
and emit_tail env (e : Emo_ir.expr) : bool =
  let frame () =
    match env.cur with Some f -> f | None -> invalid_arg "riscv: no frame"
  in
  (* The seats ride home on every exit the ret label doesn't cover
     (feat/modern-desktop): a tail call jumps straight at the callee,
     so the caller's callee-saved set must land before this frame
     dies — the convention is the exiting frame's to keep, the same
     restore the ret label's epilogue does. *)
  let seats_home () =
    let f = frame () in
    List.iter
      (fun (_, i) ->
        put env "    ld %s, %d(sp)\n" (sreg_name i)
          (f.size - (8 * sreg_count) + (8 * i)))
      f.sregs
  in
  let mine () = (frame ()).fconv.cresult in
  (* a const thunk's return lands on its memo store, and a tail call
     answers the thunk's caller directly, the store never reached: a
     module-level const built by a constructor came out a fresh
     instance on every read from a def (found on the way to
     emo-desktop A8.3, pinned in examples/def_values) *)
  let memo_thunk = List.mem (frame ()).fname !const_thunks in
  (* A claim-bearing word crossing a non-self tail jump would be owned by
     nobody: the caller retains it for the link, its own claim goes back
     at the drain before the jump, and the callee — which borrows, the
     entry edges' rule — never releases the link's claim, so the block
     leaks with the dying frame. Such a call takes the plain road
     instead: the frame lives until the callee returns, and the drain at
     the ret label releases what the call borrowed. A numeric argument
     the callee takes as a word is such a word too (TOFIX T-14): a
     native frame boxes it at the boundary, and the box this frame's
     pool holds would be freed under the callee's borrowed word by the
     drain before the jump — a dynamic frame's own slot is the last
     claim on its cell no sooner. Only a literal's static cell is
     nobody's. The raw banks are not words: a typed parameter never
     sees a box. [kinds] names the callee's parameters; None is the
     dynamic convention's all-words. *)
  let crossing (kinds : param_kind list option) (args : Emo_ir.expr list) : bool
      =
    let word i =
      match kinds with
      | None -> true
      | Some ks -> (
          match List.nth_opt ks i with Some P_word -> true | _ -> false)
    in
    let rec goes i = function
      | [] -> false
      | a :: rest ->
          let here =
            may_own a.Emo_ir.ety
            || numeric a.Emo_ir.ety && word i
               && (env.native
                  ||
                  match a.Emo_ir.desc with
                  | Const (Emo_ast.L_int _) | Const (Emo_ast.L_float _) -> false
                  | _ -> true)
          in
          here || goes (i + 1) rest
    in
    goes 0 args
  in
  match e.Emo_ir.desc with
  | _ when memo_thunk -> false
  | Call { func; args } -> (
      let self = String.equal func (frame ()).fname in
      match List.assoc_opt func env.fsigs with
      | Some conv
        when result_compatible conv.cresult (mine ())
             && (self || not (crossing (Some conv.cparams) args)) ->
          if List.length args > 8 then
            refuse "a call with more than eight arguments";
          let n = List.length args in
          let f = frame () in
          List.iteri
            (fun i arg ->
              let spill = temp_offset env i in
              emit_expr env n arg;
              if env.native then
                emit_typed_arg_native env spill arg
                  (List.nth_opt conv.cparams i)
              else put env "    sd a0, %d(sp)\n" spill)
            args;
          if self then begin
            (* The rebind loop: the frame lives on, the parameters take
               the next pass's arguments through write barriers — the
               new claim lands before the old drops — the current pass's
               bindings unwind, the pool drains, and the body starts
               again past the prologue (T8.7's pool). *)
            List.iteri
              (fun i k ->
                let spill = temp_offset env i in
                let slot = 8 + (8 * i) in
                match k with
                | P_word ->
                    put env "    ld a0, %d(sp)\n" spill;
                    emit_barrier env slot;
                    put env "    sd a0, %d(sp)\n" slot
                | P_int64 when not env.native ->
                    put env "    ld a0, %d(sp)\n" spill;
                    emit_barrier env slot;
                    put env "    sd a0, %d(sp)\n" slot
                | P_float64 when not env.native ->
                    put env "    ld a0, %d(sp)\n" spill;
                    emit_barrier env slot;
                    put env "    sd a0, %d(sp)\n" slot
                | P_int64 -> (
                    put env "    ld a0, %d(sp)\n" spill;
                    put env "    sd a0, %d(sp)\n" slot;
                    (* the param's seat takes the next pass too
                       (feat/modern-desktop): a loop-hot param rides
                       s6..s11, and the rebind's slot write alone would
                       leave the seat stale through the body's reads *)
                    match
                      List.find_opt
                        (fun (n, idx) ->
                          idx = i && List.mem_assoc n (frame ()).sregs)
                        (frame ()).slots
                    with
                    | Some (n, _) ->
                        put env "    mv %s, a0\n"
                          (sreg_name (List.assoc n (frame ()).sregs))
                    | None -> ())
                | P_float64 ->
                    put env "    fld fa0, %d(sp)\n" spill;
                    put env "    fsd fa0, %d(sp)\n" slot)
              conv.cparams;
            emit_unwind_owned env 0;
            pool_drain env f;
            put env "    j %s\n" f.body_start;
            true
          end
          else begin
            let f = frame () in
            (* the arguments' claims ride the call: taken from the
               spills before the registers load, so the callee's exit
               release never drops the caller's pool claims (T8.7's
               pool; the one claim per link the non-self tail
               concedes) *)
            List.iter
              (fun (i, _) ->
                put env "    ld a0, %d(sp)\n" (temp_offset env i);
                put env "    call emo_retain\n")
              (List.filter
                 (fun (i, _) -> may_own (List.nth args i).Emo_ir.ety)
                 (List.mapi (fun i k -> (i, k)) conv.cparams));
            emit_unwind_owned env 0;
            if not env.native then
              List.iteri
                (fun i k ->
                  match k with
                  | P_int64 | P_float64 ->
                      put env "    ld a0, %d(sp)\n" (8 + (8 * i));
                      put env "    call emo_release\n"
                  | P_word -> ())
                f.fconv.cparams;
            pool_drain env f;
            if env.native then emit_typed_regs_native env 0 conv.cparams
            else emit_typed_regs env 0 conv.cparams;
            seats_home ();
            put env "    ld ra, 0(sp)\n";
            sp_frame_adjust env ~module_buf:false ~up:true f.size;
            put env "    tail %s\n" (func_label func);
            true
          end
      | Some _ -> false
      | None when result_compatible R_word (mine ()) && not (crossing None args)
        ->
          let f = frame () in
          let n = List.length args in
          emit_args env 0 args;
          (* the dynamic words ride the call: spilled, claimed, and
             reloaded after the unwind — the releases spend a0 *)
          for i = 0 to n - 1 do
            put env "    sd a%d, %d(sp)\n" i (temp_offset env i)
          done;
          List.iter
            (fun (i, arg) ->
              if may_own arg.Emo_ir.ety then begin
                put env "    mv a0, a%d\n" i;
                put env "    call emo_retain\n"
              end)
            (List.mapi (fun i a -> (i, a)) args);
          unwind_owned env 0;
          pool_drain env f;
          for i = 0 to n - 1 do
            put env "    ld a%d, %d(sp)\n" i (temp_offset env i)
          done;
          seats_home ();
          put env "    ld ra, 0(sp)\n";
          sp_frame_adjust env ~module_buf:false ~up:true f.size;
          put env "    tail %s\n" (func_label func);
          true
      | None -> false)
  | Call_value { f; args } when mine () = R_word && not (crossing None args) ->
      let ff = frame () in
      let fslot = temp_offset env 0 in
      emit_expr env 1 f;
      put env "    sd a0, %d(sp)\n" fslot;
      emit_args_from env 1 ~from:0 args;
      (* the frame is abandoned here: the arguments' claims ride the
         call, the current pass's bindings unwind, and the pool drains
         before the jump — the releases spend the t-registers and a0,
         so every argument reloads from its spill after them, the named
         call's rule above (a non-owning Int64 in a0 went to the callee
         as the drain's pool address until it did: emo-desktop A8.3),
         and the closure's code pointer reloads last (T8.7's pool) *)
      List.iteri
        (fun i arg ->
          if may_own arg.Emo_ir.ety then begin
            put env "    mv a0, a%d\n" i;
            put env "    call emo_retain\n"
          end)
        args;
      unwind_owned env 0;
      pool_drain env ff;
      List.iteri
        (fun i _ -> put env "    ld a%d, %d(sp)\n" i (temp_offset env (1 + i)))
        args;
      put env "    ld t0, %d(sp)\n" fslot;
      put env "    andi t0, t0, -32\n";
      put env "    ld t2, 8(t0)\n";
      seats_home ();
      put env "    ld ra, 0(sp)\n";
      sp_frame_adjust env ~module_buf:false ~up:true ff.size;
      put env "    jr t2\n";
      true
  | _ -> false

(* The walk's guard (T18.2's round): a pattern arm that dereferences
   the scrutinee first proves the word is a real cell. A tagged word is
   the 32-byte-aligned home plus the tag, and the homes are the
   kernel's koff alias (the high half reads -64 through an arithmetic
   shift) or the user RAM at and above 0x80000000 (bit 31 set). The
   gate's raw posts (`op<<32|caller`), the trap's death notices and
   every pid-tainted raw word carry their payload in the word itself,
   so the low-five-bit tag test alone false-matches whenever the
   payload's own bits land on the tag — the pid 19 editor's win_new
   post read 13<<32|38, passed the tuple test, and walked 0xd00000028
   into a kernel load fault. The guard turns that collision into a
   plain arm miss: the catch-all binding arm the services decode with
   op_of catches the word instead. The ABI keeps every raw post's bit
   31 clear (the caller field is a pid times two), so the RAM shape
   needs no high-half check on the positive path. *)
and emit_cell_guard env (reg : string) (l_next : string) : unit =
  let l_ram = fresh_label env "cellram" in
  let l_ok = fresh_label env "cellok" in
  put env "    bgez %s, %s\n" reg l_ram;
  put env "    srai t2, %s, 32\n" reg;
  put env "    li t3, -64\n";
  put env "    bne t2, t3, %s\n" l_next;
  put env "    j %s\n" l_ok;
  put env "%s:\n" l_ram;
  put env "    slli t2, %s, 32\n" reg;
  put env "    bgez t2, %s\n" l_next;
  put env "%s:\n" l_ok

(* One branch's pattern as a fall-through test over the scrutinee word
   in [slot_off]; control reaches [l_next] when it does not match.
   Tuple subtests hold their element in temp slot 0 while recursing. *)
and emit_pattern_test env (slot_off : int) (p : Emo_ast.pattern)
    (l_next : string) : unit =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Wildcard | Emo_ast.Pattern_binding _ -> ()
  | Emo_ast.Enum_member (t, m) ->
      put env "    ld t0, %d(sp)\n" slot_off;
      put env "    li t1, %d\n" (enum_imm env t m);
      put env "    bne t0, t1, %s\n" l_next
  | Emo_ast.Enum_member_shorthand _ ->
      failwith "an enum member shorthand reached riscv unresolved"
  | Emo_ast.Pattern_literal (Emo_ast.L_int n) ->
      put env "    ld t0, %d(sp)\n" slot_off;
      put env "    andi t1, t0, 31\n";
      put env "    bnez t1, %s\n" l_next;
      emit_cell_guard env "t0" l_next;
      put env "    andi t0, t0, -32\n";
      put env "    ld t0, 8(t0)\n";
      put env "    li t1, %Ld\n" n;
      put env "    bne t0, t1, %s\n" l_next
  | Emo_ast.Pattern_literal (Emo_ast.L_bool b) ->
      put env "    ld t0, %d(sp)\n" slot_off;
      put env "    li t1, %d\n" (if b then bool_true else bool_false);
      put env "    bne t0, t1, %s\n" l_next
  | Emo_ast.Pattern_literal (Emo_ast.L_char c) ->
      put env "    ld t0, %d(sp)\n" slot_off;
      put env "    li t1, %d\n" (char_imm c);
      put env "    bne t0, t1, %s\n" l_next
  | Emo_ast.Pattern_literal (Emo_ast.L_string s) ->
      (* the literal's static cell: no block is born to make the test *)
      put env "    la a0, %s\n" (string_cell env s);
      put env "    ori a0, a0, %d\n" tag_string;
      put env "    sd a0, %d(sp)\n" (temp_offset env 1);
      put env "    ld a0, %d(sp)\n" slot_off;
      emit_cell_guard env "a0" l_next;
      put env "    ld a1, %d(sp)\n" (temp_offset env 1);
      call_runtime env "emo_string_eq";
      put env "    andi t0, a0, 16\n";
      put env "    beqz t0, %s\n" l_next
  | Emo_ast.Pattern_literal (Emo_ast.L_float _) ->
      refuse "a float literal pattern"
  | Emo_ast.Pattern_literal (Emo_ast.L_byte _) -> refuse "a Byte pattern"
  | Emo_ast.Tuple_pattern ps ->
      put env "    ld t0, %d(sp)\n" slot_off;
      put env "    andi t1, t0, 31\n";
      put env "    li t2, %d\n" tag_tuple;
      put env "    bne t1, t2, %s\n" l_next;
      emit_cell_guard env "t0" l_next;
      put env "    andi t0, t0, -32\n";
      put env "    ld t1, 8(t0)\n";
      put env "    li t2, %d\n" (List.length ps);
      put env "    bne t1, t2, %s\n" l_next;
      List.iteri
        (fun i sub ->
          let elem_slot = temp_offset env 1 in
          put env "    ld t0, %d(sp)\n" slot_off;
          put env "    andi t0, t0, -32\n";
          put env "    ld t0, %d(t0)\n" (16 + (8 * i));
          put env "    sd t0, %d(sp)\n" elem_slot;
          emit_pattern_test env elem_slot sub l_next)
        ps

(* Load a pattern's bound names out of the scrutinee slot into their
   own slots. Tuple subpatterns stage each element in temp slot 1 —
   slot 0 holds the scrutinee itself. *)
and rec_pattern_bind env (src_off : int) (p : Emo_ast.pattern) : unit =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Wildcard | Emo_ast.Pattern_literal _ | Emo_ast.Enum_member _
  | Emo_ast.Enum_member_shorthand _ ->
      ()
  | Emo_ast.Pattern_binding n ->
      (* the bound word is tagged (the scrutinee boxed at the case); a
         native body must not read the name as a raw numeric local *)
      (match env.cur with
      | Some f when env.native -> f.raw <- List.remove_assoc n f.raw
      | _ -> ());
      (* the pattern's plain binding shadows any cell of the name for
         the branch ([block env] restores at its exit) *)
      env.cell_live <- List.filter (fun m -> m <> n) env.cell_live;
      (* the binding takes its own claim (T8.7's pool): a fresh name
         retains the word, a re-binding of an outer name takes the
         barrier — the claims are the tagged word's, whatever kind it
         runs out to be *)
      let fresh = not (List.mem n env.bound) in
      put env "    ld t0, %d(sp)\n" src_off;
      put env "    mv a0, t0\n";
      if fresh then put env "    call emo_retain\n"
      else emit_barrier env (slot_offset env n);
      put env "    sd a0, %d(sp)\n" (slot_offset env n);
      if fresh then begin
        env.bound <- n :: env.bound;
        env.owned <- (n, slot_offset env n) :: env.owned
      end
  | Emo_ast.Tuple_pattern ps ->
      List.iteri
        (fun i sub ->
          put env "    ld t0, %d(sp)\n" src_off;
          put env "    andi t0, t0, -32\n";
          put env "    ld t0, %d(t0)\n" (16 + (8 * i));
          put env "    sd t0, %d(sp)\n" (temp_offset env 1);
          rec_pattern_bind env (temp_offset env 1) sub)
        ps

(* The branch's raw fast path (feat/modern-desktop): in a native body a
   numeric comparison feeds its branch directly — the slt's 0/1 in t0
   branches, and the tagged Bool is never built and re-tested. The
   whitelist is the raw pair helpers' own: the Int64, Byte and Float64
   orders, and the equality the immediates speak; everything else (And,
   Or, Not, calls, dynamic operands) takes the tagged path. False with
   nothing emitted means the caller falls back. *)
and emit_raw_cond env (cond : Emo_ir.expr) (l_false : string) : bool =
  let orders = [ Emo_ast.Lt; Emo_ast.Le; Emo_ast.Gt; Emo_ast.Ge ] in
  let is_imm ty =
    match ty with
    | Emo_check.Bool | Emo_check.Char | Emo_check.Byte | Emo_check.EnumType _ ->
        true
    | _ -> false
  in
  let fast =
    match (env.native, cond.Emo_ir.desc) with
    | true, Binary (op, l, r) -> (
        match (op, l.Emo_ir.ety, r.Emo_ir.ety) with
        | op, Emo_check.Int64, Emo_check.Int64 when List.mem op orders -> true
        | op, Emo_check.Byte, Emo_check.Byte when List.mem op orders -> true
        | op, Emo_check.Float64, Emo_check.Float64 when List.mem op orders ->
            true
        | (Emo_ast.Eq | Emo_ast.Ne), Emo_check.Int64, Emo_check.Int64 -> true
        | (Emo_ast.Eq | Emo_ast.Ne), ty, _ when is_imm ty -> true
        | _ -> false)
    | _ -> false
  in
  if not fast then false
  else begin
    let op, l, r =
      match cond.Emo_ir.desc with
      | Binary (op, l, r) -> (op, l, r)
      | _ -> assert false
    in
    (match (op, l.Emo_ir.ety) with
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Int64 -> (
        let lr, rr = int_operands env 0 l r in
        match op with
        | Emo_ast.Lt -> put env "    slt t0, %s, %s\n" lr rr
        | Emo_ast.Gt -> put env "    slt t0, %s, %s\n" rr lr
        | Emo_ast.Le ->
            put env "    slt t0, %s, %s\n" rr lr;
            put env "    xori t0, t0, 1\n"
        | Emo_ast.Ge ->
            put env "    slt t0, %s, %s\n" lr rr;
            put env "    xori t0, t0, 1\n"
        | _ -> assert false)
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Byte -> (
        emit_byte_pair env 0 l r;
        match op with
        | Emo_ast.Lt -> put env "    slt t0, t0, t1\n"
        | Emo_ast.Gt -> put env "    slt t0, t1, t0\n"
        | Emo_ast.Le ->
            put env "    slt t0, t1, t0\n";
            put env "    xori t0, t0, 1\n"
        | Emo_ast.Ge ->
            put env "    slt t0, t0, t1\n";
            put env "    xori t0, t0, 1\n"
        | _ -> assert false)
    | (Emo_ast.Lt | Emo_ast.Le | Emo_ast.Gt | Emo_ast.Ge), Emo_check.Float64
      -> (
        emit_float_pair env 0 l r;
        match op with
        | Emo_ast.Lt -> put env "    flt.d t0, fa0, fa1\n"
        | Emo_ast.Le -> put env "    fle.d t0, fa0, fa1\n"
        | Emo_ast.Gt -> put env "    flt.d t0, fa1, fa0\n"
        | Emo_ast.Ge ->
            put env "    flt.d t0, fa1, fa0\n";
            put env "    xori t0, t0, 1\n"
        | _ -> assert false)
    | (Emo_ast.Eq | Emo_ast.Ne), Emo_check.Int64 ->
        let lr, rr = int_operands env 0 l r in
        put env "    sub t0, %s, %s\n" lr rr;
        if op = Emo_ast.Eq then put env "    seqz t0, t0\n"
        else put env "    snez t0, t0\n"
    | (Emo_ast.Eq | Emo_ast.Ne), _ ->
        (* immediates: equal iff the words are identical *)
        emit_expr env 1 l;
        put env "    sd a0, %d(sp)\n" (temp_offset env 0);
        emit_expr env 1 r;
        put env "    ld t0, %d(sp)\n" (temp_offset env 0);
        put env "    xor t0, t0, a0\n";
        if op = Emo_ast.Eq then put env "    seqz t0, t0\n"
        else put env "    snez t0, t0\n"
    | _ -> assert false);
    put env "    beqz t0, %s\n" l_false;
    true
  end

and emit_stmts env (stmts : Emo_ir.stmt list) : unit =
  (* The statement boundary is the borrow window (T8.7's pool): the
     births pooled inside one statement release together at the next,
     and a scope's exit releases what its body bound. *)
  match env.cur with
  | Some f ->
      List.iter
        (fun s ->
          pool_drain env f;
          emit_stmt env s)
        stmts
  | None -> List.iter (emit_stmt env) stmts

and emit_stmt env (st : Emo_ir.stmt) : unit =
  match st with
  | Check_params specs ->
      List.iter
        (fun (s : Emo_ir.param_check) ->
          let word_param =
            match env.cur with
            | Some f -> (
                match List.assoc_opt s.pc_name f.slots with
                | Some i -> (
                    match List.nth_opt f.fconv.cparams i with
                    | Some P_word -> true
                    | _ -> false)
                | None -> false)
            | None -> false
          in
          if word_param then begin
            emit_expr env 0
              Emo_ir.{ ety = Emo_check.Unknown; desc = Var s.pc_name };
            emit_param_check_call env s
          end)
        specs
  | Effect e -> emit_expr env 0 e
  | Let { mutable_; name; init; _ } when mutable_ && List.mem name env.captured
    ->
      (* a captured `var` binds into a shared cell: every execution of
         this site births the box, the closures created here take the
         box itself, and every read and write of the name dereferences
         — the interpreter's fresh binding record per execution, kept
         live across the escape. A loop's re-entry takes the barrier:
         the new generation's box claims its slot before the old
         generation's drops, and the closures of the old generation
         hold theirs. *)
      let ty = init.Emo_ir.ety in
      emit_expr env 0 init;
      box_if_numeric env ty;
      let off = slot_offset env (cell_key name) in
      let fresh = not (List.mem name env.bound) in
      put env "    call emo_box_new\n";
      pool_result env (Emo_check.BoxType ty);
      if fresh then begin
        put env "    call emo_retain\n";
        put env "    sd a0, %d(sp)\n" off;
        env.owned <- (name, off) :: env.owned;
        env.bound <- name :: env.bound
      end
      else begin
        emit_barrier env off;
        put env "    sd a0, %d(sp)\n" off
      end;
      env.cell_live <- name :: List.filter (fun n -> n <> name) env.cell_live
  | Let { name; init; _ } ->
      let ty = init.Emo_ir.ety in
      emit_expr env 0 init;
      let fresh = not (List.mem name env.bound) in
      if slot_owns env ty then
        if fresh then put env "    call emo_retain\n"
        else emit_barrier env (slot_offset env name);
      (match env.cur with
      | Some f when env.native -> (
          match ty with
          | Emo_check.Float64 ->
              f.raw <- (name, Emo_check.Float64) :: List.remove_assoc name f.raw;
              put env "    fsd fa0, %d(sp)\n" (slot_offset env name)
          | Emo_check.Int64 -> (
              f.raw <- (name, Emo_check.Int64) :: List.remove_assoc name f.raw;
              (* the loop's hot seat (feat/modern-desktop) *)
              match List.assoc_opt name f.sregs with
              | Some i -> put env "    mv %s, a0\n" (sreg_name i)
              | None -> put env "    sd a0, %d(sp)\n" (slot_offset env name))
          | _ ->
              f.raw <- List.remove_assoc name f.raw;
              put env "    sd a0, %d(sp)\n" (slot_offset env name))
      | _ -> put env "    sd a0, %d(sp)\n" (slot_offset env name));
      if fresh then env.bound <- name :: env.bound;
      if slot_owns env ty && fresh then
        env.owned <- (name, slot_offset env name) :: env.owned;
      (* the new binding shadows any cell of the name until its block
         exits ([block env] restores) *)
      env.cell_live <- List.filter (fun n -> n <> name) env.cell_live
  | Assign_var { name; value } -> (
      (* the self-bump folds onto the seat (feat/modern-desktop): x = x
         + c is one immediate on the seat — the read, the add and the
         write in a single instruction, no a0 round-trip *)
      let bump =
        match env.cur with
        | Some f when env.native -> (
            match value.Emo_ir.desc with
            | Binary (op, l, r2) -> (
                match l.Emo_ir.desc with
                | Var self when String.equal self name -> (
                    match (int_imm r2 op, List.assoc_opt name f.sregs) with
                    | Some imm, Some i -> Some (int_imm_mnemonic op, imm, i)
                    | _ -> None)
                | _ -> None)
            | _ -> None)
        | _ -> None
      in
      match bump with
      | _ when List.mem name env.cell_live ->
          (* the cell's write: the Box replace's own order — the box's
             new claim on the payload lands before the old drops, and
             the slot's word (the box itself) never moves. The value's
             own claim drains with the statement, the box's is the
             retain. *)
          emit_expr env 0 value;
          box_if_numeric env value.Emo_ir.ety;
          let off = slot_offset env (cell_key name) in
          put env "    call emo_retain\n";
          put env "    mv a5, a0\n";
          put env "    ld t0, %d(sp)\n" off;
          put env "    andi t0, t0, -32\n";
          put env "    ld a0, 8(t0)\n";
          put env "    call emo_release\n";
          put env "    ld t0, %d(sp)\n" off;
          put env "    andi t0, t0, -32\n";
          put env "    sd a5, 8(t0)\n"
      | Some (mn, imm, i) ->
          put env "    %s %s, %s, %s\n" mn (sreg_name i) (sreg_name i) imm
      | None -> (
          emit_expr env 0 value;
          match env.cur with
          | Some f when env.native -> (
              (* The slot's convention was fixed at its declaration (or the
                 param list) and never moves: every store converts the
                 produced word into it. The convention used to follow the
                 assignment — a conditional `d = x` (a tagged word) flipped
                 the slot for every read after the branch, while the
                 skipped path still held the declaration's raw 0, and the
                 next read unboxed zero (T7.1's driver caught it: the read
                 request skipped the write's data receive). *)
              match List.assoc_opt name f.raw with
              | Some Emo_check.Float64 ->
                  (match value.Emo_ir.ety with
                  | Emo_check.Float64 -> () (* the raw bits already in fa0 *)
                  | _ ->
                      (* a tagged producer: the cell's bits into fa0 *)
                      put env "    andi t0, a0, -32\n";
                      put env "    fld fa0, 8(t0)\n");
                  put env "    fsd fa0, %d(sp)\n" (slot_offset env name)
              | Some Emo_check.Int64 -> (
                  (match value.Emo_ir.ety with
                  | Emo_check.Int64 -> () (* the raw payload already in a0 *)
                  | _ ->
                      (* a tagged producer: the cell's payload into a0 *)
                      put env "    andi a0, a0, -32\n";
                      put env "    ld a0, 8(a0)\n");
                  (* the loop's hot seat (feat/modern-desktop) *)
                  match List.assoc_opt name f.sregs with
                  | Some i -> put env "    mv %s, a0\n" (sreg_name i)
                  | None -> put env "    sd a0, %d(sp)\n" (slot_offset env name)
                  )
              | _ ->
                  (* a tagged slot: a raw numeric producer boxes at the
                 store, and the slot takes the new claim before the old
                 drops (T8.7's pool) *)
                  box_if_numeric env value.Emo_ir.ety;
                  emit_barrier env (slot_offset env name);
                  put env "    sd a0, %d(sp)\n" (slot_offset env name))
          | _ ->
              (* the dynamic rule: every slot tagged, every write through
             the barrier *)
              emit_barrier env (slot_offset env name);
              put env "    sd a0, %d(sp)\n" (slot_offset env name)))
  | If { cond; then_; else_ } ->
      let l_else = fresh_label env "else" in
      let l_end = fresh_label env "endif" in
      let mark = List.length env.owned in
      if not (emit_raw_cond env cond l_else) then begin
        emit_expr env 0 cond;
        put env "    andi t0, a0, 16\n";
        put env "    beqz t0, %s\n" l_else
      end;
      block env (fun () -> emit_stmts env then_);
      unwind_owned env mark;
      put env "    j %s\n" l_end;
      put env "%s:\n" l_else;
      block env (fun () -> emit_stmts env else_);
      unwind_owned env mark;
      put env "%s:\n" l_end
  | Case { scrutinee; branches } ->
      let scrut_slot = temp_offset env 0 in
      let mark = List.length env.owned in
      emit_expr env 3 scrutinee;
      (* the pattern tests read the tagged word: a raw numeric
         scrutinee boxes at the case boundary, and any binding the
         patterns make holds tagged words. The scrutinee's own birth
         claim rides the frame pool — it drains at the next statement's
         boundary, after the whole case has read it (T8.7's pool); the
         bindings took their own claims at the binds. *)
      box_if_numeric env scrutinee.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" scrut_slot;
      let l_end = fresh_label env "case_end" in
      List.iter
        (fun (b : Emo_ir.branch) ->
          (* the test jumps to l_next on failure; a match falls through
             into the bind, the guard, and the body *)
          let l_next = fresh_label env "skip" in
          let l_fail = fresh_label env "guardfail" in
          block env (fun () ->
              emit_pattern_test env scrut_slot b.Emo_ir.pattern l_next;
              rec_pattern_bind env scrut_slot b.Emo_ir.pattern;
              match b.Emo_ir.guard with
              | Some g ->
                  emit_expr env 2 g;
                  put env "    andi t0, a0, 16\n";
                  put env "    beqz t0, %s\n" l_fail;
                  emit_stmts env b.Emo_ir.body;
                  unwind_owned env mark;
                  put env "    j %s\n" l_end;
                  put env "%s:\n" l_fail;
                  unwind_owned env mark;
                  put env "%s:\n" l_next
              | None ->
                  emit_stmts env b.Emo_ir.body;
                  unwind_owned env mark;
                  put env "    j %s\n" l_end;
                  put env "%s:\n" l_next))
        branches;
      put env "%s:\n" l_end
  | Return_stmt e ->
      let f =
        match env.cur with Some f -> f | None -> invalid_arg "riscv: no frame"
      in
      if emit_tail env e then ()
      else begin
        emit_expr env 0 e;
        unbox_result_mismatch env f.fconv.cresult e.Emo_ir.ety;
        (* the claim rides home to the caller, whose site pools it *)
        if f.fconv.cresult = R_word && slot_owns env e.Emo_ir.ety then
          put env "    call emo_retain\n";
        (* a bare `return` in a Void body answers the Void immediate; a
           Void body carrying a lowerer-made closure tail call answers
           the callee's value, boxing a native numeric result into the
           tagged word the caller reads *)
        (match f.fconv.cresult with
        | R_void when e.Emo_ir.ety = Emo_check.Void ->
            put env "    li a0, %d\n" void_imm
        | R_void -> (
            match e.Emo_ir.ety with
            | Emo_check.Int64 when env.native -> call_runtime env "emo_box_i64"
            | Emo_check.Float64 when env.native ->
                call_runtime env "emo_box_f64"
            | _ -> ())
        | R_word when e.Emo_ir.ety = Emo_check.Void ->
            put env "    li a0, %d\n" void_imm
        | _ -> ());
        if (not env.native) && not (List.mem f.fname !const_thunks) then
          emit_unbox_result env f.fconv.cresult;
        if env.owned <> [] then begin
          put env "    mv a5, a0\n";
          emit_unwind_owned env 0;
          put env "    mv a0, a5\n"
        end;
        put env "    j %s\n" f.ret
      end
  | Set_field { self_; name; value } -> (
      let self_slot = temp_offset env 0 in
      emit_expr env 1 self_;
      put env "    sd a0, %d(sp)\n" self_slot;
      emit_expr env 1 value;
      box_if_numeric env value.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" (temp_offset env 1);
      put env "    ld t0, %d(sp)\n" self_slot;
      (* the field takes the new claim before the old drops (T8.7's
         pool). The field's address rides a3 across both calls, and so
         does nothing else: the retain and the release spend the
         t-registers, so the new word rides a5 across the release — the
         register the runtime keeps for its callers — and the old word
         is read off the field after the retain, the write barrier's
         own order. (It sat in t1 across the retain and the new word in
         t2 across the release: an identity value's retain overwrote t1
         with the new header, whose even count read as a pointer the
         release then decoded into t2, and the field held 3 — the
         counter's registry and model, at the Elm loop's first frame on
         the metal, emo-desktop A8.3.) *)
      let store () =
        put env "    call emo_retain\n";
        put env "    mv a5, a0\n";
        put env "    ld a0, 0(a3)\n";
        put env "    call emo_release\n";
        put env "    sd a5, 0(a3)\n"
      in
      match self_.Emo_ir.ety with
      | Emo_check.StructType _ | Emo_check.ClassType _ ->
          let idx = field_index env self_.Emo_ir.ety name in
          put env "    ld a0, %d(sp)\n" (temp_offset env 1);
          put env "    ld t0, %d(sp)\n" self_slot;
          put env "    andi t0, t0, -32\n";
          put env "    addi a3, t0, %d\n" (16 + (8 * idx));
          store ()
      | _ ->
          put env "    andi a0, t0, -32\n";
          put env "    ld t1, 8(a0)\n";
          let nlabel = string_label env name in
          put env "    la a1, %s\n" nlabel;
          put env "    li a2, %d\n" (String.length name);
          put env "    call emo_field_index\n";
          put env "    ld t0, %d(sp)\n" self_slot;
          put env "    andi t0, t0, -32\n";
          put env "    slli a2, a0, 3\n";
          put env "    addi a3, t0, 16\n";
          put env "    add a3, a3, a2\n";
          put env "    ld a0, %d(sp)\n" (temp_offset env 1);
          store ())
  | Assign_index { target; index; value } ->
      (* `arr[i] = v`: the base block's length word bounds the index
         (unsigned — a negative index reads as huge), then the store
         runs Set_field's own barrier order: the new word's retain
         before the old word's release, the element's address riding
         a3 across both calls alone. The index spills into a slot of
         its own before the value evaluates: a value's evaluation
         spends the temp registers — a call's, a nested read's own
         index — and the bounds check reads the index after it *)
      let self_slot = temp_offset env 0 in
      let index_slot = temp_offset env 1 in
      let value_slot = temp_offset env 2 in
      emit_expr env 1 target;
      put env "    sd a0, %d(sp)\n" self_slot;
      emit_expr env 1 index;
      if env.native && index.Emo_ir.ety = Emo_check.Int64 then
        put env "    mv t2, a0\n"
      else begin
        put env "    andi a0, a0, -32\n";
        put env "    ld t2, 8(a0)\n"
      end;
      sp_store env "t2" index_slot;
      emit_expr env 2 value;
      box_if_numeric env value.Emo_ir.ety;
      sp_store env "a0" value_slot;
      put env "    ld t0, %d(sp)\n" self_slot;
      put env "    andi t0, t0, -32\n";
      let l_oob = fresh_label env "stoob" in
      put env "    ld t1, 8(t0)\n";
      put env "    ld t2, %d(sp)\n" index_slot;
      put env "    bgeu t2, t1, %s\n" l_oob;
      put env "    slli t2, t2, 3\n";
      put env "    addi a3, t0, 16\n";
      put env "    add a3, a3, t2\n";
      put env "    ld a0, %d(sp)\n" value_slot;
      put env "    call emo_retain\n";
      put env "    mv a5, a0\n";
      put env "    ld a0, 0(a3)\n";
      put env "    call emo_release\n";
      put env "    sd a5, 0(a3)\n";
      let l_ok = fresh_label env "stok" in
      put env "    j %s\n" l_ok;
      put env "%s:\n" l_oob;
      let label = string_label env "index out of bounds" in
      put env "    la a0, %s\n" label;
      put env "    la a1, %s_end\n" label;
      call_runtime env "emo_fail";
      put env "%s:\n" l_ok
  | Set_global_var { name; value } ->
      (* the module-level `var`'s overwrite: the new word's claim lands
         before the old drops — the c host's barrier order — and the
         store follows *)
      let v_slot = temp_offset env 0 in
      emit_expr env 0 value;
      box_if_numeric env value.Emo_ir.ety;
      put env "    sd a0, %d(sp)\n" v_slot;
      put env "    call emo_retain\n";
      put env "    la t0, %s\n" (global_cell name);
      put env "    ld a0, 0(t0)\n";
      put env "    call emo_release\n";
      put env "    la t1, %s\n" (global_cell name);
      put env "    ld a0, %d(sp)\n" v_slot;
      put env "    sd a0, 0(t1)\n"
  | Send { target; message } ->
      (* the send boundary: the message snapshots in emo_send and the
         sender yields — the call returns when this process is next
         scheduled. The ring's claim is the send's own, taken inside
         emo_send on the copy. *)
      emit_expr env 0 target;
      put env "    sd a0, %d(sp)\n" (temp_offset env 0);
      emit_expr env 1 message;
      box_if_numeric env message.Emo_ir.ety;
      put env "    mv a1, a0\n";
      put env "    ld a0, %d(sp)\n" (temp_offset env 0);
      put env "    call emo_send\n"
  | Receive { branches } ->
      (* the mailbox scan (T3.3): the index rides s0 — every helper is
         ABI-clean and the switch saves the callee-saved set — the
         candidate message stages in temp slot 0, the pattern machinery
         uses slots 1 and 2, and guards evaluate at depth 3. The first
         message a pattern and its guard accept dequeues; nothing
         accepting anywhere parks the process and the scan restarts
         from the oldest message on waking. Each candidate's clone
         pools at its copy-out (T8.7's pool); the failed candidates
         release at the scan's drain, before the park. *)
      let msg_slot = temp_offset env 0 in
      let l_test = fresh_label env "recv_scan" in
      let l_park = fresh_label env "recv_park" in
      let l_end = fresh_label env "recv_end" in
      let mark = List.length env.owned in
      put env "    li s0, 0\n";
      put env "%s:\n" l_test;
      put env "    call emo_mb_count\n";
      put env "    bgeu s0, a0, %s\n" l_park;
      put env "    mv a0, s0\n";
      put env "    call emo_mb_at\n";
      put env "    sd a0, %d(sp)\n" msg_slot;
      List.iter
        (fun (b : Emo_ir.branch) ->
          let l_next = fresh_label env "skip" in
          let l_fail = fresh_label env "guardfail" in
          block env (fun () ->
              emit_pattern_test env msg_slot b.Emo_ir.pattern l_next;
              (* accepted by the pattern: the message crosses heaps now —
                 the copy-out (T5.2) lands it in this process's own arena
                 before any binding reads a word of it, because the
                 sender's arena reclaims the moment this receive clears
                 the last pin. The sender ring decides what is a value: a
                 gate request (the kernel's raw word) rides as-is. A guard
                 that still fails wastes the copy's quota and nothing else;
                 the pin holds and the scan continues over the copy, which
                 answers exactly as the snapshot would. *)
              put env "    ld a0, %d(sp)\n" msg_slot;
              put env "    mv a1, s0\n";
              put env "    call emo_copy_out_at\n";
              put env "    sd a0, %d(sp)\n" msg_slot;
              (* the clone's claim: the frame pool's, released at the
                 scan's drain (a failed candidate) or the statement's end
                 (an accepted one — the bindings hold their own) *)
              pool_result env Emo_check.Unknown;
              rec_pattern_bind env msg_slot b.Emo_ir.pattern;
              match b.Emo_ir.guard with
              | Some g ->
                  emit_expr env 3 g;
                  put env "    andi t0, a0, 16\n";
                  put env "    beqz t0, %s\n" l_fail;
                  (* accepted: the message leaves the mailbox, the body
                     runs *)
                  put env "    mv a0, s0\n";
                  put env "    call emo_mb_remove\n";
                  emit_stmts env b.Emo_ir.body;
                  unwind_owned env mark;
                  put env "    j %s\n" l_end;
                  put env "%s:\n" l_fail;
                  unwind_owned env mark;
                  (* the failed candidate's clone releases here, so the
                     next candidate's clone pools into a fresh window
                     (T8.7's pool) *)
                  (match env.cur with
                  | Some f -> pool_drain env f
                  | None -> ());
                  put env "%s:\n" l_next
              | None ->
                  put env "    mv a0, s0\n";
                  put env "    call emo_mb_remove\n";
                  emit_stmts env b.Emo_ir.body;
                  unwind_owned env mark;
                  put env "    j %s\n" l_end;
                  put env "%s:\n" l_next))
        branches;
      put env "    addi s0, s0, 1\n";
      put env "    j %s\n" l_test;
      put env "%s:\n" l_park;
      (match env.cur with
      | Some f -> pool_drain env f (* the failed candidates, together *)
      | None -> ());
      (* the park's argument: the scan's own count — s0 met it at the
         park, the word the stub re-checks under the mask (T8.20) *)
      put env "    mv a0, s0\n";
      put env "    call emo_park_receive\n";
      put env "    li s0, 0\n";
      put env "    j %s\n" l_test;
      put env "%s:\n" l_end
  | Raise e ->
      (* the raise gap's close (step 91): the exception value crosses
         tagged, the runtime renders its message and takes the profile's
         own loud tail — the c runtime's uncaught-exception announce,
         the metal's words *)
      emit_expr env 0 e;
      call_runtime env "emo_raise"
  | While { cond; body; _ } ->
      let head = fresh_label env "loop" in
      let exit_l = fresh_label env "endloop" in
      let mark = List.length env.owned in
      put env "%s:\n" head;
      if not (emit_raw_cond env cond exit_l) then begin
        emit_expr env 0 cond;
        put env "    andi t0, a0, 16\n";
        put env "    beqz t0, %s\n" exit_l
      end;
      env.loops <- (exit_l, head, mark) :: env.loops;
      block env (fun () -> emit_stmts env body);
      env.loops <- List.tl env.loops;
      unwind_owned env mark;
      put env "    j %s\n" head;
      put env "%s:\n" exit_l
  | For { init; cond; post; body; _ } ->
      (* the head tests, the body runs, the post label sits between the
         body and the jump back — a `continue` lands on the post, a
         `break` leaves past it. The init's bindings (the loop variable
         among them) hold their claims across the whole loop and release
         at the exit; the body's release at every back edge, and at
         every break and continue. *)
      let outer = List.length env.owned in
      let saved_bound = env.bound in
      let saved_cells = env.cell_live in
      emit_stmt env init;
      let mark = List.length env.owned in
      let head = fresh_label env "loop" in
      let post_l = fresh_label env "post" in
      let exit_l = fresh_label env "endloop" in
      put env "%s:\n" head;
      if not (emit_raw_cond env cond exit_l) then begin
        emit_expr env 0 cond;
        put env "    andi t0, a0, 16\n";
        put env "    beqz t0, %s\n" exit_l
      end;
      env.loops <- (exit_l, post_l, mark) :: env.loops;
      block env (fun () -> emit_stmts env body);
      env.loops <- List.tl env.loops;
      unwind_owned env mark;
      put env "%s:\n" post_l;
      (match env.cur with
      | Some f -> pool_drain env f (* the post's own boundary *)
      | None -> ());
      emit_stmt env post;
      put env "    j %s\n" head;
      put env "%s:\n" exit_l;
      unwind_owned env outer;
      (* the header's names (the loop variable among them) leave with
         the loop *)
      env.bound <- saved_bound;
      env.cell_live <- saved_cells
  | Break -> (
      match env.loops with
      | (exit_l, _, mark) :: _ ->
          emit_unwind_owned env mark;
          put env "    j %s\n" exit_l
      | [] -> refuse "`break` outside a loop")
  | Continue -> (
      match env.loops with
      | (_, continue_l, mark) :: _ ->
          emit_unwind_owned env mark;
          put env "    j %s\n" continue_l
      | [] -> refuse "`continue` outside a loop")

and describe_expr (e : Emo_ir.expr) : string =
  match e.Emo_ir.desc with
  | Type_ref _ -> "type references in value position"
  | Global_var _ -> "module-level `var`"
  | Map_lit _ -> "maps"
  | Bytes_new _ -> "Bytes"
  | List_new _ -> "List"
  | Builder_new -> "ArrayBuilder"
  | Make_exception _ -> "exceptions"
  | _ -> "this expression"

(* ---- Function emission ---- *)

(* A const thunk: a flag/value word pair in .data memoizes the
   initializer's result. The first call stores a0 into the value slot
   and flips the flag; every later call returns the stored word — an
   allocating initializer keeps its identity, as in the interpreter.
   The body is one `return <expr>`; its jump lands on the store block,
   which the fall-off path shares. *)
let emit_const_function env (f : Emo_ir.func) : unit =
  let n = Emo_ir.sanitize_ident f.Emo_ir.fname in
  let done_label = Printf.sprintf "emo_const_done_%s" n in
  let val_label = Printf.sprintf "emo_const_val_%s" n in
  let store = fresh_label env "const_store" in
  let hit = fresh_label env "const_hit" in
  (* a const thunk adopts its signature's convention (T2.1): the memo
     slot holds the raw result, and every reader — a call site keyed on
     the thunk's signature — boxes it back. The BODY's convention
     follows the profile (emo-desktop A9.1's find): on the user profile
     it runs dynamic — a native body would box its numerics through
     emo_box_i64, whose cells come from the running process's arena, and
     the memo they park in is the image's shared static memory — a
     builder's death leaves the memo pointing into an arena the next
     reader's table never mapped; dynamic keeps every numeric literal a
     static read-only cell and every container block on
     `emo_alloc_const`'s region, the one heap every pass's table maps
     for the machine's life. On the kernel profile the body stays
     native: its consts are scalar today (CHECK.md's bound), the
     builder's arena never dies on bare metal, and the spawn's carve is
     a live path the region's floor must not surprise. *)
  let conv = match conv_of f with Some c -> c | None -> dynamic_conv 0 in
  let native = not env.region in
  let dynamic_pid = (not native) && f.Emo_ir.fresult = Emo_check.Pid in
  let frm =
    {
      fbuf = Buffer.create 512;
      slots = [];
      named = 0;
      temps = 0;
      ret = store;
      size = 0;
      fconv = conv;
      raw = [];
      pool = 0;
      fname = f.Emo_ir.fname;
      sregs = [];
      body_start = fresh_label env "body";
    }
  in
  env.owned <- [];
  env.bound <- [];
  env.pool_live <- 0;
  (* the initializer is an expression — no bindings, so no shared
     cells; the fields still reset, the previous function's lists must
     not leak into this frame *)
  env.captured <- [];
  env.cell_live <- [];
  env.cur <- Some frm;
  env.native <- native;
  collect_stmts ~captured:[] frm f.Emo_ir.fbody;
  frm.temps <- stmts_depth f.Emo_ir.fbody + 2;
  pool_scan env frm f.Emo_ir.fbody;
  frm.size <-
    (8
    + (8 * (frm.named + frm.temps))
    + (if frm.pool > 0 then 8 + (8 * frm.pool) else 0)
    + 15)
    / 16 * 16;
  gput env "%s:\n" (func_label f.Emo_ir.fname);
  sp_frame_adjust env ~module_buf:true ~up:false frm.size;
  gput env "    sd ra, 0(sp)\n";
  gput env "    la t0, %s\n" done_label;
  gput env "    ld t1, 0(t0)\n";
  gput env "    bnez t1, %s\n" hit;
  (* the pool word starts at zero — the frame is dirty stack memory,
     and the body's first push reads it (T8.7's pool) *)
  if frm.pool > 0 then begin
    let off = pool_offset frm in
    if off <= 2047 then gput env "    sd zero, %d(sp)\n" off
    else begin
      gput env "    li t0, %d\n" off;
      gput env "    add t0, sp, t0\n";
      gput env "    sd zero, 0(t0)\n"
    end
  end;
  (* The body writes into [frm.fbuf] through [put]; its `return` jumps
     to the store label, so the value is in a0 when the store block
     runs. Everything after the prologue shares the frame buffer, and
     the whole function is appended to the module in one place — the
     order [emit_function] keeps. *)
  emit_stmts env f.Emo_ir.fbody;
  if env.owned <> [] then begin
    put env "    mv a5, a0\n";
    unwind_owned env 0;
    put env "    mv a0, a5\n"
  end;
  put env "%s:\n" store;
  (* the result rides a5 across the drain, whatever its kind (the
     function epilogue's rule) *)
  put env "    mv a5, a0\n";
  if conv.cresult = R_word && not dynamic_pid then
    put env "    call emo_retain\n"
    (* the memo's own claim — taken BEFORE the drain, which releases the
       build's pooled births: a dynamic const body's def value is a
       pooled record, and a claim taken after the drain parked the
       freelist cell the memo then answered every later reader
       (emo-desktop A9.1's find) *);
  pool_drain env frm;
  put env "    mv a0, a5\n";
  put env "    la t2, %s\n" val_label;
  (match conv.cresult with
  | R_int64 ->
      if native then put env "    sd a0, 0(t2)\n"
      else begin
        put env "    andi a0, a0, -32\n";
        put env "    ld a0, 8(a0)\n";
        put env "    sd a0, 0(t2)\n"
      end
  | R_float64 ->
      if native then put env "    fsd fa0, 0(t2)\n"
      else begin
        put env "    andi t0, a0, -32\n";
        put env "    fld fa0, 8(t0)\n";
        put env "    fsd fa0, 0(t2)\n"
      end
  | R_word ->
      (* a Pid rides raw in the memo: the dynamic build's Pid cell is
         its own convention, and the memo's readers rebuild a fresh cell
         from the number so a process's arena can die (emo-desktop
         A9.1's find — `const me = self_pid()` parked the cell and every
         send to `me` aimed at the pointer) *)
      if dynamic_pid then begin
        put env "    andi t0, a0, -32\n";
        put env "    ld a5, 8(t0)\n";
        put env "    call emo_release\n";
        put env "    mv a0, a5\n";
        put env "    la t2, %s\n" val_label
      end;
      put env "    sd a0, 0(t2)\n"
  | R_void -> put env "    sd a0, 0(t2)\n");
  put env "    li t1, 1\n";
  put env "    la t0, %s\n" done_label;
  put env "    sd t1, 0(t0)\n";
  put env "%s:\n" hit;
  put env "    la t0, %s\n" val_label;
  put env "    ld a0, 0(t0)\n";
  (match conv.cresult with
  | R_float64 -> put env "    fmv.d.x fa0, a0\n"
  | R_word ->
      if dynamic_pid then put env "    call emo_pid_at\n"
      else put env "    call emo_retain\n" (* the caller's claim *)
  | R_int64 | R_void -> ());
  put env "    ld ra, 0(sp)\n";
  sp_frame_adjust env ~module_buf:false ~up:true frm.size;
  put env "    ret\n";
  Buffer.add_buffer env.buf frm.fbuf;
  env.cur <- None

(* One function: label, prologue (ra + the param/capture spill), body,
   epilogue. A closure body takes its record in t0 and spills the
   captures into its own slots at entry. The convention (T2.1) drives
   the prologue and epilogue: a dynamic conv is all P_word/R_word, so
   it emits exactly the old shape; a typed conv spills each raw param
   to its slot. A native body (T2.2 — a fully typed def) stops there:
   the params stay raw, the locals and arithmetic stay raw, and the
   result answers in its rule-1 representation — no adapters at all. A
   dynamic body boxes its raw numeric params in place (after the
   captures, whose record rides in t0 — the boxing calls clobber the
   argument registers) and unboxes the tagged result at the return
   label. *)
let emit_function env ~(label : string) ~(fname : string)
    ~(params : (string * Emo_check.t) list) ~(captures : string list)
    ~(cell_captures : string list) ~(conv : conv) ~(native : bool)
    ~(pglobals : (string * Emo_ir.expr) list) ~(body : Emo_ir.stmt list) : unit
    =
  if List.length params > 8 then refuse "a def with more than eight parameters";
  let f =
    {
      fbuf = Buffer.create 512;
      slots = [];
      named = 0;
      temps = 0;
      ret = fresh_label env "ret";
      size = 0;
      fconv = conv;
      raw = [];
      pool = 0;
      fname;
      sregs = [];
      body_start = fresh_label env "body";
    }
  in
  let nparams = List.length params in
  (* a captured cell keys its slot as the cell — the closure body's
     reads and writes of the name dereference through it *)
  f.slots <-
    List.mapi (fun i (n, _) -> (n, i)) params
    @ List.mapi
        (fun i n ->
          let key = if List.mem n cell_captures then cell_key n else n in
          (key, nparams + i))
        captures;
  f.named <- nparams + List.length captures;
  (* the body's captured names decide which `var` bindings become
     shared cells; a closure body's own captured cells arrive live *)
  env.captured <- captured_names body;
  env.cell_live <- cell_captures;
  (* a native body's typed numeric params hold raw payloads *)
  if native then
    f.raw <-
      List.filter_map
        (fun (n, t) ->
          match t with
          | Emo_check.Int64 | Emo_check.Float64 -> Some (n, t)
          | _ -> None)
        params;
  (* the claim world starts empty: the params and captures are the
     names a re-binding would barrier against (T8.7's pool) *)
  env.owned <- [];
  env.bound <- List.map fst params @ captures;
  env.pool_live <- 0;
  env.cur <- Some f;
  env.native <- native;
  collect_stmts ~captured:env.captured f body;
  f.temps <- stmts_depth body + 2;
  (* the globals' inits evaluate inside this frame too, ahead of the
     body — their depth needs join the body's, or an aggregate literal's
     element regions (the spills at [d..d+n-1], the children at [d+n])
     run past [temps] and the deepest spill lands on the pool word: the
     count reads a record pointer and the next birth fails the ceiling
     (the varcap probes' first metal run found it) *)
  List.iter
    (fun (_, e) ->
      let d = expr_depth e + 2 in
      if d > f.temps then f.temps <- d)
    pglobals;
  pool_scan env f body;
  (* The loop's hot reads ride s6..s11 (feat/modern-desktop): the raw
     Int64 locals the body reads inside its loops, the top six by count.
     A name qualifies only when every binding that can hold it is Int64
     — the slot's convention never moves (T7.1) — and the raw list's
     membership gates every read and store at emission time. *)
  if native && not env.region then begin
    let lets = ref [] in
    let rec tys (s : Emo_ir.stmt) =
      match s with
      | Let { name; init; _ } -> lets := (name, init.Emo_ir.ety) :: !lets
      | If { then_; else_; _ } ->
          List.iter tys then_;
          List.iter tys else_
      | While { body; _ } -> List.iter tys body
      | For { init; body; post; _ } ->
          tys init;
          List.iter tys body;
          tys post
      | Receive { branches } ->
          List.iter
            (fun (b : Emo_ir.branch) -> List.iter tys b.Emo_ir.body)
            branches
      | Case { branches; _ } ->
          List.iter
            (fun (b : Emo_ir.branch) -> List.iter tys b.Emo_ir.body)
            branches
      | _ -> ()
    in
    List.iter tys body;
    let pattern_bound = ref [] in
    let rec binds (s : Emo_ir.stmt) =
      match s with
      | Receive { branches } ->
          List.iter
            (fun (b : Emo_ir.branch) ->
              List.iter
                (fun n -> pattern_bound := n :: !pattern_bound)
                (pattern_bindings b.Emo_ir.pattern);
              List.iter binds b.Emo_ir.body)
            branches
      | Case { branches; _ } ->
          List.iter
            (fun (b : Emo_ir.branch) ->
              List.iter
                (fun n -> pattern_bound := n :: !pattern_bound)
                (pattern_bindings b.Emo_ir.pattern);
              List.iter binds b.Emo_ir.body)
            branches
      | If { then_; else_; _ } ->
          List.iter binds then_;
          List.iter binds else_
      | While { body; _ } -> List.iter binds body
      | For { init; body; post; _ } ->
          binds init;
          List.iter binds body;
          binds post
      | _ -> ()
    in
    List.iter binds body;
    let allint n =
      (match List.assoc_opt n params with
        | Some t -> t = Emo_check.Int64
        | None -> true)
      && (not (List.mem n captures))
      (* a shared cell's slot holds the box — no raw seat *)
      && (not (List.mem n env.captured))
      && (not (List.mem n !pattern_bound))
      && List.for_all (fun (m, t) -> m <> n || t = Emo_check.Int64) !lets
    in
    let candidates =
      List.filter (fun (n, _) -> allint n) (loop_hot_vars body)
    in
    let sorted = List.sort (fun a b -> compare (snd b) (snd a)) candidates in
    let rec pick k taken = function
      | (n, _) :: rest when k < sreg_count ->
          pick (k + 1) ((n, k) :: taken) rest
      | _ -> List.rev taken
    in
    f.sregs <- pick 0 [] sorted
  end;
  (* the globals' inits pool their births one after another with no
     boundary between them — one walk carries the accumulation *)
  if pglobals <> [] then begin
    let ctr = ref 0 in
    List.iter (fun (_, e) -> pool_expr env ctr e) pglobals;
    if !ctr > f.pool then f.pool <- !ctr
  end;
  f.size <-
    (8
    + (8 * (f.named + f.temps))
    + (if f.sregs <> [] then 8 * sreg_count else 0)
    + (if f.pool > 0 then 8 + (8 * f.pool) else 0)
    + 15)
    / 16 * 16;
  (* a body that ends any path in a call to itself runs as a rebind
     loop: its tagged parameters take their own claims at every entry
     and give them up at every exit, so the rebind's barriers balance *)
  let self_tail = has_self_tail fname body in
  let word_params =
    List.filter
      (fun (_, k) -> k = P_word)
      (List.mapi (fun i k -> (i, k)) conv.cparams)
  in
  gput env "%s:\n" label;
  sp_frame_adjust env ~module_buf:true ~up:false f.size;
  gput env "    sd ra, 0(sp)\n";
  (* the loop's hot seats saved: the frame's top block holds them for
     the epilogue's restore (feat/modern-desktop) *)
  List.iter
    (fun (_, i) ->
      gput env "    sd %s, %d(sp)\n" (sreg_name i)
        (f.size - (8 * sreg_count) + (8 * i)))
    f.sregs;
  (* every raw param to its own slot first — the boxing calls clobber
     the argument registers, so nothing may still ride in one *)
  List.iteri
    (fun i (k, reg) ->
      let off = 8 + (8 * i) in
      match k with
      | P_float64 -> gput env "    fsd fa%d, %d(sp)\n" reg off
      | _ -> gput env "    sd a%d, %d(sp)\n" reg off)
    (bank_assign conv.cparams);
  List.iteri
    (fun i _ ->
      gput env "    ld t1, %d(t0)\n" (16 + (8 * i));
      gput env "    sd t1, %d(sp)\n" (8 + (8 * (nparams + i))))
    captures;
  (* the rebind loop's parameters: their claims are the slots' *)
  if self_tail then
    List.iter
      (fun (i, _) ->
        gput env "    ld a0, %d(sp)\n" (8 + (8 * i));
        gput env "    call emo_retain\n")
      word_params;
  (* the dynamic body's entry adapter: box each raw numeric param into
     the cell the body reads, and claim it so Assign_var barriers and
     sends never drop or free it under the frame *)
  if not native then
    List.iteri
      (fun i k ->
        let off = 8 + (8 * i) in
        match k with
        | P_int64 ->
            gput env "    ld a0, %d(sp)\n" off;
            box_result env "emo_box_i64";
            gput env "    call emo_retain\n";
            gput env "    sd a0, %d(sp)\n" off
        | P_float64 ->
            gput env "    fld fa0, %d(sp)\n" off;
            box_result env "emo_box_f64";
            gput env "    call emo_retain\n";
            gput env "    sd a0, %d(sp)\n" off
        | P_word -> ())
      conv.cparams;
  (* the loop's hot seats take their starts from the slots — the Let
     bound ones re-seat at their binding (feat/modern-desktop) *)
  List.iter
    (fun (n, i) ->
      gput env "    ld %s, %d(sp)\n" (sreg_name i) (slot_offset env n))
    f.sregs;
  (* the pool word starts at zero before anything pools: the globals'
     inits run ahead of the body, and the frame is dirty stack memory *)
  (* the module vars' cells take their initializers before the body:
     the pinit carries no Set_global_var for them, so the prologue is
     the only writer — the c host's own init sequence. The inits pool
     their births one after another with no boundary between them —
     one walk carries the accumulation. *)
  if f.pool > 0 then begin
    let off = pool_offset f in
    if off <= 2047 then put env "    sd zero, %d(sp)\n" off
    else begin
      put env "    li t0, %d\n" off;
      put env "    add t0, sp, t0\n";
      put env "    sd zero, 0(t0)\n"
    end
  end;
  let gctr = ref 0 in
  List.iter
    (fun (g, init) ->
      pool_expr env gctr init;
      emit_expr env 0 init;
      box_if_numeric env init.Emo_ir.ety;
      (* the birth's claim already rides the pool — emit_expr's arms
         pool their own births, the walk's mirror — and the cell takes
         its own with the retain; a second put would answer the drain
         twice and free a word the cell still holds *)
      put env "    call emo_retain\n";
      put env "    la t0, %s\n" (global_cell g);
      put env "    sd a0, 0(t0)\n")
    pglobals;
  if !gctr > f.pool then f.pool <- !gctr;
  put env "%s:\n" f.body_start;
  emit_stmts env body;
  (* Fall-off: a body that reaches here is a Void block — a def with
     a value result returns through `Return_stmt`'s jump — so whatever
     the last statement left in a0 answers the Void immediate. *)
  (match conv.cresult with
  | R_word | R_void -> put env "    li a0, %d\n" void_imm
  | _ -> ());
  (* a dynamic body returning a raw Int64/Float64 unboxes before the
     unwind and drain release the local cells it may have read from *)
  if not native then emit_unbox_result env conv.cresult;
  if env.owned <> [] then begin
    put env "    mv a5, a0\n";
    unwind_owned env 0;
    put env "    mv a0, a5\n"
  end;
  put env "%s:\n" f.ret;
  (* the result rides a5 across the param releases and the drain,
     whatever its kind: a raw Int64 answers in a0 like a tagged word
     does, and the releases spend a0 — the kernel's read_byte returned
     its own pool address until this held for every result (T8.7's pool) *)
  put env "    mv a5, a0\n";
  if not native then
    List.iteri
      (fun i k ->
        match k with
        | P_int64 | P_float64 ->
            put env "    ld a0, %d(sp)\n" (8 + (8 * i));
            put env "    call emo_release\n"
        | P_word -> ())
      conv.cparams;
  if self_tail then
    List.iter
      (fun (i, _) ->
        put env "    ld a0, %d(sp)\n" (8 + (8 * i));
        put env "    call emo_release\n")
      word_params;
  pool_drain env f;
  put env "    mv a0, a5\n";
  (* the loop's hot seats home (feat/modern-desktop) *)
  List.iter
    (fun (_, i) ->
      put env "    ld %s, %d(sp)\n" (sreg_name i)
        (f.size - (8 * sreg_count) + (8 * i)))
    f.sregs;
  put env "    ld ra, 0(sp)\n";
  sp_frame_adjust env ~module_buf:false ~up:true f.size;
  put env "    ret\n";
  Buffer.add_buffer env.buf f.fbuf;
  env.cur <- None

(* A constructor: the params arrive in a0.., the fresh instance (with
   its struct id and zeroed fields) binds self, the init body runs, and
   self returns. *)
let emit_ctor env (c : Emo_ir.struct_) (info : struct_info) : unit =
  let ctor = c.Emo_ir.cname ^ "__new" in
  let real_params =
    match c.Emo_ir.cinit with
    | Some init -> List.tl init.Emo_ir.fparams
    | None -> []
  in
  let body =
    match c.Emo_ir.cinit with
    | Some init ->
        Emo_ir.check_params_stmt init.Emo_ir.fchecks init.Emo_ir.fbody
    | None -> []
  in
  let f =
    {
      fbuf = Buffer.create 512;
      slots = [];
      named = 0;
      temps = 0;
      ret = fresh_label env "ret";
      size = 0;
      fconv = dynamic_conv (List.length real_params + 1);
      raw = [];
      pool = 0;
      fname = ctor;
      sregs = [];
      body_start = fresh_label env "body";
    }
  in
  let nparams = List.length real_params in
  f.slots <-
    List.mapi (fun i (n, _) -> (n, i)) real_params @ [ ("self", nparams) ];
  f.named <- nparams + 1;
  env.owned <- [];
  env.bound <- List.map fst real_params @ [ "self" ];
  env.pool_live <- 0;
  env.captured <- captured_names body;
  env.cell_live <- [];
  env.cur <- Some f;
  env.native <- false;
  env.fstruct <- Some c.Emo_ir.cdisplay;
  collect_stmts ~captured:env.captured f body;
  f.temps <- stmts_depth body + 2;
  pool_scan env f body;
  f.size <-
    (8
    + (8 * (f.named + f.temps))
    + (if f.pool > 0 then 8 + (8 * f.pool) else 0)
    + 15)
    / 16 * 16;
  gput env "%s:\n" (func_label ctor);
  sp_frame_adjust env ~module_buf:true ~up:false f.size;
  gput env "    sd ra, 0(sp)\n";
  List.iteri
    (fun i _ -> if i < 8 then gput env "    sd a%d, %d(sp)\n" i (8 + (8 * i)))
    real_params;
  (* the stack-passed params (the ones past a7) ride the caller's area
     at 0(sp) at entry; the frame's own allocation has moved them to
     (f.size + 8*j)(sp), and they spill into their slots here — before
     anything can overwrite that area *)
  List.iteri
    (fun i _ ->
      if i >= 8 then begin
        let src = f.size + (8 * (i - 8)) in
        if src <= 2047 then begin
          gput env "    ld t1, %d(sp)\n" src;
          gput env "    sd t1, %d(sp)\n" (8 + (8 * i))
        end
        else begin
          gput env "    li t6, %d\n" src;
          gput env "    add t6, t6, sp\n";
          gput env "    ld t1, 0(t6)\n";
          gput env "    sd t1, %d(sp)\n" (8 + (8 * i))
        end
      end)
    real_params;
  gput env "    li a0, %d\n" info.cls_id;
  gput env "    li a1, %d\n" (List.length info.cls_fields);
  gput env "    call emo_instance_new\n";
  (* the fresh self's birth claim is the frame's own — the owned stack
     holds it, never the pool: the init body's statement boundaries
     must not reclaim the object under construction (T8.7's pool). No
     second retain here: the birth claim IS the frame's, and the exit's
     unwind gives it back — a retain on top left every construction one
     claim over its owner, and the object never reached zero *)
  env.owned <- [ ("self", 8 + (8 * nparams)) ];
  gput env "    sd a0, %d(sp)\n" (8 + (8 * nparams));
  (* the pool word starts at zero, like every body's (T8.7's pool) *)
  if f.pool > 0 then begin
    let off = pool_offset f in
    if off <= 2047 then gput env "    sd zero, %d(sp)\n" off
    else begin
      gput env "    li t0, %d\n" off;
      gput env "    add t0, sp, t0\n";
      gput env "    sd zero, 0(t0)\n"
    end
  end;
  emit_stmts env body;
  put env "    ld a0, %d(sp)\n" (8 + (8 * nparams));
  put env "    call emo_retain\n";
  (* the caller's claim on self *)
  put env "    mv a5, a0\n";
  unwind_owned env 0;
  put env "    mv a0, a5\n";
  put env "%s:\n" f.ret;
  put env "    mv a5, a0\n";
  pool_drain env f;
  put env "    mv a0, a5\n";
  put env "    ld ra, 0(sp)\n";
  sp_frame_adjust env ~module_buf:false ~up:true f.size;
  put env "    ret\n";
  Buffer.add_buffer env.buf f.fbuf;
  env.fstruct <- None;
  env.cur <- None

(* ---- The runtime ---- *)

(* The assembly opens with the architecture attribute in every shape: it
   precedes whatever code follows, the compiler's boot stub or a
   package-provided one. *)
let arch_directive = "    .attribute arch, \"rv64gc\"\n"

(* The boot stub: the image's entry discipline. This is the one piece of
   the runtime a package may replace (EmoOS T3.1) — a package's
   `runtime.S` takes the image's entry over while the runtime body below
   stays: `emo_runtime_init`, `emo_program`, the allocator, and every
   other symbol the generated code calls remain the compiler's. The stub
   owns the entry symbol the linker script names (the default script's
   `ENTRY(emo_start)`) and the boot discipline — a kernel package writes
   its own and never touches this one. *)
let boot_stub_asm =
  {asm|
# ---- The freestanding runtime ----
#
# Boot profile A: OpenSBI enters emo_start in S-mode with a0 = hart id
# and a1 = the DTB pointer. Non-boot harts park forever; the boot hart
# clears .bss, sets the stack, initializes the heap cursor, runs the
# program, and asks SBI to power off (legacy a7 = 8 — under QEMU the
# machine exits 0).

    .section .text
    .globl emo_start
emo_start:
    bnez a0, emo_park
    la sp, emo_stack_top
    la t0, __emo_bss_start
    la t1, __emo_bss_end
1:
    bgeu t0, t1, 2f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
2:
    call emo_runtime_init
    call emo_program
    li a7, 8
    ecall
emo_park:
    wfi
    j emo_park
|asm}

(* The user profile's boot stub (EmoOS T4.1): the kernel loads this image
   and enters it in U-mode through sret — a0 is whatever the kernel left,
   not a hart id, and the SBI is unreachable from U-mode. The stub owns
   no CSR: it clears .bss, sets its own stack (the image carries it in
   .bss), runs the program, and exits with the gate's exit verb (T4.2's
   ABI: verb 0), which lands in the kernel and never returns. *)
let user_boot_stub_asm =
  {asm|
# ---- The user profile's boot stub (EmoOS T4.1) ----
#
# The kernel loads the image and enters it in U-mode through sret: a0 is
# the kernel's, not a hart id, and the SBI is unreachable from U-mode.
# No runtime CSRs — the stub clears .bss, sets the stack the image
# carries, runs the program, and exits with the gate's exit verb, which
# lands in the kernel and never returns.

    .section .text
    .globl emo_start
emo_start:
    la sp, emo_stack_top
    la t0, __emo_bss_start
    la t1, __emo_bss_end
1:
    bgeu t0, t1, 2f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
2:
    la t0, emo_program
    la t1, emo_user_program_cell
    sd t0, 0(t1)
    # the arena cells (T5.1): the addresses of this image's own root
    # slot's arena cursor and end, parked where the kernel's trap shim
    # reads and writes them — every U-mode boundary crossing hands the
    # running pass's arena to this image's allocator through them. The
    # pointers are identity-addressed — the boot image's link address
    # is its physical one — and a disk ELF's pages sit in an allocator
    # run: the kernel's exec parks the image's translation (the run's
    # base less the first page, emo-desktop A11.1) in the cells page's
    # delta word, and the stub adds it — zero for the boot image, the
    # run's offset for an exec'd one — so the hand lands in this
    # image's own words whichever table satp named when it was parked.
    # the raw address parks first (0x87fff068): this image's slot
    # word's own link address, the same constant every image of this
    # profile links — the base the kernel's exec adds the delta to
    # when it parks the shared pair before the child's first run.
    la t0, emo_procs
    addi t0, t0, 576
    li t1, 0x87fff068
    sd t0, 0(t1)
    li t2, 0x87fff048
    ld t2, 0(t2)
    add t0, t0, t2
    la t1, emo_user_arena_cell
    sd t0, 0(t1)
    addi t0, t0, 8
    la t1, emo_user_alim_cell
    sd t0, 0(t1)
    # the boot image's own pair (emo-desktop A11.1): the trap shim's
    # boot-pass branches read these, not the shared cells — a disk
    # ELF's entry re-parks the shared pair for its own arena words,
    # and the boot pass's hand must name the boot image's own words
    # forever after. The boot image's stub parks both pairs; an exec'd
    # image's parks the shared pair only — the delta is the tell, zero
    # for the boot image, the run's offset for a disk ELF.
    la t0, emo_procs
    addi t0, t0, 576
    li t2, 0x87fff048
    ld t2, 0(t2)
    add t0, t0, t2
    bnez t2, 5f
    li t1, 0x87fff050
    sd t0, 0(t1)
    addi t0, t0, 8
    li t1, 0x87fff058
    sd t0, 0(t1)
    la t0, emo_procs
    addi t0, t0, 576
    li t2, 0x87fff048
    ld t2, 0(t2)
    add t0, t0, t2
5:
    la t1, emo_user_arena_cell
    sd t0, 0(t1)
    addi t0, t0, 8
    la t1, emo_user_alim_cell
    sd t0, 0(t1)
    # the console hook (T3.5's shape, the user profile's park): every
    # byte the runtime prints rides the gate's write verb — the one
    # crossing a user pass's bytes honestly make. Without the park a
    # print falls into the legacy ecall, whose a0 the gate reads as a
    # buffer address and refuses: the silence A7.2's first frame
    # found, `emo_fail`'s announce unheard since.
    la t0, emo_user_console_hook
    la t1, emo_console_hook
    sd t0, 0(t1)
    # the line hook beside it: `println`'s whole line one crossing. The
    # byte hook's crossings left a line open between its bytes, and
    # another pass's line landed there.
    la t0, emo_user_print_line
    la t1, emo_print_line_hook
    sd t0, 0(t1)
    call emo_runtime_init
    call emo_program
    li a7, 0
    ecall
3:
    wfi
    j 3b
|asm}

(* The user profile's extra .bss: the user-program cell (T4.4) — the
   stub parks this image's emo_program there, the one address no ELF
   header carries and no user code can name, and the kernel's process
   service starts a spawned process at it — and the arena cells
   (T5.1): the addresses of this image's root slot's arena words, the
   one pair of words the kernel's trap shim reads and writes at every
   U-mode boundary crossing, so the user image's own allocator charges
   whichever pass the kernel is running. The user profile's linker
   script gives the section its fixed address under the top of RAM. *)
let user_cell_asm =
  {asm|

# ---- The user-program cell (EmoOS T4.4) and the arena cells (T5.1) ----

    .section .emo_ucall, "aw", @nobits
    .globl emo_user_program_cell
emo_user_program_cell:
    .zero 8
    .globl emo_user_arena_cell
emo_user_arena_cell:
    .zero 8
    .globl emo_user_alim_cell
emo_user_alim_cell:
    .zero 8
|asm}

(* The console hook's entry and its one-byte buffer (emo-desktop A10.3,
   T3.5's shape, the user profile's park): the boot stub writes the
   entry into `emo_console_hook`, and a single byte the runtime emits —
   `emo_fail`'s newline, a diagnostic's digit — rides the gate's write
   verb from this buffer, one byte per crossing. Before the park a user
   pass's print fell into the legacy ecall, whose a0 the gate reads as a
   buffer address and refuses: the bytes said nothing, the silence
   A7.2's first frame found and left. The buffer sits in the image's
   own .bss — the writable segment the gate's `check_write` admits
   (the cells page is not a segment, and a byte there dies at the
   range check; the first park put it there and the wire stayed
   silent) — and the gate's copy runs interrupt-masked, so no other
   pass's byte can land between the store and the read.
   `println` no longer walks it (the line hook below): a body said one
   byte per crossing was a line left open between its bytes, and the
   wire's reader matches lines — the desktop's minute-turn repaint
   tore the editor's `left` into `lef`, `desk 256`, `t` (2026-12-11).
   The walk stays the road when the line hook answers otherwise. *)
let user_console_hook_asm =
  {asm|

# ---- The console hook's park (emo-desktop A10.3, T3.5's shape) ----

    .section .text
    .globl emo_user_console_hook
emo_user_console_hook:
    la t2, emo_user_console_byte
    sb a0, 0(t2)            # the byte parks in the cell
    mv a0, t2               # the gate's write verb: (cell, one byte);
    li a1, 1                #   under OpenSBI the same ecall renders the
    li a7, 1                #   pointer's low byte, so this hook's world
    ecall                   #   is the kernel's — the direct boot reads
    ret                     #   the demo through the kernel's own serial

# ---- The line hook's park ----
#
# emo_user_print_line: a0 = a body's start, a1 = its one-past end — the
# whole line, the newline after it, through the gate's write verb in one
# crossing; a0 = 1 back when it was said. The body cannot cross off its
# own bytes: a pass's heap is an allocator's run outside the image's
# segments, where the gate's range check refuses it — so every piece
# lands first in the cell, the image's own .bss, a segment the check
# admits. The gate stages one page (2048 bytes): a longer body crosses
# a page at a time, the last piece the newline after it. The cell is
# the image's, its passes' — the busy word claims it (one atomic swap,
# no waiting): a pass finding it taken answers 0 and the byte walk
# says the line, the road before the hook; a pass dying mid-line leaves
# the word set and the image walks from then on, never silently.

    .globl emo_user_print_line
emo_user_print_line:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    la t2, emo_user_console_busy
    li t4, 1
    amoswap.d.aqrl t4, t4, (t2)
    bnez t4, .Lupl_busy     # another pass of this image holds the cell
    mv s0, a0               # the cursor
    mv s1, a1               # the end
.Lupl_page:
    sub t1, s1, s0          # the bytes left
    li s2, 2048             # the piece: the gate's staging page...
    bleu t1, s2, .Lupl_piece
    j .Lupl_copy
.Lupl_piece:
    mv s2, t1               #   ...or what is left under it
.Lupl_copy:
    la t2, emo_user_console_line
    add t3, t2, s2          # the piece's one-past end in the cell
.Lupl_byte:
    bgeu t2, t3, .Lupl_said
    lbu t4, 0(s0)
    sb t4, 0(t2)
    addi s0, s0, 1
    addi t2, t2, 1
    j .Lupl_byte
.Lupl_said:
    la a0, emo_user_console_line
    mv a1, s2
    li a7, 1
    beq s2, t1, .Lupl_last  # the piece is what was left: the line's end
    ecall
    add s0, s0, s2
    j .Lupl_page
.Lupl_last:
    li t4, 10
    sb t4, 0(t2)            # the newline after the body
    addi a1, a1, 1
    ecall
    la t2, emo_user_console_busy
    amoswap.d.rl zero, zero, (t2)
    li a0, 1                # said
    j .Lupl_out
.Lupl_busy:
    li a0, 0                # not said: the caller's byte walk
.Lupl_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret

    .section .bss
    .balign 8
    .globl emo_user_console_byte
emo_user_console_byte:
    .zero 1
    .balign 8
    .globl emo_user_console_busy
emo_user_console_busy:
    .zero 8
    .globl emo_user_console_line
emo_user_console_line:
    .zero 2049
    .balign 8
|asm}

(* The runtime body: everything the generated code calls — the heap
   cursor's init, the bump allocator, failure, boxing, the atomic
   helpers, the dynamic dispatch and formatting support. The compiler
   always provides it; a package's boot stub calls into it like the
   program does. The allocator's exhaustion tail is not part of it:
   the profile picks that (arena_gone_asm below). *)
(* S-mode interrupt masking macros for the shared runtime's freelist
   windows: kernel images run in S-mode where timer preemption can slice
   a freelist push or pop, while user and app images run in U-mode where
   accessing sstatus traps with illegal instruction (cause 2) and no
   in-process green preemption exists. Likewise, a user/app pass's arena
   is swapped by the kernel's trap shim via cursor/end only (not slot
   offset 880), so the per-slot floor check applies to kernel images. *)
let irq_macros_asm ~profile =
  match profile with
  | "kernel" ->
      {asm|.macro emo_irq_save reg
    csrr \reg, sstatus
    andi \reg, \reg, 2
    csrci sstatus, 2
.endm
.macro emo_irq_restore reg
    beqz \reg, .Lirq_done_\@
    csrsi sstatus, 2
.Lirq_done_\@:
.endm
.macro emo_rel_floor_check blk, slot, ok_label
    ld t4, 880(\slot)
    bnez t4, .Lrf_a\@
    la t4, emo_heap_start
.Lrf_a\@:
    slli t5, \blk, 32
    srli t5, t5, 32         # both sides in the physical domain: the
    slli t6, t4, 32         #   arena lives under two spellings and the
    srli t6, t6, 32         #   bound is the memory's (TOFIX T-14's
    bgeu t5, t6, \ok_label  #   smoke chase)
.endm
|asm}
  | _ ->
      {asm|.macro emo_irq_save reg
.endm
.macro emo_irq_restore reg
.endm
.macro emo_rel_floor_check blk, slot, ok_label
    j \ok_label
.endm
|asm}

let runtime_asm =
  {asm|# ---- The bump allocator ----
#
# emo_alloc: a0 = payload words, a0 = the block (raw pointer, header
# word first). Every allocation charges the current process's own
# arena (EmoOS T5.1) — the slot holds the cursor and the end — so a
# runaway process exhausts its own quota, loudly and alone. The tagged
# layout stays ready for a collector.

    .globl emo_runtime_init
emo_runtime_init:
    # the process world (EmoOS T3.3): pid 1 is the root, running now on
    # the boot stack; every other slot is free, the run queue empty.
    # The root's arena is the whole image heap (T5.1); every spawned
    # process gets its own, carved from the root's remainder at spawn.
    la t0, emo_pid_counter
    li t1, 1
    sd t1, 0(t0)
    la t0, emo_cur_slot
    la t1, emo_procs
    sd t1, 0(t0)
    li t2, 1
    sd t2, 8(t1)            # the root's pid
    sd t2, 16(t1)           # alive
    # the arena words (emo-desktop A11.1): the boot image's root runs on
    # the image heap, and this store dresses them — but an exec'd disk
    # ELF's arena is the run the spawn claimed, whose cursor and end
    # the exec parked as values on the cells page (the identities the
    # image's own table maps — the run sits at identity in it). The
    # delta word is the tell: zero for the boot image, anything for an
    # exec'd one.
    li t2, 0x87fff048
    ld t2, 0(t2)
    beqz t2, 7f
    li t2, 0x87fff070
    ld t2, 0(t2)
    sd t2, 576(t1)
    li t2, 0x87fff078
    ld t2, 0(t2)
    sd t2, 584(t1)
    j 8f
7:
    la t0, emo_heap_start
    sd t0, 576(t1)          # the root's arena cursor — its end and the
                            #   const region ride the profile's tail
                            #   (`emo_runtime_init_tail`, emitted after
                            #   this blob), which also draws the root's
                            #   bump ceiling where the user image's const
                            #   region sits
8:
    addi sp, sp, -16
    sd ra, 0(sp)
    call emo_runtime_init_tail
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_alloc
emo_alloc:
    beqz a0, .Lalloc_zero   # DIAG T18.1: a zero-word request names
                            #   itself — its header would read zero on
                            #   the freelist and stick at the head
    addi sp, sp, -16
    emo_irq_save t0
    sd t0, 0(sp)            # the IE bit on entry: alloc runs inside the
                            #   spawn's masked region too, so the exit
                            #   restores the entry's state, never blindly
                            #   re-enabling (no-op in U-mode user/app)
    addi t0, a0, 1
    slli t0, t0, 3
    addi t0, t0, 31
    andi t0, t0, -32
    la t1, emo_cur_slot
    ld t1, 0(t1)            # the allocator is the current process
    ld t2, 584(t1)          # its arena end — the freelist's head word
    addi t2, t2, -8         #   rides there (T8.7's pool): the freed
    ld t3, 0(t2)            #   blocks serve first (T18.1) — a message's
    li t4, 0                #   copies would exhaust the bump alone, the
    beqz t3, .Lalloc_bump   #   freelist the walk home they answer for
.Lalloc_scan:
    li t5, 0x400000         # the walk's cap: four million 32-byte blocks,
                            #   four times what the largest arena (the
                            #   root's 32 MiB image heap) holds — walking
                            #   past this means the list holds a cycle. The
                            #   cap was 4096 while a carve was 64 KiB; the
                            #   Strings and the raw builders' arrays joined
                            #   the freelist with TOFIX T-14, and one
                            #   released array of six thousand cells named
                            #   its own chain a cycle
.Lalloc_step:
    ld t6, 0(t3)            # the freed header: refcount 0, the count below
    slli t6, t6, 32
    srli t6, t6, 32         # the count, zero-extended
    beq t6, a0, .Lalloc_fit # exact-fit (T18.1): smaller requests never
                            #   shrink larger blocks out of their size struct
    mv t4, t3               # the walk's predecessor
    ld t3, 8(t3)            # the link rides the freed payload's first word
    beqz t3, .Lalloc_bump
    addi t5, t5, -1
    bnez t5, .Lalloc_step
    j .Lalloc_cycle
.Lalloc_bump:
    ld t2, 576(t1)          # its arena cursor
    addi t2, t2, 31
    andi t2, t2, -32        # the block on the 32-line — the tagged word's
                            #   low bits are the tag's, so every block's
                            #   own address must leave them clear, whatever
                            #   phase the arena's base came in with
    add t3, t2, t0
    ld t4, 584(t1)          # its arena end — the quota's edge, minus the
    addi t4, t4, -8         #   freelist head word the arena carries at its
                            #   top (T8.7's pool): the head is arena memory
                            #   and travels with it, so no boundary crossing
                            #   ever hands it across
    bgeu t3, t4, emo_arena_gone
    sd t3, 576(t1)
    sd a0, 0(t2)
    mv a0, t2
    j .Lalloc_out
.Lalloc_fit:
    ld t6, 8(t3)            # the successor
    beqz t4, 1f
    sd t6, 8(t4)            # the predecessor's link skips it
    j 2f
1:  sd t6, 0(t2)            # the head moves
2:  sd a0, 0(t3)            # the count, refcount 0: the birth's claim is
    mv a0, t3               #   the constructor's to take (T18.1)
.Lalloc_out:
    ld t6, 0(sp)
    emo_irq_restore t6
    addi sp, sp, 16
    ret
.Lalloc_zero:
    la a0, msg_alloc0
    la a1, msg_alloc0_end
    call emo_fail
.Lalloc_cycle:
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_print_bytes
    li a0, 10
    call emo_console_emit
    # the freelist head, then three [addr, count, link] hops (s-regs so
    # console helpers cannot clobber the cursor across calls)
    la s0, emo_cur_slot
    ld s0, 0(s0)
    ld s1, 584(s0)
    addi s1, s1, -8
    ld s2, 0(s1)            # the head
    mv a0, s2
    call emo_diag_dec
    li a0, 32
    call emo_console_emit
    li s3, 3
.Lcyc_hop:
    beqz s2, .Lcyc_end
    ld a0, 0(s2)
    slli a0, a0, 32
    srli a0, a0, 32
    call emo_diag_dec
    li a0, 32
    call emo_console_emit
    ld s2, 8(s2)            # the link
    mv a0, s2
    call emo_diag_dec
    li a0, 10
    call emo_console_emit
    addi s3, s3, -1
    bnez s3, .Lcyc_hop
.Lcyc_end:
    la a0, msg_blocked
    la a1, msg_blocked_end
    call emo_fail

# emo_alloc_const: the const region's bump, shaped like emo_alloc but
# growing down from the heap's top — a region no pass's arena shares and
# every pass's table maps, because the region is the image's own heap
# bytes. A const initializer's blocks live here (emo-desktop A9.1's
# find): the memo slots they are parked into sit in the image's shared
# static memory, so a value built into one process's arena dangles the
# moment that process dies and the next process reads the memo — the
# machine's second consumer of the bitmap font met exactly that, the
# first consumer's pass gone and its arena unmapped in the reader's
# table). A block here wears the static marker — no claim moves its
# count — and the memo never releases anything, so the region never
# gives a byte back; exhaustion is the loud end like any arena's.
    .globl emo_alloc_const
emo_alloc_const:
    addi t0, a0, 1
    slli t0, t0, 3
    addi t0, t0, 31
    andi t0, t0, -32
    la t1, emo_const_cur
    ld t2, 0(t1)            # the region's cursor, at its top
    sub t3, t2, t0          # the block grows down: [t3, t2)
    andi t3, t3, -32        # the block 32-aligned — the tagged word's low
                            #   bits are the tag's, so every block's own
                            #   address must leave them clear (the region's
                            #   top is a heap end, 16-aligned only)
    la t4, emo_const_lim
    ld t4, 0(t4)
    bltu t3, t4, emo_arena_gone
    sd t3, 0(t1)
    li t4, 0x7FFFFFF0       # positive static marker (bit 63 clear so raw-
    slli t4, t4, 32         #   array bltz checks never misread const-region
    or t4, t4, a0           #   tagged arrays)
    sd t4, 0(t3)
    mv a0, t3
    ret

# ---- Identity reclamation (T8.7's pool) ----
#
# The counted kinds carry their refcount in the header word's high
# half, the payload word count staying in the low half: the identity
# kinds (Box, Closure, Instance) since T8.7, the numerics, the Tuple,
# the Array and the Bytes since the mailbox's accounting (T18.1), and
# the String since TOFIX T-14, and the Pid since TOFIX T-55. The Atomic
# shares its cell across processes and carries no count — the exception's
# cell waits for its arena, since a release that frees would have to know
# which arena's freelist to serve; the enum family carries no claims at
# all. A cell reaching zero walks its holdings (a Box its
# payload, a Closure its captures, an Instance its fields, a Tuple or
# an Array its elements; the numerics, the Bytes and the String are raw
# cargo and go straight back) and goes to the freelist, whose head
# lives in the arena itself, at the end word minus 8 — the head travels
# with the arena, so no boundary crossing ever carries it, and a spawn
# only has to zero it.
#
# The pool: each generated body keeps [count][items...] at a fixed
# offset in its own frame. Births push there (the transfer of the
# birth's own claim); reads retain first and push (a claim of the
# reader's own); the statement boundary drains; the frame's exit
# releases what is left. The count's ceiling rides every push — an
# emitter that undercounts is a loud failure, never a silent overrun.

# emo_ident_new: a0 = payload words, a1 = the frame pool's count word (0
# = none), a2 = the tag, a3 = the pool's ceiling; a0 = the tagged cell,
# refcount 1. The freelist serves first: the walk takes the first freed
# cell whose payload count fits, the link riding the freed payload's
# first word.
    .globl emo_ident_new
emo_ident_new:
    addi sp, sp, -40
    sd ra, 0(sp)
    sd a1, 8(sp)            # the pool word
    sd a2, 16(sp)           # the tag
    sd s0, 24(sp)           # the caller's s0: the generated code holds
                            #   live state in the s-regs across runtime
                            #   calls, and the mask bit needs a home
    emo_irq_save s0         # masked in kernel; no-op in U-mode user/app
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld t5, 584(t0)          # the arena's end; the head word at -8
    ld t2, -8(t5)
    li t3, 0                # the walk's predecessor
.Lidn_scan:
    beqz t2, .Lidn_bump
    ld t4, 0(t2)            # the freed header: refcount 0, the count below
    slli t6, t4, 32
    srli t6, t6, 32         # the count, zero-extended
    beq t6, a0, .Lidn_fit   # exact-fit: keep size structs intact
    mv t3, t2
    ld t2, 8(t2)            # the link
    j .Lidn_scan
.Lidn_fit:
    ld t4, 8(t2)            # the successor
    beqz t3, 1f
    sd t4, 8(t3)
    j 2f
1:  sd t4, -8(t5)           # the head moves
2:  li t4, 1
    slli t4, t4, 32
    or t4, t4, a0           # refcount 1, the requested count
    sd t4, 0(t2)
    mv t6, t2
    j .Lidn_tag
.Lidn_bump:
    call emo_alloc          # the block, the count header written
    ld t4, 0(a0)
    li t3, 1
    slli t3, t3, 32
    or t4, t4, t3
    sd t4, 0(a0)            # refcount 1
    mv t6, a0
.Lidn_tag:
    ld t0, 16(sp)           # the tag
    or t6, t6, t0           # the pool holds tagged words: the release
                            #   reads the kind off the word it releases
    ld t4, 8(sp)            # the pool word
    beqz t4, .Lidn_out
    ld t0, 0(t4)            # the count
    bgeu t0, a3, .Lidn_over
    addi t1, t4, 8
    slli t2, t0, 3
    add t1, t1, t2
    sd t6, 0(t1)            # items[count] = the tagged word
    addi t0, t0, 1
    sd t0, 0(t4)
.Lidn_out:
    mv a0, t6
    emo_irq_restore s0
    ld s0, 24(sp)
    ld ra, 0(sp)
    addi sp, sp, 40
    ret
.Lidn_over:
    la a0, msg_pool
    la a1, msg_pool_end
    call emo_fail

# emo_pool_put: a0 = the word, a1 = the frame pool's count word, a2 =
# the ceiling; the word waits for the statement boundary. The tag rides
# the word: a kind that carries no claim (the enum family) answers the
# release its tag says.
    .globl emo_pool_put
emo_pool_put:
    ld t0, 0(a1)
    bgeu t0, a2, .Lput_over
    j .Lput_ok
.Lput_over:
    la a0, msg_pool
    la a1, msg_pool_end
    call emo_fail
.Lput_ok:
    addi t1, a1, 8
    slli t2, t0, 3
    add t1, t1, t2
    sd a0, 0(t1)
    addi t0, t0, 1
    sd t0, 0(a1)
    ret

# emo_drain: a0 = the frame pool's count word; every word releases (the
# pool's own claims) and the count returns to zero. LIFO order — the
# claims are independent, the release walks carry their own stack. The
# pool word rides the frame: the callers hold values across this call
# in a5, and nothing here may touch it.
    .globl emo_drain
emo_drain:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)            # the pool word
1:  ld a0, 8(sp)
    ld t0, 0(a0)
    beqz t0, 2f
    addi t0, t0, -1
    sd t0, 0(a0)            # the count drops before the walk
    slli t2, t0, 3
    addi t3, a0, 8
    add t3, t3, t2
    ld a0, 0(t3)
    call emo_release
    j 1b
2:  ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_retain: a0 = a word; the counted kinds' refcount rises, the word
# answers unchanged. Immediates, zero, and every kind without a count
# pass through.
    .globl emo_retain
emo_retain:
    beqz a0, .Lret_out
    andi t0, a0, 1
    bnez t0, .Lret_out      # an immediate
    # a tagged pointer is a RAM address — physical (the height zero, bit
    # 31 set) or the kernel's high alias (the height 0xffffffc0); the
    # kernel's raw words (op << 32 | pid: the gate's requests, the death
    # notices) are neither, and a pid whose low bits spell an identity
    # kind must not read as one
    srli t1, a0, 32
    beqz t1, 1f
    li t2, 0xffffffc0
    bne t1, t2, .Lret_out
    j 2f
1:  srli t1, a0, 31
    beqz t1, .Lret_out
2:  srli t0, a0, 1
    andi t0, t0, 0xF        # the kind
    li t1, 0                # the Int64 cell: a heap block the claims
    beq t0, t1, .Lret_bump  #   track since the mailbox's accounting
                            #   (T18.1) — a message's rect fields come
                            #   home only through a count
    li t1, 1                # the Float64 cell: the same
    beq t0, t1, .Lret_bump
    li t1, 2                # String: the runtime-built blocks count
    beq t0, t1, .Lret_bump  #   (TOFIX T-14) — a literal's static cell
                            #   wears the marker and passes through
    li t1, 5                # Box
    beq t0, t1, .Lret_bump
    li t1, 6                # Closure
    beq t0, t1, .Lret_bump
    li t1, 11               # ArrayBuilder: the cell owns its backing
    beq t0, t1, .Lret_bump
    li t1, 9                # Pid: counted like the value kinds (T-55)
    beq t0, t1, .Lret_bump
    li t1, 10               # Bytes: the counted buffer (the wall's close)
    beq t0, t1, .Lret_bump
    li t1, 12               # Ref: the root registry counts its cells
    beq t0, t1, .Lret_bump
    li t1, 13               # Map: the entries' claims ride the cell
    beq t0, t1, .Lret_bump
    li t1, 3                # Tuple: the value kinds count since the
    beq t0, t1, .Lret_bump  #   mailbox's accounting (T18.1) — a message's
                            #   copy comes home only through a count
    li t1, 7                # Instance
    beq t0, t1, .Lret_bump
    li t1, 4                # Array: the same count, the raw-numbers
    bne t0, t1, .Lret_out   #   shape excepted — its header carries the
    andi t2, a0, -32        #   mark, no count behind it
    ld t1, 0(t2)
    bltz t1, .Lret_out
.Lret_bump:
    andi t0, a0, -32
    ld t1, 0(t0)
    srli t2, t1, 32         # static/immortal marker (0x7FFFFFF0): adding 16
    addi t2, t2, 16         #   sets bit 31 only for height >= 0x7FFFFFF0
    srli t2, t2, 31
    bnez t2, .Lret_out
    li t2, 1
    slli t2, t2, 32
    add t1, t1, t2
    sd t1, 0(t0)
.Lret_out:
    ret

# emo_release: a0 = a word whose claim drops. An identity kind reaching
# zero walks its holdings and joins the freelist; every other kind
# answers the no-op its tag carries. emo_release_in: the same walk with
# the freelist of the slot in a1 — for a word that lives in another
# process's arena (no caller today; the mailbox remove keeps the ring's
# claim with the send).
    .globl emo_release
emo_release:
    la t1, emo_cur_slot
    ld t1, 0(t1)
    j emo_release_walk

    .globl emo_release_in
emo_release_in:
    mv t1, a1               # the slot whose freelist serves the push
    # fall through
emo_release_walk:
    beqz a0, .Lrel_out
    andi t0, a0, 1
    bnez t0, .Lrel_out      # an immediate
    srli t2, a0, 32         # a RAM address, or a kernel raw word (the
    beqz t2, 1f             #   retain's own rule)
    li t3, 0xffffffc0
    bne t2, t3, .Lrel_out
    j 2f
1:  srli t2, a0, 31
    beqz t2, .Lrel_out
2:  addi sp, sp, -24
    sd ra, 0(sp)
    sd t1, 8(sp)            # the serving slot survives the walk's calls
    sd a0, 16(sp)           # the word, its kind decoded from it below
    srli t0, a0, 1
    andi t0, t0, 0xF        # the kind
    li t2, 0                # the Int64 cell: counted since T18.1's
    beq t0, t2, .Lrel_ident #   accounting — the message's rect fields
    li t2, 1                # the Float64 cell: the same
    beq t0, t2, .Lrel_ident
    li t2, 2                # String: counted (TOFIX T-14) — raw cargo,
    beq t0, t2, .Lrel_ident #   the freelist and no holdings walk
    li t2, 5                # Box
    beq t0, t2, .Lrel_ident
    li t2, 6                # Closure
    beq t0, t2, .Lrel_ident
    li t2, 7                # Instance
    beq t0, t2, .Lrel_ident
    li t2, 10               # Bytes: counted, its cargo raw bytes
    beq t0, t2, .Lrel_ident
    li t2, 12               # Ref: counted like the identity kinds —
    beq t0, t2, .Lrel_ident #   the registry's exact oracle (step 91)
    li t2, 13               # Map: counted like the identity kinds
    beq t0, t2, .Lrel_ident
    li t2, 11               # ArrayBuilder: counted, the cell owns its backing
    beq t0, t2, .Lrel_ident
    li t2, 9                # Pid: counted like the value kinds (T-55)
    beq t0, t2, .Lrel_ident
    li t2, 3                # Tuple: counted since the mailbox's
    beq t0, t2, .Lrel_ident #   accounting (T18.1) — at zero the elements'
                            #   claims come home and the block rejoins
                            #   the freelist. The raw-numbers array never
                            #   reaches here: no claim was ever taken on
                            #   it, and its -1 mark reads as a count that
                            #   cannot fall to zero
    li t2, 4                # Array: the same walk
    beq t0, t2, .Lrel_ident
    j .Lrel_done            # every other kind carries no claim: the enum
                            #   family, and the Atomic crosses
                            #   processes — a release answers their no-op
.Lrel_ident:
    andi t2, a0, -32
    sd t2, 16(sp)           # the block rides the frame to the push
    ld t3, 0(t2)
    srli t4, t3, 32         # static/immortal marker (0x7FFFFFF0): .rodata
    li t5, 0x7FFFFFF0       #   and const-region cells never drop
    beq t4, t5, .Lrel_done
    addi t5, t3, 1          # raw-numbers array (-1): never counted
    beqz t5, .Lrel_done
    li t4, 1
    slli t4, t4, 32
    sub t3, t3, t4          # the refcount falls
    sd t3, 0(t2)
    srai t4, t3, 32
    li t5, -1
    beq t4, t5, .Lrel_under # DIAG T18.1: the height fell to -1 — a double
                            #   release, named here
    bnez t4, .Lrel_done     # still held
    li t4, 0                # the Int64 cell: raw payload, straight to
    beq t0, t4, .Lrel_free  #   the freelist
    li t4, 1                # the Float64 cell: the same
    beq t0, t4, .Lrel_free
    li t4, 2                # the String: raw cargo, the same
    beq t0, t4, .Lrel_free
    li t4, 10               # the Bytes: raw cargo, straight to the freelist
    beq t0, t4, .Lrel_free
    li t4, 9                # the Pid cell: raw cargo, the same
    beq t0, t4, .Lrel_free
    li t4, 12               # the Ref's cell: unlink, no holdings walk —
    beq t0, t4, .Lrel_ref   #   the payload is a raw heap word, never a
                            #   tagged value the release may walk
    li t4, 13               # Map: the entries' claims, then the two
    beq t0, t4, .Lrel_map  #   backing blocks home to the freelist
    li t4, 11               # ArrayBuilder: the elements' claims, the
    beq t0, t4, .Lrel_builder # backing, then the cell home
    li t4, 5                # Box: the payload's one word
    beq t0, t4, .Lrel_box
    ld t4, 0(t2)            # the count: code or struct id — or the
                            #   tuple's and array's own header (T18.1),
                            #   payload words one past the elements — the
                            #   same shape the walk serves
    slli t5, t4, 32
    srli t5, t5, 32         # zero-extended
    addi t5, t5, -1         # the captures or fields
    addi t6, t2, 16
    j .Lrel_seq_loop
.Lrel_box:
    ld a0, 8(t2)
    ld a1, 8(sp)            # the serving slot threads through every
    call emo_release_in     #   nested release (T18.1): a cross-arena
    j .Lrel_free            #   walk frees into the block's own arena
.Lrel_seq_loop:
    # the field walk's state rides s-regs saved on a sub-frame of the
    # release's own: a field that is itself a Closure or Instance runs
    # this walk recursively, and its t5/t6 would otherwise be the
    # cursor and count the caller resumes on — the nested walk's own
    # count then steers the outer loop off the block (found in the
    # desktop corpus: nested instances walked the arena's end).
    addi sp, sp, -40
    sd s2, 0(sp)
    sd s3, 8(sp)
    sd s4, 16(sp)
    mv s2, t6               # the cursor
    mv s3, t5               # the fields left
.Lrel_seq:
    beqz s3, .Lrel_seq_out
    ld a0, 0(s2)
    ld a1, 48(sp)           # the serving slot threads through every
    call emo_release_in     #   nested release (T18.1) — the walk's own
                            #   save, read past this loop's 40-byte
                            #   sub-frame (the s-regs' save sits at 8(sp))
    addi s2, s2, 8
    addi s3, s3, -1
    j .Lrel_seq
.Lrel_seq_out:
    ld s2, 0(sp)
    ld s3, 8(sp)
    ld s4, 16(sp)
    addi sp, sp, 40
    j .Lrel_free
.Lrel_builder:
    # a builder cell at zero: a tagged builder releases every live
    # element's claim (a raw-numbers builder holds bare payloads); the
    # backing block's allocator count header is restored and the block
    # joins the serving freelist, then the cell itself frees at the
    # walk's common tail.
    addi sp, sp, -40
    sd s1, 0(sp)
    sd s2, 8(sp)
    sd s3, 16(sp)
    sd s4, 24(sp)
    sd zero, 32(sp)         # the live element index
    ld s2, 56(sp)           # the builder block (the walk frame's word)
    ld s1, 48(sp)           # the serving slot
    ld s3, 16(s2)
    andi s3, s3, -32        # the backing block
    ld s4, 24(s2)           # the mark: 1 = raw numbers, no element claims
    bnez s4, .Lrel_bld_back
    ld s4, 8(s2)            # the live size
.Lrel_bld_walk:
    ld t4, 32(sp)
    bgeu t4, s4, .Lrel_bld_back
    slli t5, t4, 3
    add t5, s3, t5
    ld a0, 16(t5)
    mv a1, s1
    call emo_release_in     # the element's claim
    ld t4, 32(sp)
    addi t4, t4, 1
    sd t4, 32(sp)
    j .Lrel_bld_walk
.Lrel_bld_back:
    ld t4, 8(s3)            # capacity: the allocator's payload count is
    addi t4, t4, 1          # the capacity word plus its elements
    sd t4, 0(s3)            # restore the count header (height zero)
    emo_irq_save t5
    ld t2, 584(s1)
    ld t3, -8(t2)
    sd t3, 8(s3)
    sd s3, -8(t2)
    emo_irq_restore t5
    ld s1, 0(sp)
    ld s2, 8(sp)
    ld s3, 16(sp)
    ld s4, 24(sp)
    addi sp, sp, 40
    j .Lrel_free
.Lrel_map:
    # the entries' own words release first, then the entries block and
    # the buckets block go home to the freelist — the cell itself rides
    # the frame to the push the walk ends with. The walk's own state
    # rides s-regs saved on a sub-frame of the release's own: the
    # release takes every temp it finds.
    addi sp, sp, -40
    sd s2, 0(sp)
    sd s3, 8(sp)
    sd s4, 16(sp)
    sd zero, 24(sp)         # the walk's index
    sd s1, 32(sp)           # preserve caller's s1
    ld s2, 56(sp)           # the map block (the release frame's word)
    ld s1, 48(sp)           # the serving slot (the release frame's own)
    ld s3, 32(s2)           # the entries block (payload word 3)
    beqz s3, .Lrmp_buckets
    ld s4, 16(s2)           # the count
.Lrmp_walk:
    ld t4, 24(sp)
    bge t4, s4, .Lrmp_eblock
    slli t5, t4, 3
    slli t6, t4, 4
    add t5, t5, t6          # the entry's 24-byte stride
    add t5, s3, t5
    ld a0, 0(t5)
    mv a1, s1               # the serving slot threads through every
    call emo_release_in     #   nested release (T18.1) — the key's claim
    ld t4, 24(sp)
    slli t5, t4, 3
    slli t6, t4, 4
    add t5, t5, t6
    add t5, s3, t5
    ld a0, 8(t5)
    mv a1, s1
    call emo_release_in     # the value's claim
    ld t4, 24(sp)
    ld t4, 24(sp)
    addi t4, t4, 1
    sd t4, 24(sp)
    j .Lrmp_walk
.Lrmp_eblock:
    emo_irq_save t5         # masked: freelist push and header restore
    ld t4, 24(s2)           # cap: entries block holds cap * 3 payload words
    slli t6, t4, 1
    add t6, t6, t4
    sd t6, 0(s3)            # restore allocator count header
    ld t2, 584(s1)
    ld t3, -8(t2)
    sd t3, 8(s3)            # the link rides the entries block's payload
    sd s3, -8(t2)
    emo_irq_restore t5
.Lrmp_buckets:
    ld t0, 48(s2)           # the buckets block (payload word 5)
    beqz t0, .Lrmp_done
    emo_irq_save t5
    ld t4, 24(s2)           # cap: buckets block holds cap payload words
    sd t4, 0(t0)            # restore allocator count header
    ld t2, 584(s1)
    ld t3, -8(t2)
    sd t3, 8(t0)
    sd t0, -8(t2)
    emo_irq_restore t5
.Lrmp_done:
    ld s2, 0(sp)
    ld s3, 8(sp)
    ld s4, 16(sp)
    ld s1, 32(sp)
    addi sp, sp, 40
    j .Lrel_free
.Lrel_ref:
    # the cell's last claim: take its word out of the root registry —
    # the swap-remove the c runtime's root unlink answers too — then
    # the freelist, like any identity block
    ld t2, 16(sp)           # the block
    ori a0, t2, 24          # the Ref word the registry stored (kind 12)
    la t4, emo_gc_roots_n
    ld t5, 0(t4)
    la t6, emo_gc_roots
    li a2, 0
.Lgcu_scan:
    bge a2, t5, .Lgcu_free
    slli a3, a2, 3
    add a3, t6, a3
    ld a4, 0(a3)
    bne a4, a0, .Lgcu_next
    addi t5, t5, -1
    sd t5, 0(t4)            # the count drops first
    slli a3, t5, 3
    add a3, t6, a3
    ld a4, 0(a3)            # the last root takes the emptied slot
    slli a3, a2, 3
    add a3, t6, a3
    sd a4, 0(a3)
    j .Lgcu_free
.Lgcu_next:
    addi a2, a2, 1
    j .Lgcu_scan
.Lgcu_free:
    j .Lrel_free
.Lrel_free:
    ld t0, 16(sp)           # the block
    ld t1, 8(sp)            # the serving slot
    addi sp, sp, -32
    sd s0, 0(sp)
    sd s1, 8(sp)
    emo_irq_save s1
    sd s1, 16(sp)           # the IE bit on entry to the push (the frame
                            #   is 32 bytes: the walk's ra slot sits at
                            #   16 past the old sp)
    ld t2, 584(t1)          # the serving arena's end
    ld t3, -8(t2)           # the freelist head (read under mask)
    beq t0, t3, .Lrel_dbl   # the block is the head already: pushed twice
    slli t5, t0, 32
    srli t5, t5, 32         # the block, in the physical domain
    slli t6, t2, 32
    srli t6, t6, 32         # the end, the same domain — the arena lives
    bgeu t5, t6, .Lrel_poison #  under two spellings (the seat's high
                            #   bounds, a block handed over physical)
                            #   and the bound is the memory's, not the
                            #   spelling's (TOFIX T-14's smoke chase)
    emo_rel_floor_check t0, t1, 3f
.Lrel_poison:
    mv a0, t0
    call emo_diag_dec
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
3:  sd t3, 8(t0)            # the link rides the freed payload's first word
    sd t0, -8(t2)           # the head swings last: the block publishes
                            #   fully linked
    ld s1, 16(sp)
    emo_irq_restore s1
    ld s0, 0(sp)
    ld s1, 8(sp)
    addi sp, sp, 32
    j .Lrel_done
.Lrel_dbl:
    # the walk frame sits 32 bytes up (the sub-frame the push pushed):
    # its ra is the second release's caller — the one value this dump
    # exists for. The block's address rides t0, and the console's hook
    # spends the t registers, so it goes under this frame before the
    # first byte rides out
    addi sp, sp, -16
    sd t0, 0(sp)             # the block's address
    ld a0, 48(sp)            # the walk frame's ra (32 below the old sp)
    call emo_diag_dec
    li a0, 32
    call emo_console_emit
    ld a0, 0(sp)
    call emo_diag_dec        # the block's address
    li a0, 32
    call emo_console_emit
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld a0, 8(t0)
    call emo_diag_dec        # the freeing pid
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lrel_under:
    ld a0, 16(sp)
    call emo_diag_dec       # the underflowed block
    li a0, 32
    call emo_console_emit
    ld a0, 0(sp)
    call emo_diag_dec       # the walk frame's ra: the releaser
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lrel_done:
    ld ra, 0(sp)
    addi sp, sp, 24
.Lrel_out:
    ret

# emo_free_raw: a0 = a block emo_alloc answered that never became a
# tagged value — a renderer's slots. One claim rises and falls on the
# word a String's tag makes of it: raw cargo, so the fall is the freelist
# push and no holdings walk (TOFIX T-14).
    .globl emo_free_raw
emo_free_raw:
    addi sp, sp, -16
    sd ra, 0(sp)
    ori a0, a0, 4
    call emo_retain
    call emo_release
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- Failure ----

# emo_console_emit: a0 = the byte. Through the console hook when one is
# parked — a tail call, the hook answers the runtime's own caller — else
# the legacy console ecall (a7 = 1, which the ecall leaves alone).
emo_console_emit:
    la t0, emo_console_hook
    ld t0, 0(t0)
    beqz t0, 1f
    jr t0
1:
    li a7, 1
    ecall
    ret

# emo_print_bytes: a0 = start, a1 = end; every byte through the console
# hook or the legacy ecall. The walk rides the saved registers — the
# hook is a call like any other.
    .globl emo_print_bytes
emo_print_bytes:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a0
    mv s1, a1
.Lpb:
    bgeu s0, s1, .Lpb_done
    lbu a0, 0(s0)
    call emo_console_emit
    addi s0, s0, 1
    j .Lpb

.Lpb_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

# emo_fail: a0 = message start, a1 = end; announce, then the profile's
# tail (`fail_asm` below). The announce rides emo_print_bytes — the
# console hook where one is parked, the legacy ecall where not — and
# the bodies live per profile, because the tail's crossing is the
# profile's: the kernel's is the virt machine's exit door (a failing
# status for the runner, the SBI's poweroff behind it), a user pass's is
# the gate's.
    .globl emo_fail_start
emo_fail_start:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    la a0, msg_prefix
    la a1, msg_prefix_end
    call emo_print_bytes
    ld a0, 8(sp)
    ld a1, 16(sp)
    call emo_print_bytes
    li a0, 10
    call emo_console_emit
    ld ra, 0(sp)
    addi sp, sp, 32
    ret

# the newline emo_fail's announce ends with, one byte for the write
# verb's buffer (the user profile's tail)
    .section .rodata
emo_fail_nl:
    .byte 10
    .section .text

# ---- Boxing ----

# emo_box_i64: a0 = the integer, a0 = the tagged Int64 cell (tag 0, so
# the tagged word is the pointer itself). The cell is born with one
# claim (TOFIX T-14): the birth site's frame pool holds it to the
# statement's boundary, and a slot or container that keeps the word
# takes its own — a cell born unclaimed was a block no count gave back,
# and the desktop's churn spent its arenas on the temporaries.
    .globl emo_box_i64
emo_box_i64:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    li a0, 1
    call emo_alloc
    ld t0, 8(sp)
    sd t0, 8(a0)
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)            # refcount 1: the birth's claim
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_box_f64: fa0 = the double; a0 = the tagged cell, born claimed.
    .globl emo_box_f64
emo_box_f64:
    addi sp, sp, -16
    sd ra, 0(sp)
    fsd fa0, 8(sp)
    li a0, 1
    call emo_alloc
    fld fa0, 8(sp)
    fsd fa0, 8(a0)
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)            # refcount 1: the birth's claim
    ori a0, a0, 2
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_box_new: a0 = any value, a0 = a fresh Box holding it. The Box is
# an identity: refcount 1 in its header (T8.7's pool), the caller's
# claim. The Box takes its own claim on the payload here — every
# container holds the words it stores.
    .globl emo_box_new
emo_box_new:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    li a0, 1                # the payload: the value's one word
    li a1, 0                # no pool here: the call site pools the birth
    li a2, 10               # the tag
    li a3, 0
    call emo_ident_new
    ld t0, 8(sp)
    andi t1, a0, -32
    sd t0, 8(t1)            # the payload lands in the cell
    mv a5, a0               # the Box rides a5 across the payload's claim
    ld a0, 8(sp)
    call emo_retain         # the Box's claim on its payload
    mv a0, a5               # the answer is the Box, the caller's claim
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- Atomics ----
#
# The Atomic cell: Box's synchronized sibling (docs/atomics.md) —
# [header][word], tag 16, the word a tagged dynamic value (a boxed
# Int64 or a Bool immediate), the shape the c runtime keeps. Sequential
# consistency by the ISA's recommended mapping: a load is
# fence rw,rw; ld; fence r,rw — a store or an exchange is
# amoswap.d.aqrl — and compare_exchange and the fetch_* family are
# LR/SC loops over the word. The payload is a boxed pointer, so the
# arithmetic decodes, computes under the Int64 wrap rule, boxes, and
# swaps the word in against the exact word it read; a cell that moved
# meanwhile is read again. The AMO arithmetic (amoadd and its family)
# lands when Stage B gives the cell a raw word. Every helper takes the
# psABI (a0 = cell, a1 = v, a2 = fresh) so the dynamic dispatch jumps
# to it directly.

# emo_atomic_drop_payload: a0 = the payload word an Atomic replaced;
# the cell's claim on it drops when the block lies in the current
# process's own arena. A block in another process's arena is left
# alone — this process cannot write that arena's header or freelist —
# and an immediate or static cell answers its no-op in emo_release.
emo_atomic_drop_payload:
    addi sp, sp, -16
    sd ra, 0(sp)
    beqz a0, .Ladp_out
    andi t0, a0, 1
    bnez t0, .Ladp_out
    andi t0, a0, -32
    la t1, emo_cur_slot
    ld t1, 0(t1)
    ld t2, 584(t1)          # the current arena's end
    ld t3, 880(t1)          # its base, zero on the root
    bnez t3, 1f
    la t3, emo_heap_start
1:  slli t0, t0, 32
    srli t0, t0, 32         # both sides in the physical domain
    slli t2, t2, 32
    srli t2, t2, 32
    slli t3, t3, 32
    srli t3, t3, 32
    bltu t0, t3, .Ladp_out
    bgeu t0, t2, .Ladp_out
    call emo_release
.Ladp_out:
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_atomic_new: a0 = any value; a0 = a fresh Atomic holding it. The
# initial word is published with the sequential-consistency store. The
# Atomic is an identity by shape, but its cell crosses processes (the
# copy-out keeps it shared), so it carries no refcount — the payload's
# claim is the Atomic's own, taken here.
    .globl emo_atomic_new
emo_atomic_new:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)
    li a0, 1                # the payload: the value's one word
    li a2, 16               # the tag
    call emo_alloc
    ld t0, 8(sp)
    andi t1, a0, -32
    fence rw, w
    sd t0, 8(t1)
    fence rw, rw
    # the Atomic holds its payload: the claim is the cell's, taken on
    # every publish (no count on the cell itself — it crosses
    # processes). The cell rides a5 across the claim; the answer is
    # the tagged cell.
    mv a5, a0
    ori a5, a5, 16
    ld a0, 8(sp)
    call emo_retain
    mv a0, a5
    ld ra, 0(sp)
    addi sp, sp, 32
    ret

# emo_atomic_load: a0 = cell; a0 = the value the cell holds, the
# caller's own claim taken here (the read hands the caller its claim,
# like every read).
    .globl emo_atomic_load
emo_atomic_load:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    fence rw, rw
    ld a0, 8(t0)
    fence r, rw
    call emo_retain
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_atomic_store: a0 = cell, a1 = v; a0 = the cell, the store's answer
# and the caller's claim on it (every method answers a claimed word —
# the site pools it). The claim on the new payload is the Atomic's,
# taken here; the cell's claim on the replaced payload drops through
# emo_atomic_drop_payload when that block is in this process's arena.
    .globl emo_atomic_store
emo_atomic_store:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)            # the cell, across the calls
    mv a0, a1
    call emo_retain         # the new payload's claim: the Atomic's
    mv a1, a0
    ld a0, 8(sp)
    andi t0, a0, -32
    addi t0, t0, 8
    amoswap.d.aqrl a2, a1, (t0)
    mv a0, a2
    call emo_atomic_drop_payload
    ld a0, 8(sp)
    call emo_retain         # the answer's claim: the caller's
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_atomic_exchange: a0 = cell, a1 = v; a0 = the previous value, the
# caller's claim taken here. The new payload's claim is the Atomic's;
# the previous keeps one claim (the caller's) and loses the cell's
# through emo_atomic_drop_payload when it lives in this arena.
    .globl emo_atomic_exchange
emo_atomic_exchange:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)            # the cell, across the calls
    mv a0, a1
    call emo_retain
    mv a1, a0
    ld a0, 8(sp)
    andi t0, a0, -32
    addi t0, t0, 8
    amoswap.d.aqrl a2, a1, (t0)
    sd a2, 16(sp)           # the previous value, across the calls
    mv a0, a2
    call emo_retain         # the previous rides home with a claim
    ld a0, 16(sp)
    call emo_atomic_drop_payload
    ld a0, 16(sp)
    ld ra, 0(sp)
    addi sp, sp, 32
    ret

# emo_atomic_compare_exchange: a0 = cell, a1 = expected, a2 = fresh;
# a0 = the tuple (swapped, the value the cell held before). The
# comparison is content equality on the word read (emo_eq_deep: two
# boxed Int64 holding the same bits are equal), then the swap is an
# LR/SC against that exact word — the reservation covers only the
# instructions between lr and sc, so the deep compare runs outside it
# and a word that moved meanwhile sends the read around again. A
# mismatch answers (false, actual); nothing raises.
    .globl emo_atomic_compare_exchange
emo_atomic_compare_exchange:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    andi s0, a0, -32
    addi s0, s0, 8
    mv s1, a1
    mv s2, a2
.Lcas_read:
    fence rw, rw
    ld s3, 0(s0)
    fence r, rw
    mv a0, s3
    mv a1, s1
    call emo_eq_deep
    andi t0, a0, 16
    beqz t0, .Lcas_miss
.Lcas_try:
    lr.d.aqrl t1, (s0)
    bne t1, s3, .Lcas_read
    sc.d.rl t2, s2, (s0)
    bnez t2, .Lcas_try
    mv a0, s2
    call emo_retain         # the Atomic's claim on the payload it holds
    li t0, 1
    j .Lcas_pack
.Lcas_miss:
    li t0, 0
.Lcas_pack:
    sd t0, 40(sp)           # the swapped flag first: the claim below
    mv a0, s3               #   spends the t-registers
    call emo_retain         # the actual rides home in the tuple with a
    mv s3, a0               #   claim of the tuple's own (T8.7's pool)
    ld t0, 40(sp)
    beqz t0, .Lcas_no_drop
    mv a0, s3
    call emo_atomic_drop_payload # the cell's old claim, own arena only
.Lcas_no_drop:
    li a0, 3
    call emo_alloc
    li t0, 1
    slli t0, t0, 32
    ld t1, 0(a0)
    or t1, t1, t0
    sd t1, 0(a0)            # the birth's own claim (T18.1)
    li t0, 2
    sd t0, 8(a0)
    ld t0, 40(sp)
    slli t0, t0, 4
    addi t0, t0, 1
    sd t0, 16(a0)
    sd s3, 24(a0)
    ori a0, a0, 6
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

# The fetch_* family: a0 = cell, a1 = v; a0 = the value the cell held
# before. t6 selects the operation (0 add, 1 sub, 2 and, 3 or, 4 xor)
# on the way into the shared body. An Int64 word decodes both cells,
# computes in the wrap rule, and boxes the result; a Bool word takes
# the logical family on the immediates and allocates nothing. Any other
# word, or an operand of the wrong shape, is a loud failure — the
# checker refuses these statically; a dynamic receiver reaches here.
    .globl emo_atomic_fetch_add
emo_atomic_fetch_add:
    li t6, 0
    j emo_atomic_rmw
    .globl emo_atomic_fetch_sub
emo_atomic_fetch_sub:
    li t6, 1
    j emo_atomic_rmw
    .globl emo_atomic_fetch_and
emo_atomic_fetch_and:
    li t6, 2
    j emo_atomic_rmw
    .globl emo_atomic_fetch_or
emo_atomic_fetch_or:
    li t6, 3
    j emo_atomic_rmw
    .globl emo_atomic_fetch_xor
emo_atomic_fetch_xor:
    li t6, 4
    j emo_atomic_rmw

emo_atomic_rmw:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    andi s0, a0, -32
    addi s0, s0, 8
    mv s1, a1
    mv s4, t6
.Lrmw_read:
    fence rw, rw
    ld s2, 0(s0)
    fence r, rw
    andi t0, s2, 1
    bnez t0, .Lrmw_bool
    andi t0, s2, 31
    bnez t0, .Lrmw_kind
    andi t0, s1, 31
    bnez t0, .Lrmw_kind
    ld t0, 8(s2)
    ld t1, 8(s1)
    beqz s4, .Lrmw_add
    li t2, 1
    beq s4, t2, .Lrmw_sub
    li t2, 2
    beq s4, t2, .Lrmw_and
    li t2, 3
    beq s4, t2, .Lrmw_or
    xor a0, t0, t1
    j .Lrmw_box
.Lrmw_add:
    add a0, t0, t1
    j .Lrmw_box
.Lrmw_sub:
    sub a0, t0, t1
    j .Lrmw_box
.Lrmw_and:
    and a0, t0, t1
    j .Lrmw_box
.Lrmw_or:
    or a0, t0, t1
.Lrmw_box:
    call emo_box_i64
    mv s3, a0
    j .Lrmw_try
.Lrmw_bool:
    andi t0, s2, 15
    li t1, 1
    bne t0, t1, .Lrmw_kind
    andi t0, s1, 15
    bne t0, t1, .Lrmw_kind
    srli t0, s2, 4
    andi t0, t0, 1
    srli t1, s1, 4
    andi t1, t1, 1
    li t2, 2
    beq s4, t2, .Lrmw_band
    li t2, 3
    beq s4, t2, .Lrmw_bor
    li t2, 4
    beq s4, t2, .Lrmw_bxor
    j .Lrmw_kind
.Lrmw_band:
    and t0, t0, t1
    j .Lrmw_bpack
.Lrmw_bor:
    or t0, t0, t1
    j .Lrmw_bpack
.Lrmw_bxor:
    xor t0, t0, t1
.Lrmw_bpack:
    slli t0, t0, 4
    addi s3, t0, 1
.Lrmw_try:
    lr.d.aqrl t1, (s0)
    bne t1, s2, .Lrmw_moved
    sc.d.rl t2, s3, (s0)
    bnez t2, .Lrmw_try
    mv a0, s2
    call emo_retain         # the previous rides home with a claim (the
                            #   new payload's claim was its birth's: the
                            #   cell holds the box the way a slot does)
    mv a0, s2
    call emo_atomic_drop_payload # the cell's old claim, own arena only
    mv a0, s2
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 64
    ret
.Lrmw_moved:
    # the cell moved under the read: the word boxed for it never landed,
    # so its birth claim ends here and the read around boxes afresh (a
    # Bool word is an immediate — the release answers it the no-op)
    mv a0, s3
    call emo_release
    j .Lrmw_read
.Lrmw_kind:
    la a0, msg_atomic_kind
    la a1, msg_atomic_kind_end
    call emo_fail

# emo_instance_new: a0 = struct id, a1 = field count; a0 = the tagged
# instance with zeroed fields. The instance is an identity: refcount 1
# in its header (T8.7's pool), the caller's claim.
    .globl emo_instance_new
emo_instance_new:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    addi a0, a1, 1          # the payload: the struct id + the fields
    li a1, 0                # no pool here: the ctor's prologue pools the birth
    li a2, 14               # the tag
    li a3, 0
    call emo_ident_new
    ld t0, 8(sp)
    andi t1, a0, -32
    sd t0, 8(t1)
    ld t1, 16(sp)
    beqz t1, .Lin_done
    andi t3, a0, -32
    addi t2, t3, 16
.Lin_zero:
    sd zero, 0(t2)
    addi t2, t2, 8
    addi t1, t1, -1
    bnez t1, .Lin_zero
.Lin_done:
    ld ra, 0(sp)
    addi sp, sp, 32
    ret

# ---- Raw memory ----
#
# The volatile lanes (docs/raw-memory.md): peek8/poke8 over Byte,
# peek64/poke64 over Int64. Each is one load or store where the program
# put it — never elided, never reordered against its siblings. The
# address is exactly what the program named; a bad one traps.

# emo_peek8: a0 = the address (an Int64 cell); a0 = the byte, a Byte
# immediate, read unsigned.
    .globl emo_peek8
emo_peek8:
    andi a0, a0, -32
    ld t0, 8(a0)
    lbu t0, 0(t0)
    slli a0, t0, 4
    ori a0, a0, 7
    ret

# emo_poke8: a0 = the address, a1 = the Byte immediate.
    .globl emo_poke8
emo_poke8:
    andi a0, a0, -32
    ld t0, 8(a0)
    srli t1, a1, 4
    sb t1, 0(t0)
    ret

# emo_peek64: a0 = the address; a0 = the word, a boxed Int64.
    .globl emo_peek64
emo_peek64:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi a0, a0, -32
    ld t0, 8(a0)
    ld a0, 0(t0)
    call emo_box_i64
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_poke64: a0 = the address, a1 = a boxed Int64.
    .globl emo_poke64
emo_poke64:
    andi a0, a0, -32
    ld t0, 8(a0)
    andi a1, a1, -32
    ld t1, 8(a1)
    sd t1, 0(t0)
    ret

# emo_peek32 (T7.1): a0 = the address; a0 = the word, zero-extended,
# boxed — the 32-bit device line's tagged-world entry (lwu, not lw:
# the word is unsigned, and the wall clock's low half was the first
# to catch the sign extension, emo-desktop M26).
    .globl emo_peek32
emo_peek32:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi a0, a0, -32
    ld t0, 8(a0)
    lwu a0, 0(t0)
    call emo_box_i64
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_poke32 (T7.1): a0 = the address, a1 = a boxed Int64. The value
# must fit the width — the loud end otherwise, never a silent
# truncation.
    .globl emo_poke32
emo_poke32:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi a0, a0, -32
    ld t0, 8(a0)
    andi a1, a1, -32
    ld t1, 8(a1)
    li a2, 0x100000000
    bltu t1, a2, 1f
    la a0, msg_poke32_range
    la a1, msg_poke32_range_end
    call emo_fail
1:
    sw t1, 0(t0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_sys_ecall (T4.2): a0 = the verb, a1..a6 = the six words, all
# tagged Int64 cells; a0 = the answer, boxed. The tagged world's way
# through the machine's syscall instruction — decode, shift into the
# ABI's places, ecall, box.
    .globl emo_sys_ecall
emo_sys_ecall:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    ld a0, 8(t0)
    andi t0, a1, -32
    ld a1, 8(t0)
    andi t0, a2, -32
    ld a2, 8(t0)
    andi t0, a3, -32
    ld a3, 8(t0)
    andi t0, a4, -32
    ld a4, 8(t0)
    andi t0, a5, -32
    ld a5, 8(t0)
    andi t0, a6, -32
    ld a6, 8(t0)
    mv a7, a0
    mv a0, a1
    mv a1, a2
    mv a2, a3
    mv a3, a4
    mv a4, a5
    mv a5, a6
    ecall
    call emo_box_i64
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_fork_call (emo-desktop M38's A38.2): the machine's fork with the
# Emo call's own context. The caller's callee-saved set (ra, s0..s11,
# tp) spills at the stack top; verb 52 takes (sp, resume) and the
# parent answers the child's pid. The child starts at the resume label
# in the copied world with a0 = 0: it reloads sp from the handoff
# page's fork recipe (0x87fff090, space.emo's fork_sp_off), restores
# the same set and returns through the one epilogue.
    .globl emo_fork_call
emo_fork_call:
    addi sp, sp, -112
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    sd s6, 56(sp)
    sd s7, 64(sp)
    sd s8, 72(sp)
    sd s9, 80(sp)
    sd s10, 88(sp)
    sd s11, 96(sp)
    sd tp, 104(sp)
    mv a0, sp
    la a1, .Lemo_fork_resume
    li a7, 52
    li a2, 0
    li a3, 0
    li a4, 0
    li a5, 0
    ecall
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    ld s8, 72(sp)
    ld s9, 80(sp)
    ld s10, 88(sp)
    ld s11, 96(sp)
    ld tp, 104(sp)
    addi sp, sp, 112
    ret
.Lemo_fork_resume:
    li t0, 0x87fff090
    ld sp, 0(t0)
    li a0, 0
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    ld s8, 72(sp)
    ld s9, 80(sp)
    ld s10, 88(sp)
    ld s11, 96(sp)
    ld tp, 104(sp)
    addi sp, sp, 112
    ret

# ---- Strings ----
#
# Block layout: [header][length][bytes padded to 8]. Field access runs
# on the untagged pointer.
#
# The String counts (TOFIX T-14): a block the runtime builds is born
# with one claim — the height of its header, the Bytes's own shape —
# and a release at zero gives the block to the freelist with no
# holdings walk (the cargo is bytes). A String literal is no block at
# all: the image's own static cell, the height carrying the marker that
# makes every claim on it a no-op — the runtime's fixed pieces (the
# brackets, the comma, the booleans) are static cells the same way.

# emo_box_i64_const / emo_box_f64_const / emo_alloc_string_const /
# emo_string_concat_const: the const region's twins of the boxing and
# string helpers — a const initializer's every birth lands where its
# memo's readers can reach it for the machine's life (emo-desktop
# A9.1's find), never in the arena of the process that happened to
# touch the memo first.
    .globl emo_box_i64_const
emo_box_i64_const:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    li a0, 1
    call emo_alloc_const
    ld t0, 8(sp)
    sd t0, 8(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_box_f64_const
emo_box_f64_const:
    addi sp, sp, -16
    sd ra, 0(sp)
    fsd fa0, 8(sp)
    li a0, 1
    call emo_alloc_const
    fld fa0, 8(sp)
    fsd fa0, 8(a0)
    ori a0, a0, 2
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_alloc_string_const
emo_alloc_string_const:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    addi t0, a0, 7
    srli t0, t0, 3
    addi t0, t0, 1
    mv a0, t0
    call emo_alloc_const
    ld t1, 8(sp)
    sd t1, 8(a0)
    ori a0, a0, 4
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_string_concat_const: a0 = a1 = Strings; a0 = a fresh String in the
# const region — the concat helper's own twin (that one calls
# emo_alloc_string, the arena's).
    .globl emo_string_concat_const
emo_string_concat_const:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    ld t0, 8(s0)
    ld t1, 8(s1)
    add s2, t0, t1
    mv a0, s2
    call emo_alloc_string_const
    andi t0, a0, -32
    addi t2, t0, 16
    ld t3, 8(s0)
    addi t4, s0, 16
    beqz t3, .Lscc_second
.Lscc_first:
    lbu t5, 0(t4)
    sb t5, 0(t2)
    addi t4, t4, 1
    addi t2, t2, 1
    addi t3, t3, -1
    bnez t3, .Lscc_first
.Lscc_second:
    ld t3, 8(s1)
    addi t4, s1, 16
    beqz t3, .Lscc_done
.Lscc_copy:
    lbu t5, 0(t4)
    sb t5, 0(t2)
    addi t4, t4, 1
    addi t2, t2, 1
    addi t3, t3, -1
    bnez t3, .Lscc_copy
.Lscc_done:
    ori a0, a0, 4
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret

# emo_alloc_string: a0 = length; a0 = an uninitialized String, tagged,
# born with one claim (the one door every runtime-built String leaves
# through — TOFIX T-14).
    .globl emo_alloc_string
emo_alloc_string:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    addi t0, a0, 7
    srli t0, t0, 3
    addi t0, t0, 1
    mv a0, t0
    call emo_alloc
    ld t1, 8(sp)
    sd t1, 8(a0)
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)            # refcount 1: the birth's claim
    ori a0, a0, 4
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_str_from_bytes: a0 = byte pointer, a1 = length; a0 = a claimed
# String copy of those bytes.
    .globl emo_str_from_bytes
emo_str_from_bytes:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a0
    mv s1, a1
    mv a0, s1
    call emo_alloc_string
    andi t0, a0, -32
    addi t0, t0, 16
    mv t1, s0
.Lsfb_copy:
    beqz s1, .Lsfb_done
    lbu t2, 0(t1)
    sb t2, 0(t0)
    addi t1, t1, 1
    addi t0, t0, 1
    addi s1, s1, -1
    j .Lsfb_copy
.Lsfb_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

# emo_char_to_string: a0 = a code point; a0 = a one-code-point String.
# The UTF-8 encoding, 1 to 4 bytes, at the block's byte area.
    .globl emo_char_to_string
emo_char_to_string:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a0
    li t0, 0x80
    blt s0, t0, .Lcts_one
    li t0, 0x800
    blt s0, t0, .Lcts_two
    li t0, 0x10000
    blt s0, t0, .Lcts_three
    li a0, 4
    call emo_alloc_string
    mv s1, a0
    andi t0, a0, -32
    addi t0, t0, 16
    srli t1, s0, 18
    ori t1, t1, 0xF0
    sb t1, 0(t0)
    srli t1, s0, 12
    andi t1, t1, 0x3F
    ori t1, t1, 0x80
    sb t1, 1(t0)
    srli t1, s0, 6
    andi t1, t1, 0x3F
    ori t1, t1, 0x80
    sb t1, 2(t0)
    andi t1, s0, 0x3F
    ori t1, t1, 0x80
    sb t1, 3(t0)
    mv a0, s1
    j .Lcts_done
.Lcts_three:
    li a0, 3
    call emo_alloc_string
    mv s1, a0
    andi t0, a0, -32
    addi t0, t0, 16
    srli t1, s0, 12
    ori t1, t1, 0xE0
    sb t1, 0(t0)
    srli t1, s0, 6
    andi t1, t1, 0x3F
    ori t1, t1, 0x80
    sb t1, 1(t0)
    andi t1, s0, 0x3F
    ori t1, t1, 0x80
    sb t1, 2(t0)
    mv a0, s1
    j .Lcts_done
.Lcts_two:
    li a0, 2
    call emo_alloc_string
    mv s1, a0
    andi t0, a0, -32
    addi t0, t0, 16
    srli t1, s0, 6
    ori t1, t1, 0xC0
    sb t1, 0(t0)
    andi t1, s0, 0x3F
    ori t1, t1, 0x80
    sb t1, 1(t0)
    mv a0, s1
    j .Lcts_done
.Lcts_one:
    li a0, 1
    call emo_alloc_string
    andi t0, a0, -32
    sb s0, 16(t0)
.Lcts_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

# emo_blit: a0 = raw destination cursor, a1 = String; a0 = past the copy.
    .globl emo_blit
emo_blit:
    andi a1, a1, -32
    ld t0, 8(a1)
    beqz t0, .Lbl_done
    addi t1, a1, 16
.Lbl_copy:
    lbu t2, 0(t1)
    sb t2, 0(a0)
    addi t1, t1, 1
    addi a0, a0, 1
    addi t0, t0, -1
    bnez t0, .Lbl_copy
.Lbl_done:
    ret

# emo_string_concat: a0 = a1 = Strings; a0 = a fresh String.
    .globl emo_string_concat
emo_string_concat:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    ld t0, 8(s0)
    ld t1, 8(s1)
    add s2, t0, t1
    mv a0, s2
    call emo_alloc_string
    andi t0, a0, -32
    addi t2, t0, 16
    ld t3, 8(s0)
    addi t4, s0, 16
    beqz t3, .Lsc_second
.Lsc_first:
    lbu t5, 0(t4)
    sb t5, 0(t2)
    addi t4, t4, 1
    addi t2, t2, 1
    addi t3, t3, -1
    bnez t3, .Lsc_first
.Lsc_second:
    ld t3, 8(s1)
    addi t4, s1, 16
    beqz t3, .Lsc_done
.Lsc_copy2:
    lbu t5, 0(t4)
    sb t5, 0(t2)
    addi t4, t4, 1
    addi t2, t2, 1
    addi t3, t3, -1
    bnez t3, .Lsc_copy2
.Lsc_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 48
    ret

# emo_str_content: a0 = a1 = untagged String blocks; a0 = a Bool
# immediate (content equality). emo_string_eq and emo_eq_deep ride it.
    .globl emo_str_content
emo_str_content:
    ld t0, 8(a0)
    ld t1, 8(a1)
    bne t0, t1, .Lstc_ne
    beqz t0, .Lstc_eq
    addi t2, a0, 16
    addi t3, a1, 16
.Lstc_loop:
    lbu t4, 0(t2)
    lbu t5, 0(t3)
    bne t4, t5, .Lstc_ne
    addi t2, t2, 1
    addi t3, t3, 1
    addi t0, t0, -1
    bnez t0, .Lstc_loop
.Lstc_eq:
    li a0, 17
    ret
.Lstc_ne:
    li a0, 1
    ret

# emo_string_eq: a0 = a1 = Strings; a0 = a Bool immediate (content).
    .globl emo_string_eq
emo_string_eq:
    andi a0, a0, -32
    andi a1, a1, -32
    tail emo_str_content

# ---- Bytes (T8.24): the mutable byte buffer ----
# A Bytes block is a String-layout block of kind 10 — [header][length]
# [bytes padded to 8] — with an identity's refcount in the header's
# high half: the crypto engines construct per operation, and the bump
# never gave a byte back, so the buffer joined the counted kinds (the
# metal's Bytes wall's close). Its cargo is raw bytes, not values: a
# release reaching zero goes straight to the freelist, no holdings
# walk. The birth serves the freelist first, like every identity's.

# emo_alloc_bytes: a0 = length; a0 = a zeroed, tagged Bytes, refcount 1.
    .globl emo_alloc_bytes
emo_alloc_bytes:
    addi sp, sp, -40
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd a0, 16(sp)           # the length
    sd s1, 32(sp)           # IE state across the freelist walk
    addi t0, a0, 7
    srli t0, t0, 3
    addi t0, t0, 1          # payload words = the length word + the bytes
    sd t0, 24(sp)
    emo_irq_save s1         # masked: freelist scan and unlink
    la t1, emo_cur_slot
    ld t1, 0(t1)
    ld t5, 584(t1)          # the arena's end; the freelist head at -8
    ld t2, -8(t5)
    li t3, 0                # the walk's predecessor
.Lab_scan:
    beqz t2, .Lab_bump
    ld t4, 0(t2)            # the freed header: refcount 0, the count below
    slli t6, t4, 32
    srli t6, t6, 32         # the count, zero-extended
    ld t0, 24(sp)
    beq t6, t0, .Lab_fit    # exact-fit: keep size structs intact
    mv t3, t2
    ld t2, 8(t2)            # the link
    j .Lab_scan
.Lab_fit:
    ld t4, 8(t2)            # the successor
    beqz t3, 1f
    sd t4, 8(t3)
    j 2f
1:  sd t4, -8(t5)           # the head moves
2:  li t4, 1
    slli t4, t4, 32
    ld t0, 24(sp)
    or t4, t4, t0           # refcount 1, the requested count
    sd t4, 0(t2)
    mv s0, t2
    j .Lab_unmask
.Lab_bump:
    ld a0, 24(sp)
    call emo_alloc
    ld t4, 0(a0)
    li t3, 1
    slli t3, t3, 32
    or t4, t4, t3
    sd t4, 0(a0)            # refcount 1
    mv s0, a0
.Lab_unmask:
    emo_irq_restore s1
.Lab_shape:
    ld t1, 16(sp)
    sd t1, 8(s0)            # the length word
    addi t0, t1, 7          # zero the payload words: the interpreter's
    srli t0, t0, 3          #   Bytes.new is a zero-filled buffer, and a
    add t2, s0, 16          #   freelist block arrives holding garbage
.Lab_zero:
    beqz t0, .Lab_zdone
    sd zero, 0(t2)
    addi t2, t2, 8
    addi t0, t0, -1
    j .Lab_zero
.Lab_zdone:
    mv a0, s0
    ori a0, a0, 20
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 32(sp)
    addi sp, sp, 40
    ret

# emo_bytes_new: a0 = the raw byte count (the emitter detags a boxed
# one before the call); a0 = a zeroed Bytes of it.
    .globl emo_bytes_new
emo_bytes_new:
    tail emo_alloc_bytes    # a0 = the raw byte count (the emitter
                            #   detags a boxed one before the call)

# emo_bytes_at: a0 = a Bytes, a1 = the tagged index, a2 = the raw
# width; t0 = the address of byte a1, or the named failure. A leaf —
# t1..t3 spend themselves here.
    .globl emo_bytes_at
emo_bytes_at:
    andi t0, a0, -32
    mv t1, a1               # the index raw: a native frame's register,
                            #   a dynamic frame's detagged by the emitter
                            #   before the call — no box changes hands
    ld t2, 8(t0)
    blt t1, zero, .Lb_at_fail
    add t3, t1, a2
    bgt t3, t2, .Lb_at_fail
    addi t0, t0, 16
    add t0, t0, t1
    ret
.Lb_at_fail:
    la a0, msg_bytes_range
    la a1, msg_bytes_range_end
    tail emo_fail

# emo_bytes_get: a0 = a Bytes, a1 = the raw index; a0 = the byte,
# zero-extended, raw.
    .globl emo_bytes_get
emo_bytes_get:
    addi sp, sp, -16
    sd ra, 0(sp)
    li a2, 1
    call emo_bytes_at
    lbu a0, 0(t0)           # the byte, raw: a native frame's Int64 rides
                            #   the register, the dynamic frame's box is
                            #   the emitter's (a crypto loop reads whole
                            #   blocks byte-wise — a box per byte walked
                            #   the bump arena dry in twenty rounds)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_bytes_get_u16_le / u32_le / u64_le: the little-endian loads, the
# bytes assembled explicitly (no unaligned word lanes on this machine's
# contract).
    .globl emo_bytes_get_u16_le
emo_bytes_get_u16_le:
    addi sp, sp, -16
    sd ra, 0(sp)
    li a2, 2
    call emo_bytes_at
    lbu t1, 0(t0)
    lbu t2, 1(t0)
    slli t2, t2, 8
    or a0, t1, t2           # raw, the box the emitter's
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_bytes_get_u32_le
emo_bytes_get_u32_le:
    addi sp, sp, -16
    sd ra, 0(sp)
    li a2, 4
    call emo_bytes_at
    lbu t1, 0(t0)
    lbu t2, 1(t0)
    slli t2, t2, 8
    or t1, t1, t2
    lbu t2, 2(t0)
    slli t2, t2, 16
    or t1, t1, t2
    lbu t2, 3(t0)
    slli t2, t2, 24
    or a0, t1, t2           # raw, the box the emitter's
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_bytes_get_u64_le
emo_bytes_get_u64_le:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd s0, 8(sp)
    li a2, 8
    call emo_bytes_at
    li s0, 0                # the accumulator
    li t1, 0                # the shift
.Lb_u64l:
    lbu t2, 0(t0)
    sll t2, t2, t1
    or s0, s0, t2
    addi t0, t0, 1
    addi t1, t1, 8
    li t2, 64
    bne t1, t2, .Lb_u64l
    mv a0, s0               # raw, the box the emitter's
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 16
    ret

# emo_bytes_set / set_u16_le / set_u32_le / set_u64_le: a0 = a Bytes,
# a1 = the raw index, a2 = the raw value; the masked bytes land, a0 =
# the masked value raw. The shapes are the emitter's: it detags a
# dynamic frame's boxed arguments inline (two instructions, nothing
# allocated) so a hot loop's byte-wise walk spends no box at all.
    .globl emo_bytes_set
emo_bytes_set:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    mv s0, a2
    li a2, 1
    call emo_bytes_at
    andi t1, s0, 255        # the value raw, masked in the register
    sb t1, 0(t0)
    mv a0, t1               # the masked byte, raw
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 32
    ret

    .globl emo_bytes_set_u16_le
emo_bytes_set_u16_le:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a2
    li a2, 2
    call emo_bytes_at
    li t1, 0xFFFF
    and s1, s0, t1          # the value raw, masked in the register
    li t2, 0                # the shift
.Lb_s16l:
    srl t3, s1, t2
    andi t3, t3, 255
    sb t3, 0(t0)
    addi t0, t0, 1
    addi t2, t2, 8
    li t3, 16
    bne t2, t3, .Lb_s16l
    mv a0, s1               # the masked value, raw
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

    .globl emo_bytes_set_u32_le
emo_bytes_set_u32_le:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a2
    li a2, 4
    call emo_bytes_at
    li t1, -1
    slli t1, t1, 32
    srli t1, t1, 32         # 0xFFFFFFFF
    and s1, s0, t1          # the value raw, masked in the register
    li t2, 0
.Lb_s32l:
    srl t3, s1, t2
    andi t3, t3, 255
    sb t3, 0(t0)
    addi t0, t0, 1
    addi t2, t2, 8
    li t3, 32
    bne t2, t3, .Lb_s32l
    mv a0, s1
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

    .globl emo_bytes_set_u64_le
emo_bytes_set_u64_le:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    mv s0, a2
    li a2, 8
    call emo_bytes_at
    mv s1, s0               # the value raw
    li t2, 0
.Lb_s64l:
    srl t3, s1, t2
    andi t3, t3, 255
    sb t3, 0(t0)
    addi t0, t0, 1
    addi t2, t2, 8
    li t3, 64
    bne t2, t3, .Lb_s64l
    mv a0, s1               # the masked value, raw
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 32
    ret

# emo_string_to_bytes: a0 = a String; a0 = the same bytes as a fresh
# Bytes (the raw reinterpretation, String.to_bytes).
    .globl emo_string_to_bytes
emo_string_to_bytes:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    andi s0, a0, -32
    ld a0, 8(s0)
    call emo_alloc_bytes
    andi t0, a0, -32
    ld t1, 8(s0)
    addi t2, s0, 16
    addi t3, t0, 16
    beqz t1, .Lstb_done
.Lstb_loop:
    lbu t4, 0(t2)
    sb t4, 0(t3)
    addi t2, t2, 1
    addi t3, t3, 1
    addi t1, t1, -1
    bnez t1, .Lstb_loop
.Lstb_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 32
    ret

# emo_bytes_to_string: a0 = a Bytes; a0 = the same bytes as a fresh
# String (the reinterpretation back, Bytes.to_string).
    .globl emo_bytes_to_string
emo_bytes_to_string:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    andi s0, a0, -32
    ld a0, 8(s0)
    call emo_alloc_string
    andi t0, a0, -32
    ld t1, 8(s0)
    addi t2, s0, 16
    addi t3, t0, 16
    beqz t1, .Lbts_done
.Lbts_loop:
    lbu t4, 0(t2)
    sb t4, 0(t3)
    addi t2, t2, 1
    addi t3, t3, 1
    addi t1, t1, -1
    bnez t1, .Lbts_loop
.Lbts_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 32
    ret

# emo_bytes_to_hex: a0 = a Bytes; a0 = a fresh String of its lowercase
# hex, two characters per byte (hex.encode's form).
    .globl emo_bytes_to_hex
emo_bytes_to_hex:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi s0, a0, -32
    ld s2, 8(s0)            # the byte count
    slli a0, s2, 1
    call emo_alloc_string
    andi s1, a0, -32
    addi t0, s0, 16         # the source cursor
    addi t1, s1, 16         # the destination cursor
    beqz s2, .Lbth_done
.Lbth_loop:
    lbu t2, 0(t0)
    srli t3, t2, 4
    andi t4, t2, 15
    li t5, 10
    blt t3, t5, 1f
    addi t3, t3, 87         # 'a' - 10
    j 2f
1:  addi t3, t3, 48         # '0'
2:  sb t3, 0(t1)
    li t5, 10
    blt t4, t5, 3f
    addi t4, t4, 87
    j 4f
3:  addi t4, t4, 48
4:  sb t4, 1(t1)
    addi t0, t0, 1
    addi t1, t1, 2
    addi s2, s2, -1
    bnez s2, .Lbth_loop
.Lbth_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret

# ---- ArrayBuilder (T8.25): the growing array ----
# A builder block is kind 11 — [header][size, raw][the backing Array
# word][mark] — growth a fresh double-sized backing whose live elements
# copy over, the old backing's count header restored and pushed to the
# freelist, and the builder's word swapped; the cell is born claimed,
# owns its backing, and the release walk walks the live elements, frees
# the backing, then the cell. The elements are the values the pushes
# left, each held under the builder's own claim (emo_builder_push
# retains; a raw builder's payloads are bare numbers).

# emo_arr_tagged: a0 = an Array word; a0 = the same array with its
# elements tagged. A raw-numbers array (its header carries -1, a value
# no allocation ever writes) copies with every payload boxed; any other
# array answers as it came. The one bridge the raw world's arrays cross
# to reach the tagged consumers — equality, display, append, the
# message copy.
    .globl emo_arr_tagged
emo_arr_tagged:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)              # the source base
    sd s1, 16(sp)             # the source cursor
    sd s2, 24(sp)             # the count left
    sd s3, 32(sp)             # the destination cursor
    andi s0, a0, -32
    ld t0, 0(s0)
    bltz t0, 1f               # a tagged array answers as it came
    call emo_retain           # the answer's claim rides home (T18.1):
                              #   the call site pools the word it hands
                              #   back, and the source keeps its own
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret
1:  ld s2, 8(s0)              # the length
    addi s1, s0, 16           # the source cursor: the raw words
    addi a0, s2, 1
    call emo_alloc
    andi s0, a0, -32          # the copy's base, kept where the boxing
                              #   calls below cannot spend it
    sd s2, 8(s0)              # the length, verbatim
    beqz s2, 3f
    addi s3, s0, 16
2:  ld a0, 0(s1)
    call emo_box_i64          # each raw payload re-enters tagged, born
    sd a0, 0(s3)              #   with the claim the copy holds on it
    addi s1, s1, 8
    addi s3, s3, 8
    addi s2, s2, -1
    bnez s2, 2b
3:  ori a0, s0, 8
    ld t1, 0(s0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s0)              # the birth's own claim (T18.1): the call
                              #   site pools the copy and the drain
                              #   brings it home
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

# emo_builder_new: a0 = an empty builder.
    .globl emo_builder_new
emo_builder_new:
    addi sp, sp, -16
    sd ra, 0(sp)
    li a0, 1
    call emo_alloc            # the empty backing: payload 1 (the length)
    sd zero, 8(a0)
    ori a0, a0, 8
    sd a0, 8(sp)
    li a0, 3
    call emo_alloc            # the builder cell: payload 3
    sd zero, 8(a0)            # size = 0
    ld t0, 8(sp)
    sd t0, 16(a0)
    sd zero, 24(a0)           # the mark: 0 tagged, 1 raw numbers
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)              # refcount 1: the birth's claim
    ori a0, a0, 22
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_builder_push: a0 = a builder, a1 = the value; the value lands,
# a0 = the builder (the pushes chain). A builder a raw push has claimed
# (the mark below the size) refuses a tagged value loudly — one
# representation per builder, the mixing the arena track's chase died
# of twice. The tagged path takes the builder's claim on the word it
# stores — a counted Bytes would free under it — and only that path:
# a raw builder's payload is a number, and a retain over it would read
# the number as a tagged word and write a header somewhere no block
# stands (the Inter face's outline words hang the machine that way).
    .globl emo_builder_push
emo_builder_push:
    andi t0, a0, -32
    ld t0, 24(t0)
    beqz t0, .Lbp_tagged
    la a0, msg_builder_mix
    la a1, msg_builder_mix_end
    tail emo_fail
.Lbp_tagged:
    addi sp, sp, -16
    sd ra, 0(sp)
    sd a0, 8(sp)
    mv a0, a1
    call emo_retain
    mv a1, a0
    ld a0, 8(sp)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_builder_store

# the store itself, value verbatim: the grow, the copy, the size step.
emo_builder_store:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 16(sp)             # the builder word
    sd s1, 24(sp)             # the value
    sd s2, 32(sp)             # the backing block
    sd s3, 40(sp)             # the size
    mv s0, a0
    mv s1, a1
    andi t0, s0, -32
    ld s3, 8(t0)
    ld t1, 16(t0)
    andi s2, t1, -32
    ld t2, 8(s2)              # the capacity
    bne s3, t2, .Lbp_have
    # grow: one or double, the live elements copied over
    li a0, 1
    beqz t2, 3f
    slli a0, t2, 1
3:  sd a0, 8(sp)              # the new capacity rides the frame across alloc
    addi a0, a0, 1            # payload = the length word + the capacity
    call emo_alloc
    ld t5, 8(sp)              # the new capacity back
    andi t1, a0, -32
    sd t5, 8(t1)              # the length word = the capacity
    ori a0, a0, 8
    sd a0, 8(sp)              # the new backing word
    beqz s3, .Lbp_swap
    mv t3, s3
    addi t4, s2, 16
    andi t2, a0, -32
    addi t2, t2, 16
4:  ld t5, 0(t4)
    sd t5, 0(t2)
    addi t4, t4, 8
    addi t2, t2, 8
    addi t3, t3, -1
    bnez t3, 4b
.Lbp_swap:
    # the replaced backing block: restore its allocator count header
    # and push it to the serving freelist (the live elements' claims
    # moved to the fresh backing with their words)
    ld t4, 8(s2)
    addi t4, t4, 1
    sd t4, 0(s2)
    mv a0, s2
    call emo_free_raw
    ld t1, 8(sp)
    andi t0, s0, -32
    sd t1, 16(t0)             # the builder's backing swaps
    andi t1, t1, -32
    addi t2, t1, 16
    j .Lbp_put
.Lbp_have:
    addi t2, s2, 16
.Lbp_put:
    slli t3, s3, 3
    add t2, t2, t3            # &elements[size]
    sd s1, 0(t2)
    addi t3, s3, 1
    andi t0, s0, -32
    sd t3, 8(t0)              # size + 1
    mv a0, s0
    ld ra, 0(sp)
    ld s0, 16(sp)
    ld s1, 24(sp)
    ld s2, 32(sp)
    ld s3, 40(sp)
    addi sp, sp, 48
    ret

# emo_builder_push_i64: a0 = a builder, a1 = the raw payload; the same
# store. An empty builder turns raw numbers here (nothing in its
# backing commits a representation); a started tagged builder boxes
# the payload instead, its world staying tagged.
    .globl emo_builder_push_i64
emo_builder_push_i64:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    ld t1, 24(t0)             # the mark
    bnez t1, 1f               # raw numbers: the payload stores as it came
    ld t1, 8(t0)              # the size
    bnez t1, 2f               # a started tagged builder: the payload boxes
    li t1, 1
    sd t1, 24(t0)             # an empty builder turns raw numbers here
1:  ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_builder_store
2:  sd a0, 8(sp)              # the builder waits out the box
    mv a0, a1
    call emo_box_i64          # the payload boxes for the tagged world
    mv a1, a0
    ld a0, 8(sp)
    ld ra, 0(sp)
    addi sp, sp, 16
    j emo_builder_store

# emo_builder_get: a0 = a builder, a1 = the tagged index; a0 = the
# element's word under a claim of the reader's own — a tagged builder's
# word retained, a raw builder's payload boxed (TOFIX T-14); the site
# pools it. The bounds check fails loudly.
    .globl emo_builder_get
emo_builder_get:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    ld t1, 8(t0)              # the size
    andi t2, a1, -32
    ld t3, 8(t2)              # the index, raw
    blt t3, zero, .Lbg_fail
    bge t3, t1, .Lbg_fail
    ld t4, 16(t0)
    andi t4, t4, -32
    slli t5, t3, 3
    add t5, t4, t5
    addi t5, t5, 16
    ld a0, 0(t5)              # the element's word
    ld t1, 24(t0)             # the mark
    bnez t1, 2f               # a raw builder's payload boxes for the
    call emo_retain           #   tagged world, born claimed; a tagged
    j 1f                      #   builder's word answers with a claim of
2:  call emo_box_i64          #   the reader's own
1:  ld ra, 0(sp)
    addi sp, sp, 16
    ret
.Lbg_fail:
    la a0, msg_builder_range
    la a1, msg_builder_range_end
    tail emo_fail

# emo_builder_get_i64: a0 = a builder, a1 = the raw index; a0 = the
# element's word. A raw builder answers its payload; a tagged builder's
# Int64 cell is read out for the native frame, every other kind
# answering as it is — all borrows, no claim (the builder keeps every
# element's own; TOFIX T-14). A leaf — the bounds check fails loudly.
    .globl emo_builder_get_i64
emo_builder_get_i64:
    andi t0, a0, -32
    ld t1, 8(t0)              # the size
    blt a1, zero, .Lbg64_fail
    bge a1, t1, .Lbg64_fail
    ld t4, 16(t0)
    andi t4, t4, -32
    slli t5, a1, 3
    add t5, t4, t5
    addi t5, t5, 16
    ld a0, 0(t5)              # the element's word
    ld t1, 24(t0)
    bnez t1, 1f               # raw numbers: the word answers raw
    andi t2, a0, 1
    bnez t2, 1f               # an immediate answers as itself
    andi t2, a0, 30           # the kind bits (4:1): zero is the Int64 cell
    bnez t2, 1f               # any other kind answers as itself
    andi t2, a0, -32
    ld a0, 8(t2)              # the cell's payload
1:  ret
.Lbg64_fail:
    la a0, msg_builder_range
    la a1, msg_builder_range_end
    tail emo_fail

# emo_builder_to_array: a0 = a builder; a0 = a fresh Array of exactly
# the builder's size (the builder keeps growing untouched), born with
# one claim. A tagged builder's array holds every element's claim of its
# own; a raw builder's array is tagged too — each payload boxes here,
# once, the one place the raw world's numbers re-enter the tagged one.
    .globl emo_builder_to_array
emo_builder_to_array:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)              # the builder word
    sd s1, 16(sp)             # the source cursor
    sd s2, 24(sp)             # the count left
    sd s3, 32(sp)             # the destination cursor
    sd s4, 40(sp)             # the mark
    sd s5, 48(sp)             # the array's base: the boxing calls spend
                              #   a0, and the answer leaves through it
    andi t0, a0, -32
    mv s0, a0
    ld s4, 24(t0)             # the mark: 1 = the builder ran raw numbers
    ld s2, 8(t0)
    ld t1, 16(t0)
    andi t1, t1, -32
    addi s1, t1, 16
    addi a0, s2, 1            # payload = the length word + the size
    call emo_alloc
    andi t2, a0, -32
    mv s5, t2                 # the base the tag lands on at the end
    sd s2, 8(t2)              # the length = the size
    beqz s2, .Lbta_empty
    bnez s4, .Lbta_raw
    addi t3, t2, 16           # the destination cursor
5:  ld t5, 0(s1)
    sd t5, 0(t3)
    addi s1, s1, 8
    addi t3, t3, 8
    addi s2, s2, -1
    bnez s2, 5b
.Lbta_empty:
    j .Lbta_claim
.Lbta_raw:
    # a raw-numbers builder's array is a tagged one: each payload boxes
    # here, once — the claim the array holds on it. The exact array used
    # to wear the raw mark instead, and a marked block carries no count:
    # every to_array of a raw builder leaked its array (TOFIX T-14). The
    # cursor rides s3: the boxing calls spend the temps.
    addi s3, t2, 16
6:  ld a0, 0(s1)
    call emo_box_i64
    sd a0, 0(s3)
    addi s1, s1, 8
    addi s3, s3, 8
    addi s2, s2, -1
    bnez s2, 6b
    j .Lbta_birth
.Lbta_claim:
    # a tagged array holds every element's claim — the builder keeps its
    # own, and a counted Bytes would free under the array otherwise
    ld s2, 8(s5)
    addi s1, s5, 16
6:  beqz s2, .Lbta_birth
    ld a0, 0(s1)
    call emo_retain
    addi s1, s1, 8
    addi s2, s2, -1
    j 6b
.Lbta_birth:
    # the birth's own claim (T18.1): the call site pools the array and
    # the statement's drain brings it home
    ld t1, 0(s5)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s5)
    j .Lbta_done
.Lbta_done:
    mv a0, s5
    ori a0, a0, 8
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 64
    ret

# emo_join_string: a0 = the opening String, a1 = the first element's
# address, a2 = the element count, a3 = the closing String; a0 = the
# joined rendering, born with one claim — each element's own to_string,
# ", " between, the opening and the closing verbatim (the interpreter's
# own Array and ArrayBuilder displays). The opening and the closing are
# borrowed: the walk takes its own claim on the opening, so every
# accumulator it replaces can release, and each element's rendering
# releases once its concat has read it (TOFIX T-14).
    .globl emo_join_string
emo_join_string:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)              # the accumulator
    sd s1, 16(sp)             # the cursor
    sd s2, 24(sp)             # the count left
    sd s3, 32(sp)             # the first element yet?
    sd s4, 40(sp)             # the closing String
    mv s0, a0
    mv s1, a1
    mv s2, a2
    mv s4, a3
    li s3, 1
    mv a0, s0
    call emo_retain           # the opening, under this walk's own claim
.Ljs_loop:
    beqz s2, .Ljs_close
    beqz s3, .Ljs_comma
.Ljs_after:
    sd s0, 48(sp)             # the accumulator this element replaces
    ld a0, 0(s1)
    call emo_to_string        # the element's rendering, claimed
    sd a0, 56(sp)
    mv a1, a0
    mv a0, s0
    call emo_string_concat    # the new accumulator, claimed
    mv s0, a0
    ld a0, 48(sp)
    call emo_release          # the accumulator it replaced
    ld a0, 56(sp)
    call emo_release          # the element's rendering
    li s3, 0
    addi s1, s1, 8
    addi s2, s2, -1
    j .Ljs_loop
.Ljs_comma:
    sd s0, 48(sp)
    la a0, emo_s_commasp
    ori a0, a0, 4
    mv a1, a0
    mv a0, s0
    call emo_string_concat
    mv s0, a0
    ld a0, 48(sp)
    call emo_release
    j .Ljs_after
.Ljs_close:
    mv a1, s4
    mv a0, s0
    call emo_string_concat    # the answer, claimed
    mv s4, a0
    mv a0, s0
    call emo_release          # the opening's claim ends with the walk
    mv a0, s4
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 64
    ret

# emo_string_substring: a0 = a String, a1 = start, a2 = length (raw
# Int64s); a0 = a fresh String holding those bytes. A negative start or
# length, or an end past the receiver's byte count, is the interpreter's
# E3004 — a named failure here. The source cursor and the length ride
# the stack across the allocation.
    .globl emo_string_substring
emo_string_substring:
    addi sp, sp, -32
    sd ra, 0(sp)
    andi t0, a0, -32
    ld t1, 8(t0)
    bltz a1, .Lss_range
    bltz a2, .Lss_range
    add t2, a1, a2
    bgt t2, t1, .Lss_range
    addi t3, t0, 16
    add t3, t3, a1
    sd t3, 8(sp)
    sd a2, 16(sp)
    mv a0, a2
    call emo_alloc_string
    ld t3, 8(sp)
    ld t4, 16(sp)
    andi t5, a0, -32
    addi t5, t5, 16
    beqz t4, .Lss_done
.Lss_copy:
    lbu t6, 0(t3)
    sb t6, 0(t5)
    addi t3, t3, 1
    addi t5, t5, 1
    addi t4, t4, -1
    bnez t4, .Lss_copy
.Lss_done:
    ld ra, 0(sp)
    addi sp, sp, 32
    ret
.Lss_range:
    la a0, msg_substring_range
    la a1, msg_substring_range_end
    call emo_fail

# emo_string_index_of: a0 = a String, a1 = the needle, a String; a0 = the
# raw Int64 byte offset where the needle first occurs, -1 when it never
# does — the interpreter's walk, byte for byte, an empty needle found
# at 0. A leaf: no frame, the scratch is the t and a registers.
    .globl emo_string_index_of
emo_string_index_of:
    andi t0, a0, -32
    andi t1, a1, -32
    ld t2, 8(t0)
    ld t3, 8(t1)
    li t4, 0
.Lio_outer:
    add t5, t4, t3
    bgt t5, t2, .Lio_none
    addi t5, t0, 16
    add t5, t5, t4
    addi t6, t1, 16
    mv a2, t3
.Lio_cmp:
    beqz a2, .Lio_hit
    lbu a3, 0(t5)
    lbu a4, 0(t6)
    bne a3, a4, .Lio_next
    addi t5, t5, 1
    addi t6, t6, 1
    addi a2, a2, -1
    j .Lio_cmp
.Lio_next:
    addi t4, t4, 1
    j .Lio_outer
.Lio_hit:
    mv a0, t4
    ret
.Lio_none:
    li a0, -1
    ret

# emo_string_replace: a0 = a String, a1 = the needle, a2 = the
# replacement (Strings); a0 = a fresh String with every occurrence of
# the needle swapped for the replacement — left to right, never
# overlapping, the replacement never rescanned. An empty needle is the
# interpreter's E3007 — a named failure here. One pass counts the hits,
# then the answer is allocated whole and a second pass copies into it.
    .globl emo_string_replace
emo_string_replace:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi s2, a2, -32
    ld t0, 8(s0)              # the receiver's byte count
    ld t1, 8(s1)              # the needle's
    ld t2, 8(s2)              # the replacement's
    bnez t1, .Lsr_scan
    la a0, msg_needle_empty
    la a1, msg_needle_empty_end
    call emo_fail
.Lsr_scan:
    # t3 = the cursor, t4 = the hits, t5 = cursor + nlen, t6 = the
    # needle's index
    li t3, 0
    li t4, 0
.Lsr_outer:
    add t5, t3, t1
    bgt t5, t0, .Lsr_sized
    li t6, 0
.Lsr_cmp:
    beq t6, t1, .Lsr_hit
    addi a3, s0, 16
    add a3, a3, t3
    add a3, a3, t6
    addi a4, s1, 16
    add a4, a4, t6
    lbu a3, 0(a3)
    lbu a4, 0(a4)
    bne a3, a4, .Lsr_next
    addi t6, t6, 1
    j .Lsr_cmp
.Lsr_hit:
    addi t4, t4, 1
    add t3, t3, t1            # the scan resumes past the match
    j .Lsr_outer
.Lsr_next:
    addi t3, t3, 1
    j .Lsr_outer
.Lsr_sized:
    # the answer's length: total + hits * (wlen - nlen); the total rides
    # the stack across the allocation
    sub t2, t2, t1
    mul t4, t4, t2
    add t4, t4, t0
    sd t0, 32(sp)
    mv a0, t4
    call emo_alloc_string
    andi t5, a0, -32
    addi t5, t5, 16           # the answer's byte cursor
    ld t1, 8(s1)              # nlen
    ld t2, 8(s2)              # wlen
    ld t0, 32(sp)             # total
    li t3, 0                  # the cursor
.Lsr_copy_outer:
    beq t3, t0, .Lsr_done
    # a needle longer than what is left cannot match
    add t6, t3, t1
    bgt t6, t0, .Lsr_byte
    li t6, 0
.Lsr_copy_cmp:
    beq t6, t1, .Lsr_copy_hit
    addi a3, s0, 16
    add a3, a3, t3
    add a3, a3, t6
    addi a4, s1, 16
    add a4, a4, t6
    lbu a3, 0(a3)
    lbu a4, 0(a4)
    bne a3, a4, .Lsr_byte
    addi t6, t6, 1
    j .Lsr_copy_cmp
.Lsr_copy_hit:
    # the replacement, then the scan resumes past the match
    li t6, 0
.Lsr_put:
    beq t6, t2, .Lsr_put_done
    addi a3, s2, 16
    add a3, a3, t6
    lbu a3, 0(a3)
    sb a3, 0(t5)
    addi t5, t5, 1
    addi t6, t6, 1
    j .Lsr_put
.Lsr_put_done:
    add t3, t3, t1
    j .Lsr_copy_outer
.Lsr_byte:
    addi a3, s0, 16
    add a3, a3, t3
    lbu a3, 0(a3)
    sb a3, 0(t5)
    addi t5, t5, 1
    addi t3, t3, 1
    j .Lsr_copy_outer
.Lsr_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 48
    ret

# ---- Arrays ----

# emo_array_append: a0 = an Array, a1 = a value; a0 = a fresh Array
# with the value on the end (the original is untouched).
    .globl emo_array_append
emo_array_append:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)             # the source cursor
    sd s4, 40(sp)             # the destination cursor
    sd s5, 48(sp)             # the new block
    mv s1, a1                 # the value, out of the call's way
    andi s0, a0, -32
    ld t0, 0(s0)
    bgez t0, 1f               # a raw-numbers array re-enters tagged for
    call emo_arr_tagged       #   the append, the result a tagged array
1:
    andi s0, a0, -32
    ld s2, 8(s0)
    addi a0, s2, 2
    call emo_alloc
    mv s5, a0
    addi t1, s2, 1
    sd t1, 8(a0)
    addi s4, a0, 16
    addi s3, s0, 16
    mv t5, s2
    beqz t5, .Lap_last
.Lap_copy:
    ld a0, 0(s3)
    call emo_retain           # the new array holds every element it
    sd a0, 0(s4)              #   copies — the source keeps its own
    addi s3, s3, 8
    addi s4, s4, 8
    addi t5, t5, -1
    bnez t5, .Lap_copy
.Lap_last:
    mv a0, s1
    call emo_retain           # and the appended value's
    sd a0, 0(s4)
    mv a0, s5
    ori a0, a0, 8
    ld t1, 0(s5)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s5)              # the birth's own claim (T18.1): the call
                              #   site pools the answer and the drain
                              #   brings it home
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 64
    ret

# emo_sort_cmp: a0 = a, a1 = b, a2 = the compare mode; a0 = -1 / 0 / 1.
# Floats answer `<` twice, then the NaN rule the whole language
# answers: a NaN sorts after every number, two NaNs equal. Modes:
# 0 Int64 (a tag-0 cell, payload at 8), 1 Float64, 2 String (bytes,
# the shorter length settling a matched prefix), 3 Byte (the (n<<4)|7
# immediate), 4 Char, 5 Bool (false < true). The checker has already
# refused anything else.
    .globl emo_sort_cmp
emo_sort_cmp:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    mv s0, a0
    mv s1, a1
    mv s2, a2
    li t0, 1
    beq s2, t0, .Lsc_f64
    li t0, 2
    beq s2, t0, .Lsc_str
    li t0, 4
    beq s2, t0, .Lsc_chr
    li t0, 5
    beq s2, t0, .Lsc_bool
    # Int64 and Byte: an Int64 rides its tag-0 cell, a Byte the
    # immediate; both answer a plain integer compare
    li t0, 7
    andi t1, s0, 15
    beq t1, t0, 1f
    andi t0, s0, -32
    ld t0, 8(t0)
    andi t1, s1, -32
    ld t1, 8(t1)
    j 2f
1:  srli t0, s0, 4
    srli t1, s1, 4
2:  blt t0, t1, .Lsc_lt
    blt t1, t0, .Lsc_gt
    j .Lsc_eq
.Lsc_f64:
    andi t0, s0, -32
    fld fa0, 8(t0)
    andi t1, s1, -32
    fld fa1, 8(t1)
    flt.d t0, fa0, fa1
    bnez t0, .Lsc_lt
    flt.d t0, fa1, fa0
    bnez t0, .Lsc_gt
    # neither `<` held: a NaN decides — a NaN sorts after every
    # number, two NaNs equal, the total order every target agrees on
    feq.d t0, fa0, fa0
    bnez t0, 4f               # a is a number: b's NaN answers
    feq.d t0, fa1, fa1
    beqz t0, .Lsc_eq          # both NaN
    j .Lsc_gt                 # only a NaN: a last
4:  feq.d t0, fa1, fa1
    beqz t0, .Lsc_lt          # only b NaN: a first
    j .Lsc_eq
.Lsc_str:
    andi t0, s0, -32
    ld t1, 8(t0)              # the length of a
    addi t2, t0, 16           # a's bytes
    andi t0, s1, -32
    ld t3, 8(t0)              # the length of b
    addi t4, t0, 16           # b's bytes
    bge t1, t3, 1f
    mv t5, t1                 # m = the shorter length
    j 2f
1:  mv t5, t3
2:  beqz t5, .Lsc_strlen
    lbu a2, 0(t2)
    lbu a3, 0(t4)
    beq a2, a3, 3f
    sltu t6, a2, a3
    beqz t6, .Lsc_gt
    j .Lsc_lt
3:  addi t2, t2, 1
    addi t4, t4, 1
    addi t5, t5, -1
    j 2b
.Lsc_strlen:
    sltu t6, t1, t3
    bnez t6, .Lsc_lt
    sltu t6, t3, t1
    bnez t6, .Lsc_gt
    j .Lsc_eq
.Lsc_chr:
    srli t0, s0, 4
    srli t1, s1, 4
    blt t0, t1, .Lsc_lt
    blt t1, t0, .Lsc_gt
    j .Lsc_eq
.Lsc_bool:
    blt s0, s1, .Lsc_lt
    blt s1, s0, .Lsc_gt
    j .Lsc_eq
.Lsc_lt:
    li a0, -1
    j .Lsc_ret
.Lsc_eq:
    li a0, 0
    j .Lsc_ret
.Lsc_gt:
    li a0, 1
.Lsc_ret:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

# emo_array_sort: a0 = an Array, a1 = the compare mode; a0 = a fresh
# sorted Array (the original untouched, even when nothing moves — two
# arena scratches carry the passes, the input only ever read). A
# raw-numbers array re-enters tagged first, the append's bridge. The
# merge is bottom-up and stable — the right run's element moves only
# when it is strictly smaller.
    .globl emo_array_sort
emo_array_sort:
    addi sp, sp, -128
    sd ra, 0(sp)
    sd s0, 8(sp)              # from
    sd s1, 16(sp)             # to
    sd s2, 24(sp)             # n
    sd s3, 32(sp)             # width
    sd s4, 40(sp)             # i
    sd s5, 48(sp)             # the mode
    sd s6, 56(sp)             # out
    sd s7, 64(sp)             # buf1
    sd s8, 72(sp)             # src
    sd s9, 80(sp)             # l
    sd s10, 88(sp)            # r
    sd s11, 96(sp)            # k
    # buf2 sits at 104(sp), mid at 112(sp), end at 120(sp)
    mv s5, a1                 # the mode, out of the calls' way
    andi t0, a0, -32
    ld t1, 0(t0)
    bgez t1, 2f               # a tagged array answers as it came
    call emo_arr_tagged       # a raw-numbers array re-enters tagged
2:  andi s8, a0, -32          # the source base
    ld s2, 8(s8)              # n
    addi a0, s2, 2            # buf1: header + length + n words
    call emo_alloc
    andi s7, a0, -32
    sd s2, 8(s7)
    addi a0, s2, 2            # buf2: the passes' other side
    call emo_alloc
    andi t0, a0, -32
    sd s2, 8(t0)
    sd t0, 104(sp)
    addi a0, s2, 2            # out: the answer's own
    call emo_alloc
    andi s6, a0, -32
    sd s2, 8(s6)
    li t1, 0                  # buf1 takes the elements — the input is
    j 8f                      #   only ever read
7:  slli t2, t1, 3
    add t3, t2, s8
    addi t3, t3, 16
    ld t4, 0(t3)
    add t3, t2, s7
    addi t3, t3, 16
    sd t4, 0(t3)
    addi t1, t1, 1
8:  blt t1, s2, 7b            # under n: another element; past it: on
    mv s0, s7                 # from = buf1
    ld s1, 104(sp)            # to = buf2
    li s3, 1                  # width = 1
.Las_width:
    bge s3, s2, .Las_done
    li s4, 0                  # i = 0
.Las_i:
    bge s4, s2, .Las_nextw
    # mid = min(i + width, n)
    add t0, s4, s3
    bge t0, s2, 3f
    sd t0, 112(sp)
    j 4f
3:  sd s2, 112(sp)
4:  # end = min(i + 2*width, n)
    add t0, s4, s3
    add t0, t0, s3
    bge t0, s2, 5f
    sd t0, 120(sp)
    j 6f
5:  sd s2, 120(sp)
6:  mv s9, s4                 # l = i
    ld s10, 112(sp)           # r = mid
    mv s11, s4                # k = i
.Las_merge:
    ld t0, 120(sp)
    bge s10, t0, .Las_rleft   # the right run spent: the left rest copies
    ld t0, 112(sp)
    bge s9, t0, .Las_rright   # the left run spent: the right rest copies
    slli t0, s10, 3
    add t0, t0, s0
    addi t0, t0, 16
    ld a0, 0(t0)              # from[r]
    slli t1, s9, 3
    add t1, t1, s0
    addi t1, t1, 16
    ld a1, 0(t1)              # from[l]
    mv a2, s5
    call emo_sort_cmp
    bgez a0, .Las_takeleft    # a tie takes the left run's element
    slli t0, s11, 3           # take right: from[r] moves to to[k]
    add t0, t0, s1
    addi t0, t0, 16
    slli t1, s10, 3
    add t1, t1, s0
    addi t1, t1, 16
    ld t2, 0(t1)
    sd t2, 0(t0)
    addi s10, s10, 1
    addi s11, s11, 1
    j .Las_merge
.Las_takeleft:
    slli t0, s11, 3           # take left: from[l] moves to to[k]
    add t0, t0, s1
    addi t0, t0, 16
    slli t1, s9, 3
    add t1, t1, s0
    addi t1, t1, 16
    ld t2, 0(t1)
    sd t2, 0(t0)
    addi s9, s9, 1
    addi s11, s11, 1
    j .Las_merge
.Las_rleft:
    ld t0, 112(sp)
    bge s9, t0, .Las_mend     # the left rest drained
    slli t1, s11, 3
    add t1, t1, s1
    addi t1, t1, 16
    slli t2, s9, 3
    add t2, t2, s0
    addi t2, t2, 16
    ld t3, 0(t2)
    sd t3, 0(t1)
    addi s9, s9, 1
    addi s11, s11, 1
    j .Las_rleft
.Las_rright:
    ld t0, 120(sp)
    bge s10, t0, .Las_mend    # the right rest drained
    slli t1, s11, 3
    add t1, t1, s1
    addi t1, t1, 16
    slli t2, s10, 3
    add t2, t2, s0
    addi t2, t2, 16
    ld t3, 0(t2)
    sd t3, 0(t1)
    addi s10, s10, 1
    addi s11, s11, 1
    j .Las_rright
.Las_mend:
    add s4, s4, s3            # i += 2*width
    add s4, s4, s3
    j .Las_i
.Las_nextw:
    mv t0, s0                 # the passes alternate: from <-> to
    mv s0, s1
    mv s1, t0
    slli s3, s3, 1            # width *= 2
    j .Las_width
.Las_done:
    li s3, 0                  # the sorted words land in `from` (s3 survives retain)
.Las_copy:
    bge s3, s2, .Las_ret
    slli t1, s3, 3
    add t2, t1, s0
    addi t2, t2, 16
    ld a0, 0(t2)
    call emo_retain           # the answer holds every word it shares
                              #   with the input (T18.1) — the input's
                              #   death must not dangle the answer
    slli t1, s3, 3
    add t2, t1, s6
    addi t2, t2, 16
    sd a0, 0(t2)
    addi s3, s3, 1
    j .Las_copy
.Las_ret:
    ori a0, s6, 8             # the Array word: tag 8
    ld t1, 0(s6)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s6)              # the birth's own claim (T18.1)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    ld s8, 72(sp)
    ld s9, 80(sp)
    ld s10, 88(sp)
    ld s11, 96(sp)
    addi sp, sp, 128
    ret


# ---- Content equality ----

# emo_eq_deep: a0 = a1 = dynamic values; a0 = a Bool immediate. Word
# equality settles immediates and shared pointers; same-tag heap blocks
# compare fieldwise (strings by content, boxes deref, instances by
# struct id and fields, closures by identity).
    .globl emo_eq_deep
emo_eq_deep:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    beq a0, a1, .Leq_yes
    andi t0, a0, 1
    andi t1, a1, 1
    xor t2, t0, t1
    bnez t2, .Leq_no
    andi t2, a0, 31
    andi t3, a1, 31
    bne t2, t3, .Leq_no
    bnez t0, .Leq_no
    li t0, 8
    bne t2, t0, 4f            # only an array carries the raw mark: both
    sd a1, 48(sp)             #   sides re-enter tagged before the walk
    andi t0, a0, -32
    ld t0, 0(t0)
    bgez t0, 3f
    call emo_arr_tagged
3:  sd a0, 56(sp)
    ld a0, 48(sp)
    andi t0, a0, -32
    ld t0, 0(t0)
    bgez t0, 5f
    call emo_arr_tagged
5:  mv a1, a0
    ld a0, 56(sp)
    li t2, 8                  # the tag again: the calls spent t2
4:
    andi s0, a0, -32
    andi s1, a1, -32
    beqz t2, .Leq_cell
    li t0, 2
    beq t2, t0, .Leq_cell
    li t0, 4
    beq t2, t0, .Leq_str
    li t0, 6
    beq t2, t0, .Leq_seq
    li t0, 8
    beq t2, t0, .Leq_seq
    li t0, 10
    beq t2, t0, .Leq_box
    li t0, 12
    beq t2, t0, .Leq_no
    li t0, 16
    beq t2, t0, .Leq_atomic
    li t0, 18
    beq t0, t2, .Leq_cell
    li t0, 20
    beq t0, t2, .Leq_str     # a Bytes: content equality over the same
                             #   [length][bytes] layout the String rides
    li t0, 22
    beq t0, t2, .Leq_builder # a builder: element-wise, the size first
    j .Leq_inst
.Leq_cell:
    ld t0, 8(s0)
    ld t1, 8(s1)
    sub t0, t0, t1
    seqz t0, t0
    j .Leq_pack
.Leq_str:
    mv a0, s0
    mv a1, s1
    call emo_str_content
    j .Leq_raw
.Leq_seq:
    ld t0, 8(s0)
    ld t1, 8(s1)
    bne t0, t1, .Leq_no
    addi s2, s0, 16
    addi s3, s1, 16
    mv s4, t0
    beqz s4, .Leq_yes
.Leq_seq_loop:
    ld a0, 0(s2)
    ld a1, 0(s3)
    call emo_eq_deep
    andi t0, a0, 16
    beqz t0, .Leq_no
    addi s2, s2, 8
    addi s3, s3, 8
    addi s4, s4, -1
    bnez s4, .Leq_seq_loop
    j .Leq_yes
.Leq_builder:
    # the size first, then the backing arrays' elements pairwise
    ld t0, 8(s0)
    ld t1, 8(s1)
    bne t0, t1, .Leq_no
    ld t2, 16(s0)
    andi t2, t2, -32
    ld t3, 16(s1)
    andi t3, t3, -32
    mv s4, t0
    beqz s4, .Leq_yes
    addi s2, t2, 16
    addi s3, t3, 16
.Leq_bld_loop:
    ld a0, 0(s2)
    ld a1, 0(s3)
    call emo_eq_deep
    andi t0, a0, 16
    beqz t0, .Leq_no
    addi s2, s2, 8
    addi s3, s3, 8
    addi s4, s4, -1
    bnez s4, .Leq_bld_loop
    j .Leq_yes
.Leq_box:
    ld a0, 8(s0)
    ld a1, 8(s1)
    call emo_eq_deep
    j .Leq_raw
.Leq_atomic:
    # the values the cells hold now, each an atomic load
    fence rw, rw
    ld a0, 8(s0)
    ld a1, 8(s1)
    fence r, rw
    call emo_eq_deep
    j .Leq_raw
.Leq_inst:
    ld t0, 8(s0)
    ld t1, 8(s1)
    bne t0, t1, .Leq_no
    la t2, emo_class_first
    ld t2, 0(t2)
    bge t0, t2, .Leq_no      # class references compare by identity
    ld s4, 0(s0)
    slli s4, s4, 32
    srli s4, s4, 32         # the count: an identity's header carries
    addi s4, s4, -1         #   its refcount in the height (T8.7)
    addi s2, s0, 16
    addi s3, s1, 16
    beqz s4, .Leq_yes
.Leq_inst_loop:
    ld a0, 0(s2)
    ld a1, 0(s3)
    call emo_eq_deep
    andi t0, a0, 16
    beqz t0, .Leq_no
    addi s2, s2, 8
    addi s3, s3, 8
    addi s4, s4, -1
    bnez s4, .Leq_inst_loop
    j .Leq_yes
.Leq_yes:
    li t0, 1
    j .Leq_pack
.Leq_no:
    li t0, 0
.Leq_pack:
    slli t0, t0, 4
    addi t0, t0, 1
    mv a0, t0
.Leq_raw:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 64
    ret

# ---- Dynamic dispatch ----
#
# The checker loses the static type on self.x and cross-module values,
# so fields and methods resolve by name at run time (the c target's
# emo_field_by_name / emo_dynamic_builtin). Each struct 0..n-1 carries a
# field-name table and a method table; emo_field_tables and emo_mtbls
# hold one pointer per struct id.

# emo_field_index: a0 = untagged instance, a1 = name bytes, a2 = length;
# a0 = the field's index (or a loud failure).
    .globl emo_field_index
emo_field_index:
    ld t0, 8(a0)
    la t1, emo_field_tables
    slli t0, t0, 3
    add t1, t1, t0
    ld t1, 0(t1)
    beqz t1, .Lfi_fail
    ld t2, 0(t1)
    addi t1, t1, 16
    li t3, 0
.Lfi_loop:
    beqz t2, .Lfi_fail
    ld t4, 0(t1)
    ld t5, 8(t1)
    bne t5, a2, .Lfi_next
    mv t6, a2
.Lfi_cmp:
    beqz t6, .Lfi_hit
    addi t6, t6, -1
    add t5, t4, t6
    add t0, a1, t6
    lbu t5, 0(t5)
    lbu t0, 0(t0)
    bne t5, t0, .Lfi_next
    j .Lfi_cmp
.Lfi_hit:
    mv a0, t3
    ret
.Lfi_next:
    addi t3, t3, 1
    addi t1, t1, 16
    addi t2, t2, -1
    j .Lfi_loop
.Lfi_fail:
    la a0, msg_field
    la a1, msg_field_end
    call emo_fail

# emo_dyn_method: a0.. carry self + the args exactly as the impl wants
# them; t0 = name bytes, t1 = name length. Resolution touches only the
# t/s registers of its own frame, then jumps: the impl returns straight
# to emo_dyn_method's caller with the result in a0.
    .globl emo_dyn_method
emo_dyn_method:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    mv s0, t0
    mv s1, t1
    andi t2, a0, 1
    bnez t2, .Ldm_imm
    andi t2, a0, 31
    beqz t2, .Ldm_scalar
    li t3, 2
    beq t2, t3, .Ldm_scalar
    li t3, 4
    beq t2, t3, .Ldm_scalar
    li t3, 8
    beq t2, t3, .Ldm_scalar
    li t3, 10
    beq t2, t3, .Ldm_scalar
    li t3, 16
    beq t2, t3, .Ldm_atomic
    li t3, 20
    beq t2, t3, .Ldm_bytes
    li t3, 18
    beq t2, t3, .Ldm_pid
    li t3, 14
    bne t2, t3, .Ldm_fail
    # an instance: the struct's method table first. The struct id sits at
    # base+8 and a0 rides the 5-bit tag — strip it before the load,
    # exactly what every Box/scalar arm below does; the raw 8(a0) read
    # lands 14 bytes past it and the lookup walks the wrong struct (or
    # faults, the load being misaligned).
    andi t2, a0, -32
    ld t3, 8(t2)
    la t4, emo_mtbls
    slli t3, t3, 3
    add t4, t4, t3
    ld t4, 0(t4)
    beqz t4, .Ldm_builtin
    mv s2, t4
    ld t5, 0(s2)
    addi s2, s2, 16
.Ldm_mloop:
    beqz t5, .Ldm_builtin
    ld t6, 0(s2)
    ld t2, 8(s2)
    bne t2, s1, .Ldm_mnext
    mv t2, s1
.Ldm_mcmp:
    beqz t2, .Ldm_mhit
    addi t2, t2, -1
    add t3, t6, t2
    add t4, s0, t2
    lbu t3, 0(t3)
    lbu t4, 0(t4)
    bne t3, t4, .Ldm_mnext
    j .Ldm_mcmp
.Ldm_mhit:
    ld t2, 16(s2)
    j .Ldm_go
.Ldm_mnext:
    addi s2, s2, 24
    addi t5, t5, -1
    j .Ldm_mloop
.Ldm_imm:
    # Bool/Char/enum immediates: only to_string
    li t2, 9
    bne t1, t2, .Ldm_fail
    la t3, name_to_string
    la t6, .Ldm_to_string
    j .Ldm_namecmp
.Ldm_scalar:
    # Int64/Float64/String/Array cells
    li t4, 9
    beq t1, t4, .Ldm_sc_ts
    li t4, 6
    beq t1, t4, .Ldm_sc_len
    # an Array cell also answers append/sort; a Box answers read/replace
    li t4, 8
    beq t2, t4, .Ldm_arr
    li t4, 10
    beq t2, t4, .Ldm_box
    li t4, 4
    beq t1, t4, .Ldm_sc_sqrt
    j .Ldm_fail
.Ldm_sc_sqrt:
    li t4, 2
    bne t2, t4, .Ldm_fail
    la t3, name_to_sqrt
    la t6, .Ldm_to_sqrt
    j .Ldm_namecmp
.Ldm_to_sqrt:
    la t2, emo_sqrt_f64_cell
    j .Ldm_go
.Ldm_arr:
    li t4, 6
    bne t1, t4, .Ldm_fail
    li t4, 6
    beq s1, t4, .Ldm_append   # a six-byte name is "append"
    li t4, 4
    bne s1, t4, .Ldm_fail
    la t3, name_sort
    la t6, .Ldm_sort
    j .Ldm_namecmp
.Ldm_sort:
    # no static element type rides a dynamic send: the first element's
    # runtime shape picks the compare, the c runtime's inference; an
    # empty array never compares and a raw-numbers array sorts as
    # Int64
    andi t0, a0, -32
    ld t1, 0(t0)
    bgez t1, 8f               # raw numbers: the Int64 compare
    ld t2, 8(t0)
    beqz t2, 8f               # empty: any mode, nothing compares
    ld t3, 16(t0)
    andi t4, t3, 1
    bnez t4, 2f               # an immediate: Bool, Char, or Byte
    andi t4, t3, 31
    beqz t4, 8f               # tag 0: an Int64 cell
    li t5, 2
    beq t4, t5, 3f            # a Float64 cell
    li t5, 4
    beq t4, t5, 4f            # a String cell
    j 8f
2:  andi t4, t3, 15
    li t5, 3
    beq t4, t5, 5f            # Char
    li t5, 7
    beq t4, t5, 6f            # Byte
    j 7f                      # Bool
3:  li t6, 1
    j 8f
4:  li t6, 2
    j 8f
5:  li t6, 4
    j 8f
6:  li t6, 3
    j 8f
7:  li t6, 5
8:  mv a1, t6                 # the mode rides the argument register
    la t2, emo_array_sort
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    jr t2
.Ldm_box:
    li t4, 4
    beq t1, t4, .Ldm_box_r
    li t4, 7
    beq t1, t4, .Ldm_box_w
    j .Ldm_fail
.Ldm_box_r:
    la t3, name_read
    la t6, .Ldm_do_read
    j .Ldm_namecmp
.Ldm_box_w:
    la t3, name_replace
    la t6, .Ldm_do_repl
    j .Ldm_namecmp
.Ldm_do_read:
    andi a0, a0, -32
    ld a0, 8(a0)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret
.Ldm_do_repl:
    andi t0, a0, -32
    sd a1, 8(t0)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret
.Ldm_append:
    la t2, emo_array_append
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    jr t2
.Ldm_sc_ts:
    la t3, name_to_string
    la t6, .Ldm_to_string
    j .Ldm_namecmp
.Ldm_sc_len:
    la t3, name_length
    la t6, .Ldm_length
    j .Ldm_namecmp
.Ldm_bytes:
    # a Bytes cell: to_string, length, and to_hex by name
    li t4, 9
    beq t1, t4, .Ldm_b_ts
    li t4, 6
    bne t1, t4, .Ldm_fail
    lbu t4, 0(s0)
    li t5, 116              # 't' — "to_hex", not "length"
    beq t4, t5, .Ldm_b_hex
    la t3, name_length
    la t6, .Ldm_length
    j .Ldm_namecmp
.Ldm_b_ts:
    la t3, name_to_string
    la t6, .Ldm_b_tail_ts
    j .Ldm_namecmp
.Ldm_b_hex:
    la t3, name_to_hex
    la t6, .Ldm_b_tail_hex
    j .Ldm_namecmp
.Ldm_b_tail_ts:
    la t2, emo_bytes_to_string
    j .Ldm_go
.Ldm_b_tail_hex:
    la t2, emo_bytes_to_hex
    j .Ldm_go
.Ldm_pid:
    # a Pid cell (self_pid's own shape, one payload word): only
    # to_string — `<pid N>` is the identity's whole display, and the
    # send takes the word itself; any other name falls to the refusal
    j .Ldm_sc_ts
.Ldm_builtin:
    # no such method on the instance: the scalar builtins still answer
    li t2, 9
    beq t1, t2, .Ldm_sc_ts
    li t2, 6
    beq t1, t2, .Ldm_sc_len
    j .Ldm_fail
.Ldm_atomic:
    # an Atomic cell: the op set and to_string, by name through
    # emo_atomic_mtbl ([name][length][impl], zero-terminated); the impl
    # takes a0.. as they stand
    la s2, emo_atomic_mtbl
.Ldm_at_loop:
    ld t3, 0(s2)
    beqz t3, .Ldm_fail
    ld t4, 8(s2)
    bne t4, s1, .Ldm_at_next
    mv t2, s1
.Ldm_at_cmp:
    beqz t2, .Ldm_at_hit
    addi t2, t2, -1
    add t5, t3, t2
    add t6, s0, t2
    lbu t5, 0(t5)
    lbu t6, 0(t6)
    bne t5, t6, .Ldm_at_next
    j .Ldm_at_cmp
.Ldm_at_hit:
    ld t2, 16(s2)
    j .Ldm_go
.Ldm_at_next:
    addi s2, s2, 24
    j .Ldm_at_loop
.Ldm_namecmp:
    mv t2, s1
.Ldm_nloop:
    beqz t2, .Ldm_nhit
    addi t2, t2, -1
    add t4, t3, t2
    add t5, s0, t2
    lbu t4, 0(t4)
    lbu t5, 0(t5)
    bne t4, t5, .Ldm_fail
    j .Ldm_nloop
.Ldm_nhit:
    jr t6
.Ldm_to_string:
    la t2, emo_to_string
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    jr t2
.Ldm_length:
    andi a0, a0, -32
    ld a0, 8(a0)
    call emo_box_i64
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret
.Ldm_go:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    jr t2
.Ldm_fail:
    # a kind without a dispatch arm of its own still answers to_string
    # through the renderer when the renderer knows the kind
    li t2, 9
    bne s1, t2, .Ldm_fail_none
    la t3, name_to_string
.Ldm_fail_cmp:
    addi t2, t2, -1
    bltz t2, .Ldm_fail_hit
    add t4, t3, t2
    add t5, s0, t2
    lbu t4, 0(t4)
    lbu t5, 0(t5)
    beq t4, t5, .Ldm_fail_cmp
.Ldm_fail_none:
    la a0, msg_method
    la a1, msg_method_end
    call emo_fail
.Ldm_fail_hit:
    andi t2, a0, 1
    bnez t2, .Ldm_to_string
    andi t2, a0, 31
    beqz t2, .Ldm_to_string
    li t3, 2
    beq t2, t3, .Ldm_to_string
    li t3, 4
    beq t2, t3, .Ldm_to_string
    li t3, 6
    beq t2, t3, .Ldm_to_string
    li t3, 8
    beq t2, t3, .Ldm_to_string
    li t3, 16
    beq t2, t3, .Ldm_to_string
    li t3, 18
    beq t2, t3, .Ldm_to_string
    li t3, 20
    beq t2, t3, .Ldm_to_string
    li t3, 22
    beq t2, t3, .Ldm_to_string
    li t3, 26
    beq t2, t3, .Ldm_to_string
    j .Ldm_fail_none

# emo_sqrt_f64_cell: a0 = a tagged Float64 cell; a0 = the tagged result
# cell with one claim, or float overflow.
    .globl emo_sqrt_f64_cell
emo_sqrt_f64_cell:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    fld fa0, 8(t0)
    fsqrt.d fa0, fa0
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 2047
    li t1, 2047
    bne t0, t1, .Lsq_ok
    la a0, msg_float_overflow
    la a1, msg_float_overflow_end
    call emo_fail
.Lsq_ok:
    call emo_box_f64
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- Dynamic arithmetic ----
#
# emo_add_dyn / emo_sub_dyn / emo_mul_dyn / emo_lt_dyn / emo_le_dyn /
# emo_gt_dyn / emo_ge_dyn: a0 = a1 = dynamic values; the result boxed
# or a Bool immediate. The kind test reads the low five bits: 0 the
# boxed Int64, 2 the boxed Float64, 4 the String, 7 the Byte immediate
# (kind 3, bit 0 set) — a Byte answers a Byte, the eight-bit wrap the
# typed lane's own, and the kinds' equality test below keeps a mixed
# Byte/Int64 pair the loud refusal the interpreter is. An immediate's
# bit 4 is payload, not kind, so an odd tag masks to its low four bits
# first (the cell tags are even and wider — 16 the Atomic, 18 the Pid —
# and must keep the five).
#
# Each entry sets t3 to its operator's id before the dispatch, and a
# mixed pair ends at .Ldyn_bad with the sentence the interpreter
# answers (E3001): the operator's own words, both kinds. `>` and `>=`
# compare through `<` and `<=` over the swapped operands, so their
# entries swap first and the fail path swaps the sentence back.

    .globl emo_add_dyn
emo_add_dyn:
    li t3, 0
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lad_int
    li t2, 2
    beq t0, t2, .Lad_float
    li t2, 4
    beq t0, t2, .Lad_str
    li t2, 7
    beq t0, t2, .Lad_byte
    j .Ldyn_bad
.Lad_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    add t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lad_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    add a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lad_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    fadd.d fa0, fa0, fa1
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 2047
    li t1, 2047
    beq t0, t1, .Ldyn_flo
    call emo_box_f64
    j .Ldyn_done
.Lad_str:
    mv a0, s0
    ori a0, a0, 4
    mv a1, s1
    ori a1, a1, 4
    call emo_string_concat
    j .Ldyn_done
.Ldyn_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

    .globl emo_sub_dyn
emo_sub_dyn:
    li t3, 1
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lsb_int
    li t2, 2
    beq t0, t2, .Lsb_float
    li t2, 7
    beq t0, t2, .Lsb_byte
    j .Ldyn_bad
.Lsb_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    sub t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lsb_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    sub a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lsb_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    fsub.d fa0, fa0, fa1
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 2047
    li t1, 2047
    beq t0, t1, .Ldyn_flo
    call emo_box_f64
    j .Ldyn_done

    .globl emo_mul_dyn
emo_mul_dyn:
    li t3, 2
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lmu_int
    li t2, 2
    beq t0, t2, .Lmu_float
    li t2, 7
    beq t0, t2, .Lmu_byte
    j .Ldyn_bad
.Lmu_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    mul t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lmu_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    mul a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lmu_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    fmul.d fa0, fa0, fa1
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 2047
    li t1, 2047
    beq t0, t1, .Ldyn_flo
    call emo_box_f64
    j .Ldyn_done


# The bitwise, shift, division and remainder doors: the same
# prologue as the arithmetic family, Int64 and Byte only — the
# evaluator's own domains. The shifts carry its count rules (a
# negative count refuses, at or past the width answers zero, the
# right shift sign-extending), the divisions its zero refusal.

    .globl emo_div_dyn
emo_div_dyn:
    li t3, 7
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Ldiv_int
    li t2, 2
    beq t0, t2, .Ldiv_float
    li t2, 7
    beq t0, t2, .Ldiv_byte
    j .Ldyn_bad
.Ldiv_float:
    # the evaluator refuses a zero divisor for floats too (IEEE would
    # answer an infinity), and the quotient's word is tested — a
    # division can leave the range with no zero in sight
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    li t0, 0
    fcvt.d.w fa2, t0
    feq.d t0, fa1, fa2
    bnez t0, .Ldiv_zero
    fdiv.d fa0, fa0, fa1
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 2047
    li t1, 2047
    beq t0, t1, .Ldyn_flo
    call emo_box_f64
    j .Ldyn_done
.Ldiv_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    beqz a1, .Ldiv_zero
    div a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Ldiv_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    beqz t1, .Ldiv_zero
    div t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Ldiv_zero:
    la a0, msg_div_zero
    la a1, msg_div_zero_end
    call emo_fail

    .globl emo_mod_dyn
emo_mod_dyn:
    li t3, 8
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lmod_int
    li t2, 2
    beq t0, t2, .Lmod_float
    li t2, 7
    beq t0, t2, .Lmod_byte
    j .Ldyn_bad
.Lmod_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    li t0, 0
    fcvt.d.w fa2, t0
    feq.d t0, fa1, fa2
    bnez t0, .Lmod_zero
    call emo_fmod_d
    call emo_box_f64
    j .Ldyn_done
.Lmod_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    beqz a1, .Lmod_zero
    rem a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lmod_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    beqz t1, .Lmod_zero
    rem t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lmod_zero:
    la a0, msg_div_zero
    la a1, msg_div_zero_end
    call emo_fail

    .globl emo_band_dyn
emo_band_dyn:
    li t3, 9
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lband_int
    li t2, 7
    beq t0, t2, .Lband_byte
    j .Ldyn_bad
.Lband_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    and a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lband_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    and t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done

    .globl emo_bor_dyn
emo_bor_dyn:
    li t3, 10
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lbor_int
    li t2, 7
    beq t0, t2, .Lbor_byte
    j .Ldyn_bad
.Lbor_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    or a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lbor_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    or t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done

    .globl emo_bxor_dyn
emo_bxor_dyn:
    li t3, 11
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lbxor_int
    li t2, 7
    beq t0, t2, .Lbxor_byte
    j .Ldyn_bad
.Lbxor_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    xor a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lbxor_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    xor t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done

    .globl emo_shl_dyn
emo_shl_dyn:
    li t3, 12
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lshl_int
    li t2, 7
    beq t0, t2, .Lshl_byte
    j .Ldyn_bad
.Lshl_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    bltz a1, .Lshl_neg
    li t2, 64
    bge a1, t2, .Lshl_zero
    sll a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lshl_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    bltz t1, .Lshl_neg
    li t2, 8
    bge t1, t2, .Lshl_zero
    sll t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lshl_zero:
    li a0, 0
    call emo_box_i64
    j .Ldyn_done
.Lshl_neg:
    la a0, msg_shift_neg
    la a1, msg_shift_neg_end
    call emo_fail

    .globl emo_shr_dyn
emo_shr_dyn:
    li t3, 13
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lshr_int
    li t2, 7
    beq t0, t2, .Lshr_byte
    j .Ldyn_bad
.Lshr_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    bltz a1, .Lshr_neg
    li t2, 64
    bge a1, t2, .Lshr_sat
    sra a0, a0, a1
    call emo_box_i64
    j .Ldyn_done
.Lshr_sat:
    srai a0, a0, 63
    call emo_box_i64
    j .Ldyn_done
.Lshr_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    bltz t1, .Lshr_neg
    li t2, 8
    bge t1, t2, .Lshr_bytezero
    srl t0, t0, t1
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lshr_bytezero:
    li t0, 0
    slli a0, t0, 4
    ori a0, a0, 7
    j .Ldyn_done
.Lshr_neg:
    la a0, msg_shift_neg
    la a1, msg_shift_neg_end
    call emo_fail

# emo_fmod_d: fa0 = x, fa1 = y (y not zero); fa0 = fmod(x, y) — the
# sign of x, exact. The D extension has no remainder instruction, so
# this is the binary long division the wasm target carries: |y| doubles
# while it is at most x/2 (a power-of-two scale, exact), then the loop
# subtracts it down — every subtraction runs with d <= x < 2d, where
# Sterbenz's lemma makes it exact — halving d back toward |y| after
# each pass. The gates answer the special cases first: a NaN operand
# answers NaN, an infinite y answers x, an infinite x answers NaN, and
# |x| < |y| answers x (the equal pair falls through to a signed zero).
    .globl emo_fmod_d
emo_fmod_d:
    li t0, 0
    fcvt.d.w fa7, t0            # 0.0, the NaN recipe's dividend
    feq.d t0, fa0, fa0
    beqz t0, .Lfmod_nan         # x is NaN
    feq.d t0, fa1, fa1
    beqz t0, .Lfmod_nan         # y is NaN
    fsub.d fa5, fa1, fa1
    feq.d t0, fa5, fa5
    beqz t0, .Lfmod_retx        # y is infinite: x
    fsub.d fa5, fa0, fa0
    feq.d t0, fa5, fa5
    beqz t0, .Lfmod_nan         # x is infinite: NaN
    fsgnjx.d fa2, fa0, fa0      # |x|, the running remainder
    fsgnjx.d fa3, fa1, fa1      # |y|
    flt.d t0, fa2, fa3
    bnez t0, .Lfmod_retx        # |x| < |y|: x
    li t0, 2
    fcvt.d.w fa5, t0            # 2.0
    li t0, 1
    fcvt.d.w fa6, t0
    fdiv.d fa6, fa6, fa5        # 0.5
    fmv.d fa4, fa3              # d = |y|
.Lfmod_scale:
    fmul.d fa7, fa2, fa6        # x/2 (the zero constant is spent by now)
    fle.d t0, fa4, fa7
    beqz t0, .Lfmod_sub
    fmul.d fa4, fa4, fa5        # d *= 2 — never past x, so never overflows
    j .Lfmod_scale
.Lfmod_sub:
    flt.d t0, fa2, fa4
    bnez t0, .Lfmod_halve       # x < d: no subtraction this pass
    fsub.d fa2, fa2, fa4        # exact (d <= x < 2d)
.Lfmod_halve:
    feq.d t0, fa4, fa3
    bnez t0, .Lfmod_retx        # d is back at |y|: the remainder stands
    fmul.d fa4, fa4, fa6        # d /= 2
    j .Lfmod_sub
.Lfmod_retx:
    fsgnj.d fa0, fa2, fa0       # the remainder with x's sign
    ret
.Lfmod_nan:
    fdiv.d fa0, fa7, fa7        # 0.0/0.0 — the quiet NaN
    ret

    .globl emo_lt_dyn
emo_lt_dyn:
    li t3, 3
    j .Llt_body
    .globl emo_gt_dyn
emo_gt_dyn:
    mv t0, a0
    mv a0, a1
    mv a1, t0
    li t3, 5
    j .Llt_body
.Llt_body:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Llt_int
    li t2, 2
    beq t0, t2, .Llt_float
    li t2, 4
    beq t0, t2, .Llt_str
    li t2, 7
    beq t0, t2, .Llt_byte
    j .Ldyn_bad
.Llt_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    slt t0, t0, t1
    j .Lcmp_pack
.Llt_str:
    # the strings' order is the sort's compare (mode 2: bytes, the
    # shorter length settling a matched prefix); `<` is its -1
    li a2, 2
    call emo_sort_cmp
    slt t0, a0, zero
    j .Lcmp_pack
.Llt_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    slt t0, a0, a1
    j .Lcmp_pack
.Llt_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    flt.d t0, fa0, fa1
    j .Lcmp_pack

    .globl emo_le_dyn
emo_le_dyn:
    li t3, 4
    j .Lle_body
    .globl emo_ge_dyn
emo_ge_dyn:
    mv t0, a0
    mv a0, a1
    mv a1, t0
    li t3, 6
    j .Lle_body
.Lle_body:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi s0, a0, -32
    andi s1, a1, -32
    andi t0, a0, 31
    andi t1, a1, 31
    andi t2, t0, 1
    beqz t2, 1f
    andi t0, t0, 15
1:  andi t2, t1, 1
    beqz t2, 2f
    andi t1, t1, 15
2:  bne t0, t1, .Ldyn_bad
    beqz t0, .Lle_int
    li t2, 2
    beq t0, t2, .Lle_float
    li t2, 4
    beq t0, t2, .Lle_str
    li t2, 7
    beq t0, t2, .Lle_byte
    j .Ldyn_bad
.Lle_byte:
    srli t0, a0, 4
    srli t1, a1, 4
    slt t0, t1, t0
    xori t0, t0, 1
    j .Lcmp_pack
.Lle_str:
    # `<=` on the sort's -1/0/1 is the compare below 1
    li a2, 2
    call emo_sort_cmp
    li t1, 1
    slt t0, a0, t1
    j .Lcmp_pack
.Lle_int:
    ld a0, 8(s0)
    ld a1, 8(s1)
    slt t0, a1, a0
    xori t0, t0, 1
    j .Lcmp_pack
.Lle_float:
    fld fa0, 8(s0)
    fld fa1, 8(s1)
    fle.d t0, fa0, fa1
.Lcmp_pack:
    slli t0, t0, 4
    addi t0, t0, 1
    mv a0, t0
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret
.Ldyn_flo:
    # the float family's overflow: the answer's word carried an all-ones
    # exponent — an infinity or a NaN, not a value in Emo — so the
    # arithmetic refuses with the other targets' sentence (E3015)
    la a0, msg_float_overflow
    la a1, msg_float_overflow_end
    call emo_fail
.Ldyn_bad:
    # The interpreter's own sentence (E3001): the operator's words — t3
    # the id the entry set — then the two kinds. `>` and `>=` arrive
    # swapped for the compare; the sentence takes them back in the
    # source order.
    li t4, 5
    beq t3, t4, .Ldyn_bad_swap
    li t4, 6
    beq t3, t4, .Ldyn_bad_swap
    j .Ldyn_bad_go
.Ldyn_bad_swap:
    mv t4, a0
    mv a0, a1
    mv a1, t4
.Ldyn_bad_go:
    mv a2, a0
    mv a3, a1
    beqz t3, .Ldyn_bad_add
    li t4, 1
    beq t3, t4, .Ldyn_bad_sub
    li t4, 2
    beq t3, t4, .Ldyn_bad_mul
    li t4, 3
    beq t3, t4, .Ldyn_bad_lt
    li t4, 4
    beq t3, t4, .Ldyn_bad_le
    li t4, 5
    beq t3, t4, .Ldyn_bad_gt
    li t4, 6
    beq t3, t4, .Ldyn_bad_ge2
    li t4, 7
    beq t3, t4, .Ldyn_bad_div
    li t4, 8
    beq t3, t4, .Ldyn_bad_mod
    li t4, 9
    beq t3, t4, .Ldyn_bad_band
    li t4, 10
    beq t3, t4, .Ldyn_bad_bor
    li t4, 11
    beq t3, t4, .Ldyn_bad_bxor
    li t4, 12
    beq t3, t4, .Ldyn_bad_shl
    j .Ldyn_bad_shr
.Ldyn_bad_add:
    la a0, msg_op_add
    la a1, msg_op_add_end
    j .Ldyn_bad_fail
.Ldyn_bad_sub:
    la a0, msg_op_sub
    la a1, msg_op_sub_end
    j .Ldyn_bad_fail
.Ldyn_bad_mul:
    la a0, msg_op_mul
    la a1, msg_op_mul_end
    j .Ldyn_bad_fail
.Ldyn_bad_lt:
    la a0, msg_op_lt
    la a1, msg_op_lt_end
    j .Ldyn_bad_fail
.Ldyn_bad_le:
    la a0, msg_op_le
    la a1, msg_op_le_end
    j .Ldyn_bad_fail
.Ldyn_bad_gt:
    la a0, msg_op_gt
    la a1, msg_op_gt_end
    j .Ldyn_bad_fail
.Ldyn_bad_ge2:
    la a0, msg_op_ge
    la a1, msg_op_ge_end
    j .Ldyn_bad_fail
.Ldyn_bad_div:
    la a0, msg_op_div
    la a1, msg_op_div_end
    j .Ldyn_bad_fail
.Ldyn_bad_mod:
    la a0, msg_op_mod
    la a1, msg_op_mod_end
    j .Ldyn_bad_fail
.Ldyn_bad_band:
    la a0, msg_op_band
    la a1, msg_op_band_end
    j .Ldyn_bad_fail
.Ldyn_bad_bor:
    la a0, msg_op_bor
    la a1, msg_op_bor_end
    j .Ldyn_bad_fail
.Ldyn_bad_bxor:
    la a0, msg_op_bxor
    la a1, msg_op_bxor_end
    j .Ldyn_bad_fail
.Ldyn_bad_shl:
    la a0, msg_op_shl
    la a1, msg_op_shl_end
    j .Ldyn_bad_fail
.Ldyn_bad_shr:
    la a0, msg_op_shr
    la a1, msg_op_shr_end
.Ldyn_bad_fail:
    call emo_op_fail

# emo_op_fail: a0 = the start and a1 = the end of the operator's own
# words (through "got "), a2 = the left operand, a3 = the right one (0
# for a unary operator, which names one kind). The kinds join the words
# in a stack buffer — s0 the cursor — and the whole sentence reaches
# emo_fail: this never returns.
    .globl emo_op_fail
emo_op_fail:
    addi sp, sp, -160
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd a3, 16(sp)
    addi s0, sp, 32
    jal .Lof_append
    mv a0, a2
    call emo_type_name
    jal .Lof_append
    ld a2, 16(sp)
    beqz a2, .Lof_emit
    la a0, msg_op_and
    la a1, msg_op_and_end
    jal .Lof_append
    mv a0, a2
    call emo_type_name
    jal .Lof_append
.Lof_emit:
    addi a0, sp, 32
    mv a1, s0
    call emo_fail
.Lof_append:
    # a0 = start, a1 = end: the bytes land at s0, which walks on
    bgeu a0, a1, .Lof_appended
    lbu t0, 0(a0)
    sb t0, 0(s0)
    addi a0, a0, 1
    addi s0, s0, 1
    j .Lof_append
.Lof_appended:
    ret

# emo_type_name: a0 = a dynamic value; a0 = the start and a1 = the end
# of its kind's name, the interpreter's own. The immediates carry their
# kind in bits 3:1 (0 Bool, 1 Char, 2 an enum member, 3 Byte), the cells
# in bits 4:1.
    .globl emo_type_name
emo_type_name:
    andi t0, a0, 1
    bnez t0, .Ltn_imm
    andi t0, a0, 31
    beqz t0, .Ltn_int64
    li t1, 2
    beq t0, t1, .Ltn_float64
    li t1, 4
    beq t0, t1, .Ltn_string
    li t1, 6
    beq t0, t1, .Ltn_tuple
    li t1, 8
    beq t0, t1, .Ltn_array
    li t1, 10
    beq t0, t1, .Ltn_box
    li t1, 12
    beq t0, t1, .Ltn_arrow
    li t1, 14
    beq t0, t1, .Ltn_instance
    li t1, 16
    beq t0, t1, .Ltn_atomic
    li t1, 18
    beq t0, t1, .Ltn_pid
    li t1, 20
    beq t0, t1, .Ltn_bytes
    li t1, 22
    beq t0, t1, .Ltn_builder
    li t1, 24
    beq t0, t1, .Ltn_ref
    li t1, 26
    beq t0, t1, .Ltn_map
    j .Ltn_value
.Ltn_imm:
    srli t0, a0, 1
    andi t0, t0, 7
    beqz t0, .Ltn_bool
    li t1, 1
    beq t0, t1, .Ltn_char
    li t1, 2
    beq t0, t1, .Ltn_enum
    li t1, 3
    beq t0, t1, .Ltn_byte
    li t1, 4
    beq t0, t1, .Ltn_void
    j .Ltn_value
.Ltn_void:
    la a0, msg_kind_void
    la a1, msg_kind_void_end
    ret
.Ltn_bool:
    la a0, msg_kind_bool
    la a1, msg_kind_bool_end
    ret
.Ltn_char:
    la a0, msg_kind_char
    la a1, msg_kind_char_end
    ret
.Ltn_byte:
    la a0, msg_kind_byte
    la a1, msg_kind_byte_end
    ret
.Ltn_enum:
    la a0, msg_kind_enum
    la a1, msg_kind_enum_end
    ret
.Ltn_int64:
    la a0, msg_kind_int64
    la a1, msg_kind_int64_end
    ret
.Ltn_float64:
    la a0, msg_kind_float64
    la a1, msg_kind_float64_end
    ret
.Ltn_string:
    la a0, msg_kind_string
    la a1, msg_kind_string_end
    ret
.Ltn_tuple:
    la a0, msg_kind_tuple
    la a1, msg_kind_tuple_end
    ret
.Ltn_array:
    la a0, msg_kind_array
    la a1, msg_kind_array_end
    ret
.Ltn_box:
    la a0, msg_kind_box
    la a1, msg_kind_box_end
    ret
.Ltn_arrow:
    la a0, msg_kind_arrow
    la a1, msg_kind_arrow_end
    ret
.Ltn_instance:
    la a0, msg_kind_instance
    la a1, msg_kind_instance_end
    ret
.Ltn_atomic:
    la a0, msg_kind_atomic
    la a1, msg_kind_atomic_end
    ret
.Ltn_pid:
    la a0, msg_kind_pid
    la a1, msg_kind_pid_end
    ret
.Ltn_bytes:
    la a0, msg_kind_bytes
    la a1, msg_kind_bytes_end
    ret
.Ltn_builder:
    la a0, msg_kind_builder
    la a1, msg_kind_builder_end
    ret
.Ltn_ref:
    la a0, msg_kind_ref
    la a1, msg_kind_ref_end
    ret
.Ltn_map:
    la a0, msg_kind_map
    la a1, msg_kind_map_end
    ret
.Ltn_value:
    la a0, msg_kind_value
    la a1, msg_kind_value_end
    ret

# ---- The unary doors ----
#
# emo_neg_dyn / emo_bnot_dyn: a0 = a gradual value; a0 = its negation
# or complement, by the value's own kind — the evaluator's rule, `-` on
# an Int64 or a Float64, `~` on an Int64 or a Byte. Anything else is
# the refusal naming the kind: the typed lanes key on the result's
# static type, and a String read as an Int64 cell answered -1 for
# `-"s"` before these doors (found 2026-11-25).
    .globl emo_neg_dyn
emo_neg_dyn:
    mv a2, a0
    andi t0, a0, 31
    beqz t0, .Lneg_int
    li t1, 2
    beq t0, t1, .Lneg_float
    j .Lneg_bad
.Lneg_int:
    andi a0, a0, -32
    ld a0, 8(a0)
    sub a0, x0, a0
    j emo_box_i64
.Lneg_float:
    andi a0, a0, -32
    fld fa0, 8(a0)
    fneg.d fa0, fa0
    j emo_box_f64
.Lneg_bad:
    la a0, msg_op_neg
    la a1, msg_op_neg_end
    li a3, 0
    j emo_op_fail

    .globl emo_bnot_dyn
emo_bnot_dyn:
    mv a2, a0
    andi t0, a0, 15
    li t1, 7
    beq t0, t1, .Lbnot_byte
    andi t0, a0, 31
    beqz t0, .Lbnot_int
    la a0, msg_op_bnot
    la a1, msg_op_bnot_end
    li a3, 0
    j emo_op_fail
.Lbnot_int:
    andi a0, a0, -32
    ld a0, 8(a0)
    not a0, a0
    j emo_box_i64
.Lbnot_byte:
    srli t0, a0, 4
    not t0, t0
    andi t0, t0, 255
    slli a0, t0, 4
    ori a0, a0, 7
    ret

# emo_not_dyn: a0 = a gradual value; a0 = its negation. The
# evaluator's rule: `!` takes a Bool (the word whose bit 16 is the
# value) — anything else is the refusal naming the kind, where the
# bare `xori` answered a corrupted word (`1Bytes[]` for `!"s"`).
    .globl emo_not_dyn
emo_not_dyn:
    andi t0, a0, 15
    li t1, 1
    beq t0, t1, .Lnotd_bool
    mv a2, a0
    la a0, msg_op_not
    la a1, msg_op_not_end
    li a3, 0
    j emo_op_fail
.Lnotd_bool:
    xori a0, a0, 16
    ret

# emo_bool_checked: a0 = a gradual word, a1 = the operator's id
# (0 = `&&`, 1 = `||`); a0 = the Bool as 0/1. Anything else meets the
# interpreter's sentence in the operator's own words. `&&`/`||` check
# each side the run actually evaluates, so the short-circuit keeps its
# shortness.
    .globl emo_bool_checked
emo_bool_checked:
    mv a2, a0
    andi t0, a0, 15
    li t1, 1
    beq t0, t1, .Lbc_bool
    li t2, 1
    beq a1, t2, .Lbc_or
    la a0, msg_op_bool_and
    la a1, msg_op_bool_and_end
    li a3, 0
    j emo_op_fail
.Lbc_or:
    la a0, msg_op_bool_or
    la a1, msg_op_bool_or_end
    li a3, 0
    j emo_op_fail
.Lbc_bool:
    srli a0, a0, 4
    andi a0, a0, 1
    ret

# ---- to-string ----

# emo_i64_to_string: a0 = the integer; a0 = a String. The magnitude is
# computed unsigned — INT64_MIN negates to 2^63, which the unsigned
# divide handles — and the digits land backward in a stack buffer,
# then reverse into a fresh block.
    .globl emo_i64_to_string
emo_i64_to_string:
    addi sp, sp, -80
    sd ra, 0(sp)
    li t3, 10
    bgez a0, .Lig_pos
    sub t0, x0, a0
    li t1, 1
    j .Lig_mag
.Lig_pos:
    mv t0, a0
    li t1, 0
.Lig_mag:
    addi t2, sp, 48
.Lig_digit:
    remu t4, t0, t3
    addi t4, t4, 48
    addi t2, t2, -1
    sb t4, 0(t2)
    divu t0, t0, t3
    bnez t0, .Lig_digit
    beqz t1, .Lig_count
    li t4, 45
    addi t2, t2, -1
    sb t4, 0(t2)
.Lig_count:
    addi t3, sp, 48
    sub t3, t3, t2
    sd t2, 56(sp)
    sd t3, 64(sp)
    mv a0, t3
    call emo_alloc_string
    andi t0, a0, -32
    addi t0, t0, 16
    ld t1, 56(sp)
    ld t2, 64(sp)
.Lig_copy:
    beqz t2, .Lig_done
    lbu t3, 0(t1)
    sb t3, 0(t0)
    addi t1, t1, 1
    addi t0, t0, 1
    addi t2, t2, -1
    j .Lig_copy
.Lig_done:
    ld ra, 0(sp)
    addi sp, sp, 80
    ret

# emo_kv_string: a0 = a dynamic word; a0 = its display for the Map's
# entries, instance dumps and get-miss message — a String quoted in the
# interpreter's debug rule (backslash and quote escaped, \n \t \r
# spelled, every other byte below 0x20 as three-digit octal), tuples,
# arrays and ArrayBuilders recursing through the same debug form, every
# other kind through emo_to_string.
    .globl emo_kv_string
emo_kv_string:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi t0, a0, 31
    li t1, 4
    beq t0, t1, .Lkv_quote
    li t1, 6
    beq t0, t1, .Lkv_tuple
    li t1, 8
    beq t0, t1, .Lkv_array
    li t1, 22
    beq t0, t1, .Lkv_builder
    call emo_to_string
    j .Lkv_out
.Lkv_tuple:
    andi t0, a0, -32
    ld a2, 8(t0)
    addi a1, t0, 16
    la a0, emo_s_lparen
    ori a0, a0, 4
    la a3, emo_s_rparen
    ori a3, a3, 4
    call emo_dbg_join_string
    j .Lkv_out
.Lkv_array:
    li s1, 0
    andi s0, a0, -32
    ld t0, 0(s0)
    bgez t0, .Lkv_arr_ready
    ori a0, a0, 8
    call emo_arr_tagged
    mv s1, a0
    andi s0, a0, -32
.Lkv_arr_ready:
    la a0, emo_s_lbrack
    ori a0, a0, 4
    la a3, emo_s_rbrack
    ori a3, a3, 4
    addi a1, s0, 16
    ld a2, 8(s0)
    call emo_dbg_join_string
    mv s0, a0
    beqz s1, .Lkv_arr_out
    mv a0, s1
    call emo_release
.Lkv_arr_out:
    mv a0, s0
    j .Lkv_out
.Lkv_builder:
    li s1, 0
    andi s0, a0, -32
    ld t0, 24(s0)
    beqz t0, .Lkv_builder_plain
    ori a0, s0, 22
    call emo_builder_to_array
    mv s1, a0
    andi s2, a0, -32
    j .Lkv_builder_ready
.Lkv_builder_plain:
    ld s2, 16(s0)
    andi s2, s2, -32
.Lkv_builder_ready:
    la a0, emo_s_abopen
    ori a0, a0, 4
    la a3, emo_s_rbrack
    ori a3, a3, 4
    ld a2, 8(s0)
    addi a1, s2, 16
    call emo_dbg_join_string
    mv s0, a0
    beqz s1, .Lkv_builder_out
    mv a0, s1
    call emo_release
.Lkv_builder_out:
    mv a0, s0
    j .Lkv_out
.Lkv_quote:
    andi s0, a0, -32
    ld s1, 8(s0)            # the length
    addi t1, s0, 16         # the bytes
    li t2, 0                # the index
    li s2, 0                # the extra bytes the escapes add
.Lkv_count:
    bge t2, s1, .Lkv_alloc
    add t3, t1, t2
    lbu t3, 0(t3)
    li t4, 34
    beq t3, t4, .Lkv_hit
    li t4, 92
    beq t3, t4, .Lkv_hit
    li t4, 10
    beq t3, t4, .Lkv_hit
    li t4, 9
    beq t3, t4, .Lkv_hit
    li t4, 13
    beq t3, t4, .Lkv_hit
    li t4, 32
    bgeu t3, t4, .Lkv_step
    addi s2, s2, 3          # \ plus three octal digits: three extra bytes
    j .Lkv_step
.Lkv_hit:
    addi s2, s2, 1
.Lkv_step:
    addi t2, t2, 1
    j .Lkv_count
.Lkv_alloc:
    addi a0, s1, 2
    add a0, a0, s2
    call emo_alloc_string
    mv t4, a0
    andi t4, t4, -32
    addi t5, t4, 16         # the write cursor
    li t6, 34
    sb t6, 0(t5)
    addi t5, t5, 1
    li t2, 0
.Lkv_write:
    bge t2, s1, .Lkv_tail
    add t3, s0, 16
    add t3, t3, t2
    lbu t3, 0(t3)
    li a2, 34
    beq t3, a2, .Lkv_esc
    li a2, 92
    beq t3, a2, .Lkv_esc
    li a2, 10
    beq t3, a2, .Lkv_esc_n
    li a2, 9
    beq t3, a2, .Lkv_esc_t
    li a2, 13
    beq t3, a2, .Lkv_esc_r
    li a2, 32
    bgeu t3, a2, .Lkv_put
    li a2, 92
    sb a2, 0(t5)
    li a2, 48
    sb a2, 1(t5)
    srli a2, t3, 3
    addi a2, a2, 48
    sb a2, 2(t5)
    andi a2, t3, 7
    addi a2, a2, 48
    sb a2, 3(t5)
    addi t5, t5, 4
    addi t2, t2, 1
    j .Lkv_write
.Lkv_esc_n:
    li t3, 110
    j .Lkv_esc
.Lkv_esc_t:
    li t3, 116
    j .Lkv_esc
.Lkv_esc_r:
    li t3, 114
.Lkv_esc:
    li a2, 92
    sb a2, 0(t5)
    addi t5, t5, 1
.Lkv_put:
    sb t3, 0(t5)
    addi t5, t5, 1
    addi t2, t2, 1
    j .Lkv_write
.Lkv_tail:
    li t6, 34
    sb t6, 0(t5)
    mv a0, t4
    ori a0, a0, 4           # the String word
.Lkv_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret

# emo_dbg_join_string: emo_join_string's claim discipline, each element
# rendered through emo_kv_string — the recursive debug form.
    .globl emo_dbg_join_string
emo_dbg_join_string:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)              # the accumulator
    sd s1, 16(sp)             # the cursor
    sd s2, 24(sp)             # the count left
    sd s3, 32(sp)             # the first element yet?
    sd s4, 40(sp)             # the closing String
    mv s0, a0
    mv s1, a1
    mv s2, a2
    mv s4, a3
    li s3, 1
    mv a0, s0
    call emo_retain           # the opening, under this walk's own claim
.Ldjs_loop:
    beqz s2, .Ldjs_close
    beqz s3, .Ldjs_comma
.Ldjs_after:
    sd s0, 48(sp)             # the accumulator this element replaces
    ld a0, 0(s1)
    call emo_kv_string        # the element's rendering, claimed
    sd a0, 56(sp)
    mv a1, a0
    mv a0, s0
    call emo_string_concat    # the new accumulator, claimed
    mv s0, a0
    ld a0, 48(sp)
    call emo_release          # the accumulator it replaced
    ld a0, 56(sp)
    call emo_release          # the element's rendering
    li s3, 0
    addi s1, s1, 8
    addi s2, s2, -1
    j .Ldjs_loop
.Ldjs_comma:
    sd s0, 48(sp)
    la a0, emo_s_commasp
    ori a0, a0, 4
    mv a1, a0
    mv a0, s0
    call emo_string_concat
    mv s0, a0
    ld a0, 48(sp)
    call emo_release
    j .Ldjs_after
.Ldjs_close:
    mv a1, s4
    mv a0, s0
    call emo_string_concat    # the answer, claimed
    mv s4, a0
    mv a0, s0
    call emo_release          # the opening's claim ends with the walk
    mv a0, s4
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 64
    ret

# emo_to_string: a0 = any dynamic value; a0 = a String born with one
# claim, whatever the kind — a String renders as itself under a claim of
# its own, a boolean or the atomic's name as the image's static cell (a
# no-op claim), and a container's walk releases every piece it builds on
# the way (TOFIX T-14). The dispatch a String part or a println argument
# rides.
    .globl emo_to_string
emo_to_string:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, 1
    bnez t0, .Lts_imm
    andi t0, a0, 31
    beqz t0, .Lts_i64
    li t1, 4
    beq t0, t1, .Lts_string
    li t1, 2
    beq t0, t1, .Lts_f64
    li t1, 16
    beq t0, t1, .Lts_atomic
    li t1, 18
    beq t0, t1, .Lts_pid
    li t1, 20
    beq t0, t1, .Lts_bytes
    li t1, 6
    beq t0, t1, .Lts_tuple
    li t1, 8
    beq t0, t1, .Lts_array
    li t1, 22
    beq t0, t1, .Lts_builder
    li t1, 26
    beq t0, t1, .Lts_map
    li t1, 14
    beq t0, t1, .Lts_instance
    la a0, msg_kind
    la a1, msg_kind_end
    call emo_fail
.Lts_i64:
    andi a0, a0, -32
    ld a0, 8(a0)
    call emo_i64_to_string
    j .Lts_done
.Lts_f64:
    andi t0, a0, -32
    fld fa0, 8(t0)
    call emo_f64_to_string
    j .Lts_done
.Lts_string:
    call emo_retain           # the word is the rendering: its claim rides home
    j .Lts_done
.Lts_atomic:
    la a0, emo_s_atomic
    ori a0, a0, 4
    j .Lts_done
.Lts_pid:
    # "<pid N>" — the hosted rendering. The digits are a claimed block of
    # their own: the claim ends once the copy has read them.
    addi sp, sp, -32         # this arm's own frame — .Lts_done pops only
    sd ra, 0(sp)             #   the entry frame, so restore ours first
    andi t0, a0, -32
    ld a0, 8(t0)
    call emo_i64_to_string
    sd a0, 8(sp)             # the digits, claimed
    andi t1, a0, -32
    ld t2, 8(t1)             # the digits' length
    addi a0, t2, 6
    call emo_alloc_string
    sd a0, 16(sp)            # the answer, claimed
    ld t1, 8(sp)
    andi t1, t1, -32
    ld t2, 8(t1)
    addi t3, t1, 16
    andi t0, a0, -32
    addi t4, t0, 16
    li t5, 60
    sb t5, 0(t4)
    li t5, 112
    sb t5, 1(t4)
    li t5, 105
    sb t5, 2(t4)
    li t5, 100
    sb t5, 3(t4)
    li t5, 32
    sb t5, 4(t4)
    addi t4, t4, 5
.Lts_pid_copy:
    beqz t2, .Lts_pid_tail
    lbu t5, 0(t3)
    sb t5, 0(t4)
    addi t3, t3, 1
    addi t4, t4, 1
    addi t2, t2, -1
    j .Lts_pid_copy
.Lts_pid_tail:
    li t5, 62
    sb t5, 0(t4)
    ld a0, 8(sp)
    call emo_release         # the digits
    ld a0, 16(sp)
    ld ra, 0(sp)
    addi sp, sp, 32
    j .Lts_done
.Lts_bytes:
    # the interpreter's own display: Bytes[<length>]. The digits and the
    # first concat's answer are pieces the next step reads — both claims
    # end here.
    addi sp, sp, -32         # this arm's own frame — .Lts_done pops only
    sd ra, 0(sp)             #   the entry frame, so restore ours first
    andi a0, a0, -32
    ld a0, 8(a0)
    call emo_i64_to_string
    sd a0, 8(sp)             # the digits, claimed
    la a0, emo_s_bytes_open
    ori a0, a0, 4
    ld a1, 8(sp)
    call emo_string_concat
    sd a0, 16(sp)            # the opening and the digits, claimed
    ld a0, 8(sp)
    call emo_release         # the digits
    la a1, emo_s_bytes_close
    ori a1, a1, 4
    ld a0, 16(sp)
    call emo_string_concat  # the answer, claimed
    sd a0, 8(sp)
    ld a0, 16(sp)
    call emo_release         # the piece the answer replaced
    ld a0, 8(sp)
    ld ra, 0(sp)
    addi sp, sp, 32
    j .Lts_done
.Lts_tuple:
    # the interpreter's own display: (e1, e2, …), the array's join
    addi sp, sp, -32         # this arm's own frame — .Lts_done pops only
    sd ra, 0(sp)             #   the entry frame, so restore ours first
    sd s0, 8(sp)
    andi s0, a0, -32
    la a0, emo_s_lparen
    ori a0, a0, 4
    la a3, emo_s_rparen
    ori a3, a3, 4
    addi a1, s0, 16          # the elements
    ld a2, 8(s0)             # the count
    call emo_join_string
    ld ra, 0(sp)
    ld s0, 8(sp)
    addi sp, sp, 32
    j .Lts_done
.Lts_array:
    # the interpreter's own display: [e1, e2, …]
    addi sp, sp, -48         # this arm's own frame — .Lts_done pops only
    sd ra, 0(sp)             #   the entry frame, so restore ours first
    sd s0, 8(sp)
    sd s1, 16(sp)
    li s1, 0                 # no tagged copy yet
    andi s0, a0, -32
    ld t0, 0(s0)
    bgez t0, 1f              # a raw-numbers array re-enters tagged
    ori a0, a0, 8
    call emo_arr_tagged
    mv s1, a0                # the copy, born claimed
    andi s0, a0, -32
1:
    la a0, emo_s_lbrack
    ori a0, a0, 4
    la a3, emo_s_rbrack
    ori a3, a3, 4
    addi a1, s0, 16          # the elements
    ld a2, 8(s0)             # the count
    call emo_join_string
    sd a0, 24(sp)            # the answer, claimed
    beqz s1, 2f
    mv a0, s1
    call emo_release         # the copy's claim ends with the join
2:  ld a0, 24(sp)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 48
    j .Lts_done
.Lts_builder:
    # ArrayBuilder[e1, e2, …] — the elements live on the backing array,
    # or on the exact array to_array answers a raw-numbers builder (born
    # tagged and claimed, its claim ending with the join)
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)            # the exact array's word
    sd s2, 24(sp)            # the elements' block
    li s1, 0
    andi s0, a0, -32
    ld t0, 24(s0)
    beqz t0, 1f
    ori a0, s0, 22           # the mark is the builder's; the cell's word
    call emo_builder_to_array #  is the display's
    mv s1, a0
    andi s2, a0, -32
    j 2f
1:  ld s2, 16(s0)
    andi s2, s2, -32
2:
    la a0, emo_s_abopen
    ori a0, a0, 4
    la a3, emo_s_rbrack
    ori a3, a3, 4
    ld a2, 8(s0)             # the size
    addi a1, s2, 16          # the elements
    call emo_join_string
    sd a0, 32(sp)            # the answer, claimed
    beqz s1, 3f
    mv a0, s1
    call emo_release         # the exact array's claim ends with the join
3:  ld a0, 32(sp)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 64
    j .Lts_done
.Lts_map:
    # {"k": v, …} — the interpreter's own display: the keys through
    # emo_map_keys (insertion order), each entry composed "key: value"
    # with the Strings quoted and escaped, the value at the entry's
    # +8 (the stride is 24), the whole joined with ", " between the
    # braces. Every piece is a claimed block — the two renderings and
    # the half-built entry release as the walk moves on, the entries,
    # the slots block and the keys array once the join has read them.
    addi sp, sp, -80
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    mv s0, a0               # the map word
    call emo_map_keys
    mv s1, a0               # the keys array, born claimed
    andi t1, a0, -32
    ld s2, 8(t1)            # the count
    addi a0, s2, 1
    call emo_alloc          # the composed entries' slots
    mv s3, a0               # the slots' block head
    addi s4, a0, 16         # the slots' cursor
    li s5, 0                # the index
.Lts_map_walk:
    bge s5, s2, .Lts_map_join
    slli t0, s5, 3
    andi t1, s1, -32
    add t1, t1, 16
    add t1, t1, t0
    ld a0, 0(t1)            # the key
    call emo_kv_string
    sd a0, 56(sp)           # the key's rendering, claimed
    la a0, emo_s_colon_sp
    ori a0, a0, 4
    mv a1, a0
    ld a0, 56(sp)
    call emo_string_concat
    sd a0, 64(sp)           # "key: ", claimed
    ld a0, 56(sp)
    call emo_release        # the key's rendering
    andi t2, s0, -32
    ld t2, 32(t2)           # the entries' raw pointer — the mask rides
    slli t3, s5, 3          #   the word first, the field is not tagged
    slli t4, s5, 4
    add t3, t3, t4
    add t3, t2, t3
    ld a0, 8(t3)            # the value, at the entry's +8
    call emo_kv_string
    sd a0, 56(sp)           # the value's rendering, claimed
    mv a1, a0
    ld a0, 64(sp)
    call emo_string_concat
    sd a0, 0(s4)            # the entry, claimed — the join reads it, the
    ld a0, 64(sp)           #   walk home below frees it
    call emo_release        # "key: "
    ld a0, 56(sp)
    call emo_release        # the value's rendering
    addi s4, s4, 8
    addi s5, s5, 1
    j .Lts_map_walk
.Lts_map_join:
    la a0, emo_s_lbrace
    ori a0, a0, 4
    la a3, emo_s_rbrace
    ori a3, a3, 4
    addi a1, s3, 16         # the composed entries
    mv a2, s2               # the count
    call emo_join_string
    sd a0, 56(sp)           # the answer, claimed
    li s5, 0
.Lts_map_free:
    bge s5, s2, .Lts_map_freed
    slli t0, s5, 3
    add t0, s3, t0
    ld a0, 16(t0)
    call emo_release        # each entry's claim
    addi s5, s5, 1
    j .Lts_map_free
.Lts_map_freed:
    mv a0, s3
    call emo_free_raw       # the slots block never became a tagged value
    mv a0, s1
    call emo_release        # the keys array
    ld a0, 56(sp)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 80
    j .Lts_done
.Lts_instance:
    addi sp, sp, -96
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    sd s6, 56(sp)
    sd s7, 64(sp)
    andi s0, a0, -32
    ld s2, 8(s0)
    la t0, emo_rdepth
    ld s7, 0(t0)
    la t1, emo_rstack
    li t2, 0
.Lri_cyc:
    bge t2, s7, .Lri_push
    slli t3, t2, 3
    add t4, t1, t3
    ld t5, 0(t4)
    beq t5, s0, .Lri_cycle
    addi t2, t2, 1
    j .Lri_cyc
.Lri_cycle:
    la a0, emo_s_cycle
    ori a0, a0, 4
    j .Lri_out
.Lri_push:
    slli t3, s7, 3
    add t4, t1, t3
    sd s0, 0(t4)
    addi t0, s7, 1
    la t1, emo_rdepth
    sd t0, 0(t1)
    ld t0, 0(s0)
    slli t0, t0, 32
    srli t0, t0, 32
    addi s1, t0, -1
    la t0, emo_field_tables
    slli t1, s2, 3
    add t0, t0, t1
    ld s3, 0(t0)
    addi a0, s1, 1
    call emo_alloc
    mv s5, a0
    la t0, emo_struct_names
    slli t1, s2, 4
    add t0, t0, t1
    ld a0, 0(t0)
    ld a1, 8(t0)
    call emo_str_from_bytes
    mv s7, a0
    la t0, emo_class_first
    ld t0, 0(t0)
    blt s2, t0, .Lri_struct_open
    mv a0, s7
    la a1, emo_s_lparen
    ori a1, a1, 4
    call emo_string_concat
    mv s4, a0
    mv a0, s7
    call emo_release
    j .Lri_open_done
.Lri_struct_open:
    la a0, emo_s_hash
    ori a0, a0, 4
    mv a1, s7
    call emo_string_concat
    sd a0, 72(sp)
    mv a0, s7
    call emo_release
    ld a0, 72(sp)
    la a1, emo_s_lparen
    ori a1, a1, 4
    call emo_string_concat
    mv s4, a0
    ld a0, 72(sp)
    call emo_release
.Lri_open_done:
    li s6, 0
.Lri_fields:
    bge s6, s1, .Lri_join
    slli t0, s6, 4
    addi t1, s3, 16
    add t1, t1, t0
    ld a0, 0(t1)
    ld a1, 8(t1)
    call emo_str_from_bytes
    sd a0, 72(sp)
    la a1, emo_s_colon_sp
    ori a1, a1, 4
    ld a0, 72(sp)
    call emo_string_concat
    sd a0, 80(sp)
    ld a0, 72(sp)
    call emo_release
    slli t0, s6, 3
    addi t1, s0, 16
    add t1, t1, t0
    ld a0, 0(t1)
    call emo_kv_string
    sd a0, 72(sp)
    mv a1, a0
    ld a0, 80(sp)
    call emo_string_concat
    slli t0, s6, 3
    addi t1, s5, 16
    add t1, t1, t0
    sd a0, 0(t1)
    ld a0, 80(sp)
    call emo_release
    ld a0, 72(sp)
    call emo_release
    addi s6, s6, 1
    j .Lri_fields
.Lri_join:
    mv a0, s4
    addi a1, s5, 16
    mv a2, s1
    la a3, emo_s_rparen
    ori a3, a3, 4
    call emo_join_string
    sd a0, 72(sp)
    li s6, 0
.Lri_free:
    bge s6, s1, .Lri_freed
    slli t0, s6, 3
    addi t1, s5, 16
    add t1, t1, t0
    ld a0, 0(t1)
    call emo_release
    addi s6, s6, 1
    j .Lri_free
.Lri_freed:
    mv a0, s5
    call emo_free_raw
    mv a0, s4
    call emo_release
    la t0, emo_rdepth
    ld t1, 0(t0)
    addi t1, t1, -1
    sd t1, 0(t0)
    ld a0, 72(sp)
.Lri_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    addi sp, sp, 96
    j .Lts_done
.Lts_imm:
    srli t1, a0, 1
    andi t1, t1, 7
    beqz t1, .Lts_bool
    li t2, 1
    beq t1, t2, .Lts_char
    li t2, 2
    beq t1, t2, .Lts_enum
    li t2, 3
    beq t1, t2, .Lts_byte
    li t2, 4
    beq t1, t2, .Lts_void
    la a0, msg_kind
    la a1, msg_kind_end
    call emo_fail
.Lts_enum:
    srli t0, a0, 4
    la t1, emo_enum_names
    slli t0, t0, 4
    add t1, t1, t0
    ld a0, 0(t1)
    ld a1, 8(t1)
    call emo_str_from_bytes
    j .Lts_done
.Lts_void:
    la a0, emo_s_void
    ori a0, a0, 4
    j .Lts_done
.Lts_byte:
    srli a0, a0, 4
    andi a0, a0, 255
    call emo_i64_to_string
    j .Lts_done
.Lts_bool:
    andi t0, a0, 16
    beqz t0, .Lts_false
    la a0, emo_s_true
    ori a0, a0, 4
    j .Lts_done
.Lts_false:
    la a0, emo_s_false
    ori a0, a0, 4
    j .Lts_done
.Lts_char:
    srli a0, a0, 4
    call emo_char_to_string
    j .Lts_done
.Lts_done:
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_f64_to_string: fa0 = the double; a0 = a String. The rule every
# target shares: an integral value below 1e16 in magnitude is written
# with one decimal place ("2.0", "-0.0"); everything else takes %g —
# six significant digits, trailing fractional zeros trimmed, the
# exponent form below 1e-4 or at 1e6 and above.
#
# The exponent comes from the binary exponent (log10(2) in 12-bit
# fixed point), then a down loop and an up loop against the pow10 table
# settle it. The six digits are y * 10^(5-e) rounded to an integer; the
# product rides as a double-double pair (the table holds each power as
# hi + lo and FMSUB recovers the high product's exact residual), so
# a value close to a half-integer still rounds as %g rounds it, and a
# true tie (a half with nothing after it) rounds to even. Values
# below 1e-300 are first multiplied by 1e300 (the result is still
# normal) and the exponent is offset back.
    .globl emo_f64_to_string
emo_f64_to_string:
    addi sp, sp, -128
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    fmv.x.d t0, fa0
    li t1, 0x7ff0000000000000
    and t2, t0, t1
    beq t2, t1, .Lfs_special
    li t2, 0x7fffffffffffffff
    and t2, t0, t2
    beqz t2, .Lfs_zero
    srli t2, t0, 63
    sd t2, 48(sp)
    # integral and |f| < 1e16?
    fabs.d fa1, fa0
    la t2, emo_f64_1e16
    fld fa2, 0(t2)
    flt.d t2, fa1, fa2
    beqz t2, .Lfs_g6
    fcvt.l.d a0, fa0, rtz
    fcvt.d.l fa2, a0, rtz
    feq.d t2, fa2, fa0
    beqz t2, .Lfs_g6
    # the integer, then ".0" appended to a fresh block; the digits are a
    # claimed block of their own, released once the copy has read them
    call emo_i64_to_string
    andi t0, a0, -32
    ld t1, 8(t0)
    sd t0, 56(sp)
    sd t1, 64(sp)
    addi a0, t1, 2
    call emo_alloc_string
    andi t2, a0, -32
    addi t2, t2, 16
    ld t0, 56(sp)
    ld t1, 64(sp)
    addi t3, t0, 16
.Lfs_int_copy:
    beqz t1, .Lfs_int_dot
    lbu t4, 0(t3)
    sb t4, 0(t2)
    addi t3, t3, 1
    addi t2, t2, 1
    addi t1, t1, -1
    j .Lfs_int_copy
.Lfs_int_dot:
    li t4, 46
    sb t4, 0(t2)
    li t4, 48
    sb t4, 1(t2)
    sd a0, 72(sp)            # the answer rides its claim past the release
    ld a0, 56(sp)
    ori a0, a0, 4
    call emo_release         # the digits
    ld a0, 72(sp)
    j .Lfs_done
.Lfs_special:
    li t2, 0x000fffffffffffff
    and t2, t0, t2
    bnez t2, .Lfs_nan
    bltz t0, .Lfs_neg_inf
    la a0, emo_s_inf
    ori a0, a0, 4
    j .Lfs_done
.Lfs_neg_inf:
    la a0, emo_s_neg_inf
    ori a0, a0, 4
    j .Lfs_done
.Lfs_nan:
    la a0, emo_s_nan
    ori a0, a0, 4
    j .Lfs_done
.Lfs_zero:
    bltz t0, .Lfs_neg_zero
    la a0, emo_s_zero
    ori a0, a0, 4
    j .Lfs_done
.Lfs_neg_zero:
    la a0, emo_s_neg_zero
    ori a0, a0, 4
    j .Lfs_done
.Lfs_g6:
    fabs.d fa0, fa0
    li t0, 0
    sd t0, 72(sp)
    la t0, emo_f64_1e_300
    fld fa1, 0(t0)
    flt.d t0, fa0, fa1
    beqz t0, .Lfs_norm
    la t0, emo_f64_1e300
    fld fa1, 0(t0)
    fmul.d fa0, fa0, fa1
    li t0, -300
    sd t0, 72(sp)
.Lfs_norm:
    fmv.x.d t0, fa0
    srli t0, t0, 52
    andi t0, t0, 0x7ff
    addi t0, t0, -1023
    li t1, 1233
    mul t0, t0, t1
    srai t0, t0, 12
    sd t0, 80(sp)
    # settle the decimal exponent against the table's powers of ten
.Lfs_e_down:
    ld t0, 80(sp)
    li t1, -303
    ble t0, t1, .Lfs_e_up
    addi t2, t0, 303
    slli t2, t2, 3
    la t1, emo_pow10
    add t1, t1, t2
    fld fa1, 0(t1)
    flt.d t2, fa0, fa1
    beqz t2, .Lfs_e_up
    addi t0, t0, -1
    sd t0, 80(sp)
    j .Lfs_e_down
.Lfs_e_up:
    ld t0, 80(sp)
    li t1, 308
    bge t0, t1, .Lfs_scale
    addi t2, t0, 1
    addi t2, t2, 303
    slli t2, t2, 3
    la t1, emo_pow10
    add t1, t1, t2
    fld fa1, 0(t1)
    flt.d t2, fa0, fa1
    bnez t2, .Lfs_scale
    addi t0, t0, 1
    sd t0, 80(sp)
    j .Lfs_e_up
.Lfs_scale:
    ld t0, 80(sp)
    li t1, 5
    sub t2, t1, t0
    addi t2, t2, 303
    slli t2, t2, 3
    la t1, emo_pow10
    add t3, t1, t2
    fld fa1, 0(t3)
    la t1, emo_pow10_lo
    add t3, t1, t2
    fld fa2, 0(t3)
    fmul.d fa3, fa0, fa1
    fmsub.d fa4, fa0, fa1, fa3
    fmul.d fa5, fa0, fa2
    fadd.d fa4, fa4, fa5
    fcvt.l.d s0, fa3, rdn
    fcvt.d.l fa5, s0
    fsub.d fa5, fa3, fa5
    la t1, emo_f64_half
    fld fa6, 0(t1)
    la t1, emo_f64_eps
    fld fa2, 0(t1)
    fsub.d fa7, fa5, fa6
    fabs.d fa7, fa7
    flt.d t0, fa7, fa2
    beqz t0, .Lfs_round_plain
    # A value within a rounding error of a half may still be an exact
    # decimal tie (x = odd * 5^m * 2^(m-1) up to the significand's
    # trailing zeros, with m = e - 5): compare the double's significand
    # against the scaled odd integer and round a true tie to even.
    ld t0, 72(sp)
    bnez t0, .Lfs_tie_sign
    ld t0, 80(sp)
    addi t0, t0, -5
    blez t0, .Lfs_tie_sign
    li t1, 16
    blt t1, t0, .Lfs_tie_sign
    fmv.x.d t1, fa0
    srli t2, t1, 52
    andi t2, t2, 0x7ff
    addi t2, t2, -1075
    li t3, 0x000fffffffffffff
    and t1, t1, t3
    li t3, 0x0010000000000000
    or t1, t1, t3
    addi t2, t2, 1
    sub t2, t0, t2
    bltz t2, .Lfs_tie_sign
    li t3, 52
    blt t3, t2, .Lfs_tie_sign
    srl t3, t1, t2
    li t4, 1
    sll t4, t4, t2
    addi t4, t4, -1
    and t4, t1, t4
    bnez t4, .Lfs_tie_sign
    slli t4, s0, 1
    addi t4, t4, 1
    la t5, emo_pow5
    addi t6, t0, -1
    slli t6, t6, 3
    add t5, t5, t6
    ld t5, 0(t5)
    mul t4, t4, t5
    bne t3, t4, .Lfs_tie_sign
    andi t0, s0, 1
    beqz t0, .Lfs_round_keep
    j .Lfs_round_up
.Lfs_tie_sign:
    flt.d t0, fa6, fa5
    bnez t0, .Lfs_round_up
    flt.d t0, fa5, fa6
    bnez t0, .Lfs_round_keep
    fmv.d.x fa6, x0
    flt.d t0, fa6, fa4
    bnez t0, .Lfs_round_up
    flt.d t0, fa4, fa6
    bnez t0, .Lfs_round_keep
    andi t0, s0, 1
    beqz t0, .Lfs_round_keep
    j .Lfs_round_up
.Lfs_round_plain:
    flt.d t0, fa6, fa5
    beqz t0, .Lfs_round_keep
.Lfs_round_up:
    addi s0, s0, 1
.Lfs_round_keep:
    li t0, 1000000
    bne s0, t0, .Lfs_digits
    li s0, 100000
    ld t0, 80(sp)
    addi t0, t0, 1
    sd t0, 80(sp)
.Lfs_digits:
    addi t1, sp, 101
    li t2, 10
    mv t3, s0
    li t4, 6
.Lfs_digit_loop:
    remu t5, t3, t2
    addi t5, t5, 48
    sb t5, 0(t1)
    divu t3, t3, t2
    addi t1, t1, -1
    addi t4, t4, -1
    bnez t4, .Lfs_digit_loop
    addi s1, sp, 96
    li s2, 6
.Lfs_trim:
    li t0, 1
    ble s2, t0, .Lfs_form
    add t0, s1, s2
    lbu t0, -1(t0)
    li t1, 48
    bne t0, t1, .Lfs_form
    addi s2, s2, -1
    j .Lfs_trim
.Lfs_form:
    ld t0, 80(sp)
    ld t1, 72(sp)
    add t0, t0, t1
    sd t0, 80(sp)
    li t1, -4
    blt t0, t1, .Lfs_sci
    li t1, 6
    bge t0, t1, .Lfs_sci
    j .Lfs_plain
.Lfs_plain:
    addi s3, sp, 104
    ld t0, 48(sp)
    beqz t0, .Lfs_plain_dot
    li t1, 45
    sb t1, 0(s3)
    addi s3, s3, 1
.Lfs_plain_dot:
    ld t0, 80(sp)
    bgez t0, .Lfs_plain_int
    li t1, 48
    sb t1, 0(s3)
    li t1, 46
    sb t1, 1(s3)
    addi s3, s3, 2
    sub t2, x0, t0
    addi t2, t2, -1
.Lfs_plain_zero:
    beqz t2, .Lfs_plain_frac
    li t1, 48
    sb t1, 0(s3)
    addi s3, s3, 1
    addi t2, t2, -1
    j .Lfs_plain_zero
.Lfs_plain_frac:
    mv t2, s2
    mv t3, s1
.Lfs_plain_fcopy:
    beqz t2, .Lfs_emit
    lbu t1, 0(t3)
    sb t1, 0(s3)
    addi t3, t3, 1
    addi s3, s3, 1
    addi t2, t2, -1
    j .Lfs_plain_fcopy
.Lfs_plain_int:
    addi t2, t0, 1
    mv t3, s1
.Lfs_plain_icopy:
    beqz t2, .Lfs_plain_idone
    lbu t1, 0(t3)
    sb t1, 0(s3)
    addi t3, t3, 1
    addi s3, s3, 1
    addi t2, t2, -1
    j .Lfs_plain_icopy
.Lfs_plain_idone:
    addi t2, t0, 1
    sub t2, s2, t2
    blez t2, .Lfs_emit
    li t1, 46
    sb t1, 0(s3)
    addi s3, s3, 1
    add t3, s1, t0
    addi t3, t3, 1
.Lfs_plain_dcopy:
    beqz t2, .Lfs_emit
    lbu t1, 0(t3)
    sb t1, 0(s3)
    addi t3, t3, 1
    addi s3, s3, 1
    addi t2, t2, -1
    j .Lfs_plain_dcopy
.Lfs_sci:
    addi s3, sp, 104
    ld t0, 48(sp)
    beqz t0, .Lfs_sci_head
    li t1, 45
    sb t1, 0(s3)
    addi s3, s3, 1
.Lfs_sci_head:
    lbu t1, 0(s1)
    sb t1, 0(s3)
    addi s3, s3, 1
    li t2, 1
    ble s2, t2, .Lfs_sci_exp
    li t1, 46
    sb t1, 0(s3)
    addi s3, s3, 1
    addi t3, s1, 1
    addi t2, s2, -1
.Lfs_sci_fcopy:
    beqz t2, .Lfs_sci_exp
    lbu t1, 0(t3)
    sb t1, 0(s3)
    addi t3, t3, 1
    addi s3, s3, 1
    addi t2, t2, -1
    j .Lfs_sci_fcopy
.Lfs_sci_exp:
    li t1, 101
    sb t1, 0(s3)
    addi s3, s3, 1
    ld t0, 80(sp)
    bgez t0, .Lfs_sci_plus
    li t1, 45
    sb t1, 0(s3)
    sub t0, x0, t0
    j .Lfs_sci_sign
.Lfs_sci_plus:
    li t1, 43
    sb t1, 0(s3)
.Lfs_sci_sign:
    addi s3, s3, 1
    addi t1, sp, 127
    li t2, 10
    mv t3, t0
    li t4, 0
.Lfs_sci_digit:
    remu t5, t3, t2
    addi t5, t5, 48
    addi t1, t1, -1
    sb t5, 0(t1)
    divu t3, t3, t2
    addi t4, t4, 1
    bnez t3, .Lfs_sci_digit
    li t5, 2
    bge t4, t5, .Lfs_sci_ecopy
    li t5, 48
    addi t1, t1, -1
    sb t5, 0(t1)
    addi t4, t4, 1
.Lfs_sci_ecopy:
    beqz t4, .Lfs_emit
    lbu t5, 0(t1)
    sb t5, 0(s3)
    addi t1, t1, 1
    addi s3, s3, 1
    addi t4, t4, -1
    j .Lfs_sci_ecopy
.Lfs_emit:
    addi t0, sp, 104
    sub t1, s3, t0
    sd t0, 56(sp)
    sd t1, 64(sp)
    mv a0, t1
    call emo_alloc_string
    andi t2, a0, -32
    addi t2, t2, 16
    ld t0, 56(sp)
    ld t1, 64(sp)
.Lfs_emit_copy:
    beqz t1, .Lfs_done
    lbu t3, 0(t0)
    sb t3, 0(t2)
    addi t0, t0, 1
    addi t2, t2, 1
    addi t1, t1, -1
    j .Lfs_emit_copy
.Lfs_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 128
    ret

# emo_println: a0 = any dynamic value; the string form, a newline. The
# line hook goes first where one is parked (the user profile's): a0 =
# the body's start, a1 = its one-past end, and a0 = 1 back when the
# hook said the whole line itself — one gate crossing, the unit the
# wire's reader matches; any other answer is the byte walk below. The
# rendering arrives with a claim: it ends with the line (TOFIX T-14).
    .globl emo_println
emo_println:
    addi sp, sp, -32
    sd ra, 0(sp)
    call emo_to_string
    sd a0, 8(sp)              # the rendering, claimed
    andi a0, a0, -32
    ld a1, 8(a0)
    addi a0, a0, 16
    add a1, a0, a1
    la t0, emo_print_line_hook
    ld t0, 0(t0)
    beqz t0, .Lprintln_walk
    jalr t0
    bnez a0, .Lprintln_out
.Lprintln_walk:
    call emo_print_bytes
    li a0, 10
    call emo_console_emit
.Lprintln_out:
    ld a0, 8(sp)
    call emo_release
    ld ra, 0(sp)
    addi sp, sp, 32
    ret

# ---- The messages ----

    .section .rodata
msg_prefix:
    .ascii "emo runtime: "
msg_prefix_end:
msg_heap:
    .ascii "the value heap is exhausted"
msg_heap_end:
msg_arena:
    .ascii "heap gone in process "
msg_arena_end:
msg_arenas:
    .ascii "no arena left for a new process"
msg_arenas_end:
msg_pool:
    .ascii "identity pool overflow"
msg_pool_end:
msg_blocked:
    .ascii "all processes are blocked; no message will ever arrive"
msg_blocked_end:
msg_procs:
    .ascii "the process table is exhausted"
msg_procs_end:
msg_noproc:
    .ascii "a message was sent to a process that does not exist"
msg_noproc_end:
msg_freecycle:
    .ascii "freelist cycle in emo_alloc's serving walk"
msg_freecycle_end:

msg_alloc0:
    .ascii "a zero-word allocation"
msg_alloc0_end:

msg_mbox:
    .ascii "a process mailbox is full"
msg_mbox_end:
msg_reply:
    .ascii "a service replied with no gate caller waiting"
msg_reply_end:
msg_kind:
    .ascii "cannot convert this value to a string yet"
msg_kind_end:
msg_field:
    .ascii "no such field on this value"
msg_field_end:
msg_method:
    .ascii "no such method on this value"
msg_method_end:
msg_op_add:
    .ascii "operator `+` expects two numbers or two strings, got "
msg_op_add_end:
msg_op_sub:
    .ascii "operator `-` expects two numbers, got "
msg_op_sub_end:
msg_op_mul:
    .ascii "operator `*` expects two numbers, got "
msg_op_mul_end:
msg_op_lt:
    .ascii "operator `<` expects two numbers, got "
msg_op_lt_end:
msg_op_le:
    .ascii "operator `<=` expects two numbers, got "
msg_op_le_end:
msg_op_gt:
    .ascii "operator `>` expects two numbers, got "
msg_op_gt_end:
msg_op_ge:
    .ascii "operator `>=` expects two numbers, got "
msg_op_ge_end:
msg_op_div:
    .ascii "operator `/` expects two numbers, got "
msg_op_div_end:
msg_op_mod:
    .ascii "operator `%` expects two numbers, got "
msg_op_mod_end:
msg_op_band:
    .ascii "operator `&` expects two Int64s or two Bytes, got "
msg_op_band_end:
msg_op_bor:
    .ascii "operator `|` expects two Int64s or two Bytes, got "
msg_op_bor_end:
msg_op_bxor:
    .ascii "operator `^` expects two Int64s or two Bytes, got "
msg_op_bxor_end:
msg_op_shl:
    .ascii "operator `<<` expects two Int64s or two Bytes, got "
msg_op_shl_end:
msg_op_shr:
    .ascii "operator `>>` expects two Int64s or two Bytes, got "
msg_op_shr_end:
msg_div_zero:
    .ascii "division by zero"
msg_div_zero_end:
msg_float_overflow:
    .ascii "float overflow"
msg_float_overflow_end:
msg_from_bits_nan:
    .ascii "from_bits met a NaN payload"
msg_from_bits_nan_end:
msg_shift_neg:
    .ascii "shift count must be non-negative"
msg_shift_neg_end:
msg_op_neg:
    .ascii "operator `-` expects a number, got "
msg_op_neg_end:
msg_op_bnot:
    .ascii "operator `~` expects an Int64, got "
msg_op_bnot_end:
msg_op_not:
    .ascii "operator `!` expects a Bool, got "
msg_op_not_end:
msg_op_bool_and:
    .ascii "operator `&&` expects two Bools, got "
msg_op_bool_and_end:
msg_op_bool_or:
    .ascii "operator `||` expects two Bools, got "
msg_op_bool_or_end:
msg_op_and:
    .ascii " and "
msg_op_and_end:
msg_kind_bool:
    .ascii "Bool"
msg_kind_bool_end:
msg_kind_void:
    .ascii "Void"
msg_kind_void_end:
msg_kind_char:
    .ascii "Char"
msg_kind_char_end:
msg_kind_byte:
    .ascii "Byte"
msg_kind_byte_end:
msg_kind_enum:
    .ascii "an enum member"
msg_kind_enum_end:
msg_kind_int64:
    .ascii "Int64"
msg_kind_int64_end:
msg_kind_float64:
    .ascii "Float64"
msg_kind_float64_end:
msg_kind_string:
    .ascii "String"
msg_kind_string_end:
msg_kind_tuple:
    .ascii "Tuple"
msg_kind_tuple_end:
msg_kind_array:
    .ascii "Array"
msg_kind_array_end:
msg_kind_box:
    .ascii "Box"
msg_kind_box_end:
msg_kind_arrow:
    .ascii "an arrow block"
msg_kind_arrow_end:
msg_kind_instance:
    .ascii "an instance"
msg_kind_instance_end:
msg_kind_atomic:
    .ascii "Atomic"
msg_kind_atomic_end:
msg_kind_pid:
    .ascii "Pid"
msg_kind_pid_end:
msg_kind_bytes:
    .ascii "Bytes"
msg_kind_bytes_end:
msg_kind_builder:
    .ascii "ArrayBuilder"
msg_kind_builder_end:
msg_kind_ref:
    .ascii "Ref"
msg_kind_ref_end:
msg_kind_map:
    .ascii "Map"
msg_kind_map_end:
msg_kind_value:
    .ascii "value"
msg_kind_value_end:
msg_divzero:
    .ascii "division by zero"
msg_divzero_end:
msg_atomic_kind:
    .ascii "an atomic operation on a value of this kind"
msg_atomic_kind_end:
msg_byte_range:
    .ascii "`Byte.from_int64` needs a value in 0-255"
msg_byte_range_end:
msg_substring_range:
    .ascii "`substring` needs a range inside the String"
msg_substring_range_end:
msg_needle_empty:
    .ascii "the needle must not be empty"
msg_needle_empty_end:
msg_bytes_range:
    .ascii "the byte range is outside the Bytes"
msg_bytes_range_end:
msg_builder_range:
    .ascii "the index is outside the ArrayBuilder"
msg_builder_range_end:
msg_builder_mix:
    .ascii "a builder fed raw numbers cannot take a tagged value"
msg_builder_mix_end:

# The runtime's fixed String pieces: static cells in the image's own
# literal-cell shape — [header][byte count][bytes] on a 32-byte line, the
# marker in the height (TOFIX T-14). A render builds no block for a
# bracket, a comma or a boolean, and every claim taken on one is a no-op.
    .balign 32
emo_s_commasp:
    .quad 0x7ffffff000000002
    .quad 2
    .ascii ", "
    .balign 32
emo_s_lparen:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "("
    .balign 32
emo_s_rparen:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii ")"
    .balign 32
emo_s_lbrack:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "["
    .balign 32
emo_s_rbrack:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "]"
    .balign 32
emo_s_lbrace:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "{"
    .balign 32
emo_s_rbrace:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "}"
    .balign 32
emo_s_colon_sp:
    .quad 0x7ffffff000000002
    .quad 2
    .ascii ": "
    .balign 32
emo_s_data_open:
    .quad 0x7ffffff000000002
    .quad 8
    .ascii " (data: "
    .balign 32
emo_s_true:
    .quad 0x7ffffff000000002
    .quad 4
    .ascii "true"
    .balign 32
emo_s_false:
    .quad 0x7ffffff000000002
    .quad 5
    .ascii "false"
    .balign 32
emo_s_void:
    .quad 0x7ffffff000000002
    .quad 4
    .ascii "void"
    .balign 32
emo_s_atomic:
    .quad 0x7ffffff000000002
    .quad 8
    .ascii "<atomic>"
    .balign 32
emo_s_bytes_open:
    .quad 0x7ffffff000000002
    .quad 6
    .ascii "Bytes["
    .balign 32
emo_s_bytes_close:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "]"
    .balign 32
emo_s_abopen:
    .quad 0x7ffffff000000003
    .quad 13
    .ascii "ArrayBuilder["
    .balign 32
emo_s_inf:
    .quad 0x7ffffff000000002
    .quad 3
    .ascii "inf"
    .balign 32
emo_s_neg_inf:
    .quad 0x7ffffff000000002
    .quad 4
    .ascii "-inf"
    .balign 32
emo_s_nan:
    .quad 0x7ffffff000000002
    .quad 3
    .ascii "nan"
    .balign 32
emo_s_zero:
    .quad 0x7ffffff000000002
    .quad 3
    .ascii "0.0"
    .balign 32
emo_s_neg_zero:
    .quad 0x7ffffff000000002
    .quad 4
    .ascii "-0.0"
    .balign 32
emo_s_cycle:
    .quad 0x7ffffff000000002
    .quad 7
    .ascii "<cycle>"
    .balign 32
emo_s_hash:
    .quad 0x7ffffff000000002
    .quad 1
    .ascii "#"
    .balign 32
msg_poke32_range:
    .ascii "`poke32` needs a value in 0-4294967295"
msg_poke32_range_end:
name_to_string:
    .ascii "to_string"
name_to_hex:
    .ascii "to_hex"
name_length:
    .ascii "length"
name_to_sqrt:
    .ascii "sqrt"
name_append:
    .ascii "append"
name_sort:
    .ascii "sort"
name_read:
    .ascii "read"
name_replace:
    .ascii "replace"
name_load:
    .ascii "load"
name_store:
    .ascii "store"
name_exchange:
    .ascii "exchange"
name_compare_exchange:
    .ascii "compare_exchange"
name_fetch_add:
    .ascii "fetch_add"
name_fetch_sub:
    .ascii "fetch_sub"
name_fetch_and:
    .ascii "fetch_and"
name_fetch_or:
    .ascii "fetch_or"
name_fetch_xor:
    .ascii "fetch_xor"

# The Atomic cell's dynamic method table: [name][length][impl], the
# impl taking the psABI registers as emo_dyn_method received them.
    .align 3
emo_atomic_mtbl:
    .quad name_load, 4, emo_atomic_load
    .quad name_store, 5, emo_atomic_store
    .quad name_exchange, 8, emo_atomic_exchange
    .quad name_compare_exchange, 16, emo_atomic_compare_exchange
    .quad name_fetch_add, 9, emo_atomic_fetch_add
    .quad name_fetch_sub, 9, emo_atomic_fetch_sub
    .quad name_fetch_and, 9, emo_atomic_fetch_and
    .quad name_fetch_or, 8, emo_atomic_fetch_or
    .quad name_fetch_xor, 9, emo_atomic_fetch_xor
    .quad name_to_string, 9, emo_to_string
    .quad 0, 0, 0

# ---- Processes: green threads on the boot hart (EmoOS T3.3) ----
#
# The root process runs emo_program on the boot stack; every spawned
# process owns one slot in emo_procs — its saved context, its pid, its
# state word, the scheduler's policy fields, and its bounded mailbox —
# and one stack in emo_pstacks. The discipline is the hosted
# scheduler's: spawn does not yield; send snapshots the message (the
# copy-on-send boundary), wakes a receiver parked on it, and yields the
# sender; receive scans the mailbox oldest-first, dequeues the first
# message its patterns accept, and parks on no match; the root exiting
# ends the program; a switch with nobody runnable is the loud deadlock.
#
# Slot layout (stride 111 words = 888 bytes): 0 the saved sp, 8 the pid,
# 16 the state (0 free, 1 alive, 2 receiving, 3 done, 4 device-wait),
# 24 the mailbox head, 32 the mailbox length, 40 the process's own
# priority, 48 its effective priority, 56 its CPU quota, 64.. the
# 32-word message ring, 320.. the 32-word ring of the priorities the
# messages carry (entry i of each ring belongs to the same message),
# 576 the arena cursor and 584 the arena end (T5.1 — the process's own
# bump heap: the root's is the whole image heap, a child's its run of
# blocks, and emo_alloc charges whoever is running), 592 the count of
# sent messages still queued somewhere — each one pins the sender's
# arena until a receive copies it out — 600 the claimed flag (1 = the
# arena is this process's; 0 = reclaimed to the pool, or never claimed,
# as the root's never is), 608.. the 32-word ring of the senders'
# slots (a gate request posts a 0 there: no sender, nothing pinned),
# 864 the stack block (T5.3 — the base of a 64 KiB block a kernel
# handed emo_user_spawn for the process's stack, given back through
# the block hooks at its death; 0 for the root and for a green process,
# whose stack is its slot's own in emo_pstacks), 872 the space
# word (T6.2 — the physical address of the process's own page table,
# built by the kernel's build hook at the end of emo_user_spawn; 0 for
# the kernel's own table, which is every green process's and the
# root's until the boot pass adopts its own), and 880 the arena's base
# (EmoOS T8.9 — the first block of the run the spawn claimed, the
# address the death walks home from block by block up to the end at
# 584; a kernel's spawn claims a contiguous run of the length the
# kernel parks, the pool and the carve one block). A slot never returns
# to free — a pid is unique for the whole run, so a send to a dead pid
# is dropped, never redirected to a new occupant.
#
# The scheduler's policy (EmoOS T3.4): dispatch is round-robin — the
# run queue is a FIFO ring and emo_schedule pops its head. The priority
# and quota words are present and maintained, read by nothing yet: no
# surface sets a priority, so every one is 0 and the policy below is
# dormant until one does. A child inherits its spawner's own priority
# and quota. A message carries its sender's effective priority, and a
# process's effective priority is the maximum of its own and the
# priorities its queued messages carry — the asynchronous form of
# "the priorities of the processes waiting on it": raised at enqueue
# (the send-time donation), re-formed from the remaining messages at
# dequeue, so it is always a function of the wait graph the slots hold
# and never a stale residue. The quota is the CPU slice budget in
# ticks; the tick (T3.6) consumes it, and 0 is the unassigned value
# until then.
#
# Interrupt safety (T3.6): every function that mutates scheduler state
# — the run queue, the slot words, the cur-slot swap — opens with
# `csrci sstatus, 2` (SIE off) and, on every exit the resumed process
# flows through, closes with `csrsi sstatus, 2`. A timer interrupt
# therefore never lands inside a scheduler region: the trap entry
# hardware-masks interrupts, the ISR's own helpers assume the mask, and
# the one switch made under a mask records the mask in the context
# frame's spare word, which the switch-in restores — a process
# preempted or parked mid-region resumes still masked, and unmasks when
# its own region ends. Helpers called only from masked contexts (the
# run-queue push, the mailbox reads) toggle nothing.

    .section .text

# emo_runq_push: a0 = the slot; appends it to the run-queue ring.
    .globl emo_runq_push
emo_runq_push:
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_runq_len
    ld t1, 0(t0)
    la t2, emo_runq_head
    ld t3, 0(t2)
    add t4, t3, t1
    andi t4, t4, 63
    slli t4, t4, 3
    la t5, emo_runq
    add t4, t4, t5
    sd a0, 0(t4)
    addi t1, t1, 1
    sd t1, 0(t0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_schedule: the caller's slot state and the run queue are already
# set (park = receiving and unqueued; yield = alive and enqueued). This
# saves the current context into the current slot, picks the next
# runnable, and switches. An empty queue is the loud deadlock — a wake
# happens only in a send, whose sender stays runnable, so nobody can
# ever arrive. The region is masked (T3.6); the spare word at 200(sp)
# records the mask for the switch-in, and the pick loads the incoming
# slot's quota into the tick's slice countdown. The pick half is its
# own entry — emo_sched_pick — for the tick's preemption path, which
# arrives with the victim's context already built.
    .globl emo_schedule
emo_schedule:
    csrci sstatus, 2
    addi sp, sp, -208
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    sd s6, 56(sp)
    sd s7, 64(sp)
    sd s8, 72(sp)
    sd s9, 80(sp)
    sd s10, 88(sp)
    sd s11, 96(sp)
    fsd fs0, 104(sp)
    fsd fs1, 112(sp)
    fsd fs2, 120(sp)
    fsd fs3, 128(sp)
    fsd fs4, 136(sp)
    fsd fs5, 144(sp)
    fsd fs6, 152(sp)
    fsd fs7, 160(sp)
    fsd fs8, 168(sp)
    fsd fs9, 176(sp)
    fsd fs10, 184(sp)
    fsd fs11, 192(sp)
    csrr t6, sstatus
    andi t6, t6, 2
    sd t6, 200(sp)
    la t0, emo_cur_slot
    ld t1, 0(t0)
    sd sp, 0(t1)
    .globl emo_sched_pick
emo_sched_pick:
    la t0, emo_cur_slot
    la t2, emo_runq_len
    ld t3, 0(t2)
    beqz t3, emo_deadlock
    la t4, emo_runq_head
    ld t5, 0(t4)
    slli t6, t5, 3
    la a0, emo_runq
    add t6, t6, a0
    ld a1, 0(t6)
    addi t5, t5, 1
    andi t5, t5, 63
    sd t5, 0(t4)
    addi t3, t3, -1
    sd t3, 0(t2)
    sd a1, 0(t0)
    ld t2, 56(a1)
    la t3, emo_slice_left
    sd t2, 0(t3)
    # otherwise the runq was fed a non-slot word, and the loud dump
    # catches it at the feed
    la t2, emo_procs
    sub t2, a1, t2
    li t6, 64
    li t5, 888
    mul t6, t6, t5
    bgeu t2, t6, .Lpick_bad
.Lpick_ok:
    ld t2, 56(a1)
    la t3, emo_slice_left
    sd t2, 0(t3)
    # the address-space switch (EmoOS T6.2): the incoming slot's space
    # word through the resolve hook — the physical root satp should
    # name, or -1 when it already does — and, on a root, the write
    # hook (the satp swap and its fences). Both hooks are zero in every
    # image without per-process spaces, and the whole step is two
    # loads. The switch runs before a register of the incoming process
    # is loaded: the outgoing context's volatile registers are dead at
    # a switch, the frame holds what the resume needs, and satp must
    # be the incoming process's before its first load or fetch. The
    # masked-region discipline covers the call — the pick runs inside
    # the scheduler's region, and the trap shim's entry path is
    # hardware-masked — so no interrupt can land between the resolve
    # and the sret that rides the new table. The slot pointer moves to
    # s1 for the calls: a1 is the caller's to lose, and the resolve is
    # ordinary typed Emo whose own calls spend a1 freely — the outgoing
    # s1 is already in the frame, so the register is dead until the
    # incoming context reloads it.
    mv s1, a1
    la t2, emo_space_hook
    ld t2, 0(t2)
    beqz t2, .Lpick_nospace
    ld a0, 872(s1)
    jalr t2                   # resolve: a0 = the root, or -1 = installed
    bltz a0, .Lpick_nospace
    la t2, emo_space_write_hook
    ld t2, 0(t2)
    beqz t2, .Lpick_nospace
    jalr t2                   # satp follows the process
.Lpick_nospace:
    ld sp, 0(s1)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    ld s8, 72(sp)
    ld s9, 80(sp)
    ld s10, 88(sp)
    ld s11, 96(sp)
    fld fs0, 104(sp)
    fld fs1, 112(sp)
    fld fs2, 120(sp)
    fld fs3, 128(sp)
    fld fs4, 136(sp)
    fld fs5, 144(sp)
    fld fs6, 152(sp)
    fld fs7, 160(sp)
    fld fs8, 168(sp)
    fld fs9, 176(sp)
    fld fs10, 184(sp)
    fld fs11, 192(sp)
    ld t0, 200(sp)
    beqz t0, .Lsched_sie_off
    csrsi sstatus, 2
    j .Lsched_sie_done
.Lsched_sie_off:
    csrci sstatus, 2
.Lsched_sie_done:
    addi sp, sp, 208
    ret
emo_deadlock:
    # nobody runnable: the machine may only wait when the device world
    # can wake someone — a state-4 device-waiter (T3.7). Otherwise the
    # classic loud deadlock: a wake happens only in a send, and no
    # sender exists.
    la t0, emo_procs
    li t1, 0
.Ldl_scan:
    li t2, 64
    bgeu t1, t2, emo_fail_blocked
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 16(t4)
    li t6, 4
    beq t5, t6, .Ldl_idle
    addi t1, t1, 1
    j .Ldl_scan
.Ldl_idle:
    la t0, emo_slice_left
    sd zero, 0(t0)           # the tick's quota step sleeps with the hart
    csrsi sstatus, 2         # the timer and the devices can land
    wfi
    csrci sstatus, 2         # back under the region's mask
    j emo_sched_pick         # the ISR may have queued someone
# emo_diag_dec: a0 = the word; prints it in decimal, every a/t/fa
# register restored on the way out — a probe the scheduler's hot paths
# can call without eating the caller's live state (T18.1's forensics:
# the naked prints ate the pick's a1 and rewrote this bug three ways).
    .globl emo_diag_dec
emo_diag_dec:
    addi sp, sp, -160
    sd ra, 0(sp)
    sd a0, 8(sp)            # the value, across the print
    sd a1, 16(sp)
    sd a2, 24(sp)
    sd a3, 32(sp)
    sd a4, 40(sp)
    sd a5, 48(sp)
    sd a6, 56(sp)
    sd a7, 64(sp)
    sd t0, 72(sp)
    sd t1, 80(sp)
    sd t2, 88(sp)
    sd t3, 96(sp)
    sd t4, 104(sp)
    sd t5, 112(sp)
    sd t6, 120(sp)
    fsd fa0, 128(sp)
    fsd fa1, 136(sp)
    fsd fa2, 144(sp)
    ld a0, 8(sp)
    call emo_print_dec
    ld a1, 16(sp)
    ld a2, 24(sp)
    ld a3, 32(sp)
    ld a4, 40(sp)
    ld a5, 48(sp)
    ld a6, 56(sp)
    ld a7, 64(sp)
    ld t0, 72(sp)
    ld t1, 80(sp)
    ld t2, 88(sp)
    ld t3, 96(sp)
    ld t4, 104(sp)
    ld t5, 112(sp)
    ld t6, 120(sp)
    fld fa0, 128(sp)
    fld fa1, 136(sp)
    fld fa2, 144(sp)
    ld ra, 0(sp)
    addi sp, sp, 160
    ret

# emo_print_dec: a0 = a non-negative integer; its decimal digits ride
# the console, most significant first. Shared across profiles so the
# runtime's own diagnostic helpers link in user and app images too.
    .globl emo_print_dec
emo_print_dec:
    addi sp, sp, -16
    sd ra, 0(sp)
    li t0, 10
    bgeu a0, t0, 1f
    addi a0, a0, 48
    call emo_console_emit
    j 2f
1:
    divu t1, a0, t0
    remu t2, a0, t0
    addi sp, sp, -16
    sd t2, 0(sp)
    mv a0, t1
    call emo_print_dec
    ld t2, 0(sp)
    addi sp, sp, 16
    addi a0, t2, 48
    call emo_console_emit
2:
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

emo_fail_blocked:
    la a0, msg_blocked
    la a1, msg_blocked_end
    call emo_fail

.Lpick_bad:
    # the runq held a non-slot word: dump it and the ring's first
    # entries, then the loud end
    mv a0, a1
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    la t0, emo_runq_head
    ld a0, 0(t0)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    la a0, emo_runq
    ld a0, 0(a0)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    la a0, emo_runq
    ld a0, 8(a0)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    la a0, emo_runq
    ld a0, 16(a0)
    call emo_print_dec
    li a0, 10
    call emo_console_emit
    la a0, msg_blocked
    la a1, msg_blocked_end
    call emo_fail

# emo_sched_tick: the kernel timer ISR's quota step (T3.6). Consumes
# one tick of the running slice and answers a0 = 1 when the slice is
# spent — the ISR then calls emo_sched_preempt with the trap frame —
# and a0 = 0 when the quota is unassigned (0, the dormant case) or
# still counting. Interrupts are already masked at a trap entry; the
# helper allocates nothing and touches nothing the ISR does not own.
    .globl emo_sched_tick
emo_sched_tick:
    la t1, emo_slice_left
    ld t0, 0(t1)
    beqz t0, .Ltick_dormant
    addi t0, t0, -1
    sd t0, 0(t1)
    bnez t0, .Ltick_dormant
    li a0, 1
    ret
.Ltick_dormant:
    li a0, 0
    ret

# emo_sched_preempt: a0 = the trap frame's switch-section base on the
# victim's own stack — the frame the kernel's trap shim laid down, its
# top 208 bytes shaped exactly like the scheduler's context frame. The
# victim's slot takes that base as its saved sp and the resume hook as
# its ra (the frame keeps the interrupted ra below, for the resume
# stub), the victim re-joins the run queue, and the scheduler picks the
# next process — this call never returns to the ISR. Interrupts are
# already masked at a trap entry; nothing here allocates.
    .globl emo_sched_preempt
emo_sched_preempt:
    la t0, emo_cur_slot
    ld t0, 0(t0)
    sd a0, 0(t0)
    ld t1, emo_trap_resume_hook
    sd t1, 0(a0)
    mv a0, t0
    call emo_runq_push
    j emo_sched_pick

# emo_yield: the current process re-joins the run queue and gives the
# hart away; it resumes here when the scheduler picks it again. The
# region is masked; the resume unmask is this function's own exit.
    .globl emo_yield
emo_yield:
    csrci sstatus, 2
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_cur_slot
    ld a0, 0(t0)
    call emo_runq_push
    call emo_schedule
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_park_receive: a0 = the count the receive site's scan last read —
# the scan index itself, which reaches the park only when it has met
# that count. The current process waits for its mailbox; it leaves the
# run queue, so only a send can put it back. Masked (T3.6); the switch
# away records the mask, and the wake resumes through this call's own
# exit — the unmask before the ret, so the scan the receive site runs
# next is unmasked, as the ISR expects. The send-send window (T8.20)
# closes here: a send enqueues masked and deliberately leaves a word
# for a running target without a wake, so a send landing between the
# scan's last count read and this park's mask would park the receiver
# on a word already queued, nobody left to wake it. Under the mask the
# mailbox's length is read once more: grown past the scan's count, the
# word landed in that window and the call simply returns — no park,
# the receive site's scan restarts and the word is examined; equal,
# nothing landed since the read (the mask runs on through the state
# write, so no producer can slip past this check) and the words queued
# are the scan's own rejects — the selective receive's honest sleep,
# waiting for one its patterns accept. The compare is what a tick
# sweep of state 2 could never be: the parked count is the scanner's
# own, so a state-2 slot's mailbox holds only words its scan saw, and
# every word that lands after the park wakes its sleeper the same
# masked breath.
    .globl emo_park_receive
emo_park_receive:
    csrci sstatus, 2
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_cur_slot
    ld t1, 0(t0)
    ld t3, 32(t1)               # the mailbox's length, now; the scan's
                                #   own count is a0
    bltu a0, t3, .Lparkr_live   # grown past the scan: a word landed in
                                #   the window — no park, the scan
                                #   restarts onto it
    li t2, 2
    sd t2, 16(t1)
    call emo_schedule
.Lparkr_live:
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_park_console: the device-wait park (T3.7) — `device_wait` in the
# kernel's surface. The state is 4, a state only the device world
# wakes: the ISR's emo_sched_wake_console finds a 4, flips it to 1, and
# pushes the slot. A send does not wake a 4 — a request arriving while
# the driver sleeps just queues in its mailbox for the next pump — so
# the resume is exactly this call's return, no rescan, the mask
# discipline identical to the receive park's.
    .globl emo_park_console
emo_park_console:
    csrci sstatus, 2
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_cur_slot
    ld t1, 0(t0)
    li t2, 4
    sd t2, 16(t1)
    call emo_schedule
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_kernel_post: `gate_post` in the kernel's surface (EmoOS T8.11) —
# a0 = the service's raw pid, a1 = the request word; emo_gate_post's
# post from process context, interrupts masked around the mailbox.
    .globl emo_kernel_post
emo_kernel_post:
    csrci sstatus, 2
    addi sp, sp, -16
    sd ra, 0(sp)
    call emo_gate_post
    ld ra, 0(sp)
    addi sp, sp, 16
    csrsi sstatus, 2
    ret

# emo_device_wake: `device_wake` in the kernel's surface (EmoOS
# T8.11) — the ISR's wake from process context, interrupts masked
# around the run queue's touch as the park masks its own.
    .globl emo_device_wake
emo_device_wake:
    csrci sstatus, 2
    addi sp, sp, -16
    sd ra, 0(sp)
    call emo_sched_wake_console
    ld ra, 0(sp)
    addi sp, sp, 16
    csrsi sstatus, 2
    ret

# emo_sched_wake_console: the ISR's wake for the device-wait park —
# every state-4 slot becomes alive and re-joins the run queue (EmoOS
# T8.11: the keyboard's merge and the pointer's driver both park on
# the device world, and a line's wake reaches them both; a waiter the
# event was not for re-checks its own queue and parks again, so a
# broadcast costs a spurious pass and loses nothing — the first-only
# wake left the second sleeper to starve). Called from a trap
# (interrupts hardware-masked); scans the 64 slots; a park that already
# ended (state not 4) is simply not found, and the byte the ISR
# enqueued waits in the ring.
# emo_sched_wake_input: the device world's second wake (emo-desktop
# A11.2) — the input service whose held reads wait on the stream's news
# parks at the receive (state 2, a park the device lines alone would
# never reach): a device event is exactly the news its judgment waits
# for, so the ISR wakes that one slot beside the device-waiters. The
# service's pid rides the cell the gate routes by; a zero cell (the
# service dead between instances) or a slot at any other state is
# simply not found. The cell is read through the kernel's **high
# alias**: the trap shim does not switch the table, so an interrupt
# landing while a process's own table is live must reach kernel memory
# by the half every table maps (2026-11-12, A25.3's boot-2 trap: the
# low window's identity was mapped only by the kernel's own root, and
# a tick arriving while the boot pass ran died of it).
    .globl emo_sched_wake_input
emo_sched_wake_input:
    addi sp, sp, -16
    sd ra, 0(sp)
    li t0, -272612972056      # koff + 0x870029e8: the input service's
                              #   pid cell, the high alias every table
                              #   maps
    ld a0, 0(t0)
    beqz a0, .Lwakei_none
    la t0, emo_procs
    li t1, 0
.Lwakei_scan:
    li t2, 64
    bgeu t1, t2, .Lwakei_none
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 8(t4)
    bne t5, a0, .Lwakei_next
    ld t5, 16(t4)
    li t6, 2
    bne t5, t6, .Lwakei_none
    li t5, 1
    sd t5, 16(t4)            # alive: the held reads' judgment runs
    mv a0, t4
    call emo_runq_push
    j .Lwakei_none
.Lwakei_next:
    addi t1, t1, 1
    j .Lwakei_scan
.Lwakei_none:
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

    .globl emo_sched_wake_console
emo_sched_wake_console:
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_procs
    li t1, 0
.Lwake_scan:
    li t2, 64
    bgeu t1, t2, .Lwake_none
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 16(t4)
    li t6, 4
    bne t5, t6, .Lwake_next
    li t5, 1
    sd t5, 16(t4)            # alive
    mv a0, t4
    addi sp, sp, -16
    sd t1, 0(sp)
    call emo_runq_push
    ld t1, 0(sp)
    addi sp, sp, 16
    la t0, emo_procs
.Lwake_next:
    addi t1, t1, 1
    j .Lwake_scan
.Lwake_none:
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_arena_reap: a0 = the slot. A done process gives its memory back
# (T5.2/T5.3): its stack block first — a kernel handed it through
# emo_user_spawn and takes it back through the give hook; nothing pins a
# stack, so it goes the moment the process is done — then its arena,
# when nothing pins it: the arena still claimed, and no message it sent
# still waiting in a mailbox — each queued snapshot holds the count
# above zero until its receiver has copied the message out. The arena
# goes back where it came from: the kernel's frame allocator when the
# give hook is parked, the runtime's own pool otherwise, the walk home
# block by block from the base the spawn wrote at 880 up to the end at
# 584 (T8.9 — a kernel's run gives a block at a time, the give's
# strictness per block; the pool and the carve serve one-block arenas,
# the walk's first and only iteration). A live process,
# a root (never claimed), and an already-reclaimed arena all simply
# return. The callers run masked; the hooks are typed Emo, so the frame
# holds what must survive them.
    .globl emo_arena_reap
emo_arena_reap:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd a0, 8(sp)                # the slot survives the hook calls
    ld t0, 16(a0)
    li t1, 3
    bne t0, t1, .Lreap_done     # only a done process reclaims
    # the image's run (emo-desktop A11.1): an exec's child's image goes
    # home through the kernel's own hook — the pid's image cell names
    # the record, the record the run — before the stack and the arena,
    # whose gives the same done state promises. One load where no hook
    # is parked. The record's private handoff page parks the physical
    # end of the spawn's arena run at +0x78 (space.build's write); a
    # forked Emo child's slot may instead carry the copied parent's
    # arena domain (the logical addresses its table maps the run at),
    # so the physical end is kept before the hook clears the record.
    sd zero, 32(sp)
    la t0, emo_image_give_hook
    ld t0, 0(t0)
    beqz t0, .Lreap_noimg
    ld t1, 8(a0)                # the pid
    li t2, 256
    bgeu t1, t2, .Lreap_img_note
    li t2, 0xFFFFFFC08700C000   # the exec page, the map's own alias
    slli t1, t1, 3
    add t2, t2, t1
    ld t1, 0(t2)                # the record, or 0
    beqz t1, .Lreap_img_note
    ld t1, 224(t1)              # its private handoff page
    beqz t1, .Lreap_img_note
    ld t1, 120(t1)              # the run's physical end (page_end_value)
    sd t1, 32(sp)
.Lreap_img_note:
    jalr t0                     # a0 = the slot, the kernel's def reads it
    ld a0, 8(sp)
.Lreap_noimg:
    ld t0, 864(a0)
    beqz t0, .Lreap_arena       # no stack block: a green process, or the root
    la t1, emo_block_give_hook
    ld t1, 0(t1)
    beqz t1, .Lreap_arena       # no kernel allocator to take it back
    sd zero, 864(a0)
    mv a0, t0
    jalr t1                     # the kernel's give: the stack block goes home
    ld a0, 8(sp)
.Lreap_arena:
    ld t0, 600(a0)
    beqz t0, .Lreap_done        # nothing claimed: the root, or taken back
    ld t0, 592(a0)
    bnez t0, .Lreap_done        # a queued message still pins the arena
    ld t1, 880(a0)              # the arena's base — the walk starts here
    ld t2, 32(sp)
    bnez t2, .Lreap_endok       # the page's physical end, when it stood
    ld t2, 584(a0)              # and ends at the arena's end
.Lreap_endok:
    sd zero, 600(a0)            # claimed no more
    la t3, emo_block_give_hook
    ld t3, 0(t3)
    beqz t3, .Lreap_pool
.Lreap_give:
    bgeu t1, t2, .Lreap_done    # the run is home
    sd t1, 16(sp)               # the walk survives the hook call
    sd t2, 24(sp)
    mv a0, t1
    jalr t3                     # the kernel's give: one block goes home
    la t3, emo_block_give_hook
    ld t3, 0(t3)                # the hook again — the give owns its t-registers
    ld t1, 16(sp)
    ld t2, 24(sp)
    ld a0, 8(sp)
    li t4, 65536
    add t1, t1, t4
    j .Lreap_give
.Lreap_pool:
    la t3, emo_arena_pool
.Lreap_push:
    bgeu t1, t2, .Lreap_done    # the run is pooled
    sd t1, 16(sp)
    sd t2, 24(sp)
    ld t4, 0(t3)
    sd t4, 0(t1)                # the block's first word becomes the link
    sd t1, 0(t3)                # and the block the pool's head
    ld t1, 16(sp)
    ld t2, 24(sp)
    li t4, 65536
    add t1, t1, t4
    j .Lreap_push
.Lreap_done:
    ld ra, 0(sp)
    addi sp, sp, 48
    ret

# emo_process_done: the entry thunk's return address — a spawned
# process that falls off its body lands here and never comes back. The
# root never does: its return goes to the boot stub, and the program
# ends with it, the hosted semantics.
    .globl emo_process_done
emo_process_done:
    csrci sstatus, 2
    la t0, emo_cur_slot
    ld t1, 0(t0)
    li t2, 3
    sd t2, 16(t1)
    la t3, emo_death_hook
    ld t3, 0(t3)
    beqz t3, .Ldone_reap
    ld a0, 8(t1)                # the dead pid, to the kernel's notice (T7.2)
    jalr t3
    la t0, emo_cur_slot
    ld t1, 0(t0)
.Ldone_reap:
    mv a0, t1
    call emo_arena_reap         # nothing queued: the arena goes home now
    j emo_schedule

# emo_spawn: a0 = the entry thunk, a1 = the argument count, a2 = the
# arguments (tagged words, copied into the child's fresh stack). The
# child's first schedule "returns" into the thunk; the thunk jumps to
# the body with ra = emo_process_done, so a returning body ends the
# process. Answers the child's Pid.
    .globl emo_spawn
emo_spawn:
    csrci sstatus, 2
    addi sp, sp, -56
    sd ra, 0(sp)
    sd a0, 8(sp)            # the entry thunk
    sd a1, 16(sp)           # the argument count
    sd a2, 24(sp)           # the arguments
    # a free slot: state 0, never reused once used
    la t0, emo_procs
    li t1, 0
    li t2, 64
.Lspawn_scan:
    bgeu t1, t2, .Lspawn_exhausted
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 16(t4)
    beqz t5, .Lspawn_found
    addi t1, t1, 1
    j .Lspawn_scan
.Lspawn_exhausted:
    la a0, msg_procs
    la a1, msg_procs_end
    call emo_fail
.Lspawn_noarena:
    la a0, msg_arenas
    la a1, msg_arenas_end
    call emo_fail
.Lspawn_found:
    mv t3, t4               # the slot; t3 keeps it through the bookkeeping
    la t5, emo_pid_counter
    ld t6, 0(t5)
    addi t6, t6, 1
    sd t6, 0(t5)
    sd t6, 8(t3)            # the slot's pid
    sd t6, 32(sp)           # it must survive the helper calls below
    li t5, 1
    sd t5, 16(t3)           # alive
    # the policy fields: the child inherits the spawner's own priority
    # and quota, and its effective priority starts at its own — its
    # mailbox is empty
    la t4, emo_cur_slot
    ld t4, 0(t4)
    ld t0, 40(t4)
    sd t0, 40(t3)
    sd t0, 48(t3)
    ld t0, 56(t4)
    sd t0, 56(t3)
    # the child's arena (T5.1/T5.2/T5.3, the run of T8.9): when the
    # kernel's arena hook is parked, the run is its — one take answers
    # the base of a contiguous run of the length the kernel parks in
    # emo_arena_run_len, 0 that no run sits free. Otherwise a block
    # comes from the runtime's own pool first — a dead process's arena,
    # returned on death — and a fresh 64 KiB carve from the root's
    # arena top only when the pool is empty. The root's cursor never
    # moves and its end closes above the carve, so the root can never
    # allocate into a child's arena, and a child's exhaustion is its
    # own. The remainder gone is the machine's loud end, the process
    # table's ceiling in memory. The call clobbers every t-register and
    # a-register, so the slot and its index sit out on the frame; (t1 —
    # the slot index the stack build reads below — is not touched by
    # the pool-and-carve path).
    la t4, emo_arena_take_hook
    ld t4, 0(t4)
    beqz t4, .Lspawn_pool
    la t5, emo_arena_run_len
    ld a0, 0(t5)            # the run's length, the kernel's parked decision
    sd t1, 40(sp)           # the slot index and the slot survive the call
    sd t3, 48(sp)
    jalr t4                 # the kernel's run take: a0 = the run's base
    ld t1, 40(sp)
    ld t3, 48(sp)
    beqz a0, .Lspawn_noarena
    la t5, emo_arena_run_len
    ld t6, 0(t5)
    slli t6, t6, 16         # the length in blocks, times the 64 KiB block
    add t2, a0, t6
    sd a0, 576(t3)          # the child allocates from the run
    sd t2, 584(t3)
    sd a0, 880(t3)          # the run's base — the death walks it home
    sd zero, -8(t2)         # the arena's freelist head starts empty
    j .Lspawn_arena_taken
.Lspawn_pool:
    la t4, emo_arena_pool
    ld t0, 0(t4)            # the pool's head
    beqz t0, .Lspawn_carve
    ld t5, 0(t0)            # the next block
    sd t5, 0(t4)            # pop
    li t6, 65536
    add t2, t0, t6
    sd t0, 576(t3)          # the child allocates from the block
    sd t2, 584(t3)
    sd t0, 880(t3)          # the block's base — the death walks it home
    sd zero, -8(t2)         # the block's old freelist head is garbage now
    j .Lspawn_arena_taken
.Lspawn_carve:
    la t4, emo_procs
    ld t0, 576(t4)          # the root's arena cursor
    ld t5, 584(t4)          # and its end
    li t6, 65536
    sub t2, t5, t6          # the carve: the arena's top 64 KiB
    bgeu t0, t2, .Lspawn_noarena
    ld t6, -8(t5)           # the root's freelist head, down out of the
    sd t6, -8(t2)           #   carved range before the child's arena owns
    sd zero, -8(t5)         #   its top word — the child's head starts empty
    sd t2, 584(t4)          # the root's end closes above the carve
    sd t2, 576(t3)          # the child allocates from the carve's base
    sd t5, 584(t3)          # to the end the root gave up
    sd t2, 880(t3)          # the carve's base — the death walks it home
.Lspawn_arena_taken:
    li t5, 1
    sd t5, 600(t3)          # the arena is claimed — reclaimed on death
    sd zero, 592(t3)        # and nothing it sends is outstanding yet
    sd zero, 864(t3)        # a green process's stack is its slot's own (T5.3)
    # the child's stack: one switch-shaped frame whose ra is the entry
    # thunk, the arguments just above it. The spare word records the
    # mask state the switch-in restores: the child is born outside any
    # scheduler region — its body's own send/receive/spawn calls open
    # and close their own — so it starts with interrupts enabled.
    addi t5, t1, 1
    slli t5, t5, 16
    la t6, emo_pstacks
    add t5, t5, t6
    addi t4, t5, -208
    ld t0, 8(sp)
    sd t0, 0(t4)            # ra = the entry thunk
    li t0, 1
    sd t0, 200(t4)          # the spare word: SIE on at the first dispatch
    sd t4, 0(t3)            # the slot's saved sp
    # copy the arguments; each keeps the child's claim — the words live
    # in the spawner's arena, and the child borrows them for its whole
    # run (the claims ride the copies, never released)
    ld t0, 16(sp)           # argc
    ld t1, 24(sp)           # src
    mv t2, t5               # dst
    beqz t0, .Lspawn_copied
    addi sp, sp, -32        # the loop's state rides the call below
    sd s1, 0(sp)
    sd s2, 8(sp)
    sd s3, 16(sp)
    mv s1, t1
    mv s2, t2
    mv s3, t0
.Lspawn_copy:
    beqz s3, .Lspawn_copy_done
    ld a0, 0(s1)
    call emo_retain
    sd a0, 0(s2)
    addi s3, s3, -1
    addi s1, s1, 8
    addi s2, s2, 8
    j .Lspawn_copy
.Lspawn_copy_done:
    ld s1, 0(sp)
    ld s2, 8(sp)
    ld s3, 16(sp)
    addi sp, sp, 32
.Lspawn_copied:
    mv a0, t3
    call emo_runq_push
    # the answer: [header][pid], the pointer tagged kind 9
    li a0, 1
    call emo_alloc
    ld t2, 0(a0)
    li t4, 1
    slli t4, t4, 32
    or t2, t2, t4
    sd t2, 0(a0)
    ld t1, 32(sp)
    sd t1, 8(a0)
    ori a0, a0, 18
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 56
    ret

# emo_send: a0 = the target's Pid word, a1 = the message. The message
# snapshots at the boundary (the copy-on-send rule; an Atomic shares
# its cell), a full mailbox or an unknown pid is loud, the message
# carries the sender's effective priority and donates it to the target,
# a receiver gets woken, and the sender yields — a send never runs on
# into the next statement, the hosted discipline.
    .globl emo_send
emo_send:
    csrci sstatus, 2
    addi sp, sp, -48
    sd ra, 0(sp)
    sd a0, 8(sp)            # the target word
    sd a1, 16(sp)           # the message word
    andi t0, a0, -32
    ld t0, 8(t0)            # the pid number
    la t1, emo_procs
    li t2, 0
    li t3, 64
.Lsend_scan:
    bgeu t2, t3, .Lsend_noproc
    li t4, 888
    mul t5, t2, t4
    add t5, t1, t5
    ld t6, 8(t5)
    beq t6, t0, .Lsend_found
    addi t2, t2, 1
    j .Lsend_scan
.Lsend_noproc:
    la a0, msg_noproc
    la a1, msg_noproc_end
    call emo_fail
.Lsend_found:
    sd t5, 24(sp)           # the target slot
    ld t5, 16(t5)
    li t6, 3
    beq t5, t6, .Lsend_drop
    # snapshot the message at the boundary
    ld a0, 16(sp)
    call emo_copy_deep
    call emo_retain         # the ring's claim: on the copy, and on the
                            #   very word when the snapshot shares it —
                            #   the statement boundary's drain must never
                            #   free a queued message under the pool
    sd a0, 32(sp)           # the copy
    ld t4, 24(sp)           # the target slot
    # into the target's mailbox: 32 entries, oldest first — the message
    # word in one ring, the priority it carries in the other
    ld t0, 24(t4)           # head
    ld t1, 32(t4)           # length
    li t2, 32
    bge t1, t2, .Lsend_full
    add t3, t0, t1
    andi t3, t3, 31         # the entry
    slli t3, t3, 3
    addi t6, t3, 64
    add t6, t4, t6
    ld t5, 32(sp)
    sd t5, 0(t6)            # the message
    la t5, emo_cur_slot
    ld t5, 0(t5)
    ld t5, 48(t5)           # the sender's effective priority
    addi t6, t3, 320
    add t6, t4, t6
    sd t5, 0(t6)            # rides with the message
    addi t1, t1, 1
    sd t1, 32(t4)
    # the sender rides too (T5.2): its slot in the third ring, and its
    # count of queued messages grows — the snapshot lives in the
    # sender's arena and pins it there until the receive copies the
    # message into its own heap and the remove lets the pin go
    la t5, emo_cur_slot
    ld t5, 0(t5)
    addi t6, t3, 608
    add t6, t4, t6
    sd t5, 0(t6)            # the sender's slot
    ld t6, 592(t5)
    addi t6, t6, 1
    sd t6, 592(t5)
    ld t5, 48(t5)           # the sender's effective priority, again for
                            # the donation below
    # the donation: the target's effective priority rises to the
    # sender's when the sender outranks it
    ld t6, 48(t4)
    bge t6, t5, .Lsend_wake
    sd t5, 48(t4)
.Lsend_wake:
    # wake a receiver; a live-but-running target needs nothing — its
    #   park re-checks the mailbox's length under the mask (T8.20), so
    #   a word left here is picked up at the park, never slept on
    ld t5, 16(t4)
    li t6, 2
    bne t5, t6, .Lsend_drop
    li t5, 1
    sd t5, 16(t4)
    mv a0, t4
    call emo_runq_push
.Lsend_drop:
    # the yield: this process re-joins the run queue and the scheduler
    # switches away — the call returns when the process is next
    # scheduled, with its own frame still beneath the restored one
    la t0, emo_cur_slot
    ld a0, 0(t0)
    call emo_runq_push
    call emo_schedule
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 48
    ret
.Lsend_full:
    la a0, msg_mbox
    la a1, msg_mbox_end
    call emo_fail

# The mailbox reads, on the current slot's rings. [0] is the oldest.
    .globl emo_mb_count
emo_mb_count:
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld a0, 32(t0)
    ret

    .globl emo_mb_at
emo_mb_at:                      # a0 = the scan index; a0 = the word
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld t1, 24(t0)
    add t1, t1, a0
    andi t1, t1, 31
    slli t1, t1, 3
    addi t1, t1, 64
    add t0, t0, t1
    ld a0, 0(t0)
    ret

# emo_mb_remove: a0 = the scan index; the message leaves all three
# rings — the entries after it shift down together — and the effective
# priority re-forms from what remains: the process's own, or the
# highest priority a queued message still carries. Then the sender's
# pin lets go (T5.2): the receive site copied the message into this
# process's own heap before calling here, so the sender's count of
# queued messages drops, and a sender already done whose last queued
# message this was returns its arena to the pool. A gate request's
# sender word is 0: nothing pinned, nothing to unpin. Masked: the
# sender's count and the pool are shared words.
    .globl emo_mb_remove
emo_mb_remove:
    csrci sstatus, 2
    addi sp, sp, -48
    sd ra, 0(sp)
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld t1, 24(t0)
    add t1, t1, a0
    andi t1, t1, 31             # the position being removed
    slli a1, t1, 3
    add a1, t0, a1
    ld a1, 608(a1)
    sd a1, 8(sp)                # the removed message's sender slot
    sd a0, 16(sp)               # the scan index, across the release
    sd t1, 24(sp)               # the removed position, across the release
    # the snapshot's walk home (T18.1): the ring word's claim drops
    # through the sender's own arena — the receive copied out before
    # this remove, so the ring held the only claim, and a value kind
    # walks its holdings into the sender's freelist. A raw gate request
    # (no sender) has no claim to drop; a shared Atomic was never
    # claimed, so the pin logic below is untouched.
    beqz a1, .Lmb_rm_home
    slli t2, t1, 3
    add t2, t0, t2
    ld a0, 64(t2)               # the removed message's word
    call emo_release_in         # a1 still names the sender's slot
.Lmb_rm_home:
    ld a0, 16(sp)               # the scan index back
    la t0, emo_cur_slot
    ld t0, 0(t0)                # the release spent the temps
    ld t1, 24(sp)               # the removed position back
    ld t3, 32(t0)               # the length, the shift loop's bound
    mv t2, a0                   # the scan index, into the shift loop
.Lmb_rm_loop:
    addi t4, t3, -1
    bgeu t2, t4, .Lmb_rm_done
    addi t5, t1, 1
    andi t5, t5, 31             # the position after it
    slli a1, t5, 3
    add a1, t0, a1
    ld a2, 64(a1)               # the next message
    ld a3, 320(a1)              # the priority it carries
    ld a4, 608(a1)              # and its sender
    slli a1, t1, 3
    add a1, t0, a1
    sd a2, 64(a1)               # all three move down one
    sd a3, 320(a1)
    sd a4, 608(a1)
    mv t1, t5
    addi t2, t2, 1
    j .Lmb_rm_loop
.Lmb_rm_done:
    ld t3, 32(t0)
    addi t3, t3, -1
    sd t3, 32(t0)
    ld t4, 40(t0)               # the floor: the process's own priority
    beqz t3, .Lmb_rm_eff
    ld t1, 24(t0)               # head
    mv t2, t3                   # the remaining messages, newest down
.Lmb_rm_scan:
    addi t2, t2, -1
    add a1, t1, t2
    andi a1, a1, 31
    slli a1, a1, 3
    add a1, t0, a1
    ld a2, 320(a1)
    bge t4, a2, .Lmb_rm_next
    mv t4, a2
.Lmb_rm_next:
    bnez t2, .Lmb_rm_scan
.Lmb_rm_eff:
    sd t4, 48(t0)
    ld a0, 8(sp)
    beqz a0, .Lmb_rm_ret        # a gate request: no sender to unpin
    la t0, emo_copy_shared
    ld t1, 0(t0)
    bnez t1, .Lmb_rm_ret        # an Atomic crossed shared: the sender's
                                # arena stays pinned under it, for good
    ld t0, 592(a0)
    addi t0, t0, -1
    sd t0, 592(a0)              # one queued message fewer
    call emo_arena_reap         # a done sender with nothing left queued
.Lmb_rm_ret:
    ld ra, 0(sp)
    addi sp, sp, 48
    csrsi sstatus, 2
    ret

# ---- The gate's service side (EmoOS T4.4) ----
#
# Three helpers the kernel's services and trap shim share. The gate
# (typed Emo, inside the trap) validates a syscall and picks the verb;
# the shim posts the request to the service process and parks the
# caller — the trap frame IS the caller's context, the answer lands in
# its a0 slot, and the resume is the trap resume the frame already
# carries. All three are raw in, raw out; the mask discipline is the
# scheduler's own.

# emo_pid_num: a0 = a Pid word; a0 = the pid number.
    .globl emo_pid_num
emo_pid_num:
    andi a0, a0, -32
    ld a0, 8(a0)
    ret

# emo_pid_at: a0 = the pid number; a0 = the Pid word (emo-desktop
# A11.1) — the conversion's other half. A service that becomes a client
# of another reads the cell that names it and boxes the number into the
# Pid the send takes; the box is self_pid's own shape, one payload word
# on the caller's arena.
    .globl emo_pid_at
emo_pid_at:
    addi sp, sp, -16
    sd ra, 0(sp)
    mv a1, a0                  # the number rides emo_alloc untouched
    li a0, 1
    call emo_alloc
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)
    sd a1, 8(a0)
    ori a0, a0, 18
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_gate_post: a0 = the service's raw pid, a1 = the request word —
# the op shifted left 32, the caller's pid number beside it. The
# service reads the op out of the word's height (op << 32; a plain pid
# never reaches it) and answers by the pid in the low half. The caller
# — inside the trap — neither yields nor unmarks: the park that follows
# is the shim's. A service that is not receiving (it has not reached
# its loop, or is mid-request) simply finds the request queued on its
# next receive.
    .globl emo_gate_post
emo_gate_post:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    la t0, emo_procs
    li t1, 0
    li t2, 64
.Lgp_scan:
    bgeu t1, t2, .Lgp_fail
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 8(t4)
    beq t5, a0, .Lgp_found
    addi t1, t1, 1
    j .Lgp_scan
.Lgp_fail:
    la a0, msg_noproc
    la a1, msg_noproc_end
    call emo_fail
.Lgp_found:
    sd t4, 24(sp)               # the service's slot
    ld a0, 16(sp)               # the raw op word
    ld t4, 24(sp)
    ld t0, 24(t4)               # head
    ld t1, 32(t4)               # length
    li t2, 32
    bge t1, t2, .Lgp_full
    add t3, t0, t1
    andi t3, t3, 31
    slli t3, t3, 3
    addi t6, t3, 64
    add t6, t4, t6
    sd a0, 0(t6)                # the request
    la t5, emo_cur_slot
    ld t5, 0(t5)
    ld t5, 48(t5)               # the caller's effective priority rides it
    addi t6, t3, 320
    add t6, t4, t6
    sd t5, 0(t6)
    addi t6, t3, 608
    add t6, t4, t6
    sd zero, 0(t6)              # a gate request has no sender (T5.2):
                                # nothing pinned, nothing to unpin
    addi t1, t1, 1
    sd t1, 32(t4)
    ld t5, 16(t4)
    li t6, 2
    beq t5, t6, .Lgp_wake
    li t6, 4
    bne t5, t6, .Lgp_done
.Lgp_wake:
    li t5, 1
    sd t5, 16(t4)               # the service wakes — a request reaching a
                                # service parked on its device world is
                                # the wake its held reads wait for
                                # (the input service's hold cells,
                                # emo-desktop A11.2)
    mv a0, t4
    call emo_runq_push
.Lgp_done:
    ld ra, 0(sp)
    addi sp, sp, 32
    ret
.Lgp_full:
    # TEMPORARY DIAG T18.4-followup: the full mailbox's owner — the
    # service's raw pid the post named — printed before the loud death
    call emo_print_dec
    li a0, 10
    call emo_console_emit
    la a0, msg_mbox
    la a1, msg_mbox_end
    call emo_fail

# emo_gate_reply: a0 = the waiting caller's raw pid number, a1 = the
# raw answer. The reply is targeted: the request word carried the
# caller's pid beside the op, so the answering service names its waiter
# and the word lands in THAT caller's trap frame a0 slot, state 5 → 1,
# pushed. An ordinary send never wakes a 5, and a reply to a pid that
# is not parked in one is the service's bug, and loud.
    .globl emo_gate_reply
emo_gate_reply:
    csrci sstatus, 2
    addi sp, sp, -24
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    la t0, emo_procs
    li t1, 0
    li t2, 64
.Lgr_scan:
    bgeu t1, t2, .Lgr_fail
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 8(t4)
    beq t5, a0, .Lgr_found
    addi t1, t1, 1
    j .Lgr_scan
.Lgr_fail:
    # TEMPORARY DIAG: the replying call site (the saved ra), the reply's
    # target pid, the replying process's own pid, the answer word, the
    # target slot's state (-1 when no slot carries the pid), and the
    # target's comp dead cell — who replied from where, to whom, and
    # what the death tracker believed, printed before the loud death
    ld a0, 0(sp)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    ld a0, 8(sp)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld a0, 8(t0)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    ld a0, 16(sp)
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    ld a0, 8(sp)
    la t0, emo_procs
    li t1, 0
    li t6, -1
.Lgrf_scan:
    li t2, 64
    bgeu t1, t2, .Lgrf_done
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 8(t4)
    bne t5, a0, .Lgrf_next
    ld t6, 16(t4)
    j .Lgrf_done
.Lgrf_next:
    addi t1, t1, 1
    j .Lgrf_scan
.Lgrf_done:
    mv a0, t6
    call emo_print_dec
    li a0, 32
    call emo_console_emit
    ld a0, 8(sp)
    li t0, -272612982184
    slli t1, a0, 3
    add t0, t0, t1
    ld a0, 0(t0)
    call emo_print_dec
    li a0, 10
    call emo_console_emit
    la a0, msg_reply
    la a1, msg_reply_end
    call emo_fail
.Lgr_found:
    ld t5, 16(t4)
    li t6, 5
    bne t5, t6, .Lgr_fail
    ld a0, 16(sp)
    ld t5, 0(t4)                # the caller's switch-section base
    addi t5, t5, -256           # the trap frame's a0 slot (544 - 80 - 208)
    sd a0, 0(t5)
    li t5, 1
    sd t5, 16(t4)               # alive
    mv a0, t4
    call emo_runq_push
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 24             # the frame the entry opened (24 — T4.6
                                # widened it for a1's spill, and the
                                # epilogue had kept the old 16: eight bytes
                                # of the caller's stack leaked per reply,
                                # invisible to a service that never
                                # returns, and a wild ra for one that does)
    ret

# emo_gate_reply_checked: the reply that requires the wait. a0 = the
# target's raw pid, a1 = the answer, a2 = the verb the ask rode. The
# input service's answers ride parked serves, the hold and the stash — a
# word's addressee can be long gone by the time the answer exists, or
# parked on a different verb entirely, and a stale ask's serve would
# otherwise inject its event into that transaction's answer slot. The
# scan is emo_gate_reply's own; a target still parked at its gate-wait
# (state 5) ON THIS VERB (the trap frame's a7) takes the answer in its
# trap frame and the wake, and anything else takes the drop — the word
# dies unanswered, the machine goes on.
    .globl emo_gate_reply_checked
emo_gate_reply_checked:
    csrci sstatus, 2
    addi sp, sp, -24
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    la t0, emo_procs
    li t1, 0
    li t2, 64
.Lgrw_scan:
    bgeu t1, t2, .Lgrw_drop
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 8(t4)
    beq t5, a0, .Lgrw_found
    addi t1, t1, 1
    j .Lgrw_scan
.Lgrw_drop:
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 24
    ret
.Lgrw_found:
    ld t5, 16(t4)
    li t6, 5
    bne t5, t6, .Lgrw_drop
    ld t5, 0(t4)                # the caller's switch-section base
    ld t6, -200(t5)             # the frame's parked a7 (136 - 336)
    bne t6, a2, .Lgrw_drop      # parked on another verb: not this ask's
    ld a0, 16(sp)
    addi t5, t5, -256           # the trap frame's a0 slot (544 - 80 - 208)
    sd a0, 0(t5)
    li t5, 1
    sd t5, 16(t4)               # alive
    mv a0, t4
    call emo_runq_push
    csrsi sstatus, 2
    ld ra, 0(sp)
    addi sp, sp, 24
    ret

# emo_user_spawn: a0 = the entry, a1 = the fresh stack's top — the top
# of a 64 KiB block the kernel took from its frame allocator (T5.3);
# the slot remembers the block's base and the death gives it back.
# a0 = the child's raw pid. The child's context is a synthetic trap
# frame on its own stack — every register zero, sstatus SPIE with SPP
# clear and FS dirty, sepc the entry — and its ra slot is the user-exit
# stub, so a program that falls off its top level has exited (verb 0)
# rather than jumped into the weeds. The frame is zeroed because the
# resume restores all of it.
    .globl emo_user_spawn
emo_user_spawn:
    csrci sstatus, 2
    addi sp, sp, -48
    sd ra, 0(sp)
    sd a0, 8(sp)                # the entry
    sd a1, 16(sp)               # the stack top
    la t0, emo_procs
    li t1, 0
    li t2, 64
.Lus_scan:
    bgeu t1, t2, .Lus_fail
    li t3, 888
    mul t4, t1, t3
    add t4, t0, t4
    ld t5, 16(t4)
    beqz t5, .Lus_found
    addi t1, t1, 1
    j .Lus_scan
.Lus_fail:
    la a0, msg_procs
    la a1, msg_procs_end
    call emo_fail
.Lus_noarena:
    la a0, msg_arenas
    la a1, msg_arenas_end
    call emo_fail
.Lus_found:
    mv t3, t4
    la t5, emo_pid_counter
    ld t6, 0(t5)
    addi t6, t6, 1
    sd t6, 0(t5)
    sd t6, 8(t3)                # the pid
    sd t6, 24(sp)               # survives the frame build
    li t5, 1
    sd t5, 16(t3)               # alive
    la t4, emo_cur_slot
    ld t4, 0(t4)
    ld t0, 40(t4)
    sd t0, 40(t3)               # the policy fields, as any child's
    sd t0, 48(t3)
    ld t0, 56(t4)
    sd t0, 56(t3)
    # the child's arena (T5.1/T5.2/T5.3, the run of T8.9), as any green
    # child's: the kernel's arena hook when it is parked — one take
    # answers the base of a contiguous run of the length the kernel
    # parks — else a block from the pool first, a fresh 64 KiB carve
    # from the root's arena top only when the pool is empty. The user
    # image's allocator charges it to the running pass through the
    # cells its stub parked (the trap shim's save and restore). The
    # slot sits out the call on the frame.
    la t4, emo_arena_take_hook
    ld t4, 0(t4)
    beqz t4, .Lus_pool
    la t5, emo_arena_run_len
    ld a0, 0(t5)                # the run's length, the kernel's parked decision
    sd t3, 32(sp)               # the slot survives the call
    jalr t4                     # the kernel's run take: a0 = the run's base
    ld t3, 32(sp)
    beqz a0, .Lus_noarena
    slli a0, a0, 32             # user arena words carry physical addresses:
    srli a0, a0, 32             # U-mode maps the arena at identity and freelist
                                # links live in memory in the same domain, so
                                # kernel S-mode trap code shares them (TOFIX T-57)
    la t5, emo_arena_run_len
    ld t6, 0(t5)
    slli t6, t6, 16             # the length in blocks, times the 64 KiB block
    add t2, a0, t6
    sd a0, 576(t3)              # the child allocates from the run
    sd t2, 584(t3)
    sd a0, 880(t3)              # the run's base — the death walks it home
    sd zero, -8(t2)             # the arena's freelist head starts empty
    j .Lus_arena_taken
.Lus_pool:
    la t4, emo_arena_pool
    ld t0, 0(t4)                # the pool's head
    beqz t0, .Lus_carve
    ld t5, 0(t0)                # the next block
    sd t5, 0(t4)                # pop
    li t6, 65536
    add t2, t0, t6
    sd t0, 576(t3)              # the child allocates from the block
    sd t2, 584(t3)
    sd t0, 880(t3)              # the block's base — the death walks it home
    sd zero, -8(t2)             # the block's old freelist head is garbage now
    j .Lus_arena_taken
.Lus_carve:
    la t4, emo_procs
    ld t0, 576(t4)              # the root's arena cursor
    ld t5, 584(t4)              # and its end
    li t6, 65536
    sub t2, t5, t6              # the carve: the arena's top 64 KiB
    bgeu t0, t2, .Lus_noarena
    ld t6, -8(t5)               # the root's freelist head, down out of the
    sd t6, -8(t2)               #   carved range before the child's arena
    sd zero, -8(t5)             #   owns its top word — the child starts empty
    sd t2, 584(t4)              # the root's end closes above the carve
    sd t2, 576(t3)              # the child allocates from the carve's base
    sd t5, 584(t3)              # to the end the root gave up
    sd t2, 880(t3)              # the carve's base — the death walks it home
.Lus_arena_taken:
    li t5, 1
    sd t5, 600(t3)              # the arena is claimed — reclaimed on death
    sd zero, 592(t3)            # and nothing it sends is outstanding yet
    ld t5, 16(sp)               # the stack top
    li t6, 65536
    sub t6, t5, t6              # the block's base — the death gives it back
    sd t6, 864(t3)
    addi t4, t6, 552            # the synthetic trap frame, at the block's
                                # bottom scratch (T6.3): the anchor's
                                # frame [t4, t4+544) with the sp slot in
                                # the word below — memory no call chain
                                # from the block's top ever reaches, so
                                # the trampoline's later frames here
                                # cannot touch live ones
    mv a0, t4
    addi a1, t4, 552
.Lus_zero:
    sd zero, 0(a0)
    addi a0, a0, 8
    blt a0, a1, .Lus_zero       # the frame and its sp slot, 552 bytes at
                                # the block's bottom — the old loop framed
                                # at the stack's top, where a `ble` wrote
                                # one word PAST the stack top into the
                                # next block's freelist link (T6.2's
                                # first boot caught it)
    sd t5, -8(t4)               # the initial sp, in the interrupted-sp
                                # slot: the pass enters U-mode at the top
                                # of its stack, and its first trap out is
                                # framed at this anchor by the trampoline
    la t1, emo_os_user_exit
    sd t1, 0(t4)                # ra: a top-level fall-off exits (verb 0)
    ld t0, 8(sp)
    li t1, 0x6020               # SPIE, SPP clear, FS dirty
    sd t1, 144(t4)              # sstatus
    sd t0, 152(t4)              # sepc = the entry
    ld t1, emo_trap_resume_hook
    sd t1, 336(t4)              # the switch section's ra
    sd zero, 536(t4)            # the spare word: switch in masked — the
                                # sret restores SIE from the frame's SPIE,
                                # and an unmask before the resume would let
                                # an interrupt's frame overwrite this one
    addi t4, t4, 336            # the slot saves the switch-section base —
    sd t4, 0(t3)                # what the shim's park and the preempt store
    # the child's address space (EmoOS T6.2), the block hooks' pattern:
    # the build hook takes the dressed slot — pid, arena, stack block,
    # synthetic frame, saved sp are all in it — builds the pass's page
    # table from those words, and answers the physical root into the
    # slot's space word (872). Zero in every image without per-process
    # spaces; in the kernel, the table exists before the child is ever
    # queued, so the first pick that reaches it switches satp to a
    # table that is already whole. The slot sits out the call on the
    # frame, as it did for the arena take.
    la t4, emo_space_build_hook
    ld t4, 0(t4)
    beqz t4, .Lus_nospace
    sd t3, 40(sp)               # the slot survives the call
    mv a0, t3
    jalr t4
    ld t3, 40(sp)
.Lus_nospace:
    mv a0, t3
    call emo_runq_push
    csrsi sstatus, 2
    ld a0, 24(sp)
    ld ra, 0(sp)
    addi sp, sp, 48
    ret

# emo_os_user_exit: a spawned user process's return address — a
# program that falls off its top level has exited (verb 0), and the
# gate routes a child's exit to the process service. Never returns to
# the faller. It lives in the runtime body, not the kernel's trap
# machinery, because emo_user_spawn serves every image this file
# emits — the user profile assembles without the kernel package.
    .globl emo_os_user_exit
emo_os_user_exit:
    li a0, 0                 # the exit code a fall-off leaves
    li a7, 0
    ecall
1:  wfi
    j 1b

# emo_space_set: a0 = a page-table root's physical address — the
# current slot's space word takes it (EmoOS T6.2). The boot pass's
# entry: the kernel's enter shim calls it after its loader built and
# staged the boot table, so slot 0's word names the space the boot
# pass already runs on and the first switch back to it installs the
# same one. Masked, like every writer of scheduler state — and the
# exit restores the entry's IE bit, never blindly re-enabling: the
# boot's own handoff runs masked end to end, and a blind unmask here
# opened a tick's window between the anchor's arm and the sret, whose
# interrupt took the sret's own address as its sepc and landed the
# machine in U-mode at a kernel word (found on the metal, 2026-12-07).
    .globl emo_space_set
emo_space_set:
    emo_irq_save t0         # the entry's IE bit (no-op in U-mode
                            #   user/app, like every save here)
    la t1, emo_cur_slot
    ld t1, 0(t1)
    sd a0, 872(t1)
    emo_irq_restore t0
    ret

# emo_self_pid: a0 = the current process's Pid word.
    .globl emo_self_pid
emo_self_pid:
    addi sp, sp, -16
    sd ra, 0(sp)
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld a1, 8(t0)                # a1 rides emo_alloc untouched
    li a0, 1
    call emo_alloc
    ld t1, 0(a0)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(a0)
    sd a1, 8(a0)
    ori a0, a0, 18
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- Copy memo ----
#
# The copy-on-send snapshot keeps a memo of instances already cloned so
# shared references and cycles stay one block in the copy. The table's
# state rides the first four words of the existing render stack
# (pointer, capacity, count, active). Up to 510 entries live inline
# after that state; a larger copy spills to a heap table that grows by
# doubling and is handed back at the copy's end.

emo_memo_lookup:
    la t0, emo_rstack
    ld t1, 16(t0)           # count
    ld t2, 0(t0)            # heap table pointer, 0 for the inline table
    bnez t2, .Lml_base
    addi t2, t0, 32
.Lml_base:
    li t3, 0
.Lml_loop:
    bgeu t3, t1, .Lml_miss
    slli t4, t3, 4
    add t5, t2, t4
    ld t6, 0(t5)
    beq t6, a0, .Lml_hit
    addi t3, t3, 1
    j .Lml_loop
.Lml_hit:
    ld a0, 8(t5)
    ret
.Lml_miss:
    li a0, 0
    ret

emo_memo_add:
    addi sp, sp, -80
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    mv s0, a0
    mv s1, a1
    la s2, emo_rstack
    ld t0, 16(s2)
    ld t1, 0(s2)
    bnez t1, .Lma_heap
    li t2, 510
    bltu t0, t2, .Lma_inline_put
    li s4, 1020
    addi s5, s2, 32
    sd zero, 56(sp)
    j .Lma_grow
.Lma_heap:
    ld t2, 8(s2)
    bltu t0, t2, .Lma_put
    slli s4, t2, 1
    mv s5, t1
    li t2, 1
    sd t2, 56(sp)
.Lma_grow:
    slli a0, s4, 1
    call emo_alloc
    mv s3, a0
    ld t0, 16(s2)
    slli t0, t0, 1
    li t1, 0
.Lma_copy:
    bgeu t1, t0, .Lma_copied
    slli t3, t1, 3
    add t4, s5, t3
    ld t5, 0(t4)
    add t4, s3, t3
    sd t5, 0(t4)
    addi t1, t1, 1
    j .Lma_copy
.Lma_copied:
    ld t2, 56(sp)
    beqz t2, .Lma_install
    mv a0, s5
    call emo_free_raw
.Lma_install:
    sd s3, 0(s2)
    sd s4, 8(s2)
    j .Lma_put
.Lma_inline_put:
    addi t1, s2, 32
    slli t3, t0, 4
    add t1, t1, t3
    sd s0, 0(t1)
    sd s1, 8(t1)
    addi t0, t0, 1
    sd t0, 16(s2)
    j .Lma_done
.Lma_put:
    ld t0, 16(s2)
    ld t1, 0(s2)
    slli t3, t0, 4
    add t1, t1, t3
    sd s0, 0(t1)
    sd s1, 8(t1)
    addi t0, t0, 1
    sd t0, 16(s2)
.Lma_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 80
    ret

emo_memo_free:
    la t0, emo_rstack
    ld a0, 0(t0)
    sd zero, 0(t0)
    sd zero, 8(t0)
    sd zero, 16(t0)
    sd zero, 24(t0)
    beqz a0, 1f
    j emo_free_raw
1:  ret

# emo_copy_deep: a0 = a dynamic value; a0 = the deep copy. The
# copy-on-send boundary: a Box, a Tuple, an Array, or an instance
# arrives as a fresh block with every nested value copied; an Atomic
# shares its cell (the declared exception); an Int64 or Float64 cell,
# a String, a closure, and a Pid pass as-is — immutable data or
# identity, exactly the hosted snapshot's rule.
    .globl emo_copy_deep
emo_copy_deep:
    addi sp, sp, -96
    sd ra, 0(sp)                # 0 ra
    sd a0, 8(sp)                # 8 the word
    sd zero, 64(sp)             # 64 top-level flag
    la t0, emo_rstack
    ld t1, 24(t0)
    bnez t1, .Lcd_top_done
    li t1, 1
    sd t1, 24(t0)
    sd t1, 64(sp)
    sd zero, 0(t0)
    sd zero, 8(t0)
    sd zero, 16(t0)
.Lcd_top_done:
    andi t0, a0, 1
    bnez t0, .Lcd_asis
    andi t0, a0, 31
    sd t0, 48(sp)               # 48 the tag, back onto the fresh block
    beqz t0, .Lcd_asis          # the Int64 cell
    li t1, 2
    beq t0, t1, .Lcd_asis       # the Float64 cell
    li t1, 4
    beq t0, t1, .Lcd_asis       # a String
    li t1, 12
    beq t0, t1, .Lcd_asis       # a closure
    li t1, 16
    beq t0, t1, .Lcd_asis       # an Atomic (the shared cell)
    li t1, 18
    beq t0, t1, .Lcd_asis       # a Pid (identity)
    li t1, 10
    beq t0, t1, .Lcd_box
    li t1, 20
    beq t0, t1, .Lcd_bytes   # a Bytes: mutable bytes, a verbatim clone —
                             #   the payload is bytes, not values, so the
                             #   generic word walk cannot serve it (the
                             #   String shares because it is immutable)
    li t1, 22
    beq t0, t1, .Lcd_builder # an ArrayBuilder: the size word is raw, no
                             #   value the generic walk could copy
    li t1, 8
    bne t0, t1, 5f            # an Array whose header carries -1 holds raw
    andi t2, a0, -32          #   numbers: a verbatim word copy, the mark
    ld t3, 0(t2)              #   riding along (the generic walk's bound
    bltz t3, .Lcd_rawarr      #   reads the header and would run away)
5:
    li t1, 14
    beq t0, t1, .Lcd_instance
    # 6 Tuple, 8 Array, 14 instance: a fresh block, verbatim header and
    # length/struct word, every element or field copied. The clone's
    # header carries no refcount — the claims are the containers', taken
    # at every store below (T8.7's pool); an instance's verbatim header
    # would carry the source's count, so its height masks off.
    andi t2, a0, -32
    sd t2, 24(sp)               # 24 the source block
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32             # the count: an identity's header carries
                                #   its refcount in the height (T8.7)
    beqz t3, .Lcd_count0       # DIAG T18.1: a zero-count container is
                                #   the zero header's maker — name it
    sd t3, 32(sp)               # 32 the payload word count
    mv a0, t3                   # the alloc's request IS the count (T18.1):
                                #   the block = [header][count words] exactly,
                                #   so a freed clone serves its own shape
                                #   and no slop word sits between shapes
    call emo_alloc
    sd a0, 16(sp)               # 16 the new word
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t5, 0(t2)
    slli t5, t5, 32             # every clone starts unclaimed (T18.1): the
    srli t5, t5, 32             #   source's refcount stays behind, the
                                #   holders take their own — a verbatim
                                #   height baked a second holder's count
                                #   into the fresh block and nothing ever
                                #   released it
1:  sd t5, 0(t4)                # the header, count verbatim, height zero
    ld t5, 8(t2)
    sd t5, 8(t4)                # the length or struct id, verbatim
    ld t3, 32(sp)
    addi t3, t3, 1              # the word walk's bound: one past the
    sd t3, 56(sp)               #   last element (indices 2..count)
    j .Lcd_loop_go
.Lcd_instance:
    ld a0, 8(sp)
    call emo_memo_lookup
    bnez a0, .Lcd_out
    ld a0, 8(sp)
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32
    sd t3, 32(sp)
    mv a0, t3
    call emo_alloc
    sd a0, 16(sp)
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t5, 0(t2)
    slli t5, t5, 32
    srli t5, t5, 32
    sd t5, 0(t4)
    ld t5, 8(t2)
    sd t5, 8(t4)
    ld a0, 8(sp)
    ld a1, 16(sp)
    ori a1, a1, 14
    call emo_memo_add
    ld t3, 32(sp)
    addi t3, t3, 1
    sd t3, 56(sp)
    j .Lcd_loop_go
.Lcd_count0:
    ld a0, 8(sp)
    call emo_diag_dec           # the tagged source word (the kind)
    li a0, 32
    call emo_console_emit
    ld a0, 24(sp)
    call emo_diag_dec           # the source block
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lcd_loop_go:
    li t6, 2
    sd t6, 40(sp)               # 40 the word index
.Lcd_loop:
    ld t2, 24(sp)
    ld t3, 56(sp)
    ld t6, 40(sp)
    bgeu t6, t3, .Lcd_wrap
    slli t5, t6, 3
    add t5, t2, t5
    ld a0, 0(t5)
    beqz a0, .Lcd_zero      # DIAG T18.1: a zero element in the source —
                            #   the fill's own confession
    call emo_copy_deep
    call emo_retain             # the clone holds every word it stores
    ld t4, 16(sp)
    andi t4, t4, -32
    ld t6, 40(sp)
    slli t5, t6, 3
    add t5, t4, t5
    sd a0, 0(t5)
    addi t6, t6, 1
    sd t6, 40(sp)
    j .Lcd_loop
.Lcd_rawarr:
    # the length sizes the block: header, length, then the raw words
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 8(t2)
    addi a0, t3, 1              # payload = the length word + the elements
    call emo_alloc
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t3, 8(t2)
    addi t3, t3, 2              # header + length + the elements
    li t6, 0
1:  bgeu t6, t3, 2f
    slli t5, t6, 3
    add t5, t2, t5
    ld a1, 0(t5)
    slli t5, t6, 3
    add t5, t4, t5
    sd a1, 0(t5)
    addi t6, t6, 1
    j 1b
2:  sd a0, 16(sp)
    j .Lcd_wrap                 # 48(sp) already holds the tag (8)
.Lcd_bytes:
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32             # mask refcount out of the header
    mv a0, t3                   # payload word count
    call emo_alloc
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32
    addi t3, t3, 1
    li t6, 1                    # copy payload words only; keep fresh header
1:  bgeu t6, t3, 2f
    slli t5, t6, 3
    add t5, t2, t5
    ld a1, 0(t5)
    slli t5, t6, 3
    add t5, t4, t5
    sd a1, 0(t5)
    addi t6, t6, 1
    j 1b
2:  sd a0, 16(sp)
    # every clone starts unclaimed (T18.1): emo_alloc stamped height zero,
    #   and the caller (emo_send, container fill, or box_new) takes its claim
    j .Lcd_wrap                 # 48(sp) already holds the tag (20)
.Lcd_builder:
    # the builder's clone: the cell gains its mark word (payload 3) and
    # a fresh backing holding only the live size, each tagged element
    # deep-copied and claimed, a raw builder's payloads verbatim
    addi sp, sp, -48
    sd s0, 0(sp)
    sd s1, 8(sp)
    sd s2, 16(sp)
    sd s3, 24(sp)
    sd zero, 40(sp)          # the element index
    andi s0, a0, -32         # the source builder block
    ld s3, 8(s0)             # the live size
    ld t0, 16(s0)
    andi s1, t0, -32         # the source backing block
    ld t1, 24(s0)
    sd t1, 32(sp)            # the mark
    addi a0, s3, 1           # payload = the capacity word + live elements
    call emo_alloc
    andi s2, a0, -32         # the fresh backing block
    sd s3, 8(s2)             # capacity = size
.Lcd_bld_loop:
    ld t0, 40(sp)
    bgeu t0, s3, .Lcd_bld_done
    slli t1, t0, 3
    add t1, s1, t1
    ld a0, 16(t1)
    ld t2, 32(sp)
    bnez t2, .Lcd_bld_raw
    call emo_copy_deep
    call emo_retain
    j .Lcd_bld_store
.Lcd_bld_raw:
    # a raw builder's payloads are bare numbers
.Lcd_bld_store:
    ld t0, 40(sp)
    slli t1, t0, 3
    add t1, s2, t1
    sd a0, 16(t1)
    addi t0, t0, 1
    sd t0, 40(sp)
    j .Lcd_bld_loop
.Lcd_bld_done:
    li a0, 3
    call emo_alloc
    andi t4, a0, -32         # the fresh builder block
    sd s3, 8(t4)             # the size
    ori t5, s2, 8
    sd t5, 16(t4)            # the fresh backing word
    ld t5, 32(sp)
    sd t5, 24(t4)            # the mark, verbatim
    mv a0, t4
    ld s0, 0(sp)
    ld s1, 8(sp)
    ld s2, 16(sp)
    ld s3, 24(sp)
    addi sp, sp, 48
    ori a0, a0, 22
    j .Lcd_out
.Lcd_zero:
    # the console's hook spends the t registers: the source block and
    # the index go under this frame before the first byte rides out
    addi sp, sp, -16
    sd t2, 0(sp)             # the source block
    sd t6, 8(sp)             # the index
    ld a0, 24(sp)
    call emo_diag_dec        # the tagged source word (the kind rides it)
    li a0, 32
    call emo_console_emit
    ld a0, 0(sp)
    call emo_diag_dec        # the source block
    li a0, 32
    call emo_console_emit
    ld a0, 8(sp)
    call emo_diag_dec        # the index
    li a0, 32
    call emo_console_emit
    ld a0, 16(sp)
    call emo_diag_dec        # the caller's ra
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lcd_wrap:
    ld a0, 16(sp)
    ld t2, 48(sp)
    or a0, a0, t2               # the fresh block wears the original's tag
    j .Lcd_out
.Lcd_box:
    andi t0, a0, -32
    ld a0, 8(t0)
    call emo_copy_deep
    call emo_box_new
    andi t0, a0, -32
    ld t1, 0(t0)
    slli t1, t1, 32
    srli t1, t1, 32          # the clone starts unclaimed (T18.1): the
    sd t1, 0(t0)             #   constructor's birth claim stays behind,
                             #   the holders take their own — a copy
                             #   inheriting it answers a count nobody
                             #   releases
.Lcd_asis:
.Lcd_out:
    ld t0, 64(sp)
    beqz t0, .Lcd_out_done
    sd a0, 72(sp)
    call emo_memo_free
    ld a0, 72(sp)
.Lcd_out_done:
    ld ra, 0(sp)
    addi sp, sp, 96
    ret

# emo_copy_out: a0 = a dynamic value; a0 = the forced deep copy — the
# receive's copy-out (T5.2), landing the message in the receiver's own
# arena. Where the send's snapshot shares what is immutable (an Int64
# or Float64 cell, a String, a closure, a Pid), the copy-out clones
# them: the sender's arena reclaims the moment this receive clears the
# last pin, and a shared cell would dangle inside it. Only an Atomic
# stays shared — the declared exception — and a shared Atomic never
# unpins: the remove's count skips it, so the sender's arena waits
# forever rather than dangling under it.
    .globl emo_copy_out
emo_copy_out:
    addi sp, sp, -96
    sd ra, 0(sp)                # 0 ra
    sd a0, 8(sp)                # 8 the word
    sd zero, 64(sp)             # 64 top-level flag
    la t0, emo_rstack
    ld t1, 24(t0)
    bnez t1, .Lco_top_done
    li t1, 1
    sd t1, 24(t0)
    sd t1, 64(sp)
    sd zero, 0(t0)
    sd zero, 8(t0)
    sd zero, 16(t0)
.Lco_top_done:
    andi t0, a0, 1
    bnez t0, .Lco_asis          # a Bool immediate
    andi t0, a0, 31
    sd t0, 48(sp)               # 48 the tag, back onto the fresh block
    li t1, 16
    bne t0, t1, 2f
    la t1, emo_copy_shared      # an Atomic (the shared cell): the
    sd t0, 0(t1)                # receive keeps the sender's arena pinned
    j .Lco_asis
2:  li t1, 4
    beq t0, t1, .Lco_string
    li t1, 20
    beq t0, t1, .Lco_string  # a Bytes: the byte payload clones verbatim,
                             #   the clone born with a claim of its own
                             #   (the String's own walk, T8.24)
    li t1, 10
    beq t0, t1, .Lco_box
    li t1, 22
    beq t0, t1, .Lco_builder # an ArrayBuilder: the size word is raw, no
                             #   value the generic walk could copy (T8.25)
    li t1, 8
    bne t0, t1, .Lco_tagged  # an Array whose header carries -1 holds raw
                             #   numbers: a verbatim word copy, the mark
    andi t2, a0, -32         #   riding along (this walk's bound reads
    ld t3, 0(t2)             #   the header and would run away)
    bltz t3, .Lco_rawarr
.Lco_tagged:
    ld t0, 48(sp)
    li t1, 14
    beq t0, t1, .Lco_instance
    # 0, 2, 6, 8, 12, 14, 18: the block clone — verbatim header and
    # first word, every further word recursed (an Int64 cell, a Float64
    # cell, and a Pid all carry header 1, so the clone is the fresh
    # cell they need). Every clone starts unclaimed (T18.1): the
    # source's refcount stays behind, the holders take their own — a
    # verbatim height baked a second holder's count into the fresh
    # block, and under the counting nothing ever released it.
    andi t2, a0, -32
    sd t2, 24(sp)               # 24 the source block
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32             # the count: an identity's header carries
                                #   its refcount in the height (T8.7)
    beqz t3, .Lco_count0       # DIAG T18.1: the same sentinel on the
                                #   receive's clone path
    sd t3, 32(sp)               # 32 the payload word count
    mv a0, t3                   # the alloc's request IS the count (T18.1):
                                #   the block = [header][count words] exactly,
                                #   so a freed clone serves its own shape
                                #   and no slop word sits between shapes
    call emo_alloc
    sd a0, 16(sp)               # 16 the new word
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t5, 0(t2)
    slli t5, t5, 32             # every clone starts unclaimed (T18.1)
    srli t5, t5, 32
3:  sd t5, 0(t4)                # the header, count verbatim, height zero
    ld t5, 8(t2)
    sd t5, 8(t4)                # the first word (length, code, struct)
    j .Lco_loop_go
.Lco_instance:
    ld a0, 8(sp)
    call emo_memo_lookup
    bnez a0, .Lco_ret
    ld a0, 8(sp)
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32
    sd t3, 32(sp)
    mv a0, t3
    call emo_alloc
    sd a0, 16(sp)
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t5, 0(t2)
    slli t5, t5, 32
    srli t5, t5, 32
    sd t5, 0(t4)
    ld t5, 8(t2)
    sd t5, 8(t4)
    ld a0, 8(sp)
    ld a1, 16(sp)
    ori a1, a1, 14
    call emo_memo_add
    ld t3, 32(sp)
    addi t3, t3, 1
    sd t3, 56(sp)
    j .Lco_loop_go
.Lco_count0:
    ld a0, 8(sp)
    call emo_diag_dec           # the tagged source word (the kind)
    li a0, 32
    call emo_console_emit
    ld a0, 24(sp)
    call emo_diag_dec           # the source block
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lco_loop_go:
    ld t3, 32(sp)
    addi t3, t3, 1              # the word walk's bound: one past the
    sd t3, 56(sp)               #   last element (indices 2..count)
    li t6, 2
    sd t6, 40(sp)               # 40 the word index
.Lco_loop:
    ld t2, 24(sp)
    ld t3, 56(sp)
    ld t6, 40(sp)
    bgeu t6, t3, .Lco_wrap
    slli t5, t6, 3
    add t5, t2, t5
    ld a0, 0(t5)
    beqz a0, .Lco_zero      # DIAG T18.1: the same sentinel on the
                            #   receive's clone path
    call emo_copy_out
    call emo_retain             # the clone holds every word it stores
    ld t4, 16(sp)
    andi t4, t4, -32
    ld t6, 40(sp)
    slli t5, t6, 3
    add t5, t4, t5
    sd a0, 0(t5)
    addi t6, t6, 1
    sd t6, 40(sp)
    j .Lco_loop
.Lco_zero:
    # the console's hook spends the t registers: the source block and
    # the index go under this frame before the first byte rides out
    addi sp, sp, -16
    sd t2, 0(sp)             # the source block
    sd t6, 8(sp)             # the index
    ld a0, 24(sp)
    call emo_diag_dec        # the tagged candidate (the kind rides it)
    li a0, 32
    call emo_console_emit
    ld a0, 0(sp)
    call emo_diag_dec        # the source block
    li a0, 32
    call emo_console_emit
    ld a0, 8(sp)
    call emo_diag_dec        # the index
    li a0, 32
    call emo_console_emit
    ld t0, 0(sp)
    ld a0, 0(t0)
    call emo_diag_dec        # the source header
    li a0, 10
    call emo_console_emit
    la a0, msg_freecycle
    la a1, msg_freecycle_end
    call emo_fail
.Lco_wrap:
    ld a0, 16(sp)
    ld t2, 48(sp)
    or a0, a0, t2               # the fresh block wears the original's tag
    j .Lco_ret
.Lco_rawarr:
    # a raw-numbers array's delivery: the length sizes the block —
    # header, length, then the raw words — the mark riding along
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 8(t2)
    addi a0, t3, 1              # payload = the length word + the elements
    call emo_alloc
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t3, 8(t2)
    addi t3, t3, 2              # header + length + the elements
    li t6, 0
1:  bgeu t6, t3, 2f
    slli t5, t6, 3
    add t5, t2, t5
    ld a1, 0(t5)
    slli t5, t6, 3
    add t5, t4, t5
    sd a1, 0(t5)
    addi t6, t6, 1
    j 1b
2:  sd a0, 16(sp)
    j .Lco_wrap
.Lco_string:
    # a String's (or Bytes's) payload is bytes, not values: the clone is verbatim
    andi t2, a0, -32
    sd t2, 24(sp)
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32             # mask refcount/static marker out of header
    mv a0, t3                   # payload word count
    call emo_alloc
    sd a0, 16(sp)
    ld t2, 24(sp)
    andi t4, a0, -32
    ld t3, 0(t2)
    slli t3, t3, 32
    srli t3, t3, 32
    addi t3, t3, 1
    li t6, 1                    # copy payload words only; keep fresh header
1:  bgeu t6, t3, .Lco_wraps
    slli t5, t6, 3
    add t5, t2, t5
    ld a1, 0(t5)
    slli t5, t6, 3
    add t5, t4, t5
    sd a1, 0(t5)
    addi t6, t6, 1
    j 1b
.Lco_wraps:
    ld a0, 16(sp)
    ld t2, 48(sp)
    # every clone starts unclaimed (T18.1): emo_alloc stamped height zero,
    #   and emo_copy_out_at / container fill / box_new takes its own claim
    or a0, a0, t2
    j .Lco_ret
.Lco_box:
    # a Box's payload rides in its first word: unbox, recurse, rebox
    andi t0, a0, -32
    ld a0, 8(t0)
    call emo_copy_out
    call emo_box_new
    andi t0, a0, -32
    ld t1, 0(t0)
    slli t1, t1, 32
    srli t1, t1, 32          # the clone starts unclaimed (T18.1)
    sd t1, 0(t0)
    j .Lco_ret
.Lco_builder:
    # the builder's forced copy: the mark word verbatim (payload 3) and
    # a fresh backing in the receiver's arena holding only the live size
    # — each tagged element copy-out and claimed, raw payloads verbatim
    addi sp, sp, -48
    sd s0, 0(sp)
    sd s1, 8(sp)
    sd s2, 16(sp)
    sd s3, 24(sp)
    sd zero, 40(sp)          # the element index
    andi s0, a0, -32         # the source builder block
    ld s3, 8(s0)             # the live size
    ld t0, 16(s0)
    andi s1, t0, -32         # the source backing block
    ld t1, 24(s0)
    sd t1, 32(sp)            # the mark
    addi a0, s3, 1           # payload = the capacity word + live elements
    call emo_alloc
    andi s2, a0, -32         # the fresh backing block
    sd s3, 8(s2)             # capacity = size
.Lco_bld_loop:
    ld t0, 40(sp)
    bgeu t0, s3, .Lco_bld_done
    slli t1, t0, 3
    add t1, s1, t1
    ld a0, 16(t1)
    ld t2, 32(sp)
    bnez t2, .Lco_bld_raw
    call emo_copy_out
    call emo_retain
    j .Lco_bld_store
.Lco_bld_raw:
    # a raw builder's payloads are bare numbers
.Lco_bld_store:
    ld t0, 40(sp)
    slli t1, t0, 3
    add t1, s2, t1
    sd a0, 16(t1)
    addi t0, t0, 1
    sd t0, 40(sp)
    j .Lco_bld_loop
.Lco_bld_done:
    li a0, 3
    call emo_alloc
    andi t4, a0, -32         # the fresh builder block
    sd s3, 8(t4)             # the size
    ori t5, s2, 8
    sd t5, 16(t4)            # the fresh backing word
    ld t5, 32(sp)
    sd t5, 24(t4)            # the mark, verbatim
    mv a0, t4
    ld s0, 0(sp)
    ld s1, 8(sp)
    ld s2, 16(sp)
    ld s3, 24(sp)
    addi sp, sp, 48
    ori a0, a0, 22
    j .Lco_ret
.Lco_asis:
.Lco_ret:
    ld t0, 64(sp)
    beqz t0, .Lco_ret_done
    sd a0, 72(sp)
    call emo_memo_free
    ld a0, 72(sp)
.Lco_ret_done:
    ld ra, 0(sp)
    addi sp, sp, 96
    ret

# emo_copy_out_at: a0 = the staged message word, a1 = its scan index
# in the current mailbox; a0 = the word the receive binds. The sender
# ring decides: a message a process sent carries that process's slot
# and crosses into this arena through emo_copy_out; a gate request
# carries 0 — the kernel posted a raw word, `op << 32 | pid`, not a
# value, and no tag test can tell the exit's (op 0: the bare pid) from
# a pointer — so it rides as-is, as the services expect it.
    .globl emo_copy_out_at
emo_copy_out_at:
    addi sp, sp, -16
    sd ra, 0(sp)                # the frame: two calls ride this helper
                                #   now, and the last one spends ra
    la t0, emo_copy_shared
    sd zero, 0(t0)              # no Atomic crossed yet; the copy says if one does
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld t1, 24(t0)
    add t1, t1, a1
    andi t1, t1, 31
    slli t1, t1, 3
    add t1, t0, t1
    ld t1, 608(t1)              # the sender's slot, or 0
    beq a0, zero, .Lcoa_zero    # DIAG T18.1: a zero word queued as a
                                #   value is the mailbox bookkeeping's
                                #   loud confession — dump and stop
    beqz t1, 1f
    call emo_copy_out           # the copy lands in this arena
1:  call emo_retain             # the receive pool's claim (T18.1)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret
.Lcoa_zero:
    sd a0, 8(sp)             # the word, the dump's one live value
    mv a0, a1
    call emo_diag_dec        # the scan index
    li a0, 32
    call emo_console_emit
    la t0, emo_cur_slot      # the slot pointer, re-read after every
    ld t0, 0(t0)             #   crossing — the console's hook spends t0
    ld a0, 32(t0)
    call emo_diag_dec        # the mailbox's length
    li a0, 32
    call emo_console_emit
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld a0, 24(t0)
    call emo_diag_dec        # the ring's head
    li a0, 10
    call emo_console_emit
    la a0, msg_blocked
    la a1, msg_blocked_end
    call emo_fail
    ld ra, 0(sp)
    addi sp, sp, 16
    ret
|asm}

(* The allocator's exhaustion tail, per profile (EmoOS T5.1). A kernel
   image owns its processes end to end: a spawned process whose own
   arena ran dry dies alone — the loud report on the console, the slot
   ending done, the machine continuing — while the root's exhaustion is
   the machine-wide failure it always was. The user image's processes
   are the kernel's to track (the slot table is the kernel's), so its
   allocator reports through the gate's verb 5 and the kernel's shim
   owns the death. *)
(* The failure tail, per profile: the announce is shared
   (`emo_fail_start` above), the crossing is the profile's. A kernel
   image's fail ends at the SBI's poweroff — the machine's own loud
   end. A user pass's fail crosses the gate: the message rides the
   write verb whole (the gate stages it from the pass's own memory —
   the per-byte legacy shape the console hook's absence falls into was
   refused for its buffer-and-length and said nothing, A7.2's silence,
   which emo-desktop A9.1's windowed session needed said), then the
   heap-death route — the shim's loud report, the slot done, the
   machine continuing (T5.1). *)
(* The GC heap's doors (step 91, docs/gc-heap.md): the same doors the
   interpreter's eval and the c runtime answer, over the image's own
   .bss region. The convention is the raw-memory family's — tagged
   words in, tagged words out, the box adapters at the call sites — and
   the guards are the interpreter's, in the interpreter's order, the
   loud end being `emo_fail`'s announce. The binding table stays
   sorted by offset: `heap_blocks` answers in address order and the
   overlap checks read the neighbors; the generation rides the entry,
   reset when a released offset binds again — the interpreter's own
   rule. *)
let gc_doors_asm =
  {asm|
# ---- The GC heap's doors (step 91) ----

# emo_gc_live: a0 = a handle word. a0 = the bound entry ([off][gen]
# [kind][size], 32 bytes), the loud end otherwise: an even word, a
# generation the binding outgrew, and an unknown offset are the same
# stale-handle end the interpreter's E3050 names.
emo_gc_live:
    andi t0, a0, 1
    beqz t0, .Lgcl_even
    srli t1, a0, 1
    li t2, 0x1FFFFFFFFFF
    and t3, t1, t2          # the offset, 41 bits
    srli t4, a0, 42         # the generation
    la t5, emo_gc_bound_n
    ld t6, 0(t5)
    la t5, emo_gc_bound
.Lgcl_scan:
    beqz t6, .Lgcl_none
    ld a1, 0(t5)
    bne a1, t3, .Lgcl_next
    ld a1, 8(t5)
    bne a1, t4, .Lgcl_stale
    mv a0, t5               # the entry answers, not the handle
    ret
.Lgcl_next:
    addi t5, t5, 32
    addi t6, t6, -1
    j .Lgcl_scan
.Lgcl_even:
    la a0, msg_gc_even
    la a1, msg_gc_even_end
    call emo_fail
.Lgcl_stale:
    la a0, msg_gc_stale
    la a1, msg_gc_stale_end
    call emo_fail
.Lgcl_none:
    la a0, msg_gc_notlive
    la a1, msg_gc_notlive_end
    call emo_fail

# emo_gc_gen_at: a0 = a word offset. a0 = the generation the next
# binding of that offset takes: the entry's own generation moved one
# on (a slide's own words, rebound in place), one otherwise — the
# interpreter's `gc_next_gen`, which reads no other memory.
emo_gc_gen_at:
    la t0, emo_gc_bound_n
    ld t1, 0(t0)
    la t2, emo_gc_bound
.Lgga_scan:
    beqz t1, .Lgga_fresh
    ld t3, 0(t2)
    bne t3, a0, .Lgga_next
    ld a0, 8(t2)
    addi a0, a0, 1
    li t4, 0x3FFFFF
    ble a0, t4, .Lgga_out
    li a0, 1
.Lgga_out:
    ret
.Lgga_next:
    addi t2, t2, 32
    addi t1, t1, -1
    j .Lgga_scan
.Lgga_fresh:
    li a0, 1
    ret

# emo_gc_heap_new: a0 = the tagged word count. One arena per run; the
# metal's size guard is the region's own 131072 words — a real heap is
# finite and the door says so.
emo_gc_heap_new:
    andi t0, a0, -32
    ld t0, 8(t0)
    la t1, emo_gc_created
    ld t2, 0(t1)
    bnez t2, .Lgn_once
    bltz t0, .Lgn_neg
    li t3, 131072
    bgeu t0, t3, .Lgn_big
    la t3, emo_gc_limit
    sd t0, 0(t3)
    li t2, 1
    sd t2, 0(t1)
    mv a0, t0
    tail emo_box_i64
.Lgn_once:
    la a0, msg_gc_once
    la a1, msg_gc_once_end
    call emo_fail
.Lgn_neg:
    la a0, msg_gc_neg
    la a1, msg_gc_neg_end
    call emo_fail
.Lgn_big:
    la a0, msg_gc_big
    la a1, msg_gc_big_end
    call emo_fail

# emo_gc_heap_load: a0 = the tagged address.
emo_gc_heap_load:
    andi t0, a0, -32
    ld t0, 8(t0)
    la t1, emo_gc_limit
    ld t2, 0(t1)
    bgeu t0, t2, .Lgld_oob
    la t3, emo_gc_region
    slli t4, t0, 3
    add t3, t3, t4
    ld a0, 0(t3)
    tail emo_box_i64
.Lgld_oob:
    la a0, msg_gc_load_oob
    la a1, msg_gc_load_oob_end
    call emo_fail

# emo_gc_heap_store: a0 = the tagged address, a1 = the tagged word.
emo_gc_heap_store:
    andi t0, a0, -32
    ld t0, 8(t0)
    andi t1, a1, -32
    ld t1, 8(t1)
    la t2, emo_gc_limit
    ld t3, 0(t2)
    bgeu t0, t3, .Lgst_oob
    la t2, emo_gc_region
    slli t4, t0, 3
    add t2, t2, t4
    sd t1, 0(t2)
    ret
.Lgst_oob:
    la a0, msg_gc_store_oob
    la a1, msg_gc_store_oob_end
    call emo_fail

# emo_gc_heap_carve: a0 = the tagged address, a1 = the tagged size,
# a2 = the tagged kind. The guards in the interpreter's order, the
# neighbors read before the entry lands, the header word packed the
# interpreter's way.
emo_gc_heap_carve:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    andi t0, a0, -32
    ld s0, 8(t0)            # addr
    andi t0, a1, -32
    ld s1, 8(t0)            # n
    andi t0, a2, -32
    ld s2, 8(t0)            # kind
    la t0, emo_gc_created
    ld t1, 0(t0)
    beqz t1, .Lgcv_noheap
    li t1, 1
    beq s2, t1, .Lgcv_kok
    li t1, 2
    beq s2, t1, .Lgcv_kok
    li t1, 3
    beq s2, t1, .Lgcv_kok
    j .Lgcv_kind
.Lgcv_kok:
    bltz s1, .Lgcv_neg
    li t1, 8388608
    bgeu s1, t1, .Lgcv_big
    bltz s0, .Lgcv_oob
    add t1, s0, s1
    addi t1, t1, 1
    la t2, emo_gc_limit
    ld t3, 0(t2)
    bgt t1, t3, .Lgcv_oob
    la t2, emo_gc_bound_n
    ld s3, 0(t2)            # count
    la s4, emo_gc_bound     # the scan rides s4 to the insert position
    li t5, 0
.Lgcv_scan:
    bge t5, s3, .Lgcv_found
    ld t6, 0(s4)
    bgt t6, s0, .Lgcv_found
    addi s4, s4, 32
    addi t5, t5, 1
    j .Lgcv_scan
.Lgcv_found:
    beqz t5, .Lgcv_nonext
    ld t6, -32(s4)          # the previous block's offset
    ld a2, -8(s4)           # its size
    add a2, a2, t6
    addi a2, a2, 1          # its physical end
    bgt a2, s0, .Lgcv_overlap
.Lgcv_nonext:
    bge t5, s3, .Lgcv_insert
    ld a2, 0(s4)            # the next block's offset
    add a3, s0, s1
    addi a3, a3, 1          # this block's physical end
    bgt a3, a2, .Lgcv_overlap
.Lgcv_insert:
    mv a2, s3               # the shift: entry[j] = entry[j-1], down to i
.Lgcv_shift:
    bge t5, a2, .Lgcv_put
    la t6, emo_gc_bound
    slli a3, a2, 5
    add a3, t6, a3
    addi a4, a3, -32
    ld a5, 0(a4)
    sd a5, 0(a3)
    ld a5, 8(a4)
    sd a5, 8(a3)
    ld a5, 16(a4)
    sd a5, 16(a3)
    ld a5, 24(a4)
    sd a5, 24(a3)
    addi a2, a2, -1
    j .Lgcv_shift
.Lgcv_put:
    sd s0, 0(s4)
    li a2, 1
    sd a2, 8(s4)            # a fresh offset binds at generation one
    sd s2, 16(s4)
    sd s1, 24(s4)
    la t6, emo_gc_bound_n
    addi a2, s3, 1
    sd a2, 0(t6)
    la t6, emo_gc_region
    slli a2, s0, 3
    add t6, t6, a2
    li a3, 0xC0DE
    slli a3, a3, 48
    slli a4, s2, 46
    li a5, 0x1000000        # the generation, bit 24
    or a3, a3, a4
    or a3, a3, a5
    or a3, a3, s1
    sd a3, 0(t6)
    li a0, 0x40000000000    # the handle: (gen << 42) | (off << 1) | 1
    slli a1, s0, 1
    or a0, a0, a1
    ori a0, a0, 1
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 48
    tail emo_box_i64
.Lgcv_noheap:
    la a0, msg_gc_noheap
    la a1, msg_gc_noheap_end
    call emo_fail
.Lgcv_kind:
    la a0, msg_gc_ckind
    la a1, msg_gc_ckind_end
    call emo_fail
.Lgcv_neg:
    la a0, msg_gc_neg
    la a1, msg_gc_neg_end
    call emo_fail
.Lgcv_big:
    la a0, msg_gc_cbig
    la a1, msg_gc_cbig_end
    call emo_fail
.Lgcv_oob:
    la a0, msg_gc_coob
    la a1, msg_gc_coob_end
    call emo_fail
.Lgcv_overlap:
    la a0, msg_gc_overlap
    la a1, msg_gc_overlap_end
    call emo_fail

# emo_gc_heap_release: a0 = the tagged handle. The header zeroes, the
# binding leaves the table in place (the shift keeps the sort).
emo_gc_heap_release:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a0, -32
    ld t0, 8(t0)
    mv a0, t0
    call emo_gc_live        # a0 = the entry
    ld t1, 0(a0)            # the offset
    la t2, emo_gc_region
    slli t3, t1, 3
    add t2, t2, t3
    sd zero, 0(t2)
    la t3, emo_gc_bound
    sub t4, a0, t3
    srli t4, t4, 5          # the entry's index
    la t5, emo_gc_bound_n
    ld t6, 0(t5)
    mv a2, t4
.Lgre_shift:
    addi a3, a2, 1
    bge a3, t6, .Lgre_done
    slli a4, a2, 5
    add a4, t3, a4
    slli a5, a3, 5
    add a5, t3, a5
    ld a0, 0(a5)
    sd a0, 0(a4)
    ld a0, 8(a5)
    sd a0, 8(a4)
    ld a0, 16(a5)
    sd a0, 16(a4)
    ld a0, 24(a5)
    sd a0, 24(a4)
    addi a2, a2, 1
    j .Lgre_shift
.Lgre_done:
    addi t6, t6, -1
    sd t6, 0(t5)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_gc_heap_rebind: a0 = the tagged handle, a1 = the tagged new
# address. The binding moves, the words do not — the collector copies
# them through the raw lane itself.
emo_gc_heap_rebind:
    addi sp, sp, -96
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    andi t0, a0, -32
    ld s0, 8(t0)            # the handle word
    andi t0, a1, -32
    ld s1, 8(t0)            # the new address
    mv a0, s0
    call emo_gc_live        # a0 = the entry
    mv s2, a0
    ld s3, 24(a0)           # the size
    bltz s1, .Lgrb_oob
    add t1, s1, s3
    addi t1, t1, 1
    la t2, emo_gc_limit
    ld t3, 0(t2)
    bgt t1, t3, .Lgrb_oob
    la t2, emo_gc_bound_n
    ld s4, 0(t2)            # count
    la s5, emo_gc_bound     # scan ptr
    li t5, 0
.Lgrb_scan:
    bge t5, s4, .Lgrb_scanned
    beq s5, s2, .Lgrb_skip  # the moving block's own entry
    ld t6, 0(s5)            # off
    ld a2, 24(s5)           # size
    add a3, t6, a2          # off + size
    blt a3, s1, .Lgrb_skip  # ends before the new address
    add a4, s1, s3          # new + size
    blt a4, t6, .Lgrb_skip  # starts after the block
    j .Lgrb_overlap
.Lgrb_skip:
    addi s5, s5, 32
    addi t5, t5, 1
    j .Lgrb_scan
.Lgrb_scanned:
    ld s5, 0(s2)            # the old offset
    ld a5, 16(s2)           # the kind
    sd s5, 56(sp)
    sd a5, 64(sp)
    sd s3, 72(sp)
    # the generation: the entry at the new address is the mover itself
    # when a slide rebinds its own words, one otherwise
    mv a0, s1
    call emo_gc_gen_at      # a0 = gen (s-regs preserved by it)
    mv s3, a0
    # remove the old entry
    la t3, emo_gc_bound
    sub t4, s2, t3
    srli t4, t4, 5
    la t5, emo_gc_bound_n
    ld t6, 0(t5)
    mv a2, t4
.Lgrb_shift:
    addi a3, a2, 1
    bge a3, t6, .Lgrb_rmdone
    slli a4, a2, 5
    add a4, t3, a4
    slli a5, a3, 5
    add a5, t3, a5
    ld a0, 0(a5)
    sd a0, 0(a4)
    ld a0, 8(a5)
    sd a0, 8(a4)
    ld a0, 16(a5)
    sd a0, 16(a4)
    ld a0, 24(a5)
    sd a0, 24(a4)
    addi a2, a2, 1
    j .Lgrb_shift
.Lgrb_rmdone:
    addi t6, t6, -1
    sd t6, 0(t5)
    # the old header zeroes
    la t2, emo_gc_region
    slli t3, s5, 3
    add t2, t2, t3
    sd zero, 0(t2)
    # the new header: magic | kind << 46 | gen << 24 | size
    la t2, emo_gc_region
    slli t3, s1, 3
    add t2, t2, t3
    li a3, 0xC0DE
    slli a3, a3, 48
    ld a4, 64(sp)
    slli a4, a4, 46
    slli a5, s3, 24
    ld a2, 72(sp)
    or a3, a3, a4
    or a3, a3, a5
    or a3, a3, a2
    sd a3, 0(t2)
    # insert the entry at the new address, in sort
    la t2, emo_gc_bound_n
    ld s4, 0(t2)
    la s5, emo_gc_bound
    li t5, 0
.Lgrb_iscan:
    bge t5, s4, .Lgrb_ifound
    ld t6, 0(s5)
    bgt t6, s1, .Lgrb_ifound
    addi s5, s5, 32
    addi t5, t5, 1
    j .Lgrb_iscan
.Lgrb_ifound:
    mv a2, s4
.Lgrb_ishift:
    bge t5, a2, .Lgrb_iput
    la t6, emo_gc_bound
    slli a3, a2, 5
    add a3, t6, a3
    addi a4, a3, -32
    ld a5, 0(a4)
    sd a5, 0(a3)
    ld a5, 8(a4)
    sd a5, 8(a3)
    ld a5, 16(a4)
    sd a5, 16(a3)
    ld a5, 24(a4)
    sd a5, 24(a3)
    addi a2, a2, -1
    j .Lgrb_ishift
.Lgrb_iput:
    sd s1, 0(s5)
    sd s3, 8(s5)
    ld a2, 64(sp)
    sd a2, 16(s5)
    ld a2, 72(sp)
    sd a2, 24(s5)
    la t6, emo_gc_bound_n
    addi a2, s4, 1
    sd a2, 0(t6)
    # the new handle
    slli a0, s3, 42
    slli a1, s1, 1
    or a0, a0, a1
    ori a0, a0, 1
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 96
    tail emo_box_i64
.Lgrb_oob:
    la a0, msg_gc_roob
    la a1, msg_gc_roob_end
    call emo_fail
.Lgrb_overlap:
    la a0, msg_gc_overlap
    la a1, msg_gc_overlap_end
    call emo_fail

# emo_gc_heap_slide: a0 = the tagged pairs array. The pairs name every
# bound block in destination order, contiguous from zero; the host
# validates the whole slide before the first word moves.
emo_gc_heap_slide:
    addi sp, sp, -80
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    la t0, emo_gc_created
    ld t1, 0(t0)
    beqz t1, .Lgsl_noheap
    andi s0, a0, -32        # the pairs block
    ld t1, 8(s0)            # the element count
    andi t2, t1, 1
    bnez t2, .Lgsl_even
    la t3, emo_gc_bound_n
    ld t4, 0(t3)
    slli t5, t4, 1
    bne t5, t1, .Lgsl_names
    mv s1, t4               # the block count
    li s2, 0                # the expected destination
    li s3, 0                # i
    addi s4, s0, 16         # the elements cursor
    ld s5, 0(s0)            # the pairs' header word: the raw builder's
                            #   array marks itself -1 and its payloads lie
                            #   bare — a tagged array's elements ride box
                            #   cells and need the detag
.Lgsl_valid:
    bge s3, s1, .Lgsl_vdone
    ld a0, 0(s4)
    bgez s5, .Lgsl_htag
    j .Lgsl_hhave
.Lgsl_htag:
    andi t0, a0, -32
    ld a0, 8(t0)            # the handle word
.Lgsl_hhave:
    call emo_gc_live        # a0 = the entry
    ld t1, 24(a0)           # the size
    ld t2, 8(s4)
    bgez s5, .Lgsl_dtag
    j .Lgsl_dhave
.Lgsl_dtag:
    andi t2, t2, -32
    ld t2, 8(t2)            # the destination
.Lgsl_dhave:
    bne t2, s2, .Lgsl_dest
    add t3, t2, t1
    addi t3, t3, 1
    la t4, emo_gc_limit
    ld t5, 0(t4)
    bgt t3, t5, .Lgsl_oob
    la t4, emo_gc_stage
    slli t5, s3, 4
    add t4, t4, t5
    ld t6, 0(a0)
    sd t6, 0(t4)            # the old offset
    sd t2, 8(t4)            # the destination
    addi s2, s2, 1
    add s2, s2, t1
    addi s4, s4, 16
    addi s3, s3, 1
    j .Lgsl_valid
.Lgsl_vdone:
    li s3, 0                # the move pass
.Lgsl_move:
    bge s3, s1, .Lgsl_mdone
    la t0, emo_gc_stage
    slli t1, s3, 4
    add t0, t0, t1
    ld s4, 0(t0)            # the old offset
    ld s5, 8(t0)            # the destination
    la t2, emo_gc_bound
    li t3, 0
.Lgsl_find:
    ld a2, 0(t2)
    beq a2, s4, .Lgsl_found
    addi t2, t2, 32
    addi t3, t3, 1
    j .Lgsl_find
.Lgsl_found:
    ld a3, 24(t2)           # the size
    sd a3, 72(sp)
    ld a3, 16(t2)           # the kind
    sd a3, 64(sp)
    sd t3, 56(sp)           # the entry's index
    mv a0, s5
    call emo_gc_gen_at      # a0 = the generation
    mv t6, a0
    # copy slots 1..size
    la t0, emo_gc_region
    slli t1, s4, 3
    add t1, t0, t1          # the old words
    slli t2, s5, 3
    add t2, t0, t2          # the new words
    li t3, 1
.Lgsl_copy:
    ld a4, 72(sp)
    bge t3, a4, .Lgsl_copied
    slli a4, t3, 3
    add a5, t1, a4
    ld a0, 0(a5)
    add a5, t2, a4
    sd a0, 0(a5)
    addi t3, t3, 1
    j .Lgsl_copy
.Lgsl_copied:
    # remove the entry at the old offset
    la t3, emo_gc_bound
    ld t4, 56(sp)           # the entry's index
    la t5, emo_gc_bound_n
    ld t0, 0(t5)
    mv a2, t4
.Lgsl_shift:
    addi a3, a2, 1
    bge a3, t0, .Lgsl_rmdone
    slli a4, a2, 5
    add a4, t3, a4
    slli a5, a3, 5
    add a5, t3, a5
    ld a0, 0(a5)
    sd a0, 0(a4)
    ld a0, 8(a5)
    sd a0, 8(a4)
    ld a0, 16(a5)
    sd a0, 16(a4)
    ld a0, 24(a5)
    sd a0, 24(a4)
    addi a2, a2, 1
    j .Lgsl_shift
.Lgsl_rmdone:
    addi t0, t0, -1
    sd t0, 0(t5)
    # the old header zeroes
    la t0, emo_gc_region
    slli t1, s4, 3
    add t0, t0, t1
    sd zero, 0(t0)
    # the new header
    la t0, emo_gc_region
    slli t1, s5, 3
    add t0, t0, t1
    li a3, 0xC0DE
    slli a3, a3, 48
    ld a4, 64(sp)
    slli a4, a4, 46
    slli a5, t6, 24
    ld a2, 72(sp)
    or a3, a3, a4
    or a3, a3, a5
    or a3, a3, a2
    sd a3, 0(t0)
    # insert the entry at the destination, in sort
    la t2, emo_gc_bound_n
    ld a2, 0(t2)            # the count
    la t3, emo_gc_bound
    li t4, 0
.Lgsl_iscan:
    bge t4, a2, .Lgsl_ifound
    ld a5, 0(t3)
    bgt a5, s5, .Lgsl_ifound
    addi t3, t3, 32
    addi t4, t4, 1
    j .Lgsl_iscan
.Lgsl_ifound:
    mv a5, a2
.Lgsl_ishift:
    bge t4, a5, .Lgsl_iput
    la a0, emo_gc_bound
    slli a1, a5, 5
    add a0, a0, a1          # dst = bound + j*32
    addi a1, a0, -32        # src
    ld a2, 0(a1)
    sd a2, 0(a0)
    ld a2, 8(a1)
    sd a2, 8(a0)
    ld a2, 16(a1)
    sd a2, 16(a0)
    ld a2, 24(a1)
    sd a2, 24(a0)
    addi a5, a5, -1
    j .Lgsl_ishift
.Lgsl_iput:
    sd s5, 0(t3)            # the slot the scan stopped at
    sd t6, 8(t3)
    ld a0, 64(sp)
    sd a0, 16(t3)
    ld a0, 72(sp)
    sd a0, 24(t3)
    la t0, emo_gc_bound_n
    ld a1, 0(t0)
    addi a1, a1, 1
    sd a1, 0(t0)
    # the stage's old-offset slot answers the new handle
    slli a1, t6, 42
    slli a2, s5, 1
    or a1, a1, a2
    ori a1, a1, 1
    la t0, emo_gc_stage
    slli t1, s3, 4
    add t0, t0, t1
    sd a1, 0(t0)
    addi s3, s3, 1
    j .Lgsl_move
.Lgsl_mdone:
    # the answer: an Array of the new handles — one boxed Int64 cell
    # per element, the loop's state living in s-regs only (the box
    # allocates, and the allocator takes every temp it finds)
    mv s2, s1               # the count
    addi a0, s1, 1
    call emo_alloc          # a0 = the block
    mv s1, a0               # the block base
    addi t1, a0, 8
    sd s2, 0(t1)            # the length
    addi s3, a0, 16         # the element cursor
    la s4, emo_gc_stage     # the answers cursor
    li s5, 0
.Lgsl_ans:
    bge s5, s2, .Lgsl_adone
    ld a0, 0(s4)            # the new handle
    call emo_box_i64        # born claimed: the claim is the array's
    sd a0, 0(s3)
    addi s3, s3, 8
    addi s4, s4, 16
    addi s5, s5, 1
    j .Lgsl_ans
.Lgsl_adone:
    ori a0, s1, 8           # the Array word (kind 4)
    ld t1, 0(s1)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s1)            # the birth's own claim (T18.1)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 80
    ret
.Lgsl_noheap:
    la a0, msg_gc_noheap
    la a1, msg_gc_noheap_end
    call emo_fail
.Lgsl_even:
    la a0, msg_gc_even_pairs
    la a1, msg_gc_even_pairs_end
    call emo_fail
.Lgsl_names:
    la a0, msg_gc_names
    la a1, msg_gc_names_end
    call emo_fail
.Lgsl_dest:
    la a0, msg_gc_dest
    la a1, msg_gc_dest_end
    call emo_fail
.Lgsl_oob:
    la a0, msg_gc_soob
    la a1, msg_gc_soob_end
    call emo_fail

# ---- the checked accessors ----

# emo_gc_checked: a0 = the tagged handle, a1 = the tagged slot, a2 =
# the kind the door wants. a0 = the slot's address — the caller owns
# the load or the store.
emo_gc_checked:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    andi t0, a0, -32
    ld t0, 8(t0)            # the handle word
    andi s0, a1, -32
    ld s0, 8(s0)            # the slot
    mv s1, a2               # the kind arrives raw (the thin door's own)
    mv a0, t0
    call emo_gc_live        # a0 = the entry
    ld t1, 16(a0)           # the block's kind
    bne t1, s1, .Lgcc_kind
    ld t2, 24(a0)           # the size
    bltz s0, .Lgcc_slot
    bgt s0, t2, .Lgcc_slot
    ld t3, 0(a0)            # the offset
    slli t3, t3, 3
    slli t4, s0, 3
    add t3, t3, t4
    la a0, emo_gc_region
    add a0, a0, t3
    la t4, emo_gc_region
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    addi sp, sp, 32
    ret
.Lgcc_kind:
    la a0, msg_gc_kind
    la a1, msg_gc_kind_end
    call emo_fail
.Lgcc_slot:
    la a0, msg_gc_slot
    la a1, msg_gc_slot_end
    call emo_fail

emo_gc_struct_get:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the checked call takes
    li a2, 1                #   ra, and the tail below answers it
    call emo_gc_checked
    ld a0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64

emo_gc_struct_set:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a2, -32        # the word: the tagged cell detags to the
    ld t0, 8(t0)            #   payload the door stores raw
    sd t0, 8(sp)
    li a2, 1
    call emo_gc_checked
    ld t0, 8(sp)
    sd t0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

emo_gc_array_get:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the checked call takes
    li a2, 2                #   ra, and the tail below answers it
    call emo_gc_checked
    ld a0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64

emo_gc_array_set:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a2, -32        # the word: the tagged cell detags to the
    ld t0, 8(t0)            #   payload the door stores raw
    sd t0, 8(sp)
    li a2, 2
    call emo_gc_checked
    ld t0, 8(sp)
    sd t0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

emo_gc_float_array_get:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the checked call takes
    li a2, 3                #   ra, and the tail below answers it
    call emo_gc_checked
    ld a0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64

emo_gc_float_array_set:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a2, -32        # the bits: the tagged cell detags to the
    ld t0, 8(t0)            #   payload the door stores raw
    sd t0, 8(sp)
    li a2, 3
    call emo_gc_checked
    ld t0, 8(sp)
    sd t0, 0(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_gc_array_len: a0 = the tagged handle.
emo_gc_array_len:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the live call takes
    andi t0, a0, -32        #   ra, and the tail below answers it
    ld t0, 8(t0)
    mv a0, t0
    call emo_gc_live
    ld t1, 16(a0)
    li t2, 2
    bne t1, t2, .Lgcc_kind_j
    ld a0, 24(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64
.Lgcc_kind_j:
    la a0, msg_gc_kind
    la a1, msg_gc_kind_end
    call emo_fail

# emo_gc_block_kind / emo_gc_block_size: a0 = the tagged handle.
emo_gc_block_kind:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the live call takes
    andi t0, a0, -32        #   ra, and the tail below answers it
    ld t0, 8(t0)
    mv a0, t0
    call emo_gc_live
    ld a0, 16(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64

emo_gc_block_size:
    addi sp, sp, -16
    sd ra, 0(sp)            # the caller's return: the live call takes
    andi t0, a0, -32        #   ra, and the tail below answers it
    ld t0, 8(t0)
    mv a0, t0
    call emo_gc_live
    ld a0, 24(a0)
    ld ra, 0(sp)
    addi sp, sp, 16
    tail emo_box_i64

# ---- the float lane ----

# emo_gc_float_bits: a0 = the tagged Float64 cell. a0 = the bits.
emo_gc_float_bits:
    andi t0, a0, -32
    fld fa0, 8(t0)
    fmv.x.d a0, fa0
    tail emo_box_i64

# emo_gc_bits_float: a0 = the tagged Int64. a0 = the tagged Float64.
emo_gc_bits_float:
    andi t0, a0, -32
    ld a0, 8(t0)
    fmv.d.x fa0, a0
    tail emo_box_f64

# ---- the roots ----

# emo_gc_ref_new: a0 = the tagged word. One Ref cell, born with the
# creator's claim and the registry's: two counts, the second riding the
# roots table — the c runtime's root link, the metal's own words.
emo_gc_ref_new:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    andi t0, a0, -32
    ld s0, 8(t0)            # the value word
    li a0, 1
    call emo_alloc          # a0 = the cell
    sd s0, 8(a0)
    ori s1, a0, 24          # the Ref word (kind 12)
    mv a0, s1
    call emo_retain         # the creator's claim
    la t0, emo_gc_roots_n
    ld t1, 0(t0)
    li t2, 4096
    bgeu t1, t2, .Lgrn_full
    la t3, emo_gc_roots
    slli t4, t1, 3
    add t3, t3, t4
    sd s1, 0(t3)
    addi t1, t1, 1
    sd t1, 0(t0)
    mv a0, s1
    call emo_retain         # the registry's claim
    mv a0, s1
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret
.Lgrn_full:
    la a0, msg_gc_rootsfull
    la a1, msg_gc_rootsfull_end
    call emo_fail

# emo_gc_ref_read: a0 = the tagged Ref. a0 = the tagged word.
emo_gc_ref_read:
    andi t0, a0, -32
    ld a0, 8(t0)
    tail emo_box_i64

# emo_gc_ref_write: a0 = the tagged Ref, a1 = the tagged word.
emo_gc_ref_write:
    andi t0, a0, -32
    andi t1, a1, -32
    ld t1, 8(t1)
    sd t1, 8(t0)
    ret

# emo_gc_ref_roots: an Array of the root words, registration order —
# the elements are the Ref words themselves, no boxing.
emo_gc_ref_roots:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    la t0, emo_gc_roots_n
    ld s1, 0(t0)
    addi a0, s1, 1
    call emo_alloc
    mv s2, a0               # the block base
    addi t1, a0, 8
    sd s1, 0(t1)
    la s0, emo_gc_roots     # the registry's cursor
    addi s3, s2, 16         # the element cursor
.Lgrr_loop:
    la t4, emo_gc_roots
    slli t5, s1, 3
    add t5, t4, t5
    bgeu s0, t5, .Lgrr_done
    ld a0, 0(s0)
    call emo_retain           # the array holds every Ref word it lists
                              #   (T18.1) — the registry's residents are
                              #   the bindings', never the listing's
    sd a0, 0(s3)
    addi s3, s3, 8
    addi s0, s0, 8
    j .Lgrr_loop
.Lgrr_done:
    ori a0, s2, 8
    ld t1, 0(s2)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s2)              # the birth's own claim (T18.1); the
                              #   handles are immediates, no claims ride
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

# ---- the heap's own queries ----

# emo_gc_heap_blocks: an Array of the handles, address order — the
# table's own order.
emo_gc_heap_blocks:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    la t0, emo_gc_bound_n
    ld s1, 0(t0)
    addi a0, s1, 1
    call emo_alloc
    mv s2, a0               # the block base
    addi t1, a0, 8
    sd s1, 0(t1)
    la s0, emo_gc_bound     # the entry cursor
    addi s3, s2, 16         # the element cursor
.Lgbk_loop:
    la t4, emo_gc_bound
    slli t5, s1, 5
    add t5, t4, t5
    bgeu s0, t5, .Lgbk_done
    ld t0, 0(s0)            # the offset
    ld t1, 8(s0)            # the generation
    slli t1, t1, 42
    slli t0, t0, 1
    or a0, t0, t1
    ori a0, a0, 1
    call emo_box_i64        # born claimed: the claim is the array's
    sd a0, 0(s3)
    addi s3, s3, 8
    addi s0, s0, 32
    j .Lgbk_loop
.Lgbk_done:
    ori a0, s2, 8
    ld t1, 0(s2)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s2)            # the birth's own claim (T18.1)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

# emo_gc_heap_words: the physical sum — every block's size plus its
# header word.
emo_gc_heap_words:
    la t0, emo_gc_bound_n
    ld t1, 0(t0)
    la t2, emo_gc_bound
    li t3, 0
.Lgw_loop:
    beqz t1, .Lgw_done
    ld t4, 24(t2)
    addi t4, t4, 1
    add t3, t3, t4
    addi t2, t2, 32
    addi t1, t1, -1
    j .Lgw_loop
.Lgw_done:
    mv a0, t3
    tail emo_box_i64

# ---- the raise (step 91) ----

# emo_make_exception_data: a0 = the message String, a1 = the data Map;
# a0 = the message when the map is empty, else a fresh String carrying
# the message and the debug form of the data — the interpreter's
# ` (data: {...})` suffix.
    .globl emo_make_exception_data
emo_make_exception_data:
    addi sp, sp, -64
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    mv s0, a0
    mv s1, a1
    andi t0, s1, -32
    ld t0, 16(t0)           # the Map's entry count
    beqz t0, .Lmed_same
    mv a0, s1
    call emo_to_string      # the data's rendering, claimed
    mv s2, a0
    mv a0, s0
    la a1, emo_s_data_open
    ori a1, a1, 4
    call emo_string_concat  # message + " (data: "
    mv s3, a0
    mv a0, s3
    mv a1, s2
    call emo_string_concat  # + rendered data
    mv s4, a0
    mv a0, s4
    la a1, emo_s_rparen
    ori a1, a1, 4
    call emo_string_concat  # + ")"
    mv s0, a0
    mv a0, s2
    call emo_release
    mv a0, s3
    call emo_release
    mv a0, s4
    call emo_release
    mv a0, s0
    j .Lmed_out
.Lmed_same:
    mv a0, s0
.Lmed_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 64
    ret

# emo_raise: a0 = the exception value. The message is the instance's
# first field; a String renders whole, anything else names itself, and
# the tail is `emo_fail`'s — the profile's own loud end.
emo_raise:
    andi t0, a0, -32
    andi t1, a0, 31         # the word tag decides the shape
    li t2, 4                # a String (kind 2)
    beq t1, t2, .Lrs_str
    li t2, 14               # an Instance (kind 7): the user's
    beq t1, t2, .Lrs_inst   #   `Exception.new` — field 0 is the message
    j .Lrs_plain
.Lrs_str:
    ld a1, 8(t0)            # the length
    addi a0, t0, 16         # the bytes
    add a1, a0, a1
    tail emo_fail
.Lrs_inst:
    ld a0, 16(t0)           # the message word
    andi t0, a0, -32
    andi t1, a0, 31
    li t2, 4
    beq t1, t2, .Lrs_str
    j .Lrs_plain
.Lrs_plain:
    la a0, msg_gc_raise
    la a1, msg_gc_raise_end
    tail emo_fail

# ---- the doors' words ----

    .section .rodata
msg_gc_even:
    .ascii "the word is even, but a handle is odd"
msg_gc_even_end:
msg_gc_stale:
    .ascii "the handle is stale — the binding has moved on"
msg_gc_stale_end:
msg_gc_notlive:
    .ascii "the handle does not name a live block"
msg_gc_notlive_end:
msg_gc_once:
    .ascii "`heap_new` makes one arena per run"
msg_gc_once_end:
msg_gc_neg:
    .ascii "the GC heap refuses a negative size"
msg_gc_neg_end:
msg_gc_big:
    .ascii "the arena is past the GC heap's size guard"
msg_gc_big_end:
msg_gc_load_oob:
    .ascii "`heap_load` reaches a word outside the arena"
msg_gc_load_oob_end:
msg_gc_store_oob:
    .ascii "`heap_store` reaches a word outside the arena"
msg_gc_store_oob_end:
msg_gc_noheap:
    .ascii "`heap_carve` reaches a heap no `heap_new` has made"
msg_gc_noheap_end:
msg_gc_ckind:
    .ascii "`heap_carve` refuses a kind that is not 1, 2, or 3"
msg_gc_ckind_end:
msg_gc_cbig:
    .ascii "the block is past the GC heap's size guard"
msg_gc_cbig_end:
msg_gc_coob:
    .ascii "`heap_carve` reaches words outside the arena"
msg_gc_coob_end:
msg_gc_overlap:
    .ascii "the block overlaps a bound block"
msg_gc_overlap_end:
msg_gc_roob:
    .ascii "`heap_rebind` reaches words outside the arena"
msg_gc_roob_end:
msg_gc_kind:
    .ascii "the door reaches a block of the wrong kind"
msg_gc_kind_end:
msg_gc_slot:
    .ascii "the door reaches a slot outside the block"
msg_gc_slot_end:
msg_gc_even_pairs:
    .ascii "`heap_slide` expects an even count of pairs"
msg_gc_even_pairs_end:
msg_gc_names:
    .ascii "`heap_slide` must name every bound block, destination order"
msg_gc_names_end:
msg_gc_dest:
    .ascii "`heap_slide` expects the destinations contiguous from zero"
msg_gc_dest_end:
msg_gc_soob:
    .ascii "`heap_slide` reaches words outside the arena"
msg_gc_soob_end:
msg_gc_rootsfull:
    .ascii "the root table is full"
msg_gc_rootsfull_end:
msg_gc_raise:
    .ascii "uncaught exception"
msg_gc_raise_end:

    .section .text
|asm}

let fail_asm ~(profile : string) : string =
  match profile with
  | "kernel" ->
      {asm|
    .section .text
    .globl emo_fail
emo_fail:
    call emo_fail_start
    # The refusal is the run's outcome, and the runner reads it off
    # QEMU's exit status: the virt machine's test finisher — a word
    # store at 0x100000 — ends the emulator with the exit code riding
    # the word's high half, and 70 is a runtime failure's own on every
    # hosted target. A board has no finisher and the store there may
    # fault, so stvec faces this poweroff for the store's one breath
    # (interrupts off, so only that fault can take it); the SBI
    # shutdown behind it is the door every image has, and where the
    # finisher stood it never runs.
    csrci sstatus, 2
    la t0, .Lfail_off
    csrw stvec, t0
    li t0, 0x100000
    li t1, 0x00463333
    sw t1, 0(t0)
    # QEMU's test finisher queues a host shutdown carrying the exit
    # code and does not keep the word: read it back. Where the readback
    # differs, the finisher owns the exit and the machine waits for the
    # host's end — an immediate SBI poweroff reaches OpenSBI's own
    # finisher store, which raced this exit code with a 0 under load. A
    # board without the device keeps the word in RAM, so the readback
    # matches and its SBI poweroff behind .Lfail_off runs.
    lw t2, 0(t0)
    beq t2, t1, .Lfail_off
.Lfail_wait:
    wfi
    j .Lfail_wait
    .align 2                # stvec's low two bits are the mode, not the address
.Lfail_off:
    li a7, 8
    ecall                    # the SBI poweroff
.Lfail_park:
    wfi
    j .Lfail_park
|asm}
  (* The app profile is the user world's shape in every byte but the
     sizing (emo-desktop A12.1): a disk ELF's arena is the run the
     spawn claimed, so its .bss heap is the const region's host and
     little more — the smaller reservation keeps the image's span, and
     with it the exec's image run, off the allocator's back. *)
  | "user" | "app" ->
      {asm|
    .section .text
    .globl emo_fail
emo_fail:
    # a spawned pass's refusal ends only that pass — the interpreter's
    # own rule (the whole program was ending here, sentence and all) —
    # and the boot pass's refusal is the program's outcome
    la t0, emo_cur_slot
    ld t0, 0(t0)
    ld t1, 8(t0)
    li t2, 1
    bne t1, t2, emo_process_done
    addi sp, sp, -32
    sd ra, 0(sp)
    sd a0, 8(sp)
    sd a1, 16(sp)
    la a0, msg_prefix
    la a1, msg_prefix_end
    call emo_print_bytes
    ld a0, 8(sp)
    ld a1, 16(sp)
    call emo_print_bytes
    la a0, emo_fail_nl
    addi a1, a0, 1
    call emo_print_bytes
    ld s2, 8(sp)             # the message's pair parks in s2/s3 for the
    ld s3, 16(sp)            #   kernel's heap route: the ring's chunks
                             #   wait for a service's turn the death may
                             #   never grant, and the report prints the
                             #   error whole instead of `user heap N gone`
                             #   alone (the arena track's eyes)
    li a7, 5
    ecall                    # the heap-death route (T5.1)
.Lfail_park:
    wfi
    j .Lfail_park

# emo_fail_write: a0 = start, a1 = end; one write verb, whole.
emo_fail_write:
    mv t0, a0
    sub a1, a1, a0
    mv a0, t0
    li a7, 1
    ecall
    ret
|asm}
  | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")

(* The root's arena end and the const region's bounds, per profile
   (emo-desktop A9.1's find): the const region is the heap's top 64 KiB,
   descending from just below the freelist head word the heap carries at
   its end. The user image's root ends below the region — its spawn's
   carve is dead code (the hooks are parked), so no child ever receives
   the region, and the root's own bump ends at its floor. The kernel
   profile keeps the root's end at the heap's end: its bare-metal spawn
   carves live blocks from that end downward, and its const region is
   built once at startup from the top — a program whose root bumped into
   the region before the consts built could collide, and none does (the
   builds are startup, the root's bump a few KiB of a 4 MiB heap; the
   bound is CHECK.md's). *)
let init_tail_asm ~(profile : string) : string =
  (* the region's floor rides as a token (the arena track's answer):
     the const demand is counted during the program's emission, which
     runs after this text lands in the buffer, and [emit] swaps the
     token for the number before the assembly leaves. With no demand
     beyond the scalar consts' bound the token is the 64 KiB the tail
     has always named, every image the same bytes it was. *)
  let floor = "CONST_REGION_FLOOR_IMM" in
  match profile with
  | "kernel" ->
      Printf.sprintf
        {|emo_runtime_init_tail:
    la t1, emo_procs        # the root's slot — named here, never carried
                            #   across the call (the caller's t1 is its own)
    la t0, emo_heap_end
    sd t0, 584(t1)          # the root's arena end: the heap's end — the
                            #   bare-metal spawn carves live blocks from
                            #   it downward
    sd zero, 592(t1)        # nothing sent; the root's arena is never
    sd zero, 600(t1)        # claimed, so nothing reclaims it (T5.2)
    sd zero, 864(t1)        # and its stack is the boot stack, no block (T5.3)
    sd zero, 872(t1)        # and its space is the kernel's own table (T6.2),
                            # until the boot pass adopts its own
    la t0, emo_heap_end
    li t2, -8
    add t0, t0, t2
    la t1, emo_const_cur
    sd t0, 0(t1)            # the const region's cursor, at its top (the
                            #   heap's freelist head word stays above it)
    la t0, emo_heap_end
    li t2, %s
    add t0, t0, t2
    la t1, emo_const_lim
    sd t0, 0(t1)            # and its floor, the const demand's region down
    ret
|}
        floor
  | "user" | "app" ->
      Printf.sprintf
        {|emo_runtime_init_tail:
    la t1, emo_procs        # the root's slot — named here, never carried
                            #   across the call
    # the arena end (emo-desktop A11.1): the boot image's root ends at
    # the const region's floor, but an exec'd disk ELF's arena is the
    # run the spawn claimed — the delta word is the tell, and an exec'd
    # image leaves the end the spawn wrote, the hand's words whole
    li t0, 0x87fff048
    ld t0, 0(t0)
    bnez t0, 9f
    la t0, emo_heap_end
    li t2, %s
    add t0, t0, t2
    sd t0, 584(t1)          # the root's arena end: the region below the
                            #   heap's end — the span above it is the const
                            #   region's (the words follow), the root's own
                            #   bump ends at its floor, and the spawn's
                            #   carve is dead code in this image (the
                            #   hooks are parked), so no child ever
                            #   receives the region either
9:
    sd zero, 592(t1)        # nothing sent; the root's arena is never
    sd zero, 600(t1)        # claimed, so nothing reclaims it (T5.2)
    sd zero, 864(t1)        # and its stack is the boot stack, no block (T5.3)
    sd zero, 872(t1)        # and its space is the kernel's own table (T6.2),
                            # until the boot pass adopts its own
    la t0, emo_heap_end
    li t1, -8
    add t0, t0, t1
    la t1, emo_const_cur
    sd t0, 0(t1)            # the const region's cursor, at its top (the
                            #   heap's freelist head word stays above it)
    la t0, emo_heap_end
    li t1, %s
    add t0, t0, t1
    la t1, emo_const_lim
    sd t0, 0(t1)            # and its floor, the const demand's region down
    ret
|}
        floor floor
  | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")

(* The metal's Map (step 91): the c runtime's hash map in the metal's
   words. One identity cell (kind 13, tag 26) over [count][cap][entries]
   [mask][buckets] — the entries a plain arena block of {key, value,
   next} triples, the buckets the head indices. The keys' legal kinds
   are the c host's own (Bool, Char, Int64, Float64, String), the find a
   bucket walk over the deep equality, and keys() answers in insertion
   order — the entries array's own order — with remove compacting left.
   The map owns its entries' words; the release walk takes them back
   with the two backing blocks. *)
let map_asm =
  {asm|
# ---- The Map (step 91) ----

# emo_map_new_empty: a0 = the map, refcount 1, the caller's claim.
emo_map_new_empty:
    addi sp, sp, -16
    sd ra, 0(sp)
    li a0, 6                # the tag + the five fields
    li a1, 0
    li a2, 26               # the Map's word tag (kind 13)
    li a3, 0
    call emo_ident_new      # refcount 1, the requested count — the
                            #   block may come off the freelist, so the
                            #   fields zero here, not in ident_new
    andi t0, a0, -32
    sd zero, 8(t0)
    sd zero, 16(t0)
    sd zero, 24(t0)
    sd zero, 32(t0)
    sd zero, 40(t0)
    sd zero, 48(t0)
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# emo_map_key_ok: a0 = a word. a0 = 1 when the kind may key a map.
emo_map_key_ok:
    andi t0, a0, 7
    li t1, 1
    beq t0, t1, .Lmko_yes   # Bool
    li t1, 3
    beq t0, t1, .Lmko_yes   # Char
    srli t1, a0, 1
    andi t1, t1, 0xF
    beqz t1, .Lmko_yes      # the Int64 cell
    li t2, 1
    beq t1, t2, .Lmko_yes   # Float64
    li t2, 2
    beq t1, t2, .Lmko_yes   # String
    # the raw Int64: a raw array's element read answers the payload bare,
    # an odd word whose kind bits name nothing — the same value its box
    # carries, so the map takes it and key_eq matches the two shapes
    andi t2, a0, 1
    beqz t2, .Lmko_no
    j .Lmko_yes
.Lmko_no:
    li a0, 0
    ret
.Lmko_yes:
    li a0, 1
    ret

# emo_map_hash: a0 = the key. a0 = the mixed hash — the buckets never
# escape, so any deterministic mix serves; the iteration order is the
# entries array's own. A leaf: the caller's temps are its own.
emo_map_hash:
    andi t0, a0, 1
    beqz t0, .Lmh_ptr
    mv t3, a0
    j .Lmh_mix
.Lmh_ptr:
    srli t0, a0, 1
    andi t0, t0, 0xF
    beqz t0, .Lmh_i64
    li t1, 1
    beq t0, t1, .Lmh_f64
    # the String's FNV-1a
    andi t0, a0, -32
    ld t1, 8(t0)
    addi t2, t0, 16
    li t3, 0xCBF29CE484222325
.Lmh_s:
    beqz t1, .Lmh_mix
    lbu t4, 0(t2)
    xor t3, t3, t4
    li t5, 0x100000001B3
    mul t3, t3, t5
    addi t2, t2, 1
    addi t1, t1, -1
    j .Lmh_s
.Lmh_i64:
    andi t0, a0, -32
    ld t3, 8(t0)
    j .Lmh_mix
.Lmh_f64:
    andi t0, a0, -32
    ld t3, 8(t0)            # the bits mix as they lie
.Lmh_mix:
    li t4, 0x9E3779B97F4A7C15
    mul t3, t3, t4
    srli t4, t3, 29
    xor t3, t3, t4
    mv a0, t3
    ret

# emo_map_key_eq: a0, a1 = two key words. a0 = 1 when equal. A leaf.
emo_map_key_eq:
    andi t0, a0, 1
    andi t1, a1, 1
    bnez t0, .Lmke_a0imm
    bnez t1, .Lmke_mix_b0   # a cell against a bare word: the Int64's
    j .Lmke_ptrs            #   two shapes, matched by payload below
.Lmke_a0imm:
    bnez t1, .Lmke_imms
    srli t3, a1, 1
    andi t3, t3, 0xF
    beqz t3, .Lmke_mix_b    # the cell (a1) is an Int64: its payload
    j .Lmke_no              #   against the bare word (a0)
.Lmke_mix_b0:
    srli t2, a0, 1
    andi t2, t2, 0xF
    beqz t2, .Lmke_mix_a    # the cell (a0) is an Int64: its payload
    j .Lmke_no              #   against the bare word (a1)
.Lmke_imms:
    beq a0, a1, .Lmke_yes
    j .Lmke_no
.Lmke_ptrs:
    srli t2, a0, 1
    andi t2, t2, 0xF
    srli t3, a1, 1
    andi t3, t3, 0xF
    bne t2, t3, .Lmke_mixed
    beqz t2, .Lmke_i64
    li t4, 1
    beq t2, t4, .Lmke_f64
    li t4, 2
    beq t2, t4, .Lmke_str
    j .Lmke_no
.Lmke_mixed:
    # the box and the bare payload of one Int64 — the raw array's
    # element read answers the bare word, the box carries it inside;
    # one value, two shapes, equal keys
    beqz t2, .Lmke_mix_a
    beqz t3, .Lmke_mix_b
    j .Lmke_no
.Lmke_mix_a:
    andi t2, a1, 1
    beqz t2, .Lmke_no
    srli t4, a0, 31
    beqz t4, .Lmke_no       # the cell side must be a real RAM address:
    andi t0, a0, -32        #   a bare 0 or 1 wears kind bits 0 too
    ld t0, 8(t0)
    beq t0, a1, .Lmke_yes
    j .Lmke_no
.Lmke_mix_b:
    andi t2, a0, 1
    beqz t2, .Lmke_no
    srli t4, a1, 31
    beqz t4, .Lmke_no       # the cell side must be a real RAM address
    andi t1, a1, -32
    ld t1, 8(t1)
    beq t1, a0, .Lmke_yes
    j .Lmke_no
.Lmke_i64:
    srli t4, a0, 31
    beqz t4, .Lmke_i64_a    # a bare word wearing kind bits zero: its
    srli t4, a1, 31         #   value IS the word, no cell behind it
    beqz t4, .Lmke_i64_b
    andi t0, a0, -32
    ld t0, 8(t0)
    andi t1, a1, -32
    ld t1, 8(t1)
    beq t0, t1, .Lmke_yes
    j .Lmke_no
.Lmke_i64_a:
    andi t0, a1, -32
    ld t0, 8(t0)
    beq t0, a0, .Lmke_yes
    j .Lmke_no
.Lmke_i64_b:
    andi t0, a0, -32
    ld t0, 8(t0)
    beq t0, a1, .Lmke_yes
    j .Lmke_no
.Lmke_f64:
    andi t0, a0, -32
    fld ft0, 8(t0)
    fmv.x.d t0, ft0
    andi t1, a1, -32
    fld ft1, 8(t1)
    fmv.x.d t1, ft1
    beq t0, t1, .Lmke_yes
    j .Lmke_no
.Lmke_str:
    andi t0, a0, -32
    andi t1, a1, -32
    ld t2, 8(t0)
    ld t3, 8(t1)
    bne t2, t3, .Lmke_no
    addi t0, t0, 16
    addi t1, t1, 16
.Lmke_s:
    beqz t2, .Lmke_yes
    lbu t4, 0(t0)
    lbu t5, 0(t1)
    bne t4, t5, .Lmke_no
    addi t0, t0, 1
    addi t1, t1, 1
    addi t2, t2, -1
    j .Lmke_s
.Lmke_yes:
    li a0, 1
    ret
.Lmke_no:
    li a0, 0
    ret

# emo_map_find: a0 = the map, a1 = the key. a0 = the entry's index or -1.
emo_map_find:
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    andi s0, a0, -32
    mv s1, a1
    ld s2, 32(s0)           # the entries
    beqz s2, .Lmf_none
    ld s3, 16(s0)           # the count
    li s4, 0
.Lmf_loop:
    bge s4, s3, .Lmf_none
    slli t0, s4, 3
    slli t1, s4, 4
    add t0, t0, t1          # the entry's 24-byte stride
    add t0, s2, t0
    ld a0, 0(t0)
    mv a1, s1
    call emo_map_key_eq
    beqz a0, .Lmf_next
    mv a0, s4
    j .Lmf_out
.Lmf_next:
    addi s4, s4, 1
    j .Lmf_loop
.Lmf_none:
    li a0, -1
.Lmf_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    addi sp, sp, 48
    ret

# emo_map_store: a0 = the map, a1 = the key, a2 = the value. The hit
# replaces with the barrier (the new claims land before the old drop);
# the miss grows the table when full, appends, and the map takes the
# key's and the value's claims. a0 = the map. The grow's rehash keeps
# its loop state on the frame — the hash call takes every temp, and the
# old blocks re-read from the cell they still live in.
emo_map_store:
    addi sp, sp, -96
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    mv s0, a0
    mv s1, a1
    mv s2, a2
    mv a0, s0
    mv a1, s1
    call emo_map_find       # a0 = the index or -1
    bgez a0, .Lms_hit
    # the miss
    andi t0, s0, -32
    ld t1, 16(t0)           # the count
    ld t2, 24(t0)           # the cap
    bgeu t1, t2, .Lms_grow
    j .Lms_append
.Lms_hit:
    mv s3, a0               # the hit's index
    andi t0, s0, -32
    ld t1, 32(t0)           # the entries
    slli t2, s3, 3
    slli t3, s3, 4
    add t2, t2, t3
    add s3, t1, t2          # the entry, riding s3 across the calls —
                            #   the retain and the release take the temps
    mv a0, s1
    call emo_retain         # the new key's claim first
    mv a0, s2
    call emo_retain         # then the new value's
    ld a0, 0(s3)
    call emo_release        # the old key drops
    ld a0, 8(s3)
    call emo_release        # the old value drops
    sd s1, 0(s3)
    sd s2, 8(s3)
    mv a0, s0
    call emo_retain         # the answer is a claim of the map itself
    j .Lms_out
.Lms_grow:
    andi t0, s0, -32
    ld t2, 24(t0)           # the cap
    beqz t2, .Lms_cap8
    slli t3, t2, 1          # the cap doubles
    j .Lms_have
.Lms_cap8:
    li t3, 8
.Lms_have:
    mv s5, t3               # the new cap, across the two allocs
    slli t4, t3, 1
    add t4, t4, t3          # ncap * 3 words
    mv a0, t4
    call emo_alloc
    mv s3, a0               # the new entries block
    mv a0, s5
    call emo_alloc
    mv s4, a0               # the new buckets block
    mv t5, s4
    mv t6, s5
.Lms_fill:
    beqz t6, .Lms_filled
    li t0, -1
    sd t0, 0(t5)
    addi t5, t5, 8
    addi t6, t6, -1
    j .Lms_fill
.Lms_filled:
    andi t0, s0, -32
    ld t5, 32(t0)           # the old entries
    beqz t5, .Lms_swap
    ld t1, 16(t0)           # the count
    sd t1, 72(sp)           # the rehash's count, on the frame
    sd zero, 80(sp)         # the rehash's index
    addi t1, s5, -1
    sd t1, 88(sp)           # the rehash's mask
.Lms_rehash:
    ld t1, 80(sp)
    ld t2, 72(sp)
    bge t1, t2, .Lms_oldfree
    andi t0, s0, -32
    ld t3, 32(t0)           # the old entries, still in the cell
    slli t4, t1, 3
    slli t5, t1, 4
    add t4, t4, t5
    add t4, t3, t4          # the old entry
    ld a0, 0(t4)
    call emo_map_hash
    ld t1, 88(sp)
    and a0, a0, t1
    slli a0, a0, 3
    add a0, s4, a0          # the new bucket slot
    ld a5, 0(a0)
    ld t1, 80(sp)
    slli t2, t1, 3
    slli t3, t1, 4
    add t2, t2, t3
    add t2, s3, t2          # the new entry slot
    # the key and the value ride across too: the hash's leaf spent the
    # temps, so the old entry re-derives from the cell it still sits in
    andi t0, s0, -32
    ld t5, 32(t0)           # the old entries
    slli t3, t1, 3
    mv t4, t1
    slli t4, t4, 4
    add t3, t3, t4
    add t3, t5, t3          # the old entry, again
    ld t4, 0(t3)
    sd t4, 0(t2)            # the key
    ld t4, 8(t3)
    sd t4, 8(t2)            # the value
    sd a5, 16(t2)           # next
    sd t1, 0(a0)            # the head
    addi t1, t1, 1
    sd t1, 80(sp)
    j .Lms_rehash
.Lms_oldfree:
    andi t0, s0, -32
    ld t5, 32(t0)           # the old entries
    beqz t5, .Lms_swap
    emo_irq_save t6         # masked: restore headers and push old blocks
    ld t4, 24(t0)           # old cap
    slli t1, t4, 1
    add t1, t1, t4          # old cap * 3
    sd t1, 0(t5)            # restore allocator count header
    la t1, emo_cur_slot
    ld t1, 0(t1)
    ld t2, 584(t1)          # the arena's end
    ld t3, -8(t2)
    sd t3, 8(t5)
    sd t5, -8(t2)           # the old entries home
    ld t5, 48(t0)           # the old buckets
    sd t4, 0(t5)            # restore allocator count header (old cap)
    ld t3, -8(t2)
    sd t3, 8(t5)
    sd t5, -8(t2)           # and the old buckets after them
    emo_irq_restore t6
.Lms_swap:
    andi t0, s0, -32
    sd s3, 32(t0)           # the new entries
    sd s4, 48(t0)           # the new buckets
    addi t1, s5, -1
    sd t1, 40(t0)           # the new mask
    sd s5, 24(t0)           # the new cap
.Lms_append:
    andi t0, s0, -32
    ld t1, 16(t0)           # the count (fresh after a grow)
    ld t2, 32(t0)           # the entries
    slli t3, t1, 3
    slli t4, t1, 4
    add t3, t3, t4          # i * 24
    add s3, t2, t3          # the entry slot, across the hash — the
                            #   hash is a leaf and takes every temp
    mv a0, s1
    call emo_map_hash
    andi t0, s0, -32        # the cell re-reads after the leaf
    ld t3, 40(t0)           # the mask
    and a0, a0, t3
    slli a0, a0, 3
    ld t5, 48(t0)           # the buckets
    add t5, t5, a0          # the bucket slot
    ld a2, 0(t5)            # the old head
    sd a2, 16(s3)           # entry.next
    ld t6, 16(t0)           # the count, the entry's index
    sd t6, 0(t5)            # buckets[b] = i
    sd s1, 0(s3)            # entry.key
    sd s2, 8(s3)            # entry.value
    addi t6, t6, 1
    sd t6, 16(t0)           # the count rises
    mv a0, s1
    call emo_retain         # the map takes the key's claim
    mv a0, s2
    call emo_retain         # and the value's
    mv a0, s0
    call emo_retain         # the answer is a claim of the map itself
.Lms_out:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 96
    ret

# emo_map_get: a0 = the map, a1 = the key. a0 = the value's word, the
# caller's claim taken; a missing key is the loud end.
emo_map_get:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a0
    mv s1, a1
    mv a0, s1               # the key's kind is what the door checks
    call emo_map_key_ok
    beqz a0, .Lmg_bad
    mv a0, s0
    mv a1, s1
    call emo_map_find
    bgez a0, 1f
    la a0, msg_map_nokey
    la a1, msg_map_nokey_end
    call emo_fail
1:
    andi t0, s0, -32
    ld t1, 32(t0)           # the entries
    slli t2, a0, 3
    slli t3, a0, 4
    add t2, t2, t3
    add t2, t1, t2          # the entry
    ld a0, 8(t2)            # the value's word
    call emo_retain         # the caller's claim
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret
.Lmg_bad:
    la a0, msg_map_keyrule
    la a1, msg_map_keyrule_end
    call emo_fail

# emo_map_has: a0 = the map, a1 = the key. a0 = the Bool immediate; a
# foreign key's kind holds nothing, the c host's own answer.
emo_map_has:
    addi sp, sp, -32
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    mv s0, a0
    mv s1, a1
    mv a0, s1               # the key's kind is what the door checks
    call emo_map_key_ok
    beqz a0, .Lmh2_no
    mv a0, s0
    mv a1, s1
    call emo_map_find
    bgez a0, 1f
    li a0, 1                # the false immediate
    j .Lmh2_done
1:
    li a0, 17               # the true immediate
    j .Lmh2_done
.Lmh2_no:
    li a0, 1                # the false immediate
.Lmh2_done:
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    addi sp, sp, 32
    ret

# emo_map_remove: a0 = the map, a1 = the key. The entry's claims drop,
# the array compacts left (the insertion order survives), the buckets
# rebuild. a0 = the map. s3 = the entries and s4 = the count ride the
# whole walk; the repush's index rides s5, the hash call taking the
# temps it wants.
emo_map_remove:
    addi sp, sp, -96
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    mv s0, a0
    mv s1, a1
    mv a0, s1               # the key's kind is what the door checks
    call emo_map_key_ok
    beqz a0, .Lmr_out
    andi t0, s0, -32
    ld s3, 32(t0)           # the entries
    beqz s3, .Lmr_out
    ld s4, 16(t0)           # the count
    mv a0, s0
    mv a1, s1
    call emo_map_find
    bgez a0, 1f
    j .Lmr_out              # the key holds nothing: the map answers
1:
    mv s2, a0               # the removed index
    mv a0, s1
    call emo_map_hash
    andi t0, s0, -32
    ld t1, 40(t0)           # the mask
    and a0, a0, t1
    slli a0, a0, 3
    ld t1, 48(t0)           # the buckets
    add t1, t1, a0          # the bucket slot
.Lmr_unlink:
    ld t2, 0(t1)            # the chain's current index
    beq t2, s2, 2f
    slli t3, t2, 3
    slli t4, t2, 4
    add t3, t3, t4
    add t3, s3, t3          # the current entry
    addi t1, t3, 16         # the link lives in entry.next
    j .Lmr_unlink
2:
    slli t2, s2, 3
    slli t3, s2, 4
    add t2, t2, t3
    add t2, s3, t2          # the removed entry
    ld t3, 16(t2)           # its next
    sd t3, 0(t1)            # the chain skips it
    ld a0, 0(t2)
    call emo_release        # the key's claim drops — the release takes
                            #   the temps, the entry recomputes from
                            #   the index the s-regs keep
    slli t2, s2, 3
    slli t3, s2, 4
    add t2, t2, t3
    add t2, s3, t2
    ld a0, 8(t2)
    call emo_release        # the value's claim drops
    addi s5, s2, 1          # the shift's source index
.Lmr_shift:
    bge s5, s4, 3f
    slli t2, s5, 3
    slli t3, s5, 4
    add t2, t2, t3          # src = j * 24
    add t2, s3, t2
    addi t3, s5, -1
    slli t4, t3, 3
    slli t5, t3, 4
    add t4, t4, t5          # dst = (j-1) * 24
    add t4, s3, t4
    ld t5, 0(t2)
    sd t5, 0(t4)
    ld t5, 8(t2)
    sd t5, 8(t4)
    ld t5, 16(t2)
    sd t5, 16(t4)
    addi s5, s5, 1
    j .Lmr_shift
3:
    addi t2, s4, -1         # the last index
    slli t2, t2, 3
    addi t3, s4, -1
    slli t3, t3, 4
    add t2, t2, t3
    add t2, s3, t2
    sd zero, 0(t2)
    sd zero, 8(t2)
    sd zero, 16(t2)
    addi t2, s4, -1
    andi t0, s0, -32
    sd t2, 16(t0)           # the count falls
    ld s4, 16(t0)           # the register reloads the cell's truth —
                            #   the repush walks no tombstone
    ld t3, 48(t0)           # the buckets
    ld t4, 24(t0)           # the cap
    mv t5, t3
.Lmr_zb:
    beqz t4, .Lmr_repush
    li t2, -1
    sd t2, 0(t5)
    addi t5, t5, 8
    addi t4, t4, -1
    j .Lmr_zb
.Lmr_repush:
    li s5, 0                # the walk's index
.Lmr_rp:
    bge s5, s4, .Lmr_out
    slli t2, s5, 3
    slli t3, s5, 4
    add t2, t2, t3
    add t2, s3, t2          # the entry
    ld a0, 0(t2)
    call emo_map_hash
    andi t0, s0, -32
    ld t3, 40(t0)           # the mask
    and a0, a0, t3
    slli a0, a0, 3
    ld t3, 48(t0)           # the buckets
    add t3, t3, a0
    ld a5, 0(t3)            # the current head
    slli t4, s5, 3
    slli t5, s5, 4
    add t4, t4, t5
    add t4, s3, t4          # the entry again
    sd a5, 16(t4)           # entry.next
    sd s5, 0(t3)            # the head
    addi s5, s5, 1
    j .Lmr_rp
.Lmr_out:
    mv a0, s0
    call emo_retain         # the answer is a claim of the map itself
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 96
    ret

# emo_map_keys: a0 = the map. a0 = an Array of the keys, insertion
# order — the keys are stored tagged, so the words copy as they are.
emo_map_keys:
    addi sp, sp, -56
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    andi s0, a0, -32
    ld s1, 16(s0)           # the count
    addi a0, s1, 1
    call emo_alloc
    mv s2, a0               # the block
    addi t1, a0, 8
    sd s1, 0(t1)            # the length
    ld s3, 32(s0)           # the entries
    addi s4, s2, 16         # the element cursor
    li s5, 0                # the index — the walk's state lives in
                            #   s-regs only: the box call below spends
                            #   every temp it finds
.Lmk_walk:
    bge s5, s1, .Lmk_done
    slli t4, s5, 3
    slli t5, s5, 4
    add t4, t4, t5
    add t4, s3, t4
    ld t6, 0(t4)            # the key's word
    andi t0, t6, 1
    beqz t0, .Lmk_key_tag   # a pointer key rides as it is
    srli t0, t6, 1
    andi t0, t0, 7          # the odd words are the immediates — the
    beqz t0, .Lmk_key_tag   #   kind sits in bits 1-3: the Bool (0), the
    li t2, 1                #   Char (1) and the Byte (3) ride as the
    beq t0, t2, .Lmk_key_tag #  tagged words they are (the old test read
    li t2, 3                #   five bits and boxed every `true` into 17)
    beq t0, t2, .Lmk_key_tag
    mv a0, t6
    call emo_box_i64        # the raw Int64's key boxes here: the answer
    j .Lmk_store            #   array is a tagged one and the accessor
                            #   reads its elements through the box — the
                            #   box is born claimed, the claim the array's
.Lmk_key_tag:
    mv a0, t6
    call emo_retain           # a tagged key: the array holds its claim —
                              #   the map keeps its own
.Lmk_store:
    sd a0, 0(s4)
    addi s4, s4, 8
    addi s5, s5, 1
    j .Lmk_walk
.Lmk_done:
    ld t1, 0(s2)
    li t2, 1
    slli t2, t2, 32
    or t1, t1, t2
    sd t1, 0(s2)            # the birth's own claim (T18.1)
    ori a0, s2, 8           # the Array word (kind 4)
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    addi sp, sp, 56
    ret

# emo_map_insert_pair: a0 = the map, a1 = the (key, value) pair's cell.
# a0 = the map.
emo_map_insert_pair:
    addi sp, sp, -16
    sd ra, 0(sp)
    andi t0, a1, -32
    ld a1, 16(t0)           # the key
    ld a2, 24(t0)           # the value
    call emo_map_store
    ld ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- the Map's words ----

    .section .rodata
msg_map_nokey:
    .ascii "the Map has no such key"
msg_map_nokey_end:
msg_map_keyrule:
    .ascii "this key's kind cannot key a Map"
msg_map_keyrule_end:

    .section .text
|asm}

let arena_gone_asm ~(profile : string) : string =
  match profile with
  | "kernel" ->
      {asm|
    .section .text
emo_arena_gone:
    # the root's exhaustion is the machine's: the root arena is the
    # image heap and the root's death ends the program as its exit
    # does. A spawned process dies alone: the loud report, the slot
    # ending done, the machine continuing with the rest. The region is
    # masked — the kill may run inside a spawn's own — and the pick
    # never returns here; the dead frame stays on the dead stack, the
    # arena unclaimed until the reclamation (T5.2) takes it. The slot
    # pointer rides s0 — the dying process's saved registers are this
    # path's to spend, the fault route's precedent — and the pid waits
    # on the stack across the print calls, whose scratches are theirs.
    la s0, emo_cur_slot
    ld s0, 0(s0)
    ld a0, 8(s0)            # the allocator's pid
    li t4, 1
    beq a0, t4, emo_heap_gone
    csrci sstatus, 2
    addi sp, sp, -16
    sd a0, 0(sp)
    la a0, msg_arena
    la a1, msg_arena_end
    call emo_print_bytes
    ld a0, 0(sp)
    call emo_print_dec
    li a0, 10
    call emo_console_emit
    addi sp, sp, 16
    li t5, 3
    sd t5, 16(s0)           # done — the machine continues without it
    la t5, emo_death_hook
    ld t5, 0(t5)
    beqz t5, 1f
    ld a0, 8(s0)            # the dead pid, to the kernel's notice (T7.2)
    jalr t5
1:
    mv a0, s0
    call emo_arena_reap     # and its arena goes home unless a queued
                            # message still pins it (T5.2)
    j emo_sched_pick
emo_heap_gone:
    la a0, msg_heap
    la a1, msg_heap_end
    call emo_fail

|asm}
  | "user" | "app" ->
      {asm|
    .section .text
emo_arena_gone:
    # the user world's exhaustion is the gate's verb (T5.1): the
    # allocator's caller is a U-mode pass the kernel's slot table
    # tracks, so the report and the death are the kernel's. The ecall
    # never returns for this process; the park below is only reached
    # if the gate is not there to answer.
    li a7, 5
    ecall
1:  wfi
    j 1b
|asm}
  | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")

(* The default linker script per profile. The kernel profile links at
   0x80200000, where OpenSBI's boot enters the payload (T0.1). The user
   profile links at 0x87100000 — the pre-SV39 user window's base, the
   one load address the kernel's ELF loader copies segments to (EmoOS
   T4.1): a page above the kernel's fixed rings, under the top of the
   board's 128 MiB. SV39 replaces the fixed window with per-process
   address spaces (M5). The app profile links there too — a disk ELF's
   load address is the loader's own (EmoOS T8.16), the exec's delta
   word the same whatever the heap's size. Two read-only segments and
   one read-write, so
   the loader sees honest permissions; .bss is NOBITS — the entry stub
   clears it, which is also why the stack and the value heap live there
   (no image weight). *)
let linker_script ~(profile : string) : string =
  let base, extra =
    match profile with
    | "kernel" -> ("0x80200000", "")
    | "user" | "app" ->
        (* The user-program cell (T4.4): the user stub parks its own
           emo_program here, so the kernel's process service can start a
           spawned process at the program's top level — the one address
           no header carries and no user code can name. Above every
           image content, under the top of the board's RAM, and in no
           program header — the loader's segment zeroing must never
           reach it, and the kernel's fixed pages next door must never
           fall inside a user segment. *)
        ( "0x87100000",
          "\n  . = 0x87fff000;\n  .emo_ucall (NOLOAD) : { *(.emo_ucall) }" )
    | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")
  in
  Printf.sprintf
    {|OUTPUT_ARCH(riscv)
ENTRY(emo_start)

PHDRS
{
  text PT_LOAD FLAGS(5);
  data PT_LOAD FLAGS(6);
}

SECTIONS
{
  . = %s;

  .text : { *(.text .text.*) } :text
  .rodata : { *(.rodata .rodata.*) } :text
  .data : { *(.data .data.*) } :data

  .bss : {
    . = ALIGN(16);
    __emo_bss_start = .;
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(16);
    __emo_bss_end = .;
  } :data%s

  /DISCARD/ : { *(.eh_frame .eh_frame_hdr .note .comment) }
}
|}
    base extra

(* The stack and the value heap live in .bss — NOBITS, so neither weighs
   on the image; the entry stub clears the region before first use. The
   sizes are the one thing the image profiles (EmoOS T4.1) change in the
   emitted runtime. The kernel profile keeps the 1 MiB stack over a
   4 MiB heap: T2.1's boundary adapters grew the heap to 96 (a typed
   call in a dynamic body allocated on both sides), T2.2's native
   bodies closed that window — `examples/fib`'s `count_down(1000000)`
   runs its recursion allocation-free — and the desktop's rounds have
   since given the headroom back to the frame allocator, whose hooks
   serve every spawned pass (each arm's comment carries its
   arithmetic). Since T5.1 the heap is the root process's arena: every
   spawned process gets its own 64 KiB carve from the root's remainder
   at spawn, and the allocator charges whoever is running. The user
   profile is the kernel's guest: one 64 KiB stack — the per-process
   stack size — over 8 MiB in all, the raw scratch's mebibyte under the
   root's 7 MiB arena, the budget that fits the pre-SV39 user window
   under the board's 128 MiB with the process world beside it; a
   gate-spawned pass's arena comes from the kernel's frame
   allocator through the block hooks (T5.3) — or, hookless, from the
   kernel's own heap — and the trap shim hands the cursor across the
   boundary. QEMU virt's 128 MiB holds both. The heap's top 64 KiB is
   the const region's (emo-desktop A9.1's find): the image's shared
   static memory can only park values every pass's table maps for the
   machine's life, so the const initializers' blocks grow down there
   and the root's own arena ends below the region — `emo_alloc_const`
   bumps it, `emo_runtime_init` draws the line. *)
let stack_asm ~(profile : string) : string =
  let stack_bytes, scratch_bytes, heap_bytes =
    match profile with
    (* The kernel heap at 4 MiB (emo-desktop M38's lever, A14.3's own
       arithmetic taken further): the heap's live users are the root's
       bump (a few KiB) and the const region at its top, and the pool's
       base is this image's bss end — every mebibyte the heap gives
       back is sixteen pool blocks in one contiguous run. The disk
       ELFs' round took 64 to 32; the terminal's two embedded images
       (the session's and the window's) spent the margin the third
       resident's image run had left (118 against its 129), so the
       heap gives 28 back and the region's runs seat whatever the
       desktop's next surfaces ask. *)
    | "kernel" -> (1048576, 0, 4194304)
    (* The user image's 8 MiB, split so the bump can never walk the raw
       scratch: the first mebibyte under the heap's start is the
       scratch's reservation — the address the packages' `buf` literals
       name (0x87200000, a half mebibyte into it) — and the root's
       cursor starts above it. The old single-span layout died on the
       metal: the boot pass IS the desktop (the top level's last
       statement), and the desktop's eager strike construction
       (emo-desktop A17.4) bump-walked 385 KiB of glyph coverage and
       builder backings straight through buf — the token cells at
       buf+2048 read as coverage words, and the next boot-image spawn
       (the counter pass) took the doomed branch reading one as its
       token. Found 2026-11-11 with the monitor's physical-memory
       snapshot; the const tables the old ink rode (font.emo, retired
       in A17.4) lived in the const region at the heap's top, which is
       why the walk never happened before. *)
    | "user" -> (65536, 1048576, 7340032)
    (* The app profile's 2 MiB (emo-desktop A12.1): a disk ELF's arena is
       the run the spawn claimed (T8.9's hooks), so the .bss heap hosts
       the const region's 64 KiB and the raw scratch the packages poke —
       the winbuf's `0x87200000` must stay inside the image's span, and
       the same mebibyte reservation under the heap's start keeps it
       there whatever a pass's own bump might one day do — and nothing
       else. Eight MiB of it was the span's dead weight: the
       counter's image measured 12.24 MiB, a 196-block image run per
       resident app against the region's ~500; two MiB measures 6.24 MiB,
       a 100-block run — three residents beside the desktop's own
       surfaces, the process world's 64 slots and its 4 MiB of
       per-process stacks the next lever (its 64-slot bound sits at ten
       asm sites, a round of its own if a fourth resident ever asks). *)
    | "app" -> (65536, 1048576, 1048576)
    | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")
  in
  let scratch_section =
    if scratch_bytes = 0 then ""
    else
      Printf.sprintf
        {|    .globl emo_scratch_base
emo_scratch_base:
    .zero %d
|}
        scratch_bytes
  in
  Printf.sprintf
    {|# ---- The stack, the raw scratch, and the value heap: .bss, ----
# ---- cleared by the entry stub ----

    .section .bss
    .align 16
    .globl emo_stack_top
emo_stack_bottom:
    .zero %d
emo_stack_top:
%s    .globl emo_heap_start
emo_heap_start:
    .zero %d
    .globl emo_heap_end
emo_heap_end:
    .globl emo_const_cur
emo_const_cur:
    .zero 8
    .globl emo_const_lim
emo_const_lim:
    .zero 8

# ---- The GC heap's region (step 91, docs/gc-heap.md) ----
#
# The arena the doors carve, the binding the host keeps, the roots the
# Ref cells register at, and the slide's staging — all NOBITS, cleared
# by the entry stub with the rest of .bss. One region per image, the
# way the c host's arena is one per run: heap_new refuses the second
# call (the same E3057), and the region's 131072 words are the metal
# answer to the size guard — a real heap is finite, and the door says
# so. The binding table stays sorted by offset: heap_blocks answers in
# address order and the overlap checks read the neighbors.

    .align 8
    .globl emo_gc_region
emo_gc_region:
    .zero 1048576
    .globl emo_gc_limit
emo_gc_limit:
    .zero 8
    .globl emo_gc_created
emo_gc_created:
    .zero 8
    .globl emo_gc_bound_n
emo_gc_bound_n:
    .zero 8
emo_gc_bound:
    .zero 262144
    .globl emo_gc_roots_n
emo_gc_roots_n:
    .zero 8
emo_gc_roots:
    .zero 32768
emo_gc_stage:
    .zero 131072

# ---- The process world (EmoOS T3.3): the slot table, the per-process
# ---- stacks, and the run queue ----
#
# 64 slots at 888 bytes (context word, pid, state, mailbox head and
# length, the own and effective priorities and the quota, a 32-word
# message ring, the 32-word ring of the priorities the messages carry,
# the arena cursor and end — T5.1's per-process bump heaps — the count
# of queued messages pinning the arena and the claimed flag, the 32-word
# ring of the senders' slots — T5.2's reclamation — the stack
# block's base — T5.3's — and the space word — T6.2's — plus the
# arena's base — T8.9's, the run's first block), one 64 KiB
# stack per slot, and the run-queue ring. A slot never returns to free
# — pids stay unique for the whole run — so 64 is the bound on spawns
# ever taken, loud at the ceiling. Everything here is NOBITS: the
# image carries none of it.

    .align 8
    .globl emo_procs
emo_procs:
    .zero 56832
emo_pstacks:
    .zero 4194304
    .globl emo_runq
emo_runq:
    .zero 512
    .globl emo_runq_head
emo_runq_head:
    .zero 8
    .globl emo_runq_len
emo_runq_len:
    .zero 8
emo_pid_counter:
    .zero 8
    .globl emo_cur_slot
emo_cur_slot:
    .zero 8

# ---- The arena pool (EmoOS T5.2) and the block hooks (T5.3) ----
#
# The freelist of 64 KiB blocks a dead process's arena returns to, and
# the first place a spawn claims one; a block's first word is the next
# link while it waits. Empty, the spawn carves a fresh block from the
# root's arena top (T5.1) — unless the kernel's frame allocator is
# parked, in which case every block is its: the hooks below. The hooks
# are the console hook's pattern (T3.5): words in .bss, zero in
# every image whose stub does not touch them — the plain program and
# the user image keep the pool and the carve — while a kernel package's
# boot stub parks the raw entries of fully typed Emo defs, a take
# answering the base of a free block (0 = none) and a give taking the
# base back, both the psABI discipline. Every block — arena, user
# process's stack — flows through the same pair of words.
#
# The arena's run (EmoOS T8.9): a kernel's spawn claims a child's
# arena a contiguous run in one take — frames.take_run, the window
# buffer's own machinery — through the arena hook parked beside the
# block take, the run's length in blocks parked beside it. Both words
# are the kernel's decision, written by the same stub that parks the
# rest: the length never crosses as a runtime-side guess, and the
# spawn's end word (base + length · block) and the slot's base word
# say the same run to the allocator, the build, and the death. Zero in
# every image whose stub leaves them — those images' spawns take one
# block from the pool or the carve, the shape the reap's walk serves
# in its first iteration.

emo_arena_pool:
    .zero 8

    .globl emo_block_take_hook
emo_block_take_hook:
    .zero 8

    .globl emo_block_give_hook
emo_block_give_hook:
    .zero 8

    .globl emo_arena_take_hook
emo_arena_take_hook:
    .zero 8

    .globl emo_arena_run_len
emo_arena_run_len:
    .zero 8

# The copy-out's shared-cell flag (T5.2): emo_copy_out_at clears it,
# emo_copy_out sets it when an Atomic crosses as the shared cell it is,
# and emo_mb_remove reads it — a shared Atomic keeps the sender's
# arena pinned for good rather than dangling under it.
emo_copy_shared:
    .zero 8

# ---- The space hooks (EmoOS T6.2) ----
#
# The per-process address spaces, the block hooks' pattern: three words
# in .bss, zero in every image whose stub does not touch them — the
# plain program and the user image never write satp — while a kernel
# package's boot stub parks the entries that drive the switch. The
# build hook runs at the end of emo_user_spawn with the child's slot:
# a kernel Emo def builds the pass's page table from the slot's own
# words and answers the physical root into the slot's space word (872,
# the stride 888). The resolve hook runs in the pick with the incoming
# slot's word (0 = the kernel's own table, every green process's) and
# answers the physical root to install — or -1 when satp already names
# it, the cache hit that keeps the kernel's processes switching among
# themselves without a fence. The write hook takes that root and does
# the one thing no Emo spelling reaches: satp, then the fence. All
# three are the psABI discipline; the switch happens inside the
# scheduler's masked regions, before a register of the incoming
# process is loaded.

    .globl emo_space_build_hook
emo_space_build_hook:
    .zero 8

    .globl emo_space_hook
emo_space_hook:
    .zero 8

    .globl emo_space_write_hook
emo_space_write_hook:
    .zero 8

# ---- The death hook (EmoOS T7.2) ----
#
# A green process's end, reported: one word in .bss, zero in every
# image whose stub does not touch it, while a kernel package's boot
# stub parks a routine the runtime calls with the dead process's pid
# at the two places a green process ends alone — the entry thunk's
# return (emo_process_done) and the arena kill (the kernel profile's
# emo_arena_gone) — after the slot is marked done and before the
# reclamation. The kernel's supervisor restarts the services it owns
# from the notice; nothing in the runtime knows what the kernel does
# with it. The call runs inside the masked region on the dead
# process's own stack, and the routine must allocate nothing.

    .globl emo_death_hook
emo_death_hook:
    .zero 8

# ---- The image give hook (emo-desktop A11.1) ----
#
# An exec'd image's run, walked home at the death: one word in .bss,
# zero in every image whose stub does not touch it, while a kernel
# package's boot stub parks a typed Emo def the reaper calls with the
# dead process's slot when the process is done. The kernel's def reads
# the pid's image cell (one write per pid ever, the dead-owners'
# discipline), gives the record's run back block by block, and clears
# the cell and the record behind it. Zero in every image without the
# exec world; the call costs one load where it is not parked.

    .globl emo_image_give_hook
emo_image_give_hook:
    .zero 8

# ---- The console hook (EmoOS T3.5) ----
#
# Zero — what the entry stub's .bss clear leaves, and what the default
# stub never touches — means the legacy SBI console ecall. A kernel
# package's boot stub parks the raw entry of a fully typed Emo def here
# (the psABI discipline: the byte in a0, the callee's own frame
# discipline), and every console byte the runtime emits rides through
# it. SBI keeps the shutdown.

    .globl emo_console_hook
emo_console_hook:
    .zero 8

# ---- The line hook ----
#
# Zero — the same clear, the same default — is the byte walk: `println`
# says its body through the console hook one byte at a time. The user
# profile's stub parks the entry that says a whole line in one gate
# crossing here (a0 = the body's start, a1 = its one-past end, the
# newline the hook's; a0 = 1 back when the line was said, anything
# else the walk). A byte hook's crossings leave a line open between
# its bytes — another pass's line lands there — and a kernel image's
# own hook needs none of this: its bytes go straight to the device.

    .globl emo_print_line_hook
emo_print_line_hook:
    .zero 8

# ---- The tick's scheduler side (EmoOS T3.6) ----
#
# emo_slice_left is the running process's slice countdown in ticks: the
# dispatch loads it from the incoming slot's quota (0 = unassigned, the
# dormant case), and the kernel's timer ISR consumes it through
# `emo_sched_tick`, which answers 1 when the slice is spent — the ISR
# then hands the interrupted context to `emo_sched_preempt`, which
# re-queues the victim and dispatches the next process. Both answer to
# the ISR only: the trap entry hardware-masks interrupts, so neither
# can race the scheduler's own regions. emo_trap_resume_hook holds the
# address a preempted process resumes at — the trap frame's other half
# lives on the victim's own stack, and the hook (parked by the kernel's
# boot stub) restores it and srets home.

    .globl emo_slice_left
emo_slice_left:
    .zero 8
    .globl emo_trap_resume_hook
emo_trap_resume_hook:
    .zero 8
|}
    stack_bytes scratch_section heap_bytes

(* The float formatter's tables: 10^k for every exponent the rule can
   produce (indexed by k + 303), as a double-double pair so the digit
   product carries about twice a double's precision, plus the constants
   the integral check and the deep-subnormal rescale read. The pairs
   come from double-double exponentiation by squaring; every power the
   tie rule can meet (|k| small) is exact, so its low half is zero. *)
let float_tables_asm =
  let split a =
    if a = 0.0 then (0.0, 0.0)
    else
      let s, inv =
        if Float.abs a > 1e292 then (3.725290298461914e-9, 268435456.0)
        else if Float.abs a < 1e-292 then (268435456.0, 3.725290298461914e-9)
        else (1.0, 1.0)
      in
      let a' = a *. s in
      let c = 134217729.0 *. a' in
      let hi = c -. (c -. a') in
      let lo = a' -. hi in
      (hi *. inv, lo *. inv)
  in
  let dd_mul (a, ae) (b, be) =
    let p = a *. b in
    let ah, al = split a in
    let bh, bl = split b in
    let err = (ah *. bh) -. p +. (ah *. bl) +. (al *. bh) +. (al *. bl) in
    let e = err +. (a *. be) +. (ae *. b) +. (ae *. be) in
    let s = p +. e in
    (s, p -. s +. e)
  in
  let dd_div (a, ae) (b, be) =
    let q = a /. b in
    let p, pe = dd_mul (q, 0.0) (b, be) in
    let r = a -. p +. (ae -. pe) in
    let q2 = r /. b in
    let s = q +. q2 in
    (s, q -. s +. q2)
  in
  let rec pow10 k =
    if k >= 0 then
      let rec go acc base n =
        if n = 0 then acc
        else
          let acc = if n land 1 = 1 then dd_mul acc base else acc in
          let base = if n > 1 then dd_mul base base else base in
          go acc base (n lsr 1)
      in
      go (1.0, 0.0) (10.0, 0.0) k
    else dd_div (1.0, 0.0) (pow10 (-k))
  in
  let lo = -303 and hi = 308 in
  let b = Buffer.create 32768 in
  Buffer.add_string b
    ("\n# ---- Float64 formatting tables ----\n\n"
   ^ "    .section .rodata\n    .align 3\nemo_pow10:\n");
  for k = lo to hi do
    let h, _ = pow10 k in
    Buffer.add_string b
      (Printf.sprintf "    .quad 0x%016Lx\n" (Int64.bits_of_float h))
  done;
  Buffer.add_string b "emo_pow10_lo:\n";
  for k = lo to hi do
    let _, l = pow10 k in
    Buffer.add_string b
      (Printf.sprintf "    .quad 0x%016Lx\n" (Int64.bits_of_float l))
  done;
  Buffer.add_string b "emo_pow5:\n";
  let p5 = ref 1L in
  for _ = 1 to 16 do
    p5 := Int64.mul !p5 5L;
    Buffer.add_string b (Printf.sprintf "    .dword %Ld\n" !p5)
  done;
  List.iter
    (fun (label, v) ->
      Buffer.add_string b
        (Printf.sprintf "%s:\n    .quad 0x%016Lx\n" label
           (Int64.bits_of_float v)))
    [
      ("emo_f64_1e16", 1e16);
      ("emo_f64_1e300", 1e300);
      ("emo_f64_1e_300", 1e-300);
      ("emo_f64_half", 0.5);
      ("emo_f64_eps", 1e-6);
    ];
  Buffer.contents b

(* Walk every body, collecting the enum members the program names
   (Make_enum expressions and Enum_member patterns share one id space). *)
let rec walk_expr_enum env (e : Emo_ir.expr) : unit =
  match e.Emo_ir.desc with
  | Make_enum { enum_name; member } ->
      if not (List.mem_assoc (enum_name, member) env.enums) then begin
        let id = List.length env.enums in
        env.enums <- ((enum_name, member), id) :: env.enums
      end
  | Check_arg { arg; _ } -> walk_expr_enum env arg
  | Unary (_, x) -> walk_expr_enum env x
  | Binary (_, l, r) ->
      walk_expr_enum env l;
      walk_expr_enum env r
  | Cond { c; t; e } ->
      walk_expr_enum env c;
      walk_expr_enum env t;
      walk_expr_enum env e
  | Interpolate es -> List.iter (walk_expr_enum env) es
  | Tuple es | Array_lit es -> List.iter (walk_expr_enum env) es
  | Map_lit pairs -> List.iter (walk_expr_enum env) pairs
  | Index (b, i) ->
      walk_expr_enum env b;
      walk_expr_enum env i
  | Field_read { obj; _ } -> walk_expr_enum env obj
  | Call { args; _ } -> List.iter (walk_expr_enum env) args
  | Call_value { f; args } ->
      walk_expr_enum env f;
      List.iter (walk_expr_enum env) args
  | Method { self_; args; _ } ->
      walk_expr_enum env self_;
      List.iter (walk_expr_enum env) args
  | Builtin { args; _ } | Runtime_impl { args; _ } ->
      List.iter (walk_expr_enum env) args
  | Box_new x | Atomic_new x | Bytes_new x | List_new x -> walk_expr_enum env x
  | Builder_new | Void_value -> ()
  | Make_exception { message; data } ->
      walk_expr_enum env message;
      Option.iter (walk_expr_enum env) data
  | Do_spawn { args; _ } -> List.iter (walk_expr_enum env) args
  | Spawn_value { f; args } ->
      walk_expr_enum env f;
      List.iter (walk_expr_enum env) args
  | Closure { cbody; _ } -> walk_stmts_enum env cbody
  | Var _ | Const _ | Type_ref _ | Global _ | Global_var _ -> ()

and walk_stmt_enum env (s : Emo_ir.stmt) : unit =
  match s with
  | Effect e -> walk_expr_enum env e
  | Let { init; _ } -> walk_expr_enum env init
  | Assign_var { value; _ } -> walk_expr_enum env value
  | Set_global_var { value; _ } -> walk_expr_enum env value
  | Set_field { self_; value; _ } ->
      walk_expr_enum env self_;
      walk_expr_enum env value
  | Assign_index { target; index; value } ->
      walk_expr_enum env target;
      walk_expr_enum env index;
      walk_expr_enum env value
  | If { cond; then_; else_ } ->
      walk_expr_enum env cond;
      walk_stmts_enum env then_;
      walk_stmts_enum env else_
  | Return_stmt e -> walk_expr_enum env e
  | Case { scrutinee; branches } ->
      walk_expr_enum env scrutinee;
      List.iter
        (fun (b : Emo_ir.branch) ->
          (match b.Emo_ir.guard with
          | Some g -> walk_expr_enum env g
          | None -> ());
          walk_pattern_enum env b.Emo_ir.pattern;
          walk_stmts_enum env b.Emo_ir.body)
        branches
  | Receive { branches } ->
      List.iter
        (fun (b : Emo_ir.branch) ->
          (match b.Emo_ir.guard with
          | Some g -> walk_expr_enum env g
          | None -> ());
          walk_pattern_enum env b.Emo_ir.pattern;
          walk_stmts_enum env b.Emo_ir.body)
        branches
  | Send { target; message } ->
      walk_expr_enum env target;
      walk_expr_enum env message
  | Raise e -> walk_expr_enum env e
  | While { cond; body; _ } ->
      walk_expr_enum env cond;
      walk_stmts_enum env body
  | For { init; cond; post; body; _ } ->
      walk_stmt_enum env init;
      walk_expr_enum env cond;
      walk_stmt_enum env post;
      walk_stmts_enum env body
  | Check_params _ -> ()
  | Break | Continue -> ()

and walk_stmts_enum env (stmts : Emo_ir.stmt list) : unit =
  List.iter (walk_stmt_enum env) stmts

and walk_branches_enum env (branches : Emo_ir.branch list) : unit =
  match branches with
  | [] -> ()
  | b :: rest ->
      walk_stmts_enum env b.Emo_ir.body;
      walk_branches_enum env rest

and walk_pattern_enum env (p : Emo_ast.pattern) : unit =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Enum_member (t, m) ->
      if not (List.mem_assoc (t, m) env.enums) then begin
        let id = List.length env.enums in
        env.enums <- ((t, m), id) :: env.enums
      end
  | Emo_ast.Tuple_pattern ps -> List.iter (walk_pattern_enum env) ps
  | _ -> ()

(* [boot_stub] is the compiler's own entry discipline (the default). A
   package-provided `runtime.S` (EmoOS T3.1) replaces it: the image's
   entry is the package's, the runtime body and the program are the
   compiler's. [profile] is the image shape (EmoOS T4.1): "kernel", the
   boot-profile-A image OpenSBI enters in S-mode, "user", the U-mode
   ELF the kernel loads, or "app" (emo-desktop A12.1), the disk ELF's
   shape — the user world's stub and load address over a smaller heap,
   the span the exec's image run carries. A package's stub and linker
   script ride in above either. *)
let emit ?(boot_stub : bool = true) ~(profile : string)
    (program : Emo_ir.program) : string =
  (* the bisect lever, an environment switch so one binary serves both
     halves of the experiment *)
  if Sys.getenv_opt "EMO_NO_NATIVE_METHODS" <> None then
    Clargs.no_native_methods := true;
  if Sys.getenv_opt "EMO_NO_TYPED_IFACES" <> None then
    Clargs.no_typed_ifaces := true;
  let profile_stub =
    match profile with
    | "kernel" -> boot_stub_asm
    | "user" | "app" -> user_boot_stub_asm
    | other -> invalid_arg ("riscv: unknown image profile `" ^ other ^ "`")
  in
  const_thunks := program.Emo_ir.pconsts;
  const_region_words := 0;
  (* Struct metadata: ids, fields (init-assignment order), methods. *)
  let structs =
    List.mapi
      (fun i (c : Emo_ir.struct_) ->
        let fields =
          match c.Emo_ir.cinit with
          | None -> []
          | Some init ->
              List.filter_map
                (fun (st : Emo_ir.stmt) ->
                  match st with
                  | Emo_ir.Set_field { name; _ } -> Some name
                  | _ -> None)
                init.Emo_ir.fbody
        in
        let methods =
          List.map
            (fun (m : Emo_ir.func) ->
              let n = String.length c.Emo_ir.cname + 2 in
              let display =
                if
                  String.starts_with ~prefix:(c.Emo_ir.cname ^ "__")
                    m.Emo_ir.fname
                then
                  String.sub m.Emo_ir.fname n (String.length m.Emo_ir.fname - n)
                else m.Emo_ir.fname
              in
              (display, m.Emo_ir.fname))
            c.Emo_ir.cmethods
        in
        ( c.Emo_ir.cdisplay,
          {
            cls_display = c.Emo_ir.cdisplay;
            cls_id = i;
            cls_fields = fields;
            cls_methods = methods;
          } ))
      (program.pstructs @ program.pclasses)
  in
  let env =
    {
      buf = Buffer.create 32768;
      fresh = 0;
      strs = [];
      str_cells = [];
      cells = [];
      arr_blobs = [];
      labels = 0;
      cur = None;
      fstruct = None;
      deferred = [];
      structs;
      ifaces = program.pinterfaces;
      enums = [];
      loops = [];
      fforeigns =
        List.filter_map
          (fun (f : Emo_ir.func) ->
            if f.fforeign <> None then Some f.fname else None)
          program.pfuncs;
      fsigs =
        List.filter_map
          (fun (f : Emo_ir.func) ->
            match conv_of f with
            | Some conv -> Some (f.Emo_ir.fname, conv)
            | None -> None)
          program.pfuncs
        @ List.concat_map
            (fun (c : Emo_ir.struct_) ->
              List.filter_map
                (fun (m : Emo_ir.func) ->
                  match conv_of m with
                  | Some conv -> Some (m.Emo_ir.fname, conv)
                  | None -> None)
                c.Emo_ir.cmethods)
            (program.pstructs @ program.pclasses);
      mfuncs =
        (if !Clargs.no_native_methods then []
         else
           List.concat_map
             (fun (c : Emo_ir.struct_) ->
               List.map
                 (fun (m : Emo_ir.func) -> (m.Emo_ir.fname, m))
                 c.Emo_ir.cmethods)
             (program.pstructs @ program.pclasses));
      iface_sigs = program.piface_sigs;
      native = false;
      region = profile = "user" || profile = "app";
      spawns = [];
      defvals = [];
      owned = [];
      bound = [];
      pool_live = 0;
      captured = [];
      cell_live = [];
    }
  in
  (* Enum member ids over the whole program, first-seen order. *)
  List.iter
    (fun (f : Emo_ir.func) -> walk_stmts_enum env f.fbody)
    program.pfuncs;
  List.iter
    (fun (c : Emo_ir.struct_) ->
      Option.iter (fun i -> walk_stmts_enum env i.Emo_ir.fbody) c.Emo_ir.cinit;
      List.iter (fun m -> walk_stmts_enum env m.Emo_ir.fbody) c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  walk_stmts_enum env program.pinit;
  gput env "%s" arch_directive;
  if boot_stub then gput env "%s\n" profile_stub;
  gput env "%s\n" (irq_macros_asm ~profile);
  gput env "%s\n" runtime_asm;
  gput env "%s\n" gc_doors_asm;
  gput env "%s\n" map_asm;
  gput env "%s\n" (fail_asm ~profile);
  gput env "%s\n" (init_tail_asm ~profile);
  gput env "%s\n" (arena_gone_asm ~profile);
  gput env "%s\n" float_tables_asm;
  (* The runtime's message block ends in .rodata; the program's code is
     text. *)
  gput env "\n    .section .text\n";
  (* The program text starts on its own page: the runtime's size before
     this point otherwise put the program's hot loops at the mercy of
     every runtime edit — a loop whose bytes straddle a 4 KiB boundary
     pays QEMU TCG's block lookup every iteration, ten times the pace
     for the identical machine code (the spinner's 18 s against 170 s,
     the gate's wall the runtime's size's shadow). The pad never
     executes: the stub's entry is emo_start, ahead of it. *)
  emit_param_check_runtime (fun s -> gput env "%s" s);
  gput env "    .balign 4096\n";
  List.iter
    (fun (f : Emo_ir.func) ->
      if f.fforeign = None then
        begin if f.fparams = [] && List.mem f.fname !const_thunks then
          emit_const_function env f
        else
          let native = match conv_of f with Some _ -> true | None -> false in
          (* Top-level defs are global: a package's boot stub reaches
             one by name (the console hook of T3.5, the trap entry of
             T3.6) — the module-prefixed labels collide with nothing. *)
          gput env "    .globl %s\n" (func_label f.Emo_ir.fname);
          emit_function env
            ~label:(func_label f.Emo_ir.fname)
            ~fname:f.Emo_ir.fname ~params:f.fparams ~captures:[]
            ~cell_captures:[]
            ~conv:
              (match conv_of f with
              | Some conv -> conv
              | None -> dynamic_conv (List.length f.fparams))
            ~native ~pglobals:[]
            ~body:(Emo_ir.check_params_stmt f.fchecks f.fbody)
        end)
    program.pfuncs;
  (* Constructors and methods, per struct. *)
  List.iter
    (fun (c : Emo_ir.struct_) ->
      let info = struct_of env c.Emo_ir.cdisplay in
      emit_ctor env c info;
      List.iter
        (fun (m : Emo_ir.func) ->
          env.fstruct <- Some c.Emo_ir.cdisplay;
          (* T8.26: a method whose signature resolves emits a native
             body on its own convention, like any def — the receiver is
             the first word parameter; the tables' slots adapt where
             the callers' conventions differ *)
          let mconv = conv_of m in
          let mconv = if !Clargs.no_native_methods then None else mconv in
          emit_function env
            ~label:(func_label m.Emo_ir.fname)
            ~fname:m.Emo_ir.fname ~params:m.Emo_ir.fparams ~captures:[]
            ~cell_captures:[]
            ~conv:
              (match mconv with
              | Some conv -> conv
              | None -> dynamic_conv (List.length m.Emo_ir.fparams))
            ~native:(mconv <> None) ~pglobals:[]
            ~body:(Emo_ir.check_params_stmt m.Emo_ir.fchecks m.Emo_ir.fbody);
          env.fstruct <- None)
        c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  (* The entry the boot stub calls — the compiler's or a package's
     (EmoOS T3.1) — global so a stub in its own object reaches it. *)
  gput env "\n    .section .text\n    .globl emo_program\n";
  if program.pglobals <> [] then begin
    gput env "\n    .section .bss\n    .balign 8\n";
    List.iter
      (fun (g, _) -> gput env "%s:\n    .zero 8\n" (global_cell g))
      program.pglobals;
    gput env "\n    .section .text\n"
  end;
  emit_function env ~label:"emo_program" ~fname:"__program__"
    ~params:([] : (string * Emo_check.t) list)
    ~captures:[] ~cell_captures:[] ~conv:(dynamic_conv 0) ~native:false
    ~pglobals:program.pglobals ~body:program.pinit;
  (* Closure bodies queued during emission may queue more. *)
  let rec drain () =
    match env.deferred with
    | [] -> ()
    | (label, cparams, caps, cell_caps, cbody) :: rest ->
        env.deferred <- rest;
        emit_function env ~label ~fname:"" ~params:cparams ~captures:caps
          ~cell_captures:cell_caps
          ~conv:(dynamic_conv (List.length cparams))
          ~native:false ~pglobals:[] ~body:cbody;
        drain ()
  in
  drain ();
  (* The spawn entry thunks (T3.3): the child's first schedule returns
     into one; it hands the tagged words from the child's stack to the
     callee — the psABI registers for a typed def, the dynamic words
     with the closure record in t0 for a first-struct block — and sets
     ra so a returning body ends the process. *)
  let emit_spawn_thunk (label, callee) =
    gput env "%s:\n" label;
    let pnames_of fname =
      match
        List.find_opt
          (fun (f : Emo_ir.func) -> String.equal f.fname fname)
          program.pfuncs
      with
      | Some f -> List.map fst f.fparams
      | None ->
          let found = ref None in
          List.iter
            (fun (c : Emo_ir.struct_) ->
              List.iter
                (fun (m : Emo_ir.func) ->
                  if String.equal m.fname fname then
                    found := Some (List.map fst m.fparams))
                c.cmethods)
            (program.pstructs @ program.pclasses);
          Option.value !found ~default:[]
    in
    let check_a0 pname kind =
      gput env "    la a1, %s\n" (string_cell env pname);
      gput env "    la a2, %s\n" (string_cell env kind);
      gput env "    la a3, %s\n" (string_cell env kind);
      gput env "    li a4, -1\n    call emo_check_param\n"
    in
    let nth_pname pnames i =
      match List.nth_opt pnames i with Some n -> n | None -> "arg"
    in
    match callee with
    | Spawn_def (fname, conv) ->
        let pnames = pnames_of fname in
        List.iteri
          (fun i (k, _) ->
            if k = P_int64 || k = P_float64 then begin
              let kind = if k = P_int64 then "Int64" else "Float64" in
              let off = (8 * i) + 32 in
              gput env
                "    addi sp, sp, -32\n    sd ra, 24(sp)\n    ld a0, %d(sp)\n"
                off;
              check_a0 (nth_pname pnames i) kind;
              gput env
                "    sd a0, %d(sp)\n    ld ra, 24(sp)\n    addi sp, sp, 32\n"
                off
            end)
          (bank_assign conv.cparams);
        List.iteri
          (fun i (k, reg) ->
            let off = 8 * i in
            match k with
            | P_int64 ->
                gput env "    ld a%d, %d(sp)\n" reg off;
                gput env "    andi a%d, a%d, -32\n" reg reg;
                gput env "    ld a%d, 8(a%d)\n" reg reg
            | P_float64 ->
                gput env "    ld t0, %d(sp)\n" off;
                gput env "    andi t0, t0, -32\n";
                gput env "    fld fa%d, 8(t0)\n" reg
            | P_word -> gput env "    ld a%d, %d(sp)\n" reg off)
          (bank_assign conv.cparams);
        gput env "    la ra, emo_process_done\n";
        gput env "    j %s\n" (func_label fname)
    | Spawn_closure argc ->
        gput env "    ld t0, 0(sp)\n";
        gput env "    andi t0, t0, -32\n";
        let rec go i =
          if i <= argc then begin
            gput env "    ld a%d, %d(sp)\n" (i - 1) (8 * i);
            go (i + 1)
          end
        in
        go 1;
        gput env "    ld t2, 8(t0)\n";
        gput env "    la ra, emo_process_done\n";
        gput env "    jalr t2\n"
  in
  List.iter emit_spawn_thunk (List.rev env.spawns);
  (* The def-value adapters (emo-desktop A8.3): a typed def taken as a
     value is called like a block — tagged words in a0.., the record in
     t0 — so the thunk unboxes each Int64 and Float64 argument into the
     def's bank register, in ascending order (a target register never
     sits past its source, so nothing still needed is overwritten),
     calls the def, and boxes a raw answer back; a Void def answers the
     false immediate, a word a dynamic caller may pool and release
     without harm. *)
  let emit_defval_thunk (fname, conv) =
    gput env "%s:\n" (defval_label fname);
    (let native_params =
       List.mapi (fun i (k, _) -> (i, k)) (bank_assign conv.cparams)
       |> List.filter (fun (_, k) -> k = P_int64 || k = P_float64)
     in
     if native_params <> [] then begin
       let pnames =
         match
           List.find_opt
             (fun (f : Emo_ir.func) -> String.equal f.fname fname)
             program.pfuncs
         with
         | Some f -> List.map fst f.fparams
         | None -> []
       in
       gput env "    addi sp, sp, -96\n    sd ra, 80(sp)\n";
       List.iter
         (fun r -> gput env "    sd a%d, %d(sp)\n" r (8 + (8 * r)))
         (List.init 8 (fun r -> r));
       List.iter
         (fun (i, k) ->
           let kind = if k = P_int64 then "Int64" else "Float64" in
           let pname =
             match List.nth_opt pnames i with Some n -> n | None -> "arg"
           in
           gput env "    ld a0, %d(sp)\n" (8 + (8 * i));
           gput env "    la a1, %s\n" (string_cell env pname);
           gput env "    la a2, %s\n" (string_cell env kind);
           gput env "    la a3, %s\n" (string_cell env kind);
           gput env "    li a4, -1\n    call emo_check_param\n";
           gput env "    sd a0, %d(sp)\n" (8 + (8 * i)))
         native_params;
       List.iter
         (fun r -> gput env "    ld a%d, %d(sp)\n" r (8 + (8 * r)))
         (List.init 8 (fun r -> r));
       gput env "    ld ra, 80(sp)\n    addi sp, sp, 96\n"
     end);
    gput env "    addi sp, sp, -16\n    sd ra, 8(sp)\n";
    List.iteri
      (fun i (k, reg) ->
        match k with
        | P_int64 -> gput env "    andi t0, a%d, -32\n    ld a%d, 8(t0)\n" i reg
        | P_float64 ->
            gput env "    andi t0, a%d, -32\n    fld fa%d, 8(t0)\n" i reg
        | P_word -> if reg <> i then gput env "    mv a%d, a%d\n" reg i)
      (bank_assign conv.cparams);
    gput env "    call %s\n" (func_label fname);
    (match conv.cresult with
    | R_int64 ->
        gput env "    call emo_box_i64\n"
        (* born claimed: the claim rides home (TOFIX T-14) *)
    | R_float64 -> gput env "    call emo_box_f64\n"
    | R_void -> gput env "    li a0, %d\n" void_imm
    | R_word -> ());
    gput env "    ld ra, 8(sp)\n    addi sp, sp, 16\n    ret\n"
  in
  List.iter emit_defval_thunk (List.rev env.defvals);
  (* T8.26: the dispatch adapters — where a table's convention meets an
     implementation that crosses differently. The by-name mtable serves
     the dynamic convention (tagged words), so a native method's slot is
     a thunk that unboxes into its banks and boxes its answer; the
     interface vtable serves the interface's declared convention, so an
     implementation that is dynamic — or typed with another shape, the
     gradual conformance — carries a per-slot adapter. *)
  let emit_conv_adapter ~label ~(src : conv) ~(dst : conv) ~(target : string)
      ?(pnames : string list = []) () =
    let n = List.length src.cparams in
    let src_kinds = List.map fst (bank_assign src.cparams) in
    let dst_kinds = List.map fst (bank_assign dst.cparams) in
    (* A raw numeric bank word the callee's dynamic convention takes
       boxes here, and a dynamic callee never releases a word parameter:
       the adapter keeps the box's birth claim and gives it back once the
       callee has answered (TOFIX T-14). A callee answering one of those
       very words keeps its count — the claim rides home to the caller
       on the answer — and an unboxing conversion reads the block before
       the walk can give it back. *)
    let boxed =
      List.filter
        (fun i ->
          match (List.nth src_kinds i, List.nth dst_kinds i) with
          | (P_int64 | P_float64), P_word -> true
          | _ -> false)
        (List.init (List.length dst_kinds) (fun i -> i))
    in
    let has_boxed = boxed <> [] in
    let answer_slot = 8 + (8 * n) in
    let raw_slot = 16 + (8 * n) in
    let frame = (16 + (8 * n) + (if has_boxed then 16 else 0) + 15) / 16 * 16 in
    gput env "    .globl %s\n%s:\n" label label;
    gput env "    addi sp, sp, -%d\n" frame;
    gput env "    sd ra, 0(sp)\n";
    (* the incoming banks spill to the frame first — the reload below
       reads them back per the callee's own convention *)
    List.iteri
      (fun i (k, reg) ->
        match k with
        | P_float64 -> gput env "    fsd fa%d, %d(sp)\n" reg (8 + (8 * i))
        | _ -> gput env "    sd a%d, %d(sp)\n" reg (8 + (8 * i)))
      (bank_assign src.cparams);
    List.iteri
      (fun i dst_k ->
        if
          List.nth src_kinds i = P_word && (dst_k = P_int64 || dst_k = P_float64)
        then begin
          let kind = if dst_k = P_int64 then "Int64" else "Float64" in
          let pname =
            match List.nth_opt pnames i with Some n -> n | None -> "arg"
          in
          let slot = 8 + (8 * i) in
          gput env "    ld a0, %d(sp)\n" slot;
          gput env "    la a1, %s\n" (string_cell env pname);
          gput env "    la a2, %s\n" (string_cell env kind);
          gput env "    la a3, %s\n" (string_cell env kind);
          gput env "    li a4, -1\n    call emo_check_param\n";
          gput env "    sd a0, %d(sp)\n" slot
        end)
      dst_kinds;
    List.iteri
      (fun i (k, reg) ->
        let slot = 8 + (8 * i) in
        let from = List.nth src_kinds i in
        match (from, k) with
        | P_float64, P_float64 -> gput env "    fld fa%d, %d(sp)\n" reg slot
        | (P_int64 | P_word), P_int64 ->
            gput env "    ld a%d, %d(sp)\n" reg slot;
            if from = P_word then begin
              gput env "    andi a%d, a%d, -32\n" reg reg;
              gput env "    ld a%d, 8(a%d)\n" reg reg
            end
        | P_float64, P_word ->
            gput env "    fld fa0, %d(sp)\n" slot;
            gput env "    call emo_box_f64\n";
            gput env "    sd a0, %d(sp)\n" slot;
            gput env "    mv a%d, a0\n" reg
        | P_int64, P_word ->
            gput env "    ld a0, %d(sp)\n" slot;
            gput env "    call emo_box_i64\n";
            gput env "    sd a0, %d(sp)\n" slot;
            gput env "    mv a%d, a0\n" reg
        | P_word, P_word -> gput env "    ld a%d, %d(sp)\n" reg slot
        | P_word, P_float64 ->
            gput env "    ld t0, %d(sp)\n" slot;
            gput env "    andi t0, t0, -32\n";
            gput env "    fld fa%d, 8(t0)\n" reg
        | P_int64, P_float64 | P_float64, P_int64 ->
            refuse
              "an interface conformance whose Float64 crosses an Int64 \
               parameter")
      (bank_assign dst.cparams);
    gput env "    call %s\n" target;
    if has_boxed then gput env "    sd a0, %d(sp)\n" answer_slot;
    (match (dst.cresult, src.cresult) with
    | R_word, R_int64 when has_boxed ->
        gput env "    andi a0, a0, -32\n";
        gput env "    ld a0, 8(a0)\n";
        gput env "    sd a0, %d(sp)\n" raw_slot
    | R_word, R_float64 when has_boxed ->
        gput env "    andi t0, a0, -32\n";
        gput env "    fld fa0, 8(t0)\n"
    | _ -> ());
    if has_boxed then begin
      let keeps = dst.cresult = R_word && src.cresult = R_word in
      List.iteri
        (fun k i ->
          gput env "    ld a0, %d(sp)\n" (8 + (8 * i));
          if keeps then begin
            (* the answer is this very box: its count stays *)
            gput env "    ld t0, %d(sp)\n" answer_slot;
            gput env "    beq a0, t0, .Lcva_%s_%d\n" label k
          end;
          gput env "    call emo_release\n";
          if keeps then gput env ".Lcva_%s_%d:\n" label k)
        boxed
    end;
    (match (dst.cresult, src.cresult) with
    | R_word, R_int64 when has_boxed -> gput env "    ld a0, %d(sp)\n" raw_slot
    | R_word, R_float64 when has_boxed -> ()
    | R_word, R_int64 ->
        gput env "    andi a0, a0, -32\n";
        gput env "    ld a0, 8(a0)\n"
    | R_word, R_float64 ->
        gput env "    andi t0, a0, -32\n";
        gput env "    fld fa0, 8(t0)\n"
    | R_word, R_word ->
        (* a float answer rode fa0 across the walk: it has no float
            instruction *)
        if has_boxed then gput env "    ld a0, %d(sp)\n" answer_slot
    | R_int64, R_word ->
        if has_boxed then gput env "    ld a0, %d(sp)\n" answer_slot;
        (* the box is born claimed: the claim rides home to the caller *)
        gput env "    call emo_box_i64\n"
    | R_float64, R_word -> gput env "    call emo_box_f64\n"
    | R_void, R_word -> gput env "    li a0, %d\n" void_imm
    | R_int64, R_int64 ->
        if has_boxed then gput env "    ld a0, %d(sp)\n" answer_slot
    | R_float64, R_float64 | R_void, R_void | _, R_void | R_void, _ -> ()
    | R_int64, R_float64 | R_float64, R_int64 ->
        refuse "an interface conformance whose result kinds disagree");
    gput env "    ld ra, 0(sp)\n    addi sp, sp, %d\n    ret\n" frame
  in
  List.iter
    (fun (c : Emo_ir.struct_) ->
      List.iter
        (fun (m : Emo_ir.func) ->
          match conv_of m with
          | Some conv ->
              emit_conv_adapter
                ~label:("emo_mthunk_" ^ Emo_ir.sanitize_ident m.Emo_ir.fname)
                ~src:(dynamic_conv (List.length m.Emo_ir.fparams))
                ~dst:conv
                ~target:(func_label m.Emo_ir.fname)
                ~pnames:(List.map fst m.Emo_ir.fparams)
                ()
          | None -> ())
        c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  (* the vtable's rows: the implementation itself when its convention
     is the interface's, an adapter when it is not — the decision made
     here, one row per struct in `pstructs` order (the struct id's own
     order, so the dispatch's `struct id × row width` indexes the row
     the receiver's struct owns), consumed row by row by the table
     emission below *)
  let iface_rows =
    List.map
      (fun (iname, dsigs) ->
        ( iname,
          List.map
            (fun (c : Emo_ir.struct_) ->
              let info = struct_of env c.Emo_ir.cdisplay in
              (* A struct is an implementor only when it defines every
                 method the interface declares. Matching one method by
                 name is not conformance: two unrelated structs may share
                 a method name with another kind — the scene's `Line`
                 and the framebuffer's `Surface` both have a `width`, in
                 different units — and a slot built from that match is a
                 thunk between conventions that never meet. A struct that
                 does not conform leaves zeroes, which the checker's type
                 rule makes unreachable at a call. *)
              let conforms =
                List.for_all
                  (fun (m, params, _) ->
                    List.exists
                      (fun (d, mangled) ->
                        String.equal d m
                        &&
                        match List.assoc_opt mangled env.mfuncs with
                        | Some impl ->
                            (* the impl's params carry the receiver the
                               declared signature leaves implicit — the
                               same `1 +` the adapter's own dynamic
                               arity below answers *)
                            List.length impl.Emo_ir.fparams
                            = 1 + List.length params
                        | None -> false)
                      info.cls_methods)
                  dsigs
              in
              if not conforms then List.map (fun _ -> "0") dsigs
              else
                List.mapi
                  (fun idx ((m, _, _) as dsig) ->
                    match
                      List.find_opt
                        (fun (d, _) -> String.equal d m)
                        info.cls_methods
                    with
                    | Some (_, mangled) -> (
                        let _, params, result = dsig in
                        let dconv =
                          if !Clargs.no_typed_ifaces then
                            dynamic_conv (1 + List.length params)
                          else declared_conv params result
                        in
                        match
                          Option.bind
                            (List.assoc_opt mangled env.mfuncs)
                            conv_of
                        with
                        | Some conv when conv = dconv -> func_label mangled
                        | _ when !Clargs.no_typed_ifaces -> func_label mangled
                        | impl_conv ->
                            let label =
                              Printf.sprintf "emo_dthunk_%s_%d_%d"
                                (Emo_ir.sanitize_ident iname)
                                info.cls_id idx
                            in
                            let impl_dst =
                              match
                                (List.assoc_opt mangled env.mfuncs, impl_conv)
                              with
                              | Some impl, Some conv -> conv
                              | Some impl, None ->
                                  dynamic_conv (List.length impl.Emo_ir.fparams)
                              | None, _ -> dynamic_conv (1 + List.length params)
                            in
                            emit_conv_adapter ~label ~src:dconv ~dst:impl_dst
                              ~target:(func_label mangled)
                              ~pnames:("self" :: List.map fst params)
                              ();
                            label)
                    | None -> "0")
                  dsigs)
            (program.pstructs @ program.pclasses) ))
      env.iface_sigs
  in
  (* Dispatch tables in .data: per-interface vtables (one slot per
     struct), per-struct field-name and method-name tables for the
     dynamic paths, and the per-struct pointer tables the runtime
     indexes by struct id. *)
  if program.pinterfaces <> [] then begin
    gput env
      "\n\
       # ---- Interface dispatch tables ----\n\n\
      \    .section .data\n\
      \    .align 3\n";
    List.iter
      (fun (name, rows) ->
        gput env "    .globl emo_iface_%s\n" (Emo_ir.sanitize_ident name);
        gput env "emo_iface_%s:\n" (Emo_ir.sanitize_ident name);
        (* one row per struct, one slot per interface method in the
           interface's own order — the dispatch multiplies the struct id
           by the row's width and reads the method's slot; the slot is
           the implementation when its convention is the interface's
           own, the per-slot adapter when it is not (T8.26) *)
        List.iter
          (fun row ->
            List.iter (fun label -> gput env "    .dword %s\n" label) row)
          rows)
      iface_rows
  end;
  (* The const thunks' memo slots: one flag/value word pair each, in
     .data, read by [emit_const_function]. *)
  if !const_thunks <> [] then begin
    gput env "\n# ---- Const memo slots ----\n\n";
    gput env "    .section .data\n    .align 3\n";
    List.iter
      (fun name ->
        let n = Emo_ir.sanitize_ident name in
        gput env "emo_const_done_%s:\n" n;
        gput env "    .dword 0\n";
        gput env "emo_const_val_%s:\n" n;
        gput env "    .dword 0\n")
      !const_thunks
  end;
  (* The per-struct tables and the two id-indexed pointer tables. The
     pointer tables always exist: the runtime's dynamic helpers
     reference them, and a program without structs just leaves them
     empty. *)
  gput env "\n# ---- Dynamic field and method tables ----\n\n";
  gput env "    .section .data\n    .align 3\n";
  gput env "    .globl emo_class_first\nemo_class_first:\n    .dword %d\n"
    (List.length program.pstructs);
  if program.pstructs @ program.pclasses = [] then
    gput env
      "    .globl emo_struct_names\n\
       emo_struct_names:\n\
      \    .globl emo_field_tables\n\
       emo_field_tables:\n\
      \    .globl emo_mtbls\n\
       emo_mtbls:\n"
  else begin
    (* the name bytes, then each struct's tables, then the id-indexed
       pointer tables *)
    let field_rows =
      List.map
        (fun (c : Emo_ir.struct_) ->
          let info = struct_of env c.Emo_ir.cdisplay in
          let names =
            List.map
              (fun f -> (string_label env f, String.length f))
              info.cls_fields
          in
          (info, names))
        (program.pstructs @ program.pclasses)
    in
    let method_rows =
      List.map
        (fun (c : Emo_ir.struct_) ->
          let info = struct_of env c.Emo_ir.cdisplay in
          let rows =
            List.map
              (fun (m, mangled) ->
                (* a native method's by-name entry is its tag-adapting
                   thunk — the mtable serves the dynamic convention
                   (T8.26) *)
                let target =
                  match
                    Option.bind (List.assoc_opt mangled env.mfuncs) conv_of
                  with
                  | Some _ -> "emo_mthunk_" ^ Emo_ir.sanitize_ident mangled
                  | None -> func_label mangled
                in
                (string_label env m, String.length m, target))
              info.cls_methods
          in
          (info, rows))
        (program.pstructs @ program.pclasses)
    in
    List.iteri
      (fun i (info, names) ->
        let tbl = Printf.sprintf "emo_flds_%d" i in
        gput env "    .globl %s\n%s:\n" tbl tbl;
        gput env "    .dword %d\n    .dword 0\n" (List.length names);
        List.iter
          (fun (label, len) ->
            gput env "    .dword %s\n    .dword %d\n" label len)
          names)
      field_rows;
    gput env "    .globl emo_field_tables\nemo_field_tables:\n";
    List.iteri
      (fun i (info, _) ->
        if info.cls_fields = [] then gput env "    .dword 0\n"
        else gput env "    .dword emo_flds_%d\n" i)
      field_rows;
    List.iteri
      (fun i (info, rows) ->
        let tbl = Printf.sprintf "emo_mts_%d" i in
        gput env "    .globl %s\n%s:\n" tbl tbl;
        gput env "    .dword %d\n    .dword 0\n" (List.length rows);
        List.iter
          (fun (label, len, addr) ->
            gput env "    .dword %s\n    .dword %d\n    .dword %s\n" label len
              addr)
          rows)
      method_rows;
    gput env "    .globl emo_mtbls\nemo_mtbls:\n";
    List.iteri
      (fun i (info, _) ->
        if info.cls_methods = [] then gput env "    .dword 0\n"
        else gput env "    .dword emo_mts_%d\n" i)
      method_rows;
    gput env "    .globl emo_struct_names\nemo_struct_names:\n";
    List.iter
      (fun (info, _) ->
        let display =
          let s = info.cls_display in
          if
            String.starts_with ~prefix:"main." s
            && not (String.contains (String.sub s 5 (String.length s - 5)) '.')
          then String.sub s 5 (String.length s - 5)
          else s
        in
        let label = string_label env display in
        gput env "    .dword %s\n    .dword %d\n" label (String.length display))
      field_rows
  end;
  gput env
    "    .align 3\nemo_rstack:\n    .space 8192\nemo_rdepth:\n    .quad 0\n";
  gput env "    .globl emo_enum_names\nemo_enum_names:\n";
  let enum_rows = List.sort (fun (_, a) (_, b) -> compare a b) env.enums in
  List.iter
    (fun ((_, member), _) ->
      let label = string_label env member in
      gput env "    .dword %s\n    .dword %d\n" label (String.length member))
    enum_rows;
  if env.fresh > 0 then begin
    gput env "\n# ---- String literals ----\n\n    .section .rodata\n";
    List.iter
      (fun (label, s) ->
        gput env "%s:\n" label;
        let n = String.length s in
        let rec chunk i =
          if i < n then begin
            let stop = min (i + 16) n in
            let bytes =
              List.init (stop - i) (fun k ->
                  string_of_int (Char.code s.[i + k]))
            in
            gput env "    .byte %s\n" (String.concat ", " bytes);
            chunk stop
          end
        in
        chunk 0;
        gput env "%s_end:\n" label;
        gput env "    .size %s, . - %s\n" label label)
      (List.rev env.strs)
  end;
  if env.cells <> [] then begin
    gput env "\n# ---- Numeric literal cells ----\n\n    .section .rodata\n";
    List.iter
      (fun (bits, _, label) ->
        (* The height carries the static marker (T18.1): a literal cell's
       memory is the image's, never an arena's, so the claims must pass
       it through — a ring that retained it (a message sharing the
       cell) and the remove that released it would drive a .rodata
       address onto a freelist, and the next allocation would write
       over the image. *)
        gput env
          "    .balign 32\n%s:\n    .quad 0x7ffffff000000001\n    .quad %Ld\n"
          label bits)
      (List.rev env.cells)
  end;
  if env.str_cells <> [] then begin
    gput env "\n# ---- String literal cells ----\n\n    .section .rodata\n";
    List.iter
      (fun (bytes, label) ->
        let n = String.length bytes in
        (* the String block's layout on a 32-byte line, the static marker
           in the height: the claims pass it through, the way a numeric
           literal cell's do *)
        let words = ((n + 7) / 8) + 1 in
        gput env "    .balign 32\n%s:\n    .quad 0x7ffffff0%08x\n    .quad %d\n"
          label words n;
        let rec chunk i =
          if i < n then begin
            let stop = min (i + 16) n in
            let hexs =
              List.init (stop - i) (fun k ->
                  Printf.sprintf "0x%02x" (Char.code bytes.[i + k]))
            in
            gput env "    .byte %s\n" (String.concat ", " hexs);
            chunk stop
          end
        in
        chunk 0)
      (List.rev env.str_cells)
  end;
  if env.arr_blobs <> [] then begin
    gput env
      "\n# ---- Constant array pointer blobs ----\n\n    .section .rodata\n";
    List.iter
      (fun (label, cells) ->
        gput env "    .balign 8\n%s:\n" label;
        Array.iter (fun cell -> gput env "    .quad %s\n" cell) cells)
      (List.rev env.arr_blobs)
  end;
  gput env "%s" (stack_asm ~profile);
  if profile = "user" || profile = "app" then gput env "%s" user_cell_asm;
  if profile = "user" || profile = "app" then
    gput env "%s" user_console_hook_asm;
  (* the const region's floor (the arena track's answer): the demand
     finished counting when the program's emission did, so the tail's
     token becomes the number here — the image's const demand doubled
     and 16 KiB beside it, never below the 64 KiB the scalar bound has
     always carried *)
  let raw = Buffer.contents env.buf in
  let imm = string_of_int (-(const_region_bytes () + 8)) in
  replace_token raw "CONST_REGION_FLOOR_IMM" imm
