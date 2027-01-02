open Emo_support

let tc name f = Alcotest.test_case name `Quick f

let render pp v =
  let buf = Buffer.create 64 in
  let fmt = Format.formatter_of_buffer buf in
  Format.pp_set_margin fmt 10000;
  pp fmt v;
  Format.pp_print_flush fmt ();
  Buffer.contents buf

let pp_list pp fmt xs =
  Format.pp_print_list
    ~pp_sep:(fun f () -> Format.pp_print_char f ' ')
    pp fmt xs

let binop_spelling = function
  | Emo_ast.Eq -> "=="
  | Emo_ast.Ne -> "!="
  | Emo_ast.Lt -> "<"
  | Emo_ast.Le -> "<="
  | Emo_ast.Gt -> ">"
  | Emo_ast.Ge -> ">="
  | Emo_ast.Add -> "+"
  | Emo_ast.Sub -> "-"
  | Emo_ast.Mul -> "*"
  | Emo_ast.Div -> "/"
  | Emo_ast.Mod -> "%"
  | Emo_ast.Bit_and -> "&"
  | Emo_ast.Bit_or -> "|"
  | Emo_ast.Bit_xor -> "^"
  | Emo_ast.Shl -> "<<"
  | Emo_ast.Shr -> ">>"
  | Emo_ast.And -> "&&"
  | Emo_ast.Or -> "||"

let rec pp_expr fmt (e : Emo_ast.expr) =
  match e.Emo_ast.desc with
  | Int64 n -> Format.fprintf fmt "%Ld" n
  | Byte n -> Format.fprintf fmt "%dB" n
  | Float f -> Format.fprintf fmt "%g" f
  | Char c -> Format.fprintf fmt "'%s'" (Emo_support.Utf8.encode c)
  | Bool b -> Format.fprintf fmt "%b" b
  | String s -> Format.fprintf fmt "%S" s
  | Interpolated parts ->
      Format.fprintf fmt "(string @[<hov>%a@])" (pp_list pp_part) parts
  | Ident s -> Format.pp_print_string fmt s
  | Type_ident s -> Format.fprintf fmt "(type %s)" s
  | Self -> Format.pp_print_string fmt "self"
  | Member (e, n) -> Format.fprintf fmt "(%a.%s)" pp_expr e n
  | Index (e, i) -> Format.fprintf fmt "(%a[%a])" pp_expr e pp_expr i
  | Call (callee, ([] as args)) ->
      Format.fprintf fmt "(%a call%a)" pp_expr callee (pp_list pp_arg) args
  | Call (callee, args) ->
      Format.fprintf fmt "(%a call @[<hov>%a@])" pp_expr callee (pp_list pp_arg)
        args
  | Arrow_block (params, body) ->
      Format.fprintf fmt "(block @[<hov>%a|%a@])" (pp_list pp_param) params
        (pp_list pp_stmt) body
  | Tuple ([] as es) -> Format.fprintf fmt "(tuple%a)" (pp_list pp_expr) es
  | Tuple es -> Format.fprintf fmt "(tuple @[<hov>%a@])" (pp_list pp_expr) es
  | Array_literal ([] as es) ->
      Format.fprintf fmt "(array%a)" (pp_list pp_expr) es
  | Array_literal es ->
      Format.fprintf fmt "(array @[<hov>%a@])" (pp_list pp_expr) es
  | Map_literal ([] as es) -> Format.fprintf fmt "(map%a)" (pp_list pp_entry) es
  | Map_literal es ->
      Format.fprintf fmt "(map @[<hov>%a@])" (pp_list pp_entry) es
  | Unary (op, e) ->
      Format.fprintf fmt "(%s %a)"
        (match op with
        | Emo_ast.Not -> "!"
        | Emo_ast.Neg -> "-"
        | Emo_ast.Bit_not -> "~")
        pp_expr e
  | Binary (op, l, r) ->
      Format.fprintf fmt "(%s %a %a)" (binop_spelling op) pp_expr l pp_expr r
  | If_expr { cond; then_expr; else_expr } ->
      Format.fprintf fmt "(if %a %a %a)" pp_expr cond pp_expr then_expr pp_expr
        else_expr
  | Do e -> Format.fprintf fmt "(do %a)" pp_expr e
  | Quote _ -> Format.fprintf fmt "(quote ...)"

and pp_part fmt = function
  | Emo_ast.Literal_text s -> Format.fprintf fmt "%S" s
  | Emo_ast.Part_expr e -> Format.fprintf fmt "(interp %a)" pp_expr e

and pp_arg fmt { Emo_ast.arg_name; arg_value } =
  match arg_name with
  | Some n -> Format.fprintf fmt "%s: %a" n pp_expr arg_value
  | None -> pp_expr fmt arg_value

and pp_entry fmt (k, v) = Format.fprintf fmt "(%a %a)" pp_expr k pp_expr v

and pp_param fmt { Emo_ast.param_name; param_type } =
  Format.fprintf fmt "(param %s %a)" param_name pp_type_ann param_type

and pp_type_ann fmt { Emo_ast.type_desc; _ } =
  match type_desc with
  | Emo_ast.Named_type s -> Format.pp_print_string fmt s
  | Emo_ast.Applied_type (s, args) ->
      Format.fprintf fmt "%s[%a]" s (pp_list pp_type_ann) args
  | Emo_ast.Tuple_type ts ->
      Format.fprintf fmt "(tuple_type @[<hov>%a@])" (pp_list pp_type_ann) ts
  | Emo_ast.Optional_type t -> Format.fprintf fmt "%a?" pp_type_ann t

and pp_stmt fmt (s : Emo_ast.stmt) =
  match s.Emo_ast.stmt_desc with
  | Emo_ast.Expr_stmt e -> pp_expr fmt e
  | Emo_ast.Binding { mutable_; pattern; annotation; init } ->
      let declared fmt () =
        match annotation with
        | None -> ()
        | Some t -> Format.fprintf fmt " %a" pp_type_ann t
      in
      Format.fprintf fmt "(%s %a%a %a)"
        (if mutable_ then "var" else "const")
        pp_pattern pattern declared () pp_expr init
  | Emo_ast.Assign { target; value; _ } ->
      Format.fprintf fmt "(= %a %a)" pp_expr target pp_expr value
  | Emo_ast.Return None -> Format.pp_print_string fmt "return"
  | Emo_ast.Return (Some e) -> Format.fprintf fmt "(return %a)" pp_expr e
  | Emo_ast.Raise e -> Format.fprintf fmt "(raise %a)" pp_expr e
  | Emo_ast.If { cond; then_body; else_body } -> (
      Format.fprintf fmt "(if %a then @[<hov>%a@]" pp_expr cond
        (pp_list pp_stmt) then_body;
      match else_body with
      | None -> Format.fprintf fmt "@])"
      | Some body ->
          Format.fprintf fmt " else @[<hov>%a@])" (pp_list pp_stmt) body)
  | Emo_ast.Case { scrutinee; branches } ->
      Format.fprintf fmt "(case %a @[<hov>%a@])" pp_expr scrutinee
        (pp_list pp_branch) branches
  | Emo_ast.Receive branches ->
      Format.fprintf fmt "(receive @[<hov>%a@])" (pp_list pp_branch) branches
  | Emo_ast.Send { target; message } ->
      Format.fprintf fmt "(<- %a %a)" pp_expr target pp_expr message
  | Emo_ast.While { cond; body } ->
      Format.fprintf fmt "(while %a @[<hov>%a@])" pp_expr cond (pp_list pp_stmt)
        body
  | Emo_ast.For { init; cond; post; body } ->
      Format.fprintf fmt "(for %a %a %a @[<hov>%a@])" pp_stmt init pp_expr cond
        pp_stmt post (pp_list pp_stmt) body
  | Emo_ast.Break -> Format.pp_print_string fmt "break"
  | Emo_ast.Continue -> Format.pp_print_string fmt "continue"

and pp_branch fmt { Emo_ast.pattern; guard; body } =
  Format.fprintf fmt "(branch %a%a |@[<hov>%a@])" pp_pattern pattern
    (fun fmt g ->
      match g with
      | None -> ()
      | Some e -> Format.fprintf fmt " when %a" pp_expr e)
    guard (pp_list pp_stmt) body

and pp_pattern fmt (p : Emo_ast.pattern) =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Enum_member (t, m) -> Format.fprintf fmt "%s.%s" t m
  | Emo_ast.Enum_member_shorthand m -> Format.fprintf fmt ".%s" m
  | Emo_ast.Pattern_literal l -> pp_literal fmt l
  | Emo_ast.Pattern_binding s -> Format.pp_print_string fmt s
  | Emo_ast.Wildcard -> Format.pp_print_string fmt "_"
  | Emo_ast.Tuple_pattern ps ->
      Format.fprintf fmt "(tuple @[<hov>%a@])" (pp_list pp_pattern) ps

and pp_literal fmt = function
  | Emo_ast.L_int n -> Format.fprintf fmt "%Ld" n
  | Emo_ast.L_byte n -> Format.fprintf fmt "%dB" n
  | Emo_ast.L_float f -> Format.fprintf fmt "%g" f
  | Emo_ast.L_char c -> Format.fprintf fmt "'%s'" (Emo_support.Utf8.encode c)
  | Emo_ast.L_string s -> Format.fprintf fmt "%S" s
  | Emo_ast.L_bool b -> Format.fprintf fmt "%b" b

and pp_item fmt (i : Emo_ast.item) =
  match i.Emo_ast.item_desc with
  | Emo_ast.Item_stmt s -> pp_stmt fmt s
  | Emo_ast.Item_foreign _ -> ignore fmt
  | Emo_ast.Item_def d -> pp_fun_def fmt d
  | Emo_ast.Item_struct c -> pp_struct_def fmt c
  | Emo_ast.Item_class c -> Format.fprintf fmt "(class %s)" c.Emo_ast.class_name
  | Emo_ast.Item_interface i -> pp_interface_def fmt i
  | Emo_ast.Item_enum e -> pp_enum_def fmt e
  | Emo_ast.Item_emo_group g ->
      Format.fprintf fmt "(emo group %s)" g.Emo_ast.group_name
  | Emo_ast.Item_import name -> Format.fprintf fmt "(import %s)" name

and pp_params fmt = function
  | [] -> Format.pp_print_string fmt "()"
  | ps -> pp_list pp_param fmt ps

and pp_fun_def fmt (d : Emo_ast.fun_def) =
  if d.Emo_ast.def_name = "init" && Option.is_none d.Emo_ast.def_return then
    Format.fprintf fmt "(init %a|@[<hov>%a@])" pp_params d.Emo_ast.def_params
      (pp_list pp_stmt) d.Emo_ast.def_body
  else
    match d.Emo_ast.def_return with
    | None ->
        Format.fprintf fmt "(def %s %a Void |@[<hov>%a@])" d.Emo_ast.def_name
          pp_params d.Emo_ast.def_params (pp_list pp_stmt) d.Emo_ast.def_body
    | Some ret ->
        Format.fprintf fmt "(def %s %a %a |@[<hov>%a@])" d.Emo_ast.def_name
          pp_params d.Emo_ast.def_params pp_type_ann ret (pp_list pp_stmt)
          d.Emo_ast.def_body

and pp_method_sig fmt (s : Emo_ast.method_sig) =
  Format.fprintf fmt "(sig %s @[<hov>%a@] %a)" s.Emo_ast.sig_name pp_params
    s.Emo_ast.sig_params pp_type_ann s.Emo_ast.sig_return

and pp_field fmt (f : Emo_ast.field) =
  Format.fprintf fmt "(field %s)" f.Emo_ast.field_name

and pp_fields fmt = function
  | [] -> Format.pp_print_string fmt "(fields)"
  | fs -> Format.fprintf fmt "(fields @[<hov>%a@])" (pp_list pp_field) fs

and pp_struct_def fmt (c : Emo_ast.struct_def) =
  (* the head: the name, and the type parameters the struct declares *)
  let head =
    match c.Emo_ast.struct_type_params with
    | [] -> c.Emo_ast.struct_name
    | params -> c.Emo_ast.struct_name ^ "[" ^ String.concat " " params ^ "]"
  in
  match c.Emo_ast.struct_init with
  | Some init ->
      Format.fprintf fmt "(struct %s @[<hov>%a (init %a|@[<hov>%a@]) %a@])" head
        pp_fields c.Emo_ast.struct_fields pp_params init.Emo_ast.def_params
        (pp_list pp_stmt) init.Emo_ast.def_body (pp_list pp_fun_def)
        c.Emo_ast.struct_methods
  | None ->
      Format.fprintf fmt "(struct %s @[<hov>%a %a@])" head pp_fields
        c.Emo_ast.struct_fields (pp_list pp_fun_def) c.Emo_ast.struct_methods

and pp_interface_def fmt (i : Emo_ast.interface_def) =
  match i.Emo_ast.interface_methods with
  | [] -> Format.fprintf fmt "(interface %s)" i.Emo_ast.interface_name
  | methods ->
      Format.fprintf fmt "(interface %s @[<hov>%a@])" i.Emo_ast.interface_name
        (pp_list pp_method_sig) methods

and pp_enum_def fmt (e : Emo_ast.enum_def) =
  match e.Emo_ast.enum_members with
  | [] -> Format.fprintf fmt "(enum %s)" e.Emo_ast.enum_name
  | members ->
      Format.fprintf fmt "(enum %s @[<hov>%a@])" e.Emo_ast.enum_name
        (pp_list (fun fmt m -> Format.pp_print_string fmt m.Emo_ast.member_name))
        members

let expr : Emo_ast.expr Alcotest.testable =
  Alcotest.testable pp_expr (fun a b ->
      String.equal (render pp_expr a) (render pp_expr b))

let stmt : Emo_ast.stmt Alcotest.testable =
  Alcotest.testable pp_stmt (fun a b ->
      String.equal (render pp_stmt a) (render pp_stmt b))

let pattern : Emo_ast.pattern Alcotest.testable =
  Alcotest.testable pp_pattern (fun a b ->
      String.equal (render pp_pattern a) (render pp_pattern b))

let parse_expr source = Emo_parser.parse_expr_source ~file:"test.emo" ~source

let parse_err source =
  match parse_expr source with
  | _ -> Alcotest.fail "expected a parse error"
  | exception Emo_parser.Error diagnostic -> diagnostic

let code_of diagnostic =
  match diagnostic.Diagnostic.code with Some c -> c | None -> ""

let hint_of diagnostic =
  match diagnostic.Diagnostic.hint with
  | Some h -> h
  | None -> Alcotest.fail "expected a hint"

let expression_tests =
  [
    tc "the if expression parses with one-expression branches" (fun () ->
        Alcotest.check expr "shape"
          (parse_expr "if a { 1 } else { 2 }")
          (parse_expr "if a { 1 } else { 2 }");
        Alcotest.(check string)
          "shape" "(if a 1 2)"
          (render pp_expr (parse_expr "if a { 1 } else { 2 }")));
    tc "a parenthesized if expression stays unwrapped" (fun () ->
        Alcotest.(check string)
          "shape" "(if a 1 2)"
          (render pp_expr (parse_expr "(if a { 1 } else { 2 })")));
    tc "an if expression must fit on one line" (fun () ->
        let diagnostic = parse_err "if a {\n  1\n} else { 2 }" in
        Alcotest.(check string) "code" "E2024" (code_of diagnostic));
    tc "an if expression requires an else branch" (fun () ->
        let diagnostic = parse_err "if a { 1 }" in
        Alcotest.(check string) "code" "E2024" (code_of diagnostic));
    tc "an if expression branch holds exactly one expression" (fun () ->
        let diagnostic = parse_err "if a { 1 2 } else { 3 }" in
        Alcotest.(check string) "code" "E2024" (code_of diagnostic));
    tc "multiplication binds tighter than addition" (fun () ->
        Alcotest.check expr "shape" (parse_expr "1 + 2 * 3")
          (parse_expr "1 + (2 * 3)"));
    tc "and binds tighter than or" (fun () ->
        Alcotest.check expr "shape"
          (parse_expr "a && b || !c")
          (parse_expr "(a && b) || (! c)"));
    tc "unary binds tighter than multiplication" (fun () ->
        Alcotest.check expr "shape" (parse_expr "-a * b")
          (parse_expr "(-a) * b"));
    tc "postfix binds tighter than unary" (fun () ->
        Alcotest.(check string)
          "shape" "(- (a.b))"
          (render pp_expr (parse_expr "-a.b")));
    tc "comparisons do not chain" (fun () ->
        let diagnostic = parse_err "a < b < c" in
        Alcotest.(check string) "code" "E2002" (code_of diagnostic));
    tc "binary operators are left-associative" (fun () ->
        Alcotest.check expr "shape" (parse_expr "a - b - c")
          (parse_expr "(a - b) - c"));
    tc "member and index chain postfix" (fun () ->
        Alcotest.(check string)
          "shape" "(((a.b)[0]).c)"
          (render pp_expr (parse_expr "a.b[0].c")));
    tc "member and method dots continue a chain across newlines" (fun () ->
        Alcotest.check expr "aligned chain"
          (parse_expr
             "client.with_proxy(\"127.0.0.1\", 7892).connect_url(u, \
              5.0).close()")
          (parse_expr
             "client\n\
             \    .with_proxy(\"127.0.0.1\", 7892)\n\
             \        .connect_url(u, 5.0)\n\
             \ .close()");
        Alcotest.check expr "field across a newline" (parse_expr "a.b")
          (parse_expr "a\n  .b"));
    tc "a binding initializer chains dots on aligned following lines" (fun () ->
        let items =
          Emo_parser.parse_program ~file:"test.emo"
            ~source:
              "def f() (R, Websocket) {\n\
              \  return websocket\n\
              \              .with_proxy(\"127.0.0.1\", 7892)\n\
              \                       .connect_url(\"wss://example.com/ws\", \
               5.0)\n\
               }"
        in
        match items with
        | [ { Emo_ast.item_desc = Emo_ast.Item_def d; _ } ] -> (
            match d.Emo_ast.def_body with
            | [ { Emo_ast.stmt_desc = Emo_ast.Return (Some e); _ } ] ->
                Alcotest.check expr "chain shape"
                  (parse_expr
                     "websocket.with_proxy(\"127.0.0.1\", \
                      7892).connect_url(\"wss://example.com/ws\", 5.0)")
                  e
            | _ -> Alcotest.fail "expected one return statement")
        | _ -> Alcotest.fail "expected one def");
    tc "a newline before ( or [ does not fuse statements" (fun () ->
        let count_stmts body_src =
          match
            Emo_parser.parse_program ~file:"test.emo"
              ~source:("def f() {\n" ^ body_src ^ "\n}")
          with
          | [ { Emo_ast.item_desc = Emo_ast.Item_def d; _ } ] ->
              List.length d.Emo_ast.def_body
          | _ -> Alcotest.fail "expected one def"
        in
        Alcotest.(check int) "parens on next line" 2 (count_stmts "  a\n  (b)");
        Alcotest.(check int) "bracket on next line" 2 (count_stmts "  a\n  [0]");
        let binding_err =
          match
            Emo_parser.parse_program ~file:"test.emo"
              ~source:"def f() {\n  const x =\n    foo.bar()\n  println(x)\n}"
          with
          | _ -> Alcotest.fail "expected an error for initializer on next line"
          | exception Emo_parser.Error d -> d
        in
        Alcotest.(check string) "initializer code" "E2002" (code_of binding_err);
        let if_err =
          match parse_expr "if x { a\n  .b() } else { c }" with
          | _ -> Alcotest.fail "an if expression stayed multi-line"
          | exception Emo_parser.Error d -> d
        in
        Alcotest.(check string) "if expression code" "E2024" (code_of if_err));
    tc "single operator-free parens make one-element tuples" (fun () ->
        Alcotest.(check string)
          "shape" "(tuple a)"
          (render pp_expr (parse_expr "(a)")));
    tc "operator parens are groupings" (fun () ->
        Alcotest.check expr "shape" (parse_expr "(a + b)") (parse_expr "a + b"));
    tc "fixed-width literals parse with their width" (fun () ->
        Alcotest.(check string) "int64" "1" (render pp_expr (parse_expr "1"));
        Alcotest.(check string)
          "byte" "255B"
          (render pp_expr (parse_expr "255B"));
        Alcotest.(check string)
          "in arithmetic" "(+ 1 2)"
          (render pp_expr (parse_expr "1 + 2")));
    tc "array literals parse with elements" (fun () ->
        Alcotest.(check string)
          "shape" "(array 1 2 3)"
          (render pp_expr (parse_expr "[1, 2, 3]"));
        Alcotest.(check string)
          "nested" "(array 1 (array 2))"
          (render pp_expr (parse_expr "[1, [2]]")));
    tc "the empty array literal" (fun () ->
        Alcotest.(check string)
          "shape" "(array)"
          (render pp_expr (parse_expr "[]")));
    tc "arrays reject a trailing comma" (fun () ->
        let diagnostic = parse_err "[1,]" in
        Alcotest.(check string) "code" "E2004" (code_of diagnostic));
    tc "map literals parse key-value entries" (fun () ->
        Alcotest.(check string)
          "shape" {|(map ("a" 1) ("b" 2))|}
          (render pp_expr (parse_expr {|{ "a": 1, "b": 2 }|}));
        Alcotest.(check string)
          "non-string keys" {|(map (x 1) (2 "y"))|}
          (render pp_expr (parse_expr {|{ x: 1, 2: "y" }|})));
    tc "the empty map literal" (fun () ->
        Alcotest.(check string)
          "shape" "(map)"
          (render pp_expr (parse_expr "{}")));
    tc "maps reject a trailing comma" (fun () ->
        let diagnostic = parse_err {|{ "a": 1, }|} in
        Alcotest.(check string) "code" "E2004" (code_of diagnostic));
    tc "a map entry requires the colon" (fun () ->
        let diagnostic = parse_err {|{ "a" 1 }|} in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "a paren directly opening onto a paren is refused" (fun () ->
        let diagnostic = parse_err "((a))" in
        Alcotest.(check string) "code" "E1009" (code_of diagnostic));
    tc "pair tuples parse as call arguments" (fun () ->
        Alcotest.(check string)
          "shape" {|(f call (tuple "a" 1))|}
          (render pp_expr (parse_expr {|f(("a", 1))|})));
    tc "empty parens are the empty tuple" (fun () ->
        Alcotest.(check string)
          "shape" "(tuple)"
          (render pp_expr (parse_expr "()")));
    (* the printer emits a trailing space for empty lists *)
    tc "trailing comma in a tuple is rejected" (fun () ->
        let diagnostic = parse_err "(a,)" in
        Alcotest.(check string) "code" "E2004" (code_of diagnostic));
    tc "spans cover the whole expression" (fun () ->
        let e = parse_expr "1 + 2" in
        Alcotest.(check int) "start" 0 e.Emo_ast.span.Emo_support.Span.start;
        Alcotest.(check int) "stop" 5 e.Emo_ast.span.Emo_support.Span.stop);
  ]

let parse_program source = Emo_parser.parse_program ~file:"test.emo" ~source

let program_err source =
  match parse_program source with
  | _ -> Alcotest.fail "expected a parse error"
  | exception Emo_parser.Error diagnostic -> diagnostic

let call_tests =
  [
    tc "positional and named arguments mix" (fun () ->
        Alcotest.(check string)
          "shape" "(f call a b k: c)"
          (render pp_expr (parse_expr "f(a, b, k: c)")));
    tc "named arguments come first in the shape" (fun () ->
        Alcotest.(check string)
          "shape" "(hello call name: world)"
          (render pp_expr (parse_expr "hello(name: world)")));
    tc "call parens must touch the callee" (fun () ->
        let diagnostic = program_err "f (a)" in
        Alcotest.(check string) "code" "E2003" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:3"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a block after the call's arrow is its final argument" (fun () ->
        Alcotest.(check string)
          "shape" "(page call title: home (block |(render call)))"
          (render pp_expr (parse_expr "page(title: home) -> { render() }")));
    tc "a zero-parameter block may keep its empty pair" (fun () ->
        Alcotest.check expr "shape"
          (parse_expr "page(title: home) -> { render() }")
          (parse_expr "page(title: home) -> () { render() }"));
    tc "a bare brace after a call is refused" (fun () ->
        let diagnostic = parse_err "page(title: home) { render() }" in
        Alcotest.(check string) "code" "E2040" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:19"
          (Span.to_string diagnostic.Diagnostic.span);
        Alcotest.(check string)
          "hint"
          "write `page(title: home) -> { ... }`; with parameters, `page(title: \
           home) -> (x Int64) { ... }`"
          (hint_of diagnostic));
    tc "a bare brace after a bare name is refused" (fun () ->
        let diagnostic = program_err {|config { name = "a" }|} in
        Alcotest.(check string) "code" "E2040" (code_of diagnostic);
        Alcotest.(check string)
          "hint"
          "write `config() -> { ... }`; with parameters, `config() -> (x \
           Int64) { ... }`"
          (hint_of diagnostic));
    tc "the hint names the reader's call on one line" (fun () ->
        let diagnostic = parse_err "f(\n  a,\n  b\n) { g() }" in
        Alcotest.(check string)
          "hint"
          "write `f( a, b ) -> { ... }`; with parameters, `f( a, b ) -> (x \
           Int64) { ... }`"
          (hint_of diagnostic));
    tc "a bare brace inside a condition's block is refused" (fun () ->
        let diagnostic =
          program_err
            "if list(users) -> (user User) { render(user) { x } } {\n  y\n}"
        in
        Alcotest.(check string) "code" "E2040" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:46"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "argument lists reject trailing commas" (fun () ->
        let diagnostic = parse_err "f(a,)" in
        Alcotest.(check string) "code" "E2003" (code_of diagnostic));
    tc "a block holds one statement per line" (fun () ->
        Alcotest.(check string)
          "shape" "(f call a (block |x y))"
          (render pp_expr (parse_expr "f(a) -> {\n  x\n  y\n}")));
    tc "return may omit its value at the end of a block" (fun () ->
        Alcotest.(check string)
          "shape" "(f call (block |return))"
          (render pp_expr (parse_expr "f() -> {\n  return\n}")));
    tc "same-line statements are rejected" (fun () ->
        let diagnostic = program_err "f() -> { a b }" in
        Alcotest.(check string) "code" "E2002" (code_of diagnostic));
    tc "programs are newline-separated statements" (fun () ->
        match parse_program "a\nb" with
        | [ first; second ] ->
            Alcotest.(check string) "first" "a" (render pp_item first);
            Alcotest.(check string) "second" "b" (render pp_item second)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 2 statements, got %d"
                 (List.length stmts)));
  ]

let control_tests =
  [
    tc "an arrow block takes type-declared parameters" (fun () ->
        Alcotest.(check string)
          "shape" "(block (param x Int64) (param y Float64)|(return x))"
          (render pp_expr
             (parse_expr "-> (x Int64, y Float64) {\n  return x\n}")));
    tc "an arrow block with no parameters may keep the empty pair" (fun () ->
        Alcotest.(check string)
          "shape" "(block |(return 1))"
          (render pp_expr (parse_expr "-> () {\n  return 1\n}")));
    tc "an arrow block with no parameters drops the pair" (fun () ->
        Alcotest.(check string)
          "shape" "(block |(return 1))"
          (render pp_expr (parse_expr "-> {\n  return 1\n}")));
    tc "an arrow block takes a parameter list or its body" (fun () ->
        let diagnostic = parse_err "-> return 1" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "arrow block parameters need type declarations" (fun () ->
        let diagnostic = parse_err "-> (x) { x }" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "if without else" (fun () ->
        match parse_program "if a {\n  b\n}" with
        | [ if_stmt ] ->
            Alcotest.(check string)
              "shape" "(if a then b)" (render pp_item if_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "if with else" (fun () ->
        match parse_program "if a {\n  b\n} else {\n  c\n}" with
        | [ if_stmt ] ->
            Alcotest.(check string)
              "shape" "(if a then b else c)" (render pp_item if_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "else must stay on the closing brace's line" (fun () ->
        let diagnostic = program_err "if a {\n  b\n}\nelse {\n  c\n}" in
        Alcotest.(check string) "code" "E2005" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:4:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "else-if chaining does not exist" (fun () ->
        let diagnostic = program_err "if a {\n  b\n} else if c {\n  d\n}" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "a further test is an if nested in the else block" (fun () ->
        match
          parse_program "if a {\n  b\n} else {\n  if c {\n    d\n  }\n}"
        with
        | [ if_stmt ] ->
            Alcotest.(check string)
              "shape" "(if a then b else (if c then d))"
              (render pp_item if_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "the if body opens on the condition's line" (fun () ->
        let diagnostic = program_err "if a\n{ b }" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "if works as a statement inside blocks" (fun () ->
        Alcotest.(check string)
          "shape" "(f call (block |(if done then return) return))"
          (render pp_expr
             (parse_expr "f() -> {\n  if done {\n    return\n  }\n  return\n}")));
  ]

let stmt_tests =
  [
    tc "const and var bindings" (fun () ->
        match parse_program "const x = 1\nvar y = x + 2" with
        | [ x; y ] ->
            Alcotest.(check string) "const" "(const x 1)" (render pp_item x);
            Alcotest.(check string) "var" "(var y (+ x 2))" (render pp_item y)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 2 statements, got %d"
                 (List.length stmts)));
    tc "a binding takes a full pattern in place of the name" (fun () ->
        match
          parse_program "const (R.ok, body) = pick()\nvar (a, b) = pair()"
        with
        | [ ok_binding; pair_binding ] ->
            Alcotest.(check string)
              "the assert-match binding" "(const (tuple R.ok body) (pick call))"
              (render pp_item ok_binding);
            Alcotest.(check string)
              "a var destructures too" "(var (tuple a b) (pair call))"
              (render pp_item pair_binding)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 2 statements, got %d"
                 (List.length stmts)));
    tc "the wildcard binds nothing and still parses" (fun () ->
        match parse_program "const _ = side_effect()" with
        | [ wildcard ] ->
            Alcotest.(check string)
              "wildcard" "(const _ (side_effect call))"
              (render pp_item wildcard)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "a group's const binds a plain name" (fun () ->
        let diagnostic =
          program_err "emo Math {\n  const (R.ok, tau) = split()\n}"
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic);
        Alcotest.(check string)
          "message" "a group's `const` binds a plain name"
          diagnostic.Diagnostic.message);
    tc "a binding name cannot end in a question mark" (fun () ->
        let diagnostic = program_err "const is_x? = true" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "the loop words are reserved and report as such" (fun () ->
        List.iter
          (fun (source, word) ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2007" (code_of diagnostic);
            Alcotest.(check string)
              ("message of " ^ source)
              (Printf.sprintf "expected a pattern, found `%s` (a reserved word)"
                 word)
              diagnostic.Diagnostic.message)
          [
            ("var for = 3", "for");
            ("var while = 3", "while");
            ("var break = 3", "break");
            ("var continue = 3", "continue");
          ]);
    tc "the initializer stays on the = line" (fun () ->
        let diagnostic = program_err "const x =\n1" in
        Alcotest.(check string) "code" "E2002" (code_of diagnostic));
    tc "send statements carry target and message" (fun () ->
        match parse_program "pid <- message" with
        | [ send_stmt ] ->
            Alcotest.(check string)
              "shape" "(<- pid message)" (render pp_item send_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "send targets may be member paths" (fun () ->
        match parse_program "box.value <- 1" with
        | [ send_stmt ] ->
            Alcotest.(check string)
              "shape" "(<- (box.value) 1)" (render pp_item send_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "do wraps a call and yields the pid" (fun () ->
        Alcotest.(check string)
          "shape" "(do (worker call x))"
          (render pp_expr (parse_expr "do worker(x)")));
    tc "do accepts an immediately invoked block" (fun () ->
        Alcotest.(check string)
          "shape" "(do ((block |(return 1)) call))"
          (render pp_expr (parse_expr "do -> () {\n  return 1\n}()")));
    tc "do rejects a non-call operand" (fun () ->
        let diagnostic = parse_err "do x" in
        Alcotest.(check string) "code" "E2008" (code_of diagnostic));
    tc "case matches enum members and default" (fun () ->
        match
          parse_program
            "case c {\n\
            \  Color.red then { return 1 }\n\
            \  default then { return 2 }\n\
             }"
        with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape"
              "(case c (branch Color.red |(return 1)) (branch _ |(return 2)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "a leading-dot pattern is an enum member shorthand" (fun () ->
        match
          parse_program
            "case c {\n  .red then { return 1 }\n  default then { return 2 }\n}"
        with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape"
              "(case c (branch .red |(return 1)) (branch _ |(return 2)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "a leading dot needs an enum member name" (fun () ->
        let diagnostic = program_err "case c {\n  .Red then { return 1 }\n}" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "case branches may carry guards" (fun () ->
        match
          parse_program
            "case c {\n\
            \  Color.red when loud then { return 1 }\n\
            \  default then { return 2 }\n\
             }"
        with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape"
              "(case c (branch Color.red when loud |(return 1)) (branch _ \
               |(return 2)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "tuple patterns destructure by position" (fun () ->
        match
          parse_program
            "case p {\n  (Color.red, count) then { return count }\n}"
        with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape"
              "(case p (branch (tuple Color.red count) |(return count)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "fixed-width literals are patterns" (fun () ->
        match
          parse_program
            "case n {\n  10B then { return 1 }\n  2 then { return 2 }\n}"
        with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape" "(case n (branch 10B |(return 1)) (branch 2 |(return 2)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "a bare type name is not a pattern" (fun () ->
        let diagnostic = program_err "case c {\n  Red then { return 1 }\n}" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "a bare lowercase name is a binding pattern" (fun () ->
        match parse_program "case c {\n  other then { return 1 }\n}" with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape" "(case c (branch other |(return 1)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "branches are separated by newlines" (fun () ->
        let diagnostic =
          program_err
            "case c { Color.red then { return 1 } default then { return 2 } }"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "default is a reserved word" (fun () ->
        let diagnostic = program_err "const default = 1" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "_ is not a case fallback" (fun () ->
        let diagnostic =
          program_err
            "case c {\n  Color.red then { return 1 }\n  _ then { return 2 }\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "default cannot carry a when guard" (fun () ->
        let diagnostic =
          program_err "case c {\n  default when true then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "default is not a tuple pattern element" (fun () ->
        let diagnostic =
          program_err "case p {\n  (default, x) then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "receive still accepts the _ wildcard branch" (fun () ->
        match parse_program "receive {\n  _ then { return 1 }\n}" with
        | [ receive_stmt ] ->
            Alcotest.(check string)
              "shape" "(receive (branch _ |(return 1)))"
              (render pp_item receive_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "receive reuses the case branch shape" (fun () ->
        match
          parse_program "receive {\n  (from, msg) then { return msg }\n}"
        with
        | [ receive_stmt ] ->
            Alcotest.(check string)
              "shape" "(receive (branch (tuple from msg) |(return msg)))"
              (render pp_item receive_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "raise carries the README exception expression" (fun () ->
        match
          parse_program {|raise Exception.new(message: "something went wrong")|}
        with
        | [ raise_stmt ] ->
            Alcotest.(check string)
              "shape"
              "(raise (((type Exception).new) call message: \"something went \
               wrong\"))"
              (render pp_item raise_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "raise works inside a def body" (fun () ->
        match
          parse_program
            {|def fail() Int64 {
  raise Exception.new(message: "boom")
}|}
        with
        | [ fail ] ->
            Alcotest.(check string)
              "shape"
              "(def fail () Int64 |(raise (((type Exception).new) call \
               message: \"boom\")))"
              (render pp_item fail)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "bare raise is rejected" (fun () ->
        let diagnostic = program_err "def f() Int64 {\n  raise\n}" in
        Alcotest.(check string) "code" "E2023" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:3:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "the raise sugar rewrites to the constructor call" (fun () ->
        Alcotest.(check string)
          "shape" "(raise (((type Exception).new) call message: \"bug\"))"
          (render pp_item (List.hd (parse_program {|:raise "bug"|})));
        Alcotest.(check string)
          "tree"
          (render pp_item (List.hd (parse_program {|:raise "bug"|})))
          (render pp_item
             (List.hd (parse_program {|raise Exception.new(message: "bug")|}))));
    tc "the raise sugar carries the data map to with_data" (fun () ->
        Alcotest.(check string)
          "shape"
          "(raise (((type Exception).with_data) call message: \"bug\" data: \
           (map)))"
          (render pp_item (List.hd (parse_program {|:raise "bug", {}|})));
        Alcotest.(check string)
          "tree"
          (render pp_item (List.hd (parse_program {|:raise "bug", {}|})))
          (render pp_item
             (List.hd
                (parse_program
                   {|raise Exception.with_data(message: "bug", data: {})|}))));
    tc "the sugar borrows the raise keyword as its name" (fun () ->
        (* `raise` is a reserved word, not an identifier — the sugar name
           lookup reads keyword spellings, so the keyword itself can head
           the sugar while any other keyword still reads as unknown. *)
        Alcotest.(check string)
          "code" "E2037"
          (code_of (program_err {|:receive "bug"|})));
    tc "bare `:raise` is rejected" (fun () ->
        let diagnostic = program_err {|:raise|} in
        Alcotest.(check string) "code" "E2023" (code_of diagnostic));
    tc "the data map must stay on the `:raise`'s line" (fun () ->
        let diagnostic = program_err ":raise \"bug\",\n{}" in
        Alcotest.(check string) "code" "E2023" (code_of diagnostic));
    tc "the when sugar rewrites to the two-arm case" (fun () ->
        let sugared =
          List.hd
            (parse_program
               {|def step() (R, Int64) {
  :when f() {
    data then {
      return data
    }
  }
}|})
        in
        let written =
          List.hd
            (parse_program
               {|def step() (R, Int64) {
  case f() {
    (R.ok, data) then {
      return data
    }
    (R.error, _when_why) then {
      return (R.error, _when_why)
    }
  }
}|})
        in
        Alcotest.(check string)
          "tree" (render pp_item written) (render pp_item sugared));
    tc "the when sugar's error binding sidesteps a used name" (fun () ->
        let sugared =
          List.hd
            (parse_program
               {|def step() (R, Int64) {
  :when f() {
    data then {
      return (R.error, _when_why)
    }
  }
}|})
        in
        let written =
          List.hd
            (parse_program
               {|def step() (R, Int64) {
  case f() {
    (R.ok, data) then {
      return (R.error, _when_why)
    }
    (R.error, _when_why_1) then {
      return (R.error, _when_why_1)
    }
  }
}|})
        in
        Alcotest.(check string)
          "tree" (render pp_item written) (render pp_item sugared));
    tc "the when sugar raises its error where no return can take it" (fun () ->
        let sugared =
          List.hd
            (parse_program
               {|:when f() {
  data then {
    println(data)
  }
}|})
        in
        let written =
          List.hd
            (parse_program
               {|case f() {
  (R.ok, data) then {
    println(data)
  }
  (R.error, _when_why) then {
    raise Exception.new(message: _when_why)
  }
}|})
        in
        Alcotest.(check string)
          "tree" (render pp_item written) (render pp_item sugared));
    tc "the when sugar raises its error in a Void def too" (fun () ->
        let sugared =
          List.hd
            (parse_program
               {|def run() {
  :when f() {
    data then {
      println(data)
    }
  }
}|})
        in
        let written =
          List.hd
            (parse_program
               {|def run() {
  case f() {
    (R.ok, data) then {
      println(data)
    }
    (R.error, _when_why) then {
      raise Exception.new(message: _when_why)
    }
  }
}|})
        in
        Alcotest.(check string)
          "tree" (render pp_item written) (render pp_item sugared));
    tc "the when sugar keeps returning its error inside an arrow block"
      (fun () ->
        let sugared =
          parse_expr
            "f() -> {\n\
            \  :when g() {\n\
            \    data then {\n\
            \      return data\n\
            \    }\n\
            \  }\n\
             }"
        in
        let written =
          parse_expr
            "f() -> {\n\
            \  case g() {\n\
            \    (R.ok, data) then {\n\
            \      return data\n\
            \    }\n\
            \    (R.error, _when_why) then {\n\
            \      return (R.error, _when_why)\n\
            \    }\n\
            \  }\n\
             }"
        in
        Alcotest.(check string)
          "tree" (render pp_expr written) (render pp_expr sugared));
    tc "bare `:when` is rejected" (fun () ->
        let diagnostic = program_err {|:when f() { }|} in
        Alcotest.(check string) "code" "E2037" (code_of diagnostic));
    tc "the when sugar takes one arm" (fun () ->
        let diagnostic =
          program_err
            {|:when f() {
  a then { return a }
  b then { return b }
}|}
        in
        Alcotest.(check string) "code" "E2037" (code_of diagnostic));
    tc "the field sugar rewrites to the init and the getters" (fun () ->
        let sugared =
          List.hd
            (parse_program
               {|struct Foo {
  :field name String, age Int64
}|})
        in
        let written =
          List.hd
            (parse_program
               {|struct Foo {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def name() String {
    return self.name
  }

  def age() Int64 {
    return self.age
  }
}|})
        in
        Alcotest.(check string)
          "tree" (render pp_item written) (render pp_item sugared));
    tc "the `:field` line is the one `init`" (fun () ->
        Alcotest.(check string) "code" "E2014"
          (code_of
             (program_err
                {|struct W {
  :field value Int64, tag String
  :field note String
}|})));
    tc "a `name Type` pair names one field" (fun () ->
        Alcotest.(check string) "code" "E2043"
          (code_of
             (program_err
                {|struct D {
  :field a Int64, a String
}|})));
    tc "a `:field` list takes no trailing comma" (fun () ->
        Alcotest.(check string) "code" "E2001"
          (code_of
             (program_err
                {|struct T {
  :field a Int64,
}|})));
    tc "`:field` and a hand-written init never mix" (fun () ->
        Alcotest.(check string) "code" "E2044"
          (code_of
             (program_err
                {|struct M {
  :field a Int64
  def init(b Int64) {
    self.a = b
  }
}|})));
    tc "a `:field` and a def of one name collide" (fun () ->
        Alcotest.(check string) "code" "E2045"
          (code_of
             (program_err
                {|struct C {
  :field a Int64
  def a() String {
    return "x"
  }
}|})));
    tc "a field cannot take the constructor's name" (fun () ->
        Alcotest.(check string) "code" "E2045"
          (code_of
             (program_err
                {|struct I {
  :field init Int64
}|})));
    tc "the member sugar table holds `:field` alone" (fun () ->
        Alcotest.(check string) "code" "E2037"
          (code_of
             (program_err
                {|struct U {
  :bogus x Int64
}|})));
    tc "a `:field` declares its field's type" (fun () ->
        Alcotest.(check string) "code" "E2001"
          (code_of
             (program_err
                {|struct T {
  :field name
}|})));
  ]

let string_tests =
  [
    tc "a plain string is a string literal" (fun () ->
        Alcotest.(check string)
          "shape" "\"hello\""
          (render pp_expr (parse_expr "\"hello\"")));
    tc "an empty string is empty" (fun () ->
        Alcotest.(check string)
          "shape" "\"\""
          (render pp_expr (parse_expr "\"\"")));
    tc "interpolation reassembles the parts" (fun () ->
        Alcotest.(check string)
          "shape" "(string \"a \" (interp x) \" b\")"
          (render pp_expr (parse_expr "\"a ${x} b\"")));
    tc "consecutive interpolations keep their order" (fun () ->
        Alcotest.(check string)
          "shape" "(string (interp a) (interp b))"
          (render pp_expr (parse_expr "\"${a}${b}\"")));
    tc "a string may be interpolation only" (fun () ->
        Alcotest.(check string)
          "shape" "(string (interp x))"
          (render pp_expr (parse_expr "\"${x}\"")));
    tc "interpolation holds full expressions" (fun () ->
        Alcotest.(check string)
          "shape" "(string (interp (f call 1)))"
          (render pp_expr (parse_expr "\"${f(1)}\"")));
    tc "nested strings interpolate correctly" (fun () ->
        Alcotest.(check string)
          "shape" "(string \"a \" (interp \"b\") \" c\")"
          (render pp_expr (parse_expr "\"a ${ \"b\" } c\"")));
    tc "plain string patterns match" (fun () ->
        match parse_program "case s {\n  \"red\" then { return 1 }\n}" with
        | [ case_stmt ] ->
            Alcotest.(check string)
              "shape" "(case s (branch \"red\" |(return 1)))"
              (render pp_item case_stmt)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 1 statement, got %d" (List.length stmts)));
    tc "interpolated strings are not patterns" (fun () ->
        let diagnostic =
          program_err "case s {\n  \"a${b}c\" then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "a backtick string parses like a double-quoted one" (fun () ->
        Alcotest.(check string)
          "shape" "\"say \\\"hi\\\"\""
          (render pp_expr (parse_expr {|`say "hi"`|})));
    tc "a backtick string interpolates its parts" (fun () ->
        Alcotest.(check string)
          "shape" "(string \"\\\"foo\\\": \" (interp bar))"
          (render pp_expr (parse_expr {|`"foo": ${bar}`|})));
  ]

let golden_tests =
  [
    tc "the full postfix chain pins precedence" (fun () ->
        Alcotest.(check string)
          "shape" "(((((x.foo) call 1)[i]).bar?) call)"
          (render pp_expr (parse_expr "x.foo(1)[i].bar?()")));
    tc "dangling operators continue the expression" (fun () ->
        Alcotest.check expr "plus" (parse_expr "1 +\n2") (parse_expr "1 + 2");
        Alcotest.check expr "and-or"
          (parse_expr "a &&\n  b ||\n  c")
          (parse_expr "a && b || c"));
    tc "call arguments span lines" (fun () ->
        Alcotest.(check string)
          "shape" "(f call a b)"
          (render pp_expr (parse_expr "f(\n  a,\n  b\n)")));
    tc "README: raising an exception" (fun () ->
        Alcotest.(check string)
          "shape"
          "(((type Exception).new) call message: \"something went wrong\")"
          (render pp_expr
             (parse_expr "Exception.new(message: \"something went wrong\")")));
    tc "README: narrowing with is" (fun () ->
        Alcotest.(check string)
          "shape" "((u.is) call (type Greeter))"
          (render pp_expr (parse_expr "u.is(Greeter)")));
    tc "README: greeting interpolation" (fun () ->
        Alcotest.(check string)
          "shape" "(string \"hello, \" (interp name))"
          (render pp_expr (parse_expr "\"hello, ${name}\"")));
    tc "README: a component tree is nested calls" (fun () ->
        Alcotest.(check string)
          "shape"
          "(page call title: \"Home\" (block |(navbar call (block |(logo \
           call)))))"
          (render pp_expr
             (parse_expr
                "page(title: \"Home\") -> {\n\
                \  navbar() -> {\n\
                \    logo()\n\
                \  }\n\
                 }")));
    tc "README: tuples bind to names" (fun () ->
        match parse_program "const point = (x, y)\nmove_to(point)" with
        | [ binding; call ] ->
            Alcotest.(check string)
              "binding" "(const point (tuple x y))" (render pp_item binding);
            Alcotest.(check string)
              "call" "(move_to call point)" (render pp_item call)
        | stmts ->
            Alcotest.fail
              (Printf.sprintf "expected 2 statements, got %d"
                 (List.length stmts)));
    tc "README: qualified enum members are member access" (fun () ->
        Alcotest.(check string)
          "shape" "((type Color).red)"
          (render pp_expr (parse_expr "Color.red")));
    tc "malformed input reports the first missing token" (fun () ->
        List.iter
          (fun source ->
            let diagnostic = parse_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2001" (code_of diagnostic))
          [ "1 +"; "x."; ")"; "if"; "-> { return 1" ]);
    tc "unclosed calls report at end of input" (fun () ->
        let diagnostic = program_err "f(" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:3"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "README: the duck-typed greeting program parses as a whole" (fun () ->
        match
          parse_program
            {|interface Greeter {
  def greet() String
}

struct English {
  def greet() String {
    return "Hello"
  }
}

def welcome(g Greeter) String {
  return g.greet()
}|}
        with
        | [ greeter; english; welcome ] ->
            Alcotest.(check string)
              "shape"
              "(interface Greeter (sig greet () String)) (struct English \
               (fields) (def greet () String |(return \"Hello\"))) (def \
               welcome (param g Greeter) String |(return ((g.greet) call)))"
              (String.concat " "
                 (List.map (render pp_item) [ greeter; english; welcome ]))
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 3 items, got %d" (List.length items)));
    tc "a call takes a parameterized trailing block after ->" (fun () ->
        Alcotest.(check string)
          "shape"
          "(list call users (block (param user User)|(render call user)))"
          (render pp_expr
             (parse_expr "list(users) -> (user User) {\n  render(user)\n}")));
    tc "a newline puts the following arrow block in a new statement" (fun () ->
        match
          parse_program "list(users)\n-> (user User) {\n  render(user)\n}"
        with
        | [ call; block ] ->
            Alcotest.(check string)
              "call" "(list call users)" (render pp_item call);
            Alcotest.(check string)
              "block" "(block (param user User)|(render call user))"
              (render pp_item block)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 2 items, got %d" (List.length items)));
    tc "README: module aliases and qualified calls parse" (fun () ->
        match
          parse_program
            {|const order = shop.order

def checkout(cart Cart) Decimal {
  const total = order.total(cart)
  return total
}|}
        with
        | [ alias; checkout ] ->
            Alcotest.(check string)
              "alias" "(const order (shop.order))" (render pp_item alias);
            Alcotest.(check string)
              "checkout"
              "(def checkout (param cart Cart) Decimal |(const total \
               ((order.total) call cart)) (return total))"
              (render pp_item checkout)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 2 items, got %d" (List.length items)));
    tc "README: a component tree is nested calls with blocks" (fun () ->
        match
          parse_program
            {|page(title: "Home") -> {
  navbar() -> {
    logo()
    menu(routes)
  }

  list(users) -> (user User) {
    card(user) -> {
      text(user.name)
      text(user.bio)
    }
  }
}|}
        with
        | [ tree ] ->
            Alcotest.(check string)
              "shape"
              "(page call title: \"Home\" (block |(navbar call (block |(logo \
               call) (menu call routes))) (list call users (block (param user \
               User)|(card call user (block |(text call (user.name)) (text \
               call (user.bio))))))))"
              (render pp_item tree)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
  ]

let item_tests =
  [
    tc "the empty program holds no items" (fun () ->
        Alcotest.(check int) "count" 0 (List.length (parse_program "")));
    tc "statements come back as top-level items" (fun () ->
        match parse_program "const x = 1\nx + 2\nif x {\n  y\n}" with
        | [ binding; expr; if_stmt ] ->
            Alcotest.(check string)
              "binding" "(const x 1)" (render pp_item binding);
            Alcotest.(check string) "expression" "(+ x 2)" (render pp_item expr);
            Alcotest.(check string)
              "if" "(if x then y)" (render pp_item if_stmt)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 3 items, got %d" (List.length items)));
    tc "items carry their spans" (fun () ->
        match parse_program "const x = 1" with
        | [ item ] ->
            Alcotest.(check int) "start" 0 item.Emo_ast.item_span.Span.start;
            Alcotest.(check int) "stop" 5 item.Emo_ast.item_span.Span.stop
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
  ]

let def_err source =
  match parse_program source with
  | _ -> Alcotest.fail "expected a parse error"
  | exception Emo_parser.Error diagnostic -> diagnostic

let def_tests =
  [
    tc "a def parses with params and return type" (fun () ->
        match
          parse_program "def add(a Int64, b Int64) Int64 {\n  return a + b\n}"
        with
        | [ def_item ] ->
            Alcotest.(check string)
              "shape"
              "(def add (param a Int64) (param b Int64) Int64 |(return (+ a \
               b)))"
              (render pp_item def_item)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a def may take no parameters" (fun () ->
        match parse_program "def greet() String {\n  return \"hi\"\n}" with
        | [ def_item ] ->
            Alcotest.(check string)
              "shape" "(def greet () String |(return \"hi\"))"
              (render pp_item def_item)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "predicate defs end their name in ?" (fun () ->
        match parse_program "def is_older?() Bool {\n  return true\n}" with
        | [ def_item ] ->
            Alcotest.(check string)
              "shape" "(def is_older? () Bool |(return true))"
              (render pp_item def_item)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a def's span covers the whole declaration" (fun () ->
        match parse_program "def f() Int64 {\n  return 1\n}" with
        | [ def_item ] ->
            Alcotest.(check int) "start" 0 def_item.Emo_ast.item_span.Span.start;
            Alcotest.(check int) "stop" 28 def_item.Emo_ast.item_span.Span.stop
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "init cannot be defined at top level" (fun () ->
        let diagnostic = def_err "def init(x Int64) {\n  self.x = x\n}" in
        Alcotest.(check string) "code" "E2010" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:5"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a def without a return type declaration returns Void" (fun () ->
        match parse_program "def log(msg String) {\n  println(msg)\n}" with
        | [ def_item ] -> (
            match def_item.Emo_ast.item_desc with
            | Emo_ast.Item_def d ->
                Alcotest.(check bool)
                  "no return type declaration" false
                  (Option.is_some d.Emo_ast.def_return)
            | _ -> Alcotest.fail "expected a def")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "the return type stays on the signature's line" (fun () ->
        let diagnostic = def_err "def f()\nInt {\n  return 1\n}" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "the def body opens on the signature's line" (fun () ->
        let diagnostic = def_err "def f() Int64\n{\n  return 1\n}" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "a def needs a name" (fun () ->
        let diagnostic = def_err "def () Int64 {\n  return 1\n}" in
        Alcotest.(check string) "code" "E2009" (code_of diagnostic));
  ]

let struct_tests =
  [
    tc "the README User struct parses to its golden shape" (fun () ->
        match
          parse_program
            {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def full_name() String {
    return self.name + " " + self.age.to_string()
  }

  def is_older?() Bool {
    return self.age > 35
  }
}|}
        with
        | [ user ] ->
            Alcotest.(check string)
              "shape"
              "(struct User (fields (field name) (field age)) (init (param \
               name String) (param age Int64)|(= (self.name) name) (= \
               (self.age) age)) (def full_name () String |(return (+ (+ \
               (self.name) \" \") (((self.age).to_string) call)))) (def \
               is_older? () Bool |(return (> (self.age) 35))))"
              (render pp_item user)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a class declaration parses with its fields and methods" (fun () ->
        match
          parse_program
            {|class Node {
  def init(v Int64) {
    self.v = v
  }

  def bump() {
    self.v = self.v + 1
  }
}|}
        with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_class c ->
                Alcotest.(check string) "name" "Node" c.Emo_ast.class_name;
                Alcotest.(check string)
                  "fields" "(field v)"
                  (render (pp_list pp_field) c.Emo_ast.class_fields);
                Alcotest.(check int)
                  "methods" 1
                  (List.length c.Emo_ast.class_methods)
            | _ -> Alcotest.fail "expected a class")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "an optional type annotation parses after the binding name" (fun () ->
        match parse_program "const x Node? = P.none" with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt
                {
                  stmt_desc =
                    Emo_ast.Binding
                      {
                        annotation =
                          Some { type_desc = Emo_ast.Optional_type _; _ };
                        _;
                      };
                  _;
                } ->
                ()
            | _ -> Alcotest.fail "expected an optional type annotation")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a member field chain is an assignment target" (fun () ->
        match parse_program "a.b = 1" with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt
                {
                  stmt_desc =
                    Emo_ast.Assign
                      { target = { desc = Emo_ast.Member _; _ }; _ };
                  _;
                } ->
                ()
            | _ -> Alcotest.fail "expected a member assignment")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "fields are collected in first-assignment order and deduped" (fun () ->
        match
          parse_program
            {|struct P {
  def init() {
    self.y = 1
    self.x = 2
    self.y = 3
  }
}|}
        with
        | [ p ] -> (
            match p.Emo_ast.item_desc with
            | Emo_ast.Item_struct c ->
                Alcotest.(check string)
                  "fields" "(field y) (field x)"
                  (render (pp_list pp_field) c.Emo_ast.struct_fields)
            | _ -> Alcotest.fail "expected a struct")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "field assignment may sit in nested blocks inside init" (fun () ->
        match
          parse_program
            "struct C {\n\
            \  def init(flag Bool) {\n\
            \    if flag {\n\
            \      self.x = 1\n\
            \    }\n\
            \  }\n\
             }"
        with
        | [ c ] -> (
            match c.Emo_ast.item_desc with
            | Emo_ast.Item_struct cl ->
                Alcotest.(check string)
                  "fields" "(field x)"
                  (render (pp_list pp_field) cl.Emo_ast.struct_fields)
            | _ -> Alcotest.fail "expected a struct")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "duplicate init is rejected at the second one" (fun () ->
        let diagnostic =
          program_err "struct D {\n  def init() {}\n  def init(x Int64) {}\n}"
        in
        Alcotest.(check string) "code" "E2014" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:3:3"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a stateless struct without init parses" (fun () ->
        match
          parse_program
            {|struct English {
  def greet() String {
    return "Hello"
  }
}|}
        with
        | [ english ] ->
            Alcotest.(check string)
              "shape"
              "(struct English (fields) (def greet () String |(return \
               \"Hello\")))"
              (render pp_item english)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "init takes no return type declaration" (fun () ->
        let diagnostic = program_err "struct A {\n  def init() A {}\n}" in
        Alcotest.(check string) "code" "E2011" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:14"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "self.x is assigned only inside init" (fun () ->
        let diagnostic = program_err "self.x = 1" in
        Alcotest.(check string) "code" "E2016" (code_of diagnostic);
        let diagnostic =
          program_err
            "struct M {\n\
            \  def init() {\n\
            \    self.x = 1\n\
            \  }\n\
            \  def bump() Int64 {\n\
            \    self.x = 2\n\
            \    return self.x\n\
            \  }\n\
             }"
        in
        Alcotest.(check string) "code" "E2016" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:6:5"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "variables can be rebound with =" (fun () ->
        match parse_program "var x = 1\nx = 2" with
        | [ _; assign ] ->
            Alcotest.(check string) "shape" "(= x 2)" (render pp_item assign)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 2 items, got %d" (List.length items)));
    tc "only variables and self fields are assignment targets" (fun () ->
        let diagnostic = program_err "f() = 1" in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic);
        let diagnostic = program_err "1 = 2" in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
    tc "a struct needs an UpperCamel name" (fun () ->
        let diagnostic = program_err "struct user {\n  def init() {}\n}" in
        Alcotest.(check string) "code" "E2017" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:8"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "struct members are separated by newlines" (fun () ->
        let diagnostic =
          program_err "struct C { def init() {} def m() Int64 { return 1 } }"
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "the struct body opens on the struct's line" (fun () ->
        let diagnostic = program_err "struct C\n{\n  def init() {}\n}" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
  ]

let interface_tests =
  [
    tc "the README Greeter interface parses to its golden shape" (fun () ->
        match parse_program "interface Greeter {\n  def greet() String\n}" with
        | [ greeter ] ->
            Alcotest.(check string)
              "shape" "(interface Greeter (sig greet () String))"
              (render pp_item greeter)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "signatures carry type-declared parameters" (fun () ->
        match
          parse_program "interface Teller {\n  def total(cart Cart) Int64\n}"
        with
        | [ teller ] ->
            Alcotest.(check string)
              "shape" "(interface Teller (sig total (param cart Cart) Int64))"
              (render pp_item teller)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "an interface may be empty" (fun () ->
        match parse_program "interface Marker {}" with
        | [ marker ] ->
            Alcotest.(check string)
              "shape" "(interface Marker)" (render pp_item marker)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "an interface method takes no body" (fun () ->
        let diagnostic =
          program_err
            "interface Bad {\n  def greet() String {\n    return \"hi\"\n  }\n}"
        in
        Alcotest.(check string) "code" "E2018" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:22"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "an interface cannot declare init" (fun () ->
        let diagnostic = program_err "interface Bad {\n  def init()\n}" in
        Alcotest.(check string) "code" "E2019" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:7"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a signature must declare its return type" (fun () ->
        let diagnostic = program_err "interface Bad {\n  def greet()\n}" in
        Alcotest.(check string) "code" "E2012" (code_of diagnostic));
    tc "an interface needs an UpperCamel name" (fun () ->
        let diagnostic = program_err "interface greeter {}" in
        Alcotest.(check string) "code" "E2017" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:11"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "interface members are separated by newlines" (fun () ->
        let diagnostic =
          program_err "interface B { def a() Int64 def b() Int64 }"
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
  ]

let enum_tests =
  [
    tc "the README Color enum parses to its golden shape" (fun () ->
        match parse_program "enum Color { red, green, blue }" with
        | [ color ] ->
            Alcotest.(check string)
              "shape" "(enum Color red green blue)" (render pp_item color)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "members may span lines between commas" (fun () ->
        match parse_program "enum Color {\n  red,\n  green,\n  blue\n}" with
        | [ color ] ->
            Alcotest.(check string)
              "shape" "(enum Color red green blue)" (render pp_item color)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "members on separate lines need no commas" (fun () ->
        match parse_program "enum Coin {\n  btc\n  eth\n  sol\n  ltc\n}" with
        | [ coin ] ->
            Alcotest.(check string)
              "shape" "(enum Coin btc eth sol ltc)" (render pp_item coin)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a newline after a comma is also fine" (fun () ->
        match parse_program "enum Color {\n  red,\n  green\n  blue\n}" with
        | [ color ] ->
            Alcotest.(check string)
              "shape" "(enum Color red green blue)" (render pp_item color)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "an enum may be empty" (fun () ->
        match parse_program "enum Void {}" with
        | [ void_enum ] ->
            Alcotest.(check string)
              "shape" "(enum Void)" (render pp_item void_enum)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "members carry their spans" (fun () ->
        match parse_program "enum T { one }" with
        | [ t ] -> (
            match t.Emo_ast.item_desc with
            | Emo_ast.Item_enum e -> (
                match e.Emo_ast.enum_members with
                | [ one ] ->
                    Alcotest.(check string)
                      "span" "test.emo:1:10"
                      (Span.to_string one.Emo_ast.member_span)
                | ms ->
                    Alcotest.fail
                      (Printf.sprintf "expected 1 member, got %d"
                         (List.length ms)))
            | _ -> Alcotest.fail "expected an enum")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "enums do not take payloads" (fun () ->
        let diagnostic = program_err "enum Color(String, Int64) { red }" in
        Alcotest.(check string) "code" "E2020" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:11"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "members are snake_case" (fun () ->
        let diagnostic = program_err "enum Color { redGreen }" in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:14"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "member names cannot end in ?" (fun () ->
        let diagnostic = program_err "enum Color { red? }" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "members are declared once" (fun () ->
        let diagnostic = program_err "enum Color { red, red }" in
        Alcotest.(check string) "code" "E2021" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:19"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "enums reject a trailing comma" (fun () ->
        let diagnostic = program_err "enum Color { red, }" in
        Alcotest.(check string) "code" "E2004" (code_of diagnostic));
    tc "members on the same line need a comma" (fun () ->
        let diagnostic = program_err "enum Color { red green }" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "an enum needs an UpperCamel name" (fun () ->
        let diagnostic = program_err "enum color { red }" in
        Alcotest.(check string) "code" "E2017" (code_of diagnostic));
  ]

let parse_program_with_diagnostics source =
  Emo_parser.parse_program_with_diagnostics ~file:"test.emo" ~source

let naming_tests =
  [
    tc "camelCase def names are rejected" (fun () ->
        let diagnostic = program_err "def getUser() Int64 {\n  return 1\n}" in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:5"
          (Span.to_string diagnostic.Diagnostic.span);
        Alcotest.(check string)
          "message" "def names are snake_case; `getUser` is camelCase"
          diagnostic.Diagnostic.message);
    tc "camelCase interface signatures are rejected" (fun () ->
        let diagnostic =
          program_err "interface G {\n  def sayHello() String\n}"
        in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:7"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "camelCase bindings are rejected" (fun () ->
        let diagnostic = program_err "const totalCount = 3" in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:7"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "UPPER bindings are rejected with a naming hint" (fun () ->
        let diagnostic = program_err "const Total = 2" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:7"
          (Span.to_string diagnostic.Diagnostic.span);
        Alcotest.(check string)
          "hint" "variable names are lower_snake; type names are UpperCamel"
          (match diagnostic.Diagnostic.hint with
          | Some h -> h
          | None -> Alcotest.fail "expected a hint"));
    tc "camelCase parameters are rejected" (fun () ->
        let diagnostic =
          program_err "def f(cartItem Int64) Int64 {\n  return cartItem\n}"
        in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic));
    tc "camelCase pattern bindings are rejected" (fun () ->
        let diagnostic =
          program_err "case c {\n  otherValue then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E2022" (code_of diagnostic));
    tc "question-mark names stay exclusive to defs" (fun () ->
        let diagnostic = program_err "const ready? = true" in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic);
        let diagnostic =
          program_err "def f(ready? Int64) Int64 {\n  return ready?\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic);
        let diagnostic =
          program_err "case c {\n  ready? then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E2007" (code_of diagnostic));
    tc "snake_case names with digits and underscores pass" (fun () ->
        match
          parse_program
            "def is_ready_2?(flag_1 Bool) Bool {\n  return flag_1\n}"
        with
        | [ def_item ] ->
            Alcotest.(check string)
              "shape"
              "(def is_ready_2? (param flag_1 Bool) Bool |(return flag_1))"
              (render pp_item def_item)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
  ]

let recovery_tests =
  [
    tc "recovery reports every top-level error in one pass" (fun () ->
        let _, diagnostics =
          parse_program_with_diagnostics
            {|def getUser() Int64 {
  return 1
}

const Total = 2

enum Bad(String) { red }

def ok() Int64 {
  return 3
}|}
        in
        Alcotest.(check int) "error count" 3 (List.length diagnostics);
        Alcotest.(check string)
          "first" "E2022"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check string)
          "second" "E2007"
          (code_of (List.nth diagnostics 1));
        Alcotest.(check string)
          "third" "E2020"
          (code_of (List.nth diagnostics 2)));
    tc "valid items between errors still parse" (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            "const Total = 1\nenum Color { red, green, blue }\nconst other = 2"
        in
        Alcotest.(check int) "error count" 1 (List.length diagnostics);
        Alcotest.(check int) "item count" 2 (List.length items);
        Alcotest.(check string)
          "survivor" "(enum Color red green blue)"
          (render pp_item (List.nth items 0)));
    tc "resync lands on the next line-start keyword" (fun () ->
        let _, diagnostics =
          parse_program_with_diagnostics
            "enum C { red, redGreen, blue }\ndef ok() Int64 {\n  return 1\n}"
        in
        Alcotest.(check int) "error count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "code" "E2022"
          (code_of (List.nth diagnostics 0)));
    tc "a struct whose header fails is skipped whole, body and all" (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            {|struct Stack[] {
  def push(v T) Stack[T] {
    return self
  }
}
println("after")|}
        in
        Alcotest.(check int) "error count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "code" "E2001"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check int)
          "the item after it still parses" 1 (List.length items));
    tc "a member that fails does not hide the other members' errors" (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            {|struct C {
  def a() Int64 {
    return 1 +
  }

  def b() Int64 {
    return 1 +
  }
}
println("after")|}
        in
        Alcotest.(check int) "error count" 2 (List.length diagnostics);
        Alcotest.(check string)
          "first" "test.emo:4:3"
          (Span.to_string (List.nth diagnostics 0).Diagnostic.span);
        Alcotest.(check string)
          "second" "test.emo:8:3"
          (Span.to_string (List.nth diagnostics 1).Diagnostic.span);
        Alcotest.(check int)
          "the item after the struct still parses" 1 (List.length items));
    tc "a struct body's error is reported once, not again at its closing brace"
      (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            {|struct C {
  def init() {
    self.x =
  }

  def get() Int64 {
    return self.x
  }
}
println("after")|}
        in
        Alcotest.(check int) "error count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "code" "E2001"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check int) "item count" 1 (List.length items));
    tc "a member error leaves the top level in the top level's mode" (fun () ->
        let _, diagnostics =
          parse_program_with_diagnostics
            {|struct C {
  def init() {
    self.x =
  }
}
self.y = 2
println("after")|}
        in
        Alcotest.(check int) "error count" 2 (List.length diagnostics);
        Alcotest.(check string)
          "first" "E2001"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check string)
          "second" "E2016"
          (code_of (List.nth diagnostics 1)));
    tc "an `emo` group reads past a failed member for the next one's error"
      (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            {|emo Math2 {
  var x = 1
  def ok() Int64 {
    return 1
  }
  const bad =
  def late() Int64 {
    return 2
  }
}
println(Math2.ok())|}
        in
        Alcotest.(check int) "error count" 2 (List.length diagnostics);
        Alcotest.(check string)
          "first" "E2001"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check string)
          "second" "E2002"
          (code_of (List.nth diagnostics 1));
        Alcotest.(check int) "item count" 1 (List.length items));
    tc "a struct left open at end of input reports once" (fun () ->
        let items, diagnostics =
          parse_program_with_diagnostics
            {|struct C {
  def init() {
    self.x = 1
  }
|}
        in
        Alcotest.(check int) "error count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "code" "E2001"
          (code_of (List.nth diagnostics 0));
        Alcotest.(check int) "item count" 0 (List.length items));
  ]

let import_tests =
  [
    tc "import parses with the package name" (fun () ->
        match
          parse_program
            {|import "acme/json_tools"
println(json_tools.parse("{}"))|}
        with
        | [ imp; call ] ->
            Alcotest.(check string)
              "import" "(import acme/json_tools)" (render pp_item imp);
            Alcotest.(check string)
              "call" "(println call ((json_tools.parse) call \"{}\"))"
              (render pp_item call)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 2 items, got %d" (List.length items)));
    tc "a scoped name keeps owner/name shape" (fun () ->
        match parse_program {|import "a/b/c"|} with
        | [ imp ] ->
            Alcotest.(check string)
              "shape" "(import a/b/c)" (render pp_item imp)
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "duplicate imports in one file are errors" (fun () ->
        try
          ignore (parse_program {|import "a/b"
import "a/b"|});
          Alcotest.fail "expected a duplicate-import error"
        with Emo_parser.Error d ->
          Alcotest.(check string) "code" "E2010" (code_of d));
    tc "import is file-level only" (fun () ->
        let diagnostic =
          program_err {|def f() Int64 {
  import "a/b"
  return 1
}|}
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "import takes a plain string" (fun () ->
        let diagnostic = program_err {|import "a/${"b"}"|} in
        Alcotest.(check string) "code" "E2009" (code_of diagnostic));
    tc "require before a string reports that require is not a keyword"
      (fun () ->
        let diagnostic = program_err {|require "json"|} in
        Alcotest.(check string) "code" "E2009" (code_of diagnostic);
        Alcotest.(check string)
          "message" "`require` is not a keyword"
          diagnostic.Emo_support.Diagnostic.message);
  ]

(* The manifest profile: a `deps` entry names its package with a string
   literal, so a string stands in assignment-target position — and only
   there. Everywhere else the module profile's rule holds. *)
let parse_manifest source =
  Emo_parser.parse_program_in ~manifest:true ~file:"test.emo" ~source

let manifest_err source =
  match parse_manifest source with
  | _ -> Alcotest.fail "expected a parse error"
  | exception Emo_parser.Error diagnostic -> diagnostic

let manifest_tests =
  [
    tc "a manifest's deps key is a string literal" (fun () ->
        match parse_manifest {|"emo/ui" = "0.1.0"|} with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt
                {
                  stmt_desc =
                    Emo_ast.Assign
                      { target = { Emo_ast.desc = Emo_ast.String key }; _ };
                } ->
                Alcotest.(check string) "key" "emo/ui" key
            | _ -> Alcotest.fail "expected a string-keyed assignment")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "a manifest rejects the old scoped key" (fun () ->
        let diagnostic = manifest_err {|acme/json_tools = "2.3.1"|} in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
    tc "a manifest's package and deps blocks keep their bare brace" (fun () ->
        Alcotest.(check string)
          "shape" {|(package call (block |(= name "a") (deps call (block |))))|}
          (String.concat " "
             (List.map (render pp_item)
                (parse_manifest {|package {
  name = "a"

  deps {}
}|}))));
    tc "a manifest rejects an interpolated key" (fun () ->
        let diagnostic = manifest_err {|"acme/${short}" = "2.3.1"|} in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
    tc "a module cannot assign to a string" (fun () ->
        let diagnostic = program_err {|"json" = "1"|} in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
    tc "a module rejects the old scoped key" (fun () ->
        let diagnostic = program_err {|acme/json_tools = "2.3.1"|} in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
    tc "a for-header post clause takes no string target" (fun () ->
        let diagnostic =
          manifest_err {|for var i = 0; i < 3; "a" = "1" {
  println(i)
}|}
        in
        Alcotest.(check string) "code" "E2015" (code_of diagnostic));
  ]

let loop_tests =
  [
    tc "a while loop parses cond and body" (fun () ->
        match parse_program "while i < 10 { i = i + 1 }" with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt s ->
                Alcotest.(check string)
                  "shape" "(while (< i 10) (= i (+ i 1)))" (render pp_stmt s)
            | _ -> Alcotest.fail "expected a statement")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "the three-clause for parses with a var header" (fun () ->
        match
          parse_program "for var i = 0; i < 100; i = i + 50 { println(i) }"
        with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt s ->
                Alcotest.(check string)
                  "shape"
                  "(for (var i 0) (< i 100) (= i (+ i 50)) (println call i))"
                  (render pp_stmt s)
            | _ -> Alcotest.fail "expected a statement")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "block sugar stays off inside the clauses" (fun () ->
        match parse_program "while f() { g() }" with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt s ->
                Alcotest.(check string)
                  "shape" "(while (f call) (g call))" (render pp_stmt s)
            | _ -> Alcotest.fail "expected a statement")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "break and continue parse as bare statements" (fun () ->
        match parse_program "while true { break\ncontinue }" with
        | [ item ] -> (
            match item.Emo_ast.item_desc with
            | Emo_ast.Item_stmt
                { stmt_desc = Emo_ast.While { body = [ b; c ]; _ }; _ } ->
                Alcotest.(check string) "break" "break" (render pp_stmt b);
                Alcotest.(check string) "continue" "continue" (render pp_stmt c)
            | _ -> Alcotest.fail "expected a while statement")
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "every for clause is required" (fun () ->
        List.iter
          (fun (source, code) ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) code (code_of diagnostic))
          [
            ("for var i = 0; i < 10 { i = i + 1 }", "E2001" (* the second `;` *));
            ("for var i = 0; ; i = i + 1 { () }", "E2026");
            ("for var i = 0; i < 10; { () }", "E2026");
          ]);
    tc "the for init clause is a var declaration" (fun () ->
        List.iter
          (fun source ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2026" (code_of diagnostic))
          [
            "for i = 0; i < 10; i = i + 1 { () }";
            "for const i = 0; i < 10; i = i + 1 { () }";
          ]);
    tc "the for post clause is an assignment" (fun () ->
        List.iter
          (fun source ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2026" (code_of diagnostic))
          [
            "for var i = 0; i < 10; i + 1 { () }";
            "for var i = 0; i < 10; i { () }";
          ]);
    tc "a semicolon is legal only inside a for header" (fun () ->
        List.iter
          (fun source ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2025" (code_of diagnostic))
          [ "x = 1; y = 2"; "; x = 1"; "while x; { () }" ]);
    tc "break and continue take nothing" (fun () ->
        List.iter
          (fun source ->
            let diagnostic = program_err source in
            Alcotest.(check string)
              ("code of " ^ source) "E2027" (code_of diagnostic))
          [ "while true { break 3 }"; "while true { continue() }" ]);
    tc "the loop body opens on the header's line" (fun () ->
        let diagnostic = program_err "while x < 10\n{ x = x + 1 }" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "a bare emo is not an expression" (fun () ->
        (* `emo.<member>` is the runtime namespace's syntax — the member's
           existence is the checker's question (an unknown door is E5004),
           so only the bare token is the parser's own refusal. *)
        let diagnostic = program_err "const x = emo" in
        Alcotest.(check string) "code" "E2028" (code_of diagnostic));
    tc "`emo.` heads the runtime namespace" (fun () ->
        Alcotest.(check string)
          "shape" "((emo.file_read) call path)"
          (render pp_expr (parse_expr "emo.file_read(path)")));
  ]

let atomic_tests =
  [
    tc "an Atomic payload annotation parses as an applied type" (fun () ->
        match parse_program "def f(c Atomic[Int64]) Int64 {\n  return 0\n}" with
        | [ { Emo_ast.item_desc = Emo_ast.Item_def d; _ } ] -> (
            match d.Emo_ast.def_params with
            | [ { Emo_ast.param_type; _ } ] ->
                Alcotest.(check string)
                  "shape" "Atomic[Int64]"
                  (render pp_type_ann param_type)
            | ps ->
                Alcotest.fail
                  (Printf.sprintf "expected 1 param, got %d" (List.length ps)))
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "the bare Atomic spelling parses as a named type" (fun () ->
        match parse_program "def f(c Atomic) Int64 {\n  return 0\n}" with
        | [ { Emo_ast.item_desc = Emo_ast.Item_def d; _ } ] -> (
            match d.Emo_ast.def_params with
            | [ { Emo_ast.param_type; _ } ] ->
                Alcotest.(check string)
                  "shape" "Atomic"
                  (render pp_type_ann param_type)
            | ps ->
                Alcotest.fail
                  (Printf.sprintf "expected 1 param, got %d" (List.length ps)))
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected 1 item, got %d" (List.length items)));
    tc "the fence call parses as a plain call" (fun () ->
        Alcotest.(check string)
          "shape" "(fence call)"
          (render pp_expr (parse_expr "fence()")));
  ]

(* ---- the binding's optional type annotation ---- *)

let one_item source =
  match parse_program source with
  | [ item ] -> item
  | items ->
      Alcotest.fail
        (Printf.sprintf "expected 1 item in %S, got %d" source
           (List.length items))

let binding_type_tests =
  [
    tc "a const binding may declare its type" (fun () ->
        Alcotest.(check string)
          "shape"
          "(const b ArrayBuilder[String] (((type ArrayBuilder).new) call))"
          (render pp_item
             (one_item "const b ArrayBuilder[String] = ArrayBuilder.new()")));
    tc "a var binding may declare its type" (fun () ->
        Alcotest.(check string)
          "shape" "(var n Int64 1)"
          (render pp_item (one_item "var n Int64 = 1")));
    tc "a bare container names the kind" (fun () ->
        Alcotest.(check string)
          "shape" "(const xs Array (array 1 2))"
          (render pp_item (one_item "const xs Array = [1, 2]")));
    tc "a module-qualified type is an annotation too" (fun () ->
        Alcotest.(check string)
          "shape" "(const wg sync.WaitGroup (make call))"
          (render pp_item (one_item "const wg sync.WaitGroup = make()")));
    tc "a tuple type annotates a name" (fun () ->
        Alcotest.(check string)
          "shape" {|(const pair (tuple_type Int64 String) (tuple 1 "one"))|}
          (render pp_item
             (one_item {|const pair (Int64, String) = (1, "one")|})));
    tc "a destructuring binding declares a tuple type" (fun () ->
        Alcotest.(check string)
          "shape"
          "(const (tuple n label) (tuple_type Int64 String) (pair call))"
          (render pp_item
             (one_item "const (n, label) (Int64, String) = pair()")));
    tc "the annotation stays on the target's line" (fun () ->
        let diagnostic = program_err "const b\nInt64 = 1" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "an annotation without an initializer is refused" (fun () ->
        let diagnostic = program_err "const b ArrayBuilder" in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic));
    tc "the for header's var declares its type" (fun () ->
        match
          one_item "for var i Int64 = 0; i < 3; i = i + 1 { println(i) }"
        with
        | { Emo_ast.item_desc = Emo_ast.Item_stmt s; _ } ->
            Alcotest.(check string)
              "shape"
              "(for (var i Int64 0) (< i 3) (= i (+ i 1)) (println call i))"
              (render pp_stmt s)
        | _ -> Alcotest.fail "expected a statement");
    tc "a group's const declares its type" (fun () ->
        match
          one_item
            {|emo Config {
  const limit Int64 = 42
  const name = "emo"
}|}
        with
        | { Emo_ast.item_desc = Emo_ast.Item_emo_group g; _ } -> (
            match g.Emo_ast.group_consts with
            | [ (_, "limit", Some declared, _); (_, "name", None, _) ] ->
                Alcotest.(check string)
                  "type" "Int64"
                  (render pp_type_ann declared)
            | consts ->
                Alcotest.fail
                  (Printf.sprintf "expected two consts, got %d"
                     (List.length consts)))
        | _ -> Alcotest.fail "expected a group");
  ]

(* The struct's type parameters, as the parser collected them from a
   program holding that one struct. *)
let struct_params source =
  match parse_program source with
  | [ { Emo_ast.item_desc = Emo_ast.Item_struct c; _ } ] ->
      c.Emo_ast.struct_type_params
  | items ->
      Alcotest.fail
        (Printf.sprintf "expected one struct, got %d item(s)"
           (List.length items))

let type_param_tests =
  [
    tc "a struct declares its type parameters after its name" (fun () ->
        Alcotest.(check string)
          "shape"
          "(struct Stack[T] (fields) (def push (param v T) Stack[T] |(return \
           self)))"
          (render pp_item
             (parse_program
                {|struct Stack[T] {
  def push(v T) Stack[T] {
    return self
  }
}|}
             |> List.hd)));
    tc
      "two parameters read in order, and a signature builds an applied type \
       from them" (fun () ->
        let source =
          {|struct Pair[K, V] {
  def init(key K, value V) {
    self.key = key
    self.value = value
  }

  def swapped() Pair[V, K] {
    return Pair.new(self.value, self.key)
  }
}|}
        in
        Alcotest.(check string)
          "parameters" "K V"
          (String.concat " " (struct_params source));
        match parse_program source with
        | [ { Emo_ast.item_desc = Emo_ast.Item_struct c; _ } ] -> (
            match c.Emo_ast.struct_methods with
            | [ { Emo_ast.def_params = []; def_return = Some ret; _ } ] ->
                Alcotest.(check string)
                  "return type" "Pair[V K]" (render pp_type_ann ret)
            | methods ->
                Alcotest.fail
                  (Printf.sprintf "expected one method, got %d"
                     (List.length methods)))
        | items ->
            Alcotest.fail
              (Printf.sprintf "expected one struct, got %d item(s)"
                 (List.length items)));
    tc "a struct with no bracketed list declares none" (fun () ->
        Alcotest.(check string)
          "parameters" ""
          (String.concat " "
             (struct_params
                {|struct Point {
  def init(x Int64) {
    self.x = x
  }
}|})));
    tc "an empty parameter list is refused" (fun () ->
        let diagnostic =
          program_err
            "struct Stack[] {\n\
            \  def push(v T) Stack[T] {\n\
            \    return self\n\
            \  }\n\
             }"
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic);
        Alcotest.(check string)
          "message" "a type parameter list needs at least one name"
          diagnostic.Diagnostic.message);
    tc "a parameter list rejects a trailing comma" (fun () ->
        let diagnostic =
          program_err
            "struct Pair[K, V,] {\n\
            \  def init(key K) {\n\
            \    self.key = key\n\
            \  }\n\
             }"
        in
        Alcotest.(check string) "code" "E2001" (code_of diagnostic);
        Alcotest.(check string)
          "message" "type parameter lists do not take a trailing comma"
          diagnostic.Diagnostic.message);
    tc "a parameter is named like a type" (fun () ->
        let diagnostic =
          program_err
            "struct Stack[t] {\n\
            \  def push(v T) Stack[T] {\n\
            \    return self\n\
            \  }\n\
             }"
        in
        Alcotest.(check string) "code" "E2017" (code_of diagnostic);
        Alcotest.(check string)
          "message" "expected a type parameter name, found identifier `t`"
          diagnostic.Diagnostic.message);
    tc "a parameter is declared once per struct" (fun () ->
        let diagnostic =
          program_err
            "struct Pair[K, K] {\n\
            \  def init(key K) {\n\
            \    self.key = key\n\
            \  }\n\
             }"
        in
        Alcotest.(check string) "code" "E2041" (code_of diagnostic);
        Alcotest.(check string)
          "message" "the type parameter `K` is declared twice in this struct"
          diagnostic.Diagnostic.message);
    tc "an interface takes no type parameters" (fun () ->
        let diagnostic =
          program_err "interface Sized[T] {\n  def length() Int64\n}"
        in
        Alcotest.(check string) "code" "E2042" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "only a struct or class declares type parameters; an interface takes \
           none"
          diagnostic.Diagnostic.message);
    tc "an enum takes no type parameters" (fun () ->
        let diagnostic = program_err "enum Color[T] { red }" in
        Alcotest.(check string) "code" "E2042" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "only a struct or class declares type parameters; an enum takes none"
          diagnostic.Diagnostic.message);
    tc "an `emo` group takes no type parameters" (fun () ->
        let diagnostic =
          program_err
            "emo Math[T] {\n  def abs(x Int64) Int64 {\n    return x\n  }\n}"
        in
        Alcotest.(check string) "code" "E2042" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "only a struct or class declares type parameters; an `emo` group \
           takes none"
          diagnostic.Diagnostic.message);
    tc "a def takes no type parameters" (fun () ->
        let diagnostic =
          program_err "def f[T](x Int64) Int64 {\n  return x\n}"
        in
        Alcotest.(check string) "code" "E2042" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "only a struct or class declares type parameters; a def takes none"
          diagnostic.Diagnostic.message);
    tc "a method signature takes no type parameters" (fun () ->
        let diagnostic =
          program_err "interface Sized {\n  def length[T]() Int64\n}"
        in
        Alcotest.(check string) "code" "E2042" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "only a struct or class declares type parameters; a method signature \
           takes none"
          diagnostic.Diagnostic.message);
  ]

let () =
  Alcotest.run ~bail:true "emo_parser"
    [
      ( "smoke",
        [
          tc "library links" (fun () ->
              let module M = Emo_parser in
              ());
        ] );
      ("expression", expression_tests);
      ("call", call_tests);
      ("control", control_tests);
      ("stmt", stmt_tests);
      ("binding type", binding_type_tests);
      ("loop", loop_tests);
      ("string", string_tests);
      ("item", item_tests);
      ("def", def_tests);
      ("struct", struct_tests);
      ("type parameter", type_param_tests);
      ("interface", interface_tests);
      ("enum", enum_tests);
      ("naming", naming_tests);
      ("recovery", recovery_tests);
      ("golden", golden_tests);
      ("import", import_tests);
      ("manifest", manifest_tests);
      ("atomic", atomic_tests);
    ]
