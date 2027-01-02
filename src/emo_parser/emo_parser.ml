module Ast = Emo_ast
module Tok = Emo_lexer.Token

exception Error of Emo_support.Diagnostic.t

let error code span ?hint message =
  raise
    (Error
       Emo_support.Diagnostic.
         { severity = Error; code = Some code; message; span; hint })

let op_spelling = function
  | Tok.LParen -> "("
  | Tok.RParen -> ")"
  | Tok.LBrace -> "{"
  | Tok.RBrace -> "}"
  | Tok.LBracket -> "["
  | Tok.RBracket -> "]"
  | Tok.Comma -> ","
  | Tok.Colon -> ":"
  | Tok.Semi -> ";"
  | Tok.Dot -> "."
  | Tok.Arrow -> "->"
  | Tok.Send -> "<-"
  | Tok.Assign -> "="
  | Tok.Eq -> "=="
  | Tok.Ne -> "!="
  | Tok.Lt -> "<"
  | Tok.Le -> "<="
  | Tok.Gt -> ">"
  | Tok.Ge -> ">="
  | Tok.Plus -> "+"
  | Tok.Minus -> "-"
  | Tok.Star -> "*"
  | Tok.Slash -> "/"
  | Tok.Percent -> "%"
  | Tok.AndAnd -> "&&"
  | Tok.OrOr -> "||"
  | Tok.Amp -> "&"
  | Tok.Pipe -> "|"
  | Tok.Caret -> "^"
  | Tok.LtLt -> "<<"
  | Tok.GtGt -> ">>"
  | Tok.Tilde -> "~"
  | Tok.Not -> "!"
  | Tok.Question -> "?"

let keyword_spelling = function
  | Tok.Def -> "def"
  | Tok.Const -> "const"
  | Tok.Var -> "var"
  | Tok.Class -> "class"
  | Tok.Struct -> "struct"
  | Tok.Emo -> "emo"
  | Tok.Interface -> "interface"
  | Tok.Enum -> "enum"
  | Tok.If -> "if"
  | Tok.Else -> "else"
  | Tok.For -> "for"
  | Tok.While -> "while"
  | Tok.Break -> "break"
  | Tok.Continue -> "continue"
  | Tok.Case -> "case"
  | Tok.When -> "when"
  | Tok.Receive -> "receive"
  | Tok.Then -> "then"
  | Tok.Return -> "return"
  | Tok.Raise -> "raise"
  | Tok.Self -> "self"
  | Tok.Do -> "do"
  | Tok.Import -> "import"
  | Tok.Default -> "default"

let describe_kind (k : Tok.kind) =
  match k with
  | Int64 n -> Printf.sprintf "integer `%Ld`" n
  | Byte n -> Printf.sprintf "byte `%d`" n
  | Float f -> Printf.sprintf "float `%g`" f
  | Char c -> Printf.sprintf "character `%s`" (Emo_support.Utf8.encode c)
  | String_chunk _ | String_end | Interp_open | Interp_close -> "a string"
  | True -> "`true`"
  | False -> "`false`"
  | Lower_ident s -> Printf.sprintf "identifier `%s`" s
  | Upper_ident s -> Printf.sprintf "type name `%s`" s
  | Keyword k -> "`" ^ keyword_spelling k ^ "` (a reserved word)"
  | Op o -> "`" ^ op_spelling o ^ "`"
  | Directive d -> (
      match d.Tok.d_sigil with
      | '#' -> Printf.sprintf "the directive `#%s`" d.Tok.d_name
      | _ -> Printf.sprintf "the directive `@%s`" d.Tok.d_name)
  | Eof -> "end of input"

type parser = {
  stream : Emo_lexer.Stream.t;
  file : string;
  source : string;
      (* the text the stream was lexed from: a diagnostic that quotes what the
         reader wrote reads it here *)
  mutable in_init : bool; (* inside an init body, where self.x = ... is legal *)
  mutable in_class : bool; (* inside a class body: self fields stay writable *)
  mutable brace_opens_body : bool;
      (* while parsing an if/case/for header, the `{` on the header's line
         opens the construct's body instead of standing where `->` belongs *)
  mutable prev_kind : Tok.kind option;
      (* the token before the current one: the quote template fires only in
         operand-start positions, and this is how the parser knows the
         context without lookahead machinery *)
  mutable manifest : bool;
      (* the manifest profile, where a deps entry's name is a string literal
         and so may stand in assignment-target position *)
  mutable in_valued_function : bool;
      (* inside a body whose `return` carries a value — a def that declares
         a return type, or an arrow block — where `:when`'s error arm
         returns the error; anywhere else the arm raises it *)
  pending : Emo_support.Diagnostic.t list ref;
      (* the diagnostics of a declaration's later members, oldest first,
         after one of them failed: the declaration fails on the first, and
         these are recorded right after it (see parse_members) *)
}

(* A `:chain` step line, before the rewrite into nested cases. *)
type chain_line =
  | Chain_expr of Ast.expr
  | Chain_from of Ast.pattern * Ast.expr

(* A `:field` line in a struct or class body, before the rewrite into the
   `init` parameter, the `self.x = x` assignment, and the getter def. *)
type field_decl = {
  field_name : string;
  field_name_span : Emo_support.Span.t;
  field_type : Ast.type_decl;
  field_colon : Emo_support.Span.t; (* the `:`'s own span *)
  field_end : Emo_support.Span.t; (* the type's span, where the line ends *)
}

let peek st = Emo_lexer.Stream.peek st.stream

let advance st =
  let t = Emo_lexer.Stream.advance st.stream in
  st.prev_kind <- Some t.Tok.kind;
  t

let at_eof st = Emo_lexer.Stream.at_eof st.stream
let newline_before st = Emo_lexer.Stream.newline_before st.stream
let kind st = (peek st).Tok.kind
let span st = (peek st).Tok.span
let describe_here st = describe_kind (kind st)
let at_op st op = kind st = Tok.Op op
let at_keyword st k = kind st = Tok.Keyword k

let expect_op st op ?hint what =
  if at_op st op then advance st |> ignore
  else
    error "E2001" (span st)
      (Printf.sprintf "expected %s, found %s" what (describe_here st))
      ?hint

let expect_keyword st k ?hint what =
  if at_keyword st k then advance st |> ignore
  else
    error "E2001" (span st)
      (Printf.sprintf "expected %s, found %s" what (describe_here st))
      ?hint

let merge_span a b = Emo_support.Span.merge a b
let node span desc = { Ast.span; desc }
let stmt span desc = { Ast.stmt_span = span; stmt_desc = desc }

(* How many braces the tokens from [start] up to the cursor left open. *)
let opened_braces st start =
  let toks = Array.of_list (Emo_lexer.Stream.to_list st.stream) in
  let stop = Emo_lexer.Stream.position st.stream in
  let rec count i opened =
    if i >= stop then opened
    else
      match toks.(i).Tok.kind with
      | Tok.Op Tok.LBrace -> count (i + 1) (opened + 1)
      | Tok.Op Tok.RBrace -> count (i + 1) (opened - 1)
      | _ -> count (i + 1) opened
  in
  count start 0

(* Where the next member of a body starts after one failed: past the broken
   member's remaining tokens, to the first line-start keyword that opens a
   member at the body's own depth — or to the body's closing brace, which is
   left for the member loop to end on. [body] is the cursor just past the
   opening brace, [member_start] where the broken member began: a member
   that failed on its own first token leaves the cursor there, so the cursor
   always moves past that token first. *)
let resync_member st body member_start starts =
  let must_move = ref (Emo_lexer.Stream.position st.stream = member_start) in
  let rec loop depth =
    if at_eof st then ()
    else if
      (not !must_move) && depth = 0
      && (at_op st Tok.RBrace || (newline_before st && starts (kind st)))
    then ()
    else (
      must_move := false;
      let k = kind st in
      ignore (advance st);
      match k with
      | Tok.Op Tok.LBrace -> loop (depth + 1)
      | Tok.Op Tok.RBrace -> loop (depth - 1)
      | _ -> loop depth)
  in
  loop (opened_braces st body)

(* The members of a brace-bodied declaration, one per line. A member that
   fails does not cost the body its other members: the diagnostic is set
   down, the cursor skips to where the next member starts, and the loop
   goes on, so the rest of the body is still read for its own errors. The
   declaration then fails on the first of them — the others ride after it
   in [st.pending] — and takes none of its members with it, an incomplete
   declaration being no declaration to check; its closing brace is left for
   the caller's resync. [body] is the cursor just past the opening brace,
   [starts] says which keywords open a member, [separated] and [found] word
   the body-shape diagnostics, and [parse] reads one member — or the
   several a member form expands to, oldest first. Answers the members
   that parsed, oldest first. *)
let parse_members st body starts separated found parse =
  let members = ref [] in
  let first_failure = ref None in
  let later = ref [] in
  let member_start = ref 0 in
  let rec loop first =
    if at_op st Tok.RBrace || at_eof st then ()
    else (
      member_start := Emo_lexer.Stream.position st.stream;
      if (not first) && not (newline_before st) then
        error "E2001" (span st) separated;
      (match kind st with
      | k when starts k ->
          (* the batch arrives oldest first; the accumulator runs newest
             first and is reversed once at the end *)
          members := List.rev (parse st) @ !members
      | t -> error "E2001" (span st) (found t));
      loop false)
  in
  let rec run first =
    match loop first with
    | () -> ()
    | exception Error diagnostic ->
        (match !first_failure with
        | None -> first_failure := Some diagnostic
        | Some _ -> later := diagnostic :: !later);
        (* the next member stands on its own line, whatever mode the broken
           one was in when it failed *)
        st.in_init <- false;
        st.brace_opens_body <- false;
        st.in_valued_function <- false;
        resync_member st body !member_start starts;
        run false
  in
  run true;
  (match !first_failure with
  | None -> ()
  | Some first ->
      st.pending := List.rev !later @ !(st.pending);
      raise (Error first));
  List.rev !members

(* The `Exception` construction a raise carries: `:raise`'s rewrite, and
   the `:when` error arm's where no return can take the error. *)
let exception_call fresh_span constructor args =
  node (fresh_span ())
    (Ast.Call
       ( node (fresh_span ())
           (Ast.Member
              (node (fresh_span ()) (Ast.Type_ident "Exception"), constructor)),
         args ))

(* Synthetic spans for a sugar's fabricated nodes, anchored at the form's
   own `:`. The checker keys the type table by (file, start, stop), so
   synthetic nodes sharing a span with a real one would overwrite its
   type. The offsets sit in the same reserved high range as every sugar's,
   disjoint from every real node; file, line, and column stay the `:`'s,
   so diagnostics point where the sugar was written. A [salt] separates
   fields that share one anchor — a `:field` line's comma pairs — each
   ordinal owning its own window of offsets. *)
let synth_spans ?(salt = 0) anchor =
  let synth = ref 0 in
  fun () ->
    incr synth;
    let start =
      0x4000_0000 + (anchor.Emo_support.Span.stop lsl 8) + (salt lsl 4) + !synth
    in
    Emo_support.Span.make ~file:anchor.Emo_support.Span.file
      ~line:anchor.Emo_support.Span.line ~col:anchor.Emo_support.Span.col
      ~start ~stop:start

(* What the reader wrote over a span, on one line: a run of whitespace folds
   into one space, so a call whose arguments span lines still reads as a call
   inside a hint. A span that does not lie inside the source answers
   [fallback]. *)
let source_spelling ~source ~fallback (span : Emo_support.Span.t) : string =
  let open Emo_support.Span in
  let n = String.length source in
  if span.start < 0 || span.stop > n || span.stop <= span.start then fallback
  else
    let buf = Buffer.create (span.stop - span.start) in
    let space = ref false in
    String.iteri
      (fun i c ->
        if i >= span.start && i < span.stop then
          if c = ' ' || c = '\t' || c = '\n' || c = '\r' then space := true
          else (
            if !space && Buffer.length buf > 0 then Buffer.add_char buf ' ';
            space := false;
            Buffer.add_char buf c))
      source;
    let folded = Buffer.contents buf in
    if folded = "" then fallback else folded

(* The names a sugar's expansion must not reuse: every identifier the
   user's own iterable and body mention or bind, so a generated name can
   never shadow one the reader wrote. *)
let rec expr_idents acc (e : Ast.expr) : string list =
  match e.Ast.desc with
  | Ast.Int64 _ | Ast.Byte _ | Ast.Float _ | Ast.Char _ | Ast.Bool _
  | Ast.String _ | Ast.Type_ident _ | Ast.Self ->
      acc
  | Ast.Ident n -> n :: acc
  | Ast.Interpolated parts ->
      List.fold_left
        (fun acc part ->
          match part with
          | Ast.Part_expr e -> expr_idents acc e
          | Ast.Literal_text _ -> acc)
        acc parts
  | Ast.Member (base, _) -> expr_idents acc base
  | Ast.Index (base, index) -> expr_idents (expr_idents acc base) index
  | Ast.Call (callee, args) ->
      List.fold_left
        (fun acc (arg : Ast.arg) -> expr_idents acc arg.Ast.arg_value)
        (expr_idents acc callee) args
  | Ast.Arrow_block (params, body) ->
      let acc =
        List.fold_left
          (fun acc (p : Ast.param) -> p.Ast.param_name :: acc)
          acc params
      in
      List.fold_left stmt_idents acc body
  | Ast.Tuple es | Ast.Array_literal es -> List.fold_left expr_idents acc es
  | Ast.Map_literal entries ->
      List.fold_left
        (fun acc (k, v) -> expr_idents (expr_idents acc k) v)
        acc entries
  | Ast.Unary (_, x) | Ast.Do x -> expr_idents acc x
  | Ast.Binary (_, l, r) -> expr_idents (expr_idents acc l) r
  | Ast.If_expr { cond; then_expr; else_expr } ->
      expr_idents (expr_idents (expr_idents acc cond) then_expr) else_expr
  | Ast.Quote q ->
      List.fold_left (fun acc (_, hole) -> expr_idents acc hole) acc q.Ast.holes

and stmt_idents acc (s : Ast.stmt) : string list =
  match s.Ast.stmt_desc with
  | Ast.Expr_stmt e -> expr_idents acc e
  | Ast.Binding { pattern; init; _ } ->
      expr_idents (pattern_idents acc pattern) init
  | Ast.Assign { target; value; _ } ->
      expr_idents (expr_idents acc target) value
  | Ast.Return None -> acc
  | Ast.Return (Some e) | Ast.Raise e -> expr_idents acc e
  | Ast.If { cond; then_body; else_body } -> (
      let acc = expr_idents acc cond in
      let acc = List.fold_left stmt_idents acc then_body in
      match else_body with
      | Some body -> List.fold_left stmt_idents acc body
      | None -> acc)
  | Ast.While { cond; body } ->
      List.fold_left stmt_idents (expr_idents acc cond) body
  | Ast.For { init; cond; post; body } ->
      List.fold_left stmt_idents
        (expr_idents (stmt_idents (stmt_idents acc init) post) cond)
        body
  | Ast.Break | Ast.Continue -> acc
  | Ast.Case { scrutinee; branches } ->
      List.fold_left branch_idents (expr_idents acc scrutinee) branches
  | Ast.Receive branches -> List.fold_left branch_idents acc branches
  | Ast.Send { target; message } -> expr_idents (expr_idents acc target) message

and branch_idents acc (b : Ast.branch) : string list =
  let acc = pattern_idents acc b.Ast.pattern in
  let acc =
    match b.Ast.guard with Some g -> expr_idents acc g | None -> acc
  in
  List.fold_left stmt_idents acc b.Ast.body

and pattern_idents acc (p : Ast.pattern) : string list =
  match p.Ast.pattern_desc with
  | Ast.Pattern_binding n -> n :: acc
  | Ast.Pattern_literal _ | Ast.Enum_member _ | Ast.Enum_member_shorthand _
  | Ast.Wildcard ->
      acc
  | Ast.Tuple_pattern ps -> List.fold_left pattern_idents acc ps

let foreach_fresh used base =
  let rec go k =
    let n = if k = 0 then base else Printf.sprintf "%s_%d" base k in
    if List.mem n used then go (k + 1) else n
  in
  go 0

let comparison_binop = function
  | Tok.Eq -> Some Ast.Eq
  | Tok.Ne -> Some Ast.Ne
  | Tok.Lt -> Some Ast.Lt
  | Tok.Le -> Some Ast.Le
  | Tok.Gt -> Some Ast.Gt
  | Tok.Ge -> Some Ast.Ge
  | _ -> None

let is_comparison_op = function
  | Tok.Eq | Tok.Ne | Tok.Lt | Tok.Le | Tok.Gt | Tok.Ge -> true
  | _ -> false

let rec parse_expr st = parse_or st

and parse_or st =
  let left = ref (parse_and st) in
  while at_op st Tok.OrOr do
    let op_span = (advance st).Tok.span in
    let right = parse_and st in
    left :=
      node
        (merge_span (merge_span !left.Ast.span op_span) right.Ast.span)
        (Ast.Binary (Ast.Or, !left, right))
  done;
  !left

and parse_and st =
  let left = ref (parse_comparison st) in
  while at_op st Tok.AndAnd do
    let op_span = (advance st).Tok.span in
    let right = parse_comparison st in
    left :=
      node
        (merge_span (merge_span !left.Ast.span op_span) right.Ast.span)
        (Ast.Binary (Ast.And, !left, right))
  done;
  !left

and parse_comparison st =
  let left = parse_additive st in
  match kind st with
  | Tok.Op op when is_comparison_op op ->
      let binop =
        match comparison_binop op with Some b -> b | None -> assert false
      in
      let op_span = (advance st).Tok.span in
      let right = parse_additive st in
      (match kind st with
      | Tok.Op op2 when is_comparison_op op2 ->
          error "E2002" (span st) "comparisons do not chain"
            ~hint:"combine separate comparisons with `&&`"
      | _ -> ());
      node
        (merge_span (merge_span left.Ast.span op_span) right.Ast.span)
        (Ast.Binary (binop, left, right))
  | _ -> left

and parse_additive st =
  let left = ref (parse_multiplicative st) in
  let step () =
    let op, op_span =
      match kind st with
      | Tok.Op Tok.Plus -> (Ast.Add, (advance st).Tok.span)
      | Tok.Op Tok.Minus -> (Ast.Sub, (advance st).Tok.span)
      | Tok.Op Tok.Amp -> (Ast.Bit_and, (advance st).Tok.span)
      | Tok.Op Tok.Pipe -> (Ast.Bit_or, (advance st).Tok.span)
      | Tok.Op Tok.Caret -> (Ast.Bit_xor, (advance st).Tok.span)
      | _ -> assert false
    in
    let right = parse_multiplicative st in
    left :=
      node
        (merge_span (merge_span !left.Ast.span op_span) right.Ast.span)
        (Ast.Binary (op, !left, right))
  in
  while
    at_op st Tok.Plus || at_op st Tok.Minus || at_op st Tok.Amp
    || at_op st Tok.Pipe || at_op st Tok.Caret
  do
    step ()
  done;
  !left

and parse_multiplicative st =
  let left = ref (parse_unary st) in
  let step () =
    let op, op_span =
      match kind st with
      | Tok.Op Tok.Star -> (Ast.Mul, (advance st).Tok.span)
      | Tok.Op Tok.Slash -> (Ast.Div, (advance st).Tok.span)
      | Tok.Op Tok.Percent -> (Ast.Mod, (advance st).Tok.span)
      | Tok.Op Tok.LtLt -> (Ast.Shl, (advance st).Tok.span)
      | Tok.Op Tok.GtGt -> (Ast.Shr, (advance st).Tok.span)
      | _ -> assert false
    in
    let right = parse_unary st in
    left :=
      node
        (merge_span (merge_span !left.Ast.span op_span) right.Ast.span)
        (Ast.Binary (op, !left, right))
  in
  while
    at_op st Tok.Star || at_op st Tok.Slash || at_op st Tok.Percent
    || at_op st Tok.LtLt || at_op st Tok.GtGt
  do
    step ()
  done;
  !left

and parse_unary st =
  match kind st with
  | Tok.Op Tok.Not ->
      let op_span = (advance st).Tok.span in
      let operand = parse_unary st in
      node (merge_span op_span operand.Ast.span) (Ast.Unary (Ast.Not, operand))
  | Tok.Op Tok.Minus ->
      let op_span = (advance st).Tok.span in
      let operand = parse_unary st in
      node (merge_span op_span operand.Ast.span) (Ast.Unary (Ast.Neg, operand))
  | Tok.Op Tok.Tilde ->
      let op_span = (advance st).Tok.span in
      let operand = parse_unary st in
      node
        (merge_span op_span operand.Ast.span)
        (Ast.Unary (Ast.Bit_not, operand))
  | _ -> parse_postfix st

and parse_postfix st =
  let e = ref (parse_primary st) in
  let continue = ref true in
  while !continue do
    match kind st with
    | Tok.Op Tok.Dot -> (
        (* A `.` on a later line continues the chain, so long method
           chains can align their dots. `(` and `[` stay on the same
           line so a fresh statement never fuses into the one above. *)
        advance st |> ignore;
        match kind st with
        | Tok.Lower_ident name ->
            let name_span = (advance st).Tok.span in
            e := node (merge_span !e.Ast.span name_span) (Ast.Member (!e, name))
        | Tok.Upper_ident name ->
            (* A module-qualified type segment: `sync.WaitGroup.new`,
               `plot.Scale.linear`. *)
            let name_span = (advance st).Tok.span in
            e := node (merge_span !e.Ast.span name_span) (Ast.Member (!e, name))
        | t ->
            error "E2001" (span st)
              (Printf.sprintf "expected a member name after `.`, found %s"
                 (describe_kind t)))
    | Tok.Op Tok.LBracket when not (newline_before st) ->
        advance st |> ignore;
        let index = parse_expr st in
        let close_span = span st in
        expect_op st Tok.RBracket "`]`";
        e := node (merge_span !e.Ast.span close_span) (Ast.Index (!e, index))
    | Tok.Op Tok.LBrace
      when (not (newline_before st)) && (not st.brace_opens_body) && st.manifest
      -> (
        (* The manifest profile alone keeps the bare brace: `package { ... }`
           and `deps { ... }` are configuration blocks — data, not anonymous
           functions. *)
        let lbrace_span = span st in
        let body, close_span = parse_block st in
        let block =
          node (merge_span lbrace_span close_span) (Ast.Arrow_block ([], body))
        in
        let attach_args args =
          args @ [ { Ast.arg_name = None; arg_value = block } ]
        in
        e :=
          match !e.Ast.desc with
          | Ast.Call (callee, args) ->
              let span' = merge_span !e.Ast.span close_span in
              node span' (Ast.Call (callee, attach_args args))
          | _ ->
              node
                (merge_span !e.Ast.span close_span)
                (Ast.Call (!e, attach_args [])))
    | Tok.Op Tok.LBrace
      when (not (newline_before st)) && not st.brace_opens_body ->
        (* The hint quotes the reader's own call: `time.tick(1.0) { ... }` is
           told to write `time.tick(1.0) -> { ... }`. A brace after a bare
           name needs the call's parentheses as well. *)
        let fallback = "call" in
        let spelled =
          match !e.Ast.desc with
          | Ast.Call _ ->
              source_spelling ~source:st.source ~fallback !e.Ast.span
          | _ -> source_spelling ~source:st.source ~fallback !e.Ast.span ^ "()"
        in
        error "E2040" (span st) "an anonymous function starts with `->`"
          ~hint:
            (Printf.sprintf
               "write `%s -> { ... }`; with parameters, `%s -> (x Int64) { ... \
                }`"
               spelled spelled)
    | Tok.Op Tok.LParen when not (newline_before st) -> (
        let lparen = peek st in
        if
          lparen.Tok.span.Emo_support.Span.start
          > !e.Ast.span.Emo_support.Span.stop
        then
          error "E2003" lparen.Tok.span "call parentheses must touch the callee"
            ~hint:"write `f(a)`, never `f (a)`";
        advance st |> ignore;
        let args = parse_args st in
        let close_span = span st in
        expect_op st Tok.RParen "`)`" |> ignore;
        let call =
          node (merge_span !e.Ast.span close_span) (Ast.Call (!e, args))
        in
        e :=
          match kind st with
          | Tok.Op Tok.Arrow when not (newline_before st) ->
              let arrow_span = span st in
              advance st |> ignore;
              let block = parse_arrow_block st arrow_span in
              node
                (merge_span call.Ast.span block.Ast.span)
                (Ast.Call
                   (!e, args @ [ { Ast.arg_name = None; arg_value = block } ]))
          | _ -> call)
    | _ -> continue := false
  done;
  !e

and parse_primary st =
  let tok = peek st in
  match tok.Tok.kind with
  | Tok.Int64 n ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Int64 n)
  | Tok.Byte n ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Byte n)
  | Tok.Float f ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Float f)
  | Tok.Char c ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Char c)
  | Tok.True ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Bool true)
  | Tok.False ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Bool false)
  | Tok.Lower_ident "quote" -> (
      (* `quote { ... }` — the macro template (docs/macros.md). A
         contextual spelling in operand-start positions only: an
         assignment, an argument list, a binding, or after `return`/`do`/
         an arrow. Everywhere else — the standard library's JSON escaper,
         sql's `== quote {` ending an `if` condition — `quote` stays an
         ordinary name and the brace belongs to the construct around it.
         The same contextual rule `foreign` takes at item position. *)
      let brace_ahead () =
        let next = Emo_lexer.Stream.peek_ahead st.stream 1 in
        next.Tok.kind = Tok.Op Tok.LBrace && not next.Tok.newline_before
      in
      (* every seat is checked against the brace: `return quote(...)` —
         the standard library's JSON escaper call — is ordinary code, and
         `return quote { ... }` is the template *)
      match st.prev_kind with
      | Some
          (Tok.Op
             (Tok.Assign | Tok.LParen | Tok.LBracket | Tok.Comma | Tok.Arrow))
      | Some (Tok.Keyword (Tok.Return | Tok.Do))
        when brace_ahead () ->
          parse_quote st tok
      | _ ->
          advance st |> ignore;
          node tok.Tok.span (Ast.Ident "quote"))
  | Tok.Lower_ident s ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Ident s)
  | Tok.Upper_ident s ->
      advance st |> ignore;
      node tok.Tok.span (Ast.Type_ident s)
  | Tok.Keyword Tok.Self ->
      advance st |> ignore;
      node tok.Tok.span Ast.Self
  | Tok.Keyword Tok.Emo ->
      (* `emo.` heads the compiler's runtime namespace (`emo.file_read`);
         a bare `emo` still opens a function group, so the dot decides. *)
      let next = Emo_lexer.Stream.peek_ahead st.stream 1 in
      if next.Tok.kind = Tok.Op Tok.Dot && not next.Tok.newline_before then (
        advance st |> ignore;
        node tok.Tok.span (Ast.Ident "emo"))
      else
        error "E2028" tok.Tok.span
          "`emo` is not a value; call the method directly on its receiver"
          ~hint:"`emo Name { ... }` declares a function group"
  | Tok.String_chunk _ | Tok.String_end | Tok.Interp_open -> parse_string st
  | Tok.Keyword Tok.Do -> (
      advance st |> ignore;
      let operand = parse_unary st in
      match operand.Ast.desc with
      | Ast.Call _ ->
          node (merge_span tok.Tok.span operand.Ast.span) (Ast.Do operand)
      | _ ->
          error "E2008" (span st) "the operand of `do` must be a call"
            ~hint:"write `do task(x)`")
  | Tok.Op Tok.Arrow ->
      let arrow_span = tok.Tok.span in
      advance st |> ignore;
      parse_arrow_block st arrow_span
  | Tok.Keyword Tok.If -> parse_if_expr st
  | Tok.Op Tok.LBracket ->
      let open_span = (advance st).Tok.span in
      if at_op st Tok.RBracket then
        let close_span = (advance st).Tok.span in
        node (merge_span open_span close_span) (Ast.Array_literal [])
      else
        let elems = ref [ parse_expr st ] in
        while at_op st Tok.Comma do
          advance st |> ignore;
          if at_op st Tok.RBracket then
            error "E2004" (span st) "arrays do not take a trailing comma";
          elems := parse_expr st :: !elems
        done;
        let close_span = span st in
        expect_op st Tok.RBracket "`]`" |> ignore;
        node
          (merge_span open_span close_span)
          (Ast.Array_literal (List.rev !elems))
  | Tok.Op Tok.LBrace ->
      (* A map literal. A block always follows `->`, so a `{` in operand
         position is unambiguously a map. *)
      let open_span = (advance st).Tok.span in
      if at_op st Tok.RBrace then
        let close_span = (advance st).Tok.span in
        node (merge_span open_span close_span) (Ast.Map_literal [])
      else
        let entries = ref [] in
        let rec loop () =
          let key = parse_expr st in
          expect_op st Tok.Colon "`:`"
            ~hint:"a map entry is written `key: value`"
          |> ignore;
          let value = parse_expr st in
          entries := (key, value) :: !entries;
          if at_op st Tok.Comma then (
            advance st |> ignore;
            if at_op st Tok.RBrace then
              error "E2004" (span st) "maps do not take a trailing comma";
            loop ())
        in
        loop ();
        let close_span = span st in
        expect_op st Tok.RBrace "`}`" |> ignore;
        node
          (merge_span open_span close_span)
          (Ast.Map_literal (List.rev !entries))
  | Tok.Op Tok.LParen -> parse_paren st
  | Tok.Op Tok.Semi ->
      error "E2025" (span st)
        "`;` separates a `for` header's clauses; it has no use outside one"
  | t ->
      error "E2001" (span st)
        (Printf.sprintf "expected an expression, found %s" (describe_kind t))

(* The quote's hole placeholders are compiler-owned spellings no source
   name may borrow; the counter makes them unique across the compilation.
   `quote { ... }` — the macro author's template (docs/macros.md). The
   body parses as ordinary items over the quote's own token stream, so the
   tree carries the file's real spans; each `${expr}` hole parses in place
   and leaves a placeholder identifier standing in the stream, which the
   evaluator substitutes with the hole's syntax tree at expansion time.
   Holes splice expression trees — declaration structure (a def's name,
   parameters, result) stays with the Syntax constructors. *)
and quote_hole_counter = ref 0

and parse_quote st tok =
  advance st |> ignore;
  expect_op st Tok.LBrace "`{`" ~hint:"a quote wraps its template in braces"
  |> ignore;
  let holes = ref [] in
  let frags = ref [] in
  let depth = ref 0 in
  let push t = frags := t :: !frags in
  let rec collect () =
    match kind st with
    | Tok.Op Tok.RBrace when !depth = 0 -> advance st |> ignore
    | Tok.Op Tok.LBrace ->
        incr depth;
        push (peek st);
        advance st |> ignore;
        collect ()
    | Tok.Op Tok.RBrace ->
        decr depth;
        push (peek st);
        advance st |> ignore;
        collect ()
    | Tok.Interp_open ->
        let open_span = (advance st).Tok.span in
        let hole = parse_expr st in
        if at_op st Tok.RBrace then (
          let close_tok = advance st in
          incr quote_hole_counter;
          let ph = Printf.sprintf "__emo_quote_%d" !quote_hole_counter in
          holes := (ph, hole) :: !holes;
          (* the placeholder spans the whole `${...}` hole, so the source
             rules that read token adjacency — a call's parentheses touching
             its callee — see the hole as one token *)
          push
            {
              Tok.kind = Tok.Lower_ident ph;
              span = Emo_support.Span.merge open_span close_tok.Tok.span;
              newline_before = false;
            };
          collect ())
        else error "E2036" (span st) "a quote hole closes with `}`"
    | Tok.Eof ->
        error "E2036" tok.Tok.span "the quote never closes — `}` missing"
    | _ ->
        let t = peek st in
        (match t.Tok.kind with
        | Tok.Lower_ident n
          when String.length n >= 12 && String.sub n 0 12 = "__emo_quote_" ->
            error "E2036" t.Tok.span
              "this spelling is reserved for the quote's hole placeholders"
        | _ -> ());
        push t;
        advance st |> ignore;
        collect ()
  in
  collect ();
  let toks =
    Array.append
      (Array.of_list (List.rev !frags))
      [| { Tok.kind = Tok.Eof; span = tok.Tok.span; newline_before = true } |]
  in
  let sub = { st with stream = Emo_lexer.Stream.of_array toks } in
  let items = ref [] in
  let rec loop_items () =
    if at_eof sub then ()
    else
      match parse_item sub with
      | item ->
          items := item :: !items;
          loop_items ()
      | exception Error d -> raise (Error d)
      | exception Emo_lexer.Error d -> raise (Emo_lexer.Error d)
  in
  loop_items ();
  node
    (merge_span tok.Tok.span tok.Tok.span)
    (Ast.Quote
       {
         quote_span = tok.Tok.span;
         template = List.rev !items;
         holes = List.rev !holes;
       })

and parse_if_expr st =
  (* `if <cond> { <exp> } else { <exp> }` in expression position. The
     whole construct must stay on one line — token lines are monotonic,
     so comparing the `if` line with the else branch's closing brace
     catches every break. *)
  let if_span = span st in
  let if_line = if_span.Emo_support.Span.line in
  advance st |> ignore;
  st.brace_opens_body <- true;
  let cond = parse_expr st in
  st.brace_opens_body <- false;
  let then_expr, _ = parse_if_expr_branch st if_line "the `if`" in
  (match kind st with
  | Tok.Keyword Tok.Else -> ()
  | _ ->
      error "E2024" (span st) "an if expression requires an `else` branch"
        ~hint:"write `if cond { a } else { b }`");
  if newline_before st then
    error "E2024" (span st) "an if expression must fit on one line"
      ~hint:"write `} else {`";
  advance st |> ignore;
  let else_expr, close_span = parse_if_expr_branch st if_line "the `else`" in
  node
    (merge_span if_span close_span)
    (Ast.If_expr { cond; then_expr; else_expr })

and parse_if_expr_branch st if_line which =
  if not (at_op st Tok.LBrace) then
    error "E2024" (span st)
      (Printf.sprintf "%s branch of an if expression must open with `{`" which);
  let open_span = (advance st).Tok.span in
  if at_op st Tok.RBrace then
    error "E2024" (span st)
      "a branch of an if expression holds exactly one expression";
  let e = parse_expr st in
  if not (at_op st Tok.RBrace) then
    error "E2024" (span st)
      "a branch of an if expression holds exactly one expression"
      ~hint:"for multiple statements, use the `if` statement form";
  let close_span = (advance st).Tok.span in
  ignore open_span;
  if close_span.Emo_support.Span.line <> if_line then
    error "E2024" close_span "an if expression must fit on one line"
      ~hint:"bind the value to a const on one line, or use an `if` statement";
  (e, close_span)

and parse_paren st =
  let tok = peek st in
  let open_span = (advance st).Tok.span in
  if at_op st Tok.RParen then
    let close_span = (advance st).Tok.span in
    node (merge_span open_span close_span) (Ast.Tuple [])
  else
    let first = parse_expr st in
    if at_op st Tok.Comma then (
      let elems = ref [ first ] in
      while at_op st Tok.Comma do
        advance st |> ignore;
        if at_op st Tok.RParen then
          error "E2004" (span st) "tuples do not take a trailing comma"
            ~hint:"the one-element tuple is written `(a)`";
        elems := parse_expr st :: !elems
      done;
      let close_span = span st in
      expect_op st Tok.RParen "`)`" |> ignore;
      node (merge_span open_span close_span) (Ast.Tuple (List.rev !elems)))
    else
      let close_span = span st in
      expect_op st Tok.RParen "`)`" |> ignore;
      match first.Ast.desc with
      | Binary _ | Unary _ | If_expr _ -> first
      | Tuple _ ->
          (* A `(` directly opening onto a `(` wraps a tuple for no
             readable reason — the pair argument to `Map.new` needs no
             outer paren, and a lone value binds to a name first. *)
          error "E1009" tok.Tok.span "a `(` cannot directly follow another `(`"
            ~hint:"bind the inner value to a name first"
      | _ -> node (merge_span open_span close_span) (Ast.Tuple [ first ])

and parse_args st =
  if at_op st Tok.RParen then []
  else
    let args = ref [] in
    let rec loop () =
      let name =
        match kind st with
        | Tok.Lower_ident n
          when (Emo_lexer.Stream.peek_ahead st.stream 1).Tok.kind
               = Tok.Op Tok.Colon ->
            advance st |> ignore;
            advance st |> ignore;
            Some n
        | _ -> None
      in
      let value = parse_expr st in
      args := { Ast.arg_name = name; arg_value = value } :: !args;
      if at_op st Tok.Comma then (
        advance st |> ignore;
        if at_op st Tok.RParen then
          error "E2003" (span st) "argument lists do not take a trailing comma";
        loop ())
    in
    loop ();
    List.rev !args

and parse_block st =
  if at_op st Tok.Semi then
    error "E2025" (span st)
      "`;` separates a `for` header's clauses; it has no use outside one";
  expect_op st Tok.LBrace "`{`" |> ignore;
  let stmts = ref [] in
  let rec loop () =
    if at_op st Tok.RBrace || at_eof st then ()
    else (
      stmts := parse_stmt st :: !stmts;
      loop ())
  in
  loop ();
  if at_eof st then error "E2001" (span st) "expected `}`, found end of input";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  (List.rev !stmts, close_span)

and parse_stmt st =
  let start_span = span st in
  match kind st with
  | Tok.Directive _ ->
      error "E2031" (span st)
        "a directive attaches to a top-level declaration — inside a body it \
         has no meaning"
  | Tok.Keyword Tok.If ->
      advance st |> ignore;
      st.brace_opens_body <- true;
      let cond = parse_expr st in
      st.brace_opens_body <- false;
      if at_op st Tok.LBrace && newline_before st then
        error "E2001" (span st)
          "the `if` body must open on the condition's line";
      let then_body, _ = parse_block st in
      let else_body =
        match kind st with
        | Tok.Keyword Tok.Else ->
            if newline_before st then
              error "E2005" (span st)
                "`else` must stay on the closing brace's line"
                ~hint:"write `} else {`";
            advance st |> ignore;
            let body, _ = parse_block st in
            Some body
        | _ -> None
      in
      stmt start_span (Ast.If { cond; then_body; else_body })
  | Tok.Keyword ((Tok.Const | Tok.Var) as kw) ->
      advance st |> ignore;
      let mutable_ = kw = Tok.Var in
      let pattern = binding_pattern st in
      let annotation = binding_annotation st in
      expect_op st Tok.Assign "`=`" |> ignore;
      if at_eof st || newline_before st then
        error "E2002" (span st)
          "the binding's initializer must stay on the `=`'s line";
      let init = parse_expr st in
      end_statement st;
      stmt start_span (Ast.Binding { mutable_; pattern; annotation; init })
  | Tok.Keyword Tok.While ->
      advance st |> ignore;
      st.brace_opens_body <- true;
      let cond = parse_expr st in
      st.brace_opens_body <- false;
      if at_op st Tok.LBrace && newline_before st then
        error "E2001" (span st)
          "the `while` body must open on the condition's line";
      let body, _ = parse_block st in
      stmt start_span (Ast.While { cond; body })
  | Tok.Keyword Tok.For ->
      advance st |> ignore;
      (* Every clause parses as a header, so the `{` after the last one
         opens the body. *)
      st.brace_opens_body <- true;
      let init = parse_for_init st in
      expect_op st Tok.Semi "`;`"
        ~hint:"the `for` header takes three `;`-separated clauses"
      |> ignore;
      if at_op st Tok.Semi then
        error "E2026" (span st) "the `for` header's condition clause is missing"
          ~hint:"the header is `var i = 0; i < n; i = i + 1`";
      let cond = parse_expr st in
      expect_op st Tok.Semi "`;`"
        ~hint:"the `for` header takes three `;`-separated clauses"
      |> ignore;
      let post = parse_for_post st in
      st.brace_opens_body <- false;
      if at_op st Tok.LBrace && newline_before st then
        error "E2001" (span st) "the `for` body must open on the header's line";
      let body, close_span = parse_block st in
      stmt
        (merge_span start_span close_span)
        (Ast.For { init; cond; post; body })
  | Tok.Keyword Tok.Break ->
      advance st |> ignore;
      expect_bare st "break";
      stmt start_span Ast.Break
  | Tok.Keyword Tok.Continue ->
      advance st |> ignore;
      expect_bare st "continue";
      stmt start_span Ast.Continue
  | Tok.Keyword Tok.Case ->
      advance st |> ignore;
      st.brace_opens_body <- true;
      let scrutinee = parse_expr st in
      st.brace_opens_body <- false;
      if at_op st Tok.LBrace && newline_before st then
        error "E2001" (span st)
          "the `case` branches must open on the scrutinee's line";
      expect_op st Tok.LBrace "`{`" |> ignore;
      let branches = parse_branches ~wildcard_fallback:false st in
      expect_op st Tok.RBrace "`}`" |> ignore;
      stmt start_span (Ast.Case { scrutinee; branches })
  | Tok.Keyword Tok.Receive ->
      advance st |> ignore;
      expect_op st Tok.LBrace "`{`" |> ignore;
      let branches = parse_branches ~wildcard_fallback:true st in
      expect_op st Tok.RBrace "`}`" |> ignore;
      stmt start_span (Ast.Receive branches)
  | Tok.Keyword Tok.Return ->
      advance st |> ignore;
      if at_op st Tok.RBrace || at_eof st || newline_before st then
        stmt start_span (Ast.Return None)
      else
        let e = parse_expr st in
        end_statement st;
        stmt start_span (Ast.Return (Some e))
  | Tok.Keyword Tok.Raise ->
      advance st |> ignore;
      if at_eof st || newline_before st then
        error "E2023" (span st) "`raise` needs an expression"
          ~hint:"raise an exception instance, e.g. `raise Exception.new(...)`";
      let e = parse_expr st in
      end_statement st;
      stmt start_span (Ast.Raise e)
  | Tok.Op Tok.Colon -> parse_sugar st
  | Tok.Lower_ident "require"
    when let next = Emo_lexer.Stream.peek_ahead st.stream 1 in
         (not next.Tok.newline_before)
         &&
         match next.Tok.kind with
         | Tok.String_chunk _ | Tok.String_end | Tok.Interp_open -> true
         | _ -> false ->
      error "E2009" start_span "`require` is not a keyword"
        ~hint:"use `import` to bring a package into scope"
  | _ ->
      let e = parse_expr st in
      let stmt_desc =
        match kind st with
        | Tok.Op Tok.Send when not (newline_before st) ->
            advance st |> ignore;
            let message = parse_expr st in
            end_statement st;
            Ast.Send { target = e; message }
        | Tok.Op Tok.Assign when not (newline_before st) ->
            advance st |> ignore;
            check_assign_target st ~allow_string:st.manifest e;
            let value = parse_expr st in
            end_statement st;
            Ast.Assign { target = e; annotation = None; value }
        | _
          when (not (newline_before st))
               && starts_type st
               && match e.Ast.desc with Ast.Member _ -> true | _ -> false ->
            let annotation = parse_type_decl st in
            expect_op st Tok.Assign "`=`" |> ignore;
            check_assign_target st ~allow_string:st.manifest e;
            let value = parse_expr st in
            end_statement st;
            Ast.Assign { target = e; annotation = Some annotation; value }
        | _ ->
            end_statement st;
            Ast.Expr_stmt e
      in
      stmt start_span stmt_desc

(* The sugar table: `:name` with the name an ordinary identifier, or a
   keyword the sugar borrows (the colon pairs with it, nothing new is
   reserved). `chain` rewrites to nested cases, `foreach` to a `for`
   over indices, `raise` to a `raise` of the built-in exception
   constructor, and `when` to a case whose error arm returns the
   error. *)
and parse_sugar st =
  let colon_tok = advance st in
  let name_tok = advance st in
  let name =
    match name_tok.Tok.kind with
    | Tok.Lower_ident n -> n
    | Tok.Keyword k -> keyword_spelling k
    | t ->
        error "E2037" name_tok.Tok.span
          (Printf.sprintf "expected a sugar name after `:`, found %s"
             (describe_kind t))
  in
  match name with
  | "chain" -> parse_chain st
  | "foreach" -> parse_foreach st colon_tok
  | "raise" -> parse_raise st colon_tok
  | "when" -> parse_when st colon_tok
  | _ ->
      error "E2037" colon_tok.Tok.span
        (Printf.sprintf "unknown sugar form `:%s`" name)
        ~hint:
          "the sugar namespace holds `:chain`, `:foreach`, `:raise`, and \
           `:when`"

(* `:raise` — the raise sugar: `:raise "bug"` rewrites to
   `raise Exception.new(message: "bug")`, and the two-expression form
   `:raise "bug", {}` to `raise Exception.with_data(message: "bug",
   data: {})`. The word is the raise keyword itself — the sugar borrows
   it, it does not stay an identifier. The checker reads the rewritten
   call like a hand-written one: a non-String message is the
   constructor's E4004, a non-Map data the same. *)
and parse_raise st colon_tok =
  if at_eof st || newline_before st then
    error "E2023" (span st) "`:raise` needs a message"
      ~hint:
        "write `:raise \"bug\"`, or `:raise \"bug\", {}` to carry a data map";
  let message = parse_expr st in
  let data =
    match kind st with
    | Tok.Op Tok.Comma when not (newline_before st) ->
        advance st |> ignore;
        if at_eof st || newline_before st then
          error "E2023" (span st)
            "the data map must stay on the `:raise`'s line";
        Some (parse_expr st)
    | _ -> None
  in
  end_statement st;
  let fresh_span = synth_spans colon_tok.Tok.span in
  let constructor = match data with None -> "new" | Some _ -> "with_data" in
  let args =
    { Ast.arg_name = Some "message"; arg_value = message }
    ::
    (match data with
    | Some d -> [ { Ast.arg_name = Some "data"; arg_value = d } ]
    | None -> [])
  in
  let last_expr = match data with Some d -> d | None -> message in
  let raise_expr = exception_call fresh_span constructor args in
  stmt (merge_span colon_tok.Tok.span last_expr.Ast.span) (Ast.Raise raise_expr)

(* `:when` — the single-step success sugar: `:when e { p then { body } }`
   rewrites to a `case` over `e` whose success arm carries `p` and whose
   error arm hands the failure on, so the body runs only on `(R.ok, _)`.
   Where a `return` carries a value — a def that declares a return type,
   an arrow block — the arm returns the error unchanged; anywhere else, a
   module's top level or a Void def, the arm raises it, the `:raise`
   rewrite — the failure is never dropped. The word is the branch-guard
   keyword itself — the sugar borrows it, it does not stay
   identifier-only. *)
and parse_when st colon_tok =
  st.brace_opens_body <- true;
  let scrutinee = parse_expr st in
  st.brace_opens_body <- false;
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st) "the when's arm must open on the scrutinee's line";
  expect_op st Tok.LBrace "`{`" |> ignore;
  if at_op st Tok.RBrace then
    error "E2037" (span st) "`:when` needs an arm"
      ~hint:"write `:when expr { pattern then { ... } }`";
  let pattern = parse_pattern st in
  expect_keyword st Tok.Then "`then`"
    ~hint:"the when's success body starts with `then`: `pattern then { ... }`"
  |> ignore;
  let body, _ = parse_block st in
  if not (at_op st Tok.RBrace) then
    error "E2037" (span st) "`:when` takes one arm"
      ~hint:
        "a second arm belongs in a `case`; `:when` supplies the error arm \
         itself";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  (* The error binding is compiler-chosen past every name the scrutinee,
     the pattern, and the body mention, so it never shadows one the
     reader wrote. *)
  let used =
    List.fold_left stmt_idents
      (pattern_idents (expr_idents [] scrutinee) pattern)
      body
  in
  let why_name = foreach_fresh used "_when_why" in
  let fresh_span = synth_spans colon_tok.Tok.span in
  let expr desc = node (fresh_span ()) desc in
  let pattern_node desc =
    { Ast.pattern_span = fresh_span (); pattern_desc = desc }
  in
  let ok_pattern =
    pattern_node
      (Ast.Tuple_pattern [ pattern_node (Ast.Enum_member ("R", "ok")); pattern ])
  in
  let error_pattern =
    pattern_node
      (Ast.Tuple_pattern
         [
           pattern_node (Ast.Enum_member ("R", "error"));
           pattern_node (Ast.Pattern_binding why_name);
         ])
  in
  (* The error arm hands the failure on, by where the `:when` stands:
     returned unchanged where a `return` carries a value, raised where
     nothing can — `(R.error, why)` binds the reason as the String it is,
     so the constructor's `message:` takes it. *)
  let error_body =
    if st.in_valued_function then
      [
        stmt (fresh_span ())
          (Ast.Return
             (Some
                (expr
                   (Ast.Tuple
                      [
                        expr (Ast.Member (expr (Ast.Type_ident "R"), "error"));
                        expr (Ast.Ident why_name);
                      ]))));
      ]
    else
      [
        stmt (fresh_span ())
          (Ast.Raise
             (exception_call fresh_span "new"
                [
                  {
                    Ast.arg_name = Some "message";
                    arg_value = expr (Ast.Ident why_name);
                  };
                ]));
      ]
  in
  let branches =
    [
      { Ast.pattern = ok_pattern; guard = None; body };
      { Ast.pattern = error_pattern; guard = None; body = error_body };
    ]
  in
  stmt
    (merge_span colon_tok.Tok.span close_span)
    (Ast.Case { scrutinee; branches })

(* `:chain` — the success-chain sugar, a pure rewrite into nested cases.
   Each step line states the shape the next value must have (a bare line
   expects `(R.ok, _)`); the first value that misses falls to the `else`
   arms, and the `then` body runs when every line matched. `chain` and
   `from` are not reserved words — the colon pairs with the sugar name,
   and an unknown name is a compile error. `then` is the branch-body
   keyword `case` and `receive` branches share. *)
and parse_chain st =
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st) "the chain's steps must open on the `:chain` line";
  expect_op st Tok.LBrace "`{`" |> ignore;
  let lines = parse_chain_lines st in
  if lines = [] then error "E2039" (span st) "a chain needs at least one step";
  let steps_close = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  let then_body =
    match kind st with
    | Tok.Keyword Tok.Then ->
        if newline_before st then
          error "E2005" (span st) "`then` must stay on the closing brace's line"
            ~hint:"write `} then {`";
        advance st |> ignore;
        if at_op st Tok.LBrace && newline_before st then
          error "E2001" (span st)
            "the `then` body must open on the `then`'s line";
        fst (parse_block st)
    | _ -> []
  in
  let else_close = ref steps_close in
  let else_branches =
    match kind st with
    | Tok.Keyword Tok.Else ->
        if newline_before st then
          error "E2005" (span st) "`else` must stay on the closing brace's line"
            ~hint:"write `} else {`";
        advance st |> ignore;
        expect_op st Tok.LBrace "`{`" |> ignore;
        let branches = parse_branches ~wildcard_fallback:true st in
        else_close := span st;
        expect_op st Tok.RBrace "`}`" |> ignore;
        branches
    | _ -> []
  in
  if
    else_branches <> []
    && List.for_all
         (fun line ->
           match line with
           | Chain_expr _ -> false (* a bare line always expects (R.ok, _) *)
           | Chain_from (p, _) -> not (chain_pattern_refutable p))
         lines
  then
    error "E2038" (span st)
      "this chain's `else` can never run: no step line can fail"
      ~hint:"a chain of lines that cannot miss needs no `else`";
  let construct_end = !else_close in
  (* The rewrite: the last line nests innermost, the `then` body is the
     innermost arm's body, and every level carries the `else` arms so the
     first miss falls straight out with its actual value. *)
  let ok_pattern span =
    {
      Ast.pattern_span = span;
      Ast.pattern_desc =
        Ast.Tuple_pattern
          [
            {
              Ast.pattern_span = span;
              Ast.pattern_desc = Ast.Enum_member ("R", "ok");
            };
            { Ast.pattern_span = span; Ast.pattern_desc = Ast.Wildcard };
          ];
    }
  in
  let rec build lines acc =
    match lines with
    | [] -> acc
    | line :: rest ->
        let acc = build rest acc in
        let scrutinee, expected =
          match line with
          | Chain_expr e -> (e, ok_pattern e.Ast.span)
          | Chain_from (p, e) -> (e, p)
        in
        [
          stmt
            (merge_span scrutinee.Ast.span construct_end)
            (Ast.Case
               {
                 scrutinee;
                 branches =
                   { Ast.pattern = expected; guard = None; body = acc }
                   :: else_branches;
               });
        ]
  in
  match build lines then_body with [ outer ] -> outer | _ -> assert false

(* `:foreach` — the element loop: `:foreach x in xs { ... }` rewrites to a
   `for` over indices, the iterable bound once ahead of it as an `Array` so
   the expression never re-runs, non-Arrays (including tuples) refuse, and
   the body reads a fresh `const` binding per element. `foreach` and `in`
   are ordinary identifiers. The hidden names are generated past every
   identifier the iterable and body already mention, so they cannot shadow
   a name the reader wrote. *)
and parse_foreach st colon_tok =
  let element = binding_pattern st in
  let element_name =
    match element.Ast.pattern_desc with
    | Ast.Pattern_binding n -> Some n
    | Ast.Wildcard -> None
    | _ ->
        error "E2037" element.Ast.pattern_span "the foreach binds one name"
          ~hint:"write `:foreach item in xs { ... }`"
  in
  (match kind st with
  | Tok.Lower_ident "in" -> advance st |> ignore
  | t ->
      error "E2037" (span st)
        (Printf.sprintf "expected `in` after the loop variable, found %s"
           (describe_kind t))
        ~hint:"write `:foreach item in xs { ... }`");
  st.brace_opens_body <- true;
  let iterable = parse_expr st in
  st.brace_opens_body <- false;
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st) "the foreach body must open on the iterable's line";
  let body, _close_span = parse_block st in
  let tag = match element_name with Some n -> n | None -> "elem" in
  let used = List.fold_left stmt_idents (expr_idents [] iterable) body in
  let xs_name = foreach_fresh used (Printf.sprintf "_foreach_%s_xs" tag) in
  let i_name =
    foreach_fresh (xs_name :: used) (Printf.sprintf "_foreach_%s_i" tag)
  in
  (* Every generated expression needs its own span, for the same reason
     every sugar's nodes do — the comparison picking up the increment's
     Int64 was exactly the collision a shared span caused. *)
  let fresh_span = synth_spans colon_tok.Tok.span in
  let expr desc = node (fresh_span ()) desc in
  let stmt desc = stmt (fresh_span ()) desc in
  let ident name = expr (Ast.Ident name) in
  let int64_lit n = expr (Ast.Int64 n) in
  let i_ident = ident i_name in
  let xs_ident = ident xs_name in
  let length_call =
    expr (Ast.Call (expr (Ast.Member (xs_ident, "length")), []))
  in
  let element_binding =
    match element_name with
    | Some _ ->
        [
          stmt
            (Ast.Binding
               {
                 mutable_ = false;
                 pattern = element;
                 annotation = None;
                 init = expr (Ast.Index (xs_ident, i_ident));
               });
        ]
    | None -> []
  in
  let loop =
    stmt
      (Ast.For
         {
           init =
             stmt
               (Ast.Binding
                  {
                    mutable_ = true;
                    pattern =
                      {
                        Ast.pattern_span = fresh_span ();
                        pattern_desc = Ast.Pattern_binding i_name;
                      };
                    annotation = None;
                    init = int64_lit 0L;
                  });
           cond = expr (Ast.Binary (Ast.Lt, i_ident, length_call));
           post =
             stmt
               (Ast.Assign
                  {
                    target = i_ident;
                    annotation = None;
                    value = expr (Ast.Binary (Ast.Add, i_ident, int64_lit 1L));
                  });
           body = element_binding @ body;
         })
  in
  let xs_binding =
    stmt
      (Ast.Binding
         {
           mutable_ = false;
           pattern =
             {
               Ast.pattern_span = fresh_span ();
               pattern_desc = Ast.Pattern_binding xs_name;
             };
           annotation =
             Some
               {
                 Ast.type_span = iterable.Ast.span;
                 type_desc = Ast.Named_type "Array";
               };
           init = iterable;
         })
  in
  stmt
    (Ast.If
       {
         cond = expr (Ast.Bool true);
         then_body = [ xs_binding; loop ];
         else_body = None;
       })

(* The step lines: a line carrying a depth-0 `from` (never as the line's
   first token) parses as `pattern from expr`; anything else is a bare
   expression that must succeed as `(R.ok, _)`. *)
and parse_chain_lines st =
  let lines = ref [] in
  let rec loop () =
    if at_op st Tok.RBrace || at_eof st then ()
    else (
      lines := parse_chain_line st :: !lines;
      loop ())
  in
  loop ();
  List.rev !lines

and parse_chain_line st =
  if chain_line_takes_pattern st then (
    let pattern = parse_pattern st in
    (match kind st with
    | Tok.Lower_ident "from" -> advance st |> ignore
    | t ->
        error "E2037" (span st)
          (Printf.sprintf "expected `from` after the pattern, found %s"
             (describe_kind t)));
    if at_eof st || newline_before st then
      error "E2002" (span st)
        "the `from` line's expression must stay on the pattern's line";
    let e = parse_expr st in
    end_statement st;
    Chain_from (pattern, e))
  else
    let e = parse_expr st in
    end_statement st;
    Chain_expr e

and chain_line_takes_pattern st =
  let rec go k depth =
    let tok = Emo_lexer.Stream.peek_ahead st.stream k in
    if k > 0 && tok.Tok.newline_before then false
    else
      match tok.Tok.kind with
      | Tok.Eof -> false
      | Tok.Lower_ident "from" when k > 0 && depth = 0 -> true
      | Tok.Op (Tok.LParen | Tok.LBracket | Tok.LBrace) -> go (k + 1) (depth + 1)
      | Tok.Op (Tok.RParen | Tok.RBracket | Tok.RBrace) ->
          if depth = 0 then false else go (k + 1) (depth - 1)
      | _ -> go (k + 1) depth
  in
  go 0 0

and chain_pattern_refutable p =
  match p.Ast.pattern_desc with
  | Ast.Enum_member _ | Ast.Enum_member_shorthand _ | Ast.Pattern_literal _ ->
      true
  | Ast.Tuple_pattern ps -> List.exists chain_pattern_refutable ps
  | _ -> false

(* A binding name in declaration position: lower_snake, no trailing `?`. *)
and parse_binding_name st =
  match kind st with
  | Tok.Lower_ident n ->
      let tok = advance st in
      check_snake st tok "binding" ~allow_question:false;
      (n, tok.Tok.span)
  | Tok.Upper_ident t ->
      error "E2007" (span st)
        (Printf.sprintf "expected a binding name, found type name `%s`" t)
        ~hint:"variable names are lower_snake; type names are UpperCamel"
  | t ->
      error "E2007" (span st)
        (Printf.sprintf "expected a binding name, found %s" (describe_kind t))

(* A binding's target: a plain name keeps the binding-name path (its
   diagnostics are the pinned ones), a `_` or any other pattern-opening
   token takes the full pattern grammar — `const (` is no longer a hard
   error, so `(R.ok, body)` destructures the initializer. *)
and binding_pattern st =
  match kind st with
  | Tok.Lower_ident "_" -> parse_pattern st
  | Tok.Lower_ident _ | Tok.Upper_ident _ ->
      let name, name_span = parse_binding_name st in
      { Ast.pattern_span = name_span; pattern_desc = Ast.Pattern_binding name }
  | _ -> parse_pattern st

(* A binding's optional type annotation: a type declaration standing
   between the target and `=`, on the target's line — `const b
   ArrayBuilder[String] = ...`, the way a parameter declares its type.
   Absent, the binding takes its initializer's type. *)
and binding_annotation st =
  if (not (newline_before st)) && starts_type st then Some (parse_type_decl st)
  else None

(* The `for` header's first clause is exactly a `var` declaration — the
   loop's one binding, scoped to the header and the body. *)
and parse_for_init st =
  let start_span = span st in
  match kind st with
  | Tok.Keyword Tok.Var ->
      advance st |> ignore;
      let name, name_span = parse_binding_name st in
      let annotation = binding_annotation st in
      expect_op st Tok.Assign "`=`" |> ignore;
      if at_eof st || newline_before st then
        error "E2002" (span st)
          "the binding's initializer must stay on the `=`'s line";
      let init = parse_expr st in
      stmt start_span
        (Ast.Binding
           {
             mutable_ = true;
             pattern =
               {
                 Ast.pattern_span = name_span;
                 pattern_desc = Ast.Pattern_binding name;
               };
             annotation;
             init;
           })
  | Tok.Keyword Tok.Const ->
      error "E2026" (span st)
        "the `for` header binds a `var`; a loop's variable has to change"
        ~hint:"write `for var i = 0; i < n; i = i + 1 { ... }`"
  | _ ->
      error "E2026" (span st)
        "the `for` header's first clause declares its loop variable"
        ~hint:
          "write `for var i = 0; i < n; i = i + 1 { ... }`; a bare condition \
           is `while`"

(* The `for` header's last clause is one assignment: the loop's single,
   visible update step. *)
and parse_for_post st =
  let start_span = span st in
  if at_eof st || at_op st Tok.LBrace || at_op st Tok.Semi || newline_before st
  then
    error "E2026" (span st) "the `for` header's post clause is missing"
      ~hint:"the header ends in an update step: `var i = 0; i < n; i = i + 1`";
  let e = parse_expr st in
  match kind st with
  | Tok.Op Tok.Assign when not (newline_before st) ->
      advance st |> ignore;
      check_assign_target st e;
      let value = parse_expr st in
      stmt start_span (Ast.Assign { target = e; annotation = None; value })
  | _ ->
      error "E2026" (span st)
        "the `for` header's last clause is an assignment (`i = i + 1`)"
        ~hint:"`++` and `+=` do not exist; write the update out"

(* `break` and `continue` stand alone: no value, no parentheses. *)
and expect_bare st word =
  match kind st with
  | Tok.Eof | Tok.Op Tok.RBrace -> ()
  | _ when newline_before st -> ()
  | _ ->
      error "E2027" (span st)
        (Printf.sprintf
           "`%s` stands alone; it takes no value and no parentheses" word)

(* `x = v` rebinds a variable; `self.x = v` is a field assignment, legal
   only inside init. A dependency's name is data — as it is in `import`
   and in the manifest's own `name` field — so a manifest's deps entry
   writes it as a string literal, the one target position `allow_string`
   opens, and the manifest reader holds it to that. *)
and check_assign_target st ?(allow_string = false) target =
  match target.Ast.desc with
  | Ast.Ident _ -> ()
  | Ast.String _ when allow_string -> ()
  | Ast.Interpolated _ when allow_string ->
      error "E2015" target.Ast.span
        "a dependency's name is a plain string, not interpolation"
        ~hint:{|write "acme/json_tools" = "2.3.1"|}
  | Ast.Member ({ Ast.desc = Ast.Self; _ }, _) ->
      if (not st.in_init) && not st.in_class then
        error "E2016" target.Ast.span "fields are assigned only inside `init`"
          ~hint:"`init` is the only window where `self.x = ...` may appear"
  | Ast.Member (base, _) ->
      let rec ok_base b =
        match b.Ast.desc with
        | Ast.Ident _ -> true
        | Ast.Self -> true
        | Ast.Member (inner, _) -> ok_base inner
        | Ast.Index (inner, _) -> ok_base inner
        | _ -> false
      in
      if not (ok_base base) then
        error "E2015" target.Ast.span "invalid assignment target"
          ~hint:
            "a field assignment's receiver is a name or a field chain, like \
             `node.left = x`"
  | Ast.Index (base, _) ->
      (* `arr[i] = v` — the element mutates in place. The base is the
         array's home, so it must be an lvalue-shaped expression: a
         name, or a chain of `.` reads off one. *)
      let rec ok_base b =
        match b.Ast.desc with
        | Ast.Ident _ -> true
        | Ast.Self -> true
        | Ast.Member (inner, _) -> ok_base inner
        | _ -> false
      in
      if ok_base base then ()
      else
        error "E2015" target.Ast.span "invalid assignment target"
          ~hint:
            "an element assignment's base is a name or a field chain, like \
             `rows[i] = x`"
  | _ when st.manifest ->
      error "E2015" target.Ast.span
        "a manifest assigns to a package field or to a dependency's name"
        ~hint:
          {|a dependency's name is a string: write "acme/json_tools" = "1.2.3"|}
  | _ ->
      error "E2015" target.Ast.span "invalid assignment target"
        ~hint:"assign to a variable or to a `self` field"

and end_statement st =
  match kind st with
  | Tok.Eof | Tok.Op Tok.RBrace -> ()
  | Tok.Op Tok.Semi ->
      error "E2025" (span st)
        "`;` separates a `for` header's clauses; it has no use outside one"
  | _ when newline_before st -> ()
  | _ ->
      error "E2002" (span st) "expressions cannot be juxtaposed"
        ~hint:"start a new statement on the next line"

(* Directives: the reserved `// #`/`// @` comment namespace
   (docs/macros.md). Collected off the front of an item, validated for
   placement, and attached to the parsed declaration. *)

and directive_desc_of tok =
  match tok.Tok.kind with
  | Tok.Directive d -> (
      match d.Tok.d_sigil with
      | '#' -> (
          match d.Tok.d_name with
          | "macro" -> Ast.Role_macro
          | other ->
              error "E2029" tok.Tok.span
                (Printf.sprintf
                   "unknown directive role `#%s` — the role namespace is \
                    compiler-owned and `#macro` is its only member"
                   other))
      | _ -> Ast.Apply_macro (d.Tok.d_name, []))
  | _ -> assert false

and parse_directive_args st d_line =
  (* The application's argument list: the `(` touches the directive's name
     on its own line, the arguments are ordinary comma-separated
     expressions, and the `)` closes on the same line. *)
  expect_op st Tok.LParen "`(`" |> ignore;
  let args = ref [] in
  (if not (at_op st Tok.RParen) then
     let rec loop () =
       args := parse_expr st :: !args;
       if at_op st Tok.Comma then (
         advance st |> ignore;
         loop ())
     in
     loop ());
  let same_line tok = tok.Tok.span.Emo_support.Span.line = d_line in
  (match kind st with
  | Tok.Op Tok.RParen when same_line (peek st) -> advance st |> ignore
  | Tok.Op Tok.RParen ->
      error "E2033" (span st)
        "a directive's arguments must close on the directive's own line"
  | _ ->
      error "E2001" (span st) "expected `)` to close the directive's arguments");
  (List.rev !args, (peek st).Tok.span.Emo_support.Span.line - 1)

and collect_directives st =
  let rec go acc last_line =
    match kind st with
    | Tok.Directive _ ->
        let tok = advance st in
        let line = tok.Tok.span.Emo_support.Span.line in
        (match acc with
        | _ :: _ when line <> last_line + 1 ->
            error "E2030" tok.Tok.span
              "stacked directives must sit on consecutive lines"
        | _ -> ());
        let desc = directive_desc_of tok in
        let desc, args_end =
          match (desc, kind st) with
          | Ast.Role_macro, Tok.Op Tok.LParen ->
              error "E2035" tok.Tok.span "a role directive takes no arguments"
          | Ast.Apply_macro (name, []), Tok.Op Tok.LParen -> (
              match (peek st).Tok.span.Emo_support.Span.line with
              | l when l = line ->
                  let args, end_line = parse_directive_args st line in
                  (Ast.Apply_macro (name, args), end_line)
              | _ ->
                  error "E2033" (span st)
                    "a directive's arguments must sit on the directive's own \
                     line")
          | _, _ -> (desc, line)
        in
        let directive =
          { Ast.directive_span = tok.Tok.span; directive_desc = desc }
        in
        go (directive :: acc) args_end
    | _ -> (
        match acc with
        | [] -> []
        | _ ->
            if at_eof st then
              error "E2030" (List.hd acc).Ast.directive_span
                "a directive must attach to a declaration — nothing follows it"
            else
              let line = (peek st).Tok.span.Emo_support.Span.line in
              if line <> last_line + 1 then
                error "E2030" (List.hd acc).Ast.directive_span
                  "a directive must sit directly above the declaration it \
                   attaches to — a blank line leaves it floating"
              else ();
              List.rev acc)
  in
  go [] 0

and validate_and_attach pending item =
  if pending = [] then item
  else
    let first = List.hd pending in
    let roles =
      List.filter (fun d -> d.Ast.directive_desc = Ast.Role_macro) pending
    in
    let dup_check () =
      let rec go seen = function
        | [] -> ()
        | d :: rest -> (
            match d.Ast.directive_desc with
            | Ast.Apply_macro (name, _) ->
                if List.mem name seen then
                  error "E2032" d.Ast.directive_span
                    (Printf.sprintf "`@%s` is applied twice to this declaration"
                       name)
                else go (name :: seen) rest
            | Ast.Role_macro -> go seen rest)
      in
      go [] pending
    in
    (match item.Ast.item_desc with
    | Ast.Item_def _ ->
        if List.length roles > 1 then
          error "E2032" (List.nth roles 1).Ast.directive_span
            "`#macro` is declared twice on this declaration"
        else ();
        dup_check ()
    | Ast.Item_struct _ | Ast.Item_class _ ->
        (* the struct/class application seat (docs/macros.md, step 3):
           applications transform the declaration; the role side stays
           def-only — a macro is a def *)
        if roles <> [] then
          error "E2031" (List.hd roles).Ast.directive_span
            "`#macro` declares a def a macro — a struct or class takes \
             applications only";
        dup_check ()
    | Ast.Item_stmt _ ->
        error "E2031" first.Ast.directive_span
          "a directive attaches to a declaration, not to a statement"
    | _ ->
        error "E2031" first.Ast.directive_span
          "a directive attaches to a def, struct, or class");
    { item with Ast.directives = pending }

and parse_item st =
  let pending = collect_directives st in
  let item = parse_item_decl st in
  validate_and_attach pending item

and parse_item_decl st =
  let item_span = span st in
  match kind st with
  | Tok.Keyword Tok.Import ->
      advance st |> ignore;
      if at_eof st || newline_before st then
        error "E2009" (span st)
          "`import` expects a package name string on the same line";
      let e = parse_string st in
      let name =
        match e.Ast.desc with
        | Ast.String s when s <> "" -> s
        | Ast.String _ ->
            error "E2009" e.Ast.span "`import` expects a package name"
        | Ast.Interpolated _ ->
            error "E2009" e.Ast.span
              "`import` takes a plain string, not interpolation"
        | _ -> error "E2009" e.Ast.span "`import` expects a package name string"
      in
      end_statement st;
      { Ast.item_span; item_desc = Ast.Item_import name; directives = [] }
  | Tok.Keyword Tok.Def ->
      let d = parse_def st ~in_struct:false in
      {
        Ast.item_span = d.Ast.def_span;
        item_desc = Ast.Item_def d;
        directives = [];
      }
  | Tok.Lower_ident "foreign" ->
      (* `foreign def name(params) Ret = "symbol"` — the C FFI binding
         surface (step 14). *)
      advance st |> ignore;
      advance st |> ignore;
      (* `def` consumed; parse the signature without a body. *)
      let name_tok = advance st in
      let name =
        match name_tok.Tok.kind with
        | Tok.Lower_ident n -> n
        | _ -> error "E2009" name_tok.Tok.span "expected a foreign def name"
      in
      check_snake st name_tok "foreign def" ~allow_question:false;
      let foreign_params = parse_params st in
      let foreign_return =
        if (not (newline_before st)) && starts_type st then
          Some (parse_type_decl st)
        else
          error "E2011" (span st)
            "`foreign def` requires a return type declaration"
      in
      if newline_before st || kind st <> Tok.Op Assign then
        error "E2010" (span st)
          "`foreign def` expects `= \"C-symbol\"` on the same line";
      advance st |> ignore;
      let sym_e = parse_string st in
      let foreign_symbol =
        match sym_e.Ast.desc with
        | Ast.String s when s <> "" -> s
        | _ ->
            error "E2010" sym_e.Ast.span
              "`foreign def` expects a C symbol string"
      in
      end_statement st;
      {
        Ast.item_span;
        item_desc =
          Ast.Item_foreign
            {
              Ast.foreign_span = item_span;
              foreign_name = name;
              foreign_params;
              foreign_return = Option.get foreign_return;
              foreign_symbol;
            };
        directives = [];
      }
  | Tok.Keyword Tok.Struct ->
      let c = parse_struct st in
      {
        Ast.item_span = c.Ast.struct_span;
        item_desc = Ast.Item_struct c;
        directives = [];
      }
  | Tok.Keyword Tok.Class ->
      let c = parse_class st in
      {
        Ast.item_span = c.Ast.class_span;
        item_desc = Ast.Item_class c;
        directives = [];
      }
  | Tok.Keyword Tok.Emo
    when (Emo_lexer.Stream.peek_ahead st.stream 1).Tok.kind <> Tok.Op Tok.Dot ->
      (* `emo Name { ... }` declares a group; `emo.file_read(...)` is an
         ordinary statement, so the dot sends it to the statement arm. *)
      let g = parse_emo_group st in
      {
        Ast.item_span = g.Ast.group_span;
        item_desc = Ast.Item_emo_group g;
        directives = [];
      }
  | Tok.Keyword Tok.Interface ->
      let i = parse_interface st in
      {
        Ast.item_span = i.Ast.interface_span;
        item_desc = Ast.Item_interface i;
        directives = [];
      }
  | Tok.Keyword Tok.Enum ->
      let e = parse_enum st in
      {
        Ast.item_span = e.Ast.enum_span;
        item_desc = Ast.Item_enum e;
        directives = [];
      }
  | _ ->
      {
        Ast.item_span;
        item_desc = Ast.Item_stmt (parse_stmt st);
        directives = [];
      }

(* `true` when the current token can begin a type declaration: an
   UpperCamel type name, a module prefix before one (`sync.WaitGroup`),
   or a tuple type. *)
and starts_type st =
  match kind st with
  | Tok.Upper_ident _ | Tok.Lower_ident _ | Tok.Op Tok.LParen -> true
  | _ -> false

(* Type positions take UpperCamel names only. *)
and parse_type_name st what =
  match kind st with
  | Tok.Upper_ident name ->
      let tok = advance st in
      (name, tok.Tok.span)
  | t ->
      error "E2017" (span st)
        (Printf.sprintf "expected a %s name, found %s" what (describe_kind t))
        ~hint:"type names start with an uppercase letter"

(* Emo's naming convention is syntactic: lower_snake names, with a trailing
   `?` reserved for predicate defs. [tok] is the name's own token. *)
and check_snake st tok what ~allow_question =
  match tok.Tok.kind with
  | Tok.Lower_ident name ->
      let ends_question =
        String.length name > 0 && name.[String.length name - 1] = '?'
      in
      let core =
        if ends_question then String.sub name 0 (String.length name - 1)
        else name
      in
      if String.exists (fun c -> c >= 'A' && c <= 'Z') core then
        error "E2022" tok.Tok.span
          (Printf.sprintf "%s names are snake_case; `%s` is camelCase" what name)
      else if ends_question && not allow_question then
        error "E2007" tok.Tok.span
          (Printf.sprintf "only def names may end in `?`; a %s cannot" what)
  | _ -> ()

and parse_def st ~in_struct =
  let def_tok = peek st in
  advance st |> ignore;
  let name, name_span =
    match kind st with
    | Tok.Lower_ident n ->
        let tok = advance st in
        check_snake st tok "def" ~allow_question:true;
        (n, tok.Tok.span)
    | t ->
        error "E2009" (span st)
          (Printf.sprintf "expected a def name, found %s" (describe_kind t))
  in
  refuse_type_params st "a def";
  if name = "init" then (
    if not in_struct then
      error "E2010" name_span
        "`init` is a constructor; it can only be defined in a struct or class \
         body";
    let def_params = parse_params st in
    if (not (newline_before st)) && starts_type st then
      error "E2011" (span st) "`init` takes no return type declaration"
        ~hint:"`init` returns the instance it constructs";
    let saved_in_init = st.in_init in
    let saved_valued = st.in_valued_function in
    st.in_init <- true;
    st.in_valued_function <- false;
    let def_body, close_span = parse_def_body st in
    st.in_valued_function <- saved_valued;
    st.in_init <- saved_in_init;
    {
      Ast.def_span = merge_span def_tok.Tok.span close_span;
      def_name = name;
      def_params;
      def_return = None;
      def_body;
    })
  else
    let def_params = parse_params st in
    (* A def without a return type declaration returns Void: no `return` may
       appear in its body. Interface methods stay explicit — a signature
       is a contract. *)
    let def_return =
      if (not (newline_before st)) && starts_type st then
        Some (parse_type_decl st)
      else None
    in
    let saved_valued = st.in_valued_function in
    st.in_valued_function <- def_return <> None;
    let def_body, close_span = parse_def_body st in
    st.in_valued_function <- saved_valued;
    {
      Ast.def_span = merge_span def_tok.Tok.span close_span;
      def_name = name;
      def_params;
      def_return;
      def_body;
    }

and parse_def_body st =
  if at_op st Tok.LBrace && not (newline_before st) then parse_block st
  else
    error "E2001" (span st)
      "the def's body must open with `{` on the signature's line"

(* The type parameter list after a struct or class name — `[T, U]`: type
   names the declaration's own signatures may then use as types. Each is a
   type name (UpperCamel, the rule every type position follows), and each
   names one type: a repeat is refused. *)
and parse_type_params st owner : string list =
  if not (at_op st Tok.LBracket) then []
  else (
    advance st |> ignore;
    if at_op st Tok.RBracket then
      error "E2001" (span st) "a type parameter list needs at least one name";
    let names = ref [] in
    let rec loop () =
      let name, name_span = parse_type_name st "type parameter" in
      List.iter
        (fun seen ->
          if String.equal seen name then
            error "E2041" name_span
              (Printf.sprintf
                 "the type parameter `%s` is declared twice in this %s" name
                 owner)
              ~hint:"each type parameter names one type")
        !names;
      names := name :: !names;
      if at_op st Tok.Comma then (
        advance st |> ignore;
        if at_op st Tok.RBracket then
          error "E2001" (span st)
            "type parameter lists do not take a trailing comma";
        loop ())
    in
    loop ();
    expect_op st Tok.RBracket "`]`" |> ignore;
    List.rev !names)

(* Only a struct or class declares type parameters. Anything else whose name
   is followed by the bracket list — an interface, an enum, a group, a def —
   is refused by name, before the body's `{` or the parameter list is
   reported missing. [what] is the noun phrase the diagnostic names it by. *)
and refuse_type_params st what =
  if at_op st Tok.LBracket then
    error "E2042" (span st)
      (Printf.sprintf
         "only a struct or class declares type parameters; %s takes none" what)
      ~hint:
        "a type parameter belongs to the struct or class whose signatures use \
         it"

and parse_type_body st ~word ~(is_class : bool) =
  let kw_tok = peek st in
  advance st |> ignore;
  let name, _ = parse_type_name st word in
  let type_params = parse_type_params st word in
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st)
      (Printf.sprintf "the %s body must open on the %s's line" word word);
  expect_op st Tok.LBrace "`{`" |> ignore;
  let body = Emo_lexer.Stream.position st.stream in
  let saved_in_class = st.in_class in
  st.in_class <- is_class;
  let members =
    parse_members st body
      (function Tok.Keyword Tok.Def | Tok.Op Tok.Colon -> true | _ -> false)
      (Printf.sprintf "%s members are separated by newlines" word)
      (fun t ->
        Printf.sprintf "expected a `def` or `:field` in the %s body, found %s"
          word (describe_kind t))
      (fun st ->
        match kind st with
        | Tok.Keyword Tok.Def -> [ `Def (parse_def st ~in_struct:true) ]
        | _ -> List.map (fun f -> `Field f) (parse_field_decl st))
  in
  st.in_class <- saved_in_class;
  let defs, field_decls =
    List.partition
      (function `Def _ -> true | `Field _ -> false)
      members
  in
  let defs = List.map (function `Def d -> d | `Field _ -> assert false) defs in
  let field_decls =
    List.map
      (function `Field f -> f | `Def _ -> assert false)
      field_decls
  in
  (* One `:field` line, one `init`: the line is the constructor, and a
     struct carries exactly one. The pairs of one line share the line's
     `:` span, so a second distinct span is a second `init`. *)
  let colons = ref [] in
  List.iter
    (fun f ->
      if not (List.mem f.field_colon !colons) then (
        if !colons <> [] then
          error "E2014" f.field_colon
            (Printf.sprintf "a %s can only declare one `:field`" word)
            ~hint:
              "the `:field` line is the `init`; move every `name Type` \
               pair onto the one line";
        colons := f.field_colon :: !colons))
    field_decls;
  let inits, methods = List.partition (fun d -> d.Ast.def_name = "init") defs in
  if at_eof st then error "E2001" (span st) "expected `}`, found end of input";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  let init =
    match inits with
    | [ init ] -> Some init
    | [] -> None
    | _ :: duplicate :: _ ->
        error "E2014" duplicate.Ast.def_span
          (Printf.sprintf "a %s can only declare one `init`" word)
          ~hint:"fields come into existence in `init`; merge the constructors"
  in
  (* Each `name Type` pair names one field, and no def — the constructor
     included — shares a field's name: `:field` writes its own getter,
     and two members of one name is a collision whatever declares them. *)
  let seen = ref [] in
  List.iter
    (fun f ->
      if
        List.exists (fun g -> String.equal g.field_name f.field_name) !seen
      then
        error "E2043" f.field_name_span
          (Printf.sprintf "the field `%s` is declared twice in this %s"
             f.field_name word)
          ~hint:"each `name Type` pair names one field";
      seen := f :: !seen)
    field_decls;
  List.iter
    (fun f ->
      if String.equal f.field_name "init" then
        error "E2045" f.field_name_span
          "`init` is the constructor's name; a field takes another"
          ~hint:
            "the getter `:field` writes would collide with the `init` it \
             also writes";
      List.iter
        (fun d ->
          if String.equal d.Ast.def_name f.field_name then
            error "E2045" f.field_name_span
              (Printf.sprintf "the field `%s` and the def `%s` share a name"
                 f.field_name d.Ast.def_name)
              ~hint:
                "`:field` writes its own getter; rename one of the two")
        defs)
    field_decls;
  (* `:field` owns the constructor: the lines rewrite to the `init` that
     takes every field and assigns it, plus one getter per field. A
     hand-written `init` beside them would make the constructor's
     signature grow outside its own text, so the two never mix. *)
  let init, methods =
    match (field_decls, init) with
    | [], init -> (init, methods)
    | first :: _, Some _written ->
        error "E2044" first.field_colon
          (Printf.sprintf
             "`:field` builds this %s's `init`, and the body also declares one"
             word)
          ~hint:
            "let `:field` declare every field, or drop the `:field` lines \
             and assign the fields in the `init` you wrote"
    | fields, None ->
        let sugar_init, getters = expand_fields fields in
        (Some sugar_init, methods @ getters)
  in
  let span = merge_span kw_tok.Tok.span close_span in
  let fields =
    match init with Some init -> collect_fields init.Ast.def_body | None -> []
  in
  (span, name, type_params, init, methods, fields)

and parse_struct st =
  let ( span,
        struct_name,
        struct_type_params,
        struct_init,
        struct_methods,
        struct_fields ) =
    parse_type_body st ~word:"struct" ~is_class:false
  in
  {
    Ast.struct_span = span;
    struct_name;
    struct_type_params;
    struct_init;
    struct_methods;
    struct_fields;
  }

and parse_class st =
  let ( span,
        class_name,
        class_type_params,
        class_init,
        class_methods,
        class_fields ) =
    parse_type_body st ~word:"class" ~is_class:true
  in
  {
    Ast.class_span = span;
    class_name;
    class_type_params;
    class_init;
    class_methods;
    class_fields;
  }

(* The field set is whatever init assigns via self.x = ..., in first-assignment
   order. Fields are not declared anywhere else. *)
and collect_fields stmts =
  let seen = Hashtbl.create 8 in
  let fields = ref [] in
  let rec walk stmts =
    List.iter
      (fun s ->
        match s.Ast.stmt_desc with
        | Ast.Assign
            {
              target =
                {
                  Ast.desc = Ast.Member ({ Ast.desc = Ast.Self; _ }, name);
                  span;
                  _;
                };
              _;
            } ->
            if not (Hashtbl.mem seen name) then (
              Hashtbl.add seen name ();
              fields := { Ast.field_name = name; field_span = span } :: !fields)
        | Ast.If { then_body; else_body; _ } ->
            walk then_body;
            Option.iter walk else_body
        | Ast.Case { branches; _ } ->
            List.iter (fun b -> walk b.Ast.body) branches
        | Ast.While { body; _ } -> walk body
        | Ast.For { init; post; body; _ } -> walk (init :: post :: body)
        | _ -> ())
      stmts
  in
  walk stmts;
  List.rev !fields

(* `:field name Type` — one field-decl line in a struct or class body,
   before the rewrite into the `init` parameter, the assignment, and the
   getter. `field` is the sugar's name in the member table; the word
   after it is the field's own name and stays an ordinary identifier.
   The type is required — nothing else assigns the field. *)
and parse_field_decl st =
  let colon_tok = advance st in
  let sugar_tok = advance st in
  (match sugar_tok.Tok.kind with
  | Tok.Lower_ident "field" -> ()
  | Tok.Lower_ident n ->
      error "E2037" colon_tok.Tok.span
        (Printf.sprintf "unknown sugar form `:%s`" n)
        ~hint:"a struct or class body holds the `:field` sugar"
  | t ->
      error "E2037" colon_tok.Tok.span
        (Printf.sprintf "expected a sugar name after `:`, found %s"
           (describe_kind t)));
  let name_tok = advance st in
  let rec pairs acc name_tok =
    let name =
      match name_tok.Tok.kind with
      | Tok.Lower_ident n -> n
      | t ->
          error "E2009" name_tok.Tok.span
            (Printf.sprintf "expected a field name after `:field`, found %s"
               (describe_kind t))
    in
    check_snake st name_tok "field" ~allow_question:false;
    if newline_before st || not (starts_type st) then
      error "E2001" (span st) "a `:field` declares each field's type"
        ~hint:
          "write `:field name String, age Int64` — the type is the `init` \
           parameter's and the getter's return";
    let field_type = parse_type_decl st in
    let field =
      {
        field_name = name;
        field_name_span = name_tok.Tok.span;
        field_type;
        field_colon = colon_tok.Tok.span;
        field_end = field_type.Ast.type_span;
      }
    in
    match kind st with
    | Tok.Op Tok.Comma when not (newline_before st) ->
        advance st |> ignore;
        if at_eof st || newline_before st then
          error "E2001" (span st)
            "a `:field` list does not take a trailing comma"
            ~hint:
              "each comma is followed by another `name Type` pair on the \
               same line";
        let next_tok = advance st in
        pairs (field :: acc) next_tok
    | _ -> List.rev (field :: acc)
  in
  pairs [] name_tok

(* The `:field` rewrite: every `name Type` pair lends the `init` one
   parameter — the field's own name and type — one `self.name = name`
   assignment in the body, and the struct one getter, `def name() Type {
   return self.name }`. Pairs lend in declaration order, so the
   constructor's signature reads the way the lines list them. Every
   fabricated node carries a synthetic span anchored at its line's `:`,
   salted by the pair's ordinal so a line's pairs never share an offset
   (see synth_spans); the type stays the pair's own written one. *)
and expand_fields fields =
  let expanded ordinal f =
    let fresh = synth_spans ~salt:(ordinal lsl 4) f.field_colon in
    let param =
      {
        Ast.param_name = f.field_name;
        param_type = f.field_type;
        param_span = fresh ();
      }
    in
    let assign =
      stmt (fresh ())
        (Ast.Assign
           {
             target =
               node (fresh ())
                 (Ast.Member (node (fresh ()) Ast.Self, f.field_name));
             annotation = None;
             value = node (fresh ()) (Ast.Ident f.field_name);
           })
    in
    let read =
      node (fresh ()) (Ast.Member (node (fresh ()) Ast.Self, f.field_name))
    in
    let getter =
      {
        Ast.def_span = merge_span f.field_colon (fresh ());
        def_name = f.field_name;
        def_params = [];
        def_return = Some f.field_type;
        def_body = [ stmt (fresh ()) (Ast.Return (Some read)) ];
      }
    in
    (param, assign, getter, fresh)
  in
  match fields with
  | [] -> assert false
  | first :: _ ->
      let trip = List.mapi expanded fields in
      let params = List.map (fun (p, _, _, _) -> p) trip in
      let assigns = List.map (fun (_, a, _, _) -> a) trip in
      let getters = List.map (fun (_, _, g, _) -> g) trip in
      let last_fresh =
        match List.rev trip with (_, _, _, fresh) :: _ -> fresh | [] -> assert false
      in
      let init =
        {
          Ast.def_span = merge_span first.field_colon (last_fresh ());
          def_name = "init";
          def_params = params;
          def_return = None;
          def_body = assigns;
        }
      in
      (init, getters)

(* An `emo` function group: `emo Name { def ... const ... }` — a named,
   stateless namespace of defs and consts. Members are separated by
   newlines; `var` is rejected (groups are pure). *)
and parse_emo_group st =
  let group_tok = peek st in
  advance st |> ignore;
  let group_name, _ = parse_type_name st "group" in
  refuse_type_params st "an `emo` group";
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st) "the group body must open on the group's line";
  expect_op st Tok.LBrace "`{`" |> ignore;
  let body = Emo_lexer.Stream.position st.stream in
  let members =
    parse_members st body
      (function Tok.Keyword (Tok.Def | Tok.Const) -> true | _ -> false)
      "group members are separated by newlines"
      (fun t ->
        Printf.sprintf "expected a `def` or `const` in the group body, found %s"
          (describe_kind t))
      (fun st ->
        match kind st with
        | Tok.Keyword Tok.Def -> [ `Def (parse_def st ~in_struct:false) ]
        | _ -> (
            let const_tok = span st in
            match parse_stmt st with
            | { Ast.stmt_desc = Ast.Binding { mutable_ = true; _ }; _ } ->
                error "E2001" const_tok
                  "a group cannot declare `var` (groups are stateless)"
            | {
             Ast.stmt_desc =
               Ast.Binding
                 {
                   mutable_ = false;
                   pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                   annotation;
                   init;
                   _;
                 };
             _;
            } ->
                [ `Const (const_tok, name, annotation, init) ]
            | { Ast.stmt_desc = Ast.Binding _; _ } ->
                error "E2001" const_tok "a group's `const` binds a plain name"
            | _ ->
                error "E2001" const_tok
                  "expected a `const` binding in the group body"))
  in
  if at_eof st then error "E2001" (span st) "expected `}`, found end of input";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  let group_span = merge_span group_tok.Tok.span close_span in
  {
    Ast.group_span;
    group_name;
    group_defs =
      List.filter_map (function `Def d -> Some d | `Const _ -> None) members;
    group_consts =
      List.filter_map (function `Const c -> Some c | `Def _ -> None) members;
  }

and parse_interface st =
  let kw_tok = peek st in
  advance st |> ignore;
  let interface_name, _ = parse_type_name st "interface" in
  refuse_type_params st "an interface";
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st)
      "the interface body must open on the interface's line";
  expect_op st Tok.LBrace "`{`" |> ignore;
  let body = Emo_lexer.Stream.position st.stream in
  let methods =
    parse_members st body
      (function Tok.Keyword Tok.Def -> true | _ -> false)
      "interface members are separated by newlines"
      (fun t ->
        Printf.sprintf "expected a `def` in the interface body, found %s"
          (describe_kind t))
      (fun st -> [ parse_method_sig st ])
  in
  if at_eof st then error "E2001" (span st) "expected `}`, found end of input";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  {
    Ast.interface_span = merge_span kw_tok.Tok.span close_span;
    interface_name;
    interface_methods = methods;
  }

(* A method signature inside an interface: name, type-declared parameters, and a
   required return type — never a body. *)
and parse_method_sig st =
  let def_tok = peek st in
  advance st |> ignore;
  let sig_name, name_span =
    match kind st with
    | Tok.Lower_ident n ->
        let tok = advance st in
        check_snake st tok "def" ~allow_question:true;
        (n, tok.Tok.span)
    | t ->
        error "E2009" (span st)
          (Printf.sprintf "expected a def name, found %s" (describe_kind t))
  in
  if sig_name = "init" then
    error "E2019" name_span "an interface cannot declare `init`"
      ~hint:"interfaces describe shapes, not construction";
  refuse_type_params st "a method signature";
  let sig_params = parse_params st in
  let sig_return =
    if (not (newline_before st)) && starts_type st then parse_type_decl st
    else if at_op st Tok.LBrace && not (newline_before st) then
      error "E2018" (span st) "an interface method is a signature only"
        ~hint:"drop the body — a method's shape is its whole contract"
    else
      error "E2012" (span st) "an interface method must declare its return type"
  in
  if at_op st Tok.LBrace && not (newline_before st) then
    error "E2018" (span st) "an interface method is a signature only"
      ~hint:"drop the body — a method's shape is its whole contract";
  {
    Ast.sig_span = merge_span def_tok.Tok.span sig_return.Ast.type_span;
    sig_name;
    sig_params;
    sig_return;
  }

and parse_enum st =
  let kw_tok = peek st in
  advance st |> ignore;
  let enum_name, _ = parse_type_name st "enum" in
  refuse_type_params st "an enum";
  if at_op st Tok.LParen then
    error "E2020" (span st) "enums do not take payloads"
      ~hint:"carry data beside the member: `(Color.red, value)`";
  if at_op st Tok.LBrace && newline_before st then
    error "E2001" (span st) "the enum body must open on the enum's line";
  expect_op st Tok.LBrace "`{`" |> ignore;
  let members = ref [] in
  let seen = Hashtbl.create 8 in
  let rec members_loop () =
    if at_op st Tok.RBrace || at_eof st then ()
    else
      let tok = peek st in
      (match kind st with
      | Tok.Lower_ident name ->
          check_snake st tok "enum member" ~allow_question:false;
          if Hashtbl.mem seen name then
            error "E2021" tok.Tok.span
              (Printf.sprintf "enum `%s` declares `%s` twice" enum_name name);
          Hashtbl.add seen name ();
          members :=
            { Ast.member_name = name; member_span = tok.Tok.span } :: !members
      | t ->
          error "E2001" (span st)
            (Printf.sprintf "expected an enum member, found %s"
               (describe_kind t)));
      let tok = advance st in
      ignore tok;
      if at_op st Tok.Comma then (
        advance st |> ignore;
        if at_op st Tok.RBrace then
          error "E2004" (span st) "enums do not take a trailing comma";
        members_loop ())
      else if at_op st Tok.RBrace || at_eof st then ()
      else if newline_before st then members_loop ()
      else
        error "E2001" (span st)
          (Printf.sprintf
             "expected `,`, a newline, or `}` in the enum body, found %s"
             (describe_here st))
  in
  members_loop ();
  if at_eof st then error "E2001" (span st) "expected `}`, found end of input";
  let close_span = span st in
  expect_op st Tok.RBrace "`}`" |> ignore;
  {
    Ast.enum_span = merge_span kw_tok.Tok.span close_span;
    enum_name;
    enum_members = List.rev !members;
  }

(* An arrow block declares its parameters when it has them — `-> (x Int64)
   { ... }` — and goes straight to its body when it has none: `-> { ... }`.
   The empty pair `-> () { ... }` says the same thing. *)
and parse_arrow_params st =
  if at_op st Tok.LParen then parse_params st
  else if at_op st Tok.LBrace then []
  else
    error "E2001" (span st)
      (Printf.sprintf "expected `(` or `{` after `->`, found %s"
         (describe_kind (kind st)))
      ~hint:
        "an arrow block declares its parameters: `-> (x Int64) { ... }`; with \
         none, `-> { ... }`"

(* The arrow block after a `->`: its parameters, then its body. [arrow_span]
   is the arrow's own token. A block's body is never a construct header, so
   the header flag rests while the body parses — inside an `if` condition's
   block, a stray `{` still reports where the `->` belongs. *)
and parse_arrow_block st arrow_span =
  let params = parse_arrow_params st in
  let header = st.brace_opens_body in
  let valued = st.in_valued_function in
  st.brace_opens_body <- false;
  st.in_valued_function <- true;
  let body, close_span = parse_block st in
  st.in_valued_function <- valued;
  st.brace_opens_body <- header;
  node (merge_span arrow_span close_span) (Ast.Arrow_block (params, body))

and parse_params st =
  if at_op st Tok.LParen then (
    advance st |> ignore;
    if at_op st Tok.RParen then (
      advance st |> ignore;
      [])
    else
      let params = ref [] in
      let rec loop () =
        let name, param_span =
          match kind st with
          | Tok.Lower_ident n ->
              let tok = advance st in
              check_snake st tok "parameter" ~allow_question:false;
              (n, tok.Tok.span)
          | t ->
              error "E2006" (span st)
                (Printf.sprintf "expected a parameter name, found %s"
                   (describe_kind t))
        in
        let param_type = parse_type_decl st in
        params := { Ast.param_name = name; param_type; param_span } :: !params;
        if at_op st Tok.Comma then (
          advance st |> ignore;
          if at_op st Tok.RParen then
            error "E2006" (span st)
              "parameter lists do not take a trailing comma";
          loop ())
      in
      loop ();
      expect_op st Tok.RParen "`)`" |> ignore;
      List.rev !params)
  else []

(* A type reference: a bare `User`, or a module-qualified path —
   `sync.WaitGroup`, `plot.internal.svg.DrawContext`. The last segment is
   the type name (UpperCamel); every segment before it names a module
   (lower_snake), so the split is visible in the spelling. Returns the
   dotted name and the span it covers. *)
and parse_type_ref_name st : string * Emo_support.Span.t =
  let start_span = span st in
  let segs = ref [] in
  let rec loop () =
    match kind st with
    | Tok.Upper_ident name ->
        let tok = advance st in
        segs := name :: !segs;
        tok.Tok.span
    | Tok.Lower_ident name ->
        advance st |> ignore;
        segs := name :: !segs;
        if not (at_op st Tok.Dot) then
          error "E2017" (span st)
            (Printf.sprintf "expected `.` and a type name after `%s`" name)
            ~hint:
              "a lowercase name in a type is a module prefix — write \
               `module.Type` or `module.Type[T]` (a module alias writes \
               `st.Set[T]`); a `const` aliases a module or value, never a type \
               name";
        advance st |> ignore;
        loop ()
    | t ->
        error "E2001" (span st)
          (Printf.sprintf "expected a type declaration, found %s"
             (describe_kind t))
  in
  let last_span = loop () in
  (String.concat "." (List.rev !segs), merge_span start_span last_span)

and parse_type_decl st =
  let tok = peek st in
  let base_span, base_desc =
    match tok.Tok.kind with
    | Tok.Upper_ident _ | Tok.Lower_ident _ ->
        let name, name_span = parse_type_ref_name st in
        if at_op st Tok.LBracket then (
          advance st |> ignore;
          if at_op st Tok.RBracket then
            error "E2001" (span st) "a type application needs type arguments";
          let args = ref [] in
          let rec loop () =
            args := parse_type_decl st :: !args;
            if at_op st Tok.Comma then (
              advance st |> ignore;
              if at_op st Tok.RBracket then
                error "E2001" (span st)
                  "type applications do not take a trailing comma");
            if not (at_op st Tok.RBracket) then loop ()
          in
          loop ();
          let close_span = span st in
          expect_op st Tok.RBracket "`]`" |> ignore;
          ( merge_span name_span close_span,
            Ast.Applied_type (name, List.rev !args) ))
        else (name_span, Ast.Named_type name)
    | Tok.Op Tok.LParen ->
        advance st |> ignore;
        let types = ref [] in
        let rec loop () =
          if at_op st Tok.RParen then ()
          else (
            types := parse_type_decl st :: !types;
            if at_op st Tok.Comma then (
              advance st |> ignore;
              if at_op st Tok.RParen then
                error "E2004" (span st)
                  "type tuples do not take a trailing comma");
            loop ())
        in
        loop ();
        let close_span = span st in
        expect_op st Tok.RParen "`)`" |> ignore;
        (merge_span tok.Tok.span close_span, Ast.Tuple_type (List.rev !types))
    | t ->
        error "E2001" (span st)
          (Printf.sprintf "expected a type declaration, found %s"
             (describe_kind t))
  in
  if kind st = Tok.Op Tok.Question && not (newline_before st) then (
    let q = advance st in
    if q.Tok.span.Emo_support.Span.start <> base_span.Emo_support.Span.stop then
      error "E2001" q.Tok.span "the optional `?` must touch its type"
        ~hint:"write `Node?`, not `Node ?`";
    let base = { Ast.type_span = base_span; type_desc = base_desc } in
    {
      Ast.type_span = merge_span base_span q.Tok.span;
      type_desc = Ast.Optional_type base;
    })
  else { Ast.type_span = base_span; type_desc = base_desc }

and parse_string st =
  let start_span = span st in
  let parts = ref [] in
  let rec loop () =
    match kind st with
    | Tok.String_chunk text ->
        advance st |> ignore;
        parts := Ast.Literal_text text :: !parts;
        loop ()
    | Tok.Interp_open ->
        advance st |> ignore;
        let e = parse_expr st in
        (match kind st with
        | Tok.Interp_close -> advance st |> ignore
        | t ->
            error "E2001" (span st)
              (Printf.sprintf
                 "expected `}` to close the interpolation, found %s"
                 (describe_kind t)));
        parts := Ast.Part_expr e :: !parts;
        loop ()
    | Tok.String_end ->
        let close_span = span st in
        advance st |> ignore;
        let desc =
          match List.rev !parts with
          | [] -> Ast.String ""
          | [ Ast.Literal_text text ] -> Ast.String text
          | parts -> Ast.Interpolated parts
        in
        node (merge_span start_span close_span) desc
    | t ->
        error "E2001" (span st)
          (Printf.sprintf "expected the rest of the string, found %s"
             (describe_kind t))
  in
  loop ()

(* The tail of an enum-member pattern: a `.` then the member name. The
   type name is already assembled in [segs]. *)
and parse_enum_member_tail st start_span segs =
  expect_op st Tok.Dot "`.`" |> ignore;
  match kind st with
  | Tok.Lower_ident member ->
      let mspan = (advance st).Tok.span in
      let tname = String.concat "." (List.rev segs) in
      {
        Ast.pattern_span = merge_span start_span mspan;
        pattern_desc = Ast.Enum_member (tname, member);
      }
  | t ->
      error "E2007" (span st)
        (Printf.sprintf "expected an enum member after `%s.`, found %s"
           (String.concat "." (List.rev segs))
           (describe_kind t))

and parse_pattern st =
  let tok = peek st in
  match tok.Tok.kind with
  | Tok.Op Tok.Dot -> (
      let dot = advance st in
      match kind st with
      | Tok.Lower_ident member ->
          let mtok = advance st in
          {
            Ast.pattern_span = merge_span dot.Tok.span mtok.Tok.span;
            pattern_desc = Ast.Enum_member_shorthand member;
          }
      | t ->
          error "E2007" (span st)
            (Printf.sprintf "expected an enum member after `.`, found %s"
               (describe_kind t)))
  | Tok.Upper_ident tname ->
      let tok = advance st in
      if not (at_op st Tok.Dot) then
        error "E2007" (span st) "enum members are matched by qualified name"
          ~hint:"write `Color.red`, not a bare type name";
      parse_enum_member_tail st tok.Tok.span [ tname ]
  | Tok.Lower_ident "_" ->
      advance st |> ignore;
      { Ast.pattern_span = tok.Tok.span; pattern_desc = Ast.Wildcard }
  | Tok.Lower_ident first ->
      (* A lower-led chain is a module-qualified enum pattern
         (`plot.Scale.linear`); a lone lower ident is a binding. *)
      let tok = advance st in
      if not (at_op st Tok.Dot) then (
        check_snake st tok "binding" ~allow_question:false;
        {
          Ast.pattern_span = tok.Tok.span;
          pattern_desc = Ast.Pattern_binding first;
        })
      else
        let start_span = tok.Tok.span in
        let segs = ref [ first ] in
        let rec chain () =
          advance st |> ignore;
          match kind st with
          | Tok.Lower_ident s ->
              let stok = advance st in
              segs := s :: !segs;
              if at_op st Tok.Dot then chain ()
              else
                (* the last lower segment is the member, the rest the type *)
                let tname = String.concat "." (List.rev (List.tl !segs)) in
                {
                  Ast.pattern_span = merge_span start_span stok.Tok.span;
                  pattern_desc = Ast.Enum_member (tname, s);
                }
          | Tok.Upper_ident s ->
              advance st |> ignore;
              segs := s :: !segs;
              if not (at_op st Tok.Dot) then
                error "E2007" (span st)
                  "enum members are matched by qualified name"
                  ~hint:"write `Color.red`, not a bare type name";
              parse_enum_member_tail st start_span !segs
          | t ->
              error "E2007" (span st)
                (Printf.sprintf
                   "expected a module or type name in the enum pattern, found \
                    %s"
                   (describe_kind t))
        in
        chain ()
  | Tok.Int64 n ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_int n);
      }
  | Tok.Byte n ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_byte n);
      }
  | Tok.Float f ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_float f);
      }
  | Tok.Char c ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_char c);
      }
  | Tok.True ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_bool true);
      }
  | Tok.False ->
      advance st |> ignore;
      {
        Ast.pattern_span = tok.Tok.span;
        pattern_desc = Ast.Pattern_literal (Ast.L_bool false);
      }
  | Tok.String_chunk _ | Tok.String_end | Tok.Interp_open -> (
      match (parse_string st).Ast.desc with
      | Ast.String text ->
          {
            Ast.pattern_span = tok.Tok.span;
            pattern_desc = Ast.Pattern_literal (Ast.L_string text);
          }
      | _ ->
          error "E2007" (span st) "patterns match plain strings only"
            ~hint:"interpolation in a pattern would never match a known value")
  | Tok.Op Tok.LParen ->
      advance st |> ignore;
      if at_op st Tok.RParen then
        { Ast.pattern_span = tok.Tok.span; pattern_desc = Ast.Tuple_pattern [] }
      else
        let patterns = ref [ parse_pattern st ] in
        while at_op st Tok.Comma do
          advance st |> ignore;
          if at_op st Tok.RParen then
            error "E2004" (span st) "patterns do not take a trailing comma";
          patterns := parse_pattern st :: !patterns
        done;
        let close_span = span st in
        expect_op st Tok.RParen "`)`" |> ignore;
        {
          Ast.pattern_span = merge_span tok.Tok.span close_span;
          pattern_desc = Ast.Tuple_pattern (List.rev !patterns);
        }
  | t ->
      error "E2007" (span st)
        (Printf.sprintf "expected a pattern, found %s" (describe_kind t))

and parse_branches ~wildcard_fallback st =
  let branches = ref [] in
  let first = ref true in
  let rec loop () =
    if at_op st Tok.RBrace || at_eof st then ()
    else (
      if (not !first) && not (newline_before st) then
        error "E2007" (span st) "branches are separated by newlines";
      first := false;
      let is_default =
        match kind st with Tok.Keyword Tok.Default -> true | _ -> false
      in
      let pattern =
        if is_default then
          let tok = advance st in
          { Ast.pattern_span = tok.Tok.span; pattern_desc = Ast.Wildcard }
        else parse_pattern st
      in
      (match pattern.Ast.pattern_desc with
      | Ast.Wildcard when is_default && at_keyword st Tok.When ->
          error "E2007" (span st)
            "a `default` branch cannot carry a `when` guard"
            ~hint:"a `default` branch is the unconditional fallback"
      | Ast.Wildcard
        when (not is_default) && (not wildcard_fallback)
             && not (at_keyword st Tok.When) ->
          error "E2007" pattern.Ast.pattern_span
            "`_` is not a `case` fallback; write `default`"
            ~hint:
              "write `default then { ... }`; `_` still discards a slot inside \
               a pattern like `(R.ok, _)`"
      | _ -> ());
      let guard =
        if at_keyword st Tok.When then (
          advance st |> ignore;
          Some (parse_expr st))
        else None
      in
      expect_keyword st Tok.Then "`then`"
        ~hint:"a branch body starts with `then`: `pattern then { ... }`"
      |> ignore;
      let body, _ = parse_block st in
      branches := { Ast.pattern; guard; body } :: !branches;
      loop ())
  in
  loop ();
  List.rev !branches

(* Parses a source that holds exactly one expression. *)
let parse_expr_source ~file ~source =
  let stream = Emo_lexer.lex ~file ~source in
  let st =
    {
      stream;
      file;
      source;
      in_init = false;
      in_class = false;
      brace_opens_body = false;
      prev_kind = None;
      manifest = false;
      in_valued_function = false;
      pending = ref [];
    }
  in
  let e = parse_expr st in
  if not (at_eof st) then
    error "E2001" (span st)
      (Printf.sprintf "unexpected %s after the expression" (describe_here st));
  e

(* Skips tokens until the next top-level item can start. Only declarations
   and bindings anchor the resync — statement keywords inside a half-parsed
   body would cascade. Always moves past the token the error was reported
   at. *)
let resync st =
  let is_item_start = function
    | Tok.Keyword
        ( Tok.Def | Tok.Struct | Tok.Class | Tok.Interface | Tok.Enum | Tok.Emo
        | Tok.Const | Tok.Var ) ->
        true
    | _ -> false
  in
  let rec loop first =
    if at_eof st then ()
    else if (not first) && newline_before st && is_item_start (kind st) then ()
    else (
      advance st |> ignore;
      loop false)
  in
  loop true

(* Whether the item at the cursor is a declaration that holds a body in
   braces — a struct, an interface, an enum, or an `emo` group — read past
   the directive lines attached above it. *)
let holds_body st =
  let rec look i =
    match (Emo_lexer.Stream.peek_ahead st.stream i).Tok.kind with
    | Tok.Directive _ -> look (i + 1)
    | Tok.Keyword (Tok.Struct | Tok.Class | Tok.Interface | Tok.Enum | Tok.Emo)
      ->
        true
    | _ -> false
  in
  look 0

(* The resync after an error in a declaration that holds a body: the whole
   declaration goes, its body and its closing brace with it. A body's
   members begin with the keywords top-level items begin with — `def`,
   `const`, `var` — so the ordinary resync would stop at the first of them
   and read the rest of the body as top-level code, reporting each member
   again where it does not belong. [start] is the cursor where the
   declaration began: the braces its tokens opened say whether the body is
   already under way, and one whose body has not opened yet takes the brace
   still waiting on its own line. A body whose members were read and one of
   them failed (parse_members) leaves its closing brace for this: the count
   is still one, and the skip ends right there. *)
let resync_body st start =
  let consume () = ignore (advance st) in
  let rec past_body depth =
    if at_eof st then ()
    else
      let k = kind st in
      consume ();
      match k with
      | Tok.Op Tok.LBrace -> past_body (depth + 1)
      | Tok.Op Tok.RBrace when depth > 1 -> past_body (depth - 1)
      | Tok.Op Tok.RBrace -> ()
      | _ -> past_body depth
  in
  let brace_on_line =
    let rec look i =
      let t = Emo_lexer.Stream.peek_ahead st.stream i in
      if t.Tok.kind = Tok.Eof then None
      else if i > 0 && t.Tok.newline_before then None
      else if t.Tok.kind = Tok.Op Tok.LBrace then Some i
      else look (i + 1)
    in
    look 0
  in
  match (opened_braces st start, brace_on_line) with
  | opened, _ when opened > 0 -> past_body opened
  | _, Some i ->
      for _ = 0 to i do
        consume ()
      done;
      past_body 1
  | _, None -> resync st

(* Parses a file, recovering from item-level errors: after a diagnostic it
   resyncs at the next top-level item and keeps going, reporting as many
   errors as possible in one pass. `manifest` picks the profile; the
   ordinary names below are the module profile's wrappers. *)
let parse_program_with_diagnostics_in ~manifest ~file ~source =
  let stream = Emo_lexer.lex ~file ~source in
  let st =
    {
      stream;
      file;
      source;
      in_init = false;
      in_class = false;
      brace_opens_body = false;
      prev_kind = None;
      manifest;
      in_valued_function = false;
      pending = ref [];
    }
  in
  let items = ref [] in
  let diagnostics = ref [] in
  let rec loop () =
    if at_eof st then ()
    else
      let start = Emo_lexer.Stream.position st.stream in
      let bodied = holds_body st in
      match parse_item st with
      | item ->
          items := item :: !items;
          loop ()
      | exception Error diagnostic ->
          (* the diagnostics of the members that failed after the one
             the item failed on, in their order *)
          let riding = !(st.pending) in
          st.pending := [];
          diagnostics := List.rev_append riding (diagnostic :: !diagnostics);
          (* the next item stands at the top level, whatever mode the
             broken one was in when it failed *)
          st.in_init <- false;
          st.in_class <- false;
          st.brace_opens_body <- false;
          st.in_valued_function <- false;
          if bodied then resync_body st start else resync st;
          loop ()
  in
  loop ();
  (List.rev !items, List.rev !diagnostics)

(* The module profile: an ordinary Emo file, where a string is never an
   assignment target. The manifest profile is `parse_program_in
   ~manifest:true`, which `Emo_pkg` is the only caller of. *)
let parse_program_with_diagnostics ~file ~source =
  parse_program_with_diagnostics_in ~manifest:false ~file ~source

(* Parses a file: a sequence of top-level items ended by newlines. Raises on
   the first diagnostic. Duplicate `import`s of one package in a file are
   an error. In the manifest profile a `deps` entry's name is a string
   literal and so may stand in assignment-target position. *)
let parse_program_in ~manifest ~file ~source =
  match parse_program_with_diagnostics_in ~manifest ~file ~source with
  | items, [] ->
      let seen = Hashtbl.create 4 in
      List.iter
        (fun item ->
          match item.Ast.item_desc with
          | Ast.Item_import name -> (
              match Hashtbl.find_opt seen name with
              | Some span ->
                  error "E2010" span
                    (Printf.sprintf "`import \"%s\"` appears twice in this file"
                       name)
              | None -> Hashtbl.replace seen name item.Ast.item_span)
          | _ -> ())
        items;
      items
  | _, first :: _ -> raise (Error first)

let parse_program ~file ~source = parse_program_in ~manifest:false ~file ~source
