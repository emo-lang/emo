(* The Wasm backend: lowers the IR to a WasmGC module (Emo_wasm_module's
   AST), serialized as the binary .wasm — the build's one artifact.

   Value model: every dynamic value is an anyref into a boxed struct —
   $vint (i64), $vfloat (f64), $vbool, $vchar, $vstring (UTF-8 byte
   array), $vtuple, $vbox (its mutable field is the mutability),
   $venum, and one struct per struct with the fields in declaration
   order. The runtime type is the tag: tests compile to
   ref.test/ref.cast.

   Host boundary: println renders into linear memory and calls an
   imported (ptr, len) println; raise calls an imported abort that
   throws in the host; the file-system syscalls cross the same memory,
   the host stashing each answer for the fetch call. $heap is the bump
   cursor for that exchange, starting at 65536 — page 0 below it
   belongs to the host's own scratch. *)

module Ast = Emo_ast
module W = Emo_wasm_module

(* ---- Fixed type table ---- *)

let t_println = 0
let t_abort = 1
let t_float_str = 2
let t_main = 3
let t_sig1 = 4
let t_sig2 = 5
let t_bytes = 6
let t_vstring = 7
let t_vint = 8
let t_vfloat = 9
let t_vbool = 10
let t_vchar = 11
let t_anyarray = 12
let t_vtuple = 13
let t_vbox = 14
let t_venum = 15
let t_vfun = 16
let t_str_eq = 23
let t_strcat = 24
let t_numop = 25
let t_vfun2 = 26
let t_proc = 27
let t_cons = 28
let t_vbytes = 29
let t_bytes_set = 30
let t_lnode = 31
let t_vlist = 32
let t_list2 = 33
let t_vbuilder = 34
let t_builder_new = 35
let t_vmap = 36
let t_str_slice = 37
let t_vatomic = 38
let t_atomic_store = 39
let t_atomic_rm = 40
let t_atomic_cas = 41
let t_file_read = 42
let t_file_write = 43
let t_fetch = 44
let t_alloc = 45
let t_os_open = 46
let t_os_read = 47
let t_os_write = 48
let t_os_close = 49
let t_os_list_dir = 50
let t_os_path = 51
let t_os_rename = 52
let t_os_getcwd = 53
let t_rand_bytes = 54
let t_time_i64 = 55
let t_vbyte = 56
let t_vpid = 57
let t_vvoid = 58
let t_canvas_clear = 59
let t_canvas_rect = 60
let t_canvas_line = 61
let t_canvas_text = 62
let t_canvas_clip = 63
let t_canvas_nop = 64
let t_canvas_font = 65
let t_canvas_frame = 66
let t_canvas_timer = 67
let t_canvas_cancel = 68
let t_canvas_focus = 69
let t_canvas_caret = 70
let t_canvas_size = 71
let t_canvas_image = 72
let t_canvas_stream = 73
let t_canvas_close = 74
let t_deliver_export = 75
let t_pointer_export = 76
let t_int_str = 17
let t_bool_str = 18
let t_char_str = 19
let t_bytes_from_mem = 20
let t_write_bytes = 21
let t_println_v = 22

(* The struct type a built-in kind name answers on: `v.is(String)` and
   friends test the receiver's own value struct, so a value read out of
   a gradual map or array can be asked what it is. A builtin kind with no
   struct here (Ref and the socket handles — no value of those kinds can
   exist on wasm) is answered false by `emit_method` instead. *)
let builtin_is_type (name : string) : int option =
  match name with
  | "Int64" -> Some t_vint
  | "Float64" -> Some t_vfloat
  | "Bool" -> Some t_vbool
  | "Char" -> Some t_vchar
  | "String" -> Some t_vstring
  | "Byte" -> Some t_vbyte
  | "Bytes" -> Some t_vbytes
  | "Tuple" -> Some t_vtuple
  | "Void" -> Some t_vvoid
  | "Array" -> Some t_anyarray
  | "Box" -> Some t_vbox
  | "List" -> Some t_vlist
  | "ArrayBuilder" -> Some t_vbuilder
  | "Map" -> Some t_vmap
  | "Atomic" -> Some t_vatomic
  | "Pid" -> Some t_vpid
  | _ -> None

let runtime_types : W.typ list =
  [
    W.FuncT ([ W.I32; W.I32 ], []);
    (* println *)
    W.FuncT ([ W.I32; W.I32 ], []);
    (* abort *)
    W.FuncT ([ W.F64 ], [ W.I32; W.I32 ]);
    (* float_str *)
    W.FuncT ([], []);
    (* main *)
    W.FuncT ([ W.Anyref ], [ W.Anyref ]);
    (* sig1: one arg *)
    W.FuncT ([ W.Anyref; W.Anyref ], [ W.I32 ]);
    (* sig2: two args, bool *)
    W.ArrayT (W.I8, true);
    (* $bytes *)
    W.StructT [ (W.RefNull t_bytes, false) ];
    (* $vstring *)
    W.StructT [ (W.I64, false) ];
    (* $vint *)
    W.StructT [ (W.F64, false) ];
    (* $vfloat *)
    W.StructT [ (W.I32, false) ];
    (* $vbool *)
    W.StructT [ (W.I32, true) ];
    (* $vchar — the mutable field is what keeps this type distinct from
       $vbool: WasmGC's iso-recursive equivalence makes two separately
       declared structs of the same shape one type, and ref.test could
       not tell a char from a bool *)
    W.ArrayT (W.Anyref, true);
    (* $anyarray *)
    W.StructT [ (W.RefNull t_anyarray, false) ];
    (* $vtuple *)
    W.StructT [ (W.Anyref, true) ];
    (* $vbox *)
    W.StructT [ (W.RefNull t_vstring, false); (W.RefNull t_vstring, false) ];
    (* $venum *)
    W.StructT [ (W.RefNull t_sig1, false) ];
    (* $vfun *)
    W.FuncT ([ W.I64 ], [ W.RefNull t_bytes ]);
    (* int_str *)
    W.FuncT ([ W.I32 ], [ W.RefNull t_bytes ]);
    (* bool_str *)
    W.FuncT ([ W.I32 ], [ W.RefNull t_bytes ]);
    (* char_str *)
    W.FuncT ([ W.I32; W.I32 ], [ W.RefNull t_bytes ]);
    (* bytes_from_mem *)
    W.FuncT ([ W.RefNull t_bytes ], [ W.I32 ]);
    (* write_bytes *)
    W.FuncT ([ W.Anyref ], []);
    (* print_v *)
    W.FuncT ([ W.RefNull t_bytes; W.RefNull t_bytes ], [ W.I32 ]);
    (* str_eq *)
    W.FuncT ([ W.RefNull t_bytes; W.RefNull t_bytes ], [ W.RefNull t_bytes ]);
    (* strcat *)
    W.FuncT ([ W.Anyref; W.Anyref ], [ W.Anyref ]);
    (* numeric/comparison *)
    (* $vfun2: a receive continuation — the branch handler and the
       matcher, both (msg, captured args) -> value *)
    W.StructT [ (W.RefNull t_numop, false); (W.RefNull t_numop, false) ];
    (* $proc: id, alive, parked, mailbox head/tail, handler, args,
       matched branch index *)
    W.StructT
      [
        (W.I32, false);
        (W.I32, true);
        (W.I32, true);
        (W.Anyref, true);
        (W.Anyref, true);
        (W.Anyref, true);
        (W.Anyref, true);
        (W.Anyref, true);
      ];
    W.StructT [ (W.Anyref, true); (W.Anyref, true) ];
    (* $cons: a message-list cell, also the saved-current stack *)
    W.StructT [ (W.RefNull t_bytes, true) ];
    (* $vbytes — the mutable field is what keeps this type distinct from
       $vstring under WasmGC's iso-recursive equivalence *)
    W.FuncT ([ W.Anyref; W.Anyref; W.Anyref ], [ W.Anyref ]);
    (* bytes_set: recv, index, value -> value *)
    W.StructT
      [
        (W.Anyref, false); (W.RefNull t_lnode, true); (W.RefNull t_lnode, true);
      ];
    (* $lnode: a List node — value, prev, next *)
    W.StructT
      [ (W.RefNull t_lnode, true); (W.RefNull t_lnode, true); (W.I32, true) ];
    (* $vlist: head, tail, size *)
    W.FuncT ([ W.Anyref; W.Anyref ], [ W.Anyref ]);
    (* list push: list, value -> list *)
    W.StructT [ (W.RefNull t_anyarray, true); (W.I32, true); (W.I32, true) ];
    (* $vbuilder: items, len, cap — a doubling buffer *)
    W.FuncT ([], [ W.Anyref ]);
    (* builder_new: () -> builder *)
    W.StructT
      [
        (W.RefNull t_anyarray, true);
        (W.RefNull t_anyarray, true);
        (W.I32, true);
        (W.I32, true);
      ];
    (* $vmap: keys, values, count, cap — two parallel doubling buffers,
       the key array's order is the insertion order *)
    W.FuncT ([ W.RefNull t_bytes; W.I32; W.I32 ], [ W.RefNull t_bytes ]);
    (* str_slice: src, start, len -> bytes *)
    W.StructT [ (W.Anyref, true); (W.I32, true) ];
    (* $vatomic — Box's synchronized sibling; the second mutable field is
       what keeps this type distinct from $vbox under WasmGC's
       iso-recursive equivalence *)
    W.FuncT ([ W.Anyref; W.Anyref ], []);
    (* atomic_store: cell, value -> nothing (`store` answers Void) *)
    W.FuncT ([ W.Anyref; W.Anyref ], [ W.Anyref ]);
    (* atomic exchange and the fetch family: cell, value -> previous *)
    W.FuncT ([ W.Anyref; W.Anyref; W.Anyref ], [ W.Anyref ]);
    (* atomic_compare_exchange: cell, expected, fresh -> (Bool, previous) *)
    W.FuncT ([ W.I32; W.I32 ], [ W.I32; W.I32 ]);
    (* file_read: (path ptr, path len) -> (tag, payload size) *)
    W.FuncT ([ W.I32; W.I32; W.I32; W.I32 ], [ W.I32; W.I64 ]);
    (* file_write: (path ptr, path len, data ptr, data len) ->
       (tag, byte count) *)
    W.FuncT ([ W.I32; W.I32 ], [ W.I32 ]);
    (* fetch: (buf ptr, cap) -> copied; the host's stashed answer rides
       into the guest's buffer *)
    W.FuncT ([ W.I32 ], [ W.I32 ]);
    (* alloc: size -> ptr, the bump without the copy *)
    W.FuncT ([ W.I32; W.I32; W.I32 ], [ W.I32; W.I64 ]);
    (* os_open: (path ptr, path len, mode) -> (tag, fd | err size) *)
    W.FuncT ([ W.I64; W.I64 ], [ W.I32; W.I32 ]);
    (* os_read: (fd, n) -> (tag, payload size) *)
    W.FuncT ([ W.I64; W.I32; W.I32 ], [ W.I32; W.I64 ]);
    (* os_write: (fd, data ptr, data len) -> (tag, byte count) *)
    W.FuncT ([ W.I64 ], [ W.I32; W.I64 ]);
    (* os_close: (fd) -> (tag, 0 | err size) *)
    W.FuncT ([ W.I32; W.I32 ], [ W.I32; W.I32 ]);
    (* os_list_dir: (path ptr, path len) -> (tag, payload size) *)
    W.FuncT ([ W.I32; W.I32 ], [ W.I32; W.I64 ]);
    (* os_path: mkdir / rmdir / unlink / chdir share the shape:
       (path ptr, path len) -> (tag, 0 | err size) *)
    W.FuncT ([ W.I32; W.I32; W.I32; W.I32 ], [ W.I32; W.I64 ]);
    (* os_rename: (old ptr, old len, new ptr, new len) -> (tag, 0 | size) *)
    W.FuncT ([], [ W.I32; W.I32 ]);
    (* os_getcwd: () -> (tag, payload size) *)
    W.FuncT ([ W.I64 ], [ W.I32; W.I32 ]);
    (* rand_bytes: (n) -> (tag, payload size) *)
    W.FuncT ([], [ W.I64 ]);
    (* time_now_ms / time_mono_ns: () -> the reading, i64 *)
    W.StructT [ (W.I64, true) ];
    (* $vbyte — the mutable field is what keeps this type distinct from
       $vint: a Byte and an Int64 are one value at run time otherwise,
       and `b == 7` answers true where the checker says false *)
    W.StructT [ (W.I32, true); (W.I32, true) ];
    (* $vpid — the Pid's own shape, the interpreter's and the c host's:
       a Pid is not a number, so it renders `<pid N>` and equals by its
       number alone. The second word keeps the shape one no other value
       shares — a lone mutable i32 is $vchar's exact shape, and the
       engine's canonical maps would let `ref.test $vchar` answer a
       Pid (the char arm's char_str then rendered the pid number as a
       code point — the NUL-and-U+0001 prints the probe caught) *)
    W.StructT [ (W.I32, false); (W.I64, false) ];
    (* $vvoid — Void's own struct, distinct from $vtuple so `v.is(Void)`
       and the `()` literal never read as one another. Two immutable
       scalar fields (i32, i64) match no runtime type and no struct or
       closure shape (their fields are mutable anyref or ref-typed). *)
    W.FuncT ([ W.I64 ], []);
    (* canvas_clear: (color) -> nothing *)
    W.FuncT ([ W.F64; W.F64; W.F64; W.F64; W.F64; W.I64 ], []);
    (* canvas_rect: (x, y, w, h, radius, color) -> nothing *)
    W.FuncT ([ W.F64; W.F64; W.F64; W.F64; W.F64; W.I64; W.I64 ], []);
    (* canvas_line: (x1, y1, x2, y2, width, dash, color) -> nothing *)
    W.FuncT ([ W.I32; W.I32; W.F64; W.F64; W.F64; W.I64; W.I64 ], []);
    (* canvas_text: (body ptr, body len, x, y, size, weight, color) ->
       nothing *)
    W.FuncT ([ W.F64; W.F64; W.F64; W.F64 ], []);
    (* canvas_set_clip: (x, y, w, h) -> nothing *)
    W.FuncT ([], []);
    (* canvas_clear_clip: () -> nothing *)
    W.FuncT ([ W.I32; W.I32 ], []);
    (* canvas_set_font: (family ptr, family len) -> nothing *)
    W.FuncT ([ W.I64 ], []);
    (* canvas_frame_request: (tag) -> nothing *)
    W.FuncT ([ W.I64; W.I64 ], []);
    (* canvas_timer_request: (tag, ms) -> nothing *)
    W.FuncT ([ W.I64 ], []);
    (* canvas_timer_cancel: (tag) -> nothing *)
    W.FuncT ([], []);
    (* canvas_input_focus: () -> nothing *)
    W.FuncT ([ W.F64; W.F64; W.F64; W.F64 ], []);
    (* canvas_input_caret: (x, y, w, h) -> nothing *)
    W.FuncT ([ W.F64; W.F64 ], []);
    (* canvas_size: (width, height) -> nothing *)
    W.FuncT ([ W.I32; W.I32; W.F64; W.F64; W.F64; W.F64 ], []);
    (* canvas_image: (src ptr, src len, x, y, w, h) -> nothing *)
    W.FuncT ([ W.I64; W.I32; W.I32 ], []);
    (* canvas_stream_open: (tag, url ptr, url len) -> nothing *)
    W.FuncT ([ W.I64 ], []);
    (* canvas_stream_close: (tag) -> nothing *)
    W.FuncT ([ W.I64; W.I32; W.I32; W.I64 ], []);
    (* the deliver export: (tag, text ptr, text len, key) -> nothing *)
    W.FuncT ([ W.I64; W.I64; W.F64; W.F64; W.F64; W.F64 ], []);
    (* the pointer export: (tag, code, x, y, dx, dy) -> nothing *)
  ]

let i_print = 0
let i_abort = 1
let i_float_str = 2
let i_file_read = 3
let i_file_write = 4
let i_fetch = 5
let i_os_open = 6
let i_os_read = 7
let i_os_write = 8
let i_os_close = 9
let i_os_list_dir = 10
let i_os_mkdir = 11
let i_os_rmdir = 12
let i_os_unlink = 13
let i_os_rename = 14
let i_os_getcwd = 15
let i_os_chdir = 16
let i_rand_bytes = 17
let i_time_now_ms = 18
let i_time_mono_ns = 19
let i_canvas_clear = 20
let i_canvas_rect = 21
let i_canvas_line = 22
let i_canvas_text = 23
let i_canvas_set_clip = 24
let i_canvas_clear_clip = 25
let i_canvas_set_font = 26
let i_canvas_frame_request = 27
let i_canvas_timer_request = 28
let i_canvas_timer_cancel = 29
let i_canvas_input_focus = 30
let i_canvas_input_caret = 31
let i_canvas_size = 32
let i_canvas_image = 33
let i_canvas_stream_open = 34
let i_canvas_stream_close = 35

(* The --wasi import indices: twenty-seven imports. The stdio doors and
   the exit channel ride the shape the stdout probe validated; the
   stream/future/resource builtins and the filesystem, random, and
   environment doors land on the canonical ABI's lowered signatures
   (T81.5). Shared shapes: the unit-handle doors (exit, the drops,
   resource.drop, read-directory, the three environment doors) share
   one type, as do the (h,ptr,n)->count stream doors. *)
let i_wvs_out = 0

(* stdout write-via-stream *)
let i_wvs_err = 1

(* stderr write-via-stream *)
let i_exit_code = 2
let i_s_new = 3
let i_s_write = 4
let i_s_read = 5
let i_s_dw = 6

(* stream.drop-writable *)
let i_s_dr = 7

(* stream.drop-readable — the u8 file stream *)
let i_s_dr_dir = 8

(* stream.drop-readable — the directory-entry stream *)
let i_fdr_cli = 9

(* future.drop-readable — the stdio future *)
let i_f_read = 10

(* future.read — the fs future *)
let i_fdr_fs = 11

(* future.drop-readable — the fs future *)
let i_rdrop = 12

(* resource.drop — the descriptor *)
let i_rvs = 13

(* fs read-via-stream *)
let i_wvs_fs = 14

(* fs write-via-stream *)
let i_avs = 15

(* fs append-via-stream *)
let i_rdir = 16

(* fs read-directory *)
let i_mkdir = 17

(* fs create-directory-at *)
let i_open = 18

(* fs open-at *)
let i_rmdir = 19

(* fs remove-directory-at *)
let i_rename = 20

(* fs rename-at *)
let i_unlink = 21

(* fs unlink-file-at *)
let i_pre = 22

(* get-directories *)
let i_rand = 23

(* get-random-bytes *)
let i_env = 24

(* get-environment *)
let i_argv = 25

(* get-arguments *)
let i_cwd = 26

(* get-initial-cwd *)
let i_s_read_dir = 27

(* stream.read — the directory-entry batch door *)
let i_wall = 28

(* wasi:clocks/system-clock now — the instant rides the retptr *)
let i_mono = 29

(* wasi:clocks/monotonic-clock now — the mark, one flat i64 *)
let wasi_import_count = 30

(* The wasi mode's fixed scratch cells — page 0, all below the 65536
   heap base. The bump cursor cell is shared with the provider's realloc
   (see Emo_component's provider): one cursor, two allocators, no
   overlap. *)
let wasi_bump_cell = 0x100
let wasi_fs_flag = 0x1000

(* the fs-init'd flag: zero means the preopens and the cwd hint are
   still unfetched *)
let wasi_pre_count = 0x1004

(* the preopen table: 12-byte entries (desc, prefix ptr, prefix len),
   16 slots *)
let wasi_pre_base = 0x1008

(* the cwd hint: (ptr, len) *)
let wasi_cwd_cell = 0x1100

(* the fd table: 8-byte entries (desc, cursor), 64 slots, fds 3.. *)
let wasi_fd_base = 0x1200

(* the list answers: (ptr, len) *)
let wasi_retp_a = 0x1600

(* the handle pairs: (stream, future) *)
let wasi_retp_b = 0x1608

(* the two-byte result<_,err> answers and the open-at handle *)
let wasi_retp_c = 0x1610

(* the instant record: s64 seconds at +0, u32 nanoseconds at +8 *)
let wasi_clock_cell = 0x1620

(* the stream.read scratch, 4096 bytes *)
let wasi_scratch = 0x2000

(* Every defined function's index follows the imports: the twenty
   doors a module always carries, the canvas package's seven drawing
   doors, its six scheduling and affordance doors, the picture door,
   and the two stream doors. *)
let import_count = 36

(* The ABI mode: the Node canonical host's twenty `emo.*` imports, or
   the WASI 0.3 component's twenty-nine — the stdio doors, the exit
   channel, the stream/future/resource builtins, and the filesystem,
   random, environment, and clocks doors (step 85, the clocks rung).
   [assemble] sets both before any lowering reads the indices; the wasi
   import table and the lowered-function list branch on [wasi_mode]. *)
let wasi_mode = ref false
let import_base = ref import_count
let wasi_import_base = wasi_import_count

(* The type table's indices are spelled twice — once as the table's
   order, once as the `t_*` constants — and a type inserted between the
   two without both moving produced two modules that failed validation
   at the host (a door called with another door's signature). The pair
   is checked here, at every build, against the table itself: a constant
   that no longer names its position is a wrong module, and this is
   where it says so. *)
let () =
  let at i =
    match List.nth_opt runtime_types i with
    | Some (W.FuncT (params, results)) ->
        (List.length params, List.length results)
    | Some _ -> (-1, -1)
    | None -> (-2, -2)
  in
  let check name i params results =
    if at i <> (params, results) then
      raise
        (Failure
           (Printf.sprintf
              "emo_wasm: the type constant %s = %d does not name a \
               %d->%d                function type in the table (the table has \
               %d->%d there)"
              name i params results
              (fst (at i))
              (snd (at i))))
  in
  check "t_canvas_clear" t_canvas_clear 1 0;
  check "t_canvas_rect" t_canvas_rect 6 0;
  check "t_canvas_line" t_canvas_line 7 0;
  check "t_canvas_text" t_canvas_text 7 0;
  check "t_canvas_clip" t_canvas_clip 4 0;
  check "t_canvas_nop" t_canvas_nop 0 0;
  check "t_canvas_font" t_canvas_font 2 0;
  check "t_canvas_frame" t_canvas_frame 1 0;
  check "t_canvas_timer" t_canvas_timer 2 0;
  check "t_canvas_cancel" t_canvas_cancel 1 0;
  check "t_canvas_focus" t_canvas_focus 0 0;
  check "t_canvas_caret" t_canvas_caret 4 0;
  check "t_canvas_size" t_canvas_size 2 0;
  check "t_canvas_image" t_canvas_image 6 0;
  check "t_canvas_stream" t_canvas_stream 3 0;
  check "t_canvas_close" t_canvas_close 1 0;
  check "t_deliver_export" t_deliver_export 4 0;
  check "t_pointer_export" t_pointer_export 6 0;
  (* and the import count is the node host's door list's own length —
     the twenty doors before the canvas package, in the table's order,
     with `os_path` the one type four of them share *)
  let canvas_doors = 16 in
  if import_count <> 20 + canvas_doors then
    raise
      (Failure
         (Printf.sprintf
            "emo_wasm: import_count = %d but the node host carries %d doors \
             (twenty before the canvas package, %d in it)"
            import_count (20 + canvas_doors) canvas_doors))

(* The bump cursor: the wasi mode's guest allocations advance the same
   shared cell the provider's realloc advances. *)
let bump_read () : W.instr list =
  if !wasi_mode then [ W.I32_const wasi_bump_cell; W.I32_load ]
  else [ W.Global_get 0 ]

let bump_write () : W.instr list =
  (* the call site pushes [cursor cell; new cursor] — the store pops
     value first, address second *)
  if !wasi_mode then [ W.I32_store ] else [ W.Global_set 0 ]

(* Runtime function indices: imports 0..import_count-1, then these —
   written relative to the import base, so a mode with a different
   import table shifts every defined function mechanically. *)
let rt name =
  let b = !import_base in
  match name with
  | "add" -> b
  | "sub" -> b + 1
  | "mul" -> b + 2
  | "div" -> b + 3
  | "mod" -> b + 4
  | "neg" -> b + 5
  | "lt" -> b + 6
  | "le" -> b + 7
  | "gt" -> b + 8
  | "ge" -> b + 9
  | "eq" -> b + 10
  | "ne" -> b + 11
  | "to_str" -> b + 12
  | "println" -> b + 13
  | "strcat" -> b + 14
  | "box" -> b + 15
  | "throw" -> b + 16
  | "int_str" -> b + 17
  | "bool_str" -> b + 18
  | "char_str" -> b + 19
  | "instance_str" -> b + 20
  | "write_bytes" -> b + 21
  | "bytes_from_mem" -> b + 22
  | "str_eq" -> b + 23
  | "deep_eq" -> b + 24
  | "append" -> b + 25
  | "spawn_fresh" -> b + 26
  | "spawn_end" -> b + 27
  | "send" -> b + 28
  | "recv_find" -> b + 29
  | "recv_idx" -> b + 30
  | "park" -> b + 31
  | "driver_next" -> b + 32
  | "driver_resume" -> b + 33
  | "driver_run" -> b + 34
  | "self_pid" -> b + 35
  | "halt" -> b + 36
  | "proc_end" -> b + 37
  | "bit_and" -> b + 38
  | "bit_or" -> b + 39
  | "bit_xor" -> b + 40
  | "shl" -> b + 41
  | "shr" -> b + 42
  | "bnot" -> b + 43
  | "bytes_new" -> b + 44
  | "bytes_get" -> b + 45
  | "bytes_set" -> b + 46
  | "bytes_u16_get" -> b + 47
  | "bytes_u32_get" -> b + 48
  | "bytes_u64_get" -> b + 49
  | "bytes_u16_set" -> b + 50
  | "bytes_u32_set" -> b + 51
  | "bytes_u64_set" -> b + 52
  | "bytes_from_str" -> b + 53
  | "bytes_to_str" -> b + 54
  | "bytes_label" -> b + 55
  | "init" -> b + 56
  | "main" -> b + 57
  | "list_new" -> b + 58
  | "list_push_front" -> b + 59
  | "list_push_back" -> b + 60
  | "list_pop_front" -> b + 61
  | "list_pop_back" -> b + 62
  | "list_len" -> b + 63
  | "list_str" -> b + 64
  | "str_substring" -> b + 65
  | "builder_new" -> b + 66
  | "builder_push" -> b + 67
  | "builder_get" -> b + 68
  | "builder_to_array" -> b + 69
  | "array_str" -> b + 70
  | "builder_str" -> b + 71
  | "map_new" -> b + 72
  | "map_get" -> b + 73
  | "map_set" -> b + 74
  | "map_has" -> b + 75
  | "map_remove" -> b + 76
  | "map_len" -> b + 77
  | "map_keys" -> b + 78
  | "map_values" -> b + 79
  | "map_str" -> b + 80
  | "map_key_eq" -> b + 81
  | "map_dbg" -> b + 82
  | "str_quote" -> b + 83
  | "bytes_str" -> b + 84
  | "deep_copy" -> b + 85
  | "str_slice" -> b + 86
  | "str_starts_with" -> b + 87
  | "str_split" -> b + 88
  | "tuple_str" -> b + 89
  | "str_index_of" -> b + 90
  | "str_trim" -> b + 91
  | "str_lower" -> b + 92
  | "str_to_int64" -> b + 93
  | "atomic_new" -> b + 94
  | "atomic_load" -> b + 95
  | "atomic_store" -> b + 96
  | "atomic_exchange" -> b + 97
  | "atomic_compare_exchange" -> b + 98
  | "atomic_fetch_add" -> b + 99
  | "atomic_fetch_sub" -> b + 100
  | "atomic_fetch_and" -> b + 101
  | "atomic_fetch_or" -> b + 102
  | "atomic_fetch_xor" -> b + 103
  | "alloc" -> b + 104
  | "float_str" -> b + 105
  | "wasi_err_text" -> b + 106
  | "wasi_fs_init" -> b + 107
  | "wasi_mem_eq" -> b + 108
  | "wasi_resolve" -> b + 109
  | "wasi_read_upto" -> b + 110
  | "wasi_write_cycle" -> b + 111
  | "wasi_fd_alloc" -> b + 112
  | "wasi_fd_lookup" -> b + 113
  | "wasi_fd_close" -> b + 114
  | "wasi_sort_builder" -> b + 115
  | "wasi_open_at" -> b + 116
  | "wasi_env_scan" -> b + 117
  | "wasi_argv_array" -> b + 118
  | "wasi_rand_fill" -> b + 119
  | "wasi_listdir_scan" -> b + 120
  (* the sort pair rides after the mode's own tail: the hosted build's
     last slot is the allocator, the wasi build's the directory scan *)
  | "emo_cmp" -> if !wasi_mode then b + 121 else b + 105
  | "array_sort" -> if !wasi_mode then b + 122 else b + 106
  | "str_upper" -> if !wasi_mode then b + 123 else b + 107
  | "str_chars" -> if !wasi_mode then b + 124 else b + 108
  (* the gradual operators' refusal rides late in both modes: the kind
     names, the binary sentence, the unary one *)
  | "type_name" -> if !wasi_mode then b + 125 else b + 109
  | "op_mismatch" -> if !wasi_mode then b + 126 else b + 110
  | "unary_mismatch" -> if !wasi_mode then b + 127 else b + 111
  | "no_member" -> if !wasi_mode then b + 128 else b + 112
  | "not_checked" -> if !wasi_mode then b + 129 else b + 113
  | "and_checked" -> if !wasi_mode then b + 130 else b + 114
  | "or_checked" -> if !wasi_mode then b + 131 else b + 115
  (* the String replace rides after the refusal, last in both modes *)
  | "str_replace" -> if !wasi_mode then b + 132 else b + 116
  | "bytes_to_hex" -> if !wasi_mode then b + 133 else b + 117
  | "param_check" -> if !wasi_mode then b + 134 else b + 118
  (* the List copy rides after the refusal pivot, then the late String
     methods (contains, ends_with, to_float64) *)
  | "list_to_array" -> if !wasi_mode then b + 135 else b + 119
  | "str_contains" -> if !wasi_mode then b + 136 else b + 120
  | "str_ends_with" -> if !wasi_mode then b + 137 else b + 121
  | "str_to_float64" -> if !wasi_mode then b + 138 else b + 122
  | _ -> failwith ("wasm: bad runtime function: " ^ name)

(* imports, then the runtime funcs above (the numeric core, the
   scheduler, the bit and bytes ops, init + main), then the List ops —
   main stays at b+57 so the exported entry keeps its index. The
   String substring runtime and the ArrayBuilder ops sit after main
   for the same reason, as do the array and builder renderings the
   `to_str` chain calls, the Map ops after those, the Bytes rendering,
   the send snapshot's deep copy, the String split surface, the tuple
   rendering, the rest of the String surface, the atomics, the bump
   allocator last — and the wasi mode's guest-side float formatter
   after the allocator, the wasi filesystem runtime after that: the
   error-code texts, the preopen fetch, the path resolution, the
   bounded stream read, the fs write cycle, the fd table, the name
   sort, the open-at and one-string-at wrappers, the environment scan,
   the argv array, the entropy fill, the directory-entry scan — and the
   Array sort's compare and merge pair after those in both modes, and
   the gradual operators' refusal after the pair: the kind names, the
   two sentences, the missing-member one — and the String replace after
   the refusal. *)
let runtime_count () = !import_base + if !wasi_mode then 139 else 123

(* ---- Lowering state ---- *)

type env = {
  mutable rev : W.instr list;
  mutable local_decls : W.valtype list;
  mutable local_map : (string * int) list;
  mutable binders : (string * W.instr list) list;
  mutable fname : string;
  mutable current_struct : string option;
  mutable fresh : int;
  mutable types : W.typ list;
  mutable ntypes : int;
  mutable struct_type : (string * int) list;
  mutable struct_field : (string * (string * int) list) list;
  mutable funcs : (string * int) list;
  mutable func_arity : (string * int) list;
  mutable closure_types : (int * (int * int)) list;
  mutable nfuncs : int;
  mutable fforeigns : string list;
      (* `foreign def` names: the binding is skipped, a call refuses *)
  mutable cells : int list;
      (* the local slots that hold a cell: a `var` a closure captures
         binds into a $vbox, the slot holds the box, and every read and
         write of the binding — in the defining scope and in the closure
         body alike — goes through it. Keyed by the slot, not the Emo
         name: a shadowing binding allocates a fresh slot and stops
         hitting the cell with no bookkeeping of its own *)
  mutable captured : string list;
      (* the Emo names the closure literals of the body being emitted
         take free: a `var` binding whose name lands here becomes a
         cell, and every closure carries its captures *)
  mutable def_closures : (int * int) list;
      (* a def handed over as a value runs through a hidden wrapper that
         takes the closure calling convention; the wrapper is one per
         def (the def's function index → the wrapper's) *)
  mutable spawn_wrappers : (int * int) list;
      (* the fresh-process entry wrapper for each spawned def (the def's
         function index → the hidden t_numop wrapper's) *)
  mutable strings : (string * int) list;
  mutable string_pool : string list;
  mutable iface_structs : (string * string list) list;
  mutable structs : Emo_ir.struct_ list;
  mutable class_names : string list;
  mutable hidden : (int * W.func_type) list;
  mutable depth : int;
      (* control frames currently open (blocks, loops, ifs): a br's
         relative depth is counted against this *)
  mutable loops : (int * int) list;
      (* each enclosing loop's (exit depth, continue depth) — the env
         depth outside the frame that carries each label, innermost
         first; break/continue branch by the difference *)
  mutable consts : string list;
      (* the program's const-thunk names; a thunk memoizes into two
         module globals (see [memo_cell]) *)
  mutable gvars : string list;
      (* the program's module-level `var` names, in declaration order;
         each owns one mutable anyref global (see [global_var_cell]) *)
  mutable memo_idx : (string * (int * int)) list;
      (* const thunk → (done-flag global, value global), assigned in
         first-emission order, most recent first *)
  cps_funcs : string list;
  mutable cps_body : bool;
}

let e env i = env.rev <- i :: env.rev
let es env xs = env.rev <- List.rev_append xs env.rev

(* Runs [body] for its emission and hands the instructions back as a
   list, leaving the buffer as it was — the way an arm of a run-time
   dispatch is built from code written in the imperative style. *)
let capturing env (body : unit -> unit) : W.instr list =
  let mark = env.rev in
  body ();
  let rec take cur acc =
    if cur == mark then acc
    else match cur with i :: rest -> take rest (i :: acc) | [] -> acc
  in
  let instrs = take env.rev [] in
  env.rev <- mark;
  instrs

(* The builtin method arms that fire on the name alone, with no static
   guard on the receiver's type. A struct method of the same name and
   arity would be routed to the builtin — and trap on the cast — unless
   the instance answers first, so [method_call] wraps these names in the
   instance-first dispatch. Kept in step with the arms of
   [builtin_method_call]. *)
let unguarded_builtin_arms =
  [
    ("to_string", 0);
    ("length", 0);
    ("get", 1);
    ("set", 2);
    ("has", 1);
    ("remove", 1);
    ("keys", 0);
    ("values", 0);
    ("substring", 2);
    ("starts_with?", 1);
    ("ends_with?", 1);
    ("contains?", 1);
    ("index_of", 1);
    ("trim", 0);
    ("lower", 0);
    ("upper", 0);
    ("split", 1);
    ("replace", 2);
    ("chars", 0);
    ("append", 1);
    ("read", 0);
    ("replace", 1);
    ("push_front", 1);
    ("push_back", 1);
    ("pop_front", 0);
    ("pop_back", 0);
    ("to_bytes", 0);
    ("get_u16_le", 1);
    ("get_u32_le", 1);
    ("get_u64_le", 1);
    ("set_u16_le", 2);
    ("set_u32_le", 2);
    ("set_u64_le", 2);
    ("to_hex", 0);
    ("sqrt", 0);
    ("floor", 0);
    ("ceil", 0);
    ("trunc", 0);
    ("to_float64", 0);
    ("to_int64", 0);
    ("to_byte", 0);
    ("to_bits", 0);
    ("from_int64", 1);
    ("from_bits", 1);
    ("is", 1);
  ]

let type_idx env (t : W.typ) : int =
  (* env.types accumulates program types in reverse AFTER the fixed
     runtime head; indices are absolute (runtime head first). *)
  let base = List.length runtime_types in
  let rec find i = function
    | [] -> None
    | t' :: rest -> if t = t' then Some (base + i) else find (i + 1) rest
  in
  match find 0 (List.rev env.types) with
  | Some i -> i
  | None ->
      let i = env.ntypes in
      env.types <- t :: env.types;
      env.ntypes <- i + 1;
      i

(* A first-struct function's value type: a struct around a function type
   with one anyref parameter per call argument plus the trailing
   captures array, the struct carrying the code pointer and the same
   captures array. Both ends of a dynamic call know the arity
   statically — the closure's parameter list and the call's argument
   list — so the struct type is what each end casts to, and the
   captures ride the call like an extra argument: the callee's
   prologue unpacks the array into its own slots. *)
let closure_type env n =
  match List.assoc_opt n env.closure_types with
  | Some pair -> pair
  | None ->
      let sig_t =
        type_idx env
          (W.FuncT
             ( List.init n (fun _ -> W.Anyref) @ [ W.RefNull t_anyarray ],
               [ W.Anyref ] ))
      in
      let struct_t =
        type_idx env
          (W.StructT [ (W.RefNull sig_t, false); (W.RefNull t_anyarray, false) ])
      in
      env.closure_types <- (n, (struct_t, sig_t)) :: env.closure_types;
      (struct_t, sig_t)

let fresh_local env name (t : W.valtype) : int =
  let idx = List.length env.local_decls in
  env.local_decls <- env.local_decls @ [ t ];
  env.local_map <- (name, idx) :: env.local_map;
  idx

(* A struct's display name as the interpreter says it: the entry module
   renders bare — the interpreter names the entry file's module nothing —
   and a main/ subdirectory keeps its full path. The instance rendering
   and the runtime refusals both speak it. *)
let entry_bare (display : string) : string =
  let drop = "main." in
  if
    String.starts_with ~prefix:drop display
    && not
         (String.contains
            (String.sub display 5 (String.length display - 5))
            '.')
  then String.sub display 5 (String.length display - 5)
  else display

let string_bytes_instrs (s : string) : W.instr list =
  let n = String.length s in
  List.mapi (fun i _ -> W.I32_const (Char.code s.[i])) (List.init n Fun.id)
  @ [ W.Array_new_fixed (t_bytes, n) ]

(* The pool global of a constant string, registering it on first use. *)
let string_pool_global env (s : string) : int =
  match List.assoc_opt s env.strings with
  | Some g -> g
  | None ->
      (* The memo slots of every const thunk and the cell of every
         module-level `var` sit between the scheduler cursor (global 0)
         and the pool, so the pool's base shifts by two words per thunk
         and one per `var` — known up front from the IR. *)
      let g =
        1
        + (2 * List.length env.consts)
        + List.length env.gvars + 6
        + List.length env.string_pool
      in
      env.strings <- (s, g) :: env.strings;
      env.string_pool <- s :: env.string_pool;
      g

let string_const env (s : string) =
  e env (W.Global_get (string_pool_global env s))

(* The same, as an instruction list — the syscall lowering builds
   blocks that outlive a single append. *)
let string_const_code env (s : string) : W.instr list =
  [ W.Global_get (string_pool_global env s) ]

(* A const thunk's memo globals: the done flag (i32) and the value slot
   (anyref). The slot pair is fixed by the const's position in the
   program's const list, so every index in the module — string pool,
   driver globals, pool init — agrees without depending on emission
   order. Both sit after global 0 and before the string pool. *)
let memo_cell env fname =
  match List.assoc_opt fname env.memo_idx with
  | Some pair -> pair
  | None ->
      let k =
        let rec pos i = function
          | [] -> failwith ("const thunk not registered: " ^ fname)
          | c :: rest -> if c = fname then i else pos (i + 1) rest
        in
        pos 0 env.consts
      in
      let pair = (1 + (2 * k), 2 + (2 * k)) in
      env.memo_idx <- (fname, pair) :: env.memo_idx;
      pair

(* A module-level `var`'s cell: one mutable anyref global, fixed by the
   var's position in the program's global list — the same
   position-not-emission rule [memo_cell] runs on. It sits after the
   const memo slots and before the string pool. *)
let global_var_cell env gname =
  let k =
    let rec pos i = function
      | [] -> failwith ("module-level var not registered: " ^ gname)
      | g :: rest -> if g = gname then i else pos (i + 1) rest
    in
    pos 0 env.gvars
  in
  1 + (2 * List.length env.consts) + k

(* The i32 truthiness of a bool-struct value: the value arrives as
   anyref, so it is narrowed to $vbool before the field read. *)
let truthy (v : W.instr list) : W.instr list =
  v @ [ W.Ref_cast t_vbool; W.Struct_get (t_vbool, 0) ]

(* ---- The file-system syscalls ----

   The protocol (emo_wasm_host implements the other half): a syscall
   import takes its string arguments as (ptr, len) pairs written by
   write_bytes, and answers (tag, size) — tag 0 ok, tag set means the
   host stashed the reason text it formatted whole; count-bearing
   syscalls answer (tag, i64) with the payload size riding the count
   on the error path. The guest allocates the payload buffer with
   alloc and copies the answer out with fetch. *)

(* Pushes (ptr, len) for a string value's bytes: bump-allocate and
   copy through write_bytes, the length beside them. *)
let string_args env (code : W.instr list) : W.instr list =
  let b = fresh_local env "__str_bytes" (W.RefNull t_bytes) in
  code
  @ [
      W.Ref_cast t_vstring;
      W.Struct_get (t_vstring, 0);
      W.Local_set b;
      W.Local_get b;
      W.Call (rt "write_bytes");
      W.Local_get b;
      W.Array_len t_bytes;
    ]

(* Copies the host's stashed payload — the contents, or the reason —
   into a bump buffer and builds the $vstring. *)
let fetch_string env ~(size : W.instr list) : W.instr list =
  let n = fresh_local env "__pay_size" W.I32 in
  let buf = fresh_local env "__pay_buf" W.I32 in
  size
  @ [
      W.Local_set n;
      W.Local_get n;
      W.Call (rt "alloc");
      W.Local_set buf;
      W.Local_get buf;
      W.Local_get n;
      W.Call i_fetch;
      W.Drop;
      W.Local_get buf;
      W.Local_get n;
      W.Call (rt "bytes_from_mem");
      W.Struct_new t_vstring;
    ]

(* The (R, v) pair a syscall lowers to: the tag on the stack picks the
   member, ok_code / err_code each leave the pair's second element on
   the stack. *)
let r_pair env ~(ok : W.instr list) ~(err : W.instr list) : W.instr list =
  let pair member second =
    string_const_code env "R"
    @ string_const_code env member
    @ [ W.Struct_new t_venum ] @ second
    @ [ W.Array_new_fixed (t_anyarray, 2); W.Struct_new t_vtuple ]
  in
  [ W.If (W.Result W.Anyref, pair "error" err, pair "ok" ok) ]

(* ---- The wasi door helpers ----

   The wasi-mode runtime implementations lower onto the wasi imports
   through these: the R error shape the Node host's osFail spells, and
   the path resolution call. *)

(* The wasi-mode R error: <prefix> + <path> + ": " + <text> — the text
   the error code answers through wasi_err_text. An empty [path] list
   skips the join (the no-arg doors: read, write, close). *)
let wasi_fail env ~(prefix : string) ~(path : W.instr list)
    ~(code : W.instr list) : W.instr list =
  (* the pool globals ride $vstring; strcat takes $bytes — each const
     unwraps through the cast, the shape every pool consumer uses *)
  let const_bytes s =
    string_const_code env s
    @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
  in
  let err_b =
    code
    @ [
        W.I32_const wasi_retp_c;
        W.Call (rt "wasi_err_text");
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
      ]
  in
  let joined =
    match path with
    | [] ->
        const_bytes prefix @ const_bytes ": "
        @ [ W.Call (rt "strcat") ]
        @ err_b
        @ [ W.Call (rt "strcat") ]
    | _ ->
        const_bytes prefix @ path
        @ [ W.Call (rt "strcat") ]
        @ const_bytes ": "
        @ [ W.Call (rt "strcat") ]
        @ err_b
        @ [ W.Call (rt "strcat") ]
  in
  joined @ [ W.Struct_new t_vstring ]

(* wasi_resolve's three answers into locals. *)
let wasi_resolve env ~(ptr : int) ~(len : int) ~(desc : int) ~(relp : int)
    ~(rell : int) : W.instr list =
  [
    W.Local_get ptr;
    W.Local_get len;
    W.Call (rt "wasi_resolve");
    W.Local_set rell;
    W.Local_set relp;
    W.Local_set desc;
  ]

(* The cycle: [base] holds the packed i64 handle the caller has set;
   [base+1] the readable end, [base+2] the writable, [base+3] the
   future; [ptr]/[len] the payload instructions (evaluated between the
   hand-off and the write, the order the probe validated); [wvs] the
   stdout or stderr door. *)
let wasi_cycle_instrs ~(base : int) ~(wvs : int) ~(ptr : W.instr list)
    ~(len : W.instr list) ~(exit_after : bool) : W.instr list =
  [
    W.Local_get base;
    W.I32_wrap_i64;
    W.Local_set (base + 1);
    W.Local_get base;
    W.I64_const 32L;
    W.I64_shr_u;
    W.I32_wrap_i64;
    W.Local_set (base + 2);
    W.Local_get (base + 1);
    W.Call wvs;
    W.Local_set (base + 3);
    W.Local_get (base + 2);
  ]
  @ ptr @ len
  @ [
      W.Call i_s_write;
      W.Drop;
      W.Local_get (base + 2);
      W.Call i_s_dw;
      W.Local_get (base + 3);
      W.Call i_fdr_cli;
    ]
  @
  if exit_after then [ W.I32_const 1; W.Call i_exit_code; W.Unreachable ]
  else []

(* The i64 inside a $vint value. *)
let int64_of (code : W.instr list) : W.instr list =
  code @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]

(* Calls a (tag, i64) syscall: leaves the tag on the stack, hands back
   the count's local. *)
let sys_count env (import : int) (code : W.instr list) : W.instr list * int =
  let tag = fresh_local env "__sys_tag" W.I32 in
  let v = fresh_local env "__sys_v" W.I64 in
  (code @ [ W.Call import; W.Local_set v; W.Local_set tag; W.Local_get tag ], v)

(* Calls a (tag, i32) syscall: leaves the tag on the stack, hands back
   the payload size's local. *)
let sys_size env (import : int) (code : W.instr list) : W.instr list * int =
  let tag = fresh_local env "__sys_tag" W.I32 in
  let n = fresh_local env "__sys_size" W.I32 in
  (code @ [ W.Call import; W.Local_set n; W.Local_set tag; W.Local_get tag ], n)

(* The struct-member name behind a mangled method fname: the mangled
   form is `cname "__" member`. *)
let member_name (c : Emo_ir.struct_) (m : Emo_ir.func) : string =
  let prefix = c.Emo_ir.cname ^ "__" in
  let n = m.Emo_ir.fname in
  if String.starts_with ~prefix n then
    String.sub n (String.length prefix) (String.length n - String.length prefix)
  else n

(* ---- Expression lowering ---- *)

(* Wrap the $vint on top of the stack back into a Byte's 0-255 range. *)
let mask_byte env =
  e env (W.Ref_cast t_vint);
  e env (W.Struct_get (t_vint, 0));
  e env (W.I64_const 255L);
  e env W.I64_and;
  e env (W.Struct_new t_vbyte)

(* A Byte operand's payload: the $vbyte field, an i64 like $vint's *)
let i64_of_byte (l : int) : W.instr list =
  [ W.Local_get l; W.Ref_cast t_vbyte; W.Struct_get (t_vbyte, 0) ]

let both_byte (a : int) (b : int) : W.instr list =
  [
    W.Local_get a;
    W.Ref_test t_vbyte;
    W.Local_get b;
    W.Ref_test t_vbyte;
    W.I32_and;
  ]

(* The Byte answer: the operation's i64 on the stack, wrapped back into
   0-255 and wearing its own kind *)
let byte_answer : W.instr list =
  [ W.I64_const 255L; W.I64_and; W.Struct_new t_vbyte ]

(* The names a pattern binds, in order — the capture walk's `bound` set
   takes them at the branch. *)
let rec pattern_bound_names (p : Emo_ast.pattern) : string list =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Wildcard | Emo_ast.Pattern_literal _ | Emo_ast.Enum_member _
  | Emo_ast.Enum_member_shorthand _ ->
      []
  | Emo_ast.Pattern_binding name -> [ name ]
  | Emo_ast.Tuple_pattern ps -> List.concat_map pattern_bound_names ps

(* ---- Captures ----

   The free names of a closure body, and the union of them over every
   closure literal in a body: the walk that decides what a closure
   carries and which `var` bindings become cells (the closure struct
   carries one captures array beside the code pointer; a `var` a
   closure reads or writes must live in a $vbox cell for the binding
   and the closure to see one value). *)

(* The free names of one closure body: everything it references but
   does not bind itself, in reference order. An assignment's target is
   a reference like a read: the closure's write lands in the defining
   scope's binding (a cell), it binds nothing. A nested closure's own
   references descend into the same walk — its parameters are its own,
   but its outer reads are this closure's captures too. *)
let rec closure_free_names (cparams : (string * Emo_check.t) list)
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
    | List_new x -> ex x
    | Builder_new | Void_value -> ()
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
    | Box_new x | Atomic_new x | Bytes_new x -> ex x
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
              (pattern_bound_names b.Emo_ir.pattern);
            List.iter st b.Emo_ir.body)
          branches
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter
              (fun n -> bound := n :: !bound)
              (pattern_bound_names b.Emo_ir.pattern);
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
  let names = ref [] in
  List.iter
    (fun n ->
      if (not (List.mem n !bound)) && not (List.mem n !names) then
        names := n :: !names)
    !referenced;
  !names

(* The names every closure literal in [body] — at any depth — takes
   free: the pre-pass that decides which `var` bindings become cells.
   A name no binding of this body owns simply never matches a binding
   site here; the deeper body's own emission runs the same pass over
   its own statements and catches its own. *)
and captured_names (body : Emo_ir.stmt list) : string list =
  let acc = ref [] in
  let add n = if not (List.mem n !acc) then acc := n :: !acc in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Closure { cparams; cbody } ->
        List.iter add (closure_free_names cparams cbody);
        List.iter st cbody
    | Check_arg { arg; _ } -> ex arg
    | Unary (_, x) -> ex x
    | List_new x -> ex x
    | Builder_new | Void_value -> ()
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
    | Box_new x | Atomic_new x | Bytes_new x -> ex x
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
  !acc

let param_bytes_lit (s : string) : W.instr list =
  (String.to_seq s
  |> Seq.map (fun c -> W.I32_const (Char.code c))
  |> List.of_seq)
  @ [ W.Array_new_fixed (t_bytes, String.length s) ]

let rt_param_check ~t_sig () : W.func_type =
  let op_lit = param_bytes_lit in
  let acc = 5 in
  let app_acc code =
    [ W.Local_get acc ] @ code
    @ [ W.Call (rt "strcat"); W.Ref_cast t_bytes; W.Local_set acc ]
  in
  let kind_ok =
    List.fold_right
      (fun i cont ->
        let name = List.nth Emo_ir.param_kind_names i in
        [
          W.If_else
            ( W.Result W.I32,
              [ W.Local_get 3; W.I32_const i; W.I32_eq ],
              (match builtin_is_type name with
              | Some tidx -> [ W.Local_get 0; W.Ref_test tidx ]
              | None -> [ W.I32_const 0 ]),
              cont );
        ])
      (List.init (List.length Emo_ir.param_kind_names) (fun i -> i))
      [ W.I32_const 0 ]
  in
  let tuple_len =
    [
      W.Local_get 0;
      W.Ref_cast t_vtuple;
      W.Struct_get (t_vtuple, 0);
      W.Array_len t_anyarray;
    ]
  in
  let fail_body =
    op_lit "argument `" @ [ W.Local_set acc ] @ app_acc [ W.Local_get 1 ]
    @ app_acc (op_lit "` expects ")
    @ app_acc [ W.Local_get 2 ]
    @ app_acc (op_lit ", got ")
    @ [
        W.Local_get 0;
        W.Ref_test t_vtuple;
        W.If
          ( W.Void,
            app_acc (op_lit "a tuple of ")
            @ app_acc
                (tuple_len
                @ [
                    W.I64_extend_i32_s;
                    W.Call (rt "int_str");
                    W.Ref_cast t_bytes;
                  ])
            @ app_acc (op_lit " elements"),
            app_acc
              [ W.Local_get 0; W.Call (rt "type_name"); W.Ref_cast t_bytes ] );
        W.Local_get acc;
        W.Struct_new t_vstring;
        W.Call (rt "throw");
        W.Unreachable;
      ]
  in
  {
    W.ftype_idx = t_sig;
    flocals = [ (1, W.RefNull t_bytes) ];
    fbody =
      [
        W.If_else
          ( W.Result W.I32,
            [ W.Local_get 4; W.I32_const (-1); W.I32_eq ],
            kind_ok,
            [
              W.If_else
                ( W.Result W.I32,
                  [ W.Local_get 0; W.Ref_test t_vtuple ],
                  tuple_len @ [ W.Local_get 4; W.I32_eq ],
                  [ W.I32_const 0 ] );
            ] );
        W.I32_eqz;
        W.If (W.Void, fail_body, []);
        W.Local_get 0;
      ];
  }

let param_check_args (s : Emo_ir.param_check) : W.instr list =
  param_bytes_lit s.pc_name
  @ param_bytes_lit s.pc_expected
  @ [ W.I32_const (Emo_ir.param_kind_code s.pc_kind); W.I32_const s.pc_arity ]

let rec expr env (x : Emo_ir.expr) : unit =
  match x.Emo_ir.desc with
  | Emo_ir.Check_arg { arg; spec } ->
      expr env arg;
      es env (param_check_args spec @ [ W.Call (rt "param_check") ])
  | Const (L_int n) ->
      e env (W.I64_const n);
      e env (W.Struct_new t_vint)
  | Const (L_byte n) ->
      e env (W.I64_const (Int64.of_int n));
      e env (W.Struct_new t_vbyte)
  | Const (L_float f) ->
      e env (W.F64_const f);
      e env (W.Struct_new t_vfloat)
  | Const (L_bool b) ->
      e env (W.I32_const (if b then 1 else 0));
      e env (W.Struct_new t_vbool)
  | Const (L_char c) ->
      e env (W.I32_const c);
      e env (W.Struct_new t_vchar)
  | Const (L_string s) -> string_const env s
  | Type_ref name -> string_const env name
  | Emo_ir.Global_var g -> e env (W.Global_get (global_var_cell env g))
  | Var name -> (
      match List.assoc_opt name env.binders with
      | Some instrs -> es env instrs
      | None -> (
          match List.assoc_opt name env.local_map with
          | Some i when List.mem i env.cells ->
              (* a captured var reads through its cell: the slot holds
                 the $vbox, the field holds the current value *)
              e env (W.Local_get i);
              e env (W.Ref_cast t_vbox);
              e env (W.Struct_get (t_vbox, 0))
          | Some i -> e env (W.Local_get i)
          | None -> (
              (* A receive handler is a hidden function with a fresh local
                 map: the branch's reads of the entry's module-level consts
                 have no local here. The const's memoized thunk is the same
                 value the binding read — call it. *)
              match
                List.find_opt
                  (fun c -> String.ends_with ~suffix:("__" ^ name) c)
                  env.consts
              with
              | Some thunk -> (
                  match List.assoc_opt thunk env.funcs with
                  | Some fidx -> e env (W.Call fidx)
                  | None ->
                      failwith ("wasm: const thunk " ^ thunk ^ " is not lowered")
                  )
              | None ->
                  failwith
                    ("wasm: unbound local " ^ name ^ " in " ^ env.fname
                   ^ " map="
                    ^ String.concat "," (List.map fst env.local_map)))))
  | Global name -> (
      if List.mem name env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the wasm target does not support taking the value of the \
                 foreign definition `%s`"
                name));
      match List.assoc_opt name env.funcs with
      | Some fidx ->
          let arity =
            match List.assoc_opt name env.func_arity with
            | Some n -> n
            | None -> 1
          in
          let struct_t, sig_t = closure_type env arity in
          (* the def crossed as a value takes the closure calling
             convention: a hidden wrapper eats the trailing captures
             array a `call_ref` hands every closure and tail-calls the
             def, whose own signature never grew *)
          let wrapper =
            match List.assoc_opt fidx env.def_closures with
            | Some w -> w
            | None ->
                let w = emit_def_closure env arity sig_t fidx in
                env.def_closures <- (fidx, w) :: env.def_closures;
                w
          in
          e env (W.Ref_func wrapper);
          (* a def closes over nothing: its reads resolve at its own
             body's emission *)
          e env (W.Array_new_fixed (t_anyarray, 0));
          e env (W.Struct_new struct_t)
      | None -> failwith ("wasm: unbound global " ^ name))
  | Tuple es ->
      List.iter (expr env) es;
      e env (W.Array_new_fixed (t_anyarray, List.length es));
      e env (W.Struct_new t_vtuple)
  | Array_lit es ->
      List.iter (expr env) es;
      e env (W.Array_new_fixed (t_anyarray, List.length es))
  | Map_lit pairs ->
      (* the emitter packs the pairs: map_new, then a set per pair —
         each pair's key evaluates before its value, and the literal's
         order is the insertion order *)
      e env (W.Call (rt "map_new"));
      let m = fresh_local env "__map_lit" W.Anyref in
      e env (W.Local_set m);
      List.iter
        (fun pair ->
          match pair.Emo_ir.desc with
          | Emo_ir.Tuple [ k; v ] ->
              e env (W.Local_get m);
              expr env k;
              expr env v;
              e env (W.Call (rt "map_set"));
              e env (W.Local_set m)
          | _ -> failwith "wasm: a map literal pair is not a (key, value) tuple")
        pairs;
      e env (W.Local_get m)
  | Make_enum { enum_name; member } ->
      string_const env enum_name;
      string_const env member;
      e env (W.Struct_new t_venum)
  | Interpolate items -> (
      (* each item renders to a bytes ref (its own instr group); the
         groups are then joined with strcat *)
      let groups =
        List.map
          (fun item ->
            expr_block env item
            @ [
                W.Call (rt "to_str");
                W.Ref_cast t_vstring;
                W.Struct_get (t_vstring, 0);
              ])
          items
      in
      (* stack order: push every group's bytes, strcat after each pair *)
      let rec chain acc = function
        | [] -> acc
        | g :: rest -> chain (acc @ g @ [ W.Call (rt "strcat") ]) rest
      in
      match groups with
      | [] -> string_const env ""
      | g0 :: rest -> es env (chain g0 rest @ [ W.Struct_new t_vstring ]))
  | Unary (Ast.Neg, operand) ->
      expr env operand;
      e env (W.Call (rt "neg"))
  | Unary (Ast.Not, operand) ->
      (* The operand is checked, not cast: a value that is not a Bool
         meets the interpreter's own sentence where the bare cast
         answered `illegal cast`. *)
      expr env operand;
      e env (W.Call (rt "not_checked"));
      e env W.I32_eqz;
      e env (W.Struct_new t_vbool)
  | Unary (Ast.Bit_not, operand) ->
      expr env operand;
      e env (W.Call (rt "bnot"))
  | Cond { c; t; e = else_ } ->
      es env
        (truthy (expr_block env c)
        @ [ W.If (W.Result W.Anyref, expr_block env t, expr_block env else_) ])
  | Binary (((Ast.And | Ast.Or) as lop), l, r) ->
      (* The left side is checked first; the right side evaluates only
         when the left does not decide, and is checked the same way.
         `&&`: a false left answers false without the right; `||` a
         true left answers true. *)
      let name = if lop = Ast.And then "and_checked" else "or_checked" in
      expr env l;
      e env (W.Call (rt name));
      let rcode = expr_block env r @ [ W.Call (rt name) ] in
      if lop = Ast.And then
        e env (W.If (W.Result W.I32, rcode, [ W.I32_const 0 ]))
      else e env (W.If (W.Result W.I32, [ W.I32_const 1 ], rcode));
      e env (W.Struct_new t_vbool)
  | Binary (op, l, r) ->
      expr env l;
      expr env r;
      let fn =
        match op with
        | Ast.Add -> "add"
        | Ast.Sub -> "sub"
        | Ast.Mul -> "mul"
        | Ast.Div -> "div"
        | Ast.Mod -> "mod"
        | Ast.Lt -> "lt"
        | Ast.Le -> "le"
        | Ast.Gt -> "gt"
        | Ast.Ge -> "ge"
        | Ast.Eq -> "eq"
        | Ast.Ne -> "ne"
        | Ast.Bit_and -> "bit_and"
        | Ast.Bit_or -> "bit_or"
        | Ast.Bit_xor -> "bit_xor"
        | Ast.Shl -> "shl"
        | Ast.Shr -> "shr"
        | Ast.And | Ast.Or -> "add"
      in
      e env (W.Call (rt fn))
  | Index (b, i) ->
      (* a tuple wraps its element array; an array is bare. Both the
         collection and the index go through locals: the arms of the
         shape chain cannot read the caller's stack. *)
      let recv = fresh_local env "__idx_recv" W.Anyref in
      let idx = fresh_local env "__idx_i" W.I32 in
      expr env b;
      e env (W.Local_set recv);
      expr env i;
      e env (W.Ref_cast t_vint);
      e env (W.Struct_get (t_vint, 0));
      e env W.I32_wrap_i64;
      e env (W.Local_set idx);
      let rec chain = function
        | [] -> [ W.Unreachable ]
        | (t, unwrap) :: rest ->
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get recv; W.Ref_test t ],
                  unwrap recv @ [ W.Local_get idx; W.Array_get t_anyarray ],
                  chain rest );
            ]
      in
      es env
        (chain
           [
             ( t_vtuple,
               fun l ->
                 [
                   W.Local_get l; W.Ref_cast t_vtuple; W.Struct_get (t_vtuple, 0);
                 ] );
             (t_anyarray, fun l -> [ W.Local_get l; W.Ref_cast t_anyarray ]);
           ])
  | Field_read { obj; name } -> (
      (* a module reference: the alias's runtime value is never used —
         qualified calls resolve statically — so the qualified path as
         a string stands in, matching the other targets' inert module
         value *)
      match obj.Emo_ir.desc with
      | Emo_ir.Type_ref m -> string_const env (m ^ "__" ^ name)
      | _ -> (
          let known_struct =
            match obj.Emo_ir.ety with
            | Emo_check.StructType (c, _) | Emo_check.ClassType (c, _) ->
                (* The checker's StructType carries the display name; the
                   field tables key on the mangled cname. *)
                Some
                  (match
                     List.find_opt
                       (fun (cl : Emo_ir.struct_) ->
                         String.equal cl.Emo_ir.cdisplay c)
                       env.structs
                   with
                  | Some cl -> cl.Emo_ir.cname
                  | None -> c)
            | _ -> (
                (* The span type table keys on span start, so `self.x`
                   and the chain it opens share a start and the
                   receiver's type is lost; inside a struct member, self
                   is the struct. Any other open receiver takes the
                   runtime field walk — it was read as self's struct here
                   whatever it was, a wrong field on a wrong struct *)
                match (env.current_struct, obj.Emo_ir.desc) with
                | Some c, Emo_ir.Var "self" -> Some c
                | _ -> None)
          in
          match known_struct with
          | Some struct_name -> (
              match
                ( List.assoc_opt struct_name env.struct_field,
                  List.assoc_opt struct_name env.struct_type )
              with
              | Some fields, Some tidx -> (
                  match List.assoc_opt name fields with
                  | Some fidx ->
                      expr env obj;
                      e env (W.Ref_cast tidx);
                      e env (W.Struct_get (tidx, fidx))
                  | None ->
                      failwith
                        ("wasm: unknown field " ^ struct_name ^ "." ^ name))
              | _ -> failwith ("wasm: unknown struct " ^ struct_name))
          | None -> gradual_field_read env obj name))
  | Call { func; args } -> (
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the wasm target does not support a call to the foreign \
                 definition `%s`"
                func));
      List.iter (expr env) args;
      match List.assoc_opt func env.funcs with
      | Some fidx -> e env (W.Call fidx)
      | None -> failwith ("wasm: unbound call " ^ func))
  | Call_value { f; args } ->
      let struct_t, sig_t = closure_type env (List.length args) in
      List.iter (expr env) args;
      expr env f;
      e env (W.Ref_cast struct_t);
      (* the captures array rides the call like an extra trailing
         argument: field 1 first (below the code pointer), then field 0
         — call_ref takes the funcref on top *)
      let cl = fresh_local env "__cl" (W.RefNull struct_t) in
      e env (W.Local_tee cl);
      e env (W.Struct_get (struct_t, 1));
      e env (W.Local_get cl);
      e env (W.Struct_get (struct_t, 0));
      e env (W.Ref_cast sig_t);
      e env (W.Call_ref sig_t)
  | Method { self_; name; args } -> method_call env self_ name args
  | Builtin { name; args } -> (
      match (name, args) with
      | "println", [ v ] ->
          expr env v;
          e env (W.Call (rt "println"))
      | "self_pid", [] -> e env (W.Call (rt "self_pid"))
      | "halt", [] -> e env (W.Call (rt "halt"))
      | "fence", [] -> ()
      | _ ->
          raise
            (Emo_ir.Lower_error
               ("builtin `" ^ name ^ "` is not available on the wasm target")))
  | Runtime_impl { name; args } -> (
      match (name, args) with
      | _ when !wasi_mode -> (
          (* the wasi mode: every door lowers onto its wasi import —
             the filesystem half through the preopen resolution and the
             fd table, the environment through the read-only lists, the
             entropy through the short-return loop. The cwd doors
             refuse by name (0.3 has no cwd concept), the environment
             writes refuse (the guest's environment is read-only), and
             fd 0 refuses (stdin's sync door is the gated builtins'
             territory). *)
          let wasi_refuse (why : string) =
            string_const env why;
            e env (W.Call (rt "throw"));
            e env W.Unreachable
          in
          let path_prologue (path : Emo_ir.expr) =
            let b = fresh_local env "__path_b" (W.RefNull t_bytes) in
            let ptr = fresh_local env "__path_p" W.I32 in
            let len = fresh_local env "__path_l" W.I32 in
            ( b,
              ptr,
              len,
              expr_block env path
              @ [
                  W.Ref_cast t_vstring;
                  W.Struct_get (t_vstring, 0);
                  W.Local_set b;
                  W.Local_get b;
                  W.Call (rt "write_bytes");
                  W.Local_get b;
                  W.Array_len t_bytes;
                  W.Local_set len;
                  W.Local_set ptr;
                ] )
          in
          let resolve_into (ptr : int) (len : int) =
            let desc = fresh_local env "__rs_desc" W.I32 in
            let relp = fresh_local env "__rs_relp" W.I32 in
            let rell = fresh_local env "__rs_rell" W.I32 in
            (desc, relp, rell, wasi_resolve env ~ptr ~len ~desc ~relp ~rell)
          in
          match (name, args) with
          | ("os_getcwd" | "os_chdir"), _ ->
              wasi_refuse
                ("the runtime implementation `" ^ name
               ^ "` is not available on the wasi component (WASI 0.3 has no \
                  cwd concept)")
          | ("os_setenv" | "os_unsetenv"), _ ->
              wasi_refuse
                ("the runtime implementation `" ^ name
               ^ "` is not available on the wasi component (the WASI \
                  environment is read-only)")
          | "rand_bytes", [ n ] ->
              (* the entropy fill: get-random-bytes cannot fail, so the
                 answer is always R.ok — the loop accumulates the short
                 returns *)
              let n32 = fresh_local env "__rand_n" W.I32 in
              let buf = fresh_local env "__rand_buf" W.I32 in
              es env
                (int64_of (expr_block env n)
                @ [
                    W.I32_wrap_i64;
                    W.Local_set n32;
                    W.Local_get n32;
                    W.Call (rt "alloc");
                    W.Local_set buf;
                    W.Local_get buf;
                    W.Local_get n32;
                    W.Call (rt "wasi_rand_fill");
                  ]
                @ string_const_code env "R" @ string_const_code env "ok"
                @ [ W.Struct_new t_venum ]
                @ [
                    W.Local_get buf;
                    W.Local_get n32;
                    W.Call (rt "bytes_from_mem");
                  ]
                @ [ W.Struct_new t_vbytes ]
                @ [ W.Array_new_fixed (t_anyarray, 2); W.Struct_new t_vtuple ])
          | "os_argv", [] -> es env [ W.Call (rt "wasi_argv_array") ]
          | "os_getenv", [ name_ ] ->
              let b = fresh_local env "__env_b" (W.RefNull t_bytes) in
              let found = fresh_local env "__env_f" W.I32 in
              let vp = fresh_local env "__env_vp" W.I32 in
              let vl = fresh_local env "__env_vl" W.I32 in
              let okv = fresh_local env "__env_okv" W.Anyref in
              es env
                (expr_block env name_
                @ [
                    W.Ref_cast t_vstring;
                    W.Struct_get (t_vstring, 0);
                    W.Local_set b;
                    W.Local_get b;
                    W.Call (rt "wasi_env_scan");
                    W.Local_set vl;
                    W.Local_set vp;
                    W.Local_set found;
                    W.Local_get found;
                    W.If
                      ( W.Void,
                        [
                          W.Local_get vp;
                          W.Local_get vl;
                          W.Call (rt "bytes_from_mem");
                          W.Struct_new t_vstring;
                          W.Local_set okv;
                        ],
                        [] );
                    W.Local_get found;
                    W.I32_eqz;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (string_const_code env "os: getenv "
                      @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
                      @ [ W.Local_get b ]
                      @ [ W.Call (rt "strcat") ]
                      @ string_const_code env ": "
                      @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
                      @ [ W.Call (rt "strcat") ]
                      @ string_const_code env "is not set"
                      @ [
                          W.Ref_cast t_vstring;
                          W.Struct_get (t_vstring, 0);
                          W.Call (rt "strcat");
                          W.Struct_new t_vstring;
                        ]))
          | "file_read", [ path ] ->
              let b, ptr, len, pro = path_prologue path in
              let desc, relp, rell, rs = resolve_into ptr len in
              let err = fresh_local env "__fs_err" W.I32 in
              let tag = fresh_local env "__fs_tag" W.I32 in
              let h = fresh_local env "__fs_h" W.I32 in
              let s = fresh_local env "__fs_s" W.I32 in
              let fut = fresh_local env "__fs_f" W.I32 in
              let buf = fresh_local env "__fs_buf" W.I32 in
              let total = fresh_local env "__fs_total" W.I32 in
              let okv = fresh_local env "__fs_ok" W.Anyref in
              es env
                (pro @ rs
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get desc;
                          W.Local_get relp;
                          W.Local_get rell;
                          W.I32_const 0;
                          W.I32_const 1;
                          W.Call (rt "wasi_open_at");
                          W.Local_set h;
                          W.Local_set tag;
                          W.Local_get tag;
                          W.If
                            ( W.Void,
                              [ W.Local_get h; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get h;
                          W.I64_const 0L;
                          W.I32_const wasi_retp_b;
                          W.Call i_rvs;
                          W.I32_const wasi_retp_b;
                          W.I32_load;
                          W.Local_set s;
                          W.I32_const wasi_retp_b;
                          W.I32_const 4;
                          W.I32_add;
                          W.I32_load;
                          W.Local_set fut;
                          W.Local_get s;
                          W.I32_const 0x7fffffff;
                          W.Call (rt "wasi_read_upto");
                          W.Local_set total;
                          W.Local_set buf;
                          W.Local_get s;
                          W.Call i_s_dr;
                          W.Local_get fut;
                          W.I32_const wasi_retp_c;
                          W.Call i_f_read;
                          W.Drop;
                          W.Local_get fut;
                          W.Call i_fdr_fs;
                          W.Local_get h;
                          W.Call i_rdrop;
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.Local_get buf;
                          W.Local_get total;
                          W.Call (rt "bytes_from_mem");
                          W.Struct_new t_vstring;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"file: cannot read "
                         ~path:[ W.Local_get b ] ~code:[ W.Local_get err ]))
          | "file_write", [ path; contents ] ->
              let b, ptr, len, pro = path_prologue path in
              let db = fresh_local env "__fw_db" (W.RefNull t_bytes) in
              let dptr = fresh_local env "__fw_dp" W.I32 in
              let dlen = fresh_local env "__fw_dl" W.I32 in
              let desc, relp, rell, rs = resolve_into ptr len in
              let err = fresh_local env "__fw_err" W.I32 in
              let tag = fresh_local env "__fw_tag" W.I32 in
              let h = fresh_local env "__fw_h" W.I32 in
              let okv = fresh_local env "__fw_ok" W.Anyref in
              es env
                (expr_block env contents
                @ [
                    W.Ref_cast t_vstring;
                    W.Struct_get (t_vstring, 0);
                    W.Local_set db;
                    W.Local_get db;
                    W.Call (rt "write_bytes");
                    W.Local_get db;
                    W.Array_len t_bytes;
                    W.Local_set dlen;
                    W.Local_set dptr;
                  ]
                @ pro @ rs
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get desc;
                          W.Local_get relp;
                          W.Local_get rell;
                          W.I32_const 9;
                          (* create | truncate *)
                          W.I32_const 2;
                          (* write *)
                          W.Call (rt "wasi_open_at");
                          W.Local_set h;
                          W.Local_set tag;
                          W.Local_get tag;
                          W.If
                            ( W.Void,
                              [ W.Local_get h; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get h;
                          W.Local_get dptr;
                          W.Local_get dlen;
                          W.I64_const 0L;
                          W.I32_const 0;
                          W.Call (rt "wasi_write_cycle");
                          W.Local_set err;
                          W.Local_get h;
                          W.Call i_rdrop;
                          W.Local_get err;
                          W.If (W.Void, [ W.Br 1 ], []);
                          W.Local_get dlen;
                          W.I64_extend_i32_u;
                          W.Struct_new t_vint;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"file: cannot write "
                         ~path:[ W.Local_get b ] ~code:[ W.Local_get err ]))
          | ( (("os_open_read" | "os_open_write" | "os_open_append") as open_name),
              [ path ] ) ->
              let openflags =
                if open_name = "os_open_read" then 0
                else if open_name = "os_open_write" then 9
                else 1
                (* create | truncate for write, create for append *)
              in
              let flags = if open_name = "os_open_read" then 1 else 2 in
              let b, ptr, len, pro = path_prologue path in
              let desc, relp, rell, rs = resolve_into ptr len in
              let err = fresh_local env "__op_err" W.I32 in
              let tag = fresh_local env "__op_tag" W.I32 in
              let h = fresh_local env "__op_h" W.I32 in
              let fd = fresh_local env "__op_fd" W.I32 in
              let okv = fresh_local env "__op_ok" W.Anyref in
              es env
                (pro @ rs
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 99; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get desc;
                          W.Local_get relp;
                          W.Local_get rell;
                          W.I32_const openflags;
                          W.I32_const flags;
                          W.Call (rt "wasi_open_at");
                          W.Local_set h;
                          W.Local_set tag;
                          W.Local_get tag;
                          W.If
                            ( W.Void,
                              [ W.Local_get h; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get h;
                          W.Call (rt "wasi_fd_alloc");
                          W.Local_set fd;
                          W.Local_get fd;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [
                                W.Local_get h;
                                W.Call i_rdrop;
                                W.I32_const 0;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.Local_get fd;
                          W.I64_extend_i32_u;
                          W.Struct_new t_vint;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: open " ~path:[ W.Local_get b ]
                         ~code:[ W.Local_get err ]))
          | "os_read", [ fd; n ] ->
              let f64 = fresh_local env "__rd_f64" W.I64 in
              let n64 = fresh_local env "__rd_n64" W.I64 in
              let f = fresh_local env "__rd_f" W.I32 in
              let desc = fresh_local env "__rd_desc" W.I32 in
              let slot = fresh_local env "__rd_slot" W.I32 in
              let cursor = fresh_local env "__rd_cur" W.I32 in
              let s = fresh_local env "__rd_s" W.I32 in
              let fut = fresh_local env "__rd_fut" W.I32 in
              let buf = fresh_local env "__rd_buf" W.I32 in
              let total = fresh_local env "__rd_total" W.I32 in
              let err = fresh_local env "__rd_err" W.I32 in
              let okv = fresh_local env "__rd_ok" W.Anyref in
              es env
                (int64_of (expr_block env fd)
                @ [ W.Local_set f64 ]
                @ int64_of (expr_block env n)
                @ [ W.Local_set n64 ]
                @ [
                    W.Local_get f64;
                    W.I64_eqz;
                    W.If
                      ( W.Void,
                        string_const_code env
                          "os: read: reading fd 0 (stdin) is not available on \
                           the wasi component yet"
                        @ [ W.Call (rt "throw"); W.Unreachable ],
                        [] );
                    W.Local_get f64;
                    W.I32_wrap_i64;
                    W.Local_set f;
                    W.Local_get f64;
                    W.Call (rt "wasi_fd_lookup");
                    W.Local_set desc;
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 2; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get n64;
                          W.I64_const 0L;
                          W.I64_le_s;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const 0;
                                W.Call (rt "alloc");
                                W.Local_set buf;
                                W.I32_const 0;
                                W.Local_set total;
                                W.Br 1;
                              ],
                              [] );
                          W.Local_get f;
                          W.I32_const 3;
                          W.I32_sub;
                          W.I32_const 8;
                          W.I32_mul;
                          W.I32_const wasi_fd_base;
                          W.I32_add;
                          W.Local_set slot;
                          W.Local_get slot;
                          W.I32_const 4;
                          W.I32_add;
                          W.I32_load;
                          W.Local_set cursor;
                          W.Local_get desc;
                          W.Local_get cursor;
                          W.I64_extend_i32_u;
                          W.I32_const wasi_retp_b;
                          W.Call i_rvs;
                          W.I32_const wasi_retp_b;
                          W.I32_load;
                          W.Local_set s;
                          W.I32_const wasi_retp_b;
                          W.I32_const 4;
                          W.I32_add;
                          W.I32_load;
                          W.Local_set fut;
                          W.Local_get s;
                          W.Local_get n64;
                          W.I32_wrap_i64;
                          W.Call (rt "wasi_read_upto");
                          W.Local_set total;
                          W.Local_set buf;
                          W.Local_get slot;
                          W.I32_const 4;
                          W.I32_add;
                          W.Local_get cursor;
                          W.Local_get total;
                          W.I32_add;
                          W.I32_store;
                          W.Local_get s;
                          W.Call i_s_dr;
                          W.Local_get fut;
                          W.I32_const wasi_retp_c;
                          W.Call i_f_read;
                          W.Drop;
                          W.Local_get fut;
                          W.Call i_fdr_fs;
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.Local_get buf;
                          W.Local_get total;
                          W.Call (rt "bytes_from_mem");
                          W.Struct_new t_vstring;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: read" ~path:[]
                         ~code:[ W.Local_get err ]))
          | "os_write", [ fd; data ] ->
              let f64 = fresh_local env "__wr_f64" W.I64 in
              let f = fresh_local env "__wr_f" W.I32 in
              let desc = fresh_local env "__wr_desc" W.I32 in
              let db = fresh_local env "__wr_db" (W.RefNull t_bytes) in
              let dptr = fresh_local env "__wr_dp" W.I32 in
              let dlen = fresh_local env "__wr_dl" W.I32 in
              let err = fresh_local env "__wr_err" W.I32 in
              let okv = fresh_local env "__wr_ok" W.Anyref in
              (* the stdio cycle's locals ride packed..packed+3 —
                 declared here so the indices exist (found 2026-11-14:
                 wasi_cycle_instrs reads base+1..3 and the three slots
                 were never declared) *)
              let packed = fresh_local env "__wr_packed" W.I64 in
              let _r = fresh_local env "__wr_r" W.I32 in
              let _w = fresh_local env "__wr_w" W.I32 in
              let _fu = fresh_local env "__wr_fu" W.I32 in
              es env
                (int64_of (expr_block env fd)
                @ [ W.Local_set f64 ] @ expr_block env data
                @ [
                    W.Ref_cast t_vstring;
                    W.Struct_get (t_vstring, 0);
                    W.Local_set db;
                    W.Local_get db;
                    W.Call (rt "write_bytes");
                    W.Local_get db;
                    W.Array_len t_bytes;
                    W.Local_set dlen;
                    W.Local_set dptr;
                  ]
                @ [
                    W.Local_get f64;
                    W.I64_const 1L;
                    W.I64_eq;
                    W.If
                      ( W.Void,
                        wasi_cycle_instrs ~base:packed ~wvs:i_wvs_out
                          ~ptr:[ W.Local_get dptr ] ~len:[ W.Local_get dlen ]
                          ~exit_after:false,
                        [
                          W.Local_get f64;
                          W.I64_const 2L;
                          W.I64_eq;
                          W.If
                            ( W.Void,
                              wasi_cycle_instrs ~base:packed ~wvs:i_wvs_err
                                ~ptr:[ W.Local_get dptr ]
                                ~len:[ W.Local_get dlen ] ~exit_after:false,
                              [] );
                        ] );
                  ]
                @ [
                    W.Local_get f64;
                    W.I64_const 0L;
                    W.I64_le_s;
                    W.Local_get f64;
                    W.I64_const 2L;
                    W.I64_gt_s;
                    W.I32_or;
                    W.If
                      ( W.Void,
                        [
                          W.Local_get f64;
                          W.I32_wrap_i64;
                          W.Local_set f;
                          W.Local_get f64;
                          W.Call (rt "wasi_fd_lookup");
                          W.Local_set desc;
                          W.Block
                            ( W.Void,
                              [
                                W.Local_get desc;
                                W.I32_eqz;
                                W.If
                                  ( W.Void,
                                    [ W.I32_const 2; W.Local_set err; W.Br 1 ],
                                    [] );
                                W.Local_get desc;
                                W.Local_get dptr;
                                W.Local_get dlen;
                                W.Local_get f;
                                W.I32_const 3;
                                W.I32_sub;
                                W.I32_const 8;
                                W.I32_mul;
                                W.I32_const wasi_fd_base;
                                W.I32_add;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load;
                                W.I64_extend_i32_u;
                                W.I32_const 0;
                                W.Call (rt "wasi_write_cycle");
                                W.Local_set err;
                                W.Local_get err;
                                W.If (W.Void, [ W.Br 1 ], []);
                                W.Local_get f;
                                W.I32_const 3;
                                W.I32_sub;
                                W.I32_const 8;
                                W.I32_mul;
                                W.I32_const wasi_fd_base;
                                W.I32_add;
                                W.I32_const 4;
                                W.I32_add;
                                W.Local_get f;
                                W.I32_const 3;
                                W.I32_sub;
                                W.I32_const 8;
                                W.I32_mul;
                                W.I32_const wasi_fd_base;
                                W.I32_add;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load;
                                W.Local_get dlen;
                                W.I32_add;
                                W.I32_store;
                              ] );
                        ],
                        [] );
                    W.Local_get dlen;
                    W.I64_extend_i32_u;
                    W.Struct_new t_vint;
                    W.Local_set okv;
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: write" ~path:[]
                         ~code:[ W.Local_get err ]))
          | "os_close", [ fd ] ->
              let f64 = fresh_local env "__cl_f64" W.I64 in
              let f = fresh_local env "__cl_f" W.I32 in
              let desc = fresh_local env "__cl_desc" W.I32 in
              let err = fresh_local env "__cl_err" W.I32 in
              let okv = fresh_local env "__cl_ok" W.Anyref in
              es env
                (int64_of (expr_block env fd)
                @ [ W.Local_set f64 ]
                @ [
                    (* wasi_fd_close takes the Emo fd, not the descriptor:
                       the fd crosses into the i32 local it reads. *)
                    W.Local_get f64;
                    W.I32_wrap_i64;
                    W.Local_set f;
                    W.Local_get f;
                    W.Call (rt "wasi_fd_close");
                    W.Local_set desc;
                    W.Local_get desc;
                    W.I32_eqz;
                    W.If
                      ( W.Void,
                        [ W.I32_const 2; W.Local_set err ],
                        [
                          W.Local_get desc;
                          W.Call i_rdrop;
                          W.I32_const 0;
                          W.Local_set err;
                        ] );
                    W.I32_const 0;
                    W.I64_extend_i32_u;
                    W.Struct_new t_vint;
                    W.Local_set okv;
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: close" ~path:[]
                         ~code:[ W.Local_get err ]))
          | "os_list_dir", [ path ] ->
              let b, ptr, len, pro = path_prologue path in
              let desc, relp, rell, rs = resolve_into ptr len in
              let err = fresh_local env "__ls_err" W.I32 in
              let tag = fresh_local env "__ls_tag" W.I32 in
              let h = fresh_local env "__ls_h" W.I32 in
              let s = fresh_local env "__ls_s" W.I32 in
              let fut = fresh_local env "__ls_f" W.I32 in
              let okv = fresh_local env "__ls_ok" W.Anyref in
              es env
                (pro @ rs
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get desc;
                          W.Local_get relp;
                          W.Local_get rell;
                          W.I32_const 2;
                          (* open-flags: directory *)
                          W.I32_const 1;
                          (* descriptor-flags: read *)
                          W.Call (rt "wasi_open_at");
                          W.Local_set h;
                          W.Local_set tag;
                          W.Local_get tag;
                          W.If
                            ( W.Void,
                              [ W.Local_get h; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get h;
                          W.I32_const wasi_retp_b;
                          W.Call i_rdir;
                          W.I32_const wasi_retp_b;
                          W.I32_load;
                          W.Local_set s;
                          W.I32_const wasi_retp_b;
                          W.I32_const 4;
                          W.I32_add;
                          W.I32_load;
                          W.Local_set fut;
                          W.Local_get s;
                          W.Call (rt "wasi_listdir_scan");
                          W.Local_set okv;
                          W.Local_get s;
                          W.Call i_s_dr_dir;
                          W.Local_get fut;
                          W.I32_const wasi_retp_c;
                          W.Call i_f_read;
                          W.Drop;
                          W.Local_get fut;
                          W.Call i_fdr_fs;
                          W.Local_get h;
                          W.Call i_rdrop;
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: opendir "
                         ~path:[ W.Local_get b ] ~code:[ W.Local_get err ]))
          | (("os_mkdir" | "os_rmdir" | "os_unlink") as op_name), [ path ] ->
              let door =
                if op_name = "os_mkdir" then i_mkdir
                else if op_name = "os_rmdir" then i_rmdir
                else i_unlink
              in
              let b, ptr, len, pro = path_prologue path in
              let desc, relp, rell, rs = resolve_into ptr len in
              let err = fresh_local env "__mk_err" W.I32 in
              let okv = fresh_local env "__mk_ok" W.Anyref in
              es env
                (pro @ rs
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get desc;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get desc;
                          W.Local_get relp;
                          W.Local_get rell;
                          W.I32_const wasi_retp_c;
                          W.Call door;
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 1;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.I32_const 0;
                          W.I64_extend_i32_u;
                          W.Struct_new t_vint;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env
                         ~prefix:("os: " ^ op_name ^ " ")
                         ~path:[ W.Local_get b ] ~code:[ W.Local_get err ]))
          | "os_rename", [ old_path; new_path ] ->
              (* the resolve_into locals ride fresh slots per call —
                 the bytes locals of the two paths must not collide
                 with them (found 2026-11-14: the rename arm reused
                 slots 2/5 for both the $bytes refs and the resolve
                 rels, and the validator read a $bytes where an i32
                 belonged) *)
              let bo, po, lo, pro1 = path_prologue old_path in
              let bn, pn, ln, pro2 = path_prologue new_path in
              let d1, r1p, r1l, rs1 = resolve_into po lo in
              let d2, r2p, r2l, rs2 = resolve_into pn ln in
              let err = fresh_local env "__rn_err" W.I32 in
              let okv = fresh_local env "__rn_ok" W.Anyref in
              es env
                (pro1 @ pro2 @ rs1 @ rs2
                @ [
                    W.Block
                      ( W.Void,
                        [
                          W.Local_get d1;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get d2;
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [ W.I32_const 19; W.Local_set err; W.Br 1 ],
                              [] );
                          W.Local_get d1;
                          W.Local_get r1p;
                          W.Local_get r1l;
                          W.Local_get d2;
                          W.Local_get r2p;
                          W.Local_get r2l;
                          W.I32_const wasi_retp_c;
                          W.Call i_rename;
                          W.I32_const wasi_retp_c;
                          W.I32_load8_u;
                          W.If
                            ( W.Void,
                              [
                                W.I32_const wasi_retp_c;
                                W.I32_const 4;
                                W.I32_add;
                                W.I32_load8_u;
                                W.Local_set err;
                                W.Br 1;
                              ],
                              [] );
                          W.I32_const 0;
                          W.I64_extend_i32_u;
                          W.Struct_new t_vint;
                          W.Local_set okv;
                        ] );
                    W.Local_get err;
                  ]
                @ r_pair env ~ok:[ W.Local_get okv ]
                    ~err:
                      (wasi_fail env ~prefix:"os: rename "
                         ~path:[ W.Local_get bo ] ~code:[ W.Local_get err ]))
          | "time_now_ms", [] ->
              (* the wall clock, UTC epoch milliseconds: the
                 system-clock's now answers the instant record — s64
                 seconds at the retptr's +0, u32 nanoseconds at +8 —
                 and the guest composes the ms, the sub-millisecond
                 tail truncated away *)
              let sp = fresh_local env "__clock_s" W.I64 in
              let np = fresh_local env "__clock_ns" W.I32 in
              es env
                [
                  W.I32_const wasi_clock_cell;
                  W.Call i_wall;
                  W.I32_const wasi_clock_cell;
                  W.I64_load;
                  W.Local_set sp;
                  W.I32_const (wasi_clock_cell + 8);
                  W.I32_load;
                  W.Local_set np;
                  W.Local_get sp;
                  W.I64_const 1000L;
                  W.I64_mul;
                  W.Local_get np;
                  W.I64_extend_i32_u;
                  W.I64_const 1000000L;
                  W.I64_div_u;
                  W.I64_add;
                  W.Struct_new t_vint;
                ]
          | "time_mono_ns", [] ->
              (* the monotonic clock, nanoseconds: the mark is one flat
                 i64, the same one-line answer the node host gives *)
              es env [ W.Call i_mono; W.Struct_new t_vint ]
          | _ ->
              (* the process half: a WasmGC module has no process to
                 fork, so these raise when called — the package ships
                 (its fd and directory half is real), the capability
                 names itself at the call *)
              wasi_refuse
                ("the runtime implementation `" ^ name
               ^ "` is not available on the wasm target"))
      | "file_read", [ path ] ->
          let code, size =
            sys_size env i_file_read (string_args env (expr_block env path))
          in
          es env
            (code
            @ r_pair env
                ~ok:(fetch_string env ~size:[ W.Local_get size ])
                ~err:(fetch_string env ~size:[ W.Local_get size ]))
      | "file_write", [ path; contents ] ->
          let code, v =
            sys_count env i_file_write
              (string_args env (expr_block env path)
              @ string_args env (expr_block env contents))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.Local_get v; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | ( (("os_open_read" | "os_open_write" | "os_open_append") as open_name),
          [ path ] ) ->
          let mode =
            if open_name = "os_open_read" then 0
            else if open_name = "os_open_write" then 1
            else 2
          in
          let code, v =
            sys_count env i_os_open
              (string_args env (expr_block env path) @ [ W.I32_const mode ])
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.Local_get v; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "os_read", [ fd; n ] ->
          let code, size =
            sys_size env i_os_read
              (int64_of (expr_block env fd) @ int64_of (expr_block env n))
          in
          es env
            (code
            @ r_pair env
                ~ok:(fetch_string env ~size:[ W.Local_get size ])
                ~err:(fetch_string env ~size:[ W.Local_get size ]))
      | "os_write", [ fd; data ] ->
          let code, v =
            sys_count env i_os_write
              (int64_of (expr_block env fd)
              @ string_args env (expr_block env data))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.Local_get v; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "os_close", [ fd ] ->
          let code, v =
            sys_count env i_os_close (int64_of (expr_block env fd))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.I64_const 0L; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "os_list_dir", [ path ] ->
          (* one fetch serves both branches: the payload lands in a
             bump buffer, then the tag picks — ok splits it as a
             NUL-separated name stream, error surfaces it whole *)
          let tag = fresh_local env "__sys_tag" W.I32 in
          let size = fresh_local env "__sys_size" W.I32 in
          let buf = fresh_local env "__sys_buf" W.I32 in
          let payload =
            [
              W.Local_get buf;
              W.Local_get size;
              W.Call (rt "bytes_from_mem");
              W.Struct_new t_vstring;
            ]
          in
          es env
            (string_args env (expr_block env path)
            @ [
                W.Call i_os_list_dir;
                W.Local_set size;
                W.Local_set tag;
                W.Local_get size;
                W.Call (rt "alloc");
                W.Local_set buf;
                W.Local_get buf;
                W.Local_get size;
                W.Call i_fetch;
                W.Drop;
                W.Local_get tag;
              ]
            @ r_pair env
                ~ok:
                  (payload
                  @ string_const_code env "\000"
                  @ [ W.Call (rt "str_split") ])
                ~err:payload)
      | (("os_mkdir" | "os_rmdir" | "os_unlink") as op_name), [ path ] ->
          let import =
            if op_name = "os_mkdir" then i_os_mkdir
            else if op_name = "os_rmdir" then i_os_rmdir
            else i_os_unlink
          in
          let code, v =
            sys_count env import (string_args env (expr_block env path))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.I64_const 0L; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "os_rename", [ old_path; new_path ] ->
          let code, v =
            sys_count env i_os_rename
              (string_args env (expr_block env old_path)
              @ string_args env (expr_block env new_path))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.I64_const 0L; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "os_getcwd", [] ->
          (* the answer rides as (tag, size); getcwd cannot fail on the
             host, so the tag is dropped *)
          let tag = fresh_local env "__sys_tag" W.I32 in
          let size = fresh_local env "__sys_size" W.I32 in
          es env
            ([ W.Call i_os_getcwd; W.Local_set size; W.Local_set tag ]
            @ fetch_string env ~size:[ W.Local_get size ])
      | "os_chdir", [ path ] ->
          let code, v =
            sys_count env i_os_chdir (string_args env (expr_block env path))
          in
          es env
            (code
            @ r_pair env
                ~ok:[ W.I64_const 0L; W.Struct_new t_vint ]
                ~err:(fetch_string env ~size:[ W.Local_get v; W.I32_wrap_i64 ])
            )
      | "rand_bytes", [ n ] ->
          (* one fetch serves both branches: the payload is the entropy
             on the ok path, the reason text on the error path *)
          let tag = fresh_local env "__sys_tag" W.I32 in
          let size = fresh_local env "__sys_size" W.I32 in
          let buf = fresh_local env "__sys_buf" W.I32 in
          let payload =
            [ W.Local_get buf; W.Local_get size; W.Call (rt "bytes_from_mem") ]
          in
          es env
            (int64_of (expr_block env n)
            @ [
                W.Call i_rand_bytes;
                W.Local_set size;
                W.Local_set tag;
                W.Local_get size;
                W.Call (rt "alloc");
                W.Local_set buf;
                W.Local_get buf;
                W.Local_get size;
                W.Call i_fetch;
                W.Drop;
                W.Local_get tag;
              ]
            @ r_pair env
                ~ok:(payload @ [ W.Struct_new t_vbytes ])
                ~err:(payload @ [ W.Struct_new t_vstring ]))
      | "time_now_ms", [] ->
          (* the wall clock, UTC epoch milliseconds: the host answers,
             the i64 boxes straight into a value *)
          es env [ W.Call i_time_now_ms; W.Struct_new t_vint ]
      | "time_mono_ns", [] ->
          (* the monotonic clock, nanoseconds: the same one-line answer *)
          es env [ W.Call i_time_mono_ns; W.Struct_new t_vint ]
      | "time_sleep_ms", _ ->
          (* the timing half: the wasm driver runs the whole program
             synchronously inside one host call — there is no event loop
             to park on, and no honest sleep until the driver learns to
             await — so the capability names itself at the call, the os
             process half's discipline *)
          string_const env
            "the runtime implementation `time_sleep_ms` is not available on \
             the wasm target";
          e env (W.Call (rt "throw"));
          e env W.Unreachable
      | ( ( "os_getpid" | "os_getppid" | "os_fork" | "os_waitpid" | "os_pipe"
          | "os_execv" | "os__exit" | "os_dup2" | "os_execvp" | "os_isatty"
          | "os_argv" | "os_getenv" | "os_setenv" | "os_unsetenv"
          | "os_signal_ignore" | "os_signal_default" | "os_kill" | "os_setpgid"
          | "os_waitpid_nohang" | "os_tty_raw" | "os_tty_restore"
          | "os_sleep_ms" ),
          _ ) ->
          (* the process half: a WasmGC module has no process to fork,
             so these raise when called — the package ships (its fd and
             directory half is real), the capability names itself at
             the call, the interpreter's run-time refusals are the
             precedent; the sleep rides the list beside them (a
             synchronous pause is the host's to refuse, the wall
             clock's runtime-impl pattern, emo-desktop M24/M26) *)
          string_const env
            ("the runtime implementation `" ^ name
           ^ "` is not available on the wasm target");
          e env (W.Call (rt "throw"));
          e env W.Unreachable
      | "canvas_clear", [ color ] ->
          (* the browser surface's drawing doors: each lowers onto its
             import, the host answers with Canvas 2D calls. The Node
             host accepts them as no-ops, so a headless run of an
             artifact that draws stays a run. *)
          es env
            (expr_block env color
            @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
            @ [ W.Call i_canvas_clear ])
      | "canvas_rect", [ x; y; w; h; radius; color ] ->
          es env
            (List.concat_map
               (fun v ->
                 expr_block env v
                 @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
               [ x; y; w; h; radius ]
            @ (expr_block env color
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ [ W.Call i_canvas_rect ])
      | "canvas_line", [ x1; y1; x2; y2; width; dash; color ] ->
          es env
            (List.concat_map
               (fun v ->
                 expr_block env v
                 @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
               [ x1; y1; x2; y2; width ]
            @ (expr_block env dash
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ (expr_block env color
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ [ W.Call i_canvas_line ])
      | "canvas_text", [ body; x; y; size; weight; color ] ->
          es env
            (string_args env (expr_block env body)
            @ List.concat_map
                (fun v ->
                  expr_block env v
                  @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
                [ x; y; size ]
            @ (expr_block env weight
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ (expr_block env color
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ [ W.Call i_canvas_text ])
      | "canvas_set_clip", [ x; y; w; h ] ->
          es env
            (List.concat_map
               (fun v ->
                 expr_block env v
                 @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
               [ x; y; w; h ]
            @ [ W.Call i_canvas_set_clip ])
      | "canvas_clear_clip", [] -> es env [ W.Call i_canvas_clear_clip ]
      | "canvas_set_font", [ family ] ->
          es env
            (string_args env (expr_block env family)
            @ [ W.Call i_canvas_set_font ])
      | "canvas_frame_request", [ tag ] ->
          es env
            (expr_block env tag
            @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
            @ [ W.Call i_canvas_frame_request ])
      | "canvas_timer_request", [ tag; ms ] ->
          es env
            (expr_block env tag
            @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
            @ (expr_block env ms
              @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ [ W.Call i_canvas_timer_request ])
      | "canvas_timer_cancel", [ tag ] ->
          es env
            (expr_block env tag
            @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
            @ [ W.Call i_canvas_timer_cancel ])
      | "canvas_input_focus", [] -> es env [ W.Call i_canvas_input_focus ]
      | "canvas_input_caret", [ x; y; w; h ] ->
          es env
            (List.concat_map
               (fun v ->
                 expr_block env v
                 @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
               [ x; y; w; h ]
            @ [ W.Call i_canvas_input_caret ])
      | "canvas_size", [ w; h ] ->
          es env
            (List.concat_map
               (fun v ->
                 expr_block env v
                 @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
               [ w; h ]
            @ [ W.Call i_canvas_size ])
      | "canvas_stream_open", [ tag; url ] ->
          es env
            ((expr_block env tag
             @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ])
            @ string_args env (expr_block env url)
            @ [ W.Call i_canvas_stream_open ])
      | "canvas_stream_close", [ tag ] ->
          es env
            (expr_block env tag
            @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
            @ [ W.Call i_canvas_stream_close ])
      | "canvas_image", [ src; x; y; w; h ] ->
          es env
            (string_args env (expr_block env src)
            @ List.concat_map
                (fun v ->
                  expr_block env v
                  @ [ W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ])
                [ x; y; w; h ]
            @ [ W.Call i_canvas_image ])
      | "canvas_event_sink", [ f ] ->
          (* the sink doors: the module stores its own closure in the
             null Anyref cell the exported deliver/pointer entries read
             back out — the host's events re-enter through them *)
          es env
            (expr_block env f
            @ [ W.Global_set (global_var_cell env "__canvas_deliver_sink") ])
      | "canvas_pointer_sink", [ f ] ->
          es env
            (expr_block env f
            @ [ W.Global_set (global_var_cell env "__canvas_pointer_sink") ])
      | "canvas_event_deliver", [ tag; text; key ] ->
          (* the stepping door: invoke the stored sink with the boxed
             (tag, text, key) — the values stay the boxes they already
             are, the closure's own anyref parameters *)
          let struct_t, sig_t = closure_type env 3 in
          let cl = fresh_local env "__sink_cl" (W.RefNull struct_t) in
          let g = global_var_cell env "__canvas_deliver_sink" in
          es env
            [
              W.Block
                ( W.Void,
                  [ W.Global_get g; W.Ref_is_null; W.Br_if 0 ]
                  @ expr_block env tag @ expr_block env text
                  @ expr_block env key
                  @ [
                      W.Global_get g;
                      W.Ref_cast struct_t;
                      W.Local_tee cl;
                      W.Struct_get (struct_t, 1);
                      W.Local_get cl;
                      W.Struct_get (struct_t, 0);
                      W.Ref_cast sig_t;
                      W.Call_ref sig_t;
                      W.Drop;
                    ] );
            ]
      | "canvas_event_pointer", [ tag; code; x; y; dx; dy ] ->
          let struct_t, sig_t = closure_type env 6 in
          let cl = fresh_local env "__sink_cl" (W.RefNull struct_t) in
          let g = global_var_cell env "__canvas_pointer_sink" in
          es env
            [
              W.Block
                ( W.Void,
                  [ W.Global_get g; W.Ref_is_null; W.Br_if 0 ]
                  @ expr_block env tag @ expr_block env code @ expr_block env x
                  @ expr_block env y @ expr_block env dx @ expr_block env dy
                  @ [
                      W.Global_get g;
                      W.Ref_cast struct_t;
                      W.Local_tee cl;
                      W.Struct_get (struct_t, 1);
                      W.Local_get cl;
                      W.Struct_get (struct_t, 0);
                      W.Ref_cast sig_t;
                      W.Call_ref sig_t;
                      W.Drop;
                    ] );
            ]
      | _ ->
          raise
            (Emo_ir.Lower_error
               ("the runtime implementation `" ^ name
              ^ "` is not available on the wasm target")))
  | Box_new v ->
      expr env v;
      e env (W.Call (rt "box"))
  | Atomic_new v ->
      expr env v;
      e env (W.Call (rt "atomic_new"))
  | Bytes_new v ->
      expr env v;
      e env (W.Call (rt "bytes_new"))
  | List_new v ->
      expr env v;
      e env (W.Call (rt "list_new"))
  | Builder_new -> e env (W.Call (rt "builder_new"))
  | Void_value ->
      e env (W.I32_const 0);
      e env (W.I64_const 0L);
      e env (W.Struct_new t_vvoid)
  | Make_exception { message; data } -> (
      match data with
      | None ->
          expr env message;
          e env (W.Call (rt "throw"));
          e env W.Unreachable
      | Some d ->
          (* a non-empty data Map rides the crash the way the
             interpreter's diagnostic renders it: message, then
             ` (data: {...})` *)
          let msg = fresh_local env "__exc_msg" W.Anyref in
          let payload = fresh_local env "__exc_data" W.Anyref in
          expr env message;
          e env (W.Local_set msg);
          expr env d;
          e env (W.Local_set payload);
          e env (W.Local_get payload);
          e env (W.Ref_cast t_vmap);
          e env (W.Struct_get (t_vmap, 2));
          let msg_bytes =
            [
              W.Local_get msg; W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0);
            ]
          in
          let data_bytes =
            [
              W.Local_get payload;
              W.Call (rt "to_str");
              W.Ref_cast t_vstring;
              W.Struct_get (t_vstring, 0);
            ]
          in
          e env
            (W.If
               ( W.Void,
                 msg_bytes
                 @ string_bytes_instrs " (data: "
                 @ [ W.Call (rt "strcat") ]
                 @ data_bytes
                 @ [ W.Call (rt "strcat") ]
                 @ string_bytes_instrs ")"
                 @ [ W.Call (rt "strcat") ]
                 @ [ W.Struct_new t_vstring; W.Local_set msg ],
                 [] ));
          e env (W.Local_get msg);
          e env (W.Call (rt "throw"));
          e env W.Unreachable)
  | Do_spawn { func; args } -> (
      (* The child is enqueued as a fresh process and runs its first
         turn when the driver picks it up — after the spawner parks or
         ends, so a root that finishes first never starts the child.
         The arguments evaluate in the parent's context; the fresh
         entry wrapper runs the child with the packed tuple. *)
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the wasm target does not support a call to the foreign \
                 definition `%s`"
                func));
      match List.assoc_opt func env.funcs with
      | Some fidx ->
          let wrapper = spawn_wrapper env fidx (List.length args) in
          let arg_locals =
            List.map (fun _ -> fresh_local env "__spawn_arg" W.Anyref) args
          in
          List.iter2
            (fun a l ->
              expr env a;
              e env (W.Local_set l))
            args arg_locals;
          List.iter (fun l -> e env (W.Local_get l)) arg_locals;
          e env (W.Array_new_fixed (t_anyarray, List.length args));
          e env (W.Struct_new t_vtuple);
          let args_local = fresh_local env "__spawn_args" W.Anyref in
          e env (W.Local_set args_local);
          e env (W.Ref_func wrapper);
          e env (W.Local_get args_local);
          e env (W.Call (rt "spawn_fresh"))
      | None -> failwith ("wasm: unbound spawn " ^ func))
  | Spawn_value _ ->
      raise (Emo_ir.Lower_error "wasm: `do` lowers from a call only")
  | Closure { cparams; cbody } ->
      let fidx = emit_closure env cparams cbody in
      let struct_t, _ = closure_type env (List.length cparams) in
      e env (W.Ref_func fidx);
      (* the captures: one array element per free name, the cell itself
         for a captured `var` (the slot holds the $vbox) and the value
         for a `const` — every element is a plain local read, nothing
         evaluates at the call *)
      let caps = closure_free env cparams cbody in
      List.iter
        (fun (n, _) ->
          match List.assoc_opt n env.local_map with
          | Some i -> e env (W.Local_get i)
          | None -> failwith ("wasm: unbound capture " ^ n))
        caps;
      e env (W.Array_new_fixed (t_anyarray, List.length caps));
      e env (W.Struct_new struct_t)

and method_call env self_ name args =
  (* Instances answer their own methods first, whatever the name — the
     interpreter's rule. A receiver whose struct the static type names
     calls its method directly; a receiver the type left open (Unknown,
     an interface) dispatches at run time over the structs carrying the
     name, with the builtin arm as the fallback; a receiver the type
     settled as a builtin shape never reaches the chain. *)
  let mangled = Emo_ir.sanitize_ident name in
  let arity = List.length args in
  let matches =
    List.filter_map
      (fun (c : Emo_ir.struct_) ->
        if
          List.exists
            (fun (m : Emo_ir.func) ->
              String.equal (member_name c m) mangled
              && List.length m.Emo_ir.fparams - 1 = arity)
            c.Emo_ir.cmethods
        then
          match
            ( List.assoc_opt c.Emo_ir.cname env.struct_type,
              List.assoc_opt (c.Emo_ir.cname ^ "__" ^ mangled) env.funcs )
          with
          | Some tidx, Some fidx -> Some (c.Emo_ir.cname, tidx, fidx)
          | _ -> None
        else None)
      env.structs
  in
  let recv_struct =
    match self_.Emo_ir.ety with
    | Emo_check.StructType (c, _) | Emo_check.ClassType (c, _) -> (
        match
          List.find_opt
            (fun (cl : Emo_ir.struct_) -> String.equal cl.Emo_ir.cdisplay c)
            env.structs
        with
        | Some cl -> Some cl.Emo_ir.cname
        | None -> None)
    | _ -> None
  in
  let open_receiver =
    match self_.Emo_ir.ety with
    | Emo_check.Unknown | Emo_check.StructType _ | Emo_check.ClassType _
    | Emo_check.InterfaceType _ ->
        true
    | _ -> false
  in
  let recv_match =
    Option.bind recv_struct (fun c ->
        List.find_opt (fun (cn, _, _) -> String.equal cn c) matches)
  in
  match
    ( recv_match,
      matches,
      List.mem (name, arity) unguarded_builtin_arms,
      open_receiver )
  with
  | Some (_, _, fidx), _, _, _ ->
      expr env self_;
      List.iter (expr env) args;
      e env (W.Call fidx)
  | None, _ :: _, true, true ->
      (* the run-time chain: each struct carrying the name tests the
         receiver and calls its method; the builtin arm answers
         otherwise. The receiver is bound once — the tests must not
         re-run a side-effecting receiver — while the args ride inside
         each arm, exactly one of which runs. *)
      let recv = fresh_local env "__inst_recv" W.Anyref in
      let recv_name = Printf.sprintf "__inst_recv_%d" recv in
      env.local_map <- (recv_name, recv) :: env.local_map;
      expr env self_;
      e env (W.Local_set recv);
      let via_local = { self_ with Emo_ir.desc = Emo_ir.Var recv_name } in
      let fallback =
        capturing env (fun () -> builtin_method_call env via_local name args)
      in
      let rec chain = function
        | [] -> fallback
        | (_, tidx, fidx) :: rest ->
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get recv; W.Ref_test tidx ],
                  ([ W.Local_get recv; W.Ref_cast tidx ]
                  @ capturing env (fun () -> List.iter (expr env) args))
                  @ [ W.Call fidx ],
                  chain rest );
            ]
      in
      es env (chain matches)
  | _ -> builtin_method_call env self_ name args

(* The runtime field walk: a receiver the checker could not type — a
   mailbox binding, most often — reads its field by the value's own
   struct. Every struct answers through a ref.test of its own struct type
   (the method dispatch's shape; sound because [struct_pad] gives each
   struct a type of its own): a struct carrying the field reads it, a
   struct without it refuses the way the interpreter does (E3007, "`C`
   has no field `x`"), and anything that is not an instance answers the
   interpreter's other sentence. On this target both are the abort. The
   read used to refuse the build with an internal error (exit 125), the
   wrong surface for a program the checker admitted. *)
and gradual_field_read env (obj : Emo_ir.expr) (name : string) : unit =
  let recv = fresh_local env "__field_recv" W.Anyref in
  expr env obj;
  e env (W.Local_set recv);
  let carrying, lacking =
    List.partition
      (fun (_, found, _) -> Option.is_some found)
      (List.filter_map
         (fun (c : Emo_ir.struct_) ->
           List.assoc_opt c.Emo_ir.cname env.struct_type
           |> Option.map (fun tidx ->
               ( tidx,
                 List.assoc_opt name
                   (Option.value ~default:[]
                      (List.assoc_opt c.Emo_ir.cname env.struct_field)),
                 entry_bare c.Emo_ir.cdisplay )))
         env.structs)
  in
  let refuse text =
    string_const_code env text @ [ W.Call (rt "throw"); W.Unreachable ]
  in
  let rec chain = function
    | [] -> refuse "a member access must be a call, like `x.read()`"
    | (tidx, Some fidx, _) :: rest ->
        [
          W.If_else
            ( W.Result W.Anyref,
              [ W.Local_get recv; W.Ref_test tidx ],
              [ W.Local_get recv; W.Ref_cast tidx; W.Struct_get (tidx, fidx) ],
              chain rest );
        ]
    | (tidx, None, display) :: rest ->
        [
          W.If_else
            ( W.Result W.Anyref,
              [ W.Local_get recv; W.Ref_test tidx ],
              refuse (Printf.sprintf "`%s` has no field `%s`" display name),
              chain rest );
        ]
  in
  es env (chain (carrying @ lacking))

(* The abort for a gradual receiver that is not the shape a builtin
   door needs — the interpreter's own words (E3007): an instance is
   named by its struct ("NoMethodError: `C` has no method `m`"), any
   other value by its kind ("<kind> has no method `m`", which
   rt_no_member assembles at run time). The struct tests run only on the
   failure path. *)
and no_member env (recv : int) (name : string) : W.instr list =
  let refuse text =
    string_const_code env text @ [ W.Call (rt "throw"); W.Unreachable ]
  in
  let rec chain = function
    | [] ->
        string_const_code env name
        @ [ W.Local_get recv; W.Call (rt "no_member"); W.Unreachable ]
    | (tidx, display) :: rest ->
        [
          W.If_else
            ( W.Result W.Anyref,
              [ W.Local_get recv; W.Ref_test tidx ],
              refuse
                (Printf.sprintf "NoMethodError: `%s` has no method `%s`" display
                   name),
              chain rest );
        ]
  in
  chain
    (List.filter_map
       (fun (c : Emo_ir.struct_) ->
         List.assoc_opt c.Emo_ir.cname env.struct_type
         |> Option.map (fun tidx -> (tidx, entry_bare c.Emo_ir.cdisplay)))
       env.structs)

and builtin_method_call env self_ name args =
  let mangled = Emo_ir.sanitize_ident name in
  let map_recv =
    match self_.Emo_ir.ety with Emo_check.MapType _ -> true | _ -> false
  in
  (* the gradual twin of a Map door: the receiver and its one argument
     land in scratch locals, a Map at run time takes the door, and any
     other shape is the abort *)
  let gradual_map_door door arg =
    let recv = fresh_local env "__map_recv" W.Anyref in
    expr env self_;
    e env (W.Local_set recv);
    let key =
      match arg with
      | Some a ->
          let k = fresh_local env "__map_arg" W.Anyref in
          expr env a;
          e env (W.Local_set k);
          [ W.Local_get k ]
      | None -> []
    in
    e env
      (W.If_else
         ( W.Result W.Anyref,
           [ W.Local_get recv; W.Ref_test t_vmap ],
           ([ W.Local_get recv ] @ key) @ [ W.Call (rt door) ],
           no_member env recv name ))
  in
  match (name, args) with
  | "get", [ k ] when map_recv ->
      expr env self_;
      expr env k;
      e env (W.Call (rt "map_get"))
  | "set", [ k; v ] when map_recv ->
      expr env self_;
      expr env k;
      expr env v;
      e env (W.Call (rt "map_set"))
  | "has", [ k ] when map_recv ->
      expr env self_;
      expr env k;
      e env (W.Call (rt "map_has"))
  | "remove", [ k ] when map_recv ->
      expr env self_;
      expr env k;
      e env (W.Call (rt "map_remove"))
  | "length", [] when map_recv ->
      expr env self_;
      e env (W.Call (rt "map_len"))
  | "keys", [] when map_recv ->
      expr env self_;
      e env (W.Call (rt "map_keys"))
  | "values", [] when map_recv ->
      expr env self_;
      e env (W.Call (rt "map_values"))
  | "has", [ k ] -> gradual_map_door "map_has" (Some k)
  | "remove", [ k ] -> gradual_map_door "map_remove" (Some k)
  | "keys", [] -> gradual_map_door "map_keys" None
  | "values", [] -> gradual_map_door "map_values" None
  | "to_string", [] ->
      (* Instances answer their own `to_string` first — the interpreter's
         rule; the builtin conversion answers otherwise. A Bytes receiver
         stringifies raw; the labeled spelling is the display form the
         generic to_str produces. *)
      let scratch = fresh_local env "__str_recv" W.Anyref in
      expr env self_;
      e env (W.Local_set scratch);
      let builtin () =
        (* A statically-Bytes receiver takes the content form; anything
           else dispatches at run time, because a receiver the checker
           could not type may still be Bytes — and its to_string is the
           content, where the generic to_str spells "Bytes[n]". *)
        if self_.Emo_ir.ety = Emo_check.Bytes then
          [ W.Local_get scratch; W.Call (rt "bytes_to_str") ]
        else
          [
            W.If_else
              ( W.Result W.Anyref,
                [ W.Local_get scratch; W.Ref_test t_vbytes ],
                [ W.Local_get scratch; W.Call (rt "bytes_to_str") ],
                [ W.Local_get scratch; W.Call (rt "to_str") ] );
          ]
      in
      let matching =
        List.filter_map
          (fun (c : Emo_ir.struct_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) "to_string"
                  && List.length m.Emo_ir.fparams - 1 = 0)
                c.Emo_ir.cmethods
            then
              match
                ( List.assoc_opt c.Emo_ir.cname env.struct_type,
                  List.assoc_opt (c.Emo_ir.cname ^ "__to_string") env.funcs )
              with
              | Some tidx, Some fidx -> Some (tidx, fidx)
              | _ -> None
            else None)
          env.structs
      in
      let rec chain = function
        | [] -> builtin ()
        | (tidx, fidx) :: rest ->
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get scratch; W.Ref_test tidx ],
                  [ W.Local_get scratch; W.Ref_cast tidx ] @ [ W.Call fidx ],
                  chain rest );
            ]
      in
      es env (if matching = [] then builtin () else chain matching)
  | "length", [] ->
      (* arrays, tuples, strings, Bytes, lists, builders, and maps carry a
         length; an instance answers its own `length` first — the
         interpreter's rule. The arms rebuild from a scratch local — the
         if's arms cannot see the caller's stack *)
      let recv = fresh_local env "__len_recv" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      let rec builtin_chain = function
        | [] -> [ W.Unreachable ]
        | (t, unwrap) :: rest ->
            [
              W.If_else
                ( W.Result W.I32,
                  [ W.Local_get recv; W.Ref_test t ],
                  unwrap recv,
                  builtin_chain rest );
            ]
      in
      let builtin () =
        builtin_chain
          [
            ( t_anyarray,
              fun l ->
                [ W.Local_get l; W.Ref_cast t_anyarray; W.Array_len t_anyarray ]
            );
            ( t_vtuple,
              fun l ->
                [
                  W.Local_get l;
                  W.Ref_cast t_vtuple;
                  W.Struct_get (t_vtuple, 0);
                  W.Array_len t_anyarray;
                ] );
            ( t_vstring,
              fun l ->
                [
                  W.Local_get l;
                  W.Ref_cast t_vstring;
                  W.Struct_get (t_vstring, 0);
                  W.Array_len t_bytes;
                ] );
            ( t_vbytes,
              fun l ->
                [
                  W.Local_get l;
                  W.Ref_cast t_vbytes;
                  W.Struct_get (t_vbytes, 0);
                  W.Array_len t_bytes;
                ] );
            ( t_vlist,
              fun l ->
                [ W.Local_get l; W.Ref_cast t_vlist; W.Struct_get (t_vlist, 2) ]
            );
            ( t_vbuilder,
              fun l ->
                [
                  W.Local_get l;
                  W.Ref_cast t_vbuilder;
                  W.Struct_get (t_vbuilder, 1);
                ] );
            ( t_vmap,
              fun l ->
                [ W.Local_get l; W.Ref_cast t_vmap; W.Struct_get (t_vmap, 2) ]
            );
          ]
        @ [ W.I64_extend_i32_s; W.Struct_new t_vint ]
      in
      let matching =
        List.filter_map
          (fun (c : Emo_ir.struct_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) "length"
                  && List.length m.Emo_ir.fparams - 1 = 0)
                c.Emo_ir.cmethods
            then
              match
                ( List.assoc_opt c.Emo_ir.cname env.struct_type,
                  List.assoc_opt (c.Emo_ir.cname ^ "__length") env.funcs )
              with
              | Some tidx, Some fidx -> Some (tidx, fidx)
              | _ -> None
            else None)
          env.structs
      in
      let rec chain = function
        | [] -> builtin ()
        | (tidx, fidx) :: rest ->
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get recv; W.Ref_test tidx ],
                  [ W.Local_get recv; W.Ref_cast tidx; W.Call fidx ],
                  chain rest );
            ]
      in
      es env (chain matching)
  | "substring", [ start; len ] ->
      expr env self_;
      expr env start;
      expr env len;
      e env (W.Call (rt "str_substring"))
  | "starts_with?", [ prefix ] ->
      expr env self_;
      expr env prefix;
      e env (W.Call (rt "str_starts_with"))
  | "ends_with?", [ suffix ] ->
      expr env self_;
      expr env suffix;
      e env (W.Call (rt "str_ends_with"))
  | "contains?", [ str ] ->
      expr env self_;
      expr env str;
      e env (W.Call (rt "str_contains"))
  | "index_of", [ needle ] ->
      expr env self_;
      expr env needle;
      e env (W.Call (rt "str_index_of"))
  | "trim", [] ->
      expr env self_;
      e env (W.Call (rt "str_trim"))
  | "lower", [] ->
      expr env self_;
      e env (W.Call (rt "str_lower"))
  | "upper", [] ->
      expr env self_;
      e env (W.Call (rt "str_upper"))
  | "split", [ sep ] ->
      expr env self_;
      expr env sep;
      e env (W.Call (rt "str_split"))
  | "replace", [ needle; replacement ] ->
      expr env self_;
      expr env needle;
      expr env replacement;
      e env (W.Call (rt "str_replace"))
  | "chars", [] ->
      expr env self_;
      e env (W.Call (rt "str_chars"))
  | "append", [ v ] ->
      expr env self_;
      expr env v;
      e env (W.Call (rt "append"))
  | "sort", [] ->
      (* the static element type picks the compare mode; the checker
         has already refused the incomparable *)
      let mode =
        match self_.Emo_ir.ety with
        | Emo_check.ArrayType Emo_check.Float64 -> 1
        | Emo_check.ArrayType Emo_check.String -> 2
        | Emo_check.ArrayType Emo_check.Byte -> 3
        | Emo_check.ArrayType Emo_check.Char -> 4
        | Emo_check.ArrayType Emo_check.Bool -> 5
        | _ -> 0
      in
      expr env self_;
      e env (W.I32_const mode);
      e env (W.Call (rt "array_sort"))
  | "read", [] ->
      (* the receiver is a Box by construction; the cast is the check *)
      expr env self_;
      e env (W.Ref_cast t_vbox);
      e env (W.Struct_get (t_vbox, 0))
  | "replace", [ v ] ->
      (* the new value is both stored and returned; receiver and value
         go through scratch locals to keep the evaluation order *)
      let recv = fresh_local env "__box_recv" W.Anyref in
      let val_local = fresh_local env "__box_val" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      expr env v;
      e env (W.Local_set val_local);
      e env (W.Local_get recv);
      e env (W.Ref_cast t_vbox);
      e env (W.Local_get val_local);
      e env (W.Struct_set (t_vbox, 0));
      e env (W.Local_get val_local)
  (* The Atomic cell: the exact no-op lowering — the single cooperative
     context makes the plain runtime calls sequentially consistent. *)
  | "load", [] ->
      expr env self_;
      e env (W.Call (rt "atomic_load"))
  | "store", [ v ] ->
      expr env self_;
      expr env v;
      e env (W.Call (rt "atomic_store"))
  | "exchange", [ v ] ->
      expr env self_;
      expr env v;
      e env (W.Call (rt "atomic_exchange"))
  | "compare_exchange", [ expected; fresh ] ->
      expr env self_;
      expr env expected;
      expr env fresh;
      e env (W.Call (rt "atomic_compare_exchange"))
  | ( (("fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or" | "fetch_xor") as
       mname),
      [ v ] ) ->
      expr env self_;
      expr env v;
      e env (W.Call (rt ("atomic_" ^ mname)))
  | (("push_front" | "push_back") as mname), [ v ] ->
      expr env self_;
      expr env v;
      e env
        (W.Call
           (rt
              (if mname = "push_front" then "list_push_front"
               else "list_push_back")))
  | (("pop_front" | "pop_back") as mname), [] ->
      expr env self_;
      e env
        (W.Call
           (rt
              (if mname = "pop_front" then "list_pop_front" else "list_pop_back")))
  | "push", [ v ]
    when match self_.Emo_ir.ety with
         | Emo_check.BuilderType _ -> true
         | _ -> false ->
      (* `push` answers the builder itself, so chained pushes need no
         temporary *)
      expr env self_;
      expr env v;
      e env (W.Call (rt "builder_push"))
  | "to_array", []
    when match self_.Emo_ir.ety with Emo_check.ListType _ -> true | _ -> false
    ->
      expr env self_;
      e env (W.Call (rt "list_to_array"))
  | "to_array", []
    when match self_.Emo_ir.ety with
         | Emo_check.BuilderType _ -> true
         | _ -> false ->
      expr env self_;
      e env (W.Call (rt "builder_to_array"))
  | "get", [ i ] ->
      (* `get` names both the Bytes accessor and a struct method (the
         format packages' object types, say). The interpreter checks
         the receiver's struct first, so dispatch at runtime: a Bytes
         receiver takes the builtin and every instance takes its
         struct's method. When no struct defines `get`, the builtin is
         the whole call. *)
      let candidates =
        List.filter_map
          (fun (c : Emo_ir.struct_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) mangled
                  && List.length m.Emo_ir.fparams - 1 = 1)
                c.Emo_ir.cmethods
            then
              match
                ( List.assoc_opt c.Emo_ir.cname env.struct_type,
                  List.assoc_opt (c.Emo_ir.cname ^ "__" ^ mangled) env.funcs )
              with
              | Some tidx, Some fidx -> Some (tidx, fidx)
              | _ -> None
            else None)
          env.structs
      in
      let recv = fresh_local env "__get_recv" W.Anyref in
      let arg = fresh_local env "__get_arg" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      expr env i;
      e env (W.Local_set arg);
      let fallback =
        match candidates with
        | [] -> [ W.Local_get recv; W.Local_get arg; W.Call (rt "bytes_get") ]
        | _ ->
            let rec chain = function
              | [] -> [ W.Unreachable ]
              | (tidx, fidx) :: rest ->
                  [
                    W.If_else
                      ( W.Result W.Anyref,
                        [ W.Local_get recv; W.Ref_test tidx ],
                        W.Local_get recv :: W.Ref_cast tidx
                        :: [ W.Local_get arg ]
                        @ [ W.Call fidx ],
                        chain rest );
                  ]
            in
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get recv; W.Ref_test t_vbytes ],
                  [ W.Local_get recv; W.Local_get arg; W.Call (rt "bytes_get") ],
                  chain candidates );
            ]
      in
      (* the map's and the builder's `get` join the same runtime dispatch:
         a map receiver takes map_get (the key a value of any kind), a
         builder receiver takes builder_get (which traps on an index
         outside the live prefix), everything else falls through as
         before *)
      e env
        (W.If_else
           ( W.Result W.Anyref,
             [ W.Local_get recv; W.Ref_test t_vmap ],
             [ W.Local_get recv; W.Local_get arg; W.Call (rt "map_get") ],
             [
               W.If_else
                 ( W.Result W.Anyref,
                   [ W.Local_get recv; W.Ref_test t_vbuilder ],
                   [
                     W.Local_get recv;
                     W.Local_get arg;
                     W.Call (rt "builder_get");
                   ],
                   fallback );
             ] ))
  | "set", [ i; v ]
    when match self_.Emo_ir.ety with
         | Emo_check.Bytes | Emo_check.BuilderType _ -> true
         | _ -> false ->
      expr env self_;
      expr env i;
      expr env v;
      e env (W.Call (rt "bytes_set"))
  | "set", [ k; v ] ->
      (* A receiver the checker could not type: a Map at run time takes
         the Map's set, where this arm used to hand every receiver to the
         Bytes store. A Bytes or a builder still takes the store. *)
      let recv = fresh_local env "__set_recv" W.Anyref in
      let key = fresh_local env "__set_arg" W.Anyref in
      let value = fresh_local env "__set_val" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      expr env k;
      e env (W.Local_set key);
      expr env v;
      e env (W.Local_set value);
      let operands = [ W.Local_get recv; W.Local_get key; W.Local_get value ] in
      e env
        (W.If_else
           ( W.Result W.Anyref,
             [ W.Local_get recv; W.Ref_test t_vmap ],
             operands @ [ W.Call (rt "map_set") ],
             operands @ [ W.Call (rt "bytes_set") ] ))
  | (("get_u16_le" | "get_u32_le" | "get_u64_le") as mname), [ i ] ->
      expr env self_;
      expr env i;
      e env
        (W.Call
           (rt
              (match mname with
              | "get_u16_le" -> "bytes_u16_get"
              | "get_u32_le" -> "bytes_u32_get"
              | _ -> "bytes_u64_get")))
  | (("set_u16_le" | "set_u32_le" | "set_u64_le") as mname), [ i; v ] ->
      expr env self_;
      expr env i;
      expr env v;
      e env
        (W.Call
           (rt
              (match mname with
              | "set_u16_le" -> "bytes_u16_set"
              | "set_u32_le" -> "bytes_u32_set"
              | _ -> "bytes_u64_set")))
  | "to_bytes", [] ->
      (* the receiver is a String; the copy keeps the two independent *)
      expr env self_;
      e env (W.Call (rt "bytes_from_str"))
  | "to_hex", [] ->
      (* the lowercase hex rendering, two characters per byte *)
      expr env self_;
      e env (W.Call (rt "bytes_to_hex"))
  (* The fixed-width conversions. Int64 and Byte are both a $vint around
     an i64, so only the narrowing back to Byte masks anything. *)
  | (("sqrt" | "floor" | "ceil" | "trunc") as mname), [] ->
      expr env self_;
      e env (W.Ref_cast t_vfloat);
      e env (W.Struct_get (t_vfloat, 0));
      e env
        (match mname with
        | "sqrt" -> W.F64_sqrt
        | "floor" -> W.F64_floor
        | "ceil" -> W.F64_ceil
        | _ -> W.F64_trunc);
      if mname = "sqrt" then begin
        let r = fresh_local env "__sqrt_f64" W.F64 in
        e env (W.Local_set r);
        e env (W.Local_get r);
        e env W.I64_reinterpret_f64;
        e env (W.I64_const 52L);
        e env W.I64_shr_u;
        e env (W.I64_const 2047L);
        e env W.I64_and;
        e env (W.I64_const 2047L);
        e env W.I64_eq;
        e env
          (W.If
             ( W.Void,
               string_const_code env "float overflow"
               @ [ W.Call (rt "throw"); W.Unreachable ],
               [] ));
        e env (W.Local_get r);
        e env (W.Struct_new t_vfloat)
      end
      else e env (W.Struct_new t_vfloat)
  | "to_float64", [] when self_.Emo_ir.ety = Emo_check.String ->
      expr env self_;
      e env (W.Call (rt "str_to_float64"))
  | "to_float64", [] ->
      let recv = fresh_local env "__to_float64_recv" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      e env
        (W.If_else
           ( W.Result W.Anyref,
             [ W.Local_get recv; W.Ref_test t_vstring ],
             [ W.Local_get recv; W.Call (rt "str_to_float64") ],
             [
               W.Local_get recv;
               W.Ref_cast t_vint;
               W.Struct_get (t_vint, 0);
               W.F64_convert_i64_s;
               W.Struct_new t_vfloat;
             ] ))
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Float64 ->
      (* a Float64 truncates toward zero; Int64 and Byte keep the
         identity arm below *)
      expr env self_;
      e env (W.Ref_cast t_vfloat);
      e env (W.Struct_get (t_vfloat, 0));
      e env W.I64_trunc_f64_s;
      e env (W.Struct_new t_vint)
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Char ->
      (* a Char is one code point: the immediate, widened *)
      expr env self_;
      e env (W.Ref_cast t_vchar);
      e env (W.Struct_get (t_vchar, 0));
      e env W.I64_extend_i32_s;
      e env (W.Struct_new t_vint)
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.String ->
      expr env self_;
      e env (W.Call (rt "str_to_int64"))
  | "to_int64", [] ->
      (* identity for Int64 and Byte; a String or a Char receiver the
         static type did not name answers by its runtime shape, and
         anything else traps. *)
      let recv = fresh_local env "__to_int64_recv" W.Anyref in
      expr env self_;
      e env (W.Local_set recv);
      e env
        (W.If_else
           ( W.Result W.Anyref,
             [ W.Local_get recv; W.Ref_test t_vstring ],
             [ W.Local_get recv; W.Call (rt "str_to_int64") ],
             [
               W.If_else
                 ( W.Result W.Anyref,
                   [ W.Local_get recv; W.Ref_test t_vchar ],
                   [
                     W.Local_get recv;
                     W.Ref_cast t_vchar;
                     W.Struct_get (t_vchar, 0);
                     W.I64_extend_i32_s;
                     W.Struct_new t_vint;
                   ],
                   [
                     W.If_else
                       ( W.Result W.Anyref,
                         [ W.Local_get recv; W.Ref_test t_vbyte ],
                         [
                           W.Local_get recv;
                           W.Ref_cast t_vbyte;
                           W.Struct_get (t_vbyte, 0);
                           W.Struct_new t_vint;
                         ],
                         [
                           W.Local_get recv;
                           W.Ref_test t_vint;
                           W.If (W.Void, [], [ W.Unreachable ]);
                           W.Local_get recv;
                         ] );
                   ] );
             ] ))
  | "to_byte", [] ->
      expr env self_;
      mask_byte env
  | "to_bits", [] ->
      expr env self_;
      e env (W.Ref_cast t_vfloat);
      e env (W.Struct_get (t_vfloat, 0));
      e env W.I64_reinterpret_f64;
      e env (W.Struct_new t_vint)
  | "from_int64", [ v ] -> (
      match self_.Emo_ir.desc with
      | Emo_ir.Type_ref "Int64" -> expr env v
      | _ ->
          (* `Byte.from_int64` is the one conversion the checker leaves to
             run time: nothing outside 0-255 has a Byte to narrow to. *)
          let n = fresh_local env "__byte_from_int64" W.I64 in
          expr env v;
          e env (W.Ref_cast t_vint);
          e env (W.Struct_get (t_vint, 0));
          e env (W.Local_tee n);
          e env (W.I64_const 255L);
          e env W.I64_and;
          e env (W.Local_get n);
          e env W.I64_eq;
          e env W.I32_eqz;
          e env (W.If (W.Void, [ W.Unreachable ], []));
          e env (W.Local_get n);
          e env (W.Struct_new t_vbyte))
  | "from_bits", [ v ] ->
      let bits = fresh_local env "__from_bits" W.I64 in
      expr env v;
      e env (W.Ref_cast t_vint);
      e env (W.Struct_get (t_vint, 0));
      e env (W.Local_set bits);
      e env (W.Local_get bits);
      e env (W.I64_const 52L);
      e env W.I64_shr_u;
      e env (W.I64_const 2047L);
      e env W.I64_and;
      e env (W.I64_const 2047L);
      e env W.I64_eq;
      e env
        (W.If
           ( W.Void,
             string_const_code env "from_bits met a NaN payload"
             @ [ W.Call (rt "throw"); W.Unreachable ],
             [] ));
      e env (W.Local_get bits);
      e env W.F64_reinterpret_i64;
      e env (W.Struct_new t_vfloat)
  | "is", [ target ] -> (
      let tname =
        match target.Emo_ir.desc with
        | Emo_ir.Type_ref n -> n
        | _ -> failwith "wasm: `is` expects a type name"
      in
      match builtin_is_type tname with
      | Some tidx ->
          (* A built-in kind name answers by the receiver's own struct:
             the WasmGC ref test is the kind check, and every value —
             gradual or typed — answers rather than traps. *)
          let scratch = fresh_local env "__is_recv" W.Anyref in
          expr env self_;
          e env (W.Local_set scratch);
          e env (W.Local_get scratch);
          e env (W.Ref_test tidx);
          e env (W.Struct_new t_vbool)
      | None when Emo_support.builtin_value_kind tname ->
          (* A builtin kind wasm holds no value of (`Ref` and the socket
             handles): the kind can never match, so the test answers
             false after running the receiver once. *)
          expr env self_;
          e env W.Drop;
          e env (W.I32_const 0);
          e env (W.Struct_new t_vbool)
      | None -> (
          let structs =
            match List.assoc_opt tname env.iface_structs with
            | Some cs -> cs
            | None -> (
                (* a struct `is` test: the name is the display name, the
                   struct type is keyed by the mangled cname *)
                match
                  List.find_opt
                    (fun c -> String.equal c.Emo_ir.cdisplay tname)
                    env.structs
                with
                | Some c -> [ c.Emo_ir.cname ]
                | None -> [])
          in
          let tests =
            List.filter_map
              (fun cname ->
                List.assoc_opt cname env.struct_type
                |> Option.map (fun tidx -> W.Ref_test tidx))
              structs
          in
          match tests with
          | [] ->
              raise
                (Emo_ir.Lower_error ("wasm: unknown type in `is`: " ^ tname))
          | first :: rest ->
              let scratch = fresh_local env "__is_recv" W.Anyref in
              expr env self_;
              e env (W.Local_set scratch);
              e env (W.Local_get scratch);
              e env first;
              List.iter
                (fun t ->
                  e env (W.Local_get scratch);
                  e env t;
                  e env W.I32_or)
                rest;
              e env (W.Struct_new t_vbool)))
  | _ -> (
      let recv_struct =
        (* The checker's StructType carries the display name; the
           function table keys on the mangled one. *)
        match self_.Emo_ir.ety with
        | Emo_check.StructType (c, _) | Emo_check.ClassType (c, _) -> (
            match
              List.find_opt
                (fun (cl : Emo_ir.struct_) -> String.equal cl.Emo_ir.cdisplay c)
                env.structs
            with
            | Some cl -> Some cl.Emo_ir.cname
            | None -> None)
        | _ -> None
      in
      match recv_struct with
      | Some c -> (
          match List.assoc_opt (c ^ "__" ^ mangled) env.funcs with
          | Some fidx ->
              expr env self_;
              List.iter (expr env) args;
              e env (W.Call fidx)
          | None ->
              raise
                (Emo_ir.Lower_error
                   (Printf.sprintf
                      "wasm: method `%s` has no static dispatch (in %s, self \
                       type: %s)"
                      name env.fname
                      (Emo_check.to_string self_.Emo_ir.ety))))
      | None -> (
          (* The receiver's static type is not a struct (an interface,
             or an ety the span table lost): dispatch over every struct
             that defines the method. The runtime value is one of
            them — the checker admitted the call — and extra arms
            simply never fire. *)
          let matching =
            List.filter_map
              (fun (c : Emo_ir.struct_) ->
                if
                  List.exists
                    (fun (m : Emo_ir.func) ->
                      String.equal (member_name c m) mangled
                      && List.length m.Emo_ir.fparams - 1 = List.length args)
                    c.Emo_ir.cmethods
                then
                  match
                    ( List.assoc_opt c.Emo_ir.cname env.struct_type,
                      List.assoc_opt (c.Emo_ir.cname ^ "__" ^ mangled) env.funcs
                    )
                  with
                  | Some tidx, Some fidx -> Some (tidx, fidx)
                  | _ -> None
                else None)
              env.structs
          in
          match matching with
          | [] ->
              raise
                (Emo_ir.Lower_error
                   (Printf.sprintf
                      "wasm: method `%s` has no static dispatch (in %s, self \
                       type: %s)"
                      name env.fname
                      (Emo_check.to_string self_.Emo_ir.ety)))
          | arms ->
              (* The if's arms cannot see the operand stack below the
                 frame, so self and every argument go through scratch
                 locals and each arm rebuilds the call's operands. *)
              let scratch = fresh_local env "__iface_recv" W.Anyref in
              let arg_locals =
                List.map (fun _ -> fresh_local env "__iface_arg" W.Anyref) args
              in
              expr env self_;
              e env (W.Local_set scratch);
              List.iter2
                (fun a l ->
                  expr env a;
                  e env (W.Local_set l))
                args arg_locals;
              let arm_args = List.map (fun l -> W.Local_get l) arg_locals in
              let rec chain arms =
                match arms with
                | [] -> [ W.Unreachable ]
                | (tidx, fidx) :: rest ->
                    [
                      W.If_else
                        ( W.Result W.Anyref,
                          [ W.Local_get scratch; W.Ref_test tidx ],
                          (* the Ref_test proves the type; the call still
                             needs the cast for the validator *)
                          (W.Local_get scratch :: W.Ref_cast tidx :: arm_args)
                          @ [ W.Call fidx ],
                          chain rest );
                    ]
              in
              es env (chain arms)))

(* ---- Statement lowering ---- *)

(* A def handed over as a value: the hidden wrapper takes the closure
   calling convention — the arguments plus the trailing captures array
   every `call_ref` hands a closure — drops the array, and tail-calls
   the def, whose own signature never grew. *)
and emit_def_closure env (arity : int) (sig_t : int) (fidx : int) : int =
  let widx = env.nfuncs in
  env.nfuncs <- env.nfuncs + 1;
  let saved_rev = env.rev in
  let saved_locals = env.local_decls in
  let saved_map = env.local_map in
  let saved_binders = env.binders in
  let saved_fname = env.fname in
  env.rev <- [];
  env.cells <- [];
  env.captured <- [];
  env.local_decls <- List.init (arity + 1) (fun _ -> W.Anyref);
  env.local_map <-
    List.mapi
      (fun i n -> (n, i))
      (List.init arity (fun i -> "__arg" ^ string_of_int i) @ [ "__caps" ]);
  env.binders <- [];
  env.fname <- "";
  let body =
    List.init arity (fun i -> W.Local_get i) @ [ W.Return_call fidx ]
  in
  env.hidden <-
    ( widx,
      {
        W.ftype_idx = sig_t;
        flocals =
          List.map
            (fun t -> (1, t))
            (List.filteri (fun i _ -> i >= arity + 1) env.local_decls);
        fbody = body;
      } )
    :: env.hidden;
  env.rev <- saved_rev;
  env.local_decls <- saved_locals;
  env.local_map <- saved_map;
  env.binders <- saved_binders;
  env.fname <- saved_fname;
  widx

(* A fresh-process entry: the driver calls this t_numop wrapper with the
   child's argument tuple, which unpacks the arguments and calls the
   def. The receive-handler signature lets the existing driver carry it
   in a process's handler slot. *)
and spawn_wrapper env (fidx : int) (arity : int) : int =
  match List.assoc_opt fidx env.spawn_wrappers with
  | Some w -> w
  | None ->
      let widx = env.nfuncs in
      env.nfuncs <- env.nfuncs + 1;
      let unpack =
        List.concat_map
          (fun i ->
            [
              W.Local_get 1;
              W.Ref_cast t_vtuple;
              W.Struct_get (t_vtuple, 0);
              W.I32_const i;
              W.Array_get t_anyarray;
            ])
          (List.init arity Fun.id)
      in
      env.hidden <-
        ( widx,
          {
            W.ftype_idx = t_numop;
            flocals = [];
            fbody = unpack @ [ W.Call fidx ];
          } )
        :: env.hidden;
      env.spawn_wrappers <- (fidx, widx) :: env.spawn_wrappers;
      widx

(* The closure's captures: its body's free names that resolve in the
   defining scope's local map, in reference order, each with whether
   the defining scope holds it as a cell — the cell itself rides the
   captures array for a `var`, the value for a `const`. *)
and closure_free env (cparams : (string * Emo_check.t) list)
    (cbody : Emo_ir.stmt list) : (string * bool) list =
  let free = closure_free_names cparams cbody in
  List.filter_map
    (fun n ->
      match List.assoc_opt n env.local_map with
      | Some i -> Some (n, List.mem i env.cells)
      | None -> None)
    free

and emit_closure env params cbody : int =
  let fidx = env.nfuncs in
  env.nfuncs <- env.nfuncs + 1;
  let saved_rev = env.rev in
  let saved_locals = env.local_decls in
  let saved_map = env.local_map in
  let saved_binders = env.binders in
  let saved_fname = env.fname in
  let saved_cells = env.cells in
  let saved_captured = env.captured in
  let saved_cps_body = env.cps_body in
  let free_names = closure_free_names params cbody in
  let base_len = List.length saved_locals in
  let _, mats_rev =
    List.fold_left
      (fun (k, acc) (n, instrs) ->
        if
          List.mem n free_names
          && not (List.exists (fun (m, _, _) -> m = n) acc)
        then (k + 1, (n, base_len + k, instrs) :: acc)
        else (k, acc))
      (0, []) env.binders
  in
  let mats = List.rev mats_rev in
  let outer_map_with_mats =
    List.fold_right (fun (n, idx, _) acc -> (n, idx) :: acc) mats saved_map
  in
  env.local_map <- outer_map_with_mats;
  let caps = closure_free env params cbody in
  let names = List.map fst params in
  env.rev <- [];
  env.cells <- [];
  env.cps_body <-
    (match params with
    | (p, _) :: _ -> String.starts_with ~prefix:"__cps_cv_" p
    | [] -> false);
  env.captured <- captured_names cbody;
  (* the head of local_decls is the params' own entries — the call
     arguments plus the trailing captures array; only the rest are
     declared locals *)
  env.local_decls <- List.map (fun _ -> W.Anyref) (names @ [ "__caps" ]);
  env.local_map <- List.mapi (fun i n -> (n, i)) (names @ [ "__caps" ]);
  env.binders <- [];
  env.fname <- "";
  let caps_idx = List.length names in
  let unpacked =
    List.concat_map
      (fun (k, (n, is_cell)) ->
        let slot = fresh_local env n W.Anyref in
        if is_cell then env.cells <- slot :: env.cells;
        [
          W.Local_get caps_idx;
          W.I32_const k;
          W.Array_get t_anyarray;
          W.Local_set slot;
        ])
      (List.mapi (fun k x -> (k, x)) caps)
  in
  let body = unpacked @ stmts_value env cbody ~tail:true in
  let _, sig_t = closure_type env (List.length names) in
  env.hidden <-
    ( fidx,
      {
        W.ftype_idx = sig_t;
        flocals =
          List.map
            (fun t -> (1, t))
            (List.filteri
               (fun i _ -> i >= List.length names + 1)
               env.local_decls);
        fbody = body;
      } )
    :: env.hidden;
  env.rev <- saved_rev;
  env.local_decls <- saved_locals @ List.map (fun _ -> W.Anyref) mats;
  env.local_map <- outer_map_with_mats;
  env.binders <- saved_binders;
  env.fname <- saved_fname;
  env.cells <- saved_cells;
  env.captured <- saved_captured;
  env.cps_body <- saved_cps_body;
  List.iter
    (fun (_, idx, instrs) ->
      es env instrs;
      e env (W.Local_set idx))
    mats;
  fidx

and stmts env (xs : Emo_ir.stmt list) ~(tail : bool) : W.instr list =
  match xs with
  | [] ->
      (* A Void function or arrow block ends without `return` and yields
         the Void value (a `$vvoid` struct); the checker rejects a
         fall-off in any other body. *)
      if tail then [ W.I32_const 0; W.I64_const 0L; W.Struct_new t_vvoid ]
      else []
  | [ s ] -> stmt env s ~tail
  | s :: rest ->
      (* Left-to-right: each statement's instructions (and any local
         declarations it performs) must precede the rest. *)
      let code = stmt env s ~tail:false in
      code @ stmts env rest ~tail

(* Whether a statement in tail position yields the block's result value
   by itself. [if] never does — its arms are emitted valueless — and
   effects and bindings end in a drop or a local set. *)
and yields_value (s : Emo_ir.stmt) =
  match s with
  | Emo_ir.Return_stmt _ | Emo_ir.Case _ | Emo_ir.Receive _ -> true
  | _ -> false

(* A statement list whose enclosing block expects a value. The checker
   guarantees a value-returning body always ends in `return`, so the
   appended Void value only fires for Void bodies whose last statement
   cannot yield (a trailing `if`, say). *)
and stmts_value env (xs : Emo_ir.stmt list) ~(tail : bool) : W.instr list =
  let base = stmts env xs ~tail in
  match List.rev xs with
  | [] -> base
  | last :: _ when yields_value last -> base
  | _ -> base @ [ W.I32_const 0; W.I64_const 0L; W.Struct_new t_vvoid ]

and expr_block env (x : Emo_ir.expr) : W.instr list =
  let before = env.rev in
  expr env x;
  (* Emission prepends, so the new instructions are the FIRST k entries
     of the reversed accumulator — the old `drop (length before)` slice
     read the wrong end whenever anything was already pending. *)
  let k = List.length env.rev - List.length before in
  let code = List.rev (List.filteri (fun i _ -> i < k) env.rev) in
  env.rev <- before;
  code

and stmt env (s : Emo_ir.stmt) ~(tail : bool) : W.instr list =
  match s with
  | Emo_ir.Check_params specs ->
      List.concat_map
        (fun (sp : Emo_ir.param_check) ->
          let v_code =
            expr_block env
              Emo_ir.{ ety = Emo_check.Unknown; desc = Var sp.pc_name }
          in
          v_code @ param_check_args sp @ [ W.Call (rt "param_check"); W.Drop ])
        specs
  | Emo_ir.Effect x -> (
      let code = expr_block env x in
      match x.Emo_ir.desc with
      | Emo_ir.Builtin { name = "println"; _ } -> code
      (* `fence()` is the exact no-op — nothing to drop. The one-arg
         atomic `store` lowers to the runtime call that answers nothing
         (the `"store", [v]` builtin arm); a same-named method with more
         arguments (the Surface's whole-word write) dispatches like any
         call and its answer still needs the drop. *)
      | Emo_ir.Builtin { name = "fence"; _ } -> code
      | Emo_ir.Method { name = "store"; args = [ _ ]; _ } -> code
      (* The canvas doors answer nothing, like println: a draw is the
         statement's whole effect. *)
      | Emo_ir.Runtime_impl { name; _ }
        when String.starts_with ~prefix:"canvas_" name ->
          code
      | _ -> code @ [ W.Drop ])
  | Emo_ir.Let { mutable_; name; init }
    when mutable_ && List.mem name env.captured ->
      (* A captured `var` lives in a cell: every execution of this site
         births the $vbox, the closures created here take the box, and
         reads and writes dereference it — the interpreter's fresh
         binding record per frame, shared with the closures born in it.
         The binding's slot holds the box, not the value. *)
      let idx = fresh_local env name W.Anyref in
      env.cells <- idx :: env.cells;
      expr_block env init @ [ W.Struct_new t_vbox; W.Local_set idx ]
  | Emo_ir.Let { mutable_ = _; name; init } ->
      (* Every value, a closure struct included, fits anyref; a dynamic
         call casts it to the struct type the arity calls for. *)
      let idx = fresh_local env name W.Anyref in
      expr_block env init @ [ W.Local_set idx ]
  | Emo_ir.Assign_var { name; value } -> (
      match List.assoc_opt name env.local_map with
      | Some idx when List.mem idx env.cells ->
          (* the write lands in the shared cell; the slot keeps the box *)
          let v = fresh_local env "__cellv" W.Anyref in
          expr_block env value
          @ [
              W.Local_set v;
              W.Local_get idx;
              W.Ref_cast t_vbox;
              W.Local_get v;
              W.Struct_set (t_vbox, 0);
            ]
      | Some idx -> expr_block env value @ [ W.Local_set idx ]
      | None -> failwith ("wasm: assignment to unbound " ^ name))
  | Emo_ir.Set_global_var { name; value } ->
      (* the store leaves nothing: the global.set consumes the value,
         the statement drops like an effect's *)
      expr_block env value @ [ W.Global_set (global_var_cell env name) ]
  | Emo_ir.Set_field { self_; name; value } -> (
      let struct_name =
        match self_.Emo_ir.ety with
        | Emo_check.StructType (c, _) | Emo_check.ClassType (c, _) -> (
            match
              List.find_opt
                (fun (cl : Emo_ir.struct_) -> String.equal cl.Emo_ir.cdisplay c)
                env.structs
            with
            | Some cl -> cl.Emo_ir.cname
            | None -> c)
        | _ -> (
            match env.current_struct with
            | Some c -> c
            | None -> failwith "wasm: field set without a known struct")
      in
      match
        ( List.assoc_opt struct_name env.struct_field,
          List.assoc_opt struct_name env.struct_type )
      with
      | Some fields, Some tidx -> (
          match List.assoc_opt name fields with
          | Some fidx ->
              expr_block env self_ @ [ W.Ref_cast tidx ] @ expr_block env value
              @ [ W.Struct_set (tidx, fidx) ]
          | None -> failwith ("wasm: unknown field " ^ struct_name ^ "." ^ name)
          )
      | _ -> failwith ("wasm: unknown struct " ^ struct_name))
  | Emo_ir.Assign_index { target; index; value } ->
      (* the array mutates in place; WasmGC's Array_set traps on an
         out-of-bounds index — the read's own loud end *)
      expr_block env target @ [ W.Ref_cast t_anyarray ] @ expr_block env index
      @ [ W.Ref_cast t_vint; W.Struct_get (t_vint, 0); W.I32_wrap_i64 ]
      @ expr_block env value @ [ W.Array_set t_anyarray ]
  | Emo_ir.If { cond; then_; else_ } ->
      let saved = env.depth in
      env.depth <- saved + 1;
      let t = stmts env then_ ~tail:false in
      let e = stmts env else_ ~tail:false in
      env.depth <- saved;
      truthy (expr_block env cond) @ [ W.If (W.Void, t, e) ]
  | Emo_ir.Case { scrutinee; branches; binding_msg } ->
      case env scrutinee branches ~tail binding_msg
  | Emo_ir.Receive { branches } -> receive env branches ~tail ~cps:env.cps_body
  | Emo_ir.Send { target; message } ->
      expr_block env target @ expr_block env message
      @ [ W.Call (rt "send"); W.Drop ]
  | Emo_ir.Raise x -> expr_block env x @ [ W.Call (rt "throw"); W.Unreachable ]
  | Emo_ir.Return_stmt x -> (
      match x.Emo_ir.desc with
      | Emo_ir.Call { func = g; args }
        when (g = env.fname || List.mem g env.cps_funcs)
             && List.mem_assoc g env.funcs ->
          let arg_code = List.concat_map (expr_block env) args in
          arg_code @ [ W.Return_call (List.assoc g env.funcs) ]
      | Emo_ir.Call_value { f; args } ->
          let struct_t, sig_t = closure_type env (List.length args) in
          let arg_code = List.concat_map (expr_block env) args in
          let f_code = expr_block env f in
          let cl = fresh_local env "__rc_cl" (W.RefNull struct_t) in
          arg_code @ f_code
          @ [
              W.Ref_cast struct_t;
              W.Local_tee cl;
              W.Struct_get (struct_t, 1);
              W.Local_get cl;
              W.Struct_get (struct_t, 0);
              W.Ref_cast sig_t;
              W.Return_call_ref sig_t;
            ]
      | _ -> expr_block env x @ if tail then [] else [ W.Return ])
  | Emo_ir.While { cond; body; _ } ->
      (* block $exit { loop $head { cond; i32.eqz; br_if $exit; body;
         br $head } } — continue branches to the head (the next test),
         break out of $exit, both the loop's own frames. *)
      let d = env.depth in
      let saved = env.loops in
      env.loops <- (d, d + 1) :: env.loops;
      env.depth <- d + 1;
      let cond_code = truthy (expr_block env cond) in
      env.depth <- d + 2;
      let body_code = stmts env body ~tail:false in
      env.depth <- d;
      env.loops <- saved;
      [
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  cond_code @ [ W.I32_eqz; W.Br_if 1 ] @ body_code @ [ W.Br 0 ]
                );
            ] );
      ]
  | Emo_ir.For { init; cond; post; body; _ } -> (
      (* block $exit { <init>; loop $head { cond; i32.eqz; br_if $exit;
         block $post { body } <post>; br $head } } — continue branches
         to $post, so it runs before the next test; break leaves
         $exit past the post, as it does on any exit. The header `var`
         is a fresh local, the existing discipline. *)
      match init with
      | Emo_ir.Let { mutable_ = true; name; init = init_expr } ->
          let d = env.depth in
          let saved = env.loops in
          let idx = fresh_local env name W.Anyref in
          let init_code = expr_block env init_expr @ [ W.Local_set idx ] in
          env.loops <- (d, d + 2) :: env.loops;
          env.depth <- d + 1;
          let cond_code = truthy (expr_block env cond) in
          env.depth <- d + 2;
          let post_code =
            match post with
            | Emo_ir.Assign_var { name = pn; value; _ } -> (
                match List.assoc_opt pn env.local_map with
                | Some pidx -> expr_block env value @ [ W.Local_set pidx ]
                | None -> failwith ("wasm: assignment to unbound " ^ pn))
            | _ -> failwith "wasm: this `for` post clause"
          in
          env.depth <- d + 3;
          let body_code = stmts env body ~tail:false in
          env.depth <- d;
          env.loops <- saved;
          [
            W.Block
              ( W.Void,
                init_code
                @ [
                    W.Loop
                      ( W.Void,
                        cond_code @ [ W.I32_eqz; W.Br_if 1 ]
                        @ [ W.Block (W.Void, body_code) ]
                        @ post_code @ [ W.Br 0 ] );
                  ] );
          ]
      | _ -> failwith "wasm: the `for` header binds a `var`")
  | Emo_ir.Break -> (
      match env.loops with
      | (exit_d, _) :: _ -> [ W.Br (env.depth - exit_d - 1) ]
      | [] -> failwith "wasm: `break` outside a loop")
  | Emo_ir.Continue -> (
      match env.loops with
      | (_, continue_d) :: _ -> [ W.Br (env.depth - continue_d - 1) ]
      | [] -> failwith "wasm: `continue` outside a loop")

and dispatch_branches env (s : W.instr list) (branches : Emo_ir.branch list)
    ~(tail : bool) (binding_msg : string option) : W.instr list =
  let blocktype = if tail then W.Result W.Anyref else W.Void in
  let saved_recv = List.assoc_opt "__is_recv" env.local_map in
  let recv_local = fresh_local env "__is_dispatch_r" W.Anyref in
  env.local_map <- ("__is_recv", recv_local) :: env.local_map;
  let rec build bs =
    match bs with
    | [] -> (
        match binding_msg with
        | Some msg ->
            param_bytes_lit (msg ^ ": the value is ")
            @ s
            @ [
                W.Call (rt "to_str");
                W.Ref_cast t_vstring;
                W.Struct_get (t_vstring, 0);
                W.Call (rt "strcat");
                W.Struct_new t_vstring;
                W.Call (rt "throw");
                W.Unreachable;
              ]
        | None ->
            string_const_boxed env "no case branch matched this value"
            @ [ W.Call (rt "throw"); W.Unreachable ])
    | b :: rest ->
        let saved = env.binders in
        env.binders <- pattern_bindings s b.Emo_ir.pattern @ saved;
        let test = pattern_test env s b.Emo_ir.pattern in
        let guard =
          match b.Emo_ir.guard with
          | Some g -> truthy (expr_block env g)
          | None -> []
        in
        let cond =
          match guard with [] -> test | _ -> test @ guard @ [ W.I32_and ]
        in
        let body =
          let saved = env.depth in
          env.depth <- saved + 1;
          let code =
            if tail then stmts_value env b.Emo_ir.body ~tail
            else stmts env b.Emo_ir.body ~tail
          in
          env.depth <- saved;
          code
        in
        env.binders <- saved;
        let no_match =
          let saved = env.depth in
          env.depth <- saved + 1;
          let nm = build rest in
          env.depth <- saved;
          nm
        in
        [ W.If_else (blocktype, cond, body, no_match) ]
  in
  let arms = build branches in
  match saved_recv with
  | Some l ->
      env.local_map <- ("__is_recv", l) :: env.local_map;
      arms
  | None ->
      env.local_map <- List.remove_assoc "__is_recv" env.local_map;
      arms

and case env scrutinee (branches : Emo_ir.branch list) ~(tail : bool)
    (binding_msg : string option) : W.instr list =
  let sname = Printf.sprintf "__s%d" env.fresh in
  env.fresh <- env.fresh + 1;
  let sidx = fresh_local env sname W.Anyref in
  (* the scrutinee's code is captured, not left in the rev buffer: it
     must sit directly before the case's local.set *)
  let scrutinee_code = expr_block env scrutinee in
  scrutinee_code @ [ W.Local_set sidx ]
  @ dispatch_branches env [ W.Local_get sidx ] branches ~tail binding_msg

(* The enclosing bindings a receive hands its handler: the newest
   binding per name, in binding order — the park packs them into a
   tuple and the handler unpacks them back by name. *)
and captured_bindings (env : env) :
    (string * W.instr list * bool * W.valtype) list =
  let rec pick seen = function
    | [] -> []
    | (n, i) :: rest ->
        if List.mem n seen then pick seen rest
        else
          let t = List.nth env.local_decls i in
          if t <> W.Anyref && t <> W.I64 && t <> W.F64 then
            pick (n :: seen) rest
          else
            (n, [ W.Local_get i ], List.mem i env.cells, t)
            :: pick (n :: seen) rest
  in
  let rec pick_binders seen = function
    | [] -> []
    | (n, instrs) :: rest ->
        if List.mem n seen then pick_binders seen rest
        else (n, instrs, false, W.Anyref) :: pick_binders (n :: seen) rest
  in
  let bs = pick_binders [] env.binders in
  let bnames = List.map (fun (n, _, _, _) -> n) bs in
  bs @ pick bnames env.local_map

and receive env (branches : Emo_ir.branch list) ~(tail : bool) ~(cps : bool) :
    W.instr list =
  if (not cps) && not tail then
    raise
      (Emo_ir.Lower_error
         "wasm: a receive must be the last statement of its body");
  let caps = captured_bindings env in
  let handler_idx, matcher_idx = emit_receive_handlers env caps branches in
  let msg = fresh_local env "__recv_msg" W.Anyref in
  let args = fresh_local env "__recv_args" W.Anyref in
  let pack_args =
    List.concat_map
      (fun (_, load, _, t) ->
        match t with
        | W.I64 -> load @ [ W.Struct_new t_vint ]
        | W.F64 -> load @ [ W.Struct_new t_vfloat ]
        | _ -> load)
      caps
    @ [
        W.Array_new_fixed (t_anyarray, List.length caps); W.Struct_new t_vtuple;
      ]
  in
  let park_code =
    [
      W.Ref_func handler_idx;
      W.Ref_func matcher_idx;
      W.Struct_new t_vfun2;
      W.Local_get args;
      W.Call (rt "park");
      W.Drop;
    ]
  in
  let dispatch = dispatch_receive env [ W.Local_get msg ] branches in
  pack_args
  @ [
      W.Local_set args;
      W.Ref_func matcher_idx;
      W.Local_get args;
      W.Call (rt "recv_find");
      W.Local_set msg;
      W.Local_get msg;
      W.Ref_is_null;
      W.If (W.Void, park_code, dispatch);
      (* a trailing receive falls off as the Void value — branch
         returns left through `return` above; a mid-body one drops it *)
      W.I32_const 0;
      W.I64_const 0L;
      W.Struct_new t_vvoid;
    ]
  @ if tail then [] else [ W.Drop ]

and emit_receive_hidden env
    (caps : (string * W.instr list * bool * W.valtype) list)
    ~(captured : string list) (build : unit -> W.instr list) : int =
  let fidx = env.nfuncs in
  env.nfuncs <- env.nfuncs + 1;
  let saved_rev = env.rev in
  let saved_locals = env.local_decls in
  let saved_map = env.local_map in
  let saved_binders = env.binders in
  let saved_fname = env.fname in
  let saved_cc = env.current_struct in
  let saved_cells = env.cells in
  let saved_captured = env.captured in
  env.rev <- [];
  env.local_decls <- [ W.Anyref; W.Anyref ];
  env.local_map <- [ ("__recv_msg", 0); ("__recv_args", 1) ];
  env.cells <- [];
  env.captured <- captured;
  env.binders <- [];
  env.fname <- Printf.sprintf "__recv_%d" fidx;
  env.current_struct <- None;
  let unpacked =
    List.concat_map
      (fun (k, (n, _, is_cell, t)) ->
        let slot = fresh_local env (n ^ "__box") W.Anyref in
        let head =
          [
            W.Local_get 1;
            W.Ref_cast t_vtuple;
            W.Struct_get (t_vtuple, 0);
            W.I32_const k;
            W.Array_get t_anyarray;
            W.Local_set slot;
          ]
        in
        if is_cell then (
          env.cells <- slot :: env.cells;
          env.local_map <- (n, slot) :: env.local_map;
          head)
        else
          let bind t =
            match t with
            | W.I64 ->
                head
                @ [
                    W.Local_get slot;
                    W.Ref_cast t_vint;
                    W.Struct_get (t_vint, 0);
                    W.Local_set (fresh_local env n W.I64);
                  ]
            | W.F64 ->
                head
                @ [
                    W.Local_get slot;
                    W.Ref_cast t_vfloat;
                    W.Struct_get (t_vfloat, 0);
                    W.Local_set (fresh_local env n W.F64);
                  ]
            | _ ->
                head
                @ [ W.Local_get slot; W.Local_set (fresh_local env n W.Anyref) ]
          in
          bind t)
      (List.mapi (fun k x -> (k, x)) caps)
  in
  let body = unpacked @ build () in
  env.hidden <-
    ( fidx,
      {
        W.ftype_idx = t_numop;
        (* local_decls opens with one entry per parameter; only the rest
           are declared locals — the head entries are the params' own
           slots, the convention every other emit point slices by *)
        flocals =
          List.map
            (fun t -> (1, t))
            (List.filteri (fun i _ -> i >= 2) env.local_decls);
        fbody = body;
      } )
    :: env.hidden;
  env.rev <- saved_rev;
  env.local_decls <- saved_locals;
  env.local_map <- saved_map;
  env.binders <- saved_binders;
  env.fname <- saved_fname;
  env.current_struct <- saved_cc;
  env.cells <- saved_cells;
  env.captured <- saved_captured;
  fidx

and emit_receive_handlers env
    (caps : (string * W.instr list * bool * W.valtype) list)
    (branches : Emo_ir.branch list) : int * int =
  let bodies =
    List.concat_map (fun (b : Emo_ir.branch) -> b.Emo_ir.body) branches
  in
  let handler =
    emit_receive_hidden env caps ~captured:(captured_names bodies) (fun () ->
        dispatch_receive env [ W.Local_get 0 ] branches @ [ W.Ref_null_any ])
  in
  let matcher =
    emit_receive_hidden env caps ~captured:[] (fun () ->
        let s = [ W.Local_get 0 ] in
        let rec chain i bs =
          match bs with
          | [] -> [ W.Ref_null_any ]
          | b :: rest ->
              let saved_b = env.binders in
              env.binders <- pattern_bindings s b.Emo_ir.pattern @ saved_b;
              let test = pattern_test env s b.Emo_ir.pattern in
              let guard =
                match b.Emo_ir.guard with
                | Some g -> truthy (expr_block env g)
                | None -> []
              in
              let cond =
                match guard with
                | [] -> test
                | _ -> test @ guard @ [ W.I32_and ]
              in
              env.binders <- saved_b;
              let next = chain (i + 1) rest in
              [
                W.If_else
                  ( W.Result W.Anyref,
                    cond,
                    [ W.I64_const (Int64.of_int i); W.Struct_new t_vint ],
                    next );
              ]
        in
        chain 0 branches)
  in
  (handler, matcher)

and dispatch_receive env (msg : W.instr list) (branches : Emo_ir.branch list) :
    W.instr list =
  (* The matcher already chose the branch; recv_idx reads its index off
     the process and the switch runs only the branch's body, with the
     pattern bindings projected from the message — the guards are not
     re-evaluated. *)
  let idx = fresh_local env "__recv_idx" W.I32 in
  let rec chain i bs =
    match bs with
    | [] -> [ W.Unreachable ]
    | b :: rest ->
        let saved_b = env.binders in
        env.binders <- pattern_bindings msg b.Emo_ir.pattern @ saved_b;
        let saved_d = env.depth in
        env.depth <- saved_d + 1;
        let body = stmts env b.Emo_ir.body ~tail:false in
        env.depth <- saved_d;
        env.binders <- saved_b;
        let cond = [ W.Local_get idx; W.I32_const i; W.I32_eq ] in
        let next =
          let saved_d = env.depth in
          env.depth <- saved_d + 1;
          let nm = chain (i + 1) rest in
          env.depth <- saved_d;
          nm
        in
        [ W.If_else (W.Void, cond, body, next) ]
  in
  [ W.Call (rt "recv_idx"); W.Local_set idx ] @ chain 0 branches

and pattern_test env (s : W.instr list) (p : Emo_ast.pattern) : W.instr list =
  (* [s] re-reads the scrutinee; it goes inside every cond and arm —
     the if's frames cannot see values pushed before them *)
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_binding _ -> [ W.I32_const 1 ]
  | Ast.Pattern_literal (L_int n) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vint ],
            s
            @ [
                W.Ref_cast t_vint;
                W.Struct_get (t_vint, 0);
                W.I64_const n;
                W.I64_eq;
              ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Pattern_literal (L_byte n) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vbyte ],
            s
            @ [
                W.Ref_cast t_vbyte;
                W.Struct_get (t_vbyte, 0);
                W.I64_const (Int64.of_int n);
                W.I64_eq;
              ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Pattern_literal (L_string str) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vstring ],
            s
            @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
            @ string_const_bytes env str
            @ [ W.Call (rt "str_eq") ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Pattern_literal (L_bool b) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vbool ],
            s
            @ [
                W.Ref_cast t_vbool;
                W.Struct_get (t_vbool, 0);
                W.I32_const (if b then 1 else 0);
                W.I32_eq;
              ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Pattern_literal (L_float f) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vfloat ],
            s
            @ [
                W.Ref_cast t_vfloat;
                W.Struct_get (t_vfloat, 0);
                W.F64_const f;
                W.F64_eq;
              ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Pattern_literal (L_char c) ->
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vchar ],
            s
            @ [
                W.Ref_cast t_vchar;
                W.Struct_get (t_vchar, 0);
                W.I32_const c;
                W.I32_eq;
              ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Enum_member (t, m) ->
      let bytes_of = string_const_bytes env in
      let field_cmp (f : int) =
        s
        @ [
            W.Ref_cast t_venum;
            W.Struct_get (t_venum, f);
            W.Ref_cast t_vstring;
            W.Struct_get (t_vstring, 0);
          ]
        @ bytes_of (if f = 0 then t else m)
        @ [ W.Call (rt "str_eq") ]
      in
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_venum ],
            [
              W.If_else
                (W.Result W.I32, field_cmp 0, field_cmp 1, [ W.I32_const 0 ]);
            ],
            [ W.I32_const 0 ] );
      ]
  | Ast.Enum_member_shorthand _ ->
      failwith "an enum member shorthand reached wasm unresolved"
  | Ast.Tuple_pattern ps ->
      (* every element must match: one sub-test per position, ANDed —
         each sub-test re-reads the element from the scrutinee, so the
         if's arms never touch the caller's stack *)
      let elem i =
        s
        @ [
            W.Ref_cast t_vtuple;
            W.Struct_get (t_vtuple, 0);
            W.I32_const i;
            W.Array_get t_anyarray;
          ]
      in
      let sub_tests =
        List.mapi (fun i sub -> pattern_test env (elem i) sub) ps
      in
      let rec fold_and = function
        | [] -> [ W.I32_const 1 ]
        | [ x ] -> x
        | x :: rest -> x @ fold_and rest @ [ W.I32_and ]
      in
      [
        W.If_else
          ( W.Result W.I32,
            s @ [ W.Ref_test t_vtuple ],
            fold_and sub_tests,
            [ W.I32_const 0 ] );
      ]

and string_const_boxed env (s : string) : W.instr list =
  (* the pooled $vstring itself, as returned instructions *)
  let before = env.rev in
  string_const env s;
  let code = List.rev (List.drop (List.length before) env.rev) in
  env.rev <- before;
  code

and string_const_bytes env (s : string) : W.instr list =
  (* the pool global holds a boxed $vstring; unwrap it to its bytes *)
  let before = env.rev in
  string_const env s;
  let code = List.rev (List.drop (List.length before) env.rev) in
  env.rev <- before;
  code @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]

and pattern_bindings (s : W.instr list) (p : Emo_ast.pattern) :
    (string * W.instr list) list =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding name -> [ (name, s) ]
  | Ast.Tuple_pattern ps ->
      List.concat_map
        (fun (i, sub) ->
          pattern_bindings
            (s
            @ [
                W.Ref_cast t_vtuple;
                W.Struct_get (t_vtuple, 0);
                W.I32_const i;
                W.Array_get t_anyarray;
              ])
            sub)
        (List.mapi (fun i sub -> (i, sub)) ps)
  | _ -> []

(* ---- Function emission ---- *)

let emit_func env (f : Emo_ir.func) : W.func_type =
  env.rev <- [];
  env.local_decls <- List.map (fun _ -> W.Anyref) f.Emo_ir.fparams;
  env.local_map <- List.mapi (fun i (n, _) -> (n, i)) f.Emo_ir.fparams;
  env.cells <- [];
  env.captured <- captured_names f.Emo_ir.fbody;
  env.cps_body <- List.mem f.Emo_ir.fname env.cps_funcs;
  env.binders <- [];
  env.fname <- f.Emo_ir.fname;
  (* A struct member's mangled name opens with the struct's cname; field
     reads inside fall back to it. *)
  let owner =
    match
      List.find_opt
        (fun c ->
          String.starts_with ~prefix:(c.Emo_ir.cname ^ "__") f.Emo_ir.fname)
        env.structs
    with
    | Some c -> Some c.Emo_ir.cname
    | None -> None
  in
  env.current_struct <- owner;
  if f.Emo_ir.fparams = [] && List.mem f.Emo_ir.fname env.consts then
    (* A const thunk: the done flag picks between running the
       initializer once into the value global and returning it — every
       read after the first returns the same value, so an allocating
       initializer keeps its identity. No Emo value is ever null, so
       the null default is never observable. *)
    let done_i, val_i = memo_cell env f.Emo_ir.fname in
    let init = stmts_value env f.Emo_ir.fbody ~tail:true in
    {
      W.ftype_idx = type_idx env (W.FuncT ([], [ W.Anyref ]));
      flocals = List.map (fun t -> (1, t)) env.local_decls;
      fbody =
        [
          W.Global_get done_i;
          W.I32_eqz;
          W.If
            ( W.Result W.Anyref,
              init
              @ [
                  W.Global_set val_i;
                  W.I32_const 1;
                  W.Global_set done_i;
                  W.Global_get val_i;
                ],
              [ W.Global_get val_i ] );
        ];
    }
  else
    let body =
      stmts_value env
        (Emo_ir.check_params_stmt f.Emo_ir.fchecks f.Emo_ir.fbody)
        ~tail:true
    in
    let param_types = List.map (fun _ -> W.Anyref) f.Emo_ir.fparams in
    (* local_decls opens with one entry per parameter; only the rest are
       declared locals *)
    let nparams = List.length f.Emo_ir.fparams in
    let scratches = List.filteri (fun i _ -> i >= nparams) env.local_decls in
    {
      W.ftype_idx = type_idx env (W.FuncT (param_types, [ W.Anyref ]));
      flocals = List.map (fun t -> (1, t)) scratches;
      fbody = body;
    }

(* ---- Classes ----

   One struct type per struct: fields anyref and mutable, in
   init-assignment order (the IR's only field order). Methods are
   program functions whose first parameter is self; the constructor
   factory null-fills the struct and runs init with self bound. *)

let struct_fields (c : Emo_ir.struct_) : string list =
  match c.Emo_ir.cinit with
  | None -> []
  | Some init ->
      List.filter_map
        (fun (s : Emo_ir.stmt) ->
          match s with Emo_ir.Set_field { name; _ } -> Some name | _ -> None)
        init.Emo_ir.fbody

(* The dummy-field count that makes a struct's struct shape unique:
   WasmGC canonicalizes identically-shaped struct types into one, so
   layout-equal structs would share an RTT and ref.test could not tell
   them apart. The total field count is fixed at
   (ordinal + 1) * (max_fields + 1) + 2, which is strictly increasing
   in the ordinal — so no two structs collide, whatever their real
   field counts. The +2 keeps every struct at three fields or more,
   clear of the two all-anyref runtime shapes ($vbox's one field and
   $cons's two) that a padding-free layout would otherwise merge
   with. Dummies sit after the real fields, so field indices are
   untouched. *)
let struct_pad (max_fields : int) (ordinal : int) (c : Emo_ir.struct_) : int =
  ((ordinal + 1) * (max_fields + 1)) + 2 - List.length (struct_fields c)

let emit_struct_decls env (c : Emo_ir.struct_) ~(pad : int) : unit =
  let fields = struct_fields c in
  (* Distinct shape per struct: the real fields, then [pad] dummies. *)
  let tidx = env.ntypes in
  env.types <-
    W.StructT
      (List.map (fun _ -> (W.Anyref, true)) fields
      @ List.map (fun _ -> (W.Anyref, true)) (List.init pad Fun.id))
    :: env.types;
  env.ntypes <- tidx + 1;
  env.struct_type <- (c.Emo_ir.cname, tidx) :: env.struct_type;
  env.struct_field <-
    (c.Emo_ir.cname, List.mapi (fun i n -> (n, i)) fields) :: env.struct_field

let emit_ctor_factory env (c : Emo_ir.struct_) ~(pad : int) : W.func_type =
  let fields = struct_fields c in
  let tidx = List.assoc c.Emo_ir.cname env.struct_type in
  let params =
    match c.Emo_ir.cinit with
    | Some init -> (
        match init.Emo_ir.fparams with _ :: rest -> rest | [] -> [])
    | None -> []
  in
  env.rev <- [];
  env.local_decls <- List.map (fun _ -> W.Anyref) params;
  env.local_map <- List.mapi (fun i (n, _) -> (n, i)) params;
  env.cells <- [];
  env.captured <-
    (match c.Emo_ir.cinit with
    | Some init -> captured_names init.Emo_ir.fbody
    | None -> []);
  env.binders <- [];
  env.fname <- c.Emo_ir.cname ^ "__new";
  env.current_struct <- Some c.Emo_ir.cname;
  let self_local = fresh_local env "self" W.Anyref in
  let body =
    List.concat_map
      (fun _ -> [ W.Ref_null_any ])
      (List.init (pad + List.length fields) Fun.id)
    @ [ W.Struct_new tidx; W.Local_set self_local ]
    @ (match c.Emo_ir.cinit with
      | Some init ->
          stmts env
            (Emo_ir.check_params_stmt init.Emo_ir.fchecks init.Emo_ir.fbody)
            ~tail:false
      | None -> [])
    @ [ W.Local_get self_local ]
  in
  {
    W.ftype_idx =
      type_idx env (W.FuncT (List.map (fun _ -> W.Anyref) params, [ W.Anyref ]));
    flocals =
      List.map
        (fun t -> (1, t))
        (List.filteri (fun i _ -> i >= List.length params) env.local_decls);
    fbody = body;
  }

(* ---- Runtime function bodies ----

   to_str dispatches on the value's runtime type; each primitive shape
   renders into linear memory or fixed bytes, then boxes. Instances
   reach their __str through method_call before to_str runs, so the
   fallthrough aborts with a host-side message. *)

(* The wasi mode's float branch calls the guest-side formatter (a
   defined runtime function, rt "float_str") instead of the host import;
   this rung it refuses, the honest door until the %g port lands. *)
let rt_to_str () : W.func_type =
  let float_code =
    if !wasi_mode then [ W.Call (rt "float_str"); W.Struct_new t_vstring ]
    else
      [
        W.Call i_float_str; W.Call (rt "bytes_from_mem"); W.Struct_new t_vstring;
      ]
  in
  (* One If_else per shape: test -> produce a $vstring, else continue.
     The chain is built inside-out: the innermost else is the
     instance fallthrough. *)
  let branch test produce cont =
    W.If_else (W.Result W.Anyref, test, produce, cont)
  in
  let test_of t = [ W.Local_get 0; W.Ref_test t ] in
  (* An enum renders its member alone — the interpreter's rule. Field 1
     of a $venum is the member $vstring; field 0 carries the enum's
     name, which no printed form includes. *)
  let innermost =
    branch (test_of t_venum)
      [
        W.Local_get 0;
        W.Ref_cast t_venum;
        W.Struct_get (t_venum, 1);
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
        W.Struct_new t_vstring;
      ]
      [ W.Local_get 0; W.Call (rt "instance_str") ]
  in
  let box_branch =
    branch (test_of t_vbox)
      [
        W.I32_const 60;
        W.I32_const 98;
        W.I32_const 111;
        W.I32_const 120;
        W.I32_const 62;
        W.Array_new_fixed (t_bytes, 5);
        W.Struct_new t_vstring;
      ]
      [ innermost ]
  in
  let pid_branch =
    branch (test_of t_vpid)
      [
        W.I32_const 60;
        W.I32_const 112;
        W.I32_const 105;
        W.I32_const 100;
        W.I32_const 32;
        W.Array_new_fixed (t_bytes, 5);
        W.Local_get 0;
        W.Ref_cast t_vpid;
        W.Struct_get (t_vpid, 0);
        W.I64_extend_i32_u;
        W.Call (rt "int_str");
        W.Call (rt "strcat");
        W.I32_const 62;
        W.Array_new_fixed (t_bytes, 1);
        W.Call (rt "strcat");
        W.Struct_new t_vstring;
      ]
      [ box_branch ]
  in
  let byte_branch =
    branch (test_of t_vbyte)
      [
        W.Local_get 0;
        W.Ref_cast t_vbyte;
        W.Struct_get (t_vbyte, 0);
        W.Call (rt "int_str");
        W.Struct_new t_vstring;
      ]
      [ pid_branch ]
  in
  let atomic_branch =
    branch (test_of t_vatomic)
      [
        W.I32_const 60;
        W.I32_const 97;
        W.I32_const 116;
        W.I32_const 111;
        W.I32_const 109;
        W.I32_const 105;
        W.I32_const 99;
        W.I32_const 62;
        W.Array_new_fixed (t_bytes, 8);
        W.Struct_new t_vstring;
      ]
      [ byte_branch ]
  in
  let char_branch =
    branch (test_of t_vchar)
      [
        W.Local_get 0;
        W.Ref_cast t_vchar;
        W.Struct_get (t_vchar, 0);
        W.Call (rt "char_str");
        W.Struct_new t_vstring;
      ]
      [ atomic_branch ]
  in
  let bool_branch =
    branch (test_of t_vbool)
      [
        W.Local_get 0;
        W.Ref_cast t_vbool;
        W.Struct_get (t_vbool, 0);
        W.Call (rt "bool_str");
        W.Struct_new t_vstring;
      ]
      [ char_branch ]
  in
  let float_branch =
    branch (test_of t_vfloat)
      ([ W.Local_get 0; W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ]
      @ float_code)
      [ bool_branch ]
  in
  let int_branch =
    branch (test_of t_vint)
      [
        W.Local_get 0;
        W.Ref_cast t_vint;
        W.Struct_get (t_vint, 0);
        W.Call (rt "int_str");
        W.Struct_new t_vstring;
      ]
      [ float_branch ]
  in
  let string_branch =
    branch (test_of t_vstring)
      [
        W.Local_get 0;
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
        W.Struct_new t_vstring;
      ]
      [ int_branch ]
  in
  let list_branch =
    branch (test_of t_vlist)
      [ W.Local_get 0; W.Call (rt "list_str") ]
      [ string_branch ]
  in
  let bytes_branch =
    branch (test_of t_vbytes)
      [ W.Local_get 0; W.Call (rt "bytes_str") ]
      [ list_branch ]
  in
  let builder_branch =
    branch (test_of t_vbuilder)
      [ W.Local_get 0; W.Call (rt "builder_str") ]
      [ bytes_branch ]
  in
  let map_branch =
    branch (test_of t_vmap)
      [ W.Local_get 0; W.Call (rt "map_str") ]
      [ builder_branch ]
  in
  let array_branch =
    branch (test_of t_anyarray)
      [ W.Local_get 0; W.Call (rt "array_str") ]
      [ map_branch ]
  in
  let tuple_branch =
    branch (test_of t_vtuple)
      [ W.Local_get 0; W.Call (rt "tuple_str") ]
      [ array_branch ]
  in
  let void_branch =
    branch (test_of t_vvoid)
      [
        W.I32_const 118;
        W.I32_const 111;
        W.I32_const 105;
        W.I32_const 100;
        W.Array_new_fixed (t_bytes, 4);
        W.Struct_new t_vstring;
      ]
      [ tuple_branch ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      [
        branch (test_of t_venum)
          [ W.Local_get 0; W.Ref_cast t_venum; W.Struct_get (t_venum, 1) ]
          [ void_branch ];
      ];
  }

(* int_str(n i64) -> (ref null $bytes): digits LSB-first into the
   scratch area at 60000, then reversed. Locals: 1 array, 2 len, 3
   neg, 4 digit/i.

   The digits come off with the unsigned operators: INT64_MIN negated
   is still INT64_MIN as a bit pattern, which as an unsigned value is
   exactly its magnitude 2^63, so the signed forms would divide by a
   negative and only yield one digit. *)
let rt_int_str () : W.func_type =
  let scratch = 60000 in
  {
    W.ftype_idx = t_int_str;
    flocals = [ (1, W.RefNull t_bytes); (1, W.I32); (1, W.I32); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.I64_const 0L;
        W.I64_lt_s;
        W.Local_set 3;
        W.Local_get 3;
        W.If
          ( W.Void,
            [ W.I64_const 0L; W.Local_get 0; W.I64_sub; W.Local_set 0 ],
            [] );
        W.I32_const 0;
        W.Local_set 2;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 0;
                    W.I64_const 10L;
                    W.I64_rem_u;
                    W.I32_wrap_i64;
                    W.I32_const 48;
                    W.I32_add;
                    W.Local_set 4;
                    W.I32_const scratch;
                    W.Local_get 2;
                    W.I32_add;
                    W.Local_get 4;
                    W.I32_store8;
                    W.Local_get 0;
                    W.I64_const 10L;
                    W.I64_div_u;
                    W.Local_set 0;
                    W.Local_get 2;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 2;
                    W.Local_get 0;
                    W.I64_eqz;
                    W.Br_if 1;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
        W.Local_get 3;
        W.I32_add;
        W.Array_new_default t_bytes;
        W.Local_set 1;
        W.Local_get 3;
        W.If
          ( W.Void,
            [
              W.Local_get 1; W.I32_const 0; W.I32_const 45; W.Array_set t_bytes;
            ],
            [] );
        W.I32_const 0;
        W.Local_set 4;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 2;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 4;
                    W.Local_get 3;
                    W.I32_add;
                    W.I32_const scratch;
                    W.Local_get 2;
                    W.I32_const 1;
                    W.I32_sub;
                    W.Local_get 4;
                    W.I32_sub;
                    W.I32_add;
                    W.I32_load8_u;
                    W.Array_set t_bytes;
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 4;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 1;
      ];
  }

(* bool_str(b i32) -> (ref null $bytes). *)
let rt_bool_str () : W.func_type =
  {
    W.ftype_idx = t_bool_str;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result (W.RefNull t_bytes),
            [ W.Local_get 0 ],
            [
              W.I32_const 116;
              W.I32_const 114;
              W.I32_const 117;
              W.I32_const 101;
              W.Array_new_fixed (t_bytes, 4);
            ],
            [
              W.I32_const 102;
              W.I32_const 97;
              W.I32_const 108;
              W.I32_const 115;
              W.I32_const 101;
              W.Array_new_fixed (t_bytes, 5);
            ] );
      ];
  }

(* char_str(c i32) -> (ref null $bytes): one byte. *)
(* char_str(v) -> bytes: one code point's UTF-8 bytes, 1..4 long. *)
let rt_char_str () : W.func_type =
  let out = 2 in
  let byte idx value =
    [ W.Local_get out; W.I32_const idx ] @ value @ [ W.Array_set t_bytes ]
  in
  let high shift mask base =
    [ W.Local_get 0; W.I32_const shift; W.I32_shr_u ]
    @ (if mask >= 0 then [ W.I32_const mask; W.I32_and ] else [])
    @ [ W.I32_const base; W.I32_or ]
  in
  let low base =
    [ W.Local_get 0; W.I32_const 0x3F; W.I32_and; W.I32_const base; W.I32_or ]
  in
  let n_code =
    [
      W.If_else
        ( W.Result W.I32,
          [ W.Local_get 0; W.I32_const 0x80; W.I32_lt_s ],
          [ W.I32_const 1 ],
          [
            W.If_else
              ( W.Result W.I32,
                [ W.Local_get 0; W.I32_const 0x800; W.I32_lt_s ],
                [ W.I32_const 2 ],
                [
                  W.If_else
                    ( W.Result W.I32,
                      [ W.Local_get 0; W.I32_const 0x10000; W.I32_lt_s ],
                      [ W.I32_const 3 ],
                      [ W.I32_const 4 ] );
                ] );
          ] );
    ]
  in
  let write =
    [
      W.Local_get 0;
      W.I32_const 0x80;
      W.I32_lt_s;
      W.If
        ( W.Void,
          byte 0 [ W.Local_get 0 ],
          [
            W.Local_get 0;
            W.I32_const 0x800;
            W.I32_lt_s;
            W.If
              ( W.Void,
                byte 0 (high 6 (-1) 0xC0) @ byte 1 (low 0x80),
                [
                  W.Local_get 0;
                  W.I32_const 0x10000;
                  W.I32_lt_s;
                  W.If
                    ( W.Void,
                      byte 0 (high 12 (-1) 0xE0)
                      @ byte 1 (high 6 0x3F 0x80)
                      @ byte 2 (low 0x80),
                      byte 0 (high 18 (-1) 0xF0)
                      @ byte 1 (high 12 0x3F 0x80)
                      @ byte 2 (high 6 0x3F 0x80)
                      @ byte 3 (low 0x80) );
                ] );
          ] );
    ]
  in
  {
    W.ftype_idx = t_char_str;
    flocals = [ (1, W.I32); (1, W.RefNull t_bytes) ];
    fbody =
      n_code
      @ [
          W.Local_set 1;
          W.Local_get 1;
          W.Array_new_default t_bytes;
          W.Local_set out;
        ]
      @ write @ [ W.Local_get out ];
  }

(* ---- The --wasi stream cycles ----

   The stdout/stderr path runs the probe's validated protocol: new,
   hand the readable end to write-via-stream, write through the
   writable end, drop the writable end (the EOF), drop the future —
   and never drop the readable end, whose ownership transferred into
   the call. Each println is one complete cycle, so a later println's
   bytes cannot interleave with an earlier one's. *)

(* instance_str(v) -> aborts: instances reach their __str through
   method_call; an unhandled shape here is a host-visible trap. *)
let rt_instance_str () : W.func_type =
  if !wasi_mode then
    {
      W.ftype_idx = t_sig1;
      flocals = [ (1, W.I64); (3, W.I32); (1, W.RefNull t_bytes) ];
      fbody =
        [
          W.I32_const 105;
          W.I32_const 110;
          W.I32_const 115;
          W.I32_const 116;
          W.Array_new_fixed (t_bytes, 4);
          W.Local_set 5;
          W.Call i_s_new;
          W.Local_set 1;
        ]
        @ wasi_cycle_instrs ~base:1 ~wvs:i_wvs_err
            ~ptr:[ W.Local_get 5; W.Call (rt "write_bytes") ]
            ~len:[ W.Local_get 5; W.Array_len t_bytes ]
            ~exit_after:true;
    }
  else
    {
      W.ftype_idx = t_sig1;
      flocals = [];
      fbody =
        [
          (* scratch marker "inst" at 61000 *)
          W.I32_const 61000;
          W.I32_const 105;
          W.I32_store8;
          W.I32_const 61001;
          W.I32_const 110;
          W.I32_store8;
          W.I32_const 61002;
          W.I32_const 115;
          W.I32_store8;
          W.I32_const 61003;
          W.I32_const 116;
          W.I32_store8;
          W.I32_const 61000;
          W.I32_const 4;
          W.Call i_abort;
          W.Unreachable;
        ];
    }

(* instance_str(v) over a whole program: every instance renders as its
   structure dump, the interpreter's rule; a struct's own `to_string`
   answers only an explicit call. One ref.test per struct; the fixed
   runtime's abort body stays as the fallthrough for a value no struct
   claims. Filled in at assembly, when the struct types and the string
   pool are live. *)
let generated_instance_str (env : env) (program : Emo_ir.program) : W.func_type
    =
  (* the dispatch arms' accumulator rides local 6 in the wasi mode —
     the inlined fallthrough body owns locals 1-5 (local 1 is its
     packed stream handle) *)
  let acc = if !wasi_mode then 6 else 1 in
  let cycle_array_global =
    1 + (2 * List.length env.consts) + List.length env.gvars
  in
  let cycle_depth_global = cycle_array_global + 1 in
  let i_local = if !wasi_mode then 7 else 2 in
  let found_local = i_local + 1 in
  let result_local = i_local + 2 in
  let cat str =
    (* [str] onto the accumulator, as $bytes for strcat *)
    capturing env (fun () -> string_const env str)
    @ [ W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
  in
  let guarded (tidx : int) (render : W.instr list) : W.instr list =
    let render_result =
      [
        W.Global_get cycle_array_global;
        W.Ref_cast t_anyarray;
        W.Global_get cycle_depth_global;
        W.Local_get 0;
        W.Array_set t_anyarray;
        W.Global_get cycle_depth_global;
        W.I32_const 1;
        W.I32_add;
        W.Global_set cycle_depth_global;
      ]
      @ render
      @ [
          W.Local_set result_local;
          W.Global_get cycle_depth_global;
          W.I32_const 1;
          W.I32_sub;
          W.Global_set cycle_depth_global;
          W.Local_get result_local;
        ]
    in
    [
      W.Global_get cycle_array_global;
      W.Ref_is_null;
      W.If
        ( W.Void,
          [
            W.I32_const 1024;
            W.Array_new_default t_anyarray;
            W.Global_set cycle_array_global;
          ],
          [] );
      W.I32_const 0;
      W.Local_set i_local;
      W.I32_const 0;
      W.Local_set found_local;
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [
                  W.Local_get i_local;
                  W.Global_get cycle_depth_global;
                  W.I32_ge;
                  W.Br_if 1;
                  W.Global_get cycle_array_global;
                  W.Ref_cast t_anyarray;
                  W.Local_get i_local;
                  W.Array_get t_anyarray;
                  W.Ref_is_null;
                  W.If
                    ( W.Void,
                      [],
                      [
                        W.Global_get cycle_array_global;
                        W.Ref_cast t_anyarray;
                        W.Local_get i_local;
                        W.Array_get t_anyarray;
                        W.Ref_test tidx;
                        W.If
                          ( W.Void,
                            [
                              W.Global_get cycle_array_global;
                              W.Ref_cast t_anyarray;
                              W.Local_get i_local;
                              W.Array_get t_anyarray;
                              W.Ref_cast tidx;
                              W.Local_get 0;
                              W.Ref_cast tidx;
                              W.Ref_eq;
                              W.If
                                ( W.Void,
                                  [ W.I32_const 1; W.Local_set found_local ],
                                  [] );
                            ],
                            [] );
                      ] );
                  W.Local_get i_local;
                  W.I32_const 1;
                  W.I32_add;
                  W.Local_set i_local;
                  W.Br 0;
                ] );
          ] );
      W.If_else
        ( W.Result W.Anyref,
          [ W.Local_get found_local ],
          string_const_code env "<cycle>",
          render_result );
    ]
  in
  let arms =
    List.filter_map
      (fun (c : Emo_ir.struct_) ->
        match List.assoc_opt c.Emo_ir.cname env.struct_type with
        | None -> None
        | Some tidx ->
            (* "#Display(f: dbg, ...)" — fields through the debug form:
               strings quoted, everything else to_str. Every literal
               rides the string pool; bytes_const would need its own
               scratch local. A struct's own `to_string` answers only an
               explicit call, never this rendering. *)
            let fields =
              match List.assoc_opt c.Emo_ir.cname env.struct_field with
              | Some fs -> fs
              | None -> []
            in
            let open_ =
              cat
                ((if List.mem c.Emo_ir.cname env.class_names then "" else "#")
                ^ entry_bare c.Emo_ir.cdisplay
                ^ "(")
            in
            let body =
              List.concat_map
                (fun (i, (fname, fidx)) ->
                  (if i > 0 then
                     (W.Local_get acc :: cat ", ")
                     @ [ W.Call (rt "strcat"); W.Local_set acc ]
                   else [])
                  @ (W.Local_get acc :: cat fname)
                  @ [ W.Call (rt "strcat"); W.Local_set acc ]
                  @ (W.Local_get acc :: cat ": ")
                  @ [ W.Call (rt "strcat"); W.Local_set acc ]
                  @ [
                      W.Local_get acc;
                      W.Local_get 0;
                      W.Ref_cast tidx;
                      W.Struct_get (tidx, fidx);
                      W.Call (rt "map_dbg");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set acc;
                    ])
                (List.mapi (fun i f -> (i, f)) fields)
            in
            let close =
              (W.Local_get acc :: cat ")")
              @ [ W.Call (rt "strcat"); W.Struct_new t_vstring ]
            in
            Some
              (tidx, guarded tidx (open_ @ [ W.Local_set acc ] @ body @ close)))
      (program.Emo_ir.pstructs @ program.Emo_ir.pclasses)
  in
  let rec chain = function
    | [] -> (rt_instance_str ()).W.fbody
    | (tidx, arm) :: rest ->
        [
          W.If_else
            ( W.Result W.Anyref,
              [ W.Local_get 0; W.Ref_test tidx ],
              arm,
              chain rest );
        ]
  in
  {
    W.ftype_idx = t_sig1;
    (* the fallthrough inlines rt_instance_str's body, whose wasi
       cycle rides locals 1-5 — the declaration has to cover it *)
    flocals =
      (if !wasi_mode then
         [
           (1, W.I64);
           (3, W.I32);
           (1, W.RefNull t_bytes);
           (* the inlined fallthrough body rides 1-5; the dispatch
               arms' accumulator moves to 6 *)
           (1, W.RefNull t_bytes);
         ]
       else [ (1, W.RefNull t_bytes) ])
      @ [ (1, W.I32); (1, W.I32); (1, W.Anyref) ];
    fbody = chain arms;
  }

(* bytes_from_mem(ptr, len) -> (ref null $bytes). Locals: 2 array, 3
   i. *)
let rt_bytes_from_mem () : W.func_type =
  {
    W.ftype_idx = t_bytes_from_mem;
    flocals = [ (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Void,
            [
              W.Local_get 1;
              W.Array_new_default t_bytes;
              W.Local_set 2;
              W.I32_const 0;
              W.Local_set 3;
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 1;
                    W.I32_ge;
                    W.Br_if 1;
                    (* the byte lands in local 4 first: array.set reads
                       its three operands from the stack, so the value
                       cannot be computed between index and array *)
                    W.Local_get 0;
                    W.Local_get 3;
                    W.I32_add;
                    W.I32_load8_u;
                    W.Local_set 4;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.Array_set t_bytes;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
      ];
  }

(* write_bytes(b) -> i32 ptr: bump-allocate and copy. Locals: 1 ptr,
   2 len, 3 i. *)
let rt_write_bytes () : W.func_type =
  let cur = bump_read () in
  let adv = bump_write () in
  {
    W.ftype_idx = t_write_bytes;
    flocals = [ (3, W.I32) ];
    (* 1 = ptr, 2 = len, 3 = i *)
    fbody =
      [
        W.Block
          ( W.Void,
            cur
            @ [
                W.Local_set 1; W.Local_get 0; W.Array_len t_bytes; W.Local_set 2;
              ]
            @ cur
            @ [
                W.Local_get 2;
                W.I32_add;
                W.Memory_size;
                W.I32_const 16;
                W.I32_shl;
                W.I32_gt;
                W.If
                  ( W.Void,
                    [ (* the delta counts from the cursor: pages of (end),
                       minus the pages already there — the first cut
                       paged the length alone and went negative once
                       the cursor rode along (found 2026-11-08, T56.1) *) ]
                    @ cur
                    @ [
                        W.Local_get 2;
                        W.I32_add;
                        W.I32_const 65535;
                        W.I32_add;
                        W.I32_const 16;
                        W.I32_shr_u;
                        W.Memory_size;
                        W.I32_sub;
                        W.Memory_grow;
                        W.Drop;
                      ],
                    [] );
                W.I32_const 0;
                W.Local_set 3;
                (* the copy loop wears its own block: its exit branch
                 (br_if 1) must land on the cursor advance below, not
                 past it — found 2026-11-08 (T56.1): the loop sat
                 directly in the outer block, its exit branch jumped
                 straight past the advance, and the bump cursor never
                 moved — harmless while every consumer (println) read
                 the buffer before the next allocation, fatal the
                 moment two bump buffers had to live at once *)
                W.Block
                  ( W.Void,
                    [
                      W.Loop
                        ( W.Void,
                          [
                            W.Local_get 3;
                            W.Local_get 2;
                            W.I32_ge;
                            W.Br_if 1;
                            W.Local_get 1;
                            W.Local_get 3;
                            W.I32_add;
                            W.Local_get 0;
                            W.Local_get 3;
                            W.Array_get_u t_bytes;
                            W.I32_store8;
                            W.Local_get 3;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 3;
                            W.Br 0;
                          ] );
                    ] );
              ]
            @ (if !wasi_mode then W.I32_const wasi_bump_cell :: cur else cur)
            @ [ W.Local_get 2; W.I32_add ]
            @ adv );
        W.Local_get 1;
      ];
  }

(* alloc(size) -> i32 ptr: the bump without the copy — the buffer the
   guest hands fetch for the host's stashed answer. Locals: 1 ptr, 2
   need. The wasi mode advances the shared cursor cell the provider's
   realloc advances (see wasi_bump_cell), so the host-written results
   and the guest's own buffers never overlap. *)
let rt_alloc () : W.func_type =
  let cur = bump_read () in
  let adv = bump_write () in
  {
    W.ftype_idx = t_alloc;
    flocals = [ (1, W.I32); (2, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Void,
            cur @ [ W.Local_set 1 ] @ cur
            @ [
                W.Local_get 0;
                W.I32_add;
                W.Local_set 2;
                W.Local_get 2;
                W.Memory_size;
                W.I32_const 16;
                W.I32_shl;
                W.I32_gt;
              ]
            @ [
                W.If
                  ( W.Void,
                    cur
                    @ [
                        W.Local_get 0;
                        W.I32_add;
                        W.I32_const 65535;
                        W.I32_add;
                        W.I32_const 16;
                        W.I32_shr_u;
                        W.Memory_size;
                        W.I32_sub;
                        W.Memory_grow;
                        W.Drop;
                      ],
                    [] );
              ]
            @ (if !wasi_mode then W.I32_const wasi_bump_cell :: cur else cur)
            @ [ W.Local_get 0; W.I32_add ]
            @ adv );
        W.Local_get 1;
      ];
  }

(* println(v): render, bump-write, call the host — or, in the wasi
   mode, run one complete stdout stream cycle per line. Locals (wasi):
   1 bytes, 2 the newline's bytes, 3 the joined bytes, 4 the pointer,
   5 the length, 6 the packed handle, 7-9 readable/writable/future. *)
let rt_println () : W.func_type =
  if !wasi_mode then
    {
      W.ftype_idx = t_println_v;
      flocals = [ (3, W.RefNull t_bytes); (2, W.I32); (1, W.I64); (3, W.I32) ];
      fbody =
        [
          W.Local_get 0;
          W.Call (rt "to_str");
          W.Ref_cast t_vstring;
          W.Struct_get (t_vstring, 0);
          W.Local_set 1;
          W.I32_const 10;
          W.Array_new_fixed (t_bytes, 1);
          W.Local_set 2;
          W.Local_get 1;
          W.Local_get 2;
          W.Call (rt "strcat");
          W.Local_set 3;
          W.Local_get 3;
          W.Call (rt "write_bytes");
          W.Local_set 4;
          W.Local_get 3;
          W.Array_len t_bytes;
          W.Local_set 5;
          W.Call i_s_new;
          W.Local_set 6;
        ]
        @ wasi_cycle_instrs ~base:6 ~wvs:i_wvs_out ~ptr:[ W.Local_get 4 ]
            ~len:[ W.Local_get 5 ] ~exit_after:false;
    }
  else
    {
      W.ftype_idx = t_println_v;
      flocals = [ (1, W.RefNull t_bytes) ];
      fbody =
        [
          W.Local_get 0;
          W.Call (rt "to_str");
          W.Ref_cast t_vstring;
          W.Struct_get (t_vstring, 0);
          W.Local_set 1;
          W.Local_get 1;
          W.Call (rt "write_bytes");
          W.Local_get 1;
          W.Array_len t_bytes;
          W.Call i_print;
        ];
    }

(* str_eq(a, b) -> i32 (through sig2): byte-wise compare. Locals: 2
   i, 3 la, 4 lb. *)
let rt_str_eq () : W.func_type =
  {
    W.ftype_idx = t_str_eq;
    flocals = [ (3, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Result W.I32,
            [
              W.Block
                ( W.Void,
                  [
                    (* length mismatch: leave with 0 *)
                    W.Local_get 0;
                    W.Array_len t_bytes;
                    W.Local_set 3;
                    W.Local_get 1;
                    W.Array_len t_bytes;
                    W.Local_set 4;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.I32_ne;
                    W.Br_if 0;
                    (* byte loop *)
                    W.I32_const 0;
                    W.Local_set 2;
                    W.Loop
                      ( W.Void,
                        [
                          (* exhausted: leave the outer block with 1 *)
                          W.I32_const 1;
                          W.Local_get 2;
                          W.Local_get 3;
                          W.I32_ge;
                          W.Br_if 2;
                          W.Local_get 0;
                          W.Local_get 2;
                          W.Array_get_u t_bytes;
                          W.Local_get 1;
                          W.Local_get 2;
                          W.Array_get_u t_bytes;
                          W.I32_ne;
                          W.Br_if 1;
                          W.Local_get 2;
                          W.I32_const 1;
                          W.I32_add;
                          W.Local_set 2;
                          W.Br 0;
                        ] );
                  ] );
              W.I32_const 0;
            ] );
      ];
  }

(* init: build every interned string into its global. *)
(* init: build every interned string into its global, then create the
   entry process (id 0) on an empty list. *)
(* The concurrency driver's globals — all indices depend on the string
   pool, so the rt builders take them. *)
type driver_globals = {
  g_cur : int;
  g_curp : int;
  g_next : int;
  g_head : int;
  g_tail : int;
  g_saved : int;
  g_root_done : int;
}

let rt_init (pool : string list) ~(pool_base : int) ~(g : driver_globals) :
    W.func_type =
  {
    W.ftype_idx = t_main;
    flocals = [ (1, W.RefNull t_proc); (1, W.RefNull t_cons); (1, W.I32) ];
    fbody =
      W.I32_const 65536 :: W.Global_set 0
      ::
      (if !wasi_mode then
         [ W.I32_const wasi_bump_cell; W.I32_const 65536; W.I32_store ]
       else [])
      @ List.concat_map
          (fun s -> string_bytes_instrs s @ [ W.Struct_new t_vstring ])
          pool
      @ List.mapi
          (fun i _ -> W.Global_set (pool_base + (List.length pool - 1 - i)))
          pool
      @ [
          (* the root's pid is 1, the interpreter's and c's own numbering —
             the spawn counter starts above it (the next
             field is the state: runnable) *)
          W.I32_const 1;
          W.I32_const 1;
          W.I32_const 0;
          W.Ref_null_any;
          W.Ref_null_any;
          W.Ref_null_any;
          W.Ref_null_any;
          W.Ref_null_any;
          W.Struct_new t_proc;
          W.Local_set 0;
          W.Local_get 0;
          W.Ref_null_any;
          W.Struct_new t_cons;
          W.Local_set 1;
          W.Local_get 1;
          W.Global_set g.g_head;
          W.Local_get 1;
          W.Global_set g.g_tail;
          W.Local_get 0;
          W.Global_set g.g_curp;
          W.I32_const 2;
          W.Global_set g.g_next;
          W.I32_const 0;
          W.Global_set g.g_root_done;
        ];
  }

(* ---- Numeric and comparison runtime (sig1: anyref -> anyref where a
   value is produced, sig2 where a bool) ---- *)

(* Unwrap a numeric (int or float) to f64. *)
(* both operands are $vint? *)
let both_int (a : int) (b : int) : W.instr list =
  [
    W.Local_get a;
    W.Ref_test t_vint;
    W.Local_get b;
    W.Ref_test t_vint;
    W.I32_and;
  ]

let i64_of (l : int) : W.instr list =
  [ W.Local_get l; W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]

let both_string (a : int) (b : int) : W.instr list =
  [
    W.Local_get a;
    W.Ref_test t_vstring;
    W.Local_get b;
    W.Ref_test t_vstring;
    W.I32_and;
  ]

(* The gradual operator keeps the static rule: two values of one
   fixed-width kind, never a coercion across kinds. A mixed pair traps
   the way the bitwise ops' non-integer operand does — the checker
   refuses the same program when it can see the types. *)
let both_float (a : int) (b : int) : W.instr list =
  [
    W.Local_get a;
    W.Ref_test t_vfloat;
    W.Local_get b;
    W.Ref_test t_vfloat;
    W.I32_and;
  ]

let f64_of (l : int) : W.instr list =
  [ W.Local_get l; W.Ref_cast t_vfloat; W.Struct_get (t_vfloat, 0) ]

let bytes_of (l : int) : W.instr list =
  [ W.Local_get l; W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]

(* ---- The gradual operators' refusal ----

   A mixed pair used to end in a bare `unreachable` — a RuntimeError
   with no word to say. It now answers with the interpreter's own
   sentence (E3001): the operator, the rule, and both kinds, delivered
   through the target's own abort (throw) — `ABORT: …` under the host,
   the stderr line and the exit under wasi. The sentence is assembled
   by rt_op_mismatch and rt_unary_mismatch over rt_type_name, the three
   last runtime functions (the rt map is by position, so they ride after
   the mode's own tail). *)

(* The bytes of a short literal, as a fresh $bytes. *)
let op_lit (s : string) : W.instr list =
  (String.to_seq s
  |> Seq.map (fun c -> W.I32_const (Char.code c))
  |> List.of_seq)
  @ [ W.Array_new_fixed (t_bytes, String.length s) ]

(* A refusal thrown from inside an rt body: the message as a literal
   string through the target's own abort. *)
let refuse_lit (msg : string) : W.instr list =
  op_lit msg @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ]

(* The same refusal with the i32 in local [n] rendered between a literal
   head and tail — a sentence that counts. *)
let refuse_count (head : string) (n : int) (tail : string) : W.instr list =
  op_lit head
  @ [
      W.Local_get n;
      W.I64_extend_i32_s;
      W.Call (rt "int_str");
      W.Call (rt "strcat");
    ]
  @ op_lit tail
  @ [
      W.Call (rt "strcat");
      W.Struct_new t_vstring;
      W.Call (rt "throw");
      W.Unreachable;
    ]

(* The finite test over the f64 in local [n]: bits 63..52 all ones is an
   infinity or a NaN — not a value in Emo — so the word leaves the op and
   the answer is tested before it boxes. The f64 itself stays on the
   stack for the box. *)
let f64_finite_fail (n : int) : W.instr list =
  [
    W.Local_get n;
    W.I64_reinterpret_f64;
    W.I64_const 52L;
    W.I64_shr_u;
    W.I64_const 2047L;
    W.I64_and;
    W.I64_const 2047L;
    W.I64_eq;
    W.If (W.Void, refuse_lit "float overflow", []);
  ]

(* The refusal at an operator's last arm: the operands in locals [a]
   and [b], the operator and its rule as literals. *)
let op_mismatch (op : string) (expects : string) (a : int) (b : int) :
    W.instr list =
  op_lit op @ op_lit expects
  @ [ W.Local_get a; W.Local_get b; W.Call (rt "op_mismatch"); W.Unreachable ]

let unary_mismatch (op : string) (expects : string) (a : int) : W.instr list =
  op_lit op @ op_lit expects
  @ [ W.Local_get a; W.Call (rt "unary_mismatch"); W.Unreachable ]

(* arithmetic: int path via i64 op, float path via f64 op, a mixed pair
   refuses naming the operator. [flocals] lets a float body keep its
   answer (and divisor) in a local while the checks run. *)
let rt_arith ?(flocals : (int * W.valtype) list = []) (op : string)
    (int_op : W.instr) (float_body : W.instr list) : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals;
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            i64_of_byte 0 @ i64_of_byte 1 @ [ int_op ] @ byte_answer,
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  i64_of 0 @ i64_of 1 @ [ int_op; W.Struct_new t_vint ],
                  [
                    W.If_else
                      ( W.Result W.Anyref,
                        both_float 0 1,
                        f64_of 0 @ f64_of 1 @ float_body,
                        op_mismatch op "two numbers" 0 1 );
                  ] );
            ] );
      ];
  }

(* add: int + int, string + string (concat), float + float; a mixed pair
   refuses naming the operator *)
let rt_add () =
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.F64) ];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            i64_of_byte 0 @ i64_of_byte 1 @ [ W.I64_add ] @ byte_answer,
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  i64_of 0 @ i64_of 1 @ [ W.I64_add; W.Struct_new t_vint ],
                  [
                    W.If_else
                      ( W.Result W.Anyref,
                        both_string 0 1,
                        bytes_of 0 @ bytes_of 1
                        @ [ W.Call (rt "strcat"); W.Struct_new t_vstring ],
                        [
                          W.If_else
                            ( W.Result W.Anyref,
                              both_float 0 1,
                              f64_of 0 @ f64_of 1
                              @ (W.F64_add :: W.Local_tee 2 :: f64_finite_fail 2)
                              @ [ W.Struct_new t_vfloat ],
                              op_mismatch "+" "two numbers or two strings" 0 1
                            );
                        ] );
                  ] );
            ] );
      ];
  }

(* add/sub/mul: the float arm's answer tees into local 2, where the
   finite test reads it, then boxes. *)
let rt_sub () =
  rt_arith
    ~flocals:[ (1, W.F64) ]
    "-" W.I64_sub
    ((W.F64_sub :: W.Local_tee 2 :: f64_finite_fail 2)
    @ [ W.Struct_new t_vfloat ])

let rt_mul () =
  rt_arith
    ~flocals:[ (1, W.F64) ]
    "*" W.I64_mul
    ((W.F64_mul :: W.Local_tee 2 :: f64_finite_fail 2)
    @ [ W.Struct_new t_vfloat ])

(* div: the zero divisor refuses first — the evaluator's own sentence,
   -0.0 comparing equal — then the quotient's word is tested; a
   division's answer can leave the range with no zero divisor
   (1e308 / 1e-308). The divisor tees into local 2 and the test reads
   the local, leaving both operands for the division. *)
let rt_div () =
  rt_arith
    ~flocals:[ (1, W.F64) ]
    "/" W.I64_div_s
    (W.Local_tee 2 :: W.Local_get 2 :: W.F64_const 0. :: W.F64_eq
     :: W.If (W.Void, refuse_lit "division by zero", [])
     :: W.F64_div :: W.Local_tee 2 :: f64_finite_fail 2
    @ [ W.Struct_new t_vfloat ])

(* The float remainder by the evaluator's rule — C's fmod, the sign
   of the left operand. WebAssembly has no remainder opcode: the old
   text named `f64.rem_s` and the binary encoded 0xA5 — `f64.max` — so
   `7.5 % 7.5` answered `7.5`. This is binary long division, exact at
   every step: the scale-up doubles while the divisor is below the
   dividend's half (the halving of a double is exact), each subtraction
   runs within one doubling step where the operands agree, and the
   halvings retrace those doublings. *)
let rt_mod () : W.func_type =
  (* The remainder: Byte and Int64 through the integer op (the
     evaluator's two's-complement semantics), the Float64 arm the
     exact binary long division — WebAssembly has no remainder opcode,
     and the old text's `f64.rem_s` encoded 0xA5, `f64.max`. The kind
     dispatch is rt_arith's, written out because the float arm needs
     locals. *)
  {
    W.ftype_idx = t_numop;
    (* flocals are (count × type) groups beyond the parameters: five
       f64s at 2..6 — x, y, the remainder, the scaled divisor and |y| —
       then the subtraction phase's done flag at 7 *)
    flocals = [ (5, W.F64); (1, W.I32) ];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            i64_of_byte 0 @ i64_of_byte 1 @ [ W.I64_rem_s ] @ byte_answer,
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  i64_of 0 @ i64_of 1 @ [ W.I64_rem_s; W.Struct_new t_vint ],
                  [
                    W.If_else
                      ( W.Result W.Anyref,
                        both_float 0 1,
                        [
                          W.Local_get 0;
                          W.Ref_cast t_vfloat;
                          W.Struct_get (t_vfloat, 0);
                          W.Local_set 2;
                          W.Local_get 1;
                          W.Ref_cast t_vfloat;
                          W.Struct_get (t_vfloat, 0);
                          W.Local_set 3;
                          (* the gate: a zero divisor refuses with the evaluator's
                             own sentence (the old gate answered 0/0, a NaN); a
                             non-finite operand would refuse too, but no float
                             value is non-finite any more — the test stays for
                             the algorithm's sake *)
                          W.If_else
                            ( W.Result W.Anyref,
                              [ W.Local_get 3; W.F64_const 0.; W.F64_eq ],
                              refuse_lit "division by zero",
                              W.Local_get 2 :: W.Local_get 2 :: W.F64_sub
                              :: W.F64_const 0. :: W.F64_eq :: W.I32_eqz
                              :: W.Local_get 3 :: W.Local_get 3 :: W.F64_sub
                              :: W.F64_const 0. :: W.F64_eq :: W.I32_eqz
                              :: W.I32_or
                              :: W.If (W.Void, refuse_lit "float overflow", [])
                              :: [
                                   W.If_else
                                     ( W.Result W.F64,
                                       [
                                         W.Local_get 2; W.F64_const 0.; W.F64_lt;
                                       ],
                                       [
                                         W.F64_const 0.;
                                         W.Local_get 2;
                                         W.F64_sub;
                                       ],
                                       [ W.Local_get 2 ] );
                                   W.Local_set 4;
                                   W.If_else
                                     ( W.Result W.F64,
                                       [
                                         W.Local_get 3; W.F64_const 0.; W.F64_lt;
                                       ],
                                       [
                                         W.F64_const 0.;
                                         W.Local_get 3;
                                         W.F64_sub;
                                       ],
                                       [ W.Local_get 3 ] );
                                   W.Local_set 5;
                                   W.If_else
                                     ( W.Result W.Anyref,
                                       [
                                         W.Local_get 4; W.Local_get 5; W.F64_lt;
                                       ],
                                       [ W.Local_get 2; W.Struct_new t_vfloat ],
                                       [
                                         W.Local_get 5;
                                         W.Local_set 6;
                                         (* scale the divisor up while it is below the
                       dividend's half *)
                                         W.Loop
                                           ( W.Void,
                                             [
                                               W.Local_get 5;
                                               W.Local_get 4;
                                               W.F64_const 2.;
                                               W.F64_div;
                                               W.F64_le;
                                               W.If
                                                 ( W.Void,
                                                   [
                                                     W.Local_get 5;
                                                     W.F64_const 2.;
                                                     W.F64_mul;
                                                     W.Local_set 5;
                                                     W.Br 1;
                                                   ],
                                                   [] );
                                             ] );
                                         (* The subtraction phase, with a done flag and no
                       branch inside any `if`: a `br` nested in an `if`
                       counts that `if` as a label, and the old shape's
                       "continue" landed on the enclosing `if`'s end —
                       which ends the loop — so every remainder stopped
                       after one subtraction. `br_if 1` at the loop
                       body's own level is unambiguous: 0 is the loop,
                       1 is the block. *)
                                         W.I32_const 0;
                                         W.Local_set 7;
                                         W.Block
                                           ( W.Void,
                                             [
                                               W.Loop
                                                 ( W.Void,
                                                   [
                                                     W.Local_get 7;
                                                     W.Br_if 1;
                                                     W.Local_get 4;
                                                     W.Local_get 5;
                                                     W.F64_ge;
                                                     W.If
                                                       ( W.Void,
                                                         [
                                                           W.Local_get 4;
                                                           W.Local_get 5;
                                                           W.F64_sub;
                                                           W.Local_set 4;
                                                         ],
                                                         [] );
                                                     W.Local_get 5;
                                                     W.Local_get 6;
                                                     W.F64_gt;
                                                     W.If
                                                       ( W.Void,
                                                         [
                                                           W.Local_get 5;
                                                           W.F64_const 2.;
                                                           W.F64_div;
                                                           W.Local_set 5;
                                                         ],
                                                         [
                                                           W.I32_const 1;
                                                           W.Local_set 7;
                                                         ] );
                                                     (* a `loop` repeats only through its own
                                   label: reaching the body's end falls
                                   out of it *)
                                                     W.Br 0;
                                                   ] );
                                             ] );
                                         W.If_else
                                           ( W.Result W.F64,
                                             [
                                               W.Local_get 2;
                                               W.F64_const 0.;
                                               W.F64_lt;
                                             ],
                                             [ W.Local_get 4; W.F64_neg ],
                                             [ W.Local_get 4 ] );
                                         W.Struct_new t_vfloat;
                                       ] );
                                 ] );
                        ],
                        op_mismatch "%" "two numbers" 0 1 );
                  ] );
            ] );
      ];
  }

let rt_neg () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            [ W.Local_get 0; W.Ref_test t_vint ],
            [ W.I64_const 0L ] @ i64_of 0 @ [ W.I64_sub; W.Struct_new t_vint ],
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get 0; W.Ref_test t_vfloat ],
                  f64_of 0 @ [ W.F64_neg; W.Struct_new t_vfloat ],
                  unary_mismatch "-" "a number" 0 );
            ] );
      ];
  }

(* Bitwise ops are integer-only: two Int64s or two Bytes, and any other
   pair refuses rather than silently coercing. *)
let rt_bit (op : string) (int_op : W.instr) : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            i64_of_byte 0 @ i64_of_byte 1 @ [ int_op ] @ byte_answer,
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  i64_of 0 @ i64_of 1 @ [ int_op; W.Struct_new t_vint ],
                  op_mismatch op "two Int64s or two Bytes" 0 1 );
            ] );
      ];
  }

(* Functions, not values: their refusal tail calls [rt] and must read
   the mode's import base at assembly time, not at module load. *)
let rt_bit_and () : W.func_type = rt_bit "&" W.I64_and
let rt_bit_or () : W.func_type = rt_bit "|" W.I64_or
let rt_bit_xor () : W.func_type = rt_bit "^" W.I64_xor

(* The shifts carry the evaluator's count rules: a negative count is
   the refusal, a count at or past the width answers zero — the Byte at
   eight, the Int64 at sixty-four (the right shift sign-extends) —
   where a raw `i64.shl` wrapped the count modulo the width and
   `3 << 70` answered `192`. *)
(* A function, not a value: the `rt` name resolves against the mode's
   import base, which is only known when the assembly runs — a top-level
   value would freeze the hosted index into a wasi build. *)
let shift_refuse () : W.instr list =
  op_lit "shift count must be non-negative"
  @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ]

let guarded_shift (width : Int64.t) (zero_answer : W.instr list)
    (left_of : W.instr list) (int_answer : W.instr list) (shift : W.instr)
    (count_of : W.instr list) : W.instr list =
  (* the count, unboxed from its tagged word: refuse below zero,
     answer zero at the width, shift below it *)
  [
    W.If_else
      ( W.Result W.Anyref,
        count_of @ [ W.I64_const 0L; W.I64_lt_s ],
        shift_refuse (),
        [
          W.If_else
            ( W.Result W.Anyref,
              count_of @ [ W.I64_const width; W.I64_ge_s ],
              zero_answer,
              left_of @ count_of @ [ shift ] @ int_answer );
        ] );
  ]

let rt_shl () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            guarded_shift 8L
              ([ W.I64_const 0L ] @ byte_answer)
              (i64_of_byte 0) [ W.Struct_new t_vint ] W.I64_shl (i64_of_byte 1),
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  guarded_shift 64L
                    [ W.I64_const 0L; W.Struct_new t_vint ]
                    (i64_of 0) [ W.Struct_new t_vint ] W.I64_shl (i64_of 1),
                  op_mismatch "<<" "two Int64s or two Bytes" 0 1 );
            ] );
      ];
  }

let shr_int_body () : W.instr list =
  [
    W.If_else
      ( W.Result W.Anyref,
        i64_of 1 @ [ W.I64_const 0L; W.I64_lt_s ],
        shift_refuse (),
        [
          W.If_else
            ( W.Result W.Anyref,
              i64_of 1 @ [ W.I64_const 64L; W.I64_ge_s ],
              [
                W.If_else
                  ( W.Result W.Anyref,
                    i64_of 0 @ [ W.I64_const 0L; W.I64_lt_s ],
                    [ W.I64_const (-1L); W.Struct_new t_vint ],
                    [ W.I64_const 0L; W.Struct_new t_vint ] );
              ],
              i64_of 0 @ i64_of 1 @ [ W.I64_shr_s; W.Struct_new t_vint ] );
        ] );
  ]

let rt_shr () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            guarded_shift 8L
              ([ W.I64_const 0L ] @ byte_answer)
              (i64_of_byte 0) [ W.Struct_new t_vint ] W.I64_shr_u
              (i64_of_byte 1),
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  shr_int_body (),
                  op_mismatch ">>" "two Int64s or two Bytes" 0 1 );
            ] );
      ];
  }

let rt_bnot () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            [ W.Local_get 0; W.Ref_test t_vbyte ],
            [ W.I64_const (-1L) ] @ i64_of_byte 0 @ [ W.I64_xor ] @ byte_answer,
            [
              W.If_else
                ( W.Result W.Anyref,
                  [ W.Local_get 0; W.Ref_test t_vint ],
                  [ W.I64_const (-1L) ] @ i64_of 0
                  @ [ W.I64_xor; W.Struct_new t_vint ],
                  unary_mismatch "~" "an Int64" 0 );
            ] );
      ];
  }

(* type_name(v) -> the kind a value wears, by the interpreter's own
   name: the to_str chain's shapes. A $vbool and a $vchar are distinct
   structs here, so both are named; a Pid is an Int64 on this target;
   anything unlisted is an instance, to_str's own last resort. *)
let rt_type_name (closure_types : (int * (int * int)) list) : W.func_type =
  let chain =
    List.fold_right
      (fun (t, name) cont ->
        [
          W.If_else
            ( W.Result W.Anyref,
              [ W.Local_get 0; W.Ref_test t ],
              op_lit name,
              cont );
        ])
      ([
         (t_vbool, "Bool");
         (t_vchar, "Char");
         (t_vint, "Int64");
         (t_vfloat, "Float64");
         (t_vbyte, "Byte");
         (t_vstring, "String");
         (t_vbytes, "Bytes");
         (t_vlist, "List");
         (t_vbuilder, "ArrayBuilder");
         (t_vmap, "Map");
         (t_anyarray, "Array");
         (t_vtuple, "Tuple");
         (t_vvoid, "Void");
         (t_vbox, "Box");
         (t_vatomic, "Atomic");
         (t_venum, "an enum member");
       ]
      @ List.map
          (fun (_, (struct_t, _)) -> (struct_t, "an arrow block"))
          closure_types)
      (op_lit "an instance")
  in
  { W.ftype_idx = t_sig1; flocals = []; fbody = chain }

(* op_mismatch(op, expects, a, b) and unary_mismatch(op, expects, a):
   the interpreter's sentence over the parts — `operator `OP` expects
   EXPECTS, got A and B` — handed to throw. The literals and the names
   arrive as anyref and narrow to $bytes on their way into strcat; each
   part joins the sentence so far, kept in the local [acc]. *)
let rt_op_mismatch ~(t_sig : int) () : W.func_type =
  let acc = 4 in
  (* the sentence so far under the joined part: strcat(acc, head + tail) *)
  let part (head : W.instr list) (tail : W.instr list) : W.instr list =
    [ W.Local_get acc ] @ head @ tail
    @ [ W.Call (rt "strcat"); W.Call (rt "strcat") ]
  in
  let kind (operand : int) : W.instr list =
    [ W.Local_get operand; W.Call (rt "type_name"); W.Ref_cast t_bytes ]
  in
  {
    W.ftype_idx = t_sig;
    flocals = [ (1, W.RefNull t_bytes) ];
    fbody =
      op_lit "operator `"
      @ [
          W.Local_get 0;
          W.Ref_cast t_bytes;
          W.Call (rt "strcat");
          W.Local_set acc;
        ]
      @ part (op_lit "` expects ") [ W.Local_get 1; W.Ref_cast t_bytes ]
      @ [ W.Local_set acc ]
      @ part (op_lit ", got ") (kind 2)
      @ [ W.Local_set acc ]
      @ part (op_lit " and ") (kind 3)
      @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ];
  }

let rt_unary_mismatch ~(t_sig : int) () : W.func_type =
  let acc = 3 in
  let part (head : W.instr list) (tail : W.instr list) : W.instr list =
    [ W.Local_get acc ] @ head @ tail
    @ [ W.Call (rt "strcat"); W.Call (rt "strcat") ]
  in
  {
    W.ftype_idx = t_sig;
    flocals = [ (1, W.RefNull t_bytes) ];
    fbody =
      op_lit "operator `"
      @ [
          W.Local_get 0;
          W.Ref_cast t_bytes;
          W.Call (rt "strcat");
          W.Local_set acc;
        ]
      @ part (op_lit "` expects ") [ W.Local_get 1; W.Ref_cast t_bytes ]
      @ [ W.Local_set acc ]
      @ part (op_lit ", got ")
          [ W.Local_get 2; W.Call (rt "type_name"); W.Ref_cast t_bytes ]
      @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ];
  }

(* no_member(name, v): the interpreter's own E3007 sentence for a value
   no builtin door takes — `<kind> has no method `NAME`` — handed to
   throw. A gradual receiver that is not the shape a Map door needs ends
   here once no struct claims it; the name arrives as a pooled $vstring
   and the kind comes off rt_type_name. *)
let rt_no_member ~(t_sig : int) () : W.func_type =
  {
    W.ftype_idx = t_sig;
    flocals = [];
    fbody =
      [ W.Local_get 1; W.Call (rt "type_name"); W.Ref_cast t_bytes ]
      @ op_lit " has no method `"
      @ [ W.Call (rt "strcat") ]
      @ [ W.Local_get 0; W.Ref_cast t_vstring; W.Struct_get (t_vstring, 0) ]
      @ [ W.Call (rt "strcat") ]
      @ op_lit "`"
      @ [
          W.Call (rt "strcat");
          W.Struct_new t_vstring;
          W.Call (rt "throw");
          W.Unreachable;
        ];
  }

(* The logical operators' checked operands: not_checked(v),
   and_checked(v), or_checked(v) -> i32 answer the Bool's bit when v is
   one, and the interpreter's own sentence over the kind otherwise —
   `!` expects "a Bool", `&&`/`||` "two Bools". Each side the short-
   circuit actually evaluates is checked as it evaluates, where the
   bare `ref.cast` answered `illegal cast`. The operator's words ride
   inside each function: a call site has no byte literal to pass. *)
let rt_bool_checked (op : string) (expects : string) ~(t_sig : int) :
    W.func_type =
  {
    W.ftype_idx = t_sig;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.I32,
            [ W.Local_get 0; W.Ref_test t_vbool ],
            [ W.Local_get 0; W.Ref_cast t_vbool; W.Struct_get (t_vbool, 0) ],
            op_lit op @ op_lit expects
            @ [ W.Local_get 0; W.Call (rt "unary_mismatch"); W.Unreachable ] );
      ];
  }

let rt_not_checked ~t_sig = rt_bool_checked "!" "a Bool" ~t_sig
let rt_and_checked ~t_sig = rt_bool_checked "&&" "two Bools" ~t_sig
let rt_or_checked ~t_sig = rt_bool_checked "||" "two Bools" ~t_sig

(* ---- Bytes: a fixed-length mutable byte buffer ($vbytes) ---- *)

let bytes_of_vbytes (l : int) : W.instr list =
  [ W.Local_get l; W.Ref_cast t_vbytes; W.Struct_get (t_vbytes, 0) ]

(* ---- The List deque ----

   $vlist carries head/tail pointers into a doubly-linked $lnode chain:
   push and pop are O(1) at both ends, rendering and equality walk
   head-to-tail. Wrong-kind receivers and popping an empty List trap
   (Unreachable), the same failure shape as the Bytes accessors. *)

let bytes_const (s : string) : W.instr list =
  let chars = List.init (String.length s) (String.get s) in
  [ W.I32_const (String.length s); W.Array_new_default t_bytes; W.Local_set 4 ]
  @ List.concat_map
      (fun (i, c) ->
        [
          W.Local_get 4;
          W.I32_const i;
          W.I32_const (Char.code c);
          W.Array_set t_bytes;
        ])
      (List.mapi (fun i c -> (i, c)) chars)
  @ [ W.Local_get 4 ]

let rt_list_new () : W.func_type =
  (* list_new(arr): the elements copy into fresh nodes, front to back.
     Locals: 1 array, 2 i, 3 n, 4 head, 5 tail, 6 node. *)
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_anyarray); (2, W.I32); (3, W.RefNull t_lnode) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_anyarray;
        W.Local_set 1;
        W.Local_get 1;
        W.Array_len t_anyarray;
        W.Local_set 3;
        W.Ref_null t_lnode;
        W.Local_set 4;
        W.Ref_null t_lnode;
        W.Local_set 5;
        W.I32_const 0;
        W.Local_set 2;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 2;
                    W.Local_get 3;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 2;
                    W.Array_get t_anyarray;
                    W.Local_get 5;
                    W.Ref_null t_lnode;
                    W.Struct_new t_lnode;
                    W.Local_set 6;
                    W.If_else
                      ( W.Void,
                        [ W.Local_get 5; W.Ref_is_null ],
                        [ W.Local_get 6; W.Local_set 4 ],
                        [
                          W.Local_get 5;
                          W.Ref_cast t_lnode;
                          W.Local_get 6;
                          W.Struct_set (t_lnode, 2);
                        ] );
                    W.Local_get 6;
                    W.Local_set 5;
                    W.Local_get 2;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 2;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 4;
        W.Local_get 5;
        W.Local_get 3;
        W.Struct_new t_vlist;
      ];
  }

let rt_list_push_front () : W.func_type =
  (* list_push_front(list, v) -> list. Locals: 2 list, 3 head, 4 node. *)
  {
    W.ftype_idx = t_list2;
    flocals = [ (1, W.RefNull t_vlist); (2, W.RefNull t_lnode) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Local_set 2;
        W.Local_get 2;
        W.Struct_get (t_vlist, 0);
        W.Local_set 3;
        W.Local_get 1;
        W.Ref_null t_lnode;
        W.Local_get 3;
        W.Struct_new t_lnode;
        W.Local_set 4;
        W.If_else
          ( W.Void,
            [ W.Local_get 3; W.Ref_is_null ],
            [ W.Local_get 2; W.Local_get 4; W.Struct_set (t_vlist, 0) ],
            [
              W.Local_get 3;
              W.Ref_cast t_lnode;
              W.Local_get 4;
              W.Struct_set (t_lnode, 1);
            ] );
        W.Local_get 2;
        W.Local_get 4;
        W.Struct_set (t_vlist, 0);
        W.Local_get 2;
        W.Local_get 2;
        W.Struct_get (t_vlist, 2);
        W.I32_const 1;
        W.I32_add;
        W.Struct_set (t_vlist, 2);
        W.Local_get 0;
      ];
  }

let rt_list_push_back () : W.func_type =
  (* list_push_back(list, v) -> list. Locals: 2 list, 3 tail, 4 node. *)
  {
    W.ftype_idx = t_list2;
    flocals = [ (1, W.RefNull t_vlist); (2, W.RefNull t_lnode) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Local_set 2;
        W.Local_get 2;
        W.Struct_get (t_vlist, 1);
        W.Local_set 3;
        W.Local_get 1;
        W.Local_get 3;
        W.Ref_null t_lnode;
        W.Struct_new t_lnode;
        W.Local_set 4;
        W.If_else
          ( W.Void,
            [ W.Local_get 3; W.Ref_is_null ],
            [ W.Local_get 2; W.Local_get 4; W.Struct_set (t_vlist, 0) ],
            [
              W.Local_get 3;
              W.Ref_cast t_lnode;
              W.Local_get 4;
              W.Struct_set (t_lnode, 2);
            ] );
        W.Local_get 2;
        W.Local_get 4;
        W.Struct_set (t_vlist, 1);
        W.Local_get 2;
        W.Local_get 2;
        W.Struct_get (t_vlist, 2);
        W.I32_const 1;
        W.I32_add;
        W.Struct_set (t_vlist, 2);
        W.Local_get 0;
      ];
  }

let rt_list_pop_front () : W.func_type =
  (* list_pop_front(list) -> v; an empty List traps. Locals: 1 list,
     2 node. *)
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_vlist); (1, W.RefNull t_lnode) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Local_set 1;
        W.Block
          ( W.Void,
            [
              (* an empty List leaves the block, into the trap *)
              W.Local_get 1;
              W.Struct_get (t_vlist, 2);
              W.I32_eqz;
              W.Br_if 0;
              W.Local_get 1;
              W.Struct_get (t_vlist, 0);
              W.Local_set 2;
              W.Local_get 1;
              W.Local_get 2;
              W.Ref_cast t_lnode;
              W.Struct_get (t_lnode, 2);
              W.Struct_set (t_vlist, 0);
              W.If_else
                ( W.Void,
                  [ W.Local_get 1; W.Struct_get (t_vlist, 0); W.Ref_is_null ],
                  [
                    W.Local_get 1; W.Ref_null t_lnode; W.Struct_set (t_vlist, 1);
                  ],
                  [
                    W.Local_get 1;
                    W.Struct_get (t_vlist, 0);
                    W.Ref_cast t_lnode;
                    W.Ref_null t_lnode;
                    W.Struct_set (t_lnode, 1);
                  ] );
              W.Local_get 1;
              W.Local_get 1;
              W.Struct_get (t_vlist, 2);
              W.I32_const 1;
              W.I32_sub;
              W.Struct_set (t_vlist, 2);
              W.Local_get 2;
              W.Ref_cast t_lnode;
              W.Struct_get (t_lnode, 0);
              W.Return;
            ] );
        W.Unreachable;
      ];
  }

let rt_list_pop_back () : W.func_type =
  (* list_pop_back(list) -> v; an empty List traps. Locals: 1 list,
     2 node. *)
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_vlist); (2, W.RefNull t_lnode) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Local_set 1;
        W.Block
          ( W.Void,
            [
              (* an empty List leaves the block, into the trap *)
              W.Local_get 1;
              W.Struct_get (t_vlist, 2);
              W.I32_eqz;
              W.Br_if 0;
              W.Local_get 1;
              W.Struct_get (t_vlist, 1);
              W.Local_set 2;
              W.Local_get 1;
              W.Local_get 2;
              W.Ref_cast t_lnode;
              W.Struct_get (t_lnode, 1);
              W.Struct_set (t_vlist, 1);
              W.If_else
                ( W.Void,
                  [ W.Local_get 1; W.Struct_get (t_vlist, 1); W.Ref_is_null ],
                  [
                    W.Local_get 1; W.Ref_null t_lnode; W.Struct_set (t_vlist, 0);
                  ],
                  [
                    W.Local_get 1;
                    W.Struct_get (t_vlist, 1);
                    W.Ref_cast t_lnode;
                    W.Ref_null t_lnode;
                    W.Struct_set (t_lnode, 2);
                  ] );
              W.Local_get 1;
              W.Local_get 1;
              W.Struct_get (t_vlist, 2);
              W.I32_const 1;
              W.I32_sub;
              W.Struct_set (t_vlist, 2);
              W.Local_get 2;
              W.Ref_cast t_lnode;
              W.Struct_get (t_lnode, 0);
              W.Return;
            ] );
        W.Unreachable;
      ];
  }

let rt_list_len () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Struct_get (t_vlist, 2);
        W.I64_extend_i32_s;
        W.Struct_new t_vint;
      ];
  }

let rt_list_to_array () : W.func_type =
  (* list_to_array(list) -> a fresh array front to back, a copy: the list's
     nodes stay put and the array is its own. Locals: 1 list, 2 array,
     3 i, 4 node. *)
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_vlist);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
        (1, W.RefNull t_lnode);
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Local_set 1;
        W.Local_get 1;
        W.Struct_get (t_vlist, 2);
        W.Array_new_default t_anyarray;
        W.Local_set 2;
        W.Local_get 1;
        W.Struct_get (t_vlist, 0);
        W.Local_set 4;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Struct_get (t_vlist, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.Ref_cast t_lnode;
                    W.Struct_get (t_lnode, 0);
                    W.Array_set t_anyarray;
                    W.Local_get 4;
                    W.Ref_cast t_lnode;
                    W.Struct_get (t_lnode, 2);
                    W.Local_set 4;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
      ];
  }

let rt_list_str () : W.func_type =
  (* list_str(l) -> $vstring: "List[" elements ", " ... "]". Every
     element renders through to_str, so nested Lists recurse. Locals:
     1 result, 2 node, 3 first, 4 scratch. *)
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_lnode);
        (1, W.I32);
        (1, W.RefNull t_bytes);
      ];
    fbody =
      bytes_const "List[" @ [ W.Local_set 1 ]
      @ [
          W.Local_get 0;
          W.Ref_cast t_vlist;
          W.Struct_get (t_vlist, 0);
          W.Local_set 2;
          W.I32_const 1;
          W.Local_set 3;
        ]
      @ [
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 2;
                      W.Ref_is_null;
                      W.Br_if 1;
                      W.Local_get 3;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 1 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 3;
                      W.Local_get 1;
                      W.Local_get 2;
                      W.Ref_cast t_lnode;
                      W.Struct_get (t_lnode, 0);
                      W.Call (rt "to_str");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 1;
                      W.Local_get 2;
                      W.Ref_cast t_lnode;
                      W.Struct_get (t_lnode, 2);
                      W.Local_set 2;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ (W.Local_get 1 :: bytes_const "]")
      @ [
          W.Call (rt "strcat");
          W.Local_set 1;
          W.Local_get 1;
          W.Struct_new t_vstring;
        ];
  }

let rt_bytes_new () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vint;
        W.Struct_get (t_vint, 0);
        W.I32_wrap_i64;
        W.Local_set 1;
        W.If_else
          ( W.Result W.Anyref,
            [ W.Local_get 1; W.I32_const 0; W.I32_ge ],
            [
              W.Local_get 1; W.Array_new_default t_bytes; W.Struct_new t_vbytes;
            ],
            [ W.Unreachable ] );
      ];
  }

let rt_bytes_get () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.I32); (1, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Void,
            bytes_of_vbytes 0
            @ [ W.Array_len t_bytes; W.Local_set 2 ]
            @ i64_of 1
            @ [
                W.I32_wrap_i64;
                W.Local_set 3;
                W.Local_get 3;
                W.I32_const 0;
                W.I32_lt_s;
                W.Local_get 3;
                W.Local_get 2;
                W.I32_ge;
                W.I32_or;
                W.Br_if 0;
              ]
            @ bytes_of_vbytes 0
            @ [
                W.Local_get 3;
                W.Array_get_u t_bytes;
                W.I64_extend_i32_u;
                W.Struct_new t_vint;
                W.Return;
              ] );
        W.Unreachable;
      ];
  }

let rt_bytes_set () : W.func_type =
  {
    W.ftype_idx = t_bytes_set;
    flocals = [ (1, W.I32); (1, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Void,
            bytes_of_vbytes 0
            @ [ W.Array_len t_bytes; W.Local_set 3 ]
            @ i64_of 1
            @ [
                W.I32_wrap_i64;
                W.Local_set 4;
                W.Local_get 4;
                W.I32_const 0;
                W.I32_lt_s;
                W.Local_get 4;
                W.Local_get 3;
                W.I32_ge;
                W.I32_or;
                W.Br_if 0;
              ]
            @ i64_of 2
            @ [ W.I64_const 0L; W.I64_lt_s; W.Br_if 0 ]
            @ i64_of 2
            @ [ W.I64_const 255L; W.I64_gt_s; W.Br_if 0 ]
            @ bytes_of_vbytes 0 @ [ W.Local_get 4 ] @ i64_of 2
            @ [ W.I32_wrap_i64; W.Array_set t_bytes; W.Local_get 2; W.Return ]
          );
        W.Unreachable;
      ];
  }

(* the little-endian multi-byte accessors share one body shape *)
let rt_bytes_le_get (width : int) : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (3, W.I32); (1, W.I64) ];
    fbody =
      [
        W.Block
          ( W.Void,
            bytes_of_vbytes 0
            @ [ W.Array_len t_bytes; W.Local_set 2 ]
            @ i64_of 1
            @ [
                W.I32_wrap_i64;
                W.Local_set 3;
                W.Local_get 3;
                W.I32_const 0;
                W.I32_lt_s;
                W.Local_get 3;
                W.I32_const width;
                W.I32_add;
                W.Local_get 2;
                W.I32_gt;
                W.I32_or;
                W.Br_if 0;
                W.I64_const 0L;
                W.Local_set 5;
                W.I32_const 0;
                W.Local_set 4;
              ]
            @ [
                W.Loop
                  ( W.Void,
                    [ W.Local_get 5 ] @ bytes_of_vbytes 0
                    @ [
                        W.Local_get 3;
                        W.Local_get 4;
                        W.I32_add;
                        W.Array_get_u t_bytes;
                        W.I64_extend_i32_u;
                        W.Local_get 4;
                        W.I32_const 8;
                        W.I32_mul;
                        W.I64_extend_i32_s;
                        W.I64_shl;
                        W.I64_or;
                        W.Local_set 5;
                        W.Local_get 4;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_tee 4;
                        W.I32_const width;
                        W.I32_lt_s;
                        W.Br_if 0;
                      ] );
              ]
            @ [ W.Local_get 5; W.Struct_new t_vint; W.Return ] );
        W.Unreachable;
      ];
  }

let rt_bytes_le_set (width : int) : W.func_type =
  {
    W.ftype_idx = t_bytes_set;
    flocals = [ (3, W.I32) ];
    fbody =
      [
        W.Block
          ( W.Void,
            bytes_of_vbytes 0
            @ [ W.Array_len t_bytes; W.Local_set 3 ]
            @ i64_of 1
            @ [
                W.I32_wrap_i64;
                W.Local_set 4;
                W.Local_get 4;
                W.I32_const 0;
                W.I32_lt_s;
                W.Local_get 4;
                W.I32_const width;
                W.I32_add;
                W.Local_get 3;
                W.I32_gt;
                W.I32_or;
                W.Br_if 0;
                W.I32_const 0;
                W.Local_set 5;
              ]
            @ [
                W.Loop
                  ( W.Void,
                    bytes_of_vbytes 0
                    @ [ W.Local_get 4; W.Local_get 5; W.I32_add ]
                    @ i64_of 2
                    @ [
                        W.Local_get 5;
                        W.I32_const 8;
                        W.I32_mul;
                        W.I64_extend_i32_s;
                        W.I64_shr_u;
                        W.I64_const 255L;
                        W.I64_and;
                        W.I32_wrap_i64;
                        W.Array_set t_bytes;
                        W.Local_get 5;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_tee 5;
                        W.I32_const width;
                        W.I32_lt_s;
                        W.Br_if 0;
                      ] );
              ]
            @ i64_of 2
            @ [ W.Struct_new t_vint; W.Return ] );
        W.Unreachable;
      ];
  }

(* $vstring -> $vbytes: the copy keeps the two surfaces independent —
   mutating the bytes must never be observable through the string. *)
let rt_bytes_from_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
        W.Array_len t_bytes;
        W.Local_tee 3;
        W.Array_new_default t_bytes;
        W.Local_set 1;
        W.Local_get 0;
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        (* the copy loop is entered only when there is something to
           copy — the loop's exit check is at its end, so a zero
           length must not enter it at all *)
        W.Local_get 3;
        W.Local_get 1;
        W.Array_len t_bytes;
        W.I32_lt_s;
        W.If
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 1;
                    W.Local_get 3;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Array_get_u t_bytes;
                    W.Array_set t_bytes;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_tee 3;
                    W.Local_get 1;
                    W.Array_len t_bytes;
                    W.I32_lt_s;
                    W.Br_if 0;
                  ] );
            ],
            [] );
        W.Local_get 1;
        W.Struct_new t_vbytes;
      ];
  }

(* $vbytes -> $vstring: same copy discipline, the other direction. *)
let rt_bytes_to_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (1, W.I32) ];
    fbody =
      bytes_of_vbytes 0
      @ [
          W.Array_len t_bytes;
          W.Local_tee 3;
          W.Array_new_default t_bytes;
          W.Local_set 1;
        ]
      @ bytes_of_vbytes 0
      @ [ W.Local_set 2; W.I32_const 0; W.Local_set 3 ]
      @ [
          (* entered only when there is something to copy — the loop's
             exit check is at its end, so a zero length must not enter
             it at all *)
          W.Local_get 3;
          W.Local_get 1;
          W.Array_len t_bytes;
          W.I32_lt_s;
          W.If
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 1;
                      W.Local_get 3;
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Array_get_u t_bytes;
                      W.Array_set t_bytes;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_tee 3;
                      W.Local_get 1;
                      W.Array_len t_bytes;
                      W.I32_lt_s;
                      W.Br_if 0;
                    ] );
              ],
              [] );
        ]
      @ [ W.Local_get 1; W.Struct_new t_vstring ];
  }

(* $vbytes -> $vstring of its lowercase hex, two characters per byte:
   [0-9a-f] by d + 48 + 39*((d+6)>>4). *)
let rt_bytes_to_hex () : W.func_type =
  let digit () =
    [
      W.Local_get 5;
      W.I32_const 48;
      W.I32_add;
      W.Local_get 5;
      W.I32_const 6;
      W.I32_add;
      W.I32_const 4;
      W.I32_shr_u;
      W.I32_const 39;
      W.I32_mul;
      W.I32_add;
    ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
      ];
    fbody =
      (* the output: two zeroed bytes per input byte *)
      (bytes_of_vbytes 0
      @ [
          W.Array_len t_bytes;
          W.I32_const 2;
          W.I32_mul;
          W.Array_new_default t_bytes;
          W.Local_set 1;
        ])
      (* the input array, then the index at zero *)
      @ bytes_of_vbytes 0
      @ [ W.Local_set 2; W.I32_const 0; W.Local_set 3 ]
      @ [
          W.Local_get 3;
          W.Local_get 2;
          W.Array_len t_bytes;
          W.I32_lt_s;
          W.If
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Array_get_u t_bytes;
                      W.Local_set 4;
                      (* out[2i]: the high nibble *)
                      W.Local_get 1;
                      W.Local_get 3;
                      W.I32_const 2;
                      W.I32_mul;
                      W.Local_get 4;
                      W.I32_const 4;
                      W.I32_shr_u;
                      W.Local_set 5;
                    ]
                    @ digit ()
                    @ [
                        W.Array_set t_bytes;
                        (* out[2i+1]: the low nibble *)
                        W.Local_get 1;
                        W.Local_get 3;
                        W.I32_const 2;
                        W.I32_mul;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_get 4;
                        W.I32_const 15;
                        W.I32_and;
                        W.Local_set 5;
                      ]
                    @ digit ()
                    @ [
                        W.Array_set t_bytes;
                        W.Local_get 3;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_tee 3;
                        W.Local_get 2;
                        W.Array_len t_bytes;
                        W.I32_lt_s;
                        W.Br_if 0;
                      ] );
              ],
              [] );
        ]
      @ [ W.Local_get 1; W.Struct_new t_vstring ];
  }

(* $vbytes -> $vstring spelling "Bytes[N]": "Bytes[" lives at scratch
   60000, the digits of N from 60006 on, the bracket after them. *)
let rt_bytes_label () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      (* "Bytes[" *)
      [
        W.I32_const 66;
        W.I32_const 121;
        W.I32_const 116;
        W.I32_const 101;
        W.I32_const 115;
        W.I32_const 91;
        W.Array_new_fixed (t_bytes, 6);
      ]
      (* the length, rendered by int_str *)
      @ bytes_of_vbytes 0
      @ [
          W.Array_len t_bytes;
          W.I64_extend_i32_s;
          W.Call (rt "int_str");
          W.Call (rt "strcat");
        ]
      (* "]" *)
      @ [ W.I32_const 93; W.Array_new_fixed (t_bytes, 1); W.Call (rt "strcat") ]
      @ [ W.Struct_new t_vstring ];
  }

let rt_cmp (op : string) (int_body : W.instr list) (float_body : W.instr list)
    (string_body : W.instr list) : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            both_byte 0 1,
            i64_of_byte 0 @ i64_of_byte 1 @ int_body,
            [
              W.If_else
                ( W.Result W.Anyref,
                  both_int 0 1,
                  i64_of 0 @ i64_of 1 @ int_body,
                  [
                    W.If_else
                      ( W.Result W.Anyref,
                        [
                          W.Local_get 0;
                          W.Ref_test t_vstring;
                          W.Local_get 1;
                          W.Ref_test t_vstring;
                          W.I32_and;
                        ],
                        string_body,
                        [
                          W.If_else
                            ( W.Result W.Anyref,
                              both_float 0 1,
                              f64_of 0 @ f64_of 1 @ float_body,
                              op_mismatch op "two numbers" 0 1 );
                        ] );
                  ] );
            ] );
      ];
  }

(* The strings' arm rides the sort's compare (mode 2: byte order, the
   shorter length settling a matched prefix) with the operator's own
   sign test against its -1/0/1. The wat vocabulary has no i32.le_s —
   `<= 0` rides `< 1`. *)
let rt_string_cmp (tail : W.instr list) : W.instr list =
  [ W.Local_get 0; W.Local_get 1; W.I32_const 2; W.Call (rt "emo_cmp") ]
  @ tail @ [ W.Struct_new t_vbool ]

let rt_lt () =
  rt_cmp "<"
    [ W.I64_lt_s; W.Struct_new t_vbool ]
    [ W.F64_lt; W.Struct_new t_vbool ]
    (rt_string_cmp [ W.I32_const 0; W.I32_lt_s ])

let rt_le () =
  rt_cmp "<="
    [ W.I64_le_s; W.Struct_new t_vbool ]
    [ W.F64_le; W.Struct_new t_vbool ]
    (rt_string_cmp [ W.I32_const 1; W.I32_lt_s ])

let rt_gt () =
  rt_cmp ">"
    [ W.I64_gt_s; W.Struct_new t_vbool ]
    [ W.F64_gt; W.Struct_new t_vbool ]
    (rt_string_cmp [ W.I32_const 0; W.I32_gt ])

let rt_ge () =
  rt_cmp ">="
    [ W.I64_ge_s; W.Struct_new t_vbool ]
    [ W.F64_ge; W.Struct_new t_vbool ]
    (rt_string_cmp [ W.I32_const 0; W.I32_ge ])

(* eq: primitives by content via deep_eq, boxed $vbool *)
(* Equality over the program's shapes, built per module: primitives
   and strings by value, enums by both interned names, instances
   field-wise per struct (each arm reads its operands from locals —
   the if's arms cannot see the caller's stack). eq and ne box the
   i32; deep_eq returns it raw and recurses through its fixed index. *)
let rt_equality_funcs (env : env) : W.func_type * W.func_type * W.func_type =
  let rec fold_and = function
    | [] -> [ W.I32_const 1 ]
    | [ x ] -> x
    | x :: rest -> x @ fold_and rest @ [ W.I32_and ]
  in
  let both t a b =
    [ W.Local_get a; W.Ref_test t; W.Local_get b; W.Ref_test t; W.I32_and ]
  in
  let prim t =
    [
      W.Local_get 0;
      W.Ref_cast t;
      W.Struct_get (t, 0);
      W.Local_get 1;
      W.Ref_cast t;
      W.Struct_get (t, 0);
    ]
  in
  (* an enum field is a $vstring: unwrap it to bytes *)
  let enum_bytes (local : int) (field : int) : W.instr list =
    [
      W.Local_get local;
      W.Ref_cast t_venum;
      W.Struct_get (t_venum, field);
      W.Ref_cast t_vstring;
      W.Struct_get (t_vstring, 0);
    ]
  in
  let struct_arms =
    List.filter_map
      (fun (cname, tidx) ->
        match List.assoc_opt cname env.struct_field with
        | Some fields ->
            let is_class = List.mem cname env.class_names in
            let produce =
              if is_class then
                [
                  W.Local_get 0;
                  W.Ref_cast tidx;
                  W.Local_get 1;
                  W.Ref_cast tidx;
                  W.Ref_eq;
                ]
              else
                fold_and
                  (List.map
                     (fun (_, fidx) ->
                       [
                         W.Local_get 0;
                         W.Ref_cast tidx;
                         W.Struct_get (tidx, fidx);
                         W.Local_get 1;
                         W.Ref_cast tidx;
                         W.Struct_get (tidx, fidx);
                         W.Call (rt "deep_eq");
                       ])
                     fields)
            in
            Some (both tidx 0 1, produce)
        | None -> None)
      env.struct_type
  in
  (* [items l] is the element array operand [l] holds and [length l] its
     live length: the array and tuple arms read an array, the builder arm
     reads the builder's backing array and its size. *)
  let seq_arms (items : int -> W.instr list) (length : int -> W.instr list)
      (x : int) (y : int) =
    (* lengths equal, then element-wise deep_eq; the differ exit lands
       past the inner block, the equal exit carries 1 to the outer. The
       operands ride [x] and [y] — the tuple arm spills its unwrapped
       element arrays into spare locals and calls this a second time,
       so a tuple compares element-wise like an array does. *)
    [
      W.Block
        ( W.Result W.I32,
          [
            W.Block
              ( W.Void,
                length x @ [ W.Local_set 2 ] @ length y
                @ [
                    W.Local_get 2;
                    W.I32_ne;
                    W.Br_if 0;
                    W.I32_const 0;
                    W.Local_set 3;
                    W.Loop
                      ( W.Void,
                        [
                          W.I32_const 1;
                          W.Local_get 3;
                          W.Local_get 2;
                          W.I32_ge;
                          W.Br_if 2;
                        ]
                        @ items x
                        @ [ W.Local_get 3; W.Array_get t_anyarray ]
                        @ items y
                        @ [
                            W.Local_get 3;
                            W.Array_get t_anyarray;
                            W.Call (rt "deep_eq");
                            W.I32_eqz;
                            W.Br_if 1;
                            W.Local_get 3;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 3;
                            W.Br 0;
                          ] );
                  ] );
            W.I32_const 0;
          ] );
    ]
  in
  let array_arms (x : int) (y : int) =
    seq_arms
      (fun l -> [ W.Local_get l; W.Ref_cast t_anyarray ])
      (fun l ->
        [ W.Local_get l; W.Ref_cast t_anyarray; W.Array_len t_anyarray ])
      x y
  in
  (* A builder is its backing array in field 0 and its live size in
     field 1: the elements compare like an array's, over the pushed
     prefix alone — the spare room past the size is never read. *)
  let builder_arm =
    let items l =
      [
        W.Local_get l;
        W.Ref_cast t_vbuilder;
        W.Struct_get (t_vbuilder, 0);
        W.Ref_cast t_anyarray;
      ]
    in
    let length l =
      [ W.Local_get l; W.Ref_cast t_vbuilder; W.Struct_get (t_vbuilder, 1) ]
    in
    seq_arms items length 0 1
  in
  let bytes_arm =
    (* both receivers are $vbytes: lengths equal, then every i8 pair *)
    [
      W.Block
        ( W.Result W.I32,
          [
            W.Block
              ( W.Void,
                bytes_of_vbytes 0
                @ [ W.Array_len t_bytes; W.Local_set 2 ]
                @ bytes_of_vbytes 1
                @ [
                    W.Array_len t_bytes;
                    W.Local_get 2;
                    W.I32_ne;
                    W.Br_if 0;
                    W.I32_const 0;
                    W.Local_set 3;
                    W.Loop
                      ( W.Void,
                        [
                          W.I32_const 1;
                          W.Local_get 3;
                          W.Local_get 2;
                          W.I32_ge;
                          W.Br_if 2;
                        ]
                        @ bytes_of_vbytes 0
                        @ [ W.Local_get 3; W.Array_get_u t_bytes ]
                        @ bytes_of_vbytes 1
                        @ [
                            W.Local_get 3;
                            W.Array_get_u t_bytes;
                            W.I32_ne;
                            W.Br_if 1;
                            W.Local_get 3;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 3;
                            W.Br 0;
                          ] );
                  ] );
            W.I32_const 0;
          ] );
    ]
  in
  let list_arm =
    (* both receivers are $vlist: sizes equal, then the node chains
       walk in lockstep (locals 3/4 hold the cursors). *)
    [
      W.Block
        ( W.Result W.I32,
          [
            W.Block
              ( W.Void,
                [
                  W.Local_get 0;
                  W.Ref_cast t_vlist;
                  W.Struct_get (t_vlist, 2);
                  W.Local_get 1;
                  W.Ref_cast t_vlist;
                  W.Struct_get (t_vlist, 2);
                  W.I32_ne;
                  W.Br_if 0;
                  W.Local_get 0;
                  W.Ref_cast t_vlist;
                  W.Struct_get (t_vlist, 0);
                  W.Local_set 4;
                  W.Local_get 1;
                  W.Ref_cast t_vlist;
                  W.Struct_get (t_vlist, 0);
                  W.Local_set 5;
                  W.Loop
                    ( W.Void,
                      [
                        (* both exhausted: equal — leave the outer block
                           with 1 *)
                        W.I32_const 1;
                        W.Local_get 4;
                        W.Ref_is_null;
                        W.Local_get 5;
                        W.Ref_is_null;
                        W.I32_and;
                        W.Br_if 2;
                        (* one exhausted: lengths lied — differ *)
                        W.Local_get 4;
                        W.Ref_is_null;
                        W.Local_get 5;
                        W.Ref_is_null;
                        W.I32_xor;
                        W.Br_if 1;
                        W.Local_get 4;
                        W.Ref_cast t_lnode;
                        W.Struct_get (t_lnode, 0);
                        W.Local_get 5;
                        W.Ref_cast t_lnode;
                        W.Struct_get (t_lnode, 0);
                        W.Call (rt "deep_eq");
                        W.I32_eqz;
                        W.Br_if 1;
                        W.Local_get 4;
                        W.Ref_cast t_lnode;
                        W.Struct_get (t_lnode, 2);
                        W.Local_set 4;
                        W.Local_get 5;
                        W.Ref_cast t_lnode;
                        W.Struct_get (t_lnode, 2);
                        W.Local_set 5;
                        W.Br 0;
                      ] );
                ] );
            W.I32_const 0;
          ] );
    ]
  in
  let map_arm =
    (* both receivers are $vmap: sizes equal, then every key of the left
       finds its key in the right with a deep-equal value — order is
       presentation. Locals: 2 left count, 3 left index, 6 right count,
       7 right index. The scan block is what a found key's "keep
       looking" branches to: a br to a loop label would restart the
       outer loop, not leave the inner one. *)
    [
      W.Block
        ( W.Result W.I32,
          [
            W.Block
              ( W.Void,
                [
                  W.Local_get 0;
                  W.Ref_cast t_vmap;
                  W.Struct_get (t_vmap, 2);
                  W.Local_set 2;
                  W.Local_get 1;
                  W.Ref_cast t_vmap;
                  W.Struct_get (t_vmap, 2);
                  W.Local_set 6;
                  W.Local_get 6;
                  W.Local_get 2;
                  W.I32_ne;
                  W.Br_if 0;
                  W.I32_const 0;
                  W.Local_set 3;
                  W.Block
                    ( W.Void,
                      [
                        W.Loop
                          ( W.Void,
                            [
                              W.I32_const 1;
                              W.Local_get 3;
                              W.Local_get 2;
                              W.I32_ge;
                              W.Br_if 3;
                              W.I32_const 0;
                              W.Local_set 7;
                              W.Block
                                ( W.Void,
                                  [
                                    W.Loop
                                      ( W.Void,
                                        [
                                          W.Local_get 7;
                                          W.Local_get 6;
                                          W.I32_ge;
                                          W.Br_if 3;
                                          W.Local_get 0;
                                          W.Ref_cast t_vmap;
                                          W.Struct_get (t_vmap, 0);
                                          W.Ref_cast t_anyarray;
                                          W.Local_get 3;
                                          W.Array_get t_anyarray;
                                          W.Local_get 1;
                                          W.Ref_cast t_vmap;
                                          W.Struct_get (t_vmap, 0);
                                          W.Ref_cast t_anyarray;
                                          W.Local_get 7;
                                          W.Array_get t_anyarray;
                                          W.Call (rt "map_key_eq");
                                          W.If
                                            ( W.Void,
                                              [
                                                W.Local_get 0;
                                                W.Ref_cast t_vmap;
                                                W.Struct_get (t_vmap, 1);
                                                W.Ref_cast t_anyarray;
                                                W.Local_get 3;
                                                W.Array_get t_anyarray;
                                                W.Local_get 1;
                                                W.Ref_cast t_vmap;
                                                W.Struct_get (t_vmap, 1);
                                                W.Ref_cast t_anyarray;
                                                W.Local_get 7;
                                                W.Array_get t_anyarray;
                                                W.Call (rt "deep_eq");
                                                W.I32_eqz;
                                                W.Br_if 4;
                                                W.Br 2;
                                              ],
                                              [] );
                                          W.Local_get 7;
                                          W.I32_const 1;
                                          W.I32_add;
                                          W.Local_set 7;
                                          W.Br 0;
                                        ] );
                                  ] );
                              W.Local_get 3;
                              W.I32_const 1;
                              W.I32_add;
                              W.Local_set 3;
                              W.Br 0;
                            ] );
                      ] );
                ] );
            W.I32_const 0;
          ] );
    ]
  in
  let arms =
    [
      (both t_vint 0 1, i64_of 0 @ i64_of 1 @ [ W.I64_eq ]);
      (both t_vvoid 0 1, [ W.I32_const 1 ]);
      (both t_vpid 0 1, prim t_vpid @ [ W.I32_eq ]);
      (both t_vbyte 0 1, i64_of_byte 0 @ i64_of_byte 1 @ [ W.I64_eq ]);
      (both t_vfloat 0 1, prim t_vfloat @ [ W.F64_eq ]);
      (both t_vbool 0 1, prim t_vbool @ [ W.I32_eq ]);
      (both t_vchar 0 1, prim t_vchar @ [ W.I32_eq ]);
      (both t_vstring 0 1, bytes_of 0 @ bytes_of 1 @ [ W.Call (rt "str_eq") ]);
      ( both t_venum 0 1,
        enum_bytes 0 0 @ enum_bytes 1 0
        @ [ W.Call (rt "str_eq") ]
        @ enum_bytes 0 1 @ enum_bytes 1 1
        @ [ W.Call (rt "str_eq"); W.I32_and ] );
      (both t_anyarray 0 1, array_arms 0 1);
      ( both t_vtuple 0 1,
        (* a tuple is its element array in field 0: spill both, then
           the array comparison runs unchanged on the spares — the
           spares are the two locals the tuple arm adds, past the
           list arm's 6 and 7 *)
        [
          W.Local_get 0;
          W.Ref_cast t_vtuple;
          W.Struct_get (t_vtuple, 0);
          W.Local_set 8;
          W.Local_get 1;
          W.Ref_cast t_vtuple;
          W.Struct_get (t_vtuple, 0);
          W.Local_set 9;
        ]
        @ array_arms 8 9 );
      (both t_vbytes 0 1, bytes_arm);
      (both t_vlist 0 1, list_arm);
      (both t_vmap 0 1, map_arm);
      ( both t_vatomic 0 1,
        [
          W.Local_get 0;
          W.Ref_cast t_vatomic;
          W.Struct_get (t_vatomic, 0);
          W.Local_get 1;
          W.Ref_cast t_vatomic;
          W.Struct_get (t_vatomic, 0);
          W.Call (rt "deep_eq");
        ] );
      (* a box compares by the value it holds, the way an atomic cell
         does *)
      ( both t_vbox 0 1,
        [
          W.Local_get 0;
          W.Ref_cast t_vbox;
          W.Struct_get (t_vbox, 0);
          W.Local_get 1;
          W.Ref_cast t_vbox;
          W.Struct_get (t_vbox, 0);
          W.Call (rt "deep_eq");
        ] );
      (both t_vbuilder 0 1, builder_arm);
    ]
    @ struct_arms
  in
  let rec chain = function
    | [] -> [ W.I32_const 0 ]
    | (test, produce) :: rest ->
        [ W.If_else (W.Result W.I32, test, produce, chain rest) ]
  in
  let body = chain arms in
  ( {
      W.ftype_idx = t_numop;
      flocals =
        [
          (2, W.I32);
          (2, W.RefNull t_lnode);
          (2, W.I32);
          (1, W.RefNull t_anyarray);
          (1, W.RefNull t_anyarray);
        ];
      fbody = body @ [ W.Struct_new t_vbool ];
    },
    {
      W.ftype_idx = t_numop;
      flocals =
        [
          (2, W.I32);
          (2, W.RefNull t_lnode);
          (2, W.I32);
          (1, W.RefNull t_anyarray);
          (1, W.RefNull t_anyarray);
        ];
      fbody = body @ [ W.I32_eqz; W.Struct_new t_vbool ];
    },
    {
      W.ftype_idx = t_sig2;
      flocals =
        [
          (2, W.I32);
          (2, W.RefNull t_lnode);
          (2, W.I32);
          (1, W.RefNull t_anyarray);
          (1, W.RefNull t_anyarray);
        ];
      fbody = body;
    } )

(* The send snapshot's deep copy (T52.3): every mutable kind in a
   message — Box, Map, List, ArrayBuilder, Tuple, Array, Bytes, and a
   struct instance's fields — reaches the mailbox rebuilt, so a write on
   either side of the boundary stays unobservable to the other. The
   immutable kinds ($vint, $vfloat, $vbool, $vchar, $vstring, $venum,
   closures) and Pid fall through as the same reference. The rule is
   the interpreter's `snapshot` and the c runtime's `emo_deep_copy`; a
   map copy inserts in index order, which is the insertion order, and
   a list or builder copy goes through push_back/builder_push, whose
   doubling keeps the fresh buffer ordinary. Locals: 1 map, 2 fresh
   aggregate, 3 i, 4 list, 5 cursor, 6/7 array, 8/9 bytes, 10 len,
   11 instance. *)
let rt_deep_copy_func (env : env) : W.func_type =
  let passes t = [ W.Local_get 0; W.Ref_test t ] in
  let copy_orig_global =
    1 + (2 * List.length env.consts) + List.length env.gvars + 2
  in
  let copy_new_global = copy_orig_global + 1 in
  let copy_count_global = copy_orig_global + 2 in
  let copy_active_global = copy_orig_global + 3 in
  let struct_arms =
    List.filter_map
      (fun (cname, tidx) ->
        match List.assoc_opt cname env.struct_field with
        | Some fields ->
            (* the struct stays, the fields are copied: struct.new_default
               leaves every field null — the layout's pad dummies among
               them — and the real fields store one by one. The scratch
               is an anyref, so each store casts it back to the struct —
               struct.set wants the narrow reference *)
            let copy_fields =
              List.concat_map
                (fun (_, fidx) ->
                  [
                    W.Local_get 11;
                    W.Ref_cast tidx;
                    W.Local_get 0;
                    W.Ref_cast tidx;
                    W.Struct_get (tidx, fidx);
                    W.Call (rt "deep_copy");
                    W.Struct_set (tidx, fidx);
                  ])
                fields
              @ [ W.Local_get 11 ]
            in
            let produce =
              if not (List.mem cname env.class_names) then
                [ W.Struct_new_default tidx; W.Local_set 11 ] @ copy_fields
              else
                [
                  W.I32_const 0;
                  W.Local_set 14;
                  W.I32_const 0;
                  W.Local_set 15;
                  W.Block
                    ( W.Void,
                      [
                        W.Loop
                          ( W.Void,
                            [
                              W.Local_get 14;
                              W.Global_get copy_count_global;
                              W.I32_ge;
                              W.Br_if 1;
                              W.Global_get copy_orig_global;
                              W.Ref_cast t_anyarray;
                              W.Local_get 14;
                              W.Array_get t_anyarray;
                              W.Ref_test tidx;
                              W.If
                                ( W.Void,
                                  [
                                    W.Global_get copy_orig_global;
                                    W.Ref_cast t_anyarray;
                                    W.Local_get 14;
                                    W.Array_get t_anyarray;
                                    W.Ref_cast tidx;
                                    W.Local_get 0;
                                    W.Ref_cast tidx;
                                    W.Ref_eq;
                                    W.If
                                      ( W.Void,
                                        [
                                          W.Global_get copy_new_global;
                                          W.Ref_cast t_anyarray;
                                          W.Local_get 14;
                                          W.Array_get t_anyarray;
                                          W.Local_set 13;
                                          W.I32_const 1;
                                          W.Local_set 15;
                                        ],
                                        [] );
                                  ],
                                  [] );
                              W.Local_get 14;
                              W.I32_const 1;
                              W.I32_add;
                              W.Local_set 14;
                              W.Br 0;
                            ] );
                      ] );
                  W.If_else
                    ( W.Result W.Anyref,
                      [ W.Local_get 15 ],
                      [ W.Local_get 13 ],
                      [ W.Struct_new_default tidx; W.Local_set 11 ]
                      @ [ W.Local_get 11; W.Local_set 13 ]
                      @ [
                          W.Global_get copy_orig_global;
                          W.Ref_cast t_anyarray;
                          W.Global_get copy_count_global;
                          W.Local_get 0;
                          W.Array_set t_anyarray;
                          W.Global_get copy_new_global;
                          W.Ref_cast t_anyarray;
                          W.Global_get copy_count_global;
                          W.Local_get 11;
                          W.Array_set t_anyarray;
                          W.Global_get copy_count_global;
                          W.I32_const 1;
                          W.I32_add;
                          W.Global_set copy_count_global;
                        ]
                      @ copy_fields );
                ]
            in
            Some (passes tidx, produce)
        | None -> None)
      env.struct_type
  in
  let arms =
    [
      (* the one declared exception (CHECK.md, the atomic memory model):
         the copy is the handle to the same cell *)
      (passes t_vatomic, [ W.Local_get 0 ]);
      ( passes t_vbox,
        [
          W.Local_get 0;
          W.Ref_cast t_vbox;
          W.Struct_get (t_vbox, 0);
          W.Call (rt "deep_copy");
          W.Struct_new t_vbox;
        ] );
      ( passes t_vmap,
        [ W.Call (rt "map_new"); W.Local_set 2 ]
        @ [
            W.Local_get 0;
            W.Ref_cast t_vmap;
            W.Local_set 1;
            W.I32_const 0;
            W.Local_set 3;
          ]
        @ [
            W.Block
              ( W.Void,
                [
                  W.Loop
                    ( W.Void,
                      [
                        W.Local_get 3;
                        W.Local_get 1;
                        W.Struct_get (t_vmap, 2);
                        W.I32_ge;
                        W.Br_if 1;
                        W.Local_get 2;
                        W.Local_get 1;
                        W.Struct_get (t_vmap, 0);
                        W.Ref_cast t_anyarray;
                        W.Local_get 3;
                        W.Array_get t_anyarray;
                        W.Local_get 1;
                        W.Struct_get (t_vmap, 1);
                        W.Ref_cast t_anyarray;
                        W.Local_get 3;
                        W.Array_get t_anyarray;
                        W.Call (rt "deep_copy");
                        W.Call (rt "map_set");
                        W.Drop;
                        W.Local_get 3;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_set 3;
                        W.Br 0;
                      ] );
                ] );
            W.Local_get 2;
          ] );
      ( passes t_vlist,
        [
          W.I32_const 0; W.Array_new_default t_anyarray; W.Call (rt "list_new");
        ]
        @ [
            W.Local_set 2;
            W.Local_get 0;
            W.Ref_cast t_vlist;
            W.Local_set 4;
            W.Local_get 4;
            W.Struct_get (t_vlist, 0);
            W.Local_set 5;
          ]
        @ [
            W.Block
              ( W.Void,
                [
                  W.Loop
                    ( W.Void,
                      [
                        W.Local_get 5;
                        W.Ref_is_null;
                        W.Br_if 1;
                        W.Local_get 2;
                        W.Local_get 5;
                        W.Struct_get (t_lnode, 0);
                        W.Call (rt "deep_copy");
                        W.Call (rt "list_push_back");
                        W.Drop;
                        W.Local_get 5;
                        W.Struct_get (t_lnode, 2);
                        W.Local_set 5;
                        W.Br 0;
                      ] );
                ] );
            W.Local_get 2;
          ] );
      ( passes t_vbuilder,
        [
          W.Call (rt "builder_new");
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 0;
                      W.Ref_cast t_vbuilder;
                      W.Struct_get (t_vbuilder, 1);
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 2;
                      W.Local_get 0;
                      W.Ref_cast t_vbuilder;
                      W.Struct_get (t_vbuilder, 0);
                      W.Ref_cast t_anyarray;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "deep_copy");
                      W.Call (rt "builder_push");
                      W.Drop;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 2;
        ] );
      ( passes t_vtuple,
        [
          W.Local_get 0;
          W.Ref_cast t_vtuple;
          W.Struct_get (t_vtuple, 0);
          W.Local_set 6;
          W.Local_get 6;
          W.Array_len t_anyarray;
          W.Array_new_default t_anyarray;
          W.Local_set 7;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 6;
                      W.Array_len t_anyarray;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 7;
                      W.Local_get 3;
                      W.Local_get 6;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "deep_copy");
                      W.Array_set t_anyarray;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 7;
          W.Struct_new t_vtuple;
        ] );
      ( passes t_anyarray,
        [
          W.Local_get 0;
          W.Ref_cast t_anyarray;
          W.Local_set 6;
          W.Local_get 6;
          W.Array_len t_anyarray;
          W.Array_new_default t_anyarray;
          W.Local_set 7;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 6;
                      W.Array_len t_anyarray;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 7;
                      W.Local_get 3;
                      W.Local_get 6;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "deep_copy");
                      W.Array_set t_anyarray;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 7;
        ] );
      ( passes t_vbytes,
        [
          W.Local_get 0;
          W.Ref_cast t_vbytes;
          W.Struct_get (t_vbytes, 0);
          W.Local_set 8;
          W.Local_get 8;
          W.Array_len t_bytes;
          W.Local_set 10;
          W.Local_get 10;
          W.Array_new_default t_bytes;
          W.Local_set 9;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 10;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 9;
                      W.Local_get 3;
                      W.Local_get 8;
                      W.Local_get 3;
                      W.Array_get_u t_bytes;
                      W.Array_set t_bytes;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 9;
          W.Struct_new t_vbytes;
        ] );
    ]
    @ struct_arms
  in
  let rec chain = function
    | [] -> [ W.Local_get 0 ]
    | (test, produce) :: rest ->
        [ W.If_else (W.Result W.Anyref, test, produce, chain rest) ]
  in
  let wrapper =
    [
      W.I32_const 0;
      W.Local_set 12;
      W.Global_get copy_active_global;
      W.I32_eqz;
      W.If
        ( W.Void,
          [
            W.I32_const 1;
            W.Local_set 12;
            W.I32_const 0;
            W.Global_set copy_count_global;
            W.I32_const 1;
            W.Global_set copy_active_global;
            W.Global_get copy_orig_global;
            W.Ref_is_null;
            W.If
              ( W.Void,
                [
                  W.I32_const 1024;
                  W.Array_new_default t_anyarray;
                  W.Global_set copy_orig_global;
                ],
                [] );
            W.Global_get copy_new_global;
            W.Ref_is_null;
            W.If
              ( W.Void,
                [
                  W.I32_const 1024;
                  W.Array_new_default t_anyarray;
                  W.Global_set copy_new_global;
                ],
                [] );
          ],
          [] );
    ]
  in
  let finish =
    [
      W.Local_set 13;
      W.Local_get 12;
      W.If (W.Void, [ W.I32_const 0; W.Global_set copy_active_global ], []);
      W.Local_get 13;
    ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_vmap);
        (1, W.Anyref);
        (1, W.I32);
        (1, W.RefNull t_vlist);
        (1, W.RefNull t_lnode);
        (2, W.RefNull t_anyarray);
        (2, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.Anyref);
        (1, W.I32);
        (1, W.Anyref);
        (1, W.I32);
        (1, W.I32);
      ];
    fbody = wrapper @ chain arms @ finish;
  }

(* append(xs, v) -> a new array: every element copied, v at the end.
   Arrays are never mutated. Locals: 2 src, 3 elem, 4 fresh, 5 i. *)
let rt_append () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals =
      [
        (1, W.RefNull t_anyarray);
        (1, W.Anyref);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_anyarray;
        W.Local_set 2;
        W.Local_get 1;
        W.Local_set 3;
        W.Local_get 2;
        W.Array_len t_anyarray;
        W.I32_const 1;
        W.I32_add;
        W.Array_new_default t_anyarray;
        W.Local_set 4;
        W.I32_const 0;
        W.Local_set 5;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    (* exhausted: the copy is done *)
                    W.Local_get 5;
                    W.Local_get 2;
                    W.Array_len t_anyarray;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 4;
                    W.Local_get 5;
                    W.Local_get 2;
                    W.Local_get 5;
                    W.Array_get t_anyarray;
                    W.Array_set t_anyarray;
                    W.Local_get 5;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 5;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 4;
        W.Local_get 2;
        W.Array_len t_anyarray;
        W.Local_get 3;
        W.Array_set t_anyarray;
        W.Local_get 4;
      ];
  }

(* emo_cmp(a, b, mode) -> i32: the sort's three-way compare, the mode
   the emitter passes from the array's static element type (0 Int64,
   1 Float64, 2 String, 3 Byte, 4 Char, 5 Bool — a Byte is a $vint, so
   0 and 3 share the arm). Floats answer `<` twice, then the NaN rule
   the whole language answers: a NaN sorts after every number, two
   NaNs equal. Locals: two f64 words, two byte arrays, six i32
   counters, two i64 words, two more i32 words. *)
let rt_emo_cmp ~t_sig () : W.func_type =
  {
    W.ftype_idx = t_sig;
    flocals =
      [
        (1, W.F64);
        (1, W.F64);
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I64);
        (1, W.I64);
        (1, W.I32);
        (1, W.I32);
      ];
    fbody =
      (* the shared three-way shape: `<` on (a,b), then `<` on (b,a) *)
      (let three_way ~lt_ab ~lt_ba =
         [
           W.If_else
             ( W.Result W.I32,
               lt_ab,
               [ W.I32_const (-1) ],
               [
                 W.If_else
                   (W.Result W.I32, lt_ba, [ W.I32_const 1 ], [ W.I32_const 0 ]);
               ] );
         ]
       in
       let mode_is n = [ W.Local_get 2; W.I32_const n; W.I32_eq ] in
       let f64_arm () =
         (* `<` twice, then the NaN rule: a NaN sorts after every
           number, two NaNs equal — the total order every target
           agrees on *)
         let x_nan = [ W.Local_get 3; W.Local_get 3; W.F64_eq; W.I32_eqz ] in
         let y_nan = [ W.Local_get 4; W.Local_get 4; W.F64_eq; W.I32_eqz ] in
         [
           W.Local_get 0;
           W.Ref_cast t_vfloat;
           W.Struct_get (t_vfloat, 0);
           W.Local_set 3;
           W.Local_get 1;
           W.Ref_cast t_vfloat;
           W.Struct_get (t_vfloat, 0);
           W.Local_set 4;
         ]
         @ [
             W.If_else
               ( W.Result W.I32,
                 [ W.Local_get 3; W.Local_get 4; W.F64_lt ],
                 [ W.I32_const (-1) ],
                 [
                   W.If_else
                     ( W.Result W.I32,
                       [ W.Local_get 4; W.Local_get 3; W.F64_lt ],
                       [ W.I32_const 1 ],
                       [
                         W.If_else
                           ( W.Result W.I32,
                             x_nan,
                             [
                               W.If_else
                                 ( W.Result W.I32,
                                   y_nan,
                                   [ W.I32_const 0 ],
                                   [ W.I32_const 1 ] );
                             ],
                             [
                               W.If_else
                                 ( W.Result W.I32,
                                   y_nan,
                                   [ W.I32_const (-1) ],
                                   [ W.I32_const 0 ] );
                             ] );
                       ] );
                 ] );
           ]
       in
       let string_arm () =
         [
           W.Local_get 0;
           W.Ref_cast t_vstring;
           W.Struct_get (t_vstring, 0);
           W.Local_set 5;
           W.Local_get 1;
           W.Ref_cast t_vstring;
           W.Struct_get (t_vstring, 0);
           W.Local_set 6;
           W.Local_get 5;
           W.Array_len t_bytes;
           W.Local_set 7;
           W.Local_get 6;
           W.Array_len t_bytes;
           W.Local_set 8;
           (* m = the shorter length *)
           W.If_else
             ( W.Result W.I32,
               [ W.Local_get 7; W.Local_get 8; W.I32_lt_s ],
               [ W.Local_get 7 ],
               [ W.Local_get 8 ] );
           W.Local_set 9;
           W.I32_const 0;
           W.Local_set 10;
           W.Block
             ( W.Void,
               [
                 W.Loop
                   ( W.Void,
                     [
                       (* exhausted: the prefix matched, the lengths
                         settle it *)
                       W.Local_get 10;
                       W.Local_get 9;
                       W.I32_ge;
                       W.Br_if 1;
                       W.Local_get 5;
                       W.Local_get 10;
                       W.Array_get_u t_bytes;
                       W.Local_set 11;
                       W.Local_get 6;
                       W.Local_get 10;
                       W.Array_get_u t_bytes;
                       W.Local_set 12;
                       (* a differing byte answers the byte compare *)
                       W.If_else
                         ( W.Void,
                           [ W.Local_get 11; W.Local_get 12; W.I32_eq ],
                           [],
                           three_way
                             ~lt_ab:
                               [ W.Local_get 11; W.Local_get 12; W.I32_lt_s ]
                             ~lt_ba:
                               [ W.Local_get 12; W.Local_get 11; W.I32_lt_s ]
                           @ [ W.Return ] );
                       W.Local_get 10;
                       W.I32_const 1;
                       W.I32_add;
                       W.Local_set 10;
                       W.Br 0;
                     ] );
               ] );
         ]
         @ three_way
             ~lt_ab:[ W.Local_get 7; W.Local_get 8; W.I32_lt_s ]
             ~lt_ba:[ W.Local_get 8; W.Local_get 7; W.I32_lt_s ]
       in
       let word32_arm ~t () =
         [
           W.Local_get 0;
           W.Ref_cast t;
           W.Struct_get (t, 0);
           W.Local_set 15;
           W.Local_get 1;
           W.Ref_cast t;
           W.Struct_get (t, 0);
           W.Local_set 16;
         ]
         @ three_way
             ~lt_ab:[ W.Local_get 15; W.Local_get 16; W.I32_lt_s ]
             ~lt_ba:[ W.Local_get 16; W.Local_get 15; W.I32_lt_s ]
       in
       let word64_arm ~t () =
         [
           W.Local_get 0;
           W.Ref_cast t;
           W.Struct_get (t, 0);
           W.Local_set 13;
           W.Local_get 1;
           W.Ref_cast t;
           W.Struct_get (t, 0);
           W.Local_set 14;
         ]
         @ three_way
             ~lt_ab:[ W.Local_get 13; W.Local_get 14; W.I64_lt_s ]
             ~lt_ba:[ W.Local_get 14; W.Local_get 13; W.I64_lt_s ]
       in
       [
         W.If_else
           ( W.Result W.I32,
             mode_is 1,
             f64_arm (),
             [
               W.If_else
                 ( W.Result W.I32,
                   mode_is 2,
                   string_arm (),
                   [
                     W.If_else
                       ( W.Result W.I32,
                         mode_is 4,
                         word32_arm ~t:t_vchar (),
                         [
                           W.If_else
                             ( W.Result W.I32,
                               mode_is 5,
                               word32_arm ~t:t_vbool (),
                               [
                                 W.If_else
                                   ( W.Result W.I32,
                                     mode_is 3,
                                     word64_arm ~t:t_vbyte (),
                                     word64_arm ~t:t_vint () );
                               ] );
                         ] );
                   ] );
             ] );
       ]);
  }

(* array_sort(arr, mode) -> anyref: bottom-up merge sort over a
   $anyarray, stable (a tie takes the left run's element), and value
   semantic — the answer is a fresh array even when nothing moves, the
   input only ever read. Two scratch arrays carry the passes, each
   alternating between them. Locals: six array refs, twelve i32
   words. *)
let rt_array_sort ~t_sig () : W.func_type =
  {
    W.ftype_idx = t_sig;
    flocals =
      [
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
      ];
    fbody =
      (* 2 src, 3 buf1, 4 from, 5 to, 6 buf2, 7 out, 8 swap; 9 n, 10
         width, 11 i, 12 mid, 13 end, 14 l, 15 r, 16 k, 17 cmp, 18 j *)
      (let store_to to_arr dst_idx src_arr src_idx =
         [
           W.Local_get to_arr;
           W.Local_get dst_idx;
           W.Local_get src_arr;
           W.Local_get src_idx;
           W.Array_get t_anyarray;
           W.Array_set t_anyarray;
         ]
       in
       let incr local =
         [ W.Local_get local; W.I32_const 1; W.I32_add; W.Local_set local ]
       in
       let run_copy ~guard ~body =
         W.Block
           ( W.Void,
             [ W.Loop (W.Void, guard @ (W.Br_if 1 :: body) @ [ W.Br 0 ]) ] )
       in
       let merge_pass =
         (* the two-run merge for [i, mid) and [mid, end), into
           to[k..end): the right run's element moves only when it is
           strictly smaller, which is the stability *)
         [
           run_copy
             ~guard:
               [
                 W.Local_get 15;
                 W.Local_get 13;
                 W.I32_ge;
                 W.Local_get 14;
                 W.Local_get 12;
                 W.I32_ge;
                 W.I32_or;
               ]
             ~body:
               ([
                  W.Local_get 4;
                  W.Local_get 15;
                  W.Array_get t_anyarray;
                  W.Local_get 4;
                  W.Local_get 14;
                  W.Array_get t_anyarray;
                  W.Local_get 1;
                  W.Call (rt "emo_cmp");
                  W.Local_set 17;
                  W.If_else
                    ( W.Void,
                      (* cmp >= 0 takes the left run's element — the tie
                       and the right-bigger case both keep the order *)
                      [ W.Local_get 17; W.I32_const 0; W.I32_ge ],
                      store_to 5 16 4 14 @ incr 14,
                      store_to 5 16 4 15 @ incr 15 );
                ]
               @ incr 16);
           run_copy
             ~guard:[ W.Local_get 14; W.Local_get 12; W.I32_ge ]
             ~body:(store_to 5 16 4 14 @ incr 14 @ incr 16);
           run_copy
             ~guard:[ W.Local_get 15; W.Local_get 13; W.I32_ge ]
             ~body:(store_to 5 16 4 15 @ incr 15 @ incr 16);
         ]
       in
       [
         W.Local_get 0;
         W.Ref_cast t_anyarray;
         W.Local_set 2;
         W.Local_get 2;
         W.Array_len t_anyarray;
         W.Local_set 9;
         (* out: a fresh array even when nothing moves — the value rule
           `append` lives by. Two scratches carry the passes, the
           input only ever read. *)
         W.Local_get 9;
         W.Array_new_default t_anyarray;
         W.Local_set 7;
         W.Local_get 9;
         W.Array_new_default t_anyarray;
         W.Local_set 3;
         W.Local_get 9;
         W.Array_new_default t_anyarray;
         W.Local_set 6;
         (* the elements copy into the first scratch *)
         W.I32_const 0;
         W.Local_set 18;
         run_copy
           ~guard:[ W.Local_get 18; W.Local_get 9; W.I32_ge ]
           ~body:(store_to 3 18 2 18 @ incr 18);
         W.Local_get 3;
         W.Local_set 4;
         W.Local_get 6;
         W.Local_set 5;
         W.I32_const 1;
         W.Local_set 10;
         W.Block
           ( W.Void,
             [
               W.Loop
                 ( W.Void,
                   [
                     W.Local_get 10;
                     W.Local_get 9;
                     W.I32_ge;
                     W.Br_if 1;
                     W.I32_const 0;
                     W.Local_set 11;
                     W.Block
                       ( W.Void,
                         [
                           W.Loop
                             ( W.Void,
                               [
                                 W.Local_get 11;
                                 W.Local_get 9;
                                 W.I32_ge;
                                 W.Br_if 1;
                                 (* mid = min(i + width, n) *)
                                 W.Local_get 11;
                                 W.Local_get 10;
                                 W.I32_add;
                                 W.Local_set 12;
                                 W.If_else
                                   ( W.Result W.I32,
                                     [
                                       W.Local_get 12; W.Local_get 9; W.I32_lt_s;
                                     ],
                                     [ W.Local_get 12 ],
                                     [ W.Local_get 9 ] );
                                 W.Local_set 12;
                                 (* end = min(i + 2*width, n) *)
                                 W.Local_get 11;
                                 W.Local_get 10;
                                 W.I32_add;
                                 W.Local_get 10;
                                 W.I32_add;
                                 W.Local_set 13;
                                 W.If_else
                                   ( W.Result W.I32,
                                     [
                                       W.Local_get 13; W.Local_get 9; W.I32_lt_s;
                                     ],
                                     [ W.Local_get 13 ],
                                     [ W.Local_get 9 ] );
                                 W.Local_set 13;
                                 W.Local_get 11;
                                 W.Local_set 14;
                                 W.Local_get 12;
                                 W.Local_set 15;
                                 W.Local_get 11;
                                 W.Local_set 16;
                               ]
                               @ merge_pass
                               @ [
                                   W.Local_get 11;
                                   W.Local_get 10;
                                   W.I32_add;
                                   W.Local_get 10;
                                   W.I32_add;
                                   W.Local_set 11;
                                   W.Br 0;
                                 ] );
                         ] );
                     (* the passes alternate: from <-> to *)
                     W.Local_get 4;
                     W.Local_set 8;
                     W.Local_get 5;
                     W.Local_set 4;
                     W.Local_get 8;
                     W.Local_set 5;
                     W.Local_get 10;
                     W.I32_const 1;
                     W.I32_shl;
                     W.Local_set 10;
                     W.Br 0;
                   ] );
             ] );
         (* the sorted words land in `from` (the first scratch when no
           pass ran); walk them into out *)
         W.I32_const 0;
         W.Local_set 18;
         run_copy
           ~guard:[ W.Local_get 18; W.Local_get 9; W.I32_ge ]
           ~body:(store_to 7 18 4 18 @ incr 18);
         W.Local_get 7;
       ]);
  }

let rt_strcat () : W.func_type =
  {
    W.ftype_idx = t_strcat;
    flocals = [ (1, W.RefNull t_bytes); (2, W.I32); (3, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Array_len t_bytes;
        W.Local_get 1;
        W.Array_len t_bytes;
        W.I32_add;
        W.Array_new_default t_bytes;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 0;
                    W.Array_len t_bytes;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Local_get 0;
                    W.Local_get 3;
                    W.Array_get_u t_bytes;
                    W.Array_set t_bytes;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Block
          ( W.Void,
            [
              W.I32_const 0;
              W.Local_set 3;
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Array_len t_bytes;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Local_get 0;
                    W.Array_len t_bytes;
                    W.Local_get 3;
                    W.I32_add;
                    W.Local_get 1;
                    W.Local_get 3;
                    W.Array_get_u t_bytes;
                    W.Array_set t_bytes;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
      ];
  }

(* substring(recv, start, len) -> $vstring: the copy keeps the new
   string independent, and any out-of-bounds (start, len) traps — the
   same failure shape as the Bytes accessors. Locals: 3 src, 4 total,
   5 start, 6 count, 7 dest, 8 i. *)
let rt_str_substring () : W.func_type =
  {
    W.ftype_idx = t_bytes_set;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      [
        W.Block
          ( W.Void,
            bytes_of 0
            @ [
                W.Local_set 3; W.Local_get 3; W.Array_len t_bytes; W.Local_set 4;
              ]
            @ i64_of 1
            @ [ W.I64_const 0L; W.I64_lt_s; W.Br_if 0 ]
            @ i64_of 2
            @ [ W.I64_const 0L; W.I64_lt_s; W.Br_if 0 ]
            @ i64_of 1 @ i64_of 2
            @ [
                W.I64_add;
                W.Local_get 4;
                W.I64_extend_i32_u;
                W.I64_gt_s;
                W.Br_if 0;
              ]
            @ i64_of 1
            @ [ W.I32_wrap_i64; W.Local_set 5 ]
            @ i64_of 2
            @ [ W.I32_wrap_i64; W.Local_set 6 ]
            @ [
                W.Local_get 6;
                W.Array_new_default t_bytes;
                W.Local_set 7;
                W.I32_const 0;
                W.Local_set 8;
                (* entered only when there is something to copy — the
                   loop's exit check is at its end, so a zero length
                   must not enter it at all *)
                W.Local_get 8;
                W.Local_get 6;
                W.I32_lt_s;
                W.If
                  ( W.Void,
                    [
                      W.Loop
                        ( W.Void,
                          [
                            W.Local_get 7;
                            W.Local_get 8;
                            W.Local_get 3;
                            W.Local_get 5;
                            W.Local_get 8;
                            W.I32_add;
                            W.Array_get_u t_bytes;
                            W.Array_set t_bytes;
                            W.Local_get 8;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_tee 8;
                            W.Local_get 6;
                            W.I32_lt_s;
                            W.Br_if 0;
                          ] );
                    ],
                    [] );
              ]
            @ [ W.Local_get 7; W.Struct_new t_vstring; W.Return ] );
        W.Unreachable;
      ];
  }

(* str_chars(s) -> an Array of Char cells, one per UTF-8 scalar value,
   in order. Strict: malformed input aborts with the named message.
   Two passes — count, then fill. Locals: 1 bytes, 2 len, 3 i, 4 count,
   5 cp, 6 width, 7 out, 8-11 the byte scratch, 12 the output index. *)
let rt_str_chars () : W.func_type =
  let l_bytes = 1 and l_len = 2 and l_i = 3 and l_count = 4 in
  let l_cp = 5 and l_w = 6 and l_out = 7 in
  let l_b0 = 8 and l_b1 = 9 and l_b2 = 10 and l_b3 = 11 and l_o = 12 in
  let fail =
    List.map
      (fun c -> W.I32_const c)
      [
        116;
        104;
        101;
        32;
        83;
        116;
        114;
        105;
        110;
        103;
        32;
        105;
        115;
        32;
        110;
        111;
        116;
        32;
        118;
        97;
        108;
        105;
        100;
        32;
        85;
        84;
        70;
        45;
        56;
        32;
        97;
        116;
        32;
        98;
        121;
        116;
        101;
        32;
      ]
    @ [
        W.Array_new_fixed (t_bytes, 38);
        W.Local_get l_i;
        W.I64_extend_i32_u;
        W.Call (rt "int_str");
        W.Call (rt "strcat");
        W.Struct_new t_vstring;
        W.Call (rt "throw");
        W.Unreachable;
      ]
  in
  let load idx_local k target =
    [
      W.Local_get l_bytes;
      W.Local_get idx_local;
      W.I32_const k;
      W.I32_add;
      W.Array_get_u t_bytes;
      W.Local_set target;
    ]
  in
  let need idx_local k =
    [
      W.Local_get idx_local;
      W.I32_const k;
      W.I32_add;
      W.Local_get l_len;
      W.I32_ge;
      W.If (W.Void, fail, []);
    ]
  in
  let cont b =
    [
      W.Local_get b;
      W.I32_const 0xC0;
      W.I32_and;
      W.I32_const 0x80;
      W.I32_ne;
      W.If (W.Void, fail, []);
    ]
  in
  let field local shift mask =
    [ W.Local_get local ]
    @ (if mask >= 0 then [ W.I32_const mask; W.I32_and ] else [])
    @ if shift > 0 then [ W.I32_const shift; W.I32_shl ] else []
  in
  let decode idx_local =
    let one =
      [ W.Local_get l_b0; W.Local_set l_cp; W.I32_const 1; W.Local_set l_w ]
    in
    let two =
      need idx_local 1 @ load idx_local 1 l_b1 @ cont l_b1
      @ (field l_b0 6 0x1F @ field l_b1 0 0x3F @ [ W.I32_or; W.Local_set l_cp ])
      @ [ W.I32_const 2; W.Local_set l_w ]
    in
    let three =
      need idx_local 2 @ load idx_local 1 l_b1 @ cont l_b1
      @ load idx_local 2 l_b2 @ cont l_b2
      @ (field l_b0 12 0x0F @ field l_b1 6 0x3F @ field l_b2 0 0x3F
        @ [ W.I32_or; W.I32_or; W.Local_set l_cp ])
      @ [
          W.Local_get l_cp;
          W.I32_const 0x800;
          W.I32_lt_s;
          W.If (W.Void, fail, []);
        ]
      @ [
          W.Local_get l_cp;
          W.I32_const 0xD800;
          W.I32_ge;
          W.Local_get l_cp;
          W.I32_const 0xE000;
          W.I32_lt_s;
          W.I32_and;
          W.If (W.Void, fail, []);
        ]
      @ [ W.I32_const 3; W.Local_set l_w ]
    in
    let four =
      need idx_local 3 @ load idx_local 1 l_b1 @ cont l_b1
      @ load idx_local 2 l_b2 @ cont l_b2 @ load idx_local 3 l_b3 @ cont l_b3
      @ (field l_b0 18 0x07 @ field l_b1 12 0x3F @ field l_b2 6 0x3F
       @ field l_b3 0 0x3F
        @ [ W.I32_or; W.I32_or; W.I32_or; W.Local_set l_cp ])
      @ [
          W.Local_get l_cp;
          W.I32_const 0x10000;
          W.I32_lt_s;
          W.If (W.Void, fail, []);
        ]
      @ [
          W.Local_get l_cp;
          W.I32_const 0x10FFFF;
          W.I32_gt;
          W.If (W.Void, fail, []);
        ]
      @ [ W.I32_const 4; W.Local_set l_w ]
    in
    [
      W.Local_get l_bytes;
      W.Local_get idx_local;
      W.Array_get_u t_bytes;
      W.Local_set l_b0;
    ]
    @ [
        W.Local_get l_b0;
        W.I32_const 0x80;
        W.I32_lt_s;
        W.If
          ( W.Void,
            one,
            [
              W.Local_get l_b0;
              W.I32_const 0xC2;
              W.I32_lt_s;
              W.If
                ( W.Void,
                  fail,
                  [
                    W.Local_get l_b0;
                    W.I32_const 0xE0;
                    W.I32_lt_s;
                    W.If
                      ( W.Void,
                        two,
                        [
                          W.Local_get l_b0;
                          W.I32_const 0xF0;
                          W.I32_lt_s;
                          W.If
                            ( W.Void,
                              three,
                              [
                                W.Local_get l_b0;
                                W.I32_const 0xF5;
                                W.I32_lt_s;
                                W.If (W.Void, four, fail);
                              ] );
                        ] );
                  ] );
            ] );
      ]
  in
  let pass1 =
    [
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [ W.Local_get l_i; W.Local_get l_len; W.I32_ge; W.Br_if 1 ]
                @ decode l_i
                @ [
                    W.Local_get l_count;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set l_count;
                    W.Local_get l_i;
                    W.Local_get l_w;
                    W.I32_add;
                    W.Local_set l_i;
                    W.Br 0;
                  ] );
          ] );
    ]
  in
  let pass2 =
    [
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [ W.Local_get l_i; W.Local_get l_len; W.I32_ge; W.Br_if 1 ]
                @ decode l_i
                @ [
                    W.Local_get l_out;
                    W.Local_get l_o;
                    W.Local_get l_cp;
                    W.Struct_new t_vchar;
                    W.Array_set t_anyarray;
                    W.Local_get l_o;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set l_o;
                    W.Local_get l_i;
                    W.Local_get l_w;
                    W.I32_add;
                    W.Local_set l_i;
                    W.Br 0;
                  ] );
          ] );
    ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (5, W.I32);
        (* len, i, count, cp, w *)
        (1, W.RefNull t_anyarray);
        (4, W.I32);
        (* the byte scratch *)
        (1, W.I32);
        (* the output index *)
      ];
    fbody =
      bytes_of 0
      @ [
          W.Local_set l_bytes;
          W.Local_get l_bytes;
          W.Array_len t_bytes;
          W.Local_set l_len;
          W.I32_const 0;
          W.Local_set l_i;
          W.I32_const 0;
          W.Local_set l_count;
        ]
      @ pass1
      @ [
          W.Local_get l_count;
          W.Array_new_default t_anyarray;
          W.Local_set l_out;
          W.I32_const 0;
          W.Local_set l_i;
          W.I32_const 0;
          W.Local_set l_o;
        ]
      @ pass2 @ [ W.Local_get l_out ];
  }

(* slice(src, start, len) -> bytes: the internal helper str_split's
   parts materialize through — the callers compute in-bounds ranges.
   Locals: 3 dest, 4 k. *)
let rt_str_slice () : W.func_type =
  {
    W.ftype_idx = t_str_slice;
    flocals = [ (1, W.RefNull t_bytes); (1, W.I32) ];
    fbody =
      [
        W.Local_get 2;
        W.Array_new_default t_bytes;
        W.Local_set 3;
        W.I32_const 0;
        W.Local_set 4;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 2;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.Local_get 0;
                    W.Local_get 1;
                    W.Local_get 4;
                    W.I32_add;
                    W.Array_get_u t_bytes;
                    W.Array_set t_bytes;
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 4;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 3;
      ];
  }

(* contains?(recv, str) -> $vbool: a byte-substring test, the c
   runtime's emo_str_contains rule — an empty str holds, a str longer
   than the receiver does not. Locals: 2 src, 3 str, 4 i, 5 j. *)
let rt_str_contains () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0 @ [ W.Local_set 2 ] @ bytes_of 1
      @ [
          W.Local_set 3;
          W.I32_const 0;
          W.Local_set 4;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 4;
                      W.Local_get 3;
                      W.Array_len t_bytes;
                      W.I32_add;
                      W.Local_get 2;
                      W.Array_len t_bytes;
                      W.I32_gt;
                      W.Br_if 1;
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Block
                        ( W.Void,
                          [
                            W.Loop
                              ( W.Void,
                                [
                                  W.Local_get 5;
                                  W.Local_get 3;
                                  W.Array_len t_bytes;
                                  W.I32_ge;
                                  W.If
                                    ( W.Void,
                                      [
                                        W.I32_const 1;
                                        W.Struct_new t_vbool;
                                        W.Return;
                                      ],
                                      [] );
                                  W.Local_get 2;
                                  W.Local_get 4;
                                  W.Local_get 5;
                                  W.I32_add;
                                  W.Array_get_u t_bytes;
                                  W.Local_get 3;
                                  W.Local_get 5;
                                  W.Array_get_u t_bytes;
                                  W.I32_ne;
                                  W.Br_if 1;
                                  W.Local_get 5;
                                  W.I32_const 1;
                                  W.I32_add;
                                  W.Local_set 5;
                                  W.Br 0;
                                ] );
                          ] );
                      W.Local_get 4;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 4;
                      W.Br 0;
                    ] );
              ] );
          W.I32_const 0;
          W.Struct_new t_vbool;
        ];
  }

(* ends_with?(recv, suffix) -> $vbool: a byte-suffix test, the c
   runtime's emo_str_ends_with rule — an empty suffix holds, a suffix
   longer than the receiver does not. Locals: 2 src, 3 suffix, 4 i, 5 off. *)
let rt_str_ends_with () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (2, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0 @ [ W.Local_set 2 ] @ bytes_of 1
      @ [
          W.Local_set 3;
          W.Local_get 2;
          W.Array_len t_bytes;
          W.Local_get 3;
          W.Array_len t_bytes;
          W.I32_sub;
          W.Local_set 5;
          W.Local_get 5;
          W.I32_const 0;
          W.I32_lt_s;
          W.If (W.Void, [ W.I32_const 0; W.Struct_new t_vbool; W.Return ], []);
          W.I32_const 0;
          W.Local_set 4;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 4;
                      W.Local_get 3;
                      W.Array_len t_bytes;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 2;
                      W.Local_get 5;
                      W.Local_get 4;
                      W.I32_add;
                      W.Array_get_u t_bytes;
                      W.Local_get 3;
                      W.Local_get 4;
                      W.Array_get_u t_bytes;
                      W.I32_ne;
                      W.If
                        ( W.Void,
                          [ W.I32_const 0; W.Struct_new t_vbool; W.Return ],
                          [] );
                      W.Local_get 4;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 4;
                      W.Br 0;
                    ] );
              ] );
          W.I32_const 1;
          W.Struct_new t_vbool;
        ];
  }

(* to_float64(recv) -> $vfloat: String.to_float64 over the decimal
   literal grammar (optional '-', integer digits, optional '.' and its
   digits, optional exponent). The first 18 digits accumulate exactly
   into an Int64 mantissa; scaling by powers of ten multiplies or
   divides by exact f64 factors (10^k is exact for k <= 22, and 1e22
   chunks bound the loop), and the answer is refused when non-finite.
   Local 4 is left for bytes_const's own scratch slot. *)
let rt_str_to_float64 () : W.func_type =
  let src = 1 in
  let i = 2 in
  let len = 3 in
  let neg = 5 in
  let ok = 6 in
  let acc = 7 in
  let kept = 8 in
  let digits = 9 in
  let frac = 10 in
  let exp = 11 in
  let exp_neg = 12 in
  let e10 = 13 in
  let value = 14 in
  let p = 15 in
  let tmp = 16 in
  let start = 17 in
  let msg = 18 in
  let lg l = [ W.Local_get l ] in
  let ls l = [ W.Local_set l ] in
  let if_v c b = c @ [ W.If (W.Void, b, []) ] in
  let ifelse_v c b e = c @ [ W.If (W.Void, b, e) ] in
  let loop b = [ W.Block (W.Void, [ W.Loop (W.Void, b) ]) ] in
  let scan_digits is_frac =
    loop
      (List.concat
         [
           lg i @ lg len @ [ W.I32_ge; W.Br_if 1 ];
           lg src @ lg i
           @ [ W.Array_get_u t_bytes; W.I32_const 48; W.I32_sub ]
           @ ls tmp;
           lg tmp @ [ W.I32_const 0; W.I32_lt_s; W.Br_if 1 ];
           lg tmp @ [ W.I32_const 9; W.I32_gt; W.Br_if 1 ];
           if_v
             (lg kept @ [ W.I32_const 18; W.I32_lt_s ])
             (List.concat
                [
                  lg acc;
                  [ W.I64_const 10L; W.I64_mul ];
                  lg tmp;
                  [ W.I64_extend_i32_s; W.I64_add ];
                  ls acc;
                  lg kept;
                  [ W.I32_const 1; W.I32_add ];
                  ls kept;
                ]);
           lg digits @ [ W.I32_const 1; W.I32_add ] @ ls digits;
           (if is_frac then lg frac @ [ W.I32_const 1; W.I32_add ] @ ls frac
            else []);
           lg i @ [ W.I32_const 1; W.I32_add ] @ ls i;
           [ W.Br 0 ];
         ])
  in
  let init_seg =
    List.concat
      [
        bytes_of 0 @ ls src;
        lg src @ [ W.Array_len t_bytes ] @ ls len;
        [ W.I32_const 1 ] @ ls ok;
        if_v
          (lg len @ [ W.I32_const 0; W.I32_gt ])
          (if_v
             (lg src
             @ [
                 W.I32_const 0; W.Array_get_u t_bytes; W.I32_const 45; W.I32_eq;
               ])
             ([ W.I32_const 1 ] @ ls neg @ [ W.I32_const 1 ] @ ls i));
        lg i;
        ls start;
      ]
  in
  let dot_seg =
    if_v
      (lg i @ lg len @ [ W.I32_lt_s ])
      (if_v
         (lg src @ lg i @ [ W.Array_get_u t_bytes; W.I32_const 46; W.I32_eq ])
         (List.concat
            [
              lg i @ [ W.I32_const 1; W.I32_add ] @ ls i;
              lg i @ ls start;
              scan_digits true;
              if_v (lg i @ lg start @ [ W.I32_eq ]) ([ W.I32_const 0 ] @ ls ok);
            ]))
  in
  let exp_seg =
    let sign_seg =
      if_v
        (lg i @ lg len @ [ W.I32_lt_s ])
        (ifelse_v
           (lg src @ lg i @ [ W.Array_get_u t_bytes; W.I32_const 45; W.I32_eq ])
           ([ W.I32_const 1 ] @ ls exp_neg @ lg i
           @ [ W.I32_const 1; W.I32_add ]
           @ ls i)
           (if_v
              (lg src @ lg i
              @ [ W.Array_get_u t_bytes; W.I32_const 43; W.I32_eq ])
              (lg i @ [ W.I32_const 1; W.I32_add ] @ ls i)))
    in
    let exp_loop =
      loop
        (List.concat
           [
             lg i @ lg len @ [ W.I32_ge; W.Br_if 1 ];
             lg src @ lg i
             @ [ W.Array_get_u t_bytes; W.I32_const 48; W.I32_sub ]
             @ ls tmp;
             lg tmp @ [ W.I32_const 0; W.I32_lt_s; W.Br_if 1 ];
             lg tmp @ [ W.I32_const 9; W.I32_gt; W.Br_if 1 ];
             if_v
               (lg exp @ [ W.I64_const 10000L; W.I64_lt_s ])
               (lg exp
               @ [ W.I64_const 10L; W.I64_mul ]
               @ lg tmp
               @ [ W.I64_extend_i32_s; W.I64_add ]
               @ ls exp);
             lg start @ [ W.I32_const 1; W.I32_add ] @ ls start;
             lg i @ [ W.I32_const 1; W.I32_add ] @ ls i;
             [ W.Br 0 ];
           ])
    in
    if_v
      (lg i @ lg len @ [ W.I32_lt_s ])
      (if_v
         (lg src @ lg i @ [ W.Array_get_u t_bytes ] @ ls tmp @ lg tmp
         @ [ W.I32_const 101; W.I32_eq ]
         @ lg tmp
         @ [ W.I32_const 69; W.I32_eq; W.I32_or ])
         (List.concat
            [
              lg i @ [ W.I32_const 1; W.I32_add ] @ ls i;
              [ W.I32_const 0 ] @ ls start;
              sign_seg;
              exp_loop;
              if_v (lg start @ [ W.I32_eqz ]) ([ W.I32_const 0 ] @ ls ok);
            ]))
  in
  let pow10_seg count_expr =
    List.concat
      [
        [ W.F64_const 1.0 ] @ ls p;
        [ W.I32_const 0 ] @ ls tmp;
        count_expr @ [ W.I32_wrap_i64 ] @ ls exp_neg;
        loop
          (List.concat
             [
               lg tmp @ lg exp_neg @ [ W.I32_ge; W.Br_if 1 ];
               lg p @ [ W.F64_const 10.0; W.F64_mul ] @ ls p;
               lg tmp @ [ W.I32_const 1; W.I32_add ] @ ls tmp;
               [ W.Br 0 ];
             ]);
      ]
  in
  let pos_scale =
    if_v
      (lg e10 @ [ W.I64_const 0L; W.I64_gt_s ])
      (List.concat
         [
           loop
             (lg e10
             @ [ W.I64_const 22L; W.I64_lt_s; W.Br_if 1 ]
             @ lg value
             @ [ W.F64_const 1e22; W.F64_mul ]
             @ ls value @ lg e10
             @ [ W.I64_const 22L; W.I64_sub ]
             @ ls e10 @ [ W.Br 0 ]);
           pow10_seg (lg e10);
           lg value @ lg p @ [ W.F64_mul ] @ ls value;
         ])
  in
  let neg_scale =
    if_v
      (lg e10 @ [ W.I64_const 0L; W.I64_lt_s ])
      (List.concat
         [
           loop
             (lg e10
             @ [ W.I64_const (-22L); W.I64_gt_s ]
             @ lg value
             @ [ W.F64_const 0.0; W.F64_eq ]
             @ [ W.I32_or; W.Br_if 1 ] @ lg value
             @ [ W.F64_const 1e22; W.F64_div ]
             @ ls value @ lg e10
             @ [ W.I64_const 22L; W.I64_add ]
             @ ls e10 @ [ W.Br 0 ]);
           pow10_seg ([ W.I64_const 0L ] @ lg e10 @ [ W.I64_sub ]);
           lg value @ lg p @ [ W.F64_div ] @ ls value;
         ])
  in
  let e10_seg =
    List.concat
      [
        ifelse_v (lg exp_neg)
          ([ W.I64_const 0L ] @ lg exp @ [ W.I64_sub ] @ ls e10)
          (lg exp @ ls e10);
        lg e10 @ lg digits @ lg kept
        @ [ W.I32_sub; W.I64_extend_i32_s; W.I64_add ]
        @ lg frac
        @ [ W.I64_extend_i32_s; W.I64_sub ]
        @ ls e10;
      ]
  in
  let success_body =
    List.concat
      [
        e10_seg;
        lg acc @ [ W.F64_convert_i64_s ] @ ls value;
        if_v (lg acc @ [ W.I64_eqz; W.I32_eqz ]) (pos_scale @ neg_scale);
        if_v (lg neg) (lg value @ [ W.F64_neg ] @ ls value);
        lg value
        @ [
            W.I64_reinterpret_f64;
            W.I64_const 52L;
            W.I64_shr_u;
            W.I64_const 2047L;
            W.I64_and;
            W.I64_const 2047L;
            W.I64_eq;
            W.I32_eqz;
          ]
        @ [ W.If (W.Void, lg value @ [ W.Struct_new t_vfloat; W.Return ], []) ];
      ]
  in
  let success_guard =
    if_v
      (lg ok @ lg i @ lg len @ [ W.I32_eq; W.I32_and ] @ lg digits
      @ [ W.I32_const 0; W.I32_gt; W.I32_and ])
      success_body
  in
  let failure_seg =
    List.concat
      [
        bytes_const "cannot parse `" @ ls msg;
        lg msg @ lg src @ [ W.Call (rt "strcat") ] @ ls msg;
        lg msg
        @ bytes_const "` as a Float64"
        @ [
            W.Call (rt "strcat");
            W.Struct_new t_vstring;
            W.Call (rt "throw");
            W.Unreachable;
          ];
      ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (2, W.I32);
        (1, W.RefNull t_bytes);
        (2, W.I32);
        (1, W.I64);
        (3, W.I32);
        (1, W.I64);
        (1, W.I32);
        (1, W.I64);
        (2, W.F64);
        (2, W.I32);
        (1, W.RefNull t_bytes);
      ];
    fbody =
      List.concat
        [
          init_seg;
          scan_digits false;
          if_v (lg i @ lg start @ [ W.I32_eq ]) ([ W.I32_const 0 ] @ ls ok);
          dot_seg;
          exp_seg;
          success_guard;
          failure_seg;
        ];
  }

(* starts_with?(recv, prefix) -> $vbool: a byte-prefix test, the c
   runtime's emo_str_starts_with rule — an empty prefix holds, a
   prefix longer than the receiver does not. Locals: 2 src, 3 prefix,
   4 i. *)
let rt_str_starts_with () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (1, W.I32) ];
    fbody =
      bytes_of 0 @ [ W.Local_set 2 ] @ bytes_of 1
      @ [
          W.Local_set 3;
          W.I32_const 0;
          W.Local_set 4;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      (* the prefix is exhausted: every byte matched *)
                      W.Local_get 4;
                      W.Local_get 3;
                      W.Array_len t_bytes;
                      W.I32_ge;
                      W.Br_if 1;
                      (* the receiver ran out first: no *)
                      W.Local_get 4;
                      W.Local_get 2;
                      W.Array_len t_bytes;
                      W.I32_ge;
                      W.If
                        ( W.Void,
                          [ W.I32_const 0; W.Struct_new t_vbool; W.Return ],
                          [] );
                      (* a differing byte: no *)
                      W.Local_get 2;
                      W.Local_get 4;
                      W.Array_get_u t_bytes;
                      W.Local_get 3;
                      W.Local_get 4;
                      W.Array_get_u t_bytes;
                      W.I32_ne;
                      W.If
                        ( W.Void,
                          [ W.I32_const 0; W.Struct_new t_vbool; W.Return ],
                          [] );
                      W.Local_get 4;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 4;
                      W.Br 0;
                    ] );
              ] );
          W.I32_const 1;
          W.Struct_new t_vbool;
        ];
  }

(* split(recv, sep) -> Array[String]: the c runtime's emo_cell_split
   rule — non-overlapping left-to-right, adjacent separators leaving
   an empty part between, the tail always emitted. An empty separator
   raises the interpreter's message. The parts collect into a builder
   so count and copy are one pass. Locals: 2 src, 3 sep, 4 scratch
   (the message constants), 5 total, 6 seplen, 7 i, 8 start, 9 out,
   10 j, 11 matched. *)
let rt_str_split () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.I32);
        (1, W.RefNull t_vbuilder);
        (1, W.I32);
        (1, W.I32);
      ];
    fbody =
      bytes_of 0 @ [ W.Local_set 2 ] @ bytes_of 1 @ [ W.Local_set 3 ]
      @ [
          W.Local_get 2;
          W.Array_len t_bytes;
          W.Local_set 5;
          W.Local_get 3;
          W.Array_len t_bytes;
          W.Local_set 6;
          (* the separator must not be empty *)
          W.Local_get 6;
          W.I32_eqz;
          W.If
            ( W.Void,
              bytes_const "the separator must not be empty"
              @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ],
              [] );
          W.Call (rt "builder_new");
          W.Ref_cast t_vbuilder;
          W.Local_set 9;
          W.I32_const 0;
          W.Local_set 7;
          W.I32_const 0;
          W.Local_set 8;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      (* i + seplen beyond the source: only the tail is
                         left *)
                      W.Local_get 7;
                      W.Local_get 6;
                      W.I32_add;
                      W.Local_get 5;
                      W.I32_gt;
                      W.Br_if 1;
                      (* does sep match at i? *)
                      W.I32_const 1;
                      W.Local_set 11;
                      W.I32_const 0;
                      W.Local_set 10;
                      W.Block
                        ( W.Void,
                          [
                            W.Loop
                              ( W.Void,
                                [
                                  W.Local_get 10;
                                  W.Local_get 6;
                                  W.I32_ge;
                                  W.Br_if 1;
                                  W.Local_get 2;
                                  W.Local_get 7;
                                  W.Local_get 10;
                                  W.I32_add;
                                  W.Array_get_u t_bytes;
                                  W.Local_get 3;
                                  W.Local_get 10;
                                  W.Array_get_u t_bytes;
                                  W.I32_ne;
                                  W.If
                                    ( W.Void,
                                      [ W.I32_const 0; W.Local_set 11; W.Br 2 ],
                                      [] );
                                  W.Local_get 10;
                                  W.I32_const 1;
                                  W.I32_add;
                                  W.Local_set 10;
                                  W.Br 0;
                                ] );
                          ] );
                      W.If_else
                        ( W.Void,
                          [ W.Local_get 11 ],
                          [
                            (* the part before the separator, and the
                               scan resumes past the match *)
                            W.Local_get 9;
                            W.Local_get 2;
                            W.Local_get 8;
                            W.Local_get 7;
                            W.Local_get 8;
                            W.I32_sub;
                            W.Call (rt "str_slice");
                            W.Struct_new t_vstring;
                            W.Call (rt "builder_push");
                            W.Drop;
                            W.Local_get 7;
                            W.Local_get 6;
                            W.I32_add;
                            W.Local_set 7;
                            W.Local_get 7;
                            W.Local_set 8;
                          ],
                          [
                            W.Local_get 7;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 7;
                          ] );
                      W.Br 0;
                    ] );
              ] );
          (* the tail part is always emitted *)
          W.Local_get 9;
          W.Local_get 2;
          W.Local_get 8;
          W.Local_get 5;
          W.Local_get 8;
          W.I32_sub;
          W.Call (rt "str_slice");
          W.Struct_new t_vstring;
          W.Call (rt "builder_push");
          W.Drop;
          W.Local_get 9;
          W.Call (rt "builder_to_array");
        ];
  }

(* replace(recv, needle, with) -> $vstring: every occurrence of the
   needle swapped for the replacement — left to right, never
   overlapping, the replacement never rescanned — the c runtime's
   emo_str_replace rule; an empty needle raises the interpreter's
   message. One pass counts the hits, the answer is then allocated
   whole and a second pass copies into it. The type is the three-anyref
   one bytes_set declares. Locals: 3 src, 4 needle, 5 with, 6 total,
   7 nlen, 8 wlen, 9 i, 10 hits, 11 out, 12 o, 13 k, 14 matched. *)
let rt_str_replace () : W.func_type =
  (* does the needle sit at the cursor i? matched ends 0 on a differing
     byte; the scan's block is two labels out in both passes *)
  let match_at () : W.instr list =
    [
      W.I32_const 1;
      W.Local_set 14;
      W.I32_const 0;
      W.Local_set 13;
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [
                  W.Local_get 13;
                  W.Local_get 7;
                  W.I32_ge;
                  W.Br_if 1;
                  W.Local_get 3;
                  W.Local_get 9;
                  W.Local_get 13;
                  W.I32_add;
                  W.Array_get_u t_bytes;
                  W.Local_get 4;
                  W.Local_get 13;
                  W.Array_get_u t_bytes;
                  W.I32_ne;
                  W.If (W.Void, [ W.I32_const 0; W.Local_set 14; W.Br 2 ], []);
                  W.Local_get 13;
                  W.I32_const 1;
                  W.I32_add;
                  W.Local_set 13;
                  W.Br 0;
                ] );
          ] );
    ]
  in
  {
    W.ftype_idx = t_bytes_set;
    flocals =
      [ (3, W.RefNull t_bytes); (5, W.I32); (1, W.RefNull t_bytes); (3, W.I32) ];
    fbody =
      bytes_of 0 @ [ W.Local_set 3 ] @ bytes_of 1 @ [ W.Local_set 4 ]
      @ bytes_of 2 @ [ W.Local_set 5 ]
      @ [
          W.Local_get 3;
          W.Array_len t_bytes;
          W.Local_set 6;
          W.Local_get 4;
          W.Array_len t_bytes;
          W.Local_set 7;
          W.Local_get 5;
          W.Array_len t_bytes;
          W.Local_set 8;
          (* the needle must not be empty *)
          W.Local_get 7;
          W.I32_eqz;
          W.If
            ( W.Void,
              bytes_const "the needle must not be empty"
              @ [ W.Struct_new t_vstring; W.Call (rt "throw"); W.Unreachable ],
              [] );
          (* pass one: the hits *)
          W.I32_const 0;
          W.Local_set 9;
          W.I32_const 0;
          W.Local_set 10;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 9;
                      W.Local_get 7;
                      W.I32_add;
                      W.Local_get 6;
                      W.I32_gt;
                      W.Br_if 1;
                    ]
                    @ match_at ()
                    @ [
                        W.If_else
                          ( W.Void,
                            [ W.Local_get 14 ],
                            [
                              W.Local_get 10;
                              W.I32_const 1;
                              W.I32_add;
                              W.Local_set 10;
                              W.Local_get 9;
                              W.Local_get 7;
                              W.I32_add;
                              W.Local_set 9;
                            ],
                            [
                              W.Local_get 9;
                              W.I32_const 1;
                              W.I32_add;
                              W.Local_set 9;
                            ] );
                        W.Br 0;
                      ] );
              ] );
          (* the answer, allocated whole: total + hits * (wlen - nlen) *)
          W.Local_get 6;
          W.Local_get 10;
          W.Local_get 8;
          W.Local_get 7;
          W.I32_sub;
          W.I32_mul;
          W.I32_add;
          W.Array_new_default t_bytes;
          W.Local_set 11;
          W.I32_const 0;
          W.Local_set 9;
          W.I32_const 0;
          W.Local_set 12;
          (* pass two: the copy *)
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 9;
                      W.Local_get 6;
                      W.I32_ge;
                      W.Br_if 1;
                      (* a needle longer than what is left cannot match *)
                      W.I32_const 0;
                      W.Local_set 14;
                      W.Local_get 6;
                      W.Local_get 9;
                      W.Local_get 7;
                      W.I32_add;
                      W.I32_ge;
                      W.If (W.Void, match_at (), []);
                      W.If_else
                        ( W.Void,
                          [ W.Local_get 14 ],
                          [
                            (* the replacement, then the scan resumes
                               past the match *)
                            W.I32_const 0;
                            W.Local_set 13;
                            W.Block
                              ( W.Void,
                                [
                                  W.Loop
                                    ( W.Void,
                                      [
                                        W.Local_get 13;
                                        W.Local_get 8;
                                        W.I32_ge;
                                        W.Br_if 1;
                                        W.Local_get 11;
                                        W.Local_get 12;
                                        W.Local_get 5;
                                        W.Local_get 13;
                                        W.Array_get_u t_bytes;
                                        W.Array_set t_bytes;
                                        W.Local_get 12;
                                        W.I32_const 1;
                                        W.I32_add;
                                        W.Local_set 12;
                                        W.Local_get 13;
                                        W.I32_const 1;
                                        W.I32_add;
                                        W.Local_set 13;
                                        W.Br 0;
                                      ] );
                                ] );
                            W.Local_get 9;
                            W.Local_get 7;
                            W.I32_add;
                            W.Local_set 9;
                          ],
                          [
                            (* one byte through *)
                            W.Local_get 11;
                            W.Local_get 12;
                            W.Local_get 3;
                            W.Local_get 9;
                            W.Array_get_u t_bytes;
                            W.Array_set t_bytes;
                            W.Local_get 12;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 12;
                            W.Local_get 9;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 9;
                          ] );
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 11;
          W.Struct_new t_vstring;
        ];
  }

(* ---- The ArrayBuilder ----

   A doubling buffer: `$vbuilder` holds the backing array, the live
   length and its capacity. `push` appends into the spare room and
   doubles when there is none, so k pushes cost O(k) not O(k^2);
   `to_array` copies the live prefix into an array of exactly that
   length, which is what keeps a handed-out array independent of later
   pushes. *)

let rt_builder_new () : W.func_type =
  (* builder_new() -> builder. Empty, with room for the first eight. *)
  {
    W.ftype_idx = t_builder_new;
    flocals = [];
    fbody =
      [
        W.I32_const 8;
        W.Array_new_default t_anyarray;
        W.I32_const 0;
        W.I32_const 8;
        W.Struct_new t_vbuilder;
      ];
  }

let rt_builder_push () : W.func_type =
  (* builder_push(b, v) -> b. Locals: 2 builder, 3 fresh, 4 i,
     5 new capacity. *)
  {
    W.ftype_idx = t_list2;
    flocals =
      [ (1, W.RefNull t_vbuilder); (1, W.RefNull t_anyarray); (2, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vbuilder;
        W.Local_set 2;
        (* full: allocate double and copy the live prefix over *)
        W.If_else
          ( W.Void,
            [
              W.Local_get 2;
              W.Struct_get (t_vbuilder, 1);
              W.Local_get 2;
              W.Struct_get (t_vbuilder, 2);
              W.I32_eq;
            ],
            [
              W.Local_get 2;
              W.Struct_get (t_vbuilder, 2);
              W.I32_const 2;
              W.I32_mul;
              W.Local_set 5;
              W.Local_get 5;
              W.Array_new_default t_anyarray;
              W.Local_set 3;
              W.I32_const 0;
              W.Local_set 4;
              W.Block
                ( W.Void,
                  [
                    W.Loop
                      ( W.Void,
                        [
                          W.Local_get 4;
                          W.Local_get 2;
                          W.Struct_get (t_vbuilder, 1);
                          W.I32_ge;
                          W.Br_if 1;
                          W.Local_get 3;
                          W.Local_get 4;
                          W.Local_get 2;
                          W.Struct_get (t_vbuilder, 0);
                          W.Ref_cast t_anyarray;
                          W.Local_get 4;
                          W.Array_get t_anyarray;
                          W.Array_set t_anyarray;
                          W.Local_get 4;
                          W.I32_const 1;
                          W.I32_add;
                          W.Local_set 4;
                          W.Br 0;
                        ] );
                  ] );
              W.Local_get 2;
              W.Local_get 3;
              W.Struct_set (t_vbuilder, 0);
              W.Local_get 2;
              W.Local_get 5;
              W.Struct_set (t_vbuilder, 2);
            ],
            [] );
        (* items[len] = v; len = len + 1 *)
        W.Local_get 2;
        W.Struct_get (t_vbuilder, 0);
        W.Ref_cast t_anyarray;
        W.Local_get 2;
        W.Struct_get (t_vbuilder, 1);
        W.Local_get 1;
        W.Array_set t_anyarray;
        W.Local_get 2;
        W.Local_get 2;
        W.Struct_get (t_vbuilder, 1);
        W.I32_const 1;
        W.I32_add;
        W.Struct_set (t_vbuilder, 1);
        W.Local_get 2;
      ];
  }

let rt_builder_get () : W.func_type =
  (* builder_get(b, i) -> v; an index outside the live prefix traps.
     Locals: 2 builder, 3 index. *)
  {
    W.ftype_idx = t_list2;
    flocals = [ (1, W.RefNull t_vbuilder); (1, W.I32) ];
    fbody =
      [ W.Local_get 0; W.Ref_cast t_vbuilder; W.Local_set 2 ]
      @ i64_of 1
      @ [
          W.I32_wrap_i64;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Local_get 3;
                W.I32_const 0;
                W.I32_lt_s;
                W.Br_if 0;
                W.Local_get 3;
                W.Local_get 2;
                W.Struct_get (t_vbuilder, 1);
                W.I32_ge;
                W.Br_if 0;
                W.Local_get 2;
                W.Struct_get (t_vbuilder, 0);
                W.Ref_cast t_anyarray;
                W.Local_get 3;
                W.Array_get t_anyarray;
                W.Return;
              ] );
          W.Unreachable;
        ];
  }

let rt_builder_to_array () : W.func_type =
  (* builder_to_array(b) -> a fresh array of exactly the live length.
     Locals: 1 builder, 2 fresh, 3 i. *)
  {
    W.ftype_idx = t_sig1;
    flocals =
      [ (1, W.RefNull t_vbuilder); (1, W.RefNull t_anyarray); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vbuilder;
        W.Local_set 1;
        W.Local_get 1;
        W.Struct_get (t_vbuilder, 1);
        W.Array_new_default t_anyarray;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Struct_get (t_vbuilder, 1);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Struct_get (t_vbuilder, 0);
                    W.Ref_cast t_anyarray;
                    W.Local_get 3;
                    W.Array_get t_anyarray;
                    W.Array_set t_anyarray;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
      ];
  }

(* array_str(arr) -> $vstring: "[1, 2, 3]", every element through
   to_str. Locals: 1 result, 2 array, 3 i, 4 scratch, 5 first. *)
let rt_array_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      bytes_const "[" @ [ W.Local_set 1 ]
      @ [
          W.Local_get 0;
          W.Ref_cast t_anyarray;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.I32_const 1;
          W.Local_set 5;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 2;
                      W.Array_len t_anyarray;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 5;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 1 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Local_get 1;
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "to_str");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 1;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ (W.Local_get 1 :: bytes_const "]")
      @ [
          W.Call (rt "strcat");
          W.Local_set 1;
          W.Local_get 1;
          W.Struct_new t_vstring;
        ];
  }

(* tuple_str(t) -> $vstring: "(a, b, c)". Tuples are the runtime
   tuple wrapper around the same anyref array used by array_str. *)
let rt_tuple_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      bytes_const "(" @ [ W.Local_set 1 ]
      @ [
          W.Local_get 0;
          W.Ref_cast t_vtuple;
          W.Struct_get (t_vtuple, 0);
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.I32_const 1;
          W.Local_set 5;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 2;
                      W.Array_len t_anyarray;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 5;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 1 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Local_get 1;
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "to_str");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 1;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ (W.Local_get 1 :: bytes_const ")")
      @ [
          W.Call (rt "strcat");
          W.Local_set 1;
          W.Local_get 1;
          W.Struct_new t_vstring;
        ];
  }

(* index_of(recv, needle) -> $vint: the byte offset of the needle's
   first occurrence, -1 when absent, an empty needle found at 0 — the
   interpreter's rule. Locals: 2 src, 3 needle, 4 i, 5 k. *)
let rt_str_index_of () : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0 @ [ W.Local_set 2 ] @ bytes_of 1
      @ [
          W.Local_set 3;
          W.I32_const 0;
          W.Local_set 4;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      (* the needle no longer fits: absent *)
                      W.Local_get 4;
                      W.Local_get 3;
                      W.Array_len t_bytes;
                      W.I32_add;
                      W.Local_get 2;
                      W.Array_len t_bytes;
                      W.I32_gt;
                      W.Br_if 1;
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Block
                        ( W.Void,
                          [
                            W.Loop
                              ( W.Void,
                                [
                                  (* every needle byte matched: found here *)
                                  W.Local_get 5;
                                  W.Local_get 3;
                                  W.Array_len t_bytes;
                                  W.I32_ge;
                                  W.If
                                    ( W.Void,
                                      [
                                        W.Local_get 4;
                                        W.I64_extend_i32_s;
                                        W.Struct_new t_vint;
                                        W.Return;
                                      ],
                                      [] );
                                  (* a differing byte: the next position *)
                                  W.Local_get 2;
                                  W.Local_get 4;
                                  W.Local_get 5;
                                  W.I32_add;
                                  W.Array_get_u t_bytes;
                                  W.Local_get 3;
                                  W.Local_get 5;
                                  W.Array_get_u t_bytes;
                                  W.I32_ne;
                                  W.Br_if 1;
                                  W.Local_get 5;
                                  W.I32_const 1;
                                  W.I32_add;
                                  W.Local_set 5;
                                  W.Br 0;
                                ] );
                          ] );
                      W.Local_get 4;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 4;
                      W.Br 0;
                    ] );
              ] );
          W.I64_const (-1L);
          W.Struct_new t_vint;
        ];
  }

(* The byte of a bytes local at an index is one of trim's five: space,
   tab, newline, carriage return, form feed — the interpreter's set, so
   not the vertical tab. *)
let trim_space_at (bytes : int) (idx : W.instr list) : W.instr list =
  let byte = (W.Local_get bytes :: idx) @ [ W.Array_get_u t_bytes ] in
  List.concat
    (List.mapi
       (fun k c ->
         byte @ [ W.I32_const c; W.I32_eq ] @ if k = 0 then [] else [ W.I32_or ])
       [ 32; 9; 10; 13; 12 ])

(* trim(recv) -> $vstring: the receiver without its leading and trailing
   trim spaces, sliced once. Locals: 1 src, 2 lo, 3 hi. *)
let rt_str_trim () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0
      @ [
          W.Local_set 1;
          W.I32_const 0;
          W.Local_set 2;
          W.Local_get 1;
          W.Array_len t_bytes;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [ W.Local_get 2; W.Local_get 3; W.I32_ge; W.Br_if 1 ]
                    @ trim_space_at 1 [ W.Local_get 2 ]
                    @ [
                        W.I32_eqz;
                        W.Br_if 1;
                        W.Local_get 2;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_set 2;
                        W.Br 0;
                      ] );
              ] );
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 2;
                      W.I32_gt;
                      W.I32_eqz;
                      W.Br_if 1;
                    ]
                    @ trim_space_at 1
                        [ W.Local_get 3; W.I32_const 1; W.I32_sub ]
                    @ [
                        W.I32_eqz;
                        W.Br_if 1;
                        W.Local_get 3;
                        W.I32_const 1;
                        W.I32_sub;
                        W.Local_set 3;
                        W.Br 0;
                      ] );
              ] );
          W.Local_get 1;
          W.Local_get 2;
          W.Local_get 3;
          W.Local_get 2;
          W.I32_sub;
          W.Call (rt "str_slice");
          W.Struct_new t_vstring;
        ];
  }

(* lower(recv) -> $vstring: A–Z folded to a–z, every other byte kept.
   Locals: 1 src, 2 out, 3 i, 4 c. *)
let rt_str_lower () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0
      @ [
          W.Local_set 1;
          W.Local_get 1;
          W.Array_len t_bytes;
          W.Array_new_default t_bytes;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 1;
                      W.Array_len t_bytes;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 1;
                      W.Local_get 3;
                      W.Array_get_u t_bytes;
                      W.Local_set 4;
                      W.Local_get 4;
                      W.I32_const 65;
                      W.I32_ge;
                      W.Local_get 4;
                      W.I32_const 90;
                      W.I32_gt;
                      W.I32_eqz;
                      W.I32_and;
                      W.If
                        ( W.Void,
                          [
                            W.Local_get 4;
                            W.I32_const 32;
                            W.I32_add;
                            W.Local_set 4;
                          ],
                          [] );
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Local_get 4;
                      W.Array_set t_bytes;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 2;
          W.Struct_new t_vstring;
        ];
  }

let rt_str_upper () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (2, W.I32) ];
    fbody =
      bytes_of 0
      @ [
          W.Local_set 1;
          W.Local_get 1;
          W.Array_len t_bytes;
          W.Array_new_default t_bytes;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 1;
                      W.Array_len t_bytes;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 1;
                      W.Local_get 3;
                      W.Array_get_u t_bytes;
                      W.Local_set 4;
                      W.Local_get 4;
                      W.I32_const 97;
                      W.I32_ge;
                      W.Local_get 4;
                      W.I32_const 122;
                      W.I32_gt;
                      W.I32_eqz;
                      W.I32_and;
                      W.If
                        ( W.Void,
                          [
                            W.Local_get 4;
                            W.I32_const 32;
                            W.I32_sub;
                            W.Local_set 4;
                          ],
                          [] );
                      W.Local_get 2;
                      W.Local_get 3;
                      W.Local_get 4;
                      W.Array_set t_bytes;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.Local_get 2;
          W.Struct_new t_vstring;
        ];
  }

(* to_int64(recv) -> $vint: the interpreter's parse_decimal — an optional
   leading '-', then digits only, within Int64 — raising its message
   otherwise. The value accumulates negative so one floor admits
   -9223372036854775808 and rejects 9223372036854775808. Locals: 1 src,
   2 i, 3 neg, 4 scratch (the message constants), 5 acc, 6 floor,
   7 message, 8 digit. *)
let rt_str_to_int64 () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (2, W.I32);
        (1, W.RefNull t_bytes);
        (2, W.I64);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      bytes_of 0
      @ [
          W.Local_set 1;
          W.I32_const 0;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.I64_const 0L;
          W.Local_set 5;
          (* a leading '-' *)
          W.Local_get 1;
          W.Array_len t_bytes;
          W.I32_const 0;
          W.I32_gt;
          W.If
            ( W.Void,
              [
                W.Local_get 1;
                W.I32_const 0;
                W.Array_get_u t_bytes;
                W.I32_const 45;
                W.I32_eq;
                W.If
                  ( W.Void,
                    [
                      W.I32_const 1; W.Local_set 3; W.I32_const 1; W.Local_set 2;
                    ],
                    [] );
              ],
              [] );
          (* the floor the running value may not pass: Int64's minimum
             for a negative number, one above it for a positive one *)
          W.I64_const Int64.min_int;
          W.Local_get 3;
          W.I32_eqz;
          W.I64_extend_i32_u;
          W.I64_add;
          W.Local_set 6;
          W.Block
            ( W.Void,
              [
                (* no digit at all *)
                W.Local_get 2;
                W.Local_get 1;
                W.Array_len t_bytes;
                W.I32_ge;
                W.Br_if 0;
                W.Block
                  ( W.Void,
                    [
                      W.Loop
                        ( W.Void,
                          [
                            W.Local_get 2;
                            W.Local_get 1;
                            W.Array_len t_bytes;
                            W.I32_ge;
                            W.Br_if 1;
                            (* the byte must be a digit *)
                            W.Local_get 1;
                            W.Local_get 2;
                            W.Array_get_u t_bytes;
                            W.I32_const 48;
                            W.I32_sub;
                            W.Local_set 8;
                            W.Local_get 8;
                            W.I32_const 0;
                            W.I32_lt_s;
                            W.Local_get 8;
                            W.I32_const 9;
                            W.I32_gt;
                            W.I32_or;
                            W.Br_if 2;
                            (* acc * 10 - digit would pass the floor *)
                            W.Local_get 5;
                            W.Local_get 6;
                            W.Local_get 8;
                            W.I64_extend_i32_s;
                            W.I64_add;
                            W.I64_const 10L;
                            W.I64_div_s;
                            W.I64_lt_s;
                            W.Br_if 2;
                            W.Local_get 5;
                            W.I64_const 10L;
                            W.I64_mul;
                            W.Local_get 8;
                            W.I64_extend_i32_s;
                            W.I64_sub;
                            W.Local_set 5;
                            W.Local_get 2;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 2;
                            W.Br 0;
                          ] );
                    ] );
                (* every byte consumed: the value, negated back unless
                   '-' led *)
                W.Local_get 3;
                W.I32_eqz;
                W.If
                  ( W.Void,
                    [ W.I64_const 0L; W.Local_get 5; W.I64_sub; W.Local_set 5 ],
                    [] );
                W.Local_get 5;
                W.Struct_new t_vint;
                W.Return;
              ] );
        ]
      (* cannot parse `<s>` as an Int64 *)
      @ (bytes_const "cannot parse `" @ [ W.Local_set 7 ])
      @ [ W.Local_get 7; W.Local_get 1; W.Call (rt "strcat"); W.Local_set 7 ]
      @ (W.Local_get 7 :: bytes_const "` as an Int64")
      @ [
          W.Call (rt "strcat");
          W.Struct_new t_vstring;
          W.Call (rt "throw");
          W.Unreachable;
        ];
  }

(* builder_str(b) -> $vstring: "ArrayBuilder[a, b, c]" over the live
   prefix. Locals: 1 result, 2 builder, 3 i, 4 scratch, 5 first. *)
(* ---- The Atomic cell ----

   Box's synchronized sibling (CHECK.md, the atomic memory model). Every
   Emo process here cooperates on one event loop and switches only at
   defined points, so the exact no-op is a correct lowering: the reads
   and writes are plain struct field access, and the fetch family is the
   read-compute-write the payload's own kind picks — a wrong-shape pair
   traps on the casts. The answer to a fetch is the value the cell held,
   which is the payload word itself. *)

let rt_atomic_new () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody = [ W.Local_get 0; W.I32_const 0; W.Struct_new t_vatomic ];
  }

let rt_atomic_load () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody = [ W.Local_get 0; W.Ref_cast t_vatomic; W.Struct_get (t_vatomic, 0) ];
  }

let rt_atomic_store () : W.func_type =
  {
    W.ftype_idx = t_atomic_store;
    flocals = [ (1, W.RefNull t_vatomic); (1, W.Anyref) ];
    fbody =
      [ W.Local_get 0; W.Ref_cast t_vatomic; W.Local_set 2 ]
      @ [ W.Local_get 1; W.Local_set 3 ]
      @ [ W.Local_get 2; W.Local_get 3; W.Struct_set (t_vatomic, 0) ];
  }

let rt_atomic_exchange () : W.func_type =
  {
    W.ftype_idx = t_atomic_rm;
    flocals = [ (1, W.RefNull t_vatomic); (1, W.Anyref); (1, W.Anyref) ];
    fbody =
      [ W.Local_get 0; W.Ref_cast t_vatomic; W.Local_set 2 ]
      @ [ W.Local_get 1; W.Local_set 3 ]
      @ [ W.Local_get 2; W.Struct_get (t_vatomic, 0); W.Local_set 4 ]
      @ [ W.Local_get 2; W.Local_get 3; W.Struct_set (t_vatomic, 0) ]
      @ [ W.Local_get 4 ];
  }

let rt_atomic_compare_exchange () : W.func_type =
  {
    W.ftype_idx = t_atomic_cas;
    flocals = [ (1, W.RefNull t_vatomic); (1, W.Anyref); (1, W.I32) ];
    fbody =
      [ W.Local_get 0; W.Ref_cast t_vatomic; W.Local_set 3 ]
      @ [ W.Local_get 3; W.Struct_get (t_vatomic, 0); W.Local_set 4 ]
      @ [ W.Local_get 4; W.Local_get 1; W.Call (rt "deep_eq") ]
      @ [ W.Local_set 5 ]
      @ [
          W.If_else
            ( W.Void,
              [ W.Local_get 5 ],
              [ W.Local_get 3; W.Local_get 2; W.Struct_set (t_vatomic, 0) ],
              [] );
        ]
      @ [
          W.Local_get 5;
          W.Struct_new t_vbool;
          W.Local_get 4;
          W.Array_new_fixed (t_anyarray, 2);
          W.Struct_new t_vtuple;
        ];
  }

(* The fetch helper the five ops instantiate: int payload and int operand
   compute in i64, bool payload and bool operand in i32, and anything
   else traps on the casts — the checker refuses the rest by name, and
   the trap is what a gradual call could still reach. *)
let both_bool (a : int) (b : int) : W.instr list =
  [
    W.Local_get a;
    W.Ref_test t_vbool;
    W.Local_get b;
    W.Ref_test t_vbool;
    W.I32_and;
  ]

let rt_atomic_fetch (int_op : W.instr) (bool_op : W.instr option) : W.func_type
    =
  let unbox_int l =
    [ W.Local_get l; W.Ref_cast t_vint; W.Struct_get (t_vint, 0) ]
  in
  let unbox_bool l =
    [ W.Local_get l; W.Ref_cast t_vbool; W.Struct_get (t_vbool, 0) ]
  in
  (* the arms store the computed value and leave nothing: the answer is
     the payload the cell held, which waits in local 2 *)
  let int_arm =
    [ W.Local_get 0; W.Ref_cast t_vatomic ]
    @ unbox_int 2 @ unbox_int 1
    @ [ int_op; W.Struct_new t_vint; W.Struct_set (t_vatomic, 0) ]
  in
  let bool_arm =
    match bool_op with
    | Some op ->
        [ W.Local_get 0; W.Ref_cast t_vatomic ]
        @ unbox_bool 2 @ unbox_bool 1
        @ [ op; W.Struct_new t_vbool; W.Struct_set (t_vatomic, 0) ]
    | None ->
        (* fetch_add/fetch_sub on a Bool cell: the operand's cast traps *)
        [ W.Local_get 1; W.Ref_cast t_vint; W.Drop ]
  in
  {
    W.ftype_idx = t_atomic_rm;
    flocals = [ (1, W.Anyref); (1, W.Anyref); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vatomic;
        W.Struct_get (t_vatomic, 0);
        W.Local_set 2;
      ]
      @ [
          W.If_else
            ( W.Void,
              both_int 2 1,
              int_arm,
              [ W.If_else (W.Void, both_bool 2 1, bool_arm, bool_arm) ] );
        ]
      @ [ W.Local_get 2 ];
  }

let rt_atomic_fetch_add = rt_atomic_fetch W.I64_add None
let rt_atomic_fetch_sub = rt_atomic_fetch W.I64_sub None
let rt_atomic_fetch_and = rt_atomic_fetch W.I64_and (Some W.I32_and)
let rt_atomic_fetch_or = rt_atomic_fetch W.I64_or (Some W.I32_or)
let rt_atomic_fetch_xor = rt_atomic_fetch W.I64_xor (Some W.I32_xor)

let rt_builder_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_vbuilder);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      bytes_const "ArrayBuilder["
      @ [ W.Local_set 1 ]
      @ [
          W.Local_get 0;
          W.Ref_cast t_vbuilder;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
          W.I32_const 1;
          W.Local_set 5;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 2;
                      W.Struct_get (t_vbuilder, 1);
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 5;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 1 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Local_get 1;
                      W.Local_get 2;
                      W.Struct_get (t_vbuilder, 0);
                      W.Ref_cast t_anyarray;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "to_str");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 1;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ (W.Local_get 1 :: bytes_const "]")
      @ [
          W.Call (rt "strcat");
          W.Local_set 1;
          W.Local_get 1;
          W.Struct_new t_vstring;
        ];
  }

(* ---- The Map ----

   A `$vmap` is two parallel `$anyarray` buffers — keys and values —
   with the live count and the capacity, the `$vbuilder` doubling
   shape. The key array's order is the insertion order: `set` on an
   existing key replaces in place, a new key appends, `remove`
   compacts by shifting the tail left one slot. Lookup is a linear
   scan with `map_key_eq` — plot-scale maps are small, and the scan
   is what keeps the order an array order. A `get` miss raises
   through `throw` with the interpreter's message; `map_dbg` is the
   debug form the map's rendering and message share (strings quoted,
   everything else through `to_str`), and `str_quote` is its quoted
   shape. *)

let rt_map_new () : W.func_type =
  (* map_new() -> map. Empty, with room for the first eight. *)
  {
    W.ftype_idx = t_builder_new;
    flocals = [];
    fbody =
      [
        W.I32_const 8;
        W.Array_new_default t_anyarray;
        W.I32_const 8;
        W.Array_new_default t_anyarray;
        W.I32_const 0;
        W.I32_const 8;
        W.Struct_new t_vmap;
      ];
  }

let rt_map_get () : W.func_type =
  (* map_get(m, k) -> v; a miss raises the interpreter's E3004 message.
     Locals: 2 map, 3 i, 4 scratch (the message constants), 5 message. *)
  {
    W.ftype_idx = t_numop;
    flocals =
      [
        (1, W.RefNull t_vmap);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_bytes);
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 0);
                    W.Ref_cast t_anyarray;
                    W.Local_get 3;
                    W.Array_get t_anyarray;
                    W.Local_get 1;
                    W.Call (rt "map_key_eq");
                    W.If
                      ( W.Void,
                        [
                          W.Local_get 2;
                          W.Struct_get (t_vmap, 1);
                          W.Ref_cast t_anyarray;
                          W.Local_get 3;
                          W.Array_get t_anyarray;
                          W.Return;
                        ],
                        [] );
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
      ]
      (* no key <debug k> in this Map *)
      @ (bytes_const "no key " @ [ W.Local_set 5 ])
      @ [
          W.Local_get 5;
          W.Local_get 1;
          W.Call (rt "map_dbg");
          W.Ref_cast t_vstring;
          W.Struct_get (t_vstring, 0);
          W.Call (rt "strcat");
          W.Local_set 5;
        ]
      @ (W.Local_get 5 :: bytes_const " in this Map")
      @ [
          W.Call (rt "strcat");
          W.Local_set 5;
          W.Local_get 5;
          W.Struct_new t_vstring;
          W.Call (rt "throw");
          W.Unreachable;
        ];
  }

let rt_map_set () : W.func_type =
  (* map_set(m, k, v) -> m: an existing key replaces in place and keeps
     its position, a new key appends — doubling both buffers first when
     they are full. Locals: 3 map, 4 i, 5 new capacity, 6 fresh keys,
     7 fresh values, 8 copy index. *)
  {
    W.ftype_idx = t_bytes_set;
    flocals =
      [
        (1, W.RefNull t_vmap);
        (1, W.I32);
        (1, W.I32);
        (1, W.RefNull t_anyarray);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Local_set 3;
        W.I32_const 0;
        W.Local_set 4;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 3;
                    W.Struct_get (t_vmap, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 3;
                    W.Struct_get (t_vmap, 0);
                    W.Ref_cast t_anyarray;
                    W.Local_get 4;
                    W.Array_get t_anyarray;
                    W.Local_get 1;
                    W.Call (rt "map_key_eq");
                    W.If
                      ( W.Void,
                        [
                          W.Local_get 3;
                          W.Struct_get (t_vmap, 1);
                          W.Ref_cast t_anyarray;
                          W.Local_get 4;
                          W.Local_get 2;
                          W.Array_set t_anyarray;
                          W.Local_get 0;
                          W.Return;
                        ],
                        [] );
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 4;
                    W.Br 0;
                  ] );
            ] );
        (* full: both buffers double and the live prefix copies over *)
        W.Local_get 3;
        W.Struct_get (t_vmap, 2);
        W.Local_get 3;
        W.Struct_get (t_vmap, 3);
        W.I32_eq;
        W.If
          ( W.Void,
            [
              W.Local_get 3;
              W.Struct_get (t_vmap, 3);
              W.I32_const 2;
              W.I32_mul;
              W.Local_set 5;
              W.Local_get 5;
              W.Array_new_default t_anyarray;
              W.Local_set 6;
              W.Local_get 5;
              W.Array_new_default t_anyarray;
              W.Local_set 7;
              W.I32_const 0;
              W.Local_set 8;
              W.Block
                ( W.Void,
                  [
                    W.Loop
                      ( W.Void,
                        [
                          (* the bound reads the map's capacity field,
                             still the old value until the copy is over *)
                          W.Local_get 8;
                          W.Local_get 3;
                          W.Struct_get (t_vmap, 3);
                          W.I32_ge;
                          W.Br_if 1;
                          W.Local_get 6;
                          W.Local_get 8;
                          W.Local_get 3;
                          W.Struct_get (t_vmap, 0);
                          W.Ref_cast t_anyarray;
                          W.Local_get 8;
                          W.Array_get t_anyarray;
                          W.Array_set t_anyarray;
                          W.Local_get 7;
                          W.Local_get 8;
                          W.Local_get 3;
                          W.Struct_get (t_vmap, 1);
                          W.Ref_cast t_anyarray;
                          W.Local_get 8;
                          W.Array_get t_anyarray;
                          W.Array_set t_anyarray;
                          W.Local_get 8;
                          W.I32_const 1;
                          W.I32_add;
                          W.Local_set 8;
                          W.Br 0;
                        ] );
                  ] );
              W.Local_get 3;
              W.Local_get 6;
              W.Struct_set (t_vmap, 0);
              W.Local_get 3;
              W.Local_get 7;
              W.Struct_set (t_vmap, 1);
              W.Local_get 3;
              W.Local_get 5;
              W.Struct_set (t_vmap, 3);
            ],
            [] );
        (* keys[count] = k; values[count] = v; count = count + 1 *)
        W.Local_get 3;
        W.Struct_get (t_vmap, 0);
        W.Ref_cast t_anyarray;
        W.Local_get 3;
        W.Struct_get (t_vmap, 2);
        W.Local_get 1;
        W.Array_set t_anyarray;
        W.Local_get 3;
        W.Struct_get (t_vmap, 1);
        W.Ref_cast t_anyarray;
        W.Local_get 3;
        W.Struct_get (t_vmap, 2);
        W.Local_get 2;
        W.Array_set t_anyarray;
        W.Local_get 3;
        W.Local_get 3;
        W.Struct_get (t_vmap, 2);
        W.I32_const 1;
        W.I32_add;
        W.Struct_set (t_vmap, 2);
        W.Local_get 0;
      ];
  }

let rt_map_has () : W.func_type =
  (* map_has(m, k) -> Bool; a key the map could never store is simply
     not present, the interpreter's rule. Locals: 2 map, 3 i. *)
  {
    W.ftype_idx = t_numop;
    flocals = [ (1, W.RefNull t_vmap); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 0);
                    W.Ref_cast t_anyarray;
                    W.Local_get 3;
                    W.Array_get t_anyarray;
                    W.Local_get 1;
                    W.Call (rt "map_key_eq");
                    W.If
                      ( W.Void,
                        [ W.I32_const 1; W.Struct_new t_vbool; W.Return ],
                        [] );
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.I32_const 0;
        W.Struct_new t_vbool;
      ];
  }

let rt_map_remove () : W.func_type =
  (* map_remove(m, k) -> m: the tail shifts left one slot from the
     removed position, so the relative order survives. Locals: 2 map,
     3 i, 4 shift cursor. *)
  {
    W.ftype_idx = t_list2;
    flocals = [ (1, W.RefNull t_vmap); (2, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Struct_get (t_vmap, 0);
                    W.Ref_cast t_anyarray;
                    W.Local_get 3;
                    W.Array_get t_anyarray;
                    W.Local_get 1;
                    W.Call (rt "map_key_eq");
                    W.If
                      ( W.Void,
                        [
                          W.Local_get 3;
                          W.Local_set 4;
                          W.Block
                            ( W.Void,
                              [
                                W.Loop
                                  ( W.Void,
                                    [
                                      W.Local_get 4;
                                      W.Local_get 2;
                                      W.Struct_get (t_vmap, 2);
                                      W.I32_const 1;
                                      W.I32_sub;
                                      W.I32_ge;
                                      W.Br_if 1;
                                      (* keys[i] = keys[i + 1] *)
                                      W.Local_get 2;
                                      W.Struct_get (t_vmap, 0);
                                      W.Ref_cast t_anyarray;
                                      W.Local_get 4;
                                      W.Local_get 2;
                                      W.Struct_get (t_vmap, 0);
                                      W.Ref_cast t_anyarray;
                                      W.Local_get 4;
                                      W.I32_const 1;
                                      W.I32_add;
                                      W.Array_get t_anyarray;
                                      W.Array_set t_anyarray;
                                      (* values[i] = values[i + 1] *)
                                      W.Local_get 2;
                                      W.Struct_get (t_vmap, 1);
                                      W.Ref_cast t_anyarray;
                                      W.Local_get 4;
                                      W.Local_get 2;
                                      W.Struct_get (t_vmap, 1);
                                      W.Ref_cast t_anyarray;
                                      W.Local_get 4;
                                      W.I32_const 1;
                                      W.I32_add;
                                      W.Array_get t_anyarray;
                                      W.Array_set t_anyarray;
                                      W.Local_get 4;
                                      W.I32_const 1;
                                      W.I32_add;
                                      W.Local_set 4;
                                      W.Br 0;
                                    ] );
                              ] );
                          W.Local_get 2;
                          W.Local_get 2;
                          W.Struct_get (t_vmap, 2);
                          W.I32_const 1;
                          W.I32_sub;
                          W.Struct_set (t_vmap, 2);
                          W.Local_get 0;
                          W.Return;
                        ],
                        [] );
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 0;
      ];
  }

let rt_map_len () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Struct_get (t_vmap, 2);
        W.I64_extend_i32_s;
        W.Struct_new t_vint;
      ];
  }

(* map_keys / map_values(m) -> a fresh Array in insertion order. *)
let rt_map_collect (field : int) : W.func_type =
  (* Locals: 1 map, 2 fresh, 3 i. *)
  {
    W.ftype_idx = t_sig1;
    flocals = [ (1, W.RefNull t_vmap); (1, W.RefNull t_anyarray); (1, W.I32) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vmap;
        W.Local_set 1;
        W.Local_get 1;
        W.Struct_get (t_vmap, 2);
        W.Array_new_default t_anyarray;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Struct_get (t_vmap, 2);
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Local_get 3;
                    W.Local_get 1;
                    W.Struct_get (t_vmap, field);
                    W.Ref_cast t_anyarray;
                    W.Local_get 3;
                    W.Array_get t_anyarray;
                    W.Array_set t_anyarray;
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 2;
      ];
  }

let rt_map_keys = rt_map_collect 0
let rt_map_values = rt_map_collect 1

(* str_quote(s) -> $vstring: the debug form's quoted string — double
   quotes around, backslash and quote escaped, the three common control
   characters spelled, every other control byte (< 0x20) as three-digit
   octal, everything else raw. Two passes: the escaped length first,
   then the fill. Locals: 1 source, 2 length, 3 output, 4 i, 5 o, 6 byte. *)
let rt_str_quote () : W.func_type =
  let is_esc =
    [
      W.Local_get 6;
      W.I32_const 34;
      W.I32_eq;
      W.Local_get 6;
      W.I32_const 92;
      W.I32_eq;
      W.I32_or;
      W.Local_get 6;
      W.I32_const 10;
      W.I32_eq;
      W.I32_or;
      W.Local_get 6;
      W.I32_const 9;
      W.I32_eq;
      W.I32_or;
      W.Local_get 6;
      W.I32_const 13;
      W.I32_eq;
      W.I32_or;
    ]
  in
  let is_ctrl = [ W.Local_get 6; W.I32_const 32; W.I32_lt_s ] in
  let second =
    [
      W.If_else
        ( W.Result W.I32,
          [ W.Local_get 6; W.I32_const 10; W.I32_eq ],
          [ W.I32_const 110 ],
          [
            W.If_else
              ( W.Result W.I32,
                [ W.Local_get 6; W.I32_const 9; W.I32_eq ],
                [ W.I32_const 116 ],
                [
                  W.If_else
                    ( W.Result W.I32,
                      [ W.Local_get 6; W.I32_const 13; W.I32_eq ],
                      [ W.I32_const 114 ],
                      [ W.Local_get 6 ] );
                ] );
          ] );
    ]
  in
  let octal =
    [
      W.Local_get 3;
      W.Local_get 5;
      W.I32_const 92;
      W.Array_set t_bytes;
      W.Local_get 3;
      W.Local_get 5;
      W.I32_const 1;
      W.I32_add;
      W.I32_const 48;
      W.Array_set t_bytes;
      W.Local_get 3;
      W.Local_get 5;
      W.I32_const 2;
      W.I32_add;
      W.Local_get 6;
      W.I32_const 3;
      W.I32_shr_u;
      W.I32_const 48;
      W.I32_add;
      W.Array_set t_bytes;
      W.Local_get 3;
      W.Local_get 5;
      W.I32_const 3;
      W.I32_add;
      W.Local_get 6;
      W.I32_const 7;
      W.I32_and;
      W.I32_const 48;
      W.I32_add;
      W.Array_set t_bytes;
      W.Local_get 5;
      W.I32_const 4;
      W.I32_add;
      W.Local_set 5;
    ]
  in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (2, W.I32);
        (1, W.I32);
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vstring;
        W.Struct_get (t_vstring, 0);
        W.Local_set 1;
        W.Local_get 1;
        W.Array_len t_bytes;
        W.Local_set 2;
        (* the escaped length: two quotes plus one, two, or four per byte *)
        W.I32_const 2;
        W.Local_set 5;
        W.I32_const 0;
        W.Local_set 4;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 2;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 4;
                    W.Array_get_u t_bytes;
                    W.Local_set 6;
                    W.If_else
                      ( W.Void,
                        is_esc,
                        [
                          W.Local_get 5; W.I32_const 2; W.I32_add; W.Local_set 5;
                        ],
                        [
                          W.If_else
                            ( W.Void,
                              is_ctrl,
                              [
                                W.Local_get 5;
                                W.I32_const 4;
                                W.I32_add;
                                W.Local_set 5;
                              ],
                              [
                                W.Local_get 5;
                                W.I32_const 1;
                                W.I32_add;
                                W.Local_set 5;
                              ] );
                        ] );
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 4;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 5;
        W.Array_new_default t_bytes;
        W.Local_set 3;
        W.Local_get 3;
        W.I32_const 0;
        W.I32_const 34;
        W.Array_set t_bytes;
        W.I32_const 1;
        W.Local_set 5;
        W.I32_const 0;
        W.Local_set 4;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 2;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 4;
                    W.Array_get_u t_bytes;
                    W.Local_set 6;
                    W.If_else
                      ( W.Void,
                        is_esc,
                        [
                          W.Local_get 3;
                          W.Local_get 5;
                          W.I32_const 92;
                          W.Array_set t_bytes;
                          W.Local_get 3;
                          W.Local_get 5;
                          W.I32_const 1;
                          W.I32_add;
                        ]
                        @ second
                        @ [
                            W.Array_set t_bytes;
                            W.Local_get 5;
                            W.I32_const 2;
                            W.I32_add;
                            W.Local_set 5;
                          ],
                        [
                          W.If_else
                            ( W.Void,
                              is_ctrl,
                              octal,
                              [
                                W.Local_get 3;
                                W.Local_get 5;
                                W.Local_get 6;
                                W.Array_set t_bytes;
                                W.Local_get 5;
                                W.I32_const 1;
                                W.I32_add;
                                W.Local_set 5;
                              ] );
                        ] );
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 4;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 3;
        W.Local_get 5;
        W.I32_const 34;
        W.Array_set t_bytes;
        W.Local_get 3;
        W.Struct_new t_vstring;
      ];
  }

(* bytes_str(b) -> $vstring: "Bytes[n]", the interpreter's rendering.
   Locals: 2 accumulator, 3 the length as bytes, 4 scratch (the
   constants). *)
let rt_bytes_str () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals =
      [ (1, W.RefNull t_bytes); (1, W.RefNull t_bytes); (2, W.RefNull t_bytes) ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vbytes;
        W.Struct_get (t_vbytes, 0);
        W.Array_len t_bytes;
        W.I64_extend_i32_u;
        W.Call (rt "int_str");
        W.Local_set 3;
      ]
      @ (bytes_const "Bytes[" @ [ W.Local_set 2 ])
      @ [ W.Local_get 2; W.Local_get 3; W.Call (rt "strcat"); W.Local_set 2 ]
      @ (W.Local_get 2 :: bytes_const "]")
      @ [
          W.Call (rt "strcat");
          W.Local_set 2;
          W.Local_get 2;
          W.Struct_new t_vstring;
        ];
  }

(* map_dbg(v) -> $vstring: the debug form the map's rendering, instance
   dumps and get-miss message share. A string shows quoted; tuples,
   arrays, Lists and ArrayBuilders recurse through this helper, and a
   Map renders through map_str's own debug entries; every other value
   goes through the shared to_str. Locals: 1 accumulator, 2 array
   elements (tuple/array), 3 index, 4 bytes_const scratch, 5 first,
   6 list node, 7 builder. *)
let rt_map_dbg () : W.func_type =
  let test t = [ W.Local_get 0; W.Ref_test t ] in
  let branch t produce cont =
    W.If_else (W.Result W.Anyref, test t, produce, cont)
  in
  let indexed open_ close_ setup length elem =
    bytes_const open_ @ [ W.Local_set 1 ] @ setup
    @ [
        W.I32_const 0;
        W.Local_set 3;
        W.I32_const 1;
        W.Local_set 5;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [ W.Local_get 3 ] @ length
                  @ [
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 5;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 1 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Local_get 1;
                    ]
                  @ elem
                  @ [
                      W.Call (rt "map_dbg");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 1;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
            ] );
      ]
    @ (W.Local_get 1 :: bytes_const close_)
    @ [
        W.Call (rt "strcat");
        W.Local_set 1;
        W.Local_get 1;
        W.Struct_new t_vstring;
      ]
  in
  let tuple_code =
    indexed "(" ")"
      [
        W.Local_get 0;
        W.Ref_cast t_vtuple;
        W.Struct_get (t_vtuple, 0);
        W.Local_set 2;
      ]
      [ W.Local_get 2; W.Array_len t_anyarray ]
      [ W.Local_get 2; W.Local_get 3; W.Array_get t_anyarray ]
  in
  let array_code =
    indexed "[" "]"
      [ W.Local_get 0; W.Ref_cast t_anyarray; W.Local_set 2 ]
      [ W.Local_get 2; W.Array_len t_anyarray ]
      [ W.Local_get 2; W.Local_get 3; W.Array_get t_anyarray ]
  in
  let builder_code =
    indexed "ArrayBuilder[" "]"
      [ W.Local_get 0; W.Ref_cast t_vbuilder; W.Local_set 7 ]
      [ W.Local_get 7; W.Struct_get (t_vbuilder, 1) ]
      [
        W.Local_get 7;
        W.Struct_get (t_vbuilder, 0);
        W.Ref_cast t_anyarray;
        W.Local_get 3;
        W.Array_get t_anyarray;
      ]
  in
  let list_code =
    bytes_const "List[" @ [ W.Local_set 1 ]
    @ [
        W.Local_get 0;
        W.Ref_cast t_vlist;
        W.Struct_get (t_vlist, 0);
        W.Local_set 6;
        W.I32_const 1;
        W.Local_set 5;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 6;
                    W.Ref_is_null;
                    W.Br_if 1;
                    W.Local_get 5;
                    W.I32_eqz;
                    W.If
                      ( W.Void,
                        (W.Local_get 1 :: bytes_const ", ")
                        @ [ W.Call (rt "strcat"); W.Local_set 1 ],
                        [] );
                    W.I32_const 0;
                    W.Local_set 5;
                    W.Local_get 1;
                    W.Local_get 6;
                    W.Ref_cast t_lnode;
                    W.Struct_get (t_lnode, 0);
                    W.Call (rt "map_dbg");
                    W.Ref_cast t_vstring;
                    W.Struct_get (t_vstring, 0);
                    W.Call (rt "strcat");
                    W.Local_set 1;
                    W.Local_get 6;
                    W.Ref_cast t_lnode;
                    W.Struct_get (t_lnode, 2);
                    W.Local_set 6;
                    W.Br 0;
                  ] );
            ] );
      ]
    @ (W.Local_get 1 :: bytes_const "]")
    @ [
        W.Call (rt "strcat");
        W.Local_set 1;
        W.Local_get 1;
        W.Struct_new t_vstring;
      ]
  in
  let fallback =
    branch t_vmap
      [ W.Local_get 0; W.Call (rt "map_str") ]
      [ W.Local_get 0; W.Call (rt "to_str") ]
  in
  let builder_branch = branch t_vbuilder builder_code [ fallback ] in
  let list_branch = branch t_vlist list_code [ builder_branch ] in
  let array_branch = branch t_anyarray array_code [ list_branch ] in
  let tuple_branch = branch t_vtuple tuple_code [ array_branch ] in
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_bytes);
        (1, W.RefNull t_anyarray);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.RefNull t_lnode);
        (1, W.RefNull t_vbuilder);
      ];
    fbody =
      [
        W.If_else
          ( W.Result W.Anyref,
            test t_vstring,
            [ W.Local_get 0; W.Call (rt "str_quote") ],
            [ tuple_branch ] );
      ];
  }

let rt_map_str () : W.func_type =
  (* map_str(m) -> $vstring: "{key: value}" in insertion order, keys
     and values through map_dbg. Locals: 1 map, 2 result, 3 i,
     4 scratch (the constants), 5 first. *)
  {
    W.ftype_idx = t_sig1;
    flocals =
      [
        (1, W.RefNull t_vmap);
        (1, W.RefNull t_bytes);
        (1, W.I32);
        (1, W.RefNull t_bytes);
        (1, W.I32);
      ];
    fbody =
      bytes_const "{" @ [ W.Local_set 2 ]
      @ [
          W.Local_get 0;
          W.Ref_cast t_vmap;
          W.Local_set 1;
          W.I32_const 0;
          W.Local_set 3;
          W.I32_const 1;
          W.Local_set 5;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 1;
                      W.Struct_get (t_vmap, 2);
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 5;
                      W.I32_eqz;
                      W.If
                        ( W.Void,
                          (W.Local_get 2 :: bytes_const ", ")
                          @ [ W.Call (rt "strcat"); W.Local_set 2 ],
                          [] );
                      W.I32_const 0;
                      W.Local_set 5;
                      W.Local_get 2;
                      W.Local_get 1;
                      W.Struct_get (t_vmap, 0);
                      W.Ref_cast t_anyarray;
                      W.Local_get 3;
                      W.Array_get t_anyarray;
                      W.Call (rt "map_dbg");
                      W.Ref_cast t_vstring;
                      W.Struct_get (t_vstring, 0);
                      W.Call (rt "strcat");
                      W.Local_set 2;
                    ]
                    @ (W.Local_get 2 :: bytes_const ": ")
                    @ [
                        W.Call (rt "strcat");
                        W.Local_set 2;
                        W.Local_get 2;
                        W.Local_get 1;
                        W.Struct_get (t_vmap, 1);
                        W.Ref_cast t_anyarray;
                        W.Local_get 3;
                        W.Array_get t_anyarray;
                        W.Call (rt "map_dbg");
                        W.Ref_cast t_vstring;
                        W.Struct_get (t_vstring, 0);
                        W.Call (rt "strcat");
                        W.Local_set 2;
                        W.Local_get 3;
                        W.I32_const 1;
                        W.I32_add;
                        W.Local_set 3;
                        W.Br 0;
                      ] );
              ] );
        ]
      @ (W.Local_get 2 :: bytes_const "}")
      @ [
          W.Call (rt "strcat");
          W.Local_set 2;
          W.Local_get 2;
          W.Struct_new t_vstring;
        ];
  }

(* map_key_eq(a, b) -> i32: two boxed keys compare by content within a
   kind; different kinds never compare equal, so the scan walks past.
   A Byte key is the $vbyte kind, an Int64 key $vint — the two never
   meet. *)
let rt_map_key_eq () : W.func_type =
  let both t a b =
    [ W.Local_get a; W.Ref_test t; W.Local_get b; W.Ref_test t; W.I32_and ]
  in
  let prim t op =
    [
      W.Local_get 0;
      W.Ref_cast t;
      W.Struct_get (t, 0);
      W.Local_get 1;
      W.Ref_cast t;
      W.Struct_get (t, 0);
      op;
    ]
  in
  {
    W.ftype_idx = t_sig2;
    flocals = [];
    fbody =
      [
        W.If_else
          ( W.Result W.I32,
            both t_vbyte 0 1,
            prim t_vbyte W.I64_eq,
            [
              W.If_else
                ( W.Result W.I32,
                  both t_vint 0 1,
                  prim t_vint W.I64_eq,
                  [
                    W.If_else
                      ( W.Result W.I32,
                        both t_vfloat 0 1,
                        prim t_vfloat W.F64_eq,
                        [
                          W.If_else
                            ( W.Result W.I32,
                              both t_vbool 0 1,
                              prim t_vbool W.I32_eq,
                              [
                                W.If_else
                                  ( W.Result W.I32,
                                    both t_vchar 0 1,
                                    prim t_vchar W.I32_eq,
                                    [
                                      W.If_else
                                        ( W.Result W.I32,
                                          both t_vstring 0 1,
                                          bytes_of 0 @ bytes_of 1
                                          @ [ W.Call (rt "str_eq") ],
                                          [ W.I32_const 0 ] );
                                    ] );
                              ] );
                        ] );
                  ] );
            ] );
      ];
  }

(* box(v) -> (ref null $vbox). *)
let rt_box () : W.func_type =
  {
    W.ftype_idx = t_sig1;
    flocals = [];
    fbody = [ W.Local_get 0; W.Struct_new t_vbox ];
  }

(* The wasi mode's guest-side float formatter, wat level: the interpreter's
   own rule. -0 renders as "-0.0"; an integral value under 1e16 as its
   digits + ".0" (the digits from the i64, never a floating scale);
   everything else six significant digits — fixed form while the decimal
   exponent of the leading digit sits in [-4, 6), exponent form outside
   it, the exponent signed and zero-padded to two, the trailing zeros
   gone. The six digits are the first six of the value's exact decimal
   expansion, taken in the linear memory — the mantissa times 5^pe, or
   times 2^-pe from 2^53 up, carried in base 10^18 limbs and spelled
   digit by digit — with a tie at the sixth digit to even: the walk
   printf's %g takes, where a scaled double rounds its own way. The body
   is built after the pool's globals list has been snapshotted, so its
   constants ride raw bytes (string_bytes_instrs), never the pool.

   Scratch, all between the wasi cells and the stream scratch: the limbs
   at [limbs, digits), little-endian; the expansion's digits at [digits,
   out), then the kept digits over them; the answer at [out,
   wasi_scratch). Locals: 1 prod, 2 cy, 3 q, 4 top, 5 fac (i64); 6 neg,
   7 p, 8 e11, 9 s, 10 x, 11 nl, 12 i, 13 cnt, 14 keep, 15 k, 16 nd,
   17 dp, 18 c, 19 nz, 20 up, 21 len (i32); 22 ax (f64). *)
let rt_float_str (env : env) : W.func_type =
  let prod = 1 and cy = 2 and q = 3 and top = 4 and fac = 5 in
  let neg = 6
  and p = 7
  and e11 = 8
  and s = 9
  and x = 10
  and nl = 11
  and i = 12 in
  let cnt = 13 and keep = 14 and k = 15 and nd = 16 and dp = 17 and c = 18 in
  let nz = 19 and up = 20 and len = 21 and ax = 22 in
  (* the formatter's scratch: 48 limbs, then the digits, then the answer
     — the wasi cells end at 0x1618 and the stream scratch starts at
     0x2000 *)
  let limbs = 0x1700 and digits = 0x1880 and out = 0x1C00 in
  let base = 1000000000000000000L in
  let lg i = W.Local_get i and ls i = W.Local_set i in
  let i32 i = W.I32_const i and i64 x = W.I64_const x in
  let f64 x = W.F64_const x in
  (* [p] += [n] *)
  let adv n = [ lg p; i32 n; W.I32_add; ls p ] in
  let adv_k = [ lg p; lg k; W.I32_add; ls p ] in
  (* the byte [c] at [p], which steps past it *)
  let put1 c = [ lg p; i32 c; W.I32_store8 ] @ adv 1 in
  (* the byte [src] builds at [p], which steps past it — the address
     goes under the value: the store pops the value off the top first *)
  let putv src = [ lg p ] @ src @ [ W.I32_store8 ] @ adv 1 in
  (* [k] zeros at [p] *)
  let zeros =
    [
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [ lg k; W.I32_eqz; W.Br_if 1 ]
                @ put1 48
                @ [ lg k; i32 1; W.I32_sub; ls k; W.Br 0 ] );
          ] );
    ]
  in
  (* [k] bytes from the address [src] builds at [p] *)
  let blit src =
    [
      i32 0;
      ls i;
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [ lg i; lg k; W.I32_ge; W.Br_if 1; lg p; lg i; W.I32_add ]
                @ src
                @ [
                    lg i;
                    W.I32_add;
                    W.I32_load8_u;
                    W.I32_store8;
                    lg i;
                    i32 1;
                    W.I32_add;
                    ls i;
                    W.Br 0;
                  ] );
          ] );
    ]
    @ adv_k
  in
  (* the i64 in [v] at the address [addr] builds — two i32 stores, the
     instruction set carries no i64 store *)
  let st64 v addr =
    addr
    @ [ lg v; W.I32_wrap_i64; W.I32_store ]
    @ addr
    @ [
        i32 4;
        W.I32_add;
        lg v;
        i64 32L;
        W.I64_shr_u;
        W.I32_wrap_i64;
        W.I32_store;
      ]
  in
  (* the address of limb [idx] *)
  let limb idx = [ i32 limbs; lg idx; i32 3; W.I32_shl; W.I32_add ] in
  (* [k] digits of [prod], the last one first, written backward from
     [p + k]; [dp] holds the count across the loop — no caller of the
     digit writers has a digit pointer live *)
  let backward =
    [
      lg k;
      ls dp;
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [
                  lg k;
                  W.I32_eqz;
                  W.Br_if 1;
                  lg p;
                  i32 1;
                  W.I32_sub;
                  W.Local_tee p;
                  lg prod;
                  i64 10L;
                  W.I64_rem_u;
                  W.I32_wrap_i64;
                  i32 48;
                  W.I32_add;
                  W.I32_store8;
                  lg prod;
                  i64 10L;
                  W.I64_div_u;
                  ls prod;
                  lg k;
                  i32 1;
                  W.I32_sub;
                  ls k;
                  W.Br 0;
                ] );
          ] );
    ]
    @ [ lg p; lg dp; W.I32_add; ls p; lg dp; ls k ]
  in
  (* the decimal digits of the i64 in [src], forward at [p]: [k] counts
     them and ends as their count, [p] ends past them *)
  let digits_of src =
    [ lg src; ls prod; i32 0; ls k ]
    @ [
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    lg prod;
                    i64 10L;
                    W.I64_div_u;
                    ls prod;
                    lg k;
                    i32 1;
                    W.I32_add;
                    ls k;
                    lg prod;
                    W.I64_eqz;
                    W.Br_if 1;
                    W.Br 0;
                  ] );
            ] );
      ]
    @ (adv_k @ [ lg src; ls prod ])
    @ backward
  in
  (* a limb's eighteen digits, zero-padded, forward at [p] — [prod] holds
     the limb *)
  let eighteen = [ i32 18; ls k ] @ adv_k @ backward in
  let answer =
    [
      i32 out; lg p; i32 out; W.I32_sub; W.Call (rt "bytes_from_mem"); W.Return;
    ]
  in
  let minus_if = [ lg neg; W.If (W.Void, put1 45, []) ] in
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.F64 ], [ W.RefNull t_bytes ]));
    flocals = [ (5, W.I64); (16, W.I32); (1, W.F64) ];
    fbody =
      (* NaN: v != v — the interpreter's own spelling *)
      [
        lg 0;
        lg 0;
        W.F64_eq;
        W.I32_eqz;
        W.If (W.Void, string_bytes_instrs "nan" @ [ W.Return ], []);
      ]
      @ [
          (* -0 has the one bit pattern; [prod] then carries |v| — the
             sign bit comes off first *)
          lg 0;
          W.I64_reinterpret_f64;
          ls prod;
          lg prod;
          i64 0x8000000000000000L;
          W.I64_eq;
          W.If (W.Void, string_bytes_instrs "-0.0" @ [ W.Return ], []);
          lg prod;
          i64 63L;
          W.I64_shr_u;
          W.I32_wrap_i64;
          ls neg;
          lg prod;
          i64 0x7FFFFFFFFFFFFFFFL;
          W.I64_and;
          ls prod;
          lg prod;
          W.F64_reinterpret_i64;
          ls ax;
        ]
      @ [
          (* infinity: the biased exponent field all ones — a compare
             against the max finite double would catch that double too *)
          lg prod;
          i64 52L;
          W.I64_shr_u;
          i64 0x7FFL;
          W.I64_and;
          i64 0x7FFL;
          W.I64_eq;
          W.If
            ( W.Void,
              [
                lg neg;
                W.If (W.Void, string_bytes_instrs "-inf" @ [ W.Return ], []);
              ]
              @ string_bytes_instrs "inf" @ [ W.Return ],
              [] );
        ]
      @ [
          (* the integral door: floor(v) == v and |v| < 1e16 renders as
             the integer's digits + ".0" *)
          lg 0;
          W.F64_floor;
          lg 0;
          W.F64_eq;
          lg ax;
          f64 1e16;
          W.F64_lt;
          W.I32_and;
          W.If
            ( W.Void,
              [ lg ax; W.I64_trunc_f64_s; ls top; i32 out; ls p ]
              @ minus_if @ digits_of top @ put1 46 @ put1 48 @ answer,
              [] );
        ]
      @ [
          (* the mantissa and its binary scale — value = top / 2^s; a
             subnormal rides the fraction alone at scale 1074 *)
          lg prod;
          i64 52L;
          W.I64_shr_u;
          i64 0x7FFL;
          W.I64_and;
          W.I32_wrap_i64;
          ls e11;
          lg prod;
          i64 0xFFFFFFFFFFFFFL;
          W.I64_and;
          ls prod;
          lg e11;
          W.I32_eqz;
          W.If
            ( W.Void,
              [ lg prod; ls top; i32 1074; ls s ],
              [
                lg prod;
                i64 0x10000000000000L;
                W.I64_or;
                ls top;
                i32 1075;
                lg e11;
                W.I32_sub;
                ls s;
              ] );
          i32 1;
          ls nl;
        ]
      @ st64 top [ i32 limbs ]
      @ [
          (* a positive scale multiplies by fives, and the point sits s
             digits in; a negative one — from 2^53 up — multiplies by
             twos and the value is whole *)
          lg s;
          i32 0;
          W.I32_ge;
          W.If
            ( W.Void,
              [ i64 5L; ls fac; lg s; ls cnt ],
              [ i64 2L; ls fac; i32 0; lg s; W.I32_sub; ls cnt ] );
          (* top × fac, cnt times: limb by limb, the last carry growing N *)
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [ lg cnt; W.I32_eqz; W.Br_if 1; i64 0L; ls cy; i32 0; ls i ]
                    @ [
                        W.Block
                          ( W.Void,
                            [
                              W.Loop
                                ( W.Void,
                                  [ lg i; lg nl; W.I32_ge; W.Br_if 1 ]
                                  @ limb i
                                  @ [
                                      W.I64_load;
                                      lg fac;
                                      W.I64_mul;
                                      lg cy;
                                      W.I64_add;
                                      ls prod;
                                      lg prod;
                                      i64 base;
                                      W.I64_div_u;
                                      ls cy;
                                      lg prod;
                                      i64 base;
                                      W.I64_rem_u;
                                      ls prod;
                                    ]
                                  @ st64 prod (limb i)
                                  @ [ lg i; i32 1; W.I32_add; ls i; W.Br 0 ] );
                            ] );
                      ]
                    @ [
                        W.Block
                          ( W.Void,
                            [
                              W.Loop
                                ( W.Void,
                                  [
                                    lg cy;
                                    W.I64_eqz;
                                    W.Br_if 1;
                                    lg cy;
                                    i64 base;
                                    W.I64_rem_u;
                                    ls prod;
                                  ]
                                  @ st64 prod (limb nl)
                                  @ [
                                      lg cy;
                                      i64 base;
                                      W.I64_div_u;
                                      ls cy;
                                      lg nl;
                                      i32 1;
                                      W.I32_add;
                                      ls nl;
                                      W.Br 0;
                                    ] );
                            ] );
                      ]
                    @ [ lg cnt; i32 1; W.I32_sub; ls cnt; W.Br 0 ] );
              ] );
        ]
      @ [
          (* the digits, most significant first: the top limb bare, every
             one under it eighteen *)
          i32 digits;
          ls p;
        ]
      @ (limb nl @ [ i32 (-8); W.I32_add; W.I64_load; ls top ])
      @ digits_of top
      @ [
          lg nl;
          i32 2;
          W.I32_sub;
          ls i;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [ lg i; i32 0; W.I32_lt_s; W.Br_if 1 ]
                    @ limb i
                    @ [ W.I64_load; ls prod ]
                    @ eighteen
                    @ [ lg i; i32 1; W.I32_sub; ls i; W.Br 0 ] );
              ] );
          (* x is the decimal exponent of the leading digit: a negative
             scale leaves the value whole *)
          lg s;
          i32 0;
          W.I32_ge;
          W.If (W.Void, [], [ i32 0; ls s ]);
          lg p;
          i32 digits;
          W.I32_sub;
          ls len;
          lg len;
          i32 1;
          W.I32_sub;
          lg s;
          W.I32_sub;
          ls x;
          (* the first nd digits as one integer *)
          lg len;
          i32 6;
          W.I32_lt_s;
          W.If (W.Void, [ lg len; ls nd ], [ i32 6; ls nd ]);
          i64 0L;
          ls q;
          i32 digits;
          ls dp;
          lg nd;
          ls k;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      lg k;
                      W.I32_eqz;
                      W.Br_if 1;
                      lg q;
                      i64 10L;
                      W.I64_mul;
                      ls q;
                      lg dp;
                      W.I32_load8_u;
                      i32 48;
                      W.I32_sub;
                      W.I64_extend_i32_s;
                      lg q;
                      W.I64_add;
                      ls q;
                      lg dp;
                      i32 1;
                      W.I32_add;
                      ls dp;
                      lg k;
                      i32 1;
                      W.I32_sub;
                      ls k;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ [
          (* the seventh digit rounds the sixth: above five up, on five
             up when a digit follows or q is odd; 999999 carries to ten *)
          lg len;
          i32 7;
          W.I32_ge;
          W.If
            ( W.Void,
              [
                i32 (digits + 6);
                W.I32_load8_u;
                ls c;
                i32 0;
                ls nz;
                i32 (digits + 7);
                ls dp;
                W.Block
                  ( W.Void,
                    [
                      W.Loop
                        ( W.Void,
                          [
                            lg dp;
                            lg p;
                            W.I32_ge;
                            W.Br_if 1;
                            lg dp;
                            W.I32_load8_u;
                            i32 48;
                            W.I32_ne;
                            W.If (W.Void, [ i32 1; ls nz ], []);
                            lg dp;
                            i32 1;
                            W.I32_add;
                            ls dp;
                            W.Br 0;
                          ] );
                    ] );
                i32 0;
                ls up;
                lg c;
                i32 53;
                W.I32_gt;
                W.If
                  ( W.Void,
                    [ i32 1; ls up ],
                    [
                      lg c;
                      i32 53;
                      W.I32_eq;
                      W.If
                        ( W.Void,
                          [
                            lg nz;
                            lg q;
                            i64 1L;
                            W.I64_and;
                            i64 1L;
                            W.I64_eq;
                            W.I32_or;
                            W.If (W.Void, [ i32 1; ls up ], []);
                          ],
                          [] );
                    ] );
                lg up;
                W.If
                  ( W.Void,
                    [
                      lg q;
                      i64 1L;
                      W.I64_add;
                      ls q;
                      lg q;
                      i64 1000000L;
                      W.I64_eq;
                      W.If
                        ( W.Void,
                          [ i64 100000L; ls q; lg x; i32 1; W.I32_add; ls x ],
                          [] );
                    ],
                    [] );
              ],
              [] );
        ]
      @ [
          (* the kept digits overwrite the expansion's head; the zeros go
             from their tail, one digit at the least *)
          i32 digits;
          ls p;
        ]
      @ digits_of q
      @ [
          lg nd;
          ls keep;
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      i32 1;
                      lg keep;
                      W.I32_lt_s;
                      W.I32_eqz;
                      W.Br_if 1;
                      i32 (digits - 1);
                      lg keep;
                      W.I32_add;
                      W.I32_load8_u;
                      i32 48;
                      W.I32_ne;
                      W.Br_if 1;
                      lg keep;
                      i32 1;
                      W.I32_sub;
                      ls keep;
                      W.Br 0;
                    ] );
              ] );
        ]
      @ [ i32 out; ls p ]
      @ minus_if
      @ [
          lg x;
          i32 (-4);
          W.I32_lt_s;
          lg x;
          i32 6;
          W.I32_ge;
          W.I32_or;
          W.If
            ( W.Void,
              (* the exponent form: the leading digit, the fraction the
                 kept digits hold, the exponent signed and zero-padded to
                 two *)
              putv [ i32 digits; W.I32_load8_u ]
              @ [
                  i32 1;
                  lg keep;
                  W.I32_lt_s;
                  W.If
                    ( W.Void,
                      put1 46
                      @ [ lg keep; i32 1; W.I32_sub; ls k ]
                      @ blit [ i32 (digits + 1) ],
                      [] );
                ]
              @ put1 101
              @ [
                  lg x;
                  i32 0;
                  W.I32_ge;
                  W.If (W.Void, put1 43, put1 45);
                  lg x;
                  ls k;
                  lg k;
                  i32 0;
                  W.I32_ge;
                  W.If (W.Void, [], [ i32 0; lg k; W.I32_sub; ls k ]);
                  lg k;
                  i32 10;
                  W.I32_lt_s;
                  W.If (W.Void, put1 48, []);
                  (* three digits at most: the hundreds when they are
                     there — after them the tens print even at zero —
                     then the last always; [up] remembers the hundreds *)
                  i32 0;
                  ls up;
                  lg k;
                  i32 100;
                  W.I32_ge;
                  W.If
                    ( W.Void,
                      putv [ lg k; i32 100; W.I32_div_s; i32 48; W.I32_add ]
                      @ [ i32 1; ls up; lg k; i32 100; W.I32_rem_s; ls k ],
                      [] );
                  lg up;
                  lg k;
                  i32 10;
                  W.I32_ge;
                  W.I32_or;
                  W.If
                    ( W.Void,
                      putv [ lg k; i32 10; W.I32_div_s; i32 48; W.I32_add ]
                      @ [ lg k; i32 10; W.I32_rem_s; ls k ],
                      [] );
                ]
              @ putv [ lg k; i32 48; W.I32_add ]
              @ answer,
              (* the fixed form: from one, x + 1 integer digits and the
                 fraction the kept digits still hold; under one, zeros to
                 the leading digit *)
              [
                lg x;
                i32 0;
                W.I32_ge;
                W.If
                  ( W.Void,
                    [ lg x; i32 1; W.I32_add; ls k ]
                    @ blit [ i32 digits ]
                    @ [
                        i32 1;
                        lg keep;
                        lg x;
                        W.I32_sub;
                        W.I32_lt_s;
                        W.If
                          ( W.Void,
                            put1 46
                            @ [
                                lg keep; lg x; W.I32_sub; i32 1; W.I32_sub; ls k;
                              ]
                            @ blit [ i32 (digits + 1); lg x; W.I32_add ],
                            [] );
                      ],
                    put1 48 @ put1 46
                    @ [ i32 0; lg x; W.I32_sub; i32 1; W.I32_sub; ls k ]
                    @ zeros
                    @ [ lg keep; ls k ]
                    @ blit [ i32 digits ] );
              ]
              @ answer );
        ]
      (* every path above returns, but the function-level end still owes
         the result type — the unreachable door satisfies it *)
      @ [ W.Unreachable ];
  }

(* ---- The wasi filesystem runtime ----

   The guest-side half of the wasi:filesystem@0.3.0 door: the error
   texts the Node host's strerror table spells, the preopen fetch, the
   path resolution onto the preopen table, the bounded stream read, the
   fs write cycle, the fd table, the name sort, the open-at wrapper,
   the environment scan, the argv array, the entropy fill, and the
   directory-entry scan. These bodies are built after the string pool's
   snapshot, so every constant rides raw bytes (string_bytes_instrs),
   never the pool. The W AST has no load-offset form, so every field
   read computes its address with an I32_add and answers through the
   fixed scratch cells. *)

(* wasi_err_text(code) -> $vstring: the fs error-code case to the Node
   strerror text the goldens pin; an unmapped case answers its wasi
   case name, the honest fallback for a code the golden set never
   reaches. The mapped texts are the host's STRERROR table, so an
   error path prints byte-identically across the two engines. *)
let wasi_err_text_cases : (int * string) list =
  [
    (0, "Permission denied");
    (1, "already");
    (2, "Bad file descriptor");
    (3, "busy");
    (4, "deadlock");
    (5, "quota");
    (6, "File exists");
    (7, "File too large");
    (8, "illegal-byte-sequence");
    (9, "in-progress");
    (10, "Interrupted system call");
    (11, "Invalid argument");
    (12, "Input/output error");
    (13, "Is a directory");
    (14, "Too many levels of symbolic links");
    (15, "too-many-links");
    (16, "message-size");
    (17, "File name too long");
    (18, "no-device");
    (19, "No such file or directory");
    (20, "no-lock");
    (21, "insufficient-memory");
    (22, "No space left on device");
    (23, "Not a directory");
    (24, "Directory not empty");
    (25, "not-recoverable");
    (26, "unsupported");
    (27, "no-tty");
    (28, "no-such-device");
    (29, "overflow");
    (30, "Operation not permitted");
    (31, "pipe");
    (32, "Read-only file system");
    (33, "Illegal seek");
    (34, "text-file-busy");
    (35, "cross-device");
  ]

let rt_wasi_err_text (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32; W.I32 ], [ W.Anyref ]));
    flocals = [];
    fbody =
      [
        W.Block
          ( W.Result W.Anyref,
            List.concat_map
              (fun (i, text) ->
                [
                  W.Local_get 0;
                  W.I32_const i;
                  W.I32_eq;
                  W.If
                    ( W.Void,
                      string_bytes_instrs text
                      @ [ W.Struct_new t_vstring; W.Br 1 ],
                      [] );
                ])
              wasi_err_text_cases
            @ [
                (* 36 = other(option<string>): the host's own text rides
                   the answer variant — the error-code's tag sits at
                   retp+4, the option's tag at retp+8, the string's
                   (ptr, len) at retp+12/+16 (the string itself the host
                   wrote through the provider's realloc). A none payload
                   falls back to the fixed text. *)
                W.Local_get 0;
                W.I32_const 36;
                W.I32_eq;
                W.If
                  ( W.Void,
                    [
                      W.Block
                        ( W.Void,
                          [
                            W.Local_get 1;
                            W.I32_const 8;
                            W.I32_add;
                            W.I32_load8_u;
                            W.I32_const 1;
                            W.I32_ne;
                            W.Br_if 0;
                            W.Local_get 1;
                            W.I32_const 12;
                            W.I32_add;
                            W.I32_load;
                            W.Local_get 1;
                            W.I32_const 16;
                            W.I32_add;
                            W.I32_load;
                            W.Call (rt "bytes_from_mem");
                            W.Struct_new t_vstring;
                            W.Br 1;
                          ] );
                    ]
                    @ string_bytes_instrs "the host refused the operation"
                    @ [ W.Struct_new t_vstring; W.Br 1 ],
                    [] );
              ]
            @ string_bytes_instrs "unknown error"
            @ [ W.Struct_new t_vstring ] );
      ];
  }

(* wasi_fs_init(): the once-flagged preopen fetch — get-directories
   fills the 12-byte-entry table at 0x1008, get-initial-cwd anchors the
   relative-path resolution at 0x1100 (0.3 has no cwd concept; the hint
   is the resolution's only cwd). Locals: 0 p, 1 n, 2 slot, 3 i. *)
let rt_wasi_fs_init (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([], []));
    flocals = [ (4, W.I32) ];
    fbody =
      [ W.I32_const wasi_fs_flag; W.I32_load; W.If (W.Void, [ W.Return ], []) ]
      @ [
          W.I32_const wasi_fs_flag;
          W.I32_const 1;
          W.I32_store;
          W.I32_const wasi_retp_a;
          W.Call i_pre;
          W.I32_const wasi_retp_a;
          W.I32_load;
          W.Local_set 0;
          W.I32_const wasi_retp_a;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.Local_set 1;
          W.I32_const wasi_pre_base;
          W.Local_set 2;
          W.I32_const 0;
          W.Local_set 3;
        ]
      @ [
          (* the copy loop rides a wrapping block: the Br_if 1 exit must
             land on the block and fall through to the count store, not
             on the function-level label (an early return that skipped
             the cwd fetch and the count store) *)
          W.Block
            ( W.Void,
              [
                W.Loop
                  ( W.Void,
                    [
                      W.Local_get 3;
                      W.Local_get 1;
                      W.I32_ge;
                      W.Br_if 1;
                      W.Local_get 2;
                      W.Local_get 0;
                      W.I32_load;
                      W.I32_store;
                      W.Local_get 2;
                      W.I32_const 4;
                      W.I32_add;
                      W.Local_get 0;
                      W.I32_const 4;
                      W.I32_add;
                      W.I32_load;
                      W.I32_store;
                      W.Local_get 2;
                      W.I32_const 8;
                      W.I32_add;
                      W.Local_get 0;
                      W.I32_const 8;
                      W.I32_add;
                      W.I32_load;
                      W.I32_store;
                      W.Local_get 2;
                      W.I32_const 12;
                      W.I32_add;
                      W.Local_set 2;
                      W.Local_get 0;
                      W.I32_const 12;
                      W.I32_add;
                      W.Local_set 0;
                      W.Local_get 3;
                      W.I32_const 1;
                      W.I32_add;
                      W.Local_set 3;
                      W.Br 0;
                    ] );
              ] );
          W.I32_const wasi_pre_count;
          W.Local_get 1;
          W.I32_store;
          W.I32_const wasi_retp_b;
          W.Call i_cwd;
        ]
      @ [
          (* the option<string> answer: the tag byte at 0x1608, the
             (ptr, len) at +4 and +8 *)
          W.I32_const wasi_retp_b;
          W.I32_load8_u;
          W.I32_const 1;
          W.I32_eq;
          W.If
            ( W.Void,
              [
                W.I32_const wasi_cwd_cell;
                W.I32_const wasi_retp_b;
                W.I32_const 4;
                W.I32_add;
                W.I32_load;
                W.I32_store;
                W.I32_const wasi_cwd_cell;
                W.I32_const 4;
                W.I32_add;
                W.I32_const wasi_retp_b;
                W.I32_const 8;
                W.I32_add;
                W.I32_load;
                W.I32_store;
              ],
              [
                W.I32_const wasi_cwd_cell;
                W.I32_const 4;
                W.I32_add;
                W.I32_const 0;
                W.I32_store;
              ] );
        ];
  }

(* wasi_mem_eq(a, b, n) -> 1 when the byte ranges match. *)
let rt_wasi_mem_eq (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32; W.I32; W.I32 ], [ W.I32 ]));
    flocals = [ (1, W.I32) ];
    (* 3 = i *)
    fbody =
      [
        W.I32_const 0;
        W.Local_set 3;
        W.Loop
          ( W.Void,
            [
              W.Local_get 3;
              W.Local_get 2;
              W.I32_ge;
              W.If (W.Void, [ W.I32_const 1; W.Return ], []);
              W.Local_get 0;
              W.Local_get 3;
              W.I32_add;
              W.I32_load8_u;
              W.Local_get 1;
              W.Local_get 3;
              W.I32_add;
              W.I32_load8_u;
              W.I32_ne;
              W.If (W.Void, [ W.I32_const 0; W.Return ], []);
              W.Local_get 3;
              W.I32_const 1;
              W.I32_add;
              W.Local_set 3;
              W.Br 0;
            ] );
        (* the loop only ever exits through the two returns; the
           fallthrough edge still owes the validator an i32 *)
        W.Unreachable;
      ];
  }

(* wasi_resolve(ptr, len) -> (desc, rel ptr, rel len): the path onto
   the preopen table. Absolute paths match the longest preopen prefix
   with a boundary check (the root preopen "/" matches everything,
   stripping its slash); relative paths anchor on the get-initial-cwd
   hint — 0.3 has no cwd concept, so a missing hint leaves the door
   answering desc 0, the caller's honest no-entry. desc 0 = uncovered.
   Locals: 2 desc, 3 relp, 4 rell, 5 p, 6 n, 7 slot, 8 i, 9 plen,
   10 match, 11 best desc, 12 best plen, 13 best relp, 14 best rell,
   15 buf. *)
let rt_wasi_resolve (env : env) : W.func_type =
  let uncovered =
    [
      W.I32_const 0;
      W.Local_set 2;
      W.I32_const 99;
      W.Local_set 3;
      W.I32_const 0;
      W.Local_set 4;
      W.Local_get 2;
      W.Local_get 3;
      W.Local_get 4;
      W.Return;
    ]
  in
  let take_best =
    (* the matched preopen: its descriptor rides slot 7's word 0; the
       rel values were computed into 13/14 by the match arm *)
    [
      W.Local_get 7;
      W.I32_load;
      W.Local_set 11;
      W.Local_get 9;
      W.Local_set 12;
      W.Local_get 13;
      W.Local_set 3;
      W.Local_get 14;
      W.Local_set 4;
    ]
  in
  {
    W.ftype_idx =
      type_idx env (W.FuncT ([ W.I32; W.I32 ], [ W.I32; W.I32; W.I32 ]));
    flocals = List.init 14 (fun _ -> (1, W.I32));
    fbody =
      [ W.Call (rt "wasi_fs_init") ]
      @ [
          W.Local_get 1;
          W.I32_eqz;
          W.If (W.Void, uncovered, []);
          W.Local_get 0;
          W.I32_load8_u;
          W.I32_const 0x2f;
          W.I32_eq;
        ]
      @ [
          W.If
            ( W.Void,
              [
                W.I32_const 0;
                W.Local_set 11;
                W.I32_const 0;
                W.Local_set 12;
                W.I32_const wasi_pre_count;
                W.I32_load;
                W.Local_set 6;
                W.I32_const wasi_pre_base;
                W.Local_set 7;
                W.I32_const 0;
                W.Local_set 8;
                (* the scan rides a wrapping block: the Br_if 1 exit must
                   land on the block and fall through to the best-match
                   pick, not on the if's own label (an exit that skipped
                   the match and dropped an absolute path into the
                   relative-path code below) *)
                W.Block
                  ( W.Void,
                    [
                      W.Loop
                        ( W.Void,
                          [
                            W.Local_get 8;
                            W.Local_get 6;
                            W.I32_ge;
                            W.Br_if 1;
                            W.Local_get 7;
                            W.I32_const 8;
                            W.I32_add;
                            W.I32_load;
                            W.Local_set 9;
                            W.I32_const 0;
                            W.Local_set 10;
                            W.Local_get 9;
                            W.I32_const 1;
                            W.I32_eq;
                            W.If
                              ( W.Void,
                                [
                                  (* the root preopen "/": rel is the path
                               minus its slash *)
                                  W.I32_const 1;
                                  W.Local_set 10;
                                  W.Local_get 0;
                                  W.I32_const 1;
                                  W.I32_add;
                                  W.Local_set 13;
                                  W.Local_get 1;
                                  W.I32_const 1;
                                  W.I32_sub;
                                  W.Local_set 14;
                                ],
                                [] );
                            W.Local_get 9;
                            W.I32_const 1;
                            W.I32_gt;
                            W.Local_get 1;
                            W.Local_get 9;
                            W.I32_ge;
                            W.I32_and;
                            W.Local_get 10;
                            W.I32_eqz;
                            W.I32_and;
                            W.If
                              ( W.Void,
                                [
                                  W.Local_get 0;
                                  W.Local_get 7;
                                  W.I32_const 4;
                                  W.I32_add;
                                  W.I32_load;
                                  W.Local_get 9;
                                  W.Call (rt "wasi_mem_eq");
                                  W.If
                                    ( W.Void,
                                      [
                                        W.Local_get 1;
                                        W.Local_get 9;
                                        W.I32_eq;
                                        W.If
                                          ( W.Void,
                                            [
                                              W.I32_const 1;
                                              W.Local_set 10;
                                              W.Local_get 0;
                                              W.Local_get 9;
                                              W.I32_add;
                                              W.Local_set 13;
                                              W.I32_const 0;
                                              W.Local_set 14;
                                            ],
                                            [] );
                                        W.Local_get 1;
                                        W.Local_get 9;
                                        W.I32_gt;
                                        W.If
                                          ( W.Void,
                                            [
                                              W.Local_get 0;
                                              W.Local_get 9;
                                              W.I32_add;
                                              W.I32_load8_u;
                                              W.I32_const 0x2f;
                                              W.I32_eq;
                                              W.If
                                                ( W.Void,
                                                  [
                                                    W.I32_const 1;
                                                    W.Local_set 10;
                                                    W.Local_get 0;
                                                    W.Local_get 9;
                                                    W.I32_const 1;
                                                    W.I32_add;
                                                    W.I32_add;
                                                    W.Local_set 13;
                                                    W.Local_get 1;
                                                    W.Local_get 9;
                                                    W.I32_const 1;
                                                    W.I32_sub;
                                                    W.I32_sub;
                                                    W.Local_set 14;
                                                  ],
                                                  [] );
                                            ],
                                            [] );
                                      ],
                                      [] );
                                ],
                                [] );
                            W.Local_get 10;
                            W.If
                              ( W.Void,
                                [
                                  W.Local_get 9;
                                  W.Local_get 12;
                                  W.I32_gt;
                                  W.If (W.Void, take_best, []);
                                ],
                                [] );
                            W.Local_get 7;
                            W.I32_const 12;
                            W.I32_add;
                            W.Local_set 7;
                            W.Local_get 8;
                            W.I32_const 1;
                            W.I32_add;
                            W.Local_set 8;
                            W.Br 0;
                          ] );
                    ] );
                W.Local_get 11;
                W.Local_set 2;
                W.Local_get 2;
                W.Local_get 3;
                W.Local_get 4;
                W.Return;
              ],
              [] );
        ]
      @ [
          (* relative: anchor on the cwd hint; without one, the root
             preopen plays cwd (the hint is the only cwd 0.3 names) *)
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.I32_eqz;
          W.If
            ( W.Void,
              [
                (* no hint: the root preopen plays cwd — build
                   "/"+path and answer (root, buf+1, len) directly *)
                W.Local_get 0;
                W.Local_get 1;
                W.I32_const 1;
                W.I32_add;
                W.Call (rt "alloc");
                W.Local_set 15;
                W.Local_get 15;
                W.I32_const 0x2f;
                W.I32_store8;
                W.Local_get 15;
                W.I32_const 1;
                W.I32_add;
                W.Local_get 0;
                W.Local_get 1;
                W.Memory_copy;
                W.I32_const wasi_pre_base;
                W.I32_load;
                W.Local_set 2;
                W.Local_get 15;
                W.I32_const 1;
                W.I32_add;
                W.Local_set 3;
                W.Local_get 1;
                W.Local_set 4;
                W.Local_get 2;
                W.Local_get 3;
                W.Local_get 4;
                W.Return;
              ],
              [] );
        ]
      @ [
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.Local_get 1;
          W.I32_add;
          W.I32_const 1;
          W.I32_add;
          W.Call (rt "alloc");
          W.Local_set 15;
          W.Local_get 15;
          W.I32_const wasi_cwd_cell;
          W.I32_load;
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.Memory_copy;
          W.Local_get 15;
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.I32_add;
          W.I32_const 0x2f;
          W.I32_store8;
          W.Local_get 15;
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.I32_const 1;
          W.I32_add;
          W.I32_add;
          W.Local_get 0;
          W.Local_get 1;
          W.Memory_copy;
        ]
      @ [
          W.Local_get 15;
          W.I32_const wasi_cwd_cell;
          W.I32_const 4;
          W.I32_add;
          W.I32_load;
          W.Local_get 1;
          W.I32_add;
          W.I32_const 1;
          W.I32_add;
          W.Call (rt "wasi_resolve");
        ];
  }

(* wasi_read_upto(s, max) -> (buf, len): the bounded stream read —
   4096-byte scratch chunks accumulated into a bump buffer that grows
   by exact need. DROPPED (the packed result's low nibble) is the end;
   a read with no progress ends too, the honest guard against a
   stalled stream. Locals: 2 buf, 3 cap, 4 total, 5 r, 6 c, 7 st,
   8 nb. *)
let rt_wasi_read_upto (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32; W.I32 ], [ W.I32; W.I32 ]));
    flocals = [ (7, W.I32) ];
    fbody =
      [
        W.I32_const 4096;
        W.Call (rt "alloc");
        W.Local_set 2;
        W.I32_const 4096;
        W.Local_set 3;
        W.I32_const 0;
        W.Local_set 4;
        W.Loop
          ( W.Void,
            [
              W.Local_get 4;
              W.Local_get 1;
              W.I32_ge;
              W.If (W.Void, [ W.Local_get 2; W.Local_get 4; W.Return ], []);
              W.Local_get 0;
              W.I32_const wasi_scratch;
              W.I32_const 4096;
              W.Call i_s_read;
              W.Local_set 5;
              W.Local_get 5;
              W.I32_const 4;
              W.I32_shr_u;
              W.Local_set 6;
              W.Local_get 5;
              W.I32_const 15;
              W.I32_and;
              W.Local_set 7;
              W.Local_get 6;
              W.If
                ( W.Void,
                  [
                    W.Local_get 4;
                    W.Local_get 6;
                    W.I32_add;
                    W.Local_get 3;
                    W.I32_gt;
                    W.If
                      ( W.Void,
                        [
                          W.Local_get 4;
                          W.Local_get 6;
                          W.I32_add;
                          W.Call (rt "alloc");
                          W.Local_set 8;
                          W.Local_get 8;
                          W.Local_get 2;
                          W.Local_get 4;
                          W.Memory_copy;
                          W.Local_get 8;
                          W.Local_set 2;
                          W.Local_get 4;
                          W.Local_get 6;
                          W.I32_add;
                          W.Local_set 3;
                        ],
                        [] );
                    W.Local_get 2;
                    W.Local_get 4;
                    W.I32_add;
                    W.I32_const wasi_scratch;
                    W.Local_get 6;
                    W.Memory_copy;
                    W.Local_get 4;
                    W.Local_get 6;
                    W.I32_add;
                    W.Local_set 4;
                  ],
                  [] );
              W.Local_get 7;
              W.I32_const 1;
              W.I32_eq;
              W.If (W.Void, [ W.Local_get 2; W.Local_get 4; W.Return ], []);
              W.Local_get 6;
              W.I32_eqz;
              W.If (W.Void, [ W.Local_get 2; W.Local_get 4; W.Return ], []);
              W.Br 0;
            ] );
        W.Local_get 2;
        W.Local_get 4;
      ];
  }

(* wasi_write_cycle(desc, ptr, len, offset, append) -> code: the fs
   write door's stream round trip — new, hand the readable end to
   write-via-stream (or append-via-stream), write through the writable
   end, drop it (the EOF), read the future's result<_,error-code> two
   bytes, drop the future. The code answers 0 on ok. Locals: 5 the
   packed handle, 6 r, 7 w, 8 fut. *)
let rt_wasi_write_cycle (env : env) : W.func_type =
  {
    W.ftype_idx =
      type_idx env (W.FuncT ([ W.I32; W.I32; W.I32; W.I64; W.I32 ], [ W.I32 ]));
    flocals = [ (1, W.I64); (3, W.I32) ];
    fbody =
      [
        W.Call i_s_new;
        W.Local_set 5;
        W.Local_get 5;
        W.I32_wrap_i64;
        W.Local_set 6;
        W.Local_get 5;
        W.I64_const 32L;
        W.I64_shr_u;
        W.I32_wrap_i64;
        W.Local_set 7;
        W.Local_get 4;
        W.If
          ( W.Result W.I32,
            [ W.Local_get 0; W.Local_get 6; W.Call i_avs ],
            [ W.Local_get 0; W.Local_get 6; W.Local_get 3; W.Call i_wvs_fs ] );
        W.Local_set 8;
        W.Local_get 7;
        W.Local_get 1;
        W.Local_get 2;
        W.Call i_s_write;
        W.Drop;
        W.Local_get 7;
        W.Call i_s_dw;
        W.Local_get 8;
        W.I32_const wasi_retp_c;
        W.Call i_f_read;
        W.Drop;
        W.Local_get 8;
        W.Call i_fdr_fs;
        (* the future's result<_,error-code>: the ok case carries no
           payload, so retp_c+4 only speaks on a non-zero tag — reading
           it unconditionally answers the cell's stale earlier content *)
        W.I32_const wasi_retp_c;
        W.I32_load8_u;
        W.If
          ( W.Void,
            [
              W.I32_const wasi_retp_c;
              W.I32_const 4;
              W.I32_add;
              W.I32_load8_u;
              W.Local_set 8;
            ],
            [ W.I32_const 0; W.Local_set 8 ] );
        W.Local_get 8;
      ];
  }

(* wasi_fd_alloc(desc) -> fd: the first free 8-byte slot at 0x1200 —
   the descriptor's word and the i32 cursor — fds counting from 3;
   0 answers full. Locals: 1 i, 2 slot. *)
let rt_wasi_fd_alloc (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32 ], [ W.I32 ]));
    flocals = [ (2, W.I32) ];
    fbody =
      [
        W.I32_const 0;
        W.Local_set 1;
        W.Loop
          ( W.Void,
            [
              W.Local_get 1;
              W.I32_const 64;
              W.I32_ge;
              W.If (W.Void, [ W.I32_const 0; W.Return ], []);
              W.Local_get 1;
              W.I32_const 8;
              W.I32_mul;
              W.I32_const wasi_fd_base;
              W.I32_add;
              W.Local_set 2;
              W.Local_get 2;
              W.I32_load;
              W.I32_eqz;
              W.If
                ( W.Void,
                  [
                    W.Local_get 2;
                    W.Local_get 0;
                    W.I32_store;
                    W.Local_get 2;
                    W.I32_const 4;
                    W.I32_add;
                    W.I32_const 0;
                    W.I32_store;
                    W.Local_get 1;
                    W.I32_const 3;
                    W.I32_add;
                    W.Return;
                  ],
                  [] );
              W.Local_get 1;
              W.I32_const 1;
              W.I32_add;
              W.Local_set 1;
              W.Br 0;
            ] );
        W.Unreachable;
      ];
  }

(* wasi_fd_lookup(fd) -> desc, 0 when bad. *)
let rt_wasi_fd_lookup (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I64 ], [ W.I32 ]));
    flocals = [ (1, W.I32) ];
    (* 1 = f *)
    fbody =
      [
        W.Local_get 0;
        W.I32_wrap_i64;
        W.Local_set 1;
        W.Local_get 1;
        W.I32_const 3;
        W.I32_lt_s;
        W.If (W.Void, [ W.I32_const 0; W.Return ], []);
        W.Local_get 1;
        W.I32_const 3;
        W.I32_sub;
        W.I32_const 64;
        W.I32_ge;
        W.If (W.Void, [ W.I32_const 0; W.Return ], []);
        W.Local_get 1;
        W.I32_const 3;
        W.I32_sub;
        W.I32_const 8;
        W.I32_mul;
        W.I32_const wasi_fd_base;
        W.I32_add;
        W.I32_load;
      ];
  }

(* wasi_fd_close(fd i32) -> desc, 0 when bad; the slot clears and the
   descriptor rides back for the resource.drop. *)
let rt_wasi_fd_close (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32 ], [ W.I32 ]));
    flocals = [ (2, W.I32) ];
    (* 1 = slot, 2 = f *)
    fbody =
      [
        W.Local_get 0;
        W.Local_set 2;
        W.Local_get 2;
        W.I32_const 3;
        W.I32_lt_s;
        W.If (W.Void, [ W.I32_const 0; W.Return ], []);
        W.Local_get 2;
        W.I32_const 3;
        W.I32_sub;
        W.I32_const 64;
        W.I32_ge;
        W.If (W.Void, [ W.I32_const 0; W.Return ], []);
        W.Local_get 2;
        W.I32_const 3;
        W.I32_sub;
        W.I32_const 8;
        W.I32_mul;
        W.I32_const wasi_fd_base;
        W.I32_add;
        W.Local_set 1;
        W.Local_get 1;
        W.I32_load;
        W.Local_set 2;
        W.Local_get 2;
        W.I32_eqz;
        W.If (W.Void, [ W.I32_const 0; W.Return ], []);
        W.Local_get 1;
        W.I32_const 0;
        W.I32_store;
        W.Local_get 2;
      ];
  }

(* wasi_sort_builder(b): the bubble sort the interpreter and the Node
   host both answer — the readdir order is not the sorted answer the
   Array[String] surface promises. Byte-wise unsigned compare, the
   OCaml String.compare order. Locals: 1 items, 2 len, 3 i, 4 j,
   5 a bytes, 6 b bytes, 7 cmp, 8 k, 9 la, 10 lb, 11 n. *)
let rt_wasi_sort_builder (env : env) : W.func_type =
  let strcmp =
    [
      W.I32_const 0;
      W.Local_set 7;
      W.Local_get 5;
      W.Array_len t_bytes;
      W.Local_set 9;
      W.Local_get 6;
      W.Array_len t_bytes;
      W.Local_set 10;
      W.Local_get 9;
      W.Local_get 10;
      W.I32_lt_s;
      W.If (W.Result W.I32, [ W.Local_get 9 ], [ W.Local_get 10 ]);
      W.Local_set 11;
      W.I32_const 0;
      W.Local_set 8;
      W.Block
        ( W.Void,
          [
            W.Loop
              ( W.Void,
                [
                  W.Local_get 8;
                  W.Local_get 11;
                  W.I32_ge;
                  W.Br_if 1;
                  W.Local_get 5;
                  W.Local_get 8;
                  W.Array_get_u t_bytes;
                  W.Local_get 6;
                  W.Local_get 8;
                  W.Array_get_u t_bytes;
                  W.I32_lt_s;
                  W.If (W.Void, [ W.I32_const (-1); W.Local_set 7; W.Br 2 ], []);
                  W.Local_get 5;
                  W.Local_get 8;
                  W.Array_get_u t_bytes;
                  W.Local_get 6;
                  W.Local_get 8;
                  W.Array_get_u t_bytes;
                  W.I32_gt;
                  W.If (W.Void, [ W.I32_const 1; W.Local_set 7; W.Br 2 ], []);
                  W.Local_get 8;
                  W.I32_const 1;
                  W.I32_add;
                  W.Local_set 8;
                  W.Br 0;
                ] );
          ] );
      W.Local_get 7;
      W.I32_eqz;
      W.If
        (W.Void, [ W.Local_get 9; W.Local_get 10; W.I32_sub; W.Local_set 7 ], []);
    ]
  in
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.Anyref ], []));
    flocals =
      [
        (1, W.RefNull t_anyarray);
        (* 1 = items *)
        (3, W.I32);
        (* 2 len, 3 i, 4 j *)
        (2, W.RefNull t_bytes);
        (* 5 a bytes, 6 b bytes *)
        (5, W.I32);
        (* 7 cmp, 8 k, 9 la, 10 lb, 11 n *)
      ];
    fbody =
      [
        W.Local_get 0;
        W.Ref_cast t_vbuilder;
        W.Struct_get (t_vbuilder, 1);
        W.I32_const 2;
        W.I32_lt_s;
        W.If (W.Void, [ W.Return ], []);
        W.Local_get 0;
        W.Ref_cast t_vbuilder;
        W.Struct_get (t_vbuilder, 0);
        W.Local_set 1;
        W.Local_get 0;
        W.Ref_cast t_vbuilder;
        W.Struct_get (t_vbuilder, 1);
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 2;
                    W.I32_const 1;
                    W.I32_sub;
                    W.I32_ge;
                    W.Br_if 1;
                    W.I32_const 0;
                    W.Local_set 4;
                    W.Loop
                      ( W.Void,
                        [
                          W.Local_get 4;
                          W.Local_get 2;
                          W.Local_get 3;
                          W.I32_sub;
                          W.I32_const 1;
                          W.I32_sub;
                          W.I32_ge;
                          W.Br_if 2;
                          W.Local_get 1;
                          W.Local_get 4;
                          W.Array_get t_anyarray;
                          W.Ref_cast t_vstring;
                          W.Struct_get (t_vstring, 0);
                          W.Local_set 5;
                          W.Local_get 1;
                          W.Local_get 4;
                          W.I32_const 1;
                          W.I32_add;
                          W.Array_get t_anyarray;
                          W.Ref_cast t_vstring;
                          W.Struct_get (t_vstring, 0);
                          W.Local_set 6;
                          W.Block
                            ( W.Void,
                              strcmp
                              @ [
                                  W.Local_get 7;
                                  W.I32_const 0;
                                  W.I32_gt;
                                  W.If
                                    ( W.Void,
                                      [
                                        W.Local_get 1;
                                        W.Local_get 4;
                                        W.Local_get 6;
                                        W.Array_set t_anyarray;
                                        W.Local_get 1;
                                        W.Local_get 4;
                                        W.I32_const 1;
                                        W.I32_add;
                                        W.Local_get 5;
                                        W.Array_set t_anyarray;
                                      ],
                                      [] );
                                ] );
                          W.Local_get 4;
                          W.I32_const 1;
                          W.I32_add;
                          W.Local_set 4;
                          W.Br 0;
                        ] );
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
      ];
  }

(* wasi_open_at(desc, ptr, len, open-flags, flags) -> (tag, val): the
   open-at wrapper — path-flags pinned to symlink-follow, the answer
   read off the retptr (the own handle rides offset 4 for tag 0, the
   error code with it for tag 1). *)
let rt_wasi_open_at (env : env) : W.func_type =
  {
    W.ftype_idx =
      type_idx env
        (W.FuncT ([ W.I32; W.I32; W.I32; W.I32; W.I32 ], [ W.I32; W.I32 ]));
    flocals = [];
    fbody =
      [
        W.Local_get 0;
        W.I32_const 1;
        W.Local_get 1;
        W.Local_get 2;
        W.Local_get 3;
        W.Local_get 4;
        W.I32_const wasi_retp_c;
        W.Call i_open;
        W.I32_const wasi_retp_c;
        W.I32_load8_u;
        W.I32_const wasi_retp_c;
        W.I32_const 4;
        W.I32_add;
        W.I32_load;
      ];
  }

(* wasi_env_scan(name bytes) -> (found, ptr, len): the
   get-environment list scanned for the name; a miss answers 0. The
   element is (kptr, klen, vptr, vlen). Locals: 1 p, 2 n, 3 i, 4 kb. *)
let rt_wasi_env_scan (env : env) : W.func_type =
  {
    W.ftype_idx =
      type_idx env (W.FuncT ([ W.RefNull t_bytes ], [ W.I32; W.I32; W.I32 ]));
    flocals = [ (3, W.I32); (1, W.RefNull t_bytes) ];
    fbody =
      [
        W.I32_const wasi_retp_a;
        W.Call i_env;
        W.I32_const wasi_retp_a;
        W.I32_load;
        W.Local_set 1;
        W.I32_const wasi_retp_a;
        W.I32_const 4;
        W.I32_add;
        W.I32_load;
        W.Local_set 2;
        W.I32_const 0;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Local_get 2;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 3;
                    W.I32_const 16;
                    W.I32_mul;
                    W.I32_add;
                    W.I32_load;
                    W.Local_get 1;
                    W.Local_get 3;
                    W.I32_const 16;
                    W.I32_mul;
                    W.I32_add;
                    W.I32_const 4;
                    W.I32_add;
                    W.I32_load;
                    W.Call (rt "bytes_from_mem");
                    W.Local_set 4;
                    W.Local_get 4;
                    W.Local_get 0;
                    W.Call (rt "str_eq");
                    W.If
                      ( W.Void,
                        [
                          W.I32_const 1;
                          W.Local_get 1;
                          W.Local_get 3;
                          W.I32_const 16;
                          W.I32_mul;
                          W.I32_add;
                          W.I32_const 8;
                          W.I32_add;
                          W.I32_load;
                          W.Local_get 1;
                          W.Local_get 3;
                          W.I32_const 16;
                          W.I32_mul;
                          W.I32_add;
                          W.I32_const 12;
                          W.I32_add;
                          W.I32_load;
                          W.Return;
                        ],
                        [] );
                    W.Local_get 3;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.I32_const 0;
        W.I32_const 0;
        W.I32_const 0;
      ];
  }

(* wasi_argv_array() -> Array[String]: get-arguments through the
   builder. Locals: 0 p, 1 n, 2 i, 3 b, 4 s. *)
let rt_wasi_argv_array (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([], [ W.Anyref ]));
    flocals = [ (3, W.I32); (2, W.Anyref) ];
    (* 0 p, 1 n, 2 i, 3 b, 4 s *)
    fbody =
      [
        W.I32_const wasi_retp_a;
        W.Call i_argv;
        W.I32_const wasi_retp_a;
        W.I32_load;
        W.Local_set 0;
        W.I32_const wasi_retp_a;
        W.I32_const 4;
        W.I32_add;
        W.I32_load;
        W.Local_set 1;
        W.Call (rt "builder_new");
        W.Local_set 3;
        W.I32_const 0;
        W.Local_set 2;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 2;
                    W.Local_get 1;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 0;
                    W.Local_get 2;
                    W.I32_const 8;
                    W.I32_mul;
                    W.I32_add;
                    W.I32_load;
                    W.Local_get 0;
                    W.Local_get 2;
                    W.I32_const 8;
                    W.I32_mul;
                    W.I32_add;
                    W.I32_const 4;
                    W.I32_add;
                    W.I32_load;
                    W.Call (rt "bytes_from_mem");
                    W.Struct_new t_vbytes;
                    W.Call (rt "bytes_to_str");
                    W.Local_set 4;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.Call (rt "builder_push");
                    W.Local_set 3;
                    W.Local_get 2;
                    W.I32_const 1;
                    W.I32_add;
                    W.Local_set 2;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 3;
        W.Call (rt "builder_to_array");
      ];
  }

(* wasi_rand_fill(buf, n): the entropy fill — get-random-bytes answers
   short returns, so the loop accumulates until n or a zero-length
   answer. Locals: 2 got, 3 p, 4 l. *)
let rt_wasi_rand_fill (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32; W.I32 ], []));
    flocals = [ (3, W.I32) ];
    fbody =
      [
        W.I32_const 0;
        W.Local_set 2;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 2;
                    W.Local_get 1;
                    W.I32_ge;
                    W.Br_if 1;
                    W.Local_get 1;
                    W.Local_get 2;
                    W.I32_sub;
                    W.I64_extend_i32_u;
                    W.I32_const wasi_retp_a;
                    W.Call i_rand;
                    W.I32_const wasi_retp_a;
                    W.I32_load;
                    W.Local_set 3;
                    W.I32_const wasi_retp_a;
                    W.I32_const 4;
                    W.I32_add;
                    W.I32_load;
                    W.Local_set 4;
                    W.Local_get 4;
                    W.I32_eqz;
                    W.Br_if 1;
                    W.Local_get 0;
                    W.Local_get 2;
                    W.I32_add;
                    W.Local_get 3;
                    W.Local_get 4;
                    W.Memory_copy;
                    W.Local_get 2;
                    W.Local_get 4;
                    W.I32_add;
                    W.Local_set 2;
                    W.Br 0;
                  ] );
            ] );
      ];
  }

(* wasi_listdir_scan(s) -> Array[String]: the directory-entry stream
   scanned into the builder, then the sort. Each element is 24 bytes —
   the name's (ptr, len) at 16 and 20. Eight entries per read ride the
   4096-byte scratch. Locals: 1 b, 2 r, 3 c, 4 st, 5 j, 6 np, 7 nl,
   8 s. *)
let rt_wasi_listdir_scan (env : env) : W.func_type =
  {
    W.ftype_idx = type_idx env (W.FuncT ([ W.I32 ], [ W.Anyref ]));
    flocals =
      [
        (1, W.Anyref);
        (* 1 b *)
        (6, W.I32);
        (* 2 r, 3 c, 4 st, 5 j, 6 np, 7 nl *)
        (1, W.Anyref);
        (* 8 s *)
      ];
    fbody =
      [
        W.Call (rt "builder_new");
        W.Local_set 1;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    (* the batch read: (stream, buf, cap-bytes) -> the
                       packed word. The host fills slots as the
                       enumeration progresses — a zero count with the
                       stream still open is "not yet", a retry, not
                       the end; only the closed status ends the loop.
                       The record rides 24 bytes (the tag word, then
                       the name's (ptr, len) at +16 and +20) and slots
                       the host skipped answer a zero length. *)
                    W.Local_get 0;
                    W.I32_const wasi_scratch;
                    W.I32_const 160;
                    W.Call i_s_read_dir;
                    W.Local_set 2;
                    W.Local_get 2;
                    W.I32_const 4;
                    W.I32_shr_u;
                    W.Local_set 3;
                    W.Local_get 2;
                    W.I32_const 15;
                    W.I32_and;
                    W.Local_set 4;
                    W.I32_const 0;
                    W.Local_set 5;
                    W.Block
                      ( W.Void,
                        [
                          W.Loop
                            ( W.Void,
                              [
                                W.Local_get 5;
                                W.Local_get 3;
                                W.I32_ge;
                                W.Br_if 1;
                                W.I32_const wasi_scratch;
                                W.Local_get 5;
                                W.I32_const 24;
                                W.I32_mul;
                                W.I32_add;
                                W.I32_const 16;
                                W.I32_add;
                                W.I32_load;
                                W.Local_set 6;
                                W.I32_const wasi_scratch;
                                W.Local_get 5;
                                W.I32_const 24;
                                W.I32_mul;
                                W.I32_add;
                                W.I32_const 20;
                                W.I32_add;
                                W.I32_load;
                                W.Local_set 7;
                                W.Block
                                  ( W.Void,
                                    [
                                      W.Local_get 7;
                                      W.I32_eqz;
                                      W.Br_if 0;
                                      W.Local_get 6;
                                      W.Local_get 7;
                                      W.Call (rt "bytes_from_mem");
                                      W.Struct_new t_vbytes;
                                      W.Call (rt "bytes_to_str");
                                      W.Local_set 8;
                                      W.Local_get 1;
                                      W.Local_get 8;
                                      W.Call (rt "builder_push");
                                      W.Local_set 1;
                                    ] );
                                W.Local_get 5;
                                W.I32_const 1;
                                W.I32_add;
                                W.Local_set 5;
                                W.Br 0;
                              ] );
                        ] );
                    W.Local_get 4;
                    W.I32_const 1;
                    W.I32_eq;
                    W.Br_if 1;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 1;
        W.Call (rt "wasi_sort_builder");
        W.Local_get 1;
        W.Call (rt "builder_to_array");
      ];
  }

(* throw(msg): render the message into memory and abort through the
   host, which throws — or, in the wasi mode, write the Node host's
   "ABORT: msg" line through the stderr stream and exit-with-code(1).
   Locals (wasi): 1 the message's bytes, 2 the prefix, 3 the newline,
   4-5 the joins, 6 the pointer, 7 the length, 8 the packed handle,
   9-11 readable/writable/future. *)
(* throw(msg): render the message into memory and abort through the
   host, which throws — or, in the wasi mode, write the Node host's
   "ABORT: msg" line through the stderr stream and exit-with-code(1).
   Locals (wasi): 1 the message's bytes, 2 the prefix, 3 the newline,
   4-5 the joins, 6 the pointer, 7 the length, 8 the packed handle,
   9-11 readable/writable/future. *)
let rt_throw () : W.func_type =
  if !wasi_mode then
    {
      W.ftype_idx = t_sig1;
      flocals = [ (5, W.RefNull t_bytes); (2, W.I32); (1, W.I64); (3, W.I32) ];
      fbody =
        [
          W.Local_get 0;
          W.Ref_cast t_vstring;
          W.Struct_get (t_vstring, 0);
          W.Local_set 1;
          W.I32_const 65;
          W.I32_const 66;
          W.I32_const 79;
          W.I32_const 82;
          W.I32_const 84;
          W.I32_const 58;
          W.I32_const 32;
          W.Array_new_fixed (t_bytes, 7);
          W.Local_set 2;
          W.I32_const 10;
          W.Array_new_fixed (t_bytes, 1);
          W.Local_set 3;
          W.Local_get 2;
          W.Local_get 1;
          W.Call (rt "strcat");
          W.Local_set 4;
          W.Local_get 4;
          W.Local_get 3;
          W.Call (rt "strcat");
          W.Local_set 5;
          W.Local_get 5;
          W.Call (rt "write_bytes");
          W.Local_set 6;
          W.Local_get 5;
          W.Array_len t_bytes;
          W.Local_set 7;
          W.Call i_s_new;
          W.Local_set 8;
        ]
        @ wasi_cycle_instrs ~base:8 ~wvs:i_wvs_err ~ptr:[ W.Local_get 6 ]
            ~len:[ W.Local_get 7 ] ~exit_after:true;
    }
  else
    {
      W.ftype_idx = t_sig1;
      flocals = [ (1, W.RefNull t_bytes) ];
      fbody =
        [
          W.Local_get 0;
          W.Ref_cast t_vstring;
          W.Struct_get (t_vstring, 0);
          W.Local_set 1;
          W.Local_get 1;
          W.Call (rt "write_bytes");
          W.Local_get 1;
          W.Array_len t_bytes;
          W.Call i_abort;
          W.Unreachable;
        ];
    }

(* ---- The concurrency driver ----

   Processes are $proc structs on a creation-ordered $cons list;
   mailboxes are $cons chains (head + tail for FIFO append). A spawn
   runs the child's first turn inline — it either ends or parks at a
   receive; parking records the receive's handler and the enclosing
   bindings, and the driver resumes by popping the mailbox and calling
   the handler.

   The entry process is the program: once it has ended the driver
   stops and everything still parked is dropped. While it lives, a
   wake happens only in a send — so nobody runnable means every live
   process is a parked receiver with an empty mailbox and nothing left
   to move, and the driver refuses with the scheduler's own E3012
   sentence, the interpreter's and the c runtime's. *)

let rt_spawn_fresh (g : driver_globals) ~(ftype : int) : W.func_type =
  (* Enqueue a fresh process without running it: the spawner continues
     its own turn and the driver starts the child once the spawner
     parks or ends. The entry wrapper rides field 5 in a $vfun2 so the
     receive-handler slot carries it unchanged. *)
  {
    W.ftype_idx = ftype;
    flocals = [ (1, W.I32); (1, W.RefNull t_proc); (1, W.RefNull t_cons) ];
    fbody =
      [
        W.Global_get g.g_next;
        W.Local_set 2;
        W.Local_get 2;
        W.I32_const 1;
        W.I32_const 3;
        W.Ref_null_any;
        W.Ref_null_any;
        W.Local_get 0;
        W.Ref_null t_numop;
        W.Struct_new t_vfun2;
        W.Local_get 1;
        W.Ref_null_any;
        W.Struct_new t_proc;
        W.Local_set 3;
        W.Local_get 3;
        W.Ref_null_any;
        W.Struct_new t_cons;
        W.Local_set 4;
        W.Global_get g.g_head;
        W.Ref_is_null;
        W.If
          ( W.Void,
            [
              W.Local_get 4;
              W.Global_set g.g_head;
              W.Local_get 4;
              W.Global_set g.g_tail;
            ],
            [
              W.Global_get g.g_tail;
              W.Local_get 4;
              W.Struct_set (t_cons, 1);
              W.Local_get 4;
              W.Global_set g.g_tail;
            ] );
        W.Global_get g.g_next;
        W.I32_const 1;
        W.I32_add;
        W.Global_set g.g_next;
        W.Local_get 2;
        W.Local_get 2;
        W.Struct_new t_vpid;
      ];
  }

let rt_spawn_end (g : driver_globals) : W.func_type =
  {
    W.ftype_idx = t_main;
    flocals = [ (1, W.RefNull t_cons) ];
    fbody =
      [
        W.Global_get g.g_saved;
        W.Ref_is_null;
        W.If
          ( W.Void,
            [],
            [
              W.Global_get g.g_saved;
              W.Ref_cast t_cons;
              W.Local_tee 0;
              W.Struct_get (t_cons, 1);
              W.Global_set g.g_saved;
              W.Local_get 0;
              W.Struct_get (t_cons, 0);
              W.Ref_cast t_proc;
              W.Global_set g.g_curp;
              W.Global_get g.g_curp;
              W.Struct_get (t_proc, 0);
              W.Global_set g.g_cur;
            ] );
      ];
  }

let rt_send (g : driver_globals) : W.func_type =
  (* send(to, msg): the message deep-copies on entry — the mailbox
     receives the snapshot, not the sender's cells — then walks the
     process list and joins the target's FIFO. *)
  {
    W.ftype_idx = t_numop;
    flocals =
      [
        (1, W.I32); (1, W.Anyref); (1, W.RefNull t_proc); (1, W.RefNull t_cons);
      ];
    fbody =
      [
        W.Local_get 1;
        W.Call (rt "deep_copy");
        W.Local_set 1;
        W.Local_get 0;
        W.Ref_cast t_vpid;
        W.Struct_get (t_vpid, 0);
        W.Local_set 2;
        W.Global_get g.g_head;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Ref_is_null;
                    W.Br_if 1;
                    W.Local_get 3;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 0);
                    W.Ref_cast t_proc;
                    W.Local_set 4;
                    W.Local_get 4;
                    W.Struct_get (t_proc, 0);
                    W.Local_get 2;
                    W.I32_eq;
                    W.If
                      ( W.Void,
                        [
                          W.Local_get 1;
                          W.Ref_null_any;
                          W.Struct_new t_cons;
                          W.Local_set 5;
                          W.Local_get 4;
                          W.Struct_get (t_proc, 4);
                          W.Ref_is_null;
                          W.If
                            ( W.Void,
                              [
                                W.Local_get 4;
                                W.Local_get 5;
                                W.Struct_set (t_proc, 3);
                                W.Local_get 4;
                                W.Local_get 5;
                                W.Struct_set (t_proc, 4);
                              ],
                              [
                                W.Local_get 4;
                                W.Struct_get (t_proc, 4);
                                W.Ref_cast t_cons;
                                W.Local_get 5;
                                W.Struct_set (t_cons, 1);
                                W.Local_get 4;
                                W.Local_get 5;
                                W.Struct_set (t_proc, 4);
                              ] );
                          (* a parked receiver wakes to scan: state 1 ->
                             2, the driver picks only state 2 *)
                          W.Local_get 4;
                          W.Struct_get (t_proc, 2);
                          W.I32_const 1;
                          W.I32_eq;
                          W.If
                            ( W.Void,
                              [
                                W.Local_get 4;
                                W.I32_const 2;
                                W.Struct_set (t_proc, 2);
                              ],
                              [] );
                          W.Br 2;
                        ],
                        [] );
                    W.Local_get 3;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 1);
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Local_get 1;
      ];
  }

let rt_recv_find (g : driver_globals) ~(t_sig : int) : W.func_type =
  (* recv_find(matcher, args): scan the current process's mailbox for the
     first message the matcher accepts; unlink that node and return its
     message (null when none matches), leaving every queued message in
     place; the matcher's branch index rides the process's match slot. *)
  {
    W.ftype_idx = t_sig;
    flocals = [ (1, W.RefNull t_cons); (1, W.RefNull t_cons); (1, W.Anyref) ];
    fbody =
      [
        W.Global_get g.g_curp;
        W.Struct_get (t_proc, 3);
        W.Ref_is_null;
        W.If (W.Void, [ W.Ref_null_any; W.Return ], []);
        W.Ref_null t_cons;
        W.Local_set 2;
        W.Global_get g.g_curp;
        W.Struct_get (t_proc, 3);
        W.Ref_cast t_cons;
        W.Local_set 3;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 3;
                    W.Struct_get (t_cons, 0);
                    W.Local_get 1;
                    W.Local_get 0;
                    W.Call_ref t_numop;
                    W.Local_tee 4;
                    W.Ref_is_null;
                    W.I32_eqz;
                    W.If
                      ( W.Void,
                        [
                          W.Global_get g.g_curp;
                          W.Local_get 4;
                          W.Struct_set (t_proc, 7);
                          W.Local_get 2;
                          W.Ref_is_null;
                          W.If
                            ( W.Void,
                              [
                                W.Global_get g.g_curp;
                                W.Local_get 3;
                                W.Struct_get (t_cons, 1);
                                W.Struct_set (t_proc, 3);
                              ],
                              [
                                W.Local_get 2;
                                W.Local_get 3;
                                W.Struct_get (t_cons, 1);
                                W.Struct_set (t_cons, 1);
                              ] );
                          W.Local_get 3;
                          W.Struct_get (t_cons, 1);
                          W.Ref_is_null;
                          W.If
                            ( W.Void,
                              [
                                W.Global_get g.g_curp;
                                W.Local_get 2;
                                W.Struct_set (t_proc, 4);
                              ],
                              [] );
                          W.Local_get 3;
                          W.Struct_get (t_cons, 0);
                          W.Return;
                        ],
                        [] );
                    W.Local_get 3;
                    W.Local_set 2;
                    W.Local_get 3;
                    W.Struct_get (t_cons, 1);
                    W.Local_set 4;
                    W.Local_get 4;
                    W.Ref_is_null;
                    W.If (W.Void, [ W.Ref_null_any; W.Return ], []);
                    W.Local_get 4;
                    W.Ref_cast t_cons;
                    W.Local_set 3;
                    W.Br 0;
                  ] );
            ] );
        W.Ref_null_any;
      ];
  }

let rt_recv_idx (g : driver_globals) ~(t_sig : int) : W.func_type =
  {
    W.ftype_idx = t_sig;
    flocals = [];
    fbody =
      [
        W.Global_get g.g_curp;
        W.Struct_get (t_proc, 7);
        W.Ref_cast t_vint;
        W.Struct_get (t_vint, 0);
        W.I32_wrap_i64;
      ];
  }

let rt_park (g : driver_globals) : W.func_type =
  {
    W.ftype_idx = t_numop;
    flocals = [];
    fbody =
      [
        W.Global_get g.g_curp;
        W.Local_get 0;
        W.Struct_set (t_proc, 5);
        W.Global_get g.g_curp;
        W.Local_get 1;
        W.Struct_set (t_proc, 6);
        W.Global_get g.g_curp;
        W.I32_const 1;
        W.Struct_set (t_proc, 2);
        W.Ref_null_any;
      ];
  }

let rt_self_pid (g : driver_globals) ~(t_void_anyref : int) : W.func_type =
  {
    W.ftype_idx = t_void_anyref;
    flocals = [ (1, W.I32) ];
    fbody =
      [
        W.Global_get g.g_curp;
        W.Struct_get (t_proc, 0);
        W.Local_tee 0;
        (* the discriminator word: never read, the shape's the point *)
        W.Local_get 0;
        W.Struct_new t_vpid;
      ];
  }

let rt_halt (g : driver_globals) ~(t_void_anyref : int) : W.func_type =
  {
    W.ftype_idx = t_void_anyref;
    flocals = [];
    fbody =
      [
        W.Global_get g.g_curp;
        W.I32_const 0;
        W.Struct_set (t_proc, 1);
        W.Ref_null_any;
      ];
  }

let rt_proc_end (g : driver_globals) : W.func_type =
  {
    W.ftype_idx = t_main;
    flocals = [];
    fbody =
      [
        W.Global_get g.g_curp;
        W.Struct_get (t_proc, 2);
        W.I32_eqz;
        W.If
          ( W.Void,
            [ W.Global_get g.g_curp; W.I32_const 0; W.Struct_set (t_proc, 1) ],
            [] );
      ];
  }

let rt_driver_next (g : driver_globals) ~(t_void_i32 : int) : W.func_type =
  {
    W.ftype_idx = t_void_i32;
    flocals = [ (1, W.Anyref); (1, W.RefNull t_proc) ];
    fbody =
      [
        W.Global_get g.g_head;
        W.Local_set 0;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 0;
                    W.Ref_is_null;
                    W.If (W.Void, [ W.I32_const (-1); W.Return ], []);
                    W.Local_get 0;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 0);
                    W.Ref_cast t_proc;
                    W.Local_set 1;
                    W.Local_get 1;
                    W.Struct_get (t_proc, 1);
                    W.Local_get 1;
                    W.Struct_get (t_proc, 2);
                    W.I32_const 3;
                    W.I32_eq;
                    W.Local_get 1;
                    W.Struct_get (t_proc, 2);
                    W.I32_const 2;
                    W.I32_eq;
                    W.Local_get 1;
                    W.Struct_get (t_proc, 3);
                    W.Ref_is_null;
                    W.I32_eqz;
                    W.I32_and;
                    W.I32_or;
                    W.I32_and;
                    W.If
                      ( W.Void,
                        [ W.Local_get 1; W.Struct_get (t_proc, 0); W.Return ],
                        [] );
                    W.Local_get 0;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 1);
                    W.Local_set 0;
                    W.Br 0;
                  ] );
            ] );
        (* the loop only exits by returning; validation still wants a
           value on the fall-through path *)
        W.I32_const (-1);
      ];
  }

let rt_driver_resume (g : driver_globals) ~(t_i32_void : int) : W.func_type =
  {
    W.ftype_idx = t_i32_void;
    flocals =
      [
        (1, W.RefNull t_proc);
        (1, W.Anyref);
        (1, W.RefNull t_vfun2);
        (1, W.Anyref);
        (1, W.Anyref);
        (1, W.RefNull t_numop);
      ];
    fbody =
      [
        W.Global_get g.g_head;
        W.Local_set 2;
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    W.Local_get 2;
                    W.Ref_is_null;
                    W.Br_if 1;
                    W.Local_get 2;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 0);
                    W.Ref_cast t_proc;
                    W.Local_set 1;
                    W.Local_get 1;
                    W.Struct_get (t_proc, 0);
                    W.Local_get 0;
                    W.I32_eq;
                    W.If
                      ( W.Void,
                        [
                          (* A fresh process runs its entry wrapper once;
                             if it ends here, mark it dead, and if it
                             parks its receive slot carries the next
                             turn. *)
                          W.Local_get 1;
                          W.Struct_get (t_proc, 2);
                          W.I32_const 3;
                          W.I32_eq;
                          W.If
                            ( W.Void,
                              [
                                W.Local_get 1;
                                W.I32_const 0;
                                W.Struct_set (t_proc, 2);
                                W.Local_get 1;
                                W.Struct_get (t_proc, 0);
                                W.Global_set g.g_cur;
                                W.Local_get 1;
                                W.Global_set g.g_curp;
                                W.Local_get 1;
                                W.Struct_get (t_proc, 5);
                                W.Ref_cast t_vfun2;
                                W.Struct_get (t_vfun2, 0);
                                W.Local_set 6;
                                W.Local_get 1;
                                W.Struct_get (t_proc, 6);
                                W.Local_set 4;
                                W.Local_get 4;
                                W.Local_get 4;
                                W.Local_get 6;
                                W.Call_ref t_numop;
                                W.Drop;
                                W.Local_get 1;
                                W.Struct_get (t_proc, 2);
                                W.I32_eqz;
                                W.If
                                  ( W.Void,
                                    [
                                      W.Local_get 1;
                                      W.I32_const 0;
                                      W.Struct_set (t_proc, 1);
                                    ],
                                    [] );
                                W.Return;
                              ],
                              [] );
                          W.Local_get 1;
                          W.Struct_get (t_proc, 5);
                          W.Ref_cast t_vfun2;
                          W.Local_set 3;
                          W.Local_get 1;
                          W.Struct_get (t_proc, 6);
                          W.Local_set 4;
                          W.Local_get 1;
                          W.Struct_get (t_proc, 0);
                          W.Global_set g.g_cur;
                          W.Local_get 1;
                          W.Global_set g.g_curp;
                          W.Local_get 3;
                          W.Struct_get (t_vfun2, 1);
                          W.Local_get 4;
                          W.Call (rt "recv_find");
                          W.Local_tee 5;
                          W.Ref_is_null;
                          W.If
                            ( W.Void,
                              [
                                (* nothing matched: stay parked and move
                                   on; a later send wakes the scan again *)
                                W.Local_get 1;
                                W.I32_const 1;
                                W.Struct_set (t_proc, 2);
                                W.Return;
                              ],
                              [] );
                          W.Local_get 1;
                          W.I32_const 0;
                          W.Struct_set (t_proc, 2);
                          W.Local_get 3;
                          W.Struct_get (t_vfun2, 0);
                          W.Local_set 6;
                          W.Local_get 5;
                          W.Local_get 4;
                          W.Local_get 6;
                          W.Call_ref t_numop;
                          W.Drop;
                          W.Local_get 1;
                          W.Struct_get (t_proc, 2);
                          W.I32_eqz;
                          W.If
                            ( W.Void,
                              [
                                W.Local_get 1;
                                W.I32_const 0;
                                W.Struct_set (t_proc, 1);
                                (* the entry process ending ends the
                                   program: the driver stops before it
                                   picks another process. Its pid is 1,
                                   the one rt_init gives it — the test
                                   read 0 from before the pid family
                                   round moved it, and a root that ended
                                   after a resume never stopped the
                                   driver. *)
                                W.Local_get 0;
                                W.I32_const 1;
                                W.I32_eq;
                                W.If
                                  ( W.Void,
                                    [
                                      W.I32_const 1; W.Global_set g.g_root_done;
                                    ],
                                    [] );
                              ],
                              [] );
                          W.Br 2;
                        ],
                        [] );
                    W.Local_get 2;
                    W.Ref_cast t_cons;
                    W.Struct_get (t_cons, 1);
                    W.Local_set 2;
                    W.Br 0;
                  ] );
            ] );
      ];
  }

let rt_driver_run (g : driver_globals) ~(t_i32_void : int) : W.func_type =
  (* Locals: 0 the pid driver_next answered, 1 the count of live
     processes, 2 the walk's cursor over the process list. *)
  {
    W.ftype_idx = t_main;
    flocals = [ (2, W.I32); (1, W.Anyref) ];
    fbody =
      [
        W.Block
          ( W.Void,
            [
              W.Loop
                ( W.Void,
                  [
                    (* the entry process is the program: once it has
                       ended, everything still parked is dropped *)
                    W.Global_get g.g_root_done;
                    W.Br_if 1;
                    W.Call (rt "driver_next");
                    W.Local_set 0;
                    W.I32_const 0;
                    W.Local_get 0;
                    W.I32_gt;
                    W.If
                      ( W.Void,
                        [
                          (* nobody runnable while the root still lives:
                             the live processes are the blocked ones — a
                             process alive here is parked with no
                             matching message (queued ones match no
                             branch) — and the count is what the
                             sentence names *)
                          W.I32_const 0;
                          W.Local_set 1;
                          W.Global_get g.g_head;
                          W.Local_set 2;
                          W.Block
                            ( W.Void,
                              [
                                W.Loop
                                  ( W.Void,
                                    [
                                      W.Local_get 2;
                                      W.Ref_is_null;
                                      W.Br_if 1;
                                      W.Local_get 2;
                                      W.Ref_cast t_cons;
                                      W.Struct_get (t_cons, 0);
                                      W.Ref_cast t_proc;
                                      W.Struct_get (t_proc, 1);
                                      W.Local_get 1;
                                      W.I32_add;
                                      W.Local_set 1;
                                      W.Local_get 2;
                                      W.Ref_cast t_cons;
                                      W.Struct_get (t_cons, 1);
                                      W.Local_set 2;
                                      W.Br 0;
                                    ] );
                              ] );
                          W.Local_get 1;
                          W.If
                            ( W.Void,
                              refuse_count "all " 1
                                " waiting processes are blocked; no message \
                                 will ever arrive",
                              [] );
                          (* nobody left and the root not done: the
                             program is over *)
                          W.Br 2;
                        ],
                        [ W.Local_get 0; W.Call (rt "driver_resume") ] );
                    W.Br 0;
                  ] );
            ] );
      ];
  }

(* A Wasm process that parks in `receive` has no native stack to keep:
   `park` returns from the current function and the driver later calls
   the saved handler. Compile the functions that can park to IR
   continuation-passing form so "what runs after this statement" is a
   closure that travels with the park, not the discarded call stack.
   Continuations pass through one hidden global and run as tail calls,
   so synchronous chains and receive loops keep a constant stack.
   Non-parking functions and closures keep their original bodies. *)
let cps_program (program : Emo_ir.program) : Emo_ir.program * string list =
  let u = Emo_check.Unknown in
  let void_e = { Emo_ir.ety = Emo_check.Void; desc = Emo_ir.Void_value } in
  let var_e n = { Emo_ir.ety = u; desc = Emo_ir.Var n } in
  let cps_k_global = "__cps_k_continuation" in
  let cv_prefix = "__cps_cv_" in
  let fresh_counter = ref 0 in
  let fresh base =
    fresh_counter := !fresh_counter + 1;
    Printf.sprintf "__cps_%s_%d" base !fresh_counter
  in
  let mk_k (build : string -> Emo_ir.stmt list) : Emo_ir.expr =
    fresh_counter := !fresh_counter + 1;
    let pname = cv_prefix ^ string_of_int !fresh_counter in
    {
      Emo_ir.ety = u;
      desc = Emo_ir.Closure { cparams = [ (pname, u) ]; cbody = build pname };
    }
  in
  let k_ret (kexpr : Emo_ir.expr) (v : Emo_ir.expr) : Emo_ir.stmt =
    Emo_ir.Return_stmt
      { Emo_ir.ety = u; desc = Emo_ir.Call_value { f = kexpr; args = [ v ] } }
  in
  let rec expr_may_park names (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Emo_ir.Call { func; args } ->
        List.mem func names || List.exists (expr_may_park names) args
    | Emo_ir.Check_arg { arg = x; _ }
    | Emo_ir.Unary (_, x)
    | Emo_ir.Box_new x
    | Emo_ir.Atomic_new x
    | Emo_ir.Bytes_new x
    | Emo_ir.List_new x
    | Emo_ir.Field_read { obj = x; _ } ->
        expr_may_park names x
    | Emo_ir.Binary (_, l, r) | Emo_ir.Index (l, r) ->
        expr_may_park names l || expr_may_park names r
    | Emo_ir.Cond { c; t; e = e2 } ->
        expr_may_park names c || expr_may_park names t || expr_may_park names e2
    | Emo_ir.Interpolate es
    | Emo_ir.Tuple es
    | Emo_ir.Array_lit es
    | Emo_ir.Map_lit es ->
        List.exists (expr_may_park names) es
    | Emo_ir.Call_value { f; args } | Emo_ir.Spawn_value { f; args } ->
        expr_may_park names f || List.exists (expr_may_park names) args
    | Emo_ir.Method { self_; args; _ } ->
        expr_may_park names self_ || List.exists (expr_may_park names) args
    | Emo_ir.Builtin { args; _ }
    | Emo_ir.Runtime_impl { args; _ }
    | Emo_ir.Do_spawn { args; _ } ->
        List.exists (expr_may_park names) args
    | Emo_ir.Make_exception { message; data } ->
        expr_may_park names message
        || Option.fold ~none:false ~some:(expr_may_park names) data
    | Emo_ir.Closure _ | Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _
    | Emo_ir.Var _ | Emo_ir.Global _ | Emo_ir.Global_var _ | Emo_ir.Builder_new
    | Emo_ir.Make_enum _ ->
        false
  and stmt_may_park names (s : Emo_ir.stmt) =
    match s with
    | Emo_ir.Receive _ -> true
    | Emo_ir.Effect e | Emo_ir.Return_stmt e | Emo_ir.Raise e ->
        expr_may_park names e
    | Emo_ir.Let { init; _ }
    | Emo_ir.Assign_var { value = init; _ }
    | Emo_ir.Set_global_var { value = init; _ } ->
        expr_may_park names init
    | Emo_ir.Set_field { self_; value; _ } ->
        expr_may_park names self_ || expr_may_park names value
    | Emo_ir.Assign_index { target; index; value } ->
        expr_may_park names target || expr_may_park names index
        || expr_may_park names value
    | Emo_ir.If { cond; then_; else_ } ->
        expr_may_park names cond
        || List.exists (stmt_may_park names) then_
        || List.exists (stmt_may_park names) else_
    | Emo_ir.While { cond; body } ->
        expr_may_park names cond || List.exists (stmt_may_park names) body
    | Emo_ir.For { init; cond; post; body } ->
        stmt_may_park names init || expr_may_park names cond
        || stmt_may_park names post
        || List.exists (stmt_may_park names) body
    | Emo_ir.Case { scrutinee; branches; _ } ->
        expr_may_park names scrutinee
        || List.exists
             (fun (b : Emo_ir.branch) ->
               Option.fold ~none:false ~some:(expr_may_park names)
                 b.Emo_ir.guard
               || List.exists (stmt_may_park names) b.Emo_ir.body)
             branches
    | Emo_ir.Send { target; message } ->
        expr_may_park names target || expr_may_park names message
    | Emo_ir.Check_params _ | Emo_ir.Break | Emo_ir.Continue -> false
  and stmts_may_park names ss = List.exists (stmt_may_park names) ss in
  let rec stmt_has_return (s : Emo_ir.stmt) =
    match s with
    | Emo_ir.Return_stmt _ -> true
    | Emo_ir.If { then_; else_; _ } ->
        List.exists stmt_has_return then_ || List.exists stmt_has_return else_
    | Emo_ir.While { body; _ } -> List.exists stmt_has_return body
    | Emo_ir.For { init; post; body; _ } ->
        stmt_has_return init || stmt_has_return post
        || List.exists stmt_has_return body
    | Emo_ir.Case { branches; _ } | Emo_ir.Receive { branches; _ } ->
        List.exists
          (fun (b : Emo_ir.branch) -> List.exists stmt_has_return b.Emo_ir.body)
          branches
    | _ -> false
  in
  let needs_cps_stmt names s = stmt_may_park names s || stmt_has_return s in
  let const_names = program.Emo_ir.pconsts in
  let candidates =
    List.filter
      (fun (f : Emo_ir.func) ->
        f.Emo_ir.fforeign = None && not (List.mem f.Emo_ir.fname const_names))
      program.Emo_ir.pfuncs
  in
  let cand_names =
    List.map (fun (f : Emo_ir.func) -> f.Emo_ir.fname) candidates
  in
  let rec fix_may_park names =
    let grown =
      List.fold_left
        (fun acc (f : Emo_ir.func) ->
          if List.mem f.Emo_ir.fname acc then acc
          else if stmts_may_park acc f.Emo_ir.fbody then f.Emo_ir.fname :: acc
          else acc)
        names candidates
    in
    if List.length grown = List.length names then List.rev names
    else fix_may_park grown
  in
  let base_may_park = fix_may_park [] in
  let rec calls_full_expr acc (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Emo_ir.Call { func; args } ->
        List.fold_left calls_full_expr (func :: acc) args
    | Emo_ir.Closure { cbody; _ } -> calls_full_stmts acc cbody
    | Emo_ir.Check_arg { arg = x; _ }
    | Emo_ir.Unary (_, x)
    | Emo_ir.Box_new x
    | Emo_ir.Atomic_new x
    | Emo_ir.Bytes_new x
    | Emo_ir.List_new x
    | Emo_ir.Field_read { obj = x; _ } ->
        calls_full_expr acc x
    | Emo_ir.Binary (_, l, r) | Emo_ir.Index (l, r) ->
        calls_full_expr (calls_full_expr acc l) r
    | Emo_ir.Cond { c; t; e = e2 } ->
        calls_full_expr (calls_full_expr (calls_full_expr acc c) t) e2
    | Emo_ir.Interpolate es
    | Emo_ir.Tuple es
    | Emo_ir.Array_lit es
    | Emo_ir.Map_lit es ->
        List.fold_left calls_full_expr acc es
    | Emo_ir.Call_value { f; args } | Emo_ir.Spawn_value { f; args } ->
        List.fold_left calls_full_expr (calls_full_expr acc f) args
    | Emo_ir.Method { self_; args; _ } ->
        List.fold_left calls_full_expr (calls_full_expr acc self_) args
    | Emo_ir.Builtin { args; _ }
    | Emo_ir.Runtime_impl { args; _ }
    | Emo_ir.Do_spawn { args; _ } ->
        List.fold_left calls_full_expr acc args
    | Emo_ir.Make_exception { message; data } ->
        Option.fold
          ~none:(calls_full_expr acc message)
          ~some:(calls_full_expr (calls_full_expr acc message))
          data
    | Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _ | Emo_ir.Var _
    | Emo_ir.Global _ | Emo_ir.Global_var _ | Emo_ir.Builder_new
    | Emo_ir.Make_enum _ ->
        acc
  and calls_full_stmt acc (s : Emo_ir.stmt) =
    match s with
    | Emo_ir.Effect e | Emo_ir.Return_stmt e | Emo_ir.Raise e ->
        calls_full_expr acc e
    | Emo_ir.Let { init; _ }
    | Emo_ir.Assign_var { value = init; _ }
    | Emo_ir.Set_global_var { value = init; _ } ->
        calls_full_expr acc init
    | Emo_ir.Set_field { self_; value; _ } ->
        calls_full_expr (calls_full_expr acc self_) value
    | Emo_ir.Assign_index { target; index; value } ->
        calls_full_expr
          (calls_full_expr (calls_full_expr acc target) index)
          value
    | Emo_ir.If { cond; then_; else_ } ->
        List.fold_left calls_full_stmt
          (List.fold_left calls_full_stmt (calls_full_expr acc cond) then_)
          else_
    | Emo_ir.While { cond; body } ->
        List.fold_left calls_full_stmt (calls_full_expr acc cond) body
    | Emo_ir.For { init; cond; post; body } ->
        let acc = calls_full_stmt acc init in
        let acc = calls_full_expr acc cond in
        let acc = calls_full_stmt acc post in
        List.fold_left calls_full_stmt acc body
    | Emo_ir.Case { scrutinee; branches; _ } ->
        let acc = calls_full_expr acc scrutinee in
        List.fold_left
          (fun acc (b : Emo_ir.branch) ->
            let acc =
              match b.Emo_ir.guard with
              | Some g -> calls_full_expr acc g
              | None -> acc
            in
            List.fold_left calls_full_stmt acc b.Emo_ir.body)
          acc branches
    | Emo_ir.Receive { branches } ->
        List.fold_left
          (fun acc (b : Emo_ir.branch) ->
            let acc =
              match b.Emo_ir.guard with
              | Some g -> calls_full_expr acc g
              | None -> acc
            in
            List.fold_left calls_full_stmt acc b.Emo_ir.body)
          acc branches
    | Emo_ir.Send { target; message } ->
        calls_full_expr (calls_full_expr acc target) message
    | Emo_ir.Check_params _ | Emo_ir.Break | Emo_ir.Continue -> acc
  and calls_full_stmts acc ss = List.fold_left calls_full_stmt acc ss in
  (* Calls inside guards, loop conditions/posts, closure bodies and
     non-CPS bodies run without the CPS protocol; a def they call must
     not be CPS-compiled. Also exclude defs taken as values. *)
  let rec any_global_expr names (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Emo_ir.Global n -> List.mem n names
    | Emo_ir.Closure { cbody; _ } ->
        List.exists (fun s -> any_global_stmt names s) cbody
    | Emo_ir.Check_arg { arg = x; _ }
    | Emo_ir.Unary (_, x)
    | Emo_ir.Box_new x
    | Emo_ir.Atomic_new x
    | Emo_ir.Bytes_new x
    | Emo_ir.List_new x
    | Emo_ir.Field_read { obj = x; _ } ->
        any_global_expr names x
    | Emo_ir.Binary (_, l, r) | Emo_ir.Index (l, r) ->
        any_global_expr names l || any_global_expr names r
    | Emo_ir.Cond { c; t; e = e2 } ->
        any_global_expr names c || any_global_expr names t
        || any_global_expr names e2
    | Emo_ir.Interpolate es
    | Emo_ir.Tuple es
    | Emo_ir.Array_lit es
    | Emo_ir.Map_lit es ->
        List.exists (any_global_expr names) es
    | Emo_ir.Call { args; _ }
    | Emo_ir.Builtin { args; _ }
    | Emo_ir.Runtime_impl { args; _ }
    | Emo_ir.Do_spawn { args; _ } ->
        List.exists (any_global_expr names) args
    | Emo_ir.Call_value { f; args } | Emo_ir.Spawn_value { f; args } ->
        any_global_expr names f || List.exists (any_global_expr names) args
    | Emo_ir.Method { self_; args; _ } ->
        any_global_expr names self_ || List.exists (any_global_expr names) args
    | Emo_ir.Make_exception { message; data } -> (
        any_global_expr names message
        || match data with Some d -> any_global_expr names d | None -> false)
    | _ -> false
  and any_global_stmt names (s : Emo_ir.stmt) =
    match s with
    | Emo_ir.If { cond; then_; else_ } ->
        any_global_expr names cond
        || List.exists (any_global_stmt names) then_
        || List.exists (any_global_stmt names) else_
    | Emo_ir.While { cond; body } ->
        any_global_expr names cond || List.exists (any_global_stmt names) body
    | Emo_ir.For { init; cond; post; body } ->
        any_global_stmt names init || any_global_expr names cond
        || any_global_stmt names post
        || List.exists (any_global_stmt names) body
    | Emo_ir.Case { scrutinee; branches; _ } ->
        any_global_expr names scrutinee
        || List.exists
             (fun (b : Emo_ir.branch) ->
               (match b.Emo_ir.guard with
                 | Some g -> any_global_expr names g
                 | None -> false)
               || List.exists (any_global_stmt names) b.Emo_ir.body)
             branches
    | Emo_ir.Receive { branches } ->
        List.exists
          (fun (b : Emo_ir.branch) ->
            (match b.Emo_ir.guard with
              | Some g -> any_global_expr names g
              | None -> false)
            || List.exists (any_global_stmt names) b.Emo_ir.body)
          branches
    | Emo_ir.Let { init; _ } -> any_global_expr names init
    | Emo_ir.Effect e | Emo_ir.Return_stmt e | Emo_ir.Raise e ->
        any_global_expr names e
    | Emo_ir.Assign_var { value; _ } | Emo_ir.Set_global_var { value; _ } ->
        any_global_expr names value
    | Emo_ir.Set_field { self_; value; _ } ->
        any_global_expr names self_ || any_global_expr names value
    | Emo_ir.Assign_index { target; index; value } ->
        any_global_expr names target
        || any_global_expr names index
        || any_global_expr names value
    | Emo_ir.Send { target; message } ->
        any_global_expr names target || any_global_expr names message
    | Emo_ir.Check_params _ | Emo_ir.Break | Emo_ir.Continue -> false
  in
  let all_structs = program.Emo_ir.pstructs @ program.Emo_ir.pclasses in
  let global_defs_taken =
    List.filter
      (fun name ->
        List.exists
          (fun (f : Emo_ir.func) ->
            List.exists (any_global_stmt [ name ]) f.Emo_ir.fbody)
          program.Emo_ir.pfuncs
        || List.exists
             (fun (c : Emo_ir.struct_) ->
               List.exists
                 (fun m ->
                   List.exists (any_global_stmt [ name ]) m.Emo_ir.fbody)
                 c.Emo_ir.cmethods
               ||
               match c.Emo_ir.cinit with
               | Some i -> List.exists (any_global_stmt [ name ]) i.Emo_ir.fbody
               | None -> false)
             all_structs
        || List.exists (any_global_stmt [ name ]) program.Emo_ir.pinit
        || List.exists
             (fun (_, e) -> any_global_expr [ name ] e)
             program.Emo_ir.pglobals)
      cand_names
  in
  let closure_guard_calls =
    let rec from_e acc (e : Emo_ir.expr) =
      match e.Emo_ir.desc with
      | Emo_ir.Closure { cbody; _ } -> calls_full_stmts acc cbody
      | Emo_ir.Check_arg { arg = x; _ }
      | Emo_ir.Unary (_, x)
      | Emo_ir.Box_new x
      | Emo_ir.Atomic_new x
      | Emo_ir.Bytes_new x
      | Emo_ir.List_new x
      | Emo_ir.Field_read { obj = x; _ } ->
          from_e acc x
      | Emo_ir.Binary (_, l, r) | Emo_ir.Index (l, r) -> from_e (from_e acc l) r
      | Emo_ir.Cond { c; t; e = e2 } -> from_e (from_e (from_e acc c) t) e2
      | Emo_ir.Interpolate es
      | Emo_ir.Tuple es
      | Emo_ir.Array_lit es
      | Emo_ir.Map_lit es ->
          List.fold_left from_e acc es
      | Emo_ir.Call { args; _ }
      | Emo_ir.Builtin { args; _ }
      | Emo_ir.Runtime_impl { args; _ }
      | Emo_ir.Do_spawn { args; _ } ->
          List.fold_left from_e acc args
      | Emo_ir.Call_value { f; args } | Emo_ir.Spawn_value { f; args } ->
          List.fold_left from_e (from_e acc f) args
      | Emo_ir.Method { self_; args; _ } ->
          List.fold_left from_e (from_e acc self_) args
      | Emo_ir.Make_exception { message; data } -> (
          match data with
          | Some d -> from_e (from_e acc message) d
          | None -> from_e acc message)
      | _ -> acc
    and from_stmt acc (s : Emo_ir.stmt) =
      match s with
      | Emo_ir.If { cond; then_; else_ } ->
          from_stmts (from_stmts (from_e acc cond) then_) else_
      | Emo_ir.While { cond; body } ->
          from_stmts (calls_full_expr acc cond) body
      | Emo_ir.For { init; cond; post; body } ->
          from_stmts
            (calls_full_stmt (calls_full_expr (from_stmt acc init) cond) post)
            body
      | Emo_ir.Case { scrutinee; branches; _ } ->
          List.fold_left
            (fun acc (b : Emo_ir.branch) ->
              let acc =
                match b.Emo_ir.guard with
                | Some g -> calls_full_expr acc g
                | None -> acc
              in
              from_stmts acc b.Emo_ir.body)
            (from_e acc scrutinee) branches
      | Emo_ir.Receive { branches } ->
          List.fold_left
            (fun acc (b : Emo_ir.branch) ->
              let acc =
                match b.Emo_ir.guard with
                | Some g -> calls_full_expr acc g
                | None -> acc
              in
              from_stmts acc b.Emo_ir.body)
            acc branches
      | Emo_ir.Let { init; _ } -> from_e acc init
      | Emo_ir.Effect e | Emo_ir.Return_stmt e | Emo_ir.Raise e -> from_e acc e
      | Emo_ir.Assign_var { value; _ } | Emo_ir.Set_global_var { value; _ } ->
          from_e acc value
      | Emo_ir.Set_field { self_; value; _ } -> from_e (from_e acc self_) value
      | Emo_ir.Assign_index { target; index; value } ->
          from_e (from_e (from_e acc target) index) value
      | Emo_ir.Send { target; message } -> from_e (from_e acc target) message
      | _ -> acc
    and from_stmts acc ss = List.fold_left from_stmt acc ss in
    let acc = from_stmts [] program.Emo_ir.pinit in
    List.fold_left
      (fun acc (f : Emo_ir.func) -> from_stmts acc f.Emo_ir.fbody)
      acc
      (program.Emo_ir.pfuncs
      @ List.concat_map
          (fun (c : Emo_ir.struct_) ->
            (match c.Emo_ir.cinit with Some i -> [ i ] | None -> [])
            @ c.Emo_ir.cmethods)
          all_structs)
  in
  let noncps_calls_of s =
    let pinit_cps = stmts_may_park s program.Emo_ir.pinit in
    let acc =
      if pinit_cps then [] else calls_full_stmts [] program.Emo_ir.pinit
    in
    let acc =
      List.fold_left
        (fun acc (f : Emo_ir.func) ->
          if List.mem f.Emo_ir.fname s then acc
          else calls_full_stmts acc f.Emo_ir.fbody)
        acc program.Emo_ir.pfuncs
    in
    let acc =
      List.fold_left
        (fun acc (c : Emo_ir.struct_) ->
          let acc =
            match c.Emo_ir.cinit with
            | Some i -> calls_full_stmts acc i.Emo_ir.fbody
            | None -> acc
          in
          List.fold_left
            (fun acc m -> calls_full_stmts acc m.Emo_ir.fbody)
            acc c.Emo_ir.cmethods)
        acc all_structs
    in
    List.fold_left calls_full_expr acc (List.map snd program.Emo_ir.pglobals)
    @ closure_guard_calls
  in
  let rec fix_cps_set s =
    let leaked = noncps_calls_of s @ global_defs_taken in
    let s' = List.filter (fun n -> not (List.mem n leaked)) s in
    if List.length s' = List.length s then List.sort_uniq String.compare s
    else fix_cps_set s'
  in
  let cps_names = fix_cps_set base_may_park in
  let pinit_cps = stmts_may_park cps_names program.Emo_ir.pinit in
  if cps_names = [] && not pinit_cps then (program, [])
  else
    (* ---- Do_spawn rewriting to CPS-aware wrappers ---- *)
    let used_names =
      ref
        (List.map
           (fun (f : Emo_ir.func) -> f.Emo_ir.fname)
           program.Emo_ir.pfuncs)
    in
    let fresh_synth base =
      let rec pick i =
        let n = base ^ "_" ^ string_of_int i in
        if List.mem n !used_names then pick (i + 1) else n
      in
      let n = pick 0 in
      used_names := n :: !used_names;
      n
    in
    let spawn_wraps =
      List.map
        (fun name ->
          let orig =
            List.find
              (fun (f : Emo_ir.func) -> String.equal f.Emo_ir.fname name)
              program.Emo_ir.pfuncs
          in
          (name, fresh_synth "__cps_spawn", orig))
        cps_names
    in
    let spawn_wname name =
      match
        List.find_opt (fun (n, _, _) -> String.equal n name) spawn_wraps
      with
      | Some (_, w, _) -> w
      | None -> name
    in
    let rec map_spawns_e (e : Emo_ir.expr) : Emo_ir.expr =
      let d =
        match e.Emo_ir.desc with
        | Emo_ir.Do_spawn { func; args } ->
            Emo_ir.Do_spawn
              { func = spawn_wname func; args = List.map map_spawns_e args }
        | Emo_ir.Check_arg { arg; spec } ->
            Emo_ir.Check_arg { arg = map_spawns_e arg; spec }
        | Emo_ir.Unary (op, x) -> Emo_ir.Unary (op, map_spawns_e x)
        | Emo_ir.Box_new x -> Emo_ir.Box_new (map_spawns_e x)
        | Emo_ir.Atomic_new x -> Emo_ir.Atomic_new (map_spawns_e x)
        | Emo_ir.Bytes_new x -> Emo_ir.Bytes_new (map_spawns_e x)
        | Emo_ir.List_new x -> Emo_ir.List_new (map_spawns_e x)
        | Emo_ir.Field_read { obj; name } ->
            Emo_ir.Field_read { obj = map_spawns_e obj; name }
        | Emo_ir.Binary (op, l, r) ->
            Emo_ir.Binary (op, map_spawns_e l, map_spawns_e r)
        | Emo_ir.Index (l, r) -> Emo_ir.Index (map_spawns_e l, map_spawns_e r)
        | Emo_ir.Cond { c; t; e = e2 } ->
            Emo_ir.Cond
              { c = map_spawns_e c; t = map_spawns_e t; e = map_spawns_e e2 }
        | Emo_ir.Interpolate es -> Emo_ir.Interpolate (List.map map_spawns_e es)
        | Emo_ir.Tuple es -> Emo_ir.Tuple (List.map map_spawns_e es)
        | Emo_ir.Array_lit es -> Emo_ir.Array_lit (List.map map_spawns_e es)
        | Emo_ir.Map_lit es -> Emo_ir.Map_lit (List.map map_spawns_e es)
        | Emo_ir.Call { func; args } ->
            Emo_ir.Call { func; args = List.map map_spawns_e args }
        | Emo_ir.Builtin { name; args } ->
            Emo_ir.Builtin { name; args = List.map map_spawns_e args }
        | Emo_ir.Runtime_impl { name; args } ->
            Emo_ir.Runtime_impl { name; args = List.map map_spawns_e args }
        | Emo_ir.Call_value { f; args } ->
            Emo_ir.Call_value
              { f = map_spawns_e f; args = List.map map_spawns_e args }
        | Emo_ir.Spawn_value { f; args } ->
            Emo_ir.Spawn_value
              { f = map_spawns_e f; args = List.map map_spawns_e args }
        | Emo_ir.Method { self_; name; args } ->
            Emo_ir.Method
              {
                self_ = map_spawns_e self_;
                name;
                args = List.map map_spawns_e args;
              }
        | Emo_ir.Make_exception { message; data } ->
            Emo_ir.Make_exception
              {
                message = map_spawns_e message;
                data = Option.map map_spawns_e data;
              }
        | Emo_ir.Closure { cparams; cbody } ->
            Emo_ir.Closure { cparams; cbody = map_spawns_s cbody }
        | ( Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _
          | Emo_ir.Var _ | Emo_ir.Global _ | Emo_ir.Global_var _
          | Emo_ir.Builder_new | Emo_ir.Make_enum _ ) as d ->
            d
      in
      { e with Emo_ir.desc = d }
    and map_spawns_stmt (s : Emo_ir.stmt) : Emo_ir.stmt =
      match s with
      | Emo_ir.Let { mutable_; name; init } ->
          Emo_ir.Let { mutable_; name; init = map_spawns_e init }
      | Emo_ir.Effect e -> Emo_ir.Effect (map_spawns_e e)
      | Emo_ir.Assign_var { name; value } ->
          Emo_ir.Assign_var { name; value = map_spawns_e value }
      | Emo_ir.Set_global_var { name; value } ->
          Emo_ir.Set_global_var { name; value = map_spawns_e value }
      | Emo_ir.Set_field { self_; name; value } ->
          Emo_ir.Set_field
            { self_ = map_spawns_e self_; name; value = map_spawns_e value }
      | Emo_ir.Assign_index { target; index; value } ->
          Emo_ir.Assign_index
            {
              target = map_spawns_e target;
              index = map_spawns_e index;
              value = map_spawns_e value;
            }
      | Emo_ir.If { cond; then_; else_ } ->
          Emo_ir.If
            {
              cond = map_spawns_e cond;
              then_ = map_spawns_s then_;
              else_ = map_spawns_s else_;
            }
      | Emo_ir.While { cond; body } ->
          Emo_ir.While { cond = map_spawns_e cond; body = map_spawns_s body }
      | Emo_ir.For { init; cond; post; body } ->
          Emo_ir.For
            {
              init = map_spawns_stmt init;
              cond = map_spawns_e cond;
              post = map_spawns_stmt post;
              body = map_spawns_s body;
            }
      | Emo_ir.Case { scrutinee; branches; binding_msg } ->
          Emo_ir.Case
            {
              scrutinee = map_spawns_e scrutinee;
              branches = map_spawns_bs branches;
              binding_msg;
            }
      | Emo_ir.Receive { branches } ->
          Emo_ir.Receive { branches = map_spawns_bs branches }
      | Emo_ir.Send { target; message } ->
          Emo_ir.Send
            { target = map_spawns_e target; message = map_spawns_e message }
      | Emo_ir.Raise e -> Emo_ir.Raise (map_spawns_e e)
      | Emo_ir.Return_stmt e -> Emo_ir.Return_stmt (map_spawns_e e)
      | (Emo_ir.Check_params _ | Emo_ir.Break | Emo_ir.Continue) as s -> s
    and map_spawns_s ss = List.map map_spawns_stmt ss
    and map_spawns_bs branches =
      List.map
        (fun (b : Emo_ir.branch) ->
          { b with Emo_ir.body = map_spawns_s b.Emo_ir.body })
        branches
    in
    let noop_closure () =
      fresh_counter := !fresh_counter + 1;
      let pname = cv_prefix ^ string_of_int !fresh_counter in
      {
        Emo_ir.ety = u;
        desc =
          Emo_ir.Closure
            {
              cparams = [ (pname, u) ];
              cbody = [ Emo_ir.Return_stmt (var_e pname) ];
            };
      }
    in
    (* ---- ANF lifting of CPS calls out of expressions ---- *)
    let rec lift_exprs (es : Emo_ir.expr list) :
        Emo_ir.stmt list * Emo_ir.expr list =
      match es with
      | [] -> ([], [])
      | x :: xs ->
          let p1, x' = lift_expr x in
          let p2, xs' = lift_exprs xs in
          (p1 @ p2, x' :: xs')
    and lift_expr (e : Emo_ir.expr) : Emo_ir.stmt list * Emo_ir.expr =
      match e.Emo_ir.desc with
      | Emo_ir.Closure _ -> ([], e)
      | Emo_ir.Call { func; args } ->
          let pre, args' = lift_exprs args in
          if List.mem func cps_names then
            let t = fresh "t" in
            let call_e =
              { e with Emo_ir.desc = Emo_ir.Call { func; args = args' } }
            in
            ( pre @ [ Emo_ir.Let { mutable_ = false; name = t; init = call_e } ],
              { ety = e.Emo_ir.ety; desc = Emo_ir.Var t } )
          else (pre, { e with Emo_ir.desc = Emo_ir.Call { func; args = args' } })
      | Emo_ir.Check_arg { arg; spec } ->
          let pre, arg' = lift_expr arg in
          (pre, { e with Emo_ir.desc = Emo_ir.Check_arg { arg = arg'; spec } })
      | Emo_ir.Unary (op, x) ->
          let pre, x' = lift_expr x in
          (pre, { e with Emo_ir.desc = Emo_ir.Unary (op, x') })
      | Emo_ir.Binary (op, l, r) ->
          let pl, l' = lift_expr l in
          let pr, r' = lift_expr r in
          (pl @ pr, { e with Emo_ir.desc = Emo_ir.Binary (op, l', r') })
      | Emo_ir.Cond { c; t; e = e2 } ->
          if expr_may_park cps_names t || expr_may_park cps_names e2 then
            let r = fresh "cond" in
            let pc, c' = lift_expr c in
            let then_ss =
              norm_stmts [ Emo_ir.Assign_var { name = r; value = t } ]
            in
            let else_ss =
              norm_stmts [ Emo_ir.Assign_var { name = r; value = e2 } ]
            in
            ( pc
              @ [
                  Emo_ir.Let { mutable_ = true; name = r; init = void_e };
                  Emo_ir.If { cond = c'; then_ = then_ss; else_ = else_ss };
                ],
              { ety = e.Emo_ir.ety; desc = Emo_ir.Var r } )
          else
            let pc, c' = lift_expr c in
            (pc, { e with Emo_ir.desc = Emo_ir.Cond { c = c'; t; e = e2 } })
      | Emo_ir.Index (l, r) ->
          let pl, l' = lift_expr l in
          let pr, r' = lift_expr r in
          (pl @ pr, { e with Emo_ir.desc = Emo_ir.Index (l', r') })
      | Emo_ir.Field_read { obj; name } ->
          let pre, obj' = lift_expr obj in
          (pre, { e with Emo_ir.desc = Emo_ir.Field_read { obj = obj'; name } })
      | Emo_ir.Call_value { f; args } ->
          let pf, f' = lift_expr f in
          let pa, args' = lift_exprs args in
          ( pf @ pa,
            { e with Emo_ir.desc = Emo_ir.Call_value { f = f'; args = args' } }
          )
      | Emo_ir.Method { self_; name; args } ->
          let ps, self_' = lift_expr self_ in
          let pa, args' = lift_exprs args in
          ( ps @ pa,
            {
              e with
              Emo_ir.desc = Emo_ir.Method { self_ = self_'; name; args = args' };
            } )
      | Emo_ir.Builtin { name; args } ->
          let pre, args' = lift_exprs args in
          (pre, { e with Emo_ir.desc = Emo_ir.Builtin { name; args = args' } })
      | Emo_ir.Runtime_impl { name; args } ->
          let pre, args' = lift_exprs args in
          ( pre,
            { e with Emo_ir.desc = Emo_ir.Runtime_impl { name; args = args' } }
          )
      | Emo_ir.Box_new x ->
          let pre, x' = lift_expr x in
          (pre, { e with Emo_ir.desc = Emo_ir.Box_new x' })
      | Emo_ir.Atomic_new x ->
          let pre, x' = lift_expr x in
          (pre, { e with Emo_ir.desc = Emo_ir.Atomic_new x' })
      | Emo_ir.Bytes_new x ->
          let pre, x' = lift_expr x in
          (pre, { e with Emo_ir.desc = Emo_ir.Bytes_new x' })
      | Emo_ir.List_new x ->
          let pre, x' = lift_expr x in
          (pre, { e with Emo_ir.desc = Emo_ir.List_new x' })
      | Emo_ir.Tuple es ->
          let pre, es' = lift_exprs es in
          (pre, { e with Emo_ir.desc = Emo_ir.Tuple es' })
      | Emo_ir.Array_lit es ->
          let pre, es' = lift_exprs es in
          (pre, { e with Emo_ir.desc = Emo_ir.Array_lit es' })
      | Emo_ir.Interpolate es ->
          let pre, es' = lift_exprs es in
          (pre, { e with Emo_ir.desc = Emo_ir.Interpolate es' })
      | Emo_ir.Map_lit es ->
          let pre, es' = lift_exprs es in
          (pre, { e with Emo_ir.desc = Emo_ir.Map_lit es' })
      | Emo_ir.Make_exception { message; data } ->
          let pm, m' = lift_expr message in
          let pd, d' =
            match data with
            | Some d ->
                let pd, d' = lift_expr d in
                (pd, Some d')
            | None -> ([], None)
          in
          ( pm @ pd,
            {
              e with
              Emo_ir.desc = Emo_ir.Make_exception { message = m'; data = d' };
            } )
      | Emo_ir.Do_spawn { func; args } ->
          let pre, args' = lift_exprs args in
          (pre, { e with Emo_ir.desc = Emo_ir.Do_spawn { func; args = args' } })
      | Emo_ir.Spawn_value { f; args } ->
          let pf, f' = lift_expr f in
          let pa, args' = lift_exprs args in
          ( pf @ pa,
            { e with Emo_ir.desc = Emo_ir.Spawn_value { f = f'; args = args' } }
          )
      | ( Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _ | Emo_ir.Var _
        | Emo_ir.Global _ | Emo_ir.Global_var _ | Emo_ir.Builder_new
        | Emo_ir.Make_enum _ ) as d ->
          ([], { e with Emo_ir.desc = d })
    and norm_stmts (ss : Emo_ir.stmt list) : Emo_ir.stmt list =
      List.concat_map norm_stmt ss
    and norm_stmt (s : Emo_ir.stmt) : Emo_ir.stmt list =
      match s with
      | Emo_ir.Let { mutable_; name; init } ->
          let pre, init' = lift_expr init in
          pre @ [ Emo_ir.Let { mutable_; name; init = init' } ]
      | Emo_ir.Effect e ->
          let pre, e' = lift_expr e in
          pre @ [ Emo_ir.Effect e' ]
      | Emo_ir.Assign_var { name; value } ->
          let pre, value' = lift_expr value in
          pre @ [ Emo_ir.Assign_var { name; value = value' } ]
      | Emo_ir.Set_global_var { name; value } ->
          let pre, value' = lift_expr value in
          pre @ [ Emo_ir.Set_global_var { name; value = value' } ]
      | Emo_ir.Set_field { self_; name; value } ->
          let ps, self_' = lift_expr self_ in
          let pv, value' = lift_expr value in
          ps @ pv
          @ [ Emo_ir.Set_field { self_ = self_'; name; value = value' } ]
      | Emo_ir.Assign_index { target; index; value } ->
          let pt, target' = lift_expr target in
          let pi, index' = lift_expr index in
          let pv, value' = lift_expr value in
          pt @ pi @ pv
          @ [
              Emo_ir.Assign_index
                { target = target'; index = index'; value = value' };
            ]
      | Emo_ir.If { cond; then_; else_ } ->
          let pre, cond' = lift_expr cond in
          pre
          @ [
              Emo_ir.If
                {
                  cond = cond';
                  then_ = norm_stmts then_;
                  else_ = norm_stmts else_;
                };
            ]
      | Emo_ir.While { cond; body } ->
          [ Emo_ir.While { cond; body = norm_stmts body } ]
      | Emo_ir.For { init; cond; post; body } ->
          let pre_i, init' = norm_init init in
          pre_i
          @ [ Emo_ir.For { init = init'; cond; post; body = norm_stmts body } ]
      | Emo_ir.Case { scrutinee; branches; binding_msg } ->
          let pre, scrutinee' = lift_expr scrutinee in
          pre
          @ [
              Emo_ir.Case
                {
                  scrutinee = scrutinee';
                  branches =
                    List.map
                      (fun (b : Emo_ir.branch) ->
                        { b with Emo_ir.body = norm_stmts b.Emo_ir.body })
                      branches;
                  binding_msg;
                };
            ]
      | Emo_ir.Receive { branches } ->
          [
            Emo_ir.Receive
              {
                branches =
                  List.map
                    (fun (b : Emo_ir.branch) ->
                      { b with Emo_ir.body = norm_stmts b.Emo_ir.body })
                    branches;
              };
          ]
      | Emo_ir.Send { target; message } ->
          let pt, target' = lift_expr target in
          let pm, message' = lift_expr message in
          pt @ pm @ [ Emo_ir.Send { target = target'; message = message' } ]
      | Emo_ir.Raise e ->
          let pre, e' = lift_expr e in
          pre @ [ Emo_ir.Raise e' ]
      | Emo_ir.Return_stmt e ->
          let pre, e' = lift_expr e in
          pre @ [ Emo_ir.Return_stmt e' ]
      | (Emo_ir.Check_params _ | Emo_ir.Break | Emo_ir.Continue) as s -> [ s ]
    and norm_init (s : Emo_ir.stmt) =
      match s with
      | Emo_ir.Let { mutable_; name; init } ->
          let pre, init' = lift_expr init in
          (pre, Emo_ir.Let { mutable_; name; init = init' })
      | _ -> ([], s)
    in
    (* ---- Continuation-passing statement sequences ---- *)
    let is_park_call e =
      match e.Emo_ir.desc with
      | Emo_ir.Call { func; _ } -> List.mem func cps_names
      | _ -> false
    in
    let rec cont_seq kret kend brk cont ss =
      cseq kret kend brk cont (norm_stmts ss)
    and branch_body_cps kret ka brk cont (b : Emo_ir.branch) : Emo_ir.branch =
      { b with Emo_ir.body = cseq kret ka brk cont b.Emo_ir.body }
    and cseq kret kend brk cont (ss : Emo_ir.stmt list) : Emo_ir.stmt list =
      match ss with
      | [] -> [ k_ret kend void_e ]
      | s :: rest -> (
          match s with
          | Emo_ir.Return_stmt e -> [ k_ret (var_e kret) e ]
          | Emo_ir.Check_params specs ->
              Emo_ir.Check_params specs :: cseq kret kend brk cont rest
          | Emo_ir.Effect x when is_park_call x ->
              let knext = mk_k (fun _ -> cseq kret kend brk cont rest) in
              [
                Emo_ir.Set_global_var { name = cps_k_global; value = knext };
                Emo_ir.Return_stmt x;
              ]
          | Emo_ir.Let { mutable_; name; init } when is_park_call init ->
              let knext =
                mk_k (fun v ->
                    Emo_ir.Let { mutable_; name; init = var_e v }
                    :: cseq kret kend brk cont rest)
              in
              [
                Emo_ir.Set_global_var { name = cps_k_global; value = knext };
                Emo_ir.Return_stmt init;
              ]
          | Emo_ir.Receive { branches } ->
              let ka_expr, pre =
                match rest with
                | [] -> (kend, [])
                | _ ->
                    let n = fresh "ka" in
                    ( var_e n,
                      [
                        Emo_ir.Let
                          {
                            mutable_ = false;
                            name = n;
                            init = mk_k (fun _ -> cseq kret kend brk cont rest);
                          };
                      ] )
              in
              pre
              @ [
                  Emo_ir.Receive
                    {
                      branches =
                        List.map
                          (branch_body_cps kret ka_expr brk cont)
                          branches;
                    };
                ]
          | Emo_ir.If { cond; then_; else_ }
            when List.exists (needs_cps_stmt cps_names) then_
                 || List.exists (needs_cps_stmt cps_names) else_ ->
              let ka_expr, pre =
                match rest with
                | [] -> (kend, [])
                | _ ->
                    let n = fresh "ka" in
                    ( var_e n,
                      [
                        Emo_ir.Let
                          {
                            mutable_ = false;
                            name = n;
                            init = mk_k (fun _ -> cseq kret kend brk cont rest);
                          };
                      ] )
              in
              pre
              @ [
                  Emo_ir.If
                    {
                      cond;
                      then_ = cseq kret ka_expr brk cont then_;
                      else_ = cseq kret ka_expr brk cont else_;
                    };
                ]
          | Emo_ir.Case { scrutinee; branches; binding_msg }
            when List.exists
                   (fun (b : Emo_ir.branch) ->
                     List.exists (needs_cps_stmt cps_names) b.Emo_ir.body)
                   branches ->
              let ka_expr, pre =
                match rest with
                | [] -> (kend, [])
                | _ ->
                    let n = fresh "ka" in
                    ( var_e n,
                      [
                        Emo_ir.Let
                          {
                            mutable_ = false;
                            name = n;
                            init = mk_k (fun _ -> cseq kret kend brk cont rest);
                          };
                      ] )
              in
              pre
              @ [
                  Emo_ir.Case
                    {
                      scrutinee;
                      branches =
                        List.map
                          (branch_body_cps kret ka_expr brk cont)
                          branches;
                      binding_msg;
                    };
                ]
          | Emo_ir.While { cond; body }
            when List.exists (needs_cps_stmt cps_names) body ->
              let ka_n = fresh "ka" in
              let loop_n = fresh "loop" in
              let ka_e = var_e ka_n and loop_e = var_e loop_n in
              let loop_cl =
                mk_k (fun _ ->
                    [
                      Emo_ir.If
                        {
                          cond;
                          then_ =
                            cseq kret loop_e (Some ka_e) (Some loop_e) body;
                          else_ = [ k_ret ka_e void_e ];
                        };
                    ])
              in
              [
                Emo_ir.Let
                  {
                    mutable_ = false;
                    name = ka_n;
                    init = mk_k (fun _ -> cseq kret kend brk cont rest);
                  };
                Emo_ir.Let { mutable_ = true; name = loop_n; init = void_e };
                Emo_ir.Assign_var { name = loop_n; value = loop_cl };
                k_ret loop_e void_e;
              ]
          | Emo_ir.For { init; cond; post; body }
            when List.exists (needs_cps_stmt cps_names) body ->
              let init_pre, init' = norm_init init in
              let ka_n = fresh "ka" in
              let loop_n = fresh "loop" in
              let iter_n = fresh "it" in
              let ka_e = var_e ka_n
              and loop_e = var_e loop_n
              and iter_e = var_e iter_n in
              let iter_cl =
                mk_k (fun _ ->
                    cseq kret loop_e (Some ka_e) (Some iter_e) [ post ])
              in
              let loop_cl =
                mk_k (fun _ ->
                    [
                      Emo_ir.If
                        {
                          cond;
                          then_ =
                            cseq kret iter_e (Some ka_e) (Some iter_e) body;
                          else_ = [ k_ret ka_e void_e ];
                        };
                    ])
              in
              init_pre
              @ [
                  Emo_ir.Let
                    {
                      mutable_ = false;
                      name = ka_n;
                      init = mk_k (fun _ -> cseq kret kend brk cont rest);
                    };
                  Emo_ir.Let { mutable_ = true; name = loop_n; init = void_e };
                  Emo_ir.Let { mutable_ = false; name = iter_n; init = iter_cl };
                  Emo_ir.Assign_var { name = loop_n; value = loop_cl };
                  k_ret loop_e void_e;
                ]
          | Emo_ir.Break -> (
              match brk with
              | Some e -> [ k_ret e void_e ]
              | None -> [ Emo_ir.Break ])
          | Emo_ir.Continue -> (
              match cont with
              | Some e -> [ k_ret e void_e ]
              | None -> [ Emo_ir.Continue ])
          | Emo_ir.Let _ | Emo_ir.Effect _ | Emo_ir.Assign_var _
          | Emo_ir.Set_global_var _ | Emo_ir.Set_field _ | Emo_ir.Assign_index _
          | Emo_ir.Send _ | Emo_ir.Raise _ | Emo_ir.If _ | Emo_ir.Case _
          | Emo_ir.While _ | Emo_ir.For _ ->
              s :: cseq kret kend brk cont rest)
    in
    let cps_body_of (body : Emo_ir.stmt list) : Emo_ir.stmt list =
      let body = map_spawns_s body in
      let kself = fresh "kself" in
      [
        Emo_ir.Let
          {
            mutable_ = false;
            name = kself;
            init = { ety = u; desc = Emo_ir.Global_var cps_k_global };
          };
      ]
      @ cont_seq kself (var_e kself) None None body
    in
    let map_func (f : Emo_ir.func) : Emo_ir.func =
      if List.mem f.Emo_ir.fname cps_names then
        {
          f with
          Emo_ir.fbody = cps_body_of f.Emo_ir.fbody;
          fresult = u;
          fspecializable = false;
        }
      else { f with Emo_ir.fbody = map_spawns_s f.Emo_ir.fbody }
    in
    let map_struct (c : Emo_ir.struct_) : Emo_ir.struct_ =
      {
        c with
        Emo_ir.cinit =
          Option.map
            (fun (i : Emo_ir.func) ->
              { i with Emo_ir.fbody = map_spawns_s i.Emo_ir.fbody })
            c.Emo_ir.cinit;
        cmethods =
          List.map
            (fun (m : Emo_ir.func) ->
              { m with Emo_ir.fbody = map_spawns_s m.Emo_ir.fbody })
            c.Emo_ir.cmethods;
      }
    in
    let spawn_wrap_defs =
      List.map
        (fun (_, wname, (orig : Emo_ir.func)) ->
          let params =
            List.mapi (fun i _ -> (fresh "sp", u)) orig.Emo_ir.fparams
          in
          let pnames = List.map fst params in
          {
            Emo_ir.fname = wname;
            fmodule = program.Emo_ir.pentry;
            fparams = params;
            fchecks = [];
            fresult = u;
            fbody =
              [
                Emo_ir.Set_global_var
                  { name = cps_k_global; value = noop_closure () };
                Emo_ir.Effect
                  {
                    ety = u;
                    desc =
                      Emo_ir.Call
                        {
                          func = orig.Emo_ir.fname;
                          args = List.map var_e pnames;
                        };
                  };
                Emo_ir.Return_stmt void_e;
              ];
            fspecializable = false;
            fforeign = None;
          })
        spawn_wraps
    in
    let root_body_def =
      if pinit_cps then
        let rname = fresh_synth "__cps_root_body" in
        Some
          {
            Emo_ir.fname = rname;
            fmodule = program.Emo_ir.pentry;
            fparams = [];
            fchecks = [];
            fresult = u;
            fbody = cps_body_of program.Emo_ir.pinit;
            fspecializable = false;
            fforeign = None;
          }
      else None
    in
    let all_cps_func_names =
      cps_names
      @ match root_body_def with Some d -> [ d.Emo_ir.fname ] | None -> []
    in
    let pinit' =
      match root_body_def with
      | Some d ->
          [
            Emo_ir.Set_global_var
              { name = cps_k_global; value = noop_closure () };
            Emo_ir.Effect
              {
                ety = u;
                desc = Emo_ir.Call { func = d.Emo_ir.fname; args = [] };
              };
          ]
      | None -> map_spawns_s program.Emo_ir.pinit
    in
    let pfuncs' =
      List.map map_func program.Emo_ir.pfuncs
      @ spawn_wrap_defs
      @ match root_body_def with Some d -> [ d ] | None -> []
    in
    let pglobals' =
      List.map (fun (n, e) -> (n, map_spawns_e e)) program.Emo_ir.pglobals
      @ [ (cps_k_global, void_e) ]
    in
    ( {
        program with
        Emo_ir.pfuncs = pfuncs';
        pinit = pinit';
        pglobals = pglobals';
        pstructs = List.map map_struct program.Emo_ir.pstructs;
        pclasses = List.map map_struct program.Emo_ir.pclasses;
      },
      all_cps_func_names )

(* ---- Module assembly ---- *)

(* The exported main runs the entry statements, then the driver loop;
   exported memory backs the println/abort exchange. The wasi mode
   builds the same lowering over the seven-import WASI 0.3 surface —
   the component wrapper (Emo_component) wraps the binary. *)

let assemble ~(wasi : bool) (program : Emo_ir.program) : W.module_ =
  let program, cps_funcs = cps_program program in
  wasi_mode := wasi;
  import_base := if wasi then wasi_import_base else import_count;
  let env =
    {
      rev = [];
      local_decls = [];
      local_map = [];
      binders = [];
      fname = "";
      current_struct = None;
      fresh = 0;
      types = [];
      ntypes = List.length runtime_types;
      struct_type = [];
      struct_field = [];
      funcs = [];
      func_arity = [];
      closure_types = [];
      nfuncs = runtime_count ();
      fforeigns = [];
      cells = [];
      captured = [];
      def_closures = [];
      spawn_wrappers = [];
      strings = [];
      string_pool = [];
      depth = 0;
      loops = [];
      iface_structs = [];
      structs = [];
      class_names =
        List.map
          (fun (c : Emo_ir.struct_) -> c.Emo_ir.cname)
          program.Emo_ir.pclasses;
      hidden = [];
      consts = program.Emo_ir.pconsts;
      gvars =
        (* The canvas package's two event sinks ride the module-level
           var block: null Anyref cells the sink doors store into and
           the exported deliver/pointer entries read back out. *)
        "__canvas_deliver_sink" :: "__canvas_pointer_sink"
        :: List.map fst program.Emo_ir.pglobals;
      memo_idx = [];
      cps_funcs;
      cps_body = false;
    }
  in
  (* A `foreign def` has no body here: it gets no index, and the call
     sites refuse by name. *)
  env.fforeigns <-
    List.filter_map
      (fun (f : Emo_ir.func) ->
        if f.Emo_ir.fforeign <> None then Some f.Emo_ir.fname else None)
      program.Emo_ir.pfuncs;
  (* Register program functions first: every func gets an index
     regardless of whether its body lowers (bodies lower in order). *)
  let program_funcs =
    List.filter_map
      (fun (f : Emo_ir.func) ->
        if f.Emo_ir.fforeign <> None then None
        else
          let idx = env.nfuncs in
          env.nfuncs <- env.nfuncs + 1;
          Some (f.Emo_ir.fname, idx))
      program.Emo_ir.pfuncs
  in
  env.funcs <- program_funcs;
  env.func_arity <-
    List.map
      (fun (f : Emo_ir.func) -> (f.Emo_ir.fname, List.length f.Emo_ir.fparams))
      program.Emo_ir.pfuncs;
  (* Interface → implementing structs, computed structurally: same
     (method name, arity-excluding-self) shape the runtime's is()
     uses. Set before any body lowers: `is` and dispatch need it. *)
  let iface_map =
    List.map
      (fun (iname, meths) ->
        ( iname,
          List.filter_map
            (fun (c : Emo_ir.struct_) ->
              let conforms =
                List.for_all
                  (fun (mname, arity) ->
                    List.exists
                      (fun (m : Emo_ir.func) ->
                        String.equal (member_name c m)
                          (Emo_ir.sanitize_ident mname)
                        && List.length m.Emo_ir.fparams - 1 = arity)
                      c.Emo_ir.cmethods)
                  meths
              in
              if conforms then Some c.Emo_ir.cname else None)
            (program.Emo_ir.pstructs @ program.Emo_ir.pclasses) ))
      program.Emo_ir.pinterfaces
  in
  env.iface_structs <- iface_map;
  env.structs <- program.Emo_ir.pstructs @ program.Emo_ir.pclasses;
  (* Struct methods and ctor factories take the next indices, before
     any closure can (bodies lower after this). *)
  List.iter
    (fun (c : Emo_ir.struct_) ->
      let register name arity =
        env.funcs <- (name, env.nfuncs) :: env.funcs;
        env.func_arity <- (name, arity) :: env.func_arity;
        env.nfuncs <- env.nfuncs + 1
      in
      List.iter
        (fun (m : Emo_ir.func) ->
          register m.Emo_ir.fname (List.length m.Emo_ir.fparams))
        c.Emo_ir.cmethods;
      let ctor_arity =
        match c.Emo_ir.cinit with
        | Some init -> List.length init.Emo_ir.fparams - 1
        | None -> 0
      in
      register (c.Emo_ir.cname ^ "__new") ctor_arity)
    (program.Emo_ir.pstructs @ program.Emo_ir.pclasses);
  (* Struct types and field maps must exist before any body lowers. *)
  (* Distinct shapes per struct: pad encodes the struct ordinal in a
     base wide enough that (ordinal, real-field-count) pairs cannot
     collide. *)
  let max_fields =
    List.fold_left
      (fun acc c -> max acc (List.length (struct_fields c)))
      0
      (program.Emo_ir.pstructs @ program.Emo_ir.pclasses)
  in
  List.iteri
    (fun i c -> emit_struct_decls env c ~pad:(struct_pad max_fields i c))
    (program.Emo_ir.pstructs @ program.Emo_ir.pclasses);
  let lowered =
    List.filter_map
      (fun (f : Emo_ir.func) ->
        if f.Emo_ir.fforeign <> None then None
        else
          let idx = List.assoc f.Emo_ir.fname env.funcs in
          Some (idx, emit_func env f))
      program.Emo_ir.pfuncs
  in
  let struct_funcs =
    List.concat_map
      (fun ((ordinal, c) : int * Emo_ir.struct_) ->
        let meths =
          List.map
            (fun (m : Emo_ir.func) ->
              let idx = List.assoc m.Emo_ir.fname env.funcs in
              (idx, emit_func env m))
            c.Emo_ir.cmethods
        in
        let factory =
          let idx = List.assoc (c.Emo_ir.cname ^ "__new") env.funcs in
          (idx, emit_ctor_factory env c ~pad:(struct_pad max_fields ordinal c))
        in
        meths @ [ factory ])
      (List.mapi
         (fun i c -> (i, c))
         (program.Emo_ir.pstructs @ program.Emo_ir.pclasses))
  in
  (* Types: the fixed runtime head first, then the program's appended
     types (env.types accumulates in reverse). *)
  let rt_eq, rt_ne, rt_deep_eq = rt_equality_funcs env in
  let rt_deep_copy = rt_deep_copy_func env in
  let rt_funcs =
    [
      rt_add ();
      rt_sub ();
      rt_mul ();
      rt_div ();
      rt_mod ();
      rt_neg ();
      rt_lt ();
      rt_le ();
      rt_gt ();
      rt_ge ();
      rt_eq;
      rt_ne;
      rt_to_str ();
      rt_println ();
      rt_strcat ();
      rt_box ();
      rt_throw ();
      rt_int_str ();
      rt_bool_str ();
      rt_char_str ();
      (* the program's own instance rendering — its struct dispatches
         and dumps fill this slot; the abort body answers when no struct
         claims the value *)
      (if program.Emo_ir.pstructs @ program.Emo_ir.pclasses = [] then
         rt_instance_str ()
       else generated_instance_str env program);
      rt_write_bytes ();
      rt_bytes_from_mem ();
      rt_str_eq ();
      rt_deep_eq;
      rt_append ();
    ]
  in
  (* The entry's locals start fresh: the local state still holds the
     last lowered function's bindings. *)
  env.local_map <- [];
  env.local_decls <- [];
  env.binders <- [];
  env.cells <- [];
  env.captured <- captured_names program.Emo_ir.pinit;
  (* A trailing receive must lower in tail position (it parks the entry
     process); after it the driver loop takes over. *)
  (* The module-level `var`s initialize in declaration order before the
     entry's own top level, mirroring the interpreter: each initializer
     evaluates once, and the cell keeps the value it lands. *)
  let global_inits =
    List.concat_map
      (fun (g, init) ->
        expr_block env init @ [ W.Global_set (global_var_cell env g) ])
      program.Emo_ir.pglobals
  in
  let main_stmts =
    (* Each part binds before the next lowers: `@` does not order its
       operands, and a right-to-left order lowered the trailing receive
       before the entry's own bindings — the handler's captured bindings
       computed against an empty local map, and every read of a plain
       entry binding died `unbound local` at the build. *)
    let first =
      match List.rev program.Emo_ir.pinit with
      | Emo_ir.Receive _ :: rest_rev ->
          stmts env (List.rev rest_rev) ~tail:false
      | _ -> stmts env program.Emo_ir.pinit ~tail:false
    in
    let last =
      match List.rev program.Emo_ir.pinit with
      | (Emo_ir.Receive _ as recv) :: _ ->
          let code = stmt env recv ~tail:true in
          code @ [ W.Drop ]
      | _ -> []
    in
    global_inits @ first @ last
  in
  (* The pool fills while the entry lowers; init and globals read it
     after. *)
  let string_pool = List.rev env.string_pool in
  (* the driver's globals sit after the string pool, the const thunks'
     memo slots, and the module-level `var` cells; the counts follow the
     program's const and global lists, the same math string_const,
     memo_cell, and global_var_cell use *)
  let g =
    let base =
      1
      + (2 * List.length env.consts)
      + List.length env.gvars + 6 + List.length string_pool
    in
    {
      g_cur = base;
      g_next = base + 1;
      g_curp = base + 2;
      g_head = base + 3;
      g_tail = base + 4;
      g_saved = base + 5;
      g_root_done = base + 6;
    }
  in
  (* The entry process is the program. Its first turn is over here: if it
     did not park — no waiting receive, or one that dispatched inline —
     the program is over too, and the driver stops before it picks
     anything up. If it did park, the driver resumes it, and the root
     ending that turn is what stops the driver. *)
  let entry_end =
    [
      W.Global_get g.g_curp;
      W.Struct_get (t_proc, 2);
      W.I32_eqz;
      W.If (W.Void, [ W.I32_const 1; W.Global_set g.g_root_done ], []);
    ]
  in
  (* The wasi mode's run answers the bare `result` the world's async
     export carries — its flattening is one i32 (0 = ok), so the core
     entry returns it where the Node host's main returns nothing. *)
  let t_run =
    if !wasi_mode then type_idx env (W.FuncT ([], [ W.I32 ])) else t_main
  in
  let main_func : W.func_type =
    {
      W.ftype_idx = t_run;
      flocals = List.map (fun t -> (1, t)) env.local_decls;
      fbody =
        (main_stmts @ entry_end
        @ [ W.Call (rt "driver_run") ]
        @ if !wasi_mode then [ W.I32_const 0 ] else []);
    }
  in
  let t_void_anyref = type_idx env (W.FuncT ([], [ W.Anyref ])) in
  let t_void_i32 = type_idx env (W.FuncT ([], [ W.I32 ])) in
  let t_recv_find =
    type_idx env (W.FuncT ([ W.RefNull t_numop; W.Anyref ], [ W.Anyref ]))
  in
  let t_i32_void = type_idx env (W.FuncT ([ W.I32 ], [])) in
  let t_cmp =
    type_idx env (W.FuncT ([ W.Anyref; W.Anyref; W.I32 ], [ W.I32 ]))
  in
  let t_sort = type_idx env (W.FuncT ([ W.Anyref; W.I32 ], [ W.Anyref ])) in
  let t_op_mismatch =
    type_idx env (W.FuncT ([ W.Anyref; W.Anyref; W.Anyref; W.Anyref ], []))
  in
  let t_unary_mismatch =
    type_idx env (W.FuncT ([ W.Anyref; W.Anyref; W.Anyref ], []))
  in
  let t_no_member = type_idx env (W.FuncT ([ W.Anyref; W.Anyref ], [])) in
  let t_param_check =
    type_idx env
      (W.FuncT
         ( [ W.Anyref; W.RefNull t_bytes; W.RefNull t_bytes; W.I32; W.I32 ],
           [ W.Anyref ] ))
  in
  let t_bool_checked = type_idx env (W.FuncT ([ W.Anyref ], [ W.I32 ])) in
  let t_spawn_fresh =
    type_idx env (W.FuncT ([ W.RefNull t_numop; W.Anyref ], [ W.Anyref ]))
  in
  let init_func =
    rt_init string_pool
      ~pool_base:(1 + (2 * List.length env.consts) + List.length env.gvars + 6)
      ~g
  in
  (* Hidden functions are numbered when they are allocated. A closure's
     receive handlers — or a nested closure — allocate inside the
     closure body after the parent's index, so emit them in index order
     rather than reverse allocation-push order; otherwise a closure's
     `ref.func` lands on its handler's `t_numop` signature. *)
  let hidden = List.sort (fun (a, _) (b, _) -> compare a b) env.hidden in
  let funcs0 =
    rt_funcs
    @ [
        rt_spawn_fresh g ~ftype:t_spawn_fresh;
        rt_spawn_end g;
        rt_send g;
        rt_recv_find g ~t_sig:t_recv_find;
        rt_recv_idx g ~t_sig:t_void_i32;
        rt_park g;
        rt_driver_next g ~t_void_i32;
        rt_driver_resume g ~t_i32_void;
        rt_driver_run g ~t_i32_void;
        rt_self_pid g ~t_void_anyref;
        rt_halt g ~t_void_anyref;
        rt_proc_end g;
        rt_bit_and ();
        rt_bit_or ();
        rt_bit_xor ();
        rt_shl ();
        rt_shr ();
        rt_bnot ();
        rt_bytes_new ();
        rt_bytes_get ();
        rt_bytes_set ();
        rt_bytes_le_get 2;
        rt_bytes_le_get 4;
        rt_bytes_le_get 8;
        rt_bytes_le_set 2;
        rt_bytes_le_set 4;
        rt_bytes_le_set 8;
        rt_bytes_from_str ();
        rt_bytes_to_str ();
        rt_bytes_label ();
        init_func;
        main_func;
        rt_list_new ();
        rt_list_push_front ();
        rt_list_push_back ();
        rt_list_pop_front ();
        rt_list_pop_back ();
        rt_list_len ();
        rt_list_str ();
        rt_str_substring ();
        rt_builder_new ();
        rt_builder_push ();
        rt_builder_get ();
        rt_builder_to_array ();
        rt_array_str ();
        rt_builder_str ();
        rt_map_new ();
        rt_map_get ();
        rt_map_set ();
        rt_map_has ();
        rt_map_remove ();
        rt_map_len ();
        rt_map_keys;
        rt_map_values;
        rt_map_str ();
        rt_map_key_eq ();
        rt_map_dbg ();
        rt_str_quote ();
        rt_bytes_str ();
        rt_deep_copy;
        rt_str_slice ();
        rt_str_starts_with ();
        rt_str_split ();
        rt_tuple_str ();
        rt_str_index_of ();
        rt_str_trim ();
        rt_str_lower ();
        rt_str_to_int64 ();
        rt_atomic_new ();
        rt_atomic_load ();
        rt_atomic_store ();
        rt_atomic_exchange ();
        rt_atomic_compare_exchange ();
        rt_atomic_fetch_add;
        rt_atomic_fetch_sub;
        rt_atomic_fetch_and;
        rt_atomic_fetch_or;
        rt_atomic_fetch_xor;
        rt_alloc ();
        (* the wasi mode's guest-side float door, after the bump
           allocator per the rt map *)
      ]
    @ (if !wasi_mode then
         [
           rt_float_str env;
           rt_wasi_err_text env;
           rt_wasi_fs_init env;
           rt_wasi_mem_eq env;
           rt_wasi_resolve env;
           rt_wasi_read_upto env;
           rt_wasi_write_cycle env;
           rt_wasi_fd_alloc env;
           rt_wasi_fd_lookup env;
           rt_wasi_fd_close env;
           rt_wasi_sort_builder env;
           rt_wasi_open_at env;
           rt_wasi_env_scan env;
           rt_wasi_argv_array env;
           rt_wasi_rand_fill env;
           rt_wasi_listdir_scan env;
         ]
       else [])
    @ [
        (* the Array sort's pair, after the mode's own tail per the
           rt map: the compare the merge calls, then the merge *)
        rt_emo_cmp ~t_sig:t_cmp ();
        rt_array_sort ~t_sig:t_sort ();
        rt_str_upper ();
        rt_str_chars ();
        (* the gradual operators' refusal, after the mode's own tail
           like the sort pair: the kind names, the sentences *)
        rt_type_name env.closure_types;
        rt_op_mismatch ~t_sig:t_op_mismatch ();
        rt_unary_mismatch ~t_sig:t_unary_mismatch ();
        rt_no_member ~t_sig:t_no_member ();
        rt_not_checked ~t_sig:t_bool_checked;
        rt_and_checked ~t_sig:t_bool_checked;
        rt_or_checked ~t_sig:t_bool_checked;
        (* the String replace, after the refusal in both modes *)
        rt_str_replace ();
        (* the Bytes hex rendering, last in both modes *)
        rt_bytes_to_hex ();
        rt_param_check ~t_sig:t_param_check ();
        (* the List copy, after the refusal pivot in both modes *)
        rt_list_to_array ();
        rt_str_contains ();
        rt_str_ends_with ();
        rt_str_to_float64 ();
      ]
    @ List.map snd lowered @ List.map snd struct_funcs @ List.map snd hidden
  in
  (* The two event entries the host calls back through: each boxes its
     raw words and invokes the sink the canvas package's sink doors
     stored. A null sink answers nothing — an event that arrives before
     registration vanishes, the honest shape for a host that fires
     early. The closures ride the Call_value sequence: args, then the
     captures (field 1), then the code (field 0). *)
  let sink_deliver_g = global_var_cell env "__canvas_deliver_sink" in
  let sink_pointer_g = global_var_cell env "__canvas_pointer_sink" in
  let deliver_struct_t, deliver_sig_t = closure_type env 3 in
  let pointer_struct_t, pointer_sig_t = closure_type env 6 in
  let deliver_trampoline =
    {
      W.ftype_idx = t_deliver_export;
      flocals = [ (1, W.RefNull deliver_struct_t) ];
      fbody =
        [
          W.Block
            ( W.Void,
              [ W.Global_get sink_deliver_g; W.Ref_is_null; W.Br_if 0 ]
              @ [ W.Local_get 0; W.Struct_new t_vint ]
              @ [
                  W.Local_get 1;
                  W.Local_get 2;
                  W.Call (rt "bytes_from_mem");
                  W.Struct_new t_vstring;
                ]
              @ [ W.Local_get 3; W.Struct_new t_vint ]
              @ [
                  W.Global_get sink_deliver_g;
                  W.Ref_cast deliver_struct_t;
                  W.Local_tee 4;
                  W.Struct_get (deliver_struct_t, 1);
                  W.Local_get 4;
                  W.Struct_get (deliver_struct_t, 0);
                  W.Ref_cast deliver_sig_t;
                  W.Call_ref deliver_sig_t;
                  W.Drop;
                ] );
        ];
    }
  in
  let pointer_trampoline =
    {
      W.ftype_idx = t_pointer_export;
      flocals = [ (1, W.RefNull pointer_struct_t) ];
      fbody =
        [
          W.Block
            ( W.Void,
              [ W.Global_get sink_pointer_g; W.Ref_is_null; W.Br_if 0 ]
              @ [ W.Local_get 0; W.Struct_new t_vint ]
              @ [ W.Local_get 1; W.Struct_new t_vint ]
              @ List.concat_map
                  (fun i -> [ W.Local_get i; W.Struct_new t_vfloat ])
                  [ 2; 3; 4; 5 ]
              @ [
                  W.Global_get sink_pointer_g;
                  W.Ref_cast pointer_struct_t;
                  W.Local_tee 6;
                  W.Struct_get (pointer_struct_t, 1);
                  W.Local_get 6;
                  W.Struct_get (pointer_struct_t, 0);
                  W.Ref_cast pointer_sig_t;
                  W.Call_ref pointer_sig_t;
                  W.Drop;
                ] );
        ];
    }
  in
  let funcs =
    funcs0
    @ if !wasi_mode then [] else [ deliver_trampoline; pointer_trampoline ]
  in
  (* main rides the map; the List ops follow it before the program's
     functions start at runtime_count. *)
  let main_idx = rt "main" in
  (* types: the fixed runtime head, then everything the lowering
     appended (env.types accumulates in reverse) — snapped last so the
     driver's own func types are included; the wasi mode appends its
     four import signatures at the very end *)
  let all_types = runtime_types @ List.rev env.types in
  let wasi_type_base = List.length all_types in
  let all_types =
    if !wasi_mode then
      all_types
      @ [
          W.FuncT ([ W.I32 ], [ W.I32 ]);
          (* 0: stdout/stderr write-via-stream: handle -> future handle *)
          W.FuncT ([ W.I32 ], []);
          (* 1: the unit-handle doors — exit-with-code, the drops,
             resource.drop, read-directory, the three environment doors *)
          W.FuncT ([], [ W.I64 ]);
          (* 2: stream.new *)
          W.FuncT ([ W.I32; W.I32; W.I32 ], [ W.I32 ]);
          (* 3: stream.write and stream.read: (h, ptr, n) -> count *)
          W.FuncT ([ W.I32; W.I32 ], [ W.I32 ]);
          (* 4: future.read and append-via-stream: (h, a) -> b *)
          W.FuncT ([ W.I32; W.I32; W.I32; W.I32 ], []);
          (* 5: create/remove/unlink-file-at: (self, ptr, len, retptr)
             — the async-typed doors sync-lower with a retptr and no
             core result *)
          W.FuncT ([ W.I32; W.I32; W.I32; W.I32; W.I32; W.I32; W.I32 ], []);
          (* 6: open-at: (…, retptr) *)
          W.FuncT ([ W.I64; W.I32 ], []);
          (* 7: get-random-bytes: (max-len, retptr) *)
          W.FuncT ([ W.I32; W.I64; W.I32 ], []);
          (* 8: read-via-stream: (self, offset, retptr) *)
          W.FuncT ([ W.I32; W.I32; W.I64 ], [ W.I32 ]);
          (* 9: fs write-via-stream: (self, data, offset) -> future *)
          W.FuncT ([ W.I32; W.I32 ], []);
          (* 10: fs read-directory: (self, retptr) — the answer is the
             two handle words the guest reads off the retptr *)
        ]
    else all_types
  in
  let node_imports =
    [
      { W.imodule = "emo"; W.iname = "println"; W.itype_idx = t_println };
      { W.imodule = "emo"; W.iname = "abort"; W.itype_idx = t_abort };
      { W.imodule = "emo"; W.iname = "float_str"; W.itype_idx = t_float_str };
      { W.imodule = "emo"; W.iname = "file_read"; W.itype_idx = t_file_read };
      { W.imodule = "emo"; W.iname = "file_write"; W.itype_idx = t_file_write };
      { W.imodule = "emo"; W.iname = "fetch"; W.itype_idx = t_fetch };
      { W.imodule = "emo"; W.iname = "os_open"; W.itype_idx = t_os_open };
      { W.imodule = "emo"; W.iname = "os_read"; W.itype_idx = t_os_read };
      { W.imodule = "emo"; W.iname = "os_write"; W.itype_idx = t_os_write };
      { W.imodule = "emo"; W.iname = "os_close"; W.itype_idx = t_os_close };
      {
        W.imodule = "emo";
        W.iname = "os_list_dir";
        W.itype_idx = t_os_list_dir;
      };
      { W.imodule = "emo"; W.iname = "os_mkdir"; W.itype_idx = t_os_path };
      { W.imodule = "emo"; W.iname = "os_rmdir"; W.itype_idx = t_os_path };
      { W.imodule = "emo"; W.iname = "os_unlink"; W.itype_idx = t_os_path };
      { W.imodule = "emo"; W.iname = "os_rename"; W.itype_idx = t_os_rename };
      { W.imodule = "emo"; W.iname = "os_getcwd"; W.itype_idx = t_os_getcwd };
      { W.imodule = "emo"; W.iname = "os_chdir"; W.itype_idx = t_os_path };
      { W.imodule = "emo"; W.iname = "rand_bytes"; W.itype_idx = t_rand_bytes };
      { W.imodule = "emo"; W.iname = "time_now_ms"; W.itype_idx = t_time_i64 };
      { W.imodule = "emo"; W.iname = "time_mono_ns"; W.itype_idx = t_time_i64 };
      {
        W.imodule = "emo";
        W.iname = "canvas_clear";
        W.itype_idx = t_canvas_clear;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_rect";
        W.itype_idx = t_canvas_rect;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_line";
        W.itype_idx = t_canvas_line;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_text";
        W.itype_idx = t_canvas_text;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_set_clip";
        W.itype_idx = t_canvas_clip;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_clear_clip";
        W.itype_idx = t_canvas_nop;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_set_font";
        W.itype_idx = t_canvas_font;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_frame_request";
        W.itype_idx = t_canvas_frame;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_timer_request";
        W.itype_idx = t_canvas_timer;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_timer_cancel";
        W.itype_idx = t_canvas_cancel;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_input_focus";
        W.itype_idx = t_canvas_focus;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_input_caret";
        W.itype_idx = t_canvas_caret;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_size";
        W.itype_idx = t_canvas_size;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_image";
        W.itype_idx = t_canvas_image;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_stream_open";
        W.itype_idx = t_canvas_stream;
      };
      {
        W.imodule = "emo";
        W.iname = "canvas_stream_close";
        W.itype_idx = t_canvas_close;
      };
    ]
  in
  let wasi_imports =
    let imp mod_ name off =
      { W.imodule = mod_; W.iname = name; W.itype_idx = wasi_type_base + off }
    in
    [
      imp "wasi:cli/stdout@0.3.0" "write-via-stream" 0;
      imp "wasi:cli/stderr@0.3.0" "write-via-stream" 0;
      imp "wasi:cli/exit@0.3.0" "exit-with-code" 1;
      imp "stream" "new" 2;
      imp "stream" "write" 3;
      imp "stream" "read" 3;
      imp "stream" "drop-writable" 1;
      imp "stream" "drop-readable" 1;
      imp "stream" "drop-readable-dir" 1;
      imp "stream" "future-drop-readable" 1;
      imp "future" "read" 4;
      imp "future" "drop-readable" 1;
      imp "resource" "descriptor-drop" 1;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.read-via-stream" 8;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.write-via-stream" 9;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.append-via-stream" 4;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.read-directory" 10;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.create-directory-at"
        5;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.open-at" 6;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.remove-directory-at"
        5;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.rename-at" 6;
      imp "wasi:filesystem/types@0.3.0" "[method]descriptor.unlink-file-at" 5;
      imp "wasi:filesystem/preopens@0.3.0" "get-directories" 1;
      imp "wasi:random/random@0.3.0" "get-random-bytes" 7;
      imp "wasi:cli/environment@0.3.0" "get-environment" 1;
      imp "wasi:cli/environment@0.3.0" "get-arguments" 1;
      imp "wasi:cli/environment@0.3.0" "get-initial-cwd" 1;
      imp "stream" "read-dir-entries" 3;
      imp "wasi:clocks/system-clock@0.3.0" "now" 1;
      imp "wasi:clocks/monotonic-clock@0.3.0" "now" 2;
    ]
  in
  {
    W.types = all_types;
    imports = (if !wasi_mode then wasi_imports else node_imports);
    funcs;
    memory = (if !wasi_mode then 0 else 2);
    import_memory = (if !wasi_mode then Some ("prov", 2) else None);
    export_mem = not !wasi_mode;
    (* Every defined function, not only the hidden closures: a def named
       as a value is a `ref.func` to a program function or a struct
       method, and the validator requires the target of `ref.func` to be
       in the declarative element segment whatever kind of function it
       is. Declaring the whole defined range costs one small segment and
       cannot go stale as lowering grows new `ref.func` sites. *)
    declared_funcs = List.init (List.length funcs) (fun i -> !import_base + i);
    globals =
      (W.I32, true)
      :: List.concat_map
           (fun _ -> [ (W.I32, true); (W.Anyref, true) ])
           env.consts
      @ List.map (fun _ -> (W.Anyref, true)) env.gvars
      @ [
          (W.RefNull t_anyarray, true);
          (W.I32, true);
          (W.RefNull t_anyarray, true);
          (W.RefNull t_anyarray, true);
          (W.I32, true);
          (W.I32, true);
        ]
      @ List.map (fun _ -> (W.RefNull t_vstring, true)) string_pool
      @ [
          (W.I32, true);
          (W.I32, true);
          (W.RefNull t_proc, true);
          (W.RefNull t_cons, true);
          (W.RefNull t_cons, true);
          (W.Anyref, true);
          (W.I32, true);
        ];
    start = rt "init";
    exports =
      ([ ((if !wasi_mode then "run" else "main"), main_idx) ]
      @
      if !wasi_mode then []
      else
        [
          ("deliver", !import_base + List.length funcs0);
          ("pointer", !import_base + List.length funcs0 + 1);
        ]);
  }

(* The serializer the CLI writes. *)
let to_binary (m : W.module_) : string = W.to_binary m
