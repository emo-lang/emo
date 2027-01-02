(* Completion items: keywords, built-in types and functions, the module
   names a bare word can start a path with, declarations from the open
   buffer and the project index, members after a dot, and package names
   inside an `import "..."`. *)

module Ix = Lsp_index
module Resolve = Lsp_resolve

type item = {
  label : string;
  kind : int;
  detail : string;
  insert_text : string;
  documentation : string option;
  sort_text : string;
}

let make ?(documentation = None) ?(insert_text = "") ~label ~kind ~detail
    ?(sort_text = "") () =
  {
    label;
    kind;
    detail;
    insert_text = (if insert_text = "" then label else insert_text);
    documentation;
    sort_text;
  }

let keyword_items : item list =
  let kw label detail =
    make ~label ~kind:14 (* Keyword = 14 in the LSP CompletionItemKind *)
      ~detail ~sort_text:("0" ^ label) ()
  in
  [
    kw "def" "declare a function or method";
    kw "const" "immutable binding";
    kw "var" "mutable, block-scoped binding";
    kw "struct" "declare a struct";
    kw "class" "declare a mutable reference object";
    kw "interface" "declare a structural interface";
    kw "enum" "declare an enum";
    kw "emo" "declare a function group";
    kw "if" "conditional statement";
    kw "else" "else branch";
    kw "for" "three-clause loop";
    kw "while" "condition-only loop";
    kw "break" "leave the nearest loop";
    kw "continue" "skip to the next iteration";
    kw "case" "pattern match";
    kw "default" "case fallback branch";
    kw "when" "branch guard";
    kw "then" "branch body";
    kw "receive" "receive a process message";
    kw "return" "return from a function";
    kw "raise" "raise an exception";
    kw "self" "the current instance";
    kw "do" "start a process";
    kw "import" "bring a package into scope";
    kw "true" "boolean literal";
    kw "false" "boolean literal";
    make ~label:"foreign" ~kind:12
      ~detail:"foreign def name(params) Ret = \"symbol\""
      ~insert_text:"foreign def name(args) Ret = \"symbol\""
      ~sort_text:"0foreign" ();
  ]

let sugar_items : item list =
  let sugar label detail =
    make ~label ~kind:14 ~detail ~sort_text:("0" ^ label) ()
  in
  [
    sugar ":chain" "success-chain sugar — `:chain { ... } then { ... }`";
    sugar ":field" "field sugar — `:field name Type`, in a struct or class body";
    sugar ":foreach" "element-loop sugar — `:foreach item in items { ... }`";
    sugar ":raise" "raise sugar — `:raise \"message\"`";
    sugar ":when" "single-step success sugar — `:when expr { ... }`";
  ]

(* The `Syntax` blurb, shared by the completion list and the hover
   fallback below. *)
let syntax_type_detail : string =
  "the compile-time syntax tree — a macro's parameters and quotes"

let builtin_type_items : item list =
  let ty name detail =
    make ~label:name ~kind:22 (* Struct *) ~detail ~sort_text:("1" ^ name) ()
  in
  [
    ty "Int64" "64-bit integer";
    ty "Float64" "floating-point number";
    ty "Bool" "true or false";
    ty "Char" "a single character";
    ty "String" "UTF-8 text";
    ty "Pid" "a process id";
    ty "Void" "no value";
    ty "Any" "the top type — any value, narrowed with `is`";
    ty "Block" "a callback — a block parameter or def value";
    ty "Array" "Array[T] — fixed-length, immutable";
    ty "Box" "Box[T] — a mutable cell";
    ty "List" "List[T] — a mutable double-ended queue";
    ty "ArrayBuilder"
      "ArrayBuilder[T] — a mutable buffer that grows into an Array[T]";
    ty "Bytes" "Bytes — a fixed-size mutable byte buffer";
    ty "Byte" "a single byte";
    ty "Atomic" "Atomic[T] — a cell read and written atomically";
    ty "TcpConn" "a TCP connection";
    ty "TcpListener" "a TCP listener";
    ty "UdpSocket" "a UDP socket";
    ty "Exception" "the base exception struct";
    ty "R" "the built-in result enum — (R.ok, value) beside (R.error, reason)";
    ty "P" "the built-in presence enum — P.none for an optional class reference";
    ty "Syntax" syntax_type_detail;
  ]

let builtin_function_items : item list =
  let fn label detail =
    make ~label ~kind:3 (* Function *) ~detail ~sort_text:("1" ^ label) ()
  in
  [
    fn "println" "println(value) — write one line";
    fn "printf" "printf(format String, data Array) — C-style formatting";
    fn "self_pid" "self_pid() -> Pid";
    fn "halt" "halt() — stop the current process";
    fn "fence" "fence() — a full memory barrier";
    fn "expect_equal" "expect_equal(expected, actual) — a test assertion";
    fn "expect_true" "expect_true(value) — a test assertion";
    fn "expect_false" "expect_false(value) — a test assertion";
    fn "expect_fail" "expect_fail(message String) — a test assertion";
  ]

let symbol_item (s : Ix.symbol) : item =
  let kind = s.Ix.kind in
  (* For enum members the label is `Color.red`; insert the member alone. *)
  let label =
    match s.Ix.container with
    | Some c when kind = Ix.Kind.enum_member ->
        let prefix = c ^ "." in
        if Lsp_util.starts_with ~prefix s.Ix.name then
          String.sub s.Ix.name (String.length prefix)
            (String.length s.Ix.name - String.length prefix)
        else s.Ix.name
    | _ -> s.Ix.name
  in
  make ~label ~kind ~detail:s.Ix.detail
    ~documentation:(Some (Printf.sprintf "```emo\n%s\n```" s.Ix.detail))
    ~sort_text:("2" ^ s.Ix.name) ()

(* The compile-time surface of `Syntax` — the readers, constructors, and
   statement wrappers a macro body builds its splice from, the same list
   docs/macros.md documents and the evaluator implements. `Syntax` is
   the checker's reserved type, not a declaration any index carries, so
   member completion after `Syntax.` answers from this table. *)
let syntax_member_items : item list =
  let m label detail =
    make ~label ~kind:3 (* Function *) ~detail ~sort_text:("1" ^ label) ()
  in
  [
    m "name" "name(f) -> String — the def's name";
    m "params" "params(f) -> Array[Syntax] — the parameter trees";
    m "param_name" "param_name(p) -> String — a parameter's name";
    m "result" "result(f) -> Syntax — the result type tree";
    m "fields"
      "fields(cls) -> Array[Syntax] — the struct or class's field trees";
    m "field_name" "field_name(fld) -> String — a field's name";
    m "rename" "rename(f, new_name) -> Syntax — the def tree, renamed";
    m "new_def" "new_def(name, params, result, body) -> Syntax — a new def";
    m "new_param" "new_param(name, ty) -> Syntax — a new parameter tree";
    m "seq" "seq(a, b) -> Syntax — a sequence of trees";
    m "ident" "ident(s) -> Syntax — an identifier expression";
    m "named_type" "named_type(s) -> Syntax — a named type tree";
    m "lit_string" "lit_string(s) -> Syntax — a string literal";
    m "interp" "interp(parts) -> Syntax — an interpolated string";
    m "lit_int" "lit_int(n) -> Syntax — an integer literal";
    m "lit_bool" "lit_bool(b) -> Syntax — a boolean literal";
    m "lit_float" "lit_float(f) -> Syntax — a float literal";
    m "call" "call(f, args) -> Syntax — a call expression";
    m "call_stmt" "call_stmt(f, args) -> Syntax — a call statement";
    m "expr_stmt" "expr_stmt(e) -> Syntax — an expression statement";
    m "const_stmt" "const_stmt(name, e) -> Syntax — a const statement";
    m "return_stmt" "return_stmt(e) -> Syntax — a return statement";
    m "gensym" "gensym(base) -> String — a fresh, collision-free name";
    m "empty_map" "empty_map() -> Syntax — an empty Map literal";
    m "const_item" "const_item(name, e) -> Syntax — a top-level const item";
    m "self_expr" "self_expr() -> Syntax — the self expression";
    m "member" "member(obj, name) -> Syntax — a member read";
    m "with_methods"
      "with_methods(cls, methods) -> Syntax — the struct or class tree, \
       methods attached";
    m "bin_and" "bin_and(a, b) -> Syntax — a && expression";
    m "bin_eq" "bin_eq(a, b) -> Syntax — an == expression";
  ]

let syntax_member_detail (label : string) : string option =
  List.find_map
    (fun (i : item) -> if i.label = label then Some i.detail else None)
    syntax_member_items

let is_word_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_'

(* The hover for the reserved surface: a cursor over `Syntax` itself
   answers the type's blurb, a cursor over `Syntax.member` the member's
   signature — `None` for any other word, which leaves the index-based
   hover in charge. *)
let syntax_hover_at (text : string) (offset : int) : string option =
  let n = String.length text in
  let left = ref (min offset n) in
  while !left > 0 && is_word_char text.[!left - 1] do
    decr left
  done;
  let word_start = !left in
  let right = ref (min offset n) in
  while !right < n && is_word_char text.[!right] do
    incr right
  done;
  if word_start = !right then None
  else
    let word = String.sub text word_start (!right - word_start) in
    if word = "Syntax" then
      Some
        (Printf.sprintf
           "```emo\n\
            Syntax\n\
            ```\n\n\
            %s — the compile-time macro surface (docs/macros.md)"
           syntax_type_detail)
    else if
      word_start >= 7
      && text.[word_start - 1] = '.'
      && String.sub text (word_start - 7) 6 = "Syntax"
      && (word_start = 7 || not (is_word_char text.[word_start - 8]))
    then
      match syntax_member_detail word with
      | None -> None
      | Some detail ->
          Some
            (Printf.sprintf
               "```emo\n\
                Syntax.%s\n\
                ```\n\n\
                the compile-time macro surface (docs/macros.md)"
               detail)
    else None

(* ---- The language's method surface ---------------------------------- *)

(* The methods the checker answers on its own types — signatures as the
   checker's member dispatch types them, parameter names as the docs
   spell them; `T`, `K`, `V` stand for a type's element, key, and value.
   No declaration any index carries, so member completion and hover
   after a builtin receiver answer from this table. *)
let builtin_type_members : (string * (string * string) list) list =
  let m name detail = (name, detail) in
  [
    ( "String",
      [
        m "length" "def length() Int64";
        m "chars" "def chars() Array[Char]";
        m "substring" "def substring(start Int64, length Int64) String";
        m "split" "def split(sep String) Array[String]";
        m "trim" "def trim() String";
        m "lower" "def lower() String";
        m "upper" "def upper() String";
        m "index_of" "def index_of(needle String) Int64";
        m "starts_with?" "def starts_with?(prefix String) Bool";
        m "ends_with?" "def ends_with?(suffix String) Bool";
        m "contains?" "def contains?(str String) Bool";
        m "replace" "def replace(needle String, replacement String) String";
        m "to_int64" "def to_int64() Int64";
        m "to_float64" "def to_float64() Float64";
        m "to_bytes" "def to_bytes() Bytes";
      ] );
    ( "Int64",
      [
        m "to_byte" "def to_byte() Byte";
        m "to_float64" "def to_float64() Float64";
      ] );
    ("Byte", [ m "to_int64" "def to_int64() Int64" ]);
    ( "Float64",
      [
        m "sqrt" "def sqrt() Float64";
        m "floor" "def floor() Float64";
        m "ceil" "def ceil() Float64";
        m "trunc" "def trunc() Float64";
        m "to_bits" "def to_bits() Int64";
        m "to_int64" "def to_int64() Int64";
      ] );
    ("Bool", []);
    ("Char", [ m "to_int64" "def to_int64() Int64" ]);
    ( "Array",
      [
        m "append" "def append(value T) Array[T]";
        m "sort" "def sort() Array[T]";
        m "map" "def map(f Block) Array[U]";
        m "select" "def select(f Block) Array[T]";
        m "reduce" "def reduce(initial U, f Block) U";
        m "join" "def join(sep String) String";
        m "length" "def length() Int64";
      ] );
    ( "List",
      [
        m "push_front" "def push_front(x T) List[T]";
        m "push_back" "def push_back(x T) List[T]";
        m "pop_front" "def pop_front() T";
        m "pop_back" "def pop_back() T";
        m "to_array" "def to_array() Array[T]";
        m "length" "def length() Int64";
      ] );
    ( "ArrayBuilder",
      [
        m "push" "def push(v T) ArrayBuilder[T]";
        m "length" "def length() Int64";
        m "get" "def get(i Int64) T";
        m "to_array" "def to_array() Array[T]";
      ] );
    ( "Map",
      [
        m "get" "def get(key K) V";
        m "set" "def set(key K, value V) Map[K, V]";
        m "has" "def has(key K) Bool";
        m "remove" "def remove(key K) Map[K, V]";
        m "length" "def length() Int64";
        m "keys" "def keys() Array[K]";
        m "values" "def values() Array[V]";
      ] );
    ("Box", [ m "read" "def read() T"; m "replace" "def replace(v T) T" ]);
    ( "Atomic",
      [
        m "load" "def load() T";
        m "store" "def store(v T) Void";
        m "exchange" "def exchange(v T) T";
        m "compare_exchange" "def compare_exchange(expected T, new T) (Bool, T)";
        m "fetch_add" "def fetch_add(v Int64) T";
        m "fetch_sub" "def fetch_sub(v Int64) T";
        m "fetch_and" "def fetch_and(v T) T";
        m "fetch_or" "def fetch_or(v T) T";
        m "fetch_xor" "def fetch_xor(v T) T";
      ] );
    ( "Bytes",
      [
        m "length" "def length() Int64";
        m "get" "def get(i Int64) Int64";
        m "set" "def set(i Int64, v Int64) Int64";
        m "get_u16_le" "def get_u16_le(i Int64) Int64";
        m "get_u32_le" "def get_u32_le(i Int64) Int64";
        m "get_u64_le" "def get_u64_le(i Int64) Int64";
        m "set_u16_le" "def set_u16_le(i Int64, v Int64) Int64";
        m "set_u32_le" "def set_u32_le(i Int64, v Int64) Int64";
        m "set_u64_le" "def set_u64_le(i Int64, v Int64) Int64";
        m "to_hex" "def to_hex() String";
      ] );
    ("Pid", []);
    ( "TcpConn",
      [
        m "read_line" "def read_line() (R, String)";
        m "read_exactly" "def read_exactly(n Int64) (R, String)";
        m "read_all" "def read_all() (R, String)";
        m "write" "def write(data String) (R, TcpConn)";
        m "close" "def close() (R, TcpConn)";
        m "set_timeout" "def set_timeout(seconds Float64) TcpConn";
      ] );
    ( "TcpListener",
      [
        m "accept" "def accept() (R, TcpConn)";
        m "port" "def port() Int64";
        m "close" "def close() (R, TcpListener)";
        m "set_timeout" "def set_timeout(seconds Float64) TcpListener";
      ] );
    ( "UdpSocket",
      [
        m "send_to"
          "def send_to(host String, port Int64, data String) (R, UdpSocket)";
        m "recv_from" "def recv_from() (R, (String, String, Int64))";
        m "port" "def port() Int64";
        m "close" "def close() (R, UdpSocket)";
        m "set_timeout" "def set_timeout(seconds Float64) UdpSocket";
      ] );
  ]

let builtin_member_detail (type_name : string) (method_name : string) :
    string option =
  match List.assoc_opt type_name builtin_type_members with
  | None -> None
  | Some members -> List.assoc_opt method_name members

let is_builtin_type (name : string) : bool =
  List.exists (fun (i : item) -> i.label = name) builtin_type_items

let builtin_function_detail (name : string) : string option =
  List.find_map
    (fun (i : item) -> if i.label = name then Some i.detail else None)
    builtin_function_items

let builtin_type_detail (name : string) : string option =
  List.find_map
    (fun (i : item) -> if i.label = name then Some i.detail else None)
    builtin_type_items

let builtin_type_member_items (type_name : string) : item list =
  match List.assoc_opt type_name builtin_type_members with
  | None -> []
  | Some members ->
      List.map
        (fun (name, detail) ->
          make ~label:name ~kind:3 (* Function *)
            ~detail ~sort_text:("1" ^ name) ())
        members

(* An index-shaped symbol for a builtin member — `s.substring` with
   `s: String`, or `Bytes.get_u32_le` spelled against the type — so the
   hover pipeline answers it like any declaration. *)
let builtin_member_symbol ~(items : Emo_ast.item list) ~(text : string)
    ~(offset : int) (recv : string) (method_name : string) : Ix.symbol option =
  let type_name =
    match Resolve.builtin_receiver_type items text offset [ recv ] with
    | Some t -> Some t
    | None -> if is_builtin_type recv then Some recv else None
  in
  Option.bind type_name (fun t ->
      Option.map
        (fun detail -> (t, detail))
        (builtin_member_detail t method_name))
  |> Option.map (fun (t, detail) ->
      Ix.mk ~name:method_name ~kind:Ix.Kind.function_ ~detail ~file:""
        ~span:(Emo_support.Span.make ~file:"" ~line:1 ~col:1 ~start:0 ~stop:0)
        ~container:(Some t) ~module_path:[] ~local:false)

(* The hover for the language's own surface, consulted when the index
   came up empty: a bare builtin function (`println`), a bare capability
   type (`Bytes`), a builtin member spelled against the type
   (`Bytes.get_u32_le`) or against a value of builtin type
   (`s.substring`). *)
let builtin_hover_at ~(items : Emo_ast.item list) (text : string) (offset : int)
    : string option =
  match Resolve.identifier_at text offset with
  | None -> None
  | Some (word, _, _) -> (
      match String.split_on_char '.' word with
      | [ single ] -> (
          match builtin_function_detail single with
          | Some detail -> Some (Printf.sprintf "```emo\n%s\n```" detail)
          | None -> (
              match builtin_type_detail single with
              | Some blurb ->
                  Some (Printf.sprintf "```emo\n%s\n```\n\n%s" single blurb)
              | None -> None))
      | [ recv; method_name ] -> (
          match builtin_member_symbol ~items ~text ~offset recv method_name with
          | Some s ->
              Some
                (Printf.sprintf
                   "```emo\n\
                    %s\n\
                    ```\n\n\
                    a method of the language's own surface on %s values"
                   s.Ix.detail
                   (Option.value ~default:"builtin" s.Ix.container))
          | None -> None)
      | _ -> None)

(* The hover for a struct's type parameter: the word under the cursor names
   one, and the cursor stands inside the struct that declares it — the one
   place the name means the parameter. It shows the struct's own line, so
   the hover reads as the declaration does. *)
let type_param_hover_at ~(items : Emo_ast.item list) ~(text : string)
    ~(offset : int) : string option =
  match Resolve.identifier_at text offset with
  | None -> None
  | Some (word, _, _) -> (
      let declares (item : Emo_ast.item) =
        match item.Emo_ast.item_desc with
        | Emo_ast.Item_struct c ->
            let span = c.Emo_ast.struct_span in
            span.Emo_support.Span.start <= offset
            && offset <= span.Emo_support.Span.stop
            && List.mem word c.Emo_ast.struct_type_params
        | Emo_ast.Item_class c ->
            let span = c.Emo_ast.class_span in
            span.Emo_support.Span.start <= offset
            && offset <= span.Emo_support.Span.stop
            && List.mem word c.Emo_ast.class_type_params
        | _ -> false
      in
      match List.find_opt declares items with
      | Some item -> (
          match item.Emo_ast.item_desc with
          | Emo_ast.Item_struct c ->
              Some
                (Printf.sprintf
                   "```emo\n\
                    %s\n\
                    ```\n\n\
                    `%s` is a type parameter of `%s`: the type an instance \
                    names, usable in this struct's signatures and bodies"
                   (Ix.struct_signature c) word c.Emo_ast.struct_name)
          | Emo_ast.Item_class c ->
              Some
                (Printf.sprintf
                   "```emo\n\
                    %s\n\
                    ```\n\n\
                    `%s` is a type parameter of `%s`: the type an instance \
                    names, usable in this class's signatures and bodies"
                   (Ix.class_signature c) word c.Emo_ast.class_name)
          | _ -> None)
      | None -> None)

(* ---- Registry packages ---------------------------------------------- *)

let is_version_dir name =
  match Emo_pkg.Version.parse name with Ok _ -> true | Error _ -> false

(* Package names published at a filesystem registry endpoint. Handles both
   flat (`http`) and scoped (`acme/json_tools`) layouts. An HTTP(S) endpoint
   contributes nothing: completion must never block on the network — the
   editor falls back to what the local tree and lockfile already name. *)
let registry_packages (endpoint : string) : string list =
  if
    String.starts_with ~prefix:"http://" endpoint
    || String.starts_with ~prefix:"https://" endpoint
  then []
  else begin
    let out = ref [] in
    let rec walk rel dir depth =
      if depth > 4 then ()
      else
        let entries = Lsp_util.readdir dir in
        if List.exists is_version_dir entries then
          out := String.concat "/" rel :: !out
        else
          List.iter
            (fun entry ->
              let path = Filename.concat dir entry in
              if Lsp_util.is_directory path then
                walk (rel @ [ entry ]) path (depth + 1))
            entries
    in
    walk [] endpoint 0;
    List.sort_uniq String.compare !out
  end

let package_items (endpoint : string) : item list =
  let latest name =
    let dir = Filename.concat endpoint name in
    match
      Lsp_util.readdir dir
      |> List.filter_map (fun e ->
          match Emo_pkg.Version.parse e with Ok v -> Some v | Error _ -> None)
      |> List.sort Emo_pkg.Version.compare
      |> List.rev
    with
    | v :: _ -> Some (Emo_pkg.Version.to_string v)
    | [] -> None
  in
  List.map
    (fun name ->
      let detail =
        match latest name with
        | Some v -> Printf.sprintf "package %s@%s" name v
        | None -> "package " ^ name
      in
      make ~label:name ~kind:9 (* Module *)
        ~detail ~insert_text:name ~sort_text:("0" ^ name) ())
    (registry_packages endpoint)

(* The packages of the standard library bundled in the compiler binary,
   each with its newest version — what an import string offers when no
   filesystem registry is configured, the names a build resolves with
   nothing beside it. *)
let stdlib_package_items () : item list =
  List.map
    (fun name ->
      let detail =
        match
          List.rev (Emo_pkg.Registry.versions Emo_pkg.Registry.Embedded ~name)
        with
        | v :: _ ->
            Printf.sprintf "package %s@%s" name (Emo_pkg.Version.to_string v)
        | [] -> "package " ^ name
      in
      make ~label:name ~kind:9 (* Module *)
        ~detail ~insert_text:name ~sort_text:("0" ^ name) ())
    (Emo_pkg.Registry.embedded_names ())

(* ---- Context detection ---------------------------------------------- *)

(* True when [offset] sits inside the string of an `import "..."`. *)
let in_import_string (text : string) (offset : int) : bool =
  let line_start =
    let rec back i =
      if i <= 0 then 0 else if text.[i - 1] = '\n' then i else back (i - 1)
    in
    back (min offset (String.length text))
  in
  let prefix = String.sub text line_start (offset - line_start) in
  let trimmed = String.trim prefix in
  Lsp_util.starts_with ~prefix:"import" trimmed && String.contains trimmed '"'

(* ---- Module names ---------------------------------------------------- *)

(* The names a bare word can start a module path with. Neither is a
   declaration the symbol index files, so the declaration list misses
   both: the short name each `import` in the buffer binds — `time` for
   `import "time"`, `json_tools` for `import "acme/json_tools"` — and the
   root of every module path beside the buffer in its own package, which
   the language addresses directly with no import. The buffer's own module
   stays out, and so does an import the checker refuses for binding the
   keyword's own name (E4025). *)
let module_items ~(ix : Ix.t) ~(file : string) (items : Emo_ast.item list) :
    item list =
  let by_label a b = String.compare a.label b.label in
  let module_ label detail =
    make ~label ~kind:9 (* Module *) ~detail ~sort_text:("1" ^ label) ()
  in
  let imports =
    List.sort_uniq by_label
      (List.filter_map
         (fun (item : Emo_ast.item) ->
           match item.Emo_ast.item_desc with
           | Emo_ast.Item_import name ->
               let short = Emo_pkg.short_name name in
               if short = "emo" then None
               else Some (module_ short (Printf.sprintf "import \"%s\"" name))
           | _ -> None)
         items)
  in
  let file = Lsp_util.normalize_path file in
  let beside (_, mfile) = Lsp_util.normalize_path mfile <> file in
  let own = List.filter beside (Ix.own_modules ix) in
  let roots =
    List.sort_uniq String.compare
      (List.filter_map
         (fun (path, _) ->
           match path with root :: _ -> Some root | [] -> None)
         own)
  in
  imports
  @ List.map
      (fun root ->
        module_ root
          (if List.mem_assoc [ root ] own then "module " ^ root
           else "modules under " ^ root))
      roots

(* The declarations a bare word can name in the open buffer: what the
   buffer itself declares comes first — a file outside any project has no
   index to answer from, and a declaration still unsaved completes before
   it reaches disk — then what the on-disk index holds for the same file
   that no buffer declaration shadows, the way a container's members
   merge. *)
let declarations_in_scope ~(ix : Ix.t) ~(file : string)
    (items : Emo_ast.item list) : Ix.symbol list =
  let current = Resolve.current_symbols ~file items in
  current
  @ List.filter
      (fun (s : Ix.symbol) ->
        not
          (List.exists
             (fun (c : Ix.symbol) ->
               c.Ix.name = s.Ix.name && c.Ix.container = s.Ix.container)
             current))
      (Ix.symbols_in_file ix file)

(* ---- Public entry points -------------------------------------------- *)

(* The words the open buffer already spells — what Vim's own keyword
   completion (i_CTRL-N) answers with — offered beside the declarations
   for a bare word. A name can sit in the buffer without any declaration
   in scope carrying it: `gr` under a `src.lib.greet(...)` line should
   reach `greet`. Words the other sources already offer are skipped, so
   each label sits in the menu once, and so is the token the cursor is
   still spelling; an all-digit run is a number literal, not a name. *)
let buffer_word_items (text : string) (offset : int) (taken : string list) :
    item list =
  let n = String.length text in
  let offset = min (max offset 0) n in
  let words = Hashtbl.create 32 in
  let add start stop =
    if stop > start && not (start <= offset && offset <= stop) then
      let word = String.sub text start (stop - start) in
      if String.exists (fun c -> not (c >= '0' && c <= '9')) word then
        Hashtbl.replace words word ()
  in
  let start = ref 0 in
  for i = 0 to n do
    if i = n || not (Resolve.is_ident_char text.[i]) then begin
      add !start i;
      start := i + 1
    end
  done;
  Hashtbl.to_seq_keys words |> List.of_seq
  |> List.filter (fun word -> not (List.mem word taken))
  |> List.sort String.compare
  |> List.map (fun word ->
      make ~label:word ~kind:1 (* Text *)
        ~detail:"a word already spelled in the open buffer"
        ~sort_text:("3" ^ word) ())

let global_items ~(ix : Ix.t) ~(file : string) (items : Emo_ast.item list) :
    item list =
  keyword_items @ builtin_type_items @ builtin_function_items
  @ module_items ~ix ~file items
  @ List.map symbol_item (declarations_in_scope ~ix ~file items)

(* The `internal` rule as the checker spells it (E5001): a module under an
   `internal` subtree is reachable only from a module inside the subtree
   that owns it. *)
let internal_hidden ~(current : string list) (path : string list) : bool =
  let rec owner before = function
    | "internal" :: _ -> Some (List.rev before)
    | seg :: rest -> owner (seg :: before) rest
    | [] -> None
  in
  match owner [] path with
  | None -> false
  | Some root ->
      not
        (List.length current >= List.length root
        && List.for_all2 String.equal root
             (List.take (List.length root) current))

(* One dot below a module-path prefix that names no module itself: the
   next segments of the module paths that continue past it — `src.` with
   `src/lib.emo` beside the buffer answers `lib` — each as a module. A
   segment opening an `internal` subtree the buffer's own module cannot
   reach stays out (E5001). *)
let module_segment_items ~(ix : Ix.t) ~(file : string) (segments : string list)
    : item list =
  let current = Ix.module_path_of_file ix file in
  Ix.module_children ix segments
  |> List.filter (fun child ->
      not (internal_hidden ~current (segments @ [ child ])))
  |> List.map (fun child ->
      make ~label:child ~kind:9 (* Module *)
        ~detail:("module " ^ String.concat "." (segments @ [ child ]))
        ~sort_text:("1" ^ child) ())

let member_items (ix : Ix.t) (items : Emo_ast.item list) (text : string)
    (file : string) (offset : int) (segments : string list) : item list =
  (* The reserved surfaces answer from their tables: `Syntax.` from the
     macro surface, a builtin type name from the language's method
     surface — neither carries declarations any index has. *)
  if segments = [ "Syntax" ] then syntax_member_items
  else if
    match segments with [ single ] -> is_builtin_type single | _ -> false
  then builtin_type_member_items (List.hd segments)
  else
    let members = Resolve.resolve_receiver ix items file offset segments in
    let container = Resolve.resolve_container ix items ~file offset segments in
    let new_item =
      match container with
      | Some s when s.Ix.kind = Ix.Kind.struct_ || s.Ix.kind = Ix.Kind.class_ ->
          [
            make ~label:"new" ~kind:Ix.Kind.constructor
              ~detail:("new " ^ s.Ix.name) ~insert_text:"new()"
              ~sort_text:"0new" ();
          ]
      | _ -> []
    in
    let declarations =
      List.map symbol_item
        (List.filter
           (fun (s : Ix.symbol) -> s.Ix.kind <> Ix.Kind.constructor)
           members)
    in
    (* A module file that is also a module directory answers both fronts
       at one dot: its own declarations plus the child modules next to it
       under the same prefix. The children rank before the declarations
       (sortText module 1, symbol 2), after any `new`; a pure directory
       prefix still falls through to the segment fallback below. *)
    let children =
      match Ix.module_file ix segments with
      | Some _ -> module_segment_items ~ix ~file segments
      | None -> []
    in
    if new_item <> [] || declarations <> [] || children <> [] then
      new_item @ children @ declarations
    else
      (* No declaration answers the receiver: complete from the language's
         method surface when its type names a builtin, else from the
         module paths that continue past it. *)
      match Resolve.builtin_receiver_type items text offset segments with
      | Some t -> builtin_type_member_items t
      | None -> module_segment_items ~ix ~file segments

let resolution_items (ix : Ix.t) (file : string)
    (r : Resolve.receiver_resolution) : item list =
  let new_item =
    match r with
    | Resolve.Container_members (_, Some s)
      when s.Ix.kind = Ix.Kind.struct_ || s.Ix.kind = Ix.Kind.class_ ->
        [
          make ~label:"new" ~kind:Ix.Kind.constructor
            ~detail:("new " ^ s.Ix.name) ~insert_text:"new()" ~sort_text:"0new"
            ();
        ]
    | _ -> []
  in
  let decls =
    match r with
    | Resolve.Container_members (ms, _) | Resolve.Module_members (ms, _) -> ms
    | Resolve.Named_type_members _ -> []
  in
  let indexed =
    new_item
    @ List.map symbol_item
        (List.filter
           (fun (s : Ix.symbol) -> s.Ix.kind <> Ix.Kind.constructor)
           decls)
  in
  match r with
  | Resolve.Container_members _ -> if indexed <> [] then indexed else []
  | Resolve.Module_members (_, mp) ->
      if indexed <> [] then indexed else module_segment_items ~ix ~file mp
  | Resolve.Named_type_members t ->
      let b = builtin_type_member_items t in
      if b <> [] then b else module_segment_items ~ix ~file [ t ]

let sugar_colon_start (text : string) (offset : int) : int option =
  let n = String.length text in
  let i = ref (min offset n) in
  while !i > 0 && is_word_char text.[!i - 1] do
    decr i
  done;
  if
    !i > 0 && text.[!i - 1] = ':' && (!i = 1 || not (is_word_char text.[!i - 2]))
  then Some (!i - 1)
  else None

(* Items for a completion request selected by the cursor context. An
   import string offers package names the way a build routes them: a
   filesystem registry serves every name it publishes; with none — or an
   HTTP endpoint, which the editor never waits on — the bundled standard
   library's names. *)
let items_for ~(ix : Ix.t) ~(file : string) ~(items : Emo_ast.item list)
    ~(offset : int) ~(text : string) ~(registry : string option) : item list =
  if in_import_string text offset then
    match registry with
    | Some endpoint when not (Ix.is_http_endpoint endpoint) ->
        package_items endpoint
    | _ -> stdlib_package_items ()
  else if sugar_colon_start text offset <> None then sugar_items
  else
    let chain =
      match Resolve.expr_member_resolution ix items file text offset with
      | Some r -> resolution_items ix file r
      | None -> []
    in
    if chain <> [] then chain
    else
      match Resolve.receiver_segments text offset with
      | Some segments -> member_items ix items text file offset segments
      | None -> (
          (* A literal directly before the dot — `"abc".` — names no
           chain, yet its type's methods complete. *)
          match Resolve.literal_receiver_type text offset with
          | Some t -> builtin_type_member_items t
          | None ->
              let globals = global_items ~ix ~file items in
              globals
              @ buffer_word_items text offset
                  (List.map (fun (i : item) -> i.label) globals))

(* The source to parse for a completion request. A member access whose
   name is still empty — the cursor sits right after the dot of `p.` — is
   a parse error, and the parser's item-level recovery drops the whole
   enclosing declaration, taking the bindings and members completion
   needs with it. Fill the empty name with a placeholder for the parse
   only: it goes in at the cursor, so every offset before it is
   unchanged, and the returned edits still use the original text. *)
let completion_source (text : string) (offset : int) : string =
  let n = String.length text in
  let offset = min (max offset 0) n in
  if
    offset > 0
    && text.[offset - 1] = '.'
    && not (offset < n && is_word_char text.[offset])
  then String.sub text 0 offset ^ "x" ^ String.sub text offset (n - offset)
  else text

(* Character offset at which the current completion token starts, so the
   client can replace exactly that range. *)
let replacement_start (text : string) (offset : int) : int =
  match sugar_colon_start text offset with
  | Some start -> start
  | None ->
      let i = ref (min offset (String.length text)) in
      while !i > 0 && is_word_char text.[!i - 1] do
        decr i
      done;
      !i
