module Ast = Emo_ast

(* The mid-level IR: modules of named functions over typed values, with
   tagged-dynamic fallbacks. Every backend lowers from this IR — never
   from the AST again.

   Types are the checker's own [Emo_check.t]: every expression carries the
   type step 09 gave it, and [Unknown] marks the dynamic regions. A
   function whose parameters, result, and body are entirely native
   ([fspecializable]) is Stage B's specialization target; everything else
   keeps dynamic semantics at its Unknown regions. *)

(* The shallow runtime argument check the interpreter runs in
   `param_refuses`: a builtin kind by name, or a tuple's arity. [pc_kind]
   is "" for a tuple check with [pc_arity] the expected length; otherwise
   [pc_arity] is -1. *)
type param_check = {
  pc_name : string;
  pc_expected : string;
  pc_kind : string;
  pc_arity : int;
}

let param_kind_names =
  [
    "Int64";
    "Float64";
    "Bool";
    "String";
    "Char";
    "Byte";
    "Pid";
    "Bytes";
    "Array";
    "List";
    "Map";
    "Box";
    "Atomic";
    "ArrayBuilder";
    "TcpConn";
    "TcpListener";
    "UdpSocket";
  ]

let param_kind_code kind =
  let rec go i = function
    | [] -> -1
    | k :: _ when String.equal k kind -> i
    | _ :: rest -> go (i + 1) rest
  in
  go 0 param_kind_names

let param_check_of_param (p : Ast.param) : param_check option =
  let a = p.Ast.param_type in
  match a.Ast.type_desc with
  | Ast.Named_type n when List.mem n param_kind_names ->
      Some
        {
          pc_name = p.Ast.param_name;
          pc_expected = Ast.type_spelling a;
          pc_kind = n;
          pc_arity = -1;
        }
  | Ast.Applied_type (n, _) when List.mem n param_kind_names ->
      Some
        {
          pc_name = p.Ast.param_name;
          pc_expected = Ast.type_spelling a;
          pc_kind = n;
          pc_arity = -1;
        }
  | Ast.Tuple_type ts ->
      Some
        {
          pc_name = p.Ast.param_name;
          pc_expected = Ast.type_spelling a;
          pc_kind = "";
          pc_arity = List.length ts;
        }
  | _ -> None

let param_checks_of_params (ps : Ast.param list) : param_check list =
  List.filter_map param_check_of_param ps

type expr = { ety : Emo_check.t; desc : expr_desc }

and expr_desc =
  | Check_arg of { arg : expr; spec : param_check }
  | Const of Emo_ast.literal
  | Void_value (* the Void value: a bare `return`, a Void fall-off *)
  | Type_ref of string (* a type name in value position: `is` targets *)
  | Var of string (* a local binding, or `self` *)
  | Global of string (* a mangled program-wide def *)
  | Tuple of expr list
  | Array_lit of expr list
  | Map_lit of expr list (* (key, value) tuple pairs, in insertion order *)
  | Make_enum of { enum_name : string; member : string }
  | Interpolate of expr list
  | Unary of Emo_ast.unop * expr
  | Binary of Emo_ast.binop * expr * expr
  | Cond of { c : expr; t : expr; e : expr } (* the one-line if expression *)
  | Index of expr * expr
  | Field_read of { obj : expr; name : string }
  | Call of { func : string; args : expr list } (* resolved static call *)
  | Call_value of { f : expr; args : expr list } (* first-struct blocks *)
  | Method of { self_ : expr; name : string; args : expr list }
  | Builtin of { name : string; args : expr list }
  | Runtime_impl of { name : string; args : expr list }
  | Box_new of expr
  | Atomic_new of expr (* Atomic.new(v) — the synchronized cell *)
  | Global_var of string (* a module-level `var`, read *)
  | Bytes_new of expr (* Bytes.new(n) — a zero-filled byte buffer *)
  | List_new of expr (* List.new(array) — a fresh deque over the elements *)
  | Builder_new (* ArrayBuilder.new() — a fresh empty growable array builder *)
  | Make_exception of { message : expr; data : expr option }
  | Do_spawn of { func : string; args : expr list }
  | Spawn_value of { f : expr; args : expr list }
  | Closure of { cparams : (string * Emo_check.t) list; cbody : stmt list }

and stmt =
  | Check_params of param_check list
  | Effect of expr (* an expression run for its effect *)
  | Let of { mutable_ : bool; name : string; init : expr }
  | Assign_var of { name : string; value : expr } (* a `var`, in scope *)
  | Set_global_var of { name : string; value : expr } (* a module-level `var` *)
  | Set_field of { self_ : expr; name : string; value : expr }
  | Assign_index of { target : expr; index : expr; value : expr }
  (* `arr[i] = v` — the array mutates in place, the binding never
     rebinds; a `const`-bound array's elements stay assignable *)
  | If of { cond : expr; then_ : stmt list; else_ : stmt list }
  | While of { cond : expr; body : stmt list }
  | For of {
      init : stmt; (* the header `var` — scoped to the loop *)
      cond : expr;
      post : stmt; (* the header assignment — the loop's one update step *)
      body : stmt list;
    }
  | Break
  | Continue
  | Case of {
      scrutinee : expr;
      branches : branch list;
      binding_msg : string option;
          (* Some when the case is a desugared binding pattern: the message
           naming the initializer whose value did not match the pattern. *)
    }
  | Receive of { branches : branch list }
  | Send of { target : expr; message : expr }
  | Raise of expr
  | Return_stmt of expr

and branch = {
  pattern : Emo_ast.pattern;
  guard : expr option;
  body : stmt list;
}

type func = {
  fname : string; (* mangled, program-unique *)
  fmodule : string list;
  fparams : (string * Emo_check.t) list;
  fchecks : param_check list;
      (* shallow bind-time argument checks, in [fparams] order, not
         counting a leading self — backends run them at entry without
         the IR's [fbody] statement list carrying a synthetic head *)
  fresult : Emo_check.t;
  fbody : stmt list;
  fspecializable : bool; (* Stage B: every value in the body is native *)
  fforeign : string option; (* the C symbol for `foreign def` bindings *)
}

type struct_ = {
  cname : string; (* mangled *)
  cdisplay : string; (* the source name *)
  cinit : func option; (* constructs the object; [self] is its first param *)
  cmethods : func list; (* [self] is each method's first param *)
}

type program = {
  pfuncs : func list;
  pstructs : struct_ list;
  pclasses : struct_ list;
  pinterfaces : (string * (string * int) list) list;
      (* interface name → method name/arity, for the runtime's is() *)
  piface_sigs :
    (string * (string * (string * Emo_check.t) list * Emo_check.t) list) list;
      (* interface name → full method signatures — param names and types
         plus the return type — for the c target's callback trampolines
         (CHECK.md, 2026-10-11) *)
  pinit : stmt list; (* the entry module's top-level statements *)
  pglobals : (string * expr) list; (* module-level `var` ref cells *)
  pconsts : string list;
      (* mangled names of the const thunks — module-level `const`
         bindings and `emo` group consts, in every module. Their value
         must initialize exactly once per program run (the
         interpreter's rule), so a backend memoizes the first call's
         result instead of re-running the initializer per read. *)
  pentry : string list; (* the entry module's path *)
}

let check_params_stmt (specs : param_check list) (body : stmt list) : stmt list
    =
  match specs with [] -> body | _ -> Check_params specs :: body

let wrap_check_arg (spec : param_check option) (e : expr) : expr =
  match (spec, e.ety) with
  | Some spec, Emo_check.Unknown ->
      { ety = Emo_check.Unknown; desc = Check_arg { arg = e; spec } }
  | _ -> e

(* Raised when the lowerer meets something the checker admitted but the
   IR does not model. *)
exception Lower_error of string

(* ---- Mangling: module path × name → one program-unique identifier. ---- *)

(* A module's file name may carry a hyphen (`instance-fixture`), which no
   backend identifier can; module-path components go through this. *)
let sanitize_component (s : string) : string =
  String.map (fun c -> if c = '-' then '_' else c) s

let mangle (module_path : string list) (name : string) : string =
  String.concat "__" (List.map sanitize_component module_path @ [ name ])

(* Predicate methods end in `?`, which backend identifiers cannot
   carry; the mangled function name normalizes it. *)
let sanitize_ident (name : string) : string =
  if String.contains name '?' then
    String.concat "_q" (String.split_on_char '?' name)
  else name

(* ---- The lowering ---- *)

type module_input = {
  mpath : string list;
  mitems : Emo_ast.item list;
  mtypes : (string * int * int, Emo_check.t) Hashtbl.t;
      (* span start/stop → checked type *)
}

(* One program-wide symbol: a def, a struct, or an enum. *)
type symbol =
  | S_func of { mangled : string; params : string list }
  | S_struct of { mangled : string; params : string list } (* init's params *)
  | S_class of { mangled : string; params : string list } (* init's params *)
  | S_interface (* a declared interface, a type reference *)
  | S_global of { gname : string } (* a module-level `var` *)
  | S_enum
  | S_const of { mangled : string }
(* a const binding's zero-arg memoized thunk: reading the name is
         the thunk's own call, so a surface call of it (`f()`, `f(x)`) is
         the dynamic one — the read/call distinction a plain S_func
         cannot carry *)

type env = {
  symbols : (string list * string, symbol) Hashtbl.t; (* module path × name *)
  current : string list;
  mutable locals : string list; (* innermost first *)
  types : (string * int * int, Emo_check.t) Hashtbl.t;
  module_paths : string list list; (* every module in the program *)
  packages : string list list;
      (* the short-name prefix of every fetched package *)
  mutable aliases : (string * string list) list;
      (* `const order = shop.order` — a name bound to a module path *)
  lifted : func list ref;
      (* shared by every environment of one lowering: the defs that `do` on a
         method call and Array map/select/reduce lift into, collected until
         the program assembles *)
  def_checks : (string, param_check option list) Hashtbl.t;
  method_checks :
    (string * string, string list * param_check option list) Hashtbl.t;
  iface_checks :
    (string * string, string list * param_check option list) Hashtbl.t;
}

(* The language's own built-ins: bare names, no declaration and no import,
   registered in every frame. *)
let is_builtin = function
  | "println" | "printf" | "self_pid" | "halt" | "fence" | "expect_equal"
  | "expect_true" | "expect_false" | "expect_fail" | "peek8" | "poke8"
  | "peek64" | "poke64" | "peek32" | "poke32" | "device_wait" | "device_wake"
  | "ecall" | "user_spawn" | "user_replace" | "gate_reply" | "gate_post"
  | "gate_reply_waiting" | "pid_num" | "pid_at" | "sfence" | "fork_self"
  (* the GC heap's doors (docs/gc-heap.md): the admitting targets
     lower their calls through the IR, the refusing ones never reach
     the lowering — the checker's E4032 is upstream *)
  | "heap_new" | "heap_load" | "heap_store" | "heap_carve" | "heap_release"
  | "heap_rebind" | "heap_slide" | "heap_float_bits" | "heap_bits_float"
  | "struct_get" | "struct_set" | "array_len" | "array_get" | "array_set"
  | "block_kind" | "block_size" | "float_array_get" | "float_array_set"
  | "ref_new" | "ref_read" | "ref_write" | "ref_roots" | "heap_blocks"
  | "heap_words" ->
      true
  | _ -> false

(* The runtime's implementations of the standard library: one prefix per
   package, the name that package's own Emo source calls underneath. Never
   an API — nothing in the AST records which package a bare name belongs
   to, so the prefix is the whole of the association. *)
(* The time package's clock and timing doors: the wall clock, the
   monotonic clock, and the sleep park. *)
let is_time_impl name = String.length name >= 5 && String.sub name 0 5 = "time_"

let is_runtime_impl = function
  | name ->
      (String.length name >= 4 && String.sub name 0 4 = "net_")
      || (String.length name >= 5 && String.sub name 0 5 = "file_")
      || (String.length name >= 3 && String.sub name 0 3 = "os_")
      || (String.length name >= 5 && String.sub name 0 5 = "rand_")
      || (String.length name >= 7 && String.sub name 0 7 = "canvas_")
      || is_time_impl name

(* The checker's type of an expression as the IR reads it — erasure. A
   struct instance keeps its name and drops its type arguments: they are
   what the checker checks a use against, and no backend reads them. A type
   parameter stands for a type only the struct's own code is checked
   against, so it is the dynamic value it is at run time. An element type
   follows the same rule inside its container. *)
let rec erase_type (t : Emo_check.t) : Emo_check.t =
  match t with
  | Emo_check.AnyType | Emo_check.BlockType | Emo_check.TypedBlockType _ ->
      Emo_check.Unknown
  | Emo_check.StructType (c, _) -> Emo_check.StructType (c, [])
  | Emo_check.ClassType (c, _) -> Emo_check.ClassType (c, [])
  | Emo_check.OptionalType _ | Emo_check.PNone -> Emo_check.Unknown
  | Emo_check.TypeParam _ -> Emo_check.Unknown
  | Emo_check.ArrayType e -> Emo_check.ArrayType (erase_type e)
  | Emo_check.MapType (k, v) -> Emo_check.MapType (erase_type k, erase_type v)
  | Emo_check.TupleType ts -> Emo_check.TupleType (List.map erase_type ts)
  | Emo_check.BoxType e -> Emo_check.BoxType (erase_type e)
  | Emo_check.AtomicType e -> Emo_check.AtomicType (erase_type e)
  | Emo_check.ListType e -> Emo_check.ListType (erase_type e)
  | Emo_check.BuilderType e -> Emo_check.BuilderType (erase_type e)
  | Emo_check.FuncType (ps, r) ->
      Emo_check.FuncType
        (List.map (fun (n, p) -> (n, erase_type p)) ps, erase_type r)
  | other -> other

let raw_type_of env (span : Emo_support.Span.t) : Emo_check.t =
  match
    Hashtbl.find_opt env.types
      ( span.Emo_support.Span.file,
        span.Emo_support.Span.start,
        span.Emo_support.Span.stop )
  with
  | Some t -> t
  | None -> Emo_check.Unknown

let type_of env (span : Emo_support.Span.t) : Emo_check.t =
  erase_type (raw_type_of env span)

let rec mk env span desc : expr = { ety = type_of env span; desc }

and lookup_symbol env (path : string list) (name : string) : symbol option =
  Hashtbl.find_opt env.symbols (path, name)

(* The dotted chain of an expression that addresses a module member, if
   any: [shop.order.total] → (["shop"; "order"], "total"). *)
and dotted_path (e : Ast.expr) : (string list * string) option =
  let rec go e =
    match e.Ast.desc with
    | Ast.Ident name -> Some ([ name ], true)
    | Ast.Type_ident name -> Some ([ name ], true)
    | Ast.Member (inner, name) -> (
        match go inner with
        | Some (path, _plain) -> Some (path @ [ name ], false)
        | None -> None)
    | _ -> None
  in
  match go e with
  | Some (path, false) ->
      let module_path = List.rev (List.tl (List.rev path)) in
      let name = List.hd (List.rev path) in
      if module_path = [] then None else Some (module_path, name)
  | _ -> None

(* The full segment chain of a dotted expression: [shop.order.total] →
   ["shop"; "order"; "total"]. *)
and full_chain (e : Ast.expr) : string list option =
  let rec go e =
    match e.Ast.desc with
    | Ast.Ident name -> Some [ name ]
    | Ast.Type_ident name -> Some [ name ]
    | Ast.Member (inner, name) ->
        Option.map (fun path -> path @ [ name ]) (go inner)
    | _ -> None
  in
  go e

(* ---- Type references ---- *)
(* A type reference written at a use site: the last dotted segment names
   the type, every segment before it a module (bare means the current
   module). Resolves to (declaring module path, qualified display name,
   symbol). *)
and resolve_type_ref env (ref_ : string) :
    (string list * string * symbol) option =
  let mod_path, name =
    match List.rev (String.split_on_char '.' ref_) with
    | name :: rev_mod -> (List.rev rev_mod, name)
    | [] -> ([], ref_)
  in
  let abs =
    if mod_path = [] then env.current
    else relativize env (substitute_alias env mod_path)
  in
  match Hashtbl.find_opt env.symbols (abs, name) with
  | Some (S_struct _ as s) -> Some (abs, qualify_name abs name, s)
  | Some (S_class _ as s) -> Some (abs, qualify_name abs name, s)
  | Some (S_enum as s) -> Some (abs, qualify_name abs name, s)
  | Some (S_interface as s) -> Some (abs, qualify_name abs name, s)
  | _ -> (
      (* The built-in `R` enum (seeded with no module) and `Exception`
         keep their bare names. *)
      match Hashtbl.find_opt env.symbols ([], name) with
      | Some (S_enum as s) -> Some ([], name, s)
      | _ -> if name = "Exception" then Some ([], name, S_interface) else None)

and qualify_name (abs : string list) (name : string) : string =
  String.concat "." (abs @ [ name ])

(* The qualified display name a type reference resolves to; the written
   reference when nothing declares it. *)
and type_display env (ref_ : string) : string =
  match resolve_type_ref env ref_ with Some (_, q, _) -> q | None -> ref_

(* The struct a `.new` receiver names, bare or module-qualified. *)
and resolve_struct env (recv : Ast.expr) : (string * string list) option =
  match full_chain recv with
  | Some chain -> (
      let name = List.hd (List.rev chain) in
      match resolve_type_ref env (String.concat "." chain) with
      | Some (abs, _, _) -> (
          match Hashtbl.find_opt env.symbols (abs, name) with
          | Some (S_struct { mangled; params })
          | Some (S_class { mangled; params }) ->
              Some (mangled, params)
          | _ -> None)
      | None -> None)
  | None -> None

(* Substitutes a leading module alias: [order.total] with [order ↔
   shop.order] becomes (["shop"; "order"], "total"). *)
and is_module_path env (path : string list) : bool =
  List.exists (fun m -> m = path) env.module_paths

and substitute_alias env (path : string list) : string list =
  match path with
  | head :: rest -> (
      match List.assoc_opt head env.aliases with
      | Some target -> target @ rest
      | None -> path)
  | [] -> []

(* A reference inside a package is written against the package root
   (`internal.float` in `json.emo`), so resolve it under the current
   package's prefix when the prefixed path is a known module. An already
   absolute path is left alone. *)
and relativize_in ~(current : string list) ~(packages : string list list)
    ~(module_paths : string list list) (path : string list) : string list =
  let rec pkg_of = function
    | [] -> []
    | pkg :: rest ->
        if
          List.length pkg <= List.length current
          && List.take (List.length pkg) current = pkg
        then pkg
        else pkg_of rest
  in
  match pkg_of packages with
  | [] -> path
  | pkg ->
      (* Prefix, not exact: the relative path may name a directory module
         (`internal`) whose defs live one segment deeper. *)
      let prefixed = pkg @ path in
      if
        List.exists
          (fun m ->
            List.length prefixed <= List.length m
            && List.take (List.length prefixed) m = prefixed)
          module_paths
      then prefixed
      else path

and relativize env (path : string list) : string list =
  relativize_in ~current:env.current ~packages:env.packages
    ~module_paths:env.module_paths path

(* Reorders named/positional arguments into the callee's parameter order —
   positionals fill the first free slots left to right, named arguments
   address their parameters (the evaluator's [bind_params] rule). The
   checker has already validated arity and names. *)
and order_args env params args =
  let named =
    List.filter_map
      (fun { Ast.arg_name; arg_value } ->
        match arg_name with Some n -> Some (n, arg_value) | None -> None)
      args
  in
  let positional = Queue.create () in
  List.iter
    (fun { Ast.arg_name; arg_value } ->
      match arg_name with
      | None -> Queue.push arg_value positional
      | Some _ -> ())
    args;
  List.map
    (fun param ->
      match List.assoc_opt param named with
      | Some arg -> lower_expr env arg
      | None ->
          if Queue.is_empty positional then
            failwith
              (Printf.sprintf
                 "order_args: no positional for parameter `%s` (params: %s)"
                 param
                 (String.concat ", " params));
          lower_expr env (Queue.pop positional))
    params

and lower_expr env (e : Ast.expr) : expr =
  let expr desc = mk env e.Ast.span desc in
  match e.Ast.desc with
  | Ast.Int64 n -> expr (Const (L_int n))
  | Ast.Byte n -> expr (Const (L_byte n))
  | Ast.Float f -> expr (Const (L_float f))
  | Ast.Bool b -> expr (Const (L_bool b))
  | Ast.Char c -> expr (Const (L_char c))
  | Ast.String s -> expr (Const (L_string s))
  | Ast.Interpolated parts ->
      expr
        (Interpolate
           (List.map
              (function
                | Ast.Literal_text s ->
                    { ety = Emo_check.String; desc = Const (L_string s) }
                | Ast.Part_expr part -> lower_expr env part)
              parts))
  | Ast.Ident name -> (
      if List.mem name env.locals then expr (Var name)
      else
        match lookup_symbol env env.current name with
        | Some (S_const { mangled }) ->
            (* A const binding's memoized thunk: reading the name is the
               thunk's call, and the read keeps the checker's type for
               this span — a const thunk's result is the binding's type,
               and a field read off a const (or a read inside another
               const's initializer) needs it to know the struct. *)
            expr (Call { func = mangled; args = [] })
        | Some (S_func { mangled; _ })
        | Some (S_struct { mangled; _ })
        | Some (S_class { mangled; _ }) ->
            expr (Global mangled)
        | Some (S_global { gname }) -> expr (Global_var gname)
        | Some S_interface ->
            { ety = Emo_check.Unknown; desc = Type_ref (type_display env name) }
        | Some S_enum ->
            let q = type_display env name in
            { ety = Emo_check.EnumType q; desc = Type_ref q }
        | None when is_builtin name -> expr (Builtin { name; args = [] })
        | None -> { ety = Emo_check.Unknown; desc = Type_ref name })
  | Ast.Type_ident name ->
      { ety = type_of env e.Ast.span; desc = Type_ref (type_display env name) }
  | Ast.Self -> expr (Var "self")
  | Ast.Member ({ Ast.desc = Ast.Ident "emo"; _ }, name)
    when is_runtime_impl name && not (List.mem "emo" env.locals) ->
      (* A runtime door read as a value: the call lowering's zero-argument
         shape, the same one the bare implementation name used to take. *)
      expr (Runtime_impl { name; args = [] })
  | Ast.Member (inner, name) -> (
      (* An enum member read through a receiver the checker already types
         as the enum — a bound type value like `const sym = pkg.Symbol`
         reading `sym.btc` — lowers to the enum construction it names. *)
      match type_of env inner.Ast.span with
      | Emo_check.EnumType q ->
          expr (Make_enum { enum_name = q; member = name })
      | _ -> (
          (* A dotted path: a module member (def, struct, enum member), or a
             field read on a value — the symbol table tells them apart. The
             lookup key is (everything before the member, the member): the
             prefix is a module path for defs and structs, and the type's own
             name for enum members. *)
          match dotted_path e with
          | None ->
              {
                ety = type_of env e.Ast.span;
                desc = Field_read { obj = lower_expr env inner; name };
              }
          | Some (path, member) -> (
              (* A def, struct, or enum member: (module path, member name).
                 An enum member's enum is the path before the member —
                 `Color.red`, or `pkg.Color.red`. *)
              let path = relativize env path in
              match Hashtbl.find_opt env.symbols (path, member) with
              | Some (S_const { mangled }) ->
                  (* A const binding's memoized thunk: reading the name
                     evaluates it. *)
                  expr (Call { func = mangled; args = [] })
              | Some (S_func { mangled; _ }) -> expr (Global mangled)
              | Some (S_global { gname }) ->
                  (* A module-level `var` read through its module: the same
                     live cell the owning module's unqualified read lowers
                     to, so every target answers the current value (the
                     interpreter's rule) instead of the inert module value
                     the fallback Field_read produced. *)
                  expr (Global_var gname)
              | Some (S_struct _) | Some (S_class _) ->
                  (* A struct or class in value position — an `is()` target. *)
                  expr (Type_ref (qualify_name path member))
              | Some S_interface ->
                  (* An interface in value position — the shape test's
                     target, the same word the bare name lowers to. *)
                  expr (Type_ref (qualify_name path member))
              | Some S_enum ->
                  (* An enum type in value position — a bound type value,
                     the same word the bare name lowers to. *)
                  expr (Type_ref (qualify_name path member))
              | _ -> (
                  match resolve_type_ref env (String.concat "." path) with
                  | Some (_, q, S_enum) ->
                      expr (Make_enum { enum_name = q; member })
                  | _ ->
                      {
                        ety = type_of env e.Ast.span;
                        desc = Field_read { obj = lower_expr env inner; name };
                      }))))
  | Ast.Index (base, index) -> (
      match type_of env base.Ast.span with
      | Emo_check.InterfaceType _ | Emo_check.StructType _ ->
          let self_ir = lower_expr env base in
          let arg_irs = [ lower_expr env index ] in
          expr (Method { self_ = self_ir; name = "at"; args = arg_irs })
      | _ -> expr (Index (lower_expr env base, lower_expr env index)))
  | Ast.Call (callee, args) -> lower_call env e.Ast.span callee args
  | Ast.Arrow_block (params, body) ->
      {
        ety = Emo_check.Unknown;
        desc =
          Closure
            {
              cparams =
                List.map (fun p -> (p.Ast.param_name, Emo_check.Unknown)) params;
              cbody =
                check_params_stmt
                  (param_checks_of_params params)
                  (void_tails env (lower_scoped env params body));
            };
      }
  | Ast.Unary (op, x) -> expr (Unary (op, lower_expr env x))
  | Ast.Binary (op, l, r) ->
      expr (Binary (op, lower_expr env l, lower_expr env r))
  | Ast.If_expr { cond; then_expr; else_expr } ->
      expr
        (Cond
           {
             c = lower_expr env cond;
             t = lower_expr env then_expr;
             e = lower_expr env else_expr;
           })
  | Ast.Tuple es -> expr (Tuple (List.map (lower_expr env) es))
  | Ast.Array_literal es -> expr (Array_lit (List.map (lower_expr env) es))
  | Ast.Map_literal entries ->
      expr (Map_lit (List.map (lower_pair env) entries))
  | Ast.Do operand -> (
      match operand.Ast.desc with
      | Ast.Call (callee, args) -> (
          match resolve_callee env callee with
          | Some (mangled, params) ->
              expr
                (Do_spawn { func = mangled; args = order_args env params args })
          | None -> (
              match callee.Ast.desc with
              | Ast.Member (recv, name) when is_value_receiver env callee recv
                ->
                  (* A method call. It lifts into a def of its own — the
                     receiver its first parameter — so every target spawns
                     it through the one door it already has, `do work(args)`:
                     the receiver and the arguments are the spawner's, the
                     call itself is the child's. The function-value door
                     instead reads the callee as a field access, which the
                     c target refuses and the Node host resolves to no
                     method. *)
                  lift_method_spawn env e operand recv name args
              | _ ->
                  let f, arg_exprs = lower_apply env operand in
                  expr (Spawn_value { f; args = arg_exprs })))
      | _ -> raise (Lower_error "`do` lowers from a call only"))
  | Ast.Quote _ ->
      (* a quote lives only inside a macro body, and macro defs are erased
         before lowering; the arm keeps the match total *)
      raise (Lower_error "`quote` runs at compile time only")

(* One map entry lowers to a (key, value) pair. The parser's literal hands
   over the pair directly; `Map.new`'s argument is a two-element tuple the
   checker already admitted, and the lowering rebuilds it so both spellings
   share one shape. *)
and lower_pair env ((key, value) : Ast.expr * Ast.expr) : expr =
  {
    ety = Emo_check.Unknown;
    desc = Tuple [ lower_expr env key; lower_expr env value ];
  }

and lower_map_arg env (entry : Ast.expr) : expr =
  match entry.Ast.desc with
  | Ast.Tuple [ key; value ] ->
      {
        ety = Emo_check.Unknown;
        desc = Tuple [ lower_expr env key; lower_expr env value ];
      }
  | _ ->
      raise (Lower_error "`Map.new` takes (key, value) pairs of two elements")

and lower_call env span callee args =
  let lower_args () =
    List.map (fun { Ast.arg_value; _ } -> lower_expr env arg_value) args
  in
  (* A const thunk called (`f()`, `f(x)`, `mod.f()`): reading the name is
     itself the thunk's zero-arg call, so this surface call is the
     dynamic one — a direct `Call` here would answer the thunk's value
     and drop the call whole (`const f = -> …`, then `f()` at the
     program's top level or inside a def answers nothing). The shape is
     the one the zero-param-with-arguments arm in [lower_dispatch]
     states; the thunk cannot read as a plain def because the symbol
     table says S_const. *)
  if is_const_thunk env callee then
    {
      ety = type_of env span;
      desc = Call_value { f = lower_expr env callee; args = lower_args () };
    }
  else lower_dispatch env span callee args

and lower_dispatch env span callee args =
  let lower_args () =
    List.map (fun { Ast.arg_value; _ } -> lower_expr env arg_value) args
  in
  match callee.Ast.desc with
  | Ast.Member ({ Ast.desc = Ast.Ident "emo"; _ }, name)
    when is_runtime_impl name && not (List.mem "emo" env.locals) ->
      (* A runtime door: the compiler's `emo` namespace, lowered to the
         same Runtime_impl node a bare implementation name used to reach. *)
      {
        ety = type_of env span;
        desc = Runtime_impl { name; args = lower_args () };
      }
  | Ast.Ident name when is_builtin name -> (
      match resolve_callee env callee with
      | Some (mangled, params) when params = [] && args <> [] ->
          (* A zero-param symbol called with arguments is a const
             holding a callable — the same rule the general arm below
             states. *)
          {
            ety = type_of env span;
            desc =
              Call_value { f = lower_expr env callee; args = lower_args () };
          }
      | Some (mangled, params) ->
          let ordered = order_args env params args in
          let checked =
            match Hashtbl.find_opt env.def_checks mangled with
            | Some specs when List.length specs = List.length ordered ->
                List.map2 wrap_check_arg specs ordered
            | _ -> ordered
          in
          {
            ety = type_of env span;
            desc = Call { func = mangled; args = checked };
          }
      | None ->
          {
            ety = type_of env span;
            desc = Builtin { name; args = lower_args () };
          })
  | _ -> (
      match resolve_callee env callee with
      | Some (mangled, params) when params = [] && args <> [] ->
          (* A zero-param symbol called with arguments is a const
             holding a callable (`const f = -> …`, then `f(x)`): the
             callee is the value the name reads as — the entry local,
             or the memoized thunk — and the call is the dynamic one.
             A real zero-param def called with arguments is the
             checker's refusal, never the IR's shape; lowering it as
             the direct call would drop the arguments whole. *)
          {
            ety = type_of env span;
            desc =
              Call_value { f = lower_expr env callee; args = lower_args () };
          }
      | Some (mangled, params) ->
          let ordered = order_args env params args in
          let checked =
            match Hashtbl.find_opt env.def_checks mangled with
            | Some specs when List.length specs = List.length ordered ->
                List.map2 wrap_check_arg specs ordered
            | _ -> ordered
          in
          {
            ety = type_of env span;
            desc = Call { func = mangled; args = checked };
          }
      | None -> (
          match callee.Ast.desc with
          | Ast.Member (recv, name) -> (
              match recv.Ast.desc with
              | Ast.Type_ident "Box" when name = "new" -> (
                  match args with
                  | [ { Ast.arg_name = None; arg_value } ] ->
                      {
                        ety = Emo_check.Unknown;
                        desc = Box_new (lower_expr env arg_value);
                      }
                  | _ -> raise (Lower_error "`Box.new` takes one argument"))
              | Ast.Type_ident "Atomic" when name = "new" -> (
                  match args with
                  | [ { Ast.arg_name = None; arg_value } ] ->
                      {
                        ety = Emo_check.Unknown;
                        desc = Atomic_new (lower_expr env arg_value);
                      }
                  | _ -> raise (Lower_error "`Atomic.new` takes one argument"))
              | Ast.Type_ident "Bytes" when name = "new" -> (
                  match args with
                  | [ { Ast.arg_name = None; arg_value } ] ->
                      {
                        ety = Emo_check.Bytes;
                        desc = Bytes_new (lower_expr env arg_value);
                      }
                  | _ -> raise (Lower_error "`Bytes.new` takes one argument"))
              | Ast.Type_ident "List" when name = "new" -> (
                  match args with
                  | [ { Ast.arg_name = None; arg_value } ] ->
                      {
                        ety = type_of env span;
                        desc = List_new (lower_expr env arg_value);
                      }
                  | _ -> raise (Lower_error "`List.new` takes one argument"))
              | Ast.Type_ident "ArrayBuilder" when name = "new" -> (
                  match args with
                  | [] -> { ety = type_of env span; desc = Builder_new }
                  | _ ->
                      raise
                        (Lower_error "`ArrayBuilder.new` takes no arguments"))
              | Ast.Type_ident "Map" when name = "new" ->
                  {
                    ety = type_of env span;
                    desc =
                      Map_lit
                        (List.map
                           (fun { Ast.arg_value; _ } ->
                             lower_map_arg env arg_value)
                           args);
                  }
              | Ast.Type_ident "Exception" when name = "with_data" -> (
                  (* The shipped exception's data-carrying constructor;
                     the checker fixed the arity and the order. *)
                  match args with
                  | [ { Ast.arg_value = mv; _ }; { Ast.arg_value = dv; _ } ] ->
                      {
                        ety = type_of env span;
                        desc =
                          Make_exception
                            {
                              message = lower_expr env mv;
                              data = Some (lower_expr env dv);
                            };
                      }
                  | _ ->
                      raise
                        (Lower_error
                           "`Exception.with_data` takes a message and a data \
                            Map"))
              | _ when name = "new" -> (
                  (* A declared struct, bare or module-qualified. *)
                  match resolve_struct env recv with
                  | Some (mangled, params) ->
                      let ordered = order_args env params args in
                      let checked =
                        match Hashtbl.find_opt env.def_checks mangled with
                        | Some specs
                          when List.length specs = List.length ordered ->
                            List.map2 wrap_check_arg specs ordered
                        | _ -> ordered
                      in
                      {
                        ety = type_of env span;
                        desc = Call { func = mangled; args = checked };
                      }
                  | None ->
                      (* The built-in exception, or an unsupported
                         constructor: the checker admitted only these. *)
                      let args =
                        List.map
                          (fun { Ast.arg_name; arg_value } ->
                            (arg_name, arg_value))
                          args
                      in
                      {
                        ety = type_of env span;
                        desc =
                          Make_exception
                            {
                              message =
                                (match args with
                                | (Some "message", v) :: _ | (None, v) :: _ ->
                                    lower_expr env v
                                | _ ->
                                    { ety = String; desc = Const (L_string "") });
                              data =
                                (match args with
                                | [ _; (_, dv) ] -> Some (lower_expr env dv)
                                | _ -> None);
                            };
                      })
              | _ ->
                  let self_ = lower_expr env recv in
                  let lowered_args =
                    List.map
                      (fun { Ast.arg_value; _ } -> lower_expr env arg_value)
                      args
                  in
                  let match_slots (pnames, specs) =
                    let arr = Array.of_list pnames in
                    let sp_arr = Array.of_list specs in
                    let n = Array.length arr in
                    let used = Array.make n false in
                    let cursor = ref 0 in
                    List.map2
                      (fun e (a : Ast.arg) ->
                        let slot =
                          match a.Ast.arg_name with
                          | Some an ->
                              let rec find i =
                                if i >= n then -1
                                else if String.equal arr.(i) an then
                                  if used.(i) then -1 else i
                                else find (i + 1)
                              in
                              let i = find 0 in
                              if i >= 0 then used.(i) <- true;
                              i
                          | None ->
                              let rec nxt i =
                                if i >= n then -1
                                else if used.(i) then nxt (i + 1)
                                else i
                              in
                              let i = nxt !cursor in
                              if i >= 0 then begin
                                used.(i) <- true;
                                cursor := i + 1
                              end;
                              i
                        in
                        if slot >= 0 then wrap_check_arg sp_arr.(slot) e else e)
                      lowered_args args
                  in
                  let found =
                    match self_.ety with
                    | Emo_check.StructType (display, _)
                    | Emo_check.ClassType (display, _) ->
                        Hashtbl.find_opt env.method_checks (display, name)
                    | Emo_check.InterfaceType iname ->
                        Hashtbl.find_opt env.iface_checks (iname, name)
                    | _ -> None
                  in
                  let checked_args =
                    match found with
                    | Some (pnames, specs)
                      when List.length pnames = List.length specs
                           && List.length specs = List.length lowered_args ->
                        match_slots (pnames, specs)
                    | _ -> lowered_args
                  in
                  if
                    name = "call"
                    &&
                    match raw_type_of env recv.Ast.span with
                    | Emo_check.BlockType | Emo_check.TypedBlockType _ -> true
                    | _ -> false
                  then
                    {
                      ety = type_of env span;
                      desc = Call_value { f = self_; args = lowered_args };
                    }
                  else if
                    (name = "map" || name = "select" || name = "reduce"
                   || name = "join")
                    && (match self_.ety with
                      | Emo_check.ArrayType _ -> true
                      | _ -> false)
                    && List.length checked_args
                       = if name = "reduce" then 2 else 1
                  then lift_array_method env span name self_ checked_args
                  else
                    {
                      ety = type_of env span;
                      desc = Method { self_; name; args = checked_args };
                    })
          | _ ->
              {
                ety = type_of env span;
                desc =
                  Call_value
                    {
                      f = lower_expr env callee;
                      args =
                        List.map
                          (fun { Ast.arg_value; _ } -> lower_expr env arg_value)
                          args;
                    };
              }))

(* True when the callee names a const thunk: the name's read is the
   thunk's own zero-arg call, so a surface call of it is the dynamic
   one. Bare names in the current module (unless shadowed by a local)
   and module-qualified chains resolve the same way resolve_callee
   does. *)
and is_const_thunk env (callee : Ast.expr) : bool =
  match dotted_path callee with
  | Some (module_path, name) -> (
      let module_path = relativize env (substitute_alias env module_path) in
      match Hashtbl.find_opt env.symbols (module_path, name) with
      | Some (S_const _) -> true
      | _ -> false)
  | None -> (
      match callee.Ast.desc with
      | Ast.Ident name when not (List.mem name env.locals) -> (
          match lookup_symbol env env.current name with
          | Some (S_const _) -> true
          | _ -> false)
      | _ -> false)

(* A call's callee resolves when its dotted chain addresses a def or
   struct: plain names in the current module (unless shadowed by a local),
   and module-qualified chains. A const thunk resolves to nothing here —
   lower_call intercepts it first, and a spawn of one falls to the
   Spawn_value fallback, which spawns the dynamic call. *)
and resolve_callee env (callee : Ast.expr) : (string * string list) option =
  match dotted_path callee with
  | Some (module_path, name) -> (
      let module_path = relativize env (substitute_alias env module_path) in
      match Hashtbl.find_opt env.symbols (module_path, name) with
      | Some (S_func { mangled; params }) -> Some (mangled, params)
      | Some (S_struct { mangled; params }) | Some (S_class { mangled; params })
        ->
          Some (mangled, params)
      | Some S_enum
      | Some S_interface
      | Some (S_global _)
      | Some (S_const _)
      | None ->
          None)
  | None -> (
      match callee.Ast.desc with
      | Ast.Ident name when not (List.mem name env.locals) -> (
          match lookup_symbol env env.current name with
          | Some (S_func { mangled; params }) -> Some (mangled, params)
          | _ -> None)
      | _ -> None)

and lower_apply env (call : Ast.expr) : expr * expr list =
  match call.Ast.desc with
  | Ast.Call (callee, args) ->
      ( lower_expr env callee,
        List.map (fun { Ast.arg_value; _ } -> lower_expr env arg_value) args )
  | _ -> raise (Lower_error "expected a call")

(* The receiver of a dotted call is a value — not a type name, and not a
   module, a group, or an enum member: no program-wide symbol answers the
   dotted path. Only then does `a.b(...)` name a method. *)
and is_value_receiver env (callee : Ast.expr) (recv : Ast.expr) : bool =
  match recv.Ast.desc with
  | Ast.Type_ident _ -> false
  | _ -> (
      match dotted_path callee with
      | None -> true
      | Some (module_path, name) ->
          let module_path = relativize env (substitute_alias env module_path) in
          not (Hashtbl.mem env.symbols (module_path, name)))

(* `do conn.serve()` lifts into a def of its own, so every target spawns
   it as `Do_spawn`: the receiver becomes the def's first parameter, and
   the def's one statement is the method call on that parameter. The
   name carries the `do`'s source position — one site, one def, however
   often the module is lowered — and the spawn's own type is read there
   too: the call's position carries the method's result, and the c
   target boxes the pid by the type the spawn is used at. *)
and lift_method_spawn env (spawn : Ast.expr) (operand : Ast.expr)
    (recv : Ast.expr) name (args : Ast.arg list) : expr =
  let site = spawn.Ast.span in
  let fname =
    mangle env.current
      (Printf.sprintf "__spawn_%s_L%d_C%d" (sanitize_ident name)
         site.Emo_support.Span.line site.Emo_support.Span.col)
  in
  (* A parameter reads with the type its source expression was checked
     at, so the dispatch is as direct as the same call written out as a
     statement. *)
  let var span name = { ety = type_of env span; desc = Var name } in
  let recv_param = "__recv" in
  let arg_params = List.mapi (fun i _ -> Printf.sprintf "__arg%d" i) args in
  let arg_values = List.map (fun (a : Ast.arg) -> a.Ast.arg_value) args in
  let self_ir = var recv.Ast.span recv_param in
  let arg_irs = List.map2 (fun p v -> var v.Ast.span p) arg_params arg_values in
  let body_expr =
    if
      (name = "map" || name = "select" || name = "reduce" || name = "join")
      && (match self_ir.ety with Emo_check.ArrayType _ -> true | _ -> false)
      && List.length arg_irs = if name = "reduce" then 2 else 1
    then lift_array_method env site name self_ir arg_irs
    else
      {
        ety = type_of env operand.Ast.span;
        desc = Method { self_ = self_ir; name; args = arg_irs };
      }
  in
  env.lifted :=
    {
      fname;
      fmodule = env.current;
      fparams =
        (recv_param, type_of env recv.Ast.span)
        :: List.map2
             (fun p v -> (p, type_of env v.Ast.span))
             arg_params arg_values;
      fchecks = [];
      fresult = Emo_check.Void;
      fbody = [ Effect body_expr ];
      fspecializable = false;
      fforeign = None;
    }
    :: !(env.lifted);
  {
    ety = type_of env site;
    desc =
      Do_spawn
        {
          func = fname;
          args = lower_expr env recv :: List.map (lower_expr env) arg_values;
        };
  }

(* Array.map / select / reduce / join lower to an ordinary loop over a
   lifted def (an ArrayBuilder and closure calls for map/select, an
   accumulator local for reduce and join) rather than per-backend
   intrinsics, so every target runs the one loop shape with its existing
   closure and reclamation rules. *)
and lift_array_method env (span : Emo_support.Span.t) (name : string)
    (self_ : expr) (args : expr list) : expr =
  let open Emo_check in
  let node ty desc = { ety = ty; desc } in
  let var name ty = node ty (Var name) in
  let elem = match self_.ety with ArrayType e -> e | _ -> Unknown in
  let res_ty = type_of env span in
  let fname =
    mangle env.current
      (Printf.sprintf "__array_%s_L%d_C%d_%d" name span.Emo_support.Span.line
         span.Emo_support.Span.col
         (List.length !(env.lifted)))
  in
  let cond =
    node Bool
      (Binary
         ( Ast.Lt,
           var "__arr_i" Int64,
           node Int64
             (Method
                {
                  self_ = var "__arr_recv" self_.ety;
                  name = "length";
                  args = [];
                }) ))
  in
  let incr =
    Assign_var
      {
        name = "__arr_i";
        value =
          node Int64
            (Binary (Ast.Add, var "__arr_i" Int64, node Int64 (Const (L_int 1L))));
      }
  in
  let i_let =
    Let
      {
        mutable_ = true;
        name = "__arr_i";
        init = node Int64 (Const (L_int 0L));
      }
  in
  let fbody, fparams, fresult, call_args =
    match (name, args) with
    | "reduce", [ init_arg; f_arg ] ->
        let acc_ty = if res_ty = Void then Unknown else res_ty in
        let acc_var = var "__arr_acc" acc_ty in
        let idx =
          node elem (Index (var "__arr_recv" self_.ety, var "__arr_i" Int64))
        in
        let next_acc =
          node acc_ty
            (Call_value { f = var "__arr_f" Unknown; args = [ acc_var; idx ] })
        in
        ( [
            i_let;
            Let
              {
                mutable_ = true;
                name = "__arr_acc";
                init = var "__arr_acc0" acc_ty;
              };
            While
              {
                cond;
                body =
                  [ Assign_var { name = "__arr_acc"; value = next_acc }; incr ];
              };
            Return_stmt acc_var;
          ],
          [
            ("__arr_recv", self_.ety);
            ("__arr_acc0", acc_ty);
            ("__arr_f", Unknown);
          ],
          acc_ty,
          [ self_; init_arg; f_arg ] )
    | "join", [ sep_arg ] ->
        let idx =
          node elem (Index (var "__arr_recv" self_.ety, var "__arr_i" Int64))
        in
        let append value =
          Assign_var
            {
              name = "__arr_acc";
              value =
                node String (Binary (Ast.Add, var "__arr_acc" String, value));
            }
        in
        ( [
            i_let;
            Let
              {
                mutable_ = true;
                name = "__arr_acc";
                init = node String (Const (L_string ""));
              };
            While
              {
                cond;
                body =
                  [
                    If
                      {
                        cond =
                          node Bool
                            (Binary
                               ( Ast.Gt,
                                 var "__arr_i" Int64,
                                 node Int64 (Const (L_int 0L)) ));
                        then_ = [ append (var "__arr_sep" String) ];
                        else_ = [];
                      };
                    append idx;
                    incr;
                  ];
              };
            Return_stmt (var "__arr_acc" String);
          ],
          [ ("__arr_recv", self_.ety); ("__arr_sep", String) ],
          String,
          [ self_; sep_arg ] )
    | _ ->
        let f_arg = List.hd args in
        let out_elem =
          if name = "map" then
            match res_ty with ArrayType e -> e | _ -> Unknown
          else elem
        in
        let builder_ty = BuilderType out_elem in
        let array_ty = ArrayType out_elem in
        let idx =
          node elem (Index (var "__arr_recv" self_.ety, var "__arr_i" Int64))
        in
        let push value =
          Effect
            (node builder_ty
               (Method
                  {
                    self_ = var "__arr_out" builder_ty;
                    name = "push";
                    args = [ value ];
                  }))
        in
        let loop =
          if name = "select" then
            [
              If
                {
                  cond =
                    node Bool
                      (Call_value { f = var "__arr_f" Unknown; args = [ idx ] });
                  then_ = [ push idx ];
                  else_ = [];
                };
              incr;
            ]
          else
            [
              push
                (node out_elem
                   (Call_value { f = var "__arr_f" Unknown; args = [ idx ] }));
              incr;
            ]
        in
        ( [
            Let
              {
                mutable_ = false;
                name = "__arr_out";
                init = node builder_ty Builder_new;
              };
            i_let;
            While { cond; body = loop };
            Return_stmt
              (node array_ty
                 (Method
                    {
                      self_ = var "__arr_out" builder_ty;
                      name = "to_array";
                      args = [];
                    }));
          ],
          [ ("__arr_recv", self_.ety); ("__arr_f", Unknown) ],
          array_ty,
          [ self_; f_arg ] )
  in
  env.lifted :=
    {
      fname;
      fmodule = env.current;
      fparams;
      fchecks = [];
      fresult;
      fbody;
      fspecializable = false;
      fforeign = None;
    }
    :: !(env.lifted);
  { ety = fresult; desc = Call { func = fname; args = call_args } }

and lower_scoped env (params : Ast.param list) (body : Ast.stmt list) :
    stmt list =
  let saved = env.locals in
  env.locals <- List.map (fun p -> p.Ast.param_name) params @ env.locals;
  let lowered = lower_stmts env body in
  env.locals <- saved;
  lowered

and lower_stmts env (stmts : Ast.stmt list) : stmt list =
  match stmts with
  | s :: rest -> (
      (* The head lowers before the rest: a binding's name must sit in
         [env.locals] when its successors read it. The lets force that
         order — a constructor's arguments have no promised order, and
         ocamlopt happily lowers the tail first. *)
      match s.Ast.stmt_desc with
      | Ast.Binding { pattern; init; _ } -> (
          match pattern.Ast.pattern_desc with
          | Ast.Pattern_binding _ ->
              let head = lower_stmt env s in
              let tail = lower_stmts env rest in
              head :: tail
          | _ ->
              (* A destructured binding desugars to a one-arm `case`
                 wrapping the block remainder: the branch's own machinery
                 binds the pattern's names for everything after it, and a
                 value that matches nothing dies the case-no-match death.
                 No new IR nodes — the six backends see a Case. *)
              let scrutinee = lower_expr env init in
              let pattern = resolve_pattern env scrutinee.ety pattern in
              let saved = env.locals in
              collect_pattern_locals pattern env;
              let body = lower_stmts env rest in
              env.locals <- saved;
              [
                Case
                  {
                    scrutinee;
                    branches = [ { pattern; guard = None; body } ];
                    binding_msg = Some (Ast.binding_mismatch_message init);
                  };
              ])
      | _ ->
          let head = lower_stmt env s in
          let tail = lower_stmts env rest in
          head :: tail)
  | [] -> []

and lower_stmt env (s : Ast.stmt) : stmt =
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e -> Effect (lower_expr env e)
  | Ast.Binding { mutable_; pattern; init } -> (
      match pattern.Ast.pattern_desc with
      | Ast.Pattern_binding name -> (
          (* `const order = shop.order` binds a module path: record the
             alias so later `order.total(x)` resolves through it. *)
          match
            ( mutable_,
              Option.bind (full_chain init) (fun chain ->
                  let chain = relativize env chain in
                  if is_module_path env chain then Some chain else None) )
          with
          | false, Some target ->
              env.aliases <- (name, target) :: env.aliases;
              (* The alias itself is a namespace, not a value: calls resolve
                 through it, nothing reads it. The dead local carries an
                 Int literal because a String literal would emit native
                 emo_str into a value-typed slot — invalid C. *)
              Let
                {
                  mutable_ = false;
                  name;
                  init = { ety = Unknown; desc = Const (L_int 0L) };
                }
          | _ ->
              env.locals <- name :: env.locals;
              Let { mutable_; name; init = lower_expr env init })
      | _ -> raise (Lower_error "a destructured binding has no lowering yet"))
  | Ast.Assign { target; annotation = _; value } -> (
      match target.Ast.desc with
      | Ast.Ident name -> (
          if
            (* The innermost binding wins, reads and assigns alike: a local
             shadows a same-named module-level `var` (the checker's own
             rule, and a `for` header's variable shadows one too). *)
            List.mem name env.locals
          then Assign_var { name; value = lower_expr env value }
          else
            match lookup_symbol env env.current name with
            | Some (S_global { gname }) ->
                Set_global_var { name = gname; value = lower_expr env value }
            | _ -> Assign_var { name; value = lower_expr env value })
      | Ast.Member (base, field) ->
          let self_ =
            match base.Ast.desc with
            | Ast.Self -> { ety = Emo_check.Unknown; desc = Var "self" }
            | _ -> lower_expr env base
          in
          Set_field { self_; name = field; value = lower_expr env value }
      | Ast.Index (base, idx) ->
          Assign_index
            {
              target = lower_expr env base;
              index = lower_expr env idx;
              value = lower_expr env value;
            }
      | _ -> raise (Lower_error "invalid assignment target"))
  | Ast.Return (Some e) -> Return_stmt (lower_expr env e)
  | Ast.Return None -> Return_stmt { ety = Emo_check.Void; desc = Void_value }
  | Ast.Raise e -> Raise (lower_expr env e)
  | Ast.If { cond; then_body; else_body } ->
      If
        {
          cond = lower_expr env cond;
          then_ = lower_stmts env then_body;
          else_ = Option.value else_body ~default:[] |> lower_stmts env;
        }
  | Ast.Case { scrutinee; branches } ->
      let scrutinee = lower_expr env scrutinee in
      Case
        {
          scrutinee;
          branches = List.map (lower_branch env scrutinee.ety) branches;
          binding_msg = None;
        }
  | Ast.Receive branches ->
      Receive
        { branches = List.map (lower_branch env Emo_check.Unknown) branches }
  | Ast.Send { target; message } ->
      Send { target = lower_expr env target; message = lower_expr env message }
  | Ast.While { cond; body } ->
      While { cond = lower_expr env cond; body = lower_stmts env body }
  | Ast.For { init; cond; post; body } -> (
      (* The parser admits one header shape: a `var` init, a condition,
         an assignment post. The header `var` lowers as a loop-scoped
         mutable binding the For node carries — nothing leaks past the
         loop, on any backend. *)
      match init.Ast.stmt_desc with
      | Ast.Binding { mutable_ = true; _ } ->
          let saved = env.locals in
          let lowered_init = lower_stmt env init in
          let node =
            For
              {
                init = lowered_init;
                cond = lower_expr env cond;
                post = lower_stmt env post;
                body = lower_stmts env body;
              }
          in
          env.locals <- saved;
          node
      | _ -> raise (Lower_error "the `for` header binds a `var`"))
  | Ast.Break -> Break
  | Ast.Continue -> Continue

and lower_branch env (scrutinee_t : Emo_check.t) (b : Ast.branch) : branch =
  let saved = env.locals in
  let () = collect_pattern_locals b.Ast.pattern env in
  let lowered =
    {
      pattern = resolve_pattern env scrutinee_t b.Ast.pattern;
      guard = Option.map (lower_expr env) b.Ast.guard;
      body = lower_stmts env b.Ast.body;
    }
  in
  env.locals <- saved;
  lowered

(* An enum-member pattern's enum carries the qualified identity the
   code enums are keyed by; the raw AST keeps the written reference. An
   enum member shorthand takes the enum type from the scrutinee's known
   type, and a tuple pattern's shorthand resolves against its own slot. *)
and resolve_pattern env (scrutinee_t : Emo_check.t) (p : Ast.pattern) :
    Ast.pattern =
  match p.Ast.pattern_desc with
  | Ast.Enum_member (t, m) ->
      { p with pattern_desc = Ast.Enum_member (type_display env t, m) }
  | Ast.Enum_member_shorthand m -> (
      match scrutinee_t with
      | Emo_check.EnumType q -> { p with pattern_desc = Ast.Enum_member (q, m) }
      | _ ->
          raise
            (Lower_error "an enum member shorthand needs a known enum scrutinee")
      )
  | Ast.Tuple_pattern ps ->
      let slot_types =
        match scrutinee_t with
        | Emo_check.TupleType ts when List.length ts = List.length ps -> ts
        | _ -> List.map (fun _ -> Emo_check.Unknown) ps
      in
      {
        p with
        pattern_desc =
          Ast.Tuple_pattern (List.map2 (resolve_pattern env) slot_types ps);
      }
  | _ -> p

and collect_pattern_locals (p : Ast.pattern) env =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding name -> env.locals <- name :: env.locals
  | Ast.Tuple_pattern ps -> List.iter (fun p -> collect_pattern_locals p env) ps
  | _ -> ()

(* A def lowers with its signature's types. *)
and lower_func env ~(module_path : string list) ~(mangled : string)
    ~(self : Emo_check.t option) ~(ctor : bool) (d : Ast.fun_def) : func =
  (* the receiver carries its struct (T8.26): a method whose signature
     resolves can cross on the typed convention like any def — the
     Unknown it was hardwired to kept every method dynamic whatever its
     annotations said *)
  let self_param =
    match self with
    | Some t ->
        if Sys.getenv_opt "EMO_NO_SELF_TYPING" <> None then
          [ ("self", Emo_check.Unknown) ]
        else [ ("self", t) ]
    | None -> []
  in
  let saved = env.locals in
  env.locals <-
    List.map (fun p -> p.Ast.param_name) d.Ast.def_params
    @ (match self with Some _ -> [ "self" ] | None -> [])
    @ env.locals;
  let param_types =
    self_param
    @ List.map
        (fun p -> (p.Ast.param_name, decl_type env p.Ast.param_type))
        d.Ast.def_params
  in
  let fbody = lower_stmts env d.Ast.def_body in
  env.locals <- saved;
  let fresult =
    match d.Ast.def_return with
    | Some r -> decl_type env r
    | None -> Emo_check.Void
  in
  let fbody =
    match fresult with
    (* A constructor's init is not the exit of the function that runs
       it: the ctor factory must return the instance, so an exit-position
       bare call stays an effect — the backends' return machinery would
       hand the factory the call's Void value instead (found 2026-11-14:
       Digest.new returned the void box, and the first self cast
       trapped). *)
    | Emo_check.Void when not ctor -> void_tails env fbody
    | _ -> fbody
  in
  {
    fname = mangled;
    fmodule = module_path;
    fparams = param_types;
    fchecks = param_checks_of_params d.Ast.def_params;
    fresult;
    fbody;
    fspecializable = false;
    fforeign = None;
  }

(* A Void body's exit-position bare call to a closure is a tail call,
   and every backend's tail machinery keys on `Return_stmt (Call f)` —
   the heartbeat's `tick_loop(ms, f)` trailing its own body, the receive
   loop's per-branch call. The lowering makes the truth visible: the
   last statement of an exit-position block — the body, an `if`'s two
   branches, a `case` or `receive` branch, an arrow block's body —
   when it is a bare call to a closure (a def, a first-struct block, an
   instance method), lowers as the return it is. A call to anything
   else (a builtin, a primitive method, a constructor) is not a tail
   call whose answer the body wears: it keeps its effect and falls off
   as Void. Only a statement in that position is an exit; a `call`
   before it keeps its effect, or the rest of the block would become
   dead code. Loop bodies are not exits and keep their effects. *)
and void_tails env (stmts : stmt list) : stmt list =
  let is_struct_ctor func =
    Hashtbl.fold
      (fun _ sym acc ->
        acc
        ||
        match sym with
        | S_struct { mangled; _ } | S_class { mangled; _ } ->
            String.equal mangled func
        | _ -> false)
      env.symbols false
  in
  let is_tailable = function
    | { desc = Call_value _; _ } -> true
    | { desc = Call { func; _ }; _ } -> not (is_struct_ctor func)
    | { desc = Method { self_; _ }; _ } -> (
        match self_.ety with
        | Emo_check.StructType _ | Emo_check.ClassType _
        | Emo_check.InterfaceType _ ->
            true
        | _ -> false)
    | _ -> false
  in
  let rec rewrite_exit (stmts : stmt list) : stmt list =
    match List.rev stmts with
    | [] -> []
    | last :: rev_rest ->
        let last =
          match last with
          | Effect e when is_tailable e -> Return_stmt e
          | If { cond; then_; else_ } ->
              If
                { cond; then_ = rewrite_exit then_; else_ = rewrite_exit else_ }
          | Case { scrutinee; branches; binding_msg } ->
              Case
                {
                  scrutinee;
                  branches =
                    List.map
                      (fun (b : branch) ->
                        { b with body = rewrite_exit b.body })
                      branches;
                  binding_msg;
                }
          | Receive { branches } ->
              Receive
                {
                  branches =
                    List.map
                      (fun (b : branch) ->
                        { b with body = rewrite_exit b.body })
                      branches;
                }
          | _ -> last
        in
        List.rev_append rev_rest [ last ]
  in
  rewrite_exit stmts

(* The IR's own read of a written type annotation — the checker's
   decl_to_type mirrored over the IR's symbol tables, so a signature's
   Byte, its applied annotations (Array[T], Box[T], …) and its declared
   names reach the backends as the real types instead of Unknown (T2.2's
   find, closed by T8.23). `Block` and anything that cannot resolve here
   stay Unknown — the dynamic convention's honest answer, the checker's
   lenient read. *)
and decl_type env (a : Ast.type_decl) : Emo_check.t =
  match a.Ast.type_desc with
  | Ast.Named_type "Int64" -> Emo_check.Int64
  | Ast.Named_type "Byte" -> Emo_check.Byte
  | Ast.Named_type "Float64" -> Emo_check.Float64
  | Ast.Named_type "Bool" -> Emo_check.Bool
  | Ast.Named_type "Char" -> Emo_check.Char
  | Ast.Named_type "String" -> Emo_check.String
  | Ast.Named_type "Bytes" -> Emo_check.Bytes
  | Ast.Named_type "Pid" -> Emo_check.Pid
  | Ast.Named_type "TcpConn" -> Emo_check.TcpConn
  | Ast.Named_type "TcpListener" -> Emo_check.TcpListener
  | Ast.Named_type "UdpSocket" -> Emo_check.UdpSocket
  | Ast.Named_type "Void" -> Emo_check.Void
  | Ast.Named_type "Any" -> Emo_check.Unknown
  | Ast.Named_type "Block" -> Emo_check.Unknown
  | Ast.Named_type "Box" -> Emo_check.BoxType Unknown
  | Ast.Named_type "Atomic" -> Emo_check.AtomicType Unknown
  | Ast.Named_type "List" -> Emo_check.ListType Unknown
  | Ast.Named_type "ArrayBuilder" -> Emo_check.BuilderType Unknown
  | Ast.Named_type "Map" -> Emo_check.MapType (Unknown, Unknown)
  | Ast.Named_type name -> (
      match resolve_type_ref env name with
      | Some (_, q, S_interface) -> Emo_check.InterfaceType q
      | Some (_, q, S_struct _) -> Emo_check.StructType (q, [])
      | Some (_, q, S_class _) -> Emo_check.ClassType (q, [])
      | Some (_, q, S_enum) -> Emo_check.EnumType q
      | _ -> Emo_check.Unknown)
  (* A struct's type parameter resolves to nothing here, so it reads as
     Unknown — the dynamic value it is at run time. *)
  | Ast.Applied_type ("Array", [ elem ]) ->
      Emo_check.ArrayType (decl_type env elem)
  | Ast.Applied_type ("Box", [ elem ]) -> Emo_check.BoxType (decl_type env elem)
  | Ast.Applied_type ("Atomic", [ elem ]) ->
      Emo_check.AtomicType (decl_type env elem)
  | Ast.Applied_type ("List", [ elem ]) ->
      Emo_check.ListType (decl_type env elem)
  | Ast.Applied_type ("ArrayBuilder", [ elem ]) ->
      Emo_check.BuilderType (decl_type env elem)
  | Ast.Applied_type ("Map", [ key; value ]) ->
      Emo_check.MapType (decl_type env key, decl_type env value)
  | Ast.Applied_type ("Block", _) -> Emo_check.Unknown
  | Ast.Applied_type (name, _) -> (
      (* a struct written with its type arguments: the struct, its arguments
         erased like every instance's *)
      match resolve_type_ref env name with
      | Some (_, q, S_struct _) -> Emo_check.StructType (q, [])
      | Some (_, q, S_class _) -> Emo_check.ClassType (q, [])
      | _ -> Emo_check.Unknown)
  | Ast.Tuple_type ts -> Emo_check.TupleType (List.map (decl_type env) ts)
  | Ast.Optional_type _ -> Emo_check.Unknown

(* ---- Stage B completeness ----

   A function specializes when every value in it is native — parameters,
   result, and every expression in the body — and the only calls it makes
   are to other specialized functions. Native: Int64, Float64, Bool, Char,
   String. Everything dynamic (Unknown, objects, sockets, closures)
   disqualifies. Computed to a fixed point over the call graph. *)

let is_native = function
  | Emo_check.Int64 | Emo_check.Float64 | Emo_check.Bool | Emo_check.Char
  | Emo_check.String ->
      true
  | _ -> false

let rec expr_native (special : string list) (e : expr) : bool =
  match e.desc with
  | Check_arg _ -> false
  | Const _ | Void_value | Type_ref _ -> true
  | Var _ -> true
  (* A def's value is its dynamic wrapper; the wrapper of a specialized
     def sits in the same rec group as the native bodies. *)
  | Global g -> List.mem g special
  | Interpolate es -> List.for_all (expr_native special) es
  | Tuple _ | Array_lit _ ->
      false (* the specialized emitter has no container literals *)
  | Map_lit _ -> false (* dynamic: the hash table is an identity *)
  | Make_enum _ -> true
  | Unary (_, x) -> expr_native special x
  | Binary (_, l, r) -> expr_native special l && expr_native special r
  | Cond { c; t; e } ->
      expr_native special c && expr_native special t && expr_native special e
  | Index (b, i) -> expr_native special b && expr_native special i
  | Field_read { obj; _ } -> expr_native special obj
  | Call { func; args } ->
      List.mem func special && List.for_all (expr_native special) args
  | Call_value _ | Method _ | Builtin _ | Runtime_impl _ | Box_new _
  | Atomic_new _ | Bytes_new _ | List_new _ | Builder_new | Make_exception _
  | Do_spawn _ | Spawn_value _ | Closure _ | Global_var _ ->
      false (* dynamic operations keep the function dynamic *)

and stmts_native special (stmts : stmt list) : bool =
  List.for_all (stmt_native special) stmts

and stmt_native special (s : stmt) : bool =
  match s with
  | Check_params _ -> true
  | Effect e -> expr_native special e
  | Let { init; _ } -> expr_native special init
  | Assign_var { value; _ } -> expr_native special value
  | Set_global_var _ -> false
  | Set_field _ -> false
  | Assign_index _ -> false
  (* the store keeps the def dynamic, Set_field's own rule *)
  | If { cond; then_; else_ } ->
      expr_native special cond && stmts_native special then_
      && stmts_native special else_
  | Case { scrutinee; branches; _ } ->
      expr_native special scrutinee
      && List.for_all
           (fun b ->
             (match b.guard with
               | Some g -> expr_native special g
               | None -> true)
             && stmts_native special b.body)
           branches
  | Receive _ | Send _ | Raise _ -> false
  | While _ | For _ | Break | Continue ->
      false
      (* a loop keeps its function dynamic — the specialized
              emitters do not lower the loop statements yet *)
  | Return_stmt e -> expr_native special e

(* Iterates to a fixed point: a function qualifies when its shape is
   native and every function it calls already qualified. A foreign
   binding has no Emo body to specialize — the external is the whole
   implementation, reached through the dynamic wrapper. *)
let specialize (funcs : func list) : func list =
  let shape_ok f =
    is_native f.fresult
    && List.for_all (fun (_, t) -> is_native t) f.fparams
    && f.fforeign = None
  in
  let rec loop funcs =
    let special =
      List.filter_map
        (fun g -> if g.fspecializable then Some g.fname else None)
        funcs
    in
    let changed = ref false in
    let funcs =
      List.map
        (fun f ->
          if
            (not f.fspecializable) && shape_ok f
            (* Self-recursion is native when the shape is: seed the
               function's own name so direct recursion qualifies. *)
            && stmts_native (f.fname :: special) f.fbody
          then (
            changed := true;
            { f with fspecializable = true })
          else f)
        funcs
    in
    if !changed then loop funcs else funcs
  in
  loop funcs

(* ---- Program lowering ---- *)

type input = {
  modules : module_input list; (* every module in the dependency closure *)
  entry : string list; (* the entry module's path *)
  packages : string list list;
      (* the short-name prefix of every fetched package *)
}

(* Lowers a whole program: symbols from every module first (forward
   references work), then const bindings, functions, structs, and the
   entry's top-level statements. *)
(* ---- The const-thunk dependency scan ----

   An entry-module `const` becomes a zero-arg thunk, which is what lets a
   def read it and what makes every read return the same memoized value.
   The thunk is a function of its own, though, so its initializer cannot
   read a top-level *local* — a name a destructured binding
   (`const (R.ok, v) = …`) introduces here, which lives in the entry's
   statement scope. A const whose initializer mentions one keeps the
   plain top-level binding it always had. *)
let rec pattern_names (p : Ast.pattern) : string list =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> [ n ]
  | Ast.Tuple_pattern ps -> List.concat_map pattern_names ps
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Pattern_literal _
  | Ast.Wildcard ->
      []

(* A name no Emo identifier can spell: the scan drops it into the list
   when it meets a `do` expression, which is how a spawn reaches the
   caller. *)
let spawn_marker = "\000spawn"

let rec mentioned_expr (e : Ast.expr) (acc : string list) : string list =
  match e.Ast.desc with
  | Ast.Ident n | Ast.Type_ident n -> n :: acc
  | Ast.Int64 _ | Ast.Byte _ | Ast.Float _ | Ast.Char _ | Ast.Bool _
  | Ast.String _ | Ast.Self ->
      acc
  | Ast.Interpolated parts ->
      List.fold_left
        (fun a -> function
          | Ast.Literal_text _ -> a | Ast.Part_expr e -> mentioned_expr e a)
        acc parts
  | Ast.Member (inner, _) -> mentioned_expr inner acc
  | Ast.Index (a, b) -> mentioned_expr b (mentioned_expr a acc)
  | Ast.Call (f, args) ->
      List.fold_left
        (fun a (arg : Ast.arg) -> mentioned_expr arg.Ast.arg_value a)
        (mentioned_expr f acc) args
  | Ast.Arrow_block (_, body) -> mentioned_stmts body acc
  | Ast.Tuple es | Ast.Array_literal es ->
      List.fold_left (fun a x -> mentioned_expr x a) acc es
  | Ast.Map_literal pairs ->
      List.fold_left
        (fun a (k, v) -> mentioned_expr v (mentioned_expr k a))
        acc pairs
  | Ast.Unary (_, x) -> mentioned_expr x acc
  | Ast.Do x ->
      (* A `do` spawns: the marker keeps such a const off the thunk
         path (see [thunk_unsafe]). *)
      spawn_marker :: mentioned_expr x acc
  | Ast.Binary (_, l, r) -> mentioned_expr r (mentioned_expr l acc)
  | Ast.If_expr { cond; then_expr; else_expr } ->
      mentioned_expr else_expr
        (mentioned_expr then_expr (mentioned_expr cond acc))
  | Ast.Quote _ -> acc

and mentioned_stmts (ss : Ast.stmt list) acc =
  List.fold_left (fun a s -> mentioned_stmt s a) acc ss

and mentioned_stmt (s : Ast.stmt) acc =
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e -> mentioned_expr e acc
  | Ast.Binding { init; _ } -> mentioned_expr init acc
  | Ast.Assign { target; annotation = _; value } ->
      mentioned_expr value (mentioned_expr target acc)
  | Ast.Return (Some e) -> mentioned_expr e acc
  | Ast.Return None | Ast.Break | Ast.Continue -> acc
  | Ast.Raise e -> mentioned_expr e acc
  | Ast.If { cond; then_body; else_body } -> (
      let acc = mentioned_stmts then_body (mentioned_expr cond acc) in
      match else_body with None -> acc | Some b -> mentioned_stmts b acc)
  | Ast.While { cond; body } -> mentioned_stmts body (mentioned_expr cond acc)
  | Ast.For { init; cond; post; body } ->
      mentioned_stmts body
        (mentioned_stmt post (mentioned_expr cond (mentioned_stmt init acc)))
  | Ast.Case { scrutinee; branches } ->
      mentioned_branches branches (mentioned_expr scrutinee acc)
  | Ast.Receive branches -> mentioned_branches branches acc
  | Ast.Send { target; message } ->
      mentioned_expr message (mentioned_expr target acc)

and mentioned_branches (bs : Ast.branch list) acc =
  List.fold_left
    (fun a (b : Ast.branch) ->
      let a =
        match b.Ast.guard with None -> a | Some g -> mentioned_expr g a
      in
      mentioned_stmts b.Ast.body a)
    acc bs

let lower (input : input) : program =
  let symbols : (string list * string, symbol) Hashtbl.t = Hashtbl.create 16 in
  (* The built-in `R` enum: no module declares it, so its symbol is
     seeded — `R.ok` / `R.error` lower as the enum constructions they
     are, on every target. *)
  Hashtbl.replace symbols ([], "R") S_enum;
  Hashtbl.replace symbols ([], "P") S_enum;
  (* The names the entry module binds that a const thunk — a function
     of its own — cannot read: a destructuring's names (no symbol), a
     `var` (a statement-scope cell), and — transitively — every const
     that stays a plain binding because its initializer holds the spawn
     marker or names one of these. A const that mentions one keeps its
     own plain binding: the value exists only after the entry's
     statements run, so a module-level thunk could never read it
     either — the narrow rule covered only the destructured names, and
     a const thunk reading a spawn-initialized const lowered the read
     to a Type_ref. The closure runs over the whole file, so the order
     the consts declare in never matters. *)
  let entry_script_names =
    let entry_items =
      List.concat_map
        (fun (m : module_input) ->
          if m.mpath = input.entry then m.mitems else [])
        input.modules
    in
    let invisible =
      List.concat_map
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_stmt
              { stmt_desc = Ast.Binding { mutable_; pattern; _ }; _ } -> (
              match pattern.Ast.pattern_desc with
              | Ast.Pattern_binding _ when not mutable_ -> []
              | _ -> pattern_names pattern)
          | _ -> [])
        entry_items
    in
    let consts =
      List.filter_map
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_stmt
              {
                stmt_desc =
                  Ast.Binding
                    {
                      mutable_ = false;
                      pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                      init;
                      _;
                    };
                _;
              } ->
              Some (name, init)
          | _ -> None)
        entry_items
    in
    let rec grow acc =
      let acc' =
        List.fold_left
          (fun a (name, init) ->
            if List.mem name a then a
            else
              let names = mentioned_expr init [] in
              if
                List.mem spawn_marker names
                || List.exists (fun n -> List.mem n acc) names
              then name :: a
              else a)
          acc consts
      in
      if List.length acc' = List.length acc then acc else grow acc'
    in
    grow invisible
  in
  let thunk_unsafe (init : Ast.expr) : bool =
    let names = mentioned_expr init [] in
    List.mem spawn_marker names
    || List.exists (fun n -> List.mem n entry_script_names) names
  in
  (* pass 1: every program-wide symbol *)
  List.iter
    (fun (m : module_input) ->
      List.iter
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_def d ->
              Hashtbl.replace symbols (m.mpath, d.Ast.def_name)
                (S_func
                   {
                     mangled = mangle m.mpath (sanitize_ident d.Ast.def_name);
                     params =
                       List.map (fun p -> p.Ast.param_name) d.Ast.def_params;
                   })
          | Ast.Item_struct c ->
              (* The struct symbol resolves `C.new` to the constructor
                 wrapper, whether or not the struct has an init. *)
              let init_params =
                match c.Ast.struct_init with
                | Some init ->
                    List.map (fun p -> p.Ast.param_name) init.Ast.def_params
                | None -> []
              in
              Hashtbl.replace symbols
                (m.mpath, c.Ast.struct_name)
                (S_struct
                   {
                     mangled = mangle m.mpath (c.Ast.struct_name ^ "__new");
                     params = init_params;
                   })
          | Ast.Item_class c ->
              let init_params =
                match c.Ast.class_init with
                | Some init ->
                    List.map (fun p -> p.Ast.param_name) init.Ast.def_params
                | None -> []
              in
              Hashtbl.replace symbols
                (m.mpath, c.Ast.class_name)
                (S_class
                   {
                     mangled = mangle m.mpath (c.Ast.class_name ^ "__new");
                     params = init_params;
                   })
          | Ast.Item_enum e ->
              Hashtbl.replace symbols (m.mpath, e.Ast.enum_name) S_enum
          | Ast.Item_interface i ->
              (* A declared interface is a type reference, resolvable in
                 any module's signatures. *)
              Hashtbl.replace symbols
                (m.mpath, i.Ast.interface_name)
                S_interface
          | Ast.Item_emo_group g ->
              (* a function group's members: registered under both the
                 group-qualified key (`Foo.hello` resolves here) and the
                 current module's key (bare refs inside the group) *)
              List.iter
                (fun d ->
                  let mangled =
                    mangle m.mpath
                      (g.Ast.group_name ^ "__" ^ sanitize_ident d.Ast.def_name)
                  in
                  let params =
                    List.map (fun p -> p.Ast.param_name) d.Ast.def_params
                  in
                  Hashtbl.replace symbols
                    ([ g.Ast.group_name ], d.Ast.def_name)
                    (S_func { mangled; params });
                  Hashtbl.replace symbols (m.mpath, d.Ast.def_name)
                    (S_func { mangled; params }))
                g.Ast.group_defs;
              List.iter
                (fun (_, cname, _, _) ->
                  let mangled =
                    mangle m.mpath (g.Ast.group_name ^ "__" ^ cname)
                  in
                  Hashtbl.replace symbols
                    ([ g.Ast.group_name ], cname)
                    (S_const { mangled });
                  Hashtbl.replace symbols (m.mpath, cname) (S_const { mangled }))
                g.Ast.group_consts
          | Ast.Item_foreign f ->
              Hashtbl.replace symbols
                (m.mpath, f.Ast.foreign_name)
                (S_func
                   {
                     mangled = mangle m.mpath f.Ast.foreign_name;
                     params =
                       List.map (fun p -> p.Ast.param_name) f.Ast.foreign_params;
                   })
          | Ast.Item_stmt
              {
                stmt_desc =
                  Ast.Binding
                    {
                      mutable_ = true;
                      pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                      _;
                    };
                _;
              }
            when m.mpath <> input.entry ->
              Hashtbl.replace symbols (m.mpath, name)
                (S_global { gname = mangle m.mpath name })
          | Ast.Item_stmt
              {
                stmt_desc =
                  Ast.Binding
                    {
                      mutable_ = false;
                      pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                      init;
                    };
                _;
              }
            when m.mpath <> input.entry || not (thunk_unsafe init) ->
              (* A const binding in any module becomes a zero-arg
                 function other modules can call; the entry module's own
                 defs read it through the same call, which is why the
                 symbol registers here and not only for non-entry
                 modules. An entry const whose initializer reads a
                 destructured local stays a plain binding: the thunk
                 could not see that local. *)
              Hashtbl.replace symbols (m.mpath, name)
                (S_const { mangled = mangle m.mpath name })
          | _ -> ())
        m.mitems)
    input.modules;
  (* Module aliases: `const order = shop.order` in any module. Scanned
     up front so every def body resolves through them regardless of
     lowering order. *)
  let all_module_paths =
    List.map (fun (m : module_input) -> m.mpath) input.modules
  in
  let pre_aliases =
    List.concat_map
      (fun (m : module_input) ->
        List.filter_map
          (fun (item : Ast.item) ->
            match item.Ast.item_desc with
            | Ast.Item_stmt
                {
                  stmt_desc =
                    Ast.Binding
                      {
                        mutable_ = false;
                        pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                        init;
                        _;
                      };
                  _;
                } -> (
                match full_chain init with
                | Some chain ->
                    let chain =
                      relativize_in ~current:m.mpath ~packages:input.packages
                        ~module_paths:all_module_paths chain
                    in
                    if List.exists (fun mp -> mp = chain) all_module_paths then
                      Some (name, chain)
                    else None
                | _ -> None)
            | _ -> None)
          m.mitems)
      input.modules
  in
  let funcs = ref [] in
  let lifted = ref [] in
  let consts = ref [] in
  let structs = ref [] in
  let classes = ref [] in
  let interfaces = ref [] in
  let iface_sigs = ref [] in
  let globals = ref [] in
  (* The entry module can be discovered twice (as the entry root and as
     a sibling file): two paths, one parsed item list. Dedupe by path
     and by the items' physical identity — path alone misses the pair,
     and lowering both copies mangles every symbol twice (the group
     tables' last-wins registration then leaves one copy's calls
     dangling). *)
  let seen_paths = Hashtbl.create 8 in
  let seen_items : Ast.item list list ref = ref [] in
  let input =
    {
      input with
      modules =
        List.filter
          (fun (m : module_input) ->
            if Hashtbl.mem seen_paths m.mpath then false
            else if List.exists (fun kept -> kept == m.mitems) !seen_items then
              false
            else (
              Hashtbl.replace seen_paths m.mpath ();
              seen_items := m.mitems :: !seen_items;
              true))
          input.modules;
    }
  in
  let def_checks = Hashtbl.create 64 in
  let method_checks = Hashtbl.create 64 in
  let iface_checks = Hashtbl.create 32 in
  List.iter
    (fun (m : module_input) ->
      List.iter
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_def d ->
              Hashtbl.replace def_checks
                (mangle m.mpath (sanitize_ident d.Ast.def_name))
                (List.map param_check_of_param d.Ast.def_params)
          | Ast.Item_emo_group g ->
              List.iter
                (fun d ->
                  Hashtbl.replace def_checks
                    (mangle m.mpath
                       (g.Ast.group_name ^ "__" ^ sanitize_ident d.Ast.def_name))
                    (List.map param_check_of_param d.Ast.def_params))
                g.Ast.group_defs
          | Ast.Item_struct c -> (
              let cdisplay = qualify_name m.mpath c.Ast.struct_name in
              List.iter
                (fun d ->
                  Hashtbl.replace method_checks (cdisplay, d.Ast.def_name)
                    ( List.map (fun p -> p.Ast.param_name) d.Ast.def_params,
                      List.map param_check_of_param d.Ast.def_params ))
                c.Ast.struct_methods;
              match c.Ast.struct_init with
              | Some d ->
                  Hashtbl.replace def_checks
                    (mangle m.mpath (c.Ast.struct_name ^ "__new"))
                    (List.map param_check_of_param d.Ast.def_params)
              | None -> ())
          | Ast.Item_class c -> (
              let cdisplay = qualify_name m.mpath c.Ast.class_name in
              List.iter
                (fun d ->
                  Hashtbl.replace method_checks (cdisplay, d.Ast.def_name)
                    ( List.map (fun p -> p.Ast.param_name) d.Ast.def_params,
                      List.map param_check_of_param d.Ast.def_params ))
                c.Ast.class_methods;
              match c.Ast.class_init with
              | Some d ->
                  Hashtbl.replace def_checks
                    (mangle m.mpath (c.Ast.class_name ^ "__new"))
                    (List.map param_check_of_param d.Ast.def_params)
              | None -> ())
          | Ast.Item_interface i ->
              let iname = qualify_name m.mpath i.Ast.interface_name in
              List.iter
                (fun (s : Ast.method_sig) ->
                  Hashtbl.replace iface_checks (iname, s.Ast.sig_name)
                    ( List.map (fun p -> p.Ast.param_name) s.Ast.sig_params,
                      List.map param_check_of_param s.Ast.sig_params ))
                i.Ast.interface_methods
          | _ -> ())
        m.mitems)
    input.modules;
  (* pass 2: module-level const bindings lower to zero-arg functions,
     the entry module's included — its own defs read them through the
     same call (finding (2) of the module-level-bindings entry). *)
  List.iter
    (fun (m : module_input) ->
      let const_env =
        {
          symbols;
          lifted;
          current = m.mpath;
          locals = [];
          types = m.mtypes;
          module_paths = all_module_paths;
          packages = input.packages;
          aliases = pre_aliases;
          def_checks;
          method_checks;
          iface_checks;
        }
      in
      List.iter
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_stmt
              {
                stmt_desc =
                  Ast.Binding
                    {
                      mutable_ = false;
                      pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                      init;
                      _;
                    };
                _;
              } ->
              (* A module alias (`const d = internal.discounts`) binds a
                 path, not a value: uses resolve through the alias, so
                 no thunk lowers (lowering would hit the Type_ref the
                 module reference is). *)
              if
                (m.mpath = input.entry && thunk_unsafe init)
                ||
                match
                  Option.bind (full_chain init) (fun chain ->
                      let chain = relativize const_env chain in
                      if is_module_path const_env chain then Some chain
                      else None)
                with
                | Some _ -> true
                | None -> false
              then ()
              else begin
                let mangled = mangle m.mpath name in
                (* The thunk's name rides [pconsts]: the value must
                   initialize once per run, so the backends memoize the
                   first call's result. *)
                consts := mangled :: !consts;
                funcs :=
                  {
                    fname = mangled;
                    fmodule = m.mpath;
                    fparams = [];
                    fchecks = [];
                    (* The checker's type for the initializer, so a
                       const holding a native value (a pid, an Int64)
                       stays native through the thunk instead of being
                       boxed on every read. *)
                    fresult = type_of const_env init.Ast.span;
                    fbody = [ Return_stmt (lower_expr const_env init) ];
                    fspecializable = false;
                    fforeign = None;
                  }
                  :: !funcs
              end
          | Ast.Item_stmt
              {
                stmt_desc =
                  Ast.Binding
                    {
                      mutable_ = true;
                      pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                      init;
                      _;
                    };
                _;
              }
            when m.mpath <> input.entry ->
              globals :=
                (mangle m.mpath name, lower_expr const_env init) :: !globals
          | _ -> ())
        m.mitems)
    input.modules;
  (* pass 3: defs, structs, interfaces *)
  List.iter
    (fun (m : module_input) ->
      let env =
        {
          symbols;
          lifted;
          current = m.mpath;
          locals = [];
          types = m.mtypes;
          module_paths = all_module_paths;
          packages = input.packages;
          aliases = pre_aliases;
          def_checks;
          method_checks;
          iface_checks;
        }
      in
      List.iter
        (fun (item : Ast.item) ->
          match item.Ast.item_desc with
          | Ast.Item_def d ->
              funcs :=
                lower_func env ~module_path:m.mpath ~ctor:false
                  ~mangled:(mangle m.mpath (sanitize_ident d.Ast.def_name))
                  ~self:None d
                :: !funcs
          | Ast.Item_struct c ->
              let display = c.Ast.struct_name in
              let self_type =
                Some (Emo_check.StructType (qualify_name m.mpath display, []))
              in
              let init =
                Option.map
                  (fun d ->
                    lower_func env ~module_path:m.mpath
                      ~mangled:(mangle m.mpath (display ^ "__init"))
                      ~self:self_type ~ctor:true d)
                  c.Ast.struct_init
              in
              let methods =
                List.map
                  (fun d ->
                    lower_func env ~module_path:m.mpath ~ctor:false
                      ~mangled:
                        (mangle m.mpath
                           (display ^ "__" ^ sanitize_ident d.Ast.def_name))
                      ~self:self_type d)
                  c.Ast.struct_methods
              in
              structs :=
                {
                  cname = mangle m.mpath display;
                  cdisplay = qualify_name m.mpath display;
                  cinit = init;
                  cmethods = methods;
                }
                :: !structs
          | Ast.Item_class c ->
              let display = c.Ast.class_name in
              let self_type =
                Some (Emo_check.ClassType (qualify_name m.mpath display, []))
              in
              let init =
                Option.map
                  (fun d ->
                    lower_func env ~module_path:m.mpath
                      ~mangled:(mangle m.mpath (display ^ "__init"))
                      ~self:self_type ~ctor:true d)
                  c.Ast.class_init
              in
              let methods =
                List.map
                  (fun d ->
                    lower_func env ~module_path:m.mpath ~ctor:false
                      ~mangled:
                        (mangle m.mpath
                           (display ^ "__" ^ sanitize_ident d.Ast.def_name))
                      ~self:self_type d)
                  c.Ast.class_methods
              in
              classes :=
                {
                  cname = mangle m.mpath display;
                  cdisplay = qualify_name m.mpath display;
                  cinit = init;
                  cmethods = methods;
                }
                :: !classes
          | Ast.Item_emo_group g ->
              (* the group's defs and const thunks lower like any other
                 function; symbols were registered in pass 1 *)
              List.iter
                (fun d ->
                  funcs :=
                    lower_func env ~module_path:m.mpath ~ctor:false
                      ~mangled:
                        (mangle m.mpath
                           (g.Ast.group_name ^ "__"
                           ^ sanitize_ident d.Ast.def_name))
                      ~self:None d
                    :: !funcs)
                g.Ast.group_defs;
              List.iter
                (fun (_, cname, _, cexpr) ->
                  let body : Ast.stmt =
                    {
                      stmt_span = item.Ast.item_span;
                      stmt_desc = Ast.Return (Some cexpr);
                    }
                  in
                  let thunk_def : Ast.fun_def =
                    {
                      def_span = item.Ast.item_span;
                      def_name = g.Ast.group_name ^ "__" ^ cname;
                      def_params = [];
                      def_return = None;
                      def_body = [ body ];
                    }
                  in
                  let mangled =
                    match
                      Hashtbl.find_opt symbols ([ g.Ast.group_name ], cname)
                    with
                    | Some (S_func { mangled; _ }) | Some (S_const { mangled })
                      ->
                        mangled
                    | _ -> mangle m.mpath (g.Ast.group_name ^ "__" ^ cname)
                  in
                  (* A group const memoizes like a module-level one: the
                     interpreter runs the group's items once, so every
                     read after the first returns the same value. *)
                  consts := mangled :: !consts;
                  (* the thunk returns the const's value: Unknown, like
                     every other const binding (Void would lose it) *)
                  let thunk =
                    lower_func env ~module_path:m.mpath ~ctor:false ~mangled
                      ~self:None thunk_def
                  in
                  funcs := { thunk with fresult = Emo_check.Unknown } :: !funcs)
                g.Ast.group_consts
          | Ast.Item_foreign f ->
              (* The FFI carrier types stay what they are — an interface
                 is the callback pair, a struct or a tuple is a C struct
                 shape. Tuple shapes recurse: a nested tuple is a struct
                 within the struct. *)
              let rec foreign_ffi_type (a : Ast.type_decl) : Emo_check.t =
                match a.Ast.type_desc with
                | Ast.Named_type name -> (
                    match resolve_type_ref env name with
                    | Some (_, q, S_interface) -> Emo_check.InterfaceType q
                    | Some (_, q, S_struct _) -> Emo_check.StructType (q, [])
                    | _ -> decl_type env a)
                | Ast.Tuple_type ts ->
                    Emo_check.TupleType (List.map foreign_ffi_type ts)
                | _ -> decl_type env a
              in
              let foreign_param_type (p : Ast.param) : Emo_check.t =
                foreign_ffi_type p.Ast.param_type
              in
              funcs :=
                {
                  fname = mangle m.mpath f.Ast.foreign_name;
                  fmodule = m.mpath;
                  fparams =
                    List.map
                      (fun p -> (p.Ast.param_name, foreign_param_type p))
                      f.Ast.foreign_params;
                  fchecks = [];
                  fresult = foreign_ffi_type f.Ast.foreign_return;
                  fbody = [];
                  fspecializable = false;
                  fforeign = Some f.Ast.foreign_symbol;
                }
                :: !funcs
          | Ast.Item_interface i ->
              interfaces :=
                ( qualify_name m.mpath i.Ast.interface_name,
                  List.map
                    (fun s -> (s.Ast.sig_name, List.length s.Ast.sig_params))
                    i.Ast.interface_methods )
                :: !interfaces;
              iface_sigs :=
                ( qualify_name m.mpath i.Ast.interface_name,
                  List.map
                    (fun s ->
                      ( s.Ast.sig_name,
                        List.map
                          (fun p ->
                            (p.Ast.param_name, decl_type env p.Ast.param_type))
                          s.Ast.sig_params,
                        decl_type env s.Ast.sig_return ))
                    i.Ast.interface_methods )
                :: !iface_sigs
          | _ -> ())
        m.mitems)
    input.modules;
  let entry_module =
    List.find (fun (m : module_input) -> m.mpath = input.entry) input.modules
  in
  let env =
    {
      symbols;
      lifted;
      current = input.entry;
      locals = [];
      types = entry_module.mtypes;
      module_paths = all_module_paths;
      packages = input.packages;
      aliases = pre_aliases;
      def_checks;
      method_checks;
      iface_checks;
    }
  in
  let pinit =
    entry_module.mitems
    |> List.filter_map (fun (item : Ast.item) ->
        match item.Ast.item_desc with
        | Ast.Item_stmt s -> (
            (* A module alias (`const ui = internal.vnode`) binds a
                path, not a value: the alias is recorded at scan time,
                uses resolve through it, so the entry lowers no binding
                for it — a value slot here would emit garbage C. *)
            match s.Ast.stmt_desc with
            | Ast.Binding
                {
                  mutable_ = false;
                  pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                  _;
                }
              when List.mem_assoc name pre_aliases ->
                None
            | Ast.Binding
                {
                  mutable_ = false;
                  pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                  _;
                }
              when match Hashtbl.find_opt symbols (input.entry, name) with
                   | Some (S_func { params = []; _ }) | Some (S_const _) -> true
                   | _ -> false ->
                (* The const's binding stays: top-level reads resolve to
                   the local, which is what keeps a const holding a
                   callable (`const f = -> …`, then `f(x)`) a value call
                   rather than a call of the thunk. Its initializer is
                   replaced below by the memoized thunk's call, so the
                   local and every def reading the symbol share one
                   value — the interpreter initializes the const once. *)
                Some s
            | _ -> Some s)
        | _ -> None)
    |> lower_stmts env
    |> List.map (fun (s : stmt) ->
        (* An entry-module const's local now reads the same memoized
              thunk a def's read of the symbol calls, so the program
              initializes it exactly once. The discarded initializer is
              still lowered (a compile-time cost only): the thunk's own
              body is the copy that runs. *)
        match s with
        | Let { mutable_ = false; name; _ } -> (
            match Hashtbl.find_opt symbols (input.entry, name) with
            | Some (S_func { mangled; params = [] })
            | Some (S_const { mangled }) ->
                (* The read's type is the thunk's own result, so a
                      const holding a native value stays native at the
                      binding site instead of being boxed and unboxed
                      around every use. *)
                let ety =
                  match List.find_opt (fun f -> f.fname = mangled) !funcs with
                  | Some f -> f.fresult
                  | None -> Emo_check.Unknown
                in
                Let
                  {
                    mutable_ = false;
                    name;
                    init = { ety; desc = Call { func = mangled; args = [] } };
                  }
            | _ -> s)
        | _ -> s)
    |> fun ss ->
    (* A top-level const no script statement reads keeps its eager
           initialization and loses its dead local: the binding's only
           reader was the top level, so the seed lowers as the effect it
           is. The interpreter runs the initializer eagerly either way —
           the call stays — while the c target's -Wall answered the
           binding with an unused variable per unread const (the
           wayland trail's finding). A def's read goes through the
           thunk, never this local, so the def-only shape is the common
           one. Closures count: a capture reads the local. *)
    let rec expr_reads (e : expr) (acc : string list) : string list =
      let g acc (e : expr) = expr_reads e acc in
      match e.desc with
      | Var n -> n :: acc
      | Tuple es | Array_lit es | Interpolate es | Map_lit es ->
          List.fold_left g acc es
      | Unary (_, x) -> g acc x
      | Binary (_, l, r) -> g (g acc l) r
      | Cond { c; t; e } -> g (g (g acc c) t) e
      | Index (b, i) -> g (g acc b) i
      | Field_read { obj; _ } -> g acc obj
      | Method { self_; args; _ } -> List.fold_left g (g acc self_) args
      | Call { args; _ }
      | Builtin { args; _ }
      | Runtime_impl { args; _ }
      | Do_spawn { args; _ } ->
          List.fold_left g acc args
      | Call_value { f; args; _ } | Spawn_value { f; args; _ } ->
          List.fold_left g (g acc f) args
      | Box_new e | Atomic_new e | Bytes_new e | List_new e -> g acc e
      | Check_arg { arg; _ } -> g acc arg
      | Make_exception { message; data; _ } ->
          g (match data with Some d -> g acc d | None -> acc) message
      | Closure { cbody; _ } -> stmt_reads cbody acc
      | Const _ | Void_value | Type_ref _ | Global _ | Global_var _
      | Make_enum _ | Builder_new ->
          acc
    and stmt_reads (ss : stmt list) (acc : string list) : string list =
      List.fold_left
        (fun acc s ->
          match s with
          | Check_params _ -> acc
          | Effect e | Return_stmt e | Raise e -> expr_reads e acc
          | Let { init; _ } -> expr_reads init acc
          | Assign_var { value; _ } | Set_global_var { value; _ } ->
              expr_reads value acc
          | Set_field { self_; value; _ } ->
              expr_reads value (expr_reads self_ acc)
          | Assign_index { target; index; value } ->
              expr_reads value (expr_reads index (expr_reads target acc))
          | If { cond; then_; else_ } ->
              stmt_reads else_ (stmt_reads then_ (expr_reads cond acc))
          | While { cond; body } -> stmt_reads body (expr_reads cond acc)
          | For { init; cond; post; body } ->
              stmt_reads body
                (stmt_reads [ post ]
                   (stmt_reads [ init ] (expr_reads cond acc)))
          | Case { scrutinee; branches; _ } ->
              List.fold_left
                (fun a b ->
                  stmt_reads b.body
                    (match b.guard with Some g -> expr_reads g a | None -> a))
                (expr_reads scrutinee acc) branches
          | Receive { branches } ->
              List.fold_left
                (fun a b ->
                  stmt_reads b.body
                    (match b.guard with Some g -> expr_reads g a | None -> a))
                acc branches
          | Send { target; message } ->
              expr_reads message (expr_reads target acc)
          | Break | Continue -> acc)
        acc ss
    in
    let rec seed acc = function
      | [] -> List.rev acc
      | s :: rest -> (
          match s with
          | Let { mutable_ = false; name; init } ->
              if List.mem name (stmt_reads rest []) then seed (s :: acc) rest
              else seed (Effect init :: acc) rest
          | _ -> seed (s :: acc) rest)
    in
    seed [] ss
  in
  (* The entry module can be discovered under two paths, lowering its
     items twice; dedupe functions by name, keeping the first. *)
  let pfuncs =
    let seen = Hashtbl.create 16 in
    List.filter
      (fun (f : func) ->
        if Hashtbl.mem seen f.fname then false
        else (
          Hashtbl.replace seen f.fname ();
          true))
      (specialize (!lifted @ !funcs))
  in
  {
    pfuncs;
    pstructs = !structs;
    pclasses = !classes;
    pinterfaces = !interfaces;
    piface_sigs = !iface_sigs;
    pinit;
    pglobals = List.rev !globals;
    pconsts = List.rev !consts;
    pentry = input.entry;
  }
