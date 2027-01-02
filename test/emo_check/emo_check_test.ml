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

let check source = Emo_check.check_source ~file:"test.emo" ~source

let codes_of diagnostics =
  List.map
    (fun d -> match d.Diagnostic.code with Some c -> c | None -> "?")
    diagnostics

let has_code diagnostics code = List.mem code (codes_of diagnostics)

let span_of diagnostics =
  match diagnostics with
  | d :: _ -> Span.to_string d.Diagnostic.span
  | [] -> "no diagnostics"

(* The message of the first diagnostic carrying [code]. *)
let message_of diagnostics code =
  match List.find_opt (fun d -> d.Diagnostic.code = Some code) diagnostics with
  | Some d -> d.Diagnostic.message
  | None -> Alcotest.fail ("no diagnostic " ^ code)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let codes_dump diagnostics =
  String.concat ","
    (List.map
       (fun d ->
         match d.Diagnostic.code with
         | Some c ->
             c ^ "@"
             ^ Span.to_string d.Diagnostic.span
             ^ " " ^ d.Diagnostic.message
         | None -> "?")
       diagnostics)

let smoke_tests =
  [
    tc "library links" (fun () ->
        let module M = Emo_check in
        ());
  ]

let collect_tests =
  [
    tc "a clean program produces no diagnostics" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|struct User {
  def init(name String) {
    self.name = name
  }
}

enum Color { red, green }

interface Greeter {
  def greet() String
}

def add(a Int64, b Int64) Int64 {
  return a + b
}

const sum = 1 + 2
println(sum)|})));
    tc "a type declaration naming an undeclared type is an error" (fun () ->
        let diagnostics = check "def f(x Widget) Int64 {\n  return 1\n}" in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005");
        Alcotest.(check string) "span" "test.emo:1:9" (span_of diagnostics));
    tc "parameterized type declarations resolve" (fun () ->
        let diagnostics =
          check
            "def first(xs Array[Int64]) Int64 {\n\
            \  return xs[0]\n\
             }\n\
             const b = Box.new(1)"
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a bad parameterized type declaration is an error" (fun () ->
        let diagnostics =
          check "def f(xs Widget[Int64]) Int64 {\n  return 0\n}"
        in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005"));
  ]

let expression_tests =
  [
    tc "an if expression types as its branches' shared type" (fun () ->
        let diagnostics =
          check
            {|const grade = if 90 > 80 { "high" } else { "low" }
println(grade)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "an if expression's condition must be a Bool" (fun () ->
        let diagnostics = check {|const bad = if 1 { 2 } else { 3 }|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an if expression's branches must agree" (fun () ->
        let diagnostics = check {|const bad = if true { 1 } else { "s" }|} in
        Alcotest.(check bool) "E4019" true (has_code diagnostics "E4019"));
    tc "Unknown branches join silently" (fun () ->
        let diagnostics =
          check
            {|const scores = Map.new()
const v = if true { scores.get("top") } else { 2 }
println(v.to_string())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "an undefined name is a certain error" (fun () ->
        let diagnostics = check "println(nope)" in
        Alcotest.(check bool) "E4003" true (has_code diagnostics "E4003");
        Alcotest.(check string) "span" "test.emo:1:9" (span_of diagnostics));
    tc "operator mismatches on known operands are errors" (fun () ->
        let diagnostics = check {|const bad = 1 + "a"|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "comparison orders strings and refuses a string against a number"
      (fun () ->
        Alcotest.(check int)
          "strings" 0
          (List.length (check {|const ok = "a" < "b"|}));
        let diagnostics = check {|const bad = "a" < 1|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "comparison needs strings or numbers" (fun () ->
        let diagnostics = check {|const bad = true < false|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "strings order with the comparison operators" (fun () ->
        let diagnostics = check {|println("a" < "b")|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "String predicate methods type as Bool" (fun () ->
        let diagnostics =
          check
            {|const a Bool = "name,city".contains?("city")
const b = "name,city".contains?(str: "nope")
const c = "name".starts_with?(prefix: "na")
const d = "name".ends_with?(suffix: "me")
const e = a && b && c && d|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "String predicate methods refuse bad arguments" (fun () ->
        Alcotest.(check bool)
          "contains? type" true
          (has_code (check {|println("abc".contains?(1))|}) "E4004");
        Alcotest.(check bool)
          "contains? label" true
          (has_code (check {|println("abc".contains?(needle: "a"))|}) "E4004");
        Alcotest.(check bool)
          "ends_with? type" true
          (has_code (check {|println("abc".ends_with?(1))|}) "E4004");
        Alcotest.(check bool)
          "starts_with? type" true
          (has_code (check {|println("abc".starts_with?(1))|}) "E4004"));
    tc "String predicate methods check arity and old name refuses" (fun () ->
        Alcotest.(check bool)
          "contains? 0 args" true
          (has_code (check {|println("abc".contains?())|}) "E4009");
        Alcotest.(check bool)
          "contains? 2 args" true
          (has_code (check {|println("abc".contains?("a", "b"))|}) "E4009");
        Alcotest.(check bool)
          "ends_with? 0 args" true
          (has_code (check {|println("abc".ends_with?())|}) "E4009");
        Alcotest.(check bool)
          "old starts_with" true
          (has_code (check {|println("abc".starts_with("a"))|}) "E4001"));
    tc "String.to_float64 types as Float64 with no arguments" (fun () ->
        Alcotest.(check int)
          "ok" 0
          (List.length (check {|const f Float64 = "1.5".to_float64()|}));
        Alcotest.(check bool)
          "arg" true
          (has_code (check {|println("1.5".to_float64(1))|}) "E4009"));
    tc "logic needs Bools" (fun () ->
        let diagnostics = check {|const bad = 1 && true|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an array literal's elements must share one type" (fun () ->
        let diagnostics = check {|const mixed = [1, "a"]|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check string) "span" "test.emo:1:20" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must share one type: the 2nd is String, the 1st \
           is Int64"
          (message_of diagnostics "E4004");
        Alcotest.(check int) "count" 1 (List.length diagnostics));
    tc "const rebinding with a provable drift is an error" (fun () ->
        let diagnostics = check "const x = 1\nconst x = \"a\"" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "same-type rebinding is silent" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length (check "const x = 1\nconst x = 2")));
    tc "assigning to a const is a compile error" (fun () ->
        let diagnostics = check "const x = 1\nx = 2" in
        Alcotest.(check bool) "E4007" true (has_code diagnostics "E4007"));
    tc "assigning a provably wrong type to a var is an error" (fun () ->
        let diagnostics = check "var x = 1\nx = \"a\"" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "var rebinding with a conforming value is silent" (fun () ->
        Alcotest.(check int) "count" 0 (List.length (check "var x = 1\nx = 2")));
    tc "an if condition must be a Bool" (fun () ->
        let diagnostics = check "if 1 {\n  println(2)\n}" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check string) "span" "test.emo:1:4" (span_of diagnostics));
    tc "tuple indexing is bounds-checked on literals" (fun () ->
        let diagnostics = check "const p = (1, \"a\")\nprintln(p[5])" in
        if not (has_code diagnostics "E4006") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4006" true (has_code diagnostics "E4006"));
    tc "in-bounds tuple indexing is silent" (fun () ->
        let diagnostics = check "const p = (1, \"a\")\nprintln(p[1])" in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a struct or interface with an at method supports indexing" (fun () ->
        let ok =
          check
            {|interface Reader {
  def at(key String) String
}

struct Dict {
  def init(v String) {
    self.v = v
  }
  def at(key String) String {
    return self.v + key
  }
}

def read(r Reader) String {
  return r["a"]
}

const d = Dict.new("v")
const s String = d["k"]
println(read(d))
|}
        in
        if List.length ok <> 0 then Alcotest.fail ("codes: " ^ codes_dump ok);
        let ret_bad =
          check
            "struct D {\n\
            \  def at(k String) String { return k }\n\
             }\n\
             const n Int64 = D.new()[\"x\"]"
        in
        Alcotest.(check bool)
          "return type checked" true (has_code ret_bad "E4004"));
    tc "at-method indexing refuses bad keys and non-indexables" (fun () ->
        let bad_key =
          check
            "struct D {\n\
            \  def at(k String) String { return k }\n\
             }\n\
             println(D.new()[0])"
        in
        Alcotest.(check bool) "bad key type" true (has_code bad_key "E4004");
        let no_at = check "struct Plain {}\nprintln(Plain.new()[0])" in
        Alcotest.(check bool) "no at method" true (has_code no_at "E4004");
        let map_idx = check "const m = { \"a\": 1 }\nprintln(m[\"a\"])" in
        Alcotest.(check string)
          "map keeps its own error" "a Map does not support indexing; use `get`"
          (match map_idx with d :: _ -> d.Diagnostic.message | [] -> "");
        let assign_bad =
          check
            "struct D {\n\
            \  def at(k Int64) String { return \"x\" }\n\
             }\n\
             var d = D.new()\n\
             d[0] = \"y\""
        in
        Alcotest.(check bool)
          "index assign refused" true
          (has_code assign_bad "E4004"));
    tc "indexing a function asks for the call" (fun () ->
        let diagnostics =
          check {|def f() Array[String] {
  return ["a"]
}
println(f[0])|}
        in
        if not (has_code diagnostics "E4004") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool)
          "message" true
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message
                 "`f` is a function; call it as `f()` before indexing")
             diagnostics));
  ]

let signature_tests =
  [
    tc "a wrong return type against the signature is an error" (fun () ->
        let diagnostics = check {|def f() Int64 {
  return "s"
}|} in
        Alcotest.(check bool) "E4008" true (has_code diagnostics "E4008");
        Alcotest.(check string) "span" "test.emo:2:11" (span_of diagnostics));
    tc "parameter uses carry the declared types" (fun () ->
        let diagnostics = check {|def f(a Int64) Int64 {
  return a + ""
}|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "top-level defs are callable from later items" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length (check "def f() Int64 {\n  return 1\n}\nconst x = f()")));
    tc "init is exempt from return checks" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|struct U {
  def init(n String) {
    self.name = n
  }
}|})));
    tc "arrow block bodies are checked under their param types" (fun () ->
        let diagnostics =
          check {|const bad = -> (n Int64) {
  return n + "s"
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an inferrable block used as a value is silent" (fun () ->
        let diagnostics = check {|const g = -> (n Int64) {
  return n + 1
}|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a block with no returns infers Void and stays silent as a value"
      (fun () ->
        let diagnostics = check {|const h = -> (n Int64) {
  println(n)
}|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "methods are checked against their signatures" (fun () ->
        let diagnostics =
          check
            {|struct U {
  def init() {
    self.name = "x"
  }

  def bad() String {
    return 42
  }
}|}
        in
        Alcotest.(check bool) "E4008" true (has_code diagnostics "E4008"));
  ]

let narrowing_tests =
  [
    tc "narrowing gives the variable its target type inside the branch"
      (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

struct User {
  def init() {
    self.name = "x"
  }
}

var first = any(1)
if first.is(User) {
  first = 1
}|}
        in
        Alcotest.(check bool)
          "E4004 proves the narrowing" true
          (has_code diagnostics "E4004"));
    tc "the else branch keeps the pre-test type" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

struct User {
  def init() {
    self.name = "x"
  }
}

var first = any(1)
if first.is(User) {
  println(1)
} else {
  first = 1
}|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "narrowing a provably wrong receiver is an error" (fun () ->
        let diagnostics =
          check
            {|struct User {
  def init() {
    self.name = "x"
  }
}

const s = "hi"
if s.is(User) {
  println(1)
}|}
        in
        Alcotest.(check bool) "E4011" true (has_code diagnostics "E4011"));
    tc "narrowing outside the branch does not leak" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

struct User {
  def init() {
    self.name = "x"
  }
}

var first = any(1)
if first.is(User) {
  println(1)
}
first = 1|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "an interface narrows to a conforming struct" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|interface Greeter {
  def greet() String
}

struct Machine {
  def greet() String {
    return "beep"
  }

  def beep() String {
    return "b"
  }
}

def welcome(g Greeter) String {
  if g.is(Machine) {
    return g.beep()
  }
  return g.greet()
}|})));
    tc "an interface cannot narrow to a struct it does not fit" (fun () ->
        let diagnostics =
          check
            {|interface Greeter {
  def greet() String
}

struct Silent {
  def init() {}
}

def probe(g Greeter) String {
  if g.is(Silent) {
    return "yes"
  }
  return "no"
}|}
        in
        if not (has_code diagnostics "E4011") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4011" true (has_code diagnostics "E4011"));
    tc "a conforming struct keeps its own type through an interface test"
      (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|interface Greeter {
  def greet() String
}

struct English {
  def greet() String {
    return "hello"
  }

  def shout() String {
    return "HELLO"
  }
}

def probe(e English) String {
  if e.is(Greeter) {
    return e.shout()
  }
  return e.greet()
}|})));
    tc "an unknown value narrows to an interface" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

interface Greeter {
  def greet() String
}

var anything = any(1)
if anything.is(Greeter) {
  anything = 1
}|}
        in
        Alcotest.(check bool)
          "E4004 proves the narrowing" true
          (has_code diagnostics "E4004"));
    tc "optional == and != P.none narrow both branches" (fun () ->
        let diagnostics =
          check
            {|class Item {
  def init(v Int64) {
    self.v = v
  }
}

def a(n Item?) Int64 {
  if n == P.none { return 0 } else { return n.v }
}
def b(n Item?) Int64 {
  if P.none == n { return 0 } else { return n.v }
}
def c(n Item?) Int64 {
  if n != P.none { return n.v }
  return 0
}
def d(n Item?) Int64 {
  if P.none != n { return n.v }
  return 0
}
def e(n Item?) Int64 {
  return if n == P.none { 0 } else { n.v }
}
|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a non-falling-through P.none guard narrows the code after the if"
      (fun () ->
        let diagnostics =
          check
            {|class Node[T] {
  def init(v T) {
    self.v = v
    self.next Node[T]? = P.none
  }
}

class Holder[T] {
  def val_of(n Node[T]?, fallback T) T {
    if n == P.none { return fallback }
    return n.v
  }

  def second(n Node[T]?, fallback T) Node[T] {
    if n == P.none { return Node.new(fallback) }
    return n
  }
}

def after_else_guard(n Node?) Int64 {
  if n != P.none {
    const ignored = 1
  } else {
    return -1
  }
  return n.v
}

def via_bare_return(n Node?) {
  if n == P.none {
    return
  }
  println(n.v)
}
|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "P.none narrowing stays in scope and leaves var reassignments free"
      (fun () ->
        let leaks =
          check
            {|class Item {
  def init(v Int64) {
    self.v = v
  }
}
def f(n Item?) Int64 {
  if n == P.none {
    const x = 1
  }
  return n.v
}|}
        in
        Alcotest.(check bool) "no leak E4001" true (has_code leaks "E4001");
        let var_ok =
          check
            {|class Item {
  def init(v Int64) {
    self.v = v
  }
}
def f(n Item?) {
  var m = n
  if m == P.none { return }
  m = P.none
}|}
        in
        Alcotest.(check int) "var assignment count" 0 (List.length var_ok));
  ]

let () =
  let out = open_out "/tmp/emo-check-debug.txt" in
  output_string out
    ("misuse: "
    ^ codes_dump
        (check
           {|struct User {
  def init() {
    self.name = "x"
  }
}

const s = "hi"
if s.is(User) {
  println(1)
}|})
    ^ "\n");
  close_out out

let interface_tests =
  [
    tc "a duplicate method on one struct is E4039, answered once" (fun () ->
        let diagnostics =
          check
            {|struct Style {
  def italic() Bool {
    return true
  }

  def italic() Bool {
    return false
  }
}
|}
        in
        let dups =
          List.filter (fun d -> d.Diagnostic.code = Some "E4039") diagnostics
        in
        Alcotest.(check int) "one report" 1 (List.length dups);
        Alcotest.(check bool) "E4039" true (has_code diagnostics "E4039");
        let first =
          match dups with d :: _ -> d | [] -> Alcotest.fail "no E4039"
        in
        if
          not
            (contains_substring first.Diagnostic.message
               "the method `italic` is defined twice on struct `Style`")
        then Alcotest.fail ("unexpected message: " ^ first.Diagnostic.message));
    tc "a duplicate sig on one interface is E4039" (fun () ->
        let diagnostics =
          check {|interface Show {
  def show() String
  def show() String
}
|}
        in
        Alcotest.(check bool) "E4039" true (has_code diagnostics "E4039"));
    tc "a same-name def with a different signature is still E4039" (fun () ->
        let diagnostics =
          check
            {|struct Loose {
  def f() Int64 {
    return 1
  }

  def f(x Int64) Int64 {
    return x
  }
}
|}
        in
        Alcotest.(check bool) "E4039" true (has_code diagnostics "E4039"));
    tc "a duplicate top-level def is E4039, answered once" (fun () ->
        let diagnostics =
          check
            {|def answer() Int64 {
  return 1
}

def answer() Int64 {
  return 2
}

println(answer())|}
        in
        let dups =
          List.filter (fun d -> d.Diagnostic.code = Some "E4039") diagnostics
        in
        Alcotest.(check int) "one report" 1 (List.length dups);
        let first =
          match dups with d :: _ -> d | [] -> Alcotest.fail "no E4039"
        in
        if
          not
            (contains_substring first.Diagnostic.message
               "the def `answer` is defined twice in this module — the def at \
                test.emo:1:1 came first")
        then Alcotest.fail ("unexpected message: " ^ first.Diagnostic.message));
    tc "a top-level def and a foreign def of one name are E4039" (fun () ->
        let diagnostics =
          check
            {|def stretch(x Float64) Float64 {
  return x
}

foreign def stretch(x Float64) Float64 = "stretch"|}
        in
        let dups =
          List.filter (fun d -> d.Diagnostic.code = Some "E4039") diagnostics
        in
        Alcotest.(check int) "one report" 1 (List.length dups);
        let first =
          match dups with d :: _ -> d | [] -> Alcotest.fail "no E4039"
        in
        if
          not
            (contains_substring first.Diagnostic.message
               "the foreign def `stretch` is defined twice in this module — \
                the def at test.emo:1:1 came first")
        then Alcotest.fail ("unexpected message: " ^ first.Diagnostic.message));
    tc "a top-level def and a struct method of one name stay distinct"
      (fun () ->
        let diagnostics =
          check
            {|struct Crate {
  def answer() Int64 {
    return 2
  }
}

def answer() Int64 {
  return 1
}

println(answer())
println(Crate.new().answer())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "distinct methods and per-struct name scope stay clean" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|struct Style {
  def init() {
    self.italic = false
  }

  def italic() Bool {
    return self.italic
  }

  def weight() Int64 {
    return 1
  }
}

struct Other {
  def italic() Bool {
    return true
  }
}

const s = Style.new()
println(s.italic())
println(s.weight())
println(Other.new().italic())|})));
    tc "a conforming instance passes where an interface is expected" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|interface Greeter {
  def greet() String
}

struct English {
  def init() {}

  def greet() String {
    return "Hello"
  }
}

def welcome(g Greeter) String {
  return g.greet()
}

welcome(English.new())|})));
    (* Missing-method and wrong-shape call-site rejections land with the
       call-site checks (T9.7). *)
    tc "a struct that does not conform cannot narrow to an interface" (fun () ->
        let diagnostics =
          check
            {|interface Greeter {
  def greet() String
}

struct Silent {
  def init() {}
}

def probe(s Silent) String {
  if s.is(Greeter) {
    return "yes"
  }
  return "no"
}|}
        in
        if not (has_code diagnostics "E4011") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4011" true (has_code diagnostics "E4011"));
    tc "an unknown receiver against an interface stays silent" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

interface Greeter {
  def greet() String
}

const anything = any(1)
println(anything.greet())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
  ]

let () =
  let out = open_out "/tmp/emo-check-debug.txt" in
  output_string out
    ("narrow0: "
    ^ codes_dump
        (check
           {|struct User {
  def init(name String) {
    self.name = name
  }
}

var first = any(1)
if first.is(User) {
  first = 1
}|})
    ^ "\n");
  output_string out
    ("narrow-interface: "
    ^ codes_dump
        (check
           {|interface Greeter {
  def greet() String
}

struct Silent {
  def init() {}
}

var anything = Silent.new()
if anything.is(Greeter) {
  println(1)
}|})
    ^ "\n");
  output_string out
    ("plain-is: "
    ^ codes_dump
        (check
           {|struct S2 {
  def init() {}
}
var x = S2.new()
if x.is(S2) {
  println(1)
}|})
    ^ "\n");
  close_out out

let var_escape_tests =
  [
    tc "a var captured by a nested block is an error" (fun () ->
        let diagnostics =
          check
            {|def probe(flag Bool) Int64 {
  if flag {
    var x = 1
    if flag {
      const g = -> () {
        return x
      }
      return g()
    }
  }
  return 0
}|}
        in
        if not (has_code diagnostics "E4012") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4012" true (has_code diagnostics "E4012"));
    tc "a const capture is fine" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|def probe(flag Bool) Int64 {
  if flag {
    const x = 1
    if flag {
      const g = -> () {
        return x
      }
      return g()
    }
  }
  return 0
}|})));
    tc "a top-level var in a top-level block is fine" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check {|var x = 1
const g = -> () {
  return x
}
println(g())|})));
    tc "a Box is the legal way to hold mutable state in a block" (fun () ->
        let diagnostics =
          check
            {|def probe(flag Bool) Int64 {
  if flag {
    const cell = Box.new(1)
    if flag {
      const g = -> () {
        return cell.read()
      }
      return g()
    }
  }
  return 0
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
  ]

let case_tests =
  [
    tc "guards must be Bools" (fun () ->
        let diagnostics =
          check
            {|def f(n Int64) Int64 {
  case n {
    x when x then { return 1 }
    default then { return 2 }
  }
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "enum patterns must belong to the scrutinee's enum" (fun () ->
        let diagnostics =
          check
            {|enum Color { red }
enum Mood { happy }

def f(c Color) Int64 {
  case c {
    Mood.happy then { return 1 }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a shorthand enum member resolves against the scrutinee's enum"
      (fun () ->
        let diagnostics =
          check
            {|enum Symbol { btc, eth }

def code(s Symbol) String {
  case s {
    .btc then { return "1" }
    .eth then { return "1027" }
  }
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a shorthand enum branch counts toward exhaustiveness" (fun () ->
        let diagnostics =
          check
            {|enum Color { red, green }

def f(c Color) Int64 {
  case c {
    .red then { return 1 }
  }
}|}
        in
        if not (has_code diagnostics "E4014") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4014" true (has_code diagnostics "E4014"));
    tc "a shorthand enum member must exist on the scrutinee's enum" (fun () ->
        let diagnostics =
          check
            {|enum Color { red }

def f(c Color) Int64 {
  case c {
    .blue then { return 1 }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a shorthand enum member needs a known enum scrutinee" (fun () ->
        let diagnostics =
          check
            {|def f(x Any) Int64 {
  case x {
    .red then { return 1 }
    default then { return 0 }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a shorthand enum member cannot match a non-enum scrutinee" (fun () ->
        let diagnostics =
          check
            {|def f(n Int64) Int64 {
  case n {
    .red then { return 1 }
    default then { return 0 }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a tuple slot resolves the shorthand against the slot's enum" (fun () ->
        let diagnostics =
          check
            {|enum Outcome { ok, failed }

def show(p (Outcome, Int64)) String {
  case p {
    (.ok, v) then { return v.to_string() }
    (.failed, _) then { return "no" }
  }
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "the result tuple's error shorthand takes the String payload" (fun () ->
        let diagnostics =
          check
            {|def why(r (R, Int64)) String {
  case r {
    (R.ok, _) then { return "ok" }
    (.error, reason) then { return reason }
  }
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a literal pattern must match the scrutinee" (fun () ->
        let diagnostics =
          check
            {|def f(n Int64) Int64 {
  case n {
    "one" then { return 1 }
    default then { return 2 }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a decidable enum scrutinee needs every member" (fun () ->
        let diagnostics =
          check
            {|enum Color { red, green, blue }

def f(c Color) Int64 {
  case c {
    Color.red then { return 1 }
  }
}|}
        in
        if not (has_code diagnostics "E4014") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4014" true (has_code diagnostics "E4014");
        let message =
          match
            List.find_opt
              (fun d -> d.Diagnostic.code = Some "E4014")
              diagnostics
          with
          | Some d -> d.Diagnostic.message
          | None -> ""
        in
        Alcotest.(check bool)
          "names the missing members" true
          (contains_substring message "green"
          && contains_substring message "blue"));
    tc "a default branch covers everything" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|enum Color { red, green }

def f(c Color) Int64 {
  case c {
    Color.red then { return 1 }
    default then { return 2 }
  }
}|})));
    tc "an enum case refuses a bare member name as a binding" (fun () ->
        let diagnostics =
          check
            {|enum Symbol { btc, eth, sol }

def symbol_to_s(sym Symbol) String {
  case sym {
    btc then { return "1" }
    eth then { return "1027" }
    sol then { return "5426" }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "an enum case refuses a non-member bare binding fallback" (fun () ->
        let diagnostics =
          check
            {|enum Symbol { btc, eth }

def symbol_to_s(sym Symbol) String {
  case sym {
    .btc then { return "1" }
    other then { return "x" }
  }
}|}
        in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "an enum case with default and shorthand members checks clean" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|enum Symbol { btc, eth }

def symbol_to_s(sym Symbol) String {
  case sym {
    .btc then { return "1" }
    default then { return "9527" }
  }
}|})));
    tc "a guarded branch does not count toward coverage" (fun () ->
        let diagnostics =
          check
            {|enum Color { red, green }

def f(c Color) Int64 {
  case c {
    Color.red when c == Color.red then { return 1 }
  }
}|}
        in
        Alcotest.(check bool) "E4014" true (has_code diagnostics "E4014"));
    tc "the enum-tag tuple idiom is exhaustiveness-checked" (fun () ->
        let diagnostics =
          check
            {|enum Outcome { ok, failed }

def show(p (Outcome, Int64)) String {
  case p {
    (Outcome.ok, v) then { return v.to_string() }
  }
}|}
        in
        if not (has_code diagnostics "E4014") then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check bool) "E4014" true (has_code diagnostics "E4014"));
    tc "a covered tuple tag is silent" (fun () ->
        let diagnostics =
          check
            {|enum Outcome { ok, failed }

def show(p (Outcome, Int64)) String {
  case p {
    (Outcome.ok, v) then { return v.to_string() }
    (Outcome.failed, _) then { return "no" }
    default then { return "?" }
  }
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "member branches cover the tuple idiom without a wildcard" (fun () ->
        (* The scrutinee is a call, so its tuple type is known — the two
           member branches must be credited on their own. *)
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|enum Outcome { ok, failed }

def grade(p (Outcome, Int64)) String {
  case p {
    (Outcome.ok, v) then { return v.to_string() }
    (Outcome.failed, _) then { return "no" }
  }
}

def go() String {
  const p = (Outcome.ok, 3)
  return grade(p)
}|})));
    tc "an undecidable scrutinee has no coverage requirement" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const anything = any(1)
case anything {
  1 then { println(1) }
}|})));
  ]

(* The step-09 acceptance corpus: strict type-declaration rejections,
   inference successes, and the zero-false-positive discipline. *)
let corpus_tests =
  [
    tc "acceptance: String has no method revoke" (fun () ->
        let diagnostics =
          check {|def act(u String) String {
  return u.revoke()
}|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        Alcotest.(check string) "span" "test.emo:2:10" (span_of diagnostics));
    tc "acceptance: an Unknown receiver is not reported" (fun () ->
        let diagnostics =
          check {|def ok(u) String {
  return u.to_string()
}|}
        in
        (* The parser rejects the missing type declaration before the
           checker runs; the program never reaches a false positive. *)
        Alcotest.(check bool)
          "parse rejection" true
          (has_code diagnostics "E2001"));
    tc "acceptance: every example checks clean" (fun () ->
        List.iter
          (fun name ->
            let dir = Filename.concat "../../examples" name in
            let source = read_file (Filename.concat dir "main.emo") in
            let diagnostics = check source in
            if List.length diagnostics > 0 then
              Alcotest.fail
                (name ^ " does not check clean: " ^ codes_dump diagnostics))
          [ "hello_world"; "fib"; "objects" ]);
    tc "rejection: a bad named argument" (fun () ->
        let diagnostics =
          check
            {|def page(title String) String {
  return title
}

page(titel: "Home")|}
        in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "acceptance: arguments in parameter order" (fun () ->
        if
          List.length
            (check
               {|def foo(a String, b Int64) Int64 {
  return b
}

foo(a: "hi", b: 33)
foo("hi", 33)|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "acceptance: an attached block follows a named argument" (fun () ->
        if
          List.length
            (check
               {|def page(title String, body Block) Void {
  body()
}

page(title: "Home") -> { println("hi") }|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "rejection: named arguments out of parameter order" (fun () ->
        let diagnostics =
          check
            {|def foo(a String, b Int64) Int64 {
  return b
}

foo(b: 33, a: "hi")|}
        in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009");
        Alcotest.(check bool)
          "message" true
          (contains_substring (codes_dump diagnostics)
             "passes `a` out of parameter order"));
    tc "rejection: a positional argument after a named one" (fun () ->
        let diagnostics =
          check
            {|def foo(a String, b Int64) Int64 {
  return b
}

foo(a: "hi", 33)|}
        in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009");
        Alcotest.(check bool)
          "message" true
          (contains_substring (codes_dump diagnostics)
             "passes a positional argument after a named one"));
  ]

let void_tests =
  [
    tc "a def with no return type declaration is a Void function" (fun () ->
        if List.length (check {|def log(msg String) {
  println(msg)
}|}) > 0
        then Alcotest.fail "expected a clean check");
    tc "an explicit Void type declaration behaves like the omitted form"
      (fun () ->
        if
          List.length (check {|def log(msg String) Void {
  println(msg)
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a bare `return` in a Void def ends it early" (fun () ->
        if
          List.length
            (check {|def log(msg String) {
  println(msg)
  return
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a bare `return` in a def that declares Void ends it early too"
      (fun () ->
        if
          List.length
            (check {|def log(msg String) Void {
  println(msg)
  return
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a bare `return` inside a top-level `if` ends the script" (fun () ->
        if
          List.length
            (check
               {|const i = 10

if i > 5 {
  println("i > 5")
  return
}

println("i is ${i}")|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a `return` carrying a value is E4016 too" (fun () ->
        let diagnostics = check {|def f() Void {
  return Void
}|} in
        Alcotest.(check bool) "E4016" true (has_code diagnostics "E4016"));
    tc "a def with a declared return type must return on every path" (fun () ->
        let diagnostics =
          check {|def f(x Int64) Int64 {
  if x > 0 {
    return 1
  }
}|}
        in
        Alcotest.(check bool) "E4017" true (has_code diagnostics "E4017"));
    tc "E4017 points at the declared return type, not the whole body" (fun () ->
        let diagnostics =
          check {|def f(x Int64) Int64 {
  if x > 0 {
    return 1
  }
}|}
        in
        match
          List.find_opt
            (fun (d : Emo_support.Diagnostic.t) ->
              d.Diagnostic.code = Some "E4017")
            diagnostics
        with
        | Some d ->
            Alcotest.(check int) "line of return type" 1 d.Diagnostic.span.line;
            Alcotest.(check int)
              "span length" 5
              (d.Diagnostic.span.stop - d.Diagnostic.span.start);
            Alcotest.(check int)
              "column of return type" 16 d.Diagnostic.span.col
        | None -> Alcotest.fail "expected E4017");
    tc "an exhaustive case satisfies the return requirement" (fun () ->
        if
          List.length
            (check
               {|enum Color { red, green }

def f(c Color) Int64 {
  case c {
    Color.red then { return 1 }
    Color.green then { return 2 }
  }
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a valueless `return` in a typed function is E4018" (fun () ->
        let diagnostics =
          check
            {|def f(x Int64) Int64 {
  if x > 0 {
    return
  }
  return 2
}|}
        in
        Alcotest.(check bool) "E4018" true (has_code diagnostics "E4018"));
    tc "a `return` outside every function is E4033" (fun () ->
        let diagnostics = check {|return (R.error, "hi")|} in
        Alcotest.(check bool) "E4033" true (has_code diagnostics "E4033");
        Alcotest.(check string) "span" "test.emo:1:1" (span_of diagnostics));
    tc "a `return` inside a top-level block is E4033 too" (fun () ->
        let diagnostics =
          check
            {|case (R.ok, 1) {
  (R.ok, n) then { println(n) }
  (R.error, why) then { return (R.error, why) }
}|}
        in
        Alcotest.(check bool) "E4033" true (has_code diagnostics "E4033");
        Alcotest.(check string) "span" "test.emo:3:25" (span_of diagnostics));
    tc "a valueless `return` at the top level ends the script" (fun () ->
        if List.length (check {|println("before")
return
println("after")|}) > 0
        then Alcotest.fail "expected a clean check");
    tc "a valueless `return` inside a top-level loop ends the script" (fun () ->
        if
          List.length
            (check
               {|for var i = 0; i < 10; i = i + 1 {
  if i > 2 {
    return
  }
  println(i)
}

println("after")|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a bare `return` in a Void arrow block ends it early" (fun () ->
        if
          List.length
            (check
               {|def show(stop Bool) {
  const f = -> {
    if stop {
      return
    }
    println("running")
  }
  f()
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a bare `return` in a block that returns a value is E4018" (fun () ->
        let diagnostics =
          check
            {|def f(stop Bool) Int64 {
  const g = -> {
    if stop {
      return
    }
    return 1
  }
  return g()
}|}
        in
        Alcotest.(check bool) "E4018" true (has_code diagnostics "E4018"));
    tc "a bare `return` in an `init` is E4018" (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init(n Int64) {
    if n < 0 {
      return
    }
    self.n = n
  }
}|}
        in
        Alcotest.(check bool) "E4018" true (has_code diagnostics "E4018"));
    tc "a valued `return` in an `init` is E4038" (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init(n Int64) {
    if n < 0 {
      return 5
    }
    self.n = n
  }
}|}
        in
        Alcotest.(check bool) "E4038" true (has_code diagnostics "E4038"));
    tc "an arrow block's valued `return` inside an `init` stays legal"
      (fun () ->
        if
          List.length
            (check
               {|struct Point {
  def init(n Int64) {
    const clamp = -> (v Int64) {
      if v < 0 {
        return 0
      }
      return v
    }
    self.n = clamp(n)
  }
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "`:when` at the top level checks clean: its error arm raises" (fun () ->
        let diagnostics =
          check
            {|def load() (R, Int64) {
  return (R.error, "nope")
}

:when load() {
  config then {
    println(config)
  }
}|}
        in
        Alcotest.(check bool) "E4033" false (has_code diagnostics "E4033");
        Alcotest.(check (list string)) "clean" [] (codes_of diagnostics));
    tc "`:when` in a Void def checks clean: its error arm raises" (fun () ->
        let diagnostics =
          check
            {|def load() (R, Int64) {
  return (R.error, "nope")
}

def run() {
  :when load() {
    config then {
      println(config)
    }
  }
}|}
        in
        Alcotest.(check bool) "E4016" false (has_code diagnostics "E4016");
        Alcotest.(check (list string)) "clean" [] (codes_of diagnostics));
    tc "a `:field` struct checks like the struct written out" (fun () ->
        let diagnostics =
          check
            {|struct Item {
  :field name String, price Int64
}

const cart = [Item.new(name: "tea", price: 12)]
println(cart[0].name())
println(cart[0].price() + 1)|}
        in
        Alcotest.(check (list string)) "clean" [] (codes_of diagnostics);
        (* the getter's declared return types are the field types the
           pairs carry: a use that breaks one is the ordinary type error *)
        let diagnostics =
          check
            {|struct Item {
  :field price Int64
}

println(Item.new(1).price() + "yuan")|}
        in
        Alcotest.(check bool) "the arithmetic type error holds" true
          (has_code diagnostics "E4004"));
    tc "a `return` inside a def or an arrow block stays legal" (fun () ->
        if
          List.length
            (check
               {|def f() Int64 {
  return 1
}

const g = -> (n Int64) {
  if n > 0 {
    return n
  }
  return 0
}

println(f() + g(2))|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a Void block passed to a Block parameter checks clean" (fun () ->
        if
          List.length
            (check
               {|def page(title String, content Block) Block {
  println(title)
  content()
  return content
}

page(title: "Home") -> {
  println("inside")
}|})
          > 0
        then Alcotest.fail "expected a clean check");
    tc "a block returning a value must return on every path" (fun () ->
        let diagnostics =
          check {|const f = -> (n Int64) {
  if n > 0 {
    return 1
  }
}|}
        in
        Alcotest.(check bool) "E4017" true (has_code diagnostics "E4017"));
  ]

(* The Map: literal inference, the type declaration, Map.new, and the
   method surface. *)
let map_tests =
  [
    tc "a literal infers Map of its key and value types" (fun () ->
        let diagnostics =
          check {|
const ages = { "alice": 30 }
println(ages.get("alice"))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "the empty map is Map of Unknowns" (fun () ->
        let diagnostics = check {|const empty = {}
println(empty.length())|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "the Map type declaration type-checks and drives the method surface"
      (fun () ->
        let diagnostics =
          check
            {|
def size(m Map[String, Int64]) Int64 {
  return m.length()
}
println(size({ "a": 1 }))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a wrong-arity Map type declaration is an unknown type" (fun () ->
        let diagnostics = check "def f(m Map[String]) Int64 {\n  return 1\n}" in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005"));
    tc "a bare Map type declaration is the map of anything" (fun () ->
        let diagnostics =
          check
            {|
def size(m Map) Int64 {
  return m.length()
}
println(size({ "a": 1 }))
println(size({ 1: "x", 2: "y" }))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Exception.new and Exception.with_data check their arguments" (fun () ->
        let diagnostics = check {|raise Exception.new("boom")|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        let diagnostics =
          check {|raise Exception.with_data("boom", { "kind": "io" })|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Exception.new is strict about the argument shapes" (fun () ->
        let diagnostics = check "raise Exception.new()" in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009");
        let diagnostics = check {|raise Exception.new("a", "b", "c")|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009");
        let diagnostics = check {|raise Exception.new("a", { "k": 1 })|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009");
        let diagnostics = check {|raise Exception.with_data("a")|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "Exception.new and Exception.with_data are strict about the types"
      (fun () ->
        let diagnostics = check "raise Exception.new(123)" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        let diagnostics = check {|raise Exception.with_data("x", 42)|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "Exception.with_data keeps message-first named order" (fun () ->
        let diagnostics =
          check {|raise Exception.with_data(data: { "k": 1 }, message: "x")|}
        in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "the exception construction is admitted inside the raise operand only"
      (fun () ->
        let one code source =
          let diagnostics = check source in
          Alcotest.(check int) (code ^ ": count") 1 (List.length diagnostics);
          Alcotest.(check bool)
            (code ^ ": the code") true
            (has_code diagnostics code)
        in
        one "E4037" {|const e = Exception.new("boom")|};
        one "E4037" {|Exception.with_data("m", { "k": 1 })|};
        one "E4037" {|def f() {
  Exception.new("in a def")
}
f()|};
        (* the payload refusal beside it reports too; the position rule
           is what this pin asks after *)
        let diagnostics = check {|Atomic.new(Exception.new("an argument"))|} in
        Alcotest.(check bool)
          "E4037 under a refusing constructor" true
          (has_code diagnostics "E4037");
        (* inside the operand the construction stays clean, nested
           expression shapes included *)
        let diagnostics =
          check
            {|raise (if 1 < 2 { Exception.new("a") } else { Exception.new("b") })|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "the raise sugar checks like the written raise" (fun () ->
        let diagnostics = check {|:raise "boom"|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        let diagnostics = check {|:raise "boom", { "kind": "io" }|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "the raise sugar is strict about the argument types" (fun () ->
        let diagnostics = check ":raise 123" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        let diagnostics = check {|:raise "x", 42|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a provably unhashable key is an error" (fun () ->
        let diagnostics = check {|const bad = { [1]: "x" }|} in
        Alcotest.(check bool) "E4020" true (has_code diagnostics "E4020"));
    tc "Map.new builds from pairs" (fun () ->
        let diagnostics =
          check
            {|
const scores = Map.new(("a", 1), ("b", 2))
println(scores.get("a"))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Map.new rejects a non-pair argument" (fun () ->
        let diagnostics = check {|const bad = Map.new(("a", 1), 2)|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "get on a known key type checks the argument" (fun () ->
        let diagnostics =
          check {|const ages = { "a": 1 }
println(ages.get(2))|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "set accepts a conforming value and returns the map" (fun () ->
        let diagnostics =
          check
            {|
const ages = { "a": 1 }
println(ages.set("b", 2).set("c", 3).length())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "set with a provably wrong value is an error" (fun () ->
        let diagnostics =
          check {|const ages = { "a": 1 }
ages.set("b", "x")|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "keys and values return arrays of the map's types" (fun () ->
        let diagnostics =
          check
            {|
const ages = { "a": 1 }
const ks = ages.keys()
const first = ks[0]
println(first + "!")|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a heterogeneous map's values are refused" (fun () ->
        let diagnostics =
          check
            {|const entry = { "name": "alice", "age": 30 }
const vs = entry.values()|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check int) "count" 1 (List.length diagnostics));
    tc "keys needs one key type" (fun () ->
        let diagnostics =
          check {|const mixed = { 1: "a", "b": "c" }
const ks = mixed.keys()|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a heterogeneous map's get and set still work" (fun () ->
        let diagnostics =
          check
            {|const entry = { "name": "alice", "age": 30 }
entry.set("note", "pending")
println(entry.get("name"))
println(entry.get("age") + 1)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "maps do not support indexing" (fun () ->
        let diagnostics =
          check {|const ages = { "a": 1 }
println(ages["a"])|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
  ]

(* ---- printf ---- *)

let printf_tests =
  [
    tc "a literal format with matching literal data checks clean" (fun () ->
        let diagnostics =
          check
            {|
printf("hello %s %d\n", ("world", 42))
printf("%*d|%.*f|%%\n", (8, 42, 2, 1.5))
printf("100%% done\n", ())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a conversion type mismatch is E4004" (fun () ->
        let diagnostics = check {|printf("%d\n", ("str"))|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a count mismatch is E4004" (fun () ->
        let diagnostics = check {|printf("%d %d\n", (1))|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check bool)
          "message" true
          (List.exists
             (fun d -> contains_substring d.Diagnostic.message "consumes 2")
             diagnostics));
    tc "unknown conversions are E4004" (fun () ->
        let diagnostics = check {|printf("%y\n", ())|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "hex-float, %n, and %p are refused" (fun () ->
        let a = check {|printf("%a\n", (1.0))|} in
        Alcotest.(check bool) "%a" true (has_code a "E4004");
        let n = check {|printf("%n", ())|} in
        Alcotest.(check bool) "%n" true (has_code n "E4004");
        let p = check {|printf("%p", ())|} in
        Alcotest.(check bool) "%p" true (has_code p "E4004"));
    tc "length modifiers are refused" (fun () ->
        let diagnostics = check {|printf("%lld\n", (1))|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a lone percent is E4004" (fun () ->
        let diagnostics = check {|printf("100 %\n", ())|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "element types come from a typed tuple variable" (fun () ->
        let diagnostics = check {|
const xs = ("a")
printf("%d\n", xs)|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an array data argument is refused" (fun () ->
        let diagnostics = check {|printf("%d\n", [1, 2])|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check int) "count" 1 (List.length diagnostics));
    tc "a scalar data argument is refused" (fun () ->
        let diagnostics = check {|printf("%d\n", 1)|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a dynamic format stays unchecked" (fun () ->
        let diagnostics =
          check
            {|
def fmt() String { return "%d\n" }
printf(fmt(), ("anything"))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "printf arity is two" (fun () ->
        let diagnostics = check {|printf("hi\n")|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
  ]

(* ---- expect: the test assertions ---- *)

let expect_tests =
  [
    tc "expect calls check clean on any values" (fun () ->
        let diagnostics =
          check
            {|expect_equal([1, 2], [1, 2])
expect_true(1 == 1)
expect_false(1 == 2)
expect_fail("boom")|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "expect_equal arity is two" (fun () ->
        let diagnostics = check {|expect_equal(1)|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "expect_fail's message is a String" (fun () ->
        let diagnostics = check {|expect_fail(42)|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
  ]

(* The cross-module rule (CHECK.md, settled 2026-10-10): every module's
   type declarations pre-register before any module is checked, and a
   name's second declaration is a loud collision. *)
let units_of (modules : (string * string) list) =
  List.map
    (fun (name, source) ->
      ( [ name ],
        match Emo_parser.parse_program ~file:(name ^ ".emo") ~source with
        | items -> items
        | exception Emo_lexer.Error d ->
            Alcotest.fail (Printf.sprintf "lex: %s" d.Diagnostic.message)
        | exception Emo_parser.Error d ->
            Alcotest.fail (Printf.sprintf "parse: %s" d.Diagnostic.message) ))
    modules

(* Parses, pre-registers, and checks every module; every diagnostic. *)
let check_program (modules : (string * string) list) :
    Emo_support.Diagnostic.t list =
  let units = units_of modules in
  let program, pre_errors =
    Emo_check.preregister_types ~packages:[] ~package_deps:[] ~aliases:[] ~units
  in
  let paths = List.map fst units in
  List.concat_map
    (fun (path, items) ->
      let diags, _refs, _requires =
        Emo_check.check_module ~modules:paths ~current:path ~program items
      in
      diags)
    units
  @ pre_errors

(* ---- array literals: one element type ----
   An array literal names one element type. Elements that can share no
   type are the certain mistake; a literal whose element type stayed open
   is read element by element wherever a type is declared for it; and
   printf's data array is the one literal the format string types instead.
   The gradual values here come through a bare `Map` read — a value the
   checker cannot type. *)

let array_literal_tests =
  [
    tc "a scalar and an instance share no type" (fun () ->
        let diagnostics =
          check
            {|struct User {
  def init() {
    self.name = "x"
  }
}

const mixed = [1, User.new()]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:7:19" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must share one type: the 2nd is User, the 1st \
           is Int64"
          (message_of diagnostics "E4004"));
    tc "two structs with an interface in common share one" (fun () ->
        let diagnostics =
          check
            {|interface Shape {
  def area() Float64
}

struct Circle {
  def init() {}

  def area() Float64 {
    return 3.0
  }
}

struct Square {
  def init() {}

  def area() Float64 {
    return 4.0
  }
}

const both = [Circle.new(), Square.new()]|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "two structs with no interface in common share none" (fun () ->
        let diagnostics =
          check
            {|struct User {
  def init() {
    self.name = "x"
  }
}

struct Cart {
  def init() {
    self.total = 0
  }
}

const mixed = [User.new(), Cart.new()]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:13:28" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must share one type: the 2nd is Cart, the 1st \
           is User"
          (message_of diagnostics "E4004"));
    tc "a gradual element is refused as an array element" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const mixed = [any(1), "a"]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:7:16" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "two containers whose element types disagree are refused" (fun () ->
        let diagnostics = check {|const nested = [[1, 2], ["a"]]|} in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must share one type: the 2nd is Array[String], \
           the 1st is Array[Int64]"
          (message_of diagnostics "E4004"));
    tc "printf's data tuple takes elements of different types" (fun () ->
        let diagnostics = check {|printf("%s has %d items\n", ("cart", 3))|} in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a literal nested in printf's data tuple is still checked" (fun () ->
        let diagnostics =
          check {|const xs = [1, "x"]
printf("%d\n", (xs[0]))|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a declared element type still refuses an unknown element" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const a Array[Int64] = [any(1), "x"]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:7:25" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "every element is read against the declared type" (fun () ->
        let diagnostics =
          check
            {|interface Shape {
  def area() Float64
}

struct Circle {
  def init() {}

  def area() Float64 {
    return 3.0
  }
}

struct Square {
  def init() {}

  def area() Float64 {
    return 4.0
  }
}

const a Array[Int64] = [Circle.new(), Square.new()]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:21:9" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "`a` is declared Array[Int64], but its initializer is Array[Shape]"
          (message_of diagnostics "E4004"));
    tc "a parameter's element type reads each element" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

def total(xs Array[Int64]) Int64 {
  return xs[0]
}

println(total([any(1), "x"]))|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:11:16" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "a return type's element type reads each element" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

def gives() Array[Int64] {
  return [any(1), "x"]
}|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:8:11" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "a var's element type reads each literal assigned to it" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

var a Array[Int64] = [1]
a = [any(1), "x"]|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:8:6" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "an appended literal is read against the receiver's element type"
      (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const grid Array[Array[Int64]] = [[1]]
const grown = grid.append([any(1), "x"])|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:8:28" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "an array's elements must have a known type: the 1st is Unknown"
          (message_of diagnostics "E4004"));
    tc "a mixed literal is reported once" (fun () ->
        let diagnostics = check {|const a Array[Int64] = [1, "2", true]|} in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:1:29" (span_of diagnostics));
    tc "an interface-typed element settles the literal on either side"
      (fun () ->
        let shapes =
          {|interface Shape {
  def area() Float64
}

struct Circle {
  def init(r Float64) {
    self.r = r
  }

  def area() Float64 {
    return 3.0 * self.r * self.r
  }
}

const s Shape = Circle.new(1.0)
|}
        in
        let instance_first =
          check (shapes ^ {|const t Int64 = [Circle.new(2.0), s]|})
        in
        Alcotest.(check bool)
          "the instance first" true
          (contains_substring
             (message_of instance_first "E4004")
             "Array[Shape]");
        let interface_first =
          check (shapes ^ {|const t Int64 = [s, Circle.new(2.0)]|})
        in
        Alcotest.(check bool)
          "the interface first" true
          (contains_substring
             (message_of interface_first "E4004")
             "Array[Shape]"));
    tc "a literal holding an interface-typed value claims no struct" (fun () ->
        let diagnostics =
          check
            {|interface Shape {
  def area() Float64
}

struct Circle {
  def init(r Float64) {
    self.r = r
  }

  def area() Float64 {
    return 3.0 * self.r * self.r
  }
}

struct Square {
  def init(side Float64) {
    self.side = side
  }

  def area() Float64 {
    return self.side * self.side
  }
}

const s Shape = Square.new(2.0)

def first_area(xs Array[Circle]) Float64 {
  return xs[1].area()
}

println(first_area([Circle.new(1.0), s]))|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "message" "argument `xs` expects Array[Circle], got Array[Shape]"
          (message_of diagnostics "E4004"));
    tc "a map literal's values settle the same way" (fun () ->
        let shapes =
          {|interface Shape {
  def area() Float64
}

struct Circle {
  def init(r Float64) {
    self.r = r
  }

  def area() Float64 {
    return 3.0 * self.r * self.r
  }
}

const s Shape = Circle.new(1.0)
|}
        in
        let diagnostics =
          check (shapes ^ {|const t Int64 = {"a": Circle.new(2.0), "b": s}|})
        in
        Alcotest.(check bool)
          "message" true
          (contains_substring
             (message_of diagnostics "E4004")
             "Map[String, Shape]"));
  ]

(* Box.new types its cell: the argument's type is the element type, so
   `read`/`replace` check against it and every other member is refused
   — the runtime's rule, surfaced at check time (the stdlib builds its
   state exclusively from bare `Box.new`, so an untyped cell unchecked
   everything downstream). *)
let box_tests =
  [
    tc "a box's read and replace check against the cell's type" (fun () ->
        let diagnostics =
          check
            {|const n = Box.new(41)
n.replace(n.read() + 1)
println(n.read())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "replace checks the value against the cell" (fun () ->
        let diagnostics = check {|const s = Box.new("text")
s.replace(42)|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "read's element flows to its consumers" (fun () ->
        let diagnostics =
          check
            {|const s = Box.new("text")
println(s.read() + "!")
const n = Box.new(1)
println(n.read() + 1)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "an unknown method on a box is refused" (fun () ->
        let diagnostics = check {|const n = Box.new(1)
n.nope()|} in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a bare member access on a box is refused" (fun () ->
        let diagnostics = check {|const n = Box.new(1)
println(n.v)|} in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "Box.new arity and named arguments are checked" (fun () ->
        let diagnostics = check {|Box.new()
Box.new(1, 2)
Box.new(x: 1)|} in
        Alcotest.(check int)
          "three E4009s" 3
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4009")
                diagnostics)));
  ]

let array_builder_tests =
  [
    tc "the builder's spelling resolves bare and parameterized" (fun () ->
        let diagnostics =
          check
            {|def grow(b ArrayBuilder[String]) Int64 {
  return b.length()
}

def bare(b ArrayBuilder) Int64 {
  return b.length()
}

const kids = ArrayBuilder.new()
kids.push("a")
println(kids.to_array())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "ArrayBuilder takes exactly one argument" (fun () ->
        let diagnostics =
          check "def f(b ArrayBuilder[String, Int64]) Int64 {\n  return 0\n}"
        in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005"));
    tc "ArrayBuilder.new takes no arguments" (fun () ->
        let diagnostics = check "const b = ArrayBuilder.new(1)" in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "the first push pins the const builder's element type" (fun () ->
        let diagnostics =
          check {|const kids = ArrayBuilder.new()
kids.push("a")
kids.push(1)|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a var builder is not pinned, so its pushes stay unchecked" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|var kids = ArrayBuilder.new()
kids.push("a")
kids.push(1)|})));
    tc "a push not in statement position does not pin" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
println(kids.push("a"))
kids.push(1)|}
        in
        Alcotest.(check int)
          "count" 0
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4004")
                diagnostics)));
    tc "push answers the builder, so chained pushes share one pin" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
kids.push("a").push("b")
kids.push(1)|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a push inside an `if` body pins the outer binding" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
if 1 < 2 {
  kids.push("a")
}
kids.push(1)|}
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:5:1" (span_of diagnostics));
    tc
      "two branches of an `if` pushing different types is one error at the `if`"
      (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
if 1 < 2 {
  kids.push("a")
} else {
  kids.push(1)
}
kids.push("b")|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string) "span" "test.emo:2:1" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "the branches of this `if` pin `kids` to two types: \
           ArrayBuilder[String] in one, ArrayBuilder[Int64] in the other"
          (message_of diagnostics "E4004"));
    tc
      "a branch ending in `break` or `continue` through a nested `if` is not \
       joined" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
var i = 0
while i < 3 {
  if i < 2 {
    kids.push("x")
    if i < 1 {
      break
    } else {
      continue
    }
  } else {
    kids.push(1)
  }
  i = i + 1
}
println(kids.length())|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "get answers the element and to_array answers the array" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
kids.push("a")
println(kids.get(0) + "!")
const xs = kids.to_array()
println(xs[0])|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "get's index is an Int64" (fun () ->
        let diagnostics =
          check {|const kids = ArrayBuilder.new()
kids.push("a")
kids.get("0")|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "the element type crosses through push's argument" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
kids.push(1)
const n = kids.to_array()
println(n[0] + 1)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a pinned builder refuses an element the array could not hold" (fun () ->
        let diagnostics =
          check
            {|const kids = ArrayBuilder.new()
kids.push("a")
const xs = kids.to_array()
println(xs[0] + 1)|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an unknown method on a builder is refused" (fun () ->
        let diagnostics =
          check {|const kids = ArrayBuilder.new()
kids.nope()|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
  ]

let atomic_tests =
  [
    tc "the atomic surface checks clean across both payloads" (fun () ->
        let diagnostics =
          check
            {|const served = Atomic.new(0)
served.store(served.load() + 1)
const prior = served.exchange(7)
const swapped = served.compare_exchange(7, 0)
served.fetch_add(2)
served.fetch_sub(1)
served.fetch_and(12)
served.fetch_or(3)
served.fetch_xor(1)

const flag = Atomic.new(false)
flag.store(flag.load())
flag.exchange(true)
flag.compare_exchange(true, false)
flag.fetch_and(true)
flag.fetch_or(false)
flag.fetch_xor(true)

fence()
println(served.load() + swapped[1])|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "compare_exchange answers the (Bool, previous) pair" (fun () ->
        let diagnostics =
          check
            {|const served = Atomic.new(0)
const swapped = served.compare_exchange(0, 1)
if swapped[0] {
  println("swapped")
}
println(swapped[1] + 1)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "the bare Atomic spelling takes either payload" (fun () ->
        let diagnostics =
          check
            {|def takes_any(c Atomic) Int64 {
  return 0
}

const served = Atomic.new(0)
const flag = Atomic.new(false)
takes_any(served)
takes_any(flag)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "the payload scope covers Int64 and Bool only, by name" (fun () ->
        let diagnostics =
          check
            {|def s(c Atomic[String]) Int64 {
  return 0
}

def f(c Atomic[Float64]) Int64 {
  return 0
}

def g(c Atomic[Box[Int64]]) Int64 {
  return 0
}

def h(c Atomic[Atomic[Int64]]) Int64 {
  return 0
}|}
        in
        Alcotest.(check int)
          "four E4027s" 4
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4027")
                diagnostics)));
    tc "Atomic.new refuses a non-scalar payload by name" (fun () ->
        let diagnostics = check {|const c = Atomic.new("text")|} in
        Alcotest.(check bool) "E4027" true (has_code diagnostics "E4027"));
    tc "Atomic.new arity and named arguments are checked" (fun () ->
        let diagnostics =
          check {|Atomic.new()
Atomic.new(1, 2)
Atomic.new(x: 1)|}
        in
        Alcotest.(check int)
          "three E4009s" 3
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4009")
                diagnostics)));
    tc "the arithmetic fetch family refuses on a Bool cell" (fun () ->
        let diagnostics =
          check
            {|const flag = Atomic.new(false)
flag.fetch_add(1)
flag.fetch_sub(1)|}
        in
        Alcotest.(check int)
          "two E4004s" 2
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4004")
                diagnostics)));
    tc "store, exchange, and compare_exchange check against the payload"
      (fun () ->
        let diagnostics =
          check
            {|const served = Atomic.new(0)
served.store("text")
served.exchange("text")
served.compare_exchange(0, "text")|}
        in
        Alcotest.(check int)
          "three E4004s" 3
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4004")
                diagnostics)));
    tc "an unknown method on an atomic is refused" (fun () ->
        let diagnostics =
          check {|const served = Atomic.new(0)
served.nope()|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "fence takes no arguments" (fun () ->
        let diagnostics = check {|fence(1)|} in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
  ]

(* The raw-memory lanes (docs/raw-memory.md): the default check target
   is `c`, so every reference refuses E4028; the riscv64 target admits
   the four and still checks payloads and arities. *)
let raw_memory_tests =
  let check_on target source =
    match Emo_parser.parse_program ~file:"test.emo" ~source with
    | items ->
        let diagnostics, _, _, _ =
          Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
        in
        diagnostics
    | exception Emo_parser.Error d ->
        Alcotest.fail ("parse failed: " ^ d.Diagnostic.message)
  in
  [
    tc "a hosted target refuses every lane by name" (fun () ->
        let diagnostics =
          check
            {|
const page = 0x87000000
println(peek8(page))
poke8(page, 12B)
println(peek64(page))
poke64(page, 0)|}
        in
        Alcotest.(check int)
          "four E4028s" 4
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4028")
                diagnostics)));
    tc "riscv64 admits the lanes and checks their payloads" (fun () ->
        let clean =
          check_on "riscv64"
            {|
const page = 0x87000000
println(peek8(page))
poke8(page, 12B)
println(peek64(page))
poke64(page, 0)|}
        in
        Alcotest.(check int) "clean on riscv64" 0 (List.length clean);
        let diagnostics =
          check_on "riscv64" {|
peek8("text")
poke8(0)
poke8(0, 12)
peek64()|}
        in
        Alcotest.(check int) "four refusals" 4 (List.length diagnostics));
    tc "sfence: the address-translation fence is a raw lane" (fun () ->
        let diagnostics = check {|println(sfence())|} in
        Alcotest.(check int)
          "one E4028 on the hosted default" 1
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4028")
                diagnostics));
        let clean = check_on "riscv64" {|sfence()|} in
        Alcotest.(check int) "clean on riscv64" 0 (List.length clean);
        let diagnostics = check_on "riscv64" {|sfence(1)|} in
        Alcotest.(check int) "the arity refused" 1 (List.length diagnostics));
  ]

(* The GC heap's doors (docs/gc-heap.md): the interpreter run and the
   `c` target admit them and type them; every other target — build
   targets alike — refuses by name at the identifier, E4032; the metal
   (riscv64) joined the interpreter and `c` at step 91. *)
let gc_heap_tests =
  let check_on target source =
    match Emo_parser.parse_program ~file:"test.emo" ~source with
    | items ->
        let diagnostics, _, _, _ =
          Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
        in
        diagnostics
    | exception Emo_parser.Error d ->
        Alcotest.fail ("parse failed: " ^ d.Diagnostic.message)
  in
  let every_door =
    {|
heap_new(1024)
heap_store(0, 5)
const w = heap_load(0)
const h = heap_carve(10, 2, 1)
struct_set(h, 1, 6)
const v = struct_get(h, 1)
const a = heap_carve(20, 3, 2)
array_set(a, 1, 7)
const n = array_len(a)
const k = block_kind(h)
const s = block_size(a)
const r = ref_new(w)
ref_write(r, 5)
const rv = ref_read(r)
heap_release(h)
const slid = heap_slide([a, 20])
const fb = heap_float_bits(1.5)
const bf = heap_bits_float(fb)
const fa = heap_carve(30, 2, 3)
float_array_set(fa, 1, fb)
const fv = float_array_get(fa, 1)
const roots = ref_roots()
const blocks = heap_blocks()
const total = heap_words()
println(v + n + k + s + rv + total + roots.length() + blocks.length())|}
  in
  [
    tc "the hosted default (c) admits every door" (fun () ->
        let diagnostics = check every_door in
        Alcotest.(check int)
          "clean on the hosted default" 0 (List.length diagnostics));
    tc "the metal admits every door" (fun () ->
        let diagnostics = check_on "riscv64" every_door in
        Alcotest.(check int) "clean on riscv64" 0 (List.length diagnostics));
    tc "every other build target refuses" (fun () ->
        List.iter
          (fun target ->
            let diagnostics = check_on target {|const h = heap_new(2)|} in
            Alcotest.(check bool)
              ("E4032 on " ^ target) true
              (List.exists
                 (fun d -> d.Diagnostic.code = Some "E4032")
                 diagnostics))
          [ "wasm" ]);
    tc "the interpreter admits the doors and types them" (fun () ->
        let clean = check_on "interpreter" every_door in
        Alcotest.(check int) "clean on the interpreter" 0 (List.length clean));
    tc "the interpreter still refuses payload and arity mistakes" (fun () ->
        let diagnostics =
          check_on "interpreter"
            {|
heap_new("text")
heap_load()
heap_store(0)
heap_carve(0, 1)
heap_bits_float(0.5)
heap_slide(0)
ref_read(0)
ref_write(0, 1)
ref_new()|}
        in
        Alcotest.(check int) "nine refusals" 9 (List.length diagnostics));
  ]

let cross_module_tests =
  [
    tc "a dotted arrow parameter type must exist in its module" (fun () ->
        let check_ws lib_src ws_src =
          let u_lib =
            ([ "lib" ], Emo_parser.parse_program ~file:"lib.emo" ~source:lib_src)
          in
          let u_ws =
            ([ "ws" ], Emo_parser.parse_program ~file:"ws.emo" ~source:ws_src)
          in
          let program, _ =
            Emo_check.preregister_types ~packages:[] ~package_deps:[]
              ~aliases:[] ~units:[ u_lib; u_ws ]
          in
          Emo_check.check_module ~modules:[ [ "lib" ]; [ "ws" ] ]
            ~current:[ "ws" ] ~program (snd u_ws)
        in
        let lib_int = "enum Num { one }\ndef helper() Int64 { return 1 }\n" in
        let bad_diags, bad_refs, _ =
          check_ws lib_int
            "struct Boxer {\n\
            \  def f() Int64 {\n\
            \    return [1].map() -> (item lib.Coin) { return 1 }.length()\n\
            \  }\n\
             }"
        in
        if not (has_code bad_diags "E4005") then
          Alcotest.fail ("expected E4005, got: " ^ codes_dump bad_diags);
        Alcotest.(check string)
          "names bad type" "unknown type `lib.Coin`"
          (message_of bad_diags "E4005");
        Alcotest.(check int)
          "no phantom dependency edge" 0
          (List.length (List.filter (fun r -> r = [ "lib" ]) bad_refs));
        let bare_diags, _, _ =
          check_ws lib_int
            "struct Boxer {\n\
            \  def f() Int64 {\n\
            \    return [1].map() -> (item ExternalCb) { return 1 }.length()\n\
            \  }\n\
             }"
        in
        Alcotest.(check int)
          "bare external callback type stays lenient" 0 (List.length bare_diags);
        let good_diags, good_refs, _ =
          check_ws lib_int
            "struct Boxer {\n\
            \  def f() Int64 {\n\
            \    return [lib.Num.one].map() -> (item lib.Num) { return 1 \
             }.length()\n\
            \  }\n\
             }"
        in
        if good_diags <> [] then
          Alcotest.fail
            ("expected clean qualified arrow type, got: "
           ^ codes_dump good_diags);
        Alcotest.(check bool)
          "real type reference records module edge" true
          (List.exists (fun r -> r = [ "lib" ]) good_refs));
    tc "a type declaration names another module's type" (fun () ->
        let diagnostics =
          check_program
            [
              ( "ui",
                {|interface VNode {
  def kind() String
}

struct VControl {
  def init() {
    self.kind = "control"
  }

  def kind() String {
    return self.kind
  }
}

def make() VNode {
  return VControl.new()
}
|}
              );
              ( "app",
                {|def view() ui.VNode {
  return ui.make()
}

const v = view()
println(v.kind())|}
              );
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a parameter carries another module's struct" (fun () ->
        let diagnostics =
          check_program
            [
              ( "shapes",
                {|struct Crate {
  def init() {
    self.w = 1
  }

  def area() Int64 {
    return self.w
  }
}
|}
              );
              ( "use",
                {|def show(c shapes.Crate) Int64 {
  return c.area()
}

println(show(shapes.Crate.new()))|}
              );
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "the same type name in two modules coexists, each module's own"
      (fun () ->
        let diagnostics =
          check_program
            [
              ( "a",
                {|struct Widget {
  def init() {
    self.w = 1
  }

  def weight() Int64 {
    return self.w
  }
}

def make() Widget {
  return Widget.new()
}

println(make().weight())|}
              );
              ( "b",
                {|struct Widget {
  def init() {
    self.w = 2
  }

  def weight() Int64 {
    return self.w
  }
}

def make() Widget {
  return Widget.new()
}

println(make().weight())|}
              );
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "two modules' same-named types are told apart by their paths" (fun () ->
        let diagnostics =
          check_program
            [
              ("a", {|struct Widget {
  def init() {
    self.w = 1
  }
}|});
              ("b", {|struct Widget {
  def init() {
    self.w = 2
  }
}|});
              ( "main",
                {|def f(x a.Widget) Int64 {
  return 1
}

def g(y b.Widget) Int64 {
  return 2
}

def tag_a(x a.Widget) Int64 {
  if x.is(a.Widget) {
    return 1
  }
  return 0
}

def tag_b(y b.Widget) Int64 {
  if y.is(b.Widget) {
    return 2
  }
  return 0
}|}
              );
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a same-name declaration inside one module stays its own" (fun () ->
        let diagnostics =
          check_program
            [
              ( "solo",
                {|struct Widget {
  def init() {
    self.w = 1
  }
}

const w = Widget.new()
println(w)|}
              );
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a module const alias resolves in type references too" (fun () ->
        let set_src =
          {|class Set[T] {
  def init(v T) {
    self.v = v
  }

  def get() T {
    return self.v
  }
}
|}
        in
        let u_set =
          ( [ "src"; "set" ],
            Emo_parser.parse_program ~file:"src/set.emo" ~source:set_src )
        in
        let main_src =
          {|const st = src.set
const s st.Set[Int64] = st.Set.new(1)
def use_set(h st.Set[Int64]) Int64 {
  return h.get()
}
def total() Int64 {
  return use_set(s) + s.get()
}
|}
        in
        let u_main =
          ( [ "main" ],
            Emo_parser.parse_program ~file:"main.emo" ~source:main_src )
        in
        let modules = [ [ "src"; "set" ]; [ "main" ]; [ "other" ] ] in
        let program, _ =
          Emo_check.preregister_types ~packages:[] ~package_deps:[] ~aliases:[]
            ~units:[ u_set; u_main ]
        in
        let diags, _, _ =
          Emo_check.check_module ~modules ~current:[ "main" ] ~program
            (snd u_main)
        in
        if List.length diags > 0 then
          Alcotest.fail ("alias type refs: " ^ codes_dump diags);
        let u_other =
          ( [ "other" ],
            Emo_parser.parse_program ~file:"other.emo"
              ~source:"def f(h st.Set[Int64]) Int64 { return h.get() }\n" )
        in
        let program2, _ =
          Emo_check.preregister_types ~packages:[] ~package_deps:[] ~aliases:[]
            ~units:[ u_set; u_main; u_other ]
        in
        let other_diags, _, _ =
          Emo_check.check_module ~modules ~current:[ "other" ] ~program:program2
            (snd u_other)
        in
        Alcotest.(check bool)
          "alias is module-local" true
          (has_code other_diags "E4005"));
    tc "a module-qualified type value cannot be const-aliased" (fun () ->
        let set_src =
          {|class Set[T] {
  def init(v T) {
    self.v = v
  }
}
|}
        in
        let u_set =
          ( [ "src"; "set" ],
            Emo_parser.parse_program ~file:"src/set.emo" ~source:set_src )
        in
        let u_main =
          ( [ "main" ],
            Emo_parser.parse_program ~file:"main.emo"
              ~source:"const st = src.set.Set\n" )
        in
        let program, _ =
          Emo_check.preregister_types ~packages:[] ~package_deps:[] ~aliases:[]
            ~units:[ u_set; u_main ]
        in
        let diags, _, _ =
          Emo_check.check_module
            ~modules:[ [ "src"; "set" ]; [ "main" ] ]
            ~current:[ "main" ] ~program (snd u_main)
        in
        Alcotest.(check string)
          "E4004 message"
          "a `const` binding cannot alias a struct or class type \
           (`src.set.Set` is a type, not a value)"
          (message_of diags "E4004");
        let hint_ok =
          List.exists
            (fun (d : Diagnostic.t) ->
              match d.hint with
              | Some h ->
                  contains_substring h "src.set"
                  && contains_substring h "<alias>.Set"
              | None -> false)
            diags
        in
        Alcotest.(check bool) "module alias hint" true hint_ok);
  ]

(* The program's value signatures beside the type tables (CHECK.md,
   cross-module signatures): every module's defs and consts pre-register
   with their types, so a qualified `lib.f(x)` call checks its arguments
   and `lib.answer` reads as more than Unknown — the same rule the
   runtime's module loader enforces by raising. *)
let member_signature_tests =
  let lib =
    {|def make() Int64 {
  return 42
}

def greet(name String) String {
  return "hi ${name}"
}

const answer = 7
var counter = 0

const twice = -> (x Int64) {
  return x * 2
}

emo Math {
  def double(n Int64) Int64 {
    return n * 2
  }

  const tau = 6
}
|}
  in
  [
    tc "a qualified call checks against the def's signature" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(lib.greet(\"yo\"))") ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a qualified call's argument type is the def's" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(lib.greet(42))") ]
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a qualified call's arity is the def's" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(lib.make(1))") ]
        in
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "the return type flows to the caller" (fun () ->
        let diagnostics =
          check_program
            [ ("lib", lib); ("app", "const x = lib.make()\nprintln(x.nope())") ]
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a const read carries its type" (fun () ->
        let diagnostics =
          check_program
            [ ("lib", lib); ("app", "const a = lib.answer\nprintln(a.nope())") ]
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a qualified call of a non-callable const is refused" (fun () ->
        List.iter
          (fun source ->
            let diagnostics = check_program [ ("lib", lib); ("app", source) ] in
            Alcotest.(check int) "count" 1 (List.length diagnostics);
            Alcotest.(check string)
              "message" "Int64 is not callable"
              (message_of diagnostics "E4009"))
          [ "println(lib.answer())"; "println(lib.counter())" ]);
    tc "a qualified call of a callable const checks its signature" (fun () ->
        let ok =
          check_program [ ("lib", lib); ("app", "println(lib.twice(21))") ]
        in
        if List.length ok > 0 then Alcotest.fail ("codes: " ^ codes_dump ok);
        let bad_arg =
          check_program [ ("lib", lib); ("app", "println(lib.twice(\"x\"))") ]
        in
        Alcotest.(check bool) "E4004" true (has_code bad_arg "E4004");
        let bad_arity =
          check_program [ ("lib", lib); ("app", "println(lib.twice())") ]
        in
        Alcotest.(check bool) "E4009" true (has_code bad_arity "E4009"));
    tc "a qualified call of a group const is refused" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(Math.tau())") ]
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "message" "Int64 is not callable"
          (message_of diagnostics "E4009"));
    tc "a bare def reference is the closure value" (fun () ->
        let diagnostics =
          check_program
            [ ("lib", lib); ("app", "const f = lib.make\nprintln(f + 1)") ]
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an unknown module member is refused statically" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(lib.missing)") ]
        in
        Alcotest.(check bool) "E5004" true (has_code diagnostics "E5004"));
    tc "another module's group checks its members" (fun () ->
        let diagnostics =
          check_program
            [
              ("lib", lib);
              ("app", "println(Math.tau)\nprintln(Math.double(21))");
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "another module's group member checks its argument" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(Math.double(\"x\"))") ]
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a group member miss is the group's E4001" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "println(Math.side())") ]
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a capitalized name resolving nowhere is not defined" (fun () ->
        let diagnostics =
          check_program [ ("lib", lib); ("app", "const r = Nope") ]
        in
        Alcotest.(check bool) "E4003" true (has_code diagnostics "E4003"));
    tc "a local shadows a module of the same name" (fun () ->
        let diagnostics =
          check_program
            [
              ("list", {|def length() Int64 {
  return 0
}
|});
              ("app", {|const list = [1, 2]
println(list.length())|});
            ]
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "the value-carrying builtins stay legal as names" (fun () ->
        let diagnostics =
          check
            {|println(List.new([1, 2]).length())
println(Map.new(("a", 1)).get("a"))
println(Bytes.new(4).length())
println(Byte.from_int64(200))
println(Float64.from_bits(4614256656552045848))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
  ]

(* T39.1 — a struct declares no field types; the type `init` first
   assigns is the field's type, so `self.width` inside a method and
   `r.style.color` from outside both read as more than Unknown. A read
   is asserted the way the signature tests assert a type: a member the
   type does not have reports E4001, where Unknown stays silent. *)
let field_type_tests =
  let shapes =
    {|struct Style {
  def init(color (Int64, Int64, Int64), width Float64) {
    self.color = color
    self.width = width
  }
}

struct Rect {
  def init(w Float64, style Style) {
    self.w = w
    self.style = style
  }

  def stroke() Float64 {
    return (self.w + self.style.width * 2.0) * 2.0
  }

  def color_sum() Int64 {
    return self.style.color[0] + self.style.color[1]
  }
}

const r = Rect.new(w: 4.0, style: Style.new(color: (1, 2, 3), width: 0.5))
println(r.stroke())
println(r.color_sum())
|}
  in
  let with_tail tail = check (shapes ^ "\n" ^ tail) in
  [
    tc "the field shapes check clean" (fun () ->
        Alcotest.(check int) "count" 0 (List.length (check shapes)));
    tc "a method's self.field carries the init type" (fun () ->
        let diagnostics =
          check
            {|struct Probe {
  def init() {
    self.n = 0
  }

  def bad() Int64 {
    return self.n.nope()
  }
}
|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a field read from outside the struct carries its type" (fun () ->
        Alcotest.(check bool)
          "E4001" true
          (has_code (with_tail "println(r.w.nope())") "E4001"));
    tc "a field of a field carries the inner field's type" (fun () ->
        Alcotest.(check bool)
          "E4001" true
          (has_code (with_tail "println(r.style.width.nope())") "E4001"));
    tc "a struct-typed field reads as its struct" (fun () ->
        Alcotest.(check bool)
          "E4001" true
          (has_code (with_tail "println(r.style.nope())") "E4001"));
    tc "a tuple-typed field reads as its tuple" (fun () ->
        Alcotest.(check bool)
          "E4001" true
          (has_code (with_tail "println(r.style.color.nope())") "E4001"));
    tc "another module's struct fields type the same way" (fun () ->
        let diagnostics =
          check_program
            [
              ( "lib",
                {|struct Point {
  def init(x Float64, y Float64) {
    self.x = x
    self.y = y
  }
}

def make(x Float64, y Float64) Point {
  return Point.new(x: x, y: y)
}
|}
              );
              ("app", {|const p = lib.make(1.0, 2.0)
println(p.x.nope())|});
            ]
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a later assignment must store the first assignment's type" (fun () ->
        let diagnostics =
          check
            {|struct Bad {
  def init() {
    self.x = 1.0
    self.x = "s"
  }
}
|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a native field stores its own type, not a widened one" (fun () ->
        let diagnostics =
          check
            {|struct Bad {
  def init(flag Bool) {
    if flag {
      self.x = 1.0
    } else {
      self.x = 1
    }
  }
}
|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a dynamic field takes a conforming value" (fun () ->
        let diagnostics =
          check
            {|struct Good {
  def init(label String, other String) {
    self.label = label
    self.label = other
  }
}
|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
  ]

(* The callback contract (CHECK.md, 2026-10-11): a foreign parameter may
   name a single-method interface on the c target — its method stays in
   the marshaling tier with Void added to the return — while every
   other target refuses the parameter and the surface rules stay as
   before. *)
let callback_tests =
  [
    tc "a single-method interface is a valid foreign parameter on c" (fun () ->
        let diagnostics =
          check
            {|
interface Greeter {
  def greet(name String, n Int64) String
}

foreign def run_greet(g Greeter, times Int64) Void = "run_greet"
|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a multi-method interface is refused as a callback" (fun () ->
        let diagnostics =
          check
            {|
interface Two {
  def a() Int64
  def b() Int64
}

foreign def run(t Two) Void = "run"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true;
        Alcotest.(check bool)
          "names the one-method rule"
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message
                 "must declare exactly one method")
             diagnostics)
          true);
    tc "a callback method parameter outside the marshaling tier is refused"
      (fun () ->
        let diagnostics =
          check
            {|
interface Bad {
  def go(xs Array[Int64]) Int64
}

foreign def run(b Bad) Void = "run"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a callback method return outside the tier is refused" (fun () ->
        let diagnostics =
          check
            {|
interface Bad {
  def go(n Int64) Array[Int64]
}

foreign def run(b Bad) Void = "run"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a foreign return of interface type is still refused" (fun () ->
        let diagnostics =
          check
            {|
interface Greeter {
  def greet() String
}

foreign def make() Greeter = "make"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a struct-typed foreign parameter stays refused" (fun () ->
        let diagnostics =
          check
            {|
struct Thing {
  def go() Int64 {
    return 1
  }
}

foreign def run(t Thing) Void = "run"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a non-c target refuses the interface parameter" (fun () ->
        match
          Emo_parser.parse_program ~file:"test.emo"
            ~source:
              {|
interface Greeter {
  def greet() String
}

foreign def run(g Greeter) Void = "run"
|}
        with
        | items ->
            let diagnostics, _, _, _ =
              Emo_check.check_module_typed ~modules:[] ~current:[]
                ~target:"wasm" items
            in
            Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true
        | exception Emo_parser.Error d ->
            Alcotest.fail ("parse failed: " ^ d.Diagnostic.message));
  ]

(* The byte view (CHECK.md, 2026-11-12, emo-db D10): a Bytes crosses a
   `foreign def` parameter on the c target as a borrowed {data, len}
   view; a Bytes return stays refused (reads take an out-parameter),
   and every other target keeps the marshaling tier. *)
let bytes_ffi_tests =
  [
    tc "Bytes is a valid foreign parameter on c" (fun () ->
        let diagnostics =
          check
            {|foreign def put(key Bytes, value Bytes) Void = "put"
foreign def fill(out Bytes) Int64 = "fill"|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a Bytes foreign return names the out-parameter answer" (fun () ->
        let diagnostics = check {|foreign def get(key Bytes) Bytes = "get"|} in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true;
        Alcotest.(check bool)
          "names the out-parameter"
          (List.exists
             (fun d -> contains_substring d.Diagnostic.message "out-parameter")
             diagnostics)
          true);
    tc "a non-c target refuses the Bytes parameter" (fun () ->
        match
          Emo_parser.parse_program ~file:"test.emo"
            ~source:{|foreign def put(key Bytes) Void = "put"|}
        with
        | items ->
            let diagnostics, _, _, _ =
              Emo_check.check_module_typed ~modules:[] ~current:[]
                ~target:"wasm" items
            in
            Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true
        | exception Emo_parser.Error d ->
            Alcotest.fail ("parse failed: " ^ d.Diagnostic.message));
    tc "a Bytes field stays out of the struct shape tier" (fun () ->
        let diagnostics =
          check
            {|struct Carrier {
  def init(b Bytes) {
    self.b = b
  }
}

foreign def use(c Carrier) Void = "use"|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
  ]

(* The loop surface (CHECK.md, 2026-10-06): the header `var` scopes to the
   header and body, `break`/`continue` bind to the nearest enclosing loop
   and refuse outside one, and a loop never counts as a return point. *)
let loop_tests =
  [
    tc "a clean for loop checks" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|
def probe(n Int64) Int64 {
  for var i = 0; i < n; i = i + 1 {
    println(i)
  }
  return 0
}|})));
    tc "a clean while loop checks" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|
def probe(n Int64) Int64 {
  var i = 0
  while i < n {
    i = i + 1
  }
  return 0
}|})));
    tc "the header var ends with the loop" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  for var i = 0; i < n; i = i + 1 {
    println(i)
  }
  return i
}|}
        in
        Alcotest.(check bool) "E4003" true (has_code diagnostics "E4003"));
    tc "foreach binds the element read-only" (fun () ->
        let diagnostics =
          check
            {|
def probe() Int64 {
  :foreach x in [1, 2] {
    x = 3
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4007" true (has_code diagnostics "E4007"));
    tc "foreach refuses a tuple" (fun () ->
        let diagnostics =
          check {|const p = (1, "a")
:foreach x in p {
  println(x)
}|}
        in
        Alcotest.(check int) "single error" 1 (List.length diagnostics);
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check bool)
          "names foreach and tuple" true
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message
                 "`:foreach` expects an Array, got (Int64, String)")
             diagnostics));
    tc "foreach with discard refuses a tuple and other non-Arrays" (fun () ->
        let tuple_diags =
          check {|:foreach _ in (1, "a") {
  println("tick")
}|}
        in
        Alcotest.(check int) "tuple single error" 1 (List.length tuple_diags);
        Alcotest.(check bool) "tuple E4004" true (has_code tuple_diags "E4004");
        let str_diags = check {|:foreach _ in "abc" {
  println("tick")
}|} in
        Alcotest.(check int) "string single error" 1 (List.length str_diags);
        Alcotest.(check bool) "string E4004" true (has_code str_diags "E4004"));
    tc "foreach keeps the element type of a typed Array" (fun () ->
        Alcotest.(check int)
          "valid" 0
          (List.length (check {|:foreach x in [1, 2] {
  println(x + 1)
}|}));
        let mismatch = check {|:foreach x in [1, 2] {
  println(x + "a")
}|} in
        Alcotest.(check bool) "E4004" true (has_code mismatch "E4004"));
    tc "break and continue refuse outside a loop" (fun () ->
        let diagnostics = check {|
def probe() Int64 {
  break
  continue
}|} in
        Alcotest.(check bool) "E4022" true (has_code diagnostics "E4022"));
    tc "break and continue bind to the nearest loop" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|
def probe(n Int64) Int64 {
  var i = 0
  while i < n {
    for var j = 0; j < n; j = j + 1 {
      break
    }
    continue
  }
  return 0
}|})));
    tc "break cannot cross an arrow block" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  var i = 0
  while i < n {
    const g = -> () {
      break
    }
    g()
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4022" true (has_code diagnostics "E4022"));
    tc "capturing the header var is the var-escape error" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  for var i = 0; i < n; i = i + 1 {
    const g = -> () {
      return i
    }
    println(g())
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4012" true (has_code diagnostics "E4012"));
    tc "a loop does not satisfy a declared return" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  while n > 0 {
    n = n - 1
    return 0
  }
}|}
        in
        Alcotest.(check bool) "E4017" true (has_code diagnostics "E4017"));
    tc "loop conditions must be Bool" (fun () ->
        let diagnostics =
          check
            {|
def probe() Int64 {
  var i = 0
  while i {
    i = 1
  }
  for var j = 0; j; j = j + 1 {
    println(j)
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "the post clause may not retype the header var" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  for var i = 0; i < n; i = "many" {
    println(i)
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "the body scope ends before the post clause" (fun () ->
        let diagnostics =
          check
            {|
def probe(n Int64) Int64 {
  for var i = 0; i < n; i = j {
    var j = 1
  }
  return 0
}|}
        in
        Alcotest.(check bool) "E4003" true (has_code diagnostics "E4003"));
  ]

(* The struct shapes (CHECK.md, 2026-10-11): a tuple or a carrier struct
   crosses the C ABI as a struct by value — the element types (or the
   struct's init-assigned fields) are the layout, recursion through
   nested tuples is the nesting, and a compound return is always a
   tuple. *)
let shape_tests =
  [
    tc "a tuple shape is a valid foreign parameter and return on c" (fun () ->
        let diagnostics =
          check
            {|
foreign def stretch(r (Float64, Float64), by Float64) (Float64, Float64) = "stretch"
|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a carrier struct is a valid foreign parameter on c" (fun () ->
        let diagnostics =
          check
            {|
struct Point {
  def init(x Float64, y Float64) {
    self.x = x
    self.y = y
  }
}

foreign def dist(p Point) Float64 = "dist"
|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a nested tuple shape nests the struct" (fun () ->
        let diagnostics =
          check
            {|
foreign def stretch(r ((Float64, Int64), Bool)) Float64 = "stretch"
|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "a shape field outside the tier is refused" (fun () ->
        let diagnostics =
          check
            {|
foreign def stretch(r (Float64, Array[Int64])) Float64 = "stretch"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a struct-typed foreign return is refused — name the tuple" (fun () ->
        let diagnostics =
          check
            {|
struct Point {
  def init(x Float64, y Float64) {
    self.x = x
    self.y = y
  }
}

foreign def make() Point = "make"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true;
        Alcotest.(check bool)
          "names the tuple rule"
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message "crosses as a tuple type")
             diagnostics)
          true);
    tc "a carrier struct whose fields diverge from init is refused" (fun () ->
        let diagnostics =
          check
            {|
struct Bad {
  def init(x Float64, y Float64) {
    self.x = x
  }
}

foreign def dist(p Bad) Float64 = "dist"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a stateless struct cannot carry a struct" (fun () ->
        let diagnostics =
          check
            {|
struct Empty {
  def ping() Int64 {
    return 1
  }
}

foreign def dist(p Empty) Float64 = "dist"
|}
        in
        Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true);
    tc "a non-c target refuses the tuple shape" (fun () ->
        match
          Emo_parser.parse_program ~file:"test.emo"
            ~source:
              {|
foreign def stretch(r (Float64, Float64)) Float64 = "stretch"
|}
        with
        | items ->
            let diagnostics, _, _, _ =
              Emo_check.check_module_typed ~modules:[] ~current:[]
                ~target:"wasm" items
            in
            Alcotest.(check bool) "E4200" (has_code diagnostics "E4200") true
        | exception Emo_parser.Error d ->
            Alcotest.fail ("parse failed: " ^ d.Diagnostic.message));
  ]

(* The built-in `R` enum (M10): the ok/error pair every program sees,
   no import needed, matched in `case` — and a name no declaration may
   take, beside the shipped `Exception` struct. *)
let r_enum_tests =
  [
    tc "the built-in R constructs and matches like any enum" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|def pick(t (R, String)) String {
  case t {
    (R.ok, n) then { return "ok ${n}" }
    (R.error, why) then { return "error ${why}" }
  }
}

println(pick((R.ok, "7")))
println(pick((R.error, "boom")))|})));
    tc "a bare R scrutinee matches member patterns exhaustively" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|def show(x R) String {
  case x {
    R.ok then { return "yes" }
    R.error then { return "no" }
  }
}

println(show(R.ok))|})));
    tc "R's member table answers the member and coverage checks" (fun () ->
        let diagnostics = check "println(R.wrong)" in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        let diagnostics =
          check
            {|
def pick(t (R, String)) String {
  case t {
    (R.ok, n) then { return "ok ${n}" }
  }
}
|}
        in
        Alcotest.(check bool) "E4014" true (has_code diagnostics "E4014"));
    tc "declaring R or Exception is refused" (fun () ->
        let diagnostics = check "enum R { ok, error }" in
        Alcotest.(check bool) "enum R" true (has_code diagnostics "E4023");
        let first = List.hd diagnostics in
        if
          not
            (contains_substring first.Diagnostic.message
               "the enum name `R` is reserved for the built-in `R` enum")
        then Alcotest.fail ("unexpected message: " ^ first.Diagnostic.message);
        let diagnostics = check "struct R {\n  def init() {\n  }\n}" in
        Alcotest.(check bool) "struct R" true (has_code diagnostics "E4023");
        let diagnostics = check "interface R {\n  def ok() String\n}\n" in
        Alcotest.(check bool) "interface R" true (has_code diagnostics "E4023");
        let diagnostics =
          check "emo R {\n  def ok() String {\n    return \"x\"\n  }\n}"
        in
        Alcotest.(check bool) "group R" true (has_code diagnostics "E4023");
        let diagnostics = check "struct Exception {\n  def init() {\n  }\n}" in
        Alcotest.(check bool)
          "struct Exception" true
          (has_code diagnostics "E4023");
        let diagnostics = check "enum Exception { boom }" in
        Alcotest.(check bool)
          "enum Exception" true
          (has_code diagnostics "E4023"));
    tc "the refusal rides the program-wide name set too" (fun () ->
        let diagnostics =
          check_program [ ("a", {|struct R {
  def init() {
  }
}
|}) ]
        in
        Alcotest.(check bool) "E4023" true (has_code diagnostics "E4023"));
  ]

(* ---- Built-in function names ----
   `println`, `printf`, and the rest of the built-in functions answer bare
   calls in every program, so no def of a program takes one of their names
   — nor a const or a var, which could hold a function just as well. The
   memory doors — the raw-memory and GC-heap families, bound on some
   targets alone — hold their names the same way, on every target. The
   refusal is E4023, the reserved-name code, at the declaration. *)
let builtin_function_tests =
  [
    tc "a def takes none of the built-in functions' names" (fun () ->
        List.iter
          (fun name ->
            let diagnostics = check (Printf.sprintf "def %s() {}" name) in
            Alcotest.(check (list string))
              name [ "E4023" ] (codes_of diagnostics);
            Alcotest.(check string) name "test.emo:1:1" (span_of diagnostics))
          [
            "println";
            "printf";
            "self_pid";
            "halt";
            "fence";
            "expect_equal";
            "expect_true";
            "expect_false";
            "expect_fail";
          ];
        Alcotest.(check string)
          "message"
          "the def name `println` is reserved for the built-in `println` \
           function; rename the def"
          (message_of (check "def println() {}") "E4023"));
    tc "every place a def is written refuses the name" (fun () ->
        let refused what source span message =
          let diagnostics = check source in
          Alcotest.(check (list string))
            (what ^ " code") [ "E4023" ] (codes_of diagnostics);
          Alcotest.(check string) (what ^ " span") span (span_of diagnostics);
          Alcotest.(check string)
            (what ^ " message") message
            (message_of diagnostics "E4023")
        in
        refused "method"
          {|struct Point {
  def init() {}

  def println(v Any) {
    println(v)
  }
}|}
          "test.emo:4:3"
          "the method name `println` is reserved for the built-in `println` \
           function; rename the method";
        refused "group member"
          {|emo G {
  def println(v Any) {
    println(v)
  }
}|}
          "test.emo:2:3"
          "the def name `println` is reserved for the built-in `println` \
           function; rename the def";
        refused "interface signature"
          {|interface Shape {
  def println(v Any) Void
}|} "test.emo:2:3"
          "the method name `println` is reserved for the built-in `println` \
           function; rename the method";
        refused "foreign def" {|foreign def halt() Void = "my_halt"|}
          "test.emo:1:1"
          "the foreign def name `halt` is reserved for the built-in `halt` \
           function; rename the foreign def";
        refused "macro"
          {|// #macro
def println(f Syntax) Syntax {
  return f
}|}
          "test.emo:2:1"
          "the def name `println` is reserved for the built-in `println` \
           function; rename the def");
    tc "a const or a var takes none of the names either" (fun () ->
        let refused what source message =
          let diagnostics = check source in
          Alcotest.(check (list string)) what [ "E4023" ] (codes_of diagnostics);
          Alcotest.(check string) what message (message_of diagnostics "E4023")
        in
        refused "const" {|const printf = 5
println("after")|}
          "the const name `printf` is reserved for the built-in `printf` \
           function; rename the const";
        refused "var" {|var halt = 1
println("after")|}
          "the var name `halt` is reserved for the built-in `halt` function; \
           rename the var";
        refused "block-local"
          {|def f() {
  const println = 5
}

println("after")|}
          "the const name `println` is reserved for the built-in `println` \
           function; rename the const";
        refused "const named for a door" {|const peek64 = 5
println("after")|}
          "the const name `peek64` is reserved for the built-in `peek64` \
           function; rename the const";
        refused "var named for a door" {|var array_get = 1
println("after")|}
          "the var name `array_get` is reserved for the built-in `array_get` \
           function; rename the var");
    tc "printf's data stays a tuple through a shadowed name" (fun () ->
        Alcotest.(check bool)
          "a parameter named printf is not the built-in" true
          (has_code
             (check {|def f(printf Block) {
  printf("%s %d\n", ["a", 1])
}|})
             "E4004");
        let reserved =
          check
            {|const g = -> (format String, data Any) {}
const printf = g
printf("%s %d\n", ("a", 1))|}
        in
        Alcotest.(check bool)
          "a function bound to the name is refused" true
          (has_code reserved "E4023"));
    tc "names beside the builtins stay free" (fun () ->
        let diagnostics =
          check
            {|def print_line(v Any) {}

def println_all(v Any) {}

struct Point {
  def init() {}
  def print(v Any) {}
}

def f(printf Any) Any {
  return printf
}

println(f(3))|}
        in
        Alcotest.(check (list string)) "codes" [] (codes_of diagnostics));
    tc "a def takes none of the memory doors' names either" (fun () ->
        List.iter
          (fun name ->
            let diagnostics = check (Printf.sprintf "def %s() {}" name) in
            Alcotest.(check (list string))
              name [ "E4023" ] (codes_of diagnostics))
          (List.map fst Emo_check.raw_mem_bindings
          @ List.map fst Emo_check.gc_heap_bindings);
        Alcotest.(check string)
          "message"
          "the def name `peek64` is reserved for the built-in `peek64` \
           function; rename the def"
          (message_of (check "def peek64() {}") "E4023"));
    tc "the names the binding tables carry are the names held back" (fun () ->
        let sorted names = List.sort_uniq String.compare names in
        Alcotest.(check (list string))
          "held back"
          (sorted Emo_check.memory_doors)
          (sorted
             (List.map fst Emo_check.raw_mem_bindings
             @ List.map fst Emo_check.gc_heap_bindings)));
    tc "a door's name is refused on a target that binds no such door" (fun () ->
        let check_on target source =
          let items, parse_diags =
            Emo_parser.parse_program_with_diagnostics ~file:"test.emo" ~source
          in
          (match parse_diags with
          | [] -> ()
          | _ -> Alcotest.fail "parse errors");
          let diags, _refs, _requires, _types =
            Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
          in
          codes_of diags
        in
        Alcotest.(check (list string))
          "peek64 on wasm" [ "E4023" ]
          (check_on "wasm" "def peek64(addr Int64) Int64 { return addr }");
        Alcotest.(check (list string))
          "heap_new on wasm" [ "E4023" ]
          (check_on "wasm" "def heap_new() {}");
        Alcotest.(check (list string))
          "peek64 on riscv64, which binds the door" [ "E4023" ]
          (check_on "riscv64" "def peek64(addr Int64) Int64 { return addr }"));
    tc "a method and a foreign def take none of the doors' names either"
      (fun () ->
        let refused what source message =
          let diagnostics = check source in
          Alcotest.(check (list string))
            (what ^ " code") [ "E4023" ] (codes_of diagnostics);
          Alcotest.(check string)
            (what ^ " message") message
            (message_of diagnostics "E4023")
        in
        refused "method"
          {|struct H {
  def init() {}

  def block_size() Int64 {
    return 64
  }
}|}
          "the method name `block_size` is reserved for the built-in \
           `block_size` function; rename the method";
        refused "interface signature"
          {|interface Hash {
  def block_size() Int64
}|}
          "the method name `block_size` is reserved for the built-in \
           `block_size` function; rename the method";
        refused "foreign def" {|foreign def ecall() Void = "my_ecall"|}
          "the foreign def name `ecall` is reserved for the built-in `ecall` \
           function; rename the foreign def";
        (* The standard library's hashers answer their block under a name
           of their own, `block_bytes`, for this rule. *)
        let diagnostics =
          check
            {|struct H {
  def init() {}

  def block_bytes() Int64 {
    return 64
  }
}

const h = H.new()
println(h.block_bytes())|}
        in
        Alcotest.(check (list string)) "codes" [] (codes_of diagnostics));
    tc "names beside the doors stay free" (fun () ->
        let diagnostics =
          check
            {|def peek640(v Any) Any {
  return v
}

def heap_newer(v Any) Any {
  return v
}

def f(peek64 Any) Any {
  return peek64
}

const sfence_like = 1
println(f(3))
println(peek640(1))
println(heap_newer(2))
println(sfence_like)|}
        in
        Alcotest.(check (list string)) "codes" [] (codes_of diagnostics));
    tc "the refusal rides the program-wide name set too" (fun () ->
        let diagnostics = check_program [ ("a", "def println() {}") ] in
        Alcotest.(check bool) "E4023" true (has_code diagnostics "E4023");
        let diagnostics = check_program [ ("b", "def heap_load() {}") ] in
        Alcotest.(check bool)
          "a door's name too" true
          (has_code diagnostics "E4023"));
  ]

(* The error-handling convention's binding rule: a call answering a result
   tuple bound whole to one name warns (W4001) and refuses nothing — the
   compiler's first warning. Every shape that takes the tuple apart, and
   every initializer that is not such a call, stays clean. *)
let result_binding_tests =
  [
    tc "one name bound to a result tuple warns, naming the call" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x = connect()
println(x)|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        let d = List.hd diagnostics in
        Alcotest.(check string)
          "code" "W4001"
          (match d.Diagnostic.code with Some c -> c | None -> "?");
        Alcotest.(check string)
          "severity" "warning"
          (Severity.to_string d.Diagnostic.severity);
        Alcotest.(check string)
          "message"
          "`connect()` returns a result tuple (R, String), but only one name, \
           `x`, is bound to it"
          d.Diagnostic.message;
        Alcotest.(check bool)
          "the hint leads with matching the call"
          (contains_substring
             (Option.get d.Diagnostic.hint)
             "case connect() { (R.ok, value) then { ... }")
          true;
        Alcotest.(check bool)
          "and names the destructuring"
          (contains_substring
             (Option.get d.Diagnostic.hint)
             "const (status, value) = connect()")
          true;
        Alcotest.(check string) "span" "test.emo:5:1" (span_of diagnostics);
        (* the caret spans the keyword through the initializer *)
        Alcotest.(check int)
          "span length"
          (String.length "const x = connect()")
          (d.Diagnostic.span.stop - d.Diagnostic.span.start));
    tc "a `var` binding warns the same way" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

var x = connect()
x = (R.error, "again")|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001"));
    tc
      "a warning refuses nothing — and matching the name afterwards is the \
       spelling it warns on" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x = connect()
case x {
  (R.ok, conn) then { println(conn) }
  (R.error, why) then { println(why) }
}|}
        in
        Alcotest.(check int) "the warning alone" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001"));
    tc "matching the call itself is the clean spelling" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

case connect() {
  (R.ok, conn) then { println(conn) }
  (R.error, why) then { println(why) }
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a destructuring takes the tuple apart and stays clean" (fun () ->
        List.iter
          (fun binding ->
            let source =
              Printf.sprintf
                {|def connect() (R, String) {
  return (R.ok, "conn")
}

%s
println(1)|}
                binding
            in
            let diagnostics = check source in
            if List.length diagnostics > 0 then
              Alcotest.fail (binding ^ ": " ^ codes_dump diagnostics))
          [
            "const (status, value) = connect()";
            "const (R.ok, conn) = connect()";
            "const (_, value) = connect()";
            "const _ = connect()";
          ]);
    tc "a call matched where it stands stays clean" (fun () ->
        List.iter
          (fun source ->
            let diagnostics =
              check
                (Printf.sprintf
                   {|def connect() (R, String) {
  return (R.ok, "conn")
}

%s|}
                   source)
            in
            if List.length diagnostics > 0 then
              Alcotest.fail (source ^ ": " ^ codes_dump diagnostics))
          [
            "case connect() {\n\
            \  (R.ok, conn) then { println(conn) }\n\
            \  (R.error, why) then { println(why) }\n\
             }";
            "def again() (R, String) {\n  return connect()\n}";
            "const x = (R.ok, \"conn\")\nprintln(x)";
          ]);
    tc "a tuple that is no result stays clean under one name" (fun () ->
        let diagnostics =
          check
            {|def point() (Float64, Float64) {
  return (1.0, 2.0)
}

const p = point()
println(p)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a result tuple read through a name is the reader's own spelling"
      (fun () ->
        let diagnostics =
          check
            {|def show(t (R, String)) {
  const again = t
  println(again)
}|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a bare R answer is no tuple and stays clean" (fun () ->
        let diagnostics =
          check {|def vote() R {
  return R.ok
}

const r = vote()|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "an annotation does not silence the warning" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x (R, String) = connect()|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001"));
    tc "an annotation the initializer breaks reports the error alone" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x String = connect()|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check bool) "W4001" false (has_code diagnostics "W4001"));
    tc "a method call names its receiver" (fun () ->
        let diagnostics =
          check
            {|struct C {
  def init() {
  }

  def open() (R, String) {
    return (R.ok, "x")
  }

  def go() {
    const r = self.open()
    println(r)
  }
}|}
        in
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001");
        Alcotest.(check bool)
          "names self.open()"
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message
                 "`self.open()` returns a result tuple (R, String), but only \
                  one name, `r`")
             diagnostics)
          true);
    tc "a builtin call is covered" (fun () ->
        let diagnostics = check {|const r = emo.file_read("x.txt")|} in
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001");
        Alcotest.(check bool)
          "names emo.file_read()"
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message "`emo.file_read()`")
             diagnostics)
          true);
    tc "another module's def is covered, named by its path" (fun () ->
        let diagnostics =
          check_program
            [
              ("lib", {|def connect() (R, String) {
  return (R.ok, "x")
}|});
              ("main", {|const x = lib.connect()
println(x)|});
            ]
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001");
        Alcotest.(check bool)
          "names lib.connect()"
          (List.exists
             (fun d ->
               contains_substring d.Diagnostic.message "`lib.connect()`")
             diagnostics)
          true);
    tc "a warning rides beside an error without hiding it" (fun () ->
        let diagnostics =
          check
            {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x = connect()
println(1 + "a")|}
        in
        Alcotest.(check int) "count" 2 (List.length diagnostics);
        Alcotest.(check bool) "W4001" true (has_code diagnostics "W4001");
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
  ]

(* A local binding under the short name one of the module's imports binds
   warns (W4002): every use the local is visible to — `file.write` after
   `const file = "greet.txt"` — reads the local, and the package stands
   unreachable under its own spelling. A warning refuses nothing. *)
let import_shadow_tests =
  [
    tc "a const under an import's short name warns, naming the import"
      (fun () ->
        let diagnostics =
          check {|import "file"

const file = "greet.txt"
println(file)|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        let d = List.hd diagnostics in
        Alcotest.(check string)
          "code" "W4002"
          (match d.Diagnostic.code with Some c -> c | None -> "?");
        Alcotest.(check string)
          "severity" "warning"
          (Severity.to_string d.Diagnostic.severity);
        Alcotest.(check string)
          "message"
          "`file` shadows the package `import \"file\"` binds at test.emo:1:1 \
           — a use like `file.member` now reads this binding, not the package"
          d.Diagnostic.message;
        Alcotest.(check bool)
          "the hint shows the alias in the package's own name"
          (contains_substring
             (Option.get d.Diagnostic.hint)
             "`const file_pkg = file`")
          true;
        Alcotest.(check string) "span" "test.emo:3:7" (span_of diagnostics);
        Alcotest.(check int)
          "span length" (String.length "file")
          (d.Diagnostic.span.stop - d.Diagnostic.span.start));
    tc
      "the shadowed use reads the binding — the warning pairs with the member \
       error" (fun () ->
        let diagnostics =
          check
            {|import "file"

const file = "greet.txt"
file.write("greet.txt", "hi")|}
        in
        Alcotest.(check int) "count" 2 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002");
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a `var` binding warns the same way" (fun () ->
        let diagnostics =
          check {|import "file"

var file = "greet.txt"
file = "next.txt"|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a destructured name under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

const (file, note) = ("greet.txt", "hi")
println(file)
println(note)|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a def under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

def file() Int64 {
  return 1
}

println(file())|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a def-local under an import's short name warns inside the body"
      (fun () ->
        let diagnostics =
          check
            {|import "file"

def go() String {
  const file = "greet.txt"
  return file
}

println(go())|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "the warning answers wherever the import sits" (fun () ->
        let diagnostics =
          check {|const file = "greet.txt"
println(file)

import "file"|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a binding under another name stays clean" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check {|import "file"

const f = "greet.txt"
println(f)|})));
    tc "the alias the hint prescribes keeps the shadow quiet" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|import "os"

const os_pkg = os

const os = "hello"
println(os)|})));
    tc "an alias after the shadow reads the local and rescues nothing"
      (fun () ->
        let diagnostics =
          check
            {|import "os"

const os = "hello"
const os_pkg = os

println(os)|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a def under the short name warns even aliased — the alias reads the def"
      (fun () ->
        let diagnostics =
          check
            {|import "os"

const os_pkg = os

def os() Int64 {
  return 1
}

println(os())|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a def parameter under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

def save(file Bytes) Int64 {
  return file.length()
}
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        let d = List.hd diagnostics in
        Alcotest.(check string)
          "code" "W4002"
          (match d.Diagnostic.code with Some c -> c | None -> "?");
        Alcotest.(check string)
          "severity" "warning"
          (Severity.to_string d.Diagnostic.severity);
        Alcotest.(check string) "span" "test.emo:3:10" (span_of diagnostics);
        Alcotest.(check int)
          "span length" (String.length "file")
          (d.Diagnostic.span.stop - d.Diagnostic.span.start));
    tc "a method parameter under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

struct Saver {
  def save(file Bytes) Int64 {
    return file.length()
  }
}
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "an init parameter under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

struct Saver {
  def init(file Bytes) {
    println(file.length())
  }
}
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "an arrow-block parameter under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

const f = -> (file Bytes) { return file.length() }
println(f("hi".to_bytes()))
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "an `emo` group member def under an import's short name warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

emo Helper {
  def file() String {
    return "shadowed"
  }
}

println(Helper.file())
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "an `emo` group member const under an import's short name warns"
      (fun () ->
        let diagnostics =
          check
            {|import "file"

emo Helper {
  const file = "shadowed"
}

println(Helper.file)
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "an `emo` group member def's parameter warns" (fun () ->
        let diagnostics =
          check
            {|import "file"

emo Helper {
  def read(file Bytes) Int64 {
    return file.length()
  }
}

println(Helper.read("hi".to_bytes()))
|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "two parameters under two imports' short names warn twice" (fun () ->
        let diagnostics =
          check
            {|import "file"
import "os"

def save(file Bytes, os String) Int64 {
  return file.length() + os.length()
}
|}
        in
        Alcotest.(check int) "count" 2 (List.length diagnostics);
        Alcotest.(check bool) "W4002" true (has_code diagnostics "W4002"));
    tc "a parameter under another name stays clean" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|import "file"

def save(data Bytes) Int64 {
  return data.length()
}
|})));
    tc "a parameter after the package alias stays quiet" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|import "os"

const os_pkg = os

def f(os String) String {
  return os
}
|})));
    tc "a foreign def's parameter binds no body and stays quiet" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|import "file"

foreign def open_fd(file String) Int64 = "open_fd"
|})));
  ]

(* Bindings take a full pattern; the checker runs it through the same
   `check_pattern` a `case` arm uses — the pattern must fit the
   initializer's type, and the pattern's names enter scope. *)
let binding_pattern_tests =
  [
    tc "a plain binding checks clean" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length (check "const x = 1\nprintln(x)")));
    tc "a destructured binding checks like a case arm" (fun () ->
        Alcotest.(check int)
          "count" 0
          (List.length
             (check
                {|
def show(t (R, Int64)) Int64 {
  const (R.ok, body) = t
  return body
}

println(show((R.ok, 7)))|})));
    tc "the pattern's names carry the initializer's parts" (fun () ->
        let diagnostics =
          check
            {|
def show(n Int64) Int64 {
  return n
}

const (R.ok, body) = (R.ok, "seven")
println(show(body))|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a pattern that cannot fit refuses like a case pattern" (fun () ->
        let diagnostics = check "const (R.ok, body) = 5" in
        Alcotest.(check bool) "E4013" true (has_code diagnostics "E4013"));
    tc "a `raise` carries an Exception instance and nothing else" (fun () ->
        Alcotest.(check int)
          "exception raise" 0
          (List.length (check {|raise Exception.new(message: "boom")|}));
        let diagnostics = check {|raise "boom"|} in
        Alcotest.(check bool) "string raise" true (has_code diagnostics "E4024");
        let diagnostics =
          check {|
struct Ink {
  def init() {
  }
}

raise Ink.new()|}
        in
        Alcotest.(check bool) "struct raise" true (has_code diagnostics "E4024"));
    tc "an import cannot bind a package as `emo`, the registry's name"
      (fun () ->
        let diagnostics = check {|import "acme/emo"|} in
        Alcotest.(check bool) "E4025" true (has_code diagnostics "E4025");
        let diagnostics = check {|import "acme/emoji"|} in
        Alcotest.(check bool)
          "emoji is fine" false
          (has_code diagnostics "E4025"));
    tc "to_string and length are ordinary method names" (fun () ->
        let fine =
          [
            {|struct Rep {
  def init() {
  }

  def to_string(indent Int64) String {
    return "x"
  }
}|};
            {|struct Rep {
  def init() {
  }

  def to_string() {
  }
}|};
            {|struct Rep {
  def init() {
  }

  def length() String {
    return "x"
  }
}|};
            {|interface Sized { def to_string(i Int64) String }|};
            {|interface Sized { def length() String }|};
            {|def to_string(v Int64) String { return "x" }|};
          ]
        in
        List.iter
          (fun source ->
            let diagnostics = check source in
            Alcotest.(check int)
              ("diagnostics of " ^ source)
              0 (List.length diagnostics))
          fine);
    tc "a misspelled member answers with its near miss" (fun () ->
        let diagnostics =
          check
            {|struct Rep {
  def init() {
  }

  def lenght() Int64 {
    return 1
  }
}
println(Rep.new().length())|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        let hint =
          List.find_map (fun d -> d.Emo_support.Diagnostic.hint) diagnostics
        in
        Alcotest.(check string)
          "hint" "did you mean `lenght`?"
          (match hint with Some h -> h | None -> ""));
  ]

(* ---- the binding's optional type annotation ---- *)

let binding_type_tests =
  [
    tc "an annotation types the binding" (fun () ->
        let diagnostics =
          check
            {|const b ArrayBuilder[String] = ArrayBuilder.new()
b.push("a")
b.push(1)|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an annotated empty array can sort" (fun () ->
        let diagnostics =
          check "const a Array[Int64] = []\nprintln(a.sort())"
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "array map select and reduce type from their blocks and seed" (fun () ->
        let diagnostics =
          check
            {|const xs = [1, 2, 3]
const ys Array[String] = xs.map() -> (n Int64) { return "n" }
const zs Array[Int64] = xs.select() -> (n Int64) { return n > 1 }
const total Int64 = xs.reduce(0) -> (acc Int64, n Int64) { return acc + n }
println(ys)
println(zs)
println(total)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "array map select and reduce accept block and named-function values"
      (fun () ->
        let diagnostics =
          check
            {|def inc(n Int64) Int64 { return n + 1 }
def run(xs Array[Int64], f Block) Array[Int64] {
  return xs.map(f)
}
const g = -> (n Int64) { return n * 2 }
println([1, 2].map(inc))
println([1, 2].map(f: g))
println([1, 2].reduce(initial: 3, f: -> (a Int64, b Int64) { return a + b }))
println(run([1, 2], g))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "array map select and reduce refuse bad callbacks and arity" (fun () ->
        let cases =
          [
            ({|println([1, 2].select() -> (n Int64) { return n })|}, "E4004");
            ({|println([1, 2].map() -> (n Int64) {})|}, "E4004");
            ({|println([1, 2].map() -> (s String) { return s })|}, "E4004");
            ( {|println([1, 2].reduce(0) -> (acc String, n Int64) { return "x" })|},
              "E4004" );
            ( {|println([1, 2].reduce(0) -> (acc Int64, n Int64) { return "x" })|},
              "E4004" );
            ({|println([1, 2].map(123))|}, "E4004");
            ({|println([1, 2].map())|}, "E4009");
            ( {|println([1, 2].map(-> (n Int64) { return n }, -> (n Int64) { return n }))|},
              "E4009" );
            ( {|println([1, 2].map() -> (a Int64, b Int64) { return a })|},
              "E4009" );
            ({|println([1, 2].reduce(0))|}, "E4009");
            ( {|println([1, 2].reduce(0, -> (acc Int64) { return acc }))|},
              "E4009" );
          ]
        in
        List.iter
          (fun (source, code) ->
            let diagnostics = check source in
            Alcotest.(check bool)
              (source ^ " -> " ^ code)
              true
              (has_code diagnostics code))
          cases);
    tc "array join types String arrays with a String separator" (fun () ->
        let diagnostics =
          check
            {|const s String = ["a", "b"].join(",")
const t String = ["a", "b"].join(sep: "|")
const empty Array[String] = []
println(empty.join("-"))
println(["a", "b"].map() -> (s String) { return s }.join(""))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics));
    tc "array join refuses non-String elements, bad separator, and arity"
      (fun () ->
        let cases =
          [
            ({|println([1, 2].join(","))|}, "E4004");
            ({|println([].join(","))|}, "E4004");
            ({|println(["a", "b"].join(1))|}, "E4004");
            ({|println(["a", "b"].join(other: ","))|}, "E4009");
            ({|println(["a", "b"].join())|}, "E4009");
            ({|println(["a", "b"].join(",", "|"))|}, "E4009");
          ]
        in
        List.iter
          (fun (source, code) ->
            let diagnostics = check source in
            Alcotest.(check bool)
              (source ^ " -> " ^ code)
              true
              (has_code diagnostics code))
          cases);
    tc "an annotation the initializer breaks is the certain error" (fun () ->
        let diagnostics = check {|const n Int64 = "forty-one"|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check string) "span" "test.emo:1:9" (span_of diagnostics));
    tc "an annotation names a real type" (fun () ->
        let diagnostics = check "const n Nope = 1" in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005"));
    tc "a numeric width does not widen into an annotation" (fun () ->
        let diagnostics = check "const ratio Float64 = 2" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a gradual initializer takes the annotation" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const n0 = any(1)
const n Int64 = n0
const s String = any("two")
println(n + 1)
println(s.length())|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "an annotation checks every later assignment of a var" (fun () ->
        let diagnostics = check "var n Int64 = 0\nn = \"zero\"" in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "the for header's var declares its type" (fun () ->
        let diagnostics =
          check "for var i Int64 = 0; i < 3; i = i + 1 {\n  i = \"x\"\n}"
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a destructuring binding declares a tuple type" (fun () ->
        let diagnostics =
          check
            {|const (n, label) (Int64, String) = (7, "seven")
println(n + 1)|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics);
        let mismatch = check "const (n, label) (Int64, String) = (7, 7)" in
        Alcotest.(check bool)
          "the initializer must conform" true
          (has_code mismatch "E4004"));
    tc "a group's const declares its type" (fun () ->
        let diagnostics =
          check "emo Config {\n  const limit Int64 = \"many\"\n}"
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a bare Box keeps the initializer's element type" (fun () ->
        let box_mismatch =
          check "const cell Box = Box.new(0)\ncell.replace(\"zero\")"
        in
        Alcotest.(check bool)
          "the box's element" true
          (has_code box_mismatch "E4004"));
    tc "bare Array and List are refused" (fun () ->
        let diagnostics =
          check
            {|def show(xs Array) Int64 {
  return xs.length()
}

def drain(q List) Int64 {
  return q.length()
}|}
        in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005");
        Alcotest.(check int)
          "two signatures" 2
          (List.length
             (List.filter
                (fun d -> d.Diagnostic.code = Some "E4005")
                diagnostics));
        let binding = check "const items Array = [1, 2]" in
        Alcotest.(check bool)
          "a bare Array binding" true (has_code binding "E4005"));
    tc "Array[Block] and List[Block] hold callbacks" (fun () ->
        let diagnostics =
          check
            {|const a Array[Block] = [-> (n Int64) { return n }, -> (s String) { return s }]
const b List[Block] = List.new([])|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics);
        let bad = check "const a Array[Block] = [1]" in
        Alcotest.(check bool) "E4004" true (has_code bad "E4004"));
    tc "a typed array parameter still works" (fun () ->
        let diagnostics =
          check
            {|def show(xs Array[Int64]) Int64 {
  return xs.length()
}

println(show([1, 2]))|}
        in
        if List.length diagnostics > 0 then
          Alcotest.fail ("codes: " ^ codes_dump diagnostics);
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a Block annotation takes a callback and refuses a non-callable"
      (fun () ->
        let ok =
          check
            {|const double Block = -> (n Int64) { return n * 2 }
println(double(2))|}
        in
        Alcotest.(check int) "count" 0 (List.length ok);
        let bad = check "const n Block = 1" in
        Alcotest.(check bool) "E4004" true (has_code bad "E4004"));
    tc "a struct annotation keeps the struct's members" (fun () ->
        let diagnostics =
          check
            {|struct User {
  def init(name String) {
    self.name = name
  }
}

const u User = User.new(name: "ada")
println(u.name.length())
u.nope()|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        Alcotest.(check int) "the one diagnostic" 1 (List.length diagnostics));
    tc "const and var bindings refuse aliasing a type" (fun () ->
        let diagnostics =
          check
            {|class Item {
  def init(v Int64) {
    self.v = v
  }
}
enum Color { red, blue }
const st = Item
var vt = Item
const inst = Item.new(1)
const col = Color.red
const color_ns = Color
const picked = color_ns.red
|}
        in
        let e4004 =
          List.filter
            (fun (d : Diagnostic.t) -> d.code = Some "E4004")
            diagnostics
        in
        Alcotest.(check int) "two E4004 bindings" 2 (List.length e4004);
        let hint_ok =
          List.exists
            (fun (d : Diagnostic.t) ->
              match d.hint with
              | Some h -> contains_substring h "Item.new"
              | None -> false)
            e4004
        in
        Alcotest.(check bool) "constructor hint" true hint_ok);
  ]

(* A struct with one type parameter, for the type-parameter tests. Its
   signatures name no struct of their own: check_source resolves a struct
   once collected, so a self-reference in a signature reads as unknown. *)
let stack_src =
  {|struct Stack[T] {
  def init(items List[T]) {
    self.items = items
  }

  def push(v T) {
    self.items.push_back(v)
  }

  def pop() T {
    return self.items.pop_back()
  }

  def same_as(v T) Bool {
    return self.pop() == v
  }
}
|}

let type_param_tests =
  [
    tc
      "a struct with type parameters checks clean, its arguments settled three \
       ways" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([1, 2]))
println(s.pop())
s.push(3)
const words Stack[String] = Stack.new(List.new(["a"]))
words.push("b")
println(words.same_as("b"))
const open = Stack.new(List.new([]))
open.push(1)
println(open.pop())|}
            )
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a call is checked against the arguments the constructor settled"
      (fun () ->
        let diagnostics =
          check
            (stack_src ^ {|const s = Stack.new(List.new([1, 2]))
s.push("x")|})
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "argument `v` expects Int64, got String"
          (message_of diagnostics "E4004");
        Alcotest.(check string) "span" "test.emo:19:1" (span_of diagnostics));
    tc "a declared instance is a claim the initializer must keep" (fun () ->
        let diagnostics =
          check
            (stack_src ^ {|const s Stack[String] = Stack.new(List.new([1]))|})
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message"
          "`s` is declared Stack[String], but its initializer is Stack[Int64]"
          (message_of diagnostics "E4004"));
    tc "a struct takes exactly the type arguments it declares" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s Stack[Int64, String] = Stack.new(List.new([1]))|})
        in
        Alcotest.(check string)
          "codes" "E4034"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "`Stack` takes 1 type argument, got 2"
          (message_of diagnostics "E4034"));
    tc "a struct without type parameters takes none" (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init(x Int64) {
    self.x = x
  }
}

const p = Point.new(1)
const q Point[Int64] = p|}
        in
        Alcotest.(check string)
          "codes" "E4034"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "struct `Point` takes no type arguments"
          (message_of diagnostics "E4034"));
    tc "a type parameter may not wear a built-in type's name" (fun () ->
        let diagnostics =
          check
            {|struct Box[Int64] {
  def init(value Int64) {
    self.value = value
  }
}|}
        in
        Alcotest.(check string)
          "codes" "E4035"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:1:1" (span_of diagnostics));
    tc "a type parameter names a type inside its struct alone" (fun () ->
        let diagnostics = check {|def first(x T) T {
  return x
}|} in
        Alcotest.(check string)
          "codes" "E4005,E4005"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "unknown type `T`"
          (message_of diagnostics "E4005"));
    tc "inside the struct a value of the parameter is returned, never invented"
      (fun () ->
        let diagnostics =
          check
            {|struct Holder[T] {
  def init(value T) {
    self.value = value
  }

  def zero() T {
    return 0
  }
}|}
        in
        Alcotest.(check string)
          "codes" "E4008"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "return type mismatch: expected T, got Int64"
          (message_of diagnostics "E4008"));
    tc "arithmetic on the parameter is one error, with no cascade" (fun () ->
        let diagnostics =
          check
            {|struct Holder[T] {
  def init(value T) {
    self.value = value
  }

  def bump(v T) T {
    return v + 1
  }
}|}
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message"
          "operator expects values whose types this struct knows, got T and \
           Int64"
          (message_of diagnostics "E4004"));
    tc "a method the parameter's type would have to supply is refused"
      (fun () ->
        let diagnostics =
          check
            {|struct Holder[T] {
  def init(value T) {
    self.value = value
  }

  def size() Int64 {
    return self.value.length()
  }
}|}
        in
        Alcotest.(check string)
          "codes" "E4001"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "NoMethodError: `T` has no method `length`"
          (message_of diagnostics "E4001"));
    tc "a statement-level call pins an open const binding" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([]))
s.push(1)
s.push("a")|})
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:20:1" (span_of diagnostics));
    tc "a pin made inside an `if` branch comes out of it" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([]))
if 1 < 2 {
  s.push(1)
}
s.push("a")
println(s.pop())|}
            )
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:22:1" (span_of diagnostics));
    tc
      "two branches of an `if` pinning different types is one error at the `if`"
      (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([]))
if 1 < 2 {
  s.push(1)
} else {
  s.push("a")
}
s.push("b")|}
            )
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:19:1" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "the branches of this `if` pin `s` to two types: Stack[Int64] in \
           one, Stack[String] in the other"
          (message_of diagnostics "E4004"));
    tc "a branch that raises is not joined with the other" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([]))
if 1 < 2 {
  s.push(1)
} else {
  s.push("a")
  raise Exception.new("no")
}
s.push(2)
println(s.pop())|}
            )
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a branch that returns is not joined with the other" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|def f(flag Bool) Int64 {
  const s = Stack.new(List.new([]))
  if flag {
    s.push(1)
    return 9
  } else {
    s.push("a")
  }
  s.push("b")
  return s.pop().length()
}

println(f(false))|}
            )
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a pin made in a loop body stays after the loop" (fun () ->
        let diagnostics =
          check
            (stack_src
           ^ {|const s = Stack.new(List.new([]))
var i = 0
while i < 3 {
  s.push(i)
  i = i + 1
}
s.push("a")|}
            )
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:24:1" (span_of diagnostics));
    tc "conformance to an interface is read at the instance" (fun () ->
        let cell_src =
          {|interface IntSource {
  def get() Int64
}

struct Cell[T] {
  def init(value T) {
    self.value = value
  }

  def get() T {
    return self.value
  }
}

def read(s IntSource) Int64 {
  return s.get()
}

|}
        in
        let ok = check (cell_src ^ {|println(read(Cell.new(1)))|}) in
        Alcotest.(check int) "the Int64 cell conforms" 0 (List.length ok);
        let diagnostics =
          check
            (cell_src
           ^ {|println(read(Cell.new(1)))
println(read(Cell.new("a")))|})
        in
        Alcotest.(check string)
          "codes" "E4004"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message" "argument `s` expects IntSource, got Cell[String]"
          (message_of diagnostics "E4004"));
    tc
      "inside the struct the parameter's value is stored, compared, and read \
       as a String" (fun () ->
        let diagnostics =
          check
            {|struct Holder[T] {
  def init(value T) {
    self.value = value
  }

  def get() T {
    return self.value
  }

  def same_as(other T) Bool {
    return self.value == other
  }

  def show() String {
    return self.value.to_string()
  }

  def pair_with(other T) Array[T] {
    return [self.value, other]
  }
}|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
  ]

(* A method is called on an instance. A call whose receiver is the type's
   own name — `Id.of(1)` — has no instance under it; the checker refuses it
   everywhere. *)
let type_level_call_tests =
  [
    tc "a method called on the struct's own name is refused" (fun () ->
        let diagnostics =
          check
            {|struct Id {
  def of(v Int64) Int64 {
    return v
  }
}

println(Id.of(1))|}
        in
        Alcotest.(check string)
          "codes" "E4036"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string) "span" "test.emo:7:9" (span_of diagnostics);
        Alcotest.(check string)
          "message"
          "`Id.of()` calls a method on the struct `Id` itself, which has no \
           instance to run it"
          (message_of diagnostics "E4036"));
    tc "a method called on the interface's own name is refused" (fun () ->
        let diagnostics =
          check {|interface Id {
  def of(v Int64) Int64
}

println(Id.of(1))|}
        in
        Alcotest.(check string)
          "codes" "E4036"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message"
          "`Id.of()` calls a method on the interface `Id` itself, which has no \
           instance to run it"
          (message_of diagnostics "E4036"));
    tc "the constructor and `is` stay callable on the type's name" (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init() {
    self.x = 1
  }

  def get() Int64 {
    return self.x
  }
}

const p = Point.new()
println(Point.is(p))
println(p.get())
println(Point.new().get())|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "`to_string` on the struct's own name is refused like any method"
      (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init() {
    self.x = 1
  }
}

println(Point.to_string(Point.new()))|}
        in
        Alcotest.(check string)
          "codes" "E4036"
          (String.concat "," (codes_of diagnostics));
        Alcotest.(check string)
          "message"
          "`Point.to_string()` calls a method on the struct `Point` itself, \
           which has no instance to run it"
          (message_of diagnostics "E4036"));
    tc "wrong arguments add no second diagnostic" (fun () ->
        let diagnostics =
          check
            {|struct Id {
  def of(v Int64) Int64 {
    return v
  }
}

println(Id.of("a", 1))|}
        in
        Alcotest.(check string)
          "codes" "E4036"
          (String.concat "," (codes_of diagnostics)));
  ]

let any_tests =
  [
    tc "Any is the top type and is spellable" (fun () ->
        let diagnostics =
          check
            {|def pass(v Any) Any {
  return v
}

println(pass(7))
println(pass("seven"))|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Unknown stays compiler-only while Any resolves" (fun () ->
        let diagnostics = check "def f(v Unknown) Int64 {\n  return 1\n}" in
        Alcotest.(check bool) "E4005" true (has_code diagnostics "E4005"));
    tc "Any does not conform to a concrete parameter" (fun () ->
        let diagnostics =
          check
            {|def show(s String) String {
  return s
}

def f(v Any) String {
  return show(v)
}|}
        in
        Alcotest.(check int) "count" 1 (List.length diagnostics);
        Alcotest.(check string)
          "message" "argument `s` expects String, got Any"
          (message_of diagnostics "E4004"));
    tc "operations on Any are refused until is narrows it" (fun () ->
        let diagnostics =
          check
            {|def f(v Any) Int64 {
  const a = v + 1
  const b = v.foo()
  const c = v[0]
  const d = v()
  return 0
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        Alcotest.(check bool) "E4009" true (has_code diagnostics "E4009"));
    tc "is narrows Any to built-in kinds and structs" (fun () ->
        let diagnostics =
          check
            {|struct User {
  def init(name String) {
    self.name = name
  }

  def name() String {
    return self.name
  }
}

def f(v Any) String {
  if v.is(Int64) {
    return (v + 1).to_string()
  }
  if v.is(User) {
    return v.name()
  }
  return v.to_string()
}|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "equality and to_string work on Any without narrowing" (fun () ->
        let diagnostics =
          check
            {|def same(v Any, w Any) Bool {
  return v == w && v != w
}

def text(v Any) String {
  return v.to_string()
}|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Any is a container element type" (fun () ->
        let diagnostics =
          check
            {|const a Array[Any] = [1, "two"]
const b Array[Any] = []
const c = b.append("x")
const q List[Any] = List.new([])
const p = q.push_back(3)
const cell Box[Any] = Box.new(1)
cell.replace("x")
const m Map[String, Any] = { "k": 1 }
println(a[0].to_string())
println(a[1])
println(c.length())
println(p.length())
println(cell.read().to_string())
println(m.get("k").to_string())|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a mixed array literal settles on a declared Any element type" (fun () ->
        let diagnostics =
          check
            {|const a Array[Any] = [1, "two", true]
const t Array[(String, Any)] = [("a", 1), ("b", "x")]|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a mixed literal still refuses without a declared Any" (fun () ->
        let diagnostics = check {|const a = [1, "two"]|} in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "an if expression's branches still agree when declared Any" (fun () ->
        let diagnostics =
          check {|const a Any = if 1 == 1 { 1 } else { "two" }|}
        in
        Alcotest.(check bool) "E4019" true (has_code diagnostics "E4019"));
    tc "an Any element type holds an unknown element" (fun () ->
        let diagnostics =
          check
            {|const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

const a Array[Any] = [any(1), "two"]|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "Any is refused where a payload is constrained" (fun () ->
        let atomic = check "const a Atomic[Any] = Atomic.new(1)" in
        Alcotest.(check bool) "E4027" true (has_code atomic "E4027");
        let param = check "struct C[Any] {\n  def init() {}\n}" in
        Alcotest.(check bool) "E4035" true (has_code param "E4035"));
    tc "is has no Any target" (fun () ->
        let diagnostics =
          check {|def f(v Any) {
  if v.is(Any) {
    println("x")
  }
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a declared Any element type settles return, argument, and assignment"
      (fun () ->
        let diagnostics =
          check
            {|def rows() Array[Any] {
  return [1, "two"]
}

def show(xs Array[Any]) Int64 {
  return xs.length()
}

var a Array[Any] = []
a = [1, "two"]

println(show([2, "three"]))
println(rows().length())|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
  ]

let block_tests =
  [
    tc "a Block parameter takes a callback, not a value" (fun () ->
        let ok =
          check
            {|def apply(f Block, n Int64) Int64 {
  return f(n)
}

def inc(n Int64) Int64 {
  return n + 1
}

println(apply(inc, 1))
println(apply(-> (n Int64) { return n * 2 }, 3))|}
        in
        Alcotest.(check int) "count" 0 (List.length ok);
        let bad =
          check
            {|def apply(f Block, n Int64) Int64 {
  return f(n)
}

println(apply(7, 1))|}
        in
        Alcotest.(check int) "one" 1 (List.length bad);
        Alcotest.(check string)
          "message" "argument `f` expects Block, got Int64"
          (message_of bad "E4004"));
    tc "a Block value refuses every non-callback use" (fun () ->
        let diagnostics =
          check
            {|def f(g Block, h Block) Bool {
  const a = g + 1
  const b = g.foo()
  const c = g[0]
  const d = g.name
  const e = g == h
  return false
}|}
        in
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004");
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001"));
    tc "a Block value is accepted into Any and refused where a value is due"
      (fun () ->
        let ok =
          check {|def f(g Block) Any {
  const x Any = g
  return g
}|}
        in
        Alcotest.(check int) "count" 0 (List.length ok);
        let bad = check {|def f(v Any) Block {
  return v
}|} in
        Alcotest.(check bool) "E4008" true (has_code bad "E4008"));
    tc "is and equality and to_string are not callback uses" (fun () ->
        let diagnostics =
          check
            {|def f(g Block) {
  if g.is(String) {
    println(g.to_string())
  }
  if g.is(Block) {
    println("b")
  }
}|}
        in
        Alcotest.(check bool) "E4001" true (has_code diagnostics "E4001");
        Alcotest.(check bool) "E4004" true (has_code diagnostics "E4004"));
    tc "a Block annotation holds a callback only" (fun () ->
        let bad = check "const g Block = 1" in
        Alcotest.(check bool) "E4004" true (has_code bad "E4004"));
    tc "a typed Block signature checks callbacks and call results" (fun () ->
        let ok =
          check
            {|enum Coin { btc }

def apply_price(f Block[(Coin), Float64]) Float64 {
  return f(Coin.btc)
}

def price_of(c Coin) Float64 {
  return 42.5
}

def take_any(b Block) Void {}

const p = apply_price(-> (c Coin) { return 1.25 })
const p2 Float64 = apply_price(price_of)
const idf Block[(Int64), Int64] = -> (n Int64) { return n + 1 }
const arr Array[Int64] = [1, 2].map(idf)
const cb Block[(Int64, String), String] = -> (n Int64, s String) {
  return s + n.to_string()
}
take_any(cb)
const noop Block[(), Int64] = -> { return 7 }
const z Int64 = noop()
const cbs Array[Block[(Int64), Int64]] = [idf]
const from_arr Int64 = cbs[0](4)
|}
        in
        if List.length ok <> 0 then
          Alcotest.fail ("expected clean typed Block, got: " ^ codes_dump ok));
    tc "a typed Block refuses mismatched callbacks at the boundary" (fun () ->
        let arity_bad =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn(1) }\n\
             take(-> (a Int64, b Int64) { return a })"
        in
        Alcotest.(check (list string))
          "arity codes" [ "E4004" ] (codes_of arity_bad);
        Alcotest.(check string)
          "arity message"
          "argument `fn` expects Block[(Int64), Int64], got (a: Int64, b: \
           Int64) -> Int64"
          (message_of arity_bad "E4004");
        let param_bad =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn(1) }\n\
             take(-> (s String) { return 1 })"
        in
        Alcotest.(check bool) "param code" true (has_code param_bad "E4004");
        let ret_bad =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn(1) }\n\
             take(-> (n Int64) { return \"s\" })"
        in
        Alcotest.(check bool) "return code" true (has_code ret_bad "E4004");
        let bare_in =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn(1) }\n\
             def f(b Block) { take(b) }"
        in
        Alcotest.(check bool)
          "bare Block refused" true (has_code bare_in "E4004"));
    tc "a typed Block parameter checks its calls strictly inside" (fun () ->
        let arg_bad =
          check "def take(fn Block[(Int64), Int64]) Int64 { return fn(\"s\") }"
        in
        Alcotest.(check string)
          "arg message" "callback argument expects Int64, got String"
          (message_of arg_bad "E4004");
        let count_bad =
          check "def take(fn Block[(Int64), Int64]) Int64 { return fn() }"
        in
        Alcotest.(check bool) "arity inside" true (has_code count_bad "E4009");
        let named_bad =
          check "def take(fn Block[(Int64), Int64]) Int64 { return fn(x: 1) }"
        in
        Alcotest.(check bool) "named refused" true (has_code named_bad "E4009");
        let ret_bad =
          check
            "def take(fn Block[(Int64), Float64]) String {\n\
            \  const s String = fn(1)\n\
            \  return s\n\
             }"
        in
        Alcotest.(check bool)
          "return type not Unknown" true (has_code ret_bad "E4004");
        let ops_bad =
          check "def f(g Block[(Int64), Int64]) Bool {\n  return g == g\n}"
        in
        Alcotest.(check bool) "no equality" true (has_code ops_bad "E4004"));
    tc "a typed Block type application validates its arguments" (fun () ->
        let not_tuple =
          check "const f Block[Int64, Int64] = -> (n Int64) { return n }"
        in
        Alcotest.(check bool)
          "first arg tuple required" true
          (has_code not_tuple "E4005");
        let one_arg =
          check "const f Block[Int64] = -> (n Int64) { return n }"
        in
        Alcotest.(check bool)
          "two type args required" true (has_code one_arg "E4005"));
    tc "a generic struct method can hold a typed Block over T" (fun () ->
        let ok =
          check
            {|struct Runner[T] {
  def run(v T, fn Block[(T), T]) T {
    return fn(v)
  }
}

def run_it(r Runner[Int64]) Int64 {
  return r.run(5, -> (x Int64) { return x + 1 })
}
|}
        in
        Alcotest.(check int) "count" 0 (List.length ok));
    tc "Block.call checks like a direct call and works on fields" (fun () ->
        let ok =
          check
            {|class Runner[T] {
  def init(less Block[(T, T), Bool], bare Block) {
    self.less = less
    self.bare = bare
  }

  def lt(a T, b T) Bool {
    return self.less.call(a, b)
  }

  def run_it(x T) {
    self.bare.call(x)
  }
}

def use_it(b Block[(Int64), String]) String {
  return b.call(1)
}
|}
        in
        Alcotest.(check int) "count" 0 (List.length ok));
    tc "Block.call refuses bad arguments and other methods stay refused"
      (fun () ->
        let arg_bad =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn.call(\"s\") }"
        in
        Alcotest.(check string)
          "arg message" "callback argument expects Int64, got String"
          (message_of arg_bad "E4004");
        let count_bad =
          check "def take(fn Block[(Int64), Int64]) Int64 { return fn.call() }"
        in
        Alcotest.(check bool) "arity" true (has_code count_bad "E4009");
        let named_bad =
          check
            "def take(fn Block[(Int64), Int64]) Int64 { return fn.call(x: 1) }"
        in
        Alcotest.(check bool) "named" true (has_code named_bad "E4009");
        let ret_bad =
          check
            "def take(fn Block[(Int64), Float64]) String {\n\
            \  const s String = fn.call(1)\n\
            \  return s\n\
             }"
        in
        Alcotest.(check bool) "return type" true (has_code ret_bad "E4004");
        let other_method = check "def f(g Block) { g.foo() }" in
        Alcotest.(check bool)
          "other method" true
          (has_code other_method "E4001");
        let no_parens = check "def f(g Block) { const h = g.call }" in
        Alcotest.(check bool)
          "member without call" true
          (has_code no_parens "E4001"));
  ]

let class_tests =
  [
    tc "class fields are writable after init and externally" (fun () ->
        let diagnostics =
          check
            {|class Node {
  def init(v Int64) {
    self.v = v
  }
}

const a = Node.new(1)
a.v = 2
const b = Node.new(3)
b.v = a.v|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "P.none needs an optional class context" (fun () ->
        let no_context = check "const x = P.none" in
        Alcotest.(check bool) "E4004" true (has_code no_context "E4004");
        let value_type = check "const x Int64? = P.none" in
        Alcotest.(check bool) "E4004" true (has_code value_type "E4004"));
    tc "a struct field stays unwritable outside init" (fun () ->
        let diagnostics =
          check
            {|struct Point {
  def init() {
    self.x = 1
  }
}

const p = Point.new()
p.x = 2|}
        in
        Alcotest.(check bool) "E2016" true (has_code diagnostics "E2016"));
    tc "P is reserved and bare none is ordinary" (fun () ->
        let reserved = check "class P {\n  def init() {}\n}" in
        Alcotest.(check bool) "E4023" true (has_code reserved "E4023");
        let ok = check {|def f() Int64 {
  const none = 1
  return none
}|} in
        Alcotest.(check int) "count" 0 (List.length ok));
    tc "optional class references narrow with is(Node)" (fun () ->
        let diagnostics =
          check
            {|class Node {
  def init() {
    self.v = 1
  }
}

def read(c Node?) Int64 {
  if c.is(Node) {
    return c.v
  }
  return 0
}|}
        in
        Alcotest.(check int) "count" 0 (List.length diagnostics));
    tc "a class satisfies an interface and is refused across the C ABI"
      (fun () ->
        let ok =
          check
            {|class Node {
  def init() {}
  def get() Int64 {
    return 1
  }
}

interface Get {
  def get() Int64
}

def read(n Node) Int64 {
  if n.is(Get) {
    println(n.get())
  }
  return 0
}|}
        in
        Alcotest.(check int) "interface count" 0 (List.length ok);
        let refused =
          check
            {|class Node {
  def init() {}
}

foreign def use_node(n Node) Int64 = "use_node"|}
        in
        Alcotest.(check bool) "E4200" true (has_code refused "E4200"));
    tc "sibling methods are called through self, not a bare name" (fun () ->
        let bare =
          check
            {|class C {
  def init() {
    check_it()
  }
  def a() Int64 { return 1 }
  def check_it() Int64 {
    return a() + b()
  }
  def b() Int64 { return self.a() }
}|}
        in
        Alcotest.(check bool) "bare sibling E4003" true (has_code bare "E4003");
        let hint_ok =
          List.exists
            (fun (d : Diagnostic.t) ->
              match d.hint with
              | Some h ->
                  contains_substring h "self.a"
                  || contains_substring h "self.check_it"
              | None -> false)
            bare
        in
        Alcotest.(check bool) "hint mentions self call" true hint_ok;
        let struct_bare =
          check
            {|struct S {
  def init() {}
  def a() Int64 { return 1 }
  def check_it() Int64 {
    return a()
  }
}|}
        in
        Alcotest.(check bool)
          "struct bare sibling E4003" true
          (has_code struct_bare "E4003");
        let explicit =
          check
            {|class C {
  def init() {
    self.check_it()
  }
  def a() Int64 { return 1 }
  def check_it() Int64 {
    return self.a() + self.b()
  }
  def b() Int64 { return self.a() }
}|}
        in
        Alcotest.(check int) "explicit self clean" 0 (List.length explicit));
  ]

let () =
  Alcotest.run ~bail:true "emo_check"
    [
      ("smoke", smoke_tests);
      ("collect", collect_tests);
      ("expression", expression_tests);
      ("signature", signature_tests);
      ("narrowing", narrowing_tests);
      ("interface", interface_tests);
      ("var_escape", var_escape_tests);
      ("loop", loop_tests);
      ("case", case_tests);
      ("void", void_tests);
      ("map", map_tests);
      ("corpus", corpus_tests);
      ("printf", printf_tests);
      ("expect", expect_tests);
      ("array_literal", array_literal_tests);
      ("box", box_tests);
      ("atomic", atomic_tests);
      ("raw_memory", raw_memory_tests);
      ("gc_heap", gc_heap_tests);
      ("array_builder", array_builder_tests);
      ("binding_type", binding_type_tests);
      ("member_signature", member_signature_tests);
      ("field_type", field_type_tests);
      ("cross_module", cross_module_tests);
      ("callback", callback_tests);
      ("bytes_ffi", bytes_ffi_tests);
      ("shape", shape_tests);
      ("r_enum", r_enum_tests);
      ("builtin_function_name", builtin_function_tests);
      ("binding_pattern", binding_pattern_tests);
      ("result_binding", result_binding_tests);
      ("import_shadow", import_shadow_tests);
      ("type_param", type_param_tests);
      ("type_level_call", type_level_call_tests);
      ("any", any_tests);
      ("block", block_tests);
      ("class", class_tests);
    ]
