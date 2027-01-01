(* The C backend: the IR lowered to one C translation unit that the
   system cc compiles next to the Emo runtime sources into a single
   standalone binary — no OCaml runtime (plan/step-23-c-target.md).

   The two-world structure starts at the signature: native types cross
   as C scalars, and the dynamic world's tagged word arrives with its
   task (T23.4).

   Tail calls lower explicitly (CHECK.md): a self-tail call is a
   parameter rebind and a jump to the function head; a mutual-tail
   cluster — a cycle in the tail-call graph — merges into one C
   function, so every edge on the cycle is a rebind and a jump, giving
   constant stack without betting on cc's TCO. A cross-function tail
   call that is not on a cycle returns the callee's value through the
   epilogue; such chains are acyclic, so the stack stays bounded.
   `return` is always a branch to the epilogue, never a raised signal.
   Int64 arithmetic wraps: +, -, *, and unary minus go through
   uint64_t; division and remainder guard INT64_MIN / -1 in the
   runtime. *)

module Ast = Emo_ast

(* The runtime sources, carried as generated data so the backend works
   wherever the compiler runs — no file lookup against the
   installation. *)
let runtime_c = Emo_c_runtime_data.runtime_c
let runtime_h = Emo_c_runtime_data.runtime_h

type env = {
  mutable buf : Buffer.t;
  mutable fresh : int; (* unique temporaries, for tail-call rebinds *)
  fresh_prefix : string;
      (* salt on every fresh name: a cluster's members share one C
         function, and labels are function-scoped in C — each member
         salts with its mangled name so their labels cannot collide *)
  mutable scope : (string * string * Emo_check.t) list;
      (* Emo name → (C name, bound type), innermost first: parameters
         and lets — the type drives the regime at assignment *)
  fname : string; (* the function whose body is being emitted *)
  fresult : Emo_check.t;
  tail_rebinds : (string * (string * Emo_check.t) list) list;
      (* callee name → its parameter C names/types, for the rebind;
         the self entry and every cluster sibling are here *)
  in_main : bool; (* the entry module's top level: no `return` *)
  fstruct : string option;
      (* the mangled struct name when emitting a
                             method or constructor: `self` resolves
                             fields against it *)
  funsigs : (string, (string * Emo_check.t) list * Emo_check.t) Hashtbl.t;
      (* every function's parameter types and result: call sites
         convert arguments and the result between the callee's
         declared regime and the use site's *)
  structs : (string, Emo_ir.struct_) Hashtbl.t; (* mangled struct name → its IR *)
  ifaces : (string, (string * int) list) Hashtbl.t;
      (* interface name → its method name/arity contract *)
  fields : (string, string list) Hashtbl.t;
      (* mangled struct name → field names, init-assignment order *)
  closures : Buffer.t; (* closure function definitions, hoisted *)
  mutable closure_decls : string list; (* their forward declarations *)
  forfuncs : (string, Emo_ir.func) Hashtbl.t;
      (* foreign def's mangled name -> its IR: calls go straight to
         the C symbol, no wrapper (T23.8) *)
  cb_sigs :
    ( string,
      (string * (string * Emo_check.t) list * Emo_check.t) list )
    Hashtbl.t;
      (* interface name → its full method signatures: the single method
         behind an interface-typed foreign parameter names the
         trampoline (CHECK.md, 2026-10-11) *)
  mutable owned : (string * Emo_check.t) list;
      (* the dynamic bindings alive in this body, innermost first —
         released at their block's end and at function exit (the
         reclamation discipline, CHECK.md 2026-10-11) *)
  mutable loops : ((string * Emo_check.t) list * string option) list;
      (* each enclosing loop's owned-bindings mark and — for a `for`,
         whose post must run first — its continue label, innermost
         first: break/continue unwind to the innermost mark before the
         jump, so a body binding skips no release *)
  mutable hoist : string list;
      (* zero-initialized declarations hoisted to the body top, in
         emission order (reversed here): a backward tail jump re-runs a
         binding site, so its declaration must execute once *)
  mutable hoist_on : bool; (* whether this body can be re-entered *)
  mutable cells : string list;
      (* the Emo names whose C slot is a shared cell: a `var` a closure
         captures lives in a box, and every read and write of the name
         — in the defining scope and in the closure body alike —
         dereferences it *)
  mutable captured : string list;
      (* the names the closure literals of the body being emitted take
         free: a `var` binding whose name lands here becomes a cell *)
}

let put env fmt = Printf.ksprintf (Buffer.add_string env.buf) fmt

(* Fiber-wrapper numbering across the whole program: per-function env
   copies would give every function's sites the same names. *)
let spawn_counter = ref 0
let closure_counter = ref 0

(* The TLS gate (step 51): set by the reachability walk at the top of
   `emit` — the Runtime_impl nodes the program can genuinely execute —
   and riding the emit result to the CLI. *)
let uses_tls = ref false

(* The current program's const thunks (mangled names); set by [emit].
   A const thunk memoizes into function-local statics: the initializer
   runs once, and every read returns the same value. *)
let const_thunks : string list ref = ref []

(* Callback trampoline numbering, keyed by the marshaled method
   signature so identical callback shapes share one function. *)
let cb_counter = ref 0
let cb_table : (string, string) Hashtbl.t = Hashtbl.create 8

(* C reserved words (C11) and the emitted entry: an Emo def named
   `double` would otherwise emit an illegal C declaration. The guard
   appends a suffix; Emo names never collide because `_c` cannot end
   a mangled Emo name... it can, so the check is on the exact word. *)
let c_ident (name : string) : string =
  (* A qualified type name (`main.LineSource`) is not a C identifier: each
     module segment is sanitized and the segments join with `__`, matching
     the program's mangling scheme. *)
  let n =
    String.split_on_char '.' name
    |> List.map Emo_ir.sanitize_component
    |> String.concat "__"
  in
  let n = Emo_ir.sanitize_ident n in
  let reserved =
    List.mem n
      [
        "auto";
        "break";
        "case";
        "char";
        "const";
        "continue";
        "default";
        "do";
        "double";
        "else";
        "enum";
        "extern";
        "float";
        "for";
        "goto";
        "if";
        "inline";
        "int";
        "long";
        "register";
        "restrict";
        "return";
        "short";
        "signed";
        "sizeof";
        "static";
        "struct";
        "switch";
        "typedef";
        "union";
        "unsigned";
        "void";
        "volatile";
        "while";
        "_Alignas";
        "_Alignof";
        "_Atomic";
        "_Bool";
        "_Complex";
        "_Generic";
        "_Imaginary";
        "_Noreturn";
        "_Static_assert";
        "_Thread_local";
        "main";
      ]
  in
  if reserved then n ^ "_c" else n

let refuse what =
  raise
    (Emo_ir.Lower_error
       (Printf.sprintf "the c target does not support %s yet" what))

(* The GC heap's doors (docs/gc-heap.md): the c runtime keeps the
   arena and the binding, the gc package's Emo code drives them. The
   Int64 lane lowers native, the Ref lane rides the dynamic word. *)
let gc_heap_door = function
  | "heap_new" | "heap_load" | "heap_store" | "heap_carve" | "heap_release"
  | "heap_rebind" | "heap_slide" | "heap_float_bits" | "heap_bits_float"
  | "struct_get" | "struct_set" | "array_len" | "array_get" | "array_set"
  | "block_kind" | "block_size" | "float_array_get" | "float_array_set"
  | "ref_new" | "ref_read" | "ref_write" | "ref_roots" | "heap_blocks"
  | "heap_words" ->
      true
  | _ -> false

let gc_door_return = function
  | "heap_store" | "struct_set" | "array_set" | "float_array_set"
  | "heap_release" | "ref_write" ->
      `Void
  | "heap_bits_float" -> `Float64
  | "heap_blocks" | "heap_slide" | "ref_roots" | "ref_new" -> `Array
  | _ -> `Int64

(* ---- Literals and types ---- *)

(* A C string literal: printable ASCII verbatim, everything else as
   fixed-width octal escapes. Three-digit octal is the safe form —
   \1012 reads as \101 then '2', unlike \x escapes whose length is
   unbounded. *)
let c_string (s : string) : string =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\t' -> Buffer.add_string buf "\\t"
      | '\r' -> Buffer.add_string buf "\\r"
      | c when c >= ' ' && c <= '~' -> Buffer.add_char buf c
      | c -> Buffer.add_string buf (Printf.sprintf "\\%03o" (Char.code c)))
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf

(* A String literal as an emo_str value. *)
let c_str_literal (s : string) : string =
  Printf.sprintf "((emo_str){INT64_C(%d), %s})" (String.length s) (c_string s)

(* A Float64 literal with exact round-trip: %.17g carries every IEEE
   bit pattern back. A rendering that is all digits (1.0 prints as
   "1") would be an int literal in C — integer division semantics —
   so it gains a ".0"; the infinities and NaN spell their C names. *)
let c_float (f : float) : string =
  if f = infinity then "INFINITY"
  else if f = neg_infinity then "(-INFINITY)"
  else if f <> f then "NAN"
  else
    let s = Printf.sprintf "%.17g" f in
    let digits =
      String.for_all (fun c -> (c >= '0' && c <= '9') || c = '-') s
    in
    if s <> "" && digits then s ^ ".0" else s

(* Native Emo types cross as C scalars — Int64/Float64/Bool/Char as
   machine words. The dynamic world — Unknown, String (step 49: a
   native view cannot own its bytes across statements, so strings are
   cells like everything else), tuples, arrays, Box — crosses as one
   tagged [emo_value] word (T23.4). [Void] is a result type only. *)
let c_type (t : Emo_check.t) : string option =
  match t with
  | Emo_check.Int64 -> Some "int64_t"
  | Emo_check.Float64 -> Some "double"
  | Emo_check.Bool -> Some "bool"
  | Emo_check.Char -> Some "int32_t"
  | Emo_check.Byte -> Some "uint8_t"
  | Emo_check.Pid -> Some "int64_t"
  | Emo_check.TcpConn | Emo_check.TcpListener | Emo_check.UdpSocket ->
      Some "int64_t"
  | Emo_check.String -> Some "emo_value"
  | Emo_check.Unknown | Emo_check.AnyType | Emo_check.BlockType
  | Emo_check.TypedBlockType _
  | Emo_check.TupleType _ | Emo_check.ArrayType _
  | Emo_check.MapType _ | Emo_check.BoxType _ | Emo_check.AtomicType _
  | Emo_check.ListType _ | Emo_check.BuilderType _ | Emo_check.StructType _
  | Emo_check.ClassType _ | Emo_check.OptionalType _ | Emo_check.PNone
  | Emo_check.InterfaceType _ | Emo_check.EnumType _ | Emo_check.FuncType _
  | Emo_check.Bytes | Emo_check.Void
  (* a macro's Syntax never reaches a backend — expansion erases the defs
     before codegen; the arm keeps the match total *)
  | Emo_check.SyntaxType
  (* a struct's type parameter never does either — the IR reads it as
     Unknown — nor the GC heap's Ref, which the checker refuses off the
     interpreter (E4032) *)
  | Emo_check.TypeParam _ | Emo_check.Ref ->
      Some "emo_value"

(* Whether a type lives in the dynamic world (the tagged word) or the
   native one (a C scalar). *)
let is_dyn (t : Emo_check.t) : bool =
  match t with
  | Emo_check.Unknown | Emo_check.AnyType | Emo_check.BlockType
  | Emo_check.TypedBlockType _
  | Emo_check.String | Emo_check.TupleType _
  | Emo_check.ArrayType _ | Emo_check.MapType _ | Emo_check.BoxType _
  | Emo_check.AtomicType _ | Emo_check.ListType _ | Emo_check.BuilderType _
  | Emo_check.StructType _ | Emo_check.ClassType _ | Emo_check.OptionalType _
  | Emo_check.PNone | Emo_check.InterfaceType _ | Emo_check.EnumType _
  | Emo_check.FuncType _ | Emo_check.Bytes | Emo_check.Ref | Emo_check.Void ->
      true
  | _ -> false

let result_type (f : Emo_ir.func) : string =
  match c_type f.Emo_ir.fresult with
  | Some t -> t
  | None ->
      refuse
        (Printf.sprintf "`%s` results" (Emo_check.to_string f.Emo_ir.fresult))

let param_type (t : Emo_check.t) : string =
  if t = Emo_check.Void then refuse "Void parameters";
  match c_type t with
  | Some t -> t
  | None -> refuse (Printf.sprintf "`%s` parameters" (Emo_check.to_string t))

let dummy_value (t : Emo_check.t) : string =
  match t with
  | Emo_check.Float64 -> "0.0"
  | Emo_check.Bool -> "false"
  | Emo_check.Void -> "emo_vvoid()"
  | Emo_check.Unknown | Emo_check.AnyType | Emo_check.BlockType
  | Emo_check.TypedBlockType _
  | Emo_check.String | Emo_check.TupleType _
  | Emo_check.ArrayType _ | Emo_check.MapType _ | Emo_check.BoxType _
  | Emo_check.ListType _ | Emo_check.BuilderType _ | Emo_check.StructType _
  | Emo_check.ClassType _ | Emo_check.OptionalType _ | Emo_check.PNone
  | Emo_check.InterfaceType _ | Emo_check.EnumType _ | Emo_check.FuncType _ ->
      "(emo_value)0"
  | _ -> "0"

(* The zero of a result type: initializes the epilogue's result slot
   against -Wall; the value is never observed (a non-Void body returns
   on every path). *)
let zero_value (c_ty : string) : string =
  match c_ty with
  | "double" -> "0.0"
  | "bool" -> "false"
  | "emo_value" -> "(emo_value)0"
  | _ -> "0"

(* ---- Callback trampolines (CHECK.md, 2026-10-11) ----

   A foreign parameter whose type names a single-method interface
   crosses the C ABI as the pair (trampoline, userdata): the trampoline
   carries the C calling convention — the method's parameters marshaled
   like any foreign argument, plus the trailing void *userdata the C
   side supplies — boxes them into the dynamic world, and dispatches by
   the method's name through emo_send, so every object structurally
   conforming to the interface lands on its own method. Identical
   shapes share one function, keyed by the marshaled signature. *)

let cb_key (mname : string) (ptys : Emo_check.t list) (ret : Emo_check.t) :
    string =
  Printf.sprintf "%s(%s)->%s" mname
    (String.concat "," (List.map Emo_check.to_string ptys))
    (Emo_check.to_string ret)

(* The one method behind an interface-typed foreign parameter — the
   checker admits single-method interfaces only. *)
let cb_sig env (iname : string) :
    string * (string * Emo_check.t) list * Emo_check.t =
  match Hashtbl.find_opt env.cb_sigs iname with
  | Some [ (mname, mparams, mret) ] -> (mname, mparams, mret)
  | _ -> refuse (Printf.sprintf "the callback interface `%s`" iname)

let cb_name env (iname : string) : string =
  let mname, mparams, mret = cb_sig env iname in
  match
    Hashtbl.find_opt cb_table (cb_key mname (List.map snd mparams) mret)
  with
  | Some name -> name
  | None -> refuse (Printf.sprintf "the callback for `%s`" iname)

(* ---- Struct shapes (CHECK.md, 2026-10-11) ----

   A foreign parameter whose type is a tuple — or a carrier struct —
   crosses the C ABI as a struct by value: the emitter declares the
   same struct the C side sees and cc's ABI classifier owns the calling
   convention. Per shape the emitter also emits two static converters —
   emo_sbuildN flattens a dynamic word (tuple elements, or instance
   fields) into the struct, emo_smkN builds the dynamic word back from
   a returned struct — so a call site keeps one textual occurrence of
   its argument expression and needs no temporaries. Identical layouts
   share one typedef, keyed by the serialized member tree. *)

let shape_counter = ref 0
let shape_table : (string, string) Hashtbl.t = Hashtbl.create 8

(* A member is a marshaling scalar or a nested shape (its key). *)
type member_kind = KScalar of Emo_check.t | KNested of string

let shape_members : (string, (string * member_kind) list) Hashtbl.t =
  Hashtbl.create 8

let shape_carrier : (string, string) Hashtbl.t =
  Hashtbl.create 8 (* "tup" | "cls" *)

let shape_build : (string, string) Hashtbl.t = Hashtbl.create 8
let shape_make : (string, string) Hashtbl.t = Hashtbl.create 8
let shape_order : string list ref = ref []

(* A shape's build converter exists only for parameter positions, its
   make converter only for result positions — no unused statics. *)
let shape_param_keys : string list ref = ref []
let shape_result_keys : string list ref = ref []

(* The canonical serialization of a shape's member tree: the dedup key.
   A struct's display name is its module-qualified path (`acme.Point`), so
   two modules' same-named structs never share a key. *)
let rec shape_key env (t : Emo_check.t) : string =
  match t with
  | Emo_check.TupleType ts ->
      "(" ^ String.concat "," (List.map (shape_key env) ts) ^ ")"
  | Emo_check.StructType (display, _) -> (
      match Hashtbl.find_opt env.structs display with
      | Some c ->
          let fields =
            match c.Emo_ir.cinit with
            | Some init -> List.tl init.Emo_ir.fparams
            | None -> []
          in
          "struct " ^ display ^ "("
          ^ String.concat ","
              (List.map (fun (_, ty) -> shape_key env ty) fields)
          ^ ")"
      | None -> refuse (Printf.sprintf "the carrier struct `%s`" display))
  | scalar -> Emo_check.to_string scalar

let shape_name env (t : Emo_check.t) : string =
  match Hashtbl.find_opt shape_table (shape_key env t) with
  | Some n -> n
  | None ->
      refuse (Printf.sprintf "the struct shape of `%s`" (Emo_check.to_string t))

(* The converter that flattens the argument word into the struct: the
   carrier decides the accessor (tuple elements vs instance fields). *)
let shape_build_name env (t : Emo_check.t) : string =
  let carrier = match t with Emo_check.StructType _ -> "cls" | _ -> "tup" in
  let k = shape_key env t ^ "/" ^ carrier in
  match Hashtbl.find_opt shape_build k with
  | Some n -> n
  | None ->
      refuse
        (Printf.sprintf "the struct build converter for `%s`"
           (Emo_check.to_string t))

let shape_make_name env (t : Emo_check.t) : string =
  match Hashtbl.find_opt shape_make (shape_key env t) with
  | Some n -> n
  | None ->
      refuse
        (Printf.sprintf "the struct make converter for `%s`"
           (Emo_check.to_string t))

(* ---- The reclamation discipline (CHECK.md, 2026-10-11; step 49) ----

   The runtime refcounts every dynamic cell; the emitter owns the
   counts. The convention keeps every site local: a dynamic word handed
   across an expression is owned by the statement's autorelease pool
   (released together at the next statement boundary); a binding, a
   field, a capture, or an aggregate element is a longer-lived slot and
   retains what it stores; a slot's exit releases. A type is
   identity-capable when a value of it may be a refcounted cell —
   since step 49 that is every dynamic type, the value families
   included. *)
let may_own (t : Emo_check.t) : bool =
  match t with
  | Emo_check.Unknown | Emo_check.AnyType | Emo_check.BlockType
  | Emo_check.TypedBlockType _
  | Emo_check.String | Emo_check.TupleType _
  | Emo_check.ArrayType _ | Emo_check.MapType _ | Emo_check.BoxType _
  | Emo_check.AtomicType _ | Emo_check.ListType _ | Emo_check.BuilderType _
  | Emo_check.StructType _ | Emo_check.InterfaceType _ | Emo_check.EnumType _
  | Emo_check.FuncType _ | Emo_check.Bytes | Emo_check.Void ->
      true
  | _ -> false

let wrap_owned (ty : Emo_check.t) (code : string) : string =
  if may_own ty then Printf.sprintf "emo_autorelease(%s)" code else code

let check_param_c (v : string) (s : Emo_ir.param_check) : string =
  Printf.sprintf "emo_check_param(%s, %s, %s, %s, INT64_C(%d))" v
    (c_string s.Emo_ir.pc_name)
    (c_string s.Emo_ir.pc_expected)
    (c_string s.Emo_ir.pc_kind)
    s.Emo_ir.pc_arity

let native_param_c (v : string) (pname : string) (ty : Emo_check.t) : string =
  let n = Emo_check.to_string ty in
  Printf.sprintf "emo_check_param(%s, %s, %s, %s, INT64_C(-1))" v
    (c_string pname) (c_string n) (c_string n)

(* Rebinds jump past a body's entry work (the parameter slots' initial
   retain), so the head label the rebind targets is the inner one. *)
let rebind_label (callee : string) : string =
  Printf.sprintf "emo_head_%s_in" (c_ident callee)

(* The release lines that unwind owned bindings down to [mark] — the
   physical snapshot a block took when it opened. Each slot zeroes
   after its release: a re-entered body (backward tail jump) re-runs
   the block ends, and a released word must not release twice. *)
let unwind_lines (owned : (string * Emo_check.t) list)
    (mark : (string * Emo_check.t) list) : string list =
  let rec go acc l =
    if l == mark then acc
    else
      match l with
      | (c, ty) :: rest ->
          if is_dyn ty then
            go
              (Printf.sprintf "  emo_release(%s);\n  %s = (emo_value)0;\n" c c
              :: acc)
              rest
          else go acc rest
      | [] -> acc
  in
  go [] owned

(* ---- Expressions ---- *)

let compare_text (op : Ast.binop) : string =
  match op with
  | Ast.Eq -> "=="
  | Ast.Ne -> "!="
  | Ast.Lt -> "<"
  | Ast.Le -> "<="
  | Ast.Gt -> ">"
  | Ast.Ge -> ">="
  | _ -> assert false

(* One value as C code of a native scalar type: what a use site needs
   when the static type is native. String is not on this list — since
   step 49 it lives in the dynamic world. *)
let rec box_code (v : string) (ty : Emo_check.t) : string =
  match ty with
  | Emo_check.Int64 -> Printf.sprintf "emo_box_i64(%s)" v
  | Emo_check.Float64 -> Printf.sprintf "emo_box_f64(%s)" v
  | Emo_check.Bool -> Printf.sprintf "emo_vbool(%s)" v
  | Emo_check.Char -> Printf.sprintf "emo_vchar(%s)" v
  (* a Byte is the 0b101 immediate — its own kind, so a Byte and an
     Int64 are never one value at run time *)
  | Emo_check.Byte -> Printf.sprintf "emo_vbyte(%s)" v
  | Emo_check.Pid -> Printf.sprintf "emo_box_pid(%s)" v
  | Emo_check.TcpConn -> Printf.sprintf "emo_box_tcp_conn(%s)" v
  | Emo_check.TcpListener -> Printf.sprintf "emo_box_tcp_listener(%s)" v
  | Emo_check.UdpSocket -> Printf.sprintf "emo_box_udp_socket(%s)" v
  | Emo_check.Void -> v
  | t ->
      refuse
        (Printf.sprintf "`%s` values in the dynamic world"
           (Emo_check.to_string t))

and unbox_code (v : string) (ty : Emo_check.t) : string =
  match ty with
  | Emo_check.Int64 -> Printf.sprintf "emo_unbox_i64(%s)" v
  | Emo_check.Float64 -> Printf.sprintf "emo_unbox_f64(%s)" v
  | Emo_check.Bool -> Printf.sprintf "emo_bool_of(%s)" v
  | Emo_check.Char -> Printf.sprintf "emo_char_of(%s)" v
  (* the one String crossing left: a borrow for the duration of the
     call whose parameter takes it (a POSIX path, a C string) *)
  | Emo_check.String -> Printf.sprintf "emo_str_of(%s)" v
  | Emo_check.Byte -> Printf.sprintf "emo_byte_of(%s)" v
  | Emo_check.Pid -> Printf.sprintf "emo_unbox_pid(%s)" v
  | Emo_check.TcpConn -> Printf.sprintf "emo_unbox_tcp_conn(%s)" v
  | Emo_check.TcpListener -> Printf.sprintf "emo_unbox_tcp_listener(%s)" v
  | Emo_check.UdpSocket -> Printf.sprintf "emo_unbox_udp_socket(%s)" v
  | Emo_check.Void -> v
  | t ->
      refuse
        (Printf.sprintf "`%s` out of the dynamic world" (Emo_check.to_string t))

(* e as a dynamic word: no conversion when it already is one; a boxed
   crossing births a cell, whose claim pools with the statement. *)
and as_dyn env (e : Emo_ir.expr) : string =
  let v = emit_expr env e in
  if is_dyn e.Emo_ir.ety then v
  else wrap_owned Emo_check.Unknown (box_code v e.Emo_ir.ety)

(* e as a native scalar of type ty — the crossing is checked at
   runtime. *)
and as_native env (e : Emo_ir.expr) (ty : Emo_check.t) : string =
  let v = emit_expr env e in
  if is_dyn e.Emo_ir.ety then unbox_code v ty else v

and c_name env name =
  match List.find_opt (fun (n, _, _) -> String.equal n name) env.scope with
  | Some (_, c, _) -> c
  | None -> refuse (Printf.sprintf "the variable `%s` here" name)

(* One `do f(a1, ..)` site: a static fiber wrapper converts the boxed
   arguments to f's parameters and calls it; the site spawns the fiber
   and yields the pid. *)
and emit_spawn_site env (func : string) (args : Emo_ir.expr list)
    (use_ty : Emo_check.t) : string =
  match Hashtbl.find_opt env.funsigs func with
  | None -> refuse (Printf.sprintf "the spawn target `%s`" func)
  | Some (fparams, fres) ->
      incr spawn_counter;
      let wrapper = Printf.sprintf "emo_spawn%d" !spawn_counter in
      let words = List.map (as_dyn env) args in
      let wenv = { env with buf = env.closures; fresh = 0 } in
      put wenv "static void %s(void) {\n" wrapper;
      put wenv "  emo_value *__args = emo_process_spawn_args();\n";
      put wenv "  (void)__args;\n";
      List.iteri
        (fun i (pname, ty) ->
          if not (is_dyn ty) then
            put wenv "  %s __a%d = %s;\n" (param_type ty) i
              (unbox_code
                 (native_param_c (Printf.sprintf "__args[%d]" i) pname ty)
                 ty))
        fparams;
      let call_args =
        List.mapi
          (fun i (_, ty) ->
            if is_dyn ty then Printf.sprintf "__args[%d]" i
            else Printf.sprintf "__a%d" i)
          fparams
      in
      let call =
        Printf.sprintf "%s(%s)" (c_ident func) (String.concat ", " call_args)
      in
      (* `do f(..)` discards the result — a dynamic result releases
         here, owned by nobody else *)
      if is_dyn fres then put wenv "  emo_release(%s);\n" call
      else put wenv "  (void)(%s);\n" call;
      put wenv "}\n\n";
      let pid_expr =
        Printf.sprintf "emo_spawn_process(%s, INT64_C(%d), (emo_value[]){%s})"
          wrapper (List.length words) (String.concat ", " words)
      in
      if is_dyn use_ty then
        wrap_owned use_ty (Printf.sprintf "emo_box_pid(%s)" pid_expr)
      else pid_expr

(* A first-struct block's spawn (`do blk(..)`): the closure value rides
   the spawn's arguments as word 0 — emo_spawn_process retains every
   word it hands the child — and the wrapper calls it with the rest.
   The block's answer is the child's own to discard. *)
and emit_spawn_closure_site env (f : Emo_ir.expr) (args : Emo_ir.expr list)
    (use_ty : Emo_check.t) : string =
  if List.length args > 4 then
    refuse "spawning a block with more than four arguments";
  incr spawn_counter;
  let wrapper = Printf.sprintf "emo_spawn%d" !spawn_counter in
  let words = as_dyn env f :: List.map (as_dyn env) args in
  let wenv = { env with buf = env.closures; fresh = 0 } in
  put wenv "static void %s(void) {\n" wrapper;
  put wenv "  emo_value *__args = emo_process_spawn_args();\n";
  let call =
    match List.length args with
    | 0 -> "emo_closure_call0(__args[0])"
    | 1 -> "emo_closure_call1(__args[0], __args[1])"
    | 2 -> "emo_closure_call2(__args[0], __args[1], __args[2])"
    | 3 -> "emo_closure_call3(__args[0], __args[1], __args[2], __args[3])"
    | _ ->
        "emo_closure_call4(__args[0], __args[1], __args[2], \
         __args[3],          __args[4])"
  in
  put wenv "  emo_release(%s);\n" call;
  put wenv "}\n\n";
  let pid_expr =
    Printf.sprintf "emo_spawn_process(%s, INT64_C(%d), (emo_value[]){%s})"
      wrapper (List.length words) (String.concat ", " words)
  in
  if is_dyn use_ty then
    wrap_owned use_ty (Printf.sprintf "emo_box_pid(%s)" pid_expr)
  else pid_expr

(* The runtime implementations (T23.10): files and TCP over the hosted OS.
   The TLS builtins ride their own gate (step 51): the arms below lower
   to the runtime's fenced TLS bodies, and the CLI defines EMO_HAS_TLS
   — with the TLS libraries — only when the reachability walk at the
   top of `emit` says the program genuinely reaches one of them. The
   Unix-domain sockets ride beside TCP; the net surface beyond that —
   UDP, DNS — compiles and fails at runtime, honestly. *)
and emit_runtime_impl env (use_ty : Emo_check.t) (name : string)
    (args : Emo_ir.expr list) : string =
  let arg n (ty : Emo_check.t) =
    match List.nth_opt args n with
    | Some a -> as_native env a ty
    | None -> refuse (Printf.sprintf "the runtime implementation `%s`" name)
  in
  match name with
  | "file_read" -> Printf.sprintf "emo_file_read(%s)" (arg 0 Emo_check.String)
  | "file_write" ->
      Printf.sprintf "emo_file_write(%s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.String)
  | "rand_bytes" -> Printf.sprintf "emo_rand_bytes(%s)" (arg 0 Emo_check.Int64)
  | "net_listen" ->
      Printf.sprintf "emo_net_listen(%s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.Int64)
  | "net_connect" ->
      Printf.sprintf "emo_net_connect(%s, %s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.Int64) (arg 2 Emo_check.Float64)
  | "net_env" -> Printf.sprintf "emo_net_env(%s)" (arg 0 Emo_check.String)
  (* ---- the Unix-domain socket tier: the same boxed-fd shape as TCP,
     the address family the only news. ---- *)
  | "net_listen_unix" ->
      Printf.sprintf "emo_net_listen_unix(%s)" (arg 0 Emo_check.String)
  | "net_connect_unix" ->
      Printf.sprintf "emo_net_connect_unix(%s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.Float64)
  (* ---- the fd passage and the shm tier (A18.7): the wire's fds out
     of band, the pool's create/size/paint. ---- *)
  | "net_sendmsg_fd" ->
      Printf.sprintf "emo_net_sendmsg_fd(%s, %s, %s)" (arg 0 Emo_check.TcpConn)
        (arg 1 Emo_check.String) (arg 2 Emo_check.Int64)
  | "net_recvmsg_fd" ->
      Printf.sprintf "emo_net_recvmsg_fd(%s, %s)" (arg 0 Emo_check.TcpConn)
        (arg 1 Emo_check.Int64)
  | "os_shm_open" ->
      Printf.sprintf "emo_os_shm_open(%s)" (arg 0 Emo_check.String)
  | "os_ftruncate" ->
      Printf.sprintf "emo_os_ftruncate(%s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.Int64)
  | "os_pwrite" ->
      Printf.sprintf "emo_os_pwrite(%s, %s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.String) (arg 2 Emo_check.Int64)
  | "os_sleep_ms" ->
      Printf.sprintf "emo_os_sleep_ms(%s)" (arg 0 Emo_check.Int64)
  (* ---- TLS (step 51): the gate arms. One C body serves both client
     names — the insecure variant is the whole path with verification
     off — and the runtime's `EMO_HAS_TLS` fence carries the real
     bodies. Whether the program links the TLS libraries is decided by
     the reachability walk at the top of `emit`, not here: a call in
     dead code compiles against the fence's refusal body and costs no
     linkage. ---- *)
  | "net_tls_connect" ->
      Printf.sprintf "emo_net_tls_connect(%s, %s, %s, 0)"
        (arg 0 Emo_check.String) (arg 1 Emo_check.Int64)
        (arg 2 Emo_check.Float64)
  | "net_tls_connect_insecure" ->
      Printf.sprintf "emo_net_tls_connect(%s, %s, %s, 1)"
        (arg 0 Emo_check.String) (arg 1 Emo_check.Int64)
        (arg 2 Emo_check.Float64)
  | "net_listen_tls" ->
      Printf.sprintf "emo_net_listen_tls(%s, %s, %s, %s)"
        (arg 0 Emo_check.String) (arg 1 Emo_check.Int64)
        (arg 2 Emo_check.String) (arg 3 Emo_check.String)
  | "net_tls_connect_with" ->
      Printf.sprintf "emo_net_tls_connect_with(%s, %s, %s, %s, %s, %s, %s, %s)"
        (arg 0 Emo_check.String) (arg 1 Emo_check.Int64)
        (arg 2 Emo_check.Float64) (arg 3 Emo_check.String)
        (arg 4 Emo_check.String) (arg 5 Emo_check.String)
        (arg 6 Emo_check.String) (arg 7 Emo_check.Bool)
  | "net_tls_wrap" ->
      Printf.sprintf "emo_net_tls_wrap(%s, %s, %s, %s, %s, %s)"
        (arg 0 Emo_check.TcpConn) (arg 1 Emo_check.String)
        (arg 2 Emo_check.String) (arg 3 Emo_check.String)
        (arg 4 Emo_check.String) (arg 5 Emo_check.Bool)
  | "net_listen_tls_with" ->
      Printf.sprintf "emo_net_listen_tls_with(%s, %s, %s, %s, %s, %s)"
        (arg 0 Emo_check.String) (arg 1 Emo_check.Int64)
        (arg 2 Emo_check.String) (arg 3 Emo_check.String)
        (arg 4 Emo_check.String) (arg 5 Emo_check.Bool)
  (* ---- the os module: synchronous POSIX syscalls ---- *)
  | "os_getpid" ->
      let v = Printf.sprintf "emo_os_getpid()" in
      if is_dyn use_ty then Printf.sprintf "emo_box_i64(%s)" v else v
  | "os_getppid" ->
      let v = Printf.sprintf "emo_os_getppid()" in
      if is_dyn use_ty then Printf.sprintf "emo_box_i64(%s)" v else v
  | "os_fork" -> Printf.sprintf "emo_os_fork()"
  | "os_waitpid" ->
      let v = Printf.sprintf "emo_os_waitpid(%s)" (arg 0 Emo_check.Int64) in
      v
  | "os_waitpid_nohang" ->
      let v =
        Printf.sprintf "emo_os_waitpid_nohang(%s)" (arg 0 Emo_check.Int64)
      in
      v
  | "os_tty_raw" ->
      let v = Printf.sprintf "emo_os_tty_raw(%s)" (arg 0 Emo_check.Int64) in
      v
  | "os_tty_restore" ->
      let v =
        Printf.sprintf "emo_os_tty_restore(%s, %s)" (arg 0 Emo_check.Int64)
          (as_dyn env (List.nth args 1))
      in
      v
  | "os_kill" ->
      let v =
        Printf.sprintf "emo_os_kill(%s, %s)" (arg 0 Emo_check.Int64)
          (arg 1 Emo_check.Int64)
      in
      v
  | "os_setpgid" ->
      let v =
        Printf.sprintf "emo_os_setpgid(%s, %s)" (arg 0 Emo_check.Int64)
          (arg 1 Emo_check.Int64)
      in
      v
  | "os_pipe" ->
      let v = Printf.sprintf "emo_os_pipe()" in
      v
  | "os_execv" ->
      let v =
        Printf.sprintf "emo_os_execv(%s, %s)" (arg 0 Emo_check.String)
          (as_dyn env (List.nth args 1))
      in
      v
  | "os__exit" ->
      Printf.sprintf "((void)emo_os__exit(%s), emo_vvoid())"
        (arg 0 Emo_check.Int64)
  | "os_open_read" ->
      Printf.sprintf "emo_os_open_read(%s)" (arg 0 Emo_check.String)
  | "os_open_write" ->
      Printf.sprintf "emo_os_open_write(%s)" (arg 0 Emo_check.String)
  | "os_open_append" ->
      Printf.sprintf "emo_os_open_append(%s)" (arg 0 Emo_check.String)
  | "os_lseek" ->
      Printf.sprintf "emo_os_lseek(%s, %s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.Int64) (arg 2 Emo_check.Int64)
  | "os_stat" -> Printf.sprintf "emo_os_stat(%s)" (arg 0 Emo_check.String)
  | "os_read" ->
      Printf.sprintf "emo_os_read(%s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.Int64)
  | "os_write" ->
      Printf.sprintf "emo_os_write(%s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.String)
  | "os_close" -> Printf.sprintf "emo_os_close(%s)" (arg 0 Emo_check.Int64)
  | "os_list_dir" ->
      let v = Printf.sprintf "emo_os_list_dir(%s)" (arg 0 Emo_check.String) in
      v
  | "os_mkdir" -> Printf.sprintf "emo_os_mkdir(%s)" (arg 0 Emo_check.String)
  | "os_rmdir" -> Printf.sprintf "emo_os_rmdir(%s)" (arg 0 Emo_check.String)
  | "os_unlink" -> Printf.sprintf "emo_os_unlink(%s)" (arg 0 Emo_check.String)
  | "os_rename" ->
      Printf.sprintf "emo_os_rename(%s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.String)
  | "os_getcwd" -> Printf.sprintf "emo_os_getcwd()" (* a cell *)
  | "os_chdir" -> Printf.sprintf "emo_os_chdir(%s)" (arg 0 Emo_check.String)
  | "os_dup2" ->
      Printf.sprintf "emo_os_dup2(%s, %s)" (arg 0 Emo_check.Int64)
        (arg 1 Emo_check.Int64)
  | "os_execvp" ->
      Printf.sprintf "emo_os_execvp(%s, %s)" (arg 0 Emo_check.String)
        (as_dyn env (List.nth args 1))
  | "os_isatty" ->
      let v = Printf.sprintf "emo_os_isatty(%s)" (arg 0 Emo_check.Int64) in
      if is_dyn use_ty then Printf.sprintf "emo_vbool(%s)" v else v
  | "os_argv" -> Printf.sprintf "emo_os_argv()" (* a cell *)
  | "os_getenv" -> Printf.sprintf "emo_os_getenv(%s)" (arg 0 Emo_check.String)
  | "os_setenv" ->
      Printf.sprintf "emo_os_setenv(%s, %s)" (arg 0 Emo_check.String)
        (arg 1 Emo_check.String)
  | "os_unsetenv" ->
      Printf.sprintf "emo_os_unsetenv(%s)" (arg 0 Emo_check.String)
  | "os_signal_ignore" ->
      Printf.sprintf "emo_os_signal_ignore(%s)" (arg 0 Emo_check.Int64)
  | "os_signal_default" ->
      Printf.sprintf "emo_os_signal_default(%s)" (arg 0 Emo_check.Int64)
  (* ---- the time package: the clock doors and the sleep park ---- *)
  | "time_now_ms" ->
      let v = Printf.sprintf "emo_time_now_ms()" in
      if is_dyn use_ty then Printf.sprintf "emo_box_i64(%s)" v else v
  | "time_mono_ns" ->
      let v = Printf.sprintf "emo_time_mono_ns()" in
      if is_dyn use_ty then Printf.sprintf "emo_box_i64(%s)" v else v
  | "time_sleep_ms" ->
      Printf.sprintf "((void)emo_time_sleep_ms(%s), emo_vvoid())"
        (arg 0 Emo_check.Int64)
  | other -> Printf.sprintf "emo_unsupported(\"%s\")" other

(* `printf` is the language's own: the format rides as a String, the data
   as its dynamic array — the runtime walks the elements against the
   conversions. *)
and emit_printf env (args : Emo_ir.expr list) : string =
  match args with
  | [ fmt; data ] ->
      Printf.sprintf "((void)emo_printf(%s, %s), emo_vvoid())"
        (as_native env fmt Emo_check.String)
        (as_dyn env data)
  | _ -> refuse "printf without (format, data)"

(* The language's own built-ins the c target has no lowering for: they
   compile and fail at runtime, like the net surface beyond T23.10. *)
and emit_builtin_unsupported (name : string) : string =
  Printf.sprintf "emo_unsupported(\"%s\")" name

and foreign_call env (use_ty : Emo_check.t) (f : Emo_ir.func)
    (args : Emo_ir.expr list) : string =
  let symbol = Option.get f.Emo_ir.fforeign in
  let arg_code =
    List.concat
      (List.map2
         (fun (arg : Emo_ir.expr) (_, ty) ->
           match ty with
           | Emo_check.InterfaceType iname ->
               (* the callback pair: the trampoline's function pointer,
                  then the receiver as the userdata word *)
               [
                 cb_name env iname;
                 Printf.sprintf "(void *)(%s)" (as_dyn env arg);
               ]
           | Emo_check.Bytes ->
               (* a borrowed view of the cell's inline bytes: {data, len},
                  valid for the call only (the shim must not retain it) *)
               [ Printf.sprintf "emo_bytes_view_build(%s)" (as_dyn env arg) ]
           | Emo_check.TupleType _ | Emo_check.StructType _ ->
               (* the struct, by value, flattened by the shape's build
                  converter — the argument expression stays one textual
                  occurrence *)
               [
                 Printf.sprintf "%s(%s)" (shape_build_name env ty)
                   (as_dyn env arg);
               ]
           | _ ->
               let v = as_native env arg ty in
               [
                 (if ty = Emo_check.String then
                    Printf.sprintf "emo_str_cstr(%s)" v
                  else v);
               ])
         args f.Emo_ir.fparams)
  in
  let call = Printf.sprintf "%s(%s)" symbol (String.concat ", " arg_code) in
  (* The boxed crossings here are births; the CALL SITES pool them (the
     expression case, the effect case), so this returns raw code. *)
  match f.Emo_ir.fresult with
  | Emo_check.TupleType _ ->
      (* the returned struct becomes the tuple word *)
      Printf.sprintf "%s(%s)" (shape_make_name env f.Emo_ir.fresult) call
  | Emo_check.Bytes ->
      (* the checker refuses this; the emitter keeps the same answer —
         ownership of a C buffer cannot cross here, so reads take an
         out-parameter *)
      refuse "a Bytes-typed foreign return (take an out-parameter)"
  | Emo_check.StructType _ ->
      (* the checker refuses a struct-shaped return; this is the
         emitter's own guard *)
      refuse "a struct-typed foreign return"
  | Emo_check.Void ->
      if is_dyn use_ty then
        Printf.sprintf "((void)(%s), emo_vvoid())" call
      else call
  | _ ->
      if f.Emo_ir.fresult = Emo_check.String then
        (* the C result is a char *: copy into a cell — every Emo
           String is a cell from here on *)
        if is_dyn use_ty then Printf.sprintf "emo_cell_from_cstr(%s)" call
        else refuse "a native String use of a foreign call"
      else if is_dyn use_ty then box_code call f.Emo_ir.fresult
      else call

and emit_expr env (e : Emo_ir.expr) : string =
  match e.Emo_ir.desc with
  | Const (Ast.L_int n) ->
      if n = Int64.min_int then "INT64_MIN"
      else if n < 0L then Printf.sprintf "(-(INT64_C(%Ld)))" (Int64.abs n)
      else Printf.sprintf "INT64_C(%Ld)" n
  | Const (Ast.L_bool b) -> if b then "true" else "false"
  | Const (Ast.L_float f) -> c_float f
  | Const (Ast.L_char c) -> Printf.sprintf "INT32_C(%d)" c
  | Const (Ast.L_byte n) -> Printf.sprintf "UINT8_C(%d)" n
  | Void_value -> "emo_vvoid()"
  (* a String literal is a cell whose claim pools with the statement;
     the bytes copy out of the static compound literal *)
  | Const (Ast.L_string s) ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_box_str(%s)" (c_str_literal s))
  | Var name -> (
      (* the binding's regime may differ from this use's type — a
         closure parameter or pattern binding is dynamic while its
         uses are typed *)
      match List.find_opt (fun (n, _, _) -> String.equal n name) env.scope with
      | Some (_, c, _) when List.mem name env.cells ->
          (* a captured var reads through its cell: the box holds the
             dynamic word, the read hands the caller its own claim, and
             the claim pools like every expression result *)
          let word =
            wrap_owned Emo_check.Unknown (Printf.sprintf "emo_box_read(%s)" c)
          in
          if is_dyn e.Emo_ir.ety then word else unbox_code word e.Emo_ir.ety
      | Some (_, c, ty) ->
          if ty = e.Emo_ir.ety then c
          else if is_dyn ty && is_dyn e.Emo_ir.ety then c
          else if is_dyn e.Emo_ir.ety then box_code c ty
          else unbox_code c e.Emo_ir.ety
      | None -> refuse (Printf.sprintf "the variable `%s` here" name))
  | Unary (op, x) -> emit_unary env e.Emo_ir.ety op x
  | Binary (op, l, r) -> emit_binary env e.Emo_ir.ety op l r
  | Cond { c; t; e = else_ } ->
      let cond = emit_expr env c in
      let cond =
        if is_dyn c.Emo_ir.ety then unbox_code cond Emo_check.Bool else cond
      in
      let a, b =
        if is_dyn e.Emo_ir.ety then (as_dyn env t, as_dyn env else_)
        else (as_native env t e.Emo_ir.ety, as_native env else_ e.Emo_ir.ety)
      in
      Printf.sprintf "(%s ? %s : %s)" cond a b
  | Interpolate parts -> (
      let rendered =
        List.map
          (fun (part : Emo_ir.expr) ->
            match part.Emo_ir.desc with
            | Const (Ast.L_string s) ->
                Printf.sprintf "emo_autorelease(emo_box_str(%s))"
                  (c_str_literal s)
            | _ -> to_str env part)
          parts
      in
      match rendered with
      | [] ->
          Printf.sprintf "emo_autorelease(emo_box_str(%s))" (c_str_literal "")
      | x :: rest ->
          (* C leaves call-argument order unspecified: sequence each part
             in its own binding so a later part's effects never run first *)
          let first = fresh_c env "__interp" in
          let decls = ref [ Printf.sprintf "emo_value %s = %s;" first x ] in
          let prev = ref first in
          List.iter
            (fun part ->
              let name = fresh_c env "__interp" in
              decls :=
                Printf.sprintf "emo_value %s = emo_cell_concat(%s, %s);" name
                  !prev part
                :: !decls;
              prev := name)
            rest;
          Printf.sprintf "({ %s %s; })"
            (String.concat " " (List.rev !decls))
            !prev)
  | Method { self_; name; args } ->
      (* The wrap lives inside emit_method: the runtime's dispatch
         boundaries pool their own handouts, and the textual births wrap
         where they are built — a method result is never pooled twice. *)
      emit_method env e.Emo_ir.ety self_ name args
  | Builtin { name = "self_pid"; args = [] } ->
      let v = "emo_process_self_pid()" in
      if is_dyn e.Emo_ir.ety then
        wrap_owned e.Emo_ir.ety (Printf.sprintf "emo_box_pid(%s)" v)
      else v
  | Builtin { name = "self_pid"; _ } -> refuse "self_pid with arguments"
  | Builtin { name = "halt"; _ } ->
      (* `return halt()` / `do halt()`: the process never resumes —
         the statement forms emit the call; an expression position
         (this arm) only arises through a value use, which refuses *)
      refuse "halt in a value position"
  | Builtin { name = "println"; args } -> println_code env args
  | Builtin { name = "printf"; args } -> emit_printf env args
  | Builtin { name = "fence"; _ } ->
      "((void)emo_atomic_fence(), emo_vvoid())"
  | Builtin { name; args } when gc_heap_door name -> (
      (* the GC heap's doors: the Int64 and Float64 lanes answer
         native, wrapped when the use site wants the dynamic word;
         the array doors answer the dynamic word itself *)
      let v = gc_door_call env name args in
      match gc_door_return name with
      | `Void -> Printf.sprintf "((void)(%s), emo_vvoid())" v
      | `Int64 ->
          if is_dyn e.Emo_ir.ety then
            wrap_owned e.Emo_ir.ety (Printf.sprintf "emo_box_i64(%s)" v)
          else v
      | `Float64 ->
          if is_dyn e.Emo_ir.ety then
            wrap_owned e.Emo_ir.ety (Printf.sprintf "emo_box_f64(%s)" v)
          else v
      | `Array -> if is_dyn e.Emo_ir.ety then wrap_owned e.Emo_ir.ety v else v)
  | Builtin { name; _ } -> emit_builtin_unsupported name
  | Runtime_impl { name; args } ->
      let v = emit_runtime_impl env e.Emo_ir.ety name args in
      if is_dyn e.Emo_ir.ety then wrap_owned e.Emo_ir.ety v else v
  | Call { func; args } -> (
      (* A foreign def calls its C symbol directly (T23.8). *)
      match Hashtbl.find_opt env.forfuncs func with
      | Some f ->
          let v = foreign_call env e.Emo_ir.ety f args in
          if is_dyn e.Emo_ir.ety then wrap_owned e.Emo_ir.ety v else v
      | None -> (
          (* The callee's declared regime governs: a cross-module call the
         checker types Unknown still returns the callee's native
         result, and the use site converts either way. *)
          match Hashtbl.find_opt env.funsigs func with
          | Some (param_types, fres) -> (
              match List.combine args param_types with
              | pairs ->
                  let arg_code =
                    List.map
                      (fun (arg, (_, pty)) ->
                        if is_dyn pty then as_dyn env arg
                        else as_native env arg pty)
                      pairs
                  in
                  let call =
                    Printf.sprintf "%s(%s)" (c_ident func)
                      (String.concat ", " arg_code)
                  in
                  let call =
                    (* a dynamic result lands in the pool; the use site
                       retains what it keeps *)
                    if is_dyn fres then wrap_owned fres call else call
                  in
                  if fres = e.Emo_ir.ety then call
                  else if is_dyn fres && is_dyn e.Emo_ir.ety then call
                  else if is_dyn e.Emo_ir.ety then box_code call fres
                  else unbox_code call e.Emo_ir.ety
              | exception Invalid_argument _ ->
                  (* arity mismatches are the checker's to refuse *)
                  let arg_code = List.map (emit_expr env) args in
                  Printf.sprintf "%s(%s)" (c_ident func)
                    (String.concat ", " arg_code))
          | None ->
              let arg_code = List.map (emit_expr env) args in
              Printf.sprintf "%s(%s)" (c_ident func)
                (String.concat ", " arg_code)))
  | Tuple es ->
      let elems = String.concat ", " (List.map (as_dyn env) es) in
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_tuple_new(INT64_C(%d), (emo_value[]){%s})"
           (List.length es) elems)
  | Array_lit es ->
      let elems = String.concat ", " (List.map (as_dyn env) es) in
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_array_new(INT64_C(%d), (emo_value[]){%s})"
           (List.length es) elems)
  | Map_lit pairs ->
      let elems = String.concat ", " (List.map (as_dyn env) pairs) in
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_map_new(INT64_C(%d), (emo_value[]){%s})"
           (List.length pairs) elems)
  | Index (base, idx) ->
      let v =
        Printf.sprintf "emo_index(%s, %s)" (as_dyn env base)
          (as_native env idx Emo_check.Int64)
      in
      if is_dyn e.Emo_ir.ety then v else unbox_code v e.Emo_ir.ety
  | Do_spawn { func; args } ->
      let use_ty = e.Emo_ir.ety in
      let pid_expr = emit_spawn_site env func args use_ty in
      pid_expr
  | Check_arg { arg; spec } -> check_param_c (emit_expr env arg) spec
  | Box_new arg ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_box_new(%s)" (as_dyn env arg))
  | Atomic_new arg ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_atomic_new(%s)" (as_dyn env arg))
  | Bytes_new n ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_bytes_new(%s)" (as_native env n Emo_check.Int64))
  | List_new arg ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_list_new(%s)" (as_dyn env arg))
  | Builder_new -> wrap_owned e.Emo_ir.ety "emo_builder_new()"
  | Make_enum { enum_name; member } ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_enum_new(%s, %s)" (c_string enum_name)
           (c_string member))
  | Type_ref name ->
      (* A type reference in value position — a bound enum or struct name,
         a `const sym = pkg.Symbol` seed: its qualified name, the same word
         every other target answers and the interpreter's type value. *)
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_box_str(%s)" (c_str_literal name))
  | Field_read { obj; name } when is_dyn obj.Emo_ir.ety ->
      (* a field read through the instance's vtable, which carries the
         field names: the slot holds a dynamic word whatever the
         field's static type, so a native use unboxes it here — the
         checker types the read from the struct's `init` *)
      let v =
        Printf.sprintf "emo_field_by_name(%s, %s)" (as_dyn env obj)
          (c_string name)
      in
      if is_dyn e.Emo_ir.ety then v else unbox_code v e.Emo_ir.ety
  | Field_read { obj; name } -> emit_field_read env e.Emo_ir.ety obj name
  | Call_value { f; args } ->
      (* the call hands back the block's __ret claim *)
      let v = closure_call env f args in
      if is_dyn e.Emo_ir.ety then wrap_owned e.Emo_ir.ety v
      else unbox_code (wrap_owned Emo_check.Unknown v) e.Emo_ir.ety
  | Closure { cparams; cbody } ->
      wrap_owned e.Emo_ir.ety (emit_closure env cparams cbody)
  | Global g ->
      (* A def used as a value: a capture-less closure over the def's
         dynamic thunk, which `emit_def_thunk` emits for every such
         name the program carries. *)
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_closure_new(&%s__dyn, INT64_C(0), NULL)"
           (c_ident g))
  | Emo_ir.Global_var g ->
      (* A module-level `var` read: a longer-lived slot, so the read
         retains one claim of the cell it owns and pools it. A
         dynamic-typed read passes the cell; a native-typed read
         unboxes it. *)
      let cell = Printf.sprintf "emo_retain(%s)" (c_ident g) in
      if is_dyn e.Emo_ir.ety then wrap_owned e.Emo_ir.ety cell
      else unbox_code (wrap_owned Emo_check.Unknown cell) e.Emo_ir.ety
  | Spawn_value { f; args } -> emit_spawn_closure_site env f args e.Emo_ir.ety
  | Make_exception { message; data = None } ->
      (* make_exception passes the message's claim through unchanged, and
         the message's own emission already pools it — no second pooling
         here, or the raise's pool releases the same cell twice (the
         spawned-child raise died in the freed cell's refcount read) *)
      Printf.sprintf "emo_make_exception(%s)" (to_str env message)
  | Make_exception { message; data = Some d } ->
      (* the data variant births a fresh rendered string only when data is
         non-empty; emo_make_exception_data pools that birth itself *)
      Printf.sprintf "emo_make_exception_data(%s, %s)" (to_str env message)
        (as_dyn env d)

(* One value as a String CELL — what an interpolation part and a
   scalar to_string() lower to. Dynamic values render through the
   runtime's kind dispatch (the memstream transient dies inside); the
   scalars render off the stack. *)
and to_str env (e : Emo_ir.expr) : string =
  (* the String case passes the word through: it is either a borrow (a
     slot read) or a birth already pooled where it was built. Every
     other case builds a cell right here, and the claim pools. *)
  let v = emit_expr env e in
  match e.Emo_ir.ety with
  | Emo_check.String -> v
  | Emo_check.Int64 -> Printf.sprintf "emo_cell_from_i64(%s)" v
  | Emo_check.Float64 -> Printf.sprintf "emo_cell_from_f64(%s)" v
  | Emo_check.Bool ->
      wrap_owned e.Emo_ir.ety
        (Printf.sprintf "emo_box_str(emo_str_from_bool(%s))" v)
  | Emo_check.Char -> Printf.sprintf "emo_cell_from_char(%s)" v
  | Emo_check.Pid -> Printf.sprintf "emo_cell_from_pid(%s)" v
  | Emo_check.TcpConn ->
      Printf.sprintf "emo_cell_from_handle(%s, EMO_TCP_CONN)" v
  | Emo_check.TcpListener ->
      Printf.sprintf "emo_cell_from_handle(%s, EMO_TCP_LISTENER)" v
  | Emo_check.UdpSocket ->
      Printf.sprintf "emo_cell_from_handle(%s, EMO_UDP_SOCKET)" v
  | t when is_dyn t -> Printf.sprintf "emo_to_string_cell(%s)" v
  | t ->
      refuse (Printf.sprintf "`%s` values in a string" (Emo_check.to_string t))

(* The supported methods of the dynamic world: Box's read/replace,
   sequence length, and the scalar to_string. Instances arrive with
   T23.5. *)
(* The Bytes accessors return native int64_t; a dynamic use site
   takes the boxed form. *)
and box_int env (result_ty : Emo_check.t) (v : string) : string =
  if is_dyn result_ty then
    wrap_owned result_ty (Printf.sprintf "emo_box_i64(%s)" v)
  else v

and emit_method env (result_ty : Emo_check.t) (self_ : Emo_ir.expr)
    (name : string) (args : Emo_ir.expr list) : string =
  let finish_claim v =
    (* a static handout (Map get/set, Box read, a List pop) hands the
       caller a claim: pool it for a dynamic use, pool-then-unbox for a
       native one (the pool claim dies with the statement; the unboxed
       native owns itself — a String copies out) *)
    if result_ty = Emo_check.Void || is_dyn result_ty then
      wrap_owned result_ty v
    else unbox_code (wrap_owned Emo_check.Unknown v) result_ty
  in
  let arity = List.length args in
  (* The type-level methods (`Byte.from_int64`, `Float64.from_bits`)
     arrive with a Type_ref receiver. *)
  match self_.Emo_ir.desc with
  | Emo_ir.Type_ref t -> (
      (* the checker types the constructor's result (2026-11-24); a
         dynamic use site materializes the Byte immediate *)
      match (t, name, args) with
      | "Byte", "from_int64", [ x ] ->
          (* the checked constructor: the runtime range-checks and
             answers the interpreter's E3004, where the old `(uint8_t)
             (x & 255)` narrowed silently — the one path left masking
             after the interpreter and riscv64 went loud *)
          let v =
            Printf.sprintf "(uint8_t)emo_byte_from_int64((int64_t)(%s))"
              (as_native env x Emo_check.Int64)
          in
          if is_dyn result_ty then
            wrap_owned result_ty (Printf.sprintf "emo_vbyte(%s)" v)
          else v
      | "Float64", "from_bits", [ x ] ->
          let v =
            Printf.sprintf "emo_f64_from_bits(%s)"
              (as_native env x Emo_check.Int64)
          in
          if is_dyn result_ty then
            wrap_owned result_ty (box_code v Emo_check.Float64)
          else v
      | _ -> refuse (Printf.sprintf "the type-level method `%s.%s`" t name))
  | _ -> (
      match (name, args) with
      | "to_string", [] when self_.Emo_ir.ety = Emo_check.Bytes ->
          wrap_owned result_ty
            (Printf.sprintf "emo_to_string_cell(%s)" (as_dyn env self_))
      | "to_string", []
        when self_.Emo_ir.ety <> Emo_check.Unknown
             &&
             match self_.Emo_ir.ety with
             | Emo_check.StructType _ | Emo_check.InterfaceType _ -> false
             | _ -> true ->
          (* Instances keep out of the builtin conversion: the struct's
             own `to_string` answers first (the interpreter's rule), the
             conversion only when no method carries the name. to_str
             self-regulates: its scalar builders pool their own births,
             and its String pass-through is a borrow or an
             already-pooled word. *)
          to_str env self_
      | "read", []
        when match self_.Emo_ir.ety with
             | Emo_check.BoxType _ -> true
             | _ -> false ->
          finish_claim (Printf.sprintf "emo_box_read(%s)" (as_dyn env self_))
      | "replace", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.BoxType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_box_replace(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      (* The Atomic cell: Box's synchronized sibling — every access
         through the runtime's __atomic helpers, sequential consistency. *)
      | "load", []
        when match self_.Emo_ir.ety with
             | Emo_check.AtomicType _ -> true
             | _ -> false ->
          finish_claim (Printf.sprintf "emo_atomic_load(%s)" (as_dyn env self_))
      | "store", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.AtomicType _ -> true
             | _ -> false ->
          Printf.sprintf "((void)emo_atomic_store(%s, %s), emo_vvoid())"
            (as_dyn env self_) (as_dyn env v)
      | "exchange", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.AtomicType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_atomic_exchange(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      | "compare_exchange", [ expected; fresh ]
        when match self_.Emo_ir.ety with
             | Emo_check.AtomicType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_atomic_compare_exchange(%s, %s, %s)"
               (as_dyn env self_) (as_dyn env expected) (as_dyn env fresh))
      | ( (("fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or" | "fetch_xor")
           as mname),
          [ v ] )
        when match self_.Emo_ir.ety with
             | Emo_check.AtomicType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_atomic_%s(%s, %s)" mname (as_dyn env self_)
               (as_dyn env v))
      (* The List deque: O(1) push and pop at both ends. Push returns the
         list itself; pop yields the element (a static element type
         crosses the regime boundary through finish). *)
      | "push_front", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.ListType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_list_push_front(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      | "push_back", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.ListType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_list_push_back(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      | "pop_front", []
        when match self_.Emo_ir.ety with
             | Emo_check.ListType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_list_pop_front(%s)" (as_dyn env self_))
      | "pop_back", []
        when match self_.Emo_ir.ety with
             | Emo_check.ListType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_list_pop_back(%s)" (as_dyn env self_))
      | "to_array", []
        when match self_.Emo_ir.ety with
             | Emo_check.ListType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_list_to_array(%s)" (as_dyn env self_))
      (* The ArrayBuilder: push and pop-free reads over a doubling
         buffer. Push hands back the builder itself, so it answers in the
         dynamic world like its receiver; get yields the element (a
         static element type crosses the boundary through finish). *)
      | "push", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.BuilderType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_builder_push(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      | "get", [ i ]
        when match self_.Emo_ir.ety with
             | Emo_check.BuilderType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_builder_get(%s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64))
      | "to_array", []
        when match self_.Emo_ir.ety with
             | Emo_check.BuilderType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_builder_to_array(%s)" (as_dyn env self_))
      | "length", [] when self_.Emo_ir.ety = Emo_check.Bytes ->
          Printf.sprintf "emo_bytes_length(%s)" (as_dyn env self_)
      | "length", []
        when match self_.Emo_ir.ety with
             | Emo_check.ArrayType _ | Emo_check.TupleType _
             | Emo_check.ListType _ | Emo_check.BuilderType _ ->
                 true
             | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_length(%s)" (as_dyn env self_))
      | "append", [ v ]
        when match self_.Emo_ir.ety with
             | Emo_check.ArrayType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_array_append(%s, %s)" (as_dyn env self_)
               (as_dyn env v))
      | "sort", []
        when match self_.Emo_ir.ety with
             | Emo_check.ArrayType elem -> (
                 match elem with
                 | Emo_check.Int64 | Emo_check.Float64 | Emo_check.String
                 | Emo_check.Byte | Emo_check.Char | Emo_check.Bool ->
                     true
                 | _ -> false)
             | _ -> false ->
          (* the element type picks the compare mode the runtime
             dispatches on; the checker has already refused the rest *)
          let mode =
            match self_.Emo_ir.ety with
            | Emo_check.ArrayType Emo_check.Float64 -> 1
            | Emo_check.ArrayType Emo_check.String -> 2
            | Emo_check.ArrayType Emo_check.Byte -> 3
            | Emo_check.ArrayType Emo_check.Char -> 4
            | Emo_check.ArrayType Emo_check.Bool -> 5
            | _ -> 0
          in
          finish_claim
            (Printf.sprintf "emo_array_sort(%s, INT64_C(%d))" (as_dyn env self_)
               mode)
      (* The map's methods: the receiver's MapType keys the arm, and the
         runtime dispatches by kind — an Unknown receiver's `get` stays
         the Bytes accessor. *)
      | "get", [ k ]
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_map_get(%s, %s)" (as_dyn env self_)
               (as_dyn env k))
      | "set", [ k; v ]
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_map_set(%s, %s, %s)" (as_dyn env self_)
               (as_dyn env k) (as_dyn env v))
      | "has", [ k ]
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          (* emo_map_has answers a C bool: box it for a dynamic use
             site, pass it through a native one *)
          let v =
            Printf.sprintf "emo_map_has(%s, %s)" (as_dyn env self_)
              (as_dyn env k)
          in
          if is_dyn result_ty then Printf.sprintf "emo_vbool(%s)" v else v
      | "remove", [ k ]
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          finish_claim
            (Printf.sprintf "emo_map_remove(%s, %s)" (as_dyn env self_)
               (as_dyn env k))
      | "length", []
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_map_length(%s)" (as_dyn env self_))
      | "keys", []
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          finish_claim (Printf.sprintf "emo_map_keys(%s)" (as_dyn env self_))
      | "values", []
        when match self_.Emo_ir.ety with
             | Emo_check.MapType _ -> true
             | _ -> false ->
          finish_claim (Printf.sprintf "emo_map_values(%s)" (as_dyn env self_))
      (* The systems layer: Bytes accessors, conversions, and bit-casts.
     The type-level methods (`Byte.from_int64`, `Float64.from_bits`)
     arrive with a Type_ref receiver. *)
      | "get", [ i ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_get(%s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64))
      | "set", [ i; v ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_set(%s, %s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64)
               (as_native env v Emo_check.Int64))
      | "get_u16_le", [ i ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_get_u16_le(%s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64))
      | "get_u32_le", [ i ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_get_u32_le(%s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64))
      | "get_u64_le", [ i ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_get_u64_le(%s, %s)" (as_dyn env self_)
               (as_native env i Emo_check.Int64))
      | "set_u16_le", [ i; v ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_set_u16_le(%s, %s, %s)"
               (as_dyn env self_)
               (as_native env i Emo_check.Int64)
               (as_native env v Emo_check.Int64))
      | "set_u32_le", [ i; v ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_set_u32_le(%s, %s, %s)"
               (as_dyn env self_)
               (as_native env i Emo_check.Int64)
               (as_native env v Emo_check.Int64))
      | "set_u64_le", [ i; v ]
        when match self_.Emo_ir.ety with Emo_check.Bytes -> true | _ -> false ->
          box_int env result_ty
            (Printf.sprintf "emo_bytes_set_u64_le(%s, %s, %s)"
               (as_dyn env self_)
               (as_native env i Emo_check.Int64)
               (as_native env v Emo_check.Int64))
      | "to_hex", [] when self_.Emo_ir.ety = Emo_check.Bytes ->
          finish_claim
            (Printf.sprintf "emo_bytes_to_hex(%s)" (as_dyn env self_))
      | "to_bytes", [] when self_.Emo_ir.ety = Emo_check.String ->
          wrap_owned result_ty
            (Printf.sprintf "emo_bytes_of_str(%s)" (emit_expr env self_))
      | (("sqrt" | "floor" | "ceil" | "trunc") as mname), []
        when self_.Emo_ir.ety = Emo_check.Float64 ->
          let v =
            Printf.sprintf "emo_f64_%s(%s)" mname
              (as_native env self_ Emo_check.Float64)
          in
          if is_dyn result_ty then
            wrap_owned result_ty (box_code v Emo_check.Float64)
          else v
      | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Float64 ->
          box_int env result_ty
            (Printf.sprintf "((int64_t)(%s))"
               (as_native env self_ Emo_check.Float64))
      | "to_float64", [] when self_.Emo_ir.ety = Emo_check.Int64 ->
          let v =
            Printf.sprintf "((double)(%s))"
              (as_native env self_ Emo_check.Int64)
          in
          if is_dyn result_ty then
            wrap_owned result_ty (box_code v Emo_check.Float64)
          else v
      | "to_bits", [] when self_.Emo_ir.ety = Emo_check.Float64 ->
          Printf.sprintf "emo_f64_bits(%s)" (emit_expr env self_)
      | "to_byte", [] when self_.Emo_ir.ety = Emo_check.Int64 ->
          Printf.sprintf "(uint8_t)((%s) & 255)" (emit_expr env self_)
      | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Byte ->
          Printf.sprintf "((int64_t)(%s))" (emit_expr env self_)
      | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Char ->
          box_int env result_ty
            (Printf.sprintf "((int64_t)(%s))"
               (as_native env self_ Emo_check.Char))
      | "is", [ { Emo_ir.desc = Type_ref target; _ } ] -> (
          (* A builtin kind target answers by the receiver's own kind —
             the same rule the interpreter's runtime_is rides. Socket
             handles box under their own socket kinds, so a gradual
             receiver answers through emo_is_builtin like any other
             cell; a statically-typed socket still folds without a
             probe. Void a result type has no cell kind, so its test
             folds to the static answer — the receiver still evaluated
             exactly once. *)
          let fold =
            match self_.Emo_ir.ety with
            | Emo_check.TcpConn -> Some "TcpConn"
            | Emo_check.TcpListener -> Some "TcpListener"
            | Emo_check.UdpSocket -> Some "UdpSocket"
            | _ -> None
          in
          if Emo_support.builtin_value_kind target then
            match fold with
            | Some kind ->
                Printf.sprintf "((void)(%s), %d)" (emit_expr env self_)
                  (if String.equal kind target then 1 else 0)
            | None ->
                Printf.sprintf "emo_is_builtin(%s, %s)" (as_dyn env self_)
                  (c_string target)
          else
            (* a struct target compares vtable identity; an interface target
               matches the shape *)
            match Hashtbl.find_opt env.structs target with
            | Some c ->
                Printf.sprintf "emo_is_struct(%s, &vt_%s)" (as_dyn env self_)
                  c.Emo_ir.cname
            | None -> (
                match Hashtbl.find_opt env.ifaces target with
                | Some _ ->
                    Printf.sprintf "emo_is_iface(%s, &iface_%s)"
                      (as_dyn env self_) (c_ident target)
                | None ->
                    refuse (Printf.sprintf "`is(%s)`" target)
                    (* Native handles: TCP endpoints and listeners are fds; the methods
     translate 1:1 onto the runtime's calls. *)
                ))
      | _, _
        when match self_.Emo_ir.ety with
             | Emo_check.TcpConn | Emo_check.TcpListener | Emo_check.UdpSocket
               ->
                 true
             | _ -> false -> (
          let recv = emit_expr env self_ in
          (* The tuple-shaped calls (the data-driven failures) answer
             (R.ok, v) / (R.error, reason) directly — already dynamic
             values, no boxing at any use site; the native-returning
             helpers state their type so a dynamic use site takes the
             boxed form. *)
          let ret (t : Emo_check.t) (v : string) : string =
            if is_dyn result_ty then wrap_owned result_ty (box_code v t) else v
          in
          let tup v = if is_dyn result_ty then wrap_owned result_ty v else v in
          match (name, args) with
          | "accept", [] -> tup (Printf.sprintf "emo_net_accept(%s)" recv)
          | "port", [] ->
              ret Emo_check.Int64 (Printf.sprintf "emo_net_port(%s)" recv)
          | "read_line", [] -> tup (Printf.sprintf "emo_net_read_line(%s)" recv)
          | "read_exactly", [ n ] ->
              tup
                (Printf.sprintf "emo_net_read_exactly(%s, %s)" recv
                   (as_native env n Emo_check.Int64))
          | "read_all", [] -> tup (Printf.sprintf "emo_net_read_all(%s)" recv)
          | "write", [ data ] ->
              tup
                (Printf.sprintf "emo_net_write(%s, %s)" recv
                   (as_native env data Emo_check.String))
          | "close", [] ->
              let kind =
                match self_.Emo_ir.ety with
                | Emo_check.TcpConn -> "EMO_TCP_CONN"
                | Emo_check.TcpListener -> "EMO_TCP_LISTENER"
                | _ -> "EMO_UDP_SOCKET"
              in
              tup (Printf.sprintf "emo_net_close(%s, %s)" recv kind)
          | "set_timeout", [ t ] ->
              ret self_.Emo_ir.ety
                (Printf.sprintf "emo_net_set_timeout(%s, %s)" recv
                   (as_native env t Emo_check.Float64))
          | _ -> refuse (Printf.sprintf "this method on a socket handle"))
      | _, _ when self_.Emo_ir.ety = Emo_check.String -> (
          (* The interpreter's String method set over a cell receiver:
             the builders answer cells, the searches borrow. *)
          let recv = as_dyn env self_ in
          match (name, args) with
          | "substring", [ start; len ] ->
              Printf.sprintf "emo_cell_substring(%s, %s, %s)" recv
                (as_native env start Emo_check.Int64)
                (as_native env len Emo_check.Int64)
          | "index_of", [ needle ] ->
              box_int env result_ty
                (Printf.sprintf
                   "emo_str_index_of(emo_str_of(%s), emo_str_of(%s))" recv
                   (as_dyn env needle))
          | "starts_with?", [ prefix ] ->
              let v =
                Printf.sprintf
                  "emo_str_starts_with(emo_str_of(%s), emo_str_of(%s))" recv
                  (as_dyn env prefix)
              in
              if is_dyn result_ty then
                wrap_owned result_ty (Printf.sprintf "emo_vbool(%s)" v)
              else v
          | "ends_with?", [ suffix ] ->
              let v =
                Printf.sprintf
                  "emo_str_ends_with(emo_str_of(%s), emo_str_of(%s))" recv
                  (as_dyn env suffix)
              in
              if is_dyn result_ty then
                wrap_owned result_ty (Printf.sprintf "emo_vbool(%s)" v)
              else v
          | "contains?", [ str ] ->
              let v =
                Printf.sprintf
                  "emo_str_contains(emo_str_of(%s), emo_str_of(%s))" recv
                  (as_dyn env str)
              in
              if is_dyn result_ty then
                wrap_owned result_ty (Printf.sprintf "emo_vbool(%s)" v)
              else v
          | "lower", [] -> Printf.sprintf "emo_cell_lower(%s)" recv
          | "upper", [] -> Printf.sprintf "emo_cell_upper(%s)" recv
          | "trim", [] -> Printf.sprintf "emo_cell_trim(%s)" recv
          | "to_int64", [] ->
              box_int env result_ty
                (Printf.sprintf "emo_str_to_int64(emo_str_of(%s))" recv)
          | "to_float64", [] ->
              let v =
                Printf.sprintf "emo_str_to_float64(emo_str_of(%s))" recv
              in
              if is_dyn result_ty then
                wrap_owned result_ty (box_code v Emo_check.Float64)
              else v
          | "length", [] ->
              box_int env result_ty
                (Printf.sprintf "emo_str_length(emo_str_of(%s))" recv)
          | "split", [ sep ] ->
              Printf.sprintf "emo_cell_split(%s, %s)" recv (as_dyn env sep)
          | "replace", [ needle; replacement ] ->
              Printf.sprintf "emo_cell_replace(%s, %s, %s)" recv
                (as_dyn env needle) (as_dyn env replacement)
          | "chars", [] -> Printf.sprintf "emo_cell_chars(%s)" recv
          | _ -> refuse (Printf.sprintf "the String method `%s`" name))
      | _, _
        when match self_.Emo_ir.ety with
             | Emo_check.Unknown | Emo_check.Void when is_dyn result_ty || true
               ->
                 true
             | _ -> false ->
          (* An Unknown receiver: the checker loses the static type at
             cross-module calls, so the value could be an instance of
             any struct, a String, a socket fd, or a List. The runtime
             dispatches once — an instance answers through its vtable
             (these names may be that very method), a non-instance
             through the builtin that owns the name — so the receiver
             expression is emitted exactly once and the result arrives
             boxed for [finish] to unbox. *)
          let recv_dyn = as_dyn env self_ in
          let dyn_args =
            if args = [] then "NULL"
            else
              Printf.sprintf "(emo_value[]){%s}"
                (String.concat ", " (List.map (as_dyn env) args))
          in
          finish_claim
            (Printf.sprintf "emo_dynamic_builtin(%s, %s, INT64_C(%d), %s)"
               recv_dyn (c_string name) (List.length args) dyn_args)
      | _ when is_dyn self_.Emo_ir.ety -> (
          (* an instance method: direct on a struct-typed receiver, through
         the vtable's thunk otherwise (interfaces, Unknown) *)
          match self_.Emo_ir.ety with
          | Emo_check.StructType (display, _)
          | Emo_check.ClassType (display, _) -> (
              match Hashtbl.find_opt env.structs display with
              | Some c -> (
                  (* The IR carries the plain mangled name; the C
                     declaration and the call both go through `c_ident`,
                     so a def named `goto` declares as `...__goto_c`.
                     The lookup accepts both spellings and the call
                     names itself off the matched method, the same way
                     the declaration did. *)
                  let mangled = c.Emo_ir.cname ^ "__" ^ c_ident name in
                  let plain = c.Emo_ir.cname ^ "__" ^ name in
                  match
                    List.find_opt
                      (fun (m : Emo_ir.func) ->
                        (String.equal m.Emo_ir.fname mangled
                        || String.equal m.Emo_ir.fname plain)
                        && List.length m.Emo_ir.fparams - 1 = arity)
                      c.Emo_ir.cmethods
                  with
                  | Some m ->
                      let self_code = as_dyn env self_ in
                      let arg_code =
                        List.map2
                          (fun (arg : Emo_ir.expr) (_, ty) ->
                            if is_dyn ty then as_dyn env arg
                            else as_native env arg ty)
                          args (List.tl m.Emo_ir.fparams)
                      in
                      let v =
                        Printf.sprintf "%s(%s%s)" (c_ident m.Emo_ir.fname)
                          self_code
                          (if arg_code = [] then ""
                           else ", " ^ String.concat ", " arg_code)
                      in
                      if is_dyn result_ty = is_dyn m.Emo_ir.fresult then
                        if is_dyn result_ty then wrap_owned result_ty v else v
                      else if is_dyn result_ty then
                        wrap_owned result_ty (box_code v m.Emo_ir.fresult)
                      else unbox_code (wrap_owned m.Emo_ir.fresult v) result_ty
                  | None when String.equal name "to_string" ->
                      (* the builtin conversion answers when the struct
                         carries no method of the name *)
                      wrap_owned result_ty
                        (Printf.sprintf "emo_to_string_cell(%s)"
                           (as_dyn env self_))
                  | None ->
                      refuse
                        (Printf.sprintf "the method `%s` on `%s`" name display))
              | None -> refuse (Printf.sprintf "the struct `%s`" display))
          | _ ->
              (* the Renderer contract's line/text carry seven arguments *)
              if arity > 8 then
                refuse "method calls with more than eight arguments";
              let arg_code = String.concat ", " (List.map (as_dyn env) args) in
              let v =
                Printf.sprintf "emo_send(%s, %s, INT64_C(%d), %s)"
                  (as_dyn env self_) (c_string name) arity
                  (if args = [] then "NULL"
                   else Printf.sprintf "(emo_value[]){%s}" arg_code)
              in
              finish_claim v)
      | _ -> refuse "method calls")

(* The struct a field access resolves against: the receiver's static
   type when it names a struct, otherwise the method being emitted
   (`self` is Unknown inside method bodies). *)
and field_struct env (obj : Emo_ir.expr) : string =
  match obj.Emo_ir.ety with
  | Emo_check.StructType (display, _) | Emo_check.ClassType (display, _) -> (
      match Hashtbl.find_opt env.structs display with
      | Some c -> c.Emo_ir.cname
      | None -> refuse (Printf.sprintf "the struct `%s`" display))
  | _ -> (
      match env.fstruct with
      | Some c -> c
      | None -> refuse "field access outside a struct")

and field_index_opt env (obj : Emo_ir.expr) (name : string) : int option =
  let cname_opt =
    match obj.Emo_ir.ety with
    | Emo_check.StructType (display, _) | Emo_check.ClassType (display, _) -> (
        match Hashtbl.find_opt env.structs display with
        | Some c -> Some c.Emo_ir.cname
        | None -> None)
    | _ -> env.fstruct
  in
  match cname_opt with
  | None -> None
  | Some cname -> (
      match Hashtbl.find_opt env.fields cname with
      | None -> None
      | Some fields ->
          List.find_index (fun f -> String.equal f name) fields)

and field_index env (obj : Emo_ir.expr) (name : string) : int =
  let cname = field_struct env obj in
  let fields =
    match Hashtbl.find_opt env.fields cname with
    | Some fs -> fs
    | None -> refuse (Printf.sprintf "fields of `%s`" cname)
  in
  match List.find_index (fun f -> String.equal f name) fields with
  | Some i -> i
  | None -> refuse (Printf.sprintf "the field `%s`" name)

and emit_field_read env (result_ty : Emo_check.t) (obj : Emo_ir.expr)
    (name : string) : string =
  let inst = emit_expr env obj in
  let idx = field_index env obj name in
  let v = Printf.sprintf "emo_instance_field(%s, INT64_C(%d))" inst idx in
  if is_dyn result_ty then v else unbox_code v result_ty

(* A closure call: the canonical dynamic convention, arity known at
   the call site. *)
and closure_call env (f : Emo_ir.expr) (args : Emo_ir.expr list) : string =
  let arity = List.length args in
  if arity > 4 then refuse "calls of blocks with more than four arguments";
  Printf.sprintf "emo_closure_call%d(%s%s)" arity (as_dyn env f)
    (if args = [] then ""
     else ", " ^ String.concat ", " (List.map (as_dyn env) args))

(* The variables a closure body captures: names it references, minus
   the ones it binds itself, taken from the creation scope in scope
   order (stable capture indices). Nested closures are walked into —
   their free references are this closure's captures too. The second
   answer is the closure's own parameters the body reads: the others
   take no local, since one nobody reads is a -Wall warning (a
   parameter is a const, so it is only ever read). *)
and closure_free env (cparams : (string * Emo_check.t) list)
    (body : Emo_ir.stmt list) :
    (string * string * Emo_check.t) list * string list =
  let free, reads = closure_free_names cparams body in
  ( List.filter (fun (n, _, _) -> List.mem n free) env.scope,
    List.filter_map
      (fun (n, _) -> if List.mem n reads then Some n else None)
      cparams )

(* The free names of one closure body: everything it references but
   does not bind itself, in reference order. An assignment's target is
   a reference like a read: the closure's write lands in the defining
   scope's binding (a cell), it binds nothing. The second answer is
   every name the walk saw, bound or free: the parameters a body reads
   are its reads that name a parameter. *)
and closure_free_names (cparams : (string * Emo_check.t) list)
    (body : Emo_ir.stmt list) : string list * string list =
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
    | Builder_new -> ()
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
    | Make_enum _ | Void_value -> ()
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
            pattern_bound_names b.Emo_ir.pattern bound;
            List.iter st b.Emo_ir.body)
          branches
    | Receive _ -> ()
    (* The send's own operands are the closure's captures: a block whose
       only use of an outer binding is the pid it sends to — the
       heartbeat's `owner <- (...)` — still captures it, so the capture
       walk cannot stop at the statement. The raised value is the same
       shape: a block may raise what it captured. *)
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
    | Check_params _ -> ()
    | Break | Continue -> ()
  in
  List.iter st body;
  let names = ref [] in
  List.iter
    (fun n ->
      if (not (List.mem n !bound)) && not (List.mem n !names) then
        names := n :: !names)
    !referenced;
  (!names, !referenced)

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
        let free, _ = closure_free_names cparams cbody in
        List.iter add free;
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
    | Check_params _ -> ()
    | Break | Continue -> ()
  in
  List.iter st body;
  !acc

and pattern_bound_names (p : Ast.pattern) (bound : string list ref) : unit =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> bound := n :: !bound
  | Ast.Tuple_pattern ps ->
      List.iter (fun sub -> pattern_bound_names sub bound) ps
  | _ -> ()

(* One closure: a hoisted static function in the canonical dynamic
   convention (the closure word plus args as dynamic words), with the
   captured variables loaded from the cell at entry. Returns the
   creation expression. *)
and emit_closure env (cparams : (string * Emo_check.t) list)
    (body : Emo_ir.stmt list) : string =
  incr closure_counter;
  let name = Printf.sprintf "emo__closure%d" !closure_counter in
  let caps, used = closure_free env cparams body in
  (* the captures that are cells: the defining scope's `var`s a closure
     captured live — the box itself rides in the capture array *)
  let cap_cells =
    List.map
      (fun (n, _, _) -> n)
      (List.filter (fun (n, _, _) -> List.mem n env.cells) caps)
  in
  let param_scope =
    List.mapi
      (fun i (n, _) ->
        let c =
          if List.mem n used then c_ident n else Printf.sprintf "__args[%d]" i
        in
        (n, c, Emo_check.Unknown))
      cparams
  in
  let cap_scope = List.map (fun (n, c, ty) -> (n, c, ty)) caps in
  (* The closure's text lands in its own buffer and joins the hoisted
     run whole: a nested closure's definition writes straight to the
     shared run mid-body, and a definition that landed inside this
     one's braces would be C-invalid. Forward declarations make the
     join order free. *)
  let closure_buf = Buffer.create 256 in
  let env =
    {
      env with
      buf = closure_buf;
      fresh = 0;
      fname = name;
      fresult = Emo_check.Unknown;
      fstruct = None;
      tail_rebinds = [];
      in_main = false;
      owned = [];
      loops = [];
      hoist = [];
      hoist_on = false;
      cells = cap_cells;
      captured = captured_names body;
    }
  in
  put env "static emo_value %s(emo_value __cl, const emo_value *__args) {\n"
    name;
  put env "  (void)__cl;\n  (void)__args;\n  emo_pool_enter();\n";
  List.iteri
    (fun i (n, _, _) ->
      if List.mem n used then
        put env "  emo_value %s = __args[%d];\n" (c_ident n) i)
    param_scope;
  List.iteri
    (fun i (n, c, ty) ->
      if List.mem n cap_cells then
        (* a captured cell: the box word, read and written live *)
        put env "  emo_value %s = emo_closure_get(__cl, INT64_C(%d));\n" c i
      else
        let word = Printf.sprintf "emo_closure_get(__cl, INT64_C(%d))" i in
        if is_dyn ty then put env "  emo_value %s = %s;\n" c word
        else put env "  %s %s = %s;\n" (param_type ty) c (unbox_code word ty))
    cap_scope;
  env.scope <- param_scope @ cap_scope;
  emit_stmts env body;
  List.iter (fun l -> put env "%s" l) (unwind_lines env.owned []);
  put env "  emo_drain();\n  emo_pool_exit();\n";
  put env "  return emo_vvoid();\n}\n\n";
  Buffer.add_buffer env.closures closure_buf;
  let cap_values =
    String.concat ", "
      (List.map
         (fun (n, c, ty) ->
           if List.mem n env.cells then
             (* the defining scope's own cell: the closure keeps the box
                alive past the binding's scope *)
             c
           else as_dyn env { Emo_ir.ety = ty; Emo_ir.desc = Var n })
         caps)
  in
  Printf.sprintf "emo_closure_new(&%s, INT64_C(%d), (emo_value[]){%s})" name
    (List.length caps) cap_values

(* Native-scrutinee patterns: literals compare directly. *)
and pattern_test_native env (s : string) (ty : Emo_check.t) (p : Ast.pattern) :
    string =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_binding _ -> "true"
  | Ast.Pattern_literal lit ->
      let lit_expr =
        match lit with
        | Ast.L_int n ->
            { Emo_ir.ety = Emo_check.Int64; Emo_ir.desc = Const (Ast.L_int n) }
        | Ast.L_byte n ->
            { Emo_ir.ety = Emo_check.Byte; Emo_ir.desc = Const (Ast.L_byte n) }
        | Ast.L_float f ->
            {
              Emo_ir.ety = Emo_check.Float64;
              Emo_ir.desc = Const (Ast.L_float f);
            }
        | Ast.L_bool b ->
            { Emo_ir.ety = Emo_check.Bool; Emo_ir.desc = Const (Ast.L_bool b) }
        | Ast.L_char c ->
            { Emo_ir.ety = Emo_check.Char; Emo_ir.desc = Const (Ast.L_char c) }
        | Ast.L_string str ->
            {
              Emo_ir.ety = Emo_check.String;
              Emo_ir.desc = Const (Ast.L_string str);
            }
      in
      (* both sides native: a plain comparison, strings through
         content equality *)
      if ty = Emo_check.String then
        Printf.sprintf "emo_str_eq(%s, %s)" s (emit_expr env lit_expr)
      else Printf.sprintf "(%s == %s)" s (emit_expr env lit_expr)
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Tuple_pattern _ ->
      refuse "this pattern on a native scrutinee"

and pattern_bind_native env (s : string) (ty : Emo_check.t) (p : Ast.pattern) :
    unit =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name ->
      let c = c_ident name in
      let cty =
        match c_type ty with Some t -> t | None -> refuse "this binding"
      in
      put env "  %s %s = %s;\n" cty c s;
      put env "  (void)%s;\n" c;
      env.scope <- (name, c, ty) :: env.scope
  | Ast.Tuple_pattern _ -> refuse "this pattern on a native scrutinee"

and emit_unary env (result_ty : Emo_check.t) (op : Ast.unop) (x : Emo_ir.expr) :
    string =
  if is_dyn x.Emo_ir.ety then
    match op with
    | Ast.Neg ->
        (* the dynamic negation answers a fresh boxed word either way,
           and the word's kind is the runtime's: the checker types a
           gradual negation Int64 by result, so unboxing past a
           dynamic operand read a Float cell as an integer — the wrap
           stays dynamic and the use dispatches by kind *)
        let code = Printf.sprintf "emo_neg_dyn(%s)" (as_dyn env x) in
        if is_dyn result_ty then wrap_owned result_ty code
        else wrap_owned Emo_check.Unknown code
    | Ast.Not -> Printf.sprintf "emo_not_dyn(%s)" (as_dyn env x)
    | Ast.Bit_not ->
        (* the dynamic complement answers a fresh boxed word either
           way, and the word's kind is the runtime's — the same rule
           the negation follows *)
        let code = Printf.sprintf "emo_bnot_dyn(%s)" (as_dyn env x) in
        if is_dyn result_ty then wrap_owned result_ty code
        else wrap_owned Emo_check.Unknown code
  else
    let v = emit_expr env x in
    match (op, x.Emo_ir.ety) with
    | Ast.Neg, Emo_check.Int64 ->
        Printf.sprintf "(int64_t)(0ULL - (uint64_t)(%s))" v
    | Ast.Neg, Emo_check.Float64 -> Printf.sprintf "(-(%s))" v
    | Ast.Not, Emo_check.Bool -> Printf.sprintf "(!(%s))" v
    | Ast.Bit_not, Emo_check.Int64 ->
        Printf.sprintf "(int64_t)(~(uint64_t)(%s))" v
    | Ast.Bit_not, Emo_check.Byte ->
        Printf.sprintf "(uint8_t)(~(uint64_t)(%s))" v
    | Ast.Neg, _ | Ast.Not, _ -> refuse "this unary operation"
    | Ast.Bit_not, _ -> refuse "`~` on this type"

and emit_binary env (result_ty : Emo_check.t) (op : Ast.binop) (l : Emo_ir.expr)
    (r : Emo_ir.expr) : string =
  if is_dyn l.Emo_ir.ety || is_dyn r.Emo_ir.ety then
    (* The runtime dispatches on the values; arithmetic yields a word,
       comparisons a C bool. Arithmetic converts to the operation's
       own static type when that is native. *)
    let a = as_dyn env l and b = as_dyn env r in
    let dyn_arith helper =
      let code = Printf.sprintf "%s(%s, %s)" helper a b in
      (* the dynamic arithmetic answers a fresh boxed word either way:
         pooled when the use keeps the word, pooled-then-unboxed when
         the use only reads the scalar *)
      if is_dyn result_ty then wrap_owned result_ty code
      else unbox_code (wrap_owned Emo_check.Unknown code) result_ty
    in
    match op with
    | Add -> dyn_arith "emo_add_dyn"
    | Sub -> dyn_arith "emo_sub_dyn"
    | Mul -> dyn_arith "emo_mul_dyn"
    | Div -> dyn_arith "emo_div_dyn"
    | Mod -> dyn_arith "emo_mod_dyn"
    | Eq -> Printf.sprintf "emo_eq_dyn(%s, %s)" a b
    | Ne -> Printf.sprintf "(!emo_eq_dyn(%s, %s))" a b
    | Lt -> Printf.sprintf "emo_lt_dyn(%s, %s)" a b
    | Le -> Printf.sprintf "emo_le_dyn(%s, %s)" a b
    | Gt -> Printf.sprintf "emo_gt_dyn(%s, %s)" a b
    | Ge -> Printf.sprintf "emo_ge_dyn(%s, %s)" a b
    | And ->
        Printf.sprintf "(emo_bool_dyn(%s, \"&&\") && emo_bool_dyn(%s, \"&&\"))"
          a b
    | Or ->
        Printf.sprintf "(emo_bool_dyn(%s, \"||\") || emo_bool_dyn(%s, \"||\"))"
          a b
    | Bit_and -> dyn_arith "emo_bit_and_dyn"
    | Bit_or -> dyn_arith "emo_bit_or_dyn"
    | Bit_xor -> dyn_arith "emo_bit_xor_dyn"
    | Shl -> dyn_arith "emo_shl_dyn"
    | Shr -> dyn_arith "emo_shr_dyn"
  else
    let a = emit_expr env l and b = emit_expr env r in
    let plain text = Printf.sprintf "(%s %s %s)" a text b in
    let wrap text =
      Printf.sprintf "(int64_t)((uint64_t)(%s) %s (uint64_t)(%s))" a text b
    in
    let byte wrap_op =
      Printf.sprintf "(uint8_t)((uint8_t)(%s) %s (uint8_t)(%s))" a wrap_op b
    in
    match (l.Emo_ir.ety, op) with
    (* Int64: +, -, * wrap through uint64_t; div and remainder guard
       INT64_MIN / -1 in the runtime. *)
    | Emo_check.Int64, Add -> wrap "+"
    | Emo_check.Int64, Sub -> wrap "-"
    | Emo_check.Int64, Mul -> wrap "*"
    | Emo_check.Int64, Div -> Printf.sprintf "emo_div_i64(%s, %s)" a b
    | Emo_check.Int64, Mod -> Printf.sprintf "emo_mod_i64(%s, %s)" a b
    | Emo_check.Int64, (Eq | Ne | Lt | Le | Gt | Ge) -> plain (compare_text op)
    (* two's complement is exact on int64_t; shifts guard the count *)
    | Emo_check.Int64, Bit_and -> plain "&"
    | Emo_check.Int64, Bit_or -> plain "|"
    | Emo_check.Int64, Bit_xor -> plain "^"
    | Emo_check.Int64, Shl -> Printf.sprintf "emo_shl_i64(%s, %s)" a b
    | Emo_check.Int64, Shr -> Printf.sprintf "emo_shr_i64(%s, %s)" a b
    | Emo_check.Int64, _ -> refuse "this integer operation"
    (* Byte wraps at 256 by truncation; div and remainder reuse the
       Int64 guards, shifts the Int64 count rules *)
    | Emo_check.Byte, Add -> byte "+"
    | Emo_check.Byte, Sub -> byte "-"
    | Emo_check.Byte, Mul -> byte "*"
    | Emo_check.Byte, Div -> Printf.sprintf "(uint8_t)emo_div_i64(%s, %s)" a b
    | Emo_check.Byte, Mod -> Printf.sprintf "(uint8_t)emo_mod_i64(%s, %s)" a b
    | Emo_check.Byte, (Eq | Ne | Lt | Le | Gt | Ge) -> plain (compare_text op)
    | Emo_check.Byte, Bit_and -> byte "&"
    | Emo_check.Byte, Bit_or -> byte "|"
    | Emo_check.Byte, Bit_xor -> byte "^"
    | Emo_check.Byte, Shl ->
        Printf.sprintf "(uint8_t)emo_shl_i64((int64_t)(%s), (int64_t)(%s))" a b
    | Emo_check.Byte, Shr ->
        Printf.sprintf "(uint8_t)emo_shr_i64((int64_t)(%s), (int64_t)(%s))" a b
    | Emo_check.Byte, _ -> refuse "this Byte operation"
    (* Float64: every arithmetic answer is checked — an infinity or a NaN
       is not a value in Emo, so IEEE hardware never gets the last word.
       Comparison stays plain: it manufactures nothing. *)
    | Emo_check.Float64, Add -> Printf.sprintf "emo_add_f64(%s, %s)" a b
    | Emo_check.Float64, Sub -> Printf.sprintf "emo_sub_f64(%s, %s)" a b
    | Emo_check.Float64, Mul -> Printf.sprintf "emo_mul_f64(%s, %s)" a b
    | Emo_check.Float64, Div ->
        (* the evaluator refuses a zero divisor; IEEE would answer an
           infinity *)
        Printf.sprintf "emo_div_f64(%s, %s)" a b
    | Emo_check.Float64, (Eq | Ne | Lt | Le | Gt | Ge) ->
        plain (compare_text op)
    | Emo_check.Float64, Mod -> Printf.sprintf "emo_fmod_f64(%s, %s)" a b
    | Emo_check.Float64, _ -> refuse "this Float64 operation"
    (* Bool *)
    | Emo_check.Bool, (Eq | Ne) -> plain (compare_text op)
    | Emo_check.Bool, And -> plain "&&"
    | Emo_check.Bool, Or -> plain "||"
    | Emo_check.Bool, _ -> refuse "this Boolean operation"
    (* String: concatenation, content equality, and the byte order the
       operators share with `sort`. *)
    | Emo_check.String, Eq -> Printf.sprintf "emo_str_eq(%s, %s)" a b
    | Emo_check.String, Ne -> Printf.sprintf "(!emo_str_eq(%s, %s))" a b
    | Emo_check.String, (Lt | Le | Gt | Ge) ->
        Printf.sprintf "(emo_str_cmp(%s, %s) %s 0)" a b (compare_text op)
    | Emo_check.String, _ -> refuse "this String operation"
    (* Char *)
    | Emo_check.Char, (Eq | Ne) -> plain (compare_text op)
    | Emo_check.Char, _ -> refuse "this Char operation"
    (* Pid: the psABI's int64_t, the eq the identity's own number — the
       checker admits the eq alone, never an order. *)
    | Emo_check.Pid, (Eq | Ne) -> plain (compare_text op)
    | ( (Emo_check.TcpConn | Emo_check.TcpListener | Emo_check.UdpSocket),
        (Eq | Ne) ) ->
        plain (compare_text op)
    | _ -> refuse "this expression form"

and fresh_c env base =
  env.fresh <- env.fresh + 1;
  Printf.sprintf "%s%s%d" env.fresh_prefix base env.fresh

(* One branch's pattern as a predicate over the scrutinee word. *)
and pattern_test env (s : string) (p : Ast.pattern) : string =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_binding _ -> "true"
  | Ast.Pattern_literal lit ->
      let lit_expr =
        match lit with
        | Ast.L_int n ->
            { Emo_ir.ety = Emo_check.Int64; Emo_ir.desc = Const (Ast.L_int n) }
        | Ast.L_float f ->
            {
              Emo_ir.ety = Emo_check.Float64;
              Emo_ir.desc = Const (Ast.L_float f);
            }
        | Ast.L_string str ->
            {
              Emo_ir.ety = Emo_check.String;
              Emo_ir.desc = Const (Ast.L_string str);
            }
        | Ast.L_bool b ->
            { Emo_ir.ety = Emo_check.Bool; Emo_ir.desc = Const (Ast.L_bool b) }
        | Ast.L_char c ->
            { Emo_ir.ety = Emo_check.Char; Emo_ir.desc = Const (Ast.L_char c) }
        | Ast.L_byte _ -> refuse "Byte patterns"
      in
      Printf.sprintf "emo_eq_dyn(%s, %s)" s (as_dyn env lit_expr)
  | Ast.Enum_member (t, m) ->
      Printf.sprintf "emo_enum_is(%s, %s, %s)" s (c_string t) (c_string m)
  | Ast.Enum_member_shorthand _ ->
      refuse "an enum member shorthand reached c unresolved"
  | Ast.Tuple_pattern ps ->
      let subs =
        List.mapi
          (fun i sub ->
            pattern_test env
              (Printf.sprintf "emo_index(%s, INT64_C(%d))" s i)
              sub)
          ps
      in
      Printf.sprintf "(emo_is_tuple(%s) && emo_length(%s) == INT64_C(%d)%s)" s s
        (List.length ps)
        (if subs = [] then "" else " && " ^ String.concat " && " subs)

(* The binding statements that recover a pattern's variables. [sfx]
   keeps same-named bindings of sibling branches distinct (receive's
   branches share one scope level). *)
and pattern_bind_sfx env (get : string) (p : Ast.pattern) (sfx : string) : unit
    =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name ->
      let c = c_ident name ^ sfx in
      put env "  emo_value %s = emo_retain(%s);\n" c get;
      env.owned <- (c, Emo_check.Unknown) :: env.owned;
      env.scope <- (name, c, Emo_check.Unknown) :: env.scope
  | Ast.Tuple_pattern ps ->
      List.iteri
        (fun i sub ->
          pattern_bind_sfx env
            (Printf.sprintf "emo_index(%s, INT64_C(%d))" get i)
            sub sfx)
        ps

and pattern_bind env (get : string) (p : Ast.pattern) : unit =
  pattern_bind_sfx env get p ""

(* A `receive`'s branches share one C function, so its pattern bindings
   are declared once, zeroed, before the retry loop — the unwind at any
   exit releases every branch's slots, the unmatched ones still zero,
   and `emo_release` answers a zero without touching it — while the
   name-to-slot mapping happens at the branch's own section (the assign
   below), so a branch's body reads its own slot, not a later branch's.
   Every branch body sits in a block, so a `return` inside one branch
   declares its `__ret` in that block's scope instead of colliding with
   a sibling's. *)
and pattern_declare_sfx env (p : Ast.pattern) (sfx : string) : unit =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name ->
      let c = c_ident name ^ sfx in
      put env "  emo_value %s = (emo_value)0;\n" c;
      env.owned <- (c, Emo_check.Unknown) :: env.owned
  | Ast.Tuple_pattern ps ->
      List.iteri (fun i sub -> pattern_declare_sfx env sub sfx) ps

(* The receive branch's void casts: every binding the body may never
   read, casted so the compiler's `set but not used` stays quiet. *)
and pattern_void_sfx env (p : Ast.pattern) (sfx : string) : unit =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name -> put env "  (void)%s;\n" (c_ident name ^ sfx)
  | Ast.Tuple_pattern ps ->
      List.iter (fun sub -> pattern_void_sfx env sub sfx) ps

and pattern_assign_sfx env (get : string) (p : Ast.pattern) (sfx : string) :
    unit =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name ->
      let c = c_ident name ^ sfx in
      put env "  %s = emo_retain(%s);\n" c get;
      env.scope <- (name, c, Emo_check.Unknown) :: env.scope
  | Ast.Tuple_pattern ps ->
      List.iteri
        (fun i sub ->
          pattern_assign_sfx env
            (Printf.sprintf "emo_index(%s, INT64_C(%d))" get i)
            sub sfx)
        ps

(* The receive scan's read-only bindings: a guard reads the candidate's
   projections without a claim of their own — the candidate's own claim
   (the scan's autorelease) covers them, and a failed guard leaves the
   C variables for the next candidate's rewrite. The branch body's
   pattern_assign_sfx takes the claims that live past the take. *)
and pattern_peek_sfx env (get : string) (p : Ast.pattern) (sfx : string) : unit
    =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      ()
  | Ast.Pattern_binding name ->
      let c = c_ident name ^ sfx in
      put env "  %s = %s;\n" c get;
      env.scope <- (name, c, Emo_check.Unknown) :: env.scope
  | Ast.Tuple_pattern ps ->
      List.iteri
        (fun i sub ->
          pattern_peek_sfx env
            (Printf.sprintf "emo_index(%s, INT64_C(%d))" get i)
            sub sfx)
        ps

(* Drop a redundant outermost parenthesis pair — a comparison at an
   if-condition's top level keeps clang's -Wparentheses-equality
   quiet. Only when the first `(` really matches the last `)`. *)
and unwrap (s : string) : string =
  let n = String.length s in
  if n >= 2 && s.[0] = '(' && s.[n - 1] = ')' then begin
    let depth = ref 0 in
    let outer = ref true in
    String.iteri
      (fun i c ->
        if c = '(' then incr depth
        else if c = ')' then begin
          decr depth;
          if !depth = 0 && i <> n - 1 then outer := false
        end)
      s;
    if !outer then String.sub s 1 (n - 2) else s
  end
  else s

(* ---- Statements ---- *)

and println_code env (args : Emo_ir.expr list) : string =
  match args with
  | [ e ] ->
      let call =
        if is_dyn e.Emo_ir.ety then
          Printf.sprintf "emo_println_dyn(%s)" (as_dyn env e)
        else
          let arg = emit_expr env e in
          match e.Emo_ir.ety with
          | Emo_check.Int64 -> Printf.sprintf "emo_println_i64(%s)" arg
          | Emo_check.String -> Printf.sprintf "emo_println_str(%s)" arg
          | Emo_check.Float64 -> Printf.sprintf "emo_println_f64(%s)" arg
          | Emo_check.Bool -> Printf.sprintf "emo_println_bool(%s)" arg
          | Emo_check.Char -> Printf.sprintf "emo_println_char(%s)" arg
          | Emo_check.Byte -> Printf.sprintf "emo_println_byte(%s)" arg
          | Emo_check.Pid -> Printf.sprintf "emo_println_pid(%s)" arg
          | Emo_check.TcpConn | Emo_check.TcpListener | Emo_check.UdpSocket ->
              Printf.sprintf "emo_println_dyn(%s)"
                (wrap_owned Emo_check.Unknown (box_code arg e.Emo_ir.ety))
          | t ->
              refuse
                (Printf.sprintf "println of `%s` values"
                   (Emo_check.to_string t))
      in
      Printf.sprintf "((void)(%s), emo_vvoid())" call
  | _ -> refuse "println with more than one argument"

and emit_builtin env (name : string) (args : Emo_ir.expr list) : unit =
  match (name, args) with
  | "println", args -> put env "  (void)(%s);\n" (println_code env args)
  | "printf", args -> put env "  (void)(%s);\n" (emit_printf env args)
  | "halt", [] -> put env "  emo_process_halt_current();\n"
  | "self_pid", [] -> put env "  (void)(emo_box_pid(emo_process_self_pid()));\n"
  | "fence", [] -> put env "  emo_atomic_fence();\n"
  | "fence", _ -> refuse "`fence` with arguments"
  | name, args when gc_heap_door name ->
      (* the Void doors discard; a value-returning door used as a
         statement discards its answer the way every effect does *)
      put env "  (void)(%s);\n" (gc_door_call env name args)
  | name, _ -> put env "  (void)(%s);\n" (emit_builtin_unsupported name)

(* The GC heap's doors lower to their runtime functions: the Int64
   lane native, the Ref and array lanes the dynamic word. *)
and gc_door_call env (name : string) (args : Emo_ir.expr list) : string =
  let i64 arg = as_native env arg Emo_check.Int64 in
  let f64 arg = as_native env arg Emo_check.Float64 in
  let dyn arg = as_dyn env arg in
  match (name, args) with
  | "heap_new", [ a ] -> Printf.sprintf "emo_gc_heap_new(%s)" (i64 a)
  | "heap_load", [ a ] -> Printf.sprintf "emo_gc_heap_load(%s)" (i64 a)
  | "heap_store", [ a; w ] ->
      Printf.sprintf "emo_gc_heap_store(%s, %s)" (i64 a) (i64 w)
  | "heap_carve", [ a; n; k ] ->
      Printf.sprintf "emo_gc_heap_carve(%s, %s, %s)" (i64 a) (i64 n) (i64 k)
  | "heap_release", [ h ] -> Printf.sprintf "emo_gc_heap_release(%s)" (i64 h)
  | "heap_rebind", [ h; a ] ->
      Printf.sprintf "emo_gc_heap_rebind(%s, %s)" (i64 h) (i64 a)
  | "heap_slide", [ p ] -> Printf.sprintf "emo_gc_heap_slide(%s)" (dyn p)
  | "heap_float_bits", [ f ] ->
      Printf.sprintf "emo_gc_heap_float_bits(%s)" (f64 f)
  | "heap_bits_float", [ w ] ->
      Printf.sprintf "emo_gc_heap_bits_float(%s)" (i64 w)
  | "struct_get", [ b; i ] ->
      Printf.sprintf "emo_gc_struct_get(%s, %s)" (i64 b) (i64 i)
  | "struct_set", [ b; i; w ] ->
      Printf.sprintf "emo_gc_struct_set(%s, %s, %s)" (i64 b) (i64 i) (i64 w)
  | "array_len", [ a ] -> Printf.sprintf "emo_gc_array_len(%s)" (i64 a)
  | "array_get", [ a; i ] ->
      Printf.sprintf "emo_gc_array_get(%s, %s)" (i64 a) (i64 i)
  | "array_set", [ a; i; w ] ->
      Printf.sprintf "emo_gc_array_set(%s, %s, %s)" (i64 a) (i64 i) (i64 w)
  | "block_kind", [ h ] -> Printf.sprintf "emo_gc_block_kind(%s)" (i64 h)
  | "block_size", [ h ] -> Printf.sprintf "emo_gc_block_size(%s)" (i64 h)
  | "float_array_get", [ a; i ] ->
      Printf.sprintf "emo_gc_float_array_get(%s, %s)" (i64 a) (i64 i)
  | "float_array_set", [ a; i; w ] ->
      Printf.sprintf "emo_gc_float_array_set(%s, %s, %s)" (i64 a) (i64 i)
        (i64 w)
  | "ref_new", [ w ] -> Printf.sprintf "emo_gc_ref_new(%s)" (i64 w)
  | "ref_read", [ r ] -> Printf.sprintf "emo_gc_ref_read(%s)" (dyn r)
  | "ref_write", [ r; w ] ->
      Printf.sprintf "emo_gc_ref_write(%s, %s)" (dyn r) (i64 w)
  | "ref_roots", [] -> "emo_gc_ref_roots()"
  | "heap_blocks", [] -> "emo_gc_heap_blocks()"
  | "heap_words", [] -> "emo_gc_heap_words()"
  | _ -> refuse (Printf.sprintf "the GC heap door `%s` here" name)

(* A tail call becomes a parameter rebind and a jump: the arguments
   land in fresh temporaries first, so one rebind cannot observe
   another. *)
and emit_tail_rebind env (callee : string) (args : Emo_ir.expr list) : unit =
  match List.assoc_opt callee env.tail_rebinds with
  | None -> assert false (* only called with a rebindable callee *)
  | Some slots ->
      let values =
        List.map2
          (fun (arg : Emo_ir.expr) (_, ty) ->
            if is_dyn ty then as_dyn env arg else as_native env arg ty)
          args slots
      in
      put env "  {\n";
      (match List.combine slots values with
      | pairs ->
          List.iteri
            (fun i ((_, ty), value) ->
              put env "    %s __t%d = %s;\n" (param_type ty) i value)
            pairs;
          List.iteri
            (fun i (c_name, ty) ->
              if is_dyn ty then (
                (* the slot keeps owning across the jump: the barrier
                   takes the new claim BEFORE dropping the old — the
                   temporary may be the slot's own word, and a
                   release-first order would free it out from under
                   the retain *)
                let swap = fresh_c env "__swap" in
                put env "    emo_value %s = %s;\n" swap c_name;
                put env "    %s = emo_retain(__t%d);\n" c_name i;
                put env "    emo_release(%s);\n" swap)
              else put env "    %s = __t%d;\n" c_name i)
            slots);
      (* the statement's pooled temporaries release here — the jump
         skips the next statement boundary — and the current body's
         bindings unwind: the frame lives on, the values do not *)
      (* the frame lives on across the jump (no pool exit), and the
         parameter slots carry the next pass — the unwind releases the
         current pass's bindings and pooled temporaries while keeping
         every slot the rebind just loaded *)
      let keep =
        List.map
          (fun (c_name, _) -> c_name)
          (List.assoc callee env.tail_rebinds)
      in
      let rec go acc l =
        match l with
        | (c, ty) :: rest ->
            if List.mem c keep then go acc rest
            else if is_dyn ty then
              go
                (Printf.sprintf "  emo_release(%s);\n  %s = (emo_value)0;\n" c c
                :: acc)
                rest
            else go acc rest
        | [] -> acc
      in
      List.iter (fun l -> put env "%s" l) (go [] env.owned);
      put env "    emo_drain();\n";
      put env "    goto %s;\n  }\n" (rebind_label callee)

and emit_stmt env (s : Emo_ir.stmt) : unit =
  match s with
  | Check_params specs ->
      List.iter
        (fun (sp : Emo_ir.param_check) ->
          match
            List.find_opt
              (fun (n, _, _) -> String.equal n sp.Emo_ir.pc_name)
              env.scope
          with
          | Some (_, c, ty) when is_dyn ty ->
              put env "  (void)%s;\n" (check_param_c c sp)
          | _ -> ())
        specs
  | Effect { desc = Builtin { name = "println"; args }; _ } ->
      emit_builtin env "println" args
  | Effect { desc = Builtin { name = "halt"; args = [] }; _ } ->
      emit_builtin env "halt" []
  | Effect { desc = Builtin { name = "self_pid"; args = [] }; _ } ->
      put env
        "  (void)(emo_autorelease(emo_box_pid(emo_process_self_pid())));\n"
  | Effect { ety; desc = Builtin { name; args }; _ } ->
      emit_builtin env name args
  | Effect { ety; desc = Runtime_impl { name; args }; _ } ->
      let code = emit_runtime_impl env ety name args in
      (* a discarded dynamic answer pools with the statement; a native
         one is no word at all *)
      if is_dyn ety then put env "  (void)(%s);\n" (wrap_owned ety code)
      else put env "  (void)(%s);\n" code
  | Effect { ety; desc = Do_spawn { func; args }; _ } ->
      let code = emit_spawn_site env func args ety in
      put env "  (void)(%s);\n" code
  | Effect { ety; desc = Call { func; args }; _ } -> (
      match Hashtbl.find_opt env.forfuncs func with
      | Some f ->
          let code = foreign_call env ety f args in
          if is_dyn ety then put env "  (void)(%s);\n" (wrap_owned ety code)
          else put env "  (void)(%s);\n" code
      | None -> (
          let discard fres c =
            (* a dynamic answer is the callee's __ret claim: pool it for
               the statement boundary *)
            if is_dyn fres then put env "  (void)(%s);\n" (wrap_owned fres c)
            else put env "  %s;\n" c
          in
          match Hashtbl.find_opt env.funsigs func with
          | Some (param_types, fres) -> (
              match List.combine args param_types with
              | pairs ->
                  let arg_code =
                    List.map
                      (fun (arg, (_, pty)) ->
                        if is_dyn pty then as_dyn env arg
                        else as_native env arg pty)
                      pairs
                  in
                  discard fres
                    (Printf.sprintf "%s(%s)" (c_ident func)
                       (String.concat ", " arg_code))
              | exception Invalid_argument _ ->
                  let arg_code =
                    String.concat ", " (List.map (emit_expr env) args)
                  in
                  discard fres (Printf.sprintf "%s(%s)" (c_ident func) arg_code)
              )
          | None ->
              let arg_code =
                String.concat ", " (List.map (emit_expr env) args)
              in
              put env "  %s(%s);\n" (c_ident func) arg_code))
  | Effect { ety; desc = Method { self_; name; args; _ }; _ } ->
      (* emit_method's arms own their wraps; a discarded answer is
         already pooled or a native *)
      let code = emit_method env ety self_ name args in
      put env "  (void)(%s);\n" code
  | Effect { ety; desc = Call_value { f; args }; _ } ->
      let code = closure_call env f args in
      if is_dyn ety then put env "  (void)(%s);\n" (wrap_owned ety code)
      else put env "  emo_release(%s);\n" code
  | Effect { ety; desc = Spawn_value { f; args }; _ } ->
      let code = emit_spawn_closure_site env f args ety in
      put env "  (void)(%s);\n" code
  | Effect e ->
      (* A bare expression statement drops its answer after evaluating
         it for effect; emit_expr pools any fresh dynamic claim with the
         statement boundary, so the discard needs no claim of its own. *)
      put env "  (void)(%s);\n" (emit_expr env e)
  | Let { mutable_; name; init; _ } when mutable_ && List.mem name env.captured
    -> (
      (* A captured `var` lives in a cell: every execution of this site
         births the box, the closures created here take the box itself,
         and reads and writes dereference it — the interpreter's fresh
         binding record per frame, shared with the closures born in it. *)
      match c_type init.Emo_ir.ety with
      | Some _ ->
          let value = as_dyn env init in
          let c_name =
            if env.hoist_on then fresh_c env (c_ident name) else c_ident name
          in
          if env.hoist_on then begin
            (* the re-entered body re-runs this site: the declaration
               hoists, and each entry births a fresh cell for the slot
               to name — a closure of an earlier generation keeps the
               cell it captured *)
            env.hoist <-
              Printf.sprintf "  emo_value %s = (emo_value)0;" c_name
              :: env.hoist;
            let cell = fresh_c env "__cell" in
            put env "  {\n    emo_value %s = emo_box_new(%s);\n" cell value;
            put env "    emo_release(%s);\n    %s = %s;\n  }\n" c_name c_name
              cell
          end
          else put env "  emo_value %s = emo_box_new(%s);\n" c_name value;
          put env "  (void)%s;\n" c_name;
          env.cells <- name :: env.cells;
          env.owned <- (c_name, Emo_check.Unknown) :: env.owned;
          env.scope <- (name, c_name, init.Emo_ir.ety) :: env.scope
      | None ->
          refuse
            (Printf.sprintf "`%s` bindings"
               (Emo_check.to_string init.Emo_ir.ety)))
  | Let { name; init; _ } -> (
      let value = emit_expr env init in
      match c_type init.Emo_ir.ety with
      | Some t ->
          let c_name =
            if t = "emo_value" && env.hoist_on then fresh_c env (c_ident name)
            else c_ident name
          in
          if t = "emo_value" then begin
            (* the binding owns a reference; a re-entered body
                (backward tail jump) re-runs this site, so the slot's
                declaration hoists (under a fresh name — shadowed Emo
                names must not collide) and the old value releases
                first *)
            if env.hoist_on then begin
              env.hoist <-
                Printf.sprintf "  emo_value %s = (emo_value)0;" c_name
                :: env.hoist;
              (* the new claim lands before the old releases: the init
                 may read the slot it redeclares, and a release-first
                 order would free it mid-expression *)
              let swap = fresh_c env "__swap" in
              put env "  {\n    emo_value %s = emo_retain(%s);\n" swap value;
              put env "    emo_release(%s);\n    %s = %s;\n  }\n" c_name c_name
                swap
            end
            else put env "  emo_value %s = emo_retain(%s);\n" c_name value;
            env.owned <- (c_name, init.Emo_ir.ety) :: env.owned
          end
          else put env "  %s %s = %s;\n" t c_name value;
          put env "  (void)%s;\n" c_name;
          env.scope <- (name, c_name, init.Emo_ir.ety) :: env.scope
      | None ->
          refuse
            (Printf.sprintf "`%s` bindings"
               (Emo_check.to_string init.Emo_ir.ety)))
  | Assign_var { name; value } -> (
      match List.find_opt (fun (n, _, _) -> String.equal n name) env.scope with
      | Some (_, c_name, _) when List.mem name env.cells ->
          (* the cell's write barrier lives in emo_box_replace: the new
             value retains before the old releases, and the answered
             claim drops here *)
          put env "  emo_release(emo_box_replace(%s, %s));\n" c_name
            (as_dyn env value)
      | Some (_, c_name, ty) ->
          let v =
            if is_dyn ty then as_dyn env value else as_native env value ty
          in
          if is_dyn ty then (
            (* the write barrier on overwrite: the new value lands in a
               temporary first — the expression may read the slot being
               overwritten (`s = s + "b"`), so the old value drops only
               after it is fully evaluated *)
            let tmp = fresh_c env "__assign" in
            put env "  {\n    emo_value %s = emo_retain(%s);\n" tmp v;
            put env "    emo_release(%s);\n    %s = %s;\n  }\n" c_name c_name
              tmp)
          else put env "  %s = %s;\n" c_name v
      | None -> refuse (Printf.sprintf "assignment to `%s` here" name))
  | Send { target; message } ->
      let pid =
        if is_dyn target.Emo_ir.ety then
          Printf.sprintf "emo_unbox_pid(%s)" (as_dyn env target)
        else emit_expr env target
      in
      put env "  emo_process_send(%s, %s);\n" pid (as_dyn env message)
  | Set_global_var { name; value } ->
      let v = as_dyn env value in
      let g = c_ident name in
      (* the same write barrier as a local's overwrite: the new value
         lands in a temporary first — the expression may read the
         global being overwritten — so the old cell drops only after
         the assignment is fully evaluated *)
      let tmp = fresh_c env "__assign" in
      put env "  {\n    emo_value %s = emo_retain(%s);\n" tmp v;
      put env "    emo_release(%s);\n    %s = %s;\n  }\n" g g tmp
  | Set_field { self_; name; value } -> (
      match field_index_opt env self_ name with
      | Some idx ->
          put env "  emo_set_field(%s, INT64_C(%d), %s);\n" (as_dyn env self_)
            idx (as_dyn env value)
      | None ->
          put env "  emo_set_field_by_name(%s, %s, %s);\n" (as_dyn env self_)
            (c_string name) (as_dyn env value))
  | Assign_index { target; index; value } ->
      (* the array mutates in place: the store keeps the old word's
         release and the new word's retain inside the runtime helper
         (the write barrier's own order), and the bounds rule is the
         read's — emo_index's text, exit 70 *)
      put env "  emo_array_set(%s, %s, %s);\n" (as_dyn env target)
        (as_native env index Emo_check.Int64)
        (as_dyn env value)
  | If { cond; then_; else_ } ->
      let c = emit_expr env cond in
      let c =
        if is_dyn cond.Emo_ir.ety then unbox_code c Emo_check.Bool else c
      in
      put env "  if (%s) {\n" (unwrap c);
      let mark = env.owned in
      emit_stmts env then_;
      List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
      env.owned <- mark;
      if else_ = [] then put env "  }\n"
      else (
        put env "  } else {\n";
        emit_stmts env else_;
        List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
        env.owned <- mark;
        put env "  }\n")
  | Case { scrutinee; branches; binding_msg } ->
      (* Sequential branches: each tests, binds, and — when the guard
         allows — runs its body and jumps to the end; a failed guard
         falls through to the next branch. Bindings live inside the
         test's block, so the guard sees them and a non-matching
         scrutinee never evaluates an accessor. A native scrutinee
         (Byte, Int64, ...) keeps its C type; only the dynamic world
         takes accessors. *)
      let s = fresh_c env "__case" in
      let end_label = fresh_c env "__case_end" in
      let native_ty =
        if is_dyn scrutinee.Emo_ir.ety then None
        else c_type scrutinee.Emo_ir.ety
      in
      (match native_ty with
      | Some cty -> put env "  %s %s = %s;\n" cty s (emit_expr env scrutinee)
      | None -> put env "  emo_value %s = %s;\n" s (as_dyn env scrutinee));
      List.iter
        (fun (b : Emo_ir.branch) ->
          let test =
            match native_ty with
            | Some _ ->
                pattern_test_native env s scrutinee.Emo_ir.ety b.Emo_ir.pattern
            | None -> pattern_test env s b.Emo_ir.pattern
          in
          put env "  if (%s) {\n" (unwrap test);
          let mark = env.owned in
          (match native_ty with
          | Some _ ->
              pattern_bind_native env s scrutinee.Emo_ir.ety b.Emo_ir.pattern
          | None -> pattern_bind env s b.Emo_ir.pattern);
          let run_body () =
            emit_stmts env b.Emo_ir.body;
            List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
            env.owned <- mark;
            put env "    goto %s;\n" end_label
          in
          match b.Emo_ir.guard with
          | Some g ->
              let g_code = emit_expr env g in
              let g_code =
                if is_dyn g.Emo_ir.ety then unbox_code g_code Emo_check.Bool
                else g_code
              in
              put env "    if (%s) {\n" g_code;
              run_body ();
              put env "    }\n";
              (* the guard-fail path falls out of the branch block *)
              List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
              env.owned <- mark;
              put env "  }\n"
          | None ->
              run_body ();
              put env "  }\n")
        branches;
      (match binding_msg with
      | Some msg ->
          let scrutinee_dyn =
            match native_ty with
            | Some _ -> box_code s scrutinee.Emo_ir.ety
            | None -> s
          in
          put env "  emo_binding_mismatch(%s, %s);\n" (c_string msg)
            scrutinee_dyn
      | None -> put env "  emo_no_match();\n");
      put env "%s: ;\n" end_label
  | Receive { branches; _ } ->
      (* Selective receive: the generated code owns the matching — it
         scans the mailbox in order for the first message any branch
         accepts (a failed guard leaves the message queued), and parks
         the fiber when nothing matches, rescanning on wake. Branch
         bindings carry the branch index so same-named variables do
         not collide at C scope; they are declared once before the
         retry loop and each branch body sits in a block, so a branch
         that returns declares its `__ret` in its own scope. *)
      let uniq = env.fresh + 1 in
      env.fresh <- uniq;
      (* through the same salt as fresh_c: a receive inside a cluster
         member shares one C function with its siblings *)
      let q = env.fresh_prefix in
      let s = Printf.sprintf "%s__msg%d" q uniq in
      let retry = Printf.sprintf "%s__recv_retry_%d" q uniq in
      let end_label = Printf.sprintf "%s__recv_end_%d" q uniq in
      put env "  emo_value %s = (emo_value)0;\n" s;
      List.iteri
        (fun i (b : Emo_ir.branch) ->
          pattern_declare_sfx env b.Emo_ir.pattern
            (Printf.sprintf "%s__r%d_%d" q uniq i))
        branches;
      put env "%s: ;\n" retry;
      put env "  if (emo_mailbox_empty()) {\n";
      put env "    emo_process_park_current();\n";
      put env "    goto %s;\n  }\n" retry;
      put env "  {\n    void *__m = emo_mailbox_first();\n";
      put env "    while (__m != NULL) {\n";
      (* The scan holds its own claim on the candidate (pooled, like every
         other expression result): the mailbox holds the snapshot alone
         until the take, and the take drops that claim before the branch
         binds the value. *)
      put env "      %s = emo_autorelease(emo_retain(emo_msg_value(__m)));\n" s;
      List.iteri
        (fun i (b : Emo_ir.branch) ->
          let test = pattern_test env s b.Emo_ir.pattern in
          let lbl = Printf.sprintf "%s__recv_b%d_%d" q i uniq in
          put env "      if (%s) {\n" test;
          match b.Emo_ir.guard with
          | Some g ->
              (* the guard may name the pattern's own bindings: the scan
                 peeks them (borrowed, the candidate's claim covers the
                 read), and a guard that fails leaves the scope for the
                 next candidate *)
              let scope_mark = env.scope in
              pattern_peek_sfx env s b.Emo_ir.pattern
                (Printf.sprintf "%s__r%d_%d" q uniq i);
              let g_code = emit_expr env g in
              let g_code =
                if is_dyn g.Emo_ir.ety then unbox_code g_code Emo_check.Bool
                else g_code
              in
              put env "        if (%s) {\n" g_code;
              put env "          emo_mailbox_take_current(__m);\n";
              put env "          goto %s;\n        }\n" lbl;
              put env "      }\n";
              env.scope <- scope_mark
          | None ->
              put env "        emo_mailbox_take_current(__m);\n";
              put env "        goto %s;\n" lbl;
              put env "      }\n")
        branches;
      put env "      __m = emo_mailbox_next(__m);\n";
      put env "    }\n  }\n";
      put env "  emo_process_park_current();\n";
      put env "  goto %s;\n" retry;
      List.iteri
        (fun i (b : Emo_ir.branch) ->
          put env "%s: {\n" (Printf.sprintf "%s__recv_b%d_%d" q i uniq);
          let branch_scope = env.scope in
          pattern_assign_sfx env s b.Emo_ir.pattern
            (Printf.sprintf "%s__r%d_%d" q uniq i);
          (* a binding the body never reads still counts as set: the
             void casts keep the compiler's unused-variable warnings
             out of every receive *)
          pattern_void_sfx env b.Emo_ir.pattern
            (Printf.sprintf "%s__r%d_%d" q uniq i);
          (* the branch body sits in its own C block: its locals
             unwind before the block closes, and the pattern slots
             declared outside stay the enclosing scope's to release *)
          let branch_mark = env.owned in
          emit_stmts env b.Emo_ir.body;
          List.iter
            (fun l -> put env "%s" l)
            (unwind_lines env.owned branch_mark);
          env.owned <- branch_mark;
          env.scope <- branch_scope;
          put env "  goto %s;\n" end_label;
          put env "  }\n")
        branches;
      put env "%s: ;\n" end_label
  | Raise e -> put env "  emo_raise(%s);\n" (as_dyn env e)
  | Return_stmt e -> (
      let tail_callee =
        match e.Emo_ir.desc with
        | Call { func; _ } when List.mem_assoc func env.tail_rebinds ->
            Some func
        | _ -> None
      in
      let unwind () =
        List.iter (fun l -> put env "%s" l) (unwind_lines env.owned []);
        put env "  emo_drain();\n  emo_pool_exit();\n"
      in
      match e.Emo_ir.desc with
      | Builtin { name = "halt"; _ } ->
          (* `return halt()`: the process never resumes *)
          put env "  emo_process_halt_current();\n";
          ()
      | Builtin { name = "fence"; _ } ->
          put env "  emo_atomic_fence();\n";
          ()
      | _ when env.in_main ->
          (* A top-level bare return ends the entry's statement run:
             the root expects no value, so evaluate any carried
             expression and close the frame. *)
          (match e.Emo_ir.desc with
          | Void_value -> ()
          | _ ->
              let v = emit_expr env e in
              if is_dyn e.Emo_ir.ety then
                put env "  (void)(%s);\n" (wrap_owned e.Emo_ir.ety v)
              else put env "  (void)(%s);\n" v);
          unwind ();
          put env "  return;\n"
      | _ -> (
          match tail_callee with
          | Some callee -> (
              match e.Emo_ir.desc with
              | Call { args; _ } -> emit_tail_rebind env callee args
              | _ -> assert false)
          | None -> (
              (* every exit releases the body's owned bindings, drains
                 the statement's pool, and closes the frame's autorelease
                 pool — the frame gives nothing back but the result. A
                 Void body's return is a dynamic word like every other:
                 the lowerer's closure tail call carries the callee's
                 answer, and a bare return carries the Void value. *)
              if is_dyn env.fresult then begin
                put env "  emo_value __ret = emo_retain(%s);\n" (as_dyn env e);
                unwind ();
                put env "  return __ret;\n"
              end
              else begin
                let value = as_native env e env.fresult in
                put env "  __result = %s;\n" value;
                unwind ();
                put env "  return __result;\n"
              end)))
  | While { cond; body; _ } ->
      let c = emit_expr env cond in
      let c =
        if is_dyn cond.Emo_ir.ety then unbox_code c Emo_check.Bool else c
      in
      put env "  while (%s) {\n" (unwrap c);
      let mark = env.owned in
      env.loops <- (mark, None) :: env.loops;
      (* an empty body never drains, and the test pools a temporary per
         iteration when it is dynamic — drain in its place *)
      if body = [] then put env "    emo_drain();\n";
      emit_stmts env body;
      List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
      env.owned <- mark;
      env.loops <- List.tl env.loops;
      put env "  }\n"
  | For { init; cond; post; body; _ } -> (
      (* The header binds once, before the first test, and a C block
         scopes it to the loop. The loop is a while(1) with the test up
         front because `continue` must run the post clause first (the
         interpreter's rule) — C's for could carry the post only as an
         expression, and the post is a statement with a write barrier.
         A `continue` gotos the label above the post; a `break` skips
         it, like the post of any exit. *)
      match init with
      | Let _ ->
          let loop_mark = env.owned in
          put env "  {\n";
          emit_stmt env init;
          let cont_label =
            if has_continue body then Some (fresh_c env "__continue") else None
          in
          put env "  while (1) {\n";
          let c = emit_expr env cond in
          let c =
            if is_dyn cond.Emo_ir.ety then unbox_code c Emo_check.Bool else c
          in
          put env "    if (!(%s)) {\n      break;\n    }\n" (unwrap c);
          let mark = env.owned in
          env.loops <- (mark, cont_label) :: env.loops;
          if body = [] then put env "    emo_drain();\n";
          emit_stmts env body;
          List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
          env.owned <- mark;
          env.loops <- List.tl env.loops;
          (match cont_label with
          | Some l -> put env "    %s: ;\n" l
          | None -> ());
          put env "    emo_drain();\n";
          emit_stmt env post;
          put env "  }\n";
          List.iter (fun l -> put env "%s" l) (unwind_lines env.owned loop_mark);
          env.owned <- loop_mark;
          put env "  }\n"
      | _ -> refuse "this `for` header")
  | Break -> (
      match env.loops with
      | (mark, _) :: _ ->
          List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
          env.owned <- mark;
          put env "  break;\n"
      | [] -> refuse "`break` outside a loop")
  | Continue -> (
      match env.loops with
      | (mark, label) :: _ -> (
          List.iter (fun l -> put env "%s" l) (unwind_lines env.owned mark);
          env.owned <- mark;
          match label with
          | Some l -> put env "  goto %s;\n" l
          | None -> put env "  continue;\n")
      | [] -> refuse "`continue` outside a loop")

and emit_stmts env (stmts : Emo_ir.stmt list) : unit =
  (* The statement boundary is the borrow window: expression-internal
     temporaries pool here and release together at the next boundary. *)
  List.iter
    (fun s ->
      put env "  emo_drain();\n";
      emit_stmt env s)
    stmts

(* Whether this loop body holds a `continue` of its own: nested loops'
   and arrow blocks' continues bind to themselves, so the walk stops at
   them — the label exists only when something jumps to it. *)
and has_continue (stmts : Emo_ir.stmt list) : bool =
  List.exists
    (fun (s : Emo_ir.stmt) ->
      match s with
      | Continue -> true
      | If { then_; else_; _ } -> has_continue then_ || has_continue else_
      | Case { branches; _ } | Receive { branches; _ } ->
          List.exists
            (fun (b : Emo_ir.branch) -> has_continue b.Emo_ir.body)
            branches
      | _ -> false)
    stmts

and has_return (stmts : Emo_ir.stmt list) : bool =
  List.exists
    (fun s ->
      match s with
      | Emo_ir.Return_stmt _ -> true
      | Emo_ir.If { then_; else_; _ } -> has_return then_ || has_return else_
      | Emo_ir.Case { branches; _ } ->
          List.exists (fun b -> has_return b.Emo_ir.body) branches
      | Emo_ir.Receive { branches; _ } ->
          List.exists (fun b -> has_return b.Emo_ir.body) branches
      | _ -> false)
    stmts

(* ---- Foreign defs (T23.8) ----

   The direct C ABI: a `foreign def` declares the C symbol and calls
   it with native types — no wrapper generator. A String crossing OUT
   gets a NUL-terminated copy; a char * coming IN is copied into a
   cell. Opaque handles ride pointer-sized Int64s. A Void return is
   the shape of a fire-and-forget call. *)

(* ---- Callback trampolines (CHECK.md, 2026-10-11) ----

   A foreign parameter whose type names a single-method interface
   crosses the C ABI as the pair (trampoline, userdata): the trampoline
   carries the C calling convention — the method's parameters marshaled
   like any foreign argument, plus the trailing void *userdata the C
   side supplies — boxes them into the dynamic world, and dispatches by
   the method's name through emo_send, so every object structurally
   conforming to the interface lands on its own method. Identical
   shapes share one function, keyed by the marshaled signature. *)

let foreign_c_type (t : Emo_check.t) : string =
  match t with
  | Emo_check.Int64 -> "int64_t"
  | Emo_check.Float64 -> "double"
  | Emo_check.Bool -> "bool"
  | Emo_check.String -> "const char *"
  | Emo_check.Bytes -> "emo_bytes_view"
  | Emo_check.Void -> "void"
  | _ -> refuse (Printf.sprintf "`%s` across the C ABI" (Emo_check.to_string t))

(* Registers a struct shape (recursively — nested shapes first, so
   their typedefs precede ours in the buffer) and returns its typedef
   name. Struct-carried members keep their field names; tuple-carried
   members are positional. *)
let rec register_shape env (typedefs : Buffer.t) (t : Emo_check.t) : string =
  let key = shape_key env t in
  match Hashtbl.find_opt shape_table key with
  | Some n -> n
  | None ->
      let carrier, fields =
        match t with
        | Emo_check.TupleType ts ->
            ("tup", List.mapi (fun i ty -> (Printf.sprintf "__f%d" i, ty)) ts)
        | Emo_check.StructType (display, _) -> (
            match Hashtbl.find_opt env.structs display with
            | Some c ->
                let fields =
                  match c.Emo_ir.cinit with
                  | Some init -> List.tl init.Emo_ir.fparams
                  | None -> []
                in
                ("cls", List.map (fun (pname, ty) -> (c_ident pname, ty)) fields)
            | None -> refuse (Printf.sprintf "the carrier struct `%s`" display))
        | _ ->
            refuse
              (Printf.sprintf "`%s` as a struct shape" (Emo_check.to_string t))
      in
      if fields = [] then
        refuse
          (Printf.sprintf "the struct shape of `%s` — it has no fields"
             (Emo_check.to_string t));
      incr shape_counter;
      let n = Printf.sprintf "emo_shape%d" !shape_counter in
      Hashtbl.replace shape_table key n;
      Hashtbl.replace shape_carrier key carrier;
      shape_order := !shape_order @ [ key ];
      let members =
        List.map
          (fun (mname, ty) ->
            match ty with
            | Emo_check.TupleType _ | Emo_check.StructType _ ->
                ignore (register_shape env typedefs ty);
                (mname, KNested (shape_key env ty))
            | scalar -> (mname, KScalar scalar))
          fields
      in
      Hashtbl.replace shape_members key members;
      let member_lines =
        String.concat ""
          (List.map
             (fun (mname, kind) ->
               let cty =
                 match kind with
                 | KScalar scalar -> foreign_c_type scalar
                 | KNested k -> Hashtbl.find shape_table k
               in
               Printf.sprintf "  %s %s;\n" cty mname)
             members)
      in
      Buffer.add_string typedefs
        (Printf.sprintf "typedef struct {\n%s} %s;\n" member_lines n);
      n

(* The scalar flattening into (and boxing back out of) the struct, in
   the same tier as any foreign argument. *)
let shape_scalar_build (accessor : string) (t : Emo_check.t) : string =
  match t with
  | Emo_check.Int64 -> Printf.sprintf "emo_unbox_i64(%s)" accessor
  | Emo_check.Float64 -> Printf.sprintf "emo_unbox_f64(%s)" accessor
  | Emo_check.Bool -> Printf.sprintf "emo_bool_of(%s)" accessor
  | Emo_check.String -> Printf.sprintf "emo_str_cstr(emo_str_of(%s))" accessor
  | _ ->
      refuse (Printf.sprintf "`%s` as a struct member" (Emo_check.to_string t))

let shape_scalar_make (member : string) (t : Emo_check.t) : string =
  match t with
  | Emo_check.Int64 -> Printf.sprintf "emo_box_i64(%s)" member
  | Emo_check.Float64 -> Printf.sprintf "emo_box_f64(%s)" member
  | Emo_check.Bool -> Printf.sprintf "emo_vbool(%s)" member
  | Emo_check.String ->
      Printf.sprintf "emo_autorelease(emo_cell_from_cstr(%s))" member
  | _ ->
      refuse (Printf.sprintf "`%s` as a struct member" (Emo_check.to_string t))

(* The converters, after every shape is registered. Names are assigned
   for all used converters first (a nested reference is
   static-to-static), then the prototypes and definitions emit in
   registration order. Build converters are per (shape, carrier) — the
   same layout may arrive as a tuple or as an instance — while a make
   converter is per shape: the return carrier is always a tuple. *)
let emit_shape_converters (out : Buffer.t) : unit =
  let build_name key carrier =
    let k = key ^ "/" ^ carrier in
    match Hashtbl.find_opt shape_build k with
    | Some n -> n
    | None ->
        incr shape_counter;
        let n = Printf.sprintf "emo_sbuild%d" !shape_counter in
        Hashtbl.replace shape_build k n;
        n
  in
  let make_name key =
    match Hashtbl.find_opt shape_make key with
    | Some n -> n
    | None ->
        incr shape_counter;
        let n = Printf.sprintf "emo_smk%d" !shape_counter in
        Hashtbl.replace shape_make key n;
        n
  in
  List.iter
    (fun key ->
      if List.mem key !shape_param_keys then
        ignore (build_name key (Hashtbl.find shape_carrier key));
      if List.mem key !shape_result_keys then ignore (make_name key))
    !shape_order;
  let protos = Buffer.create 512 in
  let defs = Buffer.create 2048 in
  List.iter
    (fun key ->
      let members = Hashtbl.find shape_members key in
      let carrier = Hashtbl.find shape_carrier key in
      let shape = Hashtbl.find shape_table key in
      if List.mem key !shape_param_keys then begin
        let bname = build_name key carrier in
        let accessor i =
          if carrier = "cls" then
            Printf.sprintf "emo_instance_field(__v, INT64_C(%d))" i
          else Printf.sprintf "emo_index(__v, INT64_C(%d))" i
        in
        let inits =
          List.mapi
            (fun i (_, kind) ->
              match kind with
              | KScalar scalar -> shape_scalar_build (accessor i) scalar
              | KNested k ->
                  Printf.sprintf "%s(%s)"
                    (build_name k (Hashtbl.find shape_carrier k))
                    (accessor i))
            members
        in
        Buffer.add_string protos
          (Printf.sprintf "static %s %s(emo_value);\n" shape bname);
        Buffer.add_string defs
          (Printf.sprintf
             "static %s %s(emo_value __v) {\n  return (%s){%s};\n}\n\n" shape
             bname shape (String.concat ", " inits))
      end;
      if List.mem key !shape_result_keys then begin
        let mname = make_name key in
        let elems =
          List.map
            (fun (member, kind) ->
              match kind with
              | KScalar scalar ->
                  shape_scalar_make (Printf.sprintf "__s.%s" member) scalar
              | KNested k -> Printf.sprintf "%s(__s.%s)" (make_name k) member)
            members
        in
        Buffer.add_string protos
          (Printf.sprintf "static emo_value %s(%s);\n" mname shape);
        Buffer.add_string defs
          (Printf.sprintf
             "static emo_value %s(%s __s) {\n\
             \  return emo_tuple_new(INT64_C(%d), (emo_value[]){%s});\n\
              }\n\n"
             mname shape (List.length elems) (String.concat ", " elems))
      end)
    !shape_order;
  Buffer.add_buffer out protos;
  Buffer.add_string out "\n";
  Buffer.add_buffer out defs

(* The trampoline body for one interface, emitted once per distinct
   marshaled signature. Static by design: the C side receives the
   function pointer as an argument, never the name, so nothing lands
   in emo_defs.h. *)
let emit_cb_trampoline (out : Buffer.t)
    (sigs :
      ( string,
        (string * (string * Emo_check.t) list * Emo_check.t) list )
      Hashtbl.t) (iname : string) : unit =
  match Hashtbl.find_opt sigs iname with
  | Some [ (mname, mparams, mret) ] ->
      let key = cb_key mname (List.map snd mparams) mret in
      if not (Hashtbl.mem cb_table key) then begin
        incr cb_counter;
        let name = Printf.sprintf "emo_cb%d" !cb_counter in
        Hashtbl.replace cb_table key name;
        let cparams =
          List.mapi
            (fun i (_, pt) -> Printf.sprintf "%s __p%d" (foreign_c_type pt) i)
            mparams
          @ [ "void *userdata" ]
        in
        let boxed =
          List.mapi
            (fun i (_, pt) ->
              match pt with
              | Emo_check.Int64 -> Printf.sprintf "emo_box_i64(__p%d)" i
              | Emo_check.Float64 -> Printf.sprintf "emo_box_f64(__p%d)" i
              | Emo_check.Bool -> Printf.sprintf "emo_vbool(__p%d)" i
              | Emo_check.String ->
                  Printf.sprintf "emo_autorelease(emo_cell_from_cstr(__p%d))" i
              | t ->
                  refuse
                    (Printf.sprintf "`%s` across the callback boundary"
                       (Emo_check.to_string t)))
            mparams
        in
        let send =
          let argv =
            match boxed with
            | [] -> "(const emo_value *)0"
            | xs -> Printf.sprintf "(emo_value[]){%s}" (String.concat ", " xs)
          in
          Printf.sprintf
            "emo_send((emo_value)userdata, \"%s\", INT64_C(%d), %s)" mname
            (List.length boxed) argv
        in
        let head =
          Printf.sprintf "static %s %s(%s)" (foreign_c_type mret) name
            (String.concat ", " cparams)
        in
        let body =
          match mret with
          | Emo_check.Void ->
              Printf.sprintf "%s {\n  (void)%s;\n}\n\n" head send
          | Emo_check.String ->
              Printf.sprintf
                "%s {\n  return emo_str_cstr(emo_str_of(%s));\n}\n\n" head send
          | Emo_check.Int64 ->
              Printf.sprintf "%s {\n  return emo_unbox_i64(%s);\n}\n\n" head
                send
          | Emo_check.Float64 ->
              Printf.sprintf "%s {\n  return emo_unbox_f64(%s);\n}\n\n" head
                send
          | Emo_check.Bool ->
              Printf.sprintf "%s {\n  return emo_bool_of(%s);\n}\n\n" head send
          | t ->
              refuse
                (Printf.sprintf "`%s` across the callback boundary"
                   (Emo_check.to_string t))
        in
        Buffer.add_string out body
      end
  | _ -> refuse (Printf.sprintf "the callback interface `%s`" iname)

(* ---- The tail-call graph ----

   A → B when A's body returns a direct call to B. A cycle of two or
   more functions is a mutual-tail cluster: it merges into one C
   function so every edge on the cycle is a jump. *)

let rec tail_callees (stmts : Emo_ir.stmt list) : string list =
  List.concat_map
    (fun s ->
      match s with
      | Emo_ir.Return_stmt { desc = Call { func; _ }; _ } -> [ func ]
      | Emo_ir.If { then_; else_; _ } -> tail_callees then_ @ tail_callees else_
      | Emo_ir.Case { branches; _ } ->
          List.concat_map (fun b -> tail_callees b.Emo_ir.body) branches
      | Emo_ir.Receive { branches; _ } ->
          List.concat_map (fun b -> tail_callees b.Emo_ir.body) branches
      | _ -> [])
    stmts

(* The clusters, in program order; each is the member list (size ≥ 2).
   A function is in a cluster with another when each tail-reaches the
   other. *)
let tail_clusters (funcs : Emo_ir.func list) : string list list =
  let module M = Map.Make (String) in
  let module S = Set.Make (String) in
  let edges =
    List.fold_left
      (fun acc (f : Emo_ir.func) ->
        M.add f.Emo_ir.fname
          (List.fold_left
             (fun a callee -> S.add callee a)
             S.empty
             (tail_callees f.Emo_ir.fbody))
          acc)
      M.empty funcs
  in
  let fixed = ref edges in
  let changed = ref true in
  while !changed do
    changed := false;
    fixed :=
      M.map
        (fun direct ->
          let closure =
            S.fold
              (fun next acc ->
                S.union acc
                  (Option.value ~default:S.empty (M.find_opt next !fixed)))
              direct direct
          in
          if not (S.equal closure direct) then (
            changed := true;
            closure)
          else direct)
        !fixed
  done;
  let reaches from to_ = S.mem to_ (M.find from !fixed) in
  let rec collect remaining acc =
    match remaining with
    | [] -> List.rev acc
    | head :: rest -> (
        let siblings =
          List.filter
            (fun other ->
              other <> head && reaches head other && reaches other head)
            rest
        in
        match siblings with
        | [] -> collect rest acc
        | _ ->
            collect
              (List.filter (fun n -> not (List.mem n siblings)) rest)
              ((head :: siblings) :: acc))
  in
  collect (List.map (fun f -> f.Emo_ir.fname) funcs) []

(* Whether a body has a `return` on any path — it is the only user of
   the epilogue label. *)
(* ---- Functions ---- *)

let signature (f : Emo_ir.func) : string * string =
  let params =
    match f.Emo_ir.fparams with
    | [] -> "void"
    | ps ->
        String.concat ", "
          (List.map
             (fun (name, ty) ->
               Printf.sprintf "%s %s" (param_type ty) (c_ident name))
             ps)
  in
  (result_type f, params)

(* A const thunk: function-local statics memoize the initializer's
   value. The cached claim is the thunk's own and is never released — a
   const lives as long as the program — and every call returns a fresh
   retained claim, the same +1 contract an ordinary dynamic result
   gives its caller. The body is exactly one `return <init>` by
   construction (the IR's pass 2 and the group-const lowering), and a
   const's result is always Unknown — the dynamic word. *)
let rec emit_const_thunk env0 (f : Emo_ir.func) : unit =
  match f.Emo_ir.fbody with
  | [ Emo_ir.Return_stmt init ] when is_dyn f.Emo_ir.fresult ->
      let env =
        {
          env0 with
          fresh = 0;
          fresh_prefix = "";
          fname = f.Emo_ir.fname;
          fresult = f.Emo_ir.fresult;
          fstruct = None;
          tail_rebinds = [];
          in_main = false;
          owned = [];
          loops = [];
          hoist = [];
          hoist_on = false;
          scope = [];
        }
      in
      put env0 "%s %s(void) {\n" (result_type f) (c_ident f.Emo_ir.fname);
      put env0 "  static int emo_const_done = 0;\n";
      put env0 "  static emo_value emo_const_val;\n";
      put env0 "  if (!emo_const_done) {\n";
      (* The statement-boundary discipline, not a pool frame of its own:
         the initializer's temporaries pool in the caller's window and
         release at its next drain, exactly as they do when the same
         expression runs as a top-level statement. A spawn's fiber state
         is released by that same window — an extra frame here would end
         the child's arena with it. No drain of our own either: a first
         read mid-expression would release the caller's already-pooled
         operands out from under the rest of the expression. *)
      let v = as_dyn env init in
      put env "    emo_const_val = emo_retain(%s);\n" v;
      put env "    emo_const_done = 1;\n";
      put env0 "  }\n";
      put env0 "  return emo_retain(emo_const_val);\n}\n\n"
  | _ ->
      (* Not the memo shape: the ordinary standalone path, which
         re-runs the body per call. *)
      emit_single_body env0 f

(* A standalone function: the head label carries the tail-call
   rebind, and every exit releases the body's owned bindings. [fstruct]
   makes `self` resolve fields when emitting a method. A const thunk
   (a zero-param def named in [pconsts]) memoizes instead. *)
and emit_single env0 ?(fstruct : string option = None) (f : Emo_ir.func) : unit =
  if
    fstruct = None && f.Emo_ir.fparams = []
    && List.mem f.Emo_ir.fname !const_thunks
  then emit_const_thunk env0 f
  else emit_single_body env0 ~fstruct f

and emit_single_body env0 ?(fstruct : string option = None) (f : Emo_ir.func) :
    unit =
  let ret, params = signature f in
  let self_tail = List.mem f.Emo_ir.fname (tail_callees f.Emo_ir.fbody) in
  let env =
    {
      env0 with
      fresh = 0;
      fname = f.Emo_ir.fname;
      fresult = f.Emo_ir.fresult;
      fstruct;
      scope = List.map (fun (n, ty) -> (n, c_ident n, ty)) f.Emo_ir.fparams;
      tail_rebinds =
        [
          ( f.Emo_ir.fname,
            List.map (fun (n, ty) -> (c_ident n, ty)) f.Emo_ir.fparams );
        ];
      in_main = false;
      owned = [];
      loops = [];
      hoist = [];
      hoist_on = self_tail;
      cells = [];
      captured = captured_names f.Emo_ir.fbody;
    }
  in
  (* a re-entered body owns its dynamic parameters: the parameter
     retains at entry (once), the rebind barrier swaps, the exit
     releases — no fresh slot needed, the parameter is the slot *)
  if env.hoist_on then
    List.iter
      (fun (n, ty) ->
        if is_dyn ty then env.owned <- (c_ident n, ty) :: env.owned)
      f.Emo_ir.fparams;
  let body = Buffer.create (4 * 1024) in
  env.buf <- body;
  emit_stmts env (Emo_ir.check_params_stmt f.Emo_ir.fchecks f.Emo_ir.fbody);
  let unwind =
    String.concat "" (unwind_lines env.owned []) ^ "  emo_drain();\n"
  in
  put env0 "%s %s(%s) {\n" ret (c_ident f.Emo_ir.fname) params;
  if ret <> "void" && not (is_dyn f.Emo_ir.fresult) then
    put env0 "  %s __result = %s;\n" ret (zero_value ret);
  put env0 "  emo_pool_enter();\n";
  List.iter (fun l -> put env0 "%s\n" l) (List.rev env.hoist);
  if env.hoist_on then begin
    List.iter
      (fun (n, ty) ->
        if is_dyn ty then
          put env0 "  %s = emo_retain(%s);\n" (c_ident n) (c_ident n))
      f.Emo_ir.fparams;
    (* the rebind target: past the entry retain, which runs once *)
    put env0 "emo_head_%s_in: ;\n" (c_ident f.Emo_ir.fname)
  end;
  Buffer.add_buffer env0.buf body;
  (* the fall-off path unwinds and closes the frame; explicit returns
     did both already *)
  put env0 "%s" unwind;
  put env0 "  emo_pool_exit();\n";
  if ret = "void" then put env0 "  return;\n"
  else if f.Emo_ir.fresult = Emo_check.Void then
    put env0 "  return emo_vvoid();\n"
  else if is_dyn f.Emo_ir.fresult then put env0 "  return (emo_value)0;\n"
  else put env0 "  return __result;\n";
  put env0 "}\n\n"

(* A cluster slot: the member's parameter, prefixed to stay unique
   across the merged signature. *)
let slot_name member param = Printf.sprintf "%s__p_%s" member (c_ident param)

(* The merged shape of a cluster: one return type (mixed result types
   refuse), the member bodies, and the slot list of every member
   parameter in member order. *)
let cluster_layout (index : int) (members : Emo_ir.func list) :
    string * string * string * (string * string * Emo_check.t) list =
  let rets = List.map result_type members in
  let ret = List.hd rets in
  if List.exists (fun r -> r <> ret) rets then
    refuse "a mutual-tail cluster with mixed result types";
  let slots =
    List.concat_map
      (fun (m : Emo_ir.func) ->
        List.map (fun (n, ty) -> (m.Emo_ir.fname, n, ty)) m.Emo_ir.fparams)
      members
  in
  let params =
    match slots with
    | [] -> "void"
    | _ ->
        String.concat ", "
          (List.map
             (fun (m, n, ty) ->
               Printf.sprintf "%s %s" (param_type ty) (slot_name m n))
             slots)
  in
  (Printf.sprintf "emo__scc%d" index, ret, params, slots)

(* A mutual-tail cluster: one C function holding every member body.
   Each member keeps its mangled name as a thin wrapper so call sites
   need not know about the merge. *)
let emit_cluster env0 (index : int) (members : Emo_ir.func list) : unit =
  let cluster, ret, cluster_params, slots = cluster_layout index members in
  let with_entry p = "int __entry" ^ if p = "void" then "" else ", " ^ p in
  List.iter
    (fun (m : Emo_ir.func) ->
      let m_ret, m_params = signature m in
      let entry =
        match
          List.find_index
            (fun (x : Emo_ir.func) -> x.Emo_ir.fname = m.Emo_ir.fname)
            members
        with
        | Some i -> i
        | None -> 0
      in
      let args =
        List.map
          (fun (other, n, ty) ->
            if other = m.Emo_ir.fname then c_ident n else dummy_value ty)
          slots
      in
      put env0 "%s %s(%s) {\n  return %s(%d, %s);\n}\n\n" m_ret
        (c_ident m.Emo_ir.fname) m_params cluster entry
        (String.concat ", " args))
    members;
  put env0 "%s %s(%s) {\n" ret cluster (with_entry cluster_params);
  put env0 "  emo_pool_enter();\n";
  (* An external call may target any member of the cluster: route to
     that member's head before its body runs. *)
  List.iteri
    (fun i (m : Emo_ir.func) ->
      put env0 "  if (__entry == %d) goto emo_head_%s;\n" i
        (c_ident m.Emo_ir.fname))
    members;
  let dyn_ret =
    List.exists (fun (m : Emo_ir.func) -> is_dyn m.Emo_ir.fresult) members
  in
  if ret <> "void" && not dyn_ret then
    put env0 "  %s __result = %s;\n" ret (zero_value ret);
  List.iter
    (fun (m : Emo_ir.func) ->
      let env =
        {
          env0 with
          fresh = 0;
          fresh_prefix = c_ident m.Emo_ir.fname ^ "__";
          fname = m.Emo_ir.fname;
          fresult = m.Emo_ir.fresult;
          scope =
            List.map
              (fun (n, ty) -> (n, slot_name m.Emo_ir.fname n, ty))
              m.Emo_ir.fparams;
          tail_rebinds =
            List.map
              (fun (o : Emo_ir.func) ->
                ( o.Emo_ir.fname,
                  List.map
                    (fun (n, ty) -> (slot_name o.Emo_ir.fname n, ty))
                    o.Emo_ir.fparams ))
              members;
          in_main = false;
          owned = [];
          loops = [];
          hoist = [];
          hoist_on = true;
          cells = [];
          captured = captured_names m.Emo_ir.fbody;
        }
      in
      (* Every member is on the cluster's cycle, so its head label
         always has an incoming jump. The body lives in its own block:
         C labels open no scope, and sibling members' locals would
         collide in the shared function scope. Identity slots retain at
         entry (the initial dispatch only — rebinds jump past, to the
         `_in` label, swapping through the barrier) and the exit unwind
         releases them. The body buffers so its hoisted declarations
         splice inside the block, AFTER the `_in` label: a rebind
         landing on the label must run them — the zero-initialized
         locals belong to the target member, and the rebind site zeroes
         only the member it leaves. First dispatch falls through the
         same way. *)
      let body = Buffer.create (4 * 1024) in
      env.buf <- body;
      emit_stmts env (Emo_ir.check_params_stmt m.Emo_ir.fchecks m.Emo_ir.fbody);
      put env0 "emo_head_%s: {\n" (c_ident m.Emo_ir.fname);
      List.iter
        (fun (n, ty) ->
          if is_dyn ty then
            put env0 "  %s = emo_retain(%s);\n"
              (slot_name m.Emo_ir.fname n)
              (slot_name m.Emo_ir.fname n))
        m.Emo_ir.fparams;
      put env0 "emo_head_%s_in: ;\n" (c_ident m.Emo_ir.fname);
      List.iter (fun l -> put env0 "%s\n" l) (List.rev env.hoist);
      Buffer.add_buffer env0.buf body;
      put env0 "}\n")
    members;
  put env0 "  emo_drain();\n  emo_pool_exit();\n";
  if ret = "void" then put env0 "  return;\n"
  else if List.exists (fun (m : Emo_ir.func) -> m.Emo_ir.fresult = Emo_check.Void) members then
    put env0 "  return emo_vvoid();\n"
  else if dyn_ret then put env0 "  return (emo_value)0;\n"
  else put env0 "  return __result;\n";
  put env0 "}\n\n"

(* A constructor: allocate the instance, run the init body with self
   bound, return it. *)
let emit_ctor env0 (c : Emo_ir.struct_) : unit =
  let ctor = c.Emo_ir.cname ^ "__new" in
  let fields =
    match Hashtbl.find_opt env0.fields c.Emo_ir.cname with
    | Some fs -> fs
    | None -> []
  in
  match c.Emo_ir.cinit with
  | None ->
      put env0
        "emo_value %s(void) {\n  return emo_instance_new(&vt_%s, 0);\n}\n\n"
        ctor c.Emo_ir.cname
  | Some init ->
      let real_params = List.tl init.Emo_ir.fparams in
      let env =
        {
          env0 with
          fresh = 0;
          fname = ctor;
          fresult = Emo_check.Void;
          fstruct = Some c.Emo_ir.cname;
          tail_rebinds = [];
          in_main = false;
          owned = [];
          loops = [];
          hoist = [];
          hoist_on = false;
          cells = [];
          captured = captured_names init.Emo_ir.fbody;
          scope =
            ("self", "self", Emo_check.Unknown)
            :: List.map (fun (n, ty) -> (n, c_ident n, ty)) real_params;
        }
      in
      put env "emo_value %s(%s) {\n" ctor
        (if real_params = [] then "void"
         else
           String.concat ", "
             (List.map
                (fun (n, ty) ->
                  Printf.sprintf "%s %s" (param_type ty) (c_ident n))
                real_params));
      put env "  emo_value self = emo_instance_new(&vt_%s, %d);\n"
        c.Emo_ir.cname (List.length fields);
      put env "  emo_pool_enter();\n";
      emit_stmts env
        (Emo_ir.check_params_stmt init.Emo_ir.fchecks init.Emo_ir.fbody);
      (* the init body's bindings release and the frame closes; `self`
         rides out owned by the caller *)
      List.iter (fun l -> put env "%s" l) (unwind_lines env.owned []);
      put env "  emo_drain();\n  emo_pool_exit();\n";
      put env "  return self;\n}\n\n"

(* The dynamic-convention thunk for one method: convert the word
   arguments to the method's parameter types, the result back. *)
let emit_thunk env0 (c : Emo_ir.struct_) (m : Emo_ir.func) : unit =
  ignore c;
  let thunk = c_ident m.Emo_ir.fname ^ "__dyn" in
  put env0 "static emo_value %s(emo_value self, const emo_value *args) {\n"
    thunk;
  put env0 "  (void)self;\n  (void)args;\n";
  let params = List.tl m.Emo_ir.fparams in
  List.iteri
    (fun i (pname, ty) ->
      if not (is_dyn ty) then
        put env0 "  %s __a%d = %s;\n" (param_type ty) i
          (unbox_code
             (native_param_c (Printf.sprintf "args[%d]" i) pname ty)
             ty))
    params;
  let arg_code =
    "self"
    :: List.mapi
         (fun i (_, ty) ->
           if is_dyn ty then Printf.sprintf "args[%d]" i
           else Printf.sprintf "__a%d" i)
         params
  in
  let call =
    Printf.sprintf "%s(%s)" (c_ident m.Emo_ir.fname)
      (String.concat ", " arg_code)
  in
  let result =
    if is_dyn m.Emo_ir.fresult then call
    else box_code call m.Emo_ir.fresult
  in
  put env0 "  return %s;\n}\n\n" result

(* The dynamic-convention thunk for one def used as a value: the same
   conversion the methods' thunks do, but over a free function with no
   receiver. The call itself goes through the ordinary `Call` lowering,
   so a foreign def keeps its C-symbol conversions. *)
let emit_def_thunk env0 (f : Emo_ir.func) : unit =
  let thunk = c_ident f.Emo_ir.fname ^ "__dyn" in
  put env0 "static emo_value %s(emo_value __self, const emo_value *__args) {\n"
    thunk;
  put env0 "  (void)__self;\n  (void)__args;\n";
  let scope =
    List.mapi
      (fun i (n, ty) ->
        let c = c_ident n in
        if is_dyn ty then put env0 "  emo_value %s = __args[%d];\n" c i
        else
          put env0 "  %s %s = %s;\n" (param_type ty) c
            (unbox_code
               (native_param_c (Printf.sprintf "__args[%d]" i) n ty)
               ty);
        (n, c, ty))
      f.Emo_ir.fparams
  in
  let env =
    {
      env0 with
      fresh = 0;
      fresh_prefix = "";
      fname = f.Emo_ir.fname;
      fresult = Emo_check.Unknown;
      fstruct = None;
      tail_rebinds = [];
      in_main = false;
      owned = [];
      loops = [];
      hoist = [];
      hoist_on = false;
      scope;
    }
  in
  let call =
    Emo_ir.Call
      {
        func = f.Emo_ir.fname;
        args =
          List.map
            (fun (n, ty) -> { Emo_ir.ety = ty; desc = Emo_ir.Var n })
            f.Emo_ir.fparams;
      }
  in
  let call = { Emo_ir.ety = f.Emo_ir.fresult; desc = call } in
  put env "  emo_pool_enter();\n";
  emit_stmts env [ Emo_ir.Return_stmt call ];
  put env "  return emo_vvoid();\n}\n\n"

(* Every def the program uses as a value (`Global`). The expression
   itself becomes a capture-less closure over that def's dynamic
   thunk, so every such def needs one emitted — and the walk covers
   every tree the emitter lowers, not only the reachable ones. *)
let globals_as_values (program : Emo_ir.program) : string list =
  let seen = Hashtbl.create 16 in
  let found = ref [] in
  let add g =
    if not (Hashtbl.mem seen g) then begin
      Hashtbl.replace seen g ();
      found := g :: !found
    end
  in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Global g -> add g
    | Const _ | Type_ref _ | Var _ | Global_var _ | Builder_new | Void_value
    | Make_enum _ ->
        ()
    | Unary (_, x) | Box_new x | Atomic_new x | Bytes_new x | List_new x -> ex x
    | Check_arg { arg; _ } -> ex arg
    | Binary (_, l, r) ->
        ex l;
        ex r
    | Tuple es | Array_lit es | Interpolate es -> List.iter ex es
    | Map_lit pairs -> List.iter ex pairs
    | Cond { c; t; e } ->
        ex c;
        ex t;
        ex e
    | Index (a, b) ->
        ex a;
        ex b
    | Field_read { obj; _ } -> ex obj
    | Call { args; _ } -> List.iter ex args
    | Call_value { f; args } ->
        ex f;
        List.iter ex args
    | Method { self_; args; _ } ->
        ex self_;
        List.iter ex args
    | Builtin { args; _ } | Runtime_impl { args; _ } -> List.iter ex args
    | Make_exception { message; data } ->
        ex message;
        Option.iter ex data
    | Do_spawn { args; _ } -> List.iter ex args
    | Spawn_value { f; args } ->
        ex f;
        List.iter ex args
    | Closure { cbody; _ } -> List.iter st cbody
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
    | While { cond; body; _ } ->
        ex cond;
        List.iter st body
    | For { init; cond; post; body; _ } ->
        ex cond;
        List.iter st [ init; post ];
        List.iter st body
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
    | Raise e -> ex e
    | Return_stmt e -> ex e
    | Check_params _ -> ()
    | Break | Continue -> ()
  in
  List.iter st program.Emo_ir.pinit;
  List.iter (fun (_, e) -> ex e) program.Emo_ir.pglobals;
  List.iter
    (fun (f : Emo_ir.func) -> List.iter st f.Emo_ir.fbody)
    program.pfuncs;
  List.iter
    (fun (c : Emo_ir.struct_) ->
      Option.iter
        (fun (i : Emo_ir.func) -> List.iter st i.Emo_ir.fbody)
        c.Emo_ir.cinit;
      List.iter
        (fun (m : Emo_ir.func) -> List.iter st m.Emo_ir.fbody)
        c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  List.rev !found

(* ---- The program ---- *)

(* Emit the program as (main.c, emo_defs.h). The defs header carries
   every externally linkable declaration — defs, foreign symbols,
   tail-call clusters, struct constructors and methods — so an FFI shim
   can include it instead of hand-writing externs: a signature that
   drifts breaks at cc time in both directions instead of silently at
   run time. Static helpers (the __dyn thunks) stay TU-local. *)
(* Emits one main.c and the defs header; the third component is the
   TLS gate (step 51) — whether the program's IR genuinely reaches one
   of the three net TLS builtins. *)
let emit (program : Emo_ir.program) : string * string * bool =
  spawn_counter := 0;
  closure_counter := 0;
  uses_tls := false;
  const_thunks := program.Emo_ir.pconsts;
  (* The TLS gate's reachability walk (step 51): the flag flips only at
     a Runtime_impl node the program can genuinely execute — reached
     from the entry module's top level and the global initializers
     through static calls, spawns, and function values. Method calls
     dispatch by name at runtime, so a reachable method call
     conservatively reaches every body carrying the method's name. A
     function that is only emitted, never reached — the rest of the
     net package's surface, say — neither flips the flag nor costs the
     program its linkage. *)
  let () =
    let tls_names =
      [
        "net_tls_connect";
        "net_tls_connect_insecure";
        "net_tls_connect_with";
        "net_tls_wrap";
        "net_listen_tls";
        "net_listen_tls_with";
      ]
    in
    let funcs_tbl = Hashtbl.create 32 in
    List.iter
      (fun (f : Emo_ir.func) -> Hashtbl.replace funcs_tbl f.Emo_ir.fname f)
      program.pfuncs;
    let all_methods =
      List.concat_map
        (fun (c : Emo_ir.struct_) ->
          (match c.Emo_ir.cinit with Some i -> [ i ] | None -> [])
          @ c.Emo_ir.cmethods)
        (program.pstructs @ program.pclasses)
    in
    (* Struct bodies live in [pstructs], not [pfuncs]: without them here a
       [mark_method] hit — or a constructor call — would find no function
       to enqueue, and the walk would silently stop at the struct boundary
       (the TLS gate missed a TLS call one method deep, so the binary
       answered "not supported on this target" at run time). *)
    List.iter
      (fun (m : Emo_ir.func) ->
        if not (Hashtbl.mem funcs_tbl m.Emo_ir.fname) then
          Hashtbl.replace funcs_tbl m.Emo_ir.fname m)
      all_methods;
    (* A constructor call names the emitter's synthesized `<Struct>__new`
       wrapper, which inlines the IR's `<Struct>__init` body; the walk has
       to arrive at that body through the call name or an init that
       touches TLS stays invisible. *)
    List.iter
      (fun (c : Emo_ir.struct_) ->
        match c.Emo_ir.cinit with
        | Some init ->
            let name = c.Emo_ir.cname ^ "__new" in
            if not (Hashtbl.mem funcs_tbl name) then
              Hashtbl.replace funcs_tbl name init
        | None -> ())
      (program.pstructs @ program.pclasses);
    let reached = Hashtbl.create 32 in
    let flag = ref false in
    let queue = Queue.create () in
    let mark name =
      match Hashtbl.find_opt funcs_tbl name with
      | Some f when not (Hashtbl.mem reached name) ->
          Hashtbl.replace reached name ();
          Queue.push f queue
      | _ -> ()
    in
    let mark_method name =
      List.iter
        (fun (m : Emo_ir.func) ->
          if String.ends_with ~suffix:("__" ^ name) m.Emo_ir.fname then
            mark m.Emo_ir.fname)
        all_methods
    in
    let rec ex (e : Emo_ir.expr) =
      match e.Emo_ir.desc with
      | Const _ | Type_ref _ | Global_var _ | Builder_new | Void_value
      | Make_enum _ ->
          ()
      | Global g -> mark g
      | Var _ -> ()
      | Unary (_, x) -> ex x
      | Check_arg { arg; _ } -> ex arg
      | Binary (_, l, r) ->
          ex l;
          ex r
      | Tuple es | Array_lit es -> List.iter ex es
      | Map_lit pairs -> List.iter ex pairs
      | Interpolate es -> List.iter ex es
      | Cond { c; t; e } ->
          ex c;
          ex t;
          ex e
      | Index (b, i) ->
          ex b;
          ex i
      | Field_read { obj; _ } -> ex obj
      | Call { func; args } ->
          mark func;
          List.iter ex args
      | Call_value { f; args } ->
          ex f;
          List.iter ex args
      | Method { self_; name; args } ->
          ex self_;
          mark_method name;
          List.iter ex args
      | Runtime_impl { name; args } ->
          if List.mem name tls_names then flag := true;
          List.iter ex args
      | Builtin { args; _ } -> List.iter ex args
      | Box_new x | Atomic_new x | Bytes_new x | List_new x -> ex x
      | Make_exception { message; data } ->
          ex message;
          Option.iter ex data
      | Do_spawn { func; args } ->
          mark func;
          List.iter ex args
      | Spawn_value { f; args } ->
          ex f;
          List.iter ex args
      | Closure { cbody; _ } -> List.iter st cbody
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
      | While { cond; body; _ } ->
          ex cond;
          List.iter st body
      | For { init; cond; post; body; _ } ->
          ex cond;
          List.iter st [ init; post ];
          List.iter st body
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
      | Raise e -> ex e
      | Return_stmt e -> ex e
      | Check_params _ -> ()
      | Break | Continue -> ()
    in
    List.iter st program.Emo_ir.pinit;
    List.iter (fun (_, e) -> ex e) program.Emo_ir.pglobals;
    while not (Queue.is_empty queue) do
      List.iter st (Queue.pop queue).Emo_ir.fbody
    done;
    uses_tls := !flag
  in
  cb_counter := 0;
  Hashtbl.reset cb_table;
  shape_counter := 0;
  Hashtbl.reset shape_table;
  Hashtbl.reset shape_members;
  Hashtbl.reset shape_carrier;
  Hashtbl.reset shape_build;
  Hashtbl.reset shape_make;
  shape_order := [];
  shape_param_keys := [];
  shape_result_keys := [];
  let clusters = tail_clusters program.pfuncs in
  let cluster_members name =
    List.find_opt (List.mem name) clusters |> Option.value ~default:[ name ]
  in
  let in_cluster name =
    let members = cluster_members name in
    List.length members > 1
  in
  let member_funcs (members : string list) : Emo_ir.func list =
    List.filter_map
      (fun f -> if List.mem f.Emo_ir.fname members then Some f else None)
      program.pfuncs
  in
  let globals = globals_as_values program in
  let funcs_tbl = Hashtbl.create 32 in
  List.iter
    (fun (f : Emo_ir.func) -> Hashtbl.replace funcs_tbl f.Emo_ir.fname f)
    program.pfuncs;
  (* Struct metadata: field names in init-assignment order, and the
     interface contracts. *)
  let fields_of (c : Emo_ir.struct_) : string list =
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
  let structs_tbl = Hashtbl.create 8 in
  let ifaces_tbl = Hashtbl.create 8 in
  let fields_tbl = Hashtbl.create 8 in
  List.iter
    (fun (c : Emo_ir.struct_) ->
      Hashtbl.replace structs_tbl c.Emo_ir.cdisplay c;
      Hashtbl.replace fields_tbl c.Emo_ir.cname (fields_of c))
    (program.pstructs @ program.pclasses);
  List.iter
    (fun (name, sigs) -> Hashtbl.replace ifaces_tbl name sigs)
    program.pinterfaces;
  let cb_sigs_tbl = Hashtbl.create 8 in
  List.iter
    (fun (name, sigs) -> Hashtbl.replace cb_sigs_tbl name sigs)
    program.Emo_ir.piface_sigs;
  let buf = Buffer.create (16 * 1024) in
  let funsigs = Hashtbl.create 32 in
  List.iter
    (fun (f : Emo_ir.func) ->
      Hashtbl.replace funsigs f.Emo_ir.fname (f.Emo_ir.fparams, f.Emo_ir.fresult))
    program.pfuncs;
  List.iter
    (fun (c : Emo_ir.struct_) ->
      let ctor = c.Emo_ir.cname ^ "__new" in
      let params =
        match c.Emo_ir.cinit with
        | Some init -> List.tl init.Emo_ir.fparams
        | None -> []
      in
      Hashtbl.replace funsigs ctor (params, Emo_check.Unknown))
    (program.pstructs @ program.pclasses);
  let forfuncs = Hashtbl.create 8 in
  List.iter
    (fun (f : Emo_ir.func) ->
      match f.Emo_ir.fforeign with
      | Some _ -> Hashtbl.replace forfuncs f.Emo_ir.fname f
      | None -> ())
    program.pfuncs;
  let env0 =
    {
      buf;
      fresh = 0;
      fresh_prefix = "";
      scope = [];
      fname = "";
      fresult = Emo_check.Void;
      fstruct = None;
      tail_rebinds = [];
      in_main = true;
      funsigs;
      structs = structs_tbl;
      ifaces = ifaces_tbl;
      fields = fields_tbl;
      closures = Buffer.create (16 * 1024);
      closure_decls = [];
      owned = [];
      loops = [];
      hoist = [];
      hoist_on = false;
      cells = [];
      captured = [];
      forfuncs;
      cb_sigs = cb_sigs_tbl;
    }
  in
  let head = Buffer.create 256 in
  Buffer.add_string head
    "/* Generated by the Emo compiler (target: c) — do not edit. */\n\n";
  Buffer.add_string head "#include \"emo_c_runtime.h\"\n\n";
  (* Forward declarations land in their own buffer: the fiber wrappers
     (spawn/closures) assemble before them and call declared targets. *)
  let forward = Buffer.create (16 * 1024) in
  let defs_h = Buffer.create (16 * 1024) in
  Buffer.add_string defs_h
    "/* Generated by the Emo compiler (target: c) — the externally\n\
    \  linkable declarations of this program, for FFI shims. Do not\n\
    \  edit. */\n\n\
     #include \"emo_c_runtime.h\"\n\n";
  env0.buf <- forward;
  (* Module-level `var`s: one [emo_value] cell each, declared before
     every body that reads them, initialized at the root entry's start
     in declaration order. *)
  List.iter
    (fun (g, _) ->
      Buffer.add_string forward
        (Printf.sprintf "static emo_value %s;\n" (c_ident g)))
    program.Emo_ir.pglobals;
  (* Forward declarations: every function keeps its mangled name, each
     cluster contributes its merged function, and every struct
     contributes its constructor and methods. Each declaration also
     lands in emo_defs.h. *)
  List.iter
    (fun f ->
      match f.Emo_ir.fforeign with
      | Some _ -> () (* the extern declaration below covers it *)
      | None ->
          let ret, params = signature f in
          let line =
            Printf.sprintf "%s %s(%s);\n" ret (c_ident f.Emo_ir.fname) params
          in
          put env0 "%s" line;
          Buffer.add_string defs_h line)
    program.pfuncs;
  (* The defs used as values: their dynamic-convention thunks are
     static helpers beside the methods', declared ahead of the bodies
     that take their addresses. *)
  List.iter
    (fun g ->
      put env0 "static emo_value %s__dyn(emo_value, const emo_value *);\n"
        (c_ident g))
    globals;
  List.iteri
    (fun i members ->
      let cluster, ret, cluster_params, _ =
        cluster_layout i (member_funcs members)
      in
      let line =
        Printf.sprintf "%s %s(int __entry, %s);\n" ret cluster cluster_params
      in
      put env0 "%s" line;
      Buffer.add_string defs_h line)
    clusters;
  List.iter
    (fun (c : Emo_ir.struct_) ->
      let ret, params =
        match c.Emo_ir.cinit with
        | Some init ->
            ( "emo_value",
              String.concat ", "
                (List.map
                   (fun (n, ty) ->
                     Printf.sprintf "%s %s" (param_type ty) (c_ident n))
                   (List.tl init.Emo_ir.fparams)) )
        | None -> ("emo_value", "void")
      in
      let ctor_line =
        Printf.sprintf "%s %s__new(%s);\n" ret c.Emo_ir.cname params
      in
      put env0 "%s" ctor_line;
      Buffer.add_string defs_h ctor_line;
      List.iter
        (fun (m : Emo_ir.func) ->
          let m_ret, m_params = signature m in
          let line =
            Printf.sprintf "%s %s(%s);\n" m_ret (c_ident m.Emo_ir.fname)
              m_params
          in
          put env0 "%s" line;
          Buffer.add_string defs_h line)
        c.Emo_ir.cmethods;
      (* the dynamic-convention thunks runtime dispatch goes through *)
      List.iter
        (fun (m : Emo_ir.func) ->
          put env0 "static emo_value %s__dyn(emo_value, const emo_value *);\n"
            (c_ident m.Emo_ir.fname))
        c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  (* The forward declarations move ahead of the wrappers in the final
     assembly; the rest of the emission continues in the main buffer. *)
  env0.buf <- buf;
  (* Struct shapes first: every tuple- or struct-typed foreign parameter
     and result registers its layout, and the typedefs land in main.c
     and emo_defs.h ahead of the externs that reference them — a shim
     compiles against the real shapes. *)
  let typedefs = Buffer.create 512 in
  List.iter
    (fun (f : Emo_ir.func) ->
      match f.Emo_ir.fforeign with
      | None -> ()
      | Some _ -> (
          List.iter
            (fun (_, t) ->
              match t with
              | (Emo_check.TupleType _ | Emo_check.StructType _) as shape ->
                  ignore (register_shape env0 typedefs shape);
                  let key = shape_key env0 shape in
                  if not (List.mem key !shape_param_keys) then
                    shape_param_keys := !shape_param_keys @ [ key ]
              | _ -> ())
            f.Emo_ir.fparams;
          match f.Emo_ir.fresult with
          | (Emo_check.TupleType _ | Emo_check.StructType _) as shape ->
              ignore (register_shape env0 typedefs shape);
              let key = shape_key env0 shape in
              if not (List.mem key !shape_result_keys) then
                shape_result_keys := !shape_result_keys @ [ key ]
          | _ -> ()))
    program.pfuncs;
  Buffer.add_buffer buf typedefs;
  Buffer.add_string buf "\n";
  Buffer.add_buffer defs_h typedefs;
  Buffer.add_string defs_h "\n";
  (* Foreign defs: the C symbol declarations — the direct ABI. They
     also land in emo_defs.h, so a shim's definitions are checked
     against the compiler's declarations at cc time. A parameter whose
     type names a single-method interface expands to the callback
     pair: the function pointer (the method's parameters marshaled,
     plus the trailing void *userdata) and the userdata pointer,
     adjacent and in that order. A tuple- or struct-typed parameter
     crosses as its struct, by value. *)
  let foreign_c_params (pname : string) (t : Emo_check.t) : string list =
    match t with
    | Emo_check.InterfaceType iname ->
        let _mname, mparams, mret = cb_sig env0 iname in
        let inner =
          List.mapi
            (fun i (_, pt) -> Printf.sprintf "%s __p%d" (foreign_c_type pt) i)
            mparams
          @ [ "void *userdata" ]
        in
        [
          Printf.sprintf "%s (*%s_cb)(%s)" (foreign_c_type mret) (c_ident pname)
            (String.concat ", " inner);
          Printf.sprintf "void *%s_data" (c_ident pname);
        ]
    | Emo_check.TupleType _ | Emo_check.StructType _ -> [ shape_name env0 t ]
    | t -> [ foreign_c_type t ]
  in
  let foreign_c_result (t : Emo_check.t) : string =
    match t with
    | Emo_check.TupleType _ | Emo_check.StructType _ -> shape_name env0 t
    | t -> foreign_c_type t
  in
  List.iter
    (fun (f : Emo_ir.func) ->
      match f.Emo_ir.fforeign with
      | None -> ()
      | Some symbol ->
          let params =
            match f.Emo_ir.fparams with
            | [] -> "void"
            | ps ->
                ps
                |> List.concat_map (fun (pname, t) -> foreign_c_params pname t)
                |> String.concat ", "
          in
          let line =
            Printf.sprintf "extern %s %s(%s);\n"
              (foreign_c_result f.Emo_ir.fresult)
              symbol params
          in
          put env0 "%s" line;
          Buffer.add_string defs_h line)
    program.pfuncs;
  put env0 "\n";
  (* The callback trampolines, after the externs and before any def
     body: static, referenced only as function-pointer arguments. *)
  let cb_buf = Buffer.create 1024 in
  List.iter
    (fun (f : Emo_ir.func) ->
      match f.Emo_ir.fforeign with
      | None -> ()
      | Some _ ->
          List.iter
            (fun (_, t) ->
              match t with
              | Emo_check.InterfaceType iname ->
                  emit_cb_trampoline cb_buf cb_sigs_tbl iname
              | _ -> ())
            f.Emo_ir.fparams)
    program.pfuncs;
  Buffer.add_buffer buf cb_buf;
  (* The struct converters, after the typedefs and before any def
     body: build flattens the argument word into the struct, make
     rebuilds the tuple word from a returned struct. *)
  emit_shape_converters buf;
  (* Interface contracts and struct vtables. *)
  List.iter
    (fun (name, sigs) ->
      let table = Printf.sprintf "iface_%s_sigs" (c_ident name) in
      put env0 "EMO_META_UNUSED static const emo_method_sig %s[] = {%s};\n"
        table
        (String.concat ", "
           (List.map
              (fun (m, a) -> Printf.sprintf "{ %s, %d, NULL }" (c_string m) a)
              sigs));
      put env0
        "EMO_META_UNUSED static const emo_iface iface_%s = { %s, %d, %s };\n\n"
        (c_ident name) (c_string name) (List.length sigs) table)
    program.pinterfaces;
  let emit_vtable (is_class : bool) (c : Emo_ir.struct_) : unit =
    let methods =
      List.map
        (fun (m : Emo_ir.func) ->
          let n = String.length c.Emo_ir.cname + 2 in
          let stripped =
            if
              String.starts_with ~prefix:(c.Emo_ir.cname ^ "__")
                m.Emo_ir.fname
            then String.sub m.Emo_ir.fname n (String.length m.Emo_ir.fname - n)
            else m.Emo_ir.fname
          in
          let n = String.length stripped in
          let display =
            if n >= 2 && String.sub stripped (n - 2) 2 = "_q" then
              String.sub stripped 0 (n - 2) ^ "?"
            else stripped
          in
          (display, List.length m.Emo_ir.fparams - 1, m))
        c.Emo_ir.cmethods
    in
    let fs = fields_of c in
    if methods <> [] then
      put env0 "static const emo_method_sig vt_%s_methods[] = {%s};\n"
        c.Emo_ir.cname
        (String.concat ", "
           (List.map
              (fun (n, a, m) ->
                Printf.sprintf "{ %s, %d, &%s__dyn }" (c_string n) a
                  (c_ident m.Emo_ir.fname))
              methods));
    if fs <> [] then
      put env0 "static const char *const vt_%s_fields[] = {%s};\n"
        c.Emo_ir.cname
        (String.concat ", " (List.map c_string fs));
    put env0
      "static const emo_vtable vt_%s = { %s, %d, %s, %d, %s, %s };\n\n"
      c.Emo_ir.cname
      (c_string c.Emo_ir.cdisplay)
      (List.length methods)
      (if methods = [] then "NULL"
       else Printf.sprintf "vt_%s_methods" c.Emo_ir.cname)
      (List.length fs)
      (if fs = [] then "NULL"
       else Printf.sprintf "vt_%s_fields" c.Emo_ir.cname)
      (if is_class then "true" else "false")
  in
  List.iter (emit_vtable false) program.pstructs;
  List.iter (emit_vtable true) program.pclasses;
  (* Definitions. *)
  List.iter
    (fun f ->
      if f.Emo_ir.fforeign = None && not (in_cluster f.Emo_ir.fname) then
        emit_single env0 f)
    program.pfuncs;
  List.iteri
    (fun i members -> emit_cluster env0 i (member_funcs members))
    clusters;
  List.iter (emit_ctor env0) (program.pstructs @ program.pclasses);
  List.iter
    (fun (c : Emo_ir.struct_) ->
      List.iter
        (fun m -> emit_single env0 ~fstruct:(Some c.Emo_ir.cname) m)
        c.Emo_ir.cmethods;
      List.iter (emit_thunk env0 c) c.Emo_ir.cmethods)
    (program.pstructs @ program.pclasses);
  List.iter
    (fun g ->
      match Hashtbl.find_opt funcs_tbl g with
      | Some f -> emit_def_thunk env0 f
      | None -> ())
    globals;
  (* The entry module's top level runs in the root process's fiber;
     every generated main ends in the scheduler loop. *)
  let env =
    {
      env0 with
      fresh = 0;
      scope = [];
      in_main = true;
      fresult = Emo_check.Void;
      loops = [];
      cells = [];
      captured = captured_names program.pinit;
    }
  in
  put env "static void emo_root_entry(void) {\n";
  put env "  emo_pool_enter();\n";
  (* The module-level `var`s initialize in declaration order before the
     entry's own top level, mirroring the interpreter: each initializer
     evaluates once, and the cell retains its own claim of the value. *)
  List.iter
    (fun (g, init) ->
      let v = as_dyn env init in
      let cg = c_ident g in
      put env "  {\n    emo_value __ginit = %s;\n" v;
      put env "    emo_retain(__ginit);\n";
      put env "    emo_release(%s);\n    %s = __ginit;\n  }\n" cg cg)
    program.Emo_ir.pglobals;
  emit_stmts env program.pinit;
  put env "  emo_drain();\n  emo_pool_exit();\n";
  put env "}\n\n";
  put env "int main(int argc, char **argv) {\n";
  put env "  emo_args_set(argc, argv);\n";
  put env "  emo_startup();\n";
  put env "  (void)emo_spawn_process(emo_root_entry, INT64_C(0), NULL);\n";
  put env "  emo_scheduler_run();\n";
  put env "  return 0;\n}\n";
  (* Assembly: the header, then the closure declarations and
     definitions, then the bodies that take their addresses. *)
  let decls = String.concat "\n" (List.rev env0.closure_decls) in
  ( Printf.sprintf "%s%s\n%s%s\n%s" (Buffer.contents head)
      (Buffer.contents forward) decls
      (Buffer.contents env0.closures)
      (Buffer.contents buf),
    Buffer.contents defs_h,
    !uses_tls )
