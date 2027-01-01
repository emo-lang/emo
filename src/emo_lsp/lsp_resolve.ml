(* Name resolution for completion and hover: which declarations are in
   scope, what a dotted receiver refers to, and which symbol sits under
   the cursor. The checker's full flow analysis is deliberately not
   reused here — the server needs fast, best-effort answers even while
   the buffer is incomplete. *)

module Ast = Emo_ast
module Ix = Lsp_index

let is_container_kind k =
  k = Ix.Kind.struct_ || k = Ix.Kind.class_ || k = Ix.Kind.namespace
  || k = Ix.Kind.enum || k = Ix.Kind.interface

let span_contains (s : Emo_support.Span.t) (offset : int) : bool =
  s.Emo_support.Span.start <= offset && offset <= s.Emo_support.Span.stop

(* The innermost struct enclosing [offset], for `self.` completion. *)
let enclosing_struct (items : Ast.item list) (offset : int) : string option =
  let best = ref None in
  let consider name span =
    if span_contains span offset then
      match !best with
      | Some (_, prev) when prev >= span.Emo_support.Span.start -> ()
      | _ -> best := Some (name, span.Emo_support.Span.start)
  in
  List.iter
    (fun (item : Ast.item) ->
      match item.Ast.item_desc with
      | Ast.Item_struct c -> consider c.Ast.struct_name c.Ast.struct_span
      | Ast.Item_class c -> consider c.Ast.class_name c.Ast.class_span
      | _ -> ())
    items;
  Option.map fst !best

(* ---- Finding a binding's initializer -------------------------------- *)

let rec find_binding (items : Ast.item list) (name : string) : Ast.expr option =
  let found = ref None in
  let rec stmts (ss : Ast.stmt list) =
    List.iter
      (fun (s : Ast.stmt) ->
        if !found = None then
          match s.Ast.stmt_desc with
          | Ast.Binding
              { pattern = { pattern_desc = Ast.Pattern_binding n; _ }; init; _ }
            when n = name ->
              found := Some init
          | Ast.If { then_body; else_body; _ } ->
              stmts then_body;
              Option.iter stmts else_body
          | Ast.Case { branches; _ } ->
              List.iter (fun b -> stmts b.Ast.body) branches
          | Ast.Receive branches ->
              List.iter (fun b -> stmts b.Ast.body) branches
          | Ast.Expr_stmt { Ast.desc = Ast.Arrow_block (_, body); _ } ->
              stmts body
          | _ -> ())
      ss
  in
  List.iter
    (fun (item : Ast.item) ->
      if !found = None then
        match item.Ast.item_desc with
        | Ast.Item_def d -> stmts d.Ast.def_body
        | Ast.Item_struct c ->
            Option.iter (fun i -> stmts i.Ast.def_body) c.Ast.struct_init;
            List.iter (fun m -> stmts m.Ast.def_body) c.Ast.struct_methods
        | Ast.Item_class c ->
            Option.iter (fun i -> stmts i.Ast.def_body) c.Ast.class_init;
            List.iter (fun m -> stmts m.Ast.def_body) c.Ast.class_methods
        | Ast.Item_emo_group g ->
            List.iter (fun d -> stmts d.Ast.def_body) g.Ast.group_defs
        | Ast.Item_stmt s -> stmts [ s ]
        | _ -> ())
    items;
  !found

let find_param_type (items : Ast.item list) (name : string) :
    Ast.type_decl option =
  let found = ref None in
  let params (ps : Ast.param list) =
    List.iter
      (fun (p : Ast.param) ->
        if !found = None && p.Ast.param_name = name then
          found := Some p.Ast.param_type)
      ps
  in
  let rec stmts (ss : Ast.stmt list) =
    List.iter
      (fun (s : Ast.stmt) ->
        if !found = None then
          match s.Ast.stmt_desc with
          | Ast.Expr_stmt { Ast.desc = Ast.Arrow_block (ps, _); _ } -> params ps
          | _ -> ())
      ss
  in
  List.iter
    (fun (item : Ast.item) ->
      if !found = None then
        match item.Ast.item_desc with
        | Ast.Item_def d ->
            params d.Ast.def_params;
            stmts d.Ast.def_body
        | Ast.Item_struct c ->
            Option.iter (fun i -> params i.Ast.def_params) c.Ast.struct_init;
            List.iter (fun m -> params m.Ast.def_params) c.Ast.struct_methods
        | Ast.Item_class c ->
            Option.iter (fun i -> params i.Ast.def_params) c.Ast.class_init;
            List.iter (fun m -> params m.Ast.def_params) c.Ast.class_methods
        | Ast.Item_emo_group g ->
            List.iter (fun d -> params d.Ast.def_params) g.Ast.group_defs
        | _ -> ())
    items;
  !found

let rec base_type_name (t : Ast.type_decl) : string option =
  match t.Ast.type_desc with
  | Ast.Named_type n -> Some n
  | Ast.Applied_type (n, _) -> Some n
  | Ast.Tuple_type _ -> None
  | Ast.Optional_type t -> base_type_name t

let return_type_of_def (items : Ast.item list) (fname : string) : string option
    =
  let found = ref None in
  List.iter
    (fun (item : Ast.item) ->
      if !found = None then
        match item.Ast.item_desc with
        | Ast.Item_def d when d.Ast.def_name = fname ->
            found := Option.bind d.Ast.def_return base_type_name
        | _ -> ())
    items;
  !found

(* The dotted name a type reference spells — `ui.Registry` names the
   struct `Registry` in module `ui` — so a binding initialized through a
   module path (`const r = ui.Registry.new()`) infers its container. A
   qualified type's module segments parse as plain identifiers and its
   last segment keeps the type's capital, so the answer must end in a
   capitalised segment reached through a pure name chain; a value chain
   (`self.field`) stays out. *)
let is_type_name (n : string) : bool = n <> "" && n.[0] >= 'A' && n.[0] <= 'Z'

let rec type_reference_path (e : Ast.expr) : string list option =
  match e.Ast.desc with
  | Ast.Type_ident n | Ast.Ident n -> Some [ n ]
  | Ast.Member (recv, field) ->
      Option.map (fun path -> path @ [ field ]) (type_reference_path recv)
  | _ -> None

let type_reference_name (e : Ast.expr) : string option =
  match type_reference_path e with
  | Some path
    when path <> [] && is_type_name (List.nth path (List.length path - 1)) ->
      Some (String.concat "." path)
  | _ -> None

let rec infer_container (ix : Ix.t) (items : Ast.item list) ~(depth : int)
    (name : string) : string option =
  if depth > 6 then None
  else
    match find_binding items name with
    | Some
        { Ast.desc = Ast.Call ({ Ast.desc = Ast.Member (ty, "new"); _ }, _); _ }
      -> (
        match type_reference_name ty with
        | Some c -> Some c
        | None -> local_or_project_container ix items name)
    | Some { Ast.desc = Ast.Member (recv, _); _ } -> (
        match type_reference_name recv with
        | Some e -> Some e
        | None -> local_or_project_container ix items name)
    | Some { Ast.desc = Ast.Call ({ Ast.desc = Ast.Ident f; _ }, _); _ } -> (
        match return_type_of_def items f with Some c -> Some c | None -> None)
    | Some { Ast.desc = Ast.Ident other; _ } -> (
        match infer_container ix items ~depth:(depth + 1) other with
        | Some _ as c -> c
        | None -> local_or_project_container ix items other)
    | _ -> local_or_project_container ix items name

and local_or_project_container (ix : Ix.t) (items : Ast.item list)
    (name : string) : string option =
  match find_param_type items name with
  | Some t -> base_type_name t
  | None -> (
      match Ix.symbols_named ix name with
      | s :: _ when is_container_kind s.Ix.kind -> Some s.Ix.name
      | _ -> None)

(* ---- The builtin type a receiver names ------------------------------- *)

(* The builtin type a literal expression stands for — the initializer
   route for a `const s = "abc"` answered by `s.` *)
let literal_type_of_expr (e : Ast.expr) : string option =
  match e.Ast.desc with
  | Ast.String _ | Ast.Interpolated _ -> Some "String"
  | Ast.Int64 _ -> Some "Int64"
  | Ast.Float _ -> Some "Float64"
  | Ast.Bool _ -> Some "Bool"
  | Ast.Char _ -> Some "Char"
  | Ast.Array_literal _ -> Some "Array"
  | Ast.Map_literal _ -> Some "Map"
  | _ -> None

(* The builtin type a string or char literal directly before the dot
   names — `"abc".` completes String's methods. The scan takes the last
   quote with no newline and no second quote between it and the dot;
   numeric literals stay out, where `1.` and `1.5.` read ambiguously. *)
let literal_receiver_type (text : string) (offset : int) : string option =
  let n = String.length text in
  let i = offset - 1 in
  if i < 0 || i >= n || text.[i] <> '.' then None
  else
    let rec back q =
      if q < 0 then None
      else
        match text.[q] with
        | '\n' -> None
        | ('\'' | '"') as quote ->
            let rec clean k =
              k >= i
              || match text.[k] with '"' | '\'' -> false | _ -> clean (k + 1)
            in
            if clean (q + 1) then
              Some (if quote = '"' then "String" else "Char")
            else back (q - 1)
        | _ -> back (q - 1)
    in
    back (i - 1)

(* The builtin type name a receiver stands for, best-effort: a literal
   directly before the dot, else a parameter or binding whose declared
   type — or literal, or `Type.new(...)` initializer — names one. A
   name the method tables have no entry for answers None. *)
let builtin_receiver_type (items : Ast.item list) (text : string) (offset : int)
    (segments : string list) : string option =
  match literal_receiver_type text offset with
  | Some t -> Some t
  | None -> (
      match segments with
      | [ single ] -> (
          match find_param_type items single with
          | Some t -> base_type_name t
          | None -> (
              match find_binding items single with
              | Some
                  {
                    Ast.desc =
                      Ast.Call
                        ( {
                            Ast.desc =
                              Ast.Member
                                ({ Ast.desc = Ast.Type_ident c; _ }, "new");
                            _;
                          },
                          _ );
                    _;
                  } ->
                  Some c
              | Some init -> literal_type_of_expr init
              | None -> None))
      | _ -> None)

(* ---- Dotted receiver extraction ------------------------------------- *)

let is_ident_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_' || c = '?'

(* The identifier chain a member completion completes against: the word
   under the cursor — right after the dot (`os.`) or half-spelled
   (`os.getp`) — and the chain of dotted names in front of the dot that
   names the receiver. None when no dot precedes the word, which leaves
   the bare-word completion in charge; the half-spelled tail stays with
   the client, whose filter matches it against the member labels. *)
let receiver_segments (text : string) (offset : int) : string list option =
  let n = String.length text in
  let start = ref (min offset n) in
  while !start > 0 && is_ident_char text.[!start - 1] do
    decr start
  done;
  let dot = !start - 1 in
  if dot < 0 || text.[dot] <> '.' then None
  else
    let j = ref (dot - 1) in
    while !j >= 0 && (is_ident_char text.[!j] || text.[!j] = '.') do
      decr j
    done;
    let chain = String.sub text (!j + 1) (dot - (!j + 1)) in
    if chain = "" then None else Some (String.split_on_char '.' chain)

(* ---- Member resolution ---------------------------------------------- *)

let top_level_in_file (ix : Ix.t) (file : string) : Ix.symbol list =
  List.filter
    (fun (s : Ix.symbol) -> s.Ix.container = None && not s.Ix.local)
    (Ix.symbols_in_file ix file)

(* Declarations collected from the in-memory buffer: unsaved edits must
   be completable and hoverable before the file reaches disk. *)
let current_symbols ~(file : string) (items : Ast.item list) : Ix.symbol list =
  Ix.collect_items ~file ~module_path:[] items
  @ Ix.collect_locals ~file ~module_path:[] items

(* The first container declaration with [name], preferring one in [file]
   so same-named structs in other modules do not leak in. The current
   buffer wins, then the on-disk index. A module-qualified name — the
   `ui.Registry` of `ui.Registry.new()` — resolves through the index's
   module table first, so a project's own struct does not lose to a
   same-named one in the standard library. *)
let container_symbol (ix : Ix.t) ~(file : string) ~(items : Ast.item list)
    (name : string) : Ix.symbol option =
  let containers target syms =
    List.filter
      (fun (s : Ix.symbol) -> is_container_kind s.Ix.kind && s.Ix.name = target)
      syms
  in
  let in_buffer target =
    match containers target (current_symbols ~file items) with
    | s :: _ -> Some s
    | [] -> None
  in
  match List.rev (String.split_on_char '.' name) with
  | last :: rev_path when rev_path <> [] -> (
      let module_path = List.rev rev_path in
      match
        List.find_opt
          (fun (s : Ix.symbol) -> s.Ix.module_path = module_path)
          (containers last (Ix.symbols_named ix last))
      with
      | Some s -> Some s
      | None -> in_buffer last)
  | _ -> (
      match in_buffer name with
      | Some s -> Some s
      | None -> (
          let candidates = containers name (Ix.symbols_named ix name) in
          let file = Lsp_util.normalize_path file in
          match
            List.find_opt (fun (s : Ix.symbol) -> s.Ix.file = file) candidates
          with
          | Some s -> Some s
          | None -> ( match candidates with s :: _ -> Some s | [] -> None)))

(* The container a dotted receiver names (a struct, group, enum, or
   interface), or None when the receiver is not a container. *)
let resolve_container (ix : Ix.t) (items : Ast.item list) ~(file : string)
    (offset : int) (segments : string list) : Ix.symbol option =
  let named name = container_symbol ix ~file ~items name in
  match segments with
  | [] -> None
  | [ "self" ] -> (
      match enclosing_struct items offset with
      | Some c -> named c
      | None -> None)
  | [ single ] -> (
      match named single with
      | Some s -> Some s
      | None -> Option.bind (infer_container ix items ~depth:0 single) named)
  | _ -> (
      match named (String.concat "." segments) with
      | Some s -> Some s
      | None -> (
          match Ix.resolve_module_prefix ix segments with
          | Some (module_path, [ last ]) -> (
              match Ix.module_file ix module_path with
              | Some mfile ->
                  List.find_opt
                    (fun (s : Ix.symbol) ->
                      is_container_kind s.Ix.kind && s.Ix.name = last)
                    (Ix.symbols_in_file ix mfile)
              | None -> None)
          | _ -> (
              match segments with
              | [ recv; _ ] ->
                  Option.bind (infer_container ix items ~depth:0 recv) named
              | _ -> None)))

(* Members of a container the open buffer declares: the buffer's own
   declarations come first, and an on-disk declaration they shadow is
   dropped, so an unsaved struct — or a member renamed but not yet
   saved — completes before it reaches disk. A container in another
   file answers from the index alone. *)
let members_in_scope (ix : Ix.t) (items : Ast.item list) ~(file : string)
    (s : Ix.symbol) : Ix.symbol list =
  let indexed = Ix.members_of_in_file ix ~file:s.Ix.file s.Ix.name in
  if Lsp_util.normalize_path s.Ix.file <> Lsp_util.normalize_path file then
    indexed
  else
    let current =
      List.filter
        (fun (c : Ix.symbol) -> c.Ix.container = Some s.Ix.name)
        (current_symbols ~file items)
    in
    current
    @ List.filter
        (fun (other : Ix.symbol) ->
          not
            (List.exists
               (fun (c : Ix.symbol) -> c.Ix.name = other.Ix.name)
               current))
        indexed

(* Resolve a receiver chain to the declarations that may follow a dot. *)
let resolve_receiver (ix : Ix.t) (items : Ast.item list) (file : string)
    (offset : int) (segments : string list) : Ix.symbol list =
  match resolve_container ix items ~file offset segments with
  | Some s -> members_in_scope ix items ~file s
  | None -> (
      match Ix.resolve_module_prefix ix segments with
      | Some (module_path, []) -> (
          match Ix.module_file ix module_path with
          | Some mfile -> top_level_in_file ix mfile
          | None -> [])
      | _ -> [])

(* ---- Expression receivers -------------------------------------------- *)

(* For receivers a dotted name chain cannot spell — a call's result
   (`http.with_proxy(p).with_timeout`), a `new()` call — find the receiver
   expression itself in the parsed AST and infer the type name it stands
   for, best-effort. *)

type receiver_resolution =
  | Container_members of Ix.symbol list * Ix.symbol option
  | Module_members of Ix.symbol list * string list
  | Named_type_members of string

type value_type = Module_value of string list | Named_value of string

type type_ctx = {
  ctx_items : Ast.item list;
  ctx_module : string list;
  ctx_file : string;
}

let rec collect_exprs (items : Ast.item list) : Ast.expr list =
  let out = ref [] in
  let add e = out := e :: !out in
  let rec expr (e : Ast.expr) =
    add e;
    match e.Ast.desc with
    | Ast.Int64 _ | Ast.Byte _ | Ast.Float _ | Ast.Char _ | Ast.Bool _
    | Ast.String _ | Ast.Ident _ | Ast.Type_ident _ | Ast.Self ->
        ()
    | Ast.Interpolated parts ->
        List.iter
          (function Ast.Literal_text _ -> () | Ast.Part_expr pe -> expr pe)
          parts
    | Ast.Member (r, _) | Ast.Unary (_, r) | Ast.Do r -> expr r
    | Ast.Index (a, b) | Ast.Binary (_, a, b) ->
        expr a;
        expr b
    | Ast.Call (f, args) ->
        expr f;
        List.iter (fun (a : Ast.arg) -> expr a.Ast.arg_value) args
    | Ast.Arrow_block (_, body) -> stmts body
    | Ast.Tuple es | Ast.Array_literal es -> List.iter expr es
    | Ast.Map_literal kvs ->
        List.iter
          (fun (k, v) ->
            expr k;
            expr v)
          kvs
    | Ast.If_expr { cond; then_expr; else_expr } ->
        expr cond;
        expr then_expr;
        expr else_expr
    | Ast.Quote q ->
        List.iter item q.Ast.template;
        List.iter (fun (_, he) -> expr he) q.Ast.holes
  and stmt (s : Ast.stmt) =
    match s.Ast.stmt_desc with
    | Ast.Expr_stmt e -> expr e
    | Ast.Binding { init; _ } -> expr init
    | Ast.Assign { target; value } ->
        expr target;
        expr value
    | Ast.Return (Some e) | Ast.Raise e -> expr e
    | Ast.Return None | Ast.Break | Ast.Continue -> ()
    | Ast.If { cond; then_body; else_body } ->
        expr cond;
        stmts then_body;
        Option.iter stmts else_body
    | Ast.While { cond; body } ->
        expr cond;
        stmts body
    | Ast.For { init; cond; post; body } ->
        stmt init;
        expr cond;
        stmt post;
        stmts body
    | Ast.Case { scrutinee; branches } ->
        expr scrutinee;
        List.iter branch branches
    | Ast.Receive branches -> List.iter branch branches
    | Ast.Send { target; message } ->
        expr target;
        expr message
  and branch (b : Ast.branch) =
    Option.iter expr b.Ast.guard;
    stmts b.Ast.body
  and stmts ss = List.iter stmt ss
  and def (d : Ast.fun_def) = stmts d.Ast.def_body
  and item (it : Ast.item) =
    match it.Ast.item_desc with
    | Ast.Item_stmt s -> stmt s
    | Ast.Item_def d -> def d
    | Ast.Item_struct c ->
        Option.iter def c.Ast.struct_init;
        List.iter def c.Ast.struct_methods
    | Ast.Item_class c ->
        Option.iter def c.Ast.class_init;
        List.iter def c.Ast.class_methods
    | Ast.Item_emo_group g ->
        List.iter def g.Ast.group_defs;
        List.iter (fun (_, _, _, init) -> expr init) g.Ast.group_consts
    | Ast.Item_import _ | Ast.Item_foreign _ | Ast.Item_interface _
    | Ast.Item_enum _ ->
        ()
  in
  List.iter item items;
  List.rev !out

let all_fun_defs (items : Ast.item list) : Ast.fun_def list =
  List.concat_map
    (fun (it : Ast.item) ->
      match it.Ast.item_desc with
      | Ast.Item_def d -> [ d ]
      | Ast.Item_struct c ->
          Option.to_list c.Ast.struct_init @ c.Ast.struct_methods
      | Ast.Item_class c ->
          Option.to_list c.Ast.class_init @ c.Ast.class_methods
      | Ast.Item_emo_group g -> g.Ast.group_defs
      | _ -> [])
    items

let all_method_sigs (items : Ast.item list) : Ast.method_sig list =
  List.concat_map
    (fun (it : Ast.item) ->
      match it.Ast.item_desc with
      | Ast.Item_interface i -> i.Ast.interface_methods
      | _ -> [])
    items

let find_binding_pattern (items : Ast.item list) (name : string) :
    (bool * Ast.pattern * Ast.type_decl option * Ast.expr) option =
  let found = ref None in
  let binds (p : Ast.pattern) =
    List.exists (fun (n, _) -> n = name) (Ix.pattern_bindings p)
  in
  let rec stmts (ss : Ast.stmt list) =
    List.iter
      (fun (s : Ast.stmt) ->
        if !found = None then
          match s.Ast.stmt_desc with
          | Ast.Binding { mutable_; pattern; annotation; init }
            when binds pattern ->
              found := Some (mutable_, pattern, annotation, init)
          | Ast.If { then_body; else_body; _ } ->
              stmts then_body;
              Option.iter stmts else_body
          | Ast.While { body; _ } -> stmts body
          | Ast.For { init; body; _ } ->
              stmts [ init ];
              stmts body
          | Ast.Case { branches; _ } ->
              List.iter (fun b -> stmts b.Ast.body) branches
          | Ast.Receive branches ->
              List.iter (fun b -> stmts b.Ast.body) branches
          | _ -> ())
      ss
  in
  List.iter
    (fun (it : Ast.item) ->
      if !found = None then
        match it.Ast.item_desc with
        | Ast.Item_def d -> stmts d.Ast.def_body
        | Ast.Item_struct c ->
            Option.iter (fun i -> stmts i.Ast.def_body) c.Ast.struct_init;
            List.iter (fun m -> stmts m.Ast.def_body) c.Ast.struct_methods
        | Ast.Item_class c ->
            Option.iter (fun i -> stmts i.Ast.def_body) c.Ast.class_init;
            List.iter (fun m -> stmts m.Ast.def_body) c.Ast.class_methods
        | Ast.Item_emo_group g ->
            List.iter (fun d -> stmts d.Ast.def_body) g.Ast.group_defs
        | Ast.Item_stmt s -> stmts [ s ]
        | _ -> ())
    items;
  !found

let rec pattern_path_of_name (name : string) (p : Ast.pattern) : int list option
    =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> if n = name then Some [] else None
  | Ast.Tuple_pattern ps ->
      let rec go i = function
        | [] -> None
        | x :: rest -> (
            match pattern_path_of_name name x with
            | Some sub -> Some (i :: sub)
            | None -> go (i + 1) rest)
      in
      go 0 ps
  | _ -> None

let qualified_container_name (s : Ix.symbol) : string =
  if s.Ix.module_path = [] then s.Ix.name
  else String.concat "." (s.Ix.module_path @ [ s.Ix.name ])

let dot_before_cursor (text : string) (offset : int) : int option =
  let n = String.length text in
  let i = ref (min (max offset 0) n) in
  while !i > 0 && is_ident_char text.[!i - 1] do
    decr i
  done;
  let j = ref (!i - 1) in
  while !j >= 0 && (text.[!j] = ' ' || text.[!j] = '\t') do
    decr j
  done;
  if !j >= 0 && text.[!j] = '.' then Some !j else None

(* The receiver expression whose dot sits at [dot]: for `a.b().x`, only
   the `Member` node for `.x` has both `recv.span.stop <= dot` and
   `dot < span.stop` — any enclosing chain's member ends after [dot],
   and any inner chain's member ends before it. *)
let receiver_expr_at_dot (items : Ast.item list) (dot : int) : Ast.expr option =
  let candidates =
    List.filter
      (fun (e : Ast.expr) ->
        match e.Ast.desc with
        | Ast.Member (recv, _) ->
            recv.Ast.span.Emo_support.Span.stop <= dot
            && dot < e.Ast.span.Emo_support.Span.stop
        | _ -> false)
      (collect_exprs items)
  in
  let span_len (e : Ast.expr) =
    e.Ast.span.Emo_support.Span.stop - e.Ast.span.Emo_support.Span.start
  in
  match List.sort (fun a b -> span_len a - span_len b) candidates with
  | { Ast.desc = Ast.Member (recv, _); _ } :: _ -> Some recv
  | _ -> None

let symbol_context (ix : Ix.t) (ctx : type_ctx) (s : Ix.symbol) : type_ctx =
  let sfile = Lsp_util.normalize_path s.Ix.file in
  if s.Ix.file = "" || sfile = Lsp_util.normalize_path ctx.ctx_file then ctx
  else
    let mp =
      match
        List.find_opt
          (fun (_, f) -> Lsp_util.normalize_path f = sfile)
          ix.Ix.modules
      with
      | Some (p, _) -> p
      | None -> s.Ix.module_path
    in
    match List.find_opt (fun (p, _) -> p = mp) ix.Ix.units with
    | Some (_, its) ->
        { ctx_items = its; ctx_module = mp; ctx_file = s.Ix.file }
    | None -> ctx

let items_for_module (ix : Ix.t) (module_path : string list) (mfile : string) :
    Ast.item list =
  match List.find_opt (fun (p, _) -> p = module_path) ix.Ix.units with
  | Some (_, its) -> its
  | None -> Lsp_index.parse_tolerant mfile

let fun_def_in_context (ctx : type_ctx) (name : string) (start : int) :
    Ast.fun_def option =
  List.find_opt
    (fun (d : Ast.fun_def) ->
      d.Ast.def_name = name && d.Ast.def_span.Emo_support.Span.start = start)
    (all_fun_defs ctx.ctx_items)

let rec list_nth (i : int) (xs : 'a list) : 'a option =
  match xs with
  | [] -> None
  | x :: tl -> if i <= 0 then Some x else list_nth (i - 1) tl

let rec expr_type (ix : Ix.t) (ctx : type_ctx) ~(depth : int) (e : Ast.expr) :
    value_type option =
  if depth > 8 then None
  else
    match e.Ast.desc with
    | Ast.Byte _ -> Some (Named_value "Byte")
    | Ast.String _ | Ast.Interpolated _ | Ast.Int64 _ | Ast.Float _ | Ast.Bool _
    | Ast.Char _ | Ast.Array_literal _ | Ast.Map_literal _ ->
        Option.map (fun t -> Named_value t) (literal_type_of_expr e)
    | Ast.Type_ident n -> Some (Named_value n)
    | Ast.Self ->
        Option.map
          (fun c -> Named_value c)
          (enclosing_struct ctx.ctx_items e.Ast.span.Emo_support.Span.start)
    | Ast.Ident n -> (
        match find_param_type ctx.ctx_items n with
        | Some t ->
            Option.map (fun s -> Named_value s) (resolve_decl_type ix ctx t)
        | None -> (
            match binding_value_type ix ctx ~depth n with
            | Some _ as v -> v
            | None -> (
                if Ix.module_file ix [ n ] <> None then
                  Some (Module_value [ n ])
                else
                  match
                    container_symbol ix ~file:ctx.ctx_file ~items:ctx.ctx_items
                      n
                  with
                  | Some _ -> Some (Named_value n)
                  | None -> None)))
    | Ast.Member (recv, field) -> (
        match expr_type ix ctx ~depth:(depth + 1) recv with
        | Some (Module_value mp) -> module_member_type ix ctx ~depth mp field
        | Some (Named_value tn) -> (
            match
              container_symbol ix ~file:ctx.ctx_file ~items:ctx.ctx_items tn
            with
            | Some s -> (
                let members =
                  members_in_scope ix ctx.ctx_items ~file:ctx.ctx_file s
                in
                match
                  List.find_opt
                    (fun (m : Ix.symbol) ->
                      (m.Ix.name = field || m.Ix.name = s.Ix.name ^ "." ^ field)
                      && (m.Ix.kind = Ix.Kind.field
                         || m.Ix.kind = Ix.Kind.enum_member
                         || m.Ix.kind = Ix.Kind.constant))
                    members
                with
                | Some m when m.Ix.kind = Ix.Kind.enum_member ->
                    Some (Named_value tn)
                | Some m when m.Ix.kind = Ix.Kind.field ->
                    field_type ix ctx ~depth m
                | _ -> None)
            | None -> None)
        | None -> None)
    | Ast.Call (callee, _) -> (
        match callee.Ast.desc with
        | Ast.Member (ty_expr, "new") -> (
            match type_reference_path ty_expr with
            | Some path
              when path <> []
                   && is_type_name (List.nth path (List.length path - 1)) ->
                Some (Named_value (String.concat "." path))
            | _ -> (
                match expr_type ix ctx ~depth:(depth + 1) ty_expr with
                | Some (Named_value t) -> Some (Named_value t)
                | _ -> None))
        | Ast.Member (recv, mname) -> (
            match expr_type ix ctx ~depth:(depth + 1) recv with
            | Some (Module_value mp) -> module_fn_return_type ix ctx mp mname
            | Some (Named_value tn) -> method_return_type ix ctx tn mname
            | None -> None)
        | Ast.Ident fname -> (
            let local =
              List.find_map
                (fun (d : Ast.fun_def) ->
                  if d.Ast.def_name = fname then Some d.Ast.def_return else None)
                (all_fun_defs ctx.ctx_items)
            in
            match Option.join local with
            | Some t ->
                Option.map (fun s -> Named_value s) (resolve_decl_type ix ctx t)
            | None -> (
                match
                  List.find_opt
                    (fun (s : Ix.symbol) ->
                      s.Ix.kind = Ix.Kind.function_ && s.Ix.container = None)
                    (Ix.symbols_named ix fname)
                with
                | Some s ->
                    Option.map
                      (fun t -> Named_value t)
                      (member_return_type ix ctx s)
                | None -> None))
        | _ -> None)
    | _ -> None

and resolve_decl_type (ix : Ix.t) (ctx : type_ctx) (t : Ast.type_decl) :
    string option =
  match base_type_name t with
  | None -> None
  | Some n when String.contains n '.' -> Some n
  | Some n ->
      let in_module =
        ctx.ctx_module <> []
        && List.exists
             (fun (s : Ix.symbol) ->
               is_container_kind s.Ix.kind
               && s.Ix.name = n
               && s.Ix.module_path = ctx.ctx_module)
             (Ix.symbols_named ix n)
      in
      Some (if in_module then String.concat "." (ctx.ctx_module @ [ n ]) else n)

and module_member_type (ix : Ix.t) (ctx : type_ctx) ~(depth : int)
    (mp : string list) (field : string) : value_type option =
  if Ix.module_file ix (mp @ [ field ]) <> None then
    Some (Module_value (mp @ [ field ]))
  else
    match Ix.resolve_module_prefix ix mp with
    | Some (mp', []) -> (
        match Ix.module_file ix mp' with
        | None -> None
        | Some mfile -> (
            let top =
              List.filter
                (fun (s : Ix.symbol) ->
                  s.Ix.name = field && s.Ix.container = None && not s.Ix.local)
                (Ix.symbols_in_file ix mfile)
            in
            match
              List.find_opt
                (fun (s : Ix.symbol) -> is_container_kind s.Ix.kind)
                top
            with
            | Some s -> Some (Named_value (qualified_container_name s))
            | None -> (
                let mits = items_for_module ix mp' mfile in
                let mctx =
                  {
                    ctx_items = mits;
                    ctx_module = Ix.module_path_of_file ix mfile;
                    ctx_file = mfile;
                  }
                in
                match
                  List.find_opt
                    (fun (s : Ix.symbol) ->
                      s.Ix.kind = Ix.Kind.constant
                      || s.Ix.kind = Ix.Kind.variable)
                    top
                with
                | Some s -> (
                    match find_top_binding mits s with
                    | Some (Some t, _) ->
                        Option.map
                          (fun n -> Named_value n)
                          (resolve_decl_type ix mctx t)
                    | Some (None, init) ->
                        expr_type ix mctx ~depth:(depth + 1) init
                    | None -> None)
                | None -> None)))
    | _ -> None

and find_top_binding (items : Ast.item list) (s : Ix.symbol) :
    (Ast.type_decl option * Ast.expr) option =
  List.find_map
    (fun (it : Ast.item) ->
      match it.Ast.item_desc with
      | Ast.Item_stmt
          {
            Ast.stmt_desc =
              Ast.Binding
                {
                  pattern = { Ast.pattern_desc = Ast.Pattern_binding name; _ };
                  annotation;
                  init;
                  _;
                };
            Ast.stmt_span;
          }
        when name = s.Ix.name
             && stmt_span.Emo_support.Span.start
                = s.Ix.span.Emo_support.Span.start ->
          Some (annotation, init)
      | _ -> None)
    items

and member_return_type (ix : Ix.t) (ctx : type_ctx) (m : Ix.symbol) :
    string option =
  let mctx = symbol_context ix ctx m in
  let start = m.Ix.span.Emo_support.Span.start in
  let ret =
    List.find_map
      (fun (d : Ast.fun_def) ->
        if
          d.Ast.def_name = m.Ix.name
          && d.Ast.def_span.Emo_support.Span.start = start
        then d.Ast.def_return
        else None)
      (all_fun_defs mctx.ctx_items)
  in
  let ret =
    match ret with
    | Some _ -> ret
    | None ->
        List.find_map
          (fun (s : Ast.method_sig) ->
            if s.Ast.sig_span.Emo_support.Span.start = start then
              Some s.Ast.sig_return
            else None)
          (all_method_sigs mctx.ctx_items)
  in
  Option.bind ret (fun t -> resolve_decl_type ix mctx t)

and module_fn_return_type (ix : Ix.t) (ctx : type_ctx) (mp : string list)
    (mname : string) : value_type option =
  match Ix.resolve_module_prefix ix mp with
  | Some (mp', []) -> (
      match Ix.module_file ix mp' with
      | None -> None
      | Some mfile ->
          let fn =
            List.find_opt
              (fun (s : Ix.symbol) ->
                s.Ix.name = mname && s.Ix.container = None
                && s.Ix.kind = Ix.Kind.function_)
              (top_level_in_file ix mfile)
          in
          Option.bind fn (fun s ->
              Option.map (fun t -> Named_value t) (member_return_type ix ctx s))
      )
  | _ -> None

and method_return_type (ix : Ix.t) (ctx : type_ctx) (tn : string)
    (mname : string) : value_type option =
  match container_symbol ix ~file:ctx.ctx_file ~items:ctx.ctx_items tn with
  | None -> None
  | Some s -> (
      let members = members_in_scope ix ctx.ctx_items ~file:ctx.ctx_file s in
      match
        List.find_opt
          (fun (m : Ix.symbol) ->
            m.Ix.name = mname && m.Ix.kind = Ix.Kind.method_)
          members
      with
      | Some m ->
          Option.map (fun t -> Named_value t) (member_return_type ix ctx m)
      | None -> None)

and binding_value_type (ix : Ix.t) (ctx : type_ctx) ~(depth : int)
    (name : string) : value_type option =
  if depth > 8 then None
  else
    match find_binding_pattern ctx.ctx_items name with
    | None -> None
    | Some (_, pat, annotation, init) -> (
        match pattern_path_of_name name pat with
        | Some [] -> (
            match annotation with
            | Some t ->
                Option.map (fun s -> Named_value s) (resolve_decl_type ix ctx t)
            | None -> expr_type ix ctx ~depth:(depth + 1) init)
        | Some path -> tuple_slot_value_type ix ctx ~depth:(depth + 1) init path
        | None -> None)

and tuple_slot_value_type (ix : Ix.t) (ctx : type_ctx) ~(depth : int)
    (init : Ast.expr) (path : int list) : value_type option =
  if depth > 8 then None
  else
    match path with
    | [] -> None
    | i :: rest -> (
        match init.Ast.desc with
        | Ast.Tuple es -> (
            match list_nth i es with
            | None -> None
            | Some e ->
                if rest = [] then expr_type ix ctx ~depth:(depth + 1) e
                else tuple_slot_value_type ix ctx ~depth:(depth + 1) e rest)
        | _ -> (
            match fun_def_and_ctx_of_call ix ctx init with
            | None -> None
            | Some (d, mctx) -> (
                match d.Ast.def_return with
                | Some { Ast.type_desc = Ast.Tuple_type ts; _ } -> (
                    match list_nth i ts with
                    | Some elem_t when rest = [] ->
                        Option.map
                          (fun s -> Named_value s)
                          (resolve_decl_type ix mctx elem_t)
                    | _ -> None)
                | _ -> None)))

and fun_def_and_ctx_of_call (ix : Ix.t) (ctx : type_ctx) (e : Ast.expr) :
    (Ast.fun_def * type_ctx) option =
  match e.Ast.desc with
  | Ast.Call (callee, _) -> (
      match callee.Ast.desc with
      | Ast.Member (recv, mname) -> fun_def_of_member_call ix ctx recv mname
      | Ast.Ident fname -> fun_def_of_ident_call ix ctx fname
      | _ -> None)
  | _ -> None

and fun_def_of_member_call (ix : Ix.t) (ctx : type_ctx) (recv : Ast.expr)
    (mname : string) : (Ast.fun_def * type_ctx) option =
  match expr_type ix ctx ~depth:0 recv with
  | Some (Module_value mp) -> (
      match Ix.resolve_module_prefix ix mp with
      | Some (mp', []) -> (
          match Ix.module_file ix mp' with
          | Some mfile -> (
              match
                List.find_opt
                  (fun (s : Ix.symbol) ->
                    s.Ix.name = mname && s.Ix.container = None
                    && s.Ix.kind = Ix.Kind.function_)
                  (top_level_in_file ix mfile)
              with
              | Some s -> fun_def_for_symbol ix ctx s
              | None -> None)
          | None -> None)
      | _ -> None)
  | Some (Named_value tn) -> (
      match container_symbol ix ~file:ctx.ctx_file ~items:ctx.ctx_items tn with
      | Some container -> (
          match
            List.find_opt
              (fun (m : Ix.symbol) ->
                m.Ix.name = mname && m.Ix.kind = Ix.Kind.method_)
              (members_in_scope ix ctx.ctx_items ~file:ctx.ctx_file container)
          with
          | Some m -> fun_def_for_symbol ix ctx m
          | None -> None)
      | None -> None)
  | None -> None

and fun_def_of_ident_call (ix : Ix.t) (ctx : type_ctx) (fname : string) :
    (Ast.fun_def * type_ctx) option =
  match
    List.find_opt
      (fun (d : Ast.fun_def) -> d.Ast.def_name = fname)
      (all_fun_defs ctx.ctx_items)
  with
  | Some d -> Some (d, ctx)
  | None -> (
      match
        List.find_opt
          (fun (s : Ix.symbol) ->
            s.Ix.name = fname && s.Ix.container = None
            && s.Ix.kind = Ix.Kind.function_)
          (Ix.symbols_named ix fname)
      with
      | Some s -> fun_def_for_symbol ix ctx s
      | None -> None)

and fun_def_for_symbol (ix : Ix.t) (ctx : type_ctx) (s : Ix.symbol) :
    (Ast.fun_def * type_ctx) option =
  let mctx = symbol_context ix ctx s in
  Option.map
    (fun d -> (d, mctx))
    (fun_def_in_context mctx s.Ix.name s.Ix.span.Emo_support.Span.start)

and field_type (ix : Ix.t) (ctx : type_ctx) ~(depth : int) (m : Ix.symbol) :
    value_type option =
  let mctx = symbol_context ix ctx m in
  match m.Ix.container with
  | None -> None
  | Some cname -> (
      match
        List.find_map
          (fun (it : Ast.item) ->
            match it.Ast.item_desc with
            | Ast.Item_struct c when c.Ast.struct_name = cname ->
                c.Ast.struct_init
            | Ast.Item_class c when c.Ast.class_name = cname -> c.Ast.class_init
            | _ -> None)
          mctx.ctx_items
      with
      | None -> None
      | Some init ->
          let rec in_stmts (ss : Ast.stmt list) =
            List.find_map
              (fun (s : Ast.stmt) ->
                match s.Ast.stmt_desc with
                | Ast.Assign
                    {
                      target =
                        {
                          Ast.desc =
                            Ast.Member ({ Ast.desc = Ast.Self; _ }, fname);
                          _;
                        };
                      value;
                    }
                  when fname = m.Ix.name ->
                    Some value
                | Ast.If { then_body; else_body; _ } -> (
                    match in_stmts then_body with
                    | Some _ as r -> r
                    | None -> Option.bind else_body in_stmts)
                | _ -> None)
              ss
          in
          Option.bind (in_stmts init.Ast.def_body) (fun v ->
              expr_type ix mctx ~depth:(depth + 1) v))

(* The type name a local binding's value carries, for hover labels. *)
let binding_type_name (ix : Ix.t) (items : Ast.item list) (file : string)
    (name : string) : string option =
  let ctx =
    {
      ctx_items = items;
      ctx_module = Ix.module_path_of_file ix file;
      ctx_file = file;
    }
  in
  match binding_value_type ix ctx ~depth:0 name with
  | Some (Named_value t) -> Some t
  | _ -> None

(* Resolve the receiver of the `.` immediately before the cursor's word. *)
let expr_member_resolution (ix : Ix.t) (items : Ast.item list) (file : string)
    (text : string) (offset : int) : receiver_resolution option =
  Option.bind (dot_before_cursor text offset) (fun dot ->
      Option.bind (receiver_expr_at_dot items dot) (fun recv ->
          let ctx =
            {
              ctx_items = items;
              ctx_module = Ix.module_path_of_file ix file;
              ctx_file = file;
            }
          in
          match expr_type ix ctx ~depth:0 recv with
          | Some (Module_value mp) -> (
              match Ix.resolve_module_prefix ix mp with
              | Some (mp', []) -> (
                  match Ix.module_file ix mp' with
                  | Some mfile ->
                      Some (Module_members (top_level_in_file ix mfile, mp'))
                  | None -> Some (Module_members ([], mp)))
              | _ -> Some (Module_members ([], mp)))
          | Some (Named_value tn) -> (
              match container_symbol ix ~file ~items tn with
              | Some s ->
                  Some
                    (Container_members
                       (members_in_scope ix items ~file s, Some s))
              | None -> Some (Named_type_members tn))
          | None -> None))

(* The declarations a member-name cursor points at when the receiver is
   an expression (`c.get` with `c = http.with_proxy(...)`, or
   `http.with_proxy(p).get`): the receiver type's method, field, or
   module member named by the member. `None` when the cursor is not on a
   resolved expression's member, leaving the name-chain lookup in charge. *)
let member_symbols_at (ix : Ix.t) (items : Ast.item list) (file : string)
    (text : string) (offset : int) : Ix.symbol list option =
  Option.bind (dot_before_cursor text offset) (fun dot ->
      if offset <= dot then None
      else
        let nodes =
          List.filter_map
            (fun (e : Ast.expr) ->
              match e.Ast.desc with
              | Ast.Member (recv, mname)
                when recv.Ast.span.Emo_support.Span.stop <= dot
                     && dot < offset
                     && offset <= e.Ast.span.Emo_support.Span.stop ->
                  Some (recv, mname)
              | _ -> None)
            (collect_exprs items)
        in
        Option.bind
          (List.find_opt (fun _ -> true) nodes)
          (fun (recv, mname) ->
            let ctx =
              {
                ctx_items = items;
                ctx_module = Ix.module_path_of_file ix file;
                ctx_file = file;
              }
            in
            let found =
              match expr_type ix ctx ~depth:0 recv with
              | Some (Module_value mp) -> (
                  match Ix.resolve_module_prefix ix mp with
                  | Some (mp', []) -> (
                      match Ix.module_file ix mp' with
                      | Some mfile ->
                          List.filter
                            (fun (s : Ix.symbol) ->
                              s.Ix.name = mname && s.Ix.container = None
                              && not s.Ix.local)
                            (top_level_in_file ix mfile)
                      | None -> [])
                  | _ -> [])
              | Some (Named_value tn) -> (
                  match container_symbol ix ~file ~items tn with
                  | Some s ->
                      List.filter
                        (fun (m : Ix.symbol) ->
                          m.Ix.name = mname
                          || m.Ix.name = s.Ix.name ^ "." ^ mname)
                        (members_in_scope ix items ~file s)
                  | None -> [])
              | None -> []
            in
            let seen = Hashtbl.create 8 in
            let uniq =
              List.filter
                (fun (s : Ix.symbol) ->
                  let key = (s.Ix.file, s.Ix.span.Emo_support.Span.start) in
                  if Hashtbl.mem seen key then false
                  else (
                    Hashtbl.replace seen key ();
                    true))
                found
            in
            if uniq = [] then None else Some uniq))

(* ---- Modules --------------------------------------------------------- *)

(* The module a bare or dotted name names — the package an import binds
   (`plot`), or a module path (`plot.mark`, `shop.order`) — as a symbol
   standing for its entry file, so definition and hover reach the module
   when no declaration carries the name. A package module reads as the
   import that binds it; a project module as its path. *)
let module_symbol (ix : Ix.t) (name : string) : Ix.symbol option =
  let path = String.split_on_char '.' name in
  match Ix.module_file ix path with
  | None -> None
  | Some file ->
      let detail =
        match path with
        | [ short ] when List.mem [ short ] ix.Ix.packages ->
            let declared =
              List.find_opt
                (fun n -> Emo_pkg.short_name n = short)
                (List.concat_map snd ix.Ix.package_deps)
            in
            Printf.sprintf "import \"%s\""
              (Option.value ~default:short declared)
        | _ -> "module " ^ name
      in
      Some
        (Ix.mk ~name ~kind:Ix.Kind.module_ ~detail ~file
           ~span:(Emo_support.Span.make ~file ~line:1 ~col:1 ~start:0 ~stop:0)
           ~container:None ~module_path:path ~local:false)

(* ---- The identifier under the cursor --------------------------------- *)

let identifier_at (text : string) (offset : int) : (string * int * int) option =
  let n = String.length text in
  let is_word c = is_ident_char c || c = '.' in
  if n = 0 then None
  else
    let start = ref (min offset n) in
    while !start > 0 && is_word text.[!start - 1] do
      decr start
    done;
    let stop = ref (min offset n) in
    while !stop < n && is_word text.[!stop] do
      incr stop
    done;
    if !stop <= !start then None
    else
      let word = String.sub text !start (!stop - !start) in
      Some (word, !start, !stop)

(* Candidate definitions for a bare (possibly dotted) name. *)
let definitions_for_name (ix : Ix.t) (items : Ast.item list) (file : string)
    (name : string) : Ix.symbol list =
  let in_file =
    List.filter
      (fun (s : Ix.symbol) ->
        s.Ix.name = name || s.Ix.name = Filename.basename name)
      (current_symbols ~file items @ Ix.symbols_in_file ix file)
  in
  let local = List.filter (fun (s : Ix.symbol) -> s.Ix.local) in_file in
  let exact =
    List.filter
      (fun (s : Ix.symbol) -> not s.Ix.local)
      (Ix.symbols_named ix name)
  in
  let candidates =
    local @ (if String.contains name '.' then [] else in_file) @ exact
  in
  let seen = Hashtbl.create 8 in
  let uniq =
    List.filter
      (fun (s : Ix.symbol) ->
        let key = (s.Ix.file, s.Ix.span.Emo_support.Span.start) in
        if Hashtbl.mem seen key then false
        else (
          Hashtbl.replace seen key ();
          true))
      candidates
  in
  List.map
    (fun (s : Ix.symbol) ->
      if
        s.Ix.local
        && (s.Ix.kind = Ix.Kind.constant || s.Ix.kind = Ix.Kind.variable)
        && Lsp_util.normalize_path s.Ix.file = Lsp_util.normalize_path file
      then
        match binding_type_name ix items file s.Ix.name with
        | Some t ->
            {
              s with
              Ix.detail =
                (if s.Ix.kind = Ix.Kind.constant then "const " else "var ")
                ^ s.Ix.name ^ " " ^ t;
            }
        | None -> s
      else s)
    uniq
