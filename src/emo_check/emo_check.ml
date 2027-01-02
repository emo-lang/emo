(* The gradual type checker. Type declarations are optional except on
   signatures; code without them stays [Unknown] and only certain errors
   are reported — every diagnostic must be provable from known types.
   Codes are E4xxx for errors and W4xxx for warnings. *)

module Ast = Emo_ast

(* The checker's type language. *)
type t =
  | Unknown
  | AnyType
  | BlockType
  | TypedBlockType of t list * t
  | Void
  | Int64
  | Byte
  | Float64
  | Bool
  | Char
  | String
  | Bytes
  | Pid
  | Ref (* the GC heap's rooted cell (docs/gc-heap.md) *)
  | TcpConn
  | TcpListener
  | UdpSocket
  | StructType of string * t list
  (* an instance of the struct, by its qualified display name, carrying the
     struct's type arguments when it declares type parameters: one entry per
     parameter, [Unknown] where a use has not settled it, and none for a
     struct that declares none (docs/intro/type-system.md) *)
  | ClassType of string * t list
  | OptionalType of t
  | PNone
  | InterfaceType of string
  | EnumType of string
  | ArrayType of t
  | MapType of t * t
  | TupleType of t list
  | BoxType of t
  | AtomicType of t (* the payload: Int64 or Bool, Unknown until pinned *)
  | ListType of t (* the List deque's element type *)
  | BuilderType of
      t (* ArrayBuilder's element type; Unknown until a push pins it *)
  | FuncType of (string * t) list * t
  | TypeParam of string
  (* one struct's type parameter: in scope only inside the struct that
     declares it, where it stands for the type a use supplies *)
  | SyntaxType
(* the compile-time macro currency (docs/macros.md): legal only in
         a `// #macro` def's signature and body *)

(* A type reference written at a use site: the last dotted segment is the
   type name (UpperCamel); every segment before it names a module
   (lower_snake), so the split is visible in the spelling. *)
let split_type_ref (ref_ : string) : string list * string =
  match List.rev (String.split_on_char '.' ref_) with
  | name :: rev_mod -> (List.rev rev_mod, name)
  | [] -> ([], ref_)

(* How a type is spelled in a diagnostic: the way a use site in the module
   [home] has to spell it. A struct, interface, or enum declared in that
   module goes by its bare name — the way its own declaration names it, so
   "`p` is declared Point, but its initializer is Int64" reads on both
   sides — and one of another module by its qualified path, `shapes.Circle`,
   which is how the use site reaches it. [to_string] is the fully qualified
   spelling, for everywhere a name is a key rather than a message. *)
let is_callback_type (t : t) : bool =
  match t with BlockType | TypedBlockType _ -> true | _ -> false

let rec type_text home = function
  | Unknown -> "Unknown"
  | AnyType -> "Any"
  | BlockType -> "Block"
  | TypedBlockType (ps, r) ->
      "Block[("
      ^ String.concat ", " (List.map (type_text home) ps)
      ^ "), " ^ type_text home r ^ "]"
  | Void -> "Void"
  | Int64 -> "Int64"
  | Byte -> "Byte"
  | Float64 -> "Float64"
  | Bool -> "Bool"
  | Char -> "Char"
  | String -> "String"
  | Bytes -> "Bytes"
  | SyntaxType -> "Syntax"
  | Pid -> "Pid"
  | Ref -> "Ref"
  | TcpConn -> "TcpConn"
  | TcpListener -> "TcpListener"
  | UdpSocket -> "UdpSocket"
  | StructType (c, []) -> named home c
  | StructType (c, args) ->
      named home c ^ "["
      ^ String.concat ", " (List.map (type_text home) args)
      ^ "]"
  | ClassType (c, []) -> named home c
  | ClassType (c, args) ->
      named home c ^ "["
      ^ String.concat ", " (List.map (type_text home) args)
      ^ "]"
  | OptionalType t -> type_text home t ^ "?"
  | PNone -> "P.none"
  | InterfaceType i -> named home i
  | EnumType e -> named home e
  | ArrayType e -> "Array[" ^ type_text home e ^ "]"
  | MapType (k, v) -> "Map[" ^ type_text home k ^ ", " ^ type_text home v ^ "]"
  | BoxType e -> "Box[" ^ type_text home e ^ "]"
  | AtomicType e -> "Atomic[" ^ type_text home e ^ "]"
  | ListType e -> "List[" ^ type_text home e ^ "]"
  | BuilderType e -> "ArrayBuilder[" ^ type_text home e ^ "]"
  | TupleType ts ->
      "(" ^ String.concat ", " (List.map (type_text home) ts) ^ ")"
  | FuncType (ps, r) ->
      "("
      ^ String.concat ", "
          (List.map (fun (n, t) -> n ^ ": " ^ type_text home t) ps)
      ^ ") -> " ^ type_text home r
  | TypeParam p -> p

(* The bare name of a type declared in [home], its qualified name
   otherwise. *)
and named home q =
  match split_type_ref q with owner, name when owner = home -> name | _ -> q

let to_string (t : t) : string = type_text [] t

type method_info = { mparams : (string * t) list; mret : t; mdef : Ast.fun_def }

type struct_info = {
  cname : string;
  ctype_params : string list;
  (* the struct's type parameters, the names in `[T, U]` after its name —
     empty for a struct that declares none *)
  cinit_params : (string * t) list option;
  cmethods : (string * method_info) list;
  cfields : string list;
}

type ctx = {
  file : string;
  structs : (string, struct_info) Hashtbl.t;
  classes : (string, struct_info) Hashtbl.t;
  interfaces : (string, (string * (string * t) list * t) list) Hashtbl.t;
  enums : (string, string list) Hashtbl.t;
  groups :
    ( string,
      (string * (string * t) list * t) list * (string * t) list )
    Hashtbl.t;
  (* function groups: name -> (defs: name/params/ret, consts: name/type) *)
  funcs : (string, Ast.fun_def) Hashtbl.t;
  diagnostics : Emo_support.Diagnostic.t list ref;
  mutable ret_sink : t list ref;
      (* while checking an arrow block, its return types land here *)
  mutable bare_returns : Emo_support.Span.t list ref;
      (* while checking an arrow block or an init, the bare `return`s land
         here: a block owes a value only when its valued `return`s say so,
         and an `init` never ends early, so both decide after the body *)
  mutable modules : string list list;
      (* every known module path in the project *)
  packages : string list list;
      (* the short-name prefix of every fetched package: a reference inside
         such a package is written against its root and resolves under the
         prefix (`internal.float` inside `json` means `json.internal.float`) *)
  package_deps : (string list * string list) list;
      (* a package prefix → the scoped names it declares in its manifest
         (the root project uses []): a module may name only its own
         package's subtree and its own declared deps *)
  aliases : (string list * string list) list;
      (* module path → the path it resolves to: a package's entry file is
         reachable both as the module an import binds and by its own name
         beside it, and the two are one module — resolution answers the
         path the declarations are keyed by, so both spellings reach the
         same types, members, and refs *)
  current : string list; (* the module being checked *)
  refs : string list list ref; (* module paths referenced by this module *)
  imports : (string * Emo_support.Span.t) list ref;
      (* packages imported by this module, with the import's span *)
  import_shorts : (string * Emo_support.Span.t) list ref;
      (* the short names those imports bind, with the import's span —
         `import "json"` binds `json` — set when the item walk opens; a
         local binding, parameter, or group member under one of them wins
         every use its scope sees, so the binding warns (W4002) *)
  package_aliases : string list ref;
      (* the short names a module-level binding has aliased so far in the
         walk (`const os_pkg = os`, the shadow warning's own remedy): a
         package kept alive under another name reads as deliberate, so a
         later binding under its short name stays silent *)
  module_aliases : ((string list * string) * string list) list ref;
      (* module-level `const` aliases of a module (`const st = src.set`),
         keyed by the owning module and the alias name, mapped to the
         normalized target module path: value member access and type
         references alike resolve through them *)
  types : (string * int * int, t) Hashtbl.t;
      (* every checked expression's type, keyed by its span's file and
         start/stop offset pair — a bare start collides whenever
         expressions nest at the same position (a comparison and its
         left operand), and the later check would overwrite the
         earlier type; the file keeps modules whose offsets overlap
         (every module starts near zero) from reading each other's
         types *)
  pdefs : (string list * string, t) Hashtbl.t;
      (* the program's module def signatures, pre-registered beside the
         type tables: (module path, name) → FuncType — a qualified
         `lib.f(x)` call checks its arguments like any other call;
         empty when checking a lone file *)
  pvalues : (string list * string, t) Hashtbl.t;
      (* the program's module const/var types: (module path, name) →
         the initializer's type, so `lib.answer` reads as more than
         Unknown; empty when checking a lone file *)
  field_types : (string * string, t) Hashtbl.t;
      (* the program's struct field types: (qualified struct, field) →
         the type `init` first assigns the field, so `self.width` and
         `ctx.plot_w` read as more than Unknown; a field no `init`
         assigns stays Unknown; empty when checking a lone file *)
  pgroups :
    ( string,
      (string * (string * t) list * t) list * (string * t) list )
    Hashtbl.t;
      (* the program's function groups beside the modules' own (they
         are global at runtime, so another module's group is callable
         by bare name): name → (defs, consts) *)
  program_checked : bool;
      (* whether the program tables are present — a lone-file check
         resolves no cross-file names, so an unknown capitalized name
         stays silent there exactly like every other cross-file gap *)
  macro_ok : bool ref;
      (* the compile-time window: true while a `// #macro` def's signature
         or body is being collected/checked — the only place the `Syntax`
         type and the `Syntax` namespace may be named *)
  in_raise : bool ref;
      (* true while a `raise` operand is being checked — the only place
         `Exception.new` / `Exception.with_data` are admitted: the
         construction's value has no reader but the raise (there is no
         catch), and the compiled targets answer a held construction five
         ways (CHECK.md) *)
  macro_names : (string, unit) Hashtbl.t;
      (* the module's `// #macro` def names, so signature resolution can
         reopen the window without the item at hand *)
  type_params : string list ref;
      (* the type parameters in scope where a type declaration resolves:
         a struct's own `[T, U]` while its signatures and bodies are read,
         empty everywhere else — so `T` names a type inside the struct
         that declares it and is an unknown type outside *)
  type_arg_notes : (string * Emo_support.Span.t * t list) list ref;
      (* what the current statement's calls taught about a named const
         binding's struct type arguments, newest first, as (receiver name,
         call span, the arguments): the Expr_stmt arm of check_stmt reads
         them into a pin, and every other statement drops them unread *)
  target : string;
      (* the compilation target: the capability table gates `foreign
         def` per target (CHECK.md) — `c` honors Int64 directly on
         the C ABI *)
  entry : string list option;
      (* the program's entry module path, when the caller knows it: the
         script-only bindings refuse only there *)
  script_only : (string * Emo_support.Span.t) list ref;
      (* the entry module's plain top-level bindings as (name, span): a
         `var`, a const whose initializer reads another script binding or
         a `do`, and every destructured pattern's names. None of them
         becomes a thunk or a module cell — the lowering keeps each a
         statement-scope local of the entry body — so a def cannot read
         one; the interpreter's dynamic scope is the only lens that could,
         and every compiled target answers with a build or runtime
         failure of its own (E5016 refuses at the read instead). *)
  in_def : bool ref;
      (* true while a def, struct member, or group member body is being
         checked: the only place reading a script-only binding is the
         mistake. A closure written in the script's own statements still
         captures them — it runs in the entry's frame — so the flag stays
         false there. *)
  in_deferred : bool ref;
      (* true while an arrow block's body is being checked: its reads
         happen at call time, not while the statement that wrote it runs,
         so the script's def-order rule (E3002) does not judge them. A
         `do` runs now and stays judged. *)
  script_def_order : (string * Emo_support.Span.t * int) list ref;
      (* the entry script's defs in file order as (name, def span, item
         index). Eval binds each def when the walk reaches it, so a
         statement's own expressions may only name the defs before it —
         the pre-bound env exists for the bodies' mutual visibility, and
         this table is the order that courtesy hides. *)
  script_stmt_pos : int ref;
      (* the item index of the entry script's statement being checked;
         -1 outside one *)
  script_stmt_rebinds : (string * int) list ref;
      (* the entry script's statement bindings so far as (name, item
         index). A statement binding — const or var — redefines the name
         in the eval frame from its own statement on, shadowing any
         pre-bound def; a same-span rebind keeps the def's span in the
         env, so the span test alone cannot tell the shadow from the
         shadowed. *)
  open_bindings : (string * int * int, unit) Hashtbl.t;
      (* the const bindings born from an empty array literal or an empty
         List constructor (and their aliases), keyed by the binding's
         span: the first append or push may settle the element type on
         one of these, and nowhere else *)
  clashed_arrays : (Emo_support.Span.t, unit) Hashtbl.t;
      (* the array literals already refused for elements that share no
         type — their site's read of a declared element type adds nothing
         and stays silent for them *)
}

let report ?hint ctx span code message =
  ctx.diagnostics :=
    Emo_support.Diagnostic.
      { severity = Error; code = Some code; message; span; hint }
    :: !(ctx.diagnostics)

(* A warning is provable exactly like an error and refuses nothing: the
   program compiles and runs, and the command reports it. *)
let warn ?hint ctx span code message =
  ctx.diagnostics :=
    Emo_support.Diagnostic.
      { severity = Warning; code = Some code; message; span; hint }
    :: !(ctx.diagnostics)

(* The internal rule is a path rule: a type declared in an
   `internal/`-private module resolves only within its subtree — the same
   rule the reference graph enforces for values (E5001). *)
let internal_type_violation ctx (owner : string list) : bool =
  let rec private_root before = function
    | "internal" :: _ -> Some (List.rev before)
    | seg :: rest -> private_root (seg :: before) rest
    | [] -> None
  in
  match private_root [] owner with
  | None -> false
  | Some root ->
      not
        (List.length ctx.current >= List.length root
        && List.for_all2 String.equal root
             (List.take (List.length root) ctx.current))

(* The `internal` subtree rule's one seat: the resolver every qualified
   name flows through reports the violation at its own use site — the
   message names the owning module, kind-neutral, because the same dot
   path serves an annotation and a value read alike — and the project
   graph's module-level privacy pass retired with this coverage: the
   type-annotation edges the cycle pass needs would otherwise
   double-report what the use site already names. The graph keeps its
   cycle job whole. *)
let check_internal_type_path ctx span owner =
  if internal_type_violation ctx owner then
    report ctx span "E5001"
      (Printf.sprintf
         "module `%s` cannot reference `%s`: `internal` is subtree-private"
         (String.concat "." ctx.current)
         (String.concat "." owner))

(* The bare-name shapes (an identifier resolving to a module whole, no
   dotted path probing types ahead of the value read) ride the same
   seat. *)
let check_internal_value_path ctx span (target : string list) =
  check_internal_type_path ctx span target

(* ---- Module-path resolution (shared by value and type references) ---- *)
(* A module path is known when some declared module lives at or below it. *)
let module_prefix_known ctx path =
  List.exists
    (fun m ->
      List.length path <= List.length m
      && List.for_all2 String.equal path (List.take (List.length path) m))
    ctx.modules

(* The package a module belongs to: the registered short-name prefix that
   is a prefix of its path, or [] for the project's own tree. *)
let package_of_path ~(packages : string list list) (path : string list) :
    string list =
  match
    List.find_opt
      (fun pkg ->
        List.length pkg <= List.length path
        && List.take (List.length pkg) path = pkg)
      packages
  with
  | Some pkg -> pkg
  | None -> []

let package_of ctx (path : string list) : string list =
  package_of_path ~packages:ctx.packages path

(* A reference inside a package is written against the package root
   (`internal.float` in `json.emo`), so resolve it under the current
   package's prefix first; absolute paths are resolved only when visible
   (see [visible]). *)
let deps_of ctx (pkg : string list) : string list =
  match List.assoc_opt pkg ctx.package_deps with Some ds -> ds | None -> []

(* A declared dependency's scoped name (`acme/json_tools`) has the short
   name as its module-path prefix. *)
let dep_prefix (name : string) : string list =
  match String.index_opt name '/' with
  | Some i -> [ String.sub name (i + 1) (String.length name - i - 1) ]
  | None -> [ name ]

let dep_prefixes_of ctx pkg = List.map dep_prefix (deps_of ctx pkg)

let is_prefix (a : string list) (path : string list) : bool =
  List.length a <= List.length path && List.take (List.length a) path = a

(* A module in package [pkg] may name its own subtree and its own declared
   deps. The root project ([]) also sees its own modules — a top-level
   module not under any package prefix — plus its direct deps, so it cannot
   reach a transitive dependency it never declared. *)
let visible_pkg ~(packages : string list list)
    ~(package_deps : (string list * string list) list) ~(pkg : string list)
    (path : string list) : bool =
  let deps =
    match List.assoc_opt pkg package_deps with Some ds -> ds | None -> []
  in
  let dep_prefixes = List.map dep_prefix deps in
  if pkg = [] then
    (not (List.exists (fun q -> is_prefix q path) packages))
    || List.exists (fun d -> is_prefix d path) dep_prefixes
  else
    is_prefix pkg path || List.exists (fun d -> is_prefix d path) dep_prefixes

let visible ctx (pkg : string list) (path : string list) : bool =
  visible_pkg ~packages:ctx.packages ~package_deps:ctx.package_deps ~pkg path

let visible_path ~(packages : string list list)
    ~(package_deps : (string list * string list) list) ~(current : string list)
    (path : string list) : bool =
  visible_pkg ~packages ~package_deps
    ~pkg:(package_of_path ~packages current)
    path

(* The external macros visible from [current] under the same package rule:
   own subtree plus declared deps, the root project's own modules plus its
   direct deps. *)
let visible_macros ~(packages : string list list)
    ~(package_deps : (string list * string list) list) ~(current : string list)
    (macros : ((string list * string) * Ast.fun_def) list) :
    ((string list * string) * Ast.fun_def) list =
  List.filter
    (fun ((mpath, _), _) -> visible_path ~packages ~package_deps ~current mpath)
    macros

(* How the current module's enclosing package is named in a diagnostic. *)
let package_label ctx : string =
  match package_of ctx ctx.current with
  | [] -> "the project"
  | pkg -> Printf.sprintf "the package `%s`" (String.concat "." pkg)

(* Normalize a module path to its absolute form: the package-relative form
   first (`internal` in `json.emo` → `json.internal`), then the absolute
   path when it is visible. A path that is an alias answers the one it
   resolves to, which is where the module is registered. [None] when the
   path names no module here. *)
let normalize_module ctx (path : string list) : string list option =
  let path =
    match path with
    | head :: rest -> (
        match List.assoc_opt (ctx.current, head) !(ctx.module_aliases) with
        | Some target -> target @ rest
        | None -> path)
    | [] -> path
  in
  let resolved =
    let pkg = package_of ctx ctx.current in
    if pkg <> [] && module_prefix_known ctx (pkg @ path) then Some (pkg @ path)
    else if module_prefix_known ctx path && visible ctx pkg path then Some path
    else None
  in
  Option.map
    (fun path ->
      match List.assoc_opt path ctx.aliases with
      | Some target -> target
      | None -> path)
    resolved

(* ---- Type references ---- *)

(* The qualified display name a type is keyed by: `sync.WaitGroup`. *)
let qualify_path (owner : string list) (name : string) : string =
  if owner = [] then name else String.concat "." (owner @ [ name ])

(* The number of type parameters struct [q] declares. *)
let struct_arity ctx (q : string) : int =
  match Hashtbl.find_opt ctx.structs q with
  | Some info -> List.length info.ctype_params
  | None -> 0

(* The type of an instance of struct [q] written without type arguments — the
   bare name `Stack`. A struct that declares type parameters answers with one
   [Unknown] per parameter: any arguments, the way a bare `Array` names the
   kind and leaves the element open. *)
let struct_instance_type ctx (q : string) : t =
  StructType (q, List.init (struct_arity ctx q) (fun _ -> Unknown))

(* The type of `self` inside the struct that declares the parameters: the
   struct at its own parameters, so a method body reads `self` as a
   `Stack[T]` for whatever `T` an instance names. *)
let struct_at_own_params (c : Ast.struct_def) (q : string) : t =
  StructType (q, List.map (fun p -> TypeParam p) c.Ast.struct_type_params)

let class_arity ctx (q : string) : int =
  match Hashtbl.find_opt ctx.classes q with
  | Some info -> List.length info.ctype_params
  | None -> 0

let class_instance_type ctx (q : string) : t =
  ClassType (q, List.init (class_arity ctx q) (fun _ -> Unknown))

let class_at_own_params (c : Ast.class_def) (q : string) : t =
  ClassType (q, List.map (fun p -> TypeParam p) c.Ast.class_type_params)

let with_class_type_params ctx (c : Ast.class_def) (body : unit -> 'a) : 'a =
  let was = !(ctx.type_params) in
  ctx.type_params := c.Ast.class_type_params;
  let result = body () in
  ctx.type_params := was;
  result

(* Reads [body] with struct [c]'s own type parameters in scope — its
   signatures and its bodies, where a local annotation may name them. *)
let with_type_params ctx (c : Ast.struct_def) (body : unit -> 'a) : 'a =
  let was = !(ctx.type_params) in
  ctx.type_params := c.Ast.struct_type_params;
  let result = body () in
  ctx.type_params := was;
  result

(* The names a type parameter may not take: the built-in types, which a type
   declaration resolves before it looks at the parameters in scope — a
   parameter wearing one would never be reached. *)
let builtin_type_name (name : string) : bool =
  List.mem name
    [
      "Int64";
      "Byte";
      "Float64";
      "Bool";
      "Char";
      "String";
      "Bytes";
      "Pid";
      "Ref";
      "TcpConn";
      "TcpListener";
      "UdpSocket";
      "Void";
      "Any";
      "Block";
      "Syntax";
      "Array";
      "Map";
      "Box";
      "Atomic";
      "List";
      "ArrayBuilder";
      "R";
      "P";
      "Exception";
    ]

(* Resolves a type reference to its qualified name. A bare name means the
   current module (or a lone file's own declarations); a dotted path is
   resolved relative to the enclosing package first, then absolutely —
   the same rule value references use. [None] when the path names no
   module here or the module declares no such type. *)
let resolve_type_ref ctx span (ref_ : string) : t option =
  let mod_path, name = split_type_ref ref_ in
  (* The built-in `R` enum keeps its bare name, and a lone-file check keys
     its own declarations bare, so a bare lookup may still hit. *)
  if mod_path = [] && Hashtbl.mem ctx.enums name then Some (EnumType name)
  else
    let owner =
      if mod_path = [] then Some ctx.current else normalize_module ctx mod_path
    in
    match owner with
    | None -> None
    | Some owner ->
        check_internal_type_path ctx span owner;
        let q = qualify_path owner name in
        let found =
          if Hashtbl.mem ctx.structs q then Some (struct_instance_type ctx q)
          else if Hashtbl.mem ctx.classes q then
            Some (class_instance_type ctx q)
          else if Hashtbl.mem ctx.interfaces q then Some (InterfaceType q)
          else if Hashtbl.mem ctx.enums q then Some (EnumType q)
          else None
        in
        (* A qualified type reference loads the owning module like a value
           reference does, so it rides the same graph (CHECK.md, E5003) — but
           only when the type exists there. A phantom type must not draw a
           module edge that can manufacture an E5003 cycle on top of the
           E4005 it already reports. A self-reference is not an edge. *)
        (match found with
        | Some _ when owner <> ctx.current -> ctx.refs := owner :: !(ctx.refs)
        | _ -> ());
        found

(* Type declarations resolve names through the collected declarations; an
   unknown name is a certain error (the declaration can never hold). *)
(* [lenient] marks block-parameter positions: a bare name unknown in this
   module may name a type from the library consuming the block, so a bare
   unknown name narrows to Unknown instead of reporting E4005. A dotted
   `module.Type` path explicitly names its owner module and must resolve
   to a declared type there — never silently [Unknown]. Definitions and
   non-block types are strict on bare names too. *)
(* The atomic payload scope (CHECK.md, the atomic memory model): the two
   scalars the op set covers, plus `Bytes` — the cell's load, store,
   exchange, and compare_exchange are value-generic, and `Bytes.new`'s
   constructor rule makes the buffer a real payload the constructor form
   carries (T83.3). The read-modify-write ops stay the two scalars': they
   refuse through the op rules on an `Atomic[Bytes]`. Unknown stays
   silent — inference has not pinned the cell yet. *)
let atomic_payload_ok = function
  | Int64 | Bool | Bytes | Unknown -> true
  | _ -> false

let refuse_atomic_payload ctx span (payload : t) =
  report ctx span "E4027"
    (Printf.sprintf
       "`Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `%s`"
       (type_text ctx.current payload))

let rec decl_to_type ?(lenient = false) ctx
    ({ Ast.type_span = span; type_desc; _ } : Ast.type_decl) =
  match type_desc with
  | Ast.Named_type "Int64" -> Int64
  | Ast.Named_type "Byte" -> Byte
  | Ast.Named_type "Float64" -> Float64
  | Ast.Named_type "Bool" -> Bool
  | Ast.Named_type "Char" -> Char
  | Ast.Named_type "String" -> String
  | Ast.Named_type "Bytes" -> Bytes
  | Ast.Named_type "Pid" -> Pid
  | Ast.Named_type "Ref" -> Ref
  | Ast.Named_type "TcpConn" -> TcpConn
  | Ast.Named_type "TcpListener" -> TcpListener
  | Ast.Named_type "UdpSocket" -> UdpSocket
  | Ast.Named_type "Void" -> Void
  | Ast.Named_type "Any" -> AnyType
  | Ast.Named_type "Block" -> BlockType
  | Ast.Named_type "Syntax" ->
      if not !(ctx.macro_ok) then
        report ctx span "E4301"
          "`Syntax` is a compile-time type — it is spelled only inside a `// \
           #macro` def";
      SyntaxType
  | Ast.Named_type "Box" -> BoxType Unknown
  | Ast.Named_type "Atomic" -> AtomicType Unknown
  | Ast.Named_type "List" ->
      report ctx span "E4005" "`List` takes one type argument: List[T]";
      ListType Unknown
  | Ast.Named_type "ArrayBuilder" -> BuilderType Unknown
  | Ast.Named_type "Map" -> MapType (Unknown, Unknown)
  | Ast.Named_type "Array" ->
      report ctx span "E4005" "`Array` takes one type argument: Array[T]";
      ArrayType Unknown
  | Ast.Named_type name -> (
      if
        (* A type parameter in scope stands before any program type of the
         same name: inside the struct that declares it, the name is the
         parameter. *)
        List.mem name !(ctx.type_params)
      then TypeParam name
      else
        match resolve_type_ref ctx span name with
        | Some t -> t
        | None ->
            if lenient && fst (split_type_ref name) = [] then Unknown
            else (
              report ctx span "E4005" (Printf.sprintf "unknown type `%s`" name);
              Unknown))
  | Ast.Applied_type ("Block", args) -> (
      match args with
      | [ { Ast.type_desc = Ast.Tuple_type params; _ }; ret_decl ] ->
          TypedBlockType
            ( List.map (decl_to_type ~lenient ctx) params,
              decl_to_type ~lenient ctx ret_decl )
      | [ _; ret_decl ] ->
          report ctx span "E4005"
            "`Block` with a signature takes `(params), return` — wrap \
             the              parameter types in a tuple, with `()` for none";
          TypedBlockType ([], decl_to_type ~lenient ctx ret_decl)
      | _ ->
          report ctx span "E4005"
            "`Block` with a signature takes two type arguments:              \
             `Block[(params), return]`";
          BlockType)
  | Ast.Applied_type ("Array", [ elem ]) ->
      let et = decl_to_type ~lenient ctx elem in
      if et = Unknown then (
        report ctx span "E4005" "`Array` needs a known element type";
        ArrayType Unknown)
      else ArrayType et
  | Ast.Applied_type ("Map", [ key; value ]) ->
      MapType (decl_to_type ~lenient ctx key, decl_to_type ~lenient ctx value)
  | Ast.Applied_type ("Map", _) ->
      report ctx span "E4005" "`Map` takes two type arguments: Map[Key, Value]";
      Unknown
  | Ast.Applied_type ("Box", [ elem ]) ->
      BoxType (decl_to_type ~lenient ctx elem)
  | Ast.Applied_type ("Atomic", [ elem ]) ->
      let payload = decl_to_type ~lenient ctx elem in
      if atomic_payload_ok payload then AtomicType payload
      else (
        refuse_atomic_payload ctx span payload;
        AtomicType Unknown)
  | Ast.Applied_type ("Atomic", _) ->
      report ctx span "E4005" "`Atomic` takes one type argument: Atomic[T]";
      AtomicType Unknown
  | Ast.Applied_type ("List", [ elem ]) ->
      let et = decl_to_type ~lenient ctx elem in
      if et = Unknown then (
        report ctx span "E4005" "`List` needs a known element type";
        ListType Unknown)
      else ListType et
  | Ast.Applied_type ("List", _) ->
      report ctx span "E4005" "`List` takes one type argument: List[T]";
      ListType Unknown
  | Ast.Applied_type ("ArrayBuilder", [ elem ]) ->
      BuilderType (decl_to_type ~lenient ctx elem)
  | Ast.Applied_type ("ArrayBuilder", _) ->
      report ctx span "E4005"
        "`ArrayBuilder` takes one type argument: ArrayBuilder[T]";
      BuilderType Unknown
  | Ast.Applied_type (name, args) -> (
      (* A struct written with its type arguments — `Stack[Int64]` — is an
         instance whose arguments the checker checks every use against.
         One argument per declared parameter, no more and no fewer; an
         interface, an enum, or a struct without parameters takes none. *)
      match resolve_type_ref ctx span name with
      | Some (StructType (q, _) as bare) ->
          let arity = struct_arity ctx q in
          let got = List.length args in
          if arity = 0 then (
            report ctx span "E4034"
              (Printf.sprintf "struct `%s` takes no type arguments" name);
            bare)
          else if got <> arity then (
            report ctx span "E4034"
              (Printf.sprintf "`%s` takes %d type argument%s, got %d" name arity
                 (if arity = 1 then "" else "s")
                 got);
            bare)
          else StructType (q, List.map (decl_to_type ~lenient ctx) args)
      | Some (ClassType (q, _) as bare) ->
          let arity = class_arity ctx q in
          let got = List.length args in
          if arity = 0 then (
            report ctx span "E4034"
              (Printf.sprintf "class `%s` takes no type arguments" name);
            bare)
          else if got <> arity then (
            report ctx span "E4034"
              (Printf.sprintf "`%s` takes %d type argument%s, got %d" name arity
                 (if arity = 1 then "" else "s")
                 got);
            bare)
          else ClassType (q, List.map (decl_to_type ~lenient ctx) args)
      | Some ((InterfaceType _ | EnumType _) as other) ->
          report ctx span "E4034"
            (Printf.sprintf "`%s` takes no type arguments" name);
          other
      | Some other -> other
      | None ->
          report ctx span "E4005" (Printf.sprintf "unknown type `%s`" name);
          Unknown)
  | Ast.Tuple_type ts -> TupleType (List.map (decl_to_type ~lenient ctx) ts)
  | Ast.Optional_type inner -> (
      match decl_to_type ~lenient ctx inner with
      | ClassType (q, args) -> OptionalType (ClassType (q, args))
      | Unknown when lenient -> OptionalType Unknown
      | Unknown -> Unknown
      | other ->
          report ctx span "E4004"
            (Printf.sprintf
               "optional `?` applies only to class references, got %s"
               (type_text ctx.current other));
          Unknown)

(* ---- Type parameters (docs/intro/type-system.md) ----

   A struct's type parameters stand in its signatures as [TypeParam]; an
   instance of the struct carries one argument per parameter. The three
   below move between the two: what an argument's type teaches about the
   parameters, the parameters replaced by one instance's arguments, and an
   instance's unset arguments filled with what a call taught. *)

(* What an argument's type teaches about the type parameters, read against
   the parameter's declared type: `v T` met by an Int64 settles T, and so
   does `items List[T]` met by a `List[String]`. [Unknown] on either side
   teaches nothing — the gradual rule — and so does a shape that does not
   match. *)
let rec infer_type_args (params : string list) (declared : t) (actual : t) :
    (string * t) list =
  match (declared, actual) with
  | TypeParam p, _ when List.mem p params && actual <> Unknown ->
      [ (p, actual) ]
  | Unknown, _ | _, Unknown -> []
  | ListType d, ListType a
  | ArrayType d, ArrayType a
  | BoxType d, BoxType a
  | BuilderType d, BuilderType a
  | AtomicType d, AtomicType a ->
      infer_type_args params d a
  | MapType (dk, dv), MapType (ak, av) ->
      infer_type_args params dk ak @ infer_type_args params dv av
  | TupleType ds, TupleType as_ when List.length ds = List.length as_ ->
      List.concat (List.map2 (infer_type_args params) ds as_)
  | StructType (c, ds), StructType (c', as_)
    when String.equal c c' && List.length ds = List.length as_ ->
      List.concat (List.map2 (infer_type_args params) ds as_)
  | ClassType (c, ds), ClassType (c', as_)
    when String.equal c c' && List.length ds = List.length as_ ->
      List.concat (List.map2 (infer_type_args params) ds as_)
  | OptionalType d, OptionalType a -> infer_type_args params d a
  | FuncType (dps, dr), FuncType (aps, ar)
    when List.length dps = List.length aps ->
      List.concat
        (List.map2 (fun (_, d) (_, a) -> infer_type_args params d a) dps aps)
      @ infer_type_args params dr ar
  | TypedBlockType (dps, dr), FuncType (aps, ar)
    when List.length dps = List.length aps ->
      List.concat
        (List.map2 (fun d (_, a) -> infer_type_args params d a) dps aps)
      @ infer_type_args params dr ar
  | FuncType (dps, dr), TypedBlockType (aps, ar)
    when List.length dps = List.length aps ->
      List.concat
        (List.map2 (fun (_, d) a -> infer_type_args params d a) dps aps)
      @ infer_type_args params dr ar
  | TypedBlockType (dps, dr), TypedBlockType (aps, ar)
    when List.length dps = List.length aps ->
      List.concat (List.map2 (fun d a -> infer_type_args params d a) dps aps)
      @ infer_type_args params dr ar
  | _ -> []

(* The parameters replaced by one instance's arguments, throughout a
   signature's type: `push(v T)` of a `Stack[Int64]` takes an Int64. An
   argument the instance has not settled is [Unknown], so the check it
   gates stays silent. *)
let subst_type_params (params : string list) (args : t list) (t : t) : t =
  if List.length params <> List.length args then t
  else
    let binding = List.combine params args in
    let rec sub = function
      | TypeParam p as tp -> (
          match List.assoc_opt p binding with Some a -> a | None -> tp)
      | StructType (c, ds) -> StructType (c, List.map sub ds)
      | ClassType (c, ds) -> ClassType (c, List.map sub ds)
      | OptionalType t -> OptionalType (sub t)
      | ArrayType e -> ArrayType (sub e)
      | MapType (k, v) -> MapType (sub k, sub v)
      | TupleType ts -> TupleType (List.map sub ts)
      | BoxType e -> BoxType (sub e)
      | AtomicType e -> AtomicType (sub e)
      | ListType e -> ListType (sub e)
      | BuilderType e -> BuilderType (sub e)
      | FuncType (ps, r) ->
          FuncType (List.map (fun (n, pt) -> (n, sub pt)) ps, sub r)
      | TypedBlockType (ps, r) -> TypedBlockType (List.map sub ps, sub r)
      | other -> other
    in
    sub t

(* An instance's arguments with what a call taught filled in: an argument
   the use had not settled ([Unknown]) takes the type learned there, and
   one already settled keeps its own — the call's arguments are then
   checked against it, so a second, different type is the ordinary
   argument mismatch. *)
let settle_type_args (params : string list) (args : t list)
    (learned : (string * t) list) : t list =
  if List.length params <> List.length args then args
  else
    List.map2
      (fun p a ->
        match (a, List.assoc_opt p learned) with
        | Unknown, Some fresh -> fresh
        | _ -> a)
      params args

(* A method's signature read at one instance: the parameters replaced by
   the instance's arguments. *)
let instance_method_type (info : struct_info) (targs : t list)
    (mi : method_info) : t =
  FuncType
    ( List.map
        (fun (n, pt) -> (n, subst_type_params info.ctype_params targs pt))
        mi.mparams,
      subst_type_params info.ctype_params targs mi.mret )

(* The checker's view of one struct declaration: its type parameters, init
   parameters, method signatures, field names. Shared by module collection
   and the program's type pre-registration. The struct's own type parameters
   are in scope while its signatures resolve, so a method may name them. *)
let struct_info_of ctx (c : Ast.struct_def) : struct_info =
  List.iter
    (fun p ->
      if builtin_type_name p then
        report ctx c.Ast.struct_span "E4035"
          (Printf.sprintf
             "the type parameter `%s` names a built-in type; a type parameter \
              needs a name of its own"
             p))
    c.Ast.struct_type_params;
  let methods, cinit_params =
    with_type_params ctx c (fun () ->
        let methods =
          List.map
            (fun d ->
              let mret =
                match d.Ast.def_return with
                | Some r -> decl_to_type ctx r
                | None ->
                    if String.equal d.Ast.def_name "init" then Unknown
                    else Void (* a method with no type declaration *)
              in
              ( d.Ast.def_name,
                {
                  mparams =
                    List.map
                      (fun p ->
                        (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
                      d.Ast.def_params;
                  mret;
                  mdef = d;
                } ))
            c.Ast.struct_methods
        in
        let cinit_params =
          Option.map
            (fun init ->
              List.map
                (fun p -> (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
                init.Ast.def_params)
            c.Ast.struct_init
        in
        (methods, cinit_params))
  in
  {
    cname = qualify_path ctx.current c.Ast.struct_name;
    ctype_params = c.Ast.struct_type_params;
    cinit_params;
    cmethods = methods;
    cfields = List.map (fun f -> f.Ast.field_name) c.Ast.struct_fields;
  }

let class_info_of ctx (c : Ast.class_def) : struct_info =
  List.iter
    (fun p ->
      if builtin_type_name p then
        report ctx c.Ast.class_span "E4035"
          (Printf.sprintf
             "the type parameter `%s` names a built-in type; a type parameter \
              needs a name of its own"
             p))
    c.Ast.class_type_params;
  let methods, cinit_params =
    with_class_type_params ctx c (fun () ->
        let methods =
          List.map
            (fun d ->
              let mret =
                match d.Ast.def_return with
                | Some r -> decl_to_type ctx r
                | None ->
                    if String.equal d.Ast.def_name "init" then Unknown else Void
              in
              ( d.Ast.def_name,
                {
                  mparams =
                    List.map
                      (fun p ->
                        (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
                      d.Ast.def_params;
                  mret;
                  mdef = d;
                } ))
            c.Ast.class_methods
        in
        let cinit_params =
          Option.map
            (fun init ->
              List.map
                (fun p -> (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
                init.Ast.def_params)
            c.Ast.class_init
        in
        (methods, cinit_params))
  in
  {
    cname = qualify_path ctx.current c.Ast.class_name;
    ctype_params = c.Ast.class_type_params;
    cinit_params;
    cmethods = methods;
    cfields = List.map (fun f -> f.Ast.field_name) c.Ast.class_fields;
  }

(* One suggestion for a misspelled member: the closest declared name
   within two edits — `to_str` for `to_string`, `lenght` for `length`. *)
let near_miss (name : string) (declared : string list) : string option =
  let levenshtein a b =
    let n = String.length a and m = String.length b in
    let prev = Array.make (m + 1) 0 and cur = Array.make (m + 1) 0 in
    Array.iteri (fun j v -> prev.(j) <- j) prev;
    for i = 1 to n do
      cur.(0) <- i;
      for j = 1 to m do
        let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
        cur.(j) <-
          min (min (cur.(j - 1) + 1) (prev.(j) + 1)) (prev.(j - 1) + cost)
      done;
      Array.blit cur 0 prev 0 (m + 1)
    done;
    prev.(m)
  in
  let rec best acc = function
    | [] -> acc
    | d :: rest ->
        if String.equal d name then best acc rest
        else
          let dist = levenshtein name d in
          if dist <= 2 then
            match acc with
            | Some (_, da) when da <= dist -> best acc rest
            | _ -> best (Some (d, dist)) rest
          else best acc rest
  in
  match best None declared with Some (d, _) -> Some d | None -> None

(* The checker's view of one interface declaration: the required method
   signatures. *)
let interface_sigs_of ctx (i : Ast.interface_def) :
    (string * (string * t) list * t) list =
  List.map
    (fun s ->
      let ret = decl_to_type ctx s.Ast.sig_return in
      ( s.Ast.sig_name,
        List.map
          (fun p -> (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
          s.Ast.sig_params,
        ret ))
    i.Ast.interface_methods

(* The built-in enums: whichever table a check answers declaration lookups
   from carries them, whether or not any module declares an enum. *)
let seed_r_enum (enums : (string, string list) Hashtbl.t) =
  Hashtbl.replace enums "R" [ "ok"; "error" ];
  Hashtbl.replace enums "P" [ "none" ]

(* The functions every program sees built in, the same on every target:
   name, parameters, result. The base environment binds them, and no def
   of a program may take one of their names. *)
let builtin_functions : (string * (string * t) list * t) list =
  [
    ("println", [ ("value", Unknown) ], Unknown);
    ("printf", [ ("format", String); ("data", Unknown) ], Void);
    ("self_pid", [], Pid);
    ("halt", [], Unknown);
    ("fence", [], Void);
    ("expect_equal", [ ("expected", Unknown); ("actual", Unknown) ], Void);
    ("expect_true", [ ("value", Unknown) ], Void);
    ("expect_false", [ ("value", Unknown) ], Void);
    ("expect_fail", [ ("message", String) ], Void);
  ]

(* The E4023 refusal: a declaration named for something the program sees
   built in would shadow the very thing its name promises. *)
let report_reserved ctx span kind name what =
  report ctx span "E4023"
    (Printf.sprintf "the %s name `%s` is reserved for %s; rename the %s" kind
       name what kind)

(* The two names every program sees built in: the result enum `R` and the
   exception struct `Exception`. A declaration taking either would shadow
   the very thing its name promises — refused at the declaration. *)
let reserved_name ctx span kind name =
  match name with
  | "R" -> report_reserved ctx span kind name "the built-in `R` enum"
  | "P" -> report_reserved ctx span kind name "the built-in `P` enum"
  | "Exception" ->
      report_reserved ctx span kind name "the built-in `Exception` struct"
  | _ -> ()

(* The memory doors (docs/raw-memory.md, docs/gc-heap.md): built-in
   functions that only some targets bind — raw memory with riscv64 alone,
   the GC heap with the interpreter run, c, and riscv64. Their binding
   tables sit below the environment they ride in (`raw_mem_bindings`,
   `gc_heap_bindings`); this list carries their names up to the rule, and
   holds each back on every target, bound there or not — a package names
   several targets, and a def is not legal on one and refused on
   another. The test suite keeps the list and the two tables one set. *)
let memory_doors : string list =
  [
    "peek8";
    "poke8";
    "peek64";
    "poke64";
    "peek32";
    "poke32";
    "device_wait";
    "device_wake";
    "ecall";
    "user_spawn";
    "user_replace";
    "gate_reply";
    "gate_reply_waiting";
    "gate_post";
    "pid_num";
    "pid_at";
    "sfence";
    "fork_self";
    "heap_new";
    "heap_load";
    "heap_store";
    "heap_carve";
    "heap_release";
    "heap_float_bits";
    "heap_bits_float";
    "float_array_get";
    "float_array_set";
    "heap_rebind";
    "heap_slide";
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
  ]

(* A def — at the top level, as a method, a group member, a `foreign def`,
   or an interface's method signature — takes none of the built-in
   functions' names, the memory doors' included, and neither does a const
   or a var: a function bound under one would answer the bare calls the
   built-in is there for. *)
let builtin_function (name : string) : bool =
  List.exists (fun (n, _, _) -> String.equal n name) builtin_functions
  || List.mem name memory_doors

let reserved_function_name ctx span kind name =
  if builtin_function name then
    report_reserved ctx span kind name
      (Printf.sprintf "the built-in `%s` function" name)

let collect ctx (items : Ast.item list) : unit =
  (* The duplicate refusal a module's top level owes, the same scan
     `check_struct` runs over methods: the name-keyed tables the defs feed
     replace silently, so the second def of a name a module already
     defines overwrote the first on every engine without a word. The def
     is refused where it stands, beside the one it collides with; a
     `foreign def` rides the same table and the same rule. *)
  let seen_defs = Hashtbl.create 8 in
  let note_def span kind name =
    match Hashtbl.find_opt seen_defs name with
    | Some (first, first_kind) ->
        report ctx span "E4039"
          (Printf.sprintf
             "the %s `%s` is defined twice in this module — the %s at %s came \
              first"
             kind name first_kind
             (Emo_support.Span.to_string first))
          ~hint:
            "a module holds one def per name; give the second its own name, or \
             delete it"
    | None -> Hashtbl.replace seen_defs name (span, kind)
  in
  List.iter
    (fun item ->
      match item.Ast.item_desc with
      | Ast.Item_def d ->
          reserved_function_name ctx d.Ast.def_span "def" d.Ast.def_name;
          note_def d.Ast.def_span "def" d.Ast.def_name;
          let is_macro =
            List.exists
              (fun d -> d.Ast.directive_desc = Ast.Role_macro)
              item.Ast.directives
          in
          if is_macro then begin
            (* The macro shape (docs/macros.md): zero or more leading
               compile-time scalar parameters, exactly one trailing `Syntax`
               parameter (the decorated tree), and a `Syntax` result. *)
            let syntax_type = function
              | { Ast.type_desc = Ast.Named_type "Syntax"; _ } -> true
              | _ -> false
            in
            let scalar_type = function
              | {
                  Ast.type_desc =
                    Ast.Named_type
                      ("Int64" | "String" | "Bool" | "Float64" | "Byte" | "Char");
                  _;
                } ->
                  true
              | _ -> false
            in
            let rec shaped = function
              | [] -> false
              | [ p ] -> syntax_type p.Ast.param_type
              | p :: rest -> scalar_type p.Ast.param_type && shaped rest
            in
            let shaped =
              shaped d.Ast.def_params
              &&
              match d.Ast.def_return with
              | Some rt -> syntax_type rt
              | None -> false
            in
            if not shaped then
              report ctx d.Ast.def_span "E4302"
                (Printf.sprintf
                   "the macro `%s` must take scalar compile-time parameters \
                    followed by exactly one `Syntax` parameter, and return \
                    `Syntax`"
                   d.Ast.def_name)
          end;
          ctx.macro_ok := is_macro;
          List.iter
            (fun p -> ignore (decl_to_type ctx p.Ast.param_type))
            d.Ast.def_params;
          Option.iter (fun r -> ignore (decl_to_type ctx r)) d.Ast.def_return;
          ctx.macro_ok := false;
          if is_macro then Hashtbl.replace ctx.macro_names d.Ast.def_name ();
          Hashtbl.replace ctx.funcs d.Ast.def_name d
      | Ast.Item_struct c ->
          reserved_name ctx c.Ast.struct_span "struct" c.Ast.struct_name;
          List.iter
            (fun m ->
              reserved_function_name ctx m.Ast.def_span "method" m.Ast.def_name)
            c.Ast.struct_methods;
          Hashtbl.replace ctx.structs
            (qualify_path ctx.current c.Ast.struct_name)
            (struct_info_of ctx c)
      | Ast.Item_class c ->
          reserved_name ctx c.Ast.class_span "class" c.Ast.class_name;
          List.iter
            (fun m ->
              reserved_function_name ctx m.Ast.def_span "method" m.Ast.def_name)
            c.Ast.class_methods;
          Hashtbl.replace ctx.classes
            (qualify_path ctx.current c.Ast.class_name)
            (class_info_of ctx c)
      | Ast.Item_interface i ->
          reserved_name ctx i.Ast.interface_span "interface"
            i.Ast.interface_name;
          List.iter
            (fun s ->
              reserved_function_name ctx s.Ast.sig_span "method" s.Ast.sig_name)
            i.Ast.interface_methods;
          (* The same duplicate refusal a struct's methods get: the sig
             table keys by name, so the second sig replaced the first
             silently. Reported here, in the module's own collection, so
             the pre-registration pass's re-read of the same declaration
             answers once. *)
          let seen = Hashtbl.create 8 in
          List.iter
            (fun s ->
              match Hashtbl.find_opt seen s.Ast.sig_name with
              | Some first ->
                  report ctx s.Ast.sig_span "E4039"
                    (Printf.sprintf
                       "the method `%s` is declared twice on interface `%s` — \
                        the sig at %s came first"
                       s.Ast.sig_name i.Ast.interface_name
                       (Emo_support.Span.to_string first))
                    ~hint:
                      "an interface holds one sig per name; give the second \
                       its own name, or delete it"
              | None -> Hashtbl.replace seen s.Ast.sig_name s.Ast.sig_span)
            i.Ast.interface_methods;
          Hashtbl.replace ctx.interfaces
            (qualify_path ctx.current i.Ast.interface_name)
            (interface_sigs_of ctx i)
      | Ast.Item_enum e ->
          reserved_name ctx e.Ast.enum_span "enum" e.Ast.enum_name;
          Hashtbl.replace ctx.enums
            (qualify_path ctx.current e.Ast.enum_name)
            (List.map (fun m -> m.Ast.member_name) e.Ast.enum_members)
      | Ast.Item_emo_group g ->
          reserved_name ctx g.Ast.group_span "group" g.Ast.group_name;
          List.iter
            (fun d ->
              reserved_function_name ctx d.Ast.def_span "def" d.Ast.def_name)
            g.Ast.group_defs;
          (* the group name must not collide with a module path; the
             members register in check_items once expressions can be
             checked *)
          if
            List.exists
              (fun m ->
                match m with seg :: _ -> seg = g.Ast.group_name | [] -> false)
              ctx.modules
          then
            report ctx g.Ast.group_span "E4010"
              (Printf.sprintf
                 "the group name `%s` is already a module in this project"
                 g.Ast.group_name)
      | Ast.Item_foreign f ->
          (* The capability table (CHECK.md): the c target honors Int64
             directly on the C ABI alongside the marshaled scalars, and
             takes Void as a foreign RETURN — the shape of a
             fire-and-forget C call; a Void parameter stays meaningless.
             Compound data crosses as a struct shape (CHECK.md
             2026-10-11): a tuple marshals its element types in order
             and a struct instance marshals its init-assigned fields,
             both by value, with recursion through nested tuples. A
             single-method interface is the callback pair. Bytes crosses
             as a borrowed view on the c target alone (CHECK.md
             2026-11-12, emo-db D10): the C side gets {data, len} for the
             duration of the call and never retains it; a Bytes return
             stays refused — a read takes a caller-owned out-parameter.
             Every other backend takes Float64/String/Bool only. The
             interpreter takes a declaration the way the c target does:
             a run checks as the interpreter target (the GC heap family
             admits there and nowhere else), and a foreign def is inert
             there until a call reaches it, refused at the call (E3009) —
             checked as any other target, a package holding one native
             module could not run a module that never reaches it. *)
          reserved_function_name ctx f.Ast.foreign_span "foreign def"
            f.Ast.foreign_name;
          note_def f.Ast.foreign_span "foreign def" f.Ast.foreign_name;
          let native = ctx.target = "c" || ctx.target = "interpreter" in
          let ffi_ok = function
            | Ast.Named_type "Float64"
            | Ast.Named_type "String"
            | Ast.Named_type "Bool" ->
                true
            | Ast.Named_type "Int64" | Ast.Named_type "Bytes" -> native
            | _ -> false
          in
          let ffi_return_ok = function
            | Ast.Named_type "Float64"
            | Ast.Named_type "String"
            | Ast.Named_type "Bool" ->
                true
            | Ast.Named_type "Int64" | Ast.Named_type "Void" -> native
            | _ -> false
          in
          (* The struct shape tier: a field is a marshaling scalar or a
             tuple of the same tier (the recursion is the nesting). *)
          let rec ffi_field_ty_ok = function
            | Float64 | String | Bool | Int64 -> true
            | TupleType ts -> List.for_all ffi_field_ty_ok ts
            | _ -> false
          in
          let rec ffi_field_desc_ok = function
            | Ast.Named_type ("Float64" | "String" | "Bool" | "Int64") -> true
            | Ast.Tuple_type ts ->
                List.for_all (fun t -> ffi_field_desc_ok t.Ast.type_desc) ts
            | _ -> false
          in
          let allowed =
            if native then
              "Float64, String, Bool, Int64, Bytes, a single-method interface, \
               or a struct shape (a tuple of marshaling types, or a carrier \
               struct)"
            else "Float64, String, or Bool"
          in
          let allowed_return =
            if native then
              "Float64, String, Bool, Int64, Void, or a tuple of marshaling \
               types"
            else "Float64, String, or Bool"
          in
          (* The callback contract a named interface must satisfy: one
             method, marshaling-tier parameters, and a return the
             trampoline can hand back across the C ABI. *)
          let callback_ok span name =
            match Hashtbl.find_opt ctx.interfaces name with
            | Some [ (mname, mparams, mret) ] ->
                List.iter
                  (fun (pname, pty) ->
                    match pty with
                    | Float64 | String | Bool | Int64 -> ()
                    | _ ->
                        report ctx span "E4200"
                          (Printf.sprintf
                             "callback method `%s` takes only Float64, String, \
                              Bool, or Int64 parameters (`%s` is %s)"
                             mname pname
                             (type_text ctx.current pty)))
                  mparams;
                if
                  not
                    (match mret with
                    | Float64 | String | Bool | Int64 | Void -> true
                    | _ -> false)
                then
                  report ctx span "E4200"
                    (Printf.sprintf
                       "callback method `%s` must return Float64, String, \
                        Bool, Int64, or Void (it returns %s)"
                       mname
                       (type_text ctx.current mret))
            | Some _ ->
                report ctx span "E4200"
                  (Printf.sprintf
                     "callback interface `%s` must declare exactly one method"
                     name)
            | None -> ()
          in
          (* The carrier-struct contract: the struct's shape is its init
             signature — every field assigns a same-named parameter, in
             order, and every field type stays in the shape tier. *)
          let struct_shape_ok span name =
            match Hashtbl.find_opt ctx.structs name with
            | Some info -> (
                match info.cinit_params with
                | None ->
                    report ctx span "E4200"
                      (Printf.sprintf
                         "carrier struct `%s` has no init — a struct shape \
                          needs at least one field"
                         (named ctx.current name))
                | Some params ->
                    if info.cfields <> List.map (fun (pname, _) -> pname) params
                    then
                      report ctx span "E4200"
                        (Printf.sprintf
                           "carrier struct `%s` must assign each init \
                            parameter to a same-named field, in order — its \
                            shape is its init signature"
                           (named ctx.current name))
                    else
                      List.iter
                        (fun (pname, pty) ->
                          match pty with
                          | ClassType _ | OptionalType _ ->
                              report ctx span "E4200"
                                (Printf.sprintf
                                   "field `%s` of `%s` is a class reference \
                                    and cannot cross the C ABI"
                                   pname name)
                          | _ ->
                              if not (ffi_field_ty_ok pty) then
                                report ctx span "E4200"
                                  (Printf.sprintf
                                     "field `%s` of `%s` marshals only \
                                      Float64, String, Bool, or Int64 (nested \
                                      tuples included), not %s"
                                     pname name
                                     (type_text ctx.current pty)))
                        params)
            | None -> ()
          in
          let struct_tuple_ok span desc =
            if not (ffi_field_desc_ok desc) then
              report ctx span "E4200"
                "a struct shape marshals only Float64, String, Bool, or Int64 \
                 fields (nested tuples included)"
          in
          List.iter
            (fun p ->
              ignore (decl_to_type ctx p.Ast.param_type);
              let span = p.Ast.param_type.Ast.type_span in
              match p.Ast.param_type.Ast.type_desc with
              (* A named parameter type resolves the way any other type
                 reference does — `Greeter` written in module `main` is
                 `main.Greeter` — so the contract is looked up under the
                 qualified name the declaration registered. *)
              | Ast.Named_type name when native -> (
                  match resolve_type_ref ctx span name with
                  | Some (InterfaceType q) -> callback_ok span q
                  | Some (StructType (q, _)) -> struct_shape_ok span q
                  | Some (ClassType (q, _)) ->
                      report ctx span "E4200"
                        (Printf.sprintf
                           "class `%s` is a reference object and cannot cross \
                            the C ABI; pass a struct, tuple, or handle instead"
                           (named ctx.current q))
                  | _ ->
                      if not (ffi_ok (Ast.Named_type name)) then
                        report ctx span "E4200"
                          (Printf.sprintf
                             "foreign parameter `%s` must be %s on this target"
                             p.Ast.param_name allowed))
              | Ast.Tuple_type _ as desc when native ->
                  struct_tuple_ok span desc
              | desc ->
                  if not (ffi_ok desc) then
                    report ctx span "E4200"
                      (Printf.sprintf
                         "foreign parameter `%s` must be %s on this target"
                         p.Ast.param_name allowed))
            f.Ast.foreign_params;
          ignore (decl_to_type ctx f.Ast.foreign_return);
          let rspan = f.Ast.foreign_return.Ast.type_span in
          (match f.Ast.foreign_return.Ast.type_desc with
          | Ast.Named_type "Bytes" when native ->
              report ctx rspan "E4200"
                "a Bytes foreign return is refused — take an out-parameter (a \
                 Bytes the C side writes into) instead"
          | Ast.Tuple_type _ as desc when native -> struct_tuple_ok rspan desc
          | Ast.Named_type name when native -> (
              match resolve_type_ref ctx rspan name with
              | Some (ClassType (q, _)) ->
                  report ctx rspan "E4200"
                    (Printf.sprintf
                       "class `%s` is a reference object and cannot be a C ABI \
                        return; return a tuple or struct shape instead"
                       (named ctx.current q))
              | Some ((StructType _ | InterfaceType _) as t) when t <> Unknown
                ->
                  report ctx rspan "E4200"
                    (Printf.sprintf
                       "a compound foreign return crosses as a tuple type — \
                        name the tuple, not `%s`"
                       name)
              | _ ->
                  if not (ffi_return_ok (Ast.Named_type name)) then
                    report ctx rspan "E4200"
                      (Printf.sprintf "foreign return must be %s on this target"
                         allowed_return))
          | Ast.Optional_type _ when native ->
              report ctx rspan "E4200"
                "an optional class reference cannot be a C ABI return"
          | desc ->
              if not (ffi_return_ok desc) then
                report ctx rspan "E4200"
                  (Printf.sprintf "foreign return must be %s on this target"
                     allowed_return));
          (* Call-site checking reuses the def signature. *)
          Hashtbl.replace ctx.funcs f.Ast.foreign_name
            {
              Ast.def_span = f.Ast.foreign_span;
              def_name = f.Ast.foreign_name;
              def_params = f.Ast.foreign_params;
              def_return = Some f.Ast.foreign_return;
              def_body = [];
            }
      | Ast.Item_import _ -> () (* pairing is the driver's job *)
      | Ast.Item_stmt _ -> ())
    items

(* Parses and collects declarations. Parse diagnostics land in
   [ctx.diagnostics] and the item list comes back empty. *)
let analyze ~file ~(source : string) : ctx * Ast.item list =
  let ctx =
    {
      file;
      structs = Hashtbl.create 8;
      classes = Hashtbl.create 8;
      interfaces = Hashtbl.create 8;
      groups = Hashtbl.create 8;
      enums = Hashtbl.create 8;
      funcs = Hashtbl.create 8;
      diagnostics = ref [];
      ret_sink = ref [];
      bare_returns = ref [];
      modules = [];
      packages = [];
      package_deps = [];
      aliases = [];
      current = [];
      refs = ref [];
      imports = ref [];
      import_shorts = ref [];
      package_aliases = ref [];
      module_aliases = ref [];
      types = Hashtbl.create 64;
      pdefs = Hashtbl.create 0;
      pvalues = Hashtbl.create 0;
      field_types = Hashtbl.create 0;
      pgroups = Hashtbl.create 0;
      program_checked = false;
      macro_ok = ref false;
      in_raise = ref false;
      type_params = ref [];
      type_arg_notes = ref [];
      macro_names = Hashtbl.create 4;
      target = "c";
      entry = None;
      script_only = ref [];
      in_def = ref false;
      in_deferred = ref false;
      script_def_order = ref [];
      script_stmt_pos = ref (-1);
      script_stmt_rebinds = ref [];
      open_bindings = Hashtbl.create 16;
      clashed_arrays = Hashtbl.create 16;
    }
  in
  seed_r_enum ctx.enums;
  let parsed = Emo_parser.parse_program_with_diagnostics ~file ~source in
  match parsed with
  | exception Emo_lexer.Error diagnostic ->
      ctx.diagnostics := [ diagnostic ];
      (ctx, [])
  | (_, _ :: _) as failed ->
      let _, diagnostics = failed in
      ctx.diagnostics := diagnostics;
      (ctx, [])
  | items, [] ->
      collect ctx items;
      (ctx, items)

(* Flow environment: an ordered binding list; the depth marks the scope that
   introduced a binding (used by the var-escape check), and the span names
   where the binding was declared (the shadow refusal names both spans). *)
type var_info = {
  vtype : t;
  is_var : bool;
  depth : int;
  span : Emo_support.Span.t;
}

(* Whether this binding was born from an empty array literal or an empty
   List constructor — the one state whose first append or push may settle
   the element type. *)
let is_open_binding ctx (info : var_info) : bool =
  Hashtbl.mem ctx.open_bindings
    ( info.span.Emo_support.Span.file,
      info.span.Emo_support.Span.start,
      info.span.Emo_support.Span.stop )

type env = {
  bindings : (string * var_info) list;
  depth : int;
  ret : t option;
  block_depth : int;
      (* definition depth of the innermost enclosing arrow block, -1 when
         none; a `var` from a shallower scope cannot be captured *)
  frame_base : int;
      (* the depth the current function frame's own bindings live at: a
         block binding shadowing a binding at a shallower depth inside the
         same frame is the silent rebind the checker refuses, while a
         frame's locals shadowing the module's names is ordinary scoping *)
  in_void : bool;
      (* true while checking a function whose return type is Void; a
         valued `return` inside is E4016, and a bare one ends it early *)
  in_init : bool;
      (* true while checking an `init`'s body: the construction is the
         answer, so no `return` can end it — the bare form refuses
         through the `bare_returns` sink after the body, the valued one
         here (E4038); an arrow block resets it, its returns stay its
         own value mechanism *)
  in_function : bool;
      (* true while checking a body a `return` ends — a def, a method,
         an `init`, an arrow block; outside every one, at the module's
         top level, a bare `return` ends the run of statements and a
         valued one is E4033 *)
  loop_depth : int;
      (* nesting depth of enclosing `for`/`while` bodies; `break` and
         `continue` are legal only when it is above zero — an arrow block
         resets it, a closure is not the loop it sits in *)
}

(* The language's own surface: the built-ins, the capability types, and the
   two reserved names — every program sees them, no import needed. *)
let empty_env =
  {
    bindings =
      List.map
        (fun (name, params, ret) ->
          ( name,
            {
              vtype = FuncType (params, ret);
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } ))
        builtin_functions
      @ [
          (* The capability types: the language's own, import-free names. *)
          ( "Box",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Atomic",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Bytes",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "List",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "ArrayBuilder",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Int64",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Byte",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Float64",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          (* The macro namespace (docs/macros.md): the member calls check
           as Unknown like every builtin's do; the E4301 hook on `Ident`
           confines references to the compile-time window. *)
          ( "Syntax",
            {
              vtype = Unknown;
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "Exception",
            {
              vtype = StructType ("Exception", []);
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
          ( "R",
            {
              vtype = EnumType "R";
              is_var = false;
              depth = 0;
              span = Emo_support.Span.zero;
            } );
        ];
    depth = 0;
    ret = None;
    block_depth = -1;
    frame_base = 0;
    in_void = false;
    in_init = false;
    in_function = false;
    loop_depth = 0;
  }

(* The runtime's implementations of the standard library: the doors under
   the compiler's `emo` namespace (`emo.file_read`), never bare names and
   never a surface of their own. Each entry types one door; the lowering
   answers the same name as a runtime implementation, so no backend arm
   moves. *)
let runtime_impl_bindings =
  [
    ( "net_connect",
      {
        vtype =
          FuncType
            ( [ ("host", String); ("port", Int64); ("timeout", Float64) ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_listen",
      {
        vtype =
          FuncType
            ( [ ("host", String); ("port", Int64) ],
              TupleType [ EnumType "R"; TcpListener ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_resolve",
      {
        vtype =
          FuncType
            ([ ("host", String) ], TupleType [ EnumType "R"; ArrayType String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_env",
      {
        vtype =
          FuncType ([ ("name", String) ], TupleType [ EnumType "R"; String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_udp_bind",
      {
        vtype =
          FuncType
            ( [ ("host", String); ("port", Int64) ],
              TupleType [ EnumType "R"; UdpSocket ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_connect_unix",
      {
        vtype =
          FuncType
            ( [ ("path", String); ("timeout", Float64) ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_listen_unix",
      {
        vtype =
          FuncType
            ([ ("path", String) ], TupleType [ EnumType "R"; TcpListener ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* The fd passage and the shm tier (A18.7): the c target's
           runtime and the interpreter's stub leg. *)
    ( "net_sendmsg_fd",
      {
        vtype =
          FuncType
            ( [ ("conn", TcpConn); ("data", String); ("fd", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_recvmsg_fd",
      {
        vtype =
          FuncType
            ( [ ("conn", TcpConn); ("cap", Int64) ],
              TupleType [ EnumType "R"; String; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_shm_open",
      {
        vtype =
          FuncType ([ ("name", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_ftruncate",
      {
        vtype =
          FuncType
            ( [ ("fd", Int64); ("size", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_sleep_ms",
      {
        vtype = FuncType ([ ("ms", Int64) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_pwrite",
      {
        vtype =
          FuncType
            ( [ ("fd", Int64); ("data", String); ("offset", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_tls_connect",
      {
        vtype =
          FuncType
            ( [ ("host", String); ("port", Int64); ("timeout", Float64) ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_tls_connect_insecure",
      {
        vtype =
          FuncType
            ( [ ("host", String); ("port", Int64); ("timeout", Float64) ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_listen_tls",
      {
        vtype =
          FuncType
            ( [
                ("host", String);
                ("port", Int64);
                ("cert_path", String);
                ("key_path", String);
              ],
              TupleType [ EnumType "R"; TcpListener ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_tls_connect_with",
      {
        vtype =
          FuncType
            ( [
                ("host", String);
                ("port", Int64);
                ("timeout", Float64);
                ("ca_file", String);
                ("client_cert_file", String);
                ("client_key_file", String);
                ("server_name", String);
                ("insecure", Bool);
              ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_tls_wrap",
      {
        vtype =
          FuncType
            ( [
                ("conn", TcpConn);
                ("server_name", String);
                ("ca_file", String);
                ("client_cert_file", String);
                ("client_key_file", String);
                ("insecure", Bool);
              ],
              TupleType [ EnumType "R"; TcpConn ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "net_listen_tls_with",
      {
        vtype =
          FuncType
            ( [
                ("host", String);
                ("port", Int64);
                ("cert_path", String);
                ("key_path", String);
                ("ca_file", String);
                ("require_client_cert", Bool);
              ],
              TupleType [ EnumType "R"; TcpListener ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "file_read",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "file_write",
      {
        vtype =
          FuncType
            ( [ ("path", String); ("contents", String) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_getpid",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_getppid",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_fork",
      {
        vtype = FuncType ([], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_waitpid",
      {
        vtype = FuncType ([ ("pid", Int64) ], TupleType [ Int64; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_waitpid_nohang",
      {
        vtype =
          FuncType
            ( [ ("pid", Int64) ],
              TupleType [ EnumType "R"; TupleType [ Int64; Int64 ] ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_tty_raw",
      {
        vtype =
          FuncType
            ([ ("fd", Int64) ], TupleType [ EnumType "R"; ArrayType Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_tty_restore",
      {
        vtype =
          FuncType
            ( [ ("fd", Int64); ("saved", ArrayType Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_kill",
      {
        vtype =
          FuncType
            ( [ ("pid", Int64); ("sig", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_setpgid",
      {
        vtype =
          FuncType
            ( [ ("pid", Int64); ("pgid", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_pipe",
      {
        vtype =
          FuncType ([], TupleType [ EnumType "R"; TupleType [ Int64; Int64 ] ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_execv",
      {
        vtype =
          FuncType ([ ("path", String); ("argv", ArrayType String) ], Unknown);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os__exit",
      {
        vtype = FuncType ([ ("status", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_open_read",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_open_write",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_open_append",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_read",
      {
        vtype =
          FuncType
            ([ ("fd", Int64); ("n", Int64) ], TupleType [ EnumType "R"; String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "rand_bytes",
      {
        vtype = FuncType ([ ("n", Int64) ], TupleType [ EnumType "R"; Bytes ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_write",
      {
        vtype =
          FuncType
            ( [ ("fd", Int64); ("data", String) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_close",
      {
        vtype = FuncType ([ ("fd", Int64) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_lseek",
      {
        vtype =
          FuncType
            ( [ ("fd", Int64); ("offset", Int64); ("whence", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_stat",
      {
        vtype =
          FuncType
            ( [ ("path", String) ],
              TupleType
                [
                  EnumType "R"; TupleType [ Int64; Int64; Int64; Int64; Int64 ];
                ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_list_dir",
      {
        vtype =
          FuncType
            ([ ("path", String) ], TupleType [ EnumType "R"; ArrayType String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_mkdir",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_rmdir",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_unlink",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_rename",
      {
        vtype =
          FuncType
            ( [ ("old_path", String); ("new_path", String) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_getcwd",
      {
        vtype = FuncType ([], String);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_chdir",
      {
        vtype =
          FuncType ([ ("path", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_dup2",
      {
        vtype =
          FuncType
            ( [ ("old_fd", Int64); ("new_fd", Int64) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_execvp",
      {
        vtype =
          FuncType
            ( [ ("file", String); ("argv", ArrayType String) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_isatty",
      {
        vtype = FuncType ([ ("fd", Int64) ], Bool);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_argv",
      {
        vtype = FuncType ([], ArrayType String);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_getenv",
      {
        vtype =
          FuncType ([ ("name", String) ], TupleType [ EnumType "R"; String ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_setenv",
      {
        vtype =
          FuncType
            ( [ ("name", String); ("value", String) ],
              TupleType [ EnumType "R"; Int64 ] );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_unsetenv",
      {
        vtype =
          FuncType ([ ("name", String) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_signal_ignore",
      {
        vtype = FuncType ([ ("sig", Int64) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "os_signal_default",
      {
        vtype = FuncType ([ ("sig", Int64) ], TupleType [ EnumType "R"; Int64 ]);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* The time package's doors: the wall clock, the monotonic
           clock, and the sleep park. *)
    ( "time_now_ms",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "time_mono_ns",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "time_sleep_ms",
      {
        vtype = FuncType ([ ("ms", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* The canvas package's doors: the wasm target's browser surface.
       The names stay admitted on every target — the package itself is
       `["wasm"]`-only at the resolution gate, and a hosted target
       without the surface names the capability at the call. *)
    ( "canvas_clear",
      {
        vtype = FuncType ([ ("color", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_rect",
      {
        vtype =
          FuncType
            ( [
                ("x", Float64);
                ("y", Float64);
                ("w", Float64);
                ("h", Float64);
                ("radius", Float64);
                ("color", Int64);
              ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_line",
      {
        vtype =
          FuncType
            ( [
                ("x1", Float64);
                ("y1", Float64);
                ("x2", Float64);
                ("y2", Float64);
                ("width", Float64);
                ("dash", Int64);
                ("color", Int64);
              ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_text",
      {
        vtype =
          FuncType
            ( [
                ("body", String);
                ("x", Float64);
                ("y", Float64);
                ("size", Float64);
                ("weight", Int64);
                ("color", Int64);
              ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_set_clip",
      {
        vtype =
          FuncType
            ( [ ("x", Float64); ("y", Float64); ("w", Float64); ("h", Float64) ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_clear_clip",
      {
        vtype = FuncType ([], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_set_font",
      {
        vtype = FuncType ([ ("family", String) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* The canvas package's event half: the scheduling and affordance
       doors the host answers, and the sink doors — the module stores
       its own closures and the host's events re-enter through the
       exported deliver and pointer entries. *)
    ( "canvas_frame_request",
      {
        vtype = FuncType ([ ("tag", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_timer_request",
      {
        vtype = FuncType ([ ("tag", Int64); ("ms", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_timer_cancel",
      {
        vtype = FuncType ([ ("tag", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_input_focus",
      {
        vtype = FuncType ([], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_input_caret",
      {
        vtype =
          FuncType
            ( [ ("x", Float64); ("y", Float64); ("w", Float64); ("h", Float64) ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_size",
      {
        vtype = FuncType ([ ("w", Float64); ("h", Float64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_image",
      {
        vtype =
          FuncType
            ( [
                ("src", String);
                ("x", Float64);
                ("y", Float64);
                ("w", Float64);
                ("h", Float64);
              ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_stream_open",
      {
        vtype = FuncType ([ ("tag", Int64); ("url", String) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_stream_close",
      {
        vtype = FuncType ([ ("tag", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_event_sink",
      {
        vtype = FuncType ([ ("f", BlockType) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_pointer_sink",
      {
        vtype = FuncType ([ ("f", BlockType) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_event_deliver",
      {
        vtype =
          FuncType ([ ("tag", Int64); ("text", String); ("key", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "canvas_event_pointer",
      {
        vtype =
          FuncType
            ( [
                ("tag", Int64);
                ("code", Int64);
                ("x", Float64);
                ("y", Float64);
                ("dx", Float64);
                ("dy", Float64);
              ],
              Void );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
  ]

let runtime_impl_type (name : string) : t option =
  match List.assoc_opt name runtime_impl_bindings with
  | Some info -> Some info.vtype
  | None -> None

(* The raw-memory builtins (docs/raw-memory.md): admitted only where the
   program owns the address space. Registered on the riscv64 target
   alone — on every hosted target a reference to the names is refused
   by name at the identifier (E4028): the atomics no-op precedent
   cannot carry a peek, which would have to invent a value. A name bound
   here is held back from every def, on every target: it belongs in
   `memory_doors`, by the reserved-name rule. *)
let raw_mem_bindings =
  [
    ( "peek8",
      {
        vtype = FuncType ([ ("addr", Int64) ], Byte);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "poke8",
      {
        vtype = FuncType ([ ("addr", Int64); ("value", Byte) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "peek64",
      {
        vtype = FuncType ([ ("addr", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "poke64",
      {
        vtype = FuncType ([ ("addr", Int64); ("value", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* peek32/poke32 (EmoOS T7.1): the 32-bit device line — MMIO
       registers are 4 bytes, and neither byte writes (each byte offset
       is its own register access, and unmapped offsets fault the
       device) nor 64-bit writes (the neighbor register may be invalid)
       can express one. The value's width is guarded at runtime — there
       is no Int32 type yet — the loud end, never a silent truncation;
       the arithmetic type stays deferred. *)
    ( "peek32",
      {
        vtype = FuncType ([ ("addr", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "poke32",
      {
        vtype = FuncType ([ ("addr", Int64); ("value", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* device_wait (T3.7): the kernel sleeps until the device world
       wakes it — the ISR side of an interrupt-driven driver. Same
       admission rule: only the target that owns the machine. *)
    ( "device_wait",
      {
        vtype = FuncType ([], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* device_wake (EmoOS T8.11): the device world's wake from a process
       — every device-waiter re-joins the run queue, as the ISR's wake
       brings them back — for a driver that hands another device-waiter
       its events through a ring: a send does not wake a device-waiter,
       and the ISR that woke the driver is gone. Same admission rule. *)
    ( "device_wake",
      {
        vtype = FuncType ([], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* ecall (EmoOS T4.2): the machine's syscall instruction, raw — the
       user side of the gate. The verb and its six words ride a7 and
       a0..a5 on the other side of the instruction; the answer comes
       back in a0 (>= 0 the payload, < 0 the refusal's reason). Same
       admission rule as the rest of raw memory. *)
    ( "ecall",
      {
        vtype =
          FuncType
            ( [
                ("verb", Int64);
                ("r0", Int64);
                ("r1", Int64);
                ("r2", Int64);
                ("r3", Int64);
                ("r4", Int64);
                ("r5", Int64);
              ],
              Int64 );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* user_spawn (EmoOS T4.4): the process service's word — a new user
       process enters the image's program on a fresh stack, and the raw
       pid number comes back. Same admission rule. *)
    ( "user_spawn",
      {
        vtype = FuncType ([ ("entry", Int64); ("stack", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* user_replace (EmoOS T1.4b3b): the in-place exec — the calling
       process's slot is reaped and dressed with the new image's entry,
       stack and arena, and the same pid runs the new program. The
       answer is the pid, or -1 when no slot carries it. Same admission
       rule. *)
    ( "user_replace",
      {
        vtype =
          FuncType
            ( [
                ("pid", Int64);
                ("entry", Int64);
                ("stack", Int64);
                ("arena", Int64);
                ("arena_end", Int64);
              ],
              Int64 );
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* gate_reply (EmoOS T4.4): a service's answer to the gate's
       parked caller — the target's raw pid names the waiter (it rode
       the request word), the raw answer lands in that caller's own
       trap frame and the wake is this helper's alone. Same admission
       rule. *)
    ( "gate_reply",
      {
        vtype = FuncType ([ ("target", Int64); ("answer", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* gate_reply_waiting (EmoOS T18.4-followup): the reply that
       requires the wait — the target still parked at its gate-wait ON
       THE GIVEN VERB takes the answer and the wake; anything else
       takes the drop, the word unanswered. The input service's serve
       paths answer through parks whose addressee can be gone or
       parked on another transaction by the time the answer exists.
       Same admission rule. *)
    ( "gate_reply_waiting",
      {
        vtype =
          FuncType
            ([ ("target", Int64); ("answer", Int64); ("verb", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* gate_post (EmoOS T8.11): a request word into a service's mailbox
       by its raw pid — the post the shim makes for a gate route, from a
       kernel process: one service telling another by the cell that
       names it, the word the receiver's loop decodes like a gate's.
       Same admission rule. *)
    ( "gate_post",
      {
        vtype = FuncType ([ ("target", Int64); ("word", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* pid_num (EmoOS T4.4): the raw machine sees a pid as its number —
       the kernel's handoff cells carry numbers, not Pid words. Same
       admission rule. *)
    ( "pid_num",
      {
        vtype = FuncType ([ ("p", Pid) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* pid_at (EmoOS T8.16): the conversion's other half — a service
       that becomes a client of another service reads the cell that
       names it (a number) and speaks to it: the box the send takes.
       Same admission rule. *)
    ( "pid_at",
      {
        vtype = FuncType ([ ("n", Int64) ], Pid);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* sfence (EmoOS T8.5): the address-translation fence — the live
       page table's own discipline. A table a satp names (a window
       buffer's run mapped after the spawn) owes the hardware the
       flush before its walks may be trusted; the spawn-time build
       writes a table nothing walks yet and owes nothing. Same
       admission rule as the rest of raw memory. *)
    ( "sfence",
      {
        vtype = FuncType ([], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    (* fork_self (emo-desktop M38's A38.2): the machine's fork as the
       running image's own call — the compiler's helper saves the
       caller's callee-saved context, hands the saved sp and the resume
       entry to verb 52, and the child returns through the same helper
       with a0 = 0. The parent answers the child's pid, a refusal its
       negative reason. Only an exec'd image may fork (the gate's own
       check); same admission rule as the rest of raw memory. *)
    ( "fork_self",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
  ]

(* The GC heap's object model (docs/gc-heap.md, plan/step-90): one
   arena of words, the machine's object model on top of it. The host
   keeps the arena and the binding of header offsets to blocks; the
   allocator — the gc package's own free list, in Emo — carves and
   releases through `heap_carve`/`heap_release`, and the words move
   through the raw `heap_load`/`heap_store` lane. A handle word
   carries the header's offset and the block's generation; the header
   word packs magic, kind, generation, the collector's mark bit, and
   the logical size, with the data in slots 1..n. A name bound here is
   held back from every def, on every target: it belongs in
   `memory_doors`, by the reserved-name rule. *)
let gc_heap_bindings =
  [
    ( "heap_new",
      {
        vtype = FuncType ([ ("words", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_load",
      {
        vtype = FuncType ([ ("addr", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_store",
      {
        vtype = FuncType ([ ("addr", Int64); ("w", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_carve",
      {
        vtype =
          FuncType ([ ("addr", Int64); ("n", Int64); ("kind", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_release",
      {
        vtype = FuncType ([ ("h", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_float_bits",
      {
        vtype = FuncType ([ ("f", Float64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_bits_float",
      {
        vtype = FuncType ([ ("w", Int64) ], Float64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "float_array_get",
      {
        vtype = FuncType ([ ("a", Int64); ("i", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "float_array_set",
      {
        vtype = FuncType ([ ("a", Int64); ("i", Int64); ("w", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_rebind",
      {
        vtype = FuncType ([ ("h", Int64); ("addr", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_slide",
      {
        vtype = FuncType ([ ("pairs", ArrayType Int64) ], ArrayType Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "struct_get",
      {
        vtype = FuncType ([ ("b", Int64); ("i", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "struct_set",
      {
        vtype = FuncType ([ ("b", Int64); ("i", Int64); ("w", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "array_len",
      {
        vtype = FuncType ([ ("a", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "array_get",
      {
        vtype = FuncType ([ ("a", Int64); ("i", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "array_set",
      {
        vtype = FuncType ([ ("a", Int64); ("i", Int64); ("w", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "block_kind",
      {
        vtype = FuncType ([ ("h", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "block_size",
      {
        vtype = FuncType ([ ("h", Int64) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "ref_new",
      {
        vtype = FuncType ([ ("w", Int64) ], Ref);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "ref_read",
      {
        vtype = FuncType ([ ("r", Ref) ], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "ref_write",
      {
        vtype = FuncType ([ ("r", Ref); ("w", Int64) ], Void);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "ref_roots",
      {
        vtype = FuncType ([], ArrayType Ref);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_blocks",
      {
        vtype = FuncType ([], ArrayType Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
    ( "heap_words",
      {
        vtype = FuncType ([], Int64);
        is_var = false;
        depth = 0;
        span = Emo_support.Span.zero;
      } );
  ]

let gc_heap_builtin = function
  | "heap_new" | "heap_load" | "heap_store" | "heap_carve" | "heap_release"
  | "heap_rebind" | "heap_slide" | "heap_float_bits" | "heap_bits_float"
  | "float_array_get" | "float_array_set" | "struct_get" | "struct_set"
  | "array_len" | "array_get" | "array_set" | "block_kind" | "block_size"
  | "ref_new" | "ref_read" | "ref_write" | "ref_roots" | "heap_blocks"
  | "heap_words" ->
      true
  | _ -> false

let raw_mem_builtin = function
  | "peek8" | "poke8" | "peek64" | "poke64" | "peek32" | "poke32"
  | "device_wait" | "device_wake" | "ecall" | "user_spawn" | "user_replace"
  | "gate_reply" | "gate_reply_waiting" | "gate_post" | "pid_num" | "pid_at"
  | "sfence" | "fork_self" ->
      true
  | _ -> false

(* The refusal names what the name reaches: the memory lanes reach raw
   memory, `ecall` reaches the machine's gate. *)
let raw_mem_what = function
  | "ecall" -> "the machine's gate"
  | "fork_self" -> "the machine's fork"
  | _ -> "raw memory"

(* The admission matrix, one row per machine-owned memory family: a
   target admits a family iff the target's memory is the program's to
   manage. Raw memory rides with `riscv64` (the program owns the address
   space); the GC heap rides with the interpreter run, whose memory is
   the collector's to manage, with the `c` target (T90.4, its runtime
   keeps the arena), and with `riscv64` (T91, the image's .bss keeps
   the region) — every other target refuses by name at the identifier
   (E4028 / E4032). *)
let base_env target =
  if target = "riscv64" then
    {
      empty_env with
      bindings = raw_mem_bindings @ gc_heap_bindings @ empty_env.bindings;
    }
  else if target = "interpreter" then
    { empty_env with bindings = gc_heap_bindings @ empty_env.bindings }
  else if target = "c" then
    { empty_env with bindings = gc_heap_bindings @ empty_env.bindings }
  else empty_env

let lookup_env env name = List.assoc_opt name env.bindings

(* Whether a name is bound locally (a var, const, def, or parameter).
   A dotted path is a module reference only when its head is not bound
   here: the runtime looks the head up in the environment first, so a
   local named like a module wins. *)
let bound_local env name =
  match lookup_env env name with Some _ -> true | None -> false

(* The compiler's `emo` namespace: a door call reads `emo.file_read`. A
   local binding named `emo` shadows the namespace, the way a local
   shadows a module head. *)
let emo_receiver env (recv : Ast.expr) : bool =
  match recv.Ast.desc with
  | Ast.Ident "emo" -> not (bound_local env "emo")
  | _ -> false

let bind env name info = { env with bindings = (name, info) :: env.bindings }

let child_scope env =
  { env with bindings = env.bindings; depth = env.depth + 1 }

(* A struct conforms to an interface when it provides every declared method
   with a compatible shape — no declaration, exactly the README rule. A
   struct with type parameters is read at one instance's arguments: a
   `Cell[Int64]` conforms where its `get()` answers an Int64 and a
   `Cell[String]` does not. *)
let rec structurally_conforms ctx cname (targs : t list) iname =
  let info =
    match Hashtbl.find_opt ctx.classes cname with
    | Some info -> Some info
    | None -> Hashtbl.find_opt ctx.structs cname
  in
  match (info, Hashtbl.find_opt ctx.interfaces iname) with
  | Some cls, Some sigs ->
      List.for_all
        (fun (m, iptypes, iret) ->
          match List.assoc_opt m cls.cmethods with
          | Some minfo -> (
              match instance_method_type cls targs minfo with
              | FuncType (mtypes, mret) ->
                  List.length mtypes = List.length iptypes
                  && List.for_all2
                       (fun (_, it) (_, mt) -> conforms ctx mt it)
                       iptypes mtypes
                  && conforms ctx mret iret
              | _ -> false)
          | None -> false)
        sigs
  | _ -> false

(* [conforms ctx actual expected] — the gradual conformance relation. Unknown
   on either side silences the check; a known mismatch is provable. Numeric
   widths conform only to themselves: an Int64 never sneaks into a Float64
   slot — `to_float64()` names the conversion, and every target runs the
   same program. *)
and conforms ctx actual expected =
  match (actual, expected) with
  | _, Unknown | Unknown, _ -> true
  (* Every value conforms to the top type; an `Any` value conforms to no
     other type — it is narrowed with `is` before a typed use. *)
  | _, AnyType -> true
  (* A callback value — a block literal or a def name — conforms to `Block`;
     no other value does, and a `Block` value conforms to no concrete type. *)
  | FuncType _, BlockType -> true
  | TypedBlockType _, BlockType -> true
  | TypeParam a, TypeParam b -> String.equal a b
  (* A value of a type parameter is strict with everything else: inside the
     struct it may be stored, passed, returned, and compared with `==`, and
     an operation that needs to know its type is refused — bring a `Block`
     or an interface for that. *)
  | TypeParam _, _ | _, TypeParam _ -> false
  | StructType (a, as_), StructType (b, bs) ->
      String.equal a b
      && (List.length as_ <> List.length bs
         || List.for_all2 (conforms ctx) as_ bs)
  | ClassType (a, as_), ClassType (b, bs) ->
      String.equal a b
      && (List.length as_ <> List.length bs
         || List.for_all2 (conforms ctx) as_ bs)
  | ClassType (a, as_), OptionalType (ClassType (b, bs)) ->
      String.equal a b
      && (List.length as_ <> List.length bs
         || List.for_all2 (conforms ctx) as_ bs)
  | OptionalType a, OptionalType b -> conforms ctx a b
  | PNone, OptionalType _ -> true
  | EnumType a, EnumType b -> String.equal a b
  | ArrayType a, ArrayType b -> conforms ctx a b
  | MapType (ka, va), MapType (kb, vb) ->
      conforms ctx ka kb && conforms ctx va vb
  | BoxType a, BoxType b -> conforms ctx a b
  | AtomicType a, AtomicType b -> conforms ctx a b
  | ListType a, ListType b -> conforms ctx a b
  | BuilderType a, BuilderType b -> conforms ctx a b
  | TupleType as_, TupleType bs ->
      List.length as_ = List.length bs && List.for_all2 (conforms ctx) as_ bs
  | FuncType (pa, ra), FuncType (pb, rb) ->
      List.length pa = List.length pb
      && List.for_all2 (fun (_, b) (_, a) -> conforms ctx a b) pb pa
      && conforms ctx ra rb
  | FuncType (pa, ra), TypedBlockType (pb, rb) ->
      List.length pa = List.length pb
      && List.for_all2 (fun (_, a) b -> conforms ctx a b) pa pb
      && conforms ctx ra rb
  | TypedBlockType (pa, ra), FuncType (pb, rb) ->
      List.length pa = List.length pb
      && List.for_all2 (fun a (_, b) -> conforms ctx a b) pa pb
      && conforms ctx ra rb
  | TypedBlockType (pa, ra), TypedBlockType (pb, rb) ->
      List.length pa = List.length pb
      && List.for_all2 (fun a b -> conforms ctx a b) pa pb
      && conforms ctx ra rb
  | StructType (c, targs), InterfaceType i ->
      structurally_conforms ctx c targs i
  | ClassType (c, targs), InterfaceType i -> structurally_conforms ctx c targs i
  | InterfaceType a, InterfaceType b -> String.equal a b
  | _, InterfaceType _ -> false
  | InterfaceType _, _ -> false
  | a, b -> a = b

(* The error-handling convention's typing rule: an `(R.error, reason)`
   pair conforms to any `(R, T)` pair of the enum — the reason is a
   String by convention, and the ok slot's type only types the ok side
   (`CHECK.md`, error handling). The expr must be the literal pair so a
   plain `(R, String)` value never sneaks into an `(R, Int64)`. *)
let r_error_pair_conforms ctx (e : Ast.expr) (actual : t) (expected : t) : bool
    =
  match (actual, expected) with
  | TupleType [ EnumType "R"; _ ], TupleType [ EnumType "R"; _ ] -> (
      match e.Ast.desc with
      | Ast.Tuple [ first; _ ] -> (
          match first.Ast.desc with
          | Ast.Member ({ Ast.desc = Ast.Type_ident tag; _ }, member) ->
              String.equal tag "R" && String.equal member "error"
          | _ -> false)
      | _ -> false)
  | _ -> false

let known_nonovoid = ignore

(* The dotted path of a member chain rooted at an identifier, if any:
   `shop.order.total` → ["shop"; "order"; "total"]. *)
let dotted_path (e : Ast.expr) : string list option =
  let rec go e =
    match e.Ast.desc with
    | Ast.Ident n -> Some [ n ]
    | Ast.Member (inner, name) -> Option.map (fun p -> p @ [ name ]) (go inner)
    | _ -> None
  in
  go e

(* The longest dotted prefix of [full] that names a module here, paired
   with its absolute path. *)
let module_prefix_of ctx (full : string list) :
    (string list * string list) option =
  let rec prefixes = function
    | [] -> []
    | path -> path :: prefixes (List.rev (List.tl (List.rev path)))
  in
  List.find_map
    (fun candidate ->
      match normalize_module ctx candidate with
      | Some np -> Some (candidate, np)
      | None -> None)
    (prefixes full)

(* A head that names a module somewhere in the program but is outside the
   current package's scope: a package may not reach a dependency it never
   declared. *)
let out_of_scope ctx (head : string) : bool =
  let pkg = package_of ctx ctx.current in
  ctx.packages <> []
  && module_prefix_known ctx [ head ]
  && not (visible ctx pkg [ head ])

(* Type-reference resolution for `is()` targets; an unknown reference
   narrows to nothing. The argument is the written reference — bare or
   module-qualified — and the result carries the qualified identity. *)
let resolve_type_name ctx span ref_ =
  match resolve_type_ref ctx span ref_ with Some t -> t | None -> Unknown

(* The type a built-in kind name denotes — the type a `v.is(String)`-style
   target narrows a gradual receiver to. The name list itself lives in
   Emo_support, shared with the runtime's kind test. *)
let builtin_kind_type (name : string) : t option =
  match name with
  | "Int64" -> Some Int64
  | "Byte" -> Some Byte
  | "Float64" -> Some Float64
  | "Bool" -> Some Bool
  | "Char" -> Some Char
  | "String" -> Some String
  | "Bytes" -> Some Bytes
  | "Pid" -> Some Pid
  | "Ref" -> Some Ref
  | "TcpConn" -> Some TcpConn
  | "TcpListener" -> Some TcpListener
  | "UdpSocket" -> Some UdpSocket
  | "Void" -> Some Void
  | "Array" -> Some (ArrayType Unknown)
  | "Map" -> Some (MapType (Unknown, Unknown))
  | "Box" -> Some (BoxType Unknown)
  | "Atomic" -> Some (AtomicType Unknown)
  | "List" -> Some (ListType Unknown)
  | "ArrayBuilder" -> Some (BuilderType Unknown)
  | _ -> None

(* What a pattern covers of an enum scrutinee. *)
type coverage = All | Members of string list

let literal_type = function
  | Ast.L_int _ -> Int64
  | Ast.L_byte _ -> Byte
  | Ast.L_float _ -> Float64
  | Ast.L_char _ -> Char
  | Ast.L_string _ -> String
  | Ast.L_bool _ -> Bool

(* The element type array literals, map literals, and a block's returns
   share: the first of their types that every one conforms to, read in the
   order written — an instance conforms to an interface, so one
   interface-typed element settles a literal of instances whichever place
   it takes. When no element's type covers the rest, the type is Unknown
   and stays unchecked (the gradual rule). *)
let unify ctx (types : t list) : t =
  match
    List.find_opt
      (fun candidate ->
        List.for_all (fun other -> conforms ctx other candidate) types)
      types
  with
  | Some shared -> shared
  | None -> Unknown

(* The hashable-key rule: a map key must be one of the primitive types whose
   equality and hash every runtime agrees on. Unknown stays silent — the
   gradual rule — and the runtime checks it. *)
let hashable_key = function
  | String | Int64 | Byte | Bool | Char | Float64 | Unknown -> true
  | _ -> false

(* Whether a type is one of the struct's own type parameters — a value of
   it has no type the struct knows. *)
let is_type_param = function TypeParam _ -> true | _ -> false

(* True when a value of [rt] can provably never satisfy a check for [target]. *)
let provably_excluded ctx rt target =
  match (rt, target) with
  | Unknown, _ | _, Unknown -> false
  | AnyType, _ -> false
  | BlockType, _ | TypedBlockType _, _ -> true
  (* A kind name matches its own kind: the same-builtin check is the true
     one, never an exclusion. *)
  | Int64, Int64
  | Byte, Byte
  | Float64, Float64
  | Bool, Bool
  | Char, Char
  | String, String
  | Bytes, Bytes
  | Pid, Pid
  | Ref, Ref
  | TcpConn, TcpConn
  | TcpListener, TcpListener
  | UdpSocket, UdpSocket
  | Void, Void
  | ArrayType _, ArrayType _
  | MapType _, MapType _
  | ListType _, ListType _
  | BuilderType _, BuilderType _
  | BoxType _, BoxType _
  | AtomicType _, AtomicType _ ->
      false
  | Int64, _ | Float64, _ | Bool, _ | Char, _ | String, _ -> true
  | StructType (a, _), StructType (b, _) -> not (String.equal a b)
  (* Whether an instance conforms to an interface is decided by its
     arguments, so an argument that is a type parameter leaves it open —
     the instance's to say, never this struct's to rule out. *)
  | StructType (c, targs), InterfaceType i ->
      (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs i)
  | ClassType (a, _), ClassType (b, _) -> not (String.equal a b)
  | ClassType (c, targs), InterfaceType i ->
      (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs i)
  | InterfaceType i, StructType (c, targs) ->
      (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs i)
  | InterfaceType i, ClassType (c, targs) ->
      (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs i)
  | OptionalType (ClassType (c, targs)), ClassType (d, _) ->
      (not (String.equal c d))
      && (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs d)
  | OptionalType (ClassType (c, targs)), InterfaceType i ->
      (not (List.exists is_type_param targs))
      && not (structurally_conforms ctx c targs i)
  | PNone, _ -> true
  | StructType _, EnumType _ -> true
  | EnumType a, EnumType b -> not (String.equal a b)
  | EnumType _, _ -> true
  | _ -> false

(* 1 → "1st", 2 → "2nd", 3 → "3rd", 11 → "11th". *)
let ordinal n =
  let suffix =
    match (n / 10 mod 10, n mod 10) with
    | 1, _ -> "th"
    | _, 1 -> "st"
    | _, 2 -> "nd"
    | _, 3 -> "rd"
    | _ -> "th"
  in
  string_of_int n ^ suffix

(* Every interface each type conforms to — the common element type a
   literal of instances may settle on. Ordered by name so a literal whose
   elements share exactly one answer is deterministic; more than one is
   refused and the writer declares the element type instead. *)
let common_interfaces ctx (types : t list) : string list =
  let names =
    Hashtbl.fold (fun iname _ acc -> iname :: acc) ctx.interfaces []
    |> List.sort String.compare
  in
  List.filter
    (fun iname ->
      List.for_all (fun ty -> conforms ctx ty (InterfaceType iname)) types)
    names

(* Whether two known types can share none: the pairwise mismatch the
   literal reports. A type and what conforms to it stay silent, and two
   structs with an interface in common do too; same-kind containers no
   longer share merely by their bare spelling — their element types must
   share as well. *)
let rec types_clash ctx (a : t) (b : t) : bool =
  match (a, b) with
  | _ when conforms ctx a b || conforms ctx b a -> false
  | TupleType xs, TupleType ys ->
      List.length xs <> List.length ys || List.exists2 (types_clash ctx) xs ys
  | FuncType (pa, ra), FuncType (pb, rb) ->
      List.length pa <> List.length pb || types_clash ctx ra rb
  | StructType (c, cargs), StructType (d, dargs) ->
      (* a struct the tables do not hold is not the checker's to rule on *)
      c <> d && Hashtbl.mem ctx.structs c && Hashtbl.mem ctx.structs d
      && not
           (Hashtbl.fold
              (fun iname _ shared ->
                shared
                || structurally_conforms ctx c cargs iname
                   && structurally_conforms ctx d dargs iname)
              ctx.interfaces false)
  | ClassType (c, cargs), ClassType (d, dargs) ->
      c <> d && Hashtbl.mem ctx.classes c && Hashtbl.mem ctx.classes d
      && not
           (Hashtbl.fold
              (fun iname _ shared ->
                shared
                || structurally_conforms ctx c cargs iname
                   && structurally_conforms ctx d dargs iname)
              ctx.interfaces false)
  | ( (ArrayType a' | ListType a' | BoxType a' | AtomicType a' | BuilderType a'),
      (ArrayType b' | ListType b' | BoxType b' | AtomicType b' | BuilderType b')
    ) ->
      types_clash ctx a' b'
  | MapType (ka, va), MapType (kb, vb) ->
      types_clash ctx ka kb || types_clash ctx va vb
  | _ -> true

(* Whether a type holds [Any] somewhere — a declared type a literal's
   elements may settle on without a shared type of their own. *)
let rec contains_any = function
  | AnyType -> true
  | ArrayType e | BoxType e | AtomicType e | ListType e | BuilderType e ->
      contains_any e
  | MapType (k, v) -> contains_any k || contains_any v
  | TupleType ts -> List.exists contains_any ts
  | StructType (_, args) | ClassType (_, args) -> List.exists contains_any args
  | OptionalType t -> contains_any t
  | FuncType (ps, r) ->
      List.exists (fun (_, t) -> contains_any t) ps || contains_any r
  | _ -> false

(* Whether a type holds [Block] somewhere: callbacks of different signatures
   settle on a declared element type that names it, and only callbacks do. *)
let rec contains_block = function
  | BlockType -> true
  | TypedBlockType _ -> true
  | ArrayType e | BoxType e | AtomicType e | ListType e | BuilderType e ->
      contains_block e
  | MapType (k, v) -> contains_block k || contains_block v
  | TupleType ts -> List.exists contains_block ts
  | StructType (_, args) | ClassType (_, args) ->
      List.exists contains_block args
  | OptionalType t -> contains_block t
  | FuncType (ps, r) ->
      List.exists (fun (_, t) -> contains_block t) ps || contains_block r
  | _ -> false

(* An array literal's elements share one statically known element type:
   the first of their types that every one conforms to, read in the order
   written. When no element's type covers the rest, the interfaces every
   element conforms to settle it if there is exactly one. Anything else
   — an element whose type is not known, elements sharing several or no
   interfaces, containers whose element types disagree — is the certain
   mistake, reported once and the literal left to that report alone. A
   declared element type that holds [Any] settles the literal instead when
   every element conforms to it: [Array[Any]] takes a mix of types. *)
let join_array_elements ctx span (es : Ast.expr list) (elem_types : t list)
    (expected_elem : t option) : t =
  let pairs = List.combine es elem_types in
  let fail () = Hashtbl.replace ctx.clashed_arrays span () in
  let hint =
    "convert the elements to one type (`to_string()`, `to_float64()`, \
     `to_int64()`), or write a tuple for a fixed mix of types"
  in
  let rec first_unknown i = function
    | [] -> None
    | (e, ty) :: rest ->
        if ty = Unknown then Some (i, e, ty) else first_unknown (i + 1) rest
  in
  let expected_settles () =
    match expected_elem with
    | Some e when contains_any e ->
        List.for_all
          (fun other ->
            if other = Unknown then e = AnyType else conforms ctx other e)
          elem_types
    | Some e when contains_block e ->
        List.for_all
          (fun other -> other <> Unknown && conforms ctx other e)
          elem_types
    | _ -> false
  in
  match es with
  | [] -> Unknown
  | _ when !(ctx.macro_ok) ->
      (* A macro body's Syntax values are Unknown to the checker (the macro
         namespace answers Unknown like every builtin); the arrays there are
         compile-time trees, and the expanded program is checked strictly
         after substitution. Keep the gradual rule inside the macro window. *)
      unify ctx elem_types
  | _ when expected_settles () -> Option.get expected_elem
  | _ -> (
      match first_unknown 0 pairs with
      | Some (i, e, ty) ->
          fail ();
          report ctx e.Ast.span "E4004"
            (Printf.sprintf
               "an array's elements must have a known type: the %s is %s"
               (ordinal (i + 1))
               (type_text ctx.current ty))
            ~hint:
              "narrow the value with `is` before it joins an array, or hold a \
               fixed mix of kinds in a tuple";
          Unknown
      | None -> (
          match
            List.find_opt
              (fun candidate ->
                List.for_all
                  (fun other ->
                    (not (types_clash ctx other candidate))
                    && conforms ctx other candidate)
                  elem_types)
              elem_types
          with
          | Some shared -> shared
          | None -> (
              match common_interfaces ctx elem_types with
              | [ iname ] -> InterfaceType iname
              | names when names <> [] ->
                  let listed =
                    String.concat ", "
                      (List.map
                         (fun iname ->
                           type_text ctx.current (InterfaceType iname))
                         names)
                  in
                  fail ();
                  report ctx span "E4004"
                    (Printf.sprintf
                       "an array's elements share more than one interface \
                        (%s); declare the array's element type"
                       listed)
                    ~hint:
                      (Printf.sprintf
                         "write `const a Array[%s] = [...]`, or convert the \
                          elements to one type"
                         (type_text ctx.current (InterfaceType (List.hd names))));
                  Unknown
              | _ ->
                  let n = List.length elem_types in
                  let rec find i j =
                    if i >= n then None
                    else if j >= n then find (i + 1) (i + 2)
                    else if
                      types_clash ctx (List.nth elem_types j)
                        (List.nth elem_types i)
                    then Some (i, j)
                    else find i (j + 1)
                  in
                  fail ();
                  (match find 0 1 with
                  | Some (at, j) ->
                      report ctx (List.nth es j).Ast.span "E4004"
                        (Printf.sprintf
                           "an array's elements must share one type: the %s is \
                            %s, the %s is %s"
                           (ordinal (j + 1))
                           (type_text ctx.current (List.nth elem_types j))
                           (ordinal (at + 1))
                           (type_text ctx.current (List.nth elem_types at)))
                        ~hint
                  | None ->
                      report ctx span "E4004"
                        "an array's elements must share one type; declare the \
                         array's element type or convert the elements"
                        ~hint);
                  Unknown)))

(* The type an expression was checked under, read back by its span;
   Unknown for one never checked. *)
let recorded_type ctx (e : Ast.expr) : t =
  match
    Hashtbl.find_opt ctx.types
      ( e.Ast.span.Emo_support.Span.file,
        e.Ast.span.Emo_support.Span.start,
        e.Ast.span.Emo_support.Span.stop )
  with
  | Some t -> t
  | None -> Unknown

(* Whether a literal's type still holds an open part — an Unknown inside an
   array, a tuple, or a map — that the type declared at its site settles. *)
let rec has_open = function
  | Unknown -> true
  | ArrayType elem -> has_open elem
  | MapType (kt, vt) -> has_open kt || has_open vt
  | TupleType ts -> List.exists has_open ts
  | _ -> false

(* A literal written where a type is declared. The site compares it whole,
   and an open element type conforms to anything — so under an open part
   each element is read against the type declared for it. A literal that
   named its element type is the site's own comparison and stays whole. *)
let rec check_open_literal ctx (expected : t) (e : Ast.expr) : unit =
  if Hashtbl.mem ctx.clashed_arrays e.Ast.span then ()
  else
    match (e.Ast.desc, expected) with
    | Ast.Array_literal es, ArrayType elem when elem <> Unknown -> (
        match recorded_type ctx e with
        | ArrayType Unknown ->
            List.iter (fun x -> check_open_element ~strict:true ctx elem x) es
        | _ -> ())
    | Ast.Tuple es, TupleType ts when List.length es = List.length ts -> (
        match recorded_type ctx e with
        | TupleType own ->
            List.iter2
              (fun x (have, want) ->
                if has_open have then check_open_element ctx want x)
              es (List.combine own ts)
        | _ -> ())
    | Ast.Map_literal entries, MapType (want_k, want_v) -> (
        match recorded_type ctx e with
        | MapType (have_k, have_v) ->
            let keys = has_open have_k and values = has_open have_v in
            List.iter
              (fun (k, v) ->
                if keys then check_open_element ctx want_k k;
                if values then check_open_element ctx want_v v)
              entries
        | _ -> ())
    | Ast.If_expr { then_expr; else_expr; _ }, _ ->
        check_open_literal ctx expected then_expr;
        check_open_literal ctx expected else_expr
    | _ -> ()

and check_open_element ?(strict = false) ctx (expected : t) (x : Ast.expr) :
    unit =
  let have = recorded_type ctx x in
  if strict && have = Unknown && not !(ctx.macro_ok) then
    report ctx x.Ast.span "E4004"
      (Printf.sprintf
         "an array's elements must have a known type: this element is %s"
         (type_text ctx.current have))
  else if have <> Unknown && not (conforms ctx have expected) then
    report ctx x.Ast.span "E4004"
      (Printf.sprintf "%s is expected here, but this element is %s"
         (type_text ctx.current expected)
         (type_text ctx.current have))
  else
    match x.Ast.desc with
    | (Ast.Array_literal _ | Ast.Tuple _ | Ast.Map_literal _ | Ast.If_expr _)
      when has_open have ->
        check_open_literal ctx expected x
    | _ -> ()

(* The argument at [index] of a call, read where its slot declares
   [expected]. *)
let check_arg ctx (args : Ast.arg list) (index : int) (expected : t) : unit =
  match List.nth_opt args index with
  | Some arg -> check_open_literal ctx expected arg.Ast.arg_value
  | None -> ()

(* The conversion families printf admits, as the checker states them.
   [Unknown] stays silent — the gradual rule — and the runtime checks. *)
let printf_slot_ok conv (ty : t) =
  match conv with
  | '*' | 'd' | 'i' | 'u' | 'o' | 'x' | 'X' -> (
      match ty with Int64 | Byte | Unknown -> true | _ -> false)
  | 'c' -> ( match ty with Char | Byte | Int64 | Unknown -> true | _ -> false)
  | 's' -> ( match ty with String | Unknown -> true | _ -> false)
  | 'f' | 'F' | 'e' | 'E' | 'g' | 'G' -> (
      match ty with Float64 | Unknown -> true | _ -> false)
  | _ -> false

let printf_slot_expects conv =
  match conv with
  | 'd' | 'i' | 'u' | 'o' | 'x' | 'X' -> "an Int64"
  | 'c' -> "a Char, Byte, or Int64"
  | 's' -> "a String"
  | 'f' | 'F' | 'e' | 'E' | 'g' | 'G' -> "a Float64"
  | _ -> "an Int64"

(* One consumed slot (a conversion or a `*`) against one element type. *)
let check_printf_slot ctx span conv (ty : t) =
  if not (printf_slot_ok conv ty) then
    report ctx span "E4004"
      (Printf.sprintf "printf: `%%%c` expects %s, got %s" conv
         (printf_slot_expects conv) (type_text ctx.current ty))

(* When the format is a literal, the checker reads it: the conversion
   grammar is validated here, and a tuple data argument has every
   element's type and count on the table — the mistakes C compilers only
   warn about are errors in Emo. A dynamic format or dynamic tuple stays
   a runtime matter; the data argument itself is always a tuple, never
   an array. *)
let check_printf ctx (args : Ast.arg list) =
  let fmt_arg = List.hd args and data_arg = List.nth args 1 in
  let data_expr = data_arg.Ast.arg_value in
  let data_type = recorded_type ctx data_expr in
  let reports_non_tuple () =
    match data_type with
    | TupleType _ | Unknown -> false
    | other ->
        report ctx data_expr.Ast.span "E4004"
          (Printf.sprintf "printf: the data must be a tuple, got %s"
             (type_text ctx.current other));
        true
  in
  match fmt_arg.Ast.arg_value.Ast.desc with
  | Ast.String fmt -> (
      let bad_data = reports_non_tuple () in
      if not bad_data then
        let parts =
          try Emo_support.Printf_format.parse fmt
          with Emo_support.Printf_format.Bad message ->
            report ctx fmt_arg.Ast.arg_value.Ast.span "E4004" message;
            []
        in
        let slots = Emo_support.Printf_format.consumed_slots parts in
        let check_elems (elem_tys : t list) =
          if List.length elem_tys <> slots then
            report ctx data_expr.Ast.span "E4004"
              (Printf.sprintf
                 "printf: the format consumes %d argument(s), the tuple has %d \
                  element(s)"
                 slots (List.length elem_tys))
          else
            (* Walk conversions and elements in lockstep; `*` slots and `%%`
               share the iteration. *)
            let elems = Array.of_list elem_tys in
            let idx = ref 0 in
            List.iter
              (fun part ->
                match part with
                | Emo_support.Printf_format.Text _ -> ()
                | Emo_support.Printf_format.Spec s ->
                    let data_span = data_expr.Ast.span in
                    (match s.width with
                    | Some Star ->
                        check_printf_slot ctx data_span '*' elems.(!idx);
                        incr idx
                    | _ -> ());
                    (match s.prec with
                    | Some Star ->
                        check_printf_slot ctx data_span '*' elems.(!idx);
                        incr idx
                    | _ -> ());
                    if s.conv <> '%' then begin
                      check_printf_slot ctx data_span s.conv elems.(!idx);
                      incr idx
                    end)
              parts
        in
        match (data_expr.Ast.desc, data_type) with
        | Ast.Tuple es, _ -> check_elems (List.map (recorded_type ctx) es)
        | _, TupleType ts -> check_elems ts
        | _, Unknown -> ()
        | _ -> ())
  | _ -> ignore (reports_non_tuple ())

(* Every name a destructuring pattern binds — the shadow refusal walks
   the same list a `case` arm's pattern would. *)
let rec pattern_bound_names (p : Ast.pattern) : string list =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> [ n ]
  | Ast.Tuple_pattern ps -> List.concat_map pattern_bound_names ps
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Pattern_literal _
  | Ast.Wildcard ->
      []

(* The same walk, with each name's own span: the script-only table keys a
   binding by the span the environment carries it under, so a def-local
   of the same name (its own span) never answers for the script's. *)
let rec pattern_bound (p : Ast.pattern) : (string * Emo_support.Span.t) list =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> [ (n, p.Ast.pattern_span) ]
  | Ast.Tuple_pattern ps -> List.concat_map pattern_bound ps
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Pattern_literal _
  | Ast.Wildcard ->
      []

(* Whether an expression mentions any of [names] or contains a `do`: the
   two shapes that keep an entry-script const off the thunk path (the
   lowering's own dependency scan), so the binding stays a
   statement-scope local of the entry body — a thunk is a function of its
   own and could see neither. *)
let rec scan_script_dep (names : string list) (e : Ast.expr) : bool =
  match e.Ast.desc with
  | Ast.Ident n | Ast.Type_ident n -> List.mem n names
  | Ast.Int64 _ | Ast.Byte _ | Ast.Float _ | Ast.Char _ | Ast.Bool _
  | Ast.String _ | Ast.Self ->
      false
  | Ast.Interpolated parts ->
      List.exists
        (function
          | Ast.Literal_text _ -> false
          | Ast.Part_expr x -> scan_script_dep names x)
        parts
  | Ast.Member (inner, _) -> scan_script_dep names inner
  | Ast.Index (a, b) -> scan_script_dep names a || scan_script_dep names b
  | Ast.Call (f, args) ->
      scan_script_dep names f
      || List.exists
           (fun (a : Ast.arg) -> scan_script_dep names a.Ast.arg_value)
           args
  | Ast.Arrow_block (_, body) -> scan_script_dep_stmts names body
  | Ast.Tuple es | Ast.Array_literal es ->
      List.exists (scan_script_dep names) es
  | Ast.Map_literal pairs ->
      List.exists
        (fun (k, v) -> scan_script_dep names k || scan_script_dep names v)
        pairs
  | Ast.Unary (_, x) -> scan_script_dep names x
  | Ast.Do _ -> true
  | Ast.Binary (_, l, r) -> scan_script_dep names l || scan_script_dep names r
  | Ast.If_expr { cond; then_expr; else_expr } ->
      scan_script_dep names cond
      || scan_script_dep names then_expr
      || scan_script_dep names else_expr
  | Ast.Quote _ -> false

and scan_script_dep_stmts (names : string list) (ss : Ast.stmt list) : bool =
  List.exists (scan_script_dep_stmt names) ss

and scan_script_dep_stmt (names : string list) (s : Ast.stmt) : bool =
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e -> scan_script_dep names e
  | Ast.Binding { init; _ } -> scan_script_dep names init
  | Ast.Assign { target; value } ->
      scan_script_dep names target || scan_script_dep names value
  | Ast.Return (Some e) -> scan_script_dep names e
  | Ast.Return None | Ast.Break | Ast.Continue -> false
  | Ast.Raise e -> scan_script_dep names e
  | Ast.If { cond; then_body; else_body } -> (
      scan_script_dep names cond
      || scan_script_dep_stmts names then_body
      ||
      match else_body with
      | None -> false
      | Some b -> scan_script_dep_stmts names b)
  | Ast.While { cond; body } ->
      scan_script_dep names cond || scan_script_dep_stmts names body
  | Ast.For { init; cond; post; body } ->
      scan_script_dep_stmt names init
      || scan_script_dep names cond
      || scan_script_dep_stmt names post
      || scan_script_dep_stmts names body
  | Ast.Case { scrutinee; branches } ->
      scan_script_dep names scrutinee || scan_script_dep_branches names branches
  | Ast.Receive branches -> scan_script_dep_branches names branches
  | Ast.Send { target; message } ->
      scan_script_dep names target || scan_script_dep names message

and scan_script_dep_branches (names : string list) (bs : Ast.branch list) : bool
    =
  List.exists
    (fun b ->
      let guarded =
        match b.Ast.guard with
        | None -> false
        | Some g -> scan_script_dep names g
      in
      guarded || scan_script_dep_stmts names b.Ast.body)
    bs

(* The E5016 test: the name resolved to an entry-script binding no def
   can reach. The table keys each binding by the very span the
   environment carries it under, so a def-local of the same name (its
   own span) never answers for the script's. *)
let script_binding (ctx : ctx) (name : string) (info : var_info) : bool =
  !(ctx.in_def)
  && List.exists
       (fun (n, s) ->
         String.equal n name
         && String.equal s.Emo_support.Span.file info.span.Emo_support.Span.file
         && s.Emo_support.Span.start = info.span.Emo_support.Span.start
         && s.Emo_support.Span.stop = info.span.Emo_support.Span.stop)
       !(ctx.script_only)

let refuse_script_binding ctx span name =
  report ctx span "E5016"
    (Printf.sprintf
       "`%s` is a top-level binding of the entry script; a def cannot reach it \
        — the script's statement scope is not visible to a def's body"
       name)
    ~hint:
      "pass the value as an argument, or bind it inside the def; a top-level \
       const whose initializer reads another script binding (or a `do`) cannot \
       become the module const a def could call"

(* The E3002 test: the name resolved to an entry-script def the eval
   walk has not reached. A statement's own expressions run in order —
   they may name only the defs the file declares before them. A body
   inside a def (mutual visibility) or inside an arrow block (its reads
   happen at call time) is exempt. *)
let later_script_def (ctx : ctx) (name : string) (info : var_info) : bool =
  (not !(ctx.in_def)) && (not !(ctx.in_deferred))
  && !(ctx.script_stmt_pos) >= 0
  && (not
        (List.exists
           (fun (n, i) -> String.equal n name && i <= !(ctx.script_stmt_pos))
           !(ctx.script_stmt_rebinds)))
  && List.exists
       (fun (n, s, i) ->
         String.equal n name && i > !(ctx.script_stmt_pos)
         && String.equal s.Emo_support.Span.file info.span.Emo_support.Span.file
         && s.Emo_support.Span.start = info.span.Emo_support.Span.start
         && s.Emo_support.Span.stop = info.span.Emo_support.Span.stop)
       !(ctx.script_def_order)

(* Whether a name still answers with a builtin's pre-bound entry: the zero
   span, which a parameter or a pattern-bound name of the program
   shadowing it lacks (a def, const, or var cannot shadow it: none takes a
   built-in function's name). *)
let is_door env name =
  match lookup_env env name with
  | Some { span = door_span; _ } -> door_span = Emo_support.Span.zero
  | None -> false

(* The short name an import binds: `import "json"` binds `json`, and
   `import "emo/pkg/sub"` binds `sub`. *)
let import_short (name : string) : string =
  match String.index_opt name '/' with
  | Some i -> String.sub name (i + 1) (String.length name - i - 1)
  | None -> name

(* W4002: a local binding, parameter, module def/foreign, or `emo` group
   member under the short name one of the module's imports binds. The name
   wins every use it is visible to — the module path test consults the
   locals first, and the runtime looks the head up in the frame first — so
   after `const file = "greet.txt"`, every `file.write` reads the string
   and the package stands unreachable under its own spelling; a parameter
   named `file` does the same inside its body. The warning refuses nothing:
   it names the import, pairing the two spans. The hint spells both fixes
   in the binding's own name — the rename, and the package alias that keeps
   the package callable — with the alias derived mechanically as
   `<short>_pkg`, so the example always wears the import's own name and
   never a word the checker guessed. The alias is the exemption too: once
   a module-level binding has handed the package another name, a later
   binding under the short name reads as deliberate and stays silent. The
   `emo` name is left to E4025: an import under it is refused, so no
   package stands to be shadowed. *)
let warn_import_shadow ctx (name, span) =
  match List.assoc_opt name !(ctx.import_shorts) with
  | Some ispan
    when (not (String.equal name "emo"))
         && not (List.mem name !(ctx.package_aliases)) ->
      warn ctx span "W4002"
        (Printf.sprintf
           "`%s` shadows the package `import \"%s\"` binds at %s — a use like \
            `%s.member` now reads this binding, not the package"
           name name
           (Emo_support.Span.to_string ispan)
           name)
        ~hint:
          (Printf.sprintf
             "rename this binding, or first give the package another name — \
              `const %s_pkg = %s` on a line above this one — and call the \
              package through that new name"
             name name)
  | _ -> ()

let rec check_expr ?expected ctx env (e : Ast.expr) : t =
  let expected : t option = expected in
  let span = e.Ast.span in
  let result = check_expr_desc ?expected ctx env span e.Ast.desc in
  Hashtbl.replace ctx.types
    ( span.Emo_support.Span.file,
      span.Emo_support.Span.start,
      span.Emo_support.Span.stop )
    result;
  result

and check_expr_desc ?expected ctx env span (desc : Ast.expr_desc) : t =
  let expected : t option = expected in
  let e = { Ast.span; desc } in
  match desc with
  | Ast.Int64 _ -> Int64
  | Ast.Byte _ -> Byte
  | Ast.Float _ -> Float64
  | Ast.Bool _ -> Bool
  | Ast.Char _ -> Char
  | Ast.String _ -> String
  | Ast.Ident name -> (
      match lookup_env env name with
      | Some info ->
          (* The var-escape rule: a `var` from an outer block referenced
             inside an arrow block can outlive its block. *)
          if info.is_var && info.depth < env.block_depth then
            report ctx span "E4012"
              (Printf.sprintf
                 "the var `%s` cannot be captured by a block that can outlive \
                  its own; use a const or a Box"
                 name);
          (* The macro namespace binds only inside a macro body: outside
             the compile-time window, a reference is a spelling error. *)
          if name = "Syntax" && not !(ctx.macro_ok) then
            report ctx span "E4301"
              "`Syntax` is a compile-time namespace — it is named only inside \
               a `// #macro` def";
          if script_binding ctx name info then
            refuse_script_binding ctx span name;
          if later_script_def ctx name info then
            report ctx span "E3002" (Printf.sprintf "`%s` is not defined" name);
          info.vtype
      | None -> (
          if name = "emo" then (
            report ctx span "E4003"
              "`emo` is the runtime namespace — it is not a value; call one of \
               its doors, like `emo.file_read`";
            Unknown)
          else
            match normalize_module ctx [ name ] with
            | Some name_path ->
                (* A module reference: the current package's subtree, or a
                   visible absolute module. *)
                ctx.refs := name_path :: !(ctx.refs);
                check_internal_value_path ctx span name_path;
                Unknown
            | None ->
                (if raw_mem_builtin name then
                   report ctx span "E4028"
                     (Printf.sprintf
                        "`%s` reaches %s: only the `riscv64` target admits it, \
                         not `%s`"
                        name (raw_mem_what name) ctx.target)
                 else if gc_heap_builtin name then
                   report ctx span "E4032"
                     (Printf.sprintf
                        "`%s` reaches the GC heap: only the interpreter run, \
                         the `c` target and the metal admit it, not `%s`"
                        name ctx.target)
                 else if out_of_scope ctx name then
                   report ctx span "E5008"
                     (Printf.sprintf "%s does not declare `%s` in its deps"
                        (package_label ctx) name)
                 else
                   let method_hint =
                     let methods = function
                       | ClassType (c, _) -> (
                           match Hashtbl.find_opt ctx.classes c with
                           | Some info -> Some info.cmethods
                           | None -> None)
                       | StructType (c, _) -> (
                           match Hashtbl.find_opt ctx.structs c with
                           | Some info -> Some info.cmethods
                           | None -> None)
                       | _ -> None
                     in
                     match lookup_env env "self" with
                     | Some info -> (
                         match methods info.vtype with
                         | Some ms when List.mem_assoc name ms ->
                             Some
                               (Printf.sprintf
                                  "a method on this type is called through \
                                   `self` — write `self.%s(...)`"
                                  name)
                         | _ -> None)
                     | None -> None
                   in
                   report ctx span "E4003" ?hint:method_hint
                     (Printf.sprintf "`%s` is not defined" name));
                Unknown))
  | Ast.Type_ident name -> (
      match resolve_type_ref ctx span name with
      | Some t -> t
      | None -> (
          if name = "Box" || name = "Exception" then Unknown
          else if name = "Syntax" then (
            (* The macro namespace in expression position: a capitalized
               name parses as a `Type_ident`, so a `Syntax.name(f)` call's
               receiver lands here rather than in the `Ident` arm — and a
               macro-body check (the editor's raw-module check, no
               expansion ahead of it) must answer the namespace, not
               "not defined". Inside the compile-time window its member
               reads check as Unknown like every builtin's; outside it is
               a spelling error, E4301 like the `Ident` form and the type
               annotation. *)
            if not !(ctx.macro_ok) then
              report ctx span "E4301"
                "`Syntax` is a compile-time namespace — it is named only \
                 inside a `// #macro` def";
            Unknown)
          else if name = "Any" then (
            report ctx span "E4004"
              "`Any` is a type, not a value or a runtime kind — every value \
               already conforms to it";
            Unknown)
          else if name = "Block" then (
            report ctx span "E4004"
              "`Block` is a type, not a value or a runtime kind — a callback \
               is called, passed, or stored";
            Unknown)
          else if
            (* The runtime's value-carrying builtins (every frame pre-binds
           them): a bare use stays a runtime question, not a checker
           one. *)
            List.mem name
              [
                "Int64";
                "Byte";
                "Float64";
                "Box";
                "Atomic";
                "Bytes";
                "List";
                "ArrayBuilder";
                "Map";
              ]
          then Unknown
          else if Hashtbl.mem ctx.groups name || Hashtbl.mem ctx.pgroups name
          then Unknown
          else
            match normalize_module ctx [ name ] with
            | Some name_path ->
                ctx.refs := name_path :: !(ctx.refs);
                check_internal_value_path ctx span name_path;
                Unknown
            | None ->
                if ctx.program_checked then (
                  (* A capitalized name that resolves to no type, group, or
                 module is a mistake the runtime only finds when the value
                 is used; report it where the name is written. *)
                  report ctx span "E4003"
                    (Printf.sprintf "`%s` is not defined" name);
                  Unknown)
                else Unknown))
  | Ast.Interpolated parts ->
      List.iter (fun p -> check_part ctx env p) parts;
      String
  | Ast.Self -> (
      match lookup_env env "self" with
      | Some info -> info.vtype
      | None ->
          report ctx span "E4003" "`self` is not defined here";
          Unknown)
  | Ast.Member (recv, name) -> (
      if
        (match recv.Ast.desc with Ast.Type_ident "P" -> true | _ -> false)
        && String.equal name "none"
      then (
        match expected with
        | Some (OptionalType _ as t) -> t
        | Some other ->
            report ctx span "E4004"
              (Printf.sprintf "`P.none` needs an optional class type, got %s"
                 (type_text ctx.current other));
            PNone
        | None ->
            report ctx span "E4004"
              "`P.none` needs an optional class type — annotate it, like \
               `const x Node? = P.none`";
            PNone)
      else if emo_receiver env recv then (
        match runtime_impl_type name with
        | Some t -> t
        | None ->
            report ctx span "E5004"
              (Printf.sprintf "the `emo` namespace has no door `%s`" name);
            Unknown)
      else
        let full = Option.value (dotted_path e) ~default:[] in
        let module_path =
          match full with
          | head :: _ when not (bound_local env head) -> true
          | _ -> false
        in
        (* A whole dotted path that names a type: `sync.WaitGroup`,
         `plot.Scale` — maybe even before a `.new` / `.member`. *)
        let type_ref =
          if module_path then resolve_type_ref ctx span (String.concat "." full)
          else None
        in
        match type_ref with
        | Some t -> t
        | None -> (
            let resolved =
              if module_path then module_prefix_of ctx full else None
            in
            match resolved with
            | Some (op, np) when List.length op = List.length full ->
                (* A qualified module reference: the whole dotted path names a
             module. *)
                ctx.refs := np :: !(ctx.refs);
                Unknown
            | Some (op, np) when List.length full = List.length op + 1 -> (
                (* A read of another module's member: the pre-registered value
             tables answer for consts/vars, and a bare def reference is
             the closure value itself. *)
                ctx.refs := np :: !(ctx.refs);
                let dotted = String.concat "." np in
                match Hashtbl.find_opt ctx.pvalues (np, name) with
                | Some t -> t
                | None -> (
                    match Hashtbl.find_opt ctx.pdefs (np, name) with
                    | Some ft -> ft
                    | None ->
                        report ctx span "E5004"
                          (Printf.sprintf "module `%s` has no member `%s`"
                             dotted name);
                        Unknown))
            | _ -> (
                match full with
                | head :: _ when module_path && out_of_scope ctx head ->
                    report ctx span "E5008"
                      (Printf.sprintf "%s does not declare `%s` in its deps"
                         (package_label ctx) head);
                    Unknown
                | _ -> (
                    let from_group =
                      (* A bare `Math.tau` / `Math.double` read: groups are global,
             so the module's own table and the program's registry both
             answer — consts carry their type, a bare def reference is
             the closure value. *)
                      match recv.Ast.desc with
                      | Ast.Type_ident gname -> (
                          match
                            match Hashtbl.find_opt ctx.groups gname with
                            | Some g -> Some g
                            | None -> Hashtbl.find_opt ctx.pgroups gname
                          with
                          | Some (defs, consts) ->
                              Some
                                (if List.mem_assoc name consts then
                                   List.assoc name consts
                                 else
                                   match
                                     List.find_opt
                                       (fun (n, _, _) -> String.equal n name)
                                       defs
                                   with
                                   | Some (_, params, ret) ->
                                       FuncType (params, ret)
                                   | None ->
                                       report ctx span "E4001"
                                         (Printf.sprintf
                                            "the group `%s` has no member `%s`"
                                            gname name);
                                       Unknown)
                          | None -> None)
                      | _ -> None
                    in
                    match from_group with
                    | Some t -> t
                    | None -> (
                        let rt = check_expr ctx env recv in
                        match rt with
                        | StructType (c, targs) -> (
                            match Hashtbl.find_opt ctx.structs c with
                            | Some info when List.mem name info.cfields -> (
                                (* the type `init` first assigns the field
                                   (recorded program-wide before any module
                                   is checked); a field no `init` typed
                                   stays dynamic *)
                                match
                                  Hashtbl.find_opt ctx.field_types (c, name)
                                with
                                | Some t ->
                                    (* A field's type may name the struct's
                                       type parameters; read through an
                                       instance, they are that instance's
                                       arguments. *)
                                    subst_type_params info.ctype_params targs t
                                | None -> Unknown)
                            | Some info ->
                                report ctx span "E4001"
                                  (Printf.sprintf "`%s` has no field `%s`"
                                     (named ctx.current c) name);
                                Unknown
                            | None -> Unknown)
                        | ClassType (c, targs) -> (
                            match Hashtbl.find_opt ctx.classes c with
                            | Some info when List.mem name info.cfields -> (
                                match
                                  Hashtbl.find_opt ctx.field_types (c, name)
                                with
                                | Some t ->
                                    subst_type_params info.ctype_params targs t
                                | None -> Unknown)
                            | Some info ->
                                report ctx span "E4001"
                                  (Printf.sprintf "`%s` has no field `%s`"
                                     (named ctx.current c) name);
                                Unknown
                            | None -> Unknown)
                        | OptionalType _ ->
                            report ctx span "E4001"
                              ~hint:
                                "narrow the optional value with `is` before \
                                 reading a field"
                              (Printf.sprintf
                                 "an optional class reference has no field `%s`"
                                 name);
                            Unknown
                        | EnumType e -> (
                            match Hashtbl.find_opt ctx.enums e with
                            | Some members when List.mem name members ->
                                EnumType e
                            | Some members ->
                                report ctx span "E4001"
                                  (Printf.sprintf "enum `%s` has no member `%s`"
                                     (named ctx.current e) name);
                                Unknown
                            | None -> Unknown)
                        | BoxType _ ->
                            report ctx span "E4001"
                              "a member access must be a call, like `x.read()`";
                            Unknown
                        | Unknown -> Unknown
                        | AnyType ->
                            report ctx span "E4001"
                              ~hint:
                                "narrow the value with `is` before reading a \
                                 field"
                              (Printf.sprintf "`Any` has no field `%s`" name);
                            Unknown
                        | BlockType | TypedBlockType _ ->
                            report ctx span "E4001"
                              ~hint:
                                "a Block is a callback — call it, pass it, or \
                                 store it"
                              (Printf.sprintf "`Block` has no field `%s`" name);
                            Unknown
                        | other ->
                            report ctx span "E4001"
                              (Printf.sprintf "%s has no field `%s`"
                                 (type_text ctx.current other)
                                 name);
                            Unknown)))))
  | Ast.Index (base, index) -> (
      let bt = check_expr ctx env base in
      let it = check_expr ctx env index in
      match bt with
      | ArrayType elem ->
          if it = Unknown || it = Int64 then elem
          else (
            report ctx span "E4004"
              (Printf.sprintf "the index must be an Int64, got %s"
                 (type_text ctx.current it));
            elem)
      | TupleType ts -> (
          match (index.Ast.desc, it) with
          | Ast.Int64 n, _ when n >= 0L && n < Int64.of_int (List.length ts)
            -> (
              match List.nth_opt ts (Int64.to_int n) with
              | Some t -> t
              | None -> Unknown)
          | Ast.Int64 n, _ ->
              report ctx span "E4006"
                (Printf.sprintf "tuple index %Ld is out of bounds for %s" n
                   (type_text ctx.current bt));
              Unknown
          | _, Int64 -> Unknown
          | _, other ->
              report ctx span "E4004"
                (Printf.sprintf "the index must be an Int64, got %s"
                   (type_text ctx.current other));
              Unknown)
      | InterfaceType i -> (
          let found =
            match Hashtbl.find_opt ctx.interfaces i with
            | Some sigs ->
                List.find_opt (fun (n, _, _) -> String.equal n "at") sigs
            | None -> None
          in
          match found with
          | Some (_, iptypes, iret) ->
              check_apply ctx env span (i ^ ".at")
                (FuncType (iptypes, iret))
                [ { Ast.arg_name = None; arg_value = index } ]
          | None ->
              report ctx span "E4004"
                (Printf.sprintf "%s does not support indexing"
                   (type_text ctx.current bt));
              Unknown)
      | StructType (c, targs) -> (
          let found =
            match Hashtbl.find_opt ctx.structs c with
            | Some info -> (
                match List.assoc_opt "at" info.cmethods with
                | Some mi -> Some (info, mi)
                | None -> None)
            | None -> None
          in
          match found with
          | Some (info, mi) ->
              check_apply ctx env span (c ^ ".at")
                (instance_method_type info targs mi)
                [ { Ast.arg_name = None; arg_value = index } ]
          | None ->
              report ctx span "E4004"
                (Printf.sprintf "%s does not support indexing"
                   (type_text ctx.current bt));
              Unknown)
      | Unknown -> Unknown
      | MapType _ ->
          report ctx span "E4004" "a Map does not support indexing; use `get`";
          Unknown
      | FuncType (params, _) ->
          report ctx span "E4004"
            (match (dotted_path base, params) with
            | Some path, [] ->
                let name = String.concat "." path in
                Printf.sprintf
                  "`%s` is a function; call it as `%s()` before indexing" name
                  name
            | Some path, _ ->
                Printf.sprintf
                  "`%s` is a function; call it before indexing its result"
                  (String.concat "." path)
            | None, _ -> "a function does not support indexing; call it first");
          Unknown
      | other ->
          report ctx span "E4004"
            (Printf.sprintf "%s does not support indexing"
               (type_text ctx.current other));
          Unknown)
  | Ast.Tuple es ->
      let expected_ts =
        match expected with
        | Some (TupleType ts)
          when List.length ts = List.length es
               && List.exists
                    (fun t ->
                      contains_any t || contains_block t
                      || match t with OptionalType _ -> true | _ -> false)
                    ts ->
            Some ts
        | _ -> None
      in
      TupleType
        (match expected_ts with
        | Some ts ->
            List.map2 (fun x t -> check_expr ~expected:t ctx env x) es ts
        | None -> List.map (check_expr ctx env) es)
  | Ast.Array_literal es ->
      let expected_elem =
        match expected with
        | Some (ArrayType elem)
          when contains_any elem || contains_block elem
               || match elem with OptionalType _ -> true | _ -> false ->
            Some elem
        | _ -> None
      in
      let elem_types =
        List.map
          (fun x ->
            match expected_elem with
            | Some elem -> check_expr ~expected:elem ctx env x
            | None -> check_expr ctx env x)
          es
      in
      ArrayType
        (if es = [] then Unknown
         else join_array_elements ctx span es elem_types expected_elem)
  | Ast.Map_literal entries ->
      let expected_kv =
        match expected with
        | Some (MapType (k, v))
          when contains_any k || contains_any v || contains_block k
               || contains_block v
               || (match k with OptionalType _ -> true | _ -> false)
               || match v with OptionalType _ -> true | _ -> false ->
            Some (k, v)
        | _ -> None
      in
      let key_types =
        List.map
          (fun (k, _) ->
            match expected_kv with
            | Some (kt, _) -> check_expr ~expected:kt ctx env k
            | None -> check_expr ctx env k)
          entries
      in
      let value_types =
        List.map
          (fun (_, v) ->
            match expected_kv with
            | Some (_, vt) -> check_expr ~expected:vt ctx env v
            | None -> check_expr ctx env v)
          entries
      in
      let kt = unify ctx key_types in
      let vt = unify ctx value_types in
      (match kt with
      | t when hashable_key t -> ()
      | other ->
          report ctx span "E4020"
            (Printf.sprintf
               "map keys must be String, Int64, Byte, Bool, Char, or Float64; \
                got %s"
               (type_text ctx.current other)));
      MapType (kt, vt)
  | Ast.Arrow_block (params, body) ->
      List.iter
        (fun p -> warn_import_shadow ctx (p.Ast.param_name, p.Ast.param_span))
        params;
      let param_types =
        List.map
          (fun p ->
            (p.Ast.param_name, decl_to_type ~lenient:true ctx p.Ast.param_type))
          params
      in
      let inner =
        List.fold_left2
          (fun env p (_, vtype) ->
            bind env p.Ast.param_name
              {
                vtype;
                is_var = false;
                depth = env.depth;
                span = p.Ast.param_type.Ast.type_span;
              })
          {
            (child_scope env) with
            block_depth = env.depth;
            frame_base = env.depth + 1;
            ret = None;
            in_void = false;
            in_init = false;
            in_function = true;
            loop_depth = 0;
          }
          params param_types
      in
      let sink = ref [] in
      let saved = ctx.ret_sink in
      ctx.ret_sink <- sink;
      let bare = ref [] in
      let saved_bare = ctx.bare_returns in
      ctx.bare_returns <- bare;
      let was_deferred = !(ctx.in_deferred) in
      ctx.in_deferred := true;
      let (_ : env) =
        List.fold_left (fun env s -> check_stmt ctx env s) inner body
      in
      ctx.in_deferred := was_deferred;
      ctx.ret_sink <- saved;
      ctx.bare_returns <- saved_bare;
      let rets = List.rev !sink in
      let inferred = match rets with [] -> Void | _ -> unify ctx rets in
      (* A block that returns a value must return on every path; a block
         with no return is a Void block and may simply end. *)
      if rets <> [] && not (definitely_returns ctx body) then
        report ctx span "E4017"
          "this block returns a value, so every path must end in `return`";
      (* A bare `return` ends a Void block early; a block that returns a
         value owes one, so its bare returns refuse once the value is
         known. *)
      if rets <> [] then
        List.iter
          (fun sp ->
            report ctx sp "E4018"
              "this block returns a value; `return` must carry one")
          (List.rev !bare);
      FuncType (param_types, inferred)
  | Ast.Unary (op, x) -> (
      let xt = check_expr ctx env x in
      match (op, xt) with
      | Ast.Not, Bool -> Bool
      | Ast.Not, Unknown -> Bool
      | Ast.Not, other ->
          report ctx span "E4004"
            (Printf.sprintf "operator `!` expects a Bool, got %s"
               (type_text ctx.current other));
          Bool
      | Ast.Neg, Int64 -> Int64
      | Ast.Neg, Unknown ->
          (* the value keeps the runtime's kind — a gradual operand may
             be a Float, and an Int64-typed result unboxed it as an
             integer (garbage on c) *)
          Unknown
      | Ast.Neg, Byte ->
          report ctx span "E4004"
            "operator `-` does not apply to the unsigned Byte";
          Unknown
      | Ast.Neg, Float64 -> Float64
      | Ast.Neg, other ->
          report ctx span "E4004"
            (Printf.sprintf "operator `-` expects a number, got %s"
               (type_text ctx.current other));
          Unknown
      | Ast.Bit_not, Int64 -> Int64
      | Ast.Bit_not, Unknown ->
          (* the value keeps the runtime's kind — a gradual operand may
             be a Byte, and an Int64-typed result unboxed it as an
             integer (the negation's rule) *)
          Unknown
      | Ast.Bit_not, Byte -> Byte
      | Ast.Bit_not, other ->
          report ctx span "E4004"
            (Printf.sprintf "operator `~` expects an Int64, got %s"
               (type_text ctx.current other));
          Unknown)
  | Ast.Binary (op, l, r) -> check_binary ctx env span op l r
  | Ast.If_expr { cond; then_expr; else_expr } -> (
      let ct = check_expr ctx env cond in
      (match ct with
      | Bool | Unknown -> ()
      | other ->
          report ctx cond.Ast.span "E4004"
            (Printf.sprintf
               "the if expression's condition must be a Bool, got %s"
               (type_text ctx.current other)));
      let tt = check_expr ctx (narrowed_then_env ctx env cond) then_expr in
      let et = check_expr ctx (narrowed_else_env ctx env cond) else_expr in
      if tt = et then tt
      else
        match (tt, et) with
        | Unknown, t | t, Unknown -> t
        | _ ->
            report ctx span "E4019"
              (Printf.sprintf
                 "the if expression's branches have different types: %s vs %s"
                 (type_text ctx.current tt) (type_text ctx.current et));
            Unknown)
  | Ast.Do operand ->
      (* `do` spawns a process, and the spawn's callee is one of this
         program's own defs. A builtin door under a `do` lowered as a
         spawn whose "closure" word was the door's own return value —
         the spawn thunk jumped through it (the T3.7 note's wild jump);
         the refusal is that record's loud seat. The program's own
         names answer first: a name of the program that shadows a door
         is no door, and spawns as any name does. *)
      (match operand.Ast.desc with
      | Ast.Call ({ Ast.desc = Ast.Ident name; _ }, _) -> (
          (* The pre-bound surface (empty_env's doors) carries the zero
             span; a parameter or a pattern-bound name of the program
             shadows it with a real span, and spawns as any name does —
             a def, a const, or a var cannot take the name (the
             reserved-name rule). The name still answering its pre-bind
             is the name that will lower as a door. *)
          match lookup_env env name with
          | Some { span = s; _ } when s = Emo_support.Span.zero ->
              report ctx operand.Ast.span "E4031"
                (Printf.sprintf
                   "`do` spawns a process, and `%s` is a builtin door, not a \
                    def of this program"
                   name)
                ~hint:
                  "spawn a def that calls the door, and call the door plainly \
                   inside it"
          | _ -> ())
      | _ -> ());
      ignore (check_expr ctx env operand);
      Pid
  | Ast.Quote q ->
      (* compile-time only: the template carries placeholder identifiers
         and is checked where it splices, never here *)
      if not !(ctx.macro_ok) then
        report ctx span "E4301"
          "`quote` is compile-time — it is written only inside a `// #macro` \
           def";
      List.iter (fun (_, he) -> ignore (check_expr ctx env he)) q.Ast.holes;
      SyntaxType
  | Ast.Call (callee, args) -> (
      match callee.Ast.desc with
      | Ast.Member (recv, mname) ->
          check_method_call ctx env span recv mname args
      | _ ->
          let ft = check_expr ctx env callee in
          let t = check_apply ctx env span "this call" ft args in
          (match callee.Ast.desc with
          | Ast.Ident "printf" when List.length args = 2 ->
              check_printf ctx args
          | _ -> ());
          t)

(* Validates the arguments of a call against a known signature: arity,
   argument order, unknown or duplicate named arguments, and provable
   type mismatches. Returns the result type. *)
and check_apply ctx env span what ft args : t =
  let arg_values =
    match ft with
    | FuncType (params, _) ->
        let slots =
          arg_slots params (List.map (fun a -> (a.Ast.arg_name, Unknown)) args)
        in
        let params = Array.of_list params in
        List.map2
          (fun a (slot, _) ->
            let t =
              if slot >= 0 && slot < Array.length params then
                check_expr ~expected:(snd params.(slot)) ctx env a.Ast.arg_value
              else check_expr ctx env a.Ast.arg_value
            in
            (a.Ast.arg_name, t))
          args slots
    | _ ->
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
  in
  match ft with
  | FuncType (params, ret) ->
      let positionals = List.filter_map (fun a -> a) in
      ignore positionals;
      let seen = Hashtbl.create 4 in
      List.iter
        (fun (n, _) ->
          match n with
          | Some name ->
              if Hashtbl.mem seen name then
                report ctx span "E4009"
                  (Printf.sprintf "the argument `%s` is passed twice" name);
              Hashtbl.replace seen name ()
          | None -> ())
        arg_values;
      (* Argument order: a call reads in parameter order. A positional
         argument never follows a named one — the one exception is the
         block the call ends with, which is the final argument by
         construction, whether attached or written in the list — and a
         named argument never reaches back to an earlier parameter. *)
      let param_index name =
        let rec go i = function
          | [] -> -1
          | (pn, _) :: rest -> if pn = name then i else go (i + 1) rest
        in
        go 0 params
      in
      let last = List.length args - 1 in
      let cursor = ref 0 in
      let seen_named = ref false in
      let placed = Hashtbl.create 4 in
      List.iteri
        (fun i a ->
          match a.Ast.arg_name with
          | None ->
              let attached_block =
                i = last
                &&
                match a.Ast.arg_value.Ast.desc with
                | Ast.Arrow_block _ -> true
                | _ -> false
              in
              if !seen_named && not attached_block then
                report ctx span "E4009"
                  (Printf.sprintf
                     "%s passes a positional argument after a named one" what);
              incr cursor
          | Some name ->
              let idx = param_index name in
              if idx >= 0 && not (Hashtbl.mem placed name) then (
                seen_named := true;
                Hashtbl.replace placed name ();
                if idx < !cursor then
                  report ctx span "E4009"
                    (Printf.sprintf "%s passes `%s` out of parameter order" what
                       name);
                cursor := idx + 1))
        args;
      if List.length arg_values <> List.length params then
        report ctx span "E4009"
          (Printf.sprintf "%s expects %d argument(s), got %d" what
             (List.length params) (List.length arg_values));
      List.iter
        (fun (n, _) ->
          match n with
          | Some name ->
              if not (List.exists (fun (pn, _) -> pn = name) params) then
                report ctx span "E4009"
                  (Printf.sprintf "%s has no parameter named `%s`" what name)
          | None -> ())
        arg_values;
      (* Type conformance, read at the slot each argument fills. A literal
         with an open element type conforms to any slot of its kind, so its
         elements are read against the parameter's type as well. *)
      let params = Array.of_list params in
      List.iter
        (fun (arg, (slot, vt)) ->
          if slot >= 0 then (
            let _, pt = params.(slot) in
            check_open_literal ctx pt arg.Ast.arg_value;
            if not (conforms ctx vt pt) then
              report ctx span "E4004"
                (Printf.sprintf "argument `%s` expects %s, got %s"
                   (fst params.(slot))
                   (type_text ctx.current pt) (type_text ctx.current vt))))
        (List.combine args (arg_slots (Array.to_list params) arg_values));
      ret
  | Unknown -> Unknown
  | TypedBlockType (ps, ret) ->
      List.iter
        (fun a ->
          match a.Ast.arg_name with
          | Some name ->
              report ctx span "E4009"
                (Printf.sprintf
                   "this callback takes positional arguments only, not `%s`"
                   name)
          | None -> ())
        args;
      if List.length args <> List.length ps then
        report ctx span "E4009"
          (Printf.sprintf "%s expects %d argument(s), got %d" what
             (List.length ps) (List.length args))
      else
        List.iter
          (fun (pt, a) ->
            let vt = check_expr ctx env a.Ast.arg_value in
            check_open_literal ctx pt a.Ast.arg_value;
            if not (conforms ctx vt pt) then
              report ctx span "E4004"
                (Printf.sprintf "callback argument expects %s, got %s"
                   (type_text ctx.current pt) (type_text ctx.current vt)))
          (List.combine ps args);
      ret
  | BlockType -> Unknown
  | StructType (c, _) ->
      report ctx span "E4009"
        (Printf.sprintf "a struct is not callable; use `%s.new`" c);
      Unknown
  | ClassType (c, _) ->
      report ctx span "E4009"
        (Printf.sprintf "a class is not callable; use `%s.new`" c);
      Unknown
  | AnyType ->
      report ctx span "E4009"
        ~hint:"narrow the value with `is` before calling it"
        "a value of type Any is not callable";
      Unknown
  | other ->
      report ctx span "E4009"
        (Printf.sprintf "%s is not callable" (type_text ctx.current other));
      Unknown

(* The parameter slot each argument of a call fills — the one pairing every
   rule on a call's arguments reads: a named argument addresses its
   parameter, a positional one the first free slot in order. -1 is an
   argument that fits no parameter; the arity and name checks have said so
   by the time a caller reads the slots. *)
and arg_slots (params : (string * t) list)
    (arg_values : (string option * t) list) : (int * t) list =
  let params = Array.of_list params in
  let used = Array.make (Array.length params) false in
  let free_slot () =
    let rec go i =
      if i >= Array.length params then -1
      else if used.(i) then go (i + 1)
      else i
    in
    let i = go 0 in
    if i >= 0 then used.(i) <- true;
    i
  in
  List.map
    (fun (n, vt) ->
      let slot =
        match n with
        | Some name ->
            let rec go i =
              if i >= Array.length params then -1
              else if fst params.(i) = name then i
              else go (i + 1)
            in
            let i = go 0 in
            if i >= 0 then used.(i) <- true;
            i
        | None -> free_slot ()
      in
      (slot, vt))
    arg_values

(* What a call's arguments teach the struct's type parameters: each argument
   is read against the parameter it fills — `push(v T)` met by an Int64
   settles T — and an argument the instance already settled keeps its own
   type, so the call's argument is checked against it and a second,
   different type is the ordinary argument mismatch. *)
and learn_type_args (info : struct_info) (targs : t list)
    (params : (string * t) list) (arg_values : (string option * t) list) :
    t list =
  let params = Array.of_list params in
  let learned =
    List.concat_map
      (fun (slot, vt) ->
        if slot < 0 then []
        else infer_type_args info.ctype_params (snd params.(slot)) vt)
      (arg_slots (Array.to_list params) arg_values)
  in
  settle_type_args info.ctype_params targs learned

(* Method calls: dispatch on the receiver's known type against the collected
   declarations; the builtin method set is typed inline. Unknown receivers
   stay unchecked. *)
(* A call through a qualified module path: the pre-registered tables
   answer for defs and consts/vars — both are applied through the same
   callable check a local name's value meets; an unknown member reports
   statically what the runtime's module loader raises. *)
and check_module_member_call ctx env span (mpath : string list) mname args : t =
  ctx.refs := mpath :: !(ctx.refs);
  (* The qualified call's route never evaluates its receiver as an
     expression, so the dotted-path seat never ran: the subtree rule
     reports here. *)
  check_internal_value_path ctx span mpath;
  let dotted = String.concat "." mpath in
  match Hashtbl.find_opt ctx.pdefs (mpath, mname) with
  | Some ft -> check_apply ctx env span (dotted ^ "." ^ mname) ft args
  | None -> (
      match Hashtbl.find_opt ctx.pvalues (mpath, mname) with
      | Some t -> check_apply ctx env span (dotted ^ "." ^ mname) t args
      | None ->
          report ctx span "E5004"
            (Printf.sprintf "module `%s` has no member `%s`" dotted mname);
          Unknown)

(* Whether a call's receiver is written as a type's own name and not as a
   value: a bare path, `Id` or `shapes.Circle`, whose last segment is a
   type name. A binding's name is lowercase by the parser's own rule
   (E2007), so an instance is always reached through a lowercase segment
   — `p.get()`, `self.get()`, `shapes.origin.get()` — and never this way. *)
and receiver_names_type (recv : Ast.expr) : bool =
  let rec plain_path e =
    match e.Ast.desc with
    | Ast.Ident _ | Ast.Type_ident _ -> true
    | Ast.Member (inner, _) -> plain_path inner
    | _ -> false
  in
  let last_is_type e =
    match e.Ast.desc with
    | Ast.Type_ident _ -> true
    | Ast.Member (_, name) ->
        name <> "" && Char.uppercase_ascii name.[0] = name.[0]
    | _ -> false
  in
  plain_path recv && last_is_type recv

and check_method_call ctx env span recv mname args : t =
  if emo_receiver env recv then (
    match runtime_impl_type mname with
    | Some ft -> check_apply ctx env span ("emo." ^ mname) ft args
    | None ->
        report ctx span "E5004"
          (Printf.sprintf "the `emo` namespace has no door `%s`" mname);
        Unknown)
  else
    (match dotted_path recv with
      | Some full -> (
          (* A receiver that is exactly a module path (its head not
           shadowed by a local): the call goes through the program's
           signature tables. *)
          let module_path =
            match full with
            | head :: _ when not (bound_local env head) -> true
            | _ -> false
          in
          if not module_path then Unknown
          else
            match module_prefix_of ctx full with
            | Some (op, np) when List.length op = List.length full ->
                check_module_member_call ctx env span np mname args
            | _ -> (
                match full with
                | head :: _ when out_of_scope ctx head ->
                    report ctx span "E5008"
                      (Printf.sprintf "%s does not declare `%s` in its deps"
                         (package_label ctx) head);
                    Unknown
                | _ -> Unknown))
      | None -> (
          match recv.Ast.desc with
          | Ast.Type_ident gname -> (
              (* The module's own groups first, then the program's global
               registry — groups are callable by bare name from any
               module. *)
              match
                match Hashtbl.find_opt ctx.groups gname with
                | Some g -> Some g
                | None -> Hashtbl.find_opt ctx.pgroups gname
              with
              | Some (defs, consts) -> (
                  match List.assoc_opt mname consts with
                  | Some t ->
                      check_apply ctx env span (gname ^ "." ^ mname) t args
                  | None -> (
                      match
                        List.find_opt
                          (fun (n, _, _) -> String.equal n mname)
                          defs
                      with
                      | Some (_, params, ret) ->
                          check_apply ctx env span
                            (gname ^ "." ^ mname)
                            (FuncType (params, ret))
                            args
                      | None ->
                          report ctx span "E4001"
                            (Printf.sprintf "the group `%s` has no member `%s`"
                               gname mname);
                          Unknown))
              | None -> Unknown)
          | _ -> Unknown))
    |> fun fallback ->
    if fallback <> Unknown then fallback
    else if
      match recv.Ast.desc with
      | Ast.Type_ident g when Hashtbl.mem ctx.groups g -> true
      | Ast.Type_ident g when Hashtbl.mem ctx.pgroups g -> true
      | _ -> false
    then fallback
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "List", "new" -> true
      | _ -> false
    then (
      if
        (* List.new(array) — the deque's constructor. The one argument is an
       Array; its element type becomes the List's element type. *)
        List.length args <> 1
      then (
        report ctx span "E4009"
          (Printf.sprintf "`List.new` expects 1 argument, got %d"
             (List.length args));
        ListType Unknown)
      else
        let { Ast.arg_name; arg_value; _ } = List.hd args in
        (match arg_name with
        | Some n ->
            report ctx arg_value.Ast.span "E4009"
              (Printf.sprintf "`List.new` takes a positional Array, got `%s`" n)
        | None -> ());
        match check_expr ctx env arg_value with
        | ArrayType elem -> ListType (if elem = Unknown then Unknown else elem)
        | Unknown -> ListType Unknown
        | other ->
            report ctx arg_value.Ast.span "E4004"
              (Printf.sprintf "`List.new` expects an Array, got %s"
                 (type_text ctx.current other));
            ListType Unknown)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Box", "new" -> true
      | _ -> false
    then (
      (* Box.new(v) — the one mutable cell's constructor. The argument's
       type is the cell's element type, so `read` and `replace` check
       against it; every other member on a box is refused. *)
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      match arg_values with
      | [ (None, vt) ] -> BoxType vt
      | [ (Some n, _) ] ->
          report ctx span "E4009"
            (Printf.sprintf "`Box.new` takes a positional value, got `%s`" n);
          BoxType Unknown
      | _ ->
          report ctx span "E4009"
            (Printf.sprintf "`Box.new` expects 1 argument, got %d"
               (List.length arg_values));
          BoxType Unknown)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Atomic", "new" -> true
      | _ -> false
    then (
      (* Atomic.new(v) — the synchronized cell's constructor. The argument's
       type is the payload, and the payload scope is the two scalars: an
       Int64 or Bool cell checks, anything else refuses by name (the
       annotation form refuses through decl_to_type). *)
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      match arg_values with
      | [ (None, vt) ] ->
          if atomic_payload_ok vt then AtomicType vt
          else (
            refuse_atomic_payload ctx span vt;
            AtomicType Unknown)
      | [ (Some n, _) ] ->
          report ctx span "E4009"
            (Printf.sprintf "`Atomic.new` takes a positional value, got `%s`" n);
          AtomicType Unknown
      | _ ->
          report ctx span "E4009"
            (Printf.sprintf "`Atomic.new` expects 1 argument, got %d"
               (List.length arg_values));
          AtomicType Unknown)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "ArrayBuilder", "new" -> true
      | _ -> false
    then (
      (* ArrayBuilder.new() — the builder is born empty, so it takes no
       argument: its element type is Unknown until the first `push` whose
       argument type is known pins it. That pin is applied by
       `pin_builder_push`, not here — see the Expr_stmt arm of check_stmt. *)
      if args <> [] then
        report ctx span "E4009"
          (Printf.sprintf "`ArrayBuilder.new` expects no arguments, got %d"
             (List.length args));
      BuilderType Unknown)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Bytes", "new" -> true
      | _ -> false
    then (
      (* Bytes.new(n) — the zero-filled byte buffer, one Int64 length.
       The constructor's own answer carries the Bytes type (T8.24): a
       receiver the emitters can key on, where it was Unknown before and
       only the eval and the c backend answered by the node's shape. *)
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      match arg_values with
      | [ (None, Int64) ] | [ (Some "n", Int64) ] -> Bytes
      | [ (_, vt) ] ->
          report ctx span "E4004"
            (Printf.sprintf "`Bytes.new` expects an Int64 length, got %s"
               (type_text ctx.current vt));
          Bytes
      | _ ->
          report ctx span "E4009"
            (Printf.sprintf "`Bytes.new` expects 1 argument, got %d"
               (List.length arg_values));
          Bytes)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Byte", "from_int64" -> true
      | _ -> false
    then (
      (* Byte.from_int64(n) — the range-checked narrowing, and the answer
       carries the Byte type (the `Bytes.new` rule's own): a receiver the
       emitters can key on, where it was Unknown before and the value fell
       to the dynamic dispatch — the metal's arithmetic helpers refuse a
       Byte whose type they cannot see. The argument reads a gradual Int64
       the way the Bytes accessors do; the runtime binds positionally, so
       the name is not the checker's question. *)
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      match arg_values with
      | [ (_, (Int64 | Unknown)) ] -> Byte
      | [ (_, vt) ] ->
          report ctx span "E4004"
            (Printf.sprintf "`Byte.from_int64` expects an Int64, got %s"
               (type_text ctx.current vt));
          Byte
      | _ ->
          report ctx span "E4009"
            (Printf.sprintf "`Byte.from_int64` expects 1 argument, got %d"
               (List.length arg_values));
          Byte)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Float64", "from_bits" -> true
      | _ -> false
    then (
      (* Float64.from_bits(n) — the bit-pattern reading, its answer carrying
       the Float64 type for the same reason. *)
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      match arg_values with
      | [ (_, (Int64 | Unknown)) ] -> Float64
      | [ (_, vt) ] ->
          report ctx span "E4004"
            (Printf.sprintf "`Float64.from_bits` expects an Int64, got %s"
               (type_text ctx.current vt));
          Float64
      | _ ->
          report ctx span "E4009"
            (Printf.sprintf "`Float64.from_bits` expects 1 argument, got %d"
               (List.length arg_values));
          Float64)
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Exception", ("new" | "with_data") -> true
      | _ -> false
    then (
      (* The shipped exception struct: `new` takes the message String, and
       `with_data` takes the message and a data Map — two fixed-arity
       constructors, no optional argument. The data rides the instance
       and reads back through `e.data`. Named arguments keep
       message-first order: the runtime binds positionally. The
       construction is admitted only inside a `raise` operand: there is
       no catch, so a held exception has no reader, and the compiled
       targets answer the held construction five ways (CHECK.md) — the
       checker refuses the shape before any target answers. *)
      if not !(ctx.in_raise) then
        report ctx span "E4037"
          (Printf.sprintf
             "`Exception.%s` builds what a `raise` carries — construct it \
              inside the `raise`, as its operand"
             mname)
          ~hint:
            (Printf.sprintf
               "write `raise Exception.%s(...)`; a built exception has no \
                other reader — there is no catch, and on the compiled targets \
                the construction itself is the raise"
               mname);
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      let message_ok = function String | Unknown -> true | _ -> false in
      let data_ok = function MapType _ | Unknown -> true | _ -> false in
      let check_arg label ok v =
        if not (ok v) then
          report ctx span "E4004"
            (Printf.sprintf "`Exception.%s` expects %s, got %s" mname label
               (type_text ctx.current v))
      in
      match (mname, arg_values) with
      | "new", [ (Some "message", mt) ] | "new", [ (None, mt) ] ->
          check_arg "`message` to be a String" message_ok mt;
          StructType ("Exception", [])
      | "with_data", [ (Some "message", mt); (Some "data", dt) ]
      | "with_data", [ (Some "message", mt); (None, dt) ]
      | "with_data", [ (None, mt); (Some "data", dt) ]
      | "with_data", [ (None, mt); (None, dt) ] ->
          check_arg "`message` to be a String" message_ok mt;
          check_arg "`data` to be a Map" data_ok dt;
          StructType ("Exception", [])
      | "new", _ ->
          report ctx span "E4009"
            "`Exception.new` expects exactly one argument, the message String; \
             a data Map goes to `Exception.with_data`";
          StructType ("Exception", [])
      | _ ->
          report ctx span "E4009"
            "`Exception.with_data` expects `message` and `data`: a String and \
             a Map";
          StructType ("Exception", []))
    else if
      match (recv.Ast.desc, mname) with
      | Ast.Type_ident "Map", "new" -> true
      | _ -> false
    then (
      (* Map.new((k1, v1), (k2, v2), ...) — the hash map's constructor. Each
       argument is a (key, value) pair; key and value types unify across the
       pairs like a literal's entries, and keys must be hashable. *)
      let pair_types =
        List.map
          (fun { Ast.arg_name; arg_value; _ } ->
            (match arg_name with
            | Some n ->
                report ctx arg_value.Ast.span "E4009"
                  (Printf.sprintf "`Map.new` takes positional pairs, got `%s`" n)
            | None -> ());
            match check_expr ctx env arg_value with
            | TupleType [ k; v ] -> Some (k, v)
            | TupleType _ ->
                report ctx arg_value.Ast.span "E4009"
                  "`Map.new` takes (key, value) pairs of two elements";
                None
            | Unknown -> None
            | other ->
                report ctx arg_value.Ast.span "E4009"
                  (Printf.sprintf "`Map.new` takes (key, value) pairs, got %s"
                     (type_text ctx.current other));
                None)
          args
      in
      let kt = unify ctx (List.filter_map (Option.map fst) pair_types) in
      let vt = unify ctx (List.filter_map (Option.map snd) pair_types) in
      (match kt with
      | t when hashable_key t -> ()
      | other ->
          report ctx span "E4020"
            (Printf.sprintf
               "map keys must be String, Int64, Byte, Bool, Char, or Float64; \
                got %s"
               (type_text ctx.current other)));
      MapType (kt, vt))
    else if
      (* `v.is(String)` — the built-in kind names are `is` targets in
         their own right: the target names a runtime value kind, so it
         checks as a type, never as a value expression. *)
      match (mname, args) with
      | ( "is",
          [
            {
              Ast.arg_name = None;
              arg_value = { Ast.desc = Ast.Type_ident name; _ };
              _;
            };
          ] ) ->
          Emo_support.builtin_value_kind name
      | _ -> false
    then (
      let recv_t = check_expr ctx env recv in
      (match recv_t with
      | BlockType | TypedBlockType _ ->
          report ctx span "E4001"
            ~hint:"a Block is a callback — call it, pass it, or store it"
            "NoMethodError: `Block` has no method `is`"
      | _ -> ());
      Bool)
    else
      let base = check_expr ctx env recv in
      let arg_values =
        List.map
          (fun a -> (a.Ast.arg_name, check_expr ctx env a.Ast.arg_value))
          args
      in
      (* the arguments as written, for the literal read a typed slot gets:
         one branch below binds `args` to their types *)
      let arg_exprs = args in
      (* Whether this receiver is an open empty container whose first
         append or push may settle its element type: a const binding born
         from an empty literal/List constructor (marked in ctx), or a
         fresh empty literal / `List.new([])` temporary. *)
      let open_receiver_with (allow_var : bool) =
        match recv.Ast.desc with
        | Ast.Ident name -> (
            match lookup_env env name with
            | Some info
              when is_open_binding ctx info && (allow_var || not info.is_var) ->
                true
            | _ -> false)
        | Ast.Array_literal [] -> true
        | Ast.Call
            ( {
                Ast.desc =
                  Ast.Member ({ Ast.desc = Ast.Type_ident "List"; _ }, "new");
                _;
              },
              [ arg ] ) -> (
            match arg.Ast.arg_value.Ast.desc with
            | Ast.Array_literal [] -> true
            | Ast.Ident n -> (
                match lookup_env env n with
                | Some info -> is_open_binding ctx info
                | None -> false)
            | _ -> false)
        | _ -> false
      in
      let open_receiver = open_receiver_with true in
      let open_receiver_const = open_receiver_with false in
      let none_expected result =
        if List.length args = 0 then result
        else (
          report ctx span "E4009"
            (Printf.sprintf "`%s` expects no arguments, got %d" mname
               (List.length args));
          result)
      in
      let builtin0 = none_expected in
      let one_expected result =
        if List.length args = 1 then result
        else (
          report ctx span "E4009"
            (Printf.sprintf "`%s` expects 1 argument, got %d" mname
               (List.length args));
          result)
      in
      match (base, mname) with
      | ((BlockType | TypedBlockType _) as bt), "call" ->
          check_apply ctx env span "Block.call" bt args
      | (BlockType | TypedBlockType _), m ->
          report ctx span "E4001"
            ~hint:"a Block is a callback — call it, pass it, or store it"
            (Printf.sprintf "NoMethodError: `Block` has no method `%s`" m);
          Unknown
      | StructType (c, targs), "new" -> (
          match Hashtbl.find_opt ctx.structs c with
          | Some info -> (
              match info.cinit_params with
              | Some params ->
                  (* The constructor's arguments teach the struct's type
                     parameters what they are — `Pair.new(1, "a")` is a
                     `Pair[Int64, String]` — and every argument is then
                     checked against the signature read at that instance. *)
                  let targs = learn_type_args info targs params arg_values in
                  check_apply ctx env span (c ^ ".new")
                    (FuncType
                       ( List.map
                           (fun (n, pt) ->
                             (n, subst_type_params info.ctype_params targs pt))
                           params,
                         StructType (c, targs) ))
                    args
              | None ->
                  if List.length args > 0 then
                    report ctx span "E4009"
                      (Printf.sprintf
                         "struct `%s` declares no `init`; `new` takes no \
                          arguments"
                         (named ctx.current c));
                  StructType (c, targs))
          | None -> Unknown)
      | StructType _, "is" -> one_expected Bool
      | ClassType (c, targs), "new" -> (
          match Hashtbl.find_opt ctx.classes c with
          | Some info -> (
              match info.cinit_params with
              | Some params ->
                  let targs = learn_type_args info targs params arg_values in
                  check_apply ctx env span (c ^ ".new")
                    (FuncType
                       ( List.map
                           (fun (n, pt) ->
                             (n, subst_type_params info.ctype_params targs pt))
                           params,
                         ClassType (c, targs) ))
                    args
              | None ->
                  if List.length args > 0 then
                    report ctx span "E4009"
                      (Printf.sprintf
                         "class `%s` declares no `init`; `new` takes no \
                          arguments"
                         (named ctx.current c));
                  ClassType (c, targs))
          | None -> Unknown)
      | ClassType _, "is" -> one_expected Bool
      | (StructType _ | ClassType _ | InterfaceType _), _
        when receiver_names_type recv ->
          (* A method runs on an instance, and the receiver here is the
             type's own name — `Id.of(1)`, `shapes.Circle.area(1)` — with
             no instance under it. The wasm emitter used to answer such a call;
             the interpreter and c fail it at run time, and an interface has no
             dispatch to find on any of them. A def that needs no state is
             declared in an `emo` group, never on a struct or class. *)
          let kind, name =
            match base with
            | StructType (c, _) -> ("struct", c)
            | ClassType (c, _) -> ("class", c)
            | InterfaceType i -> ("interface", i)
            | _ -> ("type", "")
          in
          report ctx span "E4036"
            ?hint:
              (Some
                 "a method runs on an instance; a def that needs no state is \
                  declared in an `emo` group")
            (Printf.sprintf
               "`%s` calls a method on the %s `%s` itself, which has no \
                instance to run it"
               (call_name { recv with Ast.desc = Ast.Member (recv, mname) })
               kind (named ctx.current name));
          Unknown
      | StructType (c, targs), _ -> (
          match Hashtbl.find_opt ctx.structs c with
          | Some info -> (
              match List.assoc_opt mname info.cmethods with
              | Some mi ->
                  let targs =
                    learn_type_args info targs mi.mparams arg_values
                  in
                  note_type_args ctx env recv span c targs;
                  check_apply ctx env span
                    (c ^ "." ^ mname)
                    (instance_method_type info targs mi)
                    args
              | None when String.equal mname "to_string" -> builtin0 String
              | None ->
                  report ctx span "E4001"
                    ?hint:
                      (Option.map
                         (fun d -> Printf.sprintf "did you mean `%s`?" d)
                         (near_miss mname (List.map fst info.cmethods)))
                    (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
                       (named ctx.current c) mname);
                  Unknown)
          | None -> Unknown)
      | ClassType (c, targs), _ -> (
          match Hashtbl.find_opt ctx.classes c with
          | Some info -> (
              match List.assoc_opt mname info.cmethods with
              | Some mi ->
                  let targs =
                    learn_type_args info targs mi.mparams arg_values
                  in
                  note_type_args ctx env recv span c targs;
                  check_apply ctx env span
                    (c ^ "." ^ mname)
                    (instance_method_type info targs mi)
                    args
              | None when String.equal mname "to_string" -> builtin0 String
              | None ->
                  report ctx span "E4001"
                    ?hint:
                      (Option.map
                         (fun d -> Printf.sprintf "did you mean `%s`?" d)
                         (near_miss mname (List.map fst info.cmethods)))
                    (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
                       (named ctx.current c) mname);
                  Unknown)
          | None -> Unknown)
      | InterfaceType _, "is" -> one_expected Bool
      | InterfaceType i, _ -> (
          match Hashtbl.find_opt ctx.interfaces i with
          | Some sigs -> (
              match
                List.find_opt (fun (n, _, _) -> String.equal n mname) sigs
              with
              | Some (_, iptypes, iret) ->
                  check_apply ctx env span
                    (i ^ "." ^ mname)
                    (FuncType (iptypes, iret))
                    args
              | None when String.equal mname "to_string" -> builtin0 String
              | None ->
                  report ctx span "E4001"
                    ?hint:
                      (Option.map
                         (fun d -> Printf.sprintf "did you mean `%s`?" d)
                         (near_miss mname (List.map (fun (n, _, _) -> n) sigs)))
                    (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
                       (named ctx.current i) mname);
                  Unknown)
          | None -> Unknown)
      | v, "to_string" -> builtin0 String
      | TcpConn, "read_line" -> builtin0 (TupleType [ EnumType "R"; String ])
      | TcpConn, "read_exactly" -> (
          match arg_values with
          | [ (None, Int64) ] | [ (Some "n", Int64) ] ->
              TupleType [ EnumType "R"; String ]
          | [ (_, other) ] ->
              report ctx span "E4004"
                (Printf.sprintf "`read_exactly` expects Int64, got %s"
                   (type_text ctx.current other));
              TupleType [ EnumType "R"; String ]
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`read_exactly` expects 1 argument, got %d"
                   (List.length arg_values));
              TupleType [ EnumType "R"; String ])
      | TcpConn, "read_all" -> builtin0 (TupleType [ EnumType "R"; String ])
      | TcpConn, "write" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "data", String) ] ->
              TupleType [ EnumType "R"; TcpConn ]
          | [ (_, other) ] ->
              report ctx span "E4004"
                (Printf.sprintf "`write` expects String, got %s"
                   (type_text ctx.current other));
              TupleType [ EnumType "R"; TcpConn ]
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`write` expects 1 argument, got %d"
                   (List.length arg_values));
              TupleType [ EnumType "R"; TcpConn ])
      | TcpConn, "close" -> builtin0 (TupleType [ EnumType "R"; TcpConn ])
      | TcpConn, "set_timeout" -> (
          match arg_values with
          | [ (None, Float64) ] | [ (Some "seconds", Float64) ] -> TcpConn
          | [ (_, other) ] ->
              report ctx span "E4004"
                (Printf.sprintf "`set_timeout` expects Float64, got %s"
                   (type_text ctx.current other));
              TcpConn
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`set_timeout` expects 1 argument, got %d"
                   (List.length arg_values));
              TcpConn)
      | TcpListener, "accept" -> builtin0 (TupleType [ EnumType "R"; TcpConn ])
      | TcpListener, "port" -> builtin0 Int64
      | TcpListener, "close" ->
          builtin0 (TupleType [ EnumType "R"; TcpListener ])
      | TcpListener, "set_timeout" -> (
          match arg_values with
          | [ (None, Float64) ] | [ (Some "seconds", Float64) ] -> TcpListener
          | [ (_, other) ] ->
              report ctx span "E4004"
                (Printf.sprintf "`set_timeout` expects Float64, got %s"
                   (type_text ctx.current other));
              TcpListener
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`set_timeout` expects 1 argument, got %d"
                   (List.length arg_values));
              TcpListener)
      | UdpSocket, "send_to" -> (
          match arg_values with
          | [ (None, String); (None, Int64); (None, String) ] ->
              TupleType [ EnumType "R"; UdpSocket ]
          | [ _; _; _ ] ->
              report ctx span "E4004"
                "`send_to` expects (host String, port Int64, data String)";
              TupleType [ EnumType "R"; UdpSocket ]
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`send_to` expects 3 arguments, got %d"
                   (List.length arg_values));
              TupleType [ EnumType "R"; UdpSocket ])
      | UdpSocket, "recv_from" ->
          builtin0
            (TupleType [ EnumType "R"; TupleType [ String; String; Int64 ] ])
      | UdpSocket, "port" -> builtin0 Int64
      | UdpSocket, "close" -> builtin0 (TupleType [ EnumType "R"; UdpSocket ])
      | UdpSocket, "set_timeout" -> (
          match arg_values with
          | [ (None, Float64) ] | [ (Some "seconds", Float64) ] -> UdpSocket
          | [ (_, other) ] ->
              report ctx span "E4004"
                (Printf.sprintf "`set_timeout` expects Float64, got %s"
                   (type_text ctx.current other));
              UdpSocket
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`set_timeout` expects 1 argument, got %d"
                   (List.length arg_values));
              UdpSocket)
      | String, "length" -> builtin0 Int64
      | String, "chars" -> builtin0 (ArrayType Char)
      | String, "substring" -> (
          match arg_values with
          | [ (Some "start", Int64); (Some "length", Int64) ]
          | [ (Some "start", Int64); (None, Int64) ]
          | [ (None, Int64); (Some "length", Int64) ]
          | [ (None, Int64); (None, Int64) ] ->
              String
          | [ _; _ ] ->
              report ctx span "E4004"
                "`substring` expects (start Int64, length Int64)";
              String
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`substring` expects 2 arguments, got %d"
                   (List.length arg_values));
              String)
      | String, "split" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "sep", String) ] -> ArrayType String
          | [ _ ] ->
              report ctx span "E4004" "`split` expects a String separator";
              ArrayType String
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`split` expects 1 argument, got %d"
                   (List.length arg_values));
              ArrayType String)
      | String, "trim" -> builtin0 String
      | String, "lower" -> builtin0 String
      | String, "upper" -> builtin0 String
      | String, "index_of" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "needle", String) ] -> Int64
          | [ _ ] ->
              report ctx span "E4004" "`index_of` expects a String needle";
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`index_of` expects 1 argument, got %d"
                   (List.length arg_values));
              Int64)
      | String, "starts_with?" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "prefix", String) ] -> Bool
          | [ _ ] ->
              report ctx span "E4004" "`starts_with?` expects a String prefix";
              Bool
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`starts_with?` expects 1 argument, got %d"
                   (List.length arg_values));
              Bool)
      | String, "ends_with?" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "suffix", String) ] -> Bool
          | [ _ ] ->
              report ctx span "E4004" "`ends_with?` expects a String suffix";
              Bool
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`ends_with?` expects 1 argument, got %d"
                   (List.length arg_values));
              Bool)
      | String, "contains?" -> (
          match arg_values with
          | [ (None, String) ] | [ (Some "str", String) ] -> Bool
          | [ _ ] ->
              report ctx span "E4004" "`contains?` expects a String substring";
              Bool
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`contains?` expects 1 argument, got %d"
                   (List.length arg_values));
              Bool)
      | String, "replace" -> (
          match arg_values with
          | [ (Some "needle", String); (Some "replacement", String) ]
          | [ (Some "needle", String); (None, String) ]
          | [ (None, String); (Some "replacement", String) ]
          | [ (None, String); (None, String) ] ->
              String
          | [ _; _ ] ->
              report ctx span "E4004"
                "`replace` expects (needle String, replacement String)";
              String
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`replace` expects 2 arguments, got %d"
                   (List.length arg_values));
              String)
      | String, "to_int64" -> builtin0 Int64
      | String, "to_float64" -> builtin0 Float64
      | ArrayType elem, "append" -> (
          match arg_values with
          | [ (_, vt) ] ->
              if elem = Unknown then
                if !(ctx.macro_ok) then ArrayType elem
                else if vt = Unknown then (
                  report ctx span "E4004"
                    (Printf.sprintf
                       "`append` expects a known element type, got %s"
                       (type_text ctx.current vt));
                  ArrayType Unknown)
                else if open_receiver then ArrayType vt
                else (
                  report ctx span "E4004"
                    "`append` needs a known element type; declare the \
                     receiver, e.g. `const a Array[Int64] = []`";
                  ArrayType Unknown)
              else begin
                check_arg ctx arg_exprs 0 elem;
                if
                  (not !(ctx.macro_ok))
                  && ((vt = Unknown && elem <> AnyType)
                     || not (conforms ctx vt elem))
                then
                  report ctx span "E4004"
                    (Printf.sprintf "`append` expects %s, got %s"
                       (type_text ctx.current elem)
                       (type_text ctx.current vt));
                ArrayType elem
              end
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`append` expects 1 argument, got %d"
                   (List.length arg_values));
              ArrayType elem)
      | ArrayType elem, "length" ->
          builtin0
            (ignore elem;
             Int64)
      | ArrayType elem, "join" -> (
          let check_elements () =
            match elem with
            | String -> ()
            | Unknown ->
                report ctx span "E4004"
                  "`join` needs String elements; annotate the binding, e.g. \
                   `const a Array[String] = []`"
            | other ->
                report ctx span "E4004"
                  (Printf.sprintf "`join` expects String elements, got %s"
                     (type_text ctx.current other))
          in
          match arg_values with
          | [ ((None | Some "sep"), String) ] ->
              check_elements ();
              String
          | [ (Some label, String) ] ->
              check_elements ();
              report ctx span "E4009"
                (Printf.sprintf "`join` has no parameter named `%s`" label);
              String
          | [ _ ] ->
              check_elements ();
              report ctx span "E4004" "`join` expects a String separator";
              String
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`join` expects 1 argument, got %d"
                   (List.length arg_values));
              String)
      | ArrayType elem, "sort" -> (
          (* the six comparable scalars are the map-key set: the element
           type must pin one, and an unpinned element type cannot sort
           because the static targets pick their compare from it *)
          match arg_values with
          | [] -> (
              match elem with
              | Int64 | Float64 | String | Byte | Char | Bool -> ArrayType elem
              | Unknown ->
                  report ctx span "E4004"
                    "`sort` needs a known element type; annotate the binding, \
                     e.g. `const a Array[Int64] = []`";
                  ArrayType elem
              | other ->
                  report ctx span "E4004"
                    (Printf.sprintf
                       "`sort` expects comparable elements (Int64, Float64, \
                        String, Byte, Char, Bool), got %s"
                       (type_text ctx.current other));
                  ArrayType elem)
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`sort` expects no arguments, got %d"
                   (List.length arg_values));
              ArrayType elem)
      | ArrayType elem, (("map" | "select") as mname) -> (
          let fallback () =
            if mname = "select" then ArrayType elem else ArrayType Unknown
          in
          let block_return ft =
            let ft =
              match ft with
              | TypedBlockType (ps, r) ->
                  FuncType (List.map (fun t -> ("_", t)) ps, r)
              | other -> other
            in
            match ft with
            | FuncType (params, ret) ->
                (match params with
                | [ (_, pt) ] ->
                    if not (conforms ctx elem pt) then
                      report ctx span "E4004"
                        (Printf.sprintf
                           "`%s` block's parameter expects %s, but the array's \
                            elements are %s"
                           mname (type_text ctx.current pt)
                           (type_text ctx.current elem))
                | _ ->
                    report ctx span "E4009"
                      (Printf.sprintf "`%s` block expects 1 parameter, got %d"
                         mname (List.length params)));
                ret
            | Unknown -> Unknown
            | BlockType -> Unknown
            | other ->
                report ctx span "E4004"
                  (Printf.sprintf "`%s` expects a block, got %s" mname
                     (type_text ctx.current other));
                Unknown
          in
          match arg_values with
          | [ ((None | Some "f"), ft) ] -> (
              let ret = block_return ft in
              if mname = "select" then (
                (match ret with
                | Bool | Unknown -> ()
                | other ->
                    report ctx span "E4004"
                      (Printf.sprintf "`select` block must return Bool, got %s"
                         (type_text ctx.current other)));
                ArrayType elem)
              else
                match ret with
                | Void ->
                    report ctx span "E4004"
                      "`map` block must return a value, got Void";
                    ArrayType Unknown
                | _ -> ArrayType ret)
          | [ (Some name, _) ] ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` has no parameter named `%s`" mname name);
              fallback ()
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 1 argument, got %d" mname
                   (List.length arg_values));
              fallback ())
      | ArrayType elem, "reduce" -> (
          let block_return init_t ft =
            let ft =
              match ft with
              | TypedBlockType (ps, r) ->
                  FuncType (List.map (fun t -> ("_", t)) ps, r)
              | other -> other
            in
            match ft with
            | FuncType (params, ret) ->
                (match params with
                | [ (_, apt); (_, ept) ] ->
                    if not (conforms ctx init_t apt) then
                      report ctx span "E4004"
                        (Printf.sprintf
                           "`reduce` block's first parameter expects %s, but \
                            the initial value is %s"
                           (type_text ctx.current apt)
                           (type_text ctx.current init_t));
                    if not (conforms ctx elem ept) then
                      report ctx span "E4004"
                        (Printf.sprintf
                           "`reduce` block's second parameter expects %s, but \
                            the array's elements are %s"
                           (type_text ctx.current ept)
                           (type_text ctx.current elem))
                | _ ->
                    report ctx span "E4009"
                      (Printf.sprintf
                         "`reduce` block expects 2 parameters, got %d"
                         (List.length params)));
                ret
            | Unknown -> Unknown
            | BlockType -> Unknown
            | other ->
                report ctx span "E4004"
                  (Printf.sprintf "`reduce` expects a block, got %s"
                     (type_text ctx.current other));
                Unknown
          in
          match arg_values with
          | [ ((None | Some "initial"), init_t); ((None | Some "f"), ft) ] ->
              if init_t = Void then
                report ctx span "E4004"
                  "`reduce` initial value must not be Void";
              let ret = block_return init_t ft in
              if ret = Void then
                report ctx span "E4004"
                  "`reduce` block must return a value, got Void"
              else if init_t <> Unknown && ret <> Unknown then
                if not (conforms ctx ret init_t) then
                  report ctx span "E4004"
                    (Printf.sprintf "`reduce` block must return %s, got %s"
                       (type_text ctx.current init_t)
                       (type_text ctx.current ret));
              if init_t = Unknown then ret else init_t
          | _ ->
              List.iter
                (fun (n, _) ->
                  match n with
                  | Some n when n <> "initial" && n <> "f" ->
                      report ctx span "E4009"
                        (Printf.sprintf "`reduce` has no parameter named `%s`" n)
                  | _ -> ())
                arg_values;
              if List.length arg_values <> 2 then
                report ctx span "E4009"
                  (Printf.sprintf "`reduce` expects 2 arguments, got %d"
                     (List.length arg_values))
              else
                report ctx span "E4009"
                  "`reduce` expects (initial, f) in parameter order";
              Unknown)
      | TupleType _, "length" -> builtin0 Int64
      | BoxType elem, "read" -> builtin0 elem
      | BoxType elem, "replace" -> (
          let args = List.map snd arg_values in
          match args with
          | [ v ] ->
              check_arg ctx arg_exprs 0 elem;
              if not (conforms ctx v elem) then
                report ctx span "E4004"
                  (Printf.sprintf "`replace` expects %s, got %s"
                     (type_text ctx.current elem)
                     (type_text ctx.current v));
              elem
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`replace` expects 1 argument, got %d"
                   (List.length args));
              elem)
      | AtomicType elem, "load" -> none_expected elem
      | AtomicType elem, "store" -> (
          match List.map snd arg_values with
          | [ v ] ->
              check_arg ctx arg_exprs 0 elem;
              if not (conforms ctx v elem) then
                report ctx span "E4004"
                  (Printf.sprintf "`store` expects %s, got %s"
                     (type_text ctx.current elem)
                     (type_text ctx.current v));
              Void
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`store` expects 1 argument, got %d"
                   (List.length args));
              Void)
      | AtomicType elem, "exchange" -> (
          match List.map snd arg_values with
          | [ v ] ->
              check_arg ctx arg_exprs 0 elem;
              if not (conforms ctx v elem) then
                report ctx span "E4004"
                  (Printf.sprintf "`exchange` expects %s, got %s"
                     (type_text ctx.current elem)
                     (type_text ctx.current v));
              elem
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`exchange` expects 1 argument, got %d"
                   (List.length args));
              elem)
      | AtomicType elem, "compare_exchange" -> (
          match List.map snd arg_values with
          | [ expected; fresh ] ->
              check_arg ctx arg_exprs 0 elem;
              check_arg ctx arg_exprs 1 elem;
              if not (conforms ctx expected elem) then
                report ctx span "E4004"
                  (Printf.sprintf
                     "`compare_exchange` expects %s as the expected value, got \
                      %s"
                     (type_text ctx.current elem)
                     (type_text ctx.current expected));
              if not (conforms ctx fresh elem) then
                report ctx span "E4004"
                  (Printf.sprintf
                     "`compare_exchange` expects %s as the new value, got %s"
                     (type_text ctx.current elem)
                     (type_text ctx.current fresh));
              TupleType [ Bool; elem ]
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`compare_exchange` expects 2 arguments, got %d"
                   (List.length args));
              TupleType [ Bool; elem ])
      | AtomicType Bool, (("fetch_add" | "fetch_sub") as mname) ->
          (* Arithmetic is not Bool's vocabulary; the bitwise family is. *)
          report ctx span "E4004"
            (Printf.sprintf
               "`%s` expects an `Atomic[Int64]`, got `Atomic[Bool]`" mname);
          Bool
      | AtomicType elem, (("fetch_add" | "fetch_sub") as mname) -> (
          match List.map snd arg_values with
          | [ v ] ->
              if not (conforms ctx v Int64) then
                report ctx span "E4004"
                  (Printf.sprintf "`%s` expects Int64, got %s" mname
                     (type_text ctx.current v));
              elem
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 1 argument, got %d" mname
                   (List.length args));
              elem)
      | AtomicType elem, (("fetch_and" | "fetch_or" | "fetch_xor") as mname)
        -> (
          match List.map snd arg_values with
          | [ v ] ->
              if not (conforms ctx v elem) then
                report ctx span "E4004"
                  (Printf.sprintf "`%s` expects %s, got %s" mname
                     (type_text ctx.current elem)
                     (type_text ctx.current v));
              elem
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 1 argument, got %d" mname
                   (List.length args));
              elem)
      | ListType elem, (("push_front" | "push_back") as mname) -> (
          match List.map snd arg_values with
          | [ v ] ->
              if elem = Unknown then
                if !(ctx.macro_ok) then ListType elem
                else if v = Unknown then (
                  report ctx span "E4004"
                    (Printf.sprintf "`%s` expects a known element type, got %s"
                       mname (type_text ctx.current v));
                  ListType Unknown)
                else if open_receiver_const then ListType v
                else (
                  report ctx span "E4004"
                    (Printf.sprintf
                       "`%s` needs a known element type; declare the list, \
                        e.g. `const q List[Int64] = List.new([])`"
                       mname);
                  ListType Unknown)
              else begin
                check_arg ctx arg_exprs 0 elem;
                if
                  (not !(ctx.macro_ok))
                  && ((v = Unknown && elem <> AnyType)
                     || not (conforms ctx v elem))
                then
                  report ctx span "E4004"
                    (Printf.sprintf "`%s` expects %s, got %s" mname
                       (type_text ctx.current elem)
                       (type_text ctx.current v));
                ListType elem
              end
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 1 argument, got %d" mname
                   (List.length args));
              ListType elem)
      | ListType elem, ("pop_front" | "pop_back") -> none_expected elem
      | ListType elem, "to_array" -> builtin0 (ArrayType elem)
      | ListType _, "length" -> builtin0 Int64
      | BuilderType elem, "push" -> (
          (* While the element type is still Unknown, `push` answers with the
           argument's type: that answer is what the enclosing `const`
           binding gets pinned to. Once pinned, every further push is
           checked against it. *)
          match List.map snd arg_values with
          | [ v ] -> (
              match elem with
              | Unknown -> BuilderType v
              | _ ->
                  check_arg ctx arg_exprs 0 elem;
                  if not (conforms ctx v elem) then
                    report ctx span "E4004"
                      (Printf.sprintf "`push` expects %s, got %s"
                         (type_text ctx.current elem)
                         (type_text ctx.current v));
                  BuilderType elem)
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`push` expects 1 argument, got %d"
                   (List.length args));
              BuilderType elem)
      | BuilderType _, "length" -> builtin0 Int64
      | BuilderType elem, "get" -> (
          match arg_values with
          | [ (_, idx) ] ->
              if not (conforms ctx idx Int64) then
                report ctx span "E4004"
                  (Printf.sprintf "`get` expects Int64, got %s"
                     (type_text ctx.current idx));
              elem
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`get` expects 1 argument, got %d"
                   (List.length arg_values));
              elem)
      | BuilderType elem, "to_array" -> builtin0 (ArrayType elem)
      | MapType (kt, vt), "get" -> (
          match arg_values with
          | [ (_, key) ] ->
              if not (conforms ctx key kt) then
                report ctx span "E4004"
                  (Printf.sprintf "`get` expects %s, got %s"
                     (type_text ctx.current kt)
                     (type_text ctx.current key));
              vt
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`get` expects 1 argument, got %d"
                   (List.length arg_values));
              vt)
      | MapType (kt, vt), "set" -> (
          match arg_values with
          | [ (_, key); (_, value) ] ->
              if not (conforms ctx key kt) then
                report ctx span "E4004"
                  (Printf.sprintf "`set` expects %s, got %s"
                     (type_text ctx.current kt)
                     (type_text ctx.current key));
              check_arg ctx arg_exprs 1 vt;
              if not (conforms ctx value vt) then
                report ctx span "E4004"
                  (Printf.sprintf "`set` expects %s, got %s"
                     (type_text ctx.current vt)
                     (type_text ctx.current value));
              MapType (kt, vt)
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`set` expects 2 arguments, got %d"
                   (List.length arg_values));
              MapType (kt, vt))
      | MapType (kt, _), "has" -> (
          match arg_values with
          | [ (_, key) ] ->
              if not (conforms ctx key kt) then
                report ctx span "E4004"
                  (Printf.sprintf "`has` expects %s, got %s"
                     (type_text ctx.current kt)
                     (type_text ctx.current key));
              Bool
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`has` expects 1 argument, got %d"
                   (List.length arg_values));
              Bool)
      | MapType (kt, vt), "remove" -> (
          match arg_values with
          | [ (_, key) ] ->
              if not (conforms ctx key kt) then
                report ctx span "E4004"
                  (Printf.sprintf "`remove` expects %s, got %s"
                     (type_text ctx.current kt)
                     (type_text ctx.current key));
              MapType (kt, vt)
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`remove` expects 1 argument, got %d"
                   (List.length arg_values));
              MapType (kt, vt))
      | MapType _, "length" -> builtin0 Int64
      | MapType (kt, _), "keys" ->
          let t = builtin0 (ArrayType kt) in
          if kt = Unknown && not !(ctx.macro_ok) then
            report ctx span "E4004"
              "`keys` needs a Map whose key type is known; declare it, e.g. \
               `Map[String, Int64]` — a heterogeneous Map has no key element \
               type";
          t
      | MapType (_, vt), "values" ->
          let t = builtin0 (ArrayType vt) in
          if vt = Unknown && not !(ctx.macro_ok) then
            report ctx span "E4004"
              "`values` needs a Map whose value type is known; declare it, \
               e.g. `Map[String, Int64]` — a heterogeneous Map has no value \
               element type";
          t
      | Int64, "to_byte" -> builtin0 Byte
      | Byte, "to_int64" -> builtin0 Int64
      | Char, "to_int64" -> builtin0 Int64
      | Float64, "to_bits" -> builtin0 Int64
      | Float64, "sqrt" -> builtin0 Float64
      | Float64, "floor" -> builtin0 Float64
      | Float64, "ceil" -> builtin0 Float64
      | Float64, "trunc" -> builtin0 Float64
      | Float64, "to_int64" -> builtin0 Int64
      | Int64, "to_float64" -> builtin0 Float64
      | Bytes, "length" -> builtin0 Int64
      | Bytes, "to_hex" -> builtin0 String
      (* The Bytes rules read a gradual index (and value) the same way the
       containers do: an Unknown argument checks — the constructor rule
       typed every `Bytes.new` receiver, so a receiver indexed by a field
       or a dynamic value must not start failing (the atomic goldens'
       tolerance pass, T83.3). *)
      | Bytes, "get" -> (
          match arg_values with
          | [ (None, (Int64 | Unknown)) ] | [ (Some "i", (Int64 | Unknown)) ] ->
              Int64
          | [ _ ] ->
              report ctx span "E4004" "`get` expects an Int64 index";
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`get` expects 1 argument, got %d"
                   (List.length arg_values));
              Int64)
      | Bytes, (("set" | "set_u16_le" | "set_u32_le") as mname) -> (
          match arg_values with
          | [ (None, (Int64 | Unknown)); (None, (Int64 | Unknown)) ]
          | [
              (Some "i", (Int64 | Unknown));
              ((Some "v" | None), (Int64 | Unknown));
            ] ->
              Int64
          | [ _; _ ] ->
              report ctx span "E4004"
                (Printf.sprintf "`%s` expects (i Int64, v Int64)" mname);
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 2 arguments, got %d" mname
                   (List.length arg_values));
              Int64)
      | Bytes, (("get_u16_le" | "get_u32_le") as mname) -> (
          match arg_values with
          | [ (None, (Int64 | Unknown)) ] | [ (Some "i", (Int64 | Unknown)) ] ->
              Int64
          | [ _ ] ->
              report ctx span "E4004"
                (Printf.sprintf "`%s` expects an Int64 index" mname);
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`%s` expects 1 argument, got %d" mname
                   (List.length arg_values));
              Int64)
      | Bytes, "get_u64_le" -> (
          match arg_values with
          | [ (None, (Int64 | Unknown)) ] | [ (Some "i", (Int64 | Unknown)) ] ->
              Int64
          | [ _ ] ->
              report ctx span "E4004" "`get_u64_le` expects an Int64 index";
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`get_u64_le` expects 1 argument, got %d"
                   (List.length arg_values));
              Int64)
      | Bytes, "set_u64_le" -> (
          match arg_values with
          | [ (None, (Int64 | Unknown)); (None, (Int64 | Unknown)) ]
          | [
              (Some "i", (Int64 | Unknown));
              ((Some "v" | None), (Int64 | Unknown));
            ] ->
              Int64
          | [ _; _ ] ->
              report ctx span "E4004" "`set_u64_le` expects (i Int64, v Int64)";
              Int64
          | _ ->
              report ctx span "E4009"
                (Printf.sprintf "`set_u64_le` expects 2 arguments, got %d"
                   (List.length arg_values));
              Int64)
      | String, "to_bytes" -> builtin0 Bytes
      | _, "is" ->
          let (_ : t list) = List.map snd arg_values in
          one_expected Bool
      | Unknown, _ -> Unknown
      | AnyType, m ->
          report ctx span "E4001"
            ~hint:"narrow the value with `is` before calling a method"
            (Printf.sprintf "NoMethodError: `Any` has no method `%s`" m);
          Unknown
      | v, m ->
          report ctx span "E4001"
            (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
               (type_text ctx.current v) m);
          Unknown

and check_part ctx env = function
  | Ast.Literal_text _ -> ()
  | Ast.Part_expr e -> ignore (check_expr ctx env e)

and check_binary ctx env span op l r =
  let is_pnone e =
    match e.Ast.desc with
    | Ast.Member ({ Ast.desc = Ast.Type_ident "P"; _ }, "none") -> true
    | _ -> false
  in
  let lt, rt =
    if is_pnone l then
      let rt = check_expr ctx env r in
      let lt =
        match rt with
        | OptionalType _ -> check_expr ~expected:rt ctx env l
        | _ -> check_expr ctx env l
      in
      (lt, rt)
    else
      let lt = check_expr ctx env l in
      let rt =
        if is_pnone r then
          match lt with
          | OptionalType _ -> check_expr ~expected:lt ctx env r
          | _ -> check_expr ctx env r
        else check_expr ctx env r
      in
      (lt, rt)
  in
  let numeric_pair_ok () =
    let is_num = function Int64 | Float64 | Unknown -> true | _ -> false in
    is_num lt && is_num rt
  in
  let result_number =
    if lt = Float64 || rt = Float64 then Float64
    else if lt = Unknown || rt = Unknown then Unknown
    else Int64
  in
  let mismatch expects =
    report ctx span "E4004"
      ?hint:
        (if is_callback_type lt || is_callback_type rt then
           Some "a Block is a callback — call it, pass it, or store it"
         else if lt = AnyType || rt = AnyType then
           Some "narrow the value with `is` before using it in an operator"
         else None)
      (Printf.sprintf "operator expects %s, got %s and %s" expects
         (type_text ctx.current lt) (type_text ctx.current rt))
  in
  match op with
  | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Mod | Ast.Bit_and | Ast.Bit_or
  | Ast.Bit_xor | Ast.Shl | Ast.Shr | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge
    when is_type_param lt || is_type_param rt ->
      (* A value of a type parameter has no type the struct knows, so an
         operator that combines by type cannot be checked against it: one
         error, in the operands' terms, and no result type for the context
         to compound — `v + 1` is not "an Int64 where a T was due". `==`
         and `!=` compare any two values and stay. *)
      report ctx span "E4004"
        ?hint:
          (Some
             "a type parameter's type is the instance's to say — store the \
              value, pass it on, return it, or compare it with `==`")
        (Printf.sprintf
           "operator expects values whose types this struct knows, got %s and \
            %s"
           (type_text ctx.current lt) (type_text ctx.current rt));
      Unknown
  | (Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Mod)
    when lt = Int64 || rt = Int64 || lt = Byte || rt = Byte ->
      (* Fixed-width arithmetic never mixes with other numbers: the
         same type on both sides, wrapping per the family's rule. An
         Unknown side stays silent until it provably breaks the pair. *)
      let width_ok =
        match (lt, rt) with
        | Int64, Int64
        | Byte, Byte
        | Int64, Unknown
        | Unknown, Int64
        | Byte, Unknown
        | Unknown, Byte
        | Unknown, Unknown ->
            true
        | _ -> false
      in
      if not width_ok then mismatch "two values of the same fixed-width type";
      (* a gradual side keeps the runtime's kind: the values could be
         Int64s or Bytes, and a fixed-width result unboxed the other
         kind's word as an integer *)
      if lt = Unknown || rt = Unknown then Unknown
      else if lt = Int64 || rt = Int64 then Int64
      else if lt = Byte || rt = Byte then Byte
      else Unknown
  | (Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge)
    when lt = Int64 || rt = Int64 || lt = Byte || rt = Byte ->
      let width_ok =
        match (lt, rt) with
        | Int64, Int64
        | Byte, Byte
        | Int64, Unknown
        | Unknown, Int64
        | Byte, Unknown
        | Unknown, Byte
        | Unknown, Unknown ->
            true
        | _ -> false
      in
      if not width_ok then mismatch "two values of the same fixed-width type";
      Bool
  | (Ast.Bit_and | Ast.Bit_or | Ast.Bit_xor | Ast.Shl | Ast.Shr)
    when lt = Int64 || rt = Int64 || lt = Byte || rt = Byte ->
      let width_ok =
        match (lt, rt) with
        | Int64, Int64
        | Byte, Byte
        | Int64, Unknown
        | Unknown, Int64
        | Byte, Unknown
        | Unknown, Byte
        | Unknown, Unknown ->
            true
        | _ -> false
      in
      if not width_ok then mismatch "two values of the same fixed-width type";
      (* a gradual side keeps the runtime's kind: the values could be
         Int64s or Bytes, and a fixed-width result unboxed the other
         kind's word as an integer *)
      if lt = Unknown || rt = Unknown then Unknown
      else if lt = Int64 || rt = Int64 then Int64
      else if lt = Byte || rt = Byte then Byte
      else Unknown
  | Ast.Add ->
      (* Numbers add as numbers, strings concatenate, and an Unknown side
         stays silent unless the known side could never work. *)
      let stringish v = v = String || v = Unknown in
      let concatenating = stringish lt && stringish rt in
      if
        not
          (concatenating
          || (numeric_pair_ok () && not (lt = String || rt = String)))
      then mismatch "two numbers or two strings";
      (* Two Unknown sides stay Unknown — the runtime dispatches `+`
         per the values (numbers add, strings concatenate), so neither
         result is provable at compile time. One known String side
         proves concatenation; the result is a String even when the
         other side is Unknown. *)
      if lt = Unknown && rt = Unknown then Unknown
      else if concatenating then String
      else result_number
  | Ast.Sub | Ast.Mul | Ast.Div | Ast.Mod ->
      if not (numeric_pair_ok ()) then mismatch "two numbers";
      result_number
  | Ast.Bit_and | Ast.Bit_or | Ast.Bit_xor | Ast.Shl | Ast.Shr ->
      (* Bitwise work is integer work: no float coercion, ever. *)
      let int_side_ok t = t = Int64 || t = Unknown in
      if not (int_side_ok lt && int_side_ok rt) then mismatch "two Int64s";
      (* a gradual side keeps the runtime's kind - the negation's rule *)
      if lt = Unknown || rt = Unknown then Unknown else Int64
  | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge ->
      (* Strings order byte-wise — the code point order `sort` answers
         — and nothing else the numbers leave behind: a String against
         a number is the mismatch, an Unknown side dispatches at run
         time. *)
      let string_pair_ok () =
        match (lt, rt) with
        | String, String | String, Unknown | Unknown, String -> true
        | _ -> false
      in
      if
        (not ((lt = String || rt = String) && string_pair_ok ()))
        && not (numeric_pair_ok ())
      then mismatch "two strings or two numbers";
      Bool
  | Ast.Eq | Ast.Ne ->
      if is_callback_type lt || is_callback_type rt then
        report ctx span "E4004"
          ~hint:
            "a Block is a callback — call it or pass it on; it has no equality"
          "equality compares values, and a Block is a callback";
      Bool
  | Ast.And | Ast.Or ->
      let check_bool_side t =
        match t with
        | Bool | Unknown -> ()
        | other ->
            report ctx span "E4004"
              (Printf.sprintf "`&&`/`||` expect Bools, got %s"
                 (type_text ctx.current other))
      in
      check_bool_side lt;
      check_bool_side rt;
      Bool

(* The type reference written by an `is()` target: a bare `T` or a
   module-qualified `sync.WaitGroup`. *)
and type_ref_of_expr (e : Ast.expr) : string option =
  match e.Ast.desc with
  | Ast.Type_ident n -> Some n
  | _ -> (
      match dotted_path e with
      | Some p -> Some (String.concat "." p)
      | None -> None)

and pnone_cmp_operand (cond : Ast.expr) : (string * bool) option =
  let is_pnone e =
    match e.Ast.desc with
    | Ast.Member ({ Ast.desc = Ast.Type_ident "P"; _ }, "none") -> true
    | _ -> false
  in
  match cond.Ast.desc with
  | Ast.Binary (op, l, r) when op = Ast.Eq || op = Ast.Ne -> (
      match (l.Ast.desc, r.Ast.desc) with
      | Ast.Ident name, _ when is_pnone r -> Some (name, op = Ast.Eq)
      | _, Ast.Ident name when is_pnone l -> Some (name, op = Ast.Eq)
      | _ -> None)
  | _ -> None

and optional_narrowing env cond (then_branch : bool) : (string * t) option =
  match pnone_cmp_operand cond with
  | Some (name, is_eq) -> (
      let to_none = if is_eq then then_branch else not then_branch in
      match lookup_env env name with
      | Some info -> (
          match (info.vtype, to_none) with
          | OptionalType _, true -> Some (name, PNone)
          | OptionalType inner, false -> Some (name, inner)
          | _ -> None)
      | None -> None)
  | None -> None

and bind_narrowed_env (env : env) (narrowed : (string * t) option) : env =
  match narrowed with
  | Some (name, t) ->
      let is_var, span =
        match lookup_env env name with
        | Some info -> (info.is_var, info.span)
        | None -> (false, Emo_support.Span.zero)
      in
      bind (child_scope env) name
        { vtype = t; is_var; depth = env.depth + 1; span }
  | None -> child_scope env

(* Narrowing: `if x.is(T)` refines x inside the then branch and never past
   it; the else branch keeps the pre-test type. `x == P.none` and
   `x != P.none` also narrow `OptionalType` bindings — to `P.none` where
   the presence test fails, to the inner type where it succeeds — and a
   branch that never falls through (or an else branch that never falls
   through) narrows the code after the `if` the same way. A struct target
   pins the concrete struct, so it narrows from `Unknown` or an interface.
   An interface target is a structural shape test, so it narrows from
   `Unknown` alone — a value that already has a type keeps it, because
   there is no intersection type to refine it to. Shared by the `if`
   statement and the if expression. *)
and narrowed_then_env ctx env cond =
  let narrowed =
    match cond.Ast.desc with
    | Ast.Call
        ( { Ast.desc = Ast.Member (recv, "is"); _ },
          [ { Ast.arg_value = target; _ } ] )
      when (match recv.Ast.desc with Ast.Ident _ -> true | _ -> false)
           && type_ref_of_expr target <> None ->
        (* the target's own check ran with the condition's expression *)
        let tname = Option.get (type_ref_of_expr target) in
        let target_type =
          match resolve_type_name ctx target.Ast.span tname with
          | Unknown -> (
              match builtin_kind_type tname with Some t -> t | None -> Unknown)
          | t -> t
        in
        let rt = check_expr ctx env recv in
        (match rt with
        | OptionalType (ClassType (c, _))
          when match target_type with
               | ClassType (c', _) -> String.equal c c'
               | _ -> false ->
            ()
        | OptionalType _ ->
            if provably_excluded ctx rt target_type then
              report ctx recv.Ast.span "E4011"
                (Printf.sprintf "`%s` can never narrow to %s"
                   (type_text ctx.current rt)
                   (type_text ctx.current target_type))
        | StructType _ | InterfaceType _ | EnumType _ | Int64 | Byte | Float64
        | Bool | Char | String | Bytes | Pid | Ref | TcpConn | TcpListener
        | UdpSocket | Void | ArrayType _ | MapType _ | ListType _
        | BuilderType _ | BoxType _ | AtomicType _
          when provably_excluded ctx rt target_type ->
            report ctx recv.Ast.span "E4011"
              (Printf.sprintf "`%s` can never narrow to %s"
                 (type_text ctx.current rt)
                 (type_text ctx.current target_type))
        | _ -> ());
        let narrows =
          match (rt, target_type) with
          | (Unknown | AnyType), (StructType _ | ClassType _ | InterfaceType _)
            ->
              Some target_type
          | InterfaceType _, StructType _ -> Some target_type
          | InterfaceType _, ClassType _ -> Some target_type
          | OptionalType (ClassType (c, _)), ClassType (c', _)
            when String.equal c c' ->
              Some target_type
          | ( (Unknown | AnyType),
              ( Int64 | Byte | Float64 | Bool | Char | String | Bytes | Pid
              | Ref | TcpConn | TcpListener | UdpSocket | Void | ArrayType _
              | MapType _ | ListType _ | BuilderType _ | BoxType _
              | AtomicType _ ) ) ->
              Some target_type
          (* A value already of the target's struct stays its own binding.
             The test says nothing new about the type arguments, so there is
             nothing to rebind — and a fresh entry one depth down would be
             the one a push in the branch pins, keeping the pin in the
             branch where `if c { s.push(1) }` lets it out to the code
             after the `if`. *)
          | _ -> None
        in
        Option.map
          (fun t ->
            ((match recv.Ast.desc with Ast.Ident n -> n | _ -> ""), t))
          narrows
    | Ast.Call ({ Ast.desc = Ast.Member (recv, "is"); _ }, target :: _) ->
        ignore (check_expr ctx env target.Ast.arg_value);
        None
    | Ast.Binary ((Ast.Eq | Ast.Ne), _, _) -> optional_narrowing env cond true
    | _ -> None
  in
  bind_narrowed_env env narrowed

and narrowed_else_env _ctx env cond =
  let narrowed =
    match cond.Ast.desc with
    | Ast.Binary ((Ast.Eq | Ast.Ne), _, _) -> optional_narrowing env cond false
    | _ -> None
  in
  bind_narrowed_env env narrowed

and pin_builder_push env (e : Ast.expr) (t : t) : env =
  (* A statement-level `name.push(v)` whose argument type is known pins the
     const binding `name` to a builder of that element type. The pin is a
     binding rewrite, never a re-check: `t` is the type check_expr already
     computed, so no diagnostic is emitted twice. `var` bindings keep
     Unknown, and a push nested inside a larger expression does not pin —
     only the whole statement does. *)
  let rec receiver_base (e : Ast.expr) =
    (* `b.push(a).push(b)` is one statement whose outer push receives a
       call, not a name; the binding to pin is the one at the base of the
       chain, which is the builder both pushes write through. *)
    match e.Ast.desc with
    | Ast.Ident name -> Some name
    | Ast.Call ({ Ast.desc = Ast.Member (inner, "push"); _ }, _) ->
        receiver_base inner
    | _ -> None
  in
  match (e.Ast.desc, t) with
  | Ast.Call ({ Ast.desc = Ast.Member (base, "push"); _ }, _), BuilderType elem
    when elem <> Unknown -> (
      match receiver_base base with
      | Some name -> (
          match lookup_env env name with
          | Some ({ vtype = BuilderType Unknown; is_var = false; _ } as info) ->
              bind env name { info with vtype = BuilderType elem }
          | _ -> env)
      | None -> env)
  | _ -> env

(* Remembers what a call on the name [recv] taught its struct's type
   arguments, for the statement-level pin (`pin_type_args`): the binding is
   a const whose struct has an argument still open, and the call settled
   one. A `var` may be reassigned another instance, so it takes no pin, and
   a receiver that is not a plain name has no binding to pin. *)
and note_type_args ctx env (recv : Ast.expr) (span : Emo_support.Span.t)
    (c : string) (targs : t list) : unit =
  match recv.Ast.desc with
  | Ast.Ident name -> (
      match lookup_env env name with
      | Some
          {
            vtype = StructType (c', before) | ClassType (c', before);
            is_var = false;
            _;
          }
        when String.equal c c'
             && List.length before = List.length targs
             && List.exists2
                  (fun b a -> b = Unknown && a <> Unknown)
                  before targs ->
          ctx.type_arg_notes := (name, span, targs) :: !(ctx.type_arg_notes)
      | _ -> ())
  | _ -> ()

(* A statement-level call pins the const binding it writes through to the
   type arguments the call taught — the ArrayBuilder pin's rule, for a
   struct's parameters: `s.push(1)` makes `s` a `Stack[Int64]` from that line
   on, and what reads `s` after it is checked against Int64. The call at
   the base of a chain is the one that writes through the binding, as with a
   builder's pushes; a call nested inside a larger expression teaches
   nothing that outlives the statement. The statement's own call is the word
   on the binding; a chain leaves the newest call on the base name. *)
and pin_type_args env (e : Ast.expr)
    (notes : (string * Emo_support.Span.t * t list) list) : env =
  let rec base = function
    | { Ast.desc = Ast.Ident name; _ } -> Some name
    | { Ast.desc = Ast.Call ({ Ast.desc = Ast.Member (inner, _); _ }, _); _ } ->
        base inner
    | _ -> None
  in
  match base e with
  | Some name -> (
      let taught =
        match List.find_opt (fun (n, _, _) -> String.equal n name) notes with
        | Some ((_, call_span, _) as own) when call_span = e.Ast.span ->
            Some own
        | Some _ as newest -> newest
        | None -> None
      in
      match (lookup_env env name, taught) with
      | ( Some
            (( { vtype = StructType (c, before); is_var = false; _ }
             | { vtype = ClassType (c, before); is_var = false; _ } ) as info),
          Some (_, _, targs) )
        when List.length before = List.length targs ->
          let ty =
            match info.vtype with
            | ClassType _ -> ClassType (c, targs)
            | _ -> StructType (c, targs)
          in
          bind env name { info with vtype = ty }
      | _ -> env)
  | None -> env

(* A statement-level (or binding-initializer) append or push whose argument
   type is known settles the element type of a const binding born from an
   empty array literal / empty List constructor (and its aliases). Only
   those marked bindings pin: an Unknown element type that came from
   anywhere else — `is(Array)` narrowing, a `var`, a field — stays unknown
   and its writes are refused by the method check. *)
and pin_open_container ctx env (e : Ast.expr) (t : t) : env =
  let rec base = function
    | { Ast.desc = Ast.Ident name; _ } -> Some name
    | { Ast.desc = Ast.Call ({ Ast.desc = Ast.Member (inner, m); _ }, _); _ }
      when m = "append" || m = "push_back" || m = "push_front" ->
        base inner
    | _ -> None
  in
  let pin allow_var name (want : t) (open_now : t -> bool) =
    match lookup_env env name with
    | Some info
      when (allow_var || not info.is_var)
           && open_now info.vtype && is_open_binding ctx info ->
        bind env name { info with vtype = want }
    | _ -> env
  in
  match (e.Ast.desc, t) with
  | Ast.Call ({ Ast.desc = Ast.Member (inner, "append"); _ }, _), ArrayType elem
    when elem <> Unknown -> (
      match base inner with
      | Some name ->
          pin true name (ArrayType elem) (function
            | ArrayType e -> e = Unknown
            | _ -> false)
      | None -> env)
  | Ast.Call ({ Ast.desc = Ast.Member (inner, m); _ }, _), ListType elem
    when (m = "push_back" || m = "push_front") && elem <> Unknown -> (
      match base inner with
      | Some name ->
          pin false name (ListType elem) (function
            | ListType e -> e = Unknown
            | _ -> false)
      | None -> env)
  | _ -> env

(* One open position — a builder's element type, one of an instance's type
   arguments — as the two branches of an `if` leave it. The type one branch
   settled it to is the position's type when the other left it open: a
   branch that pushed nothing only left the builder unfed, not fed
   otherwise. The same type from both is that type. Two different types
   are the mismatch the two branches made between them, and no type to
   pin. *)
and settled_open ctx (a : t) (b : t) : t option =
  if a = Unknown then Some b
  else if b = Unknown then Some a
  else if conforms ctx a b && conforms ctx b a then Some a
  else None

(* What an `if` leaves an outer binding's open type as, given how each of
   its two branches left it: the positions the two settled together, or
   None where nothing settled or the binding was never open. The mismatch
   is reported at the `if`, in the two whole types' terms. [rebuild] puts
   a list of positions back into the whole type, [opened] is the list as it
   was before the `if`. *)
and joined_pin ctx span name (before : t) (from_then : t) (from_else : t) :
    t option =
  let rebuild, opened, positions =
    match before with
    | BuilderType Unknown ->
        let elem = function BuilderType e -> e | _ -> Unknown in
        ( (function [ e ] -> BuilderType e | _ -> before),
          [ Unknown ],
          [ (elem from_then, elem from_else) ] )
    | ArrayType Unknown ->
        let elem = function ArrayType e -> e | _ -> Unknown in
        ( (function [ e ] -> ArrayType e | _ -> before),
          [ Unknown ],
          [ (elem from_then, elem from_else) ] )
    | ListType Unknown ->
        let elem = function ListType e -> e | _ -> Unknown in
        ( (function [ e ] -> ListType e | _ -> before),
          [ Unknown ],
          [ (elem from_then, elem from_else) ] )
    | StructType (c, args) when List.mem Unknown args ->
        let args_of = function
          | StructType (c', args') when String.equal c c' -> args'
          | _ -> args
        in
        ( (fun args -> StructType (c, args)),
          args,
          List.combine (args_of from_then) (args_of from_else) )
    | ClassType (c, args) when List.mem Unknown args ->
        let args_of = function
          | ClassType (c', args') when String.equal c c' -> args'
          | _ -> args
        in
        ( (fun args -> ClassType (c, args)),
          args,
          List.combine (args_of from_then) (args_of from_else) )
    | _ -> ((fun _ -> before), [], [])
  in
  match positions with
  | [] -> None
  | _ ->
      let settled = List.map (fun (a, b) -> settled_open ctx a b) positions in
      let joined =
        List.map (fun s -> Option.value s ~default:Unknown) settled
      in
      if List.for_all Option.is_some settled && joined = opened then None
      else (
        (* the first position the branches disagree on names the mismatch *)
        (match List.find_index Option.is_none settled with
        | None -> ()
        | Some i ->
            let a, b = List.nth positions i in
            let either v =
              List.mapi (fun j x -> if j = i then v else x) opened
            in
            report ctx span "E4004"
              ?hint:
                (Some
                   "one binding is one object on every path — push the same \
                    type on both branches, or give the branches a binding each")
              (Printf.sprintf
                 "the branches of this `if` pin `%s` to two types: %s in one, \
                  %s in the other"
                 name
                 (type_text ctx.current (rebuild (either a)))
                 (type_text ctx.current (rebuild (either b)))));
        Some (rebuild joined))

(* The pins made inside a construct's branches come out with the outer
   bindings. A push or a typed call pins the binding wherever the statement
   runs, and the element or argument type describes the object, not the
   scope the call ran in — a builder fed inside a `for` or `while` body is
   a builder of what was fed it when the loop is over, and one fed in a
   branch of an `if` is fed for good when the `if` is over; a `Stack`
   pushed Int64s is a `Stack[Int64]`, which the code after reads and
   measures by. `before` is the scope the construct started in and the two
   branch scopes are read against it, each name at its own depth. Only the
   outer scope's own bindings are pinned: a same-named object a branch
   declared (or narrowed) itself is a different binding at a deeper depth,
   and reads as untouched. *)
and join_pins ctx span (before : env) (from_then : env) (from_else : env) : env
    =
  let left branch name (info : var_info) =
    match lookup_env branch name with
    | Some { vtype; depth; _ } when depth = info.depth -> vtype
    | _ -> info.vtype
  in
  List.fold_left
    (fun acc (name, (info : var_info)) ->
      let pinned_var_array =
        match info.vtype with ArrayType Unknown -> true | _ -> false
      in
      if info.is_var && not pinned_var_array then acc
      else
        match
          joined_pin ctx span name info.vtype (left from_then name info)
            (left from_else name info)
        with
        | Some t -> bind acc name { info with vtype = t }
        | None -> acc)
    before (List.rev before.bindings)

(* The pins a loop body made stay after the loop. The body is one branch
   beside the run that never happened, so it settles every open position
   by itself and nothing can disagree. *)
and keep_pins ctx span (outer : env) (inner : env) : env =
  join_pins ctx span outer outer inner

(* Whether a branch body ends by leaving the `if` on every path — a
   `return`, a `raise`, or a `break`/`continue`, each read through the
   `if`s and `case`s that end it — so nothing after the `if` runs on that
   branch's behalf and its pins never reach the join. A loop is never a
   way out: it may run zero times, and its own `break` leaves only the
   loop. This is not `definitely_returns`, which asks whether a value
   comes back, and so reads a bare `return` and a `break` as falling
   through. *)
and leaves_if (body : Ast.stmt list) : bool =
  match List.rev body with
  | [] -> false
  | last :: _ -> (
      match last.Ast.stmt_desc with
      | Ast.Return _ | Ast.Raise _ | Ast.Break | Ast.Continue -> true
      | Ast.If { then_body; else_body = Some else_body; _ } ->
          leaves_if then_body && leaves_if else_body
      | Ast.Case { branches; _ } | Ast.Receive branches ->
          branches <> []
          && List.for_all (fun b -> leaves_if b.Ast.body) branches
      | _ -> false)

(* A bare container annotation — `Box`, `Atomic`, `ArrayBuilder`, or `Map`
   without type arguments — names the kind and leaves the elements open.
   `Array` and `List` always name their element type and have no bare
   spelling. *)
and bare_container = function
  | BoxType Unknown
  | AtomicType Unknown
  | BuilderType Unknown
  | MapType (Unknown, Unknown) ->
      true
  | _ -> false

(* An annotation as it is written — for the diagnostic: a bare container
   reads bare (`Array`), not through its open type (`Array[Unknown]`). *)
and type_decl_text (decl : Ast.type_decl) : string =
  match decl.Ast.type_desc with
  | Ast.Named_type name -> name
  | Ast.Applied_type (name, args) ->
      name ^ "[" ^ String.concat ", " (List.map type_decl_text args) ^ "]"
  | Ast.Tuple_type ts ->
      "(" ^ String.concat ", " (List.map type_decl_text ts) ^ ")"
  | Ast.Optional_type t -> type_decl_text t ^ "?"

(* The type a binding takes: its annotation's when it carries one, the
   initializer's otherwise. The annotation is a claim the initializer
   must keep — a known initializer type that does not conform is the
   certain error — and a gradual (Unknown) initializer leaves the claim
   to the annotation, the way a typed parameter takes a dynamic argument.
   [what] names the binding in the diagnostic: "`b`", or "the binding"
   for a destructuring pattern. An annotation that itself reads as
   Unknown (`Block`, or a name decl_to_type already refused) leaves the
   initializer's type in place — the more precise one is never dropped —
   and so does a bare container: the initializer's elements are the
   binding's, which is what the binding had before it was annotated. An
   annotation never checks less than no annotation — a literal initializer
   with an open element type has its elements read against the annotation
   too. *)
and annotated_type ctx (what : string) (annotation : Ast.type_decl option)
    (declared : t option) (init : Ast.expr) (init_t : t) : t =
  match annotation with
  | None -> init_t
  | Some decl -> (
      let declared =
        match declared with Some d -> d | None -> decl_to_type ctx decl
      in
      check_open_literal ctx declared init;
      let ok = conforms ctx init_t declared in
      if not ok then
        report ctx decl.Ast.type_span "E4004"
          (Printf.sprintf "%s is declared %s, but its initializer is %s" what
             (type_decl_text decl)
             (type_text ctx.current init_t));
      match (declared, init_t) with
      | Unknown, _ -> init_t
      | _, Unknown -> declared
      | _ when bare_container declared -> if ok then init_t else declared
      | _ -> declared)

(* An annotated initializer, read against its declared type from the
   start: a literal holding [Any] settles on the declared element type. *)
and check_annotated ctx env (what : string) (annotation : Ast.type_decl option)
    (init : Ast.expr) : t =
  let declared = Option.map (decl_to_type ctx) annotation in
  let init_t =
    match declared with
    | Some d -> check_expr ~expected:d ctx env init
    | None -> check_expr ctx env init
  in
  annotated_type ctx what annotation declared init init_t

(* A call as a diagnostic names it: the callee's own spelling, the
   arguments left out — `connect()`, `Tcp.connect()`, `self.open()`,
   `lib.load()`. A callee with no spelling of its own (`(get())()`) is
   "the call". *)
and call_name (callee : Ast.expr) : string =
  let rec path = function
    | { Ast.desc = Ast.Ident name | Ast.Type_ident name; _ } -> Some name
    | { Ast.desc = Ast.Self; _ } -> Some "self"
    | { Ast.desc = Ast.Member (base, name); _ } ->
        Option.map (fun base -> base ^ "." ^ name) (path base)
    | _ -> None
  in
  match path callee with Some path -> path ^ "()" | None -> "the call"

and check_stmt ctx env (s : Ast.stmt) : env =
  (* What the statement's expressions teach about type arguments is the
     statement's own: the Expr_stmt arm reads it into a pin, and every
     other statement drops it unread. *)
  let enclosing = !(ctx.type_arg_notes) in
  ctx.type_arg_notes := [];
  let env = check_stmt_body ctx env s in
  ctx.type_arg_notes := enclosing;
  env

and check_stmt_body ctx env (s : Ast.stmt) : env =
  let span = s.Ast.stmt_span in
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e ->
      let t = check_expr ctx env e in
      let notes = !(ctx.type_arg_notes) in
      ctx.type_arg_notes := [];
      let env = pin_builder_push env e t in
      let env = pin_open_container ctx env e t in
      pin_type_args env e notes
  | Ast.Binding { mutable_; pattern; annotation; init } ->
      let foreach_sugar =
        match pattern.Ast.pattern_desc with
        | Ast.Pattern_binding name ->
            pattern.Ast.pattern_span.start >= 0x4000_0000
            && String.starts_with ~prefix:"_foreach_" name
        | _ -> false
      in
      let declared =
        match annotation with
        | Some decl when not foreach_sugar -> Some (decl_to_type ctx decl)
        | _ -> None
      in
      let init_t =
        match declared with
        | Some d -> check_expr ~expected:d ctx env init
        | None -> check_expr ctx env init
      in
      let env = pin_open_container ctx env init init_t in
      let t = init_t in
      let type_ref_init =
        match init.Ast.desc with
        | Ast.Type_ident name -> Some (name, [ name ])
        | Ast.Member _ -> (
            match dotted_path init with
            | Some (head :: _ as chain) when not (bound_local env head) ->
                Some (String.concat "." chain, List.rev chain)
            | _ -> None)
        | _ -> None
      in
      (match type_ref_init with
      | Some (ref_, rev_chain) ->
          let last_seg = List.hd rev_chain in
          let upper_last =
            String.length last_seg > 0
            && last_seg.[0] >= 'A'
            && last_seg.[0] <= 'Z'
          in
          let is_type_value =
            match t with StructType _ | ClassType _ -> true | _ -> false
          in
          if upper_last && is_type_value then
            let hint =
              match rev_chain with
              | type_name :: rev_mod when rev_mod <> [] ->
                  let mod_name = String.concat "." (List.rev rev_mod) in
                  Printf.sprintf
                    "alias the module instead: write `const <alias> = %s` and \
                     use `<alias>.%s[...]` or `<alias>.%s.new(...)`"
                    mod_name type_name type_name
              | _ ->
                  Printf.sprintf
                    "construct a value with `%s.new(...)` or write `%s` in a \
                     type annotation"
                    last_seg ref_
            in
            report ctx init.Ast.span "E4004" ~hint
              (Printf.sprintf
                 "a `%s` binding cannot alias a struct or class type (`%s` is \
                  a type, not a value)"
                 (if mutable_ then "var" else "const")
                 ref_)
      | None -> ());
      let open_born =
        Option.is_none annotation
        && (match init_t with
          | ArrayType e -> e = Unknown
          | ListType e -> e = Unknown && not mutable_
          | _ -> false)
        &&
        match init.Ast.desc with
        | Ast.Array_literal [] -> true
        | Ast.Ident n -> (
            match lookup_env env n with
            | Some info -> is_open_binding ctx info
            | None -> false)
        | Ast.Call
            ( {
                Ast.desc =
                  Ast.Member ({ Ast.desc = Ast.Type_ident "List"; _ }, "new");
                _;
              },
              [ arg ] ) -> (
            match arg.Ast.arg_value.Ast.desc with
            | Ast.Array_literal [] -> true
            | Ast.Ident n -> (
                match lookup_env env n with
                | Some info -> is_open_binding ctx info
                | None -> false)
            | _ -> false)
        | _ -> false
      in
      (* An annotation types the binding: the initializer checked against
         it above, the names bound at the declared type below — a pinned
         `ArrayBuilder[String]` from the first line, an empty array that
         `sort` can read an element type from. *)
      let t =
        match annotation with
        | None -> t
        | Some decl -> (
            match pattern.Ast.pattern_desc with
            | Ast.Pattern_binding name when foreach_sugar ->
                (* The `:foreach` sugar binds its iterable as a bare `Array`
                   so tuples and other non-Arrays refuse here rather than
                   riding `.length()` and `[i]` (or skipping indexing when the
                   loop variable is `_`). Report the sugar by name instead of
                   leaking the synthetic binding name. *)
                let declared = ArrayType Unknown in
                let ok = conforms ctx t declared in
                if not ok then
                  report ctx decl.Ast.type_span "E4004"
                    (Printf.sprintf "`:foreach` expects an Array, got %s"
                       (type_text ctx.current t));
                if ok && t <> Unknown then t else declared
            | _ ->
                let what =
                  match pattern.Ast.pattern_desc with
                  | Ast.Pattern_binding name -> "`" ^ name ^ "`"
                  | _ -> "the binding"
                in
                annotated_type ctx what annotation declared init t)
      in
      (* The shadow refusal: a block binding may not rebind a name the
         same function frame already declares at a shallower depth — the
         paths disagree what the name means afterward (the interpreter's
         flat rebind, `c`'s branch scope, the rest refusing or dangling),
         and a silent rebind of a `var` by a same-named `const` is the
         mistake struct strictness exists for. Both spans are named. *)
      let refuse_shadow name existing =
        report ctx span "E4029"
          (Printf.sprintf
             "`%s` shadows the outer binding at %s — declare the outer once \
              and assign it in branches, or give the inner binding its own \
              name"
             name
             (Emo_support.Span.to_string existing.span))
      in
      let shadowed name =
        match lookup_env env name with
        | Some existing
          when existing.depth < env.depth && existing.depth >= env.frame_base ->
            refuse_shadow name existing;
            bind env name { existing with vtype = t; depth = env.depth; span }
        | _ -> env
      in
      (* The error-handling convention's binding rule: a call answering a
         result tuple — `(R.ok, value)` or `(R.error, reason)` — is
         matched, not held. One name bound to the whole tuple leaves the
         status riding beside the payload unread, so the binding warns,
         naming the call and the tuple's type. The tuple's own literal and
         a name read are the reader's spelling and stay silent, and so
         does every pattern that takes the tuple apart — `_` included, the
         deliberate discard. A warning refuses nothing: the binding
         type-checks, and the name holds the tuple. The caret spans the
         whole binding, the keyword through the initializer — a statement's
         own span is its keyword alone. *)
      (match (pattern.Ast.pattern_desc, init.Ast.desc, t) with
      | ( Ast.Pattern_binding name,
          Ast.Call (callee, _),
          TupleType (EnumType "R" :: _) ) ->
          let call = call_name callee in
          warn ctx
            (Emo_support.Span.merge span init.Ast.span)
            "W4001"
            (Printf.sprintf
               "`%s` returns a result tuple %s, but only one name, `%s`, is \
                bound to it"
               call (type_text ctx.current t) name)
            ~hint:
              (Printf.sprintf
                 "match the call itself — `case %s { (R.ok, value) then { ... \
                  } (R.error, why) then { ... } }` — or bind its parts: `const \
                  (status, value) = %s`"
                 call call)
      | _ -> ());
      let env_after =
        match pattern.Ast.pattern_desc with
        | Ast.Pattern_binding name when builtin_function name ->
            (* One report for one cause: the name is refused here, so the
               rebind diagnostics below never see it. *)
            reserved_function_name ctx span
              (if mutable_ then "var" else "const")
              name;
            bind env name
              { vtype = t; is_var = mutable_; depth = env.depth; span }
        | Ast.Pattern_binding name -> (
            warn_import_shadow ctx (name, pattern.Ast.pattern_span);
            (* The shadow warning's own remedy, recorded where the walk
             reaches it: a module-level binding whose initializer is the
             package's bare name hands the package another name, and the
             bindings under the short name after it are deliberate. The
             head must still answer as the package — an already-shadowed
             name reads the local, and an alias of the local is no
             rescue — and a def or arrow body's alias is frame-local, so
             it keeps no package alive for the module. *)
            (match (init.Ast.desc, !(ctx.in_def), !(ctx.in_deferred)) with
            | Ast.Ident s, false, false
              when (not (String.equal s name))
                   && (not (bound_local env s))
                   && List.mem_assoc s !(ctx.import_shorts) ->
                ctx.package_aliases := s :: !(ctx.package_aliases)
            | _ -> ());
            match lookup_env env name with
            | Some existing
              when existing.depth < env.depth
                   && existing.depth >= env.frame_base ->
                shadowed name
            | Some existing when existing.depth = env.depth ->
                (* Rebinding in the same scope: drift is an error only when the
                 earlier type is known and the new one provably breaks it. *)
                if
                  (not (conforms ctx t existing.vtype))
                  && existing.vtype <> Unknown
                then
                  report ctx span "E4004"
                    (Printf.sprintf
                       "`%s` was bound as %s, this rebinds it as %s" name
                       (type_text ctx.current existing.vtype)
                       (type_text ctx.current t));
                bind env name { existing with vtype = t }
            | _ ->
                bind env name
                  { vtype = t; is_var = mutable_; depth = env.depth; span })
        | _ ->
            (* A destructured binding binds flat on the interpreter, the
             same silent rebind a simple block binding is — every name it
             introduces is checked like one. *)
            let names = pattern_bound_names pattern in
            List.iter (warn_import_shadow ctx) (pattern_bound pattern);
            let env = List.fold_left (fun env n -> shadowed n) env names in
            (* A destructured binding checks through the same pattern
             machinery a `case` arm uses: the pattern must fit the
             initializer's type, and its names enter scope immutable. A
             value matching nothing stays a runtime death — the
             case-no-match error — not a provable one. *)
            check_pattern ctx env span t pattern
      in
      (if open_born then
         match pattern.Ast.pattern_desc with
         | Ast.Pattern_binding name -> (
             match lookup_env env_after name with
             | Some info ->
                 Hashtbl.replace ctx.open_bindings
                   ( info.span.Emo_support.Span.file,
                     info.span.Emo_support.Span.start,
                     info.span.Emo_support.Span.stop )
                   ()
             | None -> ())
         | _ -> ());
      env_after
  | Ast.Assign { target; annotation; value } -> (
      let ann_type = Option.map (decl_to_type ctx) annotation in
      match target.Ast.desc with
      | Ast.Ident name -> (
          let expected =
            match lookup_env env name with
            | Some info when info.is_var -> Some info.vtype
            | _ -> None
          in
          let vt =
            match expected with
            | Some t -> check_expr ~expected:t ctx env value
            | None -> check_expr ctx env value
          in
          match lookup_env env name with
          | Some info when script_binding ctx name info ->
              refuse_script_binding ctx span name;
              env
          | Some info when info.is_var -> (
              check_open_literal ctx info.vtype value;
              if not (conforms ctx vt info.vtype) then
                report ctx span "E4004"
                  (Printf.sprintf "cannot assign %s to the %s variable `%s`"
                     (type_text ctx.current vt)
                     (type_text ctx.current info.vtype)
                     name);
              match (info.vtype, vt) with
              | ArrayType e0, ArrayType e1
                when e0 = Unknown && e1 <> Unknown && is_open_binding ctx info
                ->
                  bind env name { info with vtype = ArrayType e1 }
              | _ -> env)
          | Some info ->
              report ctx span "E4007"
                (Printf.sprintf "cannot assign to `%s`; it is a const" name);
              env
          | None ->
              report ctx span "E4003"
                (Printf.sprintf "`%s` is not defined" name);
              env)
      | Ast.Member (recv, field) ->
          let field_store q targs =
            let field_type declared =
              subst_type_params
                (match Hashtbl.find_opt ctx.classes q with
                | Some info -> info.ctype_params
                | None -> [])
                targs declared
            in
            match Hashtbl.find_opt ctx.classes q with
            | None -> ()
            | Some info -> (
                if not (List.mem field info.cfields) then (
                  report ctx span "E4001"
                    (Printf.sprintf "`%s` has no field `%s`"
                       (named ctx.current q) field);
                  ignore (check_expr ctx env value))
                else
                  let is_self =
                    match recv.Ast.desc with Ast.Self -> true | _ -> false
                  in
                  let in_init = is_self && env.in_init in
                  let existing = Hashtbl.find_opt ctx.field_types (q, field) in
                  let existing = Option.map field_type existing in
                  let expected, declared =
                    match ann_type with
                    | Some ann ->
                        if not in_init then
                          report ctx span "E4004"
                            "a class field type annotation is allowed only on \
                             its first assignment in `init`";
                        let declared =
                          match existing with
                          | Some old when not (conforms ctx ann old) ->
                              report ctx span "E4004"
                                (Printf.sprintf
                                   "the field `%s` is already %s; its first \
                                    assignment cannot redeclare it as %s"
                                   field
                                   (type_text ctx.current old)
                                   (type_text ctx.current ann));
                              old
                          | Some old -> old
                          | None -> ann
                        in
                        (Some ann, declared)
                    | None -> (existing, Option.value existing ~default:Unknown)
                  in
                  let vt =
                    match expected with
                    | Some t -> check_expr ~expected:t ctx env value
                    | None -> check_expr ctx env value
                  in
                  check_open_literal ctx declared value;
                  (match expected with
                  | Some want ->
                      if not (conforms ctx vt want) then
                        report ctx span "E4004"
                          (Printf.sprintf
                             "cannot assign %s to the field `%s` of type %s"
                             (type_text ctx.current vt) field
                             (type_text ctx.current want))
                  | None ->
                      if vt <> PNone then
                        Hashtbl.replace ctx.field_types (q, field) vt
                      else Hashtbl.replace ctx.field_types (q, field) Unknown);
                  if existing = None && in_init && ann_type <> None then
                    match ann_type with
                    | Some ann -> Hashtbl.replace ctx.field_types (q, field) ann
                    | None -> ())
          in
          (match recv.Ast.desc with
          | Ast.Self -> (
              match lookup_env env "self" with
              | Some { vtype = StructType (q, targs); _ } -> (
                  if not env.in_init then
                    report ctx span "E2016"
                      "struct fields are assigned only inside `init`";
                  if annotation <> None then
                    report ctx span "E4004"
                      "a struct field takes its type from its initializer; \
                       declare the type on a class field instead";
                  let expected =
                    Hashtbl.find_opt ctx.field_types (q, field)
                    |> Option.map
                         (subst_type_params
                            (match Hashtbl.find_opt ctx.structs q with
                            | Some info -> info.ctype_params
                            | None -> [])
                            targs)
                  in
                  let vt =
                    match expected with
                    | Some t -> check_expr ~expected:t ctx env value
                    | None -> check_expr ctx env value
                  in
                  match expected with
                  | None -> Hashtbl.replace ctx.field_types (q, field) vt
                  | Some declared ->
                      check_open_literal ctx declared value;
                      let stores =
                        match declared with
                        | Int64 | Float64 | Bool | Char | Byte | Pid | TcpConn
                        | TcpListener | UdpSocket ->
                            vt = declared
                        | _ -> conforms ctx vt declared
                      in
                      if not stores then
                        report ctx span "E4004"
                          (Printf.sprintf
                             "cannot assign %s to the field `%s`, which `init` \
                              first assigns %s"
                             (type_text ctx.current vt) field
                             (type_text ctx.current declared)))
              | Some { vtype = ClassType (q, targs); _ } -> field_store q targs
              | Some { vtype = OptionalType _; _ } ->
                  report ctx span "E4004"
                    "narrow the optional class reference with `is` before \
                     assigning a field";
                  ignore (check_expr ctx env value)
              | Some { vtype = Unknown; _ } | None ->
                  ignore (check_expr ctx env value)
              | Some { vtype = other; _ } ->
                  report ctx span "E4001"
                    (Printf.sprintf "%s has no field `%s`"
                       (type_text ctx.current other)
                       field);
                  ignore (check_expr ctx env value))
          | _ -> (
              let rt = check_expr ctx env recv in
              match rt with
              | ClassType (q, targs) -> field_store q targs
              | StructType (q, _) ->
                  report ctx span "E2016"
                    "struct fields are assigned only inside `init`";
                  ignore (check_expr ctx env value)
              | OptionalType _ ->
                  report ctx span "E4004"
                    "narrow the optional class reference with `is` before \
                     assigning a field";
                  ignore (check_expr ctx env value)
              | Unknown -> ignore (check_expr ctx env value)
              | AnyType ->
                  report ctx span "E4001"
                    "narrow the `Any` receiver with `is` before assigning a \
                     field";
                  ignore (check_expr ctx env value)
              | other ->
                  report ctx span "E4001"
                    (Printf.sprintf "%s has no field `%s`"
                       (type_text ctx.current other)
                       field);
                  ignore (check_expr ctx env value)));
          env
      | Ast.Index (base, idx) ->
          (* `arr[i] = v` mutates the array the base names; the binding
             never rebinds, so a `const`-bound array's elements stay
             assignable — the Map.set rule. The base must be an Array:
             a tuple is immutable, and nothing else indexes. *)
          let vt = check_expr ctx env value in
          let bt = check_expr ctx env base in
          let it = check_expr ctx env idx in
          (match bt with
          | ArrayType elem ->
              if not (conforms ctx it Int64) then
                report ctx idx.Ast.span "E4004"
                  (Printf.sprintf "the index must be an Int64, got %s"
                     (type_text ctx.current it));
              if elem = Unknown then (
                if not !(ctx.macro_ok) then
                  report ctx span "E4004"
                    "cannot assign into an array whose element type is not \
                     known; declare it, e.g. `const a Array[Int64] = []`")
              else begin
                check_open_literal ctx elem value;
                if
                  (not !(ctx.macro_ok))
                  && ((vt = Unknown && elem <> AnyType)
                     || not (conforms ctx vt elem))
                then
                  report ctx span "E4004"
                    (Printf.sprintf "cannot assign %s into an %s element"
                       (type_text ctx.current vt)
                       (type_text ctx.current elem))
              end
          | Unknown -> ()
          | _ ->
              report ctx base.Ast.span "E4004"
                (Printf.sprintf "`a[i] = v` assigns into an Array, got %s"
                   (type_text ctx.current bt)));
          env
      | _ -> env)
  | Ast.Return None -> (
      if
        (* A bare `return` ends the enclosing body early: at a module's top
         level the run of statements stops there, and a Void def — declared
         or with the return type omitted — ends without a value. Where a
         value is owed, a def with a declared return type refuses here, and
         an arrow block's or an `init`'s bare returns land on the sink,
         decided once the body's own value is known. *)
        not env.in_function
      then env
      else if env.in_void then env
      else
        match env.ret with
        | Some _ ->
            report ctx span "E4018"
              "`return` must carry a value; a function with nothing to return \
               omits the return type and ends without `return`";
            env
        | None ->
            ctx.bare_returns := span :: !(ctx.bare_returns);
            env)
  | Ast.Return (Some e) ->
      let expected =
        match env.ret with Some t when t <> Unknown -> Some t | _ -> None
      in
      let t =
        match expected with
        | Some t -> check_expr ~expected:t ctx env e
        | None -> check_expr ctx env e
      in
      if not env.in_function then
        report ctx span "E4033"
          "a `return` at a module's top level cannot carry a value; a bare \
           `return` ends the run of statements here"
      else if env.in_void then
        report ctx span "E4016"
          "a function returning Void takes no value in `return`; a bare \
           `return` ends it early, or let the body end instead"
      else if env.in_init then
        report ctx span "E4038"
          "`init` constructs the instance; a `return` cannot carry a value out \
           of it"
      else (
        ctx.ret_sink := t :: !(ctx.ret_sink);
        match env.ret with
        | Some expected when t <> Unknown && expected <> Unknown ->
            check_open_literal ctx expected e;
            if
              (not (conforms ctx t expected))
              && not (r_error_pair_conforms ctx e t expected)
            then
              report ctx e.Ast.span "E4008"
                (Printf.sprintf "return type mismatch: expected %s, got %s"
                   (type_text ctx.current expected)
                   (type_text ctx.current t))
        | _ -> ());
      env
  | Ast.If { cond; then_body; else_body } -> (
      let ct = check_expr ctx env cond in
      (match ct with
      | Bool | Unknown -> ()
      | other ->
          report ctx cond.Ast.span "E4004"
            (Printf.sprintf "the `if` condition must be a Bool, got %s"
               (type_text ctx.current other)));
      let then_env = narrowed_then_env ctx env cond in
      let then_env =
        List.fold_left (fun env s -> check_stmt ctx env s) then_env then_body
      in
      let else_env, else_leaves =
        match else_body with
        | Some body ->
            let env =
              List.fold_left
                (fun env s -> check_stmt ctx env s)
                (narrowed_else_env ctx env cond)
                body
            in
            (env, leaves_if body)
        | None -> (child_scope env, false)
      in
      let then_leaves = leaves_if then_body in
      let joined =
        if then_leaves then keep_pins ctx span env else_env
        else if else_leaves then keep_pins ctx span env then_env
        else join_pins ctx span env then_env else_env
      in
      let fallthrough_narrowed =
        if then_leaves && not else_leaves then optional_narrowing env cond false
        else if else_leaves && not then_leaves then
          optional_narrowing env cond true
        else None
      in
      match fallthrough_narrowed with
      | Some (name, t) -> (
          match lookup_env joined name with
          | Some info when not info.is_var ->
              bind joined name { info with vtype = t }
          | _ -> joined)
      | None -> joined)
  | Ast.Case { scrutinee; branches } ->
      let st = check_expr ctx env scrutinee in
      List.iter
        (fun b ->
          (match (st, b.Ast.pattern.Ast.pattern_desc) with
          | EnumType e, Ast.Pattern_binding name ->
              let hint =
                match Hashtbl.find_opt ctx.enums e with
                | Some members when List.mem name members ->
                    Printf.sprintf
                      "write `.%s` to match the enum member, or `default` for \
                       the fallback"
                      name
                | _ -> "write `default then { ... }` for the fallback branch"
              in
              report ctx b.Ast.pattern.Ast.pattern_span "E4013"
                (Printf.sprintf
                   "a bare name `%s` is a variable binding matching every \
                    value, not an enum member"
                   name)
                ~hint
          | _ -> ());
          let inner = child_scope env in
          let inner =
            check_pattern ctx inner scrutinee.Ast.span st b.Ast.pattern
          in
          Option.iter
            (fun g ->
              let gt = check_expr ctx inner g in
              match gt with
              | Bool | Unknown -> ()
              | other ->
                  report ctx g.Ast.span "E4004"
                    (Printf.sprintf "a `when` guard must be a Bool, got %s"
                       (type_text ctx.current other)))
            b.Ast.guard;
          let (_ : env) =
            List.fold_left (fun env s -> check_stmt ctx env s) inner b.Ast.body
          in
          ())
        branches;
      if st = Unknown then check_member_payloads ctx branches;
      check_exhaustive ctx scrutinee.Ast.span st branches;
      env
  | Ast.Receive branches ->
      (* Selective receive: the branches are ordinary `case` branches over
         the messages that arrive — checked the same way, minus the
         exhaustiveness rule (a receive with no match simply keeps
         waiting). *)
      List.iter
        (fun b ->
          let inner = child_scope env in
          let inner =
            check_pattern ctx inner b.Ast.pattern.pattern_span Unknown
              b.Ast.pattern
          in
          Option.iter
            (fun g ->
              let gt = check_expr ctx inner g in
              match gt with
              | Bool | Unknown -> ()
              | other ->
                  report ctx g.Ast.span "E4004"
                    (Printf.sprintf "a `when` guard must be a Bool, got %s"
                       (type_text ctx.current other)))
            b.Ast.guard;
          let (_ : env) =
            List.fold_left (fun env s -> check_stmt ctx env s) inner b.Ast.body
          in
          ())
        branches;
      (* The messages arrive untyped — the scrutinee is silent, so the
         ladder-payload rule is the only check the arms' claims get. *)
      check_member_payloads ctx branches;
      env
  | Ast.Send { target; message } ->
      let target_t = check_expr ctx env target in
      (match target_t with
      | Unknown | Pid -> ()
      | other ->
          report ctx target.Ast.span "E4004"
            (Printf.sprintf "`<-` delivers to a Pid, got %s"
               (type_text ctx.current other)));
      ignore (check_expr ctx env message);
      env
  | Ast.Raise e ->
      (* the operand is the one place an exception may be constructed:
         the window opens over the whole operand subtree and closes at
         the raise's end *)
      let was = !(ctx.in_raise) in
      ctx.in_raise := true;
      let t = check_expr ctx env e in
      ctx.in_raise := was;
      (match t with
      | StructType ("Exception", []) | Unknown -> ()
      | other ->
          report ctx e.Ast.span "E4024"
            (Printf.sprintf "`raise` carries an `Exception` instance, got %s"
               (type_text ctx.current other)));
      env
  | Ast.While { cond; body } ->
      let ct = check_expr ctx env cond in
      (match ct with
      | Bool | Unknown -> ()
      | other ->
          report ctx cond.Ast.span "E4004"
            (Printf.sprintf "the `while` condition must be a Bool, got %s"
               (type_text ctx.current other)));
      let body_env =
        { (child_scope env) with loop_depth = env.loop_depth + 1 }
      in
      let body_env =
        List.fold_left (fun env s -> check_stmt ctx env s) body_env body
      in
      keep_pins ctx span env body_env
  | Ast.For { init; cond; post; body } ->
      (* The header is one scope: the `var` covers the condition and the
         post clause. The body is a child of it — an arrow block in the
         body sits a level below the header `var`, so capturing one is
         the ordinary var-escape error (E4012). *)
      let loop_env = child_scope env in
      let loop_env = check_stmt ctx loop_env init in
      let ct = check_expr ctx loop_env cond in
      (match ct with
      | Bool | Unknown -> ()
      | other ->
          report ctx cond.Ast.span "E4004"
            (Printf.sprintf "the `for` condition must be a Bool, got %s"
               (type_text ctx.current other)));
      let loop_env = check_stmt ctx loop_env post in
      let body_env =
        { (child_scope loop_env) with loop_depth = env.loop_depth + 1 }
      in
      let body_env =
        List.fold_left (fun env s -> check_stmt ctx env s) body_env body
      in
      keep_pins ctx span env body_env
  | Ast.Break ->
      if env.loop_depth = 0 then
        report ctx span "E4022"
          "`break` leaves the nearest loop; there is no loop to leave here";
      env
  | Ast.Continue ->
      if env.loop_depth = 0 then
        report ctx span "E4022"
          "`continue` skips to the next iteration of a loop; there is no loop \
           to skip here";
      env

(* Checks one pattern against the scrutinee's type when decidable, binding
   pattern variables. Returns the environment for the branch body. *)
and check_pattern ctx env span scrutinee_t (p : Ast.pattern) : env =
  let mismatch what =
    report ctx p.Ast.pattern_span "E4013"
      (Printf.sprintf "a %s pattern cannot match %s" what
         (type_text ctx.current scrutinee_t))
  in
  match p.Ast.pattern_desc with
  | Ast.Wildcard -> env
  | Ast.Pattern_binding name ->
      bind env name
        {
          vtype = scrutinee_t;
          is_var = false;
          depth = env.depth;
          span = p.Ast.pattern_span;
        }
  | Ast.Pattern_literal l -> (
      let lt = literal_type l in
      match scrutinee_t with
      | Unknown -> env
      | t when conforms ctx lt t -> env
      | _ ->
          mismatch (String.lowercase_ascii (type_text ctx.current lt));
          env)
  | Ast.Enum_member (t, m) ->
      let qt =
        match resolve_type_ref ctx p.Ast.pattern_span t with
        | Some (EnumType q) -> q
        | _ -> t
      in
      (match scrutinee_t with
      | EnumType e -> (
          if not (String.equal qt e) then
            report ctx p.Ast.pattern_span "E4013"
              (Printf.sprintf "`%s.%s` cannot match %s" t m
                 (type_text ctx.current scrutinee_t))
          else
            match Hashtbl.find_opt ctx.enums qt with
            | Some members when not (List.mem m members) ->
                report ctx p.Ast.pattern_span "E4013"
                  (Printf.sprintf "enum `%s` has no member `%s`" t m)
            | _ -> ())
      | Unknown -> ()
      | _ -> mismatch "qualified enum member");
      env
  | Ast.Enum_member_shorthand m ->
      (match scrutinee_t with
      | EnumType e -> (
          match Hashtbl.find_opt ctx.enums e with
          | Some members when not (List.mem m members) ->
              report ctx p.Ast.pattern_span "E4013"
                (Printf.sprintf "enum `%s` has no member `%s`"
                   (type_text ctx.current (EnumType e))
                   m)
          | _ -> ())
      | Unknown ->
          report ctx p.Ast.pattern_span "E4013"
            (Printf.sprintf
               "`.%s` shorthand needs a scrutinee whose enum type is known" m)
            ~hint:
              (Printf.sprintf
                 "write the enum's qualified name (`Color.%s`) instead, or \
                  declare the scrutinee's enum type"
                 m)
      | _ -> mismatch "shorthand enum member");
      env
  | Ast.Tuple_pattern ps -> (
      match scrutinee_t with
      | TupleType ts ->
          (* The convention's reading rule: `(R.error, why)` binds the
             reason as the String it is, whatever the ok side's shape —
             the slot only types the ok side (`CHECK.md`, error
             handling). A result of three slots and more (`(R, data,
             fd)`, the fd passage's shape) keeps the rule: the two
             patterns read the two values a refusal carries, the ok
             side's extra slots staying theirs. *)
          let slot_types =
            let result_error_head (pat : Ast.pattern) =
              match (pat.Ast.pattern_desc, ts) with
              | Ast.Enum_member ("R", "error"), EnumType "R" :: _ -> true
              | Ast.Enum_member_shorthand "error", EnumType "R" :: _ -> true
              | _ -> false
            in
            match ps with
            | [ first; _ ] when result_error_head first ->
                [ EnumType "R"; String ]
            | _ -> ts
          in
          if List.length ps <> List.length slot_types then
            report ctx p.Ast.pattern_span "E4013"
              (Printf.sprintf "a %d-element tuple pattern cannot match %s"
                 (List.length ps)
                 (type_text ctx.current scrutinee_t));
          let env =
            if List.length ps = List.length slot_types then
              List.fold_left2
                (fun env pat t -> check_pattern ctx env span t pat)
                env ps slot_types
            else env
          in
          env
      | Unknown ->
          (* The elements' types are unknown, but their bindings must still
             enter the branch's scope. *)
          List.fold_left
            (fun env pat -> check_pattern ctx env span Unknown pat)
            env ps
      | _ ->
          mismatch "tuple";
          env)

(* What a pattern covers of an enum scrutinee: everything, or specific
   members; tuple patterns contribute their first element's coverage. *)
and pattern_coverage ctx scrutinee_t (p : Ast.pattern) : coverage =
  let resolved t =
    match resolve_type_ref ctx p.Ast.pattern_span t with
    | Some (EnumType q) -> q
    | _ -> t
  in
  let first_members elem_t d =
    match d with
    | Ast.Enum_member (t, m) -> (
        match elem_t with
        | EnumType e when String.equal (resolved t) e -> Members [ m ]
        | _ -> Members [])
    | Ast.Enum_member_shorthand m -> (
        match elem_t with EnumType _ -> Members [ m ] | _ -> Members [])
    | Ast.Wildcard | Ast.Pattern_binding _ -> All
    | _ -> Members []
  in
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_binding _ -> All
  | Ast.Enum_member (t, m) -> (
      match scrutinee_t with
      | EnumType e when String.equal (resolved t) e -> Members [ m ]
      | _ -> Members [])
  | Ast.Enum_member_shorthand m -> (
      match scrutinee_t with EnumType _ -> Members [ m ] | _ -> Members [])
  | Ast.Tuple_pattern (first :: _) ->
      (* The first element's coverage is checked against the element's
         own type, not the whole tuple scrutinee. *)
      let elem_t =
        match scrutinee_t with TupleType (t :: _) -> t | _ -> Unknown
      in
      first_members elem_t first.Ast.pattern_desc
  | _ -> Members []

(* The members of a decidable enum scrutinee (bare or tuple-first) that no
   unguarded branch covers; [None] when coverage cannot be decided. A `_`
   or binding pattern covers any scrutinee, decidable or not. *)
and case_missing_members ctx scrutinee_t (branches : Ast.branch list) :
    string list option =
  let unguarded = List.filter (fun b -> b.Ast.guard = None) branches in
  let coverings =
    List.map (fun b -> pattern_coverage ctx scrutinee_t b.Ast.pattern) unguarded
  in
  let covered =
    List.concat_map (function All -> [] | Members ms -> ms) coverings
  in
  let missing members =
    Some (List.filter (fun m -> not (List.mem m covered)) members)
  in
  if List.exists (fun c -> c = All) coverings then Some []
  else
    match scrutinee_t with
    | EnumType e -> Option.bind (Hashtbl.find_opt ctx.enums e) missing
    | TupleType (EnumType e :: _) ->
        Option.bind (Hashtbl.find_opt ctx.enums e) missing
    | _ -> None

(* Exhaustiveness: a decidable enum scrutinee needs every member covered by
   an unguarded branch (or `_`); a decidable `(SomeEnum, ...)` tuple is
   checked through its first-element patterns. Guarded branches never
   count — their `when` may be false. *)
and check_exhaustive ctx span scrutinee_t (branches : Ast.branch list) : unit =
  match case_missing_members ctx scrutinee_t branches with
  | None | Some [] -> ()
  | Some missing ->
      report ctx span "E4014"
        (Printf.sprintf "this `case` is missing %s"
           (String.concat ", " missing))

(* The type a pattern element claims about the slot it matches — what the
   pattern itself announces, beside what it binds. *)
and pattern_claim ctx (p : Ast.pattern) : t =
  match p.Ast.pattern_desc with
  | Ast.Pattern_literal l -> literal_type l
  | Ast.Pattern_binding _ | Ast.Wildcard | Ast.Enum_member_shorthand _ ->
      Unknown
  | Ast.Enum_member (t, _) -> (
      match resolve_type_ref ctx p.Ast.pattern_span t with
      | Some (EnumType q) -> EnumType q
      | _ -> EnumType t)
  | Ast.Tuple_pattern ps -> TupleType (List.map (pattern_claim ctx) ps)

(* The tuple-headed arm's member and the payload types its elements
   claim: `(R.ok, 1)` claims `R.ok` carrying `Int64`; a bare member arm
   claims no payload and stays out of the walk. *)
and member_payload_claims ctx (p : Ast.pattern) :
    (string * string * t list) option =
  match p.Ast.pattern_desc with
  | Ast.Tuple_pattern ({ Ast.pattern_desc = Ast.Enum_member (t, m); _ } :: rest)
    ->
      Some (t, m, List.map (pattern_claim ctx) rest)
  | _ -> None

(* The ladder-payload rule (the `:chain` track's mixed-payload gap): where
   the same enum member heads more than one arm of a ladder with tuple
   payloads, the arms claim the member's payload — `(R.ok, 1)` beside
   `(R.ok, "x")` is a contradiction about the scrutinee's own type, not
   two honest arms. With a typed scrutinee the per-arm pattern checks
   already hold every arm to the scrutinee's slots, so this walks the arms
   only where the scrutinee is silent; the refusal names the member and
   both payload types. A `:chain` inherits the rule through its nested
   `case` rewrite. *)
and check_member_payloads ctx (branches : Ast.branch list) : unit =
  (* A contradiction is provable only where both arms announce a type:
     a binding or a wildcard claims nothing and agrees with anything,
     and arms of different arity describe different runtime shapes, not
     one slot's two types. *)
  let slot_contradicts (a : t) (b : t) : bool =
    a <> Unknown && b <> Unknown && a <> b
  in
  let rec claims_contradict (a : t list) (b : t list) : bool =
    match (a, b) with
    | x :: xs, y :: ys -> slot_contradicts x y || claims_contradict xs ys
    | _ -> false
  in
  let qualified t =
    match resolve_type_ref ctx Emo_support.Span.zero t with
    | Some (EnumType q) -> q
    | _ -> t
  in
  let seen = ref [] in
  List.iter
    (fun b ->
      match member_payload_claims ctx b.Ast.pattern with
      | None -> ()
      | Some (t, m, claims) -> (
          let name = qualified t in
          match
            List.find_opt
              (fun (kt, km, old) ->
                String.equal kt name && String.equal km m
                && claims_contradict old claims)
              !seen
          with
          | Some (_, _, old) ->
              report ctx b.Ast.pattern.Ast.pattern_span "E4030"
                (Printf.sprintf
                   "`%s.%s` is matched by two arms with different payload \
                    types — (%s) beside (%s); one member, one payload shape"
                   name m
                   (String.concat ", " (List.map (type_text ctx.current) old))
                   (String.concat ", "
                      (List.map (type_text ctx.current) claims)))
          | None -> seen := (name, m, claims) :: !seen))
    branches

(* Definite return: every execution path through the statements ends in
   `return` — or diverges: through `raise`, or through the tail
   statement's own no-match route, which never falls through (a `case`
   that matches nothing is the loud death every target ends the process
   with; a `receive` that matches nothing parks and keeps waiting), so
   what the checker asks of that tail is branches that all return. A
   function with a declared return type must satisfy this; a Void
   function needs none, and a bare `return` on some path ends it early
   without carrying a value, so it never counts as a return point. *)
and definitely_returns ctx (stmts : Ast.stmt list) : bool =
  match List.rev stmts with last :: _ -> always_returns ctx last | [] -> false

and always_returns ctx (s : Ast.stmt) : bool =
  match s.Ast.stmt_desc with
  | Ast.Return (Some _) -> true
  | Ast.Return None -> false
  | Ast.Raise _ -> true
  (* A loop may run zero times and `break`/`continue` leave it without
     returning, so no loop shape counts as a return point. *)
  | Ast.While _ | Ast.For _ | Ast.Break | Ast.Continue -> false
  | Ast.If { then_body; else_body = Some else_body; _ } ->
      definitely_returns ctx then_body && definitely_returns ctx else_body
  | Ast.Case { branches; _ } | Ast.Receive branches ->
      (* Both shapes are no-fall-through: a case that matches nothing is
         the loud no-match death every target ends the process with
         (E3006, `emo_no_match`, the wasm trap) — the
         same divergence `raise` already counts — and a receive that
         matches nothing parks and keeps waiting. So a case whose
         branches all return is a return point wherever it is the tail,
         without the exhaustiveness proof the old gate demanded here:
         the proof was the checker's proxy for "cannot fall through", and
         it over-refused exactly where the scrutinee is silent, where
         coverage cannot be decided — the `:chain` rewrite's ladders took
         E4017 on every path there. The runtime's loud death is the
         checker's backstop on those paths; where the scrutinee's type is
         decidable the case's own E4014 still refuses the missing
         members, at the case's own site. *)
      List.for_all (fun b -> definitely_returns ctx b.Ast.body) branches
  | _ -> false

let signature_of_def ctx (d : Ast.fun_def) : t =
  (* a macro's signature spells `Syntax`, so the compile-time window opens
     for its own resolution *)
  let was = !(ctx.macro_ok) in
  ctx.macro_ok := Hashtbl.mem ctx.macro_names d.Ast.def_name;
  let t =
    FuncType
      ( List.map
          (fun p -> (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
          d.Ast.def_params,
        match d.Ast.def_return with
        | Some r -> decl_to_type ctx r
        | None -> Void )
  in
  ctx.macro_ok := was;
  t

(* Signature checks: the body runs under the declared parameter types with
   the declared return type as the target; `init` is exempt (it returns
   the struct it constructs). A def with no return type declaration
   returns Void:
   its body must contain no `return`, and it may simply end. *)
let check_fun_def ctx env ?self ?(prebound = []) (d : Ast.fun_def) : unit =
  let is_init = String.equal d.Ast.def_name "init" in
  let effective =
    match d.Ast.def_return with
    | Some r -> decl_to_type ctx r
    | None -> if is_init then Unknown else Void
  in
  let frame =
    {
      (child_scope env) with
      ret = (if is_init then None else Some effective);
      block_depth = -1;
      frame_base = env.depth + 1;
      in_void = (not is_init) && effective = Void;
      in_init = is_init;
      in_function = true;
      loop_depth = 0;
    }
  in
  (* The prebound names are the enclosing scope's own (sibling defs,
     consts): they live at the module's depth, so a frame-local binding
     of the same name is the ordinary shadowing every scoping allows,
     not the same-frame rebind the shadow refusal refuses. *)
  let frame =
    List.fold_left
      (fun env (n, t) ->
        bind env n
          {
            vtype = t;
            is_var = false;
            depth = env.depth - 1;
            span = Emo_support.Span.zero;
          })
      frame prebound
  in
  let frame =
    match self with
    | Some (name, t) ->
        bind frame name
          {
            vtype = t;
            is_var = false;
            depth = frame.depth;
            span = Emo_support.Span.zero;
          }
    | None -> frame
  in
  let frame =
    List.fold_left
      (fun env p ->
        bind env p.Ast.param_name
          {
            vtype = decl_to_type ctx p.Ast.param_type;
            is_var = false;
            depth = frame.depth;
            span = p.Ast.param_type.Ast.type_span;
          })
      frame d.Ast.def_params
  in
  List.iter
    (fun p -> warn_import_shadow ctx (p.Ast.param_name, p.Ast.param_span))
    d.Ast.def_params;
  let bare = ref [] in
  let saved_bare = ctx.bare_returns in
  ctx.bare_returns <- bare;
  ignore
    (List.fold_left (fun env s -> check_stmt ctx env s) frame d.Ast.def_body);
  ctx.bare_returns <- saved_bare;
  (* An `init` constructs the instance it belongs to; a bare `return`
     cannot end it early, so the ones the body recorded refuse once the
     body is walked. *)
  List.iter
    (fun sp ->
      report ctx sp "E4018"
        "`init` constructs the instance; a bare `return` cannot end it early")
    (List.rev !bare);
  (* A def with a declared return type must return on every path; a Void
     def simply ends. *)
  if
    (not is_init) && effective <> Void
    && not (definitely_returns ctx d.Ast.def_body)
  then
    let span =
      match d.Ast.def_return with
      | Some r -> r.Ast.type_span
      | None -> d.Ast.def_span
    in
    report ctx span "E4017"
      (Printf.sprintf
         "`%s` declares the return type %s, so every path must end in `return`"
         d.Ast.def_name
         (type_text ctx.current effective))

(* Struct bodies: every method is checked under its signature with self
   bound to the struct at its own type parameters — in scope for the bodies,
   so a local annotation inside a method may name them. *)
let check_struct ctx env (c : Ast.struct_def) : unit =
  let q = qualify_path ctx.current c.Ast.struct_name in
  let self = ("self", struct_at_own_params c q) in
  (* The duplicate refusal: the name-keyed tables the defs feed replace
     silently, so the second def overwrote the first on the engines that
     read by name while the `c` target emitted both as one C function —
     a redefinition error where the generated C compiles. The def is
     refused where it stands, beside the one it collides with. *)
  let seen = Hashtbl.create 8 in
  List.iter
    (fun m ->
      match Hashtbl.find_opt seen m.Ast.def_name with
      | Some first ->
          report ctx m.Ast.def_span "E4039"
            (Printf.sprintf
               "the method `%s` is defined twice on struct `%s` — the def at \
                %s came first"
               m.Ast.def_name c.Ast.struct_name
               (Emo_support.Span.to_string first))
            ~hint:
              "a struct holds one def per name; give the second its own name, \
               or delete it"
      | None -> Hashtbl.replace seen m.Ast.def_name m.Ast.def_span)
    c.Ast.struct_methods;
  with_type_params ctx c (fun () ->
      Option.iter
        (fun init -> check_fun_def ctx env ~self init)
        c.Ast.struct_init;
      List.iter (fun m -> check_fun_def ctx env ~self m) c.Ast.struct_methods)

let check_class ctx env (c : Ast.class_def) : unit =
  let q = qualify_path ctx.current c.Ast.class_name in
  let self = ("self", class_at_own_params c q) in
  let seen = Hashtbl.create 8 in
  List.iter
    (fun m ->
      match Hashtbl.find_opt seen m.Ast.def_name with
      | Some first ->
          report ctx m.Ast.def_span "E4039"
            (Printf.sprintf
               "the method `%s` is defined twice on class `%s` — the def at %s \
                came first"
               m.Ast.def_name c.Ast.class_name
               (Emo_support.Span.to_string first))
            ~hint:
              "a class holds one def per name; give the second its own name, \
               or delete it"
      | None -> Hashtbl.replace seen m.Ast.def_name m.Ast.def_span)
    c.Ast.class_methods;
  with_class_type_params ctx c (fun () ->
      Option.iter
        (fun init -> check_fun_def ctx env ~self init)
        c.Ast.class_init;
      List.iter (fun m -> check_fun_def ctx env ~self m) c.Ast.class_methods)

(* Checks the statement items of a program; declarations register into the
   environment in source order. *)
(* A macro application's compile-time arguments: arity against the macro's
   leading parameters, and each argument's type against the parameter's —
   checked in the builtins-only environment the expansion evaluates them
   in, so a name the compile-time profile cannot see fails here with the
   same answer. A macro the shape rule already rejected is skipped, to
   keep one error per cause. *)
let check_directive_args ctx (item : Ast.item) : unit =
  List.iter
    (fun d ->
      match d.Ast.directive_desc with
      | Ast.Role_macro -> ()
      | Ast.Apply_macro (name, args) -> (
          match Hashtbl.find_opt ctx.funcs name with
          | Some m
            when Hashtbl.mem ctx.macro_names name
                 && List.length m.Ast.def_params >= 1 ->
              let leading = List.rev (List.tl (List.rev m.Ast.def_params)) in
              if List.length args <> List.length leading then
                report ctx d.Ast.directive_span "E4306"
                  (Printf.sprintf
                     "the macro `@%s` takes %d compile-time argument(s), got %d"
                     name (List.length leading) (List.length args))
              else
                let env = base_env ctx.target in
                List.iter2
                  (fun p a ->
                    let want = decl_to_type ctx p.Ast.param_type in
                    let got = check_expr ctx env a in
                    if not (conforms ctx got want) then
                      report ctx a.Ast.span "E4307"
                        (Printf.sprintf "`@%s` expects `%s` here, got `%s`" name
                           (type_text ctx.current want)
                           (type_text ctx.current got)))
                  leading args
          | _ -> ()))
    item.Ast.directives

(* The module's import short names with the import's span, in file order
   — membership answers wherever the binding sits relative to its
   import, because every engine registers the packages before the item
   walk runs (the eval's package layer, the lowering's module table). *)
let import_short_names (items : Ast.item list) :
    (string * Emo_support.Span.t) list =
  List.filter_map
    (fun item ->
      match item.Ast.item_desc with
      | Ast.Item_import name -> Some (import_short name, item.Ast.item_span)
      | _ -> None)
    items

let check_items ctx (items : Ast.item list) : unit =
  (* The entry script's plain bindings: names a def cannot reach (E5016).
     The lowering keeps each one a statement-scope local of the entry body
     — a `var`, a destructuring's names, and every const whose initializer
     holds a `do` or names one of these, transitively (the lowering's own
     thunk-unsafe closure). The scan mirrors it: the invisible names and
     the closure over the consts run over every item up front, because
     membership answers regardless of the order the file declares them
     in — a const reading a later spawn-initialized const refuses at the
     def's read just like one reading an earlier binding. *)
  (* The import short names precede the walk: the shadow warning consults
     them wherever the binding sits relative to its import. *)
  ctx.import_shorts := import_short_names items;
  let script_module =
    match ctx.entry with Some e -> e = ctx.current | None -> false
  in
  let script_invisible =
    if not script_module then []
    else
      List.concat_map
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_stmt
              { stmt_desc = Ast.Binding { mutable_; pattern; _ }; _ } -> (
              match pattern.Ast.pattern_desc with
              | Ast.Pattern_binding _ when not mutable_ -> []
              | _ -> pattern_bound_names pattern)
          | _ -> [])
        items
  in
  let script_consts =
    if not script_module then []
    else
      List.filter_map
        (fun item ->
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
        items
  in
  let rec script_grow acc =
    let visible = script_invisible @ acc in
    let acc' =
      List.fold_left
        (fun a (name, init) ->
          if List.mem name a then a
          else if scan_script_dep visible init then name :: a
          else a)
        acc script_consts
    in
    if List.length acc' = List.length acc then acc else script_grow acc'
  in
  let script_destructured = script_invisible @ script_grow [] in
  let script_bind name span =
    ctx.script_only := (name, span) :: !(ctx.script_only)
  in
  (* The entry script's def order, and only it: eval binds each def when
     the walk reaches it, so a statement's own expressions may name only
     the defs before it (E3002). Any other file's items — and the entry's
     own def bodies — answer through the pre-bound env below, which is
     what lets the bodies stay mutually recursive. *)
  let () =
    ctx.script_stmt_pos := -1;
    ctx.script_stmt_rebinds := [];
    if script_module then begin
      let acc = ref [] in
      List.iteri
        (fun i item ->
          match item.Ast.item_desc with
          | Ast.Item_def d -> acc := (d.Ast.def_name, d.Ast.def_span, i) :: !acc
          | _ -> ())
        items;
      ctx.script_def_order := List.rev !acc
    end
    else ctx.script_def_order := []
  in
  (* Every def's signature binds before any body is checked: a def body
     resolves its calls at call time, so the bodies stay mutually
     recursive. A statement's own expressions are judged by the def
     order instead — eval binds each def when the walk reaches it, and
     `later_script_def` refuses the forward call (E3002). *)
  let env =
    List.fold_left
      (fun env item ->
        match item.Ast.item_desc with
        | Ast.Item_def d ->
            bind env d.Ast.def_name
              {
                vtype = signature_of_def ctx d;
                is_var = false;
                depth = env.depth;
                span = d.Ast.def_span;
              }
        | Ast.Item_foreign f ->
            bind env f.Ast.foreign_name
              {
                vtype =
                  signature_of_def ctx
                    {
                      Ast.def_span = f.Ast.foreign_span;
                      def_name = f.Ast.foreign_name;
                      def_params = f.Ast.foreign_params;
                      def_return = Some f.Ast.foreign_return;
                      def_body = [];
                    };
                is_var = false;
                depth = env.depth;
                span = f.Ast.foreign_span;
              }
        | _ -> env)
      (base_env ctx.target) items
  in
  let item_i = ref (-1) in
  ignore
    (List.fold_left
       (fun env item ->
         incr item_i;
         check_directive_args ctx item;
         match item.Ast.item_desc with
         | Ast.Item_import name ->
             (* the short name `emo` is the language keyword's — an
                import cannot bind a package under it *)
             let short = import_short name in
             if String.equal short "emo" then
               report ctx item.Ast.item_span "E4025"
                 (Printf.sprintf
                    "`import \"%s\"` would bind as `emo`, the language \
                     keyword's name"
                    name);
             ctx.imports := (name, item.Ast.item_span) :: !(ctx.imports);
             env
         | Ast.Item_stmt s ->
             if script_module then (
               ctx.script_stmt_pos := !item_i;
               match s.Ast.stmt_desc with
               | Ast.Binding { pattern; _ } ->
                   List.iter
                     (fun (n, _) ->
                       ctx.script_stmt_rebinds :=
                         (n, !item_i) :: !(ctx.script_stmt_rebinds))
                     (pattern_bound pattern)
               | _ -> ());
             let env = check_stmt ctx env s in
             (match s.Ast.stmt_desc with
             | Ast.Binding { mutable_; pattern; init; _ } when script_module
               -> (
                 match pattern.Ast.pattern_desc with
                 | Ast.Pattern_binding name ->
                     if mutable_ || scan_script_dep script_destructured init
                     then script_bind name s.Ast.stmt_span
                 | _ ->
                     (* A destructured binding stays a statement-scope
                        local whatever its initializer reads; every name
                        it introduces is script-only. *)
                     List.iter
                       (fun (n, sp) -> script_bind n sp)
                       (pattern_bound pattern))
             | _ -> ());
             env
         | Ast.Item_def d ->
             warn_import_shadow ctx (d.Ast.def_name, d.Ast.def_span);
             (* the compile-time window opens for a macro's own body *)
             let was = !(ctx.macro_ok) in
             ctx.macro_ok :=
               List.exists
                 (fun d -> d.Ast.directive_desc = Ast.Role_macro)
                 item.Ast.directives;
             ctx.in_def := true;
             check_fun_def ctx env d;
             ctx.in_def := false;
             ctx.macro_ok := was;
             env
         | Ast.Item_foreign f ->
             warn_import_shadow ctx (f.Ast.foreign_name, f.Ast.foreign_span);
             env
         | Ast.Item_struct c ->
             ctx.in_def := true;
             check_struct ctx env c;
             ctx.in_def := false;
             env
         | Ast.Item_class c ->
             ctx.in_def := true;
             check_class ctx env c;
             ctx.in_def := false;
             env
         | Ast.Item_emo_group g ->
             (* register the members, then check the bodies with the
                members visible bare inside the group (Java's statics
                read bare); the returned env and the module's runtime
                frame carry the members too, so a member name shadows
                a package bound under the same short name *)
             List.iter
               (fun d ->
                 warn_import_shadow ctx (d.Ast.def_name, d.Ast.def_span))
               g.Ast.group_defs;
             List.iter
               (fun (csp, cname, _, _) -> warn_import_shadow ctx (cname, csp))
               g.Ast.group_consts;
             let defs =
               List.map
                 (fun d ->
                   ( d.Ast.def_name,
                     List.map
                       (fun p ->
                         (p.Ast.param_name, decl_to_type ctx p.Ast.param_type))
                       d.Ast.def_params,
                     match d.Ast.def_return with
                     | Some r -> decl_to_type ctx r
                     | None -> Void ))
                 g.Ast.group_defs
             in
             Hashtbl.replace ctx.groups g.Ast.group_name (defs, []);
             let env =
               List.fold_left
                 (fun env (n, params, ret) ->
                   bind env n
                     {
                       vtype = FuncType (params, ret);
                       is_var = false;
                       depth = env.depth;
                       span = g.Ast.group_span;
                     })
                 env defs
             in
             (* The members lower as thunks and separate functions of
                their own, so a group const's initializer is as blind to
                the script's statement scope as a member body is. *)
             ctx.in_def := true;
             let consts, env =
               List.fold_left
                 (fun (acc, env) (_, cname, cannotation, cexpr) ->
                   let t =
                     check_annotated ctx env
                       ("`" ^ cname ^ "`")
                       cannotation cexpr
                   in
                   let env =
                     bind env cname
                       {
                         vtype = t;
                         is_var = false;
                         depth = env.depth;
                         span = g.Ast.group_span;
                       }
                   in
                   ((cname, t) :: acc, env))
                 ([], env) g.Ast.group_consts
             in
             let consts = List.rev consts in
             ctx.in_def := true;
             List.iter (fun d -> check_fun_def ctx env d) g.Ast.group_defs;
             ctx.in_def := false;
             Hashtbl.replace ctx.groups g.Ast.group_name (defs, consts);
             env
         | _ -> env)
       env items)

let sort_diagnostics diagnostics =
  List.sort
    (fun a b ->
      let open Emo_support.Diagnostic in
      let open Emo_support.Span in
      compare
        (a.span.line, a.span.col, a.span.start)
        (b.span.line, b.span.col, b.span.start))
    diagnostics

(* ---- Program-wide type pre-registration (CHECK.md: cross-module types,
   settled 2026-10-14 — module-qualified names) ---- *)

(* Every module's type declarations, collected before any module is
   checked and keyed by the qualified display name (`sync.WaitGroup`),
   the identity the emitters key struct tables and `is()` vtables by. Two
   modules may declare the same short name; the qualified key keeps them
   apart. *)
type program_types = {
  pstructs : (string, struct_info) Hashtbl.t;
  pclasses : (string, struct_info) Hashtbl.t;
  pinterfaces : (string, (string * (string * t) list * t) list) Hashtbl.t;
  penums : (string, string list) Hashtbl.t;
  pdefs : (string list * string, t) Hashtbl.t;
      (* module path and def name → the def's FuncType, from the
         declared parameter and return type declarations *)
  pvalues : (string list * string, t) Hashtbl.t;
      (* module path and name → a top-level const/var's type *)
  pfield_types : (string * string, t) Hashtbl.t;
      (* qualified struct and field → the type `init` first assigns it *)
  pgroups :
    ( string,
      (string * (string * t) list * t) list * (string * t) list )
    Hashtbl.t;
      (* group name → (defs, consts), the program-wide registry the
         runtime keeps *)
}

(* The resolution-only context the pass needs: its tables ARE the
   program's tables, so members' type declarations resolve against every
   module's declarations regardless of order. [current] is set to the
   unit being typed, so a bare type name qualifies to that unit's module
   and a package-relative one resolves against it. *)
let preregister_ctx tables diagnostics ~current ~modules ~packages ~package_deps
    ~aliases =
  {
    file = "<program>";
    structs = tables.pstructs;
    classes = tables.pclasses;
    interfaces = tables.pinterfaces;
    groups = tables.pgroups;
    enums = tables.penums;
    funcs = Hashtbl.create 0;
    diagnostics;
    ret_sink = ref [];
    bare_returns = ref [];
    modules;
    packages;
    package_deps;
    aliases;
    current;
    refs = ref [];
    imports = ref [];
    import_shorts = ref [];
    package_aliases = ref [];
    module_aliases = ref [];
    types = Hashtbl.create 0;
    pdefs = tables.pdefs;
    pvalues = tables.pvalues;
    field_types = tables.pfield_types;
    pgroups = tables.pgroups;
    program_checked = false;
    macro_ok = ref false;
    in_raise = ref false;
    type_params = ref [];
    type_arg_notes = ref [];
    macro_names = Hashtbl.create 4;
    target = "c";
    entry = None;
    script_only = ref [];
    in_def = ref false;
    in_deferred = ref false;
    script_def_order = ref [];
    script_stmt_pos = ref (-1);
    script_stmt_rebinds = ref [];
    open_bindings = Hashtbl.create 16;
    clashed_arrays = Hashtbl.create 16;
  }

(* Collects every unit's structs, interfaces, and enums into one table
   keyed by qualified name (`sync.WaitGroup`), in two phases: names
   first — so a signature can name a type declared in any module, in
   any order — then the full infos, whose members' type declarations
   resolve against the whole program. Two modules may declare the same
   short name; the qualified key keeps them apart. *)
let collect_module_aliases (ctx : ctx) (items : Ast.item list) : unit =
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
          } -> (
          match dotted_path init with
          | Some chain -> (
              match normalize_module ctx chain with
              | Some target when List.exists (fun m -> m = target) ctx.modules
                ->
                  ctx.module_aliases :=
                    ((ctx.current, name), target) :: !(ctx.module_aliases)
              | _ -> ())
          | None -> ())
      | _ -> ())
    items

let preregister_types ~(packages : string list list)
    ~(package_deps : (string list * string list) list)
    ~(aliases : (string list * string list) list)
    ~(units : (string list * Ast.item list) list) :
    program_types * Emo_support.Diagnostic.t list =
  let tables =
    {
      pstructs = Hashtbl.create 16;
      pclasses = Hashtbl.create 16;
      pinterfaces = Hashtbl.create 16;
      penums = Hashtbl.create 16;
      pdefs = Hashtbl.create 16;
      pvalues = Hashtbl.create 16;
      pfield_types = Hashtbl.create 16;
      pgroups = Hashtbl.create 16;
    }
  in
  seed_r_enum tables.penums;
  let diagnostics = ref [] in
  let module_paths = List.map fst units in
  let ctx_for path =
    (* This pass keeps resolution diagnostics to itself: a name that
       resolves nowhere (or crosses an internal boundary) re-reports in
       its owning module's own check, which has the full environment. *)
    let c =
      preregister_ctx tables (ref []) ~current:path ~modules:module_paths
        ~packages ~package_deps ~aliases
    in
    let items =
      match List.find_opt (fun (p, _) -> p = path) units with
      | Some (_, items) -> items
      | None -> []
    in
    collect_module_aliases c items;
    c
  in
  List.iter
    (fun (path, items) ->
      List.iter
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_struct c ->
              let q = qualify_path path c.Ast.struct_name in
              (* The seed carries the type parameters already: a signature
                 naming a struct this pass has not filled in yet reads its
                 arity here, so `Stack[Int64]` resolves in any order. *)
              Hashtbl.replace tables.pstructs q
                {
                  cname = q;
                  ctype_params = c.Ast.struct_type_params;
                  cinit_params = None;
                  cmethods = [];
                  cfields = [];
                }
          | Ast.Item_class c ->
              let q = qualify_path path c.Ast.class_name in
              Hashtbl.replace tables.pclasses q
                {
                  cname = q;
                  ctype_params = c.Ast.class_type_params;
                  cinit_params = None;
                  cmethods = [];
                  cfields = [];
                }
          | Ast.Item_interface i ->
              Hashtbl.replace tables.pinterfaces
                (qualify_path path i.Ast.interface_name)
                []
          | Ast.Item_enum e ->
              Hashtbl.replace tables.penums
                (qualify_path path e.Ast.enum_name)
                []
          | _ -> ())
        items)
    units;
  (* Member type declarations resolve against the whole program; a name that
     resolves nowhere re-reports in its owning module's own check, so
     this pass keeps resolution diagnostics to itself. *)
  List.iter
    (fun (path, items) ->
      let ctx = ctx_for path in
      List.iter
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_struct c ->
              Hashtbl.replace tables.pstructs
                (qualify_path path c.Ast.struct_name)
                (struct_info_of ctx c)
          | Ast.Item_class c ->
              Hashtbl.replace tables.pclasses
                (qualify_path path c.Ast.class_name)
                (class_info_of ctx c)
          | Ast.Item_interface i ->
              Hashtbl.replace tables.pinterfaces
                (qualify_path path i.Ast.interface_name)
                (interface_sigs_of ctx i)
          | Ast.Item_enum e ->
              Hashtbl.replace tables.penums
                (qualify_path path e.Ast.enum_name)
                (List.map (fun m -> m.Ast.member_name) e.Ast.enum_members)
          | _ -> ())
        items)
    units;
  (* The program's value signatures beside the type tables: every
     module's defs and foreigns carry their declared FuncType, and every
     top-level const/var carries its initializer's type — so a
     consumer's `lib.make(x)` call checks its arguments and `lib.answer`
     reads as more than Unknown. Initializers are typed in the unit's
     own order with its defs pre-bound (the same shape a module's own
     check uses); the diagnostics land here and are dropped, because the
     module's own check reports the same expressions against its full
     environment. *)
  List.iter
    (fun (path, items) ->
      let ctx = ctx_for path in
      let prebound =
        List.fold_left
          (fun env item ->
            match item.Ast.item_desc with
            | Ast.Item_def d ->
                bind env d.Ast.def_name
                  {
                    vtype = signature_of_def ctx d;
                    is_var = false;
                    depth = 0;
                    span = Emo_support.Span.zero;
                  }
            | Ast.Item_foreign f ->
                bind env f.Ast.foreign_name
                  {
                    vtype =
                      signature_of_def ctx
                        {
                          Ast.def_span = f.Ast.foreign_span;
                          def_name = f.Ast.foreign_name;
                          def_params = f.Ast.foreign_params;
                          def_return = Some f.Ast.foreign_return;
                          def_body = [];
                        };
                    is_var = false;
                    depth = 0;
                    span = Emo_support.Span.zero;
                  }
            | _ -> env)
          (base_env ctx.target) items
      in
      ignore
        (List.fold_left
           (fun env item ->
             match item.Ast.item_desc with
             | Ast.Item_def d ->
                 Hashtbl.replace tables.pdefs (path, d.Ast.def_name)
                   (signature_of_def ctx d);
                 env
             | Ast.Item_foreign f ->
                 Hashtbl.replace tables.pdefs (path, f.Ast.foreign_name)
                   (signature_of_def ctx
                      {
                        Ast.def_span = f.Ast.foreign_span;
                        def_name = f.Ast.foreign_name;
                        def_params = f.Ast.foreign_params;
                        def_return = Some f.Ast.foreign_return;
                        def_body = [];
                      });
                 env
             | Ast.Item_stmt
                 {
                   Ast.stmt_desc =
                     Ast.Binding
                       {
                         mutable_;
                         pattern =
                           { pattern_desc = Ast.Pattern_binding name; _ };
                         init;
                         _;
                       };
                   _;
                 } ->
                 let t = check_expr ctx env init in
                 Hashtbl.replace tables.pvalues (path, name) t;
                 bind env name
                   {
                     vtype = t;
                     is_var = mutable_;
                     depth = 0;
                     span = Emo_support.Span.zero;
                   }
             | Ast.Item_emo_group g ->
                 (* Groups are global at runtime, so the registry is
                    program-wide too: defs from their declarations,
                    consts typed in order with the group's defs visible
                    bare (the members do not leak outward). *)
                 let gdefs =
                   List.map
                     (fun d ->
                       ( d.Ast.def_name,
                         List.map
                           (fun p ->
                             ( p.Ast.param_name,
                               decl_to_type ctx p.Ast.param_type ))
                           d.Ast.def_params,
                         match d.Ast.def_return with
                         | Some r -> decl_to_type ctx r
                         | None -> Void ))
                     g.Ast.group_defs
                 in
                 let scoped =
                   List.fold_left
                     (fun env (n, params, ret) ->
                       bind env n
                         {
                           vtype = FuncType (params, ret);
                           is_var = false;
                           depth = env.depth;
                           span = g.Ast.group_span;
                         })
                     env gdefs
                 in
                 let _, gconsts =
                   List.fold_left
                     (fun (env, acc) (_, name, annotation, init) ->
                       let t =
                         check_annotated ctx env
                           ("`" ^ name ^ "`")
                           annotation init
                       in
                       let env =
                         bind env name
                           {
                             vtype = t;
                             is_var = false;
                             depth = 0;
                             span = Emo_support.Span.zero;
                           }
                       in
                       (env, acc @ [ (name, t) ]))
                     (scoped, []) g.Ast.group_consts
                 in
                 Hashtbl.replace tables.pgroups g.Ast.group_name (gdefs, gconsts);
                 env
             | Ast.Item_struct c ->
                 (* The struct's field types: `init` checks under its own
                    signature with `self` bound, so each `self.<field> = v`
                    records the field's type program-wide (the Assign
                    rule). The diagnostics drop like the initializers' —
                    the struct's own module re-reports them. *)
                 (match c.Ast.struct_init with
                 | Some init ->
                     let q = qualify_path ctx.current c.Ast.struct_name in
                     with_type_params ctx c (fun () ->
                         check_fun_def ctx env
                           ~self:("self", struct_at_own_params c q)
                           init)
                 | None -> ());
                 env
             | Ast.Item_class c ->
                 (match c.Ast.class_init with
                 | Some init ->
                     let q = qualify_path ctx.current c.Ast.class_name in
                     with_class_type_params ctx c (fun () ->
                         check_fun_def ctx env
                           ~self:("self", class_at_own_params c q)
                           init)
                 | None -> ());
                 env
             | _ -> env)
           prebound items))
    units;
  (tables, List.rev !diagnostics)

(* Checks one module's items with the project's module table: unbound names
   that address modules resolve silently, qualified references are recorded.
   Returns the diagnostics and the referenced module paths. *)
(* The backend entry: checking that also hands back the span→type table —
   the completeness data specialization lowers from. *)
(* [program] carries the pre-registered type tables (preregister_types):
   the module's own declarations overwrite its entries, every other
   module's declarations stay resolvable. *)
let check_module_typed ~(modules : string list list)
    ?(packages : string list list = [])
    ?(package_deps : (string list * string list) list = [])
    ?(aliases : (string list * string list) list = []) ~(current : string list)
    ?(program : program_types option) ?(target = "c")
    ?(entry : string list option = None) (items : Ast.item list) :
    Emo_support.Diagnostic.t list
    * string list list
    * (string * Emo_support.Span.t) list
    * (string * int * int, t) Hashtbl.t =
  let ctx =
    {
      file = String.concat "." current;
      structs =
        (match program with
        | Some p -> Hashtbl.copy p.pstructs
        | None -> Hashtbl.create 8);
      classes =
        (match program with
        | Some p -> Hashtbl.copy p.pclasses
        | None -> Hashtbl.create 8);
      interfaces =
        (match program with
        | Some p -> Hashtbl.copy p.pinterfaces
        | None -> Hashtbl.create 8);
      groups = Hashtbl.create 8;
      enums =
        (match program with
        | Some p -> Hashtbl.copy p.penums
        | None -> Hashtbl.create 8);
      funcs = Hashtbl.create 8;
      diagnostics = ref [];
      ret_sink = ref [];
      bare_returns = ref [];
      modules;
      packages;
      package_deps;
      aliases;
      current;
      refs = ref [];
      imports = ref [];
      import_shorts = ref [];
      package_aliases = ref [];
      module_aliases = ref [];
      types = Hashtbl.create 64;
      pdefs =
        (match program with
        | Some p -> Hashtbl.copy p.pdefs
        | None -> Hashtbl.create 0);
      pvalues =
        (match program with
        | Some p -> Hashtbl.copy p.pvalues
        | None -> Hashtbl.create 0);
      field_types =
        (match program with
        | Some p -> Hashtbl.copy p.pfield_types
        | None -> Hashtbl.create 8);
      pgroups =
        (match program with
        | Some p -> Hashtbl.copy p.pgroups
        | None -> Hashtbl.create 0);
      program_checked = Option.is_some program;
      macro_ok = ref false;
      in_raise = ref false;
      type_params = ref [];
      type_arg_notes = ref [];
      macro_names = Hashtbl.create 4;
      target;
      entry;
      script_only = ref [];
      in_def = ref false;
      in_deferred = ref false;
      script_def_order = ref [];
      script_stmt_pos = ref (-1);
      script_stmt_rebinds = ref [];
      open_bindings = Hashtbl.create 16;
      clashed_arrays = Hashtbl.create 16;
    }
  in
  seed_r_enum ctx.enums;
  collect_module_aliases ctx items;
  collect ctx items;
  if List.length !(ctx.diagnostics) = 0 then check_items ctx items;
  ( sort_diagnostics (List.rev !(ctx.diagnostics)),
    List.rev !(ctx.refs),
    List.rev !(ctx.imports),
    ctx.types )

(* The plain entry: same checking, types discarded. The target rides
   through to the typed entry — the interpreter run checks as
   `interpreter` (docs/gc-heap.md), every other caller keeps `c`. *)
let check_module ~(modules : string list list)
    ?(packages : string list list = [])
    ?(package_deps : (string list * string list) list = [])
    ?(aliases : (string list * string list) list = []) ~(current : string list)
    ?(program : program_types option) ?(target = "c")
    ?(entry : string list option = None) (items : Ast.item list) :
    Emo_support.Diagnostic.t list
    * string list list
    * (string * Emo_support.Span.t) list =
  let diagnostics, refs, imports, _types =
    check_module_typed ~modules ~packages ~package_deps ~aliases ~current
      ?program ~target ~entry items
  in
  (diagnostics, refs, imports)

(* The expansion-time gate (docs/macros.md): before a macro body ever
   runs, the macro domain checks — the `#macro` defs' shape and bodies
   (quote holes included), and every application's compile-time arguments
   against the macro's declared leading parameters. The *rest* of the
   module is deliberately not checked here: a macro application may grow
   the declaration surface (a derived method the raw struct does not
   declare), so full checking belongs to the expanded module, not the raw
   one. Application carriers ride as hollow shells — signatures and
   directives intact, bodies emptied — so the argument checks see the
   macro table without re-checking the call sites the expansion will
   rewrite. *)
let is_macro_item (item : Ast.item) : bool =
  List.exists
    (fun d -> d.Ast.directive_desc = Ast.Role_macro)
    item.Ast.directives

let check_macro_domain ~(modules : string list list)
    ?(packages : string list list = [])
    ?(package_deps : (string list * string list) list = [])
    ?(aliases : (string list * string list) list = [])
    ?(extra_macros : ((string list * string) * Ast.fun_def) list = [])
    ~(current : string list) (items : Ast.item list) :
    Emo_support.Diagnostic.t list =
  let hollow item =
    match item.Ast.item_desc with
    | Ast.Item_def d when is_macro_item item -> Some item
    | Ast.Item_def d ->
        Some
          {
            item with
            Ast.item_desc =
              Ast.Item_def { d with Ast.def_body = []; Ast.def_return = None };
          }
    | Ast.Item_struct c ->
        Some
          {
            item with
            Ast.item_desc =
              Ast.Item_struct
                {
                  c with
                  Ast.struct_init = None;
                  Ast.struct_methods = [];
                  Ast.struct_fields = [];
                };
          }
    | Ast.Item_class c ->
        Some
          {
            item with
            Ast.item_desc =
              Ast.Item_class
                {
                  c with
                  Ast.class_init = None;
                  Ast.class_methods = [];
                  Ast.class_fields = [];
                };
          }
    | _ -> None
  in
  let domain = List.filter_map hollow items in
  (* the cross-module table rides beside the module's own macros: each
     outside macro enters the domain as a pseudo def keyed by the dotted
     spelling the application wrote (`pricing.trace`), carrying the real
     signature and a `Role_macro` directive — the window that lets its
     `Syntax` parameter resolve — and a body that returns the `Syntax`
     name itself, so the hollow-check rules stay satisfied. The argument
     checks then see the outside macro exactly like a local one. *)
  let pseudo (mpath, mname) macro =
    let dotted = String.concat "." (mpath @ [ mname ]) in
    let syntax_ident =
      { Ast.span = macro.Ast.def_span; desc = Ast.Ident "Syntax" }
    in
    {
      Ast.item_span = macro.Ast.def_span;
      item_desc =
        Ast.Item_def
          {
            Ast.def_span = macro.Ast.def_span;
            def_name = dotted;
            def_params = macro.Ast.def_params;
            def_return = macro.Ast.def_return;
            def_body =
              [
                {
                  Ast.stmt_span = macro.Ast.def_span;
                  stmt_desc = Ast.Return (Some syntax_ident);
                };
              ];
          };
      directives =
        [
          {
            Ast.directive_span = macro.Ast.def_span;
            directive_desc = Ast.Role_macro;
          };
        ];
    }
  in
  let in_scope = visible_macros ~packages ~package_deps ~current extra_macros in
  let in_scope_key (mpath, mname) =
    List.exists (fun ((pm, pmn), _) -> pm = mpath && pmn = mname) in_scope
  in
  let hidden_macros =
    List.filter
      (fun ((mpath, mname), _) -> not (in_scope_key (mpath, mname)))
      extra_macros
  in
  let domain =
    domain @ List.map (fun (key, macro) -> pseudo key macro) in_scope
  in
  let diagnostics, _, _ =
    check_module ~modules ~packages ~package_deps ~aliases ~current domain
  in
  (* An application whose dotted module path names a macro outside the
     package visibility rule (E5008): the module exists in the program's
     macro table, but the current package neither owns it nor declares its
     package in deps. The macro is left out of [domain], so the ordinary
     arity checks do not run against a forbidden macro. *)
  let current_pkg = package_of_path ~packages current in
  let label =
    match current_pkg with
    | [] -> "the project"
    | pkg -> Printf.sprintf "the package `%s`" (String.concat "." pkg)
  in
  let hidden_diagnostics =
    List.concat_map
      (fun item ->
        List.filter_map
          (fun directive ->
            match directive.Ast.directive_desc with
            | Ast.Role_macro -> None
            | Ast.Apply_macro (name, _) ->
                let dotted = String.split_on_char '.' name in
                if List.length dotted < 2 then None
                else
                  let mpath = List.rev (List.tl (List.rev dotted)) in
                  let mname = List.nth dotted (List.length dotted - 1) in
                  let hidden =
                    List.exists
                      (fun ((pm, pmn), _) -> pm = mpath && pmn = mname)
                      hidden_macros
                  in
                  if not hidden then None
                  else
                    let dep = List.hd mpath in
                    Some
                      {
                        Emo_support.Diagnostic.severity = Error;
                        code = Some "E5008";
                        message =
                          Printf.sprintf "%s does not declare `%s` in its deps"
                            label dep;
                        span = directive.Ast.directive_span;
                        hint = None;
                      })
          item.Ast.directives)
      items
  in
  diagnostics @ hidden_diagnostics

(* Checks pre-parsed items without module context. Every diagnostic found,
   sorted by position. *)
(* Checks pre-parsed items without module context. Every diagnostic found,
   sorted by position. *)
let check_parsed (items : Ast.item list) : Emo_support.Diagnostic.t list =
  let diagnostics, _refs, _imports =
    check_module ~modules:[] ~current:[] items
  in
  diagnostics

let check_source ~file ~(source : string) : Emo_support.Diagnostic.t list =
  let ctx, items = analyze ~file ~source in
  (* A lone-file check has no module graph: each import's short name
     stands for the module it names, so a use of the name reads as a
     module reference — its members stay Unknown, the gradual rule —
     instead of "not defined". *)
  ctx.modules <-
    List.filter_map
      (fun item ->
        match item.Ast.item_desc with
        | Ast.Item_import name -> Some [ import_short name ]
        | _ -> None)
      items;
  if List.length !(ctx.diagnostics) = 0 then check_items ctx items;
  let diagnostics = List.rev !(ctx.diagnostics) in
  List.sort
    (fun a b ->
      let open Emo_support.Diagnostic in
      let open Emo_support.Span in
      compare
        (a.span.line, a.span.col, a.span.start)
        (b.span.line, b.span.col, b.span.start))
    diagnostics
