(** The Emo syntax tree. Every [expr], [stmt], [pattern], [type_decl], and
    [item] node carries the span of the source it was parsed from. *)

type expr = { span : Emo_support.Span.t; desc : expr_desc }

and expr_desc =
  | Int64 of int64
  | Byte of int
  | Float of float
  | Char of int (* a Unicode scalar value *)
  | Bool of bool
  | String of string (* plain, interpolation-free *)
  | Interpolated of string_part list
  | Ident of string
  | Type_ident of string (* an upper ident in value position: Color, Greeter *)
  | Self
  | Member of expr * string (* x.y — also module paths: shop.order *)
  | Index of expr * expr (* a[i] *)
  | Call of expr * arg list
  | Arrow_block of
      param list * stmt list (* -> (x Int64) { ... } and -> { ... } *)
  | Tuple of expr list
  | Array_literal of expr list (* [a, b, c] — fixed length, immutable *)
  | Map_literal of (expr * expr) list (* { "a": 1 } — keyed, mutable *)
  | Unary of unop * expr
  | Binary of binop * expr * expr
  | If_expr of { cond : expr; then_expr : expr; else_expr : expr }
  | Do of expr (* do <call> — the operand is always a Call node *)
  | Quote of quote
(* quote { ... } — the macro author's template (docs/macros.md):
         compiles only inside a macro body; the template's holes ride as
         placeholder identifiers and are substituted with the holes' syntax
         trees when the quote evaluates at expansion time *)

and quote = {
  quote_span : Emo_support.Span.t;
  template : item list; (* placeholder identifiers where the holes stood *)
  holes : (string * expr) list; (* placeholder name → the hole's expression *)
}

and string_part = Literal_text of string | Part_expr of expr
and arg = { arg_name : string option; arg_value : expr }

and param = {
  param_name : string;
  param_type : type_decl;
  param_span : Emo_support.Span.t;
}

and type_decl = { type_span : Emo_support.Span.t; type_desc : type_decl_desc }

and type_decl_desc =
  | Named_type of string (* Int64, User *)
  | Applied_type of string * type_decl list (* Array[User], Box[Int64] *)
  | Tuple_type of type_decl list (* (Int64, String) *)
  | Optional_type of type_decl (* Node? *)

and unop = Not | Neg | Bit_not

and binop =
  | Eq
  | Ne
  | Lt
  | Le
  | Gt
  | Ge
  | Add
  | Sub
  | Mul
  | Div
  | Mod
  | Bit_and
  | Bit_or
  | Bit_xor
  | Shl
  | Shr
  | And
  | Or

and stmt = { stmt_span : Emo_support.Span.t; stmt_desc : stmt_desc }

and stmt_desc =
  | Expr_stmt of expr
  | Binding of {
      mutable_ : bool; (* true = var, false = const *)
      pattern : pattern; (* the binding's target: a name, or a full pattern *)
      annotation : type_decl option;
      (* the optional type after the target — `const b ArrayBuilder[String] =
         ...`; absent, the binding takes the initializer's type *)
      init : expr;
    }
  | Assign of {
      target : expr; (* a variable, a class field, or a self field in init *)
      annotation : type_decl option; (* optional first-assignment field type *)
      value : expr;
    }
  | Return of expr option
  | Raise of expr
  | If of { cond : expr; then_body : stmt list; else_body : stmt list option }
  | While of { cond : expr; body : stmt list }
  | For of {
      init : stmt; (* the header `var` — scoped to the header and the body *)
      cond : expr;
      post : stmt; (* the header assignment — the loop's one update step *)
      body : stmt list;
    }
  | Break
  | Continue
  | Case of { scrutinee : expr; branches : branch list }
  | Receive of branch list
  | Send of { target : expr; message : expr }

and branch = {
  pattern : pattern;
  guard : expr option; (* pattern when cond *)
  body : stmt list;
}

and pattern = { pattern_span : Emo_support.Span.t; pattern_desc : pattern_desc }

and pattern_desc =
  | Enum_member of string * string (* Color.red *)
  | Enum_member_shorthand of string
    (* .red — the scrutinee enum's member, resolved by the checker *)
  | Pattern_literal of literal
  | Pattern_binding of string
  | Wildcard
  | Tuple_pattern of pattern list

and literal =
  | L_int of int64
  | L_byte of int
  | L_float of float
  | L_char of int (* a Unicode scalar value — Go's rune, not a byte *)
  | L_string of string
  | L_bool of bool

and directive = {
  directive_span : Emo_support.Span.t;
  directive_desc : directive_desc;
}
(** A directive line — a reserved-first-token comment the compiler checks like
    any other syntax. The `#` sigil opens the role namespace (compiler-owned:
    what the declaration below is); the `@` sigil opens the application
    namespace (a macro invoked on the declaration below). *)

and directive_desc =
  | Role_macro
  (* // #macro — the def below is a macro: it runs at compile time and
     is erased from the program after expansion *)
  | Apply_macro of string * expr list
(* // @sigil name(args...) — apply the macro `name` to the declaration
     below; the arguments are compile-time expressions *)

and item = {
  item_span : Emo_support.Span.t;
  item_desc : item_desc;
  directives : directive list;
}
(** A top-level item: a declaration, or a statement executed in order — carrying
    any `#`/`@` directive lines attached directly above it. *)

and foreign_def = {
  foreign_span : Emo_support.Span.t;
  foreign_name : string; (* the Emo-visible name *)
  foreign_params : param list;
  foreign_return : type_decl;
  foreign_symbol : string; (* the C symbol *)
}

and item_desc =
  | Item_stmt of stmt
  | Item_import of string
    (* file-level `import "owner/name"`; the short name enters scope *)
  | Item_def of fun_def
  | Item_foreign of foreign_def
  | Item_struct of struct_def
  | Item_class of class_def
  | Item_interface of interface_def
  | Item_enum of enum_def
  | Item_emo_group of emo_group

and emo_group = {
  group_span : Emo_support.Span.t;
  group_name : string;
  group_defs : fun_def list;
  group_consts : (Emo_support.Span.t * string * type_decl option * expr) list;
}
(** An `emo` function group: a named, stateless namespace of defs and consts,
    referenced as `Foo.hello()` / `Foo.version`. A const carries its span, its
    name, its optional type annotation, and its initializer. *)

and fun_def = {
  def_span : Emo_support.Span.t;
  def_name : string;
  def_params : param list;
  def_return : type_decl option;
  def_body : stmt list;
}
(** A `def` — at top level, in a struct, or the struct's `init` (whose return type
    is [None]; it returns the struct it constructs). *)

and method_sig = {
  sig_span : Emo_support.Span.t;
  sig_name : string;
  sig_params : param list;
  sig_return : type_decl;
}
(** A method signature inside an `interface` — a name, parameters, and a
    required return type, with no body. *)

and struct_def = {
  struct_span : Emo_support.Span.t;
  struct_name : string;
  struct_type_params : string list;
  (* the names in `[T, U]` after the struct's name — type parameters, usable
     as types inside this struct's signatures alone; empty for a struct that
     declares none *)
  struct_init : fun_def option; (* None for stateless structs *)
  struct_methods : fun_def list;
  struct_fields : field list;
}
(** A `struct`: at most one [struct_init] (a duplicate is an error), any number of
    methods, and the fields [struct_init] assigns. *)

and class_def = {
  class_span : Emo_support.Span.t;
  class_name : string;
  class_type_params : string list;
  class_init : fun_def option;
  class_methods : fun_def list;
  class_fields : field list;
}
(** A `class`: the mutable reference-object counterpart of a struct, with its
    fields created by [class_init] and writable afterwards. *)

and field = { field_name : string; field_span : Emo_support.Span.t }

and interface_def = {
  interface_span : Emo_support.Span.t;
  interface_name : string;
  interface_methods : method_sig list;
}

and enum_def = {
  enum_span : Emo_support.Span.t;
  enum_name : string;
  enum_members : member list;
}

and member = { member_name : string; member_span : Emo_support.Span.t }

let rec type_spelling (t : type_decl) : string =
  match t.type_desc with
  | Named_type n -> n
  | Applied_type (n, ts) ->
      n ^ "[" ^ String.concat ", " (List.map type_spelling ts) ^ "]"
  | Tuple_type ts -> "(" ^ String.concat ", " (List.map type_spelling ts) ^ ")"
  | Optional_type t -> type_spelling t ^ "?"

(* A destructured binding is a one-arm match, not a `case` on the source:
   when it misses, the diagnostic names the initializer's call and shows
   the value that did not fit, so `const (R.ok, x) = file.read(path)`
   reads as what it is — the call answered the error tuple. *)
let binding_mismatch_message (init : expr) : string =
  let rec callee_path (e : expr) : string option =
    match e.desc with
    | Ident n -> Some n
    | Member (inner, n) ->
        Option.map (fun p -> p ^ "." ^ n) (callee_path inner)
    | _ -> None
  in
  match init.desc with
  | Call (callee, _) -> (
      match callee_path callee with
      | Some name ->
          Printf.sprintf
            "`%s` returned a value that does not match this binding pattern"
            name
      | None ->
          "the call returned a value that does not match this binding pattern")
  | _ -> "the value does not match this binding pattern"
