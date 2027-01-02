(* Tree-walking evaluator. Values are dynamically tagged; environments form a
   lexical chain that closures capture by reference. Runtime errors are
   diagnostics with spans, in the E3xxx code range. *)

module Ast = Emo_ast

(* The environment frame's table, functorized over String: every variable
   read, bind, and assign walks it, and the polymorphic table's generic
   compare dispatch showed in every profile — the String functor answers
   its bucket scans with the string compare directly. Keys are always
   the identifiers themselves. *)
module Frame_tbl = Hashtbl.Make (String)

(* The compiled-body caches key on physical identity: the same AST body
   stages once no matter how many times a lambda expression re-evaluates,
   and a fresh closure record over an already-staged body lands on that one
   staged copy. Hashing stays structural (bounded), equality stays physical. *)
module Body_key_tbl = Hashtbl.Make (struct
  type t = Ast.param list * Ast.stmt list

  let equal = ( == )
  let hash = Hashtbl.hash
end)

module Item_tbl = Hashtbl.Make (struct
  type t = Ast.item

  let equal = ( == )
  let hash = Hashtbl.hash
end)

exception Error of Emo_support.Diagnostic.t

let error span ?hint code message =
  raise
    (Error
       Emo_support.Diagnostic.
         { severity = Error; code = Some code; message; span; hint })

type value =
  | Int64 of int64
  | Byte of int
  | Float of float
  | Bool of bool
  | Void
  | Char of int (* a Unicode scalar value — one code point *)
  | String of string
  | Bytes of Bytes.t
  | Tuple of value list
  | Array of value array
  | List of emo_list
  | Builder of emo_builder
  | Map of emo_map
  | Box of value ref
  | Atomic of value ref (* the synchronized cell: a handle, never copied *)
  | Ref of int64 ref
    (* the GC heap's rooted cell (docs/gc-heap.md): one word the
       collector can see. The identity lives in the registry below. *)
  | Pid of int (* a process identity, from `do` or `self_pid()` *)
  | TcpConn of conn
  | TcpListener of listener
  | UdpSocket of udp
  | Obj of obj_handle
  | CompiledFn of compiled_fn
  | ArrowBlock of closure
  | BuiltinFn of string
  | RuntimeImplFn of string
  | ForeignFn of string
    (* a `foreign def` binding: inert at load time, E3009 when called *)
  | StructDef of struct_def_value
  | ClassDef of struct_def_value
  | Instance of instance_value
  | ClassInstance of class_instance
  | EnumType of enum_type_value
  | EnumMember of string * string (* type name, member name *)
  | TypeValue of string
  | Module of module_handle
  | EmoGroup of (string * value) list (* a function group's members *)
  | SyntaxTree of syntax_tree
(* a compile-time syntax fragment: the macro model's currency. Such a
         value exists only inside a running macro body; the Syntax group
         binds nowhere else. *)

and syntax_tree =
  | Sx_item of Ast.item (* a whole declaration *)
  | Sx_expr of Ast.expr
  | Sx_stmt of Ast.stmt
  | Sx_param of Ast.param
  | Sx_type of Ast.type_decl
  | Sx_field of Ast.field (* a struct field tree: the field reader's unit *)
  | Sx_seq of syntax_tree list
(* several declarations in order — what a macro application splices *)

and struct_def_value = {
  cname : string;
  cinit : closure option; (* at most one init, per the parser *)
  cmethods : closure Frame_tbl.t; (* built once at the struct definition *)
  builtin_exception : bool; (* the shipped `Exception` struct *)
}

and instance_value = {
  istruct : struct_def_value;
  mutable ifields : (string * value) list;
      (* appended/replaced only by `self.x = ...` inside init; frozen after *)
}

and class_instance = {
  cdef : struct_def_value;
  mutable cfields : (string * value) list;
}

and enum_type_value = { ename : string; emembers : (string * value) list }

(* The networking handles the evaluator hands out: small records describing
   the endpoint, with the live socket state owned by the scheduler driver
   behind the id. The timeout is the endpoint's blocking deadline in
   seconds (0.0 waits indefinitely), set only through `set_timeout` — it is
   never a default. *)
and conn = {
  cid : int;
  cdesc : string; (* the peer, for diagnostics *)
  mutable ctimeout : float;
  mutable cclosed : bool;
}

and listener = {
  lid : int;
  ldesc : string;
  lport : int; (* the requested port; port 0 resolves to the assigned one *)
  lunix : bool; (* a unix-domain listener: `port` is meaningless *)
  mutable ltimeout : float;
  mutable lclosed : bool;
}

and udp = {
  uid : int;
  udesc : string;
  uport : int; (* the bound port; port 0 resolves to the assigned one *)
  mutable utimeout : float;
  mutable uclosed : bool;
}

(* A compiled struct instance: the method table is the backend's compiled
   functions ([arity] and [value list -> value]), the fields live in the
   init window like the interpreter's. *)
and obj_handle = {
  ocname : string; (* the source struct name *)
  mutable ofields : (string * value) list;
  omethods : (string, int * (value list -> value)) Hashtbl.t;
}

(* A compiled function as a first-struct value (arrow blocks, defs passed
   around). [fdesc] names it for diagnostics. *)
and compiled_fn = { fdesc : string; farity : int; fapply : value list -> value }

and closure = {
  def_name : string; (* "`fib`" or "`<arrow block>`", for diagnostics *)
  params : Ast.param list;
  body : Ast.stmt list;
  env : env;
  void_ok : bool;
      (* the body may end without `return` — a def with no return type
         (Void) and any arrow block; the checker rejects stray returns in
         these, so falling off the end yields Void instead of an error *)
  mutable code : scode array option;
      (* the body staged into closures; [None] until the first call, then
         fetched from the shared cache keyed on the body itself *)
}

and module_handle = {
  mpath : string list; (* normalized module path, e.g. ["shop"; "order"] *)
  mchildren : (string * string list) list; (* name → child module path *)
  mutable menv : env option; (* the namespace once its items have run *)
  mutable loading : bool; (* cycle guard while items are running *)
}

(* The List deque: a doubly-linked chain with O(1) push and pop at both
   ends. The identity is the record, so mutation is visible through every
   alias — the same shape a Box takes. *)
and emo_list = {
  mutable lhead : emo_list_node option;
  mutable ltail : emo_list_node option;
  mutable lsize : int;
}

and emo_list_node = {
  lval : value;
  mutable lprev : emo_list_node option;
  mutable lnext : emo_list_node option;
}

(* The ArrayBuilder: a flat element buffer under construction that
   doubles when it fills. The identity is the record, so mutation is
   visible through every alias — the same shape a Box and a List take. *)
and emo_builder = { mutable bitems : value array; mutable bsize : int }

and emo_map = {
  entries : (value, value) Hashtbl.t;
      (* hash table over the primitive key types; keys are validated
         before insertion, so structural hashing never meets a closure *)
  mutable order : value list; (* the keys, REVERSED insertion order *)
}

and env = { frame : binding Frame_tbl.t; parent : env option }
and binding = { mutable bound : value; mutable_ : bool }

(* The staged shapes: an expression's compiled read and a statement's
   compiled effect, both taking the frame they run against. *)
and code = env -> value
and scode = env -> unit

(* A method call's argument source: the count answers arity checks before
   anything evaluates, and each arm pulls the arguments lazily exactly
   where the tree walk did — named-keeping or positional-only. *)
and method_args = {
  ma_count : int;
  ma_named : env -> (string option * value) list;
  ma_positional : env -> value list;
}

(* Splits on a (possibly multi-character) separator. *)
let split_on_string sep s =
  let seplen = String.length sep in
  let last = String.length s - seplen in
  let rec find j =
    if j > last then None
    else if String.sub s j seplen = sep then Some j
    else find (j + 1)
  in
  let rec go i acc =
    match find i with
    | Some j -> go (j + seplen) (String.sub s i (j - i) :: acc)
    | None -> List.rev (String.sub s i (String.length s - i) :: acc)
  in
  go 0 []

(* One Char per Unicode scalar value, in order. Malformed UTF-8 is the
   named failure — nothing is repaired into U+FFFD. *)
let string_chars span (s : string) : value =
  let out = ref [] in
  let i = ref 0 in
  while !i < String.length s do
    match Emo_support.Utf8.decode_at s !i with
    | Some (cp, width) ->
        out := Char cp :: !out;
        i := !i + width
    | None ->
        error span "E3007"
          (Printf.sprintf "the String is not valid UTF-8 at byte %d" !i)
  done;
  Array (Array.of_list (List.rev !out))

(* Decimal only, optional minus, no separators or exponents: `1_000`,
   `0x10`, and `+5` are not integers here. *)
let parse_decimal s =
  let body =
    if String.length s > 0 && s.[0] = '-' then
      String.sub s 1 (String.length s - 1)
    else s
  in
  if body = "" || not (String.for_all (fun c -> c >= '0' && c <= '9') body) then
    None
  else Int64.of_string_opt s

let parse_float64 s =
  let n = String.length s in
  let is_digit c = c >= '0' && c <= '9' in
  let rec digits i = if i < n && is_digit s.[i] then digits (i + 1) else i in
  let i = if n > 0 && s.[0] = '-' then 1 else 0 in
  let int_end = digits i in
  if int_end = i then None
  else
    let after_frac, ok =
      if int_end < n && s.[int_end] = '.' then
        let frac_end = digits (int_end + 1) in
        (frac_end, frac_end > int_end + 1)
      else (int_end, true)
    in
    if not ok then None
    else
      let end_i, exp_ok =
        if after_frac < n && (s.[after_frac] = 'e' || s.[after_frac] = 'E') then
          let j0 = after_frac + 1 in
          let j0 =
            if j0 < n && (s.[j0] = '+' || s.[j0] = '-') then j0 + 1 else j0
          in
          let exp_end = digits j0 in
          (exp_end, exp_end > j0)
        else (after_frac, true)
      in
      if (not exp_ok) || end_i <> n then None
      else
        match float_of_string_opt s with
        | Some f when Float.is_finite f -> Some f
        | _ -> None

(* A float answer: the value a float operation hands back. A non-finite
   answer refuses — an infinity or a NaN is not a value in Emo, so no
   target may answer one; IEEE hardware would
   hand back an infinity where the arithmetic left the range. *)
let float_answer span f =
  if Float.is_finite f then Float f else error span "E3015" "float overflow"

let type_name = function
  | Int64 _ -> "Int64"
  | Byte _ -> "Byte"
  | Float _ -> "Float64"
  | Bool _ -> "Bool"
  | Void -> "Void"
  | Char _ -> "Char"
  | String _ -> "String"
  | Bytes _ -> "Bytes"
  | Tuple _ -> "Tuple"
  | Array _ -> "Array"
  | List _ -> "List"
  | Builder _ -> "ArrayBuilder"
  | Map _ -> "Map"
  | Box _ -> "Box"
  | Atomic _ -> "Atomic"
  | Ref _ -> "Ref"
  | Pid _ -> "Pid"
  | TcpConn _ -> "TcpConn"
  | TcpListener _ -> "TcpListener"
  | UdpSocket _ -> "UdpSocket"
  | Obj o -> o.ocname
  | CompiledFn _ -> "an arrow block"
  | ArrowBlock _ -> "an arrow block"
  | BuiltinFn _ -> "a builtin"
  | RuntimeImplFn _ -> "a runtime implementation"
  | ForeignFn _ -> "a foreign definition"
  | StructDef _ -> "a struct"
  | ClassDef _ -> "a class"
  | Instance _ -> "an instance"
  | ClassInstance _ -> "an instance"
  | EnumType _ -> "an enum"
  | EnumMember _ -> "an enum member"
  | TypeValue _ -> "a type"
  | Module _ -> "a module"
  | EmoGroup _ -> "a function group"
  | SyntaxTree _ -> "a syntax tree"

(* A declared type's own spelling, the way the source wrote it — the
   expected half of a runtime argument's sentence. *)
let type_spelling = Ast.type_spelling

(* The runtime half of a signature's promise: the checker refuses every
   argument it can prove wrong; a value that reached the call through
   unknown-typed code answers here, at the call, with the same words.
   Shallow by design: the tags one `param_type` can pin — a scalar by
   its name, a container by its shape, no element walk — and no declared
   name it cannot pin, so a struct, an interface, an enum, or a type
   parameter checks nothing, the way the gradual rule demands. *)
let param_refuses (p : Ast.param) (v : value) : string option =
  let mismatch expected =
    Printf.sprintf "argument `%s` expects %s, got %s" p.Ast.param_name expected
      (type_name v)
  in
  let refuses (name : string) (v : value) : bool =
    match (name, v) with
    | "Int64", Int64 _
    | "Float64", Float _
    | "Bool", Bool _
    | "String", String _
    | "Char", Char _
    | "Byte", Byte _
    | "Pid", Pid _
    | "Bytes", Bytes _
    | "Array", Array _
    | "List", List _
    | "Map", Map _
    | "Box", Box _
    | "Atomic", Atomic _
    | "ArrayBuilder", Builder _
    | "TcpConn", TcpConn _
    | "TcpListener", TcpListener _
    | "UdpSocket", UdpSocket _ ->
        false
    | ( ( "Int64" | "Float64" | "Bool" | "String" | "Char" | "Byte" | "Pid"
        | "Bytes" | "Array" | "List" | "Map" | "Box" | "Atomic" | "ArrayBuilder"
        | "TcpConn" | "TcpListener" | "UdpSocket" ),
        _ ) ->
        true
    | _ -> false
  in
  let declared = p.Ast.param_type.Ast.type_desc in
  match (declared, v) with
  | Ast.Named_type n, _ when refuses n v -> Some (mismatch n)
  | Ast.Applied_type (n, _), _ when refuses n v ->
      Some (mismatch (type_spelling p.Ast.param_type))
  | Ast.Tuple_type ts, Tuple vs when List.length ts = List.length vs -> None
  | Ast.Tuple_type ts, Tuple vs ->
      Some
        (Printf.sprintf "argument `%s` expects %s, got a tuple of %d elements"
           p.Ast.param_name
           (type_spelling p.Ast.param_type)
           (List.length vs))
  | Ast.Tuple_type _, _ -> Some (mismatch (type_spelling p.Ast.param_type))
  | _ -> None

let rec equal_value a b =
  match (a, b) with
  | Int64 x, Int64 y -> Int64.equal x y
  | Byte x, Byte y -> Int.equal x y
  | Float x, Float y -> x = y
  | Bool x, Bool y -> Bool.equal x y
  | Void, Void -> true
  | Char x, Char y -> Int.equal x y
  | String x, String y -> String.equal x y
  | Bytes x, Bytes y -> Bytes.equal x y
  | Tuple xs, Tuple ys ->
      List.length xs = List.length ys && List.for_all2 equal_value xs ys
  | Array xs, Array ys ->
      Array.length xs = Array.length ys
      &&
      let ok = ref true in
      Array.iteri (fun i x -> if not (equal_value x ys.(i)) then ok := false) xs;
      !ok
  | List x, List y ->
      let rec go a b =
        match (a, b) with
        | None, None -> true
        | Some na, Some nb ->
            equal_value na.lval nb.lval && go na.lnext nb.lnext
        | _ -> false
      in
      go x.lhead y.lhead
  | Builder x, Builder y ->
      x.bsize = y.bsize
      &&
      let ok = ref true in
      for i = 0 to x.bsize - 1 do
        if not (equal_value x.bitems.(i) y.bitems.(i)) then ok := false
      done;
      !ok
  | Map x, Map y ->
      Hashtbl.length x.entries = Hashtbl.length y.entries
      && List.for_all
           (fun k ->
             match Hashtbl.find_opt y.entries k with
             | Some v -> equal_value (Hashtbl.find x.entries k) v
             | None -> false)
           (map_keys x)
  | Box x, Box y -> equal_value !x !y
  | Atomic x, Atomic y -> equal_value !x !y
  | Ref x, Ref y -> Int64.equal !x !y
  | Pid x, Pid y -> Int.equal x y
  | TcpConn x, TcpConn y -> Int.equal x.cid y.cid
  | TcpListener x, TcpListener y -> Int.equal x.lid y.lid
  | UdpSocket x, UdpSocket y -> Int.equal x.uid y.uid
  | Obj x, Obj y ->
      String.equal x.ocname y.ocname
      && List.length x.ofields = List.length y.ofields
      && List.for_all2
           (fun (nx, vx) (ny, vy) -> String.equal nx ny && equal_value vx vy)
           x.ofields y.ofields
  | CompiledFn x, CompiledFn y -> String.equal x.fdesc y.fdesc
  | EnumMember (t, m), EnumMember (t', m') ->
      String.equal t t' && String.equal m m'
  | EnumType x, EnumType y -> String.equal x.ename y.ename
  | StructDef x, StructDef y -> x == y (* a declaration is an identity *)
  | ClassDef x, ClassDef y -> x == y
  | ClassInstance x, ClassInstance y -> x == y (* identity equality *)
  | Module x, Module y -> x == y (* a module is a namespace identity *)
  | TypeValue x, TypeValue y -> String.equal x y
  | Instance x, Instance y ->
      String.equal x.istruct.cname y.istruct.cname
      && List.length x.ifields = List.length y.ifields
      && List.for_all2
           (fun (nx, vx) (ny, vy) -> String.equal nx ny && equal_value vx vy)
           x.ifields y.ifields
  | ArrowBlock x, ArrowBlock y -> x == y (* closures are identities *)
  | BuiltinFn x, BuiltinFn y -> String.equal x y
  | RuntimeImplFn x, RuntimeImplFn y -> String.equal x y
  | ForeignFn x, ForeignFn y -> String.equal x y
  | _ -> false

(* The map's key rule and its insertion order live beside equality:
   keys are the primitive types whose equality and hash every runtime
   agrees on, and both relations read the same order list. *)
and map_key_ok (k : value) : bool =
  match k with
  | String _ | Int64 _ | Byte _ | Bool _ | Char _ | Float _ -> true
  | _ -> false

and map_keys (m : emo_map) : value list = List.rev m.order

(* The sort's three-way compare. Floats answer `<` twice, then the NaN
   rule: a NaN sorts after every number, two NaNs equal — a total
   order, so every stable sort agrees on it. Strings answer byte
   order, which is the order the other string primitives speak. *)
and emo_scalar_compare (a : value) (b : value) : int =
  match (a, b) with
  | Int64 x, Int64 y -> Int64.compare x y
  | Float x, Float y ->
      if x < y then -1
      else if y < x then 1
      else if x <> x then if y <> y then 0 else 1
      else if y <> y then -1
      else 0
  | String x, String y -> String.compare x y
  | Byte x, Byte y -> Int.compare x y
  | Char x, Char y -> Int.compare x y
  | Bool x, Bool y -> Int.compare (if x then 1 else 0) (if y then 1 else 0)
  | _ -> 0

and emo_array_sort (xs : value array) : value array =
  xs |> Array.to_list |> List.stable_sort emo_scalar_compare |> Array.of_list

let global_env () =
  let env = { frame = Frame_tbl.create 16; parent = None } in
  (* The language's own built-ins: the bare names every frame carries. *)
  Frame_tbl.replace env.frame "println"
    { bound = BuiltinFn "println"; mutable_ = false };
  Frame_tbl.replace env.frame "printf"
    { bound = BuiltinFn "printf"; mutable_ = false };
  Frame_tbl.replace env.frame "self_pid"
    { bound = BuiltinFn "self_pid"; mutable_ = false };
  Frame_tbl.replace env.frame "halt"
    { bound = BuiltinFn "halt"; mutable_ = false };
  Frame_tbl.replace env.frame "fence"
    { bound = BuiltinFn "fence"; mutable_ = false };
  (* The raw-memory builtins (docs/raw-memory.md): the interpreter owns
     no address space, so every call is the named refusal — the checker
     already refuses on every hosted target (E4028); these arms are the
     defense for any unchecked path. *)
  Frame_tbl.replace env.frame "peek8"
    { bound = BuiltinFn "peek8"; mutable_ = false };
  Frame_tbl.replace env.frame "poke8"
    { bound = BuiltinFn "poke8"; mutable_ = false };
  Frame_tbl.replace env.frame "peek64"
    { bound = BuiltinFn "peek64"; mutable_ = false };
  Frame_tbl.replace env.frame "poke64"
    { bound = BuiltinFn "poke64"; mutable_ = false };
  Frame_tbl.replace env.frame "peek32"
    { bound = BuiltinFn "peek32"; mutable_ = false };
  Frame_tbl.replace env.frame "poke32"
    { bound = BuiltinFn "poke32"; mutable_ = false };
  Frame_tbl.replace env.frame "device_wait"
    { bound = BuiltinFn "device_wait"; mutable_ = false };
  Frame_tbl.replace env.frame "device_wake"
    { bound = BuiltinFn "device_wake"; mutable_ = false };
  Frame_tbl.replace env.frame "gate_post"
    { bound = BuiltinFn "gate_post"; mutable_ = false };
  Frame_tbl.replace env.frame "ecall"
    { bound = BuiltinFn "ecall"; mutable_ = false };
  Frame_tbl.replace env.frame "fork_self"
    { bound = BuiltinFn "fork_self"; mutable_ = false };
  Frame_tbl.replace env.frame "user_spawn"
    { bound = BuiltinFn "user_spawn"; mutable_ = false };
  Frame_tbl.replace env.frame "user_replace"
    { bound = BuiltinFn "user_replace"; mutable_ = false };
  Frame_tbl.replace env.frame "gate_reply"
    { bound = BuiltinFn "gate_reply"; mutable_ = false };
  Frame_tbl.replace env.frame "gate_reply_waiting"
    { bound = BuiltinFn "gate_reply_waiting"; mutable_ = false };
  Frame_tbl.replace env.frame "pid_num"
    { bound = BuiltinFn "pid_num"; mutable_ = false };
  Frame_tbl.replace env.frame "pid_at"
    { bound = BuiltinFn "pid_at"; mutable_ = false };
  Frame_tbl.replace env.frame "sfence"
    { bound = BuiltinFn "sfence"; mutable_ = false };
  (* The GC heap's doors (docs/gc-heap.md): the interpreter run admits
     them — this environment is the run — and the checker refuses them
     everywhere else (E4032). The arms below implement, there is no
     refusal to defend. *)
  List.iter
    (fun name ->
      Frame_tbl.replace env.frame name
        { bound = BuiltinFn name; mutable_ = false })
    [
      "heap_new";
      "heap_load";
      "heap_store";
      "heap_carve";
      "heap_release";
      "heap_rebind";
      "heap_slide";
      "heap_float_bits";
      "heap_bits_float";
      "float_array_get";
      "float_array_set";
      "struct_get";
      "struct_set";
      "array_len";
      "array_get";
      "array_set";
      "block_kind";
      "block_size";
      "ref_new";
      "ref_read";
      "ref_write";
      "ref_roots";
      "heap_blocks";
      "heap_words";
    ];
  Frame_tbl.replace env.frame "expect_equal"
    { bound = BuiltinFn "expect_equal"; mutable_ = false };
  Frame_tbl.replace env.frame "expect_true"
    { bound = BuiltinFn "expect_true"; mutable_ = false };
  Frame_tbl.replace env.frame "expect_false"
    { bound = BuiltinFn "expect_false"; mutable_ = false };
  Frame_tbl.replace env.frame "expect_fail"
    { bound = BuiltinFn "expect_fail"; mutable_ = false };
  (* The capability types: the language's own types, import-free. *)
  Frame_tbl.replace env.frame "Int64"
    { bound = TypeValue "Int64"; mutable_ = false };
  Frame_tbl.replace env.frame "Byte"
    { bound = TypeValue "Byte"; mutable_ = false };
  Frame_tbl.replace env.frame "Float64"
    { bound = TypeValue "Float64"; mutable_ = false };
  Frame_tbl.replace env.frame "Box"
    { bound = TypeValue "Box"; mutable_ = false };
  Frame_tbl.replace env.frame "Atomic"
    { bound = TypeValue "Atomic"; mutable_ = false };
  Frame_tbl.replace env.frame "Bytes"
    { bound = TypeValue "Bytes"; mutable_ = false };
  Frame_tbl.replace env.frame "List"
    { bound = TypeValue "List"; mutable_ = false };
  Frame_tbl.replace env.frame "ArrayBuilder"
    { bound = TypeValue "ArrayBuilder"; mutable_ = false };
  Frame_tbl.replace env.frame "Map"
    { bound = TypeValue "Map"; mutable_ = false };
  (* The shipped exception struct: `raise Exception.new(message: "boom")`. *)
  Frame_tbl.replace env.frame "Exception"
    {
      bound =
        StructDef
          {
            cname = "Exception";
            cinit = None;
            cmethods = Frame_tbl.create 8;
            builtin_exception = true;
          };
      mutable_ = false;
    };
  (* The built-in result enum: `(R.ok, value)` beside `(R.error, reason)`,
     matched in `case`, no import needed. *)
  Frame_tbl.replace env.frame "R"
    {
      bound =
        EnumType
          {
            ename = "R";
            emembers =
              [
                ("ok", EnumMember ("R", "ok"));
                ("error", EnumMember ("R", "error"));
              ];
          };
      mutable_ = false;
    };
  Frame_tbl.replace env.frame "P"
    {
      bound =
        EnumType
          { ename = "P"; emembers = [ ("none", EnumMember ("P", "none")) ] };
      mutable_ = false;
    };
  (* The runtime's implementations of the standard library's packages: the
     doors under the compiler's `emo` namespace (`emo.file_read`), never a
     bare name and never a surface. The namespace is one module handle
     whose own frame carries the doors; the module system walks it like
     any other module. *)
  let doors =
    [
      "net_connect";
      "net_listen";
      "net_resolve";
      "net_env";
      "net_udp_bind";
      "net_connect_unix";
      "net_listen_unix";
      "net_sendmsg_fd";
      "net_recvmsg_fd";
      "os_shm_open";
      "os_ftruncate";
      "os_sleep_ms";
      "os_pwrite";
      "net_tls_connect";
      "net_tls_connect_insecure";
      "net_listen_tls";
      "net_tls_connect_with";
      "net_tls_wrap";
      "net_listen_tls_with";
      "file_read";
      "file_write";
      "os_getpid";
      "os_getenv";
      "os_getppid";
      "os_fork";
      "os_waitpid";
      "os_waitpid_nohang";
      "os_pipe";
      "os_execv";
      "os__exit";
      "os_open_read";
      "os_open_write";
      "os_open_append";
      "os_lseek";
      "os_stat";
      "os_read";
      "rand_bytes";
      "os_write";
      "os_close";
      "os_list_dir";
      "os_mkdir";
      "os_rmdir";
      "os_unlink";
      "os_rename";
      "os_getcwd";
      "os_chdir";
      "os_dup2";
      "os_execvp";
      "os_isatty";
      "os_argv";
      "os_setenv";
      "os_unsetenv";
      "os_signal_ignore";
      "os_signal_default";
      "os_kill";
      "os_setpgid";
      "os_tty_raw";
      "os_tty_restore";
      "time_now_ms";
      "time_mono_ns";
      "time_sleep_ms";
      "canvas_clear";
      "canvas_rect";
      "canvas_line";
      "canvas_text";
      "canvas_set_clip";
      "canvas_clear_clip";
      "canvas_set_font";
      "canvas_frame_request";
      "canvas_timer_request";
      "canvas_timer_cancel";
      "canvas_input_focus";
      "canvas_input_caret";
      "canvas_size";
      "canvas_image";
      "canvas_stream_open";
      "canvas_stream_close";
      "canvas_event_sink";
      "canvas_pointer_sink";
      "canvas_event_deliver";
      "canvas_event_pointer";
    ]
  in
  let doors_env = { frame = Frame_tbl.create 64; parent = None } in
  List.iter
    (fun name ->
      Frame_tbl.replace doors_env.frame name
        { bound = RuntimeImplFn name; mutable_ = false })
    doors;
  Frame_tbl.replace env.frame "emo"
    {
      bound =
        Module
          {
            mpath = [ "emo" ];
            mchildren = [];
            menv = Some doors_env;
            loading = false;
          };
      mutable_ = false;
    };
  env

(* The restricted profile: hermetic evaluation with a step budget — the same
   machinery serves manifest evaluation and user-facing config files. The
   budget error names the limit, per the README's configuration story. *)
exception Budget_exceeded of int (* the budget that was hit *)

let step_budget : int option ref = ref None
let step_count : int ref = ref 0

(* The curfew: a wall-clock deadline the toolchain hands one run. The
   playground's server gives every interpreted program one, so a runaway
   `while true {}` ends with a named verdict instead of parking its
   connection forever. The language's clock is the time package's, but a
   curfew is toolchain business — the check rides count_step with its
   own Unix.gettimeofday, every curfew_chunk steps answering whether the
   program is past its curfew. The raise unwinds the whole run (the
   scheduler re-raises anything that is not an Emo raise), and the CLI
   renders the verdict and exits 124, the number timeout(1) answers
   too. *)
exception Curfew_exceeded of float (* the curfew, in seconds *)

type curfew = {
  c_deadline : float; (* the wall-clock moment the run must end by *)
  c_chunk : int; (* steps between clock reads *)
  c_seconds : float; (* the curfew itself, for the verdict's message *)
}

let curfew : curfew option ref = ref None
let curfew_steps : int ref = ref 0
let curfew_chunk = 65_536

let set_curfew ~(seconds : float) : unit =
  curfew :=
    Some
      {
        c_deadline = Unix.gettimeofday () +. seconds;
        c_chunk = curfew_chunk;
        c_seconds = seconds;
      }

let clear_curfew () : unit = curfew := None

let count_step () =
  (match !curfew with
  | Some { c_deadline; c_chunk; c_seconds } ->
      incr curfew_steps;
      if !curfew_steps >= c_chunk then begin
        curfew_steps := 0;
        if Unix.gettimeofday () > c_deadline then
          raise (Curfew_exceeded c_seconds)
      end
  | None -> ());
  match !step_budget with
  | Some budget when !step_count >= budget -> raise (Budget_exceeded budget)
  | _ -> step_count := !step_count + 1

(* The compile-time macro profile (docs/macros.md): while a macro body
   runs, every host-touching builtin refuses and the output hook is
   poisoned — a macro is deterministic by construction, with no effect
   system needed to say so. *)
let compile_time : bool ref = ref false
let gensym_counter : int ref = ref 0
let gen_span_counter : int ref = ref 0

(* The syntax constructors build trees whose spans must not collide:
   every node a macro fabricates carries the macro body's span, and the
   span-keyed type tables (CHECK.md, cross-module types) would have two
   decorated structs overwrite each other's entries — found live when
   eq's generated `self.x` typed as the second struct on wasm. Synthetic offsets live in a reserved
   range far past any real
   file (a source file would have to reach a gigabyte); line and col
   stay the macro body's, so diagnostics still point at the constructor
   call. *)
let gen_span (s : Emo_support.Span.t) : Emo_support.Span.t =
  incr gen_span_counter;
  let start = 1_000_000_000 + (10 * !gen_span_counter) in
  { s with Emo_support.Span.start; stop = start + 1 }

let refuse_purity span name =
  error span "E3030"
    (Printf.sprintf
       "`%s` runs at runtime only — a macro body must be deterministic" name)

let host_touched name =
  (String.length name >= 3 && String.sub name 0 3 = "os_")
  || (String.length name >= 5 && String.sub name 0 5 = "time_")
  || name = "rand_bytes"

(* The module system hooks: the project layer installs discovery (a
   normalized module path → handle, with its child module names) and loading
   (a normalized module path → the namespace from running its items). *)
let module_handle_of : (string list -> module_handle option) ref =
  ref (fun _ -> None)

let module_loader : (string list -> env) ref =
  ref (fun path ->
      failwith
        (Printf.sprintf "no module loader for `%s`" (String.concat "." path)))

(* Resolves a bare cross-module type name to its declared value (a
   StructDef or an EnumType): the name binds only in its own module's
   environment, and a bare reference carries no module path to load
   through, so the project layer installs the program's owner index —
   the runtime mirror of the checker's program-wide pre-registration
   (CHECK.md, cross-module types). The declaring module loads on first
   need, like any module reference. *)
let type_owner_of : (string -> value option) ref = ref (fun _ -> None)

(* Ensures a module's items have run exactly once. *)
let ensure_module_loaded h =
  match h.menv with
  | Some _ -> ()
  | None ->
      if h.loading then
        raise
          (Error
             Emo_support.Diagnostic.
               {
                 severity = Error;
                 code = Some "E5003";
                 message =
                   Printf.sprintf "module cycle while loading `%s`"
                     (String.concat "." h.mpath);
                 span =
                   Emo_support.Span.make ~file:"<modules>" ~line:1 ~col:1
                     ~start:0 ~stop:0;
                 hint = None;
               });
      h.loading <- true;
      let env = !module_loader h.mpath in
      h.loading <- false;
      h.menv <- Some env

(* Program output goes to stdout; tests redirect it through [set_output]. *)
let default_output s =
  print_string s;
  flush stdout

let output : (string -> unit) ref = ref default_output
let set_output f = output := f
let reset_output () = output := default_output

(* The canvas package's event sinks: the closures the module registers
   through the sink doors and the host's events re-enter through. The
   interpreter has no host to fire them, so the stepping doors
   (`canvas_event_deliver` / `canvas_event_pointer`) invoke the stored
   closure by hand — the golden's path. *)
let deliver_sink : value option ref = ref None
let pointer_sink : value option ref = ref None

let reset_event_sinks () =
  deliver_sink := None;
  pointer_sink := None

(* The List deque's operations: O(1) push and pop at both ends, and the
   elements front to back. Popping an empty List is a domain error, like
   an out-of-bounds index. *)
let fresh_list () : emo_list = { lhead = None; ltail = None; lsize = 0 }

let list_values (l : emo_list) : value list =
  let rec go node acc =
    match node with None -> List.rev acc | Some n -> go n.lnext (n.lval :: acc)
  in
  go l.lhead []

let list_push_front (l : emo_list) (v : value) : unit =
  let node = { lval = v; lprev = None; lnext = l.lhead } in
  (match l.lhead with
  | Some h -> h.lprev <- Some node
  | None -> l.ltail <- Some node);
  l.lhead <- Some node;
  l.lsize <- l.lsize + 1

let list_push_back (l : emo_list) (v : value) : unit =
  let node = { lval = v; lprev = l.ltail; lnext = None } in
  (match l.ltail with
  | Some t -> t.lnext <- Some node
  | None -> l.lhead <- Some node);
  l.ltail <- Some node;
  l.lsize <- l.lsize + 1

let list_pop_front span (l : emo_list) : value =
  match l.lhead with
  | None -> error span "E3004" "`pop_front` on an empty List"
  | Some node ->
      l.lhead <- node.lnext;
      (match node.lnext with
      | Some n -> n.lprev <- None
      | None -> l.ltail <- None);
      l.lsize <- l.lsize - 1;
      node.lval

let list_pop_back span (l : emo_list) : value =
  match l.ltail with
  | None -> error span "E3004" "`pop_back` on an empty List"
  | Some node ->
      l.ltail <- node.lprev;
      (match node.lprev with
      | Some p -> p.lnext <- None
      | None -> l.lhead <- None);
      l.lsize <- l.lsize - 1;
      node.lval

(* The ArrayBuilder's operations: push at the end for amortized O(1) (the
   buffer doubles when it fills), and `to_array` — a copy, so the builder
   stays free to grow without touching the array it handed out. *)
let fresh_builder () : emo_builder = { bitems = [||]; bsize = 0 }

let builder_push (b : emo_builder) (v : value) : unit =
  if b.bsize = Array.length b.bitems then (
    let cap = Array.length b.bitems in
    let ncap = if cap < 8 then 8 else cap * 2 in
    let items = Array.make ncap v in
    Array.blit b.bitems 0 items 0 cap;
    b.bitems <- items);
  b.bitems.(b.bsize) <- v;
  b.bsize <- b.bsize + 1

let builder_get span (b : emo_builder) (i : value) : value =
  match i with
  | Int64 n when n >= 0L && n < Int64.of_int b.bsize ->
      b.bitems.(Int64.to_int n)
  | Int64 n ->
      error span "E3004"
        (Printf.sprintf
           "index %Ld is out of bounds for a length-%d ArrayBuilder" n b.bsize)
  | v ->
      error span "E3001"
        (Printf.sprintf "the index must be an Int64, got %s" (type_name v))

let builder_to_array (b : emo_builder) : value =
  Array (Array.sub b.bitems 0 b.bsize)

(* The one stringification rule: interpolation, container elements,
   `.to_string()`, and `println` share it, so a String prints bare. The
   REPL's `= value` echo renders the debug form instead, where strings
   stay quoted. An instance renders as its structure dump; a struct's own
   `to_string` method answers only an explicit call. *)
let rec to_string_seen seen v =
  match v with
  | Int64 n -> Int64.to_string n
  | Byte n -> string_of_int n
  | Float f ->
      if Float.is_integer f && Float.abs f < 1e16 then Printf.sprintf "%.1f" f
      else Printf.sprintf "%g" f
  | Bool b -> string_of_bool b
  | Void -> "void"
  | Char c -> Emo_support.Utf8.encode c
  | String s -> s
  | Tuple vs ->
      "(" ^ String.concat ", " (List.map (to_string_seen seen) vs) ^ ")"
  | Array vs ->
      "["
      ^ String.concat ", " (List.map (to_string_seen seen) (Array.to_list vs))
      ^ "]"
  | List l ->
      "List["
      ^ String.concat ", " (List.map (to_string_seen seen) (list_values l))
      ^ "]"
  | Builder b ->
      "ArrayBuilder["
      ^ String.concat ", "
          (List.map (to_string_seen seen)
             (Array.to_list (Array.sub b.bitems 0 b.bsize)))
      ^ "]"
  | Map m ->
      "{"
      ^ String.concat ", "
          (List.map
             (fun k ->
               debug_value_seen seen k ^ ": "
               ^ debug_value_seen seen (Hashtbl.find m.entries k))
             (map_keys m))
      ^ "}"
  | Box _ -> "<box>"
  | Atomic _ -> "<atomic>"
  | Ref _ -> "<ref>"
  | Bytes b -> Printf.sprintf "Bytes[%d]" (Bytes.length b)
  | Pid n -> Printf.sprintf "<pid %d>" n
  | TcpConn c -> Printf.sprintf "<conn %s>" c.cdesc
  | TcpListener l -> Printf.sprintf "<listener %s>" l.ldesc
  | UdpSocket u -> Printf.sprintf "<udp %s>" u.udesc
  | Obj o ->
      let fields =
        String.concat ", "
          (List.map
             (fun (n, fv) -> n ^ ": " ^ debug_value_seen seen fv)
             o.ofields)
      in
      "#" ^ o.ocname ^ "(" ^ fields ^ ")"
  | CompiledFn f -> Printf.sprintf "<block %s>" f.fdesc
  | ArrowBlock _ -> "<arrow block>"
  | BuiltinFn name -> Printf.sprintf "<builtin %s>" name
  | RuntimeImplFn name -> Printf.sprintf "<runtime implementation %s>" name
  | ForeignFn name -> Printf.sprintf "<foreign %s>" name
  | StructDef c -> c.cname
  | ClassDef c -> c.cname
  | Instance i ->
      if
        (* Provisional default format, per the step-06 spec. *)
        i.istruct.builtin_exception
      then
        match List.assoc_opt "message" i.ifields with
        | Some message -> to_string_seen seen message
        | None -> "#Exception()"
      else
        let fields =
          String.concat ", "
            (List.map
               (fun (n, fv) -> n ^ ": " ^ debug_value_seen seen fv)
               i.ifields)
        in
        "#" ^ i.istruct.cname ^ "(" ^ fields ^ ")"
  | ClassInstance c ->
      if List.exists (fun seen_c -> seen_c == c) seen then "<cycle>"
      else
        let fields =
          String.concat ", "
            (List.map
               (fun (n, fv) -> n ^ ": " ^ debug_value_seen (c :: seen) fv)
               c.cfields)
        in
        c.cdef.cname ^ "(" ^ fields ^ ")"
  | EnumType e -> e.ename
  | EnumMember (_, m) -> m
  | TypeValue t -> t
  | Module m -> "<module " ^ String.concat "." m.mpath ^ ">"
  | EmoGroup _ -> "<group>"
  | SyntaxTree _ -> "<syntax tree>"

(* Inside an instance's default rendering, strings show quoted, the
   debug form Utf8.str_quote spells. *)
and debug_value_seen seen v =
  match v with
  | String s -> Emo_support.Utf8.str_quote s
  | Tuple vs ->
      "(" ^ String.concat ", " (List.map (debug_value_seen seen) vs) ^ ")"
  | Array vs ->
      "["
      ^ String.concat ", " (List.map (debug_value_seen seen) (Array.to_list vs))
      ^ "]"
  | List l ->
      "List["
      ^ String.concat ", " (List.map (debug_value_seen seen) (list_values l))
      ^ "]"
  | Builder b ->
      "ArrayBuilder["
      ^ String.concat ", "
          (List.map (debug_value_seen seen)
             (Array.to_list (Array.sub b.bitems 0 b.bsize)))
      ^ "]"
  | Map _ as v -> to_string_seen seen v
  | ClassInstance _ as v -> to_string_seen seen v
  | Instance _ as v -> to_string_seen seen v
  | Obj _ as v -> to_string_seen seen v
  | v -> to_string_seen seen v

let to_string v = to_string_seen [] v
let debug_value v = debug_value_seen [] v

(* A rendering for diagnostics: Strings print in full so an error
   reason is never cut short, while a container past four elements
   collapses to its size so a mismatch report never dumps a whole
   Array. *)
let rec brief_value (v : value) : string =
  let container what wrap xs =
    if List.length xs > 4 then
      Printf.sprintf "a %d-element %s" (List.length xs) what
    else wrap (String.concat ", " (List.map brief_value xs))
  in
  match v with
  | Tuple vs -> container "Tuple" (fun s -> "(" ^ s ^ ")") vs
  | Array vs -> container "Array" (fun s -> "[" ^ s ^ "]") (Array.to_list vs)
  | List l -> container "List" (fun s -> "List[" ^ s ^ "]") (list_values l)
  | Builder b ->
      container "ArrayBuilder"
        (fun s -> "ArrayBuilder[" ^ s ^ "]")
        (Array.to_list (Array.sub b.bitems 0 b.bsize))
  | String s -> Emo_support.Utf8.str_quote s
  | EnumMember (t, m) -> t ^ "." ^ m
  | Int64 _ | Byte _ | Float _ | Bool _ | Void | Char _ -> debug_value v
  | other -> type_name other

(* ---- Map: the mutable, insertion-ordered hash table ----

   Keys are validated at every insertion (see [map_key_ok]), so the
   backing table's structural hashing never meets a closure or an
   instance. Setting an existing key replaces its value and keeps its
   position; the order list stores the keys reversed so insertion stays
   O(1). *)

let map_key_type_error span k =
  error span "E3001"
    (Printf.sprintf
       "a map key must be a String, Int64, Byte, Bool, Char, or Float64; got %s"
       (type_name k))

(* Inserts or replaces; a replacement keeps the key's position. *)
let map_set span (m : emo_map) k v =
  if not (map_key_ok k) then map_key_type_error span k;
  if Hashtbl.mem m.entries k then Hashtbl.replace m.entries k v
  else (
    Hashtbl.add m.entries k v;
    m.order <- k :: m.order)

let map_get span (m : emo_map) k =
  if not (map_key_ok k) then map_key_type_error span k;
  match Hashtbl.find_opt m.entries k with
  | Some v -> v
  | None ->
      error span "E3004"
        (Printf.sprintf "no key %s in this Map" (debug_value k))

let fresh_map () : emo_map = { entries = Hashtbl.create 8; order = [] }

(* Interfaces have no runtime artifact beyond this registry: `x.is(T)`
   checks the receiver's struct against the declared method shapes. *)
let interface_registry : (string, (string * int) list) Hashtbl.t =
  Hashtbl.create 8

(* Function groups are project-global at runtime: a group defined in
   one module is callable from another module's processes. *)
let group_registry : (string, (string * value) list) Hashtbl.t ref =
  ref (Hashtbl.create 8)

(* A program run starts with fresh program-wide registries: the project
   layer calls this before installing its module hooks, and single-file
   runs reset inline. *)
(* ---- The GC heap (docs/gc-heap.md) ----

   One arena of words; the machine object model the collector in Emo
   manages. Blocks are bound ranges the allocator — the gc package's
   own free list, in Emo — carves and releases through the doors; the
   interpreter keeps the arena, the binding of header offsets to
   blocks, and the checked field access. A handle word carries the
   header's offset and the block's generation:
   [gen << 42 | offset << 1 | 1] — odd is a reference, as everywhere,
   and the generation makes a stale handle the loud end even after
   the space it named was released and bound again. The header word
   at slot 0 packs magic, kind, generation, the collector's mark bit,
   and the logical size; the data sits in slots 1..n. A target whose
   memory is real answers the same doors over a granted region. *)

let gc_kind_struct = 1L
let gc_kind_array = 2L
let gc_kind_floats = 3L
(* a float array: every data slot is raw Float64 bits — no parity, no
   references, and the collector traces the block without walking it *)

(* The word counts: an arena holds at most 2^41 words (the handle's
   offset field), a block at most 2^23 - 1 (the header's size field) —
   the loud end past either. *)
let gc_arena_cap = Int64.shift_left 1L 41
let gc_block_cap = Int64.shift_left 1L 23
let gc_magic = 0xC0DEL
let gc_mark_bit = Int64.shift_left 1L 23
let gc_size_mask = Int64.pred (Int64.shift_left 1L 23)
let gc_gen_mask = Int64.pred (Int64.shift_left 1L 22)
let gc_offset_mask = Int64.pred (Int64.shift_left 1L 41)

type gc_block = {
  mutable gkind : int64; (* gc_kind_struct or gc_kind_array *)
  mutable gsize : int64; (* the data words; the header rides on top *)
  mutable ggen : int64;
  mutable goffset : int64; (* the header's word offset in the arena *)
}

let gc_created : bool ref = ref false
let gc_arena : int64 array ref = ref [||]
let gc_bound : (int64, gc_block) Hashtbl.t = Hashtbl.create 64

(* The roots: every [Ref] value's cell, weakly held. The host's own
   collector is the liveness oracle — when the program drops its last
   reference to a root, the cell dies and the slot empties at the next
   major cycle. A ref holding the registry keeps resets and growths
   swapping wholesale, no slot-clearing ceremony. *)
let gc_roots : int64 ref Weak.t ref = ref (Weak.create 64)

let gc_root_add cell =
  let ar = !gc_roots in
  let len = Weak.length ar in
  let rec free_slot i =
    if i >= len then None
    else if Weak.check ar i then free_slot (i + 1)
    else Some i
  in
  match free_slot 0 with
  | Some slot -> Weak.set ar slot (Some cell)
  | None ->
      (* No empty slot: grow into a registry twice the size, dropping
         whatever the host has collected on the way. *)
      let fresh = Weak.create (len * 2) in
      let next = ref 0 in
      for i = 0 to len - 1 do
        match Weak.get ar i with
        | Some live ->
            Weak.set fresh !next (Some live);
            incr next
        | None -> ()
      done;
      Weak.set fresh !next (Some cell);
      gc_roots := fresh

(* (Re)initializes the GC heap for one program run. *)
let reset_gc_heap () =
  gc_created := false;
  gc_arena := [||];
  Hashtbl.reset gc_bound;
  gc_roots := Weak.create 64

let gc_handle_of offset gen =
  Int64.logor
    (Int64.logor (Int64.shift_left gen 42) (Int64.shift_left offset 1))
    1L

(* Decodes a handle to its bound block, loudly otherwise: an even
   word, an unknown offset, and a generation the binding outgrew are
   the same stale-handle end. *)
let gc_live span door w =
  if Int64.logand w 1L = 0L then
    error span "E3050"
      (Printf.sprintf
         "`%s` does not name a block: the word is even, but a handle is odd"
         door);
  let offset = Int64.logand (Int64.shift_right_logical w 1) gc_offset_mask in
  let gen = Int64.shift_right_logical w 42 in
  match Hashtbl.find_opt gc_bound offset with
  | Some b when b.ggen = gen -> b
  | Some _ ->
      error span "E3050"
        (Printf.sprintf "`%s` reaches a stale handle — the binding has moved on"
           door)
  | None ->
      error span "E3050" (Printf.sprintf "`%s` does not name a live block" door)

let gc_kind_of span door b want =
  if b.gkind <> want then
    error span "E3051"
      (Printf.sprintf "`%s` reaches a %s block" door
         (if b.gkind = gc_kind_array then "array" else "struct"))

(* Slots are raw: 0 is the header, the data sits in 1..n. The struct and
   array accessors in the gc package shift, the doors stay honest. *)
let gc_slot span door b i =
  if Int64.compare i 0L < 0 || Int64.compare i b.gsize > 0 then
    error span "E3052"
      (Printf.sprintf "`%s` reaches slot %s, but the block holds slots 0..%s"
         door (Int64.to_string i) (Int64.to_string b.gsize))

let gc_word_load span door addr =
  if
    (not !gc_created)
    || Int64.compare addr 0L < 0
    || Int64.compare addr (Int64.of_int (Array.length !gc_arena)) >= 0
  then
    error span "E3052"
      (Printf.sprintf "`%s` reaches word %s outside the arena" door
         (Int64.to_string addr));
  !gc_arena.(Int64.to_int addr)

let gc_word_store span door addr w =
  if
    (not !gc_created)
    || Int64.compare addr 0L < 0
    || Int64.compare addr (Int64.of_int (Array.length !gc_arena)) >= 0
  then
    error span "E3052"
      (Printf.sprintf "`%s` reaches word %s outside the arena" door
         (Int64.to_string addr));
  !gc_arena.(Int64.to_int addr) <- w

let gc_header_of kind gen size =
  Int64.logor gc_magic
    (Int64.logor (Int64.shift_left kind 46)
       (Int64.logor (Int64.shift_left gen 24) size))

(* The generation grows with every binding of an offset, so a handle
   minted before a release dies at the next binding of the same words. *)
let gc_next_gen offset =
  match Hashtbl.find_opt gc_bound offset with
  | Some old ->
      let g = Int64.add old.ggen 1L in
      if Int64.compare g gc_gen_mask > 0 then 1L else g
  | None -> 1L

let gc_carve span addr n kind =
  if not !gc_created then
    error span "E3050" "`heap_carve` reaches a heap no `heap_new` has made";
  if kind <> gc_kind_struct && kind <> gc_kind_array && kind <> gc_kind_floats
  then error span "E3051" "`heap_carve` refuses a kind that is not 1, 2, or 3";
  if Int64.compare n 0L < 0 then
    error span "E3054" "the GC heap refuses a negative size";
  if Int64.compare n gc_block_cap >= 0 then
    error span "E3055" "the block is past the GC heap's size guard";
  let len = Int64.of_int (Array.length !gc_arena) in
  let physical = Int64.succ n in
  if
    Int64.compare addr 0L < 0 || Int64.compare (Int64.add addr physical) len > 0
  then
    error span "E3052"
      (Printf.sprintf "`heap_carve` reaches words %s..%s outside the arena"
         (Int64.to_string addr)
         (Int64.to_string (Int64.pred (Int64.add addr physical))));
  (* The range must not overlap a bound block — the allocator's free
     list never proposes one, the check keeps the discipline loud. *)
  Hashtbl.iter
    (fun offset b ->
      if
        Int64.compare addr (Int64.add offset b.gsize) <= 0
        && Int64.compare (Int64.add addr n) offset >= 0
      then
        error span "E3056"
          (Printf.sprintf "`heap_carve` overlaps the block bound at word %s"
             (Int64.to_string offset)))
    gc_bound;
  let gen = gc_next_gen addr in
  !gc_arena.(Int64.to_int addr) <- gc_header_of kind gen n;
  let b = { gkind = kind; gsize = n; ggen = gen; goffset = addr } in
  Hashtbl.replace gc_bound addr b;
  gc_handle_of addr gen

let gc_release span h =
  let b = gc_live span "heap_release" h in
  (* Zeroing the header breaks the magic: a stale handle to these
     words dies at the door even before the allocator reuses them. *)
  !gc_arena.(Int64.to_int b.goffset) <- 0L;
  Hashtbl.remove gc_bound b.goffset

(* The compaction door: the binding moves, the words do not — the
     collector copies them through the raw lane itself. The new range
     may overlap the old binding's own words (the slide vacates them)
     and nothing else. *)
let gc_rebind span h new_addr =
  let b = gc_live span "heap_rebind" h in
  let len = Int64.of_int (Array.length !gc_arena) in
  let physical = Int64.succ b.gsize in
  if
    Int64.compare new_addr 0L < 0
    || Int64.compare (Int64.add new_addr physical) len > 0
  then
    error span "E3052"
      (Printf.sprintf "`heap_rebind` reaches words %s..%s outside the arena"
         (Int64.to_string new_addr)
         (Int64.to_string (Int64.pred (Int64.add new_addr physical))));
  Hashtbl.iter
    (fun offset other ->
      if
        offset <> b.goffset
        && Int64.compare new_addr (Int64.add offset other.gsize) <= 0
        && Int64.compare (Int64.add new_addr b.gsize) offset >= 0
      then
        error span "E3056"
          (Printf.sprintf "`heap_rebind` overlaps the block bound at word %s"
             (Int64.to_string offset)))
    gc_bound;
  let gen = gc_next_gen new_addr in
  !gc_arena.(Int64.to_int new_addr) <- gc_header_of b.gkind gen b.gsize;
  !gc_arena.(Int64.to_int b.goffset) <- 0L;
  Hashtbl.remove gc_bound b.goffset;
  let nb =
    { gkind = b.gkind; gsize = b.gsize; ggen = gen; goffset = new_addr }
  in
  Hashtbl.replace gc_bound new_addr nb;
  gc_handle_of new_addr gen

(* The compaction door: the pairs name every bound block in
     destination order — (handle, new offset), contiguous from zero —
     and the host validates the slide, moves the words, and rebinds in
     one sequence. Sliding left keeps every write at or before the
     next read, so the pass cannot clobber a source it has not taken. *)
let gc_slide span values =
  if not !gc_created then
    error span "E3050" "`heap_slide` reaches a heap no `heap_new` has made";
  let n = Array.length values in
  if n mod 2 <> 0 then
    error span "E3001" "`heap_slide` expects an even count of pairs";
  let pairs =
    Array.map
      (function
        | Int64 w -> w
        | _ -> error span "E3001" "`heap_slide` expects (pairs Array[Int64])")
      values
  in
  if Hashtbl.length gc_bound * 2 <> n then
    error span "E3056"
      "`heap_slide` must name every bound block, destination order";
  let len = Int64.of_int (Array.length !gc_arena) in
  let expected = ref 0L in
  let moves = ref [] in
  for i = 0 to (n / 2) - 1 do
    let h = pairs.(2 * i) in
    let na = pairs.((2 * i) + 1) in
    let b = gc_live span "heap_slide" h in
    let physical = Int64.succ b.gsize in
    if Int64.equal na !expected then ()
    else
      error span "E3056"
        (Printf.sprintf "`heap_slide` expects the destination word %s, got %s"
           (Int64.to_string !expected)
           (Int64.to_string na));
    if Int64.compare (Int64.add na physical) len > 0 then
      error span "E3052"
        (Printf.sprintf "`heap_slide` reaches words %s..%s outside the arena"
           (Int64.to_string na)
           (Int64.to_string (Int64.pred (Int64.add na physical))));
    expected := Int64.add na physical;
    moves := (b.goffset, b, na) :: !moves
  done;
  let moves = List.rev !moves in
  let results = Array.make (n / 2) 0L in
  List.iteri
    (fun i (old_off, b, na) ->
      let gen = gc_next_gen na in
      for j = 1 to Int64.to_int b.gsize do
        !gc_arena.(Int64.to_int na + j) <- !gc_arena.(Int64.to_int old_off + j)
      done;
      Hashtbl.remove gc_bound old_off;
      !gc_arena.(Int64.to_int old_off) <- 0L;
      !gc_arena.(Int64.to_int na) <- gc_header_of b.gkind gen b.gsize;
      Hashtbl.replace gc_bound na
        { gkind = b.gkind; gsize = b.gsize; ggen = gen; goffset = na };
      results.(i) <- gc_handle_of na gen)
    moves;
  results

let gc_slot_load span door h i kind =
  let b = gc_live span door h in
  gc_kind_of span door b kind;
  gc_slot span door b i;
  !gc_arena.(Int64.to_int (Int64.add b.goffset i))

let gc_slot_store span door h i w kind =
  let b = gc_live span door h in
  gc_kind_of span door b kind;
  gc_slot span door b i;
  !gc_arena.(Int64.to_int (Int64.add b.goffset i)) <- w

let gc_root_cells () =
  (* The host's collector answers first: a root the program dropped
     empties its slot only at a major cycle, so the snapshot forces one —
     the root set reads exactly what the mutator still holds. The cells
     answer as [Ref] values, the moving collector re-pointing them; the
     order reads their current words, deterministic. *)
  Gc.full_major ();
  let ar = !gc_roots in
  let acc = ref [] in
  for i = 0 to Weak.length ar - 1 do
    match Weak.get ar i with Some cell -> acc := Ref cell :: !acc | None -> ()
  done;
  Array.of_list
    (List.sort
       (fun x y ->
         match (x, y) with
         | Ref a, Ref b -> Int64.compare !a !b
         | _ -> compare x y)
       !acc)

let gc_live_handles () =
  let offsets = Hashtbl.fold (fun offset _ acc -> offset :: acc) gc_bound [] in
  Array.of_list
    (List.sort Int64.compare
       (List.map
          (fun offset ->
            let b = Hashtbl.find gc_bound offset in
            gc_handle_of offset b.ggen)
          offsets))

let gc_live_words () =
  Hashtbl.fold (fun _ b acc -> Int64.add acc (Int64.succ b.gsize)) gc_bound 0L

let reset_program_registries () =
  Hashtbl.reset interface_registry;
  Hashtbl.reset !group_registry;
  reset_gc_heap ();
  type_owner_of := fun _ -> None

(* `x.is(T)` — the runtime half of narrowing: exact struct for structs, the
   declaring enum for members, and a structural method-shape check for
   interfaces. *)
let runtime_is span v t =
  let kind_name v =
    match v with
    | Int64 _ -> "Int64"
    | Byte _ -> "Byte"
    | Float _ -> "Float64"
    | Bool _ -> "Bool"
    | Char _ -> "Char"
    | String _ -> "String"
    | Bytes _ -> "Bytes"
    | Pid _ -> "Pid"
    | Ref _ -> "Ref"
    | TcpConn _ -> "TcpConn"
    | TcpListener _ -> "TcpListener"
    | UdpSocket _ -> "UdpSocket"
    | Void -> "Void"
    | Array _ -> "Array"
    | Map _ -> "Map"
    | Box _ -> "Box"
    | Atomic _ -> "Atomic"
    | List _ -> "List"
    | Builder _ -> "ArrayBuilder"
    | _ -> ""
  in
  match (v, t) with
  | Obj o, StructDef c -> String.equal o.ocname c.cname
  | Obj o, TypeValue tname -> (
      (* The compiled backend names structs with TypeValue too: an
         interface check when one is registered, a struct-name compare
         otherwise. *)
      match Hashtbl.find_opt interface_registry tname with
      | Some sigs ->
          List.for_all
            (fun (m, arity) ->
              match Hashtbl.find_opt o.omethods m with
              | Some (a, _) -> a = arity
              | None -> false)
            sigs
      | None -> String.equal o.ocname tname)
  | Instance i, StructDef c -> String.equal i.istruct.cname c.cname
  | ClassInstance i, ClassDef c -> String.equal i.cdef.cname c.cname
  | ClassInstance i, TypeValue tname -> (
      match Hashtbl.find_opt interface_registry tname with
      | Some sigs ->
          List.for_all
            (fun (m, arity) ->
              match Frame_tbl.find_opt i.cdef.cmethods m with
              | Some closure -> List.length closure.params = arity
              | None -> false)
            sigs
      | None -> String.equal i.cdef.cname tname)
  | EnumMember (et, _), EnumType e -> String.equal et e.ename
  | Instance i, TypeValue tname -> (
      match Hashtbl.find_opt interface_registry tname with
      | Some sigs ->
          List.for_all
            (fun (m, arity) ->
              match Frame_tbl.find_opt i.istruct.cmethods m with
              | Some closure -> List.length closure.params = arity
              | None -> false)
            sigs
      | None -> String.equal i.istruct.cname tname)
  | EnumMember _, TypeValue _ -> false
  | v, TypeValue tname when Emo_support.builtin_value_kind tname ->
      (* The built-in kind names answer by the value's own kind: a gradual
         container's contents become classifiable — `v.is(String)` and
         friends. *)
      String.equal (kind_name v) tname
  | ( ( Int64 _ | Byte _ | Float _ | Bool _ | Void | Char _ | String _ | Bytes _
      | Tuple _ | Array _ | List _ | Builder _ | Map _ | Box _ | Atomic _
      | Pid _ | TcpConn _ | TcpListener _ | UdpSocket _ ),
      _ ) ->
      (* A built-in value is never an instance, an enum member, or a
         declared shape: a gradual receiver answers no, and the checker's
         E4011 carries the provable nonsense at compile time. *)
      false
  | _ -> false

let child parent = { frame = Frame_tbl.create 8; parent = Some parent }

(* Defines a name in exactly this frame; a later definition of the same name
   replaces the earlier one within the frame. *)
let define env name ~mutable_ value =
  Frame_tbl.replace env.frame name { bound = value; mutable_ }

let rec lookup env span name =
  match Frame_tbl.find_opt env.frame name with
  | Some { bound; _ } -> bound
  | None -> (
      match env.parent with
      | Some parent -> lookup parent span name
      | None -> error span "E3002" (Printf.sprintf "`%s` is not defined" name))

let rec lookup_opt env name =
  match Frame_tbl.find_opt env.frame name with
  | Some { bound; _ } -> Some bound
  | None -> (
      match env.parent with
      | Some parent -> lookup_opt parent name
      | None -> None)

(* Resolves a type reference — a bare name in the current module, or a
   module-qualified path — to its declared value. A dotted path walks
   the module tree, loading modules on demand; the env first, so a
   module already bound (a sibling, the package tree) answers directly. *)
let rec resolve_type_value env (ref_ : string) : value option =
  match lookup_opt env ref_ with
  | Some v -> Some v
  | None -> (
      match String.split_on_char '.' ref_ with
      | head :: rest -> (
          match lookup_opt env head with
          | Some (Module h) -> walk_type h rest
          | _ -> (
              match !module_handle_of [ head ] with
              | Some h -> walk_type h rest
              | None -> None))
      | [] -> None)

and walk_type h segs : value option =
  match segs with
  | [] -> None
  | [ last ] -> (
      ensure_module_loaded h;
      match h.menv with Some e -> lookup_opt e last | None -> None)
  | seg :: rest -> (
      match !module_handle_of (h.mpath @ [ seg ]) with
      | Some child -> walk_type child rest
      | None -> None)

let rec assign env span name value =
  match Frame_tbl.find_opt env.frame name with
  | Some b ->
      if b.mutable_ then b.bound <- value
      else
        error span "E3003"
          (Printf.sprintf "cannot assign to `%s`; it is a const" name)
          ~hint:"use `var` for bindings that change"
  | None -> (
      match env.parent with
      | Some parent -> assign parent span name value
      | None ->
          error span "E3003"
            (Printf.sprintf "cannot assign to `%s`; it is not defined" name))

(* Explicit returns unwind through an exception to the nearest function
   frame; a return whose expression is a call raises [Tail_call] instead,
   so the frame can rebind and iterate — tail calls never grow the OCaml
   stack. *)
exception Return_signal of value

(* `break` and `continue` unwind to the nearest enclosing loop's host
   loop; crossing a function boundary is a checker-caught error, and the
   call boundary turns one into a loud error all the same. *)
exception Break_signal
exception Continue_signal

exception
  Tail_call of
    closure
    * (string option * value) list
    * (string * value) list
    * Emo_support.Span.t
(* callee, arguments, pre-bound extras (a method's `self`), call-site span *)

(* `raise <value>` unwinds as an exception; the driver turns an uncaught one
   into an E3010 diagnostic. *)
exception
  Emo_raise of value * Emo_support.Span.t * (string * Emo_support.Span.t) list
(* the raised value, the raise site, and the Emo call chain, innermost first *)

(* The Emo-level call chain, maintained as closures enter and leave frames. *)
let call_trace : (string * Emo_support.Span.t) list ref = ref []

(* The crash report's machine-readable context: an `Exception`'s non-empty
   `data` Map renders alongside the message (CHECK.md, error handling). *)
let exception_data (v : value) : string option =
  match v with
  | Instance i when i.istruct.builtin_exception -> (
      match List.assoc_opt "data" i.ifields with
      | Some (Map m) when Hashtbl.length m.entries > 0 ->
          Some (to_string (Map m))
      | _ -> None)
  | _ -> None

(* Formats an uncaught raise: the value's to_string plus the call chain,
   one frame per line. Render prints a multi-line hint under the excerpt
   and caps how many frames show via [Render.render ~hint_limit]. *)
let uncaught_diagnostic (v, span, trace) =
  let hint =
    match trace with
    | [] -> None
    | _ ->
        let frames =
          List.map
            (fun (name, s) ->
              Printf.sprintf "called from `%s` (%s)" name
                (Emo_support.Span.to_string s))
            trace
        in
        Some (String.concat "\n" frames)
  in
  let message =
    match exception_data v with
    | Some data ->
        Printf.sprintf "uncaught exception: %s (data: %s)" (to_string v) data
    | None -> Printf.sprintf "uncaught exception: %s" (to_string v)
  in
  Emo_support.Diagnostic.
    { severity = Error; code = Some "E3010"; message; span; hint }

let literal_value = function
  | Ast.L_int n -> Int64 n
  | Ast.L_byte n -> Byte n
  | Ast.L_float f -> Float f
  | Ast.L_char c -> Char c
  | Ast.L_string s -> String s
  | Ast.L_bool b -> Bool b

(* Binds pattern variables into [frame] and reports whether the pattern
   matches. Bindings from a branch that ends up not matching do not leak:
   each branch attempts its match in a fresh child frame. *)
let rec match_pattern frame span pattern value =
  match pattern.Ast.pattern_desc with
  | Ast.Wildcard -> true
  | Ast.Pattern_binding name ->
      define frame name ~mutable_:false value;
      true
  | Ast.Pattern_literal l -> equal_value value (literal_value l)
  | Ast.Enum_member (t, m) -> (
      (* The value's tag carries the qualified enum identity; resolve the
         pattern's written reference to the same identity. *)
      let tag =
        match resolve_type_value frame t with
        | Some (EnumType e) -> e.ename
        | _ -> t
      in
      match value with
      | EnumMember (t', m') -> String.equal tag t' && String.equal m m'
      | _ -> false)
  | Ast.Enum_member_shorthand m -> (
      match value with EnumMember (_, m') -> String.equal m m' | _ -> false)
  | Ast.Tuple_pattern ps -> (
      match value with
      | Tuple vs when List.length vs = List.length ps ->
          List.for_all2 (fun p v -> match_pattern frame span p v) ps vs
      | _ -> false)

let binding_mismatch_hint (v : value) : string =
  Printf.sprintf "the value is %s" (brief_value v)

(* ---- Concurrency core ----
   Processes own mailboxes; the evaluator performs the process operations
   as OCaml 5 effects, and a scheduler driver handles them at the process
   boundary (Emo_sched_eio today, the own effects runtime beside it).
   Contexts that never planned to spawn run under [run_without_scheduler],
   which turns the operations into diagnostics instead. *)

type exit_info =
  | Exit_normal
  | Exit_raised of value * Emo_support.Span.t
    (* the raised value and the raise site *)
  | Exit_failed of Emo_support.Diagnostic.t
(* a runtime diagnostic killed the process *)

type process = {
  pid : int;
  mutable inbox : value list; (* oldest message first *)
  mutable status : [ `Running | `Done of exit_info ];
  mutable exit_hooks : (exit_info -> unit) list;
      (* the process-exit signal a supervisor subscribes to *)
}

exception Halt_signal
(* `halt()` unwinds the current process; its driver turns it into a normal
   exit. It never crosses a process boundary. *)

(* The branch a `receive` picked: the branch index and the frame carrying
   the pattern's bindings, opaque to drivers. *)
type selected = Selected of int * env

(* The operations the evaluator performs; scheduler drivers handle them.
   (OCaml 5.5 spells effect declarations as Effect.t extensions.) *)
type _ Effect.t +=
  | Spawn : ((unit -> unit) * Emo_support.Span.t) -> int Effect.t
  | Send : (int * value * Emo_support.Span.t) -> unit Effect.t
  | Self_pid : int Effect.t
  | Receive : (value -> selected option) -> selected Effect.t
  | (* The timing half: [Sleep] parks the performing process for the
       given milliseconds. The schedulers keep the parked continuation
       on their timer lists — the same lists the IO deadlines ride — and
       the loop fires due timers when the run queue empties, so a
       heartbeat keeps the program alive without a fd to poll. *)
      Sleep :
      (int64 * Emo_support.Span.t)
      -> unit Effect.t

(* ---- Networking core ----
   Socket operations follow the process operations: the evaluator performs
   effects and the scheduler driver handles them at the process boundary —
   every blocking call is a suspension point. Contexts outside a scheduled
   run refuse them with E3009, like the process operations.

   The data-driven failures are values, not exceptions: an operation
   answers (R.ok, value) or (R.error, reason), the reason stating exactly
   what failed — connection refused, name unresolvable, deadline exceeded,
   socket closed (the README error model; CHECK.md, error handling). No
   error codes, no nil. The effects carry the final tuple: the driver
   finishes the parked continuation with it, and the refusals below are
   the only raising path left. *)

type tls_client_options = {
  tls_ca_file : string;
  tls_client_cert_file : string;
  tls_client_key_file : string;
  tls_server_name : string;
  tls_insecure : bool;
}

type tls_server_options = {
  tls_client_ca_file : string;
  tls_require_client_cert : bool;
}

let default_tls_client_options =
  {
    tls_ca_file = "";
    tls_client_cert_file = "";
    tls_client_key_file = "";
    tls_server_name = "";
    tls_insecure = false;
  }

let default_tls_server_options =
  { tls_client_ca_file = ""; tls_require_client_cert = false }

type _ Effect.t +=
  | Net_resolve : string * Emo_support.Span.t -> value Effect.t
  | Net_connect : (string * int * float * Emo_support.Span.t) -> value Effect.t
  | Net_listen : string * int * Emo_support.Span.t -> value Effect.t
  | Net_accept : listener * Emo_support.Span.t -> value Effect.t
  | Net_read_line : conn * Emo_support.Span.t -> value Effect.t
  | Net_read_exactly : conn * int * Emo_support.Span.t -> value Effect.t
  | Net_read_all : conn * Emo_support.Span.t -> value Effect.t
  | Net_write : conn * string * Emo_support.Span.t -> value Effect.t
  | Net_close_conn : conn * Emo_support.Span.t -> value Effect.t
  | Net_close_listener : listener * Emo_support.Span.t -> value Effect.t
  | Net_udp_bind : string * int * Emo_support.Span.t -> value Effect.t
  | Net_udp_send_to :
      (udp * string * int * string * Emo_support.Span.t)
      -> value Effect.t
  | Net_udp_recv_from : udp * Emo_support.Span.t -> value Effect.t
  | Net_udp_close : udp * Emo_support.Span.t -> value Effect.t
  | Net_connect_unix : string * float * Emo_support.Span.t -> value Effect.t
  | Net_listen_unix : string * Emo_support.Span.t -> value Effect.t
  | Net_sendmsg_fd :
      (conn * string * int64 * Emo_support.Span.t)
      -> value Effect.t
  | Net_recvmsg_fd : (conn * int64 * Emo_support.Span.t) -> value Effect.t
  | File_read : string * Emo_support.Span.t -> value Effect.t
  | File_write : string * string * Emo_support.Span.t -> value Effect.t
  | Net_tls_connect :
      (string * int * float * tls_client_options * Emo_support.Span.t)
      -> value Effect.t
  | Net_tls_wrap :
      (conn * tls_client_options * Emo_support.Span.t)
      -> value Effect.t
  | (* host, port, timeout, options *)
      Net_tls_listen :
      (string * int * string * string * tls_server_options * Emo_support.Span.t)
      -> value Effect.t
  | Compiled_receive :
      (value -> (int * value list) option)
      -> (int * value list) Effect.t
(* the backend's selective receive: the matcher tries each compiled
     branch (pattern + guard) and returns the branch index with the
     pattern's bindings *)

(* Dequeues the first message the compiled matcher accepts, mirroring
   [take_matching] for the backend's receive. *)
let take_compiled proc matcher =
  let rec go before = function
    | [] -> None
    | msg :: rest -> (
        match matcher msg with
        | Some (i, bindings) ->
            proc.inbox <- List.rev_append before rest;
            Some (i, bindings)
        | None -> go (msg :: before) rest)
  in
  go [] proc.inbox

let processes : (int, process) Hashtbl.t = Hashtbl.create 8

(* pid 1 is the root — the metal kernel's own convention (EmoOS T3.3),
   the one the c and wasm runtimes already keep, so a
   pid printed on one target reads the same on every other. *)
let next_pid : int ref = ref 1

(* One id space for the networking handles the driver tracks. *)
let next_resource_id : int ref = ref 0

let fresh_resource_id () =
  incr next_resource_id;
  !next_resource_id

(* (Re)initializes the concurrency state for one program run. *)
let reset_conc () =
  Hashtbl.reset processes;
  next_pid := 1;
  next_resource_id := 0

let spawn_record () =
  let p = { pid = !next_pid; inbox = []; status = `Running; exit_hooks = [] } in
  Hashtbl.replace processes p.pid p;
  next_pid := !next_pid + 1;
  p

let find_process span pid =
  match Hashtbl.find_opt processes pid with
  | Some p -> p
  | None -> error span "E3011" (Printf.sprintf "no process has pid %d" pid)

(* Snapshots a message at the process boundary: every Box, List, and
   ArrayBuilder in the message (directly or inside a tuple, array, or
   instance) arrives as a fresh copy, so mutability never crosses a
   process boundary — mutations on either side stay unobservable to the
   other. Everything else is immutable data or identity and passes
   as-is. *)
let snapshot (v : value) : value =
  let memo : (value * value) list ref = ref [] in
  let same_identity a b =
    match (a, b) with
    | Box r1, Box r2 -> r1 == r2
    | Array a1, Array a2 -> a1 == a2
    | List l1, List l2 -> l1 == l2
    | Builder b1, Builder b2 -> b1 == b2
    | Map m1, Map m2 -> m1 == m2
    | Instance i1, Instance i2 -> i1 == i2
    | ClassInstance c1, ClassInstance c2 -> c1 == c2
    | Obj o1, Obj o2 -> o1 == o2
    | _ -> a == b
  in
  let find v =
    List.find_map
      (fun (orig, copy) -> if same_identity orig v then Some copy else None)
      !memo
  in
  let register orig copy =
    memo := (orig, copy) :: !memo;
    copy
  in
  let rec snap v =
    match v with
    | Box r -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy_r = ref Void in
            let copy = register v (Box copy_r) in
            copy_r := snap !r;
            copy)
    | Atomic _ -> v
    | Ref _ -> v
    | Bytes b -> Bytes (Bytes.copy b)
    | Tuple vs -> Tuple (List.map snap vs)
    | Array xs -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = Array.make (Array.length xs) Void in
            let value = register v (Array copy) in
            Array.iteri (fun i x -> copy.(i) <- snap x) xs;
            value)
    | List l -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = fresh_list () in
            let value = register v (List copy) in
            List.iter (fun x -> list_push_back copy (snap x)) (list_values l);
            value)
    | Builder b -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = fresh_builder () in
            let value = register v (Builder copy) in
            for i = 0 to b.bsize - 1 do
              builder_push copy (snap b.bitems.(i))
            done;
            value)
    | Map m -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = fresh_map () in
            let value = register v (Map copy) in
            List.iter
              (fun k ->
                Hashtbl.replace copy.entries k (snap (Hashtbl.find m.entries k));
                copy.order <- k :: copy.order)
              (map_keys m);
            value)
    | Instance i -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = { istruct = i.istruct; ifields = [] } in
            let value = register v (Instance copy) in
            copy.ifields <- List.map (fun (n, f) -> (n, snap f)) i.ifields;
            value)
    | ClassInstance c -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy = { cdef = c.cdef; cfields = [] } in
            let value = register v (ClassInstance copy) in
            copy.cfields <- List.map (fun (n, f) -> (n, snap f)) c.cfields;
            value)
    | Obj o -> (
        match find v with
        | Some copy -> copy
        | None ->
            let copy =
              { ocname = o.ocname; ofields = []; omethods = o.omethods }
            in
            let value = register v (Obj copy) in
            copy.ofields <- List.map (fun (n, f) -> (n, snap f)) o.ofields;
            value)
    | v -> v
  in
  snap v

(* Delivers a message to a mailbox. Sends to a process that has already
   exited are dropped, like any actor system's send to a dead pid. *)
let deliver proc value =
  match proc.status with
  | `Running -> proc.inbox <- proc.inbox @ [ snapshot value ]
  | `Done _ -> ()

(* Scans the mailbox in order and dequeues the first message [select]
   accepts; a non-matching message stays queued. None leaves the mailbox
   untouched. *)
let take_matching proc select =
  let rec go before = function
    | [] -> None
    | msg :: rest -> (
        match select msg with
        | Some picked ->
            proc.inbox <- List.rev_append before rest;
            Some picked
        | None -> go (msg :: before) rest)
  in
  go [] proc.inbox

(* Subscribes to a process's exit. A hook on an exited process fires
   immediately with the recorded exit. *)
let on_exit pid hook =
  match Hashtbl.find_opt processes pid with
  | None -> ()
  | Some p -> (
      match p.status with
      | `Done info -> hook info
      | `Running -> p.exit_hooks <- hook :: p.exit_hooks)

let mark_exit p info =
  p.status <- `Done info;
  List.iter (fun hook -> hook info) p.exit_hooks;
  p.exit_hooks <- []

(* Runs a body under the guard handler: every process operation reports
   E3009 — only a scheduled run can spawn, send, or receive. *)
let run_without_scheduler (body : unit -> unit) : unit =
  let nowhere =
    Emo_support.Span.make ~file:"<runtime>" ~line:1 ~col:1 ~start:0 ~stop:0
  in
  let refused span what =
    error span "E3009"
      (Printf.sprintf
         "%s runs only under a scheduler — run the program with `emo run`" what)
  in
  try
    Effect.Deep.try_with body ()
      {
        effc =
          (fun (type a) (eff : a Effect.t) ->
            match eff with
            | Spawn (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`do`")
            | Send (_, _, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`<-`")
            | Self_pid ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused nowhere "`self_pid()`")
            | Receive _ ->
                Some
                  (fun (_ : (a, _) continuation) -> refused nowhere "`receive`")
            | Sleep (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`sleep`")
            | Net_resolve (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_resolve`")
            | Net_connect (_, _, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_connect`")
            | Net_listen (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`net_listen`")
            | Net_accept (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`accept`")
            | Net_read_line (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`read_line`")
            | Net_read_exactly (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`read_exactly`")
            | Net_read_all (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`read_all`")
            | Net_write (_, _, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`write`")
            | Net_close_conn (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`close`")
            | Net_close_listener (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`close`")
            | Net_udp_bind (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_udp_bind`")
            | Net_udp_send_to (_, _, _, _, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`send_to`")
            | Net_udp_recv_from (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`recv_from`")
            | Net_udp_close (_, span) ->
                Some (fun (_ : (a, _) continuation) -> refused span "`close`")
            | Net_connect_unix (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_connect_unix`")
            | Net_listen_unix (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_listen_unix`")
            | Net_sendmsg_fd (_, _, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_sendmsg_fd`")
            | Net_recvmsg_fd (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_recvmsg_fd`")
            | File_read (_, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`file.read`")
            | File_write (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) -> refused span "`file.write`")
            | Compiled_receive _ ->
                Some
                  (fun (_ : (a, _) continuation) -> refused nowhere "`receive`")
            | Net_tls_connect (_, _, _, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_tls_connect`")
            | Net_tls_wrap (_, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_tls_wrap`")
            | Net_tls_listen (_, _, _, _, _, span) ->
                Some
                  (fun (_ : (a, _) continuation) ->
                    refused span "`net_listen_tls`")
            | _ -> None);
      }
  with Halt_signal -> ()

let not_yet span what =
  error span "E3009" (Printf.sprintf "%s is not supported yet" what)

(* Builds the Emo exception a synchronous carved-out failure unwinds
   with (the [waitpid] decode path; the net and file failures below are
   values, not exceptions). *)
let net_raise span message =
  Emo_raise
    ( Instance
        {
          istruct =
            {
              cname = "Exception";
              cinit = None;
              cmethods = Frame_tbl.create 8;
              builtin_exception = true;
            };
          ifields =
            [ ("message", String message); ("data", Map (fresh_map ())) ];
        },
      span,
      !call_trace )

(* The net failures are values: drivers finish the parked continuation
   with one of these — (R.ok, value) or (R.error, reason), the reason
   the same text the exceptions carried (CHECK.md, error handling). *)
let net_ok (v : value) : value = Tuple [ EnumMember ("R", "ok"); v ]

let net_error (message : string) : value =
  Tuple [ EnumMember ("R", "error"); String message ]

(* A failed assertion unwinds with the same Exception a `raise` carries —
   the `emo test` runner traps it per test. *)
let expect_raise span message = net_raise span message

(* The POSIX call OCaml's Unix module does not wrap: the C stub in
   emo_posix_stub.c raises the module's own Unix_error shape, so
   os_result's formatting sees "setpgid" and the reason text is
   byte-identical with the c runtime's. The same stub carries the
   monotonic clock, which the Unix module does not wrap either —
   clock_gettime(CLOCK_MONOTONIC), nanoseconds, the same instrument the
   c runtime and the other backends read. *)
external emo_stub_setpgid : int -> int -> unit = "emo_stub_setpgid"
external emo_stub_waitpid : int -> int = "emo_stub_waitpid"
external emo_stub_waitpid_nohang : int -> int * int = "emo_stub_waitpid_nohang"
external emo_stub_tty_raw : int -> int64 array = "emo_stub_tty_raw"

external emo_stub_tty_restore : int -> int64 array -> unit
  = "emo_stub_tty_restore"

external emo_stub_monotonic_ns : unit -> int64 = "emo_stub_monotonic_ns"

external emo_stub_sendmsg_fd : int -> string -> int -> int
  = "emo_stub_sendmsg_fd"

(* (got, data, passed fd); got = -2 is the would-block the scheduler
   parks on, the passed fd -1 when the read carried no name. *)
external emo_stub_recvmsg_fd : int -> int -> int * string * int
  = "emo_stub_recvmsg_fd"

external emo_stub_ftruncate : int -> int64 -> unit = "emo_stub_ftruncate"
external emo_stub_pwrite : int -> Bytes.t -> int64 -> int = "emo_stub_pwrite"

(* The argv the interpreted program's os.argv answers. The compiler
   process's own Sys.argv is never the program's — it is the CLI's —
   so the run seats the program's name and its trailing arguments here
   before it evaluates. The compiled targets need none of this: their
   main captures argc and argv at the kernel's hands. Until a run
   seats it, the answer is the compiler's argv, the shape the REPL's
   ad-hoc statements see. *)
let program_argv : string array ref = ref Sys.argv

(* ---- The staging helpers ----

   The compiled-body layer stages a body's statements into OCaml closures
   once, and every later execution replays the array. The staging is a
   faithful transcription — the same [count_step] sites, the same spans,
   the same evaluation order, the same lazy arms — so staged and
   unstaged paths stay observationally identical. Scope depths ride
   along: the staging walk knows which frame a name binds in, so a
   compiled read climbs straight to that frame and hashes the name once,
   where the tree walk hashed it at every level of the chain. *)

type scope = (string * int) list
(* name → the relative depth of the frame it binds in, nearest first *)

let body_cache : scode array Body_key_tbl.t = Body_key_tbl.create 64
let item_cache : (env -> unit) Item_tbl.t = Item_tbl.create 64

(* The top-level binders seen so far, for staging later items: items run
   in the persistent top frame, so every binder an earlier item defined
   (or a REPL entry defined) is a depth-0 name for the next one. *)
let top_scope : scope ref = ref []

(* The names a pattern binds — its [Pattern_binding] leaves. *)
let rec pattern_names (p : Ast.pattern) : string list =
  match p.Ast.pattern_desc with
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Pattern_literal _
  | Ast.Wildcard ->
      []
  | Ast.Pattern_binding name -> [ name ]
  | Ast.Tuple_pattern ps -> List.concat_map pattern_names ps

(* Climbs [k] parents of a frame chain; runs out silently at the root,
   where the caller's own miss path answers. *)
let frame_at (env : env) (k : int) : env =
  let rec up k e =
    if k = 0 then e
    else match e.parent with Some p -> up (k - 1) p | None -> e
  in
  up k env

(* The un-staged variable read: the frame chain, then the module tree.
   A staged read lands here whenever its static depth misses, so a
   dynamically defined name (a REPL binding, a conditional one) resolves
   exactly as the tree walk would. *)
let ident_full env span name =
  match lookup_opt env name with
  | Some v -> v
  | None -> (
      match !module_handle_of [ name ] with
      | Some h -> Module h
      | None -> lookup env span name)

(* The top-level names an item binds; the item runners extend [top_scope]
   with these as they stage items in order. *)
let item_binders (item : Ast.item) : scope =
  match item.Ast.item_desc with
  | Ast.Item_def d -> [ (d.Ast.def_name, 0) ]
  | Ast.Item_struct c -> [ (c.Ast.struct_name, 0) ]
  | Ast.Item_class c -> [ (c.Ast.class_name, 0) ]
  | Ast.Item_interface i -> [ (i.Ast.interface_name, 0) ]
  | Ast.Item_enum e -> [ (e.Ast.enum_name, 0) ]
  | Ast.Item_emo_group g ->
      List.map (fun d -> (d.Ast.def_name, 0)) g.Ast.group_defs
      @ List.map (fun (_, cname, _, _) -> (cname, 0)) g.Ast.group_consts
  | Ast.Item_stmt { stmt_desc = Ast.Binding { pattern; _ }; _ } ->
      List.map (fun n -> (n, 0)) (pattern_names pattern)
  | Ast.Item_import _ | Ast.Item_foreign _ | Ast.Item_stmt _ -> []

let rec eval_unary env span op x =
  let v = eval_expr env x in
  unary_value env span op v

(* The value half of a unary operator: the operand stands evaluated. *)
and unary_value env span op v =
  match (op, v) with
  | Ast.Not, Bool b -> Bool (not b)
  | Ast.Not, v ->
      error span "E3001"
        (Printf.sprintf "operator `!` expects a Bool, got %s" (type_name v))
  | Ast.Neg, Int64 n -> Int64 (Int64.neg n)
  | Ast.Neg, Float f -> Float (-.f)
  | Ast.Neg, v ->
      error span "E3001"
        (Printf.sprintf "operator `-` expects a number, got %s" (type_name v))
  | Ast.Bit_not, Int64 n -> Int64 (Int64.lognot n)
  | Ast.Bit_not, Byte n -> Byte (lnot n land 255)
  | Ast.Bit_not, v ->
      error span "E3001"
        (Printf.sprintf "operator `~` expects an Int64, got %s" (type_name v))

and eval_binary env span op left_expr right_expr =
  match op with
  | Ast.And | Ast.Or ->
      let bool_of what v =
        match v with
        | Bool b -> b
        | v ->
            error span "E3001"
              (Printf.sprintf "operator `%s` expects two Bools, got %s" what
                 (type_name v))
      in
      let what = op_name op in
      let left = bool_of what (eval_expr env left_expr) in
      if op = Ast.And then
        if left then Bool (bool_of what (eval_expr env right_expr))
        else Bool false
      else if left then Bool true
      else Bool (bool_of what (eval_expr env right_expr))
  | _ ->
      let left = eval_expr env left_expr in
      let right = eval_expr env right_expr in
      binary_value env span op left right

(* The operator's name, for the operator's own diagnostics. *)
and op_name = function
  | Ast.Eq -> "=="
  | Ast.Ne -> "!="
  | Ast.Lt -> "<"
  | Ast.Le -> "<="
  | Ast.Gt -> ">"
  | Ast.Ge -> ">="
  | Ast.Add -> "+"
  | Ast.Sub -> "-"
  | Ast.Mul -> "*"
  | Ast.Div -> "/"
  | Ast.Mod -> "%"
  | Ast.Bit_and -> "&"
  | Ast.Bit_or -> "|"
  | Ast.Bit_xor -> "^"
  | Ast.Shl -> "<<"
  | Ast.Shr -> ">>"
  | Ast.And -> "&&"
  | Ast.Or -> "||"

(* The value half of an eager binary operator: both operands stand
   evaluated, and the operator dispatch and its diagnostics live here so
   the staged expressions call it directly. The lazy arms in
   [eval_binary] keep the short-circuit — an eager path would run a
   guarded right side (`i < n && data.get(i) == 32`) even when the
   guard is false. *)
and binary_value env span op left right =
  let type_mismatch expects =
    error span "E3001"
      (Printf.sprintf "operator `%s` expects %s, got %s and %s" (op_name op)
         expects (type_name left) (type_name right))
  in
  let as_float = function Float f -> f | v -> type_mismatch "two numbers" in
  let check_bool v =
    match v with Bool b -> b | v -> type_mismatch "two Bools"
  in
  let is_pair64 x y =
    match (x, y) with Int64 _, Int64 _ -> true | _ -> false
  in
  let is_pair_byte x y =
    match (x, y) with Byte _, Byte _ -> true | _ -> false
  in
  let is_pair_str x y =
    match (x, y) with String _, String _ -> true | _ -> false
  in
  let i64_of = function Int64 x -> x | v -> type_mismatch "two Int64s" in
  let byte_of = function Byte x -> x | v -> type_mismatch "two Bytes" in
  (* Fixed-width arithmetic wraps in two's complement; Byte, being
     unsigned, wraps modulo 256. Shift counts are non-negative and
     saturate at the width, matching the Int64 rule. *)
  let i64_bin f = Int64 (f (i64_of left) (i64_of right)) in
  let byte_bin f = Byte (f (byte_of left) (byte_of right) land 255) in
  let i64_div f =
    if i64_of right = 0L then error span "E3005" "division by zero";
    i64_bin f
  in
  let byte_div f =
    if byte_of right = 0 then error span "E3005" "division by zero";
    byte_bin f
  in
  let i64_shift_count () =
    let c = i64_of right in
    if c < 0L then error span "E3005" "shift count must be non-negative";
    c
  in
  let i64_shl () =
    let c = i64_shift_count () in
    if c >= 64L then Int64 0L
    else Int64 (Int64.shift_left (i64_of left) (Int64.to_int c))
  in
  let i64_shr () =
    let c = i64_shift_count () in
    if c >= 64L then Int64 (if i64_of left < 0L then -1L else 0L)
    else Int64 (Int64.shift_right (i64_of left) (Int64.to_int c))
  in
  let byte_shl () =
    let c = byte_of right in
    if c >= 8 then Byte 0 else Byte ((byte_of left lsl c) land 255)
  in
  let byte_shr () =
    let c = byte_of right in
    if c >= 8 then Byte 0 else Byte (byte_of left lsr c)
  in
  match op with
  | Ast.And -> Bool (if check_bool left then check_bool right else false)
  | Ast.Or -> Bool (if check_bool left then true else check_bool right)
  | Ast.Eq -> Bool (equal_value left right)
  | Ast.Ne -> Bool (not (equal_value left right))
  | Ast.Lt when is_pair64 left right ->
      Bool (Int64.compare (i64_of left) (i64_of right) < 0)
  | Ast.Lt when is_pair_byte left right -> Bool (byte_of left < byte_of right)
  | Ast.Le when is_pair64 left right ->
      Bool (Int64.compare (i64_of left) (i64_of right) <= 0)
  | Ast.Le when is_pair_byte left right -> Bool (byte_of left <= byte_of right)
  | Ast.Gt when is_pair64 left right ->
      Bool (Int64.compare (i64_of left) (i64_of right) > 0)
  | Ast.Gt when is_pair_byte left right -> Bool (byte_of left > byte_of right)
  | Ast.Ge when is_pair64 left right ->
      Bool (Int64.compare (i64_of left) (i64_of right) >= 0)
  | Ast.Ge when is_pair_byte left right -> Bool (byte_of left >= byte_of right)
  | Ast.Lt when is_pair_str left right ->
      Bool (emo_scalar_compare left right < 0)
  | Ast.Le when is_pair_str left right ->
      Bool (emo_scalar_compare left right <= 0)
  | Ast.Gt when is_pair_str left right ->
      Bool (emo_scalar_compare left right > 0)
  | Ast.Ge when is_pair_str left right ->
      Bool (emo_scalar_compare left right >= 0)
  | Ast.Lt -> Bool (as_float left < as_float right)
  | Ast.Le -> Bool (as_float left <= as_float right)
  | Ast.Gt -> Bool (as_float left > as_float right)
  | Ast.Ge -> Bool (as_float left >= as_float right)
  | Ast.Add when is_pair64 left right -> i64_bin Int64.add
  | Ast.Sub when is_pair64 left right -> i64_bin Int64.sub
  | Ast.Mul when is_pair64 left right -> i64_bin Int64.mul
  | Ast.Div when is_pair64 left right -> i64_div Int64.div
  | Ast.Mod when is_pair64 left right -> i64_div Int64.rem
  | Ast.Add when is_pair_byte left right -> byte_bin ( + )
  | Ast.Sub when is_pair_byte left right -> byte_bin ( - )
  | Ast.Mul when is_pair_byte left right -> byte_bin ( * )
  | Ast.Div when is_pair_byte left right -> byte_div ( / )
  | Ast.Mod when is_pair_byte left right -> byte_div ( mod )
  | Ast.Bit_and when is_pair64 left right -> i64_bin Int64.logand
  | Ast.Bit_or when is_pair64 left right -> i64_bin Int64.logor
  | Ast.Bit_xor when is_pair64 left right -> i64_bin Int64.logxor
  | Ast.Shl when is_pair64 left right -> i64_shl ()
  | Ast.Shr when is_pair64 left right -> i64_shr ()
  | Ast.Bit_and when is_pair_byte left right ->
      Byte (byte_of left land byte_of right)
  | Ast.Bit_or when is_pair_byte left right ->
      Byte (byte_of left lor byte_of right)
  | Ast.Bit_xor when is_pair_byte left right ->
      Byte (byte_of left lxor byte_of right)
  | Ast.Shl when is_pair_byte left right -> byte_shl ()
  | Ast.Shr when is_pair_byte left right -> byte_shr ()
  | Ast.Add -> (
      match (left, right) with
      | Float x, Float y -> float_answer span (x +. y)
      | String x, String y -> String (x ^ y)
      | _ -> type_mismatch "two numbers or two strings")
  | Ast.Sub -> (
      match (left, right) with
      | Float x, Float y -> float_answer span (x -. y)
      | _ -> type_mismatch "two numbers")
  | Ast.Mul -> (
      match (left, right) with
      | Float x, Float y -> float_answer span (x *. y)
      | _ -> type_mismatch "two numbers")
  | Ast.Div | Ast.Mod -> (
      let zero_check d =
        match d with
        | Float f when f = 0.0 -> error span "E3005" "division by zero"
        | _ -> ()
      in
      match (left, right) with
      | Float x, Float y ->
          zero_check right;
          if op = Ast.Div then float_answer span (x /. y)
          else Float (Float.rem x y)
      | _ -> type_mismatch "two numbers")
  | Ast.Bit_and | Ast.Bit_or | Ast.Bit_xor | Ast.Shl | Ast.Shr ->
      type_mismatch "two Int64s or two Bytes"

and eval_index env span base index =
  let b = eval_expr env base in
  let i = eval_expr env index in
  index_value env span b i

(* The value half of an indexing read: the container and the index stand
   evaluated. *)
and index_value env span b i =
  let at len =
    let len64 = Int64.of_int len in
    match i with
    | Int64 n when n >= 0L && n < len64 -> Int64.to_int n
    | Int64 n ->
        error span "E3004"
          (Printf.sprintf "index %Ld is out of bounds for a length-%d %s" n len
             (match b with Array _ -> "Array" | _ -> "Tuple"))
    | v ->
        error span "E3001"
          (Printf.sprintf "the index must be an Int64, got %s" (type_name v))
  in
  match (b, i) with
  | Array xs, _ -> xs.(at (Array.length xs))
  | Tuple xs, _ ->
      let xs = Array.of_list xs in
      xs.(at (Array.length xs))
  | (Instance obj as v), _ when Frame_tbl.mem obj.istruct.cmethods "at" ->
      call_method_value env span v "at"
        {
          ma_count = 1;
          ma_named = (fun _ -> [ (None, i) ]);
          ma_positional = (fun _ -> [ i ]);
        }
  | v, _ ->
      error span "E3001"
        (Printf.sprintf "%s does not support indexing" (type_name v))

and eval_call env span callee arg_exprs =
  match callee.Ast.desc with
  | Ast.Member (recv, mname) -> eval_method env span recv mname arg_exprs
  | _ ->
      let f = eval_expr env callee in
      let args =
        List.map
          (fun { Ast.arg_name; arg_value } ->
            (arg_name, eval_expr env arg_value))
          arg_exprs
      in
      apply f span args

(* Methods are only callable directly: `x.to_string()`, `box.read()`,
   `Box.new(v)`. A bare `x.to_string` is not a value. *)
and module_member span h name =
  match List.assoc_opt name h.mchildren with
  | Some child_path -> (
      match !module_handle_of child_path with
      | Some child -> Module child
      | None ->
          error span "E5002"
            (Printf.sprintf "module `%s` has no member `%s`"
               (String.concat "." h.mpath)
               name))
  | None -> (
      ensure_module_loaded h;
      let menv = match h.menv with Some e -> e | None -> assert false in
      match lookup_opt menv name with
      | Some v -> v
      | None ->
          error span "E5004"
            (Printf.sprintf "module `%s` has no member `%s`"
               (String.concat "." h.mpath)
               name))

and eval_method env span recv mname arg_exprs =
  match recv.Ast.desc with
  | Ast.Type_ident gname when Hashtbl.mem !group_registry gname ->
      let members = Hashtbl.find !group_registry gname in
      let v =
        match List.assoc_opt mname members with
        | Some v -> v
        | None ->
            error span "E4001"
              (Printf.sprintf "the group `%s` has no member `%s`" gname mname)
      in
      let arity =
        match v with ArrowBlock c -> List.length c.params | _ -> 0
      in
      if List.length arg_exprs <> arity then
        error span "E3007"
          (Printf.sprintf "`%s.%s` expects %d argument(s), got %d" gname mname
             arity (List.length arg_exprs));
      (* Constructors and methods keep the argument names so they can bind
         by parameter name. *)
      let args =
        List.map
          (fun { Ast.arg_name; arg_value } ->
            (arg_name, eval_expr env arg_value))
          arg_exprs
      in
      apply v span args
  | _ ->
      let base = eval_expr env recv in
      call_method_value env span base mname
        (method_args_of_exprs env span arg_exprs)

(* The value half of a method call: the receiver stands evaluated and
   this dispatches the name against it. The tail-call sniffs in `eval_stmt`
   land here with the receiver they already evaluated, so a
   side-effecting receiver expression never runs twice. *)
(* Argument sources for a method call: one built from the syntax (the
   tree walk), one from staged closures (a compiled call). Both pull
   lazily, arm by arm, exactly where the dispatch asks for them. The two
   differ only in whether the argument's name rides along: the checker
   reads the names where a signature is known, and the runtime binds
   every builtin positionally whatever they say. *)
and method_args_of_exprs env span arg_exprs : method_args =
  {
    ma_count = List.length arg_exprs;
    ma_named =
      (fun _ ->
        List.map
          (fun { Ast.arg_name; arg_value } ->
            (arg_name, eval_expr env arg_value))
          arg_exprs);
    ma_positional =
      (fun _ ->
        List.map (fun { Ast.arg_value; _ } -> eval_expr env arg_value) arg_exprs);
  }

and method_args_of_codes span (codes : (string option * code) list) :
    method_args =
  {
    ma_count = List.length codes;
    ma_named = (fun env -> List.map (fun (n, c) -> (n, c env)) codes);
    ma_positional = (fun env -> List.map (fun (_, c) -> c env) codes);
  }

and call_method_value env span base mname args =
  let argc = args.ma_count in
  let eval_args () = args.ma_positional env in
  let eval_args_named () = args.ma_named env in
  let none_expected what =
    if argc = 0 then ()
    else
      error span "E3007"
        (Printf.sprintf "`%s` expects no arguments, got %d" what argc)
  in
  (* A cross-module struct name arrives as a bare TypeValue — the
     declaration binds only in its own module's environment — so
     construction resolves through the program's owner index. *)
  let base =
    match (base, mname) with
    | TypeValue t, "new" -> (
        match !type_owner_of t with
        | Some (StructDef _ as v) | Some (ClassDef _ as v) -> v
        | _ -> base)
    | _ -> base
  in
  match (base, mname) with
  | EmoGroup members, _ -> (
      (* a group member: defs apply, consts produce their value. A bare
         def reference (`Foo.hello` without a call) is the block itself. *)
      let v =
        match List.assoc_opt mname members with
        | Some v -> v
        | None ->
            error span "E4001"
              (Printf.sprintf "this group has no member `%s`" mname)
      in
      match v with
      | ArrowBlock closure ->
          let args = eval_args_named () in
          let frame = bind_params closure span args in
          eval_frame closure frame span
      | BuiltinFn _ as fn ->
          (* a builtin member (the Syntax namespace, docs/macros.md):
                 applies like any builtin call *)
          let args = eval_args_named () in
          apply fn span args
      | const_value ->
          if argc > 0 then
            error span "E3007"
              (Printf.sprintf "`%s` is a constant and takes no arguments" mname);
          const_value)
  | Module h, _ ->
      let v = module_member span h mname in
      let args = eval_args_named () in
      apply v span args
  | ((ArrowBlock _ | BuiltinFn _) as f), "call" ->
      apply f span (eval_args_named ())
  | Instance i, mname when Frame_tbl.mem i.istruct.cmethods mname ->
      let closure = Frame_tbl.find i.istruct.cmethods mname in
      let args = eval_args_named () in
      let frame = bind_params closure span args in
      define frame "self" ~mutable_:false (Instance i);
      eval_frame closure frame span
  | ClassInstance i, mname when Frame_tbl.mem i.cdef.cmethods mname ->
      let closure = Frame_tbl.find i.cdef.cmethods mname in
      let args = eval_args_named () in
      let frame = bind_params closure span args in
      define frame "self" ~mutable_:false (ClassInstance i);
      eval_frame closure frame span
  | ClassDef c, "new" -> (
      let args = eval_args_named () in
      match c.cinit with
      | Some init ->
          let instance = ClassInstance { cdef = c; cfields = [] } in
          let frame = bind_params init span args in
          define frame "self" ~mutable_:false instance;
          (try List.iter (eval_stmt frame) init.body with
          | Return_signal _ -> ()
          | Tail_call _ -> ());
          instance
      | None ->
          if List.length args > 0 then
            error span "E3007"
              (Printf.sprintf
                 "class `%s` declares no `init`; `new` takes no arguments"
                 c.cname);
          ClassInstance { cdef = c; cfields = [] })
  | StructDef c, "new" -> (
      let args = eval_args_named () in
      match c.cinit with
      | Some init ->
          let instance = Instance { istruct = c; ifields = [] } in
          let frame = bind_params init span args in
          define frame "self" ~mutable_:false instance;
          (* init constructs; it does not return a value. An early `return`
             simply ends the window, and no implicit value exists. *)
          (try List.iter (eval_stmt frame) init.body with
          | Return_signal _ -> ()
          | Tail_call _ -> ());
          instance
      | None when c.builtin_exception -> (
          let empty_data = Map (fresh_map ()) in
          match args with
          | [ (Some "message", v) ] | [ (None, v) ] ->
              Instance
                {
                  istruct = c;
                  ifields = [ ("message", v); ("data", empty_data) ];
                }
          | _ ->
              error span "E3007"
                "`Exception.new` expects exactly one argument, the message \
                 String; a data Map goes to `Exception.with_data`")
      | None ->
          if List.length args > 0 then
            error span "E3007"
              (Printf.sprintf
                 "struct `%s` declares no `init`; `new` takes no arguments"
                 c.cname);
          Instance { istruct = c; ifields = [] })
  | StructDef c, "with_data" when c.builtin_exception -> (
      let args = eval_args_named () in
      match args with
      | [ (Some "message", mv); (Some "data", dv) ]
      | [ (Some "message", mv); (None, dv) ]
      | [ (None, mv); (Some "data", dv) ]
      | [ (None, mv); (None, dv) ] ->
          Instance { istruct = c; ifields = [ ("message", mv); ("data", dv) ] }
      | _ ->
          error span "E3007"
            "`Exception.with_data` expects `message` and `data`")
  | StructDef c, m ->
      error span "E3007"
        (Printf.sprintf "struct `%s` has no member `%s`" c.cname m)
  | ClassDef c, m ->
      error span "E3007"
        (Printf.sprintf "class `%s` has no member `%s`" c.cname m)
  | TypeValue "Box", "new" -> (
      let args = eval_args () in
      match args with
      | [ v ] -> Box (ref v)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`Box.new` expects 1 argument, got %d" argc))
  | TypeValue "Atomic", "new" -> (
      let args = eval_args () in
      match args with
      | [ v ] -> Atomic (ref v)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`Atomic.new` expects 1 argument, got %d" argc))
  | TypeValue "Byte", "from_int64" -> (
      let args = eval_args () in
      match args with
      | [ Int64 n ] when n >= 0L && n <= 255L -> Byte (Int64.to_int n)
      | [ Int64 n ] ->
          error span "E3004"
            (Printf.sprintf "`Byte.from_int64` needs a value in 0-255, got %Ld"
               n)
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`Byte.from_int64` expects an Int64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`Byte.from_int64` expects 1 argument, got %d" argc)
      )
  | TypeValue "Float64", "from_bits" -> (
      let args = eval_args () in
      match args with
      | [ Int64 b ] ->
          let f = Int64.float_of_bits b in
          if Float.is_finite f then Float f
          else error span "E3015" "from_bits met a NaN payload"
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`Float64.from_bits` expects an Int64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`Float64.from_bits` expects 1 argument, got %d"
               argc))
  | Int64 x, "to_byte" ->
      none_expected "to_byte";
      Byte (Int64.to_int (Int64.logand x 255L))
  | Byte n, "to_int64" ->
      none_expected "to_int64";
      Int64 (Int64.of_int n)
  | Char c, "to_int64" ->
      none_expected "to_int64";
      Int64 (Int64.of_int c)
  | Float f, "to_bits" ->
      none_expected "to_bits";
      Int64 (Int64.bits_of_float f)
  | Float f, "sqrt" ->
      none_expected "sqrt";
      float_answer span (Float.sqrt f)
  | Float f, "floor" ->
      none_expected "floor";
      Float (Float.floor f)
  | Float f, "ceil" ->
      none_expected "ceil";
      Float (Float.ceil f)
  | Float f, "trunc" ->
      none_expected "trunc";
      Float (Float.trunc f)
  | Float f, "to_int64" ->
      none_expected "to_int64";
      Int64 (Int64.of_float f)
  | Int64 n, "to_float64" ->
      none_expected "to_float64";
      Float (Int64.to_float n)
  | TypeValue "Bytes", "new" -> (
      let args = eval_args () in
      match args with
      | [ Int64 n ] when n >= 0L -> Bytes (Bytes.make (Int64.to_int n) '\000')
      | [ Int64 n ] ->
          error span "E3004"
            (Printf.sprintf "`Bytes.new` needs a non-negative length, got %Ld" n)
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`Bytes.new` expects an Int64 length, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`Bytes.new` expects 1 argument, got %d" argc))
  | TypeValue "List", "new" -> (
      (* Copies the array's elements into a fresh deque, front to back. *)
      match eval_args () with
      | [ Array xs ] ->
          let l = fresh_list () in
          Array.iter (list_push_back l) xs;
          List l
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`List.new` expects an Array, got %s" (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`List.new` expects 1 argument, got %d" argc))
  | TypeValue "ArrayBuilder", "new" ->
      (* The builder is born empty; its element type is a compile-time
             question the runtime never asks. *)
      if argc <> 0 then
        error span "E3007"
          (Printf.sprintf "`ArrayBuilder.new` expects no arguments, got %d" argc)
      else Builder (fresh_builder ())
  | TypeValue "Map", "new" ->
      (* Each argument is a (key, value) pair; later pairs overwrite
             earlier ones. *)
      let m = fresh_map () in
      List.iter
        (fun a ->
          match a with
          | Tuple [ k; v ] -> map_set span m k v
          | _ ->
              error span "E3007"
                (Printf.sprintf "`Map.new` takes (key, value) pairs, got %s"
                   (type_name a)))
        (eval_args ());
      Map m
  | TypeValue t, m ->
      error span "E3009" (Printf.sprintf "type `%s` has no member `%s` yet" t m)
  | Bytes b, "to_string" ->
      none_expected "to_string";
      String (Bytes.to_string b)
  | v, "to_string" ->
      none_expected "to_string";
      String (to_string v)
  | Array xs, "length" ->
      none_expected "length";
      Int64 (Int64.of_int (Array.length xs))
  | Tuple xs, "length" ->
      none_expected "length";
      Int64 (Int64.of_int (List.length xs))
  | Box r, "read" ->
      none_expected "read";
      !r
  | Box r, "replace" -> (
      let args = eval_args () in
      match args with
      | [ v ] ->
          r := v;
          v
      | _ ->
          error span "E3007"
            (Printf.sprintf "`replace` expects 1 argument, got %d" argc))
  | Atomic cell, "load" ->
      none_expected "load";
      !cell
  | Atomic cell, "store" -> (
      let args = eval_args () in
      match args with
      | [ v ] ->
          cell := v;
          Void
      | _ ->
          error span "E3007"
            (Printf.sprintf "`store` expects 1 argument, got %d" argc))
  | Atomic cell, "exchange" -> (
      let args = eval_args () in
      match args with
      | [ v ] ->
          let old = !cell in
          cell := v;
          old
      | _ ->
          error span "E3007"
            (Printf.sprintf "`exchange` expects 1 argument, got %d" argc))
  | Atomic cell, "compare_exchange" -> (
      let args = eval_args () in
      match args with
      | [ expected; fresh ] ->
          let old = !cell in
          let swapped = equal_value old expected in
          if swapped then cell := fresh;
          Tuple [ Bool swapped; old ]
      | _ ->
          error span "E3007"
            (Printf.sprintf "`compare_exchange` expects 2 arguments, got %d"
               argc))
  | ( Atomic cell,
      (("fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or" | "fetch_xor") as
       mname) ) -> (
      (* The payload dispatches on the value the cell holds: the
             arithmetic pair is Int64's, the bitwise family is Int64's and
             Bool's — the checker refuses the rest by name, and the
             runtime refuses what a gradual call could still reach. *)
      let args = eval_args () in
      match (mname, args, !cell) with
      | _, [ Int64 v ], Int64 old ->
          let computed =
            match mname with
            | "fetch_add" -> Int64 (Int64.add old v)
            | "fetch_sub" -> Int64 (Int64.sub old v)
            | "fetch_and" -> Int64 (Int64.logand old v)
            | "fetch_or" -> Int64 (Int64.logor old v)
            | _ -> Int64 (Int64.logxor old v)
          in
          cell := computed;
          Int64 old
      | ("fetch_and" | "fetch_or" | "fetch_xor"), [ Bool y ], Bool b ->
          let computed =
            match mname with
            | "fetch_and" -> Bool (b && y)
            | "fetch_or" -> Bool (b || y)
            | _ -> Bool (b <> y)
          in
          cell := computed;
          Bool b
      | _, [ v ], (Int64 _ | Bool _) ->
          error span "E3001"
            (Printf.sprintf "`%s` expects %s, got %s" mname
               (match !cell with Bool _ -> "a Bool" | _ -> "an Int64")
               (type_name v))
      | _, _, other ->
          error span "E3001"
            (Printf.sprintf "`%s` expects an Int64 or Bool cell, got %s" mname
               (type_name other)))
  | List l, "push_front" -> (
      match eval_args () with
      | [ v ] ->
          list_push_front l v;
          List l
      | args ->
          error span "E3007"
            (Printf.sprintf "`push_front` expects 1 argument, got %d"
               (List.length args)))
  | List l, "push_back" -> (
      match eval_args () with
      | [ v ] ->
          list_push_back l v;
          List l
      | args ->
          error span "E3007"
            (Printf.sprintf "`push_back` expects 1 argument, got %d"
               (List.length args)))
  | List l, "pop_front" ->
      none_expected "pop_front";
      list_pop_front span l
  | List l, "pop_back" ->
      none_expected "pop_back";
      list_pop_back span l
  | List l, "to_array" ->
      none_expected "to_array";
      Array (Array.of_list (list_values l))
  | List l, "length" ->
      none_expected "length";
      Int64 (Int64.of_int l.lsize)
  | Builder b, "push" -> (
      match eval_args () with
      | [ v ] ->
          builder_push b v;
          Builder b
      | args ->
          error span "E3007"
            (Printf.sprintf "`push` expects 1 argument, got %d"
               (List.length args)))
  | Builder b, "get" -> (
      match eval_args () with
      | [ i ] -> builder_get span b i
      | args ->
          error span "E3007"
            (Printf.sprintf "`get` expects 1 argument, got %d"
               (List.length args)))
  | Builder b, "to_array" ->
      none_expected "to_array";
      builder_to_array b
  | Builder b, "length" ->
      none_expected "length";
      Int64 (Int64.of_int b.bsize)
  | Bytes b, "length" ->
      none_expected "length";
      Int64 (Int64.of_int (Bytes.length b))
  | Bytes b, "to_hex" ->
      none_expected "to_hex";
      let digits = "0123456789abcdef" in
      let out = Bytes.create (2 * Bytes.length b) in
      for i = 0 to Bytes.length b - 1 do
        let v = Char.code (Bytes.get b i) in
        Bytes.set out (2 * i) digits.[v lsr 4];
        Bytes.set out ((2 * i) + 1) digits.[v land 15]
      done;
      String (Bytes.to_string out)
  | Bytes b, "get" -> (
      match eval_args () with
      | [ Int64 i ] when i >= 0L && i < Int64.of_int (Bytes.length b) ->
          Int64 (Int64.of_int (Char.code (Bytes.get b (Int64.to_int i))))
      | [ Int64 i ] ->
          error span "E3004"
            (Printf.sprintf "index %Ld is out of bounds for a length-%d Bytes" i
               (Bytes.length b))
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`get` expects an Int64 index, got %s" (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`get` expects 1 argument, got %d"
               (List.length args)))
  | Bytes b, "set" -> (
      match eval_args () with
      | [ Int64 i; Int64 v ]
        when i >= 0L
             && i < Int64.of_int (Bytes.length b)
             && v >= 0L && v <= 255L ->
          Bytes.set b (Int64.to_int i) (Char.chr (Int64.to_int v));
          Int64 v
      | [ Int64 i; Int64 v ] when i < 0L || i >= Int64.of_int (Bytes.length b)
        ->
          error span "E3004"
            (Printf.sprintf "index %Ld is out of bounds for a length-%d Bytes" i
               (Bytes.length b))
      | [ Int64 _; Int64 v ] ->
          error span "E3004"
            (Printf.sprintf "byte value %Ld is out of range for a byte (0-255)"
               v)
      | [ Int64 _; v ] ->
          error span "E3001"
            (Printf.sprintf "`set` expects an Int64 byte value, got %s"
               (type_name v))
      | [ v; _ ] ->
          error span "E3001"
            (Printf.sprintf "`set` expects an Int64 index, got %s" (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`set` expects 2 arguments, got %d"
               (List.length args)))
  | Bytes b, (("get_u16_le" | "get_u32_le") as mname) -> (
      let width = if mname = "get_u16_le" then 2 else 4 in
      match eval_args () with
      | [ Int64 i ]
        when i >= 0L
             && Int64.add i (Int64.of_int width)
                <= Int64.of_int (Bytes.length b) ->
          let i = Int64.to_int i in
          let acc = ref 0 in
          for k = width - 1 downto 0 do
            acc := (!acc lsl 8) lor Char.code (Bytes.get b (i + k))
          done;
          Int64 (Int64.of_int !acc)
      | [ Int64 i ] ->
          error span "E3004"
            (Printf.sprintf
               "index %Ld is out of bounds for a %s read on a length-%d Bytes" i
               mname (Bytes.length b))
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`%s` expects an Int64 index, got %s" mname
               (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`%s` expects 1 argument, got %d" mname
               (List.length args)))
  | Bytes b, (("set_u16_le" | "set_u32_le") as mname) -> (
      let width = if mname = "set_u16_le" then 2 else 4 in
      match eval_args () with
      | [ Int64 i; Int64 v ]
        when i >= 0L
             && Int64.add i (Int64.of_int width)
                <= Int64.of_int (Bytes.length b) ->
          let i = Int64.to_int i in
          let v =
            Int64.to_int v land if width = 2 then 0xFFFF else 0xFFFFFFFF
          in
          for k = 0 to width - 1 do
            Bytes.set b (i + k) (Char.chr ((v lsr (8 * k)) land 0xFF))
          done;
          Int64 (Int64.of_int v)
      | [ Int64 i; Int64 _ ] ->
          error span "E3004"
            (Printf.sprintf
               "index %Ld is out of bounds for a %s write on a length-%d Bytes"
               i mname (Bytes.length b))
      | [ Int64 _; v ] ->
          error span "E3001"
            (Printf.sprintf "`%s` expects an Int64 value, got %s" mname
               (type_name v))
      | [ v; _ ] ->
          error span "E3001"
            (Printf.sprintf "`%s` expects an Int64 index, got %s" mname
               (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`%s` expects 2 arguments, got %d" mname
               (List.length args)))
  | Bytes b, "get_u64_le" -> (
      match eval_args () with
      | [ Int64 i ]
        when i >= 0L && Int64.add i 8L <= Int64.of_int (Bytes.length b) ->
          let i = Int64.to_int i in
          let acc = ref 0L in
          for k = 7 downto 0 do
            acc :=
              Int64.logor (Int64.shift_left !acc 8)
                (Int64.of_int (Char.code (Bytes.get b (i + k))))
          done;
          Int64 !acc
      | [ Int64 i ] ->
          error span "E3004"
            (Printf.sprintf
               "index %Ld is out of bounds for a get_u64_le read on a \
                length-%d Bytes"
               i (Bytes.length b))
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`get_u64_le` expects an Int64 index, got %s"
               (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`get_u64_le` expects 1 argument, got %d"
               (List.length args)))
  | Bytes b, "set_u64_le" -> (
      match eval_args () with
      | [ Int64 i; Int64 v ]
        when i >= 0L && Int64.add i 8L <= Int64.of_int (Bytes.length b) ->
          let i = Int64.to_int i in
          for k = 0 to 7 do
            Bytes.set b (i + k)
              (Char.chr
                 (Int64.to_int
                    (Int64.logand (Int64.shift_right_logical v (8 * k)) 0xFFL)))
          done;
          Int64 v
      | [ Int64 i; Int64 _ ] ->
          error span "E3004"
            (Printf.sprintf
               "index %Ld is out of bounds for a set_u64_le write on a \
                length-%d Bytes"
               i (Bytes.length b))
      | [ Int64 _; v ] ->
          error span "E3001"
            (Printf.sprintf "`set_u64_le` expects an Int64 value, got %s"
               (type_name v))
      | [ v; _ ] ->
          error span "E3001"
            (Printf.sprintf "`set_u64_le` expects an Int64 index, got %s"
               (type_name v))
      | args ->
          error span "E3007"
            (Printf.sprintf "`set_u64_le` expects 2 arguments, got %d"
               (List.length args)))
  | String s, "to_bytes" ->
      none_expected "to_bytes";
      Bytes (Bytes.of_string s)
  | TcpConn c, "read_line" ->
      none_expected "read_line";
      Effect.perform (Net_read_line (c, span))
  | TcpConn c, "read_exactly" -> (
      match eval_args () with
      | [ Int64 n ] ->
          Effect.perform (Net_read_exactly (c, Int64.to_int n, span))
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`read_exactly` expects an Int64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`read_exactly` expects 1 argument, got %d" argc))
  | TcpConn c, "read_all" ->
      none_expected "read_all";
      Effect.perform (Net_read_all (c, span))
  | TcpConn c, "write" -> (
      match eval_args () with
      | [ String s ] -> Effect.perform (Net_write (c, s, span))
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`write` expects a String, got %s" (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`write` expects 1 argument, got %d" argc))
  | TcpConn c, "close" ->
      none_expected "close";
      Effect.perform (Net_close_conn (c, span))
  | TcpConn c, "set_timeout" -> (
      match eval_args () with
      | [ Float f ] when f >= 0.0 ->
          c.ctimeout <- f;
          TcpConn c
      | [ Float _ ] -> error span "E3007" "the timeout must not be negative"
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`set_timeout` expects a Float64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`set_timeout` expects 1 argument, got %d" argc))
  | TcpListener l, "accept" ->
      none_expected "accept";
      Effect.perform (Net_accept (l, span))
  | TcpListener { lunix = true; ldesc; _ }, "port" ->
      error span "E3007"
        (Printf.sprintf "a unix-domain listener (%s) has no port" ldesc)
  | TcpListener l, "port" ->
      none_expected "port";
      Int64 (Int64.of_int l.lport)
  | TcpListener l, "close" ->
      none_expected "close";
      Effect.perform (Net_close_listener (l, span))
  | TcpListener l, "set_timeout" -> (
      match eval_args () with
      | [ Float f ] when f >= 0.0 ->
          l.ltimeout <- f;
          TcpListener l
      | [ Float _ ] -> error span "E3007" "the timeout must not be negative"
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`set_timeout` expects a Float64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`set_timeout` expects 1 argument, got %d" argc))
  | UdpSocket u, "send_to" -> (
      match eval_args () with
      | [ String host; Int64 port; String data ] ->
          (* The handler resolves the host; failure rides back in
                 the tuple like every other data-driven net failure. *)
          Effect.perform
            (Net_udp_send_to (u, host, Int64.to_int port, data, span))
      | _ ->
          error span "E3007"
            "`send_to` expects (host String, port Int64, data String)")
  | UdpSocket u, "recv_from" ->
      none_expected "recv_from";
      let received = Effect.perform (Net_udp_recv_from (u, span)) in
      received
  | UdpSocket u, "port" ->
      none_expected "port";
      Int64 (Int64.of_int u.uport)
  | UdpSocket u, "close" ->
      none_expected "close";
      Effect.perform (Net_udp_close (u, span))
  | UdpSocket u, "set_timeout" -> (
      match eval_args () with
      | [ Float f ] when f >= 0.0 ->
          u.utimeout <- f;
          UdpSocket u
      | [ Float _ ] -> error span "E3007" "the timeout must not be negative"
      | [ v ] ->
          error span "E3001"
            (Printf.sprintf "`set_timeout` expects a Float64, got %s"
               (type_name v))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`set_timeout` expects 1 argument, got %d" argc))
  | String s, "length" ->
      none_expected "length";
      Int64 (Int64.of_int (String.length s))
  | String s, "chars" ->
      none_expected "chars";
      string_chars span s
  | String s, "substring" -> (
      match eval_args () with
      | [ Int64 start; Int64 len ]
        when start >= 0L && len >= 0L
             && Int64.add start len <= Int64.of_int (String.length s) ->
          String (String.sub s (Int64.to_int start) (Int64.to_int len))
      | [ Int64 start; Int64 len ] ->
          error span "E3004"
            (Printf.sprintf
               "substring (%Ld, %Ld) is out of bounds for a length-%d String"
               start len (String.length s))
      | _ ->
          error span "E3007" "`substring` expects (start Int64, length Int64)")
  | String s, "split" -> (
      match eval_args () with
      | [ String sep ] when sep <> "" ->
          Array
            (Array.of_list
               (List.map (fun part -> String part) (split_on_string sep s)))
      | [ String _ ] -> error span "E3007" "the separator must not be empty"
      | _ -> error span "E3007" "`split` expects a String separator")
  | String s, "trim" ->
      none_expected "trim";
      String (String.trim s)
  | String s, "lower" ->
      none_expected "lower";
      String (String.lowercase_ascii s)
  | String s, "upper" ->
      none_expected "upper";
      String (String.uppercase_ascii s)
  | String s, "index_of" -> (
      match eval_args () with
      | [ String needle ] ->
          let rec find i =
            if i + String.length needle > String.length s then None
            else if String.sub s i (String.length needle) = needle then Some i
            else find (i + 1)
          in
          Int64 (Int64.of_int (match find 0 with Some i -> i | None -> -1))
      | _ -> error span "E3007" "`index_of` expects a String needle")
  | String s, "starts_with?" -> (
      match eval_args () with
      | [ String prefix ] -> Bool (String.starts_with ~prefix s)
      | _ -> error span "E3007" "`starts_with?` expects a String prefix")
  | String s, "ends_with?" -> (
      match eval_args () with
      | [ String suffix ] -> Bool (String.ends_with ~suffix s)
      | _ -> error span "E3007" "`ends_with?` expects a String suffix")
  | String s, "contains?" -> (
      match eval_args () with
      | [ String str ] ->
          let n = String.length str in
          let rec find i =
            if i + n > String.length s then false
            else if String.equal (String.sub s i n) str then true
            else find (i + 1)
          in
          Bool (find 0)
      | _ -> error span "E3007" "`contains?` expects a String substring")
  | String s, "replace" -> (
      match eval_args () with
      | [ String needle; String replacement ] when needle <> "" ->
          String (String.concat replacement (split_on_string needle s))
      | [ String _; String _ ] ->
          error span "E3007" "the needle must not be empty"
      | _ ->
          error span "E3007"
            "`replace` expects (needle String, replacement String)")
  | String s, "to_int64" -> (
      match parse_decimal s with
      | Some n -> Int64 n
      | None ->
          error span "E3007" (Printf.sprintf "cannot parse `%s` as an Int64" s))
  | String s, "to_float64" -> (
      none_expected "to_float64";
      match parse_float64 s with
      | Some f -> Float f
      | None ->
          error span "E3007" (Printf.sprintf "cannot parse `%s` as a Float64" s)
      )
  | Array xs, "append" -> (
      match eval_args () with
      | [ v ] -> Array (Array.append xs [| v |])
      | _ ->
          error span "E3007"
            (Printf.sprintf "`append` expects 1 argument, got %d" argc))
  | Array xs, "join" -> (
      match eval_args () with
      | [ String sep ] ->
          String
            (String.concat sep
               (Array.to_list
                  (Array.map
                     (fun v ->
                       match v with
                       | String s -> s
                       | other ->
                           error span "E3001"
                             (Printf.sprintf
                                "`join` expects String elements, got %s"
                                (type_name other)))
                     xs)))
      | [ _ ] -> error span "E3007" "`join` expects a String separator"
      | _ ->
          error span "E3007"
            (Printf.sprintf "`join` expects 1 argument, got %d" argc))
  | Array xs, "sort" ->
      none_expected "sort";
      Array (emo_array_sort xs)
  | Array xs, "map" -> (
      let args = eval_args () in
      match args with
      | [ f ] ->
          Array
            (Array.init (Array.length xs) (fun i ->
                 apply f span [ (None, xs.(i)) ]))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`map` expects 1 argument, got %d" argc))
  | Array xs, "select" -> (
      let args = eval_args () in
      match args with
      | [ f ] ->
          let kept = ref [] in
          Array.iter
            (fun x ->
              match apply f span [ (None, x) ] with
              | Bool true -> kept := x :: !kept
              | Bool false -> ()
              | other ->
                  error span "E3001"
                    (Printf.sprintf "`select` block must return Bool, got %s"
                       (type_name other)))
            xs;
          Array (Array.of_list (List.rev !kept))
      | _ ->
          error span "E3007"
            (Printf.sprintf "`select` expects 1 argument, got %d" argc))
  | Array xs, "reduce" -> (
      let args = eval_args () in
      match args with
      | [ init; f ] ->
          let acc = ref init in
          Array.iter
            (fun x -> acc := apply f span [ (None, !acc); (None, x) ])
            xs;
          !acc
      | _ ->
          error span "E3007"
            (Printf.sprintf "`reduce` expects 2 arguments, got %d" argc))
  | Map m, "get" -> (
      match eval_args () with
      | [ k ] -> map_get span m k
      | args ->
          error span "E3007"
            (Printf.sprintf "`get` expects 1 argument, got %d"
               (List.length args)))
  | Map m, "set" -> (
      match eval_args () with
      | [ k; v ] ->
          map_set span m k v;
          Map m
      | _ -> error span "E3007" "`set` expects (key, value)")
  | Map m, "has" -> (
      match eval_args () with
      | [ k ] -> Bool (map_key_ok k && Hashtbl.mem m.entries k)
      | args ->
          error span "E3007"
            (Printf.sprintf "`has` expects 1 argument, got %d"
               (List.length args)))
  | Map m, "remove" -> (
      match eval_args () with
      | [ k ] ->
          if map_key_ok k && Hashtbl.mem m.entries k then (
            Hashtbl.remove m.entries k;
            m.order <- List.filter (fun kk -> not (equal_value kk k)) m.order);
          Map m
      | args ->
          error span "E3007"
            (Printf.sprintf "`remove` expects 1 argument, got %d"
               (List.length args)))
  | Map m, "length" ->
      none_expected "length";
      Int64 (Int64.of_int (Hashtbl.length m.entries))
  | Map m, "keys" ->
      none_expected "keys";
      Array (Array.of_list (map_keys m))
  | Map m, "values" ->
      none_expected "values";
      Array
        (Array.of_list
           (List.map (fun k -> Hashtbl.find m.entries k) (map_keys m)))
  | Instance i, "is" -> (
      let args = eval_args () in
      match args with
      | [ t ] -> Bool (runtime_is span (Instance i) t)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`is` expects 1 argument, got %d" argc))
  | ClassInstance i, "is" -> (
      let args = eval_args () in
      match args with
      | [ t ] -> Bool (runtime_is span (ClassInstance i) t)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`is` expects 1 argument, got %d" argc))
  | (EnumMember _ as v), "is" -> (
      let args = eval_args () in
      match args with
      | [ t ] -> Bool (runtime_is span v t)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`is` expects 1 argument, got %d" argc))
  | Instance i, mname ->
      error span "E3007"
        (Printf.sprintf "NoMethodError: `%s` has no method `%s`" i.istruct.cname
           mname)
  | ClassInstance i, mname ->
      error span "E3007"
        (Printf.sprintf "NoMethodError: `%s` has no method `%s`" i.cdef.cname
           mname)
  | Obj o, "is" -> (
      let args = eval_args () in
      match args with
      | [ t ] -> Bool (runtime_is span (Obj o) t)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`is` expects 1 argument, got %d" argc))
  | v, "is" -> (
      (* Every value answers `is` — the built-in kind names test the
         value's own kind (`v.is(String)`), the declared names test
         instances and enum members as before. *)
      let args = eval_args () in
      match args with
      | [ t ] -> Bool (runtime_is span v t)
      | _ ->
          error span "E3007"
            (Printf.sprintf "`is` expects 1 argument, got %d" argc))
  | Obj o, mname -> (
      match Hashtbl.find_opt o.omethods mname with
      | Some (_arity, f) ->
          let args = eval_args () in
          f args
      | None ->
          error span "E3007"
            (Printf.sprintf "NoMethodError: `%s` has no method `%s`" o.ocname
               mname))
  | v, m ->
      error span "E3007"
        (Printf.sprintf "%s has no method `%s`" (type_name v) m)

(* A builtin or a runtime implementation binds positionally whatever names
   the arguments carry — the checker reads the names; only a closure's
   parameters are addressed by name at run time. *)
and apply f span args =
  match f with
  | ArrowBlock closure -> apply_closure closure span args
  | BuiltinFn name -> apply_builtin span name (List.map snd args)
  | RuntimeImplFn name -> apply_runtime_impl span name (List.map snd args)
  | ForeignFn name ->
      error span "E3009"
        (Printf.sprintf
           "the foreign definition `%s` runs only in compiled programs (use \
            emo build)"
           name)
  | v ->
      error span "E3007"
        (Printf.sprintf "%s is not callable"
           (String.capitalize_ascii (type_name v)))

(* Binds the arguments to the parameters: positionals fill the first free
   slot left to right, named arguments address their parameter directly. *)
and bind_params closure span args =
  (* The every-call shape — all positional, arity matching — binds
     straight down the parameter list: no queue, no named-argument
     table, no array copy. Anything else (named arguments, arity
     mismatches) takes the general path below, whose diagnostics are
     the same either way. *)
  let rec all_positional = function
    | [] -> true
    | (None, _) :: rest -> all_positional rest
    | (Some _, _) :: _ -> false
  in
  if all_positional args then (
    let positional_count = List.length args in
    if positional_count <> List.length closure.params then
      error span "E3007"
        (Printf.sprintf "`%s` expects %d argument%s, got %d" closure.def_name
           (List.length closure.params)
           (if List.length closure.params = 1 then "" else "s")
           positional_count);
    let frame = child closure.env in
    let rec bind params args =
      match (params, args) with
      | [], [] -> frame
      | p :: ps, (_, v) :: rest ->
          (match param_refuses p v with
          | Some message -> error span "E3007" message
          | None -> ());
          define frame p.Ast.param_name ~mutable_:false v;
          bind ps rest
      | _ -> assert false
      (* the count check above pins both lists to the same length *)
    in
    bind closure.params args)
  else
    let params = Array.of_list closure.params in
    let positional = Queue.create () in
    let named = Hashtbl.create 4 in
    List.iter
      (fun (name, value) ->
        match name with
        | None -> Queue.push value positional
        | Some name ->
            if Hashtbl.mem named name then
              error span "E3007"
                (Printf.sprintf "the argument `%s` is passed twice" name);
            Hashtbl.replace named name value)
      args;
    let positional_count = Queue.length positional in
    let named_count = Hashtbl.length named in
    if positional_count + named_count <> Array.length params then
      error span "E3007"
        (Printf.sprintf "`%s` expects %d argument%s, got %d" closure.def_name
           (Array.length params)
           (if Array.length params = 1 then "" else "s")
           (positional_count + named_count));
    let frame = child closure.env in
    Array.iter
      (fun p ->
        let { Ast.param_name; _ } = p in
        let value =
          match Hashtbl.find_opt named param_name with
          | Some v ->
              Hashtbl.remove named param_name;
              v
          | None ->
              if Queue.is_empty positional then
                error span "E3007"
                  (Printf.sprintf "`%s` is missing an argument for `%s`"
                     closure.def_name param_name)
              else Queue.pop positional
        in
        (match param_refuses p value with
        | Some message -> error span "E3007" message
        | None -> ());
        define frame param_name ~mutable_:false value)
      params;
    let leftover =
      Hashtbl.fold
        (fun k _ acc -> if acc = None then Some k else acc)
        named None
    in
    match leftover with
    | Some name ->
        error span "E3007"
          (Printf.sprintf "`%s` has no parameter named `%s`" closure.def_name
             name)
    | None -> frame

and apply_closure closure span args = eval_body closure span args

(* The os module's syscalls run synchronously; OS failures surface as
   ordinary Emo exceptions with the OS reason attached. *)
(* Unix.file_descr is int-represented in this runtime and the module
   exposes no converters; the interop goes through representation. *)
and fd_int (fd : Unix.file_descr) : int = Obj.magic fd
and fd_of_int (n : int) : Unix.file_descr = Obj.magic n

and os_try span (f : unit -> value) : value =
  match f () with
  | v -> v
  | exception Unix.Unix_error (e, fn, arg) ->
      raise
        (net_raise span
           (Printf.sprintf "os: %s%s: %s" fn
              (if arg = "" then "" else " " ^ arg)
              (Unix.error_message e)))
  | exception Sys_error message -> raise (net_raise span ("os: " ^ message))

(* The data-driven os failures are values: the call answers
   (R.ok, value) or (R.error, reason), the reason the same text the
   exception carried (CHECK.md, error handling). [os_try] remains only
   for the carved-out [waitpid]. *)
and os_result span (f : unit -> value) : value =
  match f () with
  | v -> Tuple [ EnumMember ("R", "ok"); v ]
  | exception Unix.Unix_error (e, fn, arg) ->
      Tuple
        [
          EnumMember ("R", "error");
          String
            (Printf.sprintf "os: %s%s: %s" fn
               (if arg = "" then "" else " " ^ arg)
               (Unix.error_message e));
        ]
  | exception Sys_error message ->
      Tuple [ EnumMember ("R", "error"); String ("os: " ^ message) ]

(* The signal dispositions: the classic range rides ahead of the call so
   an out-of-range number answers the same reason text on every target
   (`os: signal_ignore 99: invalid signal`), not strerror's whim. *)
and os_signal_mode span what sig_no behavior : value =
  if sig_no < 1L || sig_no > 31L then
    Tuple
      [
        EnumMember ("R", "error");
        String (Printf.sprintf "os: %s %Ld: invalid signal" what sig_no);
      ]
  else
    os_result span (fun () ->
        Sys.set_signal (Int64.to_int sig_no) behavior;
        Int64 0L)

(* The rand package's answer shape: the OS entropy source's failures are
   data — the source refused — and the reason carries the package's own
   prefix. *)
and rand_result (f : unit -> value) : value =
  match f () with
  | v -> Tuple [ EnumMember ("R", "ok"); v ]
  | exception Unix.Unix_error (e, fn, arg) ->
      Tuple
        [
          EnumMember ("R", "error");
          String
            (Printf.sprintf "rand: %s%s: %s" fn
               (if arg = "" then "" else " " ^ arg)
               (Unix.error_message e));
        ]
  | exception Sys_error message ->
      Tuple [ EnumMember ("R", "error"); String ("rand: " ^ message) ]

(* The entropy source: /dev/urandom, read to the full count — the kernel
   never answers short once the pool is seeded, and the loop keeps the
   contract explicit. *)
and read_entropy (n : int) : Bytes.t =
  let fd = Unix.openfile "/dev/urandom" [ Unix.O_RDONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      let buf = Bytes.create n in
      let rec fill got =
        if got < n then begin
          let read = Unix.read fd buf got (n - got) in
          if read = 0 then raise (Sys_error "the entropy source closed early");
          fill (got + read)
        end
      in
      fill 0;
      buf)

(* ---- printf ----

   The renderer anchors on C17 §7.21.6.1: the numeric conversions go
   through the platform's snprintf (via Printf), so the interpreter and
   the C target agree byte-for-byte by construction.
   `%s` pads by bytes on its own — Emo strings carry explicit lengths and
   may hold NULs, which a C `%s` could not carry across. The `0` flag is
   ignored there (the standard leaves it undefined for `%s`); space
   padding applies. *)

and printf_type_name (v : value) : string =
  match v with
  | Int64 _ -> "Int64"
  | Byte _ -> "Byte"
  | Float _ -> "Float64"
  | Bool _ -> "Bool"
  | Char _ -> "Char"
  | String _ -> "String"
  | Array _ -> "Array"
  | _ -> "value"

and printf_pull span items idx conv =
  if !idx >= Array.length items then assert false;
  let v = items.(!idx) in
  incr idx;
  match (conv, v) with
  | ('*' | 'd' | 'i' | 'u' | 'o' | 'x' | 'X'), Int64 n -> `I64 n
  | ('*' | 'd' | 'i' | 'u' | 'o' | 'x' | 'X'), Byte n -> `I n
  | 'c', Char c -> `C (Emo_support.Utf8.encode c)
  | 'c', Byte n -> `C (String.make 1 (Char.chr (n land 255)))
  | 'c', Int64 n -> `C (String.make 1 (Char.chr (Int64.to_int n land 255)))
  | 's', String str -> `S str
  | ('f' | 'F' | 'e' | 'E' | 'g' | 'G'), Float f -> `F f
  | _, v ->
      error span "E3001"
        (Printf.sprintf "printf: `%%%c` expects %s, got %s" conv
           (match conv with
           | 'c' -> "a Char, Byte, or Int64"
           | 's' -> "a String"
           | 'f' | 'F' | 'e' | 'E' | 'g' | 'G' -> "a Float64"
           | _ -> "an Int64")
           (printf_type_name v))

(* C's %F is %f with INF and NAN spelled uppercase. *)
and printf_upper_special (s : string) : string =
  let b = Buffer.create (String.length s) in
  let len = String.length s in
  let i = ref 0 in
  while !i < len do
    if !i + 3 <= len && (String.sub s !i 3 = "inf" || String.sub s !i 3 = "nan")
    then begin
      Buffer.add_string b (String.uppercase_ascii (String.sub s !i 3));
      i := !i + 3
    end
    else begin
      Buffer.add_char b s.[!i];
      incr i
    end
  done;
  Buffer.contents b

(* '#' on the float conversions: OCaml's Printf drops the flag, so
   these paths build C's '#'' semantics by hand. f and e need the point
   at precision zero; g re-derives its body from the correctly rounded
   %.Pe digits (the platform's own rounding), keeping every digit. *)
and printf_num_pad sign body width minus zero =
  let total = String.length sign + String.length body in
  if width <= total then sign ^ body
  else begin
    let fill = width - total in
    if minus then sign ^ body ^ String.make fill ' '
    else if zero then sign ^ String.make fill '0' ^ body
    else String.make fill ' ' ^ sign ^ body
  end

and printf_hash_float conv minus plus space letter width prec f =
  let zero = false in
  (* C's '#' says nothing for a non-finite: the body is the plain
     spelling, the upper letters included — walking the digits of "nan"
     would die looking for an exponent. *)
  if Float.is_nan f || Float.is_infinite f then begin
    let raw =
      if Float.is_nan f then "nan" else if f < 0.0 then "-inf" else "inf"
    in
    let raw =
      if conv = 'F' || conv = 'E' || conv = 'G' then printf_upper_special raw
      else raw
    in
    let sign =
      if raw.[0] = '-' then "-"
      else if plus then "+"
      else if space then " "
      else ""
    in
    let body =
      if raw.[0] = '-' then String.sub raw 1 (String.length raw - 1) else raw
    in
    ignore letter;
    printf_num_pad sign body width minus zero
  end
  else
    match conv with
    | 'f' | 'F' ->
        let rendered =
          Printf.sprintf "%.*f" (match prec with Some p -> p | None -> 6) f
        in
        let body =
          match prec with
          | Some 0 when not (String.contains rendered '.') -> rendered ^ "."
          | _ -> rendered
        in
        let sign =
          if body <> "" && body.[0] = '-' then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        let body =
          if sign = "-" then String.sub body 1 (String.length body - 1)
          else body
        in
        printf_num_pad sign body width minus zero
    | 'e' | 'E' ->
        let rendered =
          Printf.sprintf "%.*e" (match prec with Some p -> p | None -> 6) f
        in
        let body =
          match prec with
          | Some 0 when not (String.contains rendered '.') ->
              let epos = String.index rendered 'e' in
              String.sub rendered 0 epos ^ "."
              ^ String.sub rendered epos (String.length rendered - epos)
          | _ -> rendered
        in
        let sign =
          if body <> "" && body.[0] = '-' then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        let body =
          if sign = "-" then String.sub body 1 (String.length body - 1)
          else body
        in
        printf_num_pad sign body width minus zero
    | _ ->
        (* C's %g with '#': the trailing zeros stay. *)
        let p =
          match prec with Some p -> if p = 0 then 1 else p | None -> 6
        in
        let sci = Printf.sprintf "%.*e" (p - 1) f in
        let epos = String.index sci 'e' in
        let mantissa = String.sub sci 0 epos in
        let x =
          int_of_string
            (String.sub sci (epos + 1) (String.length sci - epos - 1))
        in
        let digits = String.concat "" (String.split_on_char '.' mantissa) in
        let negative = digits <> "" && digits.[0] = '-' in
        let digits =
          if negative then String.sub digits 1 (String.length digits - 1)
          else digits
        in
        let count = String.length digits in
        let body =
          if x >= -4 && x < p then begin
            let point = x + 1 in
            if point <= 0 then "0." ^ String.make (-point) '0' ^ digits
            else if point >= count then digits ^ String.make (point - count) '0'
            else
              String.sub digits 0 point ^ "."
              ^ String.sub digits point (count - point)
          end
          else begin
            let frac =
              if count > 1 then String.sub digits 1 (count - 1) else ""
            in
            let e = if conv = 'G' then "E" else "e" in
            let a = abs x in
            let xstr =
              (if x < 0 then "-" else "+")
              ^ (if a < 10 then "0" else "")
              ^ string_of_int a
            in
            if count > 1 then String.make 1 digits.[0] ^ "." ^ frac ^ e ^ xstr
            else String.make 1 digits.[0] ^ e ^ xstr
          end
        in
        let sign =
          if negative then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        ignore letter;
        printf_num_pad sign body width minus zero

and printf_render span (fmt : string) (items : value array) : string =
  let parts =
    try Emo_support.Printf_format.parse fmt
    with Emo_support.Printf_format.Bad message -> error span "E3001" message
  in
  let slots = Emo_support.Printf_format.consumed_slots parts in
  if slots <> Array.length items then
    error span "E3001"
      (Printf.sprintf
         "printf: the format consumes %d argument(s), the tuple has %d \
          element(s)"
         slots (Array.length items));
  let buf = Buffer.create (String.length fmt * 2) in
  let idx = ref 0 in
  (* One numeric conversion through snprintf with a constructed C
     format; [template] types the dynamic format for the checker. *)
  let via_snprintf template flags width prec (letter : string) value =
    let b = Buffer.create 16 in
    Buffer.add_char b '%';
    Buffer.add_string b flags;
    if width > 0 then Buffer.add_string b (string_of_int width);
    (match prec with
    | Some p ->
        Buffer.add_char b '.';
        Buffer.add_string b (string_of_int p)
    | None -> ());
    Buffer.add_string b letter;
    Printf.sprintf (Scanf.format_from_string (Buffer.contents b) template) value
  in
  let pad body width minus =
    let missing = width - String.length body in
    if missing <= 0 then Buffer.add_string buf body
    else if minus then begin
      Buffer.add_string buf body;
      Buffer.add_string buf (String.make missing ' ')
    end
    else begin
      Buffer.add_string buf (String.make missing ' ');
      Buffer.add_string buf body
    end
  in
  List.iter
    (fun part ->
      match part with
      | Emo_support.Printf_format.Text text -> Buffer.add_string buf text
      | Emo_support.Printf_format.Spec s when s.conv = '%' ->
          Buffer.add_char buf '%'
      | Emo_support.Printf_format.Spec s -> (
          let minus = ref s.minus in
          let width =
            match s.width with
            | Some Star -> (
                match printf_pull span items idx '*' with
                | `I64 n ->
                    let w = Int64.to_int n in
                    if w < 0 then begin
                      minus := true;
                      -w
                    end
                    else w
                | `I n ->
                    if n < 0 then (
                      minus := true;
                      -n)
                    else n
                | _ -> assert false)
            | Some (Fixed n) -> n
            | None -> 0
          in
          let prec =
            match s.prec with
            | Some Star -> (
                match printf_pull span items idx '*' with
                | `I64 n ->
                    let p = Int64.to_int n in
                    if p < 0 then None else Some p
                | `I n -> if n < 0 then None else Some n
                | _ -> assert false)
            | Some (Fixed p) -> Some p
            | None -> None
          in
          let flags =
            let b = Buffer.create 8 in
            if !minus then Buffer.add_char b '-';
            if s.plus then Buffer.add_char b '+';
            if s.space then Buffer.add_char b ' ';
            if s.hash then Buffer.add_char b '#';
            (* '-' wins over '0', per C. *)
            if s.zero && not !minus then Buffer.add_char b '0';
            Buffer.contents b
          in
          match printf_pull span items idx s.conv with
          | `I64 n ->
              let letter =
                match s.conv with
                | 'd' | 'i' -> "d"
                | 'u' -> "u"
                | 'o' -> "o"
                | 'x' -> "x"
                | c -> String.make 1 c
              in
              pad
                (via_snprintf "%Ld" flags width prec ("L" ^ letter) n)
                width !minus
          | `I n ->
              let letter =
                match s.conv with 'd' | 'i' -> "d" | c -> String.make 1 c
              in
              pad (via_snprintf "%d" flags width prec letter n) width !minus
          | `C c -> pad c width !minus
          | `S str ->
              let body =
                match prec with
                | Some p when p < String.length str -> String.sub str 0 p
                | _ -> str
              in
              pad body width !minus
          | `F f ->
              let letter = if s.conv = 'F' then "f" else String.make 1 s.conv in
              let rendered =
                if s.hash then
                  printf_hash_float s.conv !minus s.plus s.space letter width
                    prec f
                else via_snprintf "%f" flags width prec letter f
              in
              let rendered =
                if s.conv = 'F' then printf_upper_special rendered else rendered
              in
              pad rendered width !minus))
    parts;
  Buffer.contents buf

(* ---- quote substitution (docs/macros.md) ----

   The template carries placeholder identifiers where `${expr}` holes
   stood; substitution replaces each with the hole's tree. Holes splice
   expression trees — anything else landing in expression position is a
   compile-time error. Declaration structure inside the template is
   literal (the Syntax constructors own it), so struct/interface/enum/group
   bodies pass through untouched. *)

and subst_expr holes (e : Ast.expr) : Ast.expr =
  let se = subst_expr holes in
  match e.Ast.desc with
  | Ast.Ident n -> (
      match Hashtbl.find_opt holes n with
      | Some (Sx_expr sub) -> sub
      | Some _ ->
          error e.Ast.span "E4309"
            "this quote hole splices a non-expression tree"
      | None -> e)
  | Ast.Interpolated parts ->
      {
        e with
        Ast.desc =
          Ast.Interpolated
            (List.map
               (function
                 | Ast.Literal_text t -> Ast.Literal_text t
                 | Ast.Part_expr pe -> Ast.Part_expr (se pe))
               parts);
      }
  | Ast.Member (b, n) -> { e with Ast.desc = Ast.Member (se b, n) }
  | Ast.Index (b, i) -> { e with Ast.desc = Ast.Index (se b, se i) }
  | Ast.Call (f, args) ->
      {
        e with
        Ast.desc =
          Ast.Call
            ( se f,
              List.map
                (fun a -> { a with Ast.arg_value = se a.Ast.arg_value })
                args );
      }
  | Ast.Arrow_block (ps, body) ->
      {
        e with
        Ast.desc = Ast.Arrow_block (ps, List.map (subst_stmt holes) body);
      }
  | Ast.Tuple es -> { e with Ast.desc = Ast.Tuple (List.map se es) }
  | Ast.Array_literal es ->
      { e with Ast.desc = Ast.Array_literal (List.map se es) }
  | Ast.Map_literal entries ->
      {
        e with
        Ast.desc =
          Ast.Map_literal (List.map (fun (k, v) -> (se k, se v)) entries);
      }
  | Ast.If_expr { cond; then_expr; else_expr } ->
      {
        e with
        Ast.desc =
          Ast.If_expr
            {
              cond = se cond;
              then_expr = se then_expr;
              else_expr = se else_expr;
            };
      }
  | Ast.Unary (op, x) -> { e with Ast.desc = Ast.Unary (op, se x) }
  | Ast.Binary (op, l, r) -> { e with Ast.desc = Ast.Binary (op, se l, se r) }
  | Ast.Do x -> { e with Ast.desc = Ast.Do (se x) }
  | Ast.Quote _ ->
      (* the inner quote keeps its own holes; if the spliced result ever
         reaches checked code, the checker refuses it there *)
      e
  | Ast.Int64 _ | Ast.Byte _ | Ast.Float _ | Ast.Char _ | Ast.Bool _
  | Ast.String _ | Ast.Self | Ast.Type_ident _ ->
      e

and subst_stmt holes (s : Ast.stmt) : Ast.stmt =
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e ->
      { s with Ast.stmt_desc = Ast.Expr_stmt (subst_expr holes e) }
  | Ast.Binding { mutable_; pattern; annotation; init } ->
      {
        s with
        Ast.stmt_desc =
          Ast.Binding
            { mutable_; pattern; annotation; init = subst_expr holes init };
      }
  | Ast.Assign { target; annotation; value } ->
      {
        s with
        Ast.stmt_desc =
          Ast.Assign
            {
              target = subst_expr holes target;
              annotation;
              value = subst_expr holes value;
            };
      }
  | Ast.Return r ->
      { s with Ast.stmt_desc = Ast.Return (Option.map (subst_expr holes) r) }
  | Ast.Raise e -> { s with Ast.stmt_desc = Ast.Raise (subst_expr holes e) }
  | Ast.If { cond; then_body; else_body } ->
      {
        s with
        Ast.stmt_desc =
          Ast.If
            {
              cond = subst_expr holes cond;
              then_body = List.map (subst_stmt holes) then_body;
              else_body = Option.map (List.map (subst_stmt holes)) else_body;
            };
      }
  | Ast.While { cond; body } ->
      {
        s with
        Ast.stmt_desc =
          Ast.While
            {
              cond = subst_expr holes cond;
              body = List.map (subst_stmt holes) body;
            };
      }
  | Ast.For { init; cond; post; body } ->
      {
        s with
        Ast.stmt_desc =
          Ast.For
            {
              init = subst_stmt holes init;
              cond = subst_expr holes cond;
              post = subst_stmt holes post;
              body = List.map (subst_stmt holes) body;
            };
      }
  | Ast.Case { scrutinee; branches } ->
      {
        s with
        Ast.stmt_desc =
          Ast.Case
            {
              scrutinee = subst_expr holes scrutinee;
              branches =
                List.map
                  (fun b ->
                    {
                      b with
                      Ast.guard = Option.map (subst_expr holes) b.Ast.guard;
                      Ast.body = List.map (subst_stmt holes) b.Ast.body;
                    })
                  branches;
            };
      }
  | Ast.Send { target; message } ->
      {
        s with
        Ast.stmt_desc =
          Ast.Send
            {
              target = subst_expr holes target;
              message = subst_expr holes message;
            };
      }
  | Ast.Receive branches ->
      {
        s with
        Ast.stmt_desc =
          Ast.Receive
            (List.map
               (fun b ->
                 {
                   b with
                   Ast.guard = Option.map (subst_expr holes) b.Ast.guard;
                   Ast.body = List.map (subst_stmt holes) b.Ast.body;
                 })
               branches);
      }
  | Ast.Break | Ast.Continue -> s

and subst_item holes (it : Ast.item) : Ast.item =
  match it.Ast.item_desc with
  | Ast.Item_stmt stmt ->
      { it with Ast.item_desc = Ast.Item_stmt (subst_stmt holes stmt) }
  | Ast.Item_def d ->
      {
        it with
        Ast.item_desc =
          Ast.Item_def
            { d with Ast.def_body = List.map (subst_stmt holes) d.Ast.def_body };
      }
  | _ -> it

and has_macro_directives (items : Ast.item list) : bool =
  List.exists (fun item -> item.Ast.directives <> []) items

(* What a macro application splices in place of one declaration: a single
   def tree, or a sequence of them. Spliced items carry no directives —
   the macro model has no application-after-application chaining through
   generated code. *)
and splice_of span (tree : syntax_tree) : Ast.item list =
  let clean item = { item with Ast.directives = [] } in
  match tree with
  | Sx_item item -> [ clean item ]
  | Sx_seq trees -> List.concat_map (splice_of span) trees
  | _ ->
      error span "E4303"
        "a macro application must produce declarations — got an expression, \
         statement, or type fragment instead"

and stmt_tree_of span (tree : syntax_tree) : Ast.stmt =
  (* a statement tree for a generated body: a statement fragment, or an
     item-level binding as a quote lays it out *)
  match tree with
  | Sx_stmt s -> s
  | Sx_item { Ast.item_desc = Ast.Item_stmt s; _ } -> s
  | _ ->
      error span "E4303"
        "a generated body takes statement trees — a quote lays them out \
         directly, or build them with the Syntax constructors"

and apply_builtin span name args =
  if !compile_time && host_touched name then refuse_purity span name
  else
    match (name, args) with
    | "println", [ v ] ->
        !output (to_string v ^ "\n");
        v
    | "println", vs ->
        error span "E3007"
          (Printf.sprintf "`println` expects 1 argument, got %d"
             (List.length vs))
    | "printf", [ String fmt; Tuple items ] ->
        !output (printf_render span fmt (Array.of_list items));
        Void
    | "printf", [ _; _ ] ->
        error span "E3001" "`printf` expects (format String, data Tuple)"
    | "printf", vs ->
        error span "E3007"
          (Printf.sprintf "`printf` expects 2 arguments, got %d"
             (List.length vs))
    (* ---- the expect builtins: test assertions. A failure raises an
     ordinary Emo exception; the `emo test` runner traps it per test. ---- *)
    | "expect_equal", [ expected; actual ] ->
        if not (equal_value expected actual) then
          raise
            (expect_raise span
               (Printf.sprintf "expect_equal: expected %s, got %s"
                  (to_string expected) (to_string actual)));
        Void
    | "expect_equal", vs ->
        error span "E3007"
          (Printf.sprintf "`expect_equal` expects 2 arguments, got %d"
             (List.length vs))
    | "expect_true", [ Bool true ] -> Void
    | "expect_true", [ Bool false ] ->
        raise (expect_raise span "expect_true: got false")
    | "expect_true", [ v ] ->
        error span "E3001"
          (Printf.sprintf "`expect_true` expects a Bool, got %s" (type_name v))
    | "expect_true", vs ->
        error span "E3007"
          (Printf.sprintf "`expect_true` expects 1 argument, got %d"
             (List.length vs))
    | "expect_false", [ Bool false ] -> Void
    | "expect_false", [ Bool true ] ->
        raise (expect_raise span "expect_false: got true")
    | "expect_false", [ v ] ->
        error span "E3001"
          (Printf.sprintf "`expect_false` expects a Bool, got %s" (type_name v))
    | "expect_false", vs ->
        error span "E3007"
          (Printf.sprintf "`expect_false` expects 1 argument, got %d"
             (List.length vs))
    | "expect_fail", [ String message ] -> raise (expect_raise span message)
    | "expect_fail", [ v ] ->
        error span "E3001"
          (Printf.sprintf "`expect_fail` expects a String message, got %s"
             (type_name v))
    | "expect_fail", vs ->
        error span "E3007"
          (Printf.sprintf "`expect_fail` expects 1 argument, got %d"
             (List.length vs))
    (* ---- the Syntax API (docs/macros.md): the macro model's
     compile-time surface. Readers take a declaration tree apart;
     constructors build trees for the splice. The `Syntax` group binds
     only inside a running macro body. ---- *)
    | ( "syntax_name",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_def d; _ }) ] ) ->
        String d.Ast.def_name
    | ( "syntax_name",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_struct c; _ }) ] ) ->
        String c.Ast.struct_name
    | ( "syntax_name",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_class c; _ }) ] ) ->
        String c.Ast.class_name
    | "syntax_name", [ _ ] ->
        error span "E3001" "`Syntax.name` expects a def, struct, or class tree"
    | ( "syntax_params",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_def d; _ }) ] ) ->
        Array
          (Array.of_list
             (List.map (fun p -> SyntaxTree (Sx_param p)) d.Ast.def_params))
    | "syntax_params", [ _ ] ->
        error span "E3001" "`Syntax.params` expects a def tree"
    | "syntax_param_name", [ SyntaxTree (Sx_param p) ] ->
        String p.Ast.param_name
    | "syntax_param_name", [ _ ] ->
        error span "E3001" "`Syntax.param_name` expects a parameter tree"
    | ( "syntax_result",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_def d; _ }) ] ) -> (
        match d.Ast.def_return with
        | Some t -> SyntaxTree (Sx_type t)
        | None ->
            error span "E4305"
              (Printf.sprintf
                 "`%s` declares no result type — a decorated def must declare \
                  one"
                 d.Ast.def_name))
    | "syntax_result", [ _ ] ->
        error span "E3001" "`Syntax.result` expects a def tree"
    | "syntax_rename", [ SyntaxTree (Sx_item it); String nn ] -> (
        match it.Ast.item_desc with
        | Ast.Item_def d ->
            SyntaxTree
              (Sx_item
                 {
                   it with
                   Ast.item_desc = Ast.Item_def { d with Ast.def_name = nn };
                 })
        | _ -> error span "E3001" "`Syntax.rename` expects a def tree")
    | "syntax_rename", [ _; _ ] ->
        error span "E3001" "`Syntax.rename` expects (def tree, name String)"
    | ( "syntax_new_def",
        [ String name; Array params; SyntaxTree (Sx_type rt); Array body ] ) ->
        let params =
          Array.to_list params
          |> List.map (function
            | SyntaxTree (Sx_param p) -> p
            | _ -> error span "E3001" "`Syntax.new_def` expects parameter trees")
        in
        let body =
          Array.to_list body
          |> List.map (function
            | SyntaxTree t -> stmt_tree_of span t
            | _ -> error span "E3001" "`Syntax.new_def` expects statement trees")
        in
        SyntaxTree
          (Sx_item
             {
               Ast.item_span = gen_span span;
               item_desc =
                 Ast.Item_def
                   {
                     Ast.def_span = gen_span span;
                     def_name = name;
                     def_params = params;
                     def_return = Some rt;
                     def_body = body;
                   };
               directives = [];
             })
    | ( "syntax_new_def",
        [
          String name;
          Array params;
          SyntaxTree (Sx_type rt);
          SyntaxTree (Sx_seq body);
        ] ) ->
        (* the quote's shape: one sequence of item-level bindings and defs,
           whose statement pieces become the body *)
        let params =
          Array.to_list params
          |> List.map (function
            | SyntaxTree (Sx_param p) -> p
            | _ -> error span "E3001" "`Syntax.new_def` expects parameter trees")
        in
        let body = List.map (stmt_tree_of span) body in
        SyntaxTree
          (Sx_item
             {
               Ast.item_span = gen_span span;
               item_desc =
                 Ast.Item_def
                   {
                     Ast.def_span = gen_span span;
                     def_name = name;
                     def_params = params;
                     def_return = Some rt;
                     def_body = body;
                   };
               directives = [];
             })
    | "syntax_new_def", vs ->
        error span "E3001"
          "`Syntax.new_def` expects (name String, params Array, result tree, \
           body Array or quote)"
    | "syntax_seq", [ SyntaxTree a; SyntaxTree b ] ->
        SyntaxTree (Sx_seq [ a; b ])
    | "syntax_seq", [ _; _ ] ->
        error span "E3001" "`Syntax.seq` expects two syntax trees"
    | "syntax_seq", vs ->
        error span "E3007"
          (Printf.sprintf "`Syntax.seq` expects 2 arguments, got %d"
             (List.length vs))
    | "syntax_ident", [ String s ] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.Ident s })
    | "syntax_ident", [ _ ] ->
        error span "E3001" "`Syntax.ident` expects a name String"
    | "syntax_lit_string", [ String s ] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.String s })
    | "syntax_lit_string", [ _ ] ->
        error span "E3001" "`Syntax.lit_string` expects a String"
    | "syntax_interp", [ Array parts ] ->
        let parts =
          Array.to_list parts
          |> List.map (function
            | SyntaxTree (Sx_expr { Ast.desc = Ast.String s; _ }) ->
                Ast.Literal_text s
            | SyntaxTree (Sx_expr e) -> Ast.Part_expr e
            | _ ->
                error span "E3001"
                  "`Syntax.interp` expects an array of expression trees")
        in
        SyntaxTree
          (Sx_expr { Ast.span = gen_span span; desc = Ast.Interpolated parts })
    | "syntax_interp", [ _ ] ->
        error span "E3001" "`Syntax.interp` expects an Array of parts"
    | "syntax_call", [ SyntaxTree (Sx_expr f); Array argvs ] ->
        let args =
          Array.to_list argvs
          |> List.map (function
            | SyntaxTree (Sx_expr e) -> { Ast.arg_name = None; arg_value = e }
            | _ ->
                error span "E3001"
                  "`Syntax.call` expects an array of expression trees")
        in
        SyntaxTree
          (Sx_expr { Ast.span = gen_span span; desc = Ast.Call (f, args) })
    | "syntax_call", [ _; _ ] ->
        error span "E3001" "`Syntax.call` expects (callee tree, args Array)"
    | "syntax_expr_stmt", [ SyntaxTree (Sx_expr e) ] ->
        SyntaxTree
          (Sx_stmt
             { Ast.stmt_span = gen_span span; stmt_desc = Ast.Expr_stmt e })
    | "syntax_expr_stmt", [ _ ] ->
        error span "E3001" "`Syntax.expr_stmt` expects an expression tree"
    | "syntax_call_stmt", [ String f; Array argvs ] ->
        let args =
          Array.to_list argvs
          |> List.map (function
            | SyntaxTree (Sx_expr e) -> { Ast.arg_name = None; arg_value = e }
            | _ ->
                error span "E3001"
                  "`Syntax.call_stmt` expects an array of expression trees")
        in
        SyntaxTree
          (Sx_stmt
             {
               Ast.stmt_span = gen_span span;
               stmt_desc =
                 Ast.Expr_stmt
                   {
                     Ast.span = gen_span span;
                     desc =
                       Ast.Call
                         ({ Ast.span = gen_span span; desc = Ast.Ident f }, args);
                   };
             })
    | "syntax_call_stmt", [ _; _ ] ->
        error span "E3001"
          "`Syntax.call_stmt` expects (callee name String, args Array)"
    | "syntax_const_stmt", [ String name; SyntaxTree (Sx_expr e) ] ->
        SyntaxTree
          (Sx_stmt
             {
               Ast.stmt_span = gen_span span;
               stmt_desc =
                 Ast.Binding
                   {
                     mutable_ = false;
                     pattern =
                       {
                         Ast.pattern_span = gen_span span;
                         pattern_desc = Ast.Pattern_binding name;
                       };
                     annotation = None;
                     init = e;
                   };
             })
    | "syntax_const_stmt", [ _; _ ] ->
        error span "E3001" "`Syntax.const_stmt` expects (name String, tree)"
    | "syntax_return_stmt", [ SyntaxTree (Sx_expr e) ] ->
        SyntaxTree
          (Sx_stmt
             { Ast.stmt_span = gen_span span; stmt_desc = Ast.Return (Some e) })
    | "syntax_return_stmt", [ _ ] ->
        error span "E3001" "`Syntax.return_stmt` expects an expression tree"
    | "syntax_gensym", [ String base ] ->
        incr gensym_counter;
        String (base ^ "__" ^ string_of_int !gensym_counter)
    | "syntax_gensym", [ _ ] ->
        error span "E3001" "`Syntax.gensym` expects a base String"
    | "syntax_empty_map", [] ->
        SyntaxTree
          (Sx_expr { Ast.span = gen_span span; desc = Ast.Map_literal [] })
    | "syntax_empty_map", vs ->
        error span "E3007"
          (Printf.sprintf "`Syntax.empty_map` expects no arguments, got %d"
             (List.length vs))
    | "syntax_const_item", [ String name; SyntaxTree (Sx_expr e) ] ->
        (* a module-level constant: what a macro splices beside the wrapper
         for its generated runtime state *)
        SyntaxTree
          (Sx_item
             {
               Ast.item_span = gen_span span;
               item_desc =
                 Ast.Item_stmt
                   {
                     Ast.stmt_span = gen_span span;
                     stmt_desc =
                       Ast.Binding
                         {
                           mutable_ = false;
                           pattern =
                             {
                               Ast.pattern_span = gen_span span;
                               pattern_desc = Ast.Pattern_binding name;
                             };
                           annotation = None;
                           init = e;
                         };
                   };
               directives = [];
             })
    | "syntax_const_item", [ _; _ ] ->
        error span "E3001" "`Syntax.const_item` expects (name String, tree)"
    | "syntax_lit_int", [ Int64 n ] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.Int64 n })
    | "syntax_lit_int", [ _ ] ->
        error span "E3001" "`Syntax.lit_int` expects an Int64"
    | "syntax_lit_bool", [ Bool b ] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.Bool b })
    | "syntax_lit_bool", [ _ ] ->
        error span "E3001" "`Syntax.lit_bool` expects a Bool"
    | "syntax_lit_float", [ Float f ] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.Float f })
    | "syntax_lit_float", [ _ ] ->
        error span "E3001" "`Syntax.lit_float` expects a Float64"
    (* ---- the struct surface (docs/macros.md, step 3): the field
       reader and the constructors a generated method builds from ---- *)
    | ( "syntax_fields",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_struct c; _ }) ] ) ->
        Array
          (Array.of_list
             (List.map (fun f -> SyntaxTree (Sx_field f)) c.Ast.struct_fields))
    | ( "syntax_fields",
        [ SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_class c; _ }) ] ) ->
        Array
          (Array.of_list
             (List.map (fun f -> SyntaxTree (Sx_field f)) c.Ast.class_fields))
    | "syntax_fields", [ _ ] ->
        error span "E3001" "`Syntax.fields` expects a struct or class tree"
    | "syntax_field_name", [ SyntaxTree (Sx_field f) ] ->
        String f.Ast.field_name
    | "syntax_field_name", [ _ ] ->
        error span "E3001" "`Syntax.field_name` expects a field tree"
    | "syntax_with_methods", [ SyntaxTree (Sx_item it); Array ms ] -> (
        match it.Ast.item_desc with
        | Ast.Item_struct c ->
            let methods =
              Array.to_list ms
              |> List.map (function
                | SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_def d; _ }) ->
                    d
                | _ ->
                    error span "E3001" "`Syntax.with_methods` expects def trees")
            in
            SyntaxTree
              (Sx_item
                 {
                   it with
                   Ast.item_desc =
                     Ast.Item_struct
                       {
                         c with
                         Ast.struct_methods = c.Ast.struct_methods @ methods;
                       };
                 })
        | Ast.Item_class c ->
            let methods =
              Array.to_list ms
              |> List.map (function
                | SyntaxTree (Sx_item { Ast.item_desc = Ast.Item_def d; _ }) ->
                    d
                | _ ->
                    error span "E3001" "`Syntax.with_methods` expects def trees")
            in
            SyntaxTree
              (Sx_item
                 {
                   it with
                   Ast.item_desc =
                     Ast.Item_class
                       {
                         c with
                         Ast.class_methods = c.Ast.class_methods @ methods;
                       };
                 })
        | _ ->
            error span "E3001"
              "`Syntax.with_methods` expects a struct or class tree")
    | "syntax_with_methods", [ _; _ ] ->
        error span "E3001"
          "`Syntax.with_methods` expects (struct or class tree, methods Array)"
    | "syntax_new_param", [ String name; SyntaxTree (Sx_type t) ] ->
        SyntaxTree
          (Sx_param
             {
               Ast.param_name = name;
               param_type = t;
               param_span = gen_span span;
             })
    | "syntax_new_param", [ _; _ ] ->
        error span "E3001" "`Syntax.new_param` expects (name String, type tree)"
    | "syntax_named_type", [ String s ] ->
        SyntaxTree
          (Sx_type
             { Ast.type_span = gen_span span; type_desc = Ast.Named_type s })
    | "syntax_named_type", [ _ ] ->
        error span "E3001" "`Syntax.named_type` expects a name String"
    | "syntax_self_expr", [] ->
        SyntaxTree (Sx_expr { Ast.span = gen_span span; desc = Ast.Self })
    | "syntax_self_expr", vs ->
        error span "E3007"
          (Printf.sprintf "`Syntax.self_expr` expects no arguments, got %d"
             (List.length vs))
    | "syntax_bin_eq", [ SyntaxTree (Sx_expr l); SyntaxTree (Sx_expr r) ] ->
        SyntaxTree
          (Sx_expr
             { Ast.span = gen_span span; desc = Ast.Binary (Ast.Eq, l, r) })
    | "syntax_bin_eq", [ _; _ ] ->
        error span "E3001" "`Syntax.bin_eq` expects two expression trees"
    | "syntax_bin_and", [ SyntaxTree (Sx_expr l); SyntaxTree (Sx_expr r) ] ->
        SyntaxTree
          (Sx_expr
             { Ast.span = gen_span span; desc = Ast.Binary (Ast.And, l, r) })
    | "syntax_bin_and", [ _; _ ] ->
        error span "E3001" "`Syntax.bin_and` expects two expression trees"
    | "syntax_member", [ SyntaxTree (Sx_expr b); String name ] ->
        SyntaxTree
          (Sx_expr { Ast.span = gen_span span; desc = Ast.Member (b, name) })
    | "syntax_member", [ _; _ ] ->
        error span "E3001"
          "`Syntax.member` expects (expression tree, name String)"
    | "self_pid", [] -> Pid (Effect.perform Self_pid)
    | "self_pid", vs ->
        error span "E3007"
          (Printf.sprintf "`self_pid` expects no arguments, got %d"
             (List.length vs))
    | "halt", [] ->
        (* Unwinds the calling process; the scheduler driver records the exit. *)
        raise Halt_signal
    | "halt", vs ->
        error span "E3007"
          (Printf.sprintf "`halt` expects no arguments, got %d" (List.length vs))
    | "fence", [] ->
        (* The exact no-op (CHECK.md, the atomic memory model): every Emo
         process here cooperates on one OS thread and switches only at
         defined points, so sequential consistency holds vacuously and
         the barrier is a correct lowering of nothing to do. *)
        Void
    | "fence", vs ->
        error span "E3007"
          (Printf.sprintf "`fence` expects no arguments, got %d"
             (List.length vs))
    | ( (( "peek8" | "poke8" | "peek64" | "poke64" | "peek32" | "poke32"
         | "device_wait" | "device_wake" | "sfence" ) as name),
        _ ) ->
        error span "E4028"
          (Printf.sprintf
             "`%s` reaches raw memory: only the `riscv64` target admits it, \
              not the interpreter"
             name)
    | "ecall", _ ->
        error span "E4028"
          "`ecall` reaches the machine's gate: only the `riscv64` target \
           admits it, not the interpreter"
    | "fork_self", _ ->
        error span "E4028"
          "`fork_self` reaches the machine's fork: only the `riscv64` target \
           admits it, not the interpreter"
    | ( (( "user_spawn" | "user_replace" | "gate_reply" | "gate_reply_waiting"
         | "gate_post" | "pid_num" | "pid_at" ) as name),
        _ ) ->
        error span "E4028"
          (Printf.sprintf
             "`%s` reaches the kernel's service machinery: only the `riscv64` \
              target admits it, not the interpreter"
             name)
    (* ---- The GC heap's doors (docs/gc-heap.md). The arena is the
       host's; the free list is the gc package's. heap_load/store are
       the allocator's raw lane — the mutator reads and writes fields
       through the checked accessors, never here. ---- *)
    | "heap_new", [ Int64 n ] ->
        if !gc_created then
          error span "E3057" "`heap_new` makes one arena per run";
        if Int64.compare n 0L < 0 then
          error span "E3054" "the GC heap refuses a negative size";
        if Int64.compare n gc_arena_cap >= 0 then
          error span "E3055" "the arena is past the GC heap's size guard";
        gc_arena := Array.make (Int64.to_int n) 0L;
        gc_created := true;
        Int64 n
    | "heap_new", _ -> error span "E3001" "`heap_new` expects (words Int64)"
    | "heap_load", [ Int64 addr ] -> Int64 (gc_word_load span "heap_load" addr)
    | "heap_load", _ -> error span "E3001" "`heap_load` expects (addr Int64)"
    | "heap_store", [ Int64 addr; Int64 w ] ->
        gc_word_store span "heap_store" addr w;
        Void
    | "heap_store", _ ->
        error span "E3001" "`heap_store` expects (addr Int64, w Int64)"
    | "heap_carve", [ Int64 addr; Int64 n; Int64 kind ] ->
        Int64 (gc_carve span addr n kind)
    | "heap_carve", _ ->
        error span "E3001"
          "`heap_carve` expects (addr Int64, n Int64, kind Int64)"
    | "heap_release", [ Int64 h ] ->
        gc_release span h;
        Void
    | "heap_release", _ -> error span "E3001" "`heap_release` expects (h Int64)"
    | "heap_rebind", [ Int64 h; Int64 addr ] -> Int64 (gc_rebind span h addr)
    | "heap_rebind", _ ->
        error span "E3001" "`heap_rebind` expects (h Int64, addr Int64)"
    | "heap_slide", [ Array ps ] ->
        Array (Array.map (fun w -> Int64 w) (gc_slide span ps))
    | "heap_slide", _ ->
        error span "E3001" "`heap_slide` expects (pairs Array[Int64])"
    | "heap_float_bits", [ Float f ] -> Int64 (Int64.bits_of_float f)
    | "heap_float_bits", _ ->
        error span "E3001" "`heap_float_bits` expects (f Float64)"
    | "heap_bits_float", [ Int64 w ] -> Float (Int64.float_of_bits w)
    | "heap_bits_float", _ ->
        error span "E3001" "`heap_bits_float` expects (w Int64)"
    | "float_array_get", [ Int64 h; Int64 i ] ->
        Int64 (gc_slot_load span "float_array_get" h i gc_kind_floats)
    | "float_array_get", _ ->
        error span "E3001" "`float_array_get` expects (a Int64, i Int64)"
    | "float_array_set", [ Int64 h; Int64 i; Int64 w ] ->
        gc_slot_store span "float_array_set" h i w gc_kind_floats;
        Void
    | "float_array_set", _ ->
        error span "E3001"
          "`float_array_set` expects (a Int64, i Int64, w Int64)"
    | "struct_get", [ Int64 h; Int64 i ] ->
        Int64 (gc_slot_load span "struct_get" h i gc_kind_struct)
    | "struct_get", _ ->
        error span "E3001" "`struct_get` expects (b Int64, i Int64)"
    | "struct_set", [ Int64 h; Int64 i; Int64 w ] ->
        gc_slot_store span "struct_set" h i w gc_kind_struct;
        Void
    | "struct_set", _ ->
        error span "E3001" "`struct_set` expects (b Int64, i Int64, w Int64)"
    | "array_len", [ Int64 h ] ->
        let b = gc_live span "array_len" h in
        gc_kind_of span "array_len" b gc_kind_array;
        Int64 b.gsize
    | "array_len", _ -> error span "E3001" "`array_len` expects (a Int64)"
    | "array_get", [ Int64 h; Int64 i ] ->
        Int64 (gc_slot_load span "array_get" h i gc_kind_array)
    | "array_get", _ ->
        error span "E3001" "`array_get` expects (a Int64, i Int64)"
    | "array_set", [ Int64 h; Int64 i; Int64 w ] ->
        gc_slot_store span "array_set" h i w gc_kind_array;
        Void
    | "array_set", _ ->
        error span "E3001" "`array_set` expects (a Int64, i Int64, w Int64)"
    | "block_kind", [ Int64 h ] ->
        let b = gc_live span "block_kind" h in
        Int64 b.gkind
    | "block_kind", _ -> error span "E3001" "`block_kind` expects (h Int64)"
    | "block_size", [ Int64 h ] ->
        let b = gc_live span "block_size" h in
        Int64 b.gsize
    | "block_size", _ -> error span "E3001" "`block_size` expects (h Int64)"
    | "ref_new", [ Int64 w ] ->
        let cell = ref w in
        gc_root_add cell;
        Ref cell
    | "ref_new", _ -> error span "E3001" "`ref_new` expects (w Int64)"
    | "ref_read", [ Ref cell ] -> Int64 !cell
    | "ref_read", _ -> error span "E3001" "`ref_read` expects (r Ref)"
    | "ref_write", [ Ref cell; Int64 w ] ->
        cell := w;
        Void
    | "ref_write", _ ->
        error span "E3001" "`ref_write` expects (r Ref, w Int64)"
    | "ref_roots", [] -> Array (gc_root_cells ())
    | "ref_roots", vs ->
        error span "E3007"
          (Printf.sprintf "`ref_roots` expects no arguments, got %d"
             (List.length vs))
    | "heap_blocks", [] ->
        Array (Array.map (fun w -> Int64 w) (gc_live_handles ()))
    | "heap_blocks", vs ->
        error span "E3007"
          (Printf.sprintf "`heap_blocks` expects no arguments, got %d"
             (List.length vs))
    | "heap_words", [] -> Int64 (gc_live_words ())
    | "heap_words", vs ->
        error span "E3007"
          (Printf.sprintf "`heap_words` expects no arguments, got %d"
             (List.length vs))
    | _, _ -> error span "E3007" (Printf.sprintf "unknown builtin `%s`" name)

(* The standard library's runtime implementations — what a package's own
   Emo source calls underneath its API. Every arm here is named for the
   package that owns it. *)
and apply_runtime_impl span name args =
  if !compile_time && host_touched name then refuse_purity span name
  else
    match (name, args) with
    | "net_connect", args when List.length args <> 3 ->
        error span "E3007"
          (Printf.sprintf
             "`net_connect` expects (host String, port Int64, timeout Float), \
              got %d arguments"
             (List.length args))
    | "net_connect", [ String host; Int64 port; Float timeout ] ->
        (* The handler resolves the host, then connects; failure rides
         back in the tuple. *)
        Effect.perform (Net_connect (host, Int64.to_int port, timeout, span))
    | "net_resolve", [ String host ] ->
        Effect.perform (Net_resolve (host, span))
    | "net_resolve", vs ->
        error span "E3007"
          (Printf.sprintf "`net_resolve` expects 1 argument, got %d"
             (List.length vs))
    | "net_env", [ String name ] -> (
        match Sys.getenv_opt name with
        | Some value -> net_ok (String value)
        | None -> net_error (Printf.sprintf "net: env %s: is not set" name))
    | "net_env", vs ->
        error span "E3007"
          (Printf.sprintf "`net_env` expects 1 argument, got %d"
             (List.length vs))
    | "net_connect", _ ->
        error span "E3001"
          "`net_connect` expects (host String, port Int64, timeout Float)"
    | "net_listen", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`net_listen` expects (host String, port Int64), got %d arguments"
             (List.length args))
    | "net_listen", [ String host; Int64 port ] ->
        Effect.perform (Net_listen (host, Int64.to_int port, span))
    | "net_listen", _ ->
        error span "E3001" "`net_listen` expects (host String, port Int64)"
    | "net_udp_bind", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`net_udp_bind` expects (host String, port Int64), got %d \
              arguments"
             (List.length args))
    | "net_udp_bind", [ String host; Int64 port ] ->
        Effect.perform (Net_udp_bind (host, Int64.to_int port, span))
    | "net_udp_bind", _ ->
        error span "E3001" "`net_udp_bind` expects (host String, port Int64)"
    | "file_read", args when List.length args <> 1 ->
        error span "E3007"
          (Printf.sprintf "`file_read` expects (path String), got %d arguments"
             (List.length args))
    | "file_read", [ String path ] -> Effect.perform (File_read (path, span))
    | "file_read", [ v ] ->
        error span "E3001"
          (Printf.sprintf "`file_read` expects a String path, got %s"
             (type_name v))
    | "file_write", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`file_write` expects (path String, contents String), got \
              %d             arguments"
             (List.length args))
    | "file_write", [ String path; String contents ] ->
        Effect.perform (File_write (path, contents, span))
    | "file_write", [ String _; v ] ->
        error span "E3001"
          (Printf.sprintf "`file_write` expects String contents, got %s"
             (type_name v))
    | "file_write", [ v; _ ] ->
        error span "E3001"
          (Printf.sprintf "`file_write` expects a String path, got %s"
             (type_name v))
    (* ---- the os module: synchronous POSIX syscalls (fork, unbuffered
     file descriptors, directories, pipes). Every failure raises an
     ordinary Emo exception carrying the OS reason. ---- *)
    | "os_getpid", [] -> Int64 (Int64.of_int (Unix.getpid ()))
    | "os_getpid", vs ->
        error span "E3007"
          (Printf.sprintf "`os_getpid` expects no arguments, got %d"
             (List.length vs))
    | "os_getppid", [] -> Int64 (Int64.of_int (Unix.getppid ()))
    | "os_getppid", vs ->
        error span "E3007"
          (Printf.sprintf "`os_getppid` expects no arguments, got %d"
             (List.length vs))
    | "os_fork", [] ->
        os_result span (fun () -> Int64 (Int64.of_int (Unix.fork ())))
    | "os_fork", vs ->
        error span "E3007"
          (Printf.sprintf "`os_fork` expects no arguments, got %d"
             (List.length vs))
    | "os_waitpid", [ Int64 pid ] ->
        os_try span (fun () ->
            (* The stub answers the kernel's own 16-bit wait status word —
               OCaml's process_status carries the signal in the runtime's
               internal numbering — so the Emo-level decoders (exited /
               exit code / signal) read the kernel encoding, byte-identical
               with the c runtime's waitpid. *)
            let raw = emo_stub_waitpid (Int64.to_int pid) in
            Tuple [ Int64 pid; Int64 (Int64.of_int raw) ])
    | "os_waitpid", vs ->
        error span "E3007"
          (Printf.sprintf "`os_waitpid` expects (pid Int64), got %d"
             (List.length vs))
    | "os_waitpid_nohang", [ Int64 pid ] ->
        os_result span (fun () ->
            (* The stub answers (pid-or-0, the kernel's own 16-bit wait
               status word): 0 when children exist and none has exited
               yet, the pid beside the raw word when one has — and the
               Unix error raised when the pid is nobody's child, whose
               reason os_result spells byte-identically with the c
               runtime's emo_os_fail. *)
            let r, raw = emo_stub_waitpid_nohang (Int64.to_int pid) in
            Tuple [ Int64 (Int64.of_int r); Int64 (Int64.of_int raw) ])
    | "os_waitpid_nohang", vs ->
        error span "E3007"
          (Printf.sprintf "`os_waitpid_nohang` expects (pid Int64), got %d"
             (List.length vs))
    | "os_tty_raw", [ Int64 fd ] ->
        os_result span (fun () ->
            (* The stub answers the saved state as opaque words — one
               per eight bytes of the kernel's struct termios — and
               raises the Unix error on a foreign descriptor, whose
               reason os_result spells byte-identically with the c
               runtime's emo_os_fail. *)
            Array
              (Array.map
                 (fun w -> Int64 w)
                 (emo_stub_tty_raw (Int64.to_int fd))))
    | "os_tty_raw", vs ->
        error span "E3007"
          (Printf.sprintf "`os_tty_raw` expects (fd Int64), got %d"
             (List.length vs))
    | "os_tty_restore", [ Int64 fd; Array words ] ->
        os_result span (fun () ->
            (* The words go back opaque: the same runtime that saved
               them unpacks them, the blob's shape never read outside
               the pair. *)
            let ints = Array.map (function Int64 w -> w | _ -> 0L) words in
            emo_stub_tty_restore (Int64.to_int fd) ints;
            Int64 0L)
    | "os_tty_restore", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_tty_restore` expects (fd Int64, saved Array Int64), got %d"
             (List.length vs))
    | "os_kill", [ Int64 pid; Int64 sig_no ] ->
        (* The classic range rides ahead of the call, the signal_*
           discipline: an out-of-range number answers the same fixed
           reason on every target, not strerror's whim. *)
        if sig_no < 1L || sig_no > 31L then
          Tuple
            [
              EnumMember ("R", "error");
              String (Printf.sprintf "os: kill %Ld: invalid signal" sig_no);
            ]
        else
          os_result span (fun () ->
              Unix.kill (Int64.to_int pid) (Int64.to_int sig_no);
              Int64 0L)
    | "os_kill", vs ->
        error span "E3007"
          (Printf.sprintf "`os_kill` expects (pid Int64, sig Int64), got %d"
             (List.length vs))
    | "os_setpgid", [ Int64 pid; Int64 pgid ] ->
        os_result span (fun () ->
            emo_stub_setpgid (Int64.to_int pid) (Int64.to_int pgid);
            Int64 0L)
    | "os_setpgid", vs ->
        error span "E3007"
          (Printf.sprintf "`os_setpgid` expects (pid Int64, pgid Int64), got %d"
             (List.length vs))
    | "os_pipe", [] ->
        os_result span (fun () ->
            let r, w = Unix.pipe () in
            Tuple
              [
                Int64 (Int64.of_int (fd_int r)); Int64 (Int64.of_int (fd_int w));
              ])
    | "os_pipe", vs ->
        error span "E3007"
          (Printf.sprintf "`os_pipe` expects no arguments, got %d"
             (List.length vs))
    | "os_execv", [ String path; Array items ] -> (
        (* Success never returns — the process is replaced. Failure is a
         data-driven value: the call returns Void, and the fork child
         follows it with `_exit` (the POSIX idiom; a raise here would
         run the parent's cleanup a second time). *)
        try
          let argv = Array.of_list (List.map to_string (Array.to_list items)) in
          Unix.execv path argv
        with Unix.Unix_error _ -> Void)
    | "os_execv", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_execv` expects (path String, argv Array String), got %d \
              arguments"
             (List.length vs))
    | "os__exit", [ Int64 status ] ->
        (* Never returns: the fork child leaves without at_exit flushes. *)
        let (_ : unit) = Unix._exit (Int64.to_int status) in
        raise Halt_signal
    | "os__exit", vs ->
        error span "E3007"
          (Printf.sprintf "`os__exit` expects (status Int64), got %d"
             (List.length vs))
    | "os_open_read", [ String path ] ->
        os_result span (fun () ->
            Int64 (Int64.of_int (fd_int (Unix.openfile path [ O_RDONLY ] 0))))
    | "os_open_read", vs ->
        error span "E3007"
          (Printf.sprintf "`os_open_read` expects (path String), got %d"
             (List.length vs))
    | "os_open_write", [ String path ] ->
        os_result span (fun () ->
            Int64
              (Int64.of_int
                 (fd_int
                    (Unix.openfile path [ O_WRONLY; O_CREAT; O_TRUNC ] 0o644))))
    | "os_open_write", vs ->
        error span "E3007"
          (Printf.sprintf "`os_open_write` expects (path String), got %d"
             (List.length vs))
    | "os_open_append", [ String path ] ->
        os_result span (fun () ->
            Int64
              (Int64.of_int
                 (fd_int
                    (Unix.openfile path [ O_WRONLY; O_CREAT; O_APPEND ] 0o644))))
    | "os_open_append", vs ->
        error span "E3007"
          (Printf.sprintf "`os_open_append` expects (path String), got %d"
             (List.length vs))
    | "os_lseek", [ Int64 fd; Int64 offset; Int64 whence ] ->
        if whence < 0L || whence > 2L then
          error span "E3007" "`os_lseek` expects whence 0, 1, or 2"
        else
          os_result span (fun () ->
              let mode =
                if whence = 0L then Unix.SEEK_SET
                else if whence = 1L then Unix.SEEK_CUR
                else Unix.SEEK_END
              in
              Int64
                (Int64.of_int
                   (Unix.lseek
                      (Obj.magic (Int64.to_int fd) : Unix.file_descr)
                      (Int64.to_int offset) mode)))
    | "os_lseek", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_lseek` expects (fd Int64, offset Int64, whence Int64), got %d"
             (List.length vs))
    | "os_stat", [ String path ] ->
        os_result span (fun () ->
            let s = Unix.stat path in
            let kind = if s.Unix.st_kind = Unix.S_DIR then 1L else 0L in
            let ms t = Int64.of_int (Float.to_int (t *. 1000.0)) in
            Tuple
              [
                Int64 kind;
                Int64 (Int64.of_int s.Unix.st_size);
                Int64 (ms s.Unix.st_atime);
                Int64 (ms s.Unix.st_mtime);
                Int64 (ms s.Unix.st_ctime);
              ])
    | "os_stat", vs ->
        error span "E3007"
          (Printf.sprintf "`os_stat` expects (path String), got %d"
             (List.length vs))
    | "rand_bytes", [ Int64 n ] ->
        if n < 0L then
          error span "E3007" "`rand_bytes` expects a non-negative count"
        else rand_result (fun () -> Bytes (read_entropy (Int64.to_int n)))
    (* ---- the time package: the clock doors and the sleep park. The
       wall clock answers UTC epoch milliseconds — the coarsest
       resolution every hosted target's wall clock honestly carries —
       and the monotonic clock nanoseconds, the elapsed-time
       instrument. Sleep parks the process through the Sleep effect;
       the schedulers park the continuation on their timer lists. ---- *)
    | "time_now_ms", [] ->
        Int64 (Int64.of_float (Unix.gettimeofday () *. 1000.0))
    | "time_now_ms", vs ->
        error span "E3007"
          (Printf.sprintf "`time_now_ms` expects no arguments, got %d"
             (List.length vs))
    | "time_mono_ns", [] -> Int64 (emo_stub_monotonic_ns ())
    | "time_mono_ns", vs ->
        error span "E3007"
          (Printf.sprintf "`time_mono_ns` expects no arguments, got %d"
             (List.length vs))
    | "time_sleep_ms", [ Int64 ms ] ->
        if ms < 0L then
          error span "E3007"
            "`time_sleep_ms` expects a non-negative millisecond count"
        else begin
          Effect.perform (Sleep (ms, span));
          Void
        end
    | "time_sleep_ms", [ v ] ->
        error span "E3001"
          (Printf.sprintf
             "`time_sleep_ms` expects an Int64 millisecond count, got %s"
             (type_name v))
    | "time_sleep_ms", vs ->
        error span "E3007"
          (Printf.sprintf "`time_sleep_ms` expects (ms Int64), got %d arguments"
             (List.length vs))
    (* ---- the canvas package: the browser surface's drawing doors.
       The interpreter owns no surface, so every door renders its own
       op as one text line through the same output channel println
       uses — the op stream is the interpreter's golden form, the
       browser's pixels are the compiled targets'. Colours print as
       the packed word in hex, floats through the one stringification
       rule, a text op's body escaped for the stream. ---- *)
    | "canvas_clear", [ Int64 color ] ->
        !output (Printf.sprintf "canvas.clear #%08LX\n" color);
        Void
    | "canvas_clear", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_clear` expects (color Int64), got %d arguments"
             (List.length vs))
    | ( "canvas_rect",
        [ Float x; Float y; Float w; Float h; Float radius; Int64 color ] ) ->
        !output
          (Printf.sprintf "canvas.rect x=%s y=%s w=%s h=%s r=%s fill=#%08LX\n"
             (to_string (Float x)) (to_string (Float y)) (to_string (Float w))
             (to_string (Float h)) (to_string (Float radius)) color);
        Void
    | "canvas_rect", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_rect` expects (x, y, w, h, radius Float64, color Int64), \
              got %d arguments"
             (List.length vs))
    | ( "canvas_line",
        [
          Float x1;
          Float y1;
          Float x2;
          Float y2;
          Float width;
          Int64 dash;
          Int64 color;
        ] ) ->
        let dash_text =
          match dash with
          | 0L -> "solid"
          | 1L -> "dotted"
          | 2L -> "dashed"
          | n -> Int64.to_string n
        in
        !output
          (Printf.sprintf
             "canvas.line x1=%s y1=%s x2=%s y2=%s width=%s dash=%s stroke=#%08LX\n"
             (to_string (Float x1)) (to_string (Float y1))
             (to_string (Float x2)) (to_string (Float y2))
             (to_string (Float width)) dash_text color);
        Void
    | "canvas_line", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_line` expects (x1, y1, x2, y2, width Float64, dash \
              Int64, color Int64), got %d arguments"
             (List.length vs))
    | ( "canvas_text",
        [ String body; Float x; Float y; Float size; Int64 weight; Int64 color ]
      ) ->
        let esc =
          String.fold_left
            (fun acc c ->
              acc
              ^
              match c with
              | '\\' -> "\\\\"
              | '"' -> "\\\""
              | '\n' -> "\\n"
              | c -> String.make 1 c)
            "" body
        in
        !output
          (Printf.sprintf
             "canvas.text \"%s\" x=%s y=%s size=%s weight=%Ld color=#%08LX\n"
             esc (to_string (Float x)) (to_string (Float y))
             (to_string (Float size)) weight color);
        Void
    | "canvas_text", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_text` expects (body String, x, y, size Float64, weight \
              Int64, color Int64), got %d arguments"
             (List.length vs))
    | "canvas_set_clip", [ Float x; Float y; Float w; Float h ] ->
        !output
          (Printf.sprintf "canvas.clip x=%s y=%s w=%s h=%s\n"
             (to_string (Float x)) (to_string (Float y)) (to_string (Float w))
             (to_string (Float h)));
        Void
    | "canvas_set_clip", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_set_clip` expects (x, y, w, h Float64), got %d arguments"
             (List.length vs))
    | "canvas_clear_clip", [] ->
        !output "canvas.clip.reset\n";
        Void
    | "canvas_clear_clip", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_clear_clip` expects no arguments, got %d arguments"
             (List.length vs))
    | "canvas_set_font", [ String family ] ->
        !output (Printf.sprintf "canvas.font \"%s\"\n" family);
        Void
    | "canvas_set_font", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_set_font` expects (family String), got %d arguments"
             (List.length vs))
    (* ---- the canvas package's event half. The scheduling doors
       record their ask in the op stream like the drawing doors; the
       sink doors store the module's own closures; the stepping doors
       invoke them, the golden's path for an event the interpreter
       cannot receive from any host. ---- *)
    | "canvas_frame_request", [ Int64 tag ] ->
        !output (Printf.sprintf "canvas.frame tag=%Ld\n" tag);
        Void
    | "canvas_frame_request", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_frame_request` expects (tag Int64), got %d arguments"
             (List.length vs))
    | "canvas_timer_request", [ Int64 tag; Int64 ms ] ->
        !output (Printf.sprintf "canvas.timer tag=%Ld every=%Ld\n" tag ms);
        Void
    | "canvas_timer_request", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_timer_request` expects (tag Int64, ms Int64), got %d \
              arguments"
             (List.length vs))
    | "canvas_timer_cancel", [ Int64 tag ] ->
        !output (Printf.sprintf "canvas.timer.cancel tag=%Ld\n" tag);
        Void
    | "canvas_timer_cancel", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_timer_cancel` expects (tag Int64), got %d arguments"
             (List.length vs))
    | "canvas_input_focus", [] ->
        !output "canvas.input.focus\n";
        Void
    | "canvas_input_focus", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_input_focus` expects no arguments, got %d arguments"
             (List.length vs))
    | "canvas_input_caret", [ Float x; Float y; Float w; Float h ] ->
        !output
          (Printf.sprintf "canvas.input.caret x=%s y=%s w=%s h=%s\n"
             (to_string (Float x)) (to_string (Float y)) (to_string (Float w))
             (to_string (Float h)));
        Void
    | "canvas_input_caret", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_input_caret` expects (x, y, w, h Float64), got %d \
              arguments"
             (List.length vs))
    | "canvas_size", [ Float w; Float h ] ->
        !output
          (Printf.sprintf "canvas.size w=%s h=%s\n" (to_string (Float w))
             (to_string (Float h)));
        Void
    | "canvas_size", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_size` expects (w Float64, h Float64), got %d arguments"
             (List.length vs))
    | "canvas_image", [ String src; Float x; Float y; Float w; Float h ] ->
        !output
          (Printf.sprintf "canvas.image \"%s\" x=%s y=%s w=%s h=%s\n" src
             (to_string (Float x)) (to_string (Float y)) (to_string (Float w))
             (to_string (Float h)));
        Void
    | "canvas_image", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_image` expects (src String, x, y, w, h Float64), got %d \
              arguments"
             (List.length vs))
    | "canvas_stream_open", [ Int64 tag; String url ] ->
        !output (Printf.sprintf "canvas.stream tag=%Ld url=\"%s\"\n" tag url);
        Void
    | "canvas_stream_open", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_stream_open` expects (tag Int64, url String), got %d \
              arguments"
             (List.length vs))
    | "canvas_stream_close", [ Int64 tag ] ->
        !output (Printf.sprintf "canvas.stream.close tag=%Ld\n" tag);
        Void
    | "canvas_stream_close", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_stream_close` expects (tag Int64), got %d arguments"
             (List.length vs))
    | "canvas_event_sink", [ f ] ->
        deliver_sink := Some f;
        Void
    | "canvas_event_sink", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_event_sink` expects (f Block), got %d arguments"
             (List.length vs))
    | "canvas_pointer_sink", [ f ] ->
        pointer_sink := Some f;
        Void
    | "canvas_pointer_sink", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_pointer_sink` expects (f Block), got %d arguments"
             (List.length vs))
    | "canvas_event_deliver", [ Int64 tag; String text; Int64 key ] -> (
        match !deliver_sink with
        | None ->
            error span "E3007" "`canvas_event_deliver` needs a registered sink"
        | Some f ->
            ignore
              (apply f span
                 [ (None, Int64 tag); (None, String text); (None, Int64 key) ]);
            Void)
    | "canvas_event_deliver", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_event_deliver` expects (tag Int64, text String, key \
              Int64), got %d arguments"
             (List.length vs))
    | ( "canvas_event_pointer",
        [ Int64 tag; Int64 code; Float x; Float y; Float dx; Float dy ] ) -> (
        match !pointer_sink with
        | None ->
            error span "E3007" "`canvas_event_pointer` needs a registered sink"
        | Some f ->
            ignore
              (apply f span
                 [
                   (None, Int64 tag);
                   (None, Int64 code);
                   (None, Float x);
                   (None, Float y);
                   (None, Float dx);
                   (None, Float dy);
                 ]);
            Void)
    | "canvas_event_pointer", vs ->
        error span "E3007"
          (Printf.sprintf
             "`canvas_event_pointer` expects (tag, code Int64, x, y, dx, dy \
              Float64), got %d arguments"
             (List.length vs))
    | "os_read", [ Int64 fd; Int64 n ] ->
        if n < 0L then
          error span "E3007" "`os_read` expects a non-negative count"
        else
          os_result span (fun () ->
              let buf = Bytes.create (Int64.to_int n) in
              let got =
                Unix.read (fd_of_int (Int64.to_int fd)) buf 0 (Int64.to_int n)
              in
              String (Bytes.sub_string buf 0 got))
    | "os_read", vs ->
        error span "E3007"
          (Printf.sprintf "`os_read` expects (fd Int64, n Int64), got %d"
             (List.length vs))
    | "os_write", [ Int64 fd; String data ] ->
        os_result span (fun () ->
            let bytes = Bytes.of_string data in
            Int64
              (Int64.of_int
                 (Unix.write
                    (fd_of_int (Int64.to_int fd))
                    bytes 0 (Bytes.length bytes))))
    | "os_write", vs ->
        error span "E3007"
          (Printf.sprintf "`os_write` expects (fd Int64, data String), got %d"
             (List.length vs))
    | "os_close", [ Int64 fd ] ->
        os_result span (fun () ->
            Unix.close (fd_of_int (Int64.to_int fd));
            Int64 0L)
    | "os_close", vs ->
        error span "E3007"
          (Printf.sprintf "`os_close` expects (fd Int64), got %d"
             (List.length vs))
    | "os_list_dir", [ String path ] ->
        os_result span (fun () ->
            (* opendir, not Sys.readdir: the failure rides the Unix_error
             branch, so the reason names the call (`os: opendir p: ...`)
             — the text the c runtime prints for the same miss. *)
            let dir = Unix.opendir path in
            let rec collect acc =
              match Unix.readdir dir with
              | "." | ".." -> collect acc
              | name -> collect (name :: acc)
              | exception End_of_file ->
                  Unix.closedir dir;
                  Array.of_list (List.rev acc)
            in
            let names = collect [] in
            Array.sort compare names;
            Array (Array.map (fun s -> String s) names))
    | "os_list_dir", vs ->
        error span "E3007"
          (Printf.sprintf "`os_list_dir` expects (path String), got %d"
             (List.length vs))
    | "os_mkdir", [ String path ] ->
        os_result span (fun () ->
            Unix.mkdir path 0o755;
            Int64 0L)
    | "os_mkdir", vs ->
        error span "E3007"
          (Printf.sprintf "`os_mkdir` expects (path String), got %d"
             (List.length vs))
    | "os_rmdir", [ String path ] ->
        os_result span (fun () ->
            Unix.rmdir path;
            Int64 0L)
    | "os_rmdir", vs ->
        error span "E3007"
          (Printf.sprintf "`os_rmdir` expects (path String), got %d"
             (List.length vs))
    | "os_unlink", [ String path ] ->
        os_result span (fun () ->
            Unix.unlink path;
            Int64 0L)
    | "os_unlink", vs ->
        error span "E3007"
          (Printf.sprintf "`os_unlink` expects (path String), got %d"
             (List.length vs))
    | "os_rename", [ String old_path; String new_path ] ->
        os_result span (fun () ->
            Unix.rename old_path new_path;
            Int64 0L)
    | "os_rename", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_rename` expects (old_path String, new_path String), got %d"
             (List.length vs))
    | "os_getcwd", [] -> String (Sys.getcwd ())
    | "os_getcwd", vs ->
        error span "E3007"
          (Printf.sprintf "`os_getcwd` expects no arguments, got %d"
             (List.length vs))
    | "os_chdir", [ String path ] ->
        os_result span (fun () ->
            Unix.chdir path;
            Int64 0L)
    | "os_chdir", vs ->
        error span "E3007"
          (Printf.sprintf "`os_chdir` expects (path String), got %d"
             (List.length vs))
    | "os_dup2", [ Int64 old_fd; Int64 new_fd ] ->
        os_result span (fun () ->
            Unix.dup2
              (fd_of_int (Int64.to_int old_fd))
              (fd_of_int (Int64.to_int new_fd));
            Int64 0L)
    | "os_dup2", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_dup2` expects (old_fd Int64, new_fd Int64), got %d"
             (List.length vs))
    | "os_execvp", [ String file; Array items ] -> (
        (* Success never returns — the process is replaced, the file
           found through PATH. Failure is a data-driven value: the
           errno reason, spelled without the file name so the text is
           byte-identical with the c runtime's emo_os_fail (Unix_error
           would carry the name as its argument) — the fork child's
           cue to `_exit`. *)
        try
          let argv = Array.of_list (List.map to_string (Array.to_list items)) in
          (Unix.execvp file argv : unit);
          Int64 0L
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String (Printf.sprintf "os: execvp: %s" (Unix.error_message e));
            ])
    | "os_execvp", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_execvp` expects (file String, argv Array String), got %d \
              arguments"
             (List.length vs))
    | "os_isatty", [ Int64 fd ] ->
        Bool (Unix.isatty (fd_of_int (Int64.to_int fd)))
    | "os_isatty", vs ->
        error span "E3007"
          (Printf.sprintf "`os_isatty` expects (fd Int64), got %d"
             (List.length vs))
    | "os_argv", [] -> Array (Array.map (fun s -> String s) !program_argv)
    | "os_argv", vs ->
        error span "E3007"
          (Printf.sprintf "`os_argv` expects no arguments, got %d"
             (List.length vs))
    | "os_getenv", [ String name ] -> (
        (* The unset answer is written by hand, not ridden through
           os_result: the reason names the miss (`is not set`), the same
           text the c runtime prints for it. *)
        match Sys.getenv_opt name with
        | Some v -> Tuple [ EnumMember ("R", "ok"); String v ]
        | None ->
            Tuple
              [
                EnumMember ("R", "error");
                String (Printf.sprintf "os: getenv %s: is not set" name);
              ])
    | "os_getenv", vs ->
        error span "E3007"
          (Printf.sprintf "`os_getenv` expects (name String), got %d"
             (List.length vs))
    | "os_setenv", [ String name; String value ] -> (
        (* The reason names `setenv` — the call the c runtime makes —
         not the OCaml putenv underneath. *)
        try
          Unix.putenv name value;
          Tuple [ EnumMember ("R", "ok"); Int64 0L ]
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String
                (Printf.sprintf "os: setenv %s: %s" name (Unix.error_message e));
            ])
    | "os_setenv", vs ->
        error span "E3007"
          (Printf.sprintf
             "`os_setenv` expects (name String, value String), got %d"
             (List.length vs))
    | "os_unsetenv", [ String name ] -> (
        try
          Unix.unsetenv name;
          Tuple [ EnumMember ("R", "ok"); Int64 0L ]
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String
                (Printf.sprintf "os: unsetenv %s: %s" name
                   (Unix.error_message e));
            ])
    | "os_unsetenv", vs ->
        error span "E3007"
          (Printf.sprintf "`os_unsetenv` expects (name String), got %d"
             (List.length vs))
    | "os_signal_ignore", [ Int64 sig_no ] ->
        os_signal_mode span "signal_ignore" sig_no Sys.Signal_ignore
    | "os_signal_ignore", vs ->
        error span "E3007"
          (Printf.sprintf "`os_signal_ignore` expects (sig Int64), got %d"
             (List.length vs))
    | "os_signal_default", [ Int64 sig_no ] ->
        os_signal_mode span "signal_default" sig_no Sys.Signal_default
    | "os_signal_default", vs ->
        error span "E3007"
          (Printf.sprintf "`os_signal_default` expects (sig Int64), got %d"
             (List.length vs))
    | "net_connect_unix", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`net_connect_unix` expects (path String, timeout Float64), got \
              %d             arguments"
             (List.length args))
    | "net_connect_unix", [ String path; Float timeout ] ->
        Effect.perform (Net_connect_unix (path, timeout, span))
    | "net_connect_unix", _ ->
        error span "E3001"
          "`net_connect_unix` expects (path String, timeout Float64)"
    | "net_listen_unix", args when List.length args <> 1 ->
        error span "E3007"
          (Printf.sprintf
             "`net_listen_unix` expects (path String), got %d arguments"
             (List.length args))
    | "net_listen_unix", [ String path ] ->
        Effect.perform (Net_listen_unix (path, span))
    | "net_listen_unix", _ ->
        error span "E3001" "`net_listen_unix` expects (path String)"
    (* The fd passage and the shm tier (A18.7): the socket pair parks
       through the scheduler like every conn read and write; the pool's
       calls run synchronously beside the os module's own. The reasons
       and the answer shapes are the c runtime's. *)
    | "net_sendmsg_fd", args when List.length args <> 3 ->
        error span "E3007"
          (Printf.sprintf
             "`net_sendmsg_fd` expects (conn TcpConn, data String, fd Int64), \
              got %d             arguments"
             (List.length args))
    | "net_sendmsg_fd", [ TcpConn c; String data; Int64 pass_fd ] ->
        Effect.perform (Net_sendmsg_fd (c, data, pass_fd, span))
    | "net_sendmsg_fd", _ ->
        error span "E3001"
          "`net_sendmsg_fd` expects (conn TcpConn, data String, fd Int64)"
    | "net_recvmsg_fd", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`net_recvmsg_fd` expects (conn TcpConn, cap Int64), got %d \
              arguments"
             (List.length args))
    | "net_recvmsg_fd", [ TcpConn c; Int64 cap ] ->
        Effect.perform (Net_recvmsg_fd (c, cap, span))
    | "net_recvmsg_fd", _ ->
        error span "E3001" "`net_recvmsg_fd` expects (conn TcpConn, cap Int64)"
    | "os_shm_open", args when List.length args <> 1 ->
        error span "E3007"
          (Printf.sprintf
             "`os_shm_open` expects (name String), got %d arguments"
             (List.length args))
    | "os_shm_open", [ String path ] ->
        (* The pool fd: a private regular file at `path`, unlinked at
           birth — seekable and mappable on both platforms (macOS's
           POSIX shm objects refuse read and pwrite outright), the
           shape the wl_shm pool accepts. The name's whole life is
           this call: a second open of it refuses (O_EXCL) instead of
           silently sharing. *)
        os_result span (fun () ->
            let fd =
              Unix.openfile path
                [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_RDWR ]
                0o600
            in
            (try Unix.unlink path with Unix.Unix_error _ -> ());
            Int64 (Int64.of_int (fd_int fd)))
    | "os_shm_open", _ ->
        error span "E3001" "`os_shm_open` expects (name String)"
    | "os_ftruncate", args when List.length args <> 2 ->
        error span "E3007"
          (Printf.sprintf
             "`os_ftruncate` expects (fd Int64, size Int64), got %d arguments"
             (List.length args))
    | "os_ftruncate", [ Int64 fd; Int64 size ] ->
        os_result span (fun () ->
            emo_stub_ftruncate (Int64.to_int fd) size;
            Int64 0L)
    | "os_ftruncate", _ ->
        error span "E3001" "`os_ftruncate` expects (fd Int64, size Int64)"
    | "os_pwrite", args when List.length args <> 3 ->
        error span "E3007"
          (Printf.sprintf
             "`os_pwrite` expects (fd Int64, data String, offset Int64), got \
              %d             arguments"
             (List.length args))
    | "os_pwrite", [ Int64 fd; String data; Int64 offset ] ->
        os_result span (fun () ->
            let fd = Int64.to_int fd in
            let bytes = Bytes.of_string data in
            let len = Bytes.length bytes in
            let rec put off total =
              if off >= len then total
              else begin
                let n =
                  emo_stub_pwrite fd bytes (Int64.add offset (Int64.of_int off))
                in
                if n <= 0 then raise (Unix.Unix_error (Unix.EIO, "pwrite", ""))
                else put (off + n) (total + n)
              end
            in
            Int64 (Int64.of_int (put 0 0)))
    | "os_pwrite", _ ->
        error span "E3001"
          "`os_pwrite` expects (fd Int64, data String, offset Int64)"
    | "os_sleep_ms", args when List.length args <> 1 ->
        error span "E3007"
          (Printf.sprintf "`os_sleep_ms` expects (ms Int64), got %d arguments"
             (List.length args))
    | "os_sleep_ms", [ _ ] ->
        not_yet span "`os_sleep_ms` (the pause rides the c target)"
    | "net_tls_connect", args when List.length args <> 3 ->
        error span "E3007"
          (Printf.sprintf
             "`net_tls_connect` expects (host String, port Int64, timeout \
              Float64),             got %d arguments"
             (List.length args))
    | "net_tls_connect", [ String host; Int64 port; Float timeout ] ->
        (* The handler resolves the host, then connects and shakes hands;
         failure rides back in the tuple. *)
        Effect.perform
          (Net_tls_connect
             (host, Int64.to_int port, timeout, default_tls_client_options, span))
    | "net_tls_connect", _ ->
        error span "E3001"
          "`net_tls_connect` expects (host String, port Int64, timeout Float64)"
    | "net_tls_connect_insecure", args when List.length args <> 3 ->
        error span "E3007"
          (Printf.sprintf
             "`net_tls_connect_insecure` expects (host String, port Int64, \
              timeout             Float64), got %d arguments"
             (List.length args))
    | "net_tls_connect_insecure", [ String host; Int64 port; Float timeout ] ->
        Effect.perform
          (Net_tls_connect
             ( host,
               Int64.to_int port,
               timeout,
               { default_tls_client_options with tls_insecure = true },
               span ))
    | "net_tls_connect_insecure", _ ->
        error span "E3001"
          "`net_tls_connect_insecure` expects (host String, port Int64, \
           timeout          Float64)"
    | "net_tls_connect_with", args when List.length args <> 8 ->
        error span "E3007"
          (Printf.sprintf
             "`net_tls_connect_with` expects (host String, port Int64, timeout \
              Float64, ca_file String, client_cert_file String, \
              client_key_file String, server_name String, insecure Bool), got \
              %d arguments"
             (List.length args))
    | ( "net_tls_connect_with",
        [
          String host;
          Int64 port;
          Float timeout;
          String ca_file;
          String cert_file;
          String key_file;
          String server_name;
          Bool insecure;
        ] ) ->
        Effect.perform
          (Net_tls_connect
             ( host,
               Int64.to_int port,
               timeout,
               {
                 tls_ca_file = ca_file;
                 tls_client_cert_file = cert_file;
                 tls_client_key_file = key_file;
                 tls_server_name = server_name;
                 tls_insecure = insecure;
               },
               span ))
    | "net_tls_connect_with", _ ->
        error span "E3001"
          "`net_tls_connect_with` expects (host String, port Int64, timeout \
           Float64, ca_file String, client_cert_file String, client_key_file \
           String, server_name String, insecure Bool)"
    | "net_tls_wrap", args when List.length args <> 6 ->
        error span "E3007"
          (Printf.sprintf
             "`net_tls_wrap` expects (conn TcpConn, server_name String, \
              ca_file String, client_cert_file String, client_key_file String, \
              insecure Bool), got %d arguments"
             (List.length args))
    | ( "net_tls_wrap",
        [
          TcpConn c;
          String server_name;
          String ca_file;
          String cert_file;
          String key_file;
          Bool insecure;
        ] ) ->
        Effect.perform
          (Net_tls_wrap
             ( c,
               {
                 tls_ca_file = ca_file;
                 tls_client_cert_file = cert_file;
                 tls_client_key_file = key_file;
                 tls_server_name = server_name;
                 tls_insecure = insecure;
               },
               span ))
    | "net_tls_wrap", _ ->
        error span "E3001"
          "`net_tls_wrap` expects (conn TcpConn, server_name String, ca_file \
           String, client_cert_file String, client_key_file String, insecure \
           Bool)"
    | "net_listen_tls", args when List.length args <> 4 ->
        error span "E3007"
          (Printf.sprintf
             "`net_listen_tls` expects (host String, port Int64, cert_path \
              String,             key_path String), got %d arguments"
             (List.length args))
    | "net_listen_tls", [ String host; Int64 port; String cert; String key ] ->
        Effect.perform
          (Net_tls_listen
             ( host,
               Int64.to_int port,
               cert,
               key,
               default_tls_server_options,
               span ))
    | "net_listen_tls", _ ->
        error span "E3001"
          "`net_listen_tls` expects (host String, port Int64, cert_path \
           String,          key_path String)"
    | "net_listen_tls_with", args when List.length args <> 6 ->
        error span "E3007"
          (Printf.sprintf
             "`net_listen_tls_with` expects (host String, port Int64, \
              cert_path String, key_path String, ca_file String, \
              require_client_cert Bool), got %d arguments"
             (List.length args))
    | ( "net_listen_tls_with",
        [
          String host;
          Int64 port;
          String cert;
          String key;
          String ca_file;
          Bool require_client_cert;
        ] ) ->
        Effect.perform
          (Net_tls_listen
             ( host,
               Int64.to_int port,
               cert,
               key,
               {
                 tls_client_ca_file = ca_file;
                 tls_require_client_cert = require_client_cert;
               },
               span ))
    | "net_listen_tls_with", _ ->
        error span "E3001"
          "`net_listen_tls_with` expects (host String, port Int64, cert_path \
           String, key_path String, ca_file String, require_client_cert Bool)"
    | _, _ ->
        error span "E3007"
          (Printf.sprintf "unknown runtime implementation `%s`" name)

(* Stages a call's argument syntax into (name, code) pairs; the method
   dispatch pulls them lazily, arm by arm, where the tree walk did. *)
and compile_args d scope arg_exprs : (string option * code) list =
  List.map
    (fun { Ast.arg_name; arg_value } ->
      (arg_name, compile_expr d scope arg_value))
    arg_exprs

(* Stages an expression. Every arm begins with the same [count_step] the
   tree walk performs at [eval_expr]'s entry, so the step budget and the
   curfew count identical steps on both paths. Arms whose work is
   already value-level (binary, unary, member, index) call the extracted
   halves; arms owned by runtime registries or effects ([Quote], [Do])
   delegate to the tree walk whole. *)
and compile_expr d scope e : code =
  let span = e.Ast.span in
  match e.Ast.desc with
  | Ast.Int64 n ->
      fun _ ->
        count_step ();
        Int64 n
  | Ast.Byte n ->
      fun _ ->
        count_step ();
        Byte n
  | Ast.Float f ->
      fun _ ->
        count_step ();
        Float f
  | Ast.Bool b ->
      fun _ ->
        count_step ();
        Bool b
  | Ast.Char c ->
      fun _ ->
        count_step ();
        Char c
  | Ast.String s ->
      fun _ ->
        count_step ();
        String s
  | Ast.Ident name -> (
      match List.assoc_opt name scope with
      | Some depth -> (
          (* [depth] counts frames from the body's root; this read runs
             [d] frames down, so the binder sits [d - depth] parents up. *)
          let up = d - depth in
          fun env ->
            count_step ();
            match Frame_tbl.find_opt (frame_at env up).frame name with
            | Some b -> b.bound
            | None -> ident_full env span name)
      | None ->
          fun env ->
            count_step ();
            ident_full env span name)
  | Ast.Type_ident t -> (
      fun env ->
        count_step ();
        match lookup_opt env t with Some v -> v | None -> TypeValue t)
  | Ast.Interpolated parts ->
      let parts =
        List.map
          (function
            | Ast.Literal_text s -> fun _ -> s
            | Ast.Part_expr e ->
                let c = compile_expr d scope e in
                fun env -> to_string (c env))
          parts
      in
      fun env ->
        count_step ();
        String (String.concat "" (List.map (fun p -> p env) parts))
  | Ast.Self -> (
      (* `self` binds in the method frame at depth 0; the staged body's
         scope carries it, and the miss path answers the way the tree
         walk's own read does. *)
      match List.assoc_opt "self" scope with
      | Some depth -> (
          let up = d - depth in
          fun env ->
            count_step ();
            match Frame_tbl.find_opt (frame_at env up).frame "self" with
            | Some b -> b.bound
            | None -> lookup env span "self")
      | None ->
          fun env ->
            count_step ();
            lookup env span "self")
  | Ast.Member (inner, name) ->
      let cinner = compile_expr d scope inner in
      fun env ->
        count_step ();
        member_read env span name (cinner env)
  | Ast.Index (base, index) ->
      let cbase = compile_expr d scope base in
      let cindex = compile_expr d scope index in
      fun env ->
        count_step ();
        let b = cbase env in
        let i = cindex env in
        index_value env span b i
  | Ast.Tuple es ->
      let cs = List.map (compile_expr d scope) es in
      fun env ->
        count_step ();
        Tuple (List.map (fun c -> c env) cs)
  | Ast.Array_literal es ->
      let cs = List.map (compile_expr d scope) es in
      fun env ->
        count_step ();
        Array (Array.of_list (List.map (fun c -> c env) cs))
  | Ast.Map_literal entries ->
      let cs =
        List.map
          (fun (k, v) -> (compile_expr d scope k, compile_expr d scope v))
          entries
      in
      fun env ->
        count_step ();
        let m = fresh_map () in
        List.iter
          (fun (ck, cv) ->
            let key = ck env in
            let value = cv env in
            map_set span m key value)
          cs;
        Map m
  | Ast.Arrow_block (params, body) ->
      fun env ->
        count_step ();
        ArrowBlock
          {
            def_name = "<arrow block>";
            params;
            body;
            env;
            void_ok = true;
            code = None;
          }
  | Ast.Unary (op, x) ->
      let cx = compile_expr d scope x in
      fun env ->
        count_step ();
        unary_value env span op (cx env)
  | Ast.Binary (((Ast.And | Ast.Or) as op), l, r) ->
      let cl = compile_expr d scope l in
      let cr = compile_expr d scope r in
      let what = op_name op in
      let bool_of v =
        match v with
        | Bool b -> b
        | v ->
            error span "E3001"
              (Printf.sprintf "operator `%s` expects two Bools, got %s" what
                 (type_name v))
      in
      if op = Ast.And then (fun env ->
        count_step ();
        if bool_of (cl env) then Bool (bool_of (cr env)) else Bool false)
      else fun env ->
        count_step ();
        if bool_of (cl env) then Bool true else Bool (bool_of (cr env))
  | Ast.Binary (op, l, r) ->
      let cl = compile_expr d scope l in
      let cr = compile_expr d scope r in
      fun env ->
        count_step ();
        (* The operands bind in source order before the operator sees
           them. OCaml evaluates a call's arguments right to left, so
           passed inline the right operand would run first — the host's
           rule reaching Emo's, as the emitter's once did (CHECK.md,
           operand evaluation order). *)
        let left = cl env in
        let right = cr env in
        binary_value env span op left right
  | Ast.If_expr { cond; then_expr; else_expr } -> (
      let ccond = compile_expr d scope cond in
      let cthen = compile_expr d scope then_expr in
      let celse = compile_expr d scope else_expr in
      fun env ->
        count_step ();
        match ccond env with
        | Bool true -> cthen env
        | Bool false -> celse env
        | v ->
            error span "E3001"
              (Printf.sprintf
                 "the if expression's condition must be a Bool, got %s"
                 (type_name v)))
  | Ast.Call (callee, arg_exprs) -> (
      match callee.Ast.desc with
      | Ast.Member (recv, mname) ->
          compile_call_maybe_group d span scope e recv mname arg_exprs
      | _ ->
          let ccallee = compile_expr d scope callee in
          let args =
            method_args_of_codes span (compile_args d scope arg_exprs)
          in
          fun env ->
            count_step ();
            let f = ccallee env in
            apply f span (args.ma_named env))
  | Ast.Quote _ | Ast.Do _ -> fun env -> eval_expr env e

(* A [Type_ident] receiver rides the tree path whole: the group registry
   the [eval_method] arm consults is runtime state, not a staging-time
   fact, so the staged call delegates when the receiver is a type name. *)
and compile_call_maybe_group d span scope e recv mname arg_exprs : code =
  match recv.Ast.desc with
  | Ast.Type_ident _ -> fun env -> eval_expr env e
  | _ ->
      let crecv = compile_expr d scope recv in
      let args = method_args_of_codes span (compile_args d scope arg_exprs) in
      fun env ->
        count_step ();
        let base = crecv env in
        call_method_value env span base mname args

(* Stages a statement. The [count_step] at [eval_stmt]'s entry opens
   every arm; delegated arms ([Receive] — the mailbox protocol — and
   anything whose receiver shape belongs to runtime registries) hand the
   whole statement to the tree walk, which performs that step itself. *)
and compile_stmt d scope ~tail s : scode =
  let span = s.Ast.stmt_span in
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e when tail -> (
      match e.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Member (recv, mname); _ }, arg_exprs) -> (
          match recv.Ast.desc with
          | Ast.Type_ident _ -> fun env -> eval_stmt env s ~tail
          | _ -> (
              let crecv = compile_expr d scope recv in
              let args =
                method_args_of_codes span (compile_args d scope arg_exprs)
              in
              fun env ->
                count_step ();
                let base = crecv env in
                match base with
                | Instance i -> (
                    match Frame_tbl.find_opt i.istruct.cmethods mname with
                    | Some closure ->
                        let vals = args.ma_named env in
                        raise
                          (Tail_call
                             (closure, vals, [ ("self", Instance i) ], span))
                    | None ->
                        ignore (call_method_value env span base mname args))
                | _ -> ignore (call_method_value env span base mname args)))
      | Ast.Call (callee, arg_exprs) -> (
          let ccallee = compile_expr d scope callee in
          let args =
            method_args_of_codes span (compile_args d scope arg_exprs)
          in
          fun env ->
            count_step ();
            match ccallee env with
            | ArrowBlock closure ->
                let vals = args.ma_named env in
                raise (Tail_call (closure, vals, [], span))
            | not_a_closure ->
                ignore (apply not_a_closure span (args.ma_named env)))
      | _ ->
          let ce = compile_expr d scope e in
          fun env ->
            count_step ();
            ignore (ce env))
  | Ast.Expr_stmt e ->
      let ce = compile_expr d scope e in
      fun env ->
        count_step ();
        ignore (ce env)
  | Ast.Binding { mutable_; pattern; annotation; init } -> (
      match pattern.Ast.pattern_desc with
      | Ast.Pattern_binding name -> (
          let cinit = compile_expr d scope init in
          match annotation with
          | Some { Ast.type_desc = Ast.Named_type "Array"; type_span }
            when pattern.Ast.pattern_span.start >= 0x4000_0000
                 && String.starts_with ~prefix:"_foreach_" name ->
              fun env ->
                count_step ();
                let v = cinit env in
                (match v with
                | Array _ -> ()
                | _ ->
                    error type_span "E3001"
                      (Printf.sprintf "`:foreach` expects an Array, got %s"
                         (type_name v)));
                define env name ~mutable_ v
          | _ ->
              fun env ->
                count_step ();
                define env name ~mutable_ (cinit env))
      | _ ->
          let cinit = compile_expr d scope init in
          fun env ->
            count_step ();
            let v = cinit env in
            if not (match_pattern env span pattern v) then
              error span ~hint:(binding_mismatch_hint v) "E3006"
                (Ast.binding_mismatch_message init))
  | Ast.Assign { target; annotation = _; value } -> (
      let cvalue = compile_expr d scope value in
      match target.Ast.desc with
      | Ast.Ident name ->
          fun env ->
            count_step ();
            assign env span name (cvalue env)
      | Ast.Member (base, name) ->
          let crecv =
            match base.Ast.desc with
            | Ast.Self -> fun env -> lookup env span "self"
            | _ -> compile_expr d scope base
          in
          fun env ->
            count_step ();
            let v = cvalue env in
            member_set span (crecv env) name v
      | Ast.Index (base, idx) -> (
          let cbase = compile_expr d scope base in
          let cindex = compile_expr d scope idx in
          fun env ->
            count_step ();
            let v = cvalue env in
            match cbase env with
            | Array xs -> (
                match cindex env with
                | Int64 i when i >= 0L && i < Int64.of_int (Array.length xs) ->
                    xs.(Int64.to_int i) <- v
                | Int64 i ->
                    error span "E3004"
                      (Printf.sprintf
                         "index %Ld is out of bounds for a length-%d Array" i
                         (Array.length xs))
                | bad ->
                    error span "E3001"
                      (Printf.sprintf "the index must be an Int64, got %s"
                         (type_name bad)))
            | Tuple _ ->
                error span "E3003" "a tuple is immutable; nothing to assign"
            | other ->
                error span "E3003"
                  (Printf.sprintf "`a[i] = v` assigns into an Array, got %s"
                     (type_name other)))
      | _ ->
          fun env ->
            count_step ();
            let _v = cvalue env in
            error span "E3003" "invalid assignment target")
  | Ast.Return None ->
      fun env ->
        count_step ();
        (* A bare `return` ends the body it sits in: the frame catches the
           signal — a Void body answers Void — and one outrunning every
           function ends the script at the item loop. *)
        raise (Return_signal Void)
  | Ast.Return (Some e) -> (
      match e.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Member (recv, mname); _ }, arg_exprs) -> (
          match recv.Ast.desc with
          | Ast.Type_ident _ -> fun env -> eval_stmt env s
          | _ -> (
              let crecv = compile_expr d scope recv in
              let args =
                method_args_of_codes span (compile_args d scope arg_exprs)
              in
              fun env ->
                count_step ();
                let base = crecv env in
                match base with
                | Instance i -> (
                    match Frame_tbl.find_opt i.istruct.cmethods mname with
                    | Some closure ->
                        let vals = args.ma_named env in
                        raise
                          (Tail_call
                             (closure, vals, [ ("self", Instance i) ], span))
                    | None ->
                        raise
                          (Return_signal
                             (call_method_value env span base mname args)))
                | _ ->
                    raise
                      (Return_signal
                         (call_method_value env span base mname args))))
      | Ast.Call (callee, arg_exprs) -> (
          let ccallee = compile_expr d scope callee in
          let args =
            method_args_of_codes span (compile_args d scope arg_exprs)
          in
          fun env ->
            count_step ();
            match ccallee env with
            | ArrowBlock closure ->
                let vals = args.ma_named env in
                raise (Tail_call (closure, vals, [], span))
            | not_a_closure ->
                raise
                  (Return_signal (apply not_a_closure span (args.ma_named env)))
          )
      | _ ->
          let ce = compile_expr d scope e in
          fun env ->
            count_step ();
            raise (Return_signal (ce env)))
  | Ast.If { cond; then_body; else_body } -> (
      let ccond = compile_expr d scope cond in
      let cthen = compile_stmts_arr d scope ~tail then_body in
      let celse = Option.map (compile_stmts_arr d scope ~tail) else_body in
      fun env ->
        count_step ();
        match ccond env with
        | Bool true -> Array.iter (fun c -> c env) cthen
        | Bool false -> (
            match celse with
            | Some body -> Array.iter (fun c -> c env) body
            | None -> ())
        | v ->
            error cond.Ast.span "E3001"
              (Printf.sprintf "the `if` condition must be a Bool, got %s"
                 (type_name v)))
  | Ast.Case { scrutinee; branches } ->
      let cscrutinee = compile_expr d scope scrutinee in
      let cbranches =
        List.map
          (fun branch ->
            let names = pattern_names branch.Ast.pattern in
            let scope_branch =
              List.fold_left (fun acc n -> (n, d + 1) :: acc) scope names
            in
            let cguard =
              Option.map (compile_expr (d + 1) scope_branch) branch.Ast.guard
            in
            let cbody =
              compile_stmts_arr (d + 1) scope_branch ~tail branch.Ast.body
            in
            (branch.Ast.pattern, cguard, cbody))
          branches
      in
      fun env ->
        count_step ();
        let v = cscrutinee env in
        let rec try_branches = function
          | [] ->
              error span "E3006"
                (Printf.sprintf "no `case` branch matched this %s value"
                   (type_name v))
          | (pattern, cguard, cbody) :: rest ->
              let frame = child env in
              if not (match_pattern frame span pattern v) then try_branches rest
              else
                let guard_holds =
                  match cguard with
                  | Some cg -> (
                      match cg frame with
                      | Bool b -> b
                      | gv ->
                          error span "E3001"
                            (Printf.sprintf
                               "a `when` guard must be a Bool, got %s"
                               (type_name gv)))
                  | None -> true
                in
                if guard_holds then Array.iter (fun c -> c frame) cbody
                else try_branches rest
        in
        try_branches cbranches
  | Ast.Receive _ -> fun env -> eval_stmt env s ~tail
  | Ast.Send { target; message } ->
      let ctarget = compile_expr d scope target in
      let cmessage = compile_expr d scope message in
      fun env ->
        count_step ();
        let pid =
          match ctarget env with
          | Pid pid -> pid
          | other ->
              error span "E3001"
                (Printf.sprintf "`<-` delivers to a pid, got %s"
                   (type_name other))
        in
        Effect.perform (Send (pid, cmessage env, span))
  | Ast.Raise e ->
      let ce = compile_expr d scope e in
      fun env ->
        count_step ();
        let v = ce env in
        (match v with
        | Instance i when i.istruct.builtin_exception -> ()
        | other ->
            error span "E4024"
              (Printf.sprintf "`raise` carries an `Exception` instance, got %s"
                 (type_name other)));
        raise (Emo_raise (v, span, !call_trace))
  | Ast.While { cond; body } -> (
      let ccond = compile_expr d scope cond in
      let cbody = compile_stmts_arr (d + 1) scope ~tail:false body in
      fun env ->
        count_step ();
        let rec iterate () =
          count_step ();
          match ccond env with
          | Bool true ->
              let body_env = child env in
              (try Array.iter (fun c -> c body_env) cbody
               with Continue_signal -> ());
              iterate ()
          | Bool false -> ()
          | v ->
              error cond.Ast.span "E3001"
                (Printf.sprintf "the `while` condition must be a Bool, got %s"
                   (type_name v))
        in
        try iterate () with Break_signal -> ())
  | Ast.For { init; cond; post; body } -> (
      (* The header `var` binds in the loop's own frame (depth d+1), so
         the condition, the post clause, and the body all stage against
         the scope extended with it; the body's statements stage one
         deeper, for the fresh per-iteration frame. *)
      let init_names =
        match init.Ast.stmt_desc with
        | Ast.Binding { pattern; _ } -> pattern_names pattern
        | _ -> []
      in
      let scope_loop =
        List.fold_left (fun acc n -> (n, d + 1) :: acc) scope init_names
      in
      let cinit = compile_stmt (d + 1) scope_loop ~tail:false init in
      let ccond = compile_expr (d + 1) scope_loop cond in
      let cpost = compile_stmt (d + 1) scope_loop ~tail:false post in
      let cbody = compile_stmts_arr (d + 2) scope_loop ~tail:false body in
      fun env ->
        count_step ();
        let loop_env = child env in
        cinit loop_env;
        let rec iterate () =
          count_step ();
          match ccond loop_env with
          | Bool true ->
              let body_env = child loop_env in
              (try Array.iter (fun c -> c body_env) cbody
               with Continue_signal -> ());
              cpost loop_env;
              iterate ()
          | Bool false -> ()
          | v ->
              error cond.Ast.span "E3001"
                (Printf.sprintf "the `for` condition must be a Bool, got %s"
                   (type_name v))
        in
        try iterate () with Break_signal -> ())
  | Ast.Break ->
      fun env ->
        count_step ();
        raise Break_signal
  | Ast.Continue ->
      fun env ->
        count_step ();
        raise Continue_signal

(* Stages a statement list: every statement but the last runs without
   tailness, the last inherits it — the same shape [eval_stmts] walks. *)
and compile_stmts_arr d scope ~tail stmts : scode array =
  let rec build scope acc = function
    | [] -> List.rev acc
    | [ last ] -> List.rev (compile_stmt d scope ~tail last :: acc)
    | s :: rest -> (
        match s.Ast.stmt_desc with
        | Ast.Binding { pattern; _ } ->
            let c = compile_stmt d scope ~tail:false s in
            let names = pattern_names pattern in
            build
              (List.fold_left (fun a n -> (n, d) :: a) scope names)
              (c :: acc) rest
        | _ ->
            let c = compile_stmt d scope ~tail:false s in
            build scope (c :: acc) rest)
  in
  Array.of_list (build scope [] stmts)

(* The staged body: fetched from the cache keyed on the body itself, so
   a lambda expression that re-evaluates in a loop lands on the copy
   staged the first time. The scope carries the parameters and `self`,
   each bound in the call frame at depth 0. *)
and body_code (closure : closure) : scode array =
  let key = (closure.params, closure.body) in
  match Body_key_tbl.find_opt body_cache key with
  | Some c -> c
  | None ->
      let scope =
        List.map (fun p -> (p.Ast.param_name, 0)) closure.params
        @ [ ("self", 0) ]
      in
      let c = compile_stmts_arr 0 scope ~tail:true closure.body in
      Body_key_tbl.replace body_cache key c;
      c

(* Replays a staged body: statements run in order, the last one staged
   with the exit's tailness. A body that runs off its end — empty or
   not — answers per [void_ok], exactly where [run_body]'s [] case
   answered. A return or a tail call unwinds through the signals the
   frame loop handles. *)
and run_code closure span frame (code : scode array) : value =
  let fell_off () =
    if closure.void_ok then Void
    else
      error span "E3008"
        (Printf.sprintf "reached the end of %s without `return`"
           closure.def_name)
  in
  match Array.length code with
  | 0 -> fell_off ()
  | n ->
      let last = n - 1 in
      let rec go i =
        if i = last then (
          code.(i) frame;
          fell_off ())
        else (
          code.(i) frame;
          go (i + 1))
      in
      go 0

(* The function frame. A [Tail_call] rebinds callee and arguments and
   iterates in place; the OCaml stack stays flat however long the Emo-level
   recursion runs. *)
and eval_body closure span args =
  eval_frame closure (bind_params closure span args) span

(* One [call_trace] entry per live Emo frame: pushed once here and
   popped once on normal return or escape. A [Tail_call] replaces the
   frame's head entry (with the new callee and call-site span) instead of
   consing another one, while the loop itself stays an OCaml tail call —
   flat OCaml stack and an exact Emo stack trace alike. The body replays
   from its staged array ([body_code] stages on first call, keyed on the
   body itself). *)
and eval_frame closure frame span =
  call_trace := (closure.def_name, span) :: !call_trace;
  let rec loop closure frame span =
    call_trace := (closure.def_name, span) :: List.tl !call_trace;
    let outcome =
      try
        let code =
          match closure.code with
          | Some c -> c
          | None ->
              let c = body_code closure in
              closure.code <- Some c;
              c
        in
        `Done (run_code closure span frame code)
      with
      | Return_signal v -> `Done v
      | Break_signal | Continue_signal ->
          (* The checker refuses `break` outside a loop and across a
             closure; this is the boundary for anything unchecked. *)
          error span "E3014"
            "`break` and `continue` leave a loop; none encloses this call"
      | Tail_call (c, args, extras, cspan) -> `Next (c, args, extras, cspan)
    in
    match outcome with
    | `Done v ->
        call_trace := List.tl !call_trace;
        v
    | `Next (c, args, extras, cspan) ->
        let frame = bind_params c cspan args in
        List.iter (fun (k, v) -> define frame k ~mutable_:false v) extras;
        loop c frame cspan
  in
  try loop closure frame span
  with e ->
    call_trace := List.tl !call_trace;
    raise e

and eval_stmt ?(tail = false) env s =
  count_step ();
  let span = s.Ast.stmt_span in
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e when tail -> (
      (* The exit-position bare call is the return it is: a closure
         callee — a named def or a block value — rebinds the frame, and
         an instance method tail-calls with `self`; anything else
         evaluates with its answer dropped, the statement's own
         semantics. Loop bodies are not exits and never arrive here
         with the flag on. *)
      match e.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Member (recv, mname); _ }, arg_exprs) -> (
          let base = eval_expr env recv in
          match base with
          | Instance i -> (
              (* One scan answers both: the found closure tail-calls, the
                 miss falls to the general dispatch, whose arms own every
                 non-method receiver shape. *)
              match Frame_tbl.find_opt i.istruct.cmethods mname with
              | Some closure ->
                  let args =
                    List.map
                      (fun { Ast.arg_name; arg_value } ->
                        (arg_name, eval_expr env arg_value))
                      arg_exprs
                  in
                  raise
                    (Tail_call (closure, args, [ ("self", Instance i) ], span))
              | None ->
                  ignore
                    (call_method_value env span base mname
                       (method_args_of_exprs env span arg_exprs)))
          | _ ->
              ignore
                (call_method_value env span base mname
                   (method_args_of_exprs env span arg_exprs)))
      | Ast.Call (callee, arg_exprs) -> (
          match eval_expr env callee with
          | ArrowBlock closure ->
              let args =
                List.map
                  (fun { Ast.arg_name; arg_value } ->
                    (arg_name, eval_expr env arg_value))
                  arg_exprs
              in
              raise (Tail_call (closure, args, [], span))
          | not_a_closure ->
              let args =
                List.map
                  (fun { Ast.arg_name; arg_value } ->
                    (arg_name, eval_expr env arg_value))
                  arg_exprs
              in
              ignore (apply not_a_closure span args))
      | _ -> ignore (eval_expr env e))
  | Ast.Expr_stmt e -> ignore (eval_expr env e)
  | Ast.Binding { mutable_; pattern; annotation; init } -> (
      match pattern.Ast.pattern_desc with
      | Ast.Pattern_binding name ->
          let v = eval_expr env init in
          (match annotation with
          | Some { Ast.type_desc = Ast.Named_type "Array"; type_span }
            when pattern.Ast.pattern_span.start >= 0x4000_0000
                 && String.starts_with ~prefix:"_foreach_" name -> (
              match v with
              | Array _ -> ()
              | _ ->
                  error type_span "E3001"
                    (Printf.sprintf "`:foreach` expects an Array, got %s"
                       (type_name v)))
          | _ -> ());
          define env name ~mutable_ v
      | _ ->
          (* A destructured binding binds like a one-arm case whose match
             lands in this scope; a value matching nothing is reported as
             the binding it is, naming the initializer's call and the
             value that missed. *)
          let v = eval_expr env init in
          if not (match_pattern env span pattern v) then
            error span ~hint:(binding_mismatch_hint v) "E3006"
              (Ast.binding_mismatch_message init))
  | Ast.Assign { target; annotation = _; value } -> (
      let v = eval_expr env value in
      match target.Ast.desc with
      | Ast.Ident name -> assign env span name v
      | Ast.Member (base, name) ->
          let recv =
            match base.Ast.desc with
            | Ast.Self -> lookup env span "self"
            | _ -> eval_expr env base
          in
          member_set span recv name v
      | Ast.Index (base, idx) -> (
          (* `arr[i] = v` mutates the array in place — the binding never
             rebinds, and an alias sees the write. The bounds rule is
             the read's own (eval_index's `at`). *)
          match eval_expr env base with
          | Array xs -> (
              match eval_expr env idx with
              | Int64 i when i >= 0L && i < Int64.of_int (Array.length xs) ->
                  xs.(Int64.to_int i) <- v
              | Int64 i ->
                  error span "E3004"
                    (Printf.sprintf
                       "index %Ld is out of bounds for a length-%d Array" i
                       (Array.length xs))
              | bad ->
                  error span "E3001"
                    (Printf.sprintf "the index must be an Int64, got %s"
                       (type_name bad)))
          | Tuple _ ->
              error span "E3003" "a tuple is immutable; nothing to assign"
          | other ->
              error span "E3003"
                (Printf.sprintf "`a[i] = v` assigns into an Array, got %s"
                   (type_name other)))
      | _ -> error span "E3003" "invalid assignment target")
  | Ast.Return None ->
      (* A bare `return` ends the body it sits in: the frame catches the
         signal — a Void body answers Void — and one outrunning every
         function ends the script at the item loop. *)
      raise (Return_signal Void)
  | Ast.Return (Some e) -> (
      match e.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Member (recv, mname); _ }, arg_exprs) -> (
          (* A method call in return position tail-calls with `self`. *)
          let base = eval_expr env recv in
          match base with
          | Instance i -> (
              (* One scan answers both, mirroring the tail path above. *)
              match Frame_tbl.find_opt i.istruct.cmethods mname with
              | Some closure ->
                  let args =
                    List.map
                      (fun { Ast.arg_name; arg_value } ->
                        (arg_name, eval_expr env arg_value))
                      arg_exprs
                  in
                  raise
                    (Tail_call (closure, args, [ ("self", Instance i) ], span))
              | None ->
                  raise
                    (Return_signal
                       (call_method_value env span base mname
                          (method_args_of_exprs env span arg_exprs))))
          | _ ->
              raise
                (Return_signal
                   (call_method_value env span base mname
                      (method_args_of_exprs env span arg_exprs))))
      | Ast.Call (callee, arg_exprs) -> (
          let f = eval_expr env callee in
          match f with
          | ArrowBlock closure ->
              let args =
                List.map
                  (fun { Ast.arg_name; arg_value } ->
                    (arg_name, eval_expr env arg_value))
                  arg_exprs
              in
              raise (Tail_call (closure, args, [], span))
          | not_a_closure ->
              raise
                (Return_signal
                   (apply not_a_closure span
                      (List.map
                         (fun { Ast.arg_value; _ } ->
                           (None, eval_expr env arg_value))
                         arg_exprs))))
      | _ -> raise (Return_signal (eval_expr env e)))
  | Ast.If { cond; then_body; else_body } -> (
      let c = eval_expr env cond in
      match c with
      | Bool true -> eval_stmts env then_body ~tail
      | Bool false -> (
          match else_body with
          | Some body -> eval_stmts env body ~tail
          | None -> ())
      | v ->
          error cond.Ast.span "E3001"
            (Printf.sprintf "the `if` condition must be a Bool, got %s"
               (type_name v)))
  | Ast.Case { scrutinee; branches } ->
      let v = eval_expr env scrutinee in
      let rec try_branches = function
        | [] ->
            error span "E3006"
              (Printf.sprintf "no `case` branch matched this %s value"
                 (type_name v))
        | branch :: rest ->
            let frame = child env in
            if not (match_pattern frame span branch.Ast.pattern v) then
              try_branches rest
            else
              let guard_holds =
                match branch.Ast.guard with
                | Some g -> (
                    match eval_expr frame g with
                    | Bool b -> b
                    | gv ->
                        error span "E3001"
                          (Printf.sprintf
                             "a `when` guard must be a Bool, got %s"
                             (type_name gv)))
                | None -> true
              in
              if guard_holds then eval_stmts frame branch.Ast.body ~tail
              else try_branches rest
      in
      try_branches branches
  | Ast.Receive branches ->
      (* Selective receive: the mailbox is scanned in order for the first
         message matching any branch — patterns are ordinary `case`
         patterns, and a message whose guard fails stays queued. Blocking
         while nothing matches is the scheduler driver's part. *)
      let select (msg : value) : selected option =
        let rec try_branch i = function
          | [] -> None
          | branch :: rest ->
              let frame = child env in
              if not (match_pattern frame span branch.Ast.pattern msg) then
                try_branch (i + 1) rest
              else
                let guard_holds =
                  match branch.Ast.guard with
                  | Some g -> (
                      match eval_expr frame g with
                      | Bool b -> b
                      | gv ->
                          error span "E3001"
                            (Printf.sprintf
                               "a `when` guard must be a Bool, got %s"
                               (type_name gv)))
                  | None -> true
                in
                if guard_holds then Some (Selected (i, frame))
                else try_branch (i + 1) rest
        in
        try_branch 0 branches
      in
      let (Selected (i, frame)) = Effect.perform (Receive select) in
      eval_stmts frame (List.nth branches i).Ast.body ~tail
  | Ast.Send { target; message } ->
      let pid =
        match eval_expr env target with
        | Pid pid -> pid
        | other ->
            error span "E3001"
              (Printf.sprintf "`<-` delivers to a pid, got %s" (type_name other))
      in
      let v = eval_expr env message in
      Effect.perform (Send (pid, v, span))
  | Ast.Raise e ->
      let v = eval_expr env e in
      (* The checker's raise discipline, at run time — the paths that
         skip static checking (the REPL, unchecked embedding) answer to
         the same rule. *)
      (match v with
      | Instance i when i.istruct.builtin_exception -> ()
      | other ->
          error span "E4024"
            (Printf.sprintf "`raise` carries an `Exception` instance, got %s"
               (type_name other)));
      raise (Emo_raise (v, span, !call_trace))
  | Ast.While { cond; body } -> (
      (* The iteration is this OCaml loop, not recursion: a self tail
         call compiles to a jump, so ten million iterations stay flat.
         Each iteration runs its body in a fresh child frame, and the
         step budget counts every iteration. *)
      let rec iterate () =
        count_step ();
        match eval_expr env cond with
        | Bool true ->
            let body_env = child env in
            (try List.iter (eval_stmt body_env) body
             with Continue_signal -> ());
            iterate ()
        | Bool false -> ()
        | v ->
            error cond.Ast.span "E3001"
              (Printf.sprintf "the `while` condition must be a Bool, got %s"
                 (type_name v))
      in
      try iterate () with Break_signal -> ())
  | Ast.For { init; cond; post; body } -> (
      (* The header `var` is one binding across the loop; the body's
         frame is fresh every iteration. `continue` still runs the post
         clause — the update is the loop's, not the body's. *)
      let loop_env = child env in
      eval_stmt loop_env init;
      let rec iterate () =
        count_step ();
        match eval_expr loop_env cond with
        | Bool true ->
            let body_env = child loop_env in
            (try List.iter (eval_stmt body_env) body
             with Continue_signal -> ());
            eval_stmt loop_env post;
            iterate ()
        | Bool false -> ()
        | v ->
            error cond.Ast.span "E3001"
              (Printf.sprintf "the `for` condition must be a Bool, got %s"
                 (type_name v))
      in
      try iterate () with Break_signal -> ())
  | Ast.Break -> raise Break_signal
  | Ast.Continue -> raise Continue_signal

(* A statement list's tailness: the exit positions thread [tail] to
   their last statement — the last statement of a Void body, of an
   `if`'s branches, of a `case`/`receive` branch, when it is a bare
   call, is the return the frame's rebind iterates on. Loop bodies are
   not exits; the loop arms pass the flag off before their bodies. *)
and eval_stmts env stmts ~tail =
  match stmts with
  | [] -> ()
  | [ s ] -> eval_stmt env s ~tail
  | s :: rest ->
      eval_stmt env s;
      eval_stmts env rest ~tail

(* The value half of a member read: the receiver stands evaluated and
   the name resolves against it. *)
and member_read env span name base =
  match base with
  | Instance i -> (
      match List.assoc_opt name i.ifields with
      | Some v -> v
      | None ->
          error span "E3007"
            (Printf.sprintf "`%s` has no field `%s`" i.istruct.cname name))
  | ClassInstance i -> (
      match List.assoc_opt name i.cfields with
      | Some v -> v
      | None ->
          error span "E3007"
            (Printf.sprintf "`%s` has no field `%s`" i.cdef.cname name))
  | Obj o -> (
      match List.assoc_opt name o.ofields with
      | Some v -> v
      | None ->
          error span "E3007"
            (Printf.sprintf "`%s` has no field `%s`" o.ocname name))
  | EnumType e -> (
      match List.assoc_opt name e.emembers with
      | Some v -> v
      | None ->
          error span "E3007"
            (Printf.sprintf "enum `%s` has no member `%s`" e.ename name))
  | Module h -> module_member span h name
  | EmoGroup members -> (
      match List.assoc_opt name members with
      | Some v -> v
      | None ->
          error span "E3007"
            (Printf.sprintf "this group has no member `%s`" name))
  | TypeValue t -> (
      (* A cross-module enum: the bare name binds only in its own
         module's environment, so member access resolves through the
         program's owner index (CHECK.md, cross-module types). *)
      match !type_owner_of t with
      | Some (EnumType e) -> (
          match List.assoc_opt name e.emembers with
          | Some v -> v
          | None ->
              error span "E3007"
                (Printf.sprintf "enum `%s` has no member `%s`" e.ename name))
      | _ ->
          error span "E3007" "a member access must be a call, like `x.read()`")
  | _ -> error span "E3007" "a member access must be a call, like `x.read()`"

and member_set span base name v =
  let put fields =
    if List.mem_assoc name fields then
      List.map
        (fun (n, old) -> if String.equal n name then (n, v) else (n, old))
        fields
    else fields @ [ (name, v) ]
  in
  match base with
  | Instance i -> i.ifields <- put i.ifields
  | ClassInstance i -> i.cfields <- put i.cfields
  | Obj o -> o.ofields <- put o.ofields
  | other ->
      error span "E3003"
        (Printf.sprintf "field assignment needs a class instance, got %s"
           (type_name other))

and eval_expr env e =
  count_step ();
  let span = e.Ast.span in
  match e.Ast.desc with
  | Ast.Int64 n -> Int64 n
  | Ast.Byte n -> Byte n
  | Ast.Float f -> Float f
  | Ast.Bool b -> Bool b
  | Ast.Char c -> Char c
  | Ast.String s -> String s
  | Ast.Ident name -> (
      match lookup_opt env name with
      | Some v -> v
      | None -> (
          (* An unbound name may address a module: the directory tree is the
             module tree. *)
          match !module_handle_of [ name ] with
          | Some h -> Module h
          | None -> lookup env span name))
  | Ast.Type_ident t -> (
      (* A declared struct, enum, or interface resolves to its value; an
         unknown upper name stays a bare type value. *)
      match lookup_opt env t with
      | Some v -> v
      | None -> TypeValue t)
  | Ast.Interpolated parts ->
      String
        (String.concat ""
           (List.map
              (function
                | Ast.Literal_text s -> s
                | Ast.Part_expr e -> to_string (eval_expr env e))
              parts))
  | Ast.Self -> lookup env span "self"
  | Ast.Member (inner, name) ->
      let base = eval_expr env inner in
      member_read env span name base
  | Ast.Index (base, index) -> eval_index env span base index
  | Ast.Tuple es -> Tuple (List.map (eval_expr env) es)
  | Ast.Array_literal es -> Array (Array.of_list (List.map (eval_expr env) es))
  | Ast.Map_literal entries ->
      let m = fresh_map () in
      List.iter
        (fun (k, v) ->
          let key = eval_expr env k in
          let value = eval_expr env v in
          map_set span m key value)
        entries;
      Map m
  | Ast.Arrow_block (params, body) ->
      ArrowBlock
        {
          def_name = "<arrow block>";
          params;
          body;
          env;
          void_ok = true;
          code = None;
        }
  | Ast.Unary (op, x) -> eval_unary env span op x
  | Ast.Binary (op, l, r) -> eval_binary env span op l r
  | Ast.If_expr { cond; then_expr; else_expr } -> (
      match eval_expr env cond with
      | Bool true -> eval_expr env then_expr
      | Bool false -> eval_expr env else_expr
      | v ->
          error span "E3001"
            (Printf.sprintf
               "the if expression's condition must be a Bool, got %s"
               (type_name v)))
  | Ast.Call (callee, args) -> eval_call env span callee args
  | Ast.Quote q ->
      if not !compile_time then
        error span "E4301"
          "`quote` is compile-time — it is written only inside a macro body";
      let holes = Hashtbl.create 8 in
      List.iter
        (fun (ph, he) ->
          match eval_expr env he with
          | SyntaxTree t -> Hashtbl.replace holes ph t
          | _ ->
              error he.Ast.span "E4309"
                "a quote hole must evaluate to a syntax tree — lift names and \
                 literals with the Syntax constructors")
        q.Ast.holes;
      let items = List.map (subst_item holes) q.Ast.template in
      SyntaxTree (Sx_seq (List.map (fun i -> Sx_item i) items))
  | Ast.Do operand -> (
      (* `do work(args)` runs the call in a new process: the caller gets the
         child's pid immediately, and the call's own result is discarded.
         The receiver and the arguments are the spawner's to evaluate, as
         on every compiled target; the call alone is the child's. *)
      match operand.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Member (recv, mname); _ }, arg_exprs) ->
          (* a dotted call — a method on the receiver's value, or a member
             of a module or a group — dispatched exactly as the same call
             written as a statement is *)
          let base = eval_expr env recv in
          let codes =
            List.map
              (fun { Ast.arg_name; arg_value } ->
                let v = eval_expr env arg_value in
                (arg_name, fun _ -> v))
              arg_exprs
          in
          let args = method_args_of_codes span codes in
          let pid =
            Effect.perform
              (Spawn
                 ( (fun () ->
                     ignore (call_method_value env span base mname args)),
                   span ))
          in
          Pid pid
      | Ast.Call (callee, arg_exprs) ->
          let f = eval_expr env callee in
          let args =
            List.map
              (fun { Ast.arg_name; arg_value } ->
                (arg_name, eval_expr env arg_value))
              arg_exprs
          in
          let pid =
            Effect.perform
              (Spawn ((fun () -> ignore (apply f span args)), span))
          in
          Pid pid
      | _ ->
          error span "E3007"
            "`do` starts a process from a call, like `do work()`")

(* A def whose signature declares no return type — or declares Void —
   ends without `return`; the checker rejects a valued `return` in such a
   body, so falling off the end — or a bare `return` ending it early — is
   the normal exit. *)
let may_end_without_return (d : Ast.fun_def) =
  match d.Ast.def_return with
  | None -> true
  | Some { Ast.type_desc = Ast.Named_type "Void"; _ } -> true
  | Some _ -> false

(* Top-level items: defs register closures in the environment, statements
   run in order. Closures capture [env] by reference, so a def resolves
   names against the frame as it stands when the call happens — recursion
   and forward references among defs both work. *)
let method_closure struct_name env d =
  {
    def_name = Printf.sprintf "%s.%s" struct_name d.Ast.def_name;
    params = d.Ast.def_params;
    body = d.Ast.def_body;
    env;
    void_ok = may_end_without_return d;
    code = None;
  }

(* Type identity is the qualified name — `sync.WaitGroup` — so two
   modules may declare the same short name; the runtime keys structs,
   enums, and interfaces by it. A closure's body resolves its module's
   own declarations through the env (bare), so only the identity carries
   the prefix. *)
let qualify_ename (module_path : string list) (name : string) : string =
  if module_path = [] then name else String.concat "." (module_path @ [ name ])

(* A control-flow signal outrunning a top-level statement is a `return`,
   `break`, or `continue` written outside the construct that consumes it —
   the checker's E4033 and E4022, refused again here for the entries that
   run unchecked (the repl). A bare `return` is the one that belongs: it
   ends the run of top-level statements, so it rides out to the item
   loop, whose caller decides — the script stops, the repl's input ends.
   The statement's own span names the statement the valued signal
   escaped. *)
let run_top_statement (s : Ast.stmt) (run : unit -> unit) : unit =
  try run () with
  | Return_signal Void -> raise (Return_signal Void)
  | Return_signal _ | Tail_call _ ->
      error s.Ast.stmt_span "E4033"
        "a `return` at a module's top level cannot carry a value; a bare \
         `return` ends the run of statements here"
  | Break_signal ->
      error s.Ast.stmt_span "E4022"
        "`break` leaves the nearest loop; there is no loop to leave here"
  | Continue_signal ->
      error s.Ast.stmt_span "E4022"
        "`continue` skips to the next iteration of a loop; there is no loop to \
         skip here"

let eval_item ?(module_path = []) env item =
  match item.Ast.item_desc with
  | Ast.Item_stmt s -> run_top_statement s (fun () -> eval_stmt env s)
  | Ast.Item_import _ ->
      (* Scope comes from the module table once the package layer registers
         the package; the statement itself needs no evaluation. *)
      ()
  | Ast.Item_def d ->
      define env d.Ast.def_name ~mutable_:false
        (ArrowBlock
           {
             def_name = d.Ast.def_name;
             params = d.Ast.def_params;
             body = d.Ast.def_body;
             env;
             void_ok = may_end_without_return d;
             code = None;
           })
  | Ast.Item_struct c ->
      let cname = qualify_ename module_path c.Ast.struct_name in
      define env c.Ast.struct_name ~mutable_:false
        (StructDef
           {
             cname;
             cinit =
               Option.map
                 (fun d -> method_closure c.Ast.struct_name env d)
                 c.Ast.struct_init;
             cmethods =
               (let tbl = Frame_tbl.create 8 in
                List.iter
                  (fun d ->
                    Frame_tbl.replace tbl d.Ast.def_name
                      (method_closure c.Ast.struct_name env d))
                  c.Ast.struct_methods;
                tbl);
             builtin_exception = false;
           })
  | Ast.Item_class c ->
      let cname = qualify_ename module_path c.Ast.class_name in
      define env c.Ast.class_name ~mutable_:false
        (ClassDef
           {
             cname;
             cinit =
               Option.map
                 (fun d -> method_closure c.Ast.class_name env d)
                 c.Ast.class_init;
             cmethods =
               (let tbl = Frame_tbl.create 8 in
                List.iter
                  (fun d ->
                    Frame_tbl.replace tbl d.Ast.def_name
                      (method_closure c.Ast.class_name env d))
                  c.Ast.class_methods;
                tbl);
             builtin_exception = false;
           })
  | Ast.Item_interface i ->
      let iname = qualify_ename module_path i.Ast.interface_name in
      let sigs =
        List.map
          (fun s -> (s.Ast.sig_name, List.length s.Ast.sig_params))
          i.Ast.interface_methods
      in
      Hashtbl.replace interface_registry iname sigs;
      define env i.Ast.interface_name ~mutable_:false (TypeValue iname)
  | Ast.Item_enum e ->
      let ename = qualify_ename module_path e.Ast.enum_name in
      let members =
        List.map
          (fun m -> (m.Ast.member_name, EnumMember (ename, m.Ast.member_name)))
          e.Ast.enum_members
      in
      define env e.Ast.enum_name ~mutable_:false
        (EnumType { ename; emembers = members })
  | Ast.Item_emo_group g ->
      (* members are defined into the frame first so bodies read them
         bare, then collected into the group value *)
      List.iter
        (fun (d : Ast.fun_def) ->
          define env d.Ast.def_name ~mutable_:false
            (ArrowBlock
               {
                 def_name = g.Ast.group_name ^ "__" ^ d.Ast.def_name;
                 params = d.Ast.def_params;
                 body = d.Ast.def_body;
                 env;
                 void_ok = may_end_without_return d;
                 code = None;
               }))
        g.Ast.group_defs;
      List.iter
        (fun (_, cname, _, cexpr) ->
          define env cname ~mutable_:false (eval_expr env cexpr))
        g.Ast.group_consts;
      let member_values =
        List.map
          (fun (d : Ast.fun_def) ->
            ( d.Ast.def_name,
              match lookup_opt env d.Ast.def_name with
              | Some v -> v
              | None -> assert false ))
          g.Ast.group_defs
        @ List.map
            (fun (_, cname, _, _) ->
              ( cname,
                match lookup_opt env cname with
                | Some v -> v
                | None -> assert false ))
            g.Ast.group_consts
      in
      define env g.Ast.group_name ~mutable_:false (EmoGroup member_values);
      Hashtbl.replace !group_registry g.Ast.group_name member_values
  | Ast.Item_foreign f ->
      (* Inert at load time: a package may declare a native binding on
         every target it names, and only a call to it is a mistake. *)
      define env f.Ast.foreign_name ~mutable_:false
        (ForeignFn f.Ast.foreign_name)

(* ---- Compile-time macros (docs/macros.md) ----

   A `// #macro` def runs during compilation: it receives the decorated
   declaration as a syntax tree and returns replacement trees, which are
   spliced into the program before checking. The body executes on this
   interpreter under the compile-time profile — every effect refused,
   every host-touching builtin refused, the output hook poisoned, a step
   budget — so a macro is deterministic by construction. *)

(* Runs one macro body on one input tree. The application's compile-time
   arguments evaluate here, in the protected profile, and bind to the
   macro's leading parameters; the trailing Syntax parameter binds to the
   input tree. The body's `return` yields the output; an Emo raise in the
   body surfaces as the expansion's compile error. *)
and run_macro_body ~(macro : Ast.fun_def) ~(input : syntax_tree)
    (arg_exprs : Ast.expr list) : syntax_tree =
  let leading, tree_param =
    match List.rev macro.Ast.def_params with
    | last :: rev_leading -> (List.rev rev_leading, last)
    | [] ->
        error macro.Ast.def_span "E4302"
          (Printf.sprintf
             "the macro `%s` must take exactly one `Syntax` parameter"
             macro.Ast.def_name)
  in
  if List.length leading <> List.length arg_exprs then
    error macro.Ast.def_span "E4302"
      (Printf.sprintf "the macro `%s` takes %d compile-time argument(s), got %d"
         macro.Ast.def_name (List.length leading) (List.length arg_exprs));
  let param = tree_param in
  let env = { frame = Frame_tbl.create 8; parent = Some (global_env ()) } in
  Frame_tbl.replace env.frame "Syntax"
    {
      bound =
        EmoGroup
          (List.map
             (fun name -> (name, BuiltinFn ("syntax_" ^ name)))
             [
               "name";
               "params";
               "param_name";
               "result";
               "rename";
               "new_def";
               "seq";
               "ident";
               "lit_string";
               "interp";
               "call";
               "call_stmt";
               "expr_stmt";
               "const_stmt";
               "return_stmt";
               "gensym";
               "empty_map";
               "const_item";
               "lit_int";
               "lit_bool";
               "lit_float";
               "fields";
               "field_name";
               "with_methods";
               "new_param";
               "named_type";
               "self_expr";
               "bin_eq";
               "bin_and";
               "member";
             ]);
      mutable_ = false;
    };
  define env param.Ast.param_name ~mutable_:false (SyntaxTree input);
  let saved_output = !output in
  let saved_ct = !compile_time in
  let saved_budget = !step_budget in
  let saved_count = !step_count in
  let restore () =
    output := saved_output;
    compile_time := saved_ct;
    step_budget := saved_budget;
    step_count := saved_count
  in
  compile_time := true;
  (output :=
     fun _ ->
       error macro.Ast.def_span "E3030"
         "a macro body cannot print — macros are deterministic compile-time \
          code");
  step_budget := Some 100_000_000;
  step_count := 0;
  Fun.protect ~finally:restore (fun () ->
      let nowhere =
        Emo_support.Span.make ~file:"<compile time>" ~line:1 ~col:1 ~start:0
          ~stop:0
      in
      let refused span what =
        error span "E3030"
          (Printf.sprintf
             "`%s` is not available at compile time — a macro body must be \
              deterministic"
             what)
      in
      try
        Effect.Deep.try_with
          (fun () ->
            (* the application's compile-time arguments evaluate in the
               protected profile, then bind to the leading parameters *)
            List.iter
              (fun (p, ae) ->
                define env p.Ast.param_name ~mutable_:false (eval_expr env ae))
              (List.combine leading arg_exprs);
            List.iter (eval_stmt env) macro.Ast.def_body;
            error macro.Ast.def_span "E4304"
              (Printf.sprintf "the macro `%s` never returns a tree"
                 macro.Ast.def_name))
          ()
          {
            effc =
              (fun (type a) (eff : a Effect.t) ->
                match eff with
                | Spawn (_, span) ->
                    Some (fun (_ : (a, _) continuation) -> refused span "`do`")
                | Send (_, _, span) ->
                    Some (fun (_ : (a, _) continuation) -> refused span "`<-`")
                | Self_pid ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused nowhere "`self_pid()`")
                | Receive _ ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused nowhere "`receive`")
                | Sleep (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`sleep`")
                | Net_resolve (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_resolve`")
                | Net_connect (_, _, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_connect`")
                | Net_listen (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_listen`")
                | Net_accept (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`accept`")
                | Net_read_line (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`read_line`")
                | Net_read_exactly (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`read_exactly`")
                | Net_read_all (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`read_all`")
                | Net_write (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`write`")
                | Net_close_conn (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`close`")
                | Net_close_listener (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`close`")
                | Net_udp_bind (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_udp_bind`")
                | Net_udp_send_to (_, _, _, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`send_to`")
                | Net_udp_recv_from (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`recv_from`")
                | Net_udp_close (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) -> refused span "`close`")
                | Net_connect_unix (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_connect_unix`")
                | Net_listen_unix (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_listen_unix`")
                | Net_sendmsg_fd (_, _, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_sendmsg_fd`")
                | Net_recvmsg_fd (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_recvmsg_fd`")
                | File_read (_, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`file.read`")
                | File_write (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`file.write`")
                | Compiled_receive _ ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused nowhere "`receive`")
                | Net_tls_connect (_, _, _, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_tls_connect`")
                | Net_tls_wrap (_, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_tls_wrap`")
                | Net_tls_listen (_, _, _, _, _, span) ->
                    Some
                      (fun (_ : (a, _) continuation) ->
                        refused span "`net_listen_tls`")
                | _ -> None);
          }
      with
      | Return_signal (SyntaxTree t) -> t
      | Return_signal _ ->
          error macro.Ast.def_span "E4304"
            (Printf.sprintf "the macro `%s` returns a non-tree value"
               macro.Ast.def_name)
      | Emo_raise (v, span, _trace) ->
          let message =
            match v with
            | Instance i -> (
                match List.assoc_opt "message" i.ifields with
                | Some (String s) -> s
                | _ -> to_string v)
            | v -> to_string v
          in
          error span "E4308"
            (Printf.sprintf "the macro `%s` raised: %s" macro.Ast.def_name
               message))

(* A def declared `// #macro`: the role lives on the item's directives. *)
let is_macro_def (item : Ast.item) : bool =
  List.exists
    (fun d -> d.Ast.directive_desc = Ast.Role_macro)
    item.Ast.directives

(* The expansion pass: runs between parsing and checking. Applies every
   `// @name` directive nearest-first (the line closest to the declaration
   wraps first), splices the results, and erases the `#macro` defs — they
   are compile-time equipment, with no runtime binding left behind. The
   precheck callback type-checks the original items first: a macro body
   that does not typecheck is rejected before it ever executes. *)
(* [extra_macros] carries the program's cross-module macro table
   (docs/macros.md, step 61): (dotted module path, macro name) → the
   macro's def, collected by the project layer from a raw scan. A
   qualified application `@mod.macro` — or `@a.b.macro`, any path depth —
   resolves against it; a bare `@macro` resolves in the module that
   declares it, and a same-name local macro shadows the outside one. *)
let expand_macros ~(precheck : Ast.item list -> unit)
    ?(extra_macros : ((string list * string) * Ast.fun_def) list = [])
    (items : Ast.item list) : Ast.item list =
  if not (has_macro_directives items) then items
  else begin
    precheck items;
    let macros =
      List.filter_map
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_def d when is_macro_def item -> Some (d.Ast.def_name, d)
          | _ -> None)
        items
    in
    let plain_def_names =
      List.filter_map
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_def d when not (is_macro_def item) -> Some d.Ast.def_name
          | _ -> None)
        items
    in
    let resolve_macro span (name : string) : Ast.fun_def =
      match List.assoc_opt name macros with
      | Some macro -> macro
      | None ->
          let dotted = String.split_on_char '.' name in
          if List.length dotted >= 2 then
            let mpath = List.rev (List.tl (List.rev dotted)) in
            let mname = List.nth dotted (List.length dotted - 1) in
            match List.assoc_opt (mpath, mname) extra_macros with
            | Some macro -> macro
            | None ->
                error span "E4300"
                  (Printf.sprintf
                     "unknown macro `@%s` — the module `%s` declares no `// \
                      #macro` def by this name"
                     name (String.concat "." mpath))
          else
            error span "E4300"
              (if List.mem name plain_def_names then
                 Printf.sprintf
                   "`@%s` names a def that is not a macro — macros \
                    are                     declared with `// #macro`"
                   name
               else
                 Printf.sprintf
                   "unknown macro `@%s` — no `// #macro` def by this name in \
                    this module and no module path it names"
                   name)
    in
    let expanded =
      List.concat
        (List.map
           (fun item ->
             match item.Ast.directives with
             | [] -> [ item ]
             | directives ->
                 let has_application =
                   List.exists
                     (fun d ->
                       match d.Ast.directive_desc with
                       | Ast.Apply_macro _ -> true
                       | Ast.Role_macro -> false)
                     directives
                 in
                 if is_macro_def item then begin
                   if has_application then
                     error item.Ast.item_span "E4310"
                       "a macro def takes no applications — macros do not \
                        decorate macros";
                   (* the macro def itself: nothing to expand, erased below *)
                   [ item ]
                 end
                 else
                   (* every directive on a non-macro item is an application:
                      a role line would have made it a macro *)
                   let tree =
                     List.fold_left
                       (fun tree directive ->
                         match directive.Ast.directive_desc with
                         | Ast.Apply_macro (name, arg_exprs) ->
                             let macro =
                               resolve_macro directive.Ast.directive_span name
                             in
                             run_macro_body ~macro ~input:tree arg_exprs
                         | Ast.Role_macro -> assert false)
                       (Sx_item item) (List.rev directives)
                     (* nearest first: the line closest to the declaration
                          applies first, exactly the order the parser kept *)
                   in
                   let last = List.hd (List.rev directives) in
                   splice_of last.Ast.directive_span tree)
           items)
    in
    List.filter (fun item -> not (is_macro_def item)) expanded
  end

(* Restricted-profile schema errors: the manifest reader maps them onto the
   E51xx codes. A field defined twice, and a value that is not literal data
   (the manifest is data, not program logic). *)
exception Duplicate_field of string
exception Impure_field of string

(* A manifest block's shape: a deps entry names its package with a string
   literal, a package field's name is a bare identifier, and the block
   holds nothing else — a statement that is not a field assignment is
   refused by name. *)
type manifest_shape =
  | Dep_key_empty
  | Dep_key_not_string
  | Field_name_not_ident
  | Dep_entry_expected
  | Stmt_not_field of string

exception Manifest_shape_error of manifest_shape * Emo_support.Span.t

(* The item walk a script's run and a module's load share: items run in
   file order, and a bare top-level `return` — the early exit the checker
   admits — ends the run of the remaining statements. The defs and
   imports after it still register, the way every compiled target lowers
   the module's functions whole while its pinit ends early. *)
let run_items_until_return ?(module_path = []) (env : env)
    (items : Ast.item list) : unit =
  let rec go = function
    | [] -> ()
    | item :: rest ->
        let stopped =
          match item.Ast.item_desc with
          | Ast.Item_stmt _ -> (
              try
                eval_item ~module_path env item;
                false
              with Return_signal Void -> true)
          | _ ->
              eval_item ~module_path env item;
              false
        in
        if stopped then
          List.iter
            (fun item ->
              match item.Ast.item_desc with
              | Ast.Item_stmt _ -> ()
              | _ -> eval_item ~module_path env item)
            rest
        else go rest
  in
  go items

(* Evaluates pre-parsed items hermetically: an empty environment (no I/O
   builtins in scope), a step budget, and `package`/`deps` blocks whose
   bindings are collected into a dependency table instead of the scope.
   Returns the resulting environment and the collected (dep, value) pairs. *)
(* Runs one top-level item through its staged code: statement items
   compile once per item (the cache keys on the item itself); a
   declaration item delegates to [eval_item], which only runs once
   anyway. The top-level binders each item defines extend [top_scope],
   matching the persistent top frame the items run in. *)
let run_item (env : env) (item : Ast.item) : unit =
  let code =
    match Item_tbl.find_opt item_cache item with
    | Some c -> c
    | None ->
        let code =
          match item.Ast.item_desc with
          | Ast.Item_stmt s ->
              let run = compile_stmt 0 !top_scope ~tail:false s in
              fun env -> run_top_statement s (fun () -> run env)
          | _ -> fun env -> eval_item env item
        in
        top_scope := item_binders item @ !top_scope;
        Item_tbl.replace item_cache item code;
        code
  in
  code env

let run_restricted ~(budget : int) ~(file : string) (items : Ast.item list) :
    env * (string * string) list =
  step_budget := Some budget;
  step_count := 0;
  let env = { frame = Frame_tbl.create 8; parent = None } in
  let deps : (string * string) list ref = ref [] in
  let is_literal (e : Ast.expr) =
    let rec go (e : Ast.expr) =
      match e.Ast.desc with
      | Ast.String _ | Ast.Float _ | Ast.Bool _ | Ast.Char _ -> true
      | Ast.Array_literal es -> List.for_all go es
      | _ -> false
    in
    go e
  in
  let field_target (s : Ast.stmt) =
    match s.Ast.stmt_desc with
    | Ast.Binding
        {
          pattern = { Ast.pattern_desc = Ast.Pattern_binding name; _ };
          init;
          _;
        } ->
        Some (name, init)
    | Ast.Assign { target = { Ast.desc = Ast.Ident name; _ }; value } ->
        Some (name, value)
    | _ -> None
  in
  let define_field target name (init : Ast.expr) =
    if Frame_tbl.mem target.frame name then raise (Duplicate_field name);
    if not (is_literal init) then raise (Impure_field name);
    count_step ();
    define target name ~mutable_:false (eval_expr env init)
  in
  let add_dep name (init : Ast.expr) =
    if List.mem_assoc name !deps then raise (Duplicate_field name);
    match init.Ast.desc with
    | Ast.String s -> deps := !deps @ [ (name, s) ]
    | _ -> raise (Impure_field name)
  in
  (* A deps entry names its package with a string literal, as `import` does.
     Anything else in the block is a mistake the reader must be told about. *)
  let dep_entry (s : Ast.stmt) =
    match s.Ast.stmt_desc with
    | Ast.Assign { target = { Ast.desc = Ast.String ""; _ }; _ } ->
        raise (Manifest_shape_error (Dep_key_empty, s.Ast.stmt_span))
    | Ast.Assign { target = { Ast.desc = Ast.String name; _ }; value } ->
        (name, value)
    | Ast.Assign _ | Ast.Binding _ ->
        raise (Manifest_shape_error (Dep_key_not_string, s.Ast.stmt_span))
    | _ -> raise (Manifest_shape_error (Dep_entry_expected, s.Ast.stmt_span))
  in
  let stmt_name (s : Ast.stmt) =
    match s.Ast.stmt_desc with
    | Ast.Expr_stmt { desc = Ast.Call _; _ } -> "a call"
    | Ast.Expr_stmt _ -> "an expression statement"
    | Ast.Binding _ -> "a binding whose target is not a plain name"
    | Ast.Assign _ -> "an assignment whose target is not a plain name"
    | Ast.Return _ -> "a `return`"
    | Ast.Raise _ -> "a `raise`"
    | Ast.If _ -> "an `if`"
    | Ast.While _ -> "a `while`"
    | Ast.For _ -> "a `for`"
    | Ast.Break -> "a `break`"
    | Ast.Continue -> "a `continue`"
    | Ast.Case _ -> "a `case`"
    | Ast.Receive _ -> "a `receive`"
    | Ast.Send _ -> "a `send`"
  in
  let handle_stmt (s : Ast.stmt) =
    match s.Ast.stmt_desc with
    | Ast.Assign { target = { Ast.desc = Ast.String _; _ }; _ } ->
        raise (Manifest_shape_error (Field_name_not_ident, s.Ast.stmt_span))
    | _ -> (
        match field_target s with
        | Some (name, init) -> define_field env name init
        | None ->
            raise
              (Manifest_shape_error
                 (Stmt_not_field (stmt_name s), s.Ast.stmt_span)))
  in
  let rec handle_block name body =
    if name = "deps" then
      List.iter
        (fun s ->
          let name, init = dep_entry s in
          add_dep name init)
        body
    else
      (* A package block defines its fields; a nested `deps { ... }` block is
         collected in source order. *)
      List.iter
        (fun s ->
          match s.Ast.stmt_desc with
          | Ast.Expr_stmt
              {
                desc = Ast.Call ({ Ast.desc = Ast.Ident "deps"; _ }, block_args);
                _;
              } -> (
              match block_args with
              | [
               {
                 Ast.arg_value = { Ast.desc = Ast.Arrow_block (_, inner); _ };
                 _;
               };
              ] ->
                  handle_block "deps" inner
              | _ -> handle_stmt s)
          | _ -> handle_stmt s)
        body
  in
  let flatten item =
    let eval_plain () = run_item env item in
    match item.Ast.item_desc with
    | Ast.Item_stmt
        {
          stmt_desc = Ast.Expr_stmt { desc = Ast.Call (callee, block_args); _ };
          _;
        } -> (
        match (callee.Ast.desc, block_args) with
        | ( Ast.Ident (("package" | "deps") as name),
            [
              { Ast.arg_value = { Ast.desc = Ast.Arrow_block (_, body); _ }; _ };
            ] ) ->
            handle_block name body
        | _ -> eval_plain ())
    | _ -> eval_plain ()
  in
  (try List.iter flatten items
   with e ->
     step_budget := None;
     raise e);
  step_budget := None;
  (env, !deps)

let run_items items =
  reset_program_registries ();
  call_trace := [];
  let env = global_env () in
  (* Unscheduled runs refuse the process operations with E3009. *)
  try run_without_scheduler (fun () -> run_items_until_return env items)
  with Emo_raise (v, span, trace) ->
    raise (Error (uncaught_diagnostic (v, span, trace)))

(* Bridge compiled code into each population's surface: the same argument
   shapes and runtime errors as interpreted calls. *)
let native_span =
  Emo_support.Span.make ~file:"<native>" ~line:1 ~col:1 ~start:0 ~stop:0

let call_builtin (name : string) (args : value list) : value =
  apply_builtin native_span name args

let call_runtime_impl (name : string) (args : value list) : value =
  apply_runtime_impl native_span name args

(* Sets a field on a compiled object inside the init window: replaces in
   place, or appends in first-assignment order. *)
let obj_set_field (o : obj_handle) (name : string) (v : value) : unit =
  if List.mem_assoc name o.ofields then
    o.ofields <-
      List.map
        (fun (n, old) -> if String.equal n name then (n, v) else (n, old))
        o.ofields
  else o.ofields <- o.ofields @ [ (name, v) ]

let new_obj (name : string)
    (methods : (string, int * (value list -> value)) Hashtbl.t) : obj_handle =
  { ocname = name; ofields = []; omethods = methods }

(* ---- Synchronous net operations for the compiled backend ----

   Each performs its effect and hands back the final (R.ok, ...) /
   (R.error, ...) tuple the driver built; they only run under the
   scheduler, exactly like the interpreted paths. *)

let read_line_sync (c : conn) : value =
  Effect.perform (Net_read_line (c, Emo_support.Span.zero))

let read_exactly_sync (c : conn) (n : int) : value =
  Effect.perform (Net_read_exactly (c, n, Emo_support.Span.zero))

let read_all_sync (c : conn) : value =
  Effect.perform (Net_read_all (c, Emo_support.Span.zero))

let write_sync (c : conn) (data : string) : value =
  Effect.perform (Net_write (c, data, Emo_support.Span.zero))

let close_sync (c : conn) : value =
  Effect.perform (Net_close_conn (c, Emo_support.Span.zero))

let accept_sync (l : listener) : value =
  Effect.perform (Net_accept (l, Emo_support.Span.zero))

let close_listener_sync (l : listener) : value =
  Effect.perform (Net_close_listener (l, Emo_support.Span.zero))

let udp_send_sync (u : udp) (host : string) (port : int) (data : string) : value
    =
  Effect.perform (Net_udp_send_to (u, host, port, data, Emo_support.Span.zero))

let udp_recv_sync (u : udp) : value =
  Effect.perform (Net_udp_recv_from (u, Emo_support.Span.zero))

let udp_close_sync (u : udp) : value =
  Effect.perform (Net_udp_close (u, Emo_support.Span.zero))

let net_resolve_sync (host : string) : value =
  Effect.perform (Net_resolve (host, Emo_support.Span.zero))

let net_connect_sync (host : string) (port : int) (timeout : float) : value =
  Effect.perform (Net_connect (host, port, timeout, Emo_support.Span.zero))

let net_listen_sync (host : string) (port : int) : value =
  Effect.perform (Net_listen (host, port, Emo_support.Span.zero))

(* Runs a whole file: declarations register, statements execute in order.
   Macro applications expand first — the expansion prechecks the file
   (a lone-file check), so a macro body typechecks before it ever runs. *)
let run_program ~file ~source =
  let items =
    expand_macros
      ~precheck:(fun items ->
        match Emo_check.check_macro_domain ~modules:[] ~current:[] items with
        | [] -> ()
        | first :: _ -> raise (Emo_lexer.Error first))
      (Emo_parser.parse_program ~file ~source)
  in
  run_items items
