open Emo_support

let tc name f = Alcotest.test_case name `Quick f

let contains_substring hay needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then false
    else if String.equal (String.sub hay i n) needle then true
    else go (i + 1)
  in
  go 0

let index_of hay needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then -1
    else if String.equal (String.sub hay i n) needle then i
    else go (i + 1)
  in
  go 0

let span =
  Emo_support.Span.make ~file:"test.emo" ~line:1 ~col:1 ~start:0 ~stop:1

let value : Emo_eval.value Alcotest.testable =
  let pp fmt = function
    | Emo_eval.String s -> Format.fprintf fmt "%S" s
    | Emo_eval.Bool b -> Format.fprintf fmt "%b" b
    | v -> Format.fprintf fmt "<%s>" (Emo_eval.type_name v)
  in
  Alcotest.testable pp Emo_eval.equal_value

let diag_err f =
  match f () with
  | _ -> Alcotest.fail "expected a runtime error"
  | exception Emo_eval.Error diagnostic -> diagnostic

let code_of diagnostic =
  match diagnostic.Emo_support.Diagnostic.code with Some c -> c | None -> ""

let equality_tests =
  [
    tc "equal tuples compare element-wise" (fun () ->
        Alcotest.check value "tuples"
          (Emo_eval.Tuple [ Emo_eval.Int64 1L; Emo_eval.String "a" ])
          (Emo_eval.Tuple [ Emo_eval.Int64 1L; Emo_eval.String "a" ]));
    tc "tuples of different lengths are not equal" (fun () ->
        Alcotest.(check bool)
          "unequal" false
          (Emo_eval.equal_value (Emo_eval.Tuple [ Emo_eval.Int64 1L ])
             (Emo_eval.Tuple [ Emo_eval.Int64 1L; Emo_eval.Int64 2L ])));
    tc "arrays compare element-wise" (fun () ->
        Alcotest.check value "arrays"
          (Emo_eval.Array [| Emo_eval.Int64 1L; Emo_eval.Int64 2L |])
          (Emo_eval.Array [| Emo_eval.Int64 1L; Emo_eval.Int64 2L |]);
        Alcotest.(check bool)
          "unequal" false
          (Emo_eval.equal_value (Emo_eval.Array [| Emo_eval.Int64 1L |])
             (Emo_eval.Array [| Emo_eval.Int64 2L |])));
    tc "boxes compare by current contents" (fun () ->
        Alcotest.check value "boxes"
          (Emo_eval.Box (ref (Emo_eval.Int64 1L)))
          (Emo_eval.Box (ref (Emo_eval.Int64 1L)));
        Alcotest.(check bool)
          "unequal" false
          (Emo_eval.equal_value
             (Emo_eval.Box (ref (Emo_eval.Bool true)))
             (Emo_eval.Box (ref (Emo_eval.Bool false)))));
    tc "different tags are never equal" (fun () ->
        Alcotest.(check bool)
          "int vs float" false
          (Emo_eval.equal_value (Emo_eval.Int64 1L) (Emo_eval.Float 1.0));
        Alcotest.(check bool)
          "string vs char" false
          (Emo_eval.equal_value (Emo_eval.String "a") (Emo_eval.Char 97)));
    tc "enum members match by type and member name" (fun () ->
        Alcotest.check value "same"
          (Emo_eval.EnumMember ("Color", "red"))
          (Emo_eval.EnumMember ("Color", "red"));
        Alcotest.(check bool)
          "other member" false
          (Emo_eval.equal_value
             (Emo_eval.EnumMember ("Color", "red"))
             (Emo_eval.EnumMember ("Color", "blue"))));
  ]

let env_tests =
  [
    tc "lookup walks the parent chain" (fun () ->
        let global = Emo_eval.global_env () in
        Emo_eval.define global "x" ~mutable_:false (Emo_eval.Int64 1L);
        let inner = Emo_eval.child global in
        Alcotest.check value "through chain" (Emo_eval.Int64 1L)
          (Emo_eval.lookup inner span "x"));
    tc "a child frame shadows its parent" (fun () ->
        let global = Emo_eval.global_env () in
        Emo_eval.define global "x" ~mutable_:false (Emo_eval.Int64 1L);
        let inner = Emo_eval.child global in
        Emo_eval.define inner "x" ~mutable_:false (Emo_eval.Int64 2L);
        Alcotest.check value "shadowed" (Emo_eval.Int64 2L)
          (Emo_eval.lookup inner span "x");
        Alcotest.check value "parent intact" (Emo_eval.Int64 1L)
          (Emo_eval.lookup global span "x"));
    tc "an unbound name is a runtime error" (fun () ->
        let env = Emo_eval.global_env () in
        let diagnostic = diag_err (fun () -> Emo_eval.lookup env span "nope") in
        Alcotest.(check string) "code" "E3002" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:1"
          (Emo_support.Span.to_string diagnostic.Diagnostic.span));
    tc "assignment reaches the frame that owns the binding" (fun () ->
        let global = Emo_eval.global_env () in
        Emo_eval.define global "x" ~mutable_:true (Emo_eval.Int64 1L);
        let inner = Emo_eval.child global in
        Emo_eval.assign inner span "x" (Emo_eval.Int64 7L);
        Alcotest.check value "mutated" (Emo_eval.Int64 7L)
          (Emo_eval.lookup global span "x"));
    tc "assignment to a const is a runtime error" (fun () ->
        let env = Emo_eval.global_env () in
        Emo_eval.define env "x" ~mutable_:false (Emo_eval.Int64 1L);
        let diagnostic =
          diag_err (fun () -> Emo_eval.assign env span "x" (Emo_eval.Int64 2L))
        in
        Alcotest.(check string) "code" "E3003" (code_of diagnostic);
        Alcotest.check value "unchanged" (Emo_eval.Int64 1L)
          (Emo_eval.lookup env span "x"));
    tc "assignment to an unbound name is a runtime error" (fun () ->
        let env = Emo_eval.global_env () in
        let diagnostic =
          diag_err (fun () -> Emo_eval.assign env span "x" (Emo_eval.Int64 2L))
        in
        Alcotest.(check string) "code" "E3003" (code_of diagnostic));
  ]

(* Evaluates one expression in a fresh global environment. *)
let eval_expr source =
  let e = Emo_parser.parse_expr_source ~file:"test.emo" ~source in
  Emo_eval.eval_expr (Emo_eval.global_env ()) e

let eval_err source =
  match eval_expr source with
  | _ -> Alcotest.fail "expected a runtime error"
  | exception Emo_eval.Error diagnostic -> diagnostic

let check_value name expected source =
  Alcotest.check value name expected (eval_expr source)

(* Runs a newline-separated statement list in one environment. *)
let run_stmts source =
  let items = Emo_parser.parse_program ~file:"test.emo" ~source in
  let env = Emo_eval.global_env () in
  List.iter
    (fun item ->
      match item.Emo_ast.item_desc with
      | Emo_ast.Item_stmt s -> Emo_eval.eval_stmt env s
      | _ -> Alcotest.fail "expected statements only")
    items;
  env

(* Runs a whole program with stdout captured into a buffer. *)
let run_program source =
  let buf = Buffer.create 64 in
  Emo_eval.set_output (Buffer.add_string buf);
  Fun.protect ~finally:Emo_eval.reset_output (fun () ->
      Emo_eval.run_program ~file:"test.emo" ~source);
  Buffer.contents buf

let program_err source =
  match run_program source with
  | _ -> Alcotest.fail "expected a runtime error"
  | exception Emo_eval.Error diagnostic -> diagnostic

let expression_tests =
  [
    tc "the if expression evaluates the taken branch" (fun () ->
        check_value "true arm" (Emo_eval.Int64 1L) "if true { 1 } else { 2 }";
        check_value "false arm" (Emo_eval.Int64 2L) "if false { 1 } else { 2 }";
        check_value "nested" (Emo_eval.String "b")
          "if false { \"a\" } else { if true { \"b\" } else { \"c\" } }";
        check_value "as operand" (Emo_eval.Int64 30L)
          "10 * (if 1 < 2 { 3 } else { 4 })");
    tc "the if expression's condition must be a Bool at runtime" (fun () ->
        let diagnostic = eval_err "if 1 { 2 } else { 3 }" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "arithmetic respects precedence and one kind" (fun () ->
        check_value "ints" (Emo_eval.Int64 7L) "1 + 2 * 3";
        check_value "floats" (Emo_eval.Float 3.5) "1.0 + 2.5";
        check_value "float math" (Emo_eval.Float 2.0) "1.5 * 4.0 / 3.0";
        check_value "unary minus" (Emo_eval.Int64 (-3L)) "-3";
        (* The width rule: through the gradual path an arithmetic operator
           takes two values of one fixed-width kind, and a mixed pair is a
           loud refusal naming both kinds — never a promotion (CHECK.md, the
           gradual operator's width rule). *)
        List.iter
          (fun source ->
            let diagnostic = eval_err source in
            Alcotest.(check string) source "E3001" (code_of diagnostic))
          [ "1 + 2.5"; "2.5 + 1"; "1 - 0.5"; "1.5 * 4"; "4 / 1.5"; "1.0 % 1" ];
        let diagnostic = eval_err "1 + 2.5" in
        Alcotest.(check string)
          "names both kinds"
          "operator `+` expects two numbers or two strings, got Int64 and \
           Float64"
          diagnostic.Diagnostic.message);
    tc "division and modulo" (fun () ->
        check_value "int div" (Emo_eval.Int64 3L) "7 / 2";
        check_value "int mod" (Emo_eval.Int64 1L) "7 % 2";
        check_value "float div" (Emo_eval.Float 3.5) "7.0 / 2.0";
        let diagnostic = eval_err "1 / 0" in
        Alcotest.(check string) "code" "E3005" (code_of diagnostic));
    tc "float math and conversion methods" (fun () ->
        check_value "sqrt" (Emo_eval.Float 1.5) "2.25.sqrt()";
        check_value "floor" (Emo_eval.Float (-2.0)) "(0.0 - 1.5).floor()";
        check_value "ceil" (Emo_eval.Float (-1.0)) "(0.0 - 1.5).ceil()";
        check_value "trunc" (Emo_eval.Float (-1.0)) "(0.0 - 1.5).trunc()";
        check_value "to_int64" (Emo_eval.Int64 2L) "2.9.to_int64()";
        check_value "to_float64" (Emo_eval.Float 3.0) "3.to_float64()");
    tc "string concatenation is +" (fun () ->
        check_value "concat" (Emo_eval.String "ab") "\"a\" + \"b\"";
        let diagnostic = eval_err "\"a\" + 1" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        Alcotest.(check string)
          "names the tags"
          "operator `+` expects two numbers or two strings, got String and \
           Int64"
          diagnostic.Diagnostic.message);
    tc "comparisons order numbers and strings" (fun () ->
        check_value "less" (Emo_eval.Bool true) "1 < 2";
        check_value "floats" (Emo_eval.Bool true) "1.5 >= 1.0";
        check_value "strings" (Emo_eval.Bool true) "\"a\" < \"b\"";
        check_value "prefix first" (Emo_eval.Bool true) "\"ab\" > \"a\"";
        (* Equality is total and never coerces: two values of different
           kinds are unequal; ordering, like arithmetic, takes one kind. *)
        check_value "kinds apart" (Emo_eval.Bool false) "2 == 2.0";
        check_value "kinds apart, not equal" (Emo_eval.Bool true) "2 != 2.0";
        let diagnostic = eval_err "1.5 >= 1" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        let diagnostic = eval_err "\"a\" < 1" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        let diagnostic = eval_err "true < false" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "characters are Unicode code points" (fun () ->
        check_value "ascii" (Emo_eval.Char 97) "'a'";
        check_value "cjk" (Emo_eval.Char 0x4E16) "'世'";
        check_value "supplementary" (Emo_eval.Char 0x1F600) "'😀'";
        check_value "code point" (Emo_eval.Int64 0x4E16L) "'世'.to_int64()";
        check_value "supplementary code point" (Emo_eval.Int64 0x1F600L)
          "'😀'.to_int64()";
        check_value "length stays bytes" (Emo_eval.Int64 9L) "\"a世😀b\".length()";
        check_value "chars counts code points" (Emo_eval.Int64 4L)
          "\"a世😀b\".chars().length()";
        check_value "chars element" (Emo_eval.Char 0x1F600)
          "\"a世😀b\".chars()[2]";
        Alcotest.(check string)
          "renders utf-8" "世"
          (Emo_eval.to_string (Emo_eval.Char 0x4E16));
        let diagnostic =
          diag_err (fun () ->
              ignore
                (run_stmts
                   "var b = Bytes.new(1)\nb.set(0, 255)\nb.to_string().chars()"))
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "the String is not valid UTF-8 at byte 0"
          diagnostic.Diagnostic.message);
    tc "logic accepts Bools only" (fun () ->
        check_value "and" (Emo_eval.Bool false) "true && false";
        check_value "or" (Emo_eval.Bool true) "false || true";
        check_value "not" (Emo_eval.Bool false) "!true";
        let diagnostic = eval_err "1 && true" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "equality is deep and tag-strict" (fun () ->
        check_value "arrays" (Emo_eval.Bool true) "[1, 2] == [1, 2]";
        check_value "nested tuples" (Emo_eval.Bool true)
          "(1, (\"a\", \"b\")) == (1, (\"a\", \"b\"))";
        check_value "cross-tag" (Emo_eval.Bool false) "1 == 1.0";
        check_value "not-equal" (Emo_eval.Bool true) "(1, \"a\") != (1, \"b\")");
    tc "indexing reads arrays and tuples" (fun () ->
        check_value "array" (Emo_eval.Int64 20L) "[10, 20][1]";
        check_value "tuple" (Emo_eval.Int64 7L) "(7, 8)[0]";
        let diagnostic = eval_err "[1][5]" in
        Alcotest.(check string) "code" "E3004" (code_of diagnostic);
        let diagnostic = eval_err "[1][\"a\"]" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "arrow blocks are callable" (fun () ->
        check_value "call" (Emo_eval.Int64 3L)
          "-> (x Int64) { return x + 1 }(2)";
        check_value "named args" (Emo_eval.Int64 12L)
          "-> (x Int64, y Int64) { return x * 10 + y }(x: 1, y: 2)");
    tc "call errors name the problem" (fun () ->
        let diagnostic = eval_err "-> (x Int64) { return x }(2, 3)" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        let diagnostic = eval_err "-> (x Int64) { return x }(y: 1)" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        let diagnostic = eval_err "1(2)" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "statements bind and assign" (fun () ->
        let env = run_stmts "const x = 1\nvar y = x + 1\ny = y * 10" in
        Alcotest.check value "y rebound" (Emo_eval.Int64 20L)
          (Emo_eval.lookup env span "y"));
    tc "assigning a const is caught at runtime" (fun () ->
        let diagnostic =
          diag_err (fun () -> ignore (run_stmts "const x = 1\nx = 2"))
        in
        Alcotest.(check string) "code" "E3003" (code_of diagnostic));
  ]

let smoke_tests =
  [
    tc "library links" (fun () ->
        let module M = Emo_eval in
        ());
  ]

let io_tests =
  [
    tc "to_string renders every primitive" (fun () ->
        let check_str name expected v =
          Alcotest.(check string) name expected (Emo_eval.to_string v)
        in
        check_str "int" "42" (Emo_eval.Int64 42L);
        check_str "negative int" "-7" (Emo_eval.Int64 (-7L));
        check_str "whole float" "1.0" (Emo_eval.Float 1.0);
        check_str "fractional float" "2.5" (Emo_eval.Float 2.5);
        check_str "bool" "true" (Emo_eval.Bool true);
        check_str "char" "a" (Emo_eval.Char 97);
        check_str "string" "hi" (Emo_eval.String "hi");
        check_str "tuple" "(1, a)"
          (Emo_eval.Tuple [ Emo_eval.Int64 1L; Emo_eval.String "a" ]);
        check_str "array" "[1, 2]"
          (Emo_eval.Array [| Emo_eval.Int64 1L; Emo_eval.Int64 2L |]));
    tc "interpolation stringifies left to right" (fun () ->
        check_value "interp" (Emo_eval.String "a 3 b true")
          "\"a ${1 + 2} b ${true}\"");
    tc "backtick strings keep double quotes and interpolate" (fun () ->
        check_value "backtick" (Emo_eval.String "\"foo\": 3")
          {|`"foo": ${1 + 2}`|});
    tc "to_string is callable on values" (fun () ->
        check_value "int" (Emo_eval.String "42") "42.to_string()");
    tc "println writes through the output hook" (fun () ->
        let buf = Buffer.create 16 in
        Emo_eval.set_output (Buffer.add_string buf);
        Fun.protect
          ~finally:(fun () ->
            Emo_eval.set_output (fun s ->
                print_string s;
                flush stdout))
          (fun () -> ignore (run_stmts "println(1 + 1)\nprintln(1.0)"));
        Alcotest.(check string) "output" "2\n1.0\n" (Buffer.contents buf));
    tc "println prints strings bare, printf likewise" (fun () ->
        Alcotest.(check string)
          "output" "33\na\nb\n(ok, 33)\n[x]\n{\"k\": \"v\"}\nx\n[hi]\n33\n"
          (run_program
             {|println("33")
println("a\nb")
println((R.ok, "33"))
println(["x"])
println({"k": "v"})
println("${"x"}")
println("${["hi"]}")
printf("%s\n", ("33"))|}));
    tc "length works on arrays and tuples" (fun () ->
        check_value "array" (Emo_eval.Int64 3L) "[1, 2, 3].length()";
        check_value "tuple" (Emo_eval.Int64 2L) "(1, 2).length()");
    tc "Box constructs, reads, replaces" (fun () ->
        check_value "read" (Emo_eval.Int64 2L)
          "-> () {\n\
          \  const b = Box.new(1)\n\
          \  b.replace(2)\n\
          \  return b.read()\n\
           }()";
        check_value "replace returns the new value" (Emo_eval.String "x")
          "Box.new(0).replace(\"x\")");
    tc "method errors name the receiver and method" (fun () ->
        let diagnostic = eval_err "1.frobnicate()" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "Int64 has no method `frobnicate`"
          diagnostic.Diagnostic.message;
        let diagnostic = eval_err "Box.new()" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "the bind refuses an argument the checker could not prove" (fun () ->
        let diagnostic =
          program_err
            "def shout(text String) Int64 {\n\
            \  return text.length()\n\
             }\n\
             const n = 1\n\
             println(shout(n))\n"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "argument `text` expects String, got Int64"
          diagnostic.Diagnostic.message);
    tc "the bind's tuple check reads the declared arity" (fun () ->
        let diagnostic =
          program_err
            "def take(pair (Int64, String)) String {\n\
            \  return pair[1]\n\
             }\n\
             const p = (1, \"x\", true)\n\
             println(take(p))\n"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "argument `pair` expects (Int64, String), got a tuple of 3 elements"
          diagnostic.Diagnostic.message);
  ]

let closure_tests =
  [
    tc "defs register closures and recurse" (fun () ->
        Alcotest.(check string)
          "fib" "55\n"
          (run_program
             {|def fib(n Int64) Int64 {
  if n < 2 {
    return n
  }
  return fib(n - 1) + fib(n - 2)
}
println(fib(10))|}));
    tc "a def may call a def defined after it" (fun () ->
        Alcotest.(check string)
          "forward reference" "true\nfalse\n"
          (run_program
             {|def is_even(n Int64) Bool {
  if n == 0 {
    return true
  }
  return is_odd(n - 1)
}

def is_odd(n Int64) Bool {
  if n == 0 {
    return false
  }
  return is_even(n - 1)
}
println(is_even(4))
println(is_even(5))|}));
    tc "closures see bindings that appear after their definition" (fun () ->
        Alcotest.(check string)
          "by reference" "42\n"
          (run_program
             {|const later = -> () {
  return x + 1
}
const x = 41
println(later())|}));
    tc "closures share the enclosing frame across calls" (fun () ->
        Alcotest.(check string)
          "counter" "1\n2\n"
          (run_program
             {|const make_counter = -> () {
  const count = Box.new(0)
  return -> () {
    count.replace(count.read() + 1)
    return count.read()
  }
}
const tick = make_counter()
println(tick())
println(tick())|}));
    tc "an unbound name fails at call time" (fun () ->
        let diagnostic = program_err "println(nope)" in
        Alcotest.(check string) "code" "E3002" (code_of diagnostic));
    tc "receive outside a scheduler is refused" (fun () ->
        let diagnostic =
          program_err "receive {\n  (from, msg) then { return msg }\n}"
        in
        Alcotest.(check string) "code" "E3009" (code_of diagnostic));
    tc "a foreign definition is inert until it is called" (fun () ->
        Alcotest.(check string)
          "declaration only" "ok\n"
          (run_program
             {|foreign def host_exp(x Float64) Float64 = "exp"
println("ok")|});
        let diagnostic =
          program_err
            {|foreign def host_exp(x Float64) Float64 = "exp"
println(host_exp(1.0))|}
        in
        Alcotest.(check string) "call code" "E3009" (code_of diagnostic);
        Alcotest.(check bool)
          "the message names the definition" true
          (contains_substring diagnostic.Diagnostic.message "host_exp"));
    tc "a function body evaluates operands left to right" (fun () ->
        Alcotest.(check string)
          "order" "b1\nb2\nb3\nbase\nindex\nkey\nvalue\nb1b2b3x\n"
          (run_program
             {|def tag(name String) String {
  println(name)
  return name
}

def index() Int64 {
  println("index")
  return 0
}

def probe() String {
  const sum = tag("b1") + tag("b2") + tag("b3")
  const item = base()[index()]
  const table = { tag("key"): tag("value").length() }
  return "${sum}${item}"
}

def base() Array[String] {
  println("base")
  return ["x"]
}

println(probe())|}));
  ]

let tail_call_tests =
  [
    tc "the acceptance count_down runs a million frames flat" (fun () ->
        Alcotest.(check string)
          "count_down" "0\n"
          (run_program
             {|def count_down(n Int64) Int64 {
  if n == 0 {
    return 0
  }
  return count_down(n - 1)
}
println(count_down(1000000))|}));
    tc "tail calls work through if branches inside arrow blocks" (fun () ->
        Alcotest.(check string)
          "loop via blocks" "0\n"
          (run_program
             {|const loop = -> (n Int64) {
  if n == 0 {
    return 0
  }
  return loop(n - 1)
}
println(loop(500000))|}));
    tc "mutual recursion stays flat" (fun () ->
        Alcotest.(check string)
          "ping-pong" "true\n"
          (run_program
             {|def even(n Int64) Bool {
  if n == 0 {
    return true
  }
  return odd(n - 1)
}

def odd(n Int64) Bool {
  if n == 0 {
    return false
  }
  return even(n - 1)
}
println(even(500000))|}));
    tc "a return of a builtin call still yields its value" (fun () ->
        Alcotest.(check string)
          "builtin in return" "[1, 2]\n"
          (run_program
             "def arr() String {\n\
             \  return [1, 2].to_string()\n\
              }\n\
              println(arr())"));
  ]

let control_flow_tests =
  [
    tc "a Void function ends without `return`" (fun () ->
        Alcotest.(check string)
          "void def" "log: start\n2\n1\n"
          (run_program
             {|def log(msg String) {
  println("log: " + msg)
}

def tick(n Int64) {
  if n > 0 {
    println(n)
    tick(n - 1)
  }
}

log("start")
tick(2)|}));
    tc "a Void trailing block runs without a `return`" (fun () ->
        Alcotest.(check string)
          "void block" "title\ninside block\n"
          (run_program
             {|def page(title String, content Block) Block {
  println(title)
  content()
  return content
}

page(title: "title") -> {
  println("inside block")
}|}));
    tc "case matches literals first-match, top to bottom" (fun () ->
        Alcotest.(check string)
          "case" "one\ntwo\nmany\n"
          (run_program
             {|def name(n Int64) String {
  case n {
    1 then { return "one" }
    2 then { return "two" }
    default then { return "many" }
  }
}
println(name(1))
println(name(2))
println(name(3))|}));
    tc "binding patterns bind in the branch body" (fun () ->
        Alcotest.(check string)
          "binding" "5\n"
          (run_program
             {|def identity(n Int64) Int64 {
  case n {
    m then { return m }
  }
}
println(identity(5))|}));
    tc "tuple patterns destructure by position" (fun () ->
        Alcotest.(check string)
          "tuple" "3\n"
          (run_program
             {|def sum(p (Int64, Int64)) Int64 {
  case p {
    (a, b) then { return a + b }
  }
}
const pair = (1, 2)
println(sum(pair))|}));
    tc "guards filter branches and fall through" (fun () ->
        Alcotest.(check string)
          "guards" "big\nsmall\n"
          (run_program
             {|def size(n Int64) String {
  case n {
    x when x > 10 then { return "big" }
    x then { return "small" }
  }
}
println(size(42))
println(size(1))|}));
    tc "guards must be Bools" (fun () ->
        let diagnostic =
          program_err "case 1 {\n  x when x + 1 then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "an unmatched scrutinee is a runtime error naming the tag" (fun () ->
        let diagnostic =
          program_err "case 1 {\n  \"one\" then { return 1 }\n}"
        in
        Alcotest.(check string) "code" "E3006" (code_of diagnostic);
        Alcotest.(check string)
          "message" "no `case` branch matched this Int64 value"
          diagnostic.Diagnostic.message);
    tc "enum member patterns only match enum members" (fun () ->
        Alcotest.(check string)
          "falls through" "w\n"
          (run_program
             {|def check(n Int64) String {
  case n {
    Color.red then { return "r" }
    default then { return "w" }
  }
}
println(check(1))|}));
    tc "enum member shorthand matches the scrutinee's members" (fun () ->
        Alcotest.(check string)
          "shorthand" "green\nok, 7\n"
          (run_program
             {|enum Color { red, green }

def name(c Color) String {
  case c {
    .red then { return "red" }
    .green then { return "green" }
  }
}

enum Outcome { ok, failed }

def show(p (Outcome, Int64)) String {
  case p {
    (.ok, v) then { return "ok, " + v.to_string() }
    (.failed, _) then { return "failed" }
  }
}

println(name(Color.green))
println(show((Outcome.ok, 7)))|}));
    tc "if conditions must be Bools, with a span" (fun () ->
        let diagnostic = program_err "if 1 {\n  println(2)\n}" in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        Alcotest.(check string)
          "message" "the `if` condition must be a Bool, got Int64"
          diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:1:4"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "raise unwinds to an uncaught-exception error" (fun () ->
        let diagnostic = program_err {|raise Exception.new(message: "boom")|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: boom" diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:1:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "the raise sugar unwinds exactly as the written raise" (fun () ->
        let diagnostic = program_err {|:raise "boom"|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: boom" diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:1:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "the raise sugar carries the data map to with_data" (fun () ->
        let diagnostic = program_err {|:raise "disk blew up", { "fd": 3 }|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: disk blew up (data: {\"fd\": 3})"
          diagnostic.Diagnostic.message);
    tc "the raise operand discipline holds at run time" (fun () ->
        let diagnostic = program_err {|raise "boom"|} in
        Alcotest.(check string) "code" "E4024" (code_of diagnostic);
        Alcotest.(check string)
          "message" "`raise` carries an `Exception` instance, got String"
          diagnostic.Diagnostic.message);
    tc "a destructured binding binds, and a mismatch names the value" (fun () ->
        Alcotest.(check string)
          "the ok tuple binds" "7\n"
          (run_program {|const (R.ok, body) = (R.ok, 7)
println(body)|});
        let diagnostic =
          program_err {|const (R.ok, body) = (R.error, "why")
println(body)|}
        in
        Alcotest.(check string) "code" "E3006" (code_of diagnostic);
        Alcotest.(check string)
          "message" "the value does not match this binding pattern"
          diagnostic.Diagnostic.message;
        Alcotest.(check (option string))
          "hint" (Some "the value is (R.error, \"why\")")
          diagnostic.Diagnostic.hint);
    tc "a binding mismatch prints a long R.error reason in full" (fun () ->
        let reason =
          "the TLS handshake with ws.okx.com:8443 failed: connection reset by \
           peer 连接被重置 — full detail at byte 120 and beyond, never cut short"
        in
        let diagnostic =
          program_err
            ("const (R.ok, body) = (R.error, \"" ^ reason ^ "\")\nprintln(body)")
        in
        Alcotest.(check string) "code" "E3006" (code_of diagnostic);
        Alcotest.(check (option string))
          "hint"
          (Some ("the value is (R.error, \"" ^ reason ^ "\")"))
          diagnostic.Diagnostic.hint);
    tc "a destructured binding names the call that answered" (fun () ->
        let diagnostic =
          program_err
            {|def read(path String) (R, String) {
  return (R.error, "no such file")
}
const (R.ok, body) = read("/tmp/x")
println(body)|}
        in
        Alcotest.(check string) "code" "E3006" (code_of diagnostic);
        Alcotest.(check string)
          "message"
          "`read` returned a value that does not match this binding pattern"
          diagnostic.Diagnostic.message);
    tc "raise inside a def escapes the function" (fun () ->
        let diagnostic =
          program_err
            "def f() Int64 {\n\
            \  raise Exception.new(message: \"seven\")\n\
             }\n\
             println(f())"
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: seven" diagnostic.Diagnostic.message);
    tc "a `:when` failure at the top level raises, at the `:when`" (fun () ->
        let diagnostic =
          program_err
            {|def load() (R, Int64) {
  return (R.error, "nope")
}

:when load() {
  n then {
    println(n)
  }
}
println("after")|}
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: nope" diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:5:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a `:when` failure in a Void def raises too, at the `:when`" (fun () ->
        let diagnostic =
          program_err
            {|def load() (R, Int64) {
  return (R.error, "nope")
}

def run() {
  :when load() {
    n then {
      println(n)
    }
  }
}

run()
println("after")|}
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: nope" diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:6:3"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a `return` outrunning the top level is E4033" (fun () ->
        let diagnostic =
          program_err {|println("before")
return (1, "hi")
println("after")|}
        in
        Alcotest.(check string) "code" "E4033" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a top-level `return` of a call is E4033, not a leaked tail call"
      (fun () ->
        let diagnostic =
          program_err {|def f() Int64 {
  return 1
}

return f()|}
        in
        Alcotest.(check string) "code" "E4033" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:5:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a bare top-level `return` ends the script" (fun () ->
        Alcotest.(check string)
          "output" "i > 5\n"
          (run_program
             {|const i = 10

if i > 5 {
  println("i > 5")
  return
}

println("i is ${i}")|}));
    tc "a bare `return` in a Void def ends it early" (fun () ->
        Alcotest.(check string)
          "output" "yes\n"
          (run_program
             {|def g(n Int64) {
  if n < 0 {
    return
  }
  println("yes")
}

g(1)
g(-1)|}));
    tc "a `break` outrunning the top level is E4022" (fun () ->
        let diagnostic = program_err "break" in
        Alcotest.(check string) "code" "E4022" (code_of diagnostic));
    tc "a `continue` inside a top-level `if` is E4022" (fun () ->
        let diagnostic =
          program_err "if 1 == 1 {\n  continue\n}\nprintln(\"after\")"
        in
        Alcotest.(check string) "code" "E4022" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:1:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "a `return` its function consumes never reaches the top level" (fun () ->
        Alcotest.(check string)
          "output" "loop ok\n1\n"
          (run_program
             {|while false {
  break
}

def f() Int64 {
  return 1
}

println("loop ok")
println(f())|}));
    tc "the builtin Exception's message renders uncaught" (fun () ->
        let diagnostic = program_err {|raise Exception.new("boom")|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: boom" diagnostic.Diagnostic.message);
    tc "the eval is strict about Exception.new's arguments" (fun () ->
        let diagnostic = eval_err "Exception.new()" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        let diagnostic = eval_err "Exception.new(message: \"a\", other: 1)" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "the eval is strict about Exception.with_data's arguments" (fun () ->
        let diagnostic = eval_err {|Exception.with_data("boom")|} in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        let diagnostic = eval_err {|Exception.with_data("a", "b", "c")|} in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "raising the exception instance terminates uncaught" (fun () ->
        let diagnostic = program_err {|raise Exception.new(message: "boom")|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: boom" diagnostic.Diagnostic.message;
        Alcotest.(check string)
          "span" "test.emo:1:1"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "uncaught data-carrying exceptions report data beside the message"
      (fun () ->
        let diagnostic =
          program_err {|raise Exception.with_data("disk blew up", { "fd": 3 })|}
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception: disk blew up (data: {\"fd\": 3})"
          diagnostic.Diagnostic.message);
    tc "uncaught raises carry the Emo call chain" (fun () ->
        let diagnostic =
          program_err
            {|def inner() Int64 {
  raise Exception.new(message: "boom")
}

def outer(n Int64) Int64 {
  return inner() + n
}

def mid(n Int64) Int64 {
  return outer(n) + 0
}
mid(1)|}
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        let hint =
          match diagnostic.Diagnostic.hint with Some h -> h | None -> ""
        in
        Alcotest.(check bool)
          "innermost frame" true
          (contains_substring hint "called from `inner`");
        Alcotest.(check bool)
          "outer frames in order" true
          (contains_substring hint "called from `outer`"
          && contains_substring hint "called from `mid`"
          && index_of hint "called from `inner`"
             < index_of hint "called from `outer`");
        Alcotest.(check bool)
          "frames carry spans" true
          (contains_substring hint "test.emo:6:10"));
    tc "tail calls reuse one trace slot and frames print one per line"
      (fun () ->
        let source =
          {|def descend(n Int64) Int64 {
  if n == 0 {
    raise Exception.new(message: "bottom")
  }
  return descend(n - 1)
}

def top() Int64 {
  return descend(20) + 0
}
top()
|}
        in
        let diagnostic = program_err source in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        let hint =
          match diagnostic.Diagnostic.hint with Some h -> h | None -> ""
        in
        let lines = String.split_on_char '\n' hint in
        Alcotest.(check bool)
          "one frame per line" true
          (List.for_all (fun l -> contains_substring l "called from `") lines);
        let descend_frames =
          List.filter
            (fun l -> contains_substring l "called from `descend`")
            lines
        in
        Alcotest.(check int)
          "one descend frame despite 20 tail calls" 1
          (List.length descend_frames);
        Alcotest.(check int)
          "top frame present once" 1
          (List.length
             (List.filter
                (fun l -> contains_substring l "called from `top`")
                lines));
        let rendered =
          Emo_support.Render.render ~hint_limit:20 ~source:"" diagnostic
        in
        let rlines = String.split_on_char '\n' rendered in
        if
          not
            (List.for_all
               (fun l ->
                 if contains_substring l "^" then
                   not (contains_substring l "called from")
                 else true)
               rlines)
        then Alcotest.fail ("rendered:\n" ^ rendered));
    tc "method frames appear in the chain" (fun () ->
        let diagnostic =
          program_err
            {|struct Boomer {
  def init() {}

  def go() Int64 {
    raise Exception.new(message: "bang")
  }
}
Boomer.new().go()|}
        in
        let hint =
          match diagnostic.Diagnostic.hint with Some h -> h | None -> ""
        in
        Alcotest.(check bool)
          "method frame" true
          (contains_substring hint "called from `Boomer.go`"));
  ]

let acceptance_tests =
  [
    tc "the step acceptance program runs end to end" (fun () ->
        Alcotest.(check string)
          "output" "6765\nhello, emo\n0\n"
          (run_program
             {|def fib(n Int64) Int64 {
  if n < 2 {
    return n
  }
  return fib(n - 1) + fib(n - 2)
}

const greeting = -> (name String) {
  return "hello, ${name}"
}

println(fib(20))                 // 6765
println(greeting("emo"))         // hello, emo

def count_down(n Int64) Int64 {
  if n == 0 {
    return 0
  }
  return count_down(n - 1)
}
println(count_down(1000000))     // stack stays flat — tail calls work|}));
    tc "values compose across the whole surface" (fun () ->
        Alcotest.(check string)
          "output" "len=3 first=9\n(2, b)\n"
          (run_program
             {|def describe(xs Array[Int64]) String {
  return "len=${xs.length()} first=${xs[0]}"
}

const first = (1, "a")
const box = Box.new(first)
const second = (2, "b")
box.replace(second)
println(describe([9, 8, 7]))
println(box.read().to_string())|}));
    tc "runtime errors carry the offending span" (fun () ->
        let diagnostic =
          program_err "def f(n Int64) Int64 {\n  return n + \"s\"\n}\nf(1)"
        in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        Alcotest.(check string)
          "span" "test.emo:2:10"
          (Span.to_string diagnostic.Diagnostic.span));
    tc "parse errors surface unchanged from the pipeline" (fun () ->
        match run_program "def f() Int64 {\n  return 1 2\n}" with
        | _ -> Alcotest.fail "expected a parse error"
        | exception Emo_parser.Error d ->
            Alcotest.(check string) "code" "E2002" (code_of d));
  ]

let struct_tests =
  [
    tc "the field sugar constructs and reads like the written struct" (fun () ->
        Alcotest.(check string)
          "getters answer the fields" "Ada 36\n"
          (run_program
             {|struct User {
  :field name String, age Int64
}
const u = User.new(name: "Ada", age: 36)
println("${u.name()} ${u.age()}")|});
        Alcotest.(check string)
          "fields read directly too" "Ada\n"
          (run_program
             {|struct User {
  :field name String
}
println(User.new("Ada").name)|}));
    tc "User.new runs init and fields freeze" (fun () ->
        Alcotest.(check string)
          "fields via interpolation" "Ada 36\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }
}
const u = User.new(name: "Ada", age: 36)
println("${u.name} ${u.age}")|}));
    tc "constructors take positional arguments too" (fun () ->
        Alcotest.(check string)
          "positional" "Ada\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }
}
println(User.new("Ada", 36).name)|}));
    tc "a stateless struct constructs without arguments" (fun () ->
        Alcotest.(check string)
          "stateless" "true\n"
          (run_program
             {|struct English {
  def greet() String {
    return "Hello"
  }
}
const e = English.new()
println(e == e)|}));
    tc "an empty struct body omits init and constructs with new()" (fun () ->
        Alcotest.(check string)
          "empty" "#Foo()\ntrue\n"
          (run_program
             {|struct Foo {}

const a = Foo.new()
println(a)
println(a == Foo.new())|}));
    tc "constructor argument errors name the struct" (fun () ->
        let diagnostic =
          program_err
            "struct U {\n\
            \  def init(name String) {\n\
            \    self.name = name\n\
            \  }\n\
             }\n\
             U.new(age: 1)"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        let diagnostic = program_err "struct Empty {}\nEmpty.new(1)" in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "reads of missing fields are errors" (fun () ->
        let diagnostic =
          program_err
            "struct U {\n\
            \  def init(name String) {\n\
            \    self.name = name\n\
            \  }\n\
             }\n\
             println(U.new(\"a\").missing)"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "`U` has no field `missing`" diagnostic.Diagnostic.message);
    tc "self outside a struct is unbound" (fun () ->
        let diagnostic = program_err "println(self)" in
        Alcotest.(check string) "code" "E3002" (code_of diagnostic));
    tc "instances compare by content, not identity" (fun () ->
        Alcotest.(check string)
          "value semantics" "true\ntrue\nfalse\nfalse\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }
}
const u = User.new(name: "Ada", age: 36)
println(u == User.new(name: "Ada", age: 36))
const alias = u
println(alias == u)
println(u == User.new(name: "Ada", age: 37))
println(u == User.new(name: "Grace", age: 36))|}));
    tc "same-shaped instances of different structs are unequal" (fun () ->
        Alcotest.(check string)
          "struct names differ" "false\n"
          (run_program
             {|struct A {
  def init() {
    self.x = 1
  }
}

struct B {
  def init() {
    self.x = 1
  }
}
println(A.new() == B.new())|}));
    tc "shared structure stays observably immutable" (fun () ->
        Alcotest.(check string)
          "aliasing and boxes" "true\ntrue\nfalse\n"
          (run_program
             {|struct Holder {
  def init(items Array[Int64], cell Box) {
    self.items = items
    self.cell = cell
  }
}
const shared = [1, 2]
const cell = Box.new(7)
const h1 = Holder.new(shared, cell)
const h2 = Holder.new([1, 2], Box.new(7))
println(h1 == h2)
const h3 = h1
println(h3 == h1)
cell.replace(8)
println(h1 == h2)|}));
  ]

let enum_tests =
  [
    tc "enum members are singletons" (fun () ->
        Alcotest.(check string)
          "README Color" "true\ntrue\n"
          (run_program
             {|enum Color { red, green, blue }
println(Color.red == Color.red)
const painted = Color.green
println(painted == Color.green)|}));
    tc "unknown members are errors" (fun () ->
        let diagnostic =
          program_err "enum Color { red }\nprintln(Color.pink)"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "enum `Color` has no member `pink`"
          diagnostic.Diagnostic.message);
    tc "is() checks structs, enums, and interface shapes" (fun () ->
        Alcotest.(check string)
          "README duck typing" "Hello\ntrue\ntrue\ntrue\nfalse\nfalse\n"
          (run_program
             {|interface Greeter {
  def greet() String
}

struct English {
  def init() {}

  def greet() String {
    return "Hello"
  }
}

struct Silent {
  def init() {}
}

enum Color { red }
def welcome(g Greeter) String {
  return g.greet()
}
println(welcome(English.new()))
println(English.new().is(Greeter))
println(English.new().is(English))
println(Color.red.is(Color))
println(Silent.new().is(Greeter))
println(Color.red.is(Greeter))|}));
    tc "is() on primitives answers the value's own kind" (fun () ->
        Alcotest.(check string)
          "the kind's own name" "true\n"
          (run_program {|println(1.is(Int64))|});
        Alcotest.(check string)
          "a gradual receiver, other kind" "false\n"
          (run_program {|println(1.is(String))|});
        Alcotest.(check string)
          "a string against Int64" "false\n"
          (run_program {|println("x".is(Int64))|}));
    tc "the built-in R constructs and matches without a declaration" (fun () ->
        check_value "ok member" (Emo_eval.EnumMember ("R", "ok")) "R.ok";
        check_value "error member"
          (Emo_eval.EnumMember ("R", "error"))
          "R.error";
        Alcotest.(check string)
          "the ok arm" "yes\n"
          (run_program
             {|case (R.ok, 1) {
  (R.ok, n) then { println("yes") }
  (R.error, why) then { println(why) }
}
|});
        Alcotest.(check string)
          "the error arm" "boom\n"
          (run_program
             {|case (R.error, "boom") {
  (R.ok, n) then { println(n) }
  (R.error, why) then { println(why) }
}
|}));
  ]

let method_tests =
  [
    tc "methods dispatch with self bound to the receiver" (fun () ->
        Alcotest.(check string)
          "README User" "Ada (36)\ntrue\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def full_name() String {
    return self.name + " (" + self.age.to_string() + ")"
  }

  def is_older?() Bool {
    return self.age > 35
  }
}
const u = User.new(name: "Ada", age: 36)
println(u.full_name())
println(u.is_older?())|}));
    tc "methods bind arguments by name" (fun () ->
        Alcotest.(check string)
          "named args" "7\n"
          (run_program
             {|struct Calc {
  def init() {
    self.base = 1
  }

  def plus(a Int64, b Int64) Int64 {
    return self.base + a + b
  }
}
println(Calc.new().plus(b: 2, a: 4))|}));
    tc "a builtin takes its arguments by name too" (fun () ->
        Alcotest.(check string)
          "named args" "[a, b]\n1\nb\na-b\n1\nnamed\n"
          (run_program
             {|var dyn = []
dyn = dyn.append("a,b")
println(dyn[0].split(sep: ","))
println("ab".index_of(needle: "b"))
println("ab".substring(start: 1, length: 1))
println("aXb".replace(needle: "X", replacement: "-"))
def f() Int64 {
  return "ab".index_of(needle: "b")
}
println(f())
println(value: "named")|}));
    tc "String.contains? finds byte substrings" (fun () ->
        Alcotest.(check string)
          "contains" "true\ntrue\ntrue\ntrue\nfalse\ntrue\ntrue\nfalse\ntrue\n"
          (run_program
             {|println("name,city".contains?("city"))
println("日本語".contains?("本語"))
println("abc".contains?("b"))
println("abc".contains?(str: "bc"))
println("abc".contains?("z"))
println("abc".contains?(""))
println("".contains?(""))
println("".contains?("a"))
println("ababa".contains?("bab"))|}));
    tc "String.contains? refuses non-String arguments at the run" (fun () ->
        let diagnostic = eval_err {|"abc".contains?(1)|} in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
    tc "String.starts_with? and ends_with? test byte ends" (fun () ->
        Alcotest.(check value)
          "starts" (Emo_eval.Bool true)
          (eval_expr {|"日本語".starts_with?("日本")|});
        Alcotest.(check value)
          "starts no" (Emo_eval.Bool false)
          (eval_expr {|"日本語".starts_with?("本語")|});
        Alcotest.(check value)
          "ends" (Emo_eval.Bool true)
          (eval_expr {|"日本語".ends_with?(suffix: "本語")|});
        Alcotest.(check value)
          "ends no" (Emo_eval.Bool false)
          (eval_expr {|"日本語".ends_with?("日本")|});
        Alcotest.(check value)
          "empty" (Emo_eval.Bool true)
          (eval_expr {|"".ends_with?("")|}));
    tc "String.to_float64 parses decimal literals strictly" (fun () ->
        check_value "pi" (Emo_eval.Float 3.14) {|"3.14".to_float64()|};
        check_value "neg" (Emo_eval.Float (-0.125)) {|"-0.125".to_float64()|};
        check_value "exp" (Emo_eval.Float 1250.0) {|"1.25e3".to_float64()|};
        check_value "exp neg" (Emo_eval.Float 0.001) {|"1E-3".to_float64()|};
        check_value "int" (Emo_eval.Float 42.0) {|"42".to_float64()|};
        List.iter
          (fun src ->
            let diagnostic = eval_err src in
            Alcotest.(check string) "code" "E3007" (code_of diagnostic);
            Alcotest.(check bool)
              "message"
              (contains_substring diagnostic.Diagnostic.message "as a Float64")
              true)
          [
            {|"".to_float64()|};
            {|"-".to_float64()|};
            {|".5".to_float64()|};
            {|"1.".to_float64()|};
            {|"1e".to_float64()|};
            {|" 1.5".to_float64()|};
            {|"1_000.0".to_float64()|};
            {|"1e999".to_float64()|};
            {|"+1.5".to_float64()|};
          ]);
    tc "a missing method names receiver and method" (fun () ->
        let diagnostic =
          program_err
            "struct English {\n\
            \  def init() {\n\
            \    self.x = 1\n\
            \  }\n\
             }\n\
             println(English.new().greet())"
        in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic);
        Alcotest.(check string)
          "message" "NoMethodError: `English` has no method `greet`"
          diagnostic.Diagnostic.message);
    tc "self methods can call each other" (fun () ->
        Alcotest.(check string)
          "delegation" "20\n"
          (run_program
             {|struct N {
  def init(n Int64) {
    self.n = n
  }

  def double() Int64 {
    return self.n + self.n
  }

  def quadruple() Int64 {
    return self.double() + self.double()
  }
}
println(N.new(5).quadruple())|}));
    tc "method tail recursion keeps the stack flat" (fun () ->
        Alcotest.(check string)
          "flat recursion" "0\n"
          (run_program
             {|struct Walker {
  def init() {}

  def walk(n Int64) Int64 {
    if n == 0 {
      return 0
    }
    return self.walk(n - 1)
  }
}
println(Walker.new().walk(200000))|}));
  ]

let to_string_tests =
  [
    tc "instances without to_string render as the structure dump" (fun () ->
        Alcotest.(check string)
          "instance" "#User(name: \"Ada\", age: 36)\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }
}
println(User.new(name: "Ada", age: 36).to_string())|}));
    tc "enum members render as their member name" (fun () ->
        Alcotest.(check string)
          "enum" "red\nred\n"
          (run_program
             {|enum Color { red, green }
println(Color.red.to_string())
println("${Color.red}")|}));
    tc "an uncaught exception's render is its message" (fun () ->
        let diagnostic = program_err {|raise Exception.new(message: "boom")|} in
        Alcotest.(check string)
          "message" "uncaught exception: boom" diagnostic.Diagnostic.message);
    tc "a struct's to_string answers only an explicit call" (fun () ->
        Alcotest.(check string)
          "render" "#Point(x: 1, y: 2)\n(1, 2)\nat #Point(x: 1, y: 2)\n"
          (run_program
             {|struct Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }

  def to_string() String {
    return "(${self.x}, ${self.y})"
  }
}
const p = Point.new(1, 2)
println(p)
println(p.to_string())
println("at ${p}")|}));
    tc "containers render their elements as structure dumps" (fun () ->
        Alcotest.(check string)
          "render"
          "[#Point(x: 1, y: 2), #Point(x: 3, y: 4)]\n\
           {\"k\": #Point(x: 5, y: 6)}\n\
           (#Point(x: 7, y: 8), 9)\n"
          (run_program
             {|struct Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }

  def to_string() String {
    return "(${self.x}, ${self.y})"
  }
}
println([Point.new(1, 2), Point.new(3, 4)])
println({"k": Point.new(5, 6)})
println("${(Point.new(7, 8), 9)}")|}));
  ]

let object_acceptance_tests =
  [
    tc "the step-06 acceptance program runs verbatim" (fun () ->
        Alcotest.(check string)
          "output" "Ada (36)\ntrue\ntrue\ntrue\nHello\ntrue\n"
          (run_program
             {|struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def full_name() String {
    return self.name + " (" + self.age.to_string() + ")"
  }

  def is_older?() Bool {
    return self.age > 35
  }
}

const u = User.new(name: "Ada", age: 36)
println(u.full_name())            // Ada (36)
println(u.is_older?())            // true
println(u == User.new(name: "Ada", age: 36))   // true — value semantics

enum Color { red, green, blue }
println(Color.red == Color.red)   // true

interface Greeter {
  def greet() String
}

struct English {
  def greet() String {
    return "Hello"
  }
}

def welcome(g Greeter) String {
  return g.greet()
}

println(welcome(English.new()))   // Hello — duck dispatch, no registration
println(English.new().is(Greeter))  // true — structural interface check|}));
    tc "self.x outside init is a parse-time error" (fun () ->
        match
          run_program
            "struct U {\n\
            \  def init() {}\n\
            \  def m() Int64 {\n\
            \    self.x = 1\n\
            \    return 1\n\
            \  }\n\
             }"
        with
        | _ -> Alcotest.fail "expected a parse error"
        | exception Emo_parser.Error d ->
            Alcotest.(check string) "code" "E2016" (code_of d));
    tc "an uncaught raise carries the exception's message" (fun () ->
        let diagnostic =
          program_err {|raise Exception.new(message: " kaboom ")|}
        in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check string)
          "message" "uncaught exception:  kaboom " diagnostic.Diagnostic.message);
    tc "an uncaught raise prints non-empty data beside the message" (fun () ->
        let diagnostic =
          program_err
            {|raise Exception.with_data(message: "boom", data: { "peer": "10.0.0.1:80" })|}
        in
        Alcotest.(check bool)
          "data rides along" true
          (contains_substring diagnostic.Diagnostic.message
             "(data: {\"peer\": \"10.0.0.1:80\"})");
        let diagnostic = program_err {|raise Exception.new(message: "bare")|} in
        Alcotest.(check string)
          "empty data stays silent" "uncaught exception: bare"
          diagnostic.Diagnostic.message);
  ]

(* ---- printf ---- *)

let printf_tests =
  [
    tc "printf renders the C conversions" (fun () ->
        Alcotest.(check string)
          "mixed" "42 -7 18446744073709551615\n"
          (run_program {|
printf("%d %i %u\n", (42, -7, -1))|}));
    tc "printf rounds halfway cases to even" (fun () ->
        Alcotest.(check string)
          "ties" "0.12 0.38 2.67\n"
          (run_program {|
printf("%.2f %.2f %.2f\n", (0.125, 0.375, 2.675))|}));
    tc "printf pads strings by bytes" (fun () ->
        Alcotest.(check string)
          "strings" "[      left] [right     ] [tr]\n"
          (run_program
             {|
printf("[%10s] [%-10s] [%.2s]\n", ("left", "right", "truncated"))|}));
    tc "printf honors the star width and precision" (fun () ->
        Alcotest.(check string)
          "stars" "      42|3.14|\n"
          (run_program {|
printf("%*d|%.*f|\n", (8, 42, 2, 3.14159))|}));
    tc "printf rejects a wrong-kind argument at runtime" (fun () ->
        let diagnostic =
          program_err {|
const m = { "s": "x" }
printf("%d\n", (m.get("s")))|}
        in
        Alcotest.(check bool)
          "code" true
          (match diagnostic.Diagnostic.code with
          | Some c -> String.equal c "E3001"
          | None -> false));
    tc "printf rejects an element-count mismatch at runtime" (fun () ->
        let diagnostic =
          program_err
            {|
def n() Int64 { return 7 }
const fmt = "%d %d\n"
printf(fmt, (n()))|}
        in
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message
             "the format consumes 2 argument(s)"));
    tc "printf rejects unknown conversions at runtime" (fun () ->
        let diagnostic =
          program_err {|
def fmt() String { return "%y\n" }
printf(fmt(), ())|}
        in
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message "unknown conversion"));
  ]

(* ---- expect: the test assertions ---- *)

let expect_tests =
  [
    tc "expect_equal passes silently on structural equality" (fun () ->
        Alcotest.(check string)
          "silent" ""
          (run_program {|expect_equal([1, [2, 3]], [1, [2, 3]])|}));
    tc "expect_true and expect_false pass silently" (fun () ->
        Alcotest.(check string)
          "silent" ""
          (run_program {|expect_true(1 + 1 == 2)
expect_false(1 + 1 == 3)|}));
    tc "expect_equal failure raises with both renderings" (fun () ->
        let diagnostic = program_err {|expect_equal(3, 1 + 1)|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message
             "expect_equal: expected 3, got 2"));
    tc "expect_true failure names the value" (fun () ->
        let diagnostic = program_err {|expect_true(false)|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message
             "expect_true: got false"));
    tc "expect_false failure names the value" (fun () ->
        let diagnostic = program_err {|expect_false(true)|} in
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message
             "expect_false: got true"));
    tc "expect_fail always raises, carrying the message" (fun () ->
        let diagnostic = program_err {|expect_fail("boom")|} in
        Alcotest.(check string) "code" "E3010" (code_of diagnostic);
        Alcotest.(check bool)
          "message" true
          (contains_substring diagnostic.Diagnostic.message "boom"));
    tc "expect_true rejects a non-Bool" (fun () ->
        let diagnostic = program_err {|expect_true(1)|} in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "expect_fail rejects a non-String message" (fun () ->
        let diagnostic = program_err {|expect_fail(42)|} in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic));
    tc "expect_equal rejects a wrong argument count" (fun () ->
        let diagnostic = program_err {|expect_equal(1)|} in
        Alcotest.(check string) "code" "E3007" (code_of diagnostic));
  ]

let loop_tests =
  [
    tc "the worked for loop prints each step" (fun () ->
        Alcotest.(check string)
          "output" "i = 0\ni = 50\n"
          (run_program
             {|for var i = 0; i < 100; i = i + 50 {
  println("i = ${i}")
}|}));
    tc "foreach walks the array element by element" (fun () ->
        Alcotest.(check string)
          "output" "1\n2\n3\n"
          (run_program
             {|const xs = [1, 2, 3]
:foreach x in xs {
  println(x)
}|}));
    tc "foreach continue and break behave as in a for" (fun () ->
        Alcotest.(check string)
          "output" "1\n3\n"
          (run_program
             {|:foreach x in [1, 2, 3, 4] {
  if x == 2 {
    continue
  }
  println(x)
  if x == 3 {
    break
  }
}|}));
    tc "foreach nests and discards with `_`" (fun () ->
        Alcotest.(check string)
          "output" "11\n12\nskip\nskip\n"
          (run_program
             {|:foreach a in [1, 2] {
  :foreach b in [10] {
    println(a + b)
  }
}
:foreach _ in [1, 2] {
  println("skip")
}|}));
    tc "foreach binds the element read-only" (fun () ->
        (* The interpreter's refusal: the rewritten binding is a `const`,
           so the assignment dies at run time with E3003. A compiled
           program meets the checker's E4007 first. *)
        let diagnostic = program_err {|:foreach x in [1] { x = 2 }|} in
        Alcotest.(check string) "code" "E3003" (code_of diagnostic));
    tc "foreach refuses a tuple at run time" (fun () ->
        let diag1 = program_err {|:foreach x in (1, "a") { println(x) }|} in
        Alcotest.(check string) "named code" "E3001" (code_of diag1);
        let diag2 =
          program_err {|:foreach _ in (1, "a") { println("tick") }|}
        in
        Alcotest.(check string) "discard code" "E3001" (code_of diag2));
    tc "a while counts through its body" (fun () ->
        Alcotest.(check string)
          "output" "n = 0\nn = 1\nn = 2\n"
          (run_program
             {|var n = 0
while n < 3 {
  println("n = ${n}")
  n = n + 1
}|}));
    tc "continue still runs the for post clause" (fun () ->
        Alcotest.(check string)
          "output" "0\n2\n4\n"
          (run_program
             {|for var i = 0; i < 5; i = i + 1 {
  if i % 2 == 1 {
    continue
  }
  println(i)
}|}));
    tc "break leaves the nearest loop only" (fun () ->
        Alcotest.(check string)
          "output" "b0\nb1\na0\nb0\nb1\na1\n"
          (run_program
             {|for var i = 0; i < 2; i = i + 1 {
  for var j = 0; j < 100; j = j + 1 {
    if j == 2 {
      break
    }
    println("b${j}")
  }
  println("a${i}")
}|}));
    tc "the header var is the loop's one binding" (fun () ->
        Alcotest.(check string)
          "output" "0\n5\n"
          (run_program
             {|for var i = 0; i < 10; i = i + 1 {
  println(i)
  i = i + 4
}|}));
    tc "a loop condition must be a Bool at runtime" (fun () ->
        let diagnostic = program_err {|while 1 { println("never") }|} in
        Alcotest.(check string) "code" "E3001" (code_of diagnostic);
        let diagnostic =
          program_err {|for var i = 0; i; i = i + 1 { println("never") }|}
        in
        Alcotest.(check string) "for code" "E3001" (code_of diagnostic));
    tc "ten million iterations keep the stack flat" (fun () ->
        Alcotest.(check string)
          "output" "49999995000000\n"
          (run_program
             {|var i = 0
var sum = 0
while i < 10000000 {
  sum = sum + i
  i = i + 1
}
println(sum)|}));
    tc "the step budget counts every iteration" (fun () ->
        let saved_budget = !Emo_eval.step_budget in
        let saved_count = !Emo_eval.step_count in
        Emo_eval.step_budget := Some 500;
        Fun.protect
          ~finally:(fun () ->
            Emo_eval.step_budget := saved_budget;
            Emo_eval.step_count := saved_count)
          (fun () ->
            match
              run_program
                {|for var i = 0; i < 1000; i = i + 1 {
  println(i)
}|}
            with
            | _ -> Alcotest.fail "expected the budget to stop the loop"
            | exception Emo_eval.Budget_exceeded _ -> ()));
  ]

let array_builder_tests =
  [
    tc "a builder renders as ArrayBuilder[...] over its live prefix" (fun () ->
        Alcotest.(check string)
          "output" "ArrayBuilder[]\nArrayBuilder[a, b]\n"
          (run_program
             {|const kids = ArrayBuilder.new()
println(kids)
kids.push("a")
kids.push("b")
println(kids)|}));
    tc "push answers the builder, so pushes chain" (fun () ->
        Alcotest.(check string)
          "output" "3\n"
          (run_program
             {|const kids = ArrayBuilder.new()
kids.push("a").push("b").push("c")
println(kids.length())|}));
    tc "length and get read the live prefix" (fun () ->
        Alcotest.(check string)
          "output" "3\na\nc\n"
          (run_program
             {|const kids = ArrayBuilder.new()
kids.push("a")
kids.push("b")
kids.push("c")
println(kids.length())
println(kids.get(0))
println(kids.get(2))|}));
    tc "get outside the live prefix is a runtime error" (fun () ->
        let diagnostic =
          program_err
            {|const kids = ArrayBuilder.new()
kids.push("a")
println(kids.get(1))|}
        in
        Alcotest.(check string) "code" "E3004" (code_of diagnostic));
    tc "get with a negative index is a runtime error" (fun () ->
        let diagnostic =
          program_err
            {|const kids = ArrayBuilder.new()
kids.push("a")
println(kids.get(0 - 1))|}
        in
        Alcotest.(check string) "code" "E3004" (code_of diagnostic));
    tc "to_array hands out a copy that later pushes cannot touch" (fun () ->
        Alcotest.(check string)
          "output" "[a, b]\nArrayBuilder[a, b, c]\n"
          (run_program
             {|const kids = ArrayBuilder.new()
kids.push("a")
kids.push("b")
const frozen = kids.to_array()
kids.push("c")
println(frozen)
println(kids)|}));
    tc "to_array of an empty builder is an empty array" (fun () ->
        Alcotest.(check string)
          "output" "[]\n"
          (run_program
             {|const kids = ArrayBuilder.new()
println(kids.to_array())|}));
    tc "equality is element-wise" (fun () ->
        Alcotest.(check string)
          "output" "true\nfalse\n"
          (run_program
             {|const a = ArrayBuilder.new()
a.push("x")
const b = ArrayBuilder.new()
b.push("x")
println(a == b)
b.push("y")
println(a == b)|}));
    tc "an alias sees the same mutation" (fun () ->
        Alcotest.(check string)
          "output" "1\n2\n"
          (run_program
             {|const kids = ArrayBuilder.new()
const alias = kids
alias.push("a")
println(kids.length())
kids.push("b")
println(alias.length())|}));
    tc "an element keeps its own rendering" (fun () ->
        Alcotest.(check string)
          "output" "ArrayBuilder[1, true, c]\n"
          (run_program
             {|const mixed = ArrayBuilder.new()
mixed.push(1)
mixed.push(true)
mixed.push('c')
println(mixed)|}));
    tc "the builder grows past its first capacity" (fun () ->
        Alcotest.(check string)
          "output" "20\n19\n"
          (run_program
             {|const big = ArrayBuilder.new()
for var i = 0; i < 20; i = i + 1 {
  big.push(i)
}
println(big.length())
println(big.get(19))|}));
    tc "a snapshot copy is independent of its source" (fun () ->
        let env =
          run_stmts {|const kids = ArrayBuilder.new()
kids.push("a")|}
        in
        let original = Emo_eval.lookup env span "kids" in
        let copy = Emo_eval.snapshot original in
        (match copy with
        | Emo_eval.Builder b -> Emo_eval.builder_push b (Emo_eval.String "b")
        | _ -> Alcotest.fail "expected a snapshot of a builder");
        Alcotest.(check string)
          "the source is untouched" "ArrayBuilder[a]"
          (Emo_eval.to_string original);
        Alcotest.(check string)
          "the copy carries the push" "ArrayBuilder[a, b]"
          (Emo_eval.to_string copy));
  ]

let array_functional_tests =
  [
    tc "map builds a fresh array and can change the element type" (fun () ->
        Alcotest.(check string)
          "output" "[2, 4, 6]\n[item 1, item 2, item 3]\n[1, 2, 3]\n"
          (run_program
             {|const xs = [1, 2, 3]
const ys = xs.map() -> (n Int64) { return n * 2 }
ys[0] = 99
println(xs.map() -> (n Int64) { return n * 2 })
println(xs.map() -> (n Int64) { return "item ${n}" })
println(xs)|}));
    tc "select keeps matching elements in order" (fun () ->
        Alcotest.(check string)
          "output" "[2, 4]\n[]\n"
          (run_program
             {|const xs = [1, 2, 3, 4]
println(xs.select() -> (n Int64) { return n % 2 == 0 })
println(xs.select() -> (n Int64) { return false })|}));
    tc "reduce folds from its seed and empty arrays answer the seed" (fun () ->
        Alcotest.(check string)
          "output" "15\n120\n42\n"
          (run_program
             {|const xs = [1, 2, 3, 4, 5]
println(xs.reduce(0) -> (acc Int64, n Int64) { return acc + n })
println(xs.reduce(1, -> (acc Int64, n Int64) { return acc * n }))
const empty Array[Int64] = []
println(empty.reduce(42) -> (acc Int64, n Int64) { return acc + n })|}));
    tc "map and reduce accept named functions and captured variables" (fun () ->
        Alcotest.(check string)
          "output" "[1, 4, 9]\n[101, 103, 106]\n6\n"
          (run_program
             {|def sq(n Int64) Int64 { return n * n }
def add(a Int64, b Int64) Int64 { return a + b }
var base = 100
const f = -> (n Int64) {
  base = base + n
  return base
}
println([1, 2, 3].map(sq))
println([1, 2, 3].map(f))
println([1, 2, 3].reduce(0, add))|}));
    tc "runtime refusals cover non-Bool select and wrong arity" (fun () ->
        Alcotest.(check string)
          "select code" "E3001"
          (code_of
             (program_err {|println([1, 2].select() -> (n Int64) { return n })|}));
        Alcotest.(check string)
          "map arity" "E3007"
          (code_of (program_err {|println([1, 2].map())|}));
        Alcotest.(check string)
          "reduce arity" "E3007"
          (code_of (program_err {|println([1, 2].reduce(0))|})));
    tc "join joins String elements and handles empty and single arrays"
      (fun () ->
        Alcotest.(check string)
          "output" "a, b, c\nabc\nx\n\n\n"
          (run_program
             {|println(["a", "b", "c"].join(", "))
println(["a", "b", "c"].join(""))
println(["x"].join("-"))
const empty Array[String] = []
println(empty.join(","))
println([""].join("-"))|}));
    tc "join runtime refusals cover wrong arity and separator" (fun () ->
        Alcotest.(check string)
          "join arity" "E3007"
          (code_of (program_err {|println(["a"].join())|}));
        Alcotest.(check string)
          "join separator" "E3007"
          (code_of (program_err {|println(["a"].join(1))|})));
  ]

let () =
  Alcotest.run ~bail:true "emo_eval"
    [
      ("smoke", smoke_tests);
      ("equality", equality_tests);
      ("env", env_tests);
      ("expression", expression_tests);
      ("io", io_tests);
      ("closure", closure_tests);
      ("tail_call", tail_call_tests);
      ("control_flow", control_flow_tests);
      ("loop", loop_tests);
      ("acceptance", acceptance_tests);
      ("struct", struct_tests);
      ("method", method_tests);
      ("enum", enum_tests);
      ("to_string", to_string_tests);
      ("object_acceptance", object_acceptance_tests);
      ("printf", printf_tests);
      ("expect", expect_tests);
      ("array_builder", array_builder_tests);
      ("array_functional", array_functional_tests);
    ]
