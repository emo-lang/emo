open Emo_support

let tc name f = Alcotest.test_case name `Quick f

(* The process-start working directory (the dune sandbox rule dir); tests
   that chdir elsewhere must not break later relative paths. *)
let original_cwd = Sys.getcwd ()

let codes_dump diagnostics =
  String.concat ","
    (List.map
       (fun d ->
         match d.Diagnostic.code with
         | Some c -> c ^ "@" ^ Span.to_string d.Diagnostic.span
         | None -> "?")
       diagnostics)

let codes_of diagnostics =
  List.map
    (fun d -> match d.Diagnostic.code with Some c -> c | None -> "?")
    diagnostics

let has_code diagnostics code = List.mem code (codes_of diagnostics)

let contains_substring hay needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then false
    else if String.equal (String.sub hay i n) needle then true
    else go (i + 1)
  in
  go 0

(* Every project gets a fresh scratch directory: no deletion anywhere, and
   no stale files leaking between tests. *)
let scratch_counter = ref 0

let fresh_scratch () =
  incr scratch_counter;
  (* The process's own pid in the name: the CPU-time counter repeats
     across runs of the same test sequence, and a leftover directory
     from an earlier run would merge its files into this run's project
     — its stale modules reporting into every prepare. *)
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "emo-project-%d-%d" (Unix.getpid ()) !scratch_counter)

(* Writes files into a fresh scratch project and returns its directory.
   Every project carries a manifest — the root rule makes a package.emo
   the price of being a project at all — so one lands first; a test that
   needs its own writes it in [files] and overwrites this default. *)
let default_manifest =
  {|package {
  name = "local/test"
  version = "0.1.0"
  targets = ["c"]
  deps {}
}
|}

let write_project files =
  let scratch = fresh_scratch () in
  List.iter
    (fun (rel, source) ->
      let path = Filename.concat scratch rel in
      let dir = Filename.dirname path in
      if not (Sys.file_exists dir) then
        ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
      let oc = open_out_bin path in
      output_string oc source;
      close_out oc)
    (("package.emo", default_manifest) :: files);
  scratch

(* Writes files into a fresh scratch project and discovers it with the
   scratch directory as the working-directory root. *)
let discover files =
  let scratch = write_project files in
  Sys.chdir scratch;
  Emo_project.discover ()

let with_project files entry =
  let scratch = write_project files in
  Sys.chdir scratch;
  Filename.concat scratch entry

let out = Buffer.create 256

let capture_output f =
  Buffer.clear out;
  Emo_eval.set_output (Buffer.add_string out);
  Fun.protect
    ~finally:(fun () ->
      Emo_eval.set_output (fun s ->
          print_string s;
          flush stdout))
    f;
  Buffer.contents out

let run_entry source =
  capture_output (fun () ->
      try ignore (Emo_project.run_entry ~entry_file:source ()) with
      | Emo_eval.Error d ->
          let source_text = Emo_project.read_file source in
          let text = Emo_support.Render.render ~source:source_text d in
          Buffer.add_string out text
      | Emo_project.Static_errors ds ->
          List.iter
            (fun d ->
              let source_text = Emo_project.read_file source in
              let text = Emo_support.Render.render ~source:source_text d in
              Buffer.add_string out (text ^ "\n"))
            ds
      | e -> Buffer.add_string out ("EXC: " ^ Printexc.to_string e))

let resolution_tests =
  [
    tc "the shop tree resolves every module" (fun () ->
        let p =
          discover
            [
              ("shop/order.emo", "");
              ("shop/pricing.emo", "");
              ("shop/internal/discounts.emo", "");
              ("shop/checkout.emo", "");
            ]
        in
        let resolve path = Emo_project.resolve p path in
        Alcotest.(check bool)
          "order" true
          (match resolve [ "shop"; "order" ] with
          | Some (File _) -> true
          | _ -> false);
        Alcotest.(check bool)
          "pricing" true
          (match resolve [ "shop"; "pricing" ] with
          | Some (File _) -> true
          | _ -> false);
        Alcotest.(check bool)
          "discounts" true
          (match resolve [ "shop"; "internal"; "discounts" ] with
          | Some (File _) -> true
          | _ -> false);
        Alcotest.(check bool)
          "shop is a directory module" true
          (match resolve [ "shop" ] with Some (Dir _) -> true | _ -> false);
        Alcotest.(check bool)
          "internal is a directory module" true
          (match resolve [ "shop"; "internal" ] with
          | Some (Dir _) -> true
          | _ -> false));
    tc "a missing module resolves to nothing" (fun () ->
        let p = discover [ ("shop/order.emo", "") ] in
        Alcotest.(check bool)
          "nope" false
          (match Emo_project.resolve p [ "shop"; "nope" ] with
          | Some _ -> true
          | None -> false));
    tc "a file and directory with one stem collide" (fun () ->
        let p =
          discover [ ("shop/order.emo", ""); ("shop/order/util.emo", "") ]
        in
        Alcotest.(check bool)
          "E5005" true
          (List.mem "E5005" (codes_of (Emo_project.diagnostics p))));
    tc "module paths resolve from the working directory" (fun () ->
        let p = discover [ ("shop/order.emo", "") ] in
        Alcotest.(check bool)
          "elided resolves" true
          (match Emo_project.resolve p [ "shop"; "order" ] with
          | Some (File f) -> String.contains f 'o'
          | _ -> false);
        Alcotest.(check bool)
          "the root itself is the empty-path module" true
          (match Emo_project.resolve p [] with
          | Some (Dir _) -> true
          | _ -> false));
  ]

let load_tests =
  [
    tc "the entry loads modules through qualified paths" (fun () ->
        let output =
          run_entry
            (with_project
               [
                 ( "shop/order.emo",
                   {|def total(n Int64) Int64 {
  return n * 2
}|} );
                 ("shop/checkout.emo", {|println(shop.order.total(21))|});
               ]
               "shop/checkout.emo")
        in
        Alcotest.(check string) "output" "42\n" output);
    tc "aliasing a module is ordinary binding" (fun () ->
        let output =
          run_entry
            (with_project
               [
                 ( "shop/order.emo",
                   {|def total(n Int64) Int64 {
  return n * 2
}|} );
                 ( "shop/checkout.emo",
                   {|const order = shop.order
println(order.total(4))|} );
               ]
               "shop/checkout.emo")
        in
        Alcotest.(check string) "output" "8\n" output);
    tc "a module's items run once even with several accesses" (fun () ->
        let output =
          run_entry
            (with_project
               [
                 ( "shop/order.emo",
                   {|println("loading order")
def total(n Int64) Int64 {
  return n
}|}
                 );
                 ( "shop/checkout.emo",
                   {|println(shop.order.total(1))
println(shop.order.total(2))|}
                 );
               ]
               "shop/checkout.emo")
        in
        Alcotest.(check string) "output" "loading order\n1\n2\n" output);
    tc "a missing member is an error" (fun () ->
        let output =
          run_entry
            (with_project
               [
                 ("shop/order.emo", "");
                 ("shop/checkout.emo", {|println(shop.order.nope)|});
               ]
               "shop/checkout.emo")
        in
        Alcotest.(check bool) "E5004" true (contains_substring output "E5004"));
    tc "an unbound non-module name is still unbound" (fun () ->
        let output =
          run_entry
            (with_project
               [
                 ("shop/order.emo", ""); ("shop/checkout.emo", {|println(nope)|});
               ]
               "shop/checkout.emo")
        in
        Alcotest.(check bool) "E3002" true (contains_substring output "E3002"));
  ]

let privacy_tests =
  [
    tc "internal is reachable from its own subtree" (fun () ->
        let p =
          discover
            [
              ("shop/pricing.emo", {|const rate = shop.internal.discounts.rate|});
              ("shop/internal/discounts.emo", {|const rate = 1|});
            ]
        in
        let _, _, _, errors = Emo_project.check_project p in
        if List.length errors > 0 then
          Alcotest.fail ("codes: " ^ codes_dump errors);
        Alcotest.(check int) "count" 0 (List.length errors));
    tc "internal is rejected outside its subtree, naming both modules"
      (fun () ->
        let p =
          discover
            [
              ("shop/internal/discounts.emo", {|const rate = 1|});
              ("other/thing.emo", {|const rate = shop.internal.discounts.rate|});
            ]
        in
        let _, _, _, errors = Emo_project.check_project p in
        if not (has_code errors "E5001") then
          Alcotest.fail ("codes: " ^ codes_dump errors);
        let message =
          match errors with d :: _ -> d.Diagnostic.message | [] -> ""
        in
        Alcotest.(check bool)
          "names the use site" true
          (contains_substring message "other.thing");
        Alcotest.(check bool)
          "names the internal module" true
          (contains_substring message "shop.internal.discounts"));
    tc "a bare type from an internal module is refused outside its subtree"
      (fun () ->
        let entry =
          with_project
            [
              ( "shop/internal/coupons.emo",
                {|struct Coupon {
  def init(id Int64) {
    self.id = id
  }
}
|}
              );
              ( "shop/pricing.emo",
                {|def price(c shop.internal.coupons.Coupon) Int64 {
  return 7
}|}
              );
              ( "app/main.emo",
                {|def total(c shop.internal.coupons.Coupon) Int64 {
  return 0
}|}
              );
            ]
            "app/main.emo"
        in
        match Emo_project.check_entry ~target:None ~entry_file:entry with
        | ds when has_code ds "E5001" ->
            let hits =
              List.filter (fun d -> d.Diagnostic.code = Some "E5001") ds
            in
            Alcotest.(check int) "single report" 1 (List.length hits);
            let message =
              match hits with d :: _ -> d.Diagnostic.message | [] -> ""
            in
            Alcotest.(check bool)
              "names the use site" true
              (contains_substring message "app.main");
            Alcotest.(check bool)
              "names the declaring module" true
              (contains_substring message "shop.internal.coupons")
        | ds -> Alcotest.fail ("codes: " ^ codes_dump ds));
    tc "an is() target from an internal module is refused outside its subtree"
      (fun () ->
        let entry =
          with_project
            [
              ( "shop/internal/coupons.emo",
                {|struct Coupon {
  def init(id Int64) {
    self.id = id
  }
}
|}
              );
              ( "app/main.emo",
                {|def total(c Int64) Int64 {
  if c.is(shop.internal.coupons.Coupon) {
    return 1
  }
  return 0
}|}
              );
            ]
            "app/main.emo"
        in
        match Emo_project.check_entry ~target:None ~entry_file:entry with
        | ds when has_code ds "E5001" -> ()
        | ds -> Alcotest.fail ("codes: " ^ codes_dump ds));
    tc "a bare type inside its own subtree checks" (fun () ->
        let entry =
          with_project
            [
              ( "shop/internal/coupons.emo",
                {|struct Coupon {
  def init(id Int64) {
    self.id = id
  }
}
|}
              );
              ( "shop/pricing.emo",
                {|def price(c shop.internal.coupons.Coupon) Int64 {
  if c.is(shop.internal.coupons.Coupon) {
    return 7
  }
  return 0
}

const made = shop.internal.coupons.Coupon.new(id: 7)
|}
              );
            ]
            "shop/pricing.emo"
        in
        match Emo_project.check_entry ~target:None ~entry_file:entry with
        | [] -> ()
        | ds -> Alcotest.fail ("codes: " ^ codes_dump ds));
  ]

let cycle_tests =
  [
    tc "a two-module cycle is rejected with the full chain" (fun () ->
        let p =
          discover
            [
              ("a.emo", {|const from_b = other.b.back
const once = 1|});
              ("other/b.emo", {|const back = a.once|});
            ]
        in
        let _, _, _, errors = Emo_project.check_project p in
        if not (has_code errors "E5003") then
          Alcotest.fail ("codes: " ^ codes_dump errors);
        let message =
          match errors with d :: _ -> d.Diagnostic.message | [] -> ""
        in
        Alcotest.(check bool)
          "names the chain" true
          (contains_substring message "->"));
    tc "an acyclic reference graph is silent" (fun () ->
        let p =
          discover
            [
              ("main.emo", {|println(helper.run())|});
              ("helper.emo", {|def run() Int64 {
  return 1
}|});
            ]
        in
        let _, _, _, errors = Emo_project.check_project p in
        Alcotest.(check int) "count" 0 (List.length errors));
    tc "a type-annotation-only cycle is rejected too" (fun () ->
        let p =
          discover
            [
              ( "a.emo",
                {|struct A {
  def init() {
    self.mark = 0
  }
}

def entry(b other.b.B) Int64 {
  return 0
}|}
              );
              ( "other/b.emo",
                {|struct B {
  def init() {
    self.mark = 0
  }
}

def tag(a a.A) Int64 {
  return 0
}|}
              );
            ]
        in
        (* No value reference anywhere — each module's only reference to
           the other is a type annotation, and the annotation still
           closes the chain. *)
        let _, _, _, errors = Emo_project.check_project p in
        if not (has_code errors "E5003") then
          Alcotest.fail ("codes: " ^ codes_dump errors));
    tc "a self-qualified type annotation is not a cycle" (fun () ->
        let p =
          discover
            [
              ( "a.emo",
                {|struct A {
  def init() {
    self.mark = 0
  }
}

def entry(v a.A) Int64 {
  return 0
}|}
              );
            ]
        in
        let _, _, _, errors = Emo_project.check_project p in
        Alcotest.(check int) "count" 0 (List.length errors));
  ]

let cache_tests =
  [
    tc "unchanged modules parse once across all stages" (fun () ->
        let entry =
          with_project
            [
              ("shop/order.emo", {|def total(n Int64) Int64 {
  return n * 2
}|});
              ("shop/checkout.emo", {|println(shop.order.total(21))|});
            ]
            "shop/checkout.emo"
        in
        let p, output =
          let out = Buffer.create 64 in
          Emo_eval.set_output (Buffer.add_string out);
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () ->
              let proj =
                Emo_project.run_entry ~entry_file:entry ~check:true ()
              in
              (proj, Buffer.contents out))
        in
        Alcotest.(check string) "output" "42\n" output;
        (* entry: 1 parse shared by run + check; order.emo: 1 parse shared
           by the load and the check. *)
        Alcotest.(check int) "parses" 2 p.Emo_project.parses);
    tc "changed content invalidates the cache entry" (fun () ->
        ignore (with_project [ ("m.emo", "const x = 1") ] "m.emo");
        let p = Emo_project.discover () in
        let file = Filename.concat p.Emo_project.root "m.emo" in
        let (_ : Emo_support.Diagnostic.t list) =
          Emo_check.check_parsed (Emo_project.parse_cached p file)
        in
        let parses_after_first = p.Emo_project.parses in
        (* rewrite with new content: the cache must miss *)
        let oc = open_out_bin file in
        output_string oc "const x = 2";
        close_out oc;
        let (_ : Emo_support.Diagnostic.t list) =
          Emo_check.check_parsed (Emo_project.parse_cached p file)
        in
        Alcotest.(check int)
          "re-parsed" (parses_after_first + 1) p.Emo_project.parses);
  ]

let shop_golden_tests =
  [
    tc "the shop project runs verbatim from its own directory" (fun () ->
        (* dune materializes the declared examples/ dependency at its
           workspace-relative path, two levels up from this rule's dir. *)
        Sys.chdir (Filename.concat original_cwd "../../examples/shop");
        let out = Buffer.create 64 in
        Emo_eval.set_output (Buffer.add_string out);
        Fun.protect
          ~finally:(fun () ->
            Emo_eval.set_output (fun s ->
                print_string s;
                flush stdout))
          (fun () ->
            ignore (Emo_project.run_entry ~entry_file:"main.emo" ~check:true ()));
        Alcotest.(check string) "output" "42\n15\n" (Buffer.contents out));
  ]

(* The dependency fixture: a directory registry holding one published
   package, and a local project that requires it — the README scenario end
   to end. *)
let write_file path content =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let registry_dir =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "emo-registry-%d" (Unix.getpid ()))
  in
  let pkg_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "json_tools" "2.3.1"))
  in
  write_file
    (Filename.concat pkg_dir "package.emo")
    {|package {
  name = "acme/json_tools"
  version = "2.3.1"
  targets = ["wasm"]
  deps {}
}
|};
  write_file
    (Filename.concat pkg_dir "json_tools.emo")
    {|def parse(s String) String {
  return s
}
|};
  let wasm_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "wasm_tools" "1.0.0"))
  in
  write_file
    (Filename.concat wasm_dir "package.emo")
    {|package {
  name = "acme/wasm_tools"
  version = "1.0.0"
  targets = ["wasm"]
  deps {}
}
|};
  write_file
    (Filename.concat wasm_dir "wasm_tools.emo")
    {|def shrink(n Int64) Int64 {
  return n - 1
}
|};
  let c_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "c_tools" "1.0.0"))
  in
  write_file
    (Filename.concat c_dir "package.emo")
    {|package {
  name = "acme/c_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat c_dir "c_tools.emo")
    {|def halve(n Int64) Int64 {
  return n / 2
}
|};
  (* A package with a submodule and an internal subtree: its body references
     the internal relative to the package root, and a consumer addresses the
     submodule under the short-name prefix. *)
  let nested_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "nested_tools" "1.0.0"))
  in
  write_file
    (Filename.concat nested_dir "package.emo")
    {|package {
  name = "acme/nested_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat nested_dir "nested_tools.emo")
    {|const helper = internal.helper

def scale(n Int64) Int64 {
  return helper.twice(n)
}
|};
  write_file
    (Filename.concat (Filename.concat nested_dir "internal") "helper.emo")
    {|def twice(n Int64) Int64 {
  return n * 2
}
|};
  (* Own-subtree-first fixture: `shadow`'s own submodule `shadow.q` shares a
     short name with the dependency package `q`, so `q.qq()` inside
     `shadow.emo` is ambiguous and must resolve to the package's own
     subtree (100), not the dependency (9). *)
  let shadow_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "shadow" "1.0.0"))
  in
  write_file
    (Filename.concat shadow_dir "package.emo")
    {|package {
  name = "acme/shadow"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat shadow_dir "shadow.emo")
    {|def pick() Int64 {
  return q.qq()
}
|};
  write_file
    (Filename.concat shadow_dir "q.emo")
    {|def qq() Int64 {
  return 100
}
|};
  let q_dir =
    Filename.concat dir (Filename.concat "acme" (Filename.concat "q" "1.0.0"))
  in
  write_file
    (Filename.concat q_dir "package.emo")
    {|package {
  name = "acme/q"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file (Filename.concat q_dir "q.emo") {|def qq() Int64 {
  return 9
}
|};
  (* A declared transitive dependency: `trans_tools` requires `leaf_tools`,
     and an app may declare only `trans_tools`. *)
  let leaf_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "leaf_tools" "1.0.0"))
  in
  write_file
    (Filename.concat leaf_dir "package.emo")
    {|package {
  name = "acme/leaf_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat leaf_dir "leaf_tools.emo")
    {|def leaf() Int64 {
  return 7
}
|};
  let trans_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "trans_tools" "1.0.0"))
  in
  write_file
    (Filename.concat trans_dir "package.emo")
    {|package {
  name = "acme/trans_tools"
  version = "1.0.0"
  targets = ["c"]

  deps {
    "acme/leaf_tools" = "1.0.0"
  }
}
|};
  write_file
    (Filename.concat trans_dir "trans_tools.emo")
    {|import "acme/leaf_tools"

def span() Int64 {
  return leaf_tools.leaf()
}
|};
  (* A package published from a project: its public module is the `main.emo`
     it was written as, with no file named after the short name. *)
  let entry_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "entry_tools" "2.0.0"))
  in
  write_file
    (Filename.concat entry_dir "package.emo")
    {|package {
  name = "acme/entry_tools"
  version = "2.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat entry_dir "main.emo")
    {|def tagged() Int64 {
  return 5
}
|};
  (* The entry file keeps its own name inside the package: a sibling refers to
     the module a consumer's require binds as `main`, the name it was written
     under, and the two spellings are one module. *)
  write_file
    (Filename.concat (Filename.concat entry_dir "test") "smoke.emo")
    {|def smoke() Int64 {
  return main.tagged()
}
|};
  (* A package whose entry file does not check: the consumer sees the fault
     once, not once per spelling its entry file is reachable by. *)
  let broken_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "broken_tools" "1.0.0"))
  in
  write_file
    (Filename.concat broken_dir "package.emo")
    {|package {
  name = "acme/broken_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat broken_dir "main.emo")
    {|def broken() Int64 {
  return missing_thing
}
|};
  (* Both entry files present: `main.emo` is the module a require binds. *)
  let both_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "both_tools" "1.0.0"))
  in
  write_file
    (Filename.concat both_dir "package.emo")
    {|package {
  name = "acme/both_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat both_dir "main.emo")
    {|def pick() Int64 {
  return 1
}
|};
  write_file
    (Filename.concat both_dir "both_tools.emo")
    {|def pick() Int64 {
  return 2
}
|};
  (* A package that reaches a dependency it never declared. *)
  let rogue_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "rogue_tools" "1.0.0"))
  in
  write_file
    (Filename.concat rogue_dir "package.emo")
    {|package {
  name = "acme/rogue_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat rogue_dir "rogue_tools.emo")
    {|def rogue() Int64 {
  return leaf_tools.leaf()
}
|};
  (* A package with native inputs: C and Objective-C sources, a `link`
     library, a framework and a pkg-config module. Its manifest declares
     both native targets, so only the link gate — never target
     resolution — can refuse it. *)
  let native_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "native_tools" "1.0.0"))
  in
  write_file
    (Filename.concat native_dir "package.emo")
    {|package {
  name = "acme/native_tools"
  version = "1.0.0"
  targets = ["c"]
  link = ["m"]
  pkg_config = ["glib-2.0"]
  frameworks = ["AppKit"]
  deps {}
}
|};
  write_file
    (Filename.concat native_dir "native_tools.emo")
    {|foreign def floor(x Float64) Float64 = "emo_native_floor"

def halve_floor(x Float64) Float64 {
  return floor(x / 2.0)
}
|};
  write_file
    (Filename.concat native_dir "shim.c")
    {|#include <math.h>
double emo_native_floor(double x) { return floor(x); }
|};
  write_file
    (Filename.concat native_dir "extra.m")
    {|long emo_native_extra(void) { return 0; }
|};
  (* A package with riscv64 native inputs (EmoOS T3.1): .S sources and
     the image's boot stub and linker script, under the fixed component
     names. Its manifest declares the one target that honors them. *)
  let metal_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "metal_tools" "1.0.0"))
  in
  write_file
    (Filename.concat metal_dir "package.emo")
    {|package {
  name = "acme/metal_tools"
  version = "1.0.0"
  targets = ["riscv64"]
  deps {}
}
|};
  write_file
    (Filename.concat metal_dir "metal_tools.emo")
    {|def idle() Int64 {
  return 0
}
|};
  let metal_native = Filename.concat metal_dir "native" in
  write_file
    (Filename.concat metal_native "switch.S")
    {|    .section .text
    .globl emo_metal_switch
emo_metal_switch:
    ret
|};
  write_file
    (Filename.concat metal_native "runtime.S")
    {|    .section .text
    .globl emo_start
emo_start:
    wfi
    j emo_start
|};
  write_file (Filename.concat metal_dir "link.ld") "ENTRY(emo_start)\n";
  (* Pure Emo declaring riscv64 alone: builds for the metal, and pure Emo is
     also what the interpreter evaluates. *)
  let pure_metal_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "pure_metal" "1.0.0"))
  in
  write_file
    (Filename.concat pure_metal_dir "package.emo")
    {|package {
  name = "acme/pure_metal"
  version = "1.0.0"
  targets = ["riscv64"]
  deps {}
}
|};
  write_file
    (Filename.concat pure_metal_dir "pure_metal.emo")
    {|def answer() Int64 {
  return 42
}
|};
  (* riscv64-only code through a machine door the interpreter refuses. *)
  let metal_mem_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "metal_mem" "1.0.0"))
  in
  write_file
    (Filename.concat metal_mem_dir "package.emo")
    {|package {
  name = "acme/metal_mem"
  version = "1.0.0"
  targets = ["riscv64"]
  deps {}
}
|};
  write_file
    (Filename.concat metal_mem_dir "metal_mem.emo")
    {|def read_word(addr Int64) Int64 {
  return peek64(addr)
}
|};
  (* A package that ships a macro: the macro table's cross-package
     visibility rule (T-53) needs a declared deps entry, and a transitive
     package's macro stays out of reach. *)
  let macro_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "macro_tools" "1.0.0"))
  in
  write_file
    (Filename.concat macro_dir "package.emo")
    {|package {
  name = "acme/macro_tools"
  version = "1.0.0"
  targets = ["c"]
  deps {}
}
|};
  write_file
    (Filename.concat macro_dir "macro_tools.emo")
    {|// #macro
def eq(f Syntax) Syntax {
  const name = Syntax.name(f)
  const fields = Syntax.fields(f)
  const po = Syntax.new_param("other", Syntax.named_type(name))
  var acc = Syntax.lit_bool(true)
  var have = false
  var i = 0
  while i < fields.length() {
    const fname = Syntax.field_name(fields[i])
    const cmp = Syntax.bin_eq(
        Syntax.member(Syntax.self_expr(), fname),
        Syntax.member(Syntax.ident("other"), fname))
    acc = if have { Syntax.bin_and(acc, cmp) } else { cmp }
    have = true
    i = i + 1
  }
  const eq = Syntax.new_def("eq?", [po], Syntax.named_type("Bool"), [
      Syntax.return_stmt(acc)
    ])
  return Syntax.with_methods(f, [eq])
}
|};
  let macro_host_dir =
    Filename.concat dir
      (Filename.concat "acme" (Filename.concat "macro_host" "1.0.0"))
  in
  write_file
    (Filename.concat macro_host_dir "package.emo")
    {|package {
  name = "acme/macro_host"
  version = "1.0.0"
  targets = ["c"]
  deps {
    "acme/macro_tools" = "1.0.0"
  }
}
|};
  write_file
    (Filename.concat macro_host_dir "macro_host.emo")
    {|def host() Int64 {
  return 1
}
|};
  dir

let app_manifest =
  (* The run path resolves dependencies for the `c` target (the T24.1
     flip), so the mechanism fixture deps a package that
     declares it; the gate-refusal tests below use the wasm-only
     json_tools. *)
  {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/c_tools" = "1.0.0"
  }
}
|}

let app_main = {|import "acme/c_tools"
println(c_tools.halve(84))
|}

(* The transitive-dependency app's manifest: one declared root whose own
   manifest requires another package. *)
let trans_app_manifest =
  {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/trans_tools" = "1.0.0"
  }
}
|}

(* An app declaring the transitive-dependency package as its one root. *)
let trans_app () =
  with_project
    [
      ("package.emo", trans_app_manifest);
      ("main.emo", {|import "acme/trans_tools"
println(trans_tools.span())
|});
    ]
    "main.emo"

(* The own-subtree-first shadowing fixture's app: it depends on both the dep
   package `q` and `shadow`, whose own submodule is also named `q`. *)
let shadow_app () =
  with_project
    [
      ( "package.emo",
        {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/shadow" = "1.0.0"
    "acme/q" = "1.0.0"
  }
}
|}
      );
      ("main.emo", {|import "acme/shadow"
println(shadow.pick())
|});
    ]
    "main.emo"

let with_registry f =
  let old = Sys.getenv_opt "EMO_REGISTRY" in
  let old_cache = Sys.getenv_opt "EMO_CACHE_DIR" in
  Unix.putenv "EMO_REGISTRY" registry_dir;
  Unix.putenv "EMO_CACHE_DIR" (Filename.concat registry_dir "cache");
  Fun.protect
    ~finally:(fun () ->
      (match old with Some v -> Unix.putenv "EMO_REGISTRY" v | None -> ());
      match old_cache with
      | Some v -> Unix.putenv "EMO_CACHE_DIR" v
      | None -> ())
    f

let parsed_app_manifest dir =
  let path = Filename.concat dir "package.emo" in
  match
    Emo_pkg.parse_manifest ~file:path ~source:(Emo_project.read_file path)
  with
  | m -> m
  | exception Emo_pkg.Manifest_error d -> Alcotest.fail d.Diagnostic.message

(* ---- deps resolve: the explicit lockfile writer ---- *)

let resolve_tests =
  [
    tc "resolve answers the same entries every time" (fun () ->
        let entry =
          with_project
            [ ("package.emo", app_manifest); ("main.emo", app_main) ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            let first =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Alcotest.(check int) "one entry" 1 (List.length first);
            (* Writing the lockfile is `emo deps resolve`'s explicit job,
               one layer up; a bare resolve answers entries alone. *)
            let second =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Alcotest.(check bool)
              "a second resolve answers the same entries" true (first = second)));
    tc "an unsatisfiable pin fails at resolution" (fun () ->
        let bad =
          String.concat "\n"
            [
              "package {";
              "  name = \"local/app\"";
              "  version = \"0.1.0\"";
              "  targets = [\"c\"]";
              "";
              "  deps {";
              "    \"acme/c_tools\" = \"9.9.9\"";
              "  }";
              "}";
            ]
        in
        let entry =
          with_project
            [ ("package.emo", bad); ("main.emo", app_main) ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            match
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            with
            | _ -> Alcotest.fail "expected the pin to fail"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "an empty manifest resolves to nothing" (fun () ->
        let bare =
          {|package {
  name = "local/bare"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|}
        in
        let entry =
          with_project
            [ ("package.emo", bare); ("main.emo", "println(1)\n") ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            match
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            with
            | entries ->
                Alcotest.(check int) "no entries" 0 (List.length entries)
            | exception Emo_project.Static_errors ds ->
                Alcotest.fail ("codes: " ^ codes_dump ds)));
  ]

let deps_tests =
  [
    tc "the README require scenario runs against a fixture registry" (fun () ->
        let entry =
          with_project
            [ ("package.emo", app_manifest); ("main.emo", app_main) ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "42\n" output;
            (* The first run records the resolution it just established —
               the lockfile `emo deps resolve` would write. *)
            let lock_path = Filename.concat dir Emo_pkg.Lockfile.filename in
            Alcotest.(check bool)
              "the first run writes the lockfile" true
              (Sys.file_exists lock_path);
            let expected =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Alcotest.(check (list string))
              "the run's lockfile is resolve's"
              (Emo_pkg.Lockfile.to_lines expected)
              (match Emo_pkg.Lockfile.read lock_path with
              | Ok entries -> Emo_pkg.Lockfile.to_lines entries
              | Error _ -> [])));
    tc "a damaged lockfile is refused, never overwritten" (fun () ->
        let entry =
          with_project
            [ ("package.emo", app_manifest); ("main.emo", app_main) ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        let lock_path = Filename.concat dir Emo_pkg.Lockfile.filename in
        write_file lock_path "this is not a lockfile\n";
        with_registry (fun () ->
            (match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected a malformed lockfile error"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "names the damage" true
                      (contains_substring d.Diagnostic.message "malformed");
                    Alcotest.(check bool)
                      "prompts regeneration" true
                      (contains_substring d.Diagnostic.message "regenerate")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds)));
            Alcotest.(check string)
              "the damaged file is left as it was" "this is not a lockfile\n"
              (Emo_project.read_file lock_path)));
    tc "a package's main.emo is the module a require binds" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/entry_tools" = "2.0.0"
    "acme/both_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/entry_tools"
import "acme/both_tools"
println(entry_tools.tagged())
println(both_tools.pick())
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            (* main.emo wins over both_tools.emo when a package ships both. *)
            Alcotest.(check string) "output" "5\n1\n" output));
    tc "a dependency's own file reaches its entry module by name" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/entry_tools" = "2.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/entry_tools"
println(entry_tools.tagged())
println(entry_tools.test.smoke.smoke())
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            (* `entry_tools/test/smoke.emo` is mounted with the package and
               checked here: it calls `main.tagged()`, and `main` is the entry
               file the `require` also binds as `entry_tools`. Running it
               exercises the same one-module answer through the loader. *)
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "5\n5\n" output));
    tc "a dependency's uncheckable entry file reports once" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/broken_tools" = "1.0.0"
  }
}
|}
              );
              ("main.emo", {|println(broken_tools.broken())|});
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected `missing_thing` to be undefined"
            | exception Emo_project.Static_errors ds ->
                (* The entry file is one module under two spellings: it is
                   checked once, so its fault is reported once. *)
                Alcotest.(check int)
                  ("one diagnostic, got: " ^ codes_dump ds)
                  1 (List.length ds);
                if not (has_code ds "E4003") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "the lockfile pins the resolution and a run verifies it" (fun () ->
        let entry =
          with_project
            [ ("package.emo", app_manifest); ("main.emo", app_main) ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            let entries =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Alcotest.(check int) "count" 1 (List.length entries);
            (match entries with
            | [ e ] ->
                Alcotest.(check string)
                  "dep" "acme/c_tools" e.Emo_pkg.Lockfile.dep;
                Alcotest.(check string)
                  "version" "1.0.0"
                  (Emo_pkg.Version.to_string e.Emo_pkg.Lockfile.version);
                Alcotest.(check bool)
                  "checksum present" true
                  (String.length e.Emo_pkg.Lockfile.checksum > 0)
            | _ -> ());
            Emo_pkg.Lockfile.write
              ~path:(Filename.concat dir Emo_pkg.Lockfile.filename)
              entries;
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "42\n" output;
            (* A lockfile drifting from the manifest is an error prompting
               explicit regeneration — never a silent re-resolve. *)
            Emo_pkg.Lockfile.write
              ~path:(Filename.concat dir Emo_pkg.Lockfile.filename)
              [
                {
                  Emo_pkg.Lockfile.dep = "acme/c_tools";
                  version =
                    (match Emo_pkg.Version.parse "9.9.9" with
                    | Ok v -> v
                    | Error _ -> assert false);
                  checksum = "x";
                };
              ];
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected a lockfile mismatch error"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "prompts regeneration" true
                      (contains_substring d.Diagnostic.message "regenerate")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "a lockfile recording the closure runs its transitive dep" (fun () ->
        let entry = trans_app () in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            (* The lockfile records the whole resolution: the requirement and
               the package its own manifest pulls in. A run reads both. *)
            let entries =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Alcotest.(check int) "the closure is locked" 2 (List.length entries);
            Emo_pkg.Lockfile.write
              ~path:(Filename.concat dir Emo_pkg.Lockfile.filename)
              entries;
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "7\n" output));
    tc "a lockfile entry the manifest no longer reaches is stale" (fun () ->
        let entry = trans_app () in
        let dir = Filename.dirname entry in
        Sys.chdir dir;
        with_registry (fun () ->
            let entries =
              Emo_project.resolve_deps ~manifest:(parsed_app_manifest dir)
                ~manifest_dir:dir ~target:"c"
            in
            Emo_pkg.Lockfile.write
              ~path:(Filename.concat dir Emo_pkg.Lockfile.filename)
              entries;
            (* The manifest drops the root that pulled `trans_tools` in; the
               lockfile still carries it, and nothing reaches it now. *)
            write_file
              (Filename.concat dir "package.emo")
              {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/leaf_tools" = "1.0.0"
  }
}
|};
            write_file
              (Filename.concat dir "main.emo")
              {|import "acme/leaf_tools"
println(leaf_tools.leaf())
|};
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected a stale lockfile error"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "names the abandoned entry" true
                      (contains_substring d.Diagnostic.message
                         "acme/trans_tools");
                    Alcotest.(check bool)
                      "prompts regeneration" true
                      (contains_substring d.Diagnostic.message "regenerate")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "removing a dep while its require remains is a compile error" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]
  deps {}
}
|}
              );
              ("main.emo", app_main);
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected E5006"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E5006") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "a pin the registry cannot satisfy fails before compiling" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/json_tools" = "9.8.7"
  }
}
|}
              );
              ("main.emo", {|println("plain")|});
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected a resolution error"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "names the dep and the cause" true
                      (contains_substring d.Diagnostic.message
                         "acme/json_tools: no such version")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "a wasm build refuses a package without a wasm build" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["wasm"]

  deps {
    "acme/c_tools" = "1.0.0"
  }
}
|}
              );
              ("main.emo", {|import "acme/c_tools"
println(c_tools.halve(4))
|});
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"wasm"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the wasm gate to refuse"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "names the dep and the target" true
                      (contains_substring d.Diagnostic.message "acme/c_tools"
                      && contains_substring d.Diagnostic.message "wasm")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "a wasm build accepts a package that declares the target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["wasm"]

  deps {
    "acme/wasm_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/wasm_tools"
println(wasm_tools.shrink(4))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"wasm"
                ~profile:"kernel"
            with
            | _ -> ()
            | exception Emo_project.Static_errors ds ->
                Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "a c build refuses a package without a c build" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/json_tools" = "2.3.1"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/json_tools"
println(json_tools.parse("hello"))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"c"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the c gate to refuse"
            | exception Emo_project.Static_errors ds -> (
                match ds with
                | [ d ] ->
                    Alcotest.(check string)
                      "code" "E5007"
                      (match d.Diagnostic.code with Some c -> c | None -> "?");
                    Alcotest.(check bool)
                      "names the dep and the target" true
                      (contains_substring d.Diagnostic.message "acme/json_tools"
                      && contains_substring d.Diagnostic.message "`c`")
                | _ -> Alcotest.fail ("codes: " ^ codes_dump ds))));
    tc "a c build accepts a package that declares the target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/c_tools" = "1.0.0"
  }
}
|}
              );
              ("main.emo", {|import "acme/c_tools"
println(c_tools.halve(8))
|});
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"c"
                ~profile:"kernel"
            with
            | _ -> ()
            | exception Emo_project.Static_errors ds ->
                Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc
      "a package submodule resolves under the short name and its internal is \
       relative" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/nested_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/nested_tools"
println(nested_tools.scale(21))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "42\n" output));
    tc "internal/ stays private across the package boundary" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/nested_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/nested_tools"
println(nested_tools.internal.helper.twice(21))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected E5001"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E5001") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "a package module is not addressable at the top level" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/nested_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/nested_tools"
println(helper.twice(21))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected `helper` to be undefined"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E4003") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "own-subtree-first: a package's own submodule wins over a same-named dep"
      (fun () ->
        let entry = shadow_app () in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "own submodule wins" "100\n" output));
    tc "the IR resolves a shadowed submodule the way the interpreter does"
      (fun () ->
        let entry = shadow_app () in
        with_registry (fun () ->
            let inputs, entry_path, packages, _ =
              Emo_project.compile_inputs ~entry_file:entry ~target:"c"
                ~profile:"kernel"
            in
            let program =
              Emo_ir.lower
                { Emo_ir.modules = inputs; entry = entry_path; packages }
            in
            match
              List.find_opt
                (fun (f : Emo_ir.func) -> f.Emo_ir.fname = "shadow__pick")
                program.Emo_ir.pfuncs
            with
            | None -> Alcotest.fail "the IR has no shadow__pick function"
            | Some f -> (
                match f.Emo_ir.fbody with
                | [
                 Emo_ir.Return_stmt { Emo_ir.desc = Emo_ir.Call { func; _ }; _ };
                ] ->
                    Alcotest.(check string) "call target" "shadow__q__qq" func
                | _ -> Alcotest.fail "unexpected shadow__pick body")));
    tc
      "a declared transitive dependency resolves and its require pairs with \
       its own package" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/trans_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/trans_tools"
println(trans_tools.span())
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "transitive dep resolves" "7\n" output));
    tc "the project cannot reference a transitive dependency it did not declare"
      (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/trans_tools" = "1.0.0"
  }
}
|}
              );
              ("main.emo", {|println(leaf_tools.leaf())|});
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected E5008"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E5008") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
    tc "a package cannot reference a dependency it did not declare" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/rogue_tools" = "1.0.0"
    "acme/leaf_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/rogue_tools"
println(rogue_tools.rogue())
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected E5008"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E5008") then
                  Alcotest.fail ("codes: " ^ codes_dump ds)));
  ]

let sched_tests =
  [
    tc "the own scheduler runs a process program end to end" (fun () ->
        let entry =
          with_project
            [
              ( "main.emo",
                {|def worker(reply_to Pid) Int64 {
  receive {
    n then {
      reply_to <- n * 2
      return halt()
    }
  }
}

const pid = do worker(self_pid())
pid <- 21
receive {
  v then { println(v) }
}
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              ignore
                (Emo_project.run_entry ~entry_file:entry ~check:true
                   ~sched:Emo_project.Own ()))
        in
        Alcotest.(check string) "output" "42\n" output);
    tc "a deadlock surfaces as a static error" (fun () ->
        let entry =
          with_project
            [ ("main.emo", {|receive {
  _ then { println("never") }
}
|}) ]
            "main.emo"
        in
        match
          Emo_project.run_entry ~entry_file:entry ~sched:Emo_project.Own ()
        with
        | _ -> Alcotest.fail "expected E3012"
        | exception Emo_eval.Error d ->
            Alcotest.(check string)
              "code" "E3012"
              (match d.Diagnostic.code with Some c -> c | None -> "?"));
  ]

(* ---- The standard library, exercised for real ----

   The stdlib registry in the workspace serves `net` and `http`; the
   roundtrip runs one program that serves and requests over loopback. *)

(* The stdlib registry rides the build tree next to examples/ (both are
   declared source-tree deps of this rule), so the path is stable from
   the process's original working directory — earlier suites chdir into
   scratch dirs and never come back. *)
let from_original_cwd dir =
  if Filename.is_relative dir then Filename.concat original_cwd dir else dir

let use_workspace_registry () =
  let registry =
    Filename.concat (from_original_cwd "../../stdlib") "registry"
  in
  Unix.putenv "EMO_REGISTRY" registry;
  registry

(* The emo executable under test. Dune relativizes the rule's EMO_EXE
   value against the action's working directory, and the shape depends
   on whether the action ran sandboxed: a sandboxed action carries the
   `../../`-prefixed value (the workspace root's copy, after stripping
   the prefix), while an action that skipped the sandbox carries the
   `./`-prefixed value, computed against _build — the rule dir sits
   three levels under it. Misreading the shape once pointed emo build
   at a file that does not exist and failed every build in the suite
   with a bare shell error, so every reading is tried and the first
   one that exists wins. *)
let emo_exe_path () =
  let sandbox_root =
    let cwd = original_cwd in
    let rec find i =
      if i < 0 then None
      else if
        String.sub cwd 0 (min i (String.length cwd))
        |> String.ends_with ~suffix:"/_build/.sandbox/"
      then Some (String.sub cwd 0 (i - String.length "/_build/.sandbox/" + 1))
      else find (i - 1)
    in
    find (String.length cwd)
  in
  let candidates path =
    if not (Filename.is_relative path) then [ path ]
    else begin
      let from_cwd = [ Filename.concat original_cwd path ] in
      let from_root =
        match sandbox_root with
        | Some root
          when String.length path > 6 && String.sub path 0 6 = "../../" ->
            [
              Filename.concat root (String.sub path 6 (String.length path - 6));
            ]
        | _ -> []
      in
      let from_build =
        if String.length path > 2 && String.sub path 0 2 = "./" then
          [ Filename.concat original_cwd ("../../../" ^ path) ]
        else []
      in
      from_cwd @ from_root @ from_build
    end
  in
  match Sys.getenv_opt "EMO_EXE" with
  | None -> Alcotest.fail "EMO_EXE is not set"
  | Some path -> (
      match List.find_opt Sys.file_exists (candidates path) with
      | Some exe -> exe
      | None ->
          Alcotest.fail
            (Printf.sprintf
               "EMO_EXE (%s) anchors to no existing file (tried %s)" path
               (String.concat "; " (candidates path))))

(* Builds [source] with `emo build` and returns (build output, exit
   status, binary path). Pinned to the c target. *)
let build_binary ?(cclib = []) source name =
  let emo_exe = emo_exe_path () in
  let entry = with_project [ ("main.emo", source) ] "main.emo" in
  let bin = Filename.concat (Filename.dirname entry) name in
  let cclib_args =
    String.concat "" (List.concat_map (fun lib -> [ " --cclib "; lib ]) cclib)
  in
  let out, _, status =
    Emo_test_support.run_cmd
      (Printf.sprintf "exec 2>&1; %s build %s --target c -o %s%s"
         (Filename.quote emo_exe) (Filename.quote entry) (Filename.quote bin)
         cclib_args)
  in
  (out, status, bin)

(* Runs a built binary to completion and returns its output. *)
let run_binary bin =
  let output, _, status = Emo_test_support.run_cmd bin in
  (match status with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED n ->
      Alcotest.fail (Printf.sprintf "binary exited %d: %s" n output)
  | _ -> Alcotest.fail "binary died on a signal");
  output

let build_and_run source name =
  let build_out, status, bin = build_binary source name in
  (match status with
  | Unix.WEXITED 0 -> ()
  | _ -> Alcotest.fail (Printf.sprintf "build failed: %s" build_out));
  run_binary bin

(* The compiled scheduler honors the same rule as the interpreter:
   the root process is the program, so when it has ended a receiver still
   parked is cancelled instead of reported as a system-wide deadlock, and
   work still queued for a spawned process never runs. *)
let compiled_sched_tests =
  [
    tc "the compiled root exiting cancels a parked process" (fun () ->
        Alcotest.(check string)
          "output" "root done\n"
          (build_and_run
             {|def parked() Int64 {
  receive {
    _ then { return 0 }
  }
}

do parked()
println("root done")|}
             "parked-exit"));
    tc "the compiled root exiting drops a runnable process" (fun () ->
        Alcotest.(check string)
          "output" "root done\n"
          (build_and_run
             {|def work(n Int64) Int64 {
  for var i = 0; i < n; i = i + 1 { println(i) }
  return 0
}

do work(5)
println("root done")|}
             "runnable-exit"));
  ]

(* A stand-in HTTP proxy in Emo for the client's proxy route: a plain
   http request is answered with what the proxy saw, and a CONNECT
   request opens a tunnel relayed both ways. *)
let stand_in_proxy =
  {|// One direction of a tunnel: every byte from `from` to `to`, until
// the peer closes `from`. Each connection is closed by the process
// parked reading it — closing it from the other direction would pull
// the socket out from under that reader.
def relay(from TcpConn, to TcpConn) Int64 {
  case from.read_exactly(1) {
    (R.error, _) then {
      from.close()
      return 0
    }
    (R.ok, byte) then {
      case to.write(byte) {
        (R.error, _) then {
          from.close()
          return 0
        }
        (R.ok, _) then { return relay(from, to) }
      }
    }
  }
}

// The request head: its lines up to the blank one.
def read_head(conn TcpConn, acc Array[String]) Array[String] {
  const (R.ok, line) = conn.read_line()
  if line == "" {
    return acc
  }
  return read_head(conn, acc.append(line))
}

// A header line's value among the head's lines — "" when absent.
def head_value(lines Array[String], name String, i Int64) String {
  if i >= lines.length() {
    return ""
  }
  const line = lines[i]
  if line.starts_with?(name) {
    return line.substring(name.length(), line.length() - name.length())
  }
  return head_value(lines, name, i + 1)
}

// One proxied connection: a plain http request carries its absolute
// target to the proxy, which answers with what it saw; a CONNECT
// request opens the tunnel and relays both ways.
def proxy_connection(client TcpConn) Int64 {
  const lines = read_head(client, [])
  const parts = lines[0].split(" ")
  if parts[0] == "CONNECT" {
    const authority = parts[1]
    const colon = authority.index_of(":")
    const host = authority.substring(0, colon)
    const port = authority.substring(colon + 1, authority.length() - colon - 1).to_int64()
    case net.connect(host, port, 5.0) {
      (R.error, _) then {
        client.write("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
        client.close()
        return 0
      }
      (R.ok, target) then {
        client.write("HTTP/1.1 200 Connection established\r\n\r\n")
        do relay(client, target)
        return relay(target, client)
      }
    }
  }
  var body = ""
  const length = head_value(lines, "Content-Length:", 1).trim().to_int64()
  if length > 0 {
    const (R.ok, read) = client.read_exactly(length)
    body = read
  }
  const seen = "proxied " + parts[0] + " " + parts[1] + " | host=" + head_value(lines, "Host:", 1).trim() + " | body=" + body
  client.write("HTTP/1.1 200 OK\r\nContent-Length: " + seen.length().to_string() + "\r\nConnection: close\r\n\r\n" + seen)
  client.close()
  return 0
}

def proxy_loop(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, _) then { return 0 }
    (R.ok, client) then {
      do proxy_connection(client)
      return proxy_loop(listener)
    }
  }
}|}

(* A program holding the stand-in proxy's defs and a TLS origin behind
   it, followed by the client script — which is handed the CA the
   origin's certificate chains to. *)
let proxied_program client_script =
  let fixtures = from_original_cwd "../../test/emo_sched/fixtures" in
  let fixture name = Filename.concat fixtures name in
  Printf.sprintf
    {|import "httpd"
import "http"
import "net"

%s

const (R.ok, origin) = net.listen_tls("127.0.0.1", 0, "%s", "%s")

const server = httpd.serve(origin) -> (req httpd.Request) {
  return httpd.response(200, [], "origin saw " + req.method + " " + req.body)
}

%s
|}
    stand_in_proxy
    (fixture "tls-server-cert.pem")
    (fixture "tls-server-key.pem")
    (client_script (fixture "tls-ca.pem"))

(* Two more stands-in, on the stand-in proxy's `read_head`, for a
   client's timeout: one that reads the request and never answers, one
   that answers after a slow beat. The stall's connection parks until
   the client gives up and closes it. `masked` swaps a listener's port
   for a fixed word — the port is the machine's to pick, the text
   around it is what a run can pin. *)
let timeout_stands_in =
  {|def masked(text String, port_text String) String {
  const at = text.index_of(port_text)
  const after = at + port_text.length()
  return text.substring(0, at) + "PORT" + text.substring(after, text.length() - after)
}

// The whole request — its head, then the body the head's
// Content-Length names. A stand-in reads all of it before it parks or
// answers: a body left unread meets the client's close as a half line,
// the error `read_head` does not survive.
def read_request(client TcpConn) Array[String] {
  const lines = read_head(client, [])
  const length = head_value(lines, "Content-Length:", 1).trim().to_int64()
  if length > 0 {
    const (R.ok, _) = client.read_exactly(length)
  }
  return lines
}

// Takes the request and never answers: the connection parks until the
// client gives up and closes it.
def stall_connection(client TcpConn) Int64 {
  const lines = read_request(client)
  case client.read_exactly(1) {
    (R.error, _) then {
      client.close()
      return 0
    }
    (R.ok, _) then { return stall_connection(client) }
  }
}

def stall_loop(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, _) then { return 0 }
    (R.ok, client) then {
      do stall_connection(client)
      return stall_loop(listener)
    }
  }
}

// Answers after a slow beat.
def slow_connection(client TcpConn) Int64 {
  const lines = read_request(client)
  time.sleep(0.6)
  client.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nslow")
  client.close()
  return 0
}

def slow_loop(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, _) then { return 0 }
    (R.ok, client) then {
      do slow_connection(client)
      return slow_loop(listener)
    }
  }
}|}

(* A program holding the stand-in proxy's defs and the two timeout
   stands-in, with the clock the slow one waits on. *)
let timed_program client_script =
  Printf.sprintf {|import "http"
import "net"
import "time"

%s

%s

%s
|}
    stand_in_proxy timeout_stands_in client_script

let stdlib_http_tests =
  [
    tc "an http server and client round-trip on localhost" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "roundtrip"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                {|import "httpd"
import "http"
import "net"

const (R.ok, listener) = net.listen("127.0.0.1", 0)

const server = httpd.serve(listener) -> (req httpd.Request) {
  return httpd.response(200, [], "hello from emo")
}

case http.get("http://127.0.0.1:" + listener.port().to_string() + "/hello", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then {
    println(resp.body)
    println(resp.status)
  }
}
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" "hello from emo\n200\n" output);
    tc "a client chains with_header into its requests" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "client_headers"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                {|import "httpd"
import "http"
import "net"

const (R.ok, listener) = net.listen("127.0.0.1", 0)

const server = httpd.serve(listener) -> (req httpd.Request) {
  const seen = req.header("Authorization") + "|" + req.header("X-Trace") + "|" + req.header("X-Extra") + "|" + req.header_all("Authorization").length().to_string()
  return httpd.response(200, [], seen)
}

const url = "http://127.0.0.1:" + listener.port().to_string() + "/headers"
const base = http.with_header("Authorization", "Bearer old").with_header("X-Trace", "trace-1")
const client = base.with_header("authorization", "Bearer new").with_header("X-Extra", "extra-1").with_timeout(5.0)

case client.get(url, {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case client.post(url, "payload") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case client.request("GET", url, [("x-trace", "call-trace"), ("Authorization", "Bearer call")], "", 5.0) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case base.get(url, {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case http.with_header("X-Trace", "direct").with_header("Authorization", "direct-auth").get(url, {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "Bearer new|trace-1|extra-1|1\n\
           Bearer new|trace-1|extra-1|1\n\
           Bearer call|call-trace|extra-1|1\n\
           Bearer old|trace-1||1\n\
           direct-auth|direct||1\n"
          output);
    tc "get appends encoded query params to the request url" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "client_query_params"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                {|import "httpd"
import "http"
import "net"

const (R.ok, listener) = net.listen("127.0.0.1", 0)

const server = httpd.serve(listener) -> (req httpd.Request) {
  var q = "-"
  if req.query.has("q") { q = req.query.get("q") }
  return httpd.response(200, [], req.target + "|" + req.header("X-Tag") + "|" + q)
}

const base = "http://127.0.0.1:" + listener.port().to_string()
const params = Map.new(("q", "a b&c=1+2%"), ("page", "2"), ("empty", ""))

case http.get(base + "/search", params) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

const client = http.with_header("X-Tag", "tagged").with_timeout(5.0)
case client.get(base + "/search?fixed=1&", Map.new(("q", "hello world"), ("next", "a/b?c"))) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case client.get(base + "/plain?x=1", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case http.get(base + "/search?#frag", Map.new(("a", "1"))) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}

case http.get(base, Map.new(("root", "1"))) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.body) }
}
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "/search?q=a+b%26c%3D1%2B2%25&page=2&empty=||a b&c=1+2%\n\
           /search?fixed=1&q=hello+world&next=a%2Fb%3Fc|tagged|hello world\n\
           /plain?x=1|tagged|-\n\
           /search?a=1#frag||-\n\
           /?root=1||-\n"
          output);
    tc "an https server and client round-trip on localhost" (fun () ->
        use_workspace_registry () |> ignore;
        let fixtures = from_original_cwd "../../test/emo_sched/fixtures" in
        let fixture name = Filename.concat fixtures name in
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "tls_roundtrip"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                Printf.sprintf
                  {|import "httpd"
import "http"
import "net"

const (R.ok, listener) = net.listen_tls("127.0.0.1", 0, "%s", "%s")

const server = httpd.serve(listener) -> (req httpd.Request) {
  return httpd.response(200, [("Content-Type", "text/plain")], "hello over https")
}

const options = net.tls_client_options().with_ca_file("%s")
case http.request_with("GET", "https://localhost:" + listener.port().to_string() + "/hello", [], "", 5.0, options) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then {
    println(resp.body)
    println(resp.status)
  }
}
|}
                  (fixture "tls-server-cert.pem")
                  (fixture "tls-server-key.pem")
                  (fixture "tls-ca.pem") );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" "hello over https\n200\n" output);
    tc "a client from with_proxy sends plain http through the proxy" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "proxied_plain"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                proxied_program (fun _ca ->
                    {|const (R.ok, proxy_listener) = net.listen("127.0.0.1", 0)
do proxy_loop(proxy_listener)

const proxy = "http://127.0.0.1:" + proxy_listener.port().to_string()
// A port nobody listens on: only the proxy can answer.
const plain = "http://127.0.0.1:1/hello"

case http.with_proxy(proxy).get(plain, {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}

const client = http.with_proxy(proxy)

case client.post(plain, "hello") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}

case client.put(plain, "put-body") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}

case client.delete(plain) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}

case client.request("PATCH", plain, [], "patch-body", 5.0) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}
|})
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "200 proxied GET http://127.0.0.1:1/hello | host=127.0.0.1:1 | body=\n\
           200 proxied POST http://127.0.0.1:1/hello | host=127.0.0.1:1 | \
           body=hello\n\
           200 proxied PUT http://127.0.0.1:1/hello | host=127.0.0.1:1 | \
           body=put-body\n\
           200 proxied DELETE http://127.0.0.1:1/hello | host=127.0.0.1:1 | \
           body=\n\
           200 proxied PATCH http://127.0.0.1:1/hello | host=127.0.0.1:1 | \
           body=patch-body\n"
          output);
    tc "a client from with_proxy tunnels https through the proxy" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "proxied_tls"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                proxied_program (fun ca ->
                    Printf.sprintf
                      {|const (R.ok, proxy_listener) = net.listen("127.0.0.1", 0)
do proxy_loop(proxy_listener)

const client = http.with_proxy("http://127.0.0.1:" + proxy_listener.port().to_string())
const tls = net.tls_client_options().with_ca_file("%s")

case client.request_with("POST", "https://localhost:" + origin.port().to_string() + "/hello", [], "over tls", 5.0, tls) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status.to_string() + " " + resp.body) }
}|}
                      ca) );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" "200 origin saw POST over tls\n" output);
    tc "a client from with_proxy refuses an empty proxy" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "proxied_refused"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "httpd" = "0.1.0"
    "http" = "0.1.0"
    "net" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                proxied_program (fun _ca ->
                    {|case http.with_proxy("").get("http://127.0.0.1:1/hello", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println("unexpected ok") }
}

case http.with_proxy("socks5://127.0.0.1:1").get("http://127.0.0.1:1/hello", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println("unexpected ok") }
}
|})
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "request failed: http: a client from with_proxy needs a proxy url\n\
           request failed: http: only http:// proxies are supported, got \
           `socks5://127.0.0.1:1`\n"
          output);
    tc "websocket connect_url through with_proxy tunnels ws over CONNECT"
      (fun () ->
        use_workspace_registry () |> ignore;
        let ws_origins =
          {|def ws_echo_loop(ws websocket.Websocket) {
  case ws.recv_message() {
    (R.error, _) then { }
    (R.ok, text) then {
      case ws.send_text("echo: " + text) {
        (R.error, _) then { }
        (R.ok, _) then { ws_echo_loop(ws) }
      }
    }
  }
}

def ws_origin_conn(conn TcpConn) {
  case websocket.accept(conn) {
    (R.error, _) then { }
    (R.ok, ws) then { ws_echo_loop(ws) }
  }
}

def ws_origin_loop(listener TcpListener) {
  while true {
    case listener.accept() {
      (R.error, _) then { }
      (R.ok, conn) then { ws_origin_conn(conn) }
    }
  }
}

def ws_read_head(conn TcpConn, acc Array[String]) Array[String] {
  const (R.ok, line) = conn.read_line()
  if line == "" {
    return acc
  }
  return ws_read_head(conn, acc.append(line))
}

def ws_relay(from TcpConn, to TcpConn) Int64 {
  case from.read_exactly(1) {
    (R.error, _) then {
      from.close()
      return 0
    }
    (R.ok, byte) then {
      case to.write(byte) {
        (R.error, _) then {
          from.close()
          return 0
        }
        (R.ok, _) then { return ws_relay(from, to) }
      }
    }
  }
}

def ws_proxy_conn(client TcpConn) Int64 {
  const lines = ws_read_head(client, [])
  if lines.length() == 0 {
    client.close()
    return 0
  }
  const parts = lines[0].split(" ")
  if parts.length() < 2 || parts[0] != "CONNECT" {
    client.write("HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n")
    client.close()
    return 0
  }
  const authority = parts[1]
  const colon = authority.index_of(":")
  const host = authority.substring(0, colon)
  const port = authority.substring(colon + 1, authority.length() - colon - 1).to_int64()
  case net.connect(host, port, 5.0) {
    (R.error, _) then {
      client.write("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
      client.close()
      return 0
    }
    (R.ok, target) then {
      println("proxy saw CONNECT")
      client.write("HTTP/1.1 200 Connection established\r\n\r\n")
      do ws_relay(client, target)
      return ws_relay(target, client)
    }
  }
}

def ws_proxy_loop(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, _) then { return 0 }
    (R.ok, client) then {
      do ws_proxy_conn(client)
      return ws_proxy_loop(listener)
    }
  }
}
|}
        in
        let manifest =
          {|package {
  name = "ws_proxied_ws"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
    "websocket" = "0.1.0"
  }
}|}
        in
        let source =
          "import \"net\"\nimport \"websocket\"\n\n" ^ ws_origins
          ^ {|
const (R.ok, origin) = net.listen("127.0.0.1", 0)
do ws_origin_loop(origin)
const (R.ok, proxy_listener) = net.listen("127.0.0.1", 0)
do ws_proxy_loop(proxy_listener)

const proxy_client = websocket.with_proxy("127.0.0.1", proxy_listener.port())
case proxy_client.connect_url("ws://127.0.0.1:" + origin.port().to_string() + "/ws/v5/public?x=1", 5.0) {
  (R.error, why) then { println("ws url failed: ${why}") }
  (R.ok, ws) then {
    case ws.send_text("url over proxy") {
      (R.error, why) then { println("send failed: ${why}") }
      (R.ok, _) then {
        case ws.recv_message() {
          (R.error, why) then { println("recv failed: ${why}") }
          (R.ok, back) then { println(back) }
        }
      }
    }
    ws.close()
  }
}

case proxy_client.connect("127.0.0.1", origin.port(), "/direct", 5.0) {
  (R.error, why) then { println("host connect failed: ${why}") }
  (R.ok, ws) then {
    case ws.send_text("connect over proxy") {
      (R.error, why) then { println("send failed: ${why}") }
      (R.ok, _) then {
        case ws.recv_message() {
          (R.error, why) then { println("recv failed: ${why}") }
          (R.ok, back) then { println(back) }
        }
      }
    }
    ws.close()
  }
}
|}
        in
        let entry =
          with_project
            [ ("package.emo", manifest); ("main.emo", source) ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "proxy saw CONNECT\n\
           echo: url over proxy\n\
           proxy saw CONNECT\n\
           echo: connect over proxy\n"
          output);
    tc "websocket connect_url through with_proxy tunnels wss inside TLS"
      (fun () ->
        use_workspace_registry () |> ignore;
        let fixtures = from_original_cwd "../../test/emo_sched/fixtures" in
        let fixture name = Filename.concat fixtures name in
        let ws_origins =
          {|def ws_echo_loop(ws websocket.Websocket) {
  case ws.recv_message() {
    (R.error, _) then { }
    (R.ok, text) then {
      case ws.send_text("echo: " + text) {
        (R.error, _) then { }
        (R.ok, _) then { ws_echo_loop(ws) }
      }
    }
  }
}

def ws_origin_conn(conn TcpConn) {
  case websocket.accept(conn) {
    (R.error, _) then { }
    (R.ok, ws) then { ws_echo_loop(ws) }
  }
}

def ws_origin_loop(listener TcpListener) {
  while true {
    case listener.accept() {
      (R.error, _) then { }
      (R.ok, conn) then { ws_origin_conn(conn) }
    }
  }
}

def ws_read_head(conn TcpConn, acc Array[String]) Array[String] {
  const (R.ok, line) = conn.read_line()
  if line == "" {
    return acc
  }
  return ws_read_head(conn, acc.append(line))
}

def ws_relay(from TcpConn, to TcpConn) Int64 {
  case from.read_exactly(1) {
    (R.error, _) then {
      from.close()
      return 0
    }
    (R.ok, byte) then {
      case to.write(byte) {
        (R.error, _) then {
          from.close()
          return 0
        }
        (R.ok, _) then { return ws_relay(from, to) }
      }
    }
  }
}

def ws_proxy_conn(client TcpConn) Int64 {
  const lines = ws_read_head(client, [])
  if lines.length() == 0 {
    client.close()
    return 0
  }
  const parts = lines[0].split(" ")
  const authority = parts[1]
  const colon = authority.index_of(":")
  const host = authority.substring(0, colon)
  const port = authority.substring(colon + 1, authority.length() - colon - 1).to_int64()
  case net.connect(host, port, 5.0) {
    (R.error, _) then {
      client.write("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
      client.close()
      return 0
    }
    (R.ok, target) then {
      println("proxy saw CONNECT")
      client.write("HTTP/1.1 200 Connection established\r\n\r\n")
      do ws_relay(client, target)
      return ws_relay(target, client)
    }
  }
}

def ws_proxy_loop(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, _) then { return 0 }
    (R.ok, client) then {
      do ws_proxy_conn(client)
      return ws_proxy_loop(listener)
    }
  }
}
|}
        in
        let manifest =
          {|package {
  name = "ws_proxied_wss"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
    "websocket" = "0.1.0"
  }
}|}
        in
        let source =
          Printf.sprintf
            "import \"net\"\n\
             import \"websocket\"\n\n\
             %s\n\
             const (R.ok, origin) = net.listen_tls(\"127.0.0.1\", 0, \"%s\", \
             \"%s\")\n\
             do ws_origin_loop(origin)\n\
             const (R.ok, proxy_listener) = net.listen(\"127.0.0.1\", 0)\n\
             do ws_proxy_loop(proxy_listener)\n\
             case websocket.with_proxy(\"127.0.0.1\", \
             proxy_listener.port()).connect_url(\"wss://localhost:\" + \
             origin.port().to_string() + \"/ws/v5/public\", 5.0) {\n\
             (R.error, why) then { println(\"wss failed: ${why}\") }\n\
             (R.ok, ws) then {\n\
             case ws.send_text(\"wss tunneled\") {\n\
             (R.error, why) then { println(\"send failed: ${why}\") }\n\
             (R.ok, _) then {\n\
             case ws.recv_message() {\n\
             (R.error, why) then { println(\"recv failed: ${why}\") }\n\
             (R.ok, back) then { println(back) }\n\
             }\n\
             }\n\
             }\n\
             ws.close()\n\
             }\n\
             }\n"
            ws_origins
            (fixture "tls-server-cert.pem")
            (fixture "tls-server-key.pem")
        in
        let entry =
          with_project
            [ ("package.emo", manifest); ("main.emo", source) ]
            "main.emo"
        in
        let previous_ca = Sys.getenv_opt "SSL_CERT_FILE" in
        Unix.putenv "SSL_CERT_FILE" (fixture "tls-ca.pem");
        let output =
          Fun.protect
            ~finally:(fun () ->
              match previous_ca with
              | Some v -> Unix.putenv "SSL_CERT_FILE" v
              | None -> ( try Unix.putenv "SSL_CERT_FILE" "" with _ -> ()))
            (fun () ->
              capture_output (fun () ->
                  match
                    Emo_project.run_entry ~entry_file:entry ~check:true
                      ~sched:Emo_project.Own ()
                  with
                  | _project -> ()
                  | exception Emo_project.Static_errors ds ->
                      Alcotest.fail
                        (String.concat "\n"
                           (List.map
                              (fun d ->
                                Printf.sprintf "%s at %s: %s"
                                  (match d.Emo_support.Diagnostic.code with
                                  | Some c -> c
                                  | None -> "?")
                                  (Emo_support.Span.to_string
                                     d.Emo_support.Diagnostic.span)
                                  d.Emo_support.Diagnostic.message)
                              ds))))
        in
        Alcotest.(check string)
          "output" "proxy saw CONNECT\necho: wss tunneled\n" output);
    tc "websocket with_proxy validates its route and CONNECT refusals"
      (fun () ->
        use_workspace_registry () |> ignore;
        let source =
          {|import "net"
import "websocket"

def refuse_conn(client TcpConn) {
  case client.read_line() {
    (R.error, _) then { client.close() }
    (R.ok, _) then {
      while true {
        case client.read_line() {
          (R.error, _) then { break }
          (R.ok, line) then {
            if line == "" {
              break
            }
          }
        }
      }
      client.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
      client.close()
    }
  }
}

def refuse_loop(listener TcpListener) {
  while true {
    case listener.accept() {
      (R.error, _) then { }
      (R.ok, client) then { refuse_conn(client) }
    }
  }
}

const (R.ok, refuse_listener) = net.listen("127.0.0.1", 0)
do refuse_loop(refuse_listener)

const bad_calls = [
  websocket.with_proxy("", 7892),
  websocket.with_proxy("127.0.0.1", 0),
  websocket.with_proxy("http://127.0.0.1", 7892)
]
for var i = 0; i < bad_calls.length(); i = i + 1 {
  case bad_calls[i].connect_url("wss://example.com/ws", 1.0) {
    (R.error, why) then { println(why) }
    (R.ok, ws) then { println("unexpected connect") }
  }
}

case websocket.with_proxy("127.0.0.1", refuse_listener.port()).connect_url("ws://127.0.0.1:1/ws", 2.0) {
  (R.error, why) then { println(why) }
  (R.ok, ws) then { println("unexpected connect") }
}
|}
        in
        let manifest =
          {|package {
  name = "ws_proxy_refusals"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
    "websocket" = "0.1.0"
  }
}|}
        in
        let entry =
          with_project
            [ ("package.emo", manifest); ("main.emo", source) ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "websocket: with_proxy needs a proxy host\n\
           websocket: invalid proxy port 0\n\
           websocket: with_proxy takes a bare proxy host without a scheme\n\
           websocket: the proxy refused CONNECT to 127.0.0.1:1 (status 403)\n"
          output);
    tc "a client from with_timeout gives up on its four short calls" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "client_timeout"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "http" = "0.1.0"
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                timed_program
                  {|const (R.ok, stall_listener) = net.listen("127.0.0.1", 0)
do stall_loop(stall_listener)

const stall = "http://127.0.0.1:" + stall_listener.port().to_string()
const port_text = stall_listener.port().to_string()
// A port nobody listens on: only the proxy can answer.
const plain = "http://127.0.0.1:1/hello"

case http.with_proxy(stall).with_timeout(0.1).get(plain, {}) {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

const client = http.with_proxy(stall).with_timeout(0.1)

case client.post(plain, "hello") {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

case client.put(plain, "put-body") {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

case client.delete(plain) {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n"
          output);
    tc "with_timeout answers a new client, and a call's own timeout decides"
      (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "client_timeout_scope"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "http" = "0.1.0"
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                timed_program
                  {|const (R.ok, slow_listener) = net.listen("127.0.0.1", 0)
do slow_loop(slow_listener)
const (R.ok, stall_listener) = net.listen("127.0.0.1", 0)
do stall_loop(stall_listener)

const slow = "http://127.0.0.1:" + slow_listener.port().to_string()
const slow_port = slow_listener.port().to_string()
const stall = "http://127.0.0.1:" + stall_listener.port().to_string()
const stall_port = stall_listener.port().to_string()
const plain = "http://127.0.0.1:1/hello"

const base = http.with_proxy(slow)
const quick = base.with_timeout(0.1)

case quick.get(plain, {}) {
  (R.error, why) then { println("quick get: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("quick get: " + resp.status.to_string() + " " + resp.body) }
}

// The slow proxy answers inside 5.0 and outside 0.1: the call's own
// argument decides, whatever the client carries.
case quick.request("GET", plain, [], "", 5.0) {
  (R.error, why) then { println("quick request 5.0: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("quick request 5.0: " + resp.status.to_string() + " " + resp.body) }
}

case base.get(plain, {}) {
  (R.error, why) then { println("base get: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("base get: " + resp.status.to_string() + " " + resp.body) }
}

// 60.0 on the client, 0.1 on the call, against the stall: the call's
// 0.1 ends it.
case http.with_proxy(stall).with_timeout(60.0).request("GET", plain, [], "", 0.1) {
  (R.error, why) then { println("patient request 0.1: " + masked(why, stall_port)) }
  (R.ok, resp)   then { println("patient request 0.1: unexpected ok") }
}|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "quick get: timed out reading a line from 127.0.0.1:PORT\n\
           quick request 5.0: 200 slow\n\
           base get: 200 slow\n\
           patient request 0.1: timed out reading a line from 127.0.0.1:PORT\n"
          output);
    tc "a client from http.with_timeout gives up on its four short calls"
      (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "unbound_timeout"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "http" = "0.1.0"
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                timed_program
                  {|const (R.ok, stall_listener) = net.listen("127.0.0.1", 0)
do stall_loop(stall_listener)

// The origin itself takes the request and never answers.
const origin = "http://127.0.0.1:" + stall_listener.port().to_string() + "/hello"
const port_text = stall_listener.port().to_string()

case http.with_timeout(0.1).get(origin, {}) {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

const client = http.with_timeout(0.1)

case client.post(origin, "hello") {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

case client.put(origin, "put-body") {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}

case client.delete(origin) {
  (R.error, why) then { println("request failed: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("unexpected ok") }
}|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n\
           request failed: timed out reading a line from 127.0.0.1:PORT\n"
          output);
    tc
      "a client from http.with_timeout goes direct even with a proxy in the \
       environment" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "env_direct"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "http" = "0.1.0"
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                timed_program
                  {|const (R.ok, stall_listener) = net.listen("127.0.0.1", 0)
do stall_loop(stall_listener)

// The origin takes the request and never answers, and the environment
// names a proxy at a port nobody listens on: the timeout names the
// origin's port, so the request went direct — the environment's proxy
// was ignored.
const origin = "http://127.0.0.1:" + stall_listener.port().to_string() + "/hello"
const port_text = stall_listener.port().to_string()
const client = http.with_timeout(5.0)

case client.get(origin, {}) {
  (R.error, why) then { println("get: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("get: unexpected ok") }
}

case client.request("POST", origin, [], "hello", 5.0) {
  (R.error, why) then { println("request: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("request: unexpected ok") }
}

case client.request_with("PUT", origin, [], "", 5.0, net.tls_client_options()) {
  (R.error, why) then { println("request_with: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("request_with: unexpected ok") }
}

case client.with_timeout(5.0).get(origin, {}) {
  (R.error, why) then { println("again: " + masked(why, port_text)) }
  (R.ok, resp)   then { println("again: unexpected ok") }
}|}
              );
            ]
            "main.emo"
        in
        (* The environment still names a proxy for this run — the
           variables are swapped in and put back after it — and all four
           calls must go direct through it anyway. *)
        let settings = [ "http_proxy"; "no_proxy"; "NO_PROXY" ] in
        let saved =
          List.map (fun name -> (name, Sys.getenv_opt name)) settings
        in
        let restore () =
          List.iter
            (fun (name, value) ->
              Unix.putenv name (Option.value value ~default:""))
            saved
        in
        Fun.protect ~finally:restore (fun () ->
            Unix.putenv "http_proxy" "http://127.0.0.1:1";
            Unix.putenv "no_proxy" "";
            Unix.putenv "NO_PROXY" "";
            let output =
              capture_output (fun () ->
                  match
                    Emo_project.run_entry ~entry_file:entry ~check:true
                      ~sched:Emo_project.Own ()
                  with
                  | _project -> ()
                  | exception Emo_project.Static_errors ds ->
                      Alcotest.fail
                        (String.concat "\n"
                           (List.map
                              (fun d ->
                                Printf.sprintf "%s at %s: %s"
                                  (match d.Emo_support.Diagnostic.code with
                                  | Some c -> c
                                  | None -> "?")
                                  (Emo_support.Span.to_string
                                     d.Emo_support.Diagnostic.span)
                                  d.Emo_support.Diagnostic.message)
                              ds)))
            in
            Alcotest.(check string)
              "output"
              "get: timed out reading a line from 127.0.0.1:PORT\n\
               request: timed out reading a line from 127.0.0.1:PORT\n\
               request_with: timed out reading a line from 127.0.0.1:PORT\n\
               again: timed out reading a line from 127.0.0.1:PORT\n"
              output));
    tc
      "with_timeout on a client from http.with_timeout keeps its route, and a \
       call's own timeout decides" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "unbound_timeout_scope"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "http" = "0.1.0"
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
              );
              ( "main.emo",
                timed_program
                  {|const (R.ok, slow_listener) = net.listen("127.0.0.1", 0)
do slow_loop(slow_listener)
const (R.ok, stall_listener) = net.listen("127.0.0.1", 0)
do stall_loop(stall_listener)

const slow = "http://127.0.0.1:" + slow_listener.port().to_string()
const slow_port = slow_listener.port().to_string()
const stall = "http://127.0.0.1:" + stall_listener.port().to_string()
const stall_port = stall_listener.port().to_string()

const base = http.with_timeout(60.0)
const quick = base.with_timeout(0.1)

case quick.get(slow, {}) {
  (R.error, why) then { println("quick get: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("quick get: " + resp.status.to_string() + " " + resp.body) }
}

// The slow origin answers inside 5.0 and outside 0.1: the call's own
// argument decides, whatever the client carries.
case quick.request("GET", slow, [], "", 5.0) {
  (R.error, why) then { println("quick request 5.0: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("quick request 5.0: " + resp.status.to_string() + " " + resp.body) }
}

case base.get(slow, {}) {
  (R.error, why) then { println("base get: " + masked(why, slow_port)) }
  (R.ok, resp)   then { println("base get: " + resp.status.to_string() + " " + resp.body) }
}

// 60.0 on the client, 0.1 on the call, against the stall: the call's
// 0.1 ends it.
case http.with_timeout(60.0).request("GET", stall, [], "", 0.1) {
  (R.error, why) then { println("patient request 0.1: " + masked(why, stall_port)) }
  (R.ok, resp)   then { println("patient request 0.1: unexpected ok") }
}|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "quick get: timed out reading a line from 127.0.0.1:PORT\n\
           quick request 5.0: 200 slow\n\
           base get: 200 slow\n\
           patient request 0.1: timed out reading a line from 127.0.0.1:PORT\n"
          output);
    tc "the http_roundtrip example runs through the committed lockfile"
      (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let entry = Filename.concat examples "http_roundtrip/main.emo" in
        (* The root is where the compiler stands: the example's own
           directory, which is the package the entry belongs to. *)
        Sys.chdir (Filename.concat examples "http_roundtrip");
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string)
          "output"
          "hello from emo\n\
           200\n\
           request failed: cannot resolve host `256.256.256.256`\n"
          output);
    tc "the valkey_demo example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "valkey_demo" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the websocket_demo example runs through the committed lockfile"
      (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "websocket_demo" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the playwright_demo example runs through the committed lockfile"
      (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "playwright_demo" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the dom_demo example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "dom_demo" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the dom_edge example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "dom_edge" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the dom_relaxed example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "dom_relaxed" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the wasm_demo example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "wasm_demo" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the httpd_parse example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let entry = Filename.concat examples "httpd_parse/main.emo" in
        Sys.chdir (Filename.concat examples "httpd_parse");
        let expected =
          Emo_project.read_file
            (Filename.concat examples "httpd_parse/expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the httpd_serve example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "httpd_serve" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the httpd_wire example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "httpd_wire" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "the httpd_routes example runs through the committed lockfile" (fun () ->
        use_workspace_registry () |> ignore;
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        let dir = Filename.concat examples "httpd_routes" in
        let entry = Filename.concat dir "main.emo" in
        Sys.chdir dir;
        let expected =
          Emo_project.read_file (Filename.concat dir "expected.txt")
        in
        let output =
          capture_output (fun () ->
              match
                Emo_project.run_entry ~entry_file:entry ~check:true
                  ~sched:Emo_project.Own ()
              with
              | _project -> ()
              | exception Emo_project.Static_errors ds ->
                  Alcotest.fail
                    (String.concat "\n"
                       (List.map
                          (fun d ->
                            Printf.sprintf "%s at %s: %s"
                              (match d.Emo_support.Diagnostic.code with
                              | Some c -> c
                              | None -> "?")
                              (Emo_support.Span.to_string
                                 d.Emo_support.Diagnostic.span)
                              d.Emo_support.Diagnostic.message)
                          ds)))
        in
        Alcotest.(check string) "output" expected output);
    tc "emo build caches by content hash across builds" (fun () ->
        use_workspace_registry () |> ignore;
        let emo_exe = emo_exe_path () in
        let entry =
          with_project [ ("main.emo", {|println(40 + 2)|}) ] "main.emo"
        in
        let bin = Filename.concat (Filename.dirname entry) "cached-prog" in
        let build () =
          let out, _, _ =
            Emo_test_support.run_cmd
              (Printf.sprintf "exec 2>&1; %s build %s --target c -o %s"
                 (Filename.quote emo_exe) (Filename.quote entry)
                 (Filename.quote bin))
          in
          out
        in
        (* The first build compiles; the second hits the content-hash
           cache and skips the toolchain. The first build's output is
           asserted, so a failed compile surfaces here instead of as a
           confusing cache miss below. *)
        let first = build () in
        Alcotest.(check bool)
          "first build compiles" true
          (contains_substring first "built"
          && not (contains_substring first "(cached)"));
        let second = build () in
        Alcotest.(check bool)
          "second build is cached" true
          (contains_substring second "built"
          && contains_substring second "(cached)");
        ignore (build ());
        (* the binary runs and prints *)
        let out, _, _ = Emo_test_support.run_cmd bin in
        let run_out = List.hd (String.split_on_char '\n' out) in
        Alcotest.(check string) "output" "42" run_out);
    tc "the stdlib targets are honest: native resolves, wasm refuses" (fun () ->
        let registry = use_workspace_registry () in
        let reg = Emo_pkg.Registry.Fs_dir registry in
        let index = Emo_pkg.Registry.index reg [ "http"; "net"; "time" ] in
        let roots =
          match Emo_pkg.Version.parse "0.1.0" with
          | Ok v -> [ ("http", v) ]
          | Error _ -> Alcotest.fail "bad fixture version"
        in
        (match Emo_pkg.Resolve.solve ~target:"c" ~roots ~index with
        | Ok _ -> ()
        | Error errors ->
            Alcotest.fail
              (String.concat "; "
                 (List.map
                    (fun e ->
                      Printf.sprintf "%s: %s" e.Emo_pkg.Resolve.e_dep
                        e.Emo_pkg.Resolve.e_message)
                    errors)));
        match Emo_pkg.Resolve.solve ~target:"wasm" ~roots ~index with
        | Ok _ -> Alcotest.fail "expected resolution to refuse wasm"
        | Error errors ->
            let messages =
              String.concat "; "
                (List.map (fun e -> e.Emo_pkg.Resolve.e_message) errors)
            in
            Alcotest.(check string)
              "wasm refusal" "no build for target `wasm`" messages);
    tc "the stdlib targets are honest: wasm resolves a pure package" (fun () ->
        let registry = use_workspace_registry () in
        let reg = Emo_pkg.Registry.Fs_dir registry in
        let index = Emo_pkg.Registry.index reg [ "base64" ] in
        let roots =
          match Emo_pkg.Version.parse "0.1.0" with
          | Ok v -> [ ("base64", v) ]
          | Error _ -> Alcotest.fail "bad fixture version"
        in
        match Emo_pkg.Resolve.solve ~target:"wasm" ~roots ~index with
        | Ok _ -> ()
        | Error errors ->
            Alcotest.fail
              (String.concat "; "
                 (List.map
                    (fun e ->
                      Printf.sprintf "%s: %s" e.Emo_pkg.Resolve.e_dep
                        e.Emo_pkg.Resolve.e_message)
                    errors)));
    tc "the stdlib targets are honest: riscv64 refuses until declared"
      (fun () ->
        let registry = use_workspace_registry () in
        let reg = Emo_pkg.Registry.Fs_dir registry in
        let index = Emo_pkg.Registry.index reg [ "base64" ] in
        let roots =
          match Emo_pkg.Version.parse "0.1.0" with
          | Ok v -> [ ("base64", v) ]
          | Error _ -> Alcotest.fail "bad fixture version"
        in
        match Emo_pkg.Resolve.solve ~target:"riscv64" ~roots ~index with
        | Ok _ -> Alcotest.fail "expected resolution to refuse riscv64"
        | Error errors ->
            let messages =
              String.concat "; "
                (List.map (fun e -> e.Emo_pkg.Resolve.e_message) errors)
            in
            Alcotest.(check string)
              "riscv64 refusal" "no build for target `riscv64`" messages);
  ]

(* Whether a c compiler is present at all: the emosh goldens build the
   shell twice, and the c leg skips where the machine has no cc — the
   same courtesy the c_goldens runner extends. *)
let cc_works =
  lazy
    (let _, _, status = Emo_test_support.run_cmd "cc --version" in
     status = Unix.WEXITED 0)

(* The emosh project: the shell the os surface was extended for, its
   fixture scripts riding both targets byte for byte. Each fixture is
   one shell script plus the stdout-merged-with-stderr it must speak
   and the exit status it must leave with (the `.exit` file); the run
   happens from the project's own directory, the scratch files a
   fixture touches being its own to create and remove. *)
(* Whether the needle rides anywhere in the haystack — the editor
   goldens' invariant checks (the rendering is hundreds of ANSI bytes;
   the accepted lines and the redraw marks are what the pins speak). *)
let contains_sub (haystack : string) (needle : string) : bool =
  let n = String.length needle in
  let rec has i =
    if i + n > String.length haystack then false
    else String.sub haystack i n = needle || has (i + 1)
  in
  has 0

let emosh_golden_tests =
  [
    tc "the emosh fixtures and invocations run byte-identically on the c target"
      (fun () ->
        if not (Lazy.force cc_works) then Alcotest.skip ();
        use_workspace_registry () |> ignore;
        let dir = from_original_cwd "../../projects/emo-shell" in
        let emo_exe = emo_exe_path () in
        let scratch = fresh_scratch () in
        ignore (Sys.command ("mkdir -p " ^ Filename.quote scratch));
        let c_bin = Filename.concat scratch "emosh-c" in
        Sys.chdir dir;
        let build target bin =
          let out, _, status =
            Emo_test_support.run_cmd
              (Printf.sprintf "exec 2>&1; %s build main.emo --target %s -o %s"
                 (Filename.quote emo_exe) target (Filename.quote bin))
          in
          match status with
          | Unix.WEXITED 0 -> ()
          | _ ->
              Alcotest.fail
                (Printf.sprintf "the %s build failed: %s" target out)
        in
        build "c" c_bin;
        let names =
          Array.to_list (Sys.readdir (Filename.concat dir "fixtures"))
          |> List.filter (fun n -> Filename.check_suffix n ".esh")
          |> List.sort compare
        in
        List.iter
          (fun name ->
            let stem = Filename.chop_suffix name ".esh" in
            let expected =
              Emo_project.read_file
                (Filename.concat dir ("fixtures/" ^ stem ^ ".expected"))
            in
            let want_exit =
              int_of_string
                (String.trim
                   (Emo_project.read_file
                      (Filename.concat dir ("fixtures/" ^ stem ^ ".exit"))))
            in
            let fixture = Filename.concat dir ("fixtures/" ^ name) in
            List.iter
              (fun (tag, bin) ->
                let out, _, status =
                  Emo_test_support.run_cmd
                    (Printf.sprintf "exec 2>&1; %s < %s" (Filename.quote bin)
                       (Filename.quote fixture))
                in
                Alcotest.(check string) (tag ^ " output " ^ stem) expected out;
                Alcotest.(check int)
                  (tag ^ " exit " ^ stem)
                  want_exit
                  (match status with Unix.WEXITED n -> n | _ -> -1))
              [ ("c", c_bin) ])
          names;
        (* The invocation modes on the c target byte for byte: -c with
           a name and positionals, the refusals, a script file whose
           arguments are the positionals, and a script that cannot
           open — the status each run answers with is the pinned one. *)
        let run_args tag bin args want_out want_exit =
          let out, _, status =
            Emo_test_support.run_cmd
              (Printf.sprintf "exec 2>&1; %s %s" (Filename.quote bin) args)
          in
          Alcotest.(check string) (tag ^ " output") want_out out;
          Alcotest.(check int)
            (tag ^ " exit") want_exit
            (match status with Unix.WEXITED n -> n | _ -> -1)
        in
        let missing_script = Filename.concat scratch "emosh-no-such.esh" in
        List.iter
          (fun (tag, bin) ->
            run_args (tag ^ " c-mode") bin
              "-c 'echo $0 $1 $2' shname alpha beta" "shname alpha beta\n" 0;
            run_args (tag ^ " c-status") bin "-c 'false'" "" 1;
            run_args (tag ^ " c-missing") bin "-c"
              "emosh: -c: missing command\n" 2;
            run_args (tag ^ " c-option") bin "-z" "emosh: unknown option: -z\n"
              2;
            let script = Filename.concat scratch "invocation.esh" in
            let oc = open_out script in
            output_string oc
              "echo script:$0 arg:$1\n\
               false && echo skipped || echo fell:$?\n\
               exit 7\n\
               echo never\n";
            close_out oc;
            run_args (tag ^ " script") bin
              (Filename.quote script ^ " pos1")
              ("script:" ^ script ^ " arg:pos1\nfell:1\n")
              7;
            run_args (tag ^ " script-missing") bin
              (Filename.quote missing_script)
              ("emosh: os: open " ^ missing_script
             ^ ": No such file or directory\n")
              127;
            let stdin_file = Filename.concat scratch "dash.stdin" in
            let oc = open_out stdin_file in
            output_string oc "echo dash=$?\nexit 5\n";
            close_out oc;
            let out, _, status =
              Emo_test_support.run_cmd
                (Printf.sprintf "exec 2>&1; %s - < %s" (Filename.quote bin)
                   (Filename.quote stdin_file))
            in
            Alcotest.(check string) (tag ^ " dash output") "dash=0\n" out;
            Alcotest.(check int)
              (tag ^ " dash exit") 5
              (match status with Unix.WEXITED n -> n | _ -> -1);
            (* The line editor: EMOSH_ASSUME_TTY runs the editor's keys
               and rendering over a pipe — the goldens drive it by its
               bytes, the state file riding the scratch so no probe
               touches the user's real history. *)
            let ed tag printf_args checks want_exit =
              let out, _, status =
                Emo_test_support.run_cmd
                  (Printf.sprintf
                     "exec 2>&1; printf %s | EMO_STATE_DIR=%s \
                      EMOSH_ASSUME_TTY=1 %s"
                     printf_args (Filename.quote scratch) (Filename.quote bin))
              in
              List.iter
                (fun (what, needle) ->
                  if what = "has" then
                    begin if not (contains_sub out needle) then
                      Alcotest.fail (tag ^ ": missing " ^ String.escaped needle)
                    end
                  else if contains_sub out needle then
                    Alcotest.fail (tag ^ ": unexpected " ^ String.escaped needle))
                checks;
              Alcotest.(check int)
                (tag ^ " exit") want_exit
                (match status with Unix.WEXITED n -> n | _ -> -1)
            in
            ed "ed-eof" "'\004'" [ ("has", "emosh> \027[2K\remosh> \n") ] 0;
            ed "ed-run" "'echo hi\r\004'"
              [ ("has", "hi\n"); ("has", "\027[2K") ]
              0;
            ed "ed-backspace" "'echo abc\177\177\177xyz\r\004'"
              [ ("has", "xyz\n") ]
              0;
            ed "ed-ctrlc" "'echo bad\003echo good\r\004'"
              [ ("has", "good\n") ]
              0;
            ed "ed-history-seed" "'echo past\r\004'" [ ("has", "past\n") ] 0;
            ed "ed-history-recall" "'\027[A\r\004'" [ ("has", "past\n") ] 0;
            let hist =
              Emo_project.read_file (Filename.concat scratch "emosh-history")
            in
            if not (contains_sub hist "echo past\n") then
              Alcotest.fail "the history file lost the session's line";
            run_args (tag ^ " positionals") bin
              "-c 'echo count:$#; echo $@' nm a b" "count:2\na b\n" 0;
            run_args (tag ^ " c-open-block") bin "-c 'if true {'"
              "emosh: syntax error: unexpected end of input\n" 2)
          [ ("c", c_bin) ]);
  ]

let stdlib_import_tests =
  [
    tc
      "an unscoped import without a manifest pin is E5006 naming the version \
       to add" (fun () ->
        ignore (use_workspace_registry ());
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {}
}
|}
              );
              ( "main.emo",
                {|import "sync"

const wg = sync.WaitGroup.new(1)
wg.done()
wg.wait()
println("ok")
|}
              );
            ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        (match
           Emo_project.run_entry ~entry_file:entry ~check:true
             ~sched:Emo_project.Own ()
         with
        | _ -> Alcotest.fail "expected E5006"
        | exception Emo_project.Static_errors ds ->
            if not (has_code ds "E5006") then
              Alcotest.fail ("codes: " ^ codes_dump ds);
            Alcotest.(check bool)
              "the hint names the pin to add" true
              (List.exists
                 (fun (d : Emo_support.Diagnostic.t) ->
                   match d.Emo_support.Diagnostic.hint with
                   | Some hint ->
                       contains_substring hint "add `\"sync\" = \"0.1.0\"`"
                   | None -> false)
                 ds));
        Alcotest.(check bool)
          "a refused run writes no package.lock" false
          (Sys.file_exists (Filename.concat dir Emo_pkg.Lockfile.filename)));
    tc
      "a pinned standard-library package resolves its own transitive dependency"
      (fun () ->
        ignore (use_workspace_registry ());
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "json" = "0.1.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "json"

const (R.ok, v) = json.decode("1")
println("ok")
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              ignore (Emo_project.run_entry ~entry_file:entry ~check:true ()))
        in
        Alcotest.(check string) "output" "ok\n" output);
    tc "an unscoped require that names no standard-library package is E5009"
      (fun () ->
        ignore (use_workspace_registry ());
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]
  deps {}
}
|}
              );
              ("main.emo", "import \"not_a_package\"\n");
            ]
            "main.emo"
        in
        match Emo_project.run_entry ~entry_file:entry ~check:true () with
        | _ -> Alcotest.fail "expected E5009"
        | exception Emo_project.Static_errors ds ->
            if not (has_code ds "E5009") then
              Alcotest.fail ("codes: " ^ codes_dump ds));
    tc "a pinned standard-library package resolves and runs" (fun () ->
        ignore (use_workspace_registry ());
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "sync" = "0.1.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "sync"

const wg = sync.WaitGroup.new(1)
wg.done()
wg.wait()
println("ok")
|}
              );
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              ignore
                (Emo_project.run_entry ~entry_file:entry ~check:true
                   ~sched:Emo_project.Own ()))
        in
        Alcotest.(check string) "output" "ok\n" output);
    tc "json.encode refuses non-string keys, bad shapes, and cycles" (fun () ->
        ignore (use_workspace_registry ());
        let manifest =
          {|package {
  name = "local/json_bad_encode"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "json" = "0.1.0"
  }
}
|}
        in
        let cases =
          [
            ( "const m = Map.new()\nm.set(1, \"a\")\njson.encode(m)",
              "json: a map key must be a String to encode" );
            ("json.encode(Bytes.new(2))", "json: this value cannot be encoded");
            ( "var m Map = Map.new()\nm.set(\"self\", m)\njson.encode(m)",
              "json: a value nests past 64 levels to encode" );
          ]
        in
        List.iter
          (fun (body, fragment) ->
            let entry =
              with_project
                [
                  ("package.emo", manifest);
                  ("main.emo", "import \"json\"\n" ^ body);
                ]
                "main.emo"
            in
            match
              Emo_project.run_entry ~entry_file:entry ~check:true
                ~sched:Emo_project.Own ()
            with
            | _ -> Alcotest.fail ("expected raise for " ^ fragment)
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  fragment true
                  (List.exists
                     (fun (d : Emo_support.Diagnostic.t) ->
                       contains_substring d.message fragment)
                     ds)
            | exception Emo_eval.Error d ->
                Alcotest.(check bool)
                  fragment true
                  (contains_substring d.Emo_support.Diagnostic.message fragment))
          cases);
    tc "json values support string and integer indexing" (fun () ->
        use_workspace_registry () |> ignore;
        let manifest =
          {|package {
  name = "local/json_index"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "json" = "0.1.0"
  }
}
|}
        in
        let entry_for src =
          with_project
            [
              ("package.emo", manifest); ("main.emo", "import \"json\"\n" ^ src);
            ]
            "main.emo"
        in
        let positive_entry =
          entry_for
            "const (R.ok, doc) = \
             json.decode(\"{\\\"name\\\":\\\"okx\\\",\\\"tags\\\":[\\\"a\\\",\\\"b\\\"]}\")\n\
             println(doc[\"name\"].as_string())\n\
             println(doc[\"tags\"][1].as_string())"
        in
        let positive =
          capture_output (fun () ->
              Emo_project.run_entry ~entry_file:positive_entry ~check:true
                ~sched:Emo_project.Own ())
        in
        Alcotest.(check string) "indexed output" "okx\nb\n" positive;
        let cases =
          [
            ( "const (R.ok, d) = json.decode(\"{\\\"a\\\":1}\")\n\
               println(d[\"b\"])",
              "json: no key `b` in object" );
            ( "const (R.ok, d) = json.decode(\"[1]\")\nprintln(d[5])",
              "index 5 is out of bounds" );
            ( "const (R.ok, d) = json.decode(\"[1]\")\nprintln(d[\"x\"])",
              "json: an array index must be an Int64" );
            ( "const (R.ok, d) = json.decode(\"{\\\"a\\\":1}\")\nprintln(d[0])",
              "json: an object key must be a String" );
            ( "const (R.ok, d) = json.decode(\"1\")\nprintln(d[0])",
              "json: expected an object or an array, got an integer" );
          ]
        in
        List.iter
          (fun (src, fragment) ->
            let entry = entry_for src in
            let hit = ref false in
            (try
               ignore
                 (Emo_project.run_entry ~entry_file:entry ~check:true
                    ~sched:Emo_project.Own ())
             with
            | Emo_project.Static_errors ds ->
                hit :=
                  List.exists
                    (fun (d : Emo_support.Diagnostic.t) ->
                      contains_substring d.message fragment)
                    ds
            | Emo_eval.Error d ->
                hit :=
                  contains_substring d.Emo_support.Diagnostic.message fragment);
            Alcotest.(check bool) fragment true !hit)
          cases);
    tc "json has probes object keys without raising" (fun () ->
        use_workspace_registry () |> ignore;
        let manifest =
          {|package {
  name = "local/json_has"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "json" = "0.1.0"
  }
}
|}
        in
        let source =
          {|import "json"
const (R.ok, ack) = json.decode("{\"event\":\"subscribe\",\"arg\":{\"channel\":\"tickers\"}}")
const (R.ok, push) = json.decode("{\"arg\":{\"channel\":\"tickers\"},\"data\":[{\"last\":\"41\"}]}")
println(ack.has("event"))
println(push.has("event"))
if push.has("data") {
  println(push.get("data").at(0).get("last").as_string())
}
println(push.get("arg").has("missing"))
println(push.get("data").has("event"))
|}
        in
        let entry =
          with_project
            [ ("package.emo", manifest); ("main.emo", source) ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              Emo_project.run_entry ~entry_file:entry ~check:true
                ~sched:Emo_project.Own ())
        in
        Alcotest.(check string)
          "output" "true\nfalse\n41\nfalse\nfalse\n" output);
  ]

let ffi_tests =
  [
    tc "emo build links a foreign def and the binary calls the C symbol"
      (fun () ->
        let build_out, status, bin =
          build_binary
            {|foreign def sqrt(x Float64) Float64 = "sqrt"
println(sqrt(4.0))
println(sqrt(2.0))|}
            "ffi-prog" ~cclib:[ "m" ]
        in
        (match status with
        | Unix.WEXITED 0 -> ()
        | _ -> Alcotest.fail (Printf.sprintf "build failed: %s" build_out));
        let out, _, _ = Emo_test_support.run_cmd bin in
        let first = List.nth (String.split_on_char '\n' out) 0 in
        let second = List.nth (String.split_on_char '\n' out) 1 in
        Alcotest.(check string) "sqrt(4.0)" "2.0" first;
        Alcotest.(check bool)
          "sqrt(2.0)" true
          (String.length second >= 6 && String.sub second 0 6 = "1.4142"));
    tc "the interpreter refuses a foreign call with E3009" (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "main.emo",
                {|foreign def sqrt(x Float64) Float64 = "sqrt"
println(sqrt(4.0))|}
              );
            ]
            "main.emo"
        in
        match
          Emo_project.run_entry ~entry_file:entry ~check:true
            ~sched:Emo_project.Own ()
        with
        | _ -> Alcotest.fail "expected the interpreter to refuse the call"
        | exception Emo_eval.Error d ->
            Alcotest.(check (option string))
              "code" (Some "E3009") d.Emo_support.Diagnostic.code;
            (* The declaration on line 1 is inert; the call on line 2 is
               the mistake. *)
            Alcotest.(check int)
              "line" 2 d.Emo_support.Diagnostic.span.Emo_support.Span.line);
    tc "a run reaches a module beside a native-tier foreign def it never calls"
      (fun () ->
        use_workspace_registry () |> ignore;
        let entry =
          with_project
            [
              ( "shim.emo",
                {|foreign def ui_root() Int64 = "ui_root"
foreign def ui_place(child Int64, x Float64) Void = "ui_place"|}
              );
              ("main.emo", {|println("pure")|});
            ]
            "main.emo"
        in
        let output =
          capture_output (fun () ->
              ignore
                (Emo_project.run_entry ~entry_file:entry ~check:true
                   ~sched:Emo_project.Own ()))
        in
        Alcotest.(check string) "output" "pure\n" output);
  ]

(* ---- Step 46: the `emo test` runner core ----

   Scratch projects run through [Emo_project.run_tests] with the scratch
   directory as the working directory; outcomes come back as values. *)

let run_tests_in files =
  let scratch = write_project files in
  Sys.chdir scratch;
  Emo_project.run_tests ()

let result_named name (results : Emo_project.test_result list) =
  match
    List.find_opt
      (fun (r : Emo_project.test_result) ->
        String.equal r.Emo_project.t_name name)
      results
  with
  | Some r -> r
  | None -> Alcotest.fail ("no result for " ^ name)

let main_add =
  ("main.emo", {|def add(a Int64, b Int64) Int64 {
  return a + b
}
|})

let test_runner_tests =
  [
    tc "pass, fail, and error classify per test" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test/arith.emo",
                {|def test_pass() {
  expect_equal(2, main.add(1, 1))
}

def test_fail() {
  expect_equal(3, main.add(1, 1))
}

def test_error() {
  println(List.new([]).pop_front())
}
|}
              );
            ]
        in
        Alcotest.(check int) "three results" 3 (List.length results);
        (match (result_named "test_pass" results).Emo_project.t_outcome with
        | Emo_project.Passed -> ()
        | _ -> Alcotest.fail "test_pass should pass");
        (match (result_named "test_fail" results).Emo_project.t_outcome with
        | Emo_project.Failed d ->
            Alcotest.(check string)
              "code" "E3010"
              (match d.Diagnostic.code with Some c -> c | None -> "?");
            Alcotest.(check bool)
              "message" true
              (contains_substring d.Diagnostic.message
                 "expect_equal: expected 3, got 2")
        | _ -> Alcotest.fail "test_fail should fail");
        match (result_named "test_error" results).Emo_project.t_outcome with
        | Emo_project.Errored d ->
            Alcotest.(check string)
              "code" "E3004"
              (match d.Diagnostic.code with Some c -> c | None -> "?")
        | _ -> Alcotest.fail "test_error should error");
    tc "a test's output is captured per test" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test/out.emo",
                {|def test_loud_fail() {
  println("about to fail")
  expect_equal(3, main.add(1, 1))
}

def test_quiet() {
  expect_equal(2, main.add(1, 1))
}
|}
              );
            ]
        in
        Alcotest.(check string)
          "captured" "about to fail\n"
          (result_named "test_loud_fail" results).Emo_project.t_output;
        Alcotest.(check string)
          "no leak" "" (result_named "test_quiet" results).Emo_project.t_output);
    tc "a parameterized test is a collection error, never a call" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test/param.emo",
                {|def test_takes_args(x Int64) {
  expect_equal(x, main.add(x, 0))
}

def test_fine() {
  expect_equal(2, main.add(1, 1))
}
|}
              );
            ]
        in
        (match
           (result_named "test_takes_args" results).Emo_project.t_outcome
         with
        | Emo_project.Errored d ->
            Alcotest.(check string)
              "code" "E5008"
              (match d.Diagnostic.code with Some c -> c | None -> "?")
        | _ -> Alcotest.fail "a parameterized test should error");
        match (result_named "test_fine" results).Emo_project.t_outcome with
        | Emo_project.Passed -> ()
        | _ -> Alcotest.fail "the sibling test still runs");
    tc "--fail-fast stops at the first failing test" (fun () ->
        let scratch =
          write_project
            [
              main_add;
              ( "test/arith.emo",
                {|def test_a_fail() {
  expect_equal(3, main.add(1, 1))
}

def test_b_pass() {
  expect_equal(2, main.add(1, 1))
}
|}
              );
            ]
        in
        Sys.chdir scratch;
        let results = Emo_project.run_tests ~fail_fast:true () in
        Alcotest.(check int) "one result" 1 (List.length results);
        match (List.hd results).Emo_project.t_outcome with
        | Emo_project.Failed _ -> ()
        | _ -> Alcotest.fail "the first failure should be the only result");
    tc "a failing test's stack renders one frame per line" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test/stack.emo",
                {|def level2() {
  expect_equal(3, main.add(1, 1))
}

def level1() {
  level2()
  expect_equal(1, 1)
}

def test_stack() {
  level1()
  expect_equal(1, 1)
}
|}
              );
            ]
        in
        match (result_named "test_stack" results).Emo_project.t_outcome with
        | Emo_project.Failed d ->
            let hint =
              match d.Diagnostic.hint with Some h -> h | None -> ""
            in
            let lines = String.split_on_char '\n' hint in
            Alcotest.(check bool)
              "more than one frame" true
              (List.length lines >= 2);
            Alcotest.(check bool)
              "one frame per line" true
              (List.for_all
                 (fun line -> contains_substring line "called from `")
                 lines)
        | _ -> Alcotest.fail "test_stack should fail");
    tc "a project without test/ runs nothing" (fun () ->
        let results = run_tests_in [ main_add ] in
        Alcotest.(check int) "empty" 0 (List.length results));
    tc "a root-level test.emo file is not a test module" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test.emo",
                {|def test_file() {
  expect_equal(2, main.add(1, 1))
}
|} );
            ]
        in
        Alcotest.(check int) "empty" 0 (List.length results));
    tc "a static error in a test module stops the run" (fun () ->
        match
          run_tests_in
            [
              main_add;
              ("test/broken.emo", {|def test_x() {
  println(nope)
}
|});
            ]
        with
        | _ -> Alcotest.fail "expected Static_errors"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool) "some diagnostic" true (List.length ds > 0));
    tc "a module that raises at load errors as <load>" (fun () ->
        let results =
          run_tests_in
            [
              main_add;
              ( "test/boom.emo",
                {|raise Exception.new(message: "load boom")

def test_never() {
  expect_equal(2, main.add(1, 1))
}
|}
              );
              ( "test/fine.emo",
                {|def test_ok() {
  expect_equal(2, main.add(1, 1))
}
|} );
            ]
        in
        (match (result_named "<load>" results).Emo_project.t_outcome with
        | Emo_project.Errored d ->
            Alcotest.(check bool)
              "message" true
              (contains_substring d.Diagnostic.message "load boom")
        | _ -> Alcotest.fail "the load raise should error");
        (match (result_named "test_ok" results).Emo_project.t_outcome with
        | Emo_project.Passed -> ()
        | _ -> Alcotest.fail "the next module still runs");
        if
          List.exists
            (fun (r : Emo_project.test_result) ->
              String.equal r.Emo_project.t_name "test_never")
            results
        then Alcotest.fail "test_never must not run");
    tc "the test_demo example's tests pass" (fun () ->
        let examples =
          match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
          | Some dir -> from_original_cwd dir
          | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"
        in
        Sys.chdir (Filename.concat examples "test_demo");
        let results = Emo_project.run_tests () in
        Alcotest.(check int) "two tests" 2 (List.length results);
        List.iter
          (fun (r : Emo_project.test_result) ->
            match r.Emo_project.t_outcome with
            | Emo_project.Passed -> ()
            | _ -> Alcotest.fail (r.Emo_project.t_name ^ " should pass"))
          results);
    tc "a compiled build leaves test modules out" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|}
              );
              main_add;
              ( "test/arithmetic.emo",
                {|def test_add() {
  expect_equal(2, main.add(1, 1))
}
|} );
            ]
            "main.emo"
        in
        let inputs, _entry, _packages, _native =
          Emo_project.compile_inputs ~entry_file:entry ~target:"c"
            ~profile:"kernel"
        in
        let paths =
          List.map (fun (m : Emo_ir.module_input) -> m.mpath) inputs
        in
        Alcotest.(check bool) "main is lowered" true (List.mem [ "main" ] paths);
        Alcotest.(check bool)
          "no test module is lowered" true
          (List.for_all (function "test" :: _ -> false | _ -> true) paths));
    tc "a test module is not a compiled entry" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|}
              );
              main_add;
              ( "test/arithmetic.emo",
                {|def test_add() {
  expect_equal(2, main.add(1, 1))
}
|} );
            ]
            "test/arithmetic.emo"
        in
        match
          Emo_project.compile_inputs ~entry_file:entry ~target:"c"
            ~profile:"kernel"
        with
        | _ -> Alcotest.fail "expected a test entry to be refused"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool)
              "E5012" true
              (List.exists
                 (fun d ->
                   d.Emo_support.Diagnostic.code = Some "E5012"
                   && contains_substring d.Emo_support.Diagnostic.message
                        "tests are not part of a compiled program")
                 ds));
  ]

(* Packages with native inputs (C and Objective-C sources, a `link`
   library, frameworks, pkg-config modules): the c target carries them;
   every other target refuses the program rather than silently dropping
   the link. *)
let native_dep_tests =
  [
    tc "the c target collects a package's C sources and link libraries"
      (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/nativeapp"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/native_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/native_tools"
println(native_tools.halve_floor(9.0))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let _inputs, _entry, _packages, native =
              Emo_project.compile_inputs ~entry_file:entry ~target:"c"
                ~profile:"kernel"
            in
            Alcotest.(check (list string))
              "link" [ "m" ] native.Emo_project.ni_link;
            Alcotest.(check (list string))
              "frameworks" [ "AppKit" ] native.Emo_project.ni_frameworks;
            Alcotest.(check (list string))
              "pkg_config" [ "glib-2.0" ] native.Emo_project.ni_pkg_config;
            Alcotest.(check (list string))
              "the C and Objective-C sources" [ "extra.m"; "shim.c" ]
              (List.map Filename.basename native.Emo_project.ni_sources)));
    tc "a native-carrying package is refused off the c target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/nativeapp"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/native_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/native_tools"
println(native_tools.halve_floor(9.0))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"wasm"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the link gate to refuse"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  "E5007" true
                  (List.exists
                     (fun d ->
                       d.Emo_support.Diagnostic.code = Some "E5007"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "acme/native_tools")
                     ds)));
  ]

(* The riscv64 target's native shapes (EmoOS T3.1): a package's .S
   sources assemble into the image, its `runtime.S` and `link.ld` own
   the image's boot stub and linker script — the root package's own
   tree rides in too, a kernel package owns its image — and each shape
   is honored by its one target alone. *)
let riscv_native_tests =
  [
    tc "the riscv64 target collects a package's .S shapes" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/metal_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/metal_tools"
println(metal_tools.idle())
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let _inputs, _entry, _packages, native =
              Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
                ~profile:"kernel"
            in
            Alcotest.(check (list string))
              "the .S sources" [ "switch.S" ]
              (List.map Filename.basename native.Emo_project.ni_asm);
            (match native.Emo_project.ni_runtime with
            | Some stub ->
                Alcotest.(check string)
                  "the boot stub" "runtime.S" (Filename.basename stub)
            | None -> Alcotest.fail "expected the package's boot stub");
            match native.Emo_project.ni_link_script with
            | Some script ->
                Alcotest.(check string)
                  "the linker script" "link.ld" (Filename.basename script)
            | None -> Alcotest.fail "expected the package's linker script"));
    tc "the root package's own .S shapes ride in" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("main.emo", "println(1)\n");
              ("runtime.S", "    .globl emo_start\nemo_start:\n    wfi\n");
              ("link.ld", "ENTRY(emo_start)\n");
              ("extra.S", "    .section .data\n    .quad 1\n");
            ]
            "main.emo"
        in
        let _inputs, _entry, _packages, native =
          Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
            ~profile:"kernel"
        in
        Alcotest.(check (list string))
          "the .S sources" [ "extra.S" ]
          (List.map Filename.basename native.Emo_project.ni_asm);
        Alcotest.(check bool)
          "the boot stub" true
          (match native.Emo_project.ni_runtime with
          | Some stub -> Filename.basename stub = "runtime.S"
          | None -> false);
        Alcotest.(check bool)
          "the linker script" true
          (match native.Emo_project.ni_link_script with
          | Some script -> Filename.basename script = "link.ld"
          | None -> false));
    tc "a nested package's shapes stay out of the outer image" (fun () ->
        (* The kernel tree carries the user programs beside its own
           modules (EmoOS T4.1); a directory holding its own
           package.emo is a project of its own, and its .S shapes — a
           boot stub most of all — never leak into the outer package's
           image, where they would be a second candidate for one
           component. *)
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("main.emo", "println(1)\n");
              ("runtime.S", "    .globl emo_start\nemo_start:\n    wfi\n");
              ( "hello/package.emo",
                {|package {
  name = "local/hello"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("hello/main.emo", "println(2)\n");
              ("hello/runtime.S", "    .globl emo_start\nemo_start:\n    wfi\n");
            ]
            "main.emo"
        in
        let _inputs, _entry, _packages, native =
          Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
            ~profile:"kernel"
        in
        Alcotest.(check bool)
          "the boot stub is the root's alone" true
          (match native.Emo_project.ni_runtime with
          | Some stub -> Filename.basename stub = "runtime.S"
          | None -> false);
        Alcotest.(check int)
          "no .S sources ride in" 0
          (List.length native.Emo_project.ni_asm));
    tc "a .S-carrying package is refused off the riscv64 target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/metal_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/metal_tools"
println(metal_tools.idle())
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"c"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the native gate to refuse"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  "E5007" true
                  (List.exists
                     (fun d ->
                       d.Emo_support.Diagnostic.code = Some "E5007"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "acme/metal_tools")
                     ds)));
    tc "the root's own .S shapes refuse off the riscv64 target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|}
              );
              ("main.emo", "println(1)\n");
              ("runtime.S", "    .globl emo_start\nemo_start:\n    wfi\n");
            ]
            "main.emo"
        in
        match
          Emo_project.compile_inputs ~entry_file:entry ~target:"c"
            ~profile:"kernel"
        with
        | _ -> Alcotest.fail "expected the native gate to refuse"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool)
              "E5007" true
              (List.exists
                 (fun d ->
                   d.Emo_support.Diagnostic.code = Some "E5007"
                   && contains_substring d.Emo_support.Diagnostic.message
                        "local/kernel")
                 ds));
    tc "a C-carrying package is refused on the riscv64 target" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/native_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/native_tools"
println(native_tools.halve_floor(9.0))
|}
              );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the native gate to refuse"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  "E5007" true
                  (List.exists
                     (fun d ->
                       d.Emo_support.Diagnostic.code = Some "E5007"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "acme/native_tools")
                     ds)));
    tc "two providers of the boot stub refuse" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/metal_tools" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/metal_tools"
println(metal_tools.idle())
|} );
              ("runtime.S", "    .globl emo_start\nemo_start:\n    wfi\n");
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
                ~profile:"kernel"
            with
            | _ -> Alcotest.fail "expected the component conflict to refuse"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  "E5013" true
                  (List.exists
                     (fun d ->
                       d.Emo_support.Diagnostic.code = Some "E5013"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "runtime.S"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "acme/metal_tools"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "local/kernel")
                     ds)));
    tc "a stdlib require refuses on the kernel target, pin or not" (fun () ->
        let manifest pinned =
          with_project
            [
              ( "package.emo",
                if pinned then
                  {|
package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "json" = "0.1.0"
  }
}
|}
                else
                  {|
package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("main.emo", {|import "json"
println(1)
|});
            ]
            "main.emo"
        in
        List.iter
          (fun (pinned, label) ->
            let entry = manifest pinned in
            match
              Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
                ~profile:"kernel"
            with
            | _ ->
                Alcotest.fail
                  (Printf.sprintf "%s: expected the layering gate to refuse"
                     label)
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  (label ^ ": E5014") true
                  (List.exists
                     (fun d ->
                       d.Emo_support.Diagnostic.code = Some "E5014"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "json"
                       && contains_substring d.Emo_support.Diagnostic.message
                            "core")
                     ds))
          [ (true, "pinned"); (false, "unpinned") ]);
    tc "an unknown unscoped require keeps its own answer" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("main.emo", {|import "jsson"
println(1)
|});
            ]
            "main.emo"
        in
        match
          Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
            ~profile:"kernel"
        with
        | _ -> Alcotest.fail "expected the unknown require to refuse"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool)
              "E5009" true
              (List.exists
                 (fun d ->
                   d.Emo_support.Diagnostic.code = Some "E5009"
                   && contains_substring d.Emo_support.Diagnostic.message
                        "jsson")
                 ds));
    tc "the user profile stands the layering gate down" (fun () ->
        (* The user profile is an ordinary program (EmoOS T4.3): its
           packages declare their own targets, and the resolution's
           target gate governs. A hosted-only require therefore gets
           past the layering gate — and refuses at the solve, by the
           solve's own answer, not E5014's. *)
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/userapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "json" = "0.1.0"
  }
}
|}
              );
              ("main.emo", {|import "json"
println(1)
|});
            ]
            "main.emo"
        in
        match
          Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
            ~profile:"user"
        with
        | _ ->
            Alcotest.fail "expected the solve to refuse a hosted-only package"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool)
              "no E5014 on the user profile" true
              (List.for_all
                 (fun d -> d.Emo_support.Diagnostic.code <> Some "E5014")
                 ds);
            Alcotest.(check bool) "the solve names the target" true (ds <> []));
    tc "the kernel profile refuses the gate's own stub package" (fun () ->
        (* syscall rides the bundled registry (T4.3), so the kernel's gate
           covers it too: the kernel builds on `core` alone and never
           requires its own userland. *)
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/kernel"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {}
}
|}
              );
              ("main.emo", {|import "syscall"
println(1)
|});
            ]
            "main.emo"
        in
        match
          Emo_project.compile_inputs ~entry_file:entry ~target:"riscv64"
            ~profile:"kernel"
        with
        | _ -> Alcotest.fail "expected the layering gate to refuse syscall"
        | exception Emo_project.Static_errors ds ->
            Alcotest.(check bool)
              "E5014" true
              (List.exists
                 (fun d -> d.Emo_support.Diagnostic.code = Some "E5014")
                 ds));
  ]

(* ---- Step 14 bootstrap: the examples/ suite as compiled binaries ----
   Every example runs through the interpreter and through `emo build`,
   and both outputs must match the example's golden file byte-for-byte. *)

let examples_dir () =
  match Sys.getenv_opt "EMO_EXAMPLES_DIR" with
  | Some dir -> from_original_cwd dir
  | None -> Alcotest.fail "EMO_EXAMPLES_DIR is not set"

let capture_program_output f =
  let out = Buffer.create 256 in
  Emo_eval.set_output (Buffer.add_string out);
  Fun.protect
    ~finally:(fun () ->
      Emo_eval.set_output (fun s ->
          print_string s;
          flush stdout))
    f;
  Buffer.contents out

(* The TLS libraries a program reaching net's TLS builtins needs: bare
   -lssl first (the Linux dev-package shape), then the Homebrew kegs.
   None means the machine has neither. *)
let tls_cclibs =
  lazy
    (let probe flags =
       Lazy.force cc_works
       && Sys.command
            (Printf.sprintf
               "echo 'int main(void){return 0;}' | cc -x c - %s -lssl -lcrypto \
                -o /dev/null >/dev/null 2>&1"
               flags)
          = 0
     in
     if probe "" then Some []
     else if probe "-L/opt/homebrew/opt/openssl@3/lib" then
       Some [ "-L/opt/homebrew/opt/openssl@3/lib" ]
     else if probe "-L/opt/homebrew/opt/openssl@4/lib" then
       Some [ "-L/opt/homebrew/opt/openssl@4/lib" ]
     else if probe "-L/usr/local/opt/openssl@3/lib" then
       Some [ "-L/usr/local/opt/openssl@3/lib" ]
     else None)

(* Builds the example from [root] (the build cache lands in the root's
   .emo-build directory) and returns (status, build output, binary
   path). The binary lands outside the example — the examples are a
   source tree dune links into its sandbox, and a build output written
   into a hardlinked tree cannot be replaced. *)
let build_example ?(target = "c") ?(cclibs = []) root entry name =
  let emo_exe = emo_exe_path () in
  let bin = Filename.concat (fresh_scratch ()) (name ^ "-bin") in
  ignore (Sys.command ("mkdir -p " ^ Filename.quote (Filename.dirname bin)));
  let cclib_args =
    String.concat "" (List.map (fun l -> " --cclib=" ^ Filename.quote l) cclibs)
  in
  let out, _, status =
    Emo_test_support.run_cmd
      (Printf.sprintf "exec 2>&1; cd %s && %s build %s --target %s%s -o %s"
         (Filename.quote root) (Filename.quote emo_exe) (Filename.quote entry)
         target cclib_args (Filename.quote bin))
  in
  (status, out, bin)

(* The bootstrap assertion for one example: the interpreter run and the
   compiled binary agree with the example's golden text. [root] is the
   project root — the example's own directory, which holds its
   package.emo. *)
(* The GC heap's fixture runs nowhere but the interpreter run — every
   build target refuses the doors (E4032) — so its acceptance is the
   golden alone, no binary leg. *)
let run_interpreted_example root name entry =
  let golden =
    let nested = Filename.concat (Filename.concat root name) "expected.txt" in
    if Sys.file_exists nested then Emo_project.read_file nested
    else Emo_project.read_file (Filename.concat root "expected.txt")
  in
  Sys.chdir root;
  let interpreted =
    capture_program_output (fun () ->
        match
          Emo_project.run_entry ~entry_file:entry ~check:true
            ~sched:Emo_project.Own ()
        with
        | _project -> ()
        | exception Emo_project.Static_errors ds ->
            Alcotest.fail
              (String.concat "\n"
                 (List.map
                    (fun d ->
                      Printf.sprintf "%s at %s: %s"
                        (match d.Emo_support.Diagnostic.code with
                        | Some c -> c
                        | None -> "?")
                        (Emo_support.Span.to_string
                           d.Emo_support.Diagnostic.span)
                        d.Emo_support.Diagnostic.message)
                    ds)))
  in
  Alcotest.(check string)
    (name ^ ": interpreter matches golden")
    golden interpreted

let bootstrap_example ?(target = "c") ?(cclibs = []) root name entry =
  let golden =
    (* Root projects keep their golden beside the entry inside
       <root>/<name>/; a package project is its own root. *)
    let nested = Filename.concat (Filename.concat root name) "expected.txt" in
    if Sys.file_exists nested then Emo_project.read_file nested
    else Emo_project.read_file (Filename.concat root "expected.txt")
  in
  (* The build's `.emo-build` is fixed-name local state and the shards
     share one sandbox tree: build in a private copy so two shards never
     write the same example's intermediates at once. *)
  let root =
    let copy = fresh_scratch () in
    Emo_test_support.copy_tree ~src:root ~dst:copy;
    copy
  in
  (* Module and package discovery root at the current directory, so the
     interpreter runs from the project root, like `emo run`. *)
  Sys.chdir root;
  let interpreted =
    capture_program_output (fun () ->
        match
          Emo_project.run_entry ~entry_file:entry ~check:true
            ~sched:Emo_project.Own ()
        with
        | _project -> ()
        | exception Emo_project.Static_errors ds ->
            Alcotest.fail
              (String.concat "\n"
                 (List.map
                    (fun d ->
                      Printf.sprintf "%s at %s: %s"
                        (match d.Emo_support.Diagnostic.code with
                        | Some c -> c
                        | None -> "?")
                        (Emo_support.Span.to_string
                           d.Emo_support.Diagnostic.span)
                        d.Emo_support.Diagnostic.message)
                    ds)))
  in
  Alcotest.(check string)
    (name ^ ": interpreter matches golden")
    golden interpreted;
  let status, build_out, bin = build_example ~target ~cclibs root entry name in
  (match status with
  | Unix.WEXITED 0 -> ()
  | _ -> Alcotest.fail (Printf.sprintf "%s: build failed: %s" name build_out));
  let compiled, _, _ = Emo_test_support.run_cmd bin in
  Alcotest.(check string)
    (name ^ ": binary matches interpreter")
    interpreted compiled

(* A socket's reason names the peer's port, which the machine picks per
   run: the digits after the address give way to a fixed word. *)
let mask_ports text =
  let marker = "127.0.0.1:" in
  let m = String.length marker and n = String.length text in
  let b = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if !i + m <= n && String.sub text !i m = marker then (
      Buffer.add_string b "127.0.0.1:PORT";
      i := !i + m;
      while !i < n && text.[!i] >= '0' && text.[!i] <= '9' do
        incr i
      done)
    else (
      Buffer.add_char b text.[!i];
      incr i)
  done;
  Buffer.contents b

(* One program run by the interpreter; its output, unmasked. *)
let run_interpreted entry =
  capture_output (fun () ->
      match
        Emo_project.run_entry ~entry_file:entry ~check:true
          ~sched:Emo_project.Own ()
      with
      | _project -> ()
      | exception Emo_project.Static_errors ds ->
          Alcotest.fail
            (String.concat "\n"
               (List.map
                  (fun d ->
                    Printf.sprintf "%s at %s: %s"
                      (match d.Emo_support.Diagnostic.code with
                      | Some c -> c
                      | None -> "?")
                      (Emo_support.Span.to_string d.Emo_support.Diagnostic.span)
                      d.Emo_support.Diagnostic.message)
                  ds)))

(* One program, one expected output, two legs: the interpreter, and one
   compiled leg — the c target's binary. [artifact] names the compiled
   output. Both legs reach the comparison unmasked, and [check] masks the
   ports exactly once: an already-masked `127.0.0.1:PORT` masks again to
   `PORTPORT`. *)
let two_legs name ~target ~artifact ~package ~program ~expected =
  let project () =
    use_workspace_registry () |> ignore;
    with_project [ ("package.emo", package); ("main.emo", program) ] "main.emo"
  in
  let check output =
    Alcotest.(check string) "output" expected (mask_ports output)
  in
  let compiled_leg = "the " ^ target ^ " target" in
  [
    tc (name ^ " on the interpreter") (fun () ->
        let entry = project () in
        check (run_interpreted entry));
    tc
      (name ^ " on " ^ compiled_leg)
      (fun () ->
        let entry = project () in
        let dir = Filename.dirname entry in
        let output =
          let status, build_out, bin =
            build_example ~target dir "main.emo" artifact
          in
          (match status with
          | Unix.WEXITED 0 -> ()
          | _ -> Alcotest.fail ("build failed: " ^ build_out));
          let compiled, _, _ = Emo_test_support.run_cmd bin in
          compiled
        in
        check output);
  ]

(* Another process closes a TcpConn while one is parked reading it: the
   reader answers the error tuple. The standalone runtime's select loop
   had no sweep for the closed fd, and the whole program died with
   `Unix.Unix_error(EBADF, "select", "")` instead. *)
let close_under_reader_tests =
  two_legs "a connection closed under a parked reader answers the reader"
    ~target:"c" ~artifact:"close-under-reader"
    ~package:
      {|package {
  name = "net_close_under_reader"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
    "time" = "0.1.0"
  }
}|}
    ~program:
      {|import "net"
import "time"

def parked(conn TcpConn) Int64 {
  case conn.read_exactly(1) {
    (R.error, why) then { println("parked read: " + why) }
    (R.ok, byte)   then { println("parked read ok [" + byte + "]") }
  }
  return 0
}

const (R.ok, listener) = net.listen("127.0.0.1", 0)
const (R.ok, peer) = net.connect("127.0.0.1", listener.port(), 5.0)
const (R.ok, conn) = listener.accept()
do parked(conn)
time.sleep(0.2)
conn.close()
println("the root closed the connection under the reader")
time.sleep(0.3)
|}
    ~expected:
      "the root closed the connection under the reader\n\
       parked read: cannot read on 127.0.0.1:PORT: Bad file descriptor\n"

(* A spawn on a method call, `do conn.serve()`, is one shape on every
   target: the receiver and the arguments are the spawner's, and the call
   runs in the new process. It lowered as a function-value spawn whose
   callee was read as a field. *)
let bootstrap_tests =
  [
    tc "alias_demo compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "alias_demo")
          "alias_demo" "main.emo");
    tc "fib compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "fib")
          "fib" "main.emo");
    tc "hello_world compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "hello_world")
          "hello_world" "main.emo");
    tc "objects compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "objects")
          "objects" "main.emo");
    tc "language_tour compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "language_tour")
          "language_tour" "main.emo");
    tc "shop compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "shop")
          "shop" "main.emo");
    tc "shared_eq_macro_demo compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "shared_eq_macro_demo")
          "shared_eq_macro_demo" "main.emo");
    tc "pipeline compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "pipeline")
          "pipeline" "main.emo");
    tc "list compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "list")
          "list" "main.emo");
    tc "array_builder compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "array_builder")
          "array_builder" "main.emo");
    tc "map compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "map")
          "map" "main.emo");
    tc "loops compiles to a binary with the interpreter's output" (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "loops")
          "loops" "main.emo");
    tc "field_types compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "field_types")
          "field_types" "main.emo");
    tc "length_method compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "length_method")
          "length_method" "main.emo");
    tc "tcp_echo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "tcp_echo")
          "tcp_echo" "main.emo");
    tc "http_roundtrip compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        bootstrap_example ~cclibs
          (Filename.concat (examples_dir ()) "http_roundtrip")
          "http_roundtrip" "main.emo");
    tc "json_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "json_demo")
          "json_demo" "main.emo");
    tc "json_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "json_edge")
          "json_edge" "main.emo");
    tc "yaml_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "yaml_demo")
          "yaml_demo" "main.emo");
    tc "yaml_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "yaml_edge")
          "yaml_edge" "main.emo");
    tc "xml_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "xml_demo")
          "xml_demo" "main.emo");
    tc "xml_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "xml_edge")
          "xml_edge" "main.emo");
    tc "csv_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "csv_demo")
          "csv_demo" "main.emo");
    tc "lexer_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "lexer_demo")
          "lexer_demo" "main.emo");
    tc "csv_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "csv_edge")
          "csv_edge" "main.emo");
    tc "toml_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "toml_demo")
          "toml_demo" "main.emo");
    tc "toml_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "toml_edge")
          "toml_edge" "main.emo");
    tc "template_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "template_demo")
          "template_demo" "main.emo");
    tc "template_edge compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "template_edge")
          "template_edge" "main.emo");
    tc "config_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "config_demo")
          "config_demo" "main.emo");
    tc "sql_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "sql_demo")
          "sql_demo" "main.emo");
    tc "sql_edge compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "sql_edge")
          "sql_edge" "main.emo");
    tc "os_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "os_demo")
          "os_demo" "main.emo");
    tc "dotenv_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "dotenv_demo")
          "dotenv_demo" "main.emo");
    tc "base64_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "base64_demo")
          "base64_demo" "main.emo");
    tc "hex_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "hex_demo")
          "hex_demo" "main.emo");
    tc "crypto_hash compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "crypto_hash")
          "crypto_hash" "main.emo");
    tc "rand_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "rand_demo")
          "rand_demo" "main.emo");
    tc "uuid_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "uuid_demo")
          "uuid_demo" "main.emo");
    tc "crypto_aead compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "crypto_aead")
          "crypto_aead" "main.emo");
    tc "crypto_sign compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "crypto_sign")
          "crypto_sign" "main.emo");
    tc "gc_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example ~target:"c"
          (Filename.concat (examples_dir ()) "gc_demo")
          "gc_demo" "main.emo");
    tc "crypto_ecdh compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "crypto_ecdh")
          "crypto_ecdh" "main.emo");
    tc "math_special compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "math_special")
          "math_special" "main.emo");
    tc "math_elefunt compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "math_elefunt")
          "math_elefunt" "main.emo");
    tc "slog_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "slog_demo")
          "slog_demo" "main.emo");
    tc "bufio_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "bufio_demo")
          "bufio_demo" "main.emo");
    tc "printf_demo compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "printf_demo")
          "printf_demo" "main.emo");
    tc "sync_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "sync_demo")
          "sync_demo" "main.emo");
    tc "time_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "time_demo")
          "time_demo" "main.emo");
    tc "plot_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "plot_demo")
          "plot_demo" "main.emo");
    tc "plot_canvas compiles to a binary with the interpreter's output"
      (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "plot_canvas")
          "plot_canvas" "main.emo");
    tc "string_methods compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "string_methods")
          "string_methods" "main.emo");
    tc "array_methods compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "array_methods")
          "array_methods" "main.emo");
    tc "png_demo compiles to a binary with the interpreter's output" (fun () ->
        use_workspace_registry () |> ignore;
        bootstrap_example
          (Filename.concat (examples_dir ()) "png_demo")
          "png_demo" "main.emo");
    tc "atomic_cell compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "atomic_cell")
          "atomic_cell" "main.emo");
    tc "builtin_names compiles to a binary with the interpreter's output"
      (fun () ->
        bootstrap_example
          (Filename.concat (examples_dir ()) "builtin_names")
          "builtin_names" "main.emo");
  ]

let cross_module_tests =
  let ui_source =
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
  in
  let codes_of ds =
    String.concat ","
      (List.map
         (fun d ->
           match d.Emo_support.Diagnostic.code with Some c -> c | None -> "?")
         ds)
  in
  [
    tc "a type declaration names another module's type" (fun () ->
        let entry =
          with_project
            [
              ("ui.emo", ui_source);
              ( "app.emo",
                {|def view() ui.VNode {
  return ui.make()
}

const v = view()
println(v.kind())|}
              );
            ]
            "app.emo"
        in
        match Emo_project.check_entry ~target:None ~entry_file:entry with
        | [] -> ()
        | ds -> Alcotest.fail ("codes: " ^ codes_of ds));
    tc "the same type name in two modules is two distinct types" (fun () ->
        let entry =
          with_project
            [
              ( "a.emo",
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
|}
              );
              ( "b.emo",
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
|}
              );
              ( "main.emo",
                "println(a.make().weight())\nprintln(b.make().weight())" );
            ]
            "main.emo"
        in
        match Emo_project.check_entry ~target:None ~entry_file:entry with
        | [] -> ()
        | ds -> Alcotest.fail ("codes: " ^ codes_of ds));
    tc "the split runs end to end" (fun () ->
        let entry =
          with_project
            [
              ("ui.emo", ui_source);
              ( "app.emo",
                {|def view() ui.VNode {
  return ui.make()
}

println(view().kind())|}
              );
            ]
            "app.emo"
        in
        let output =
          capture_output (fun () ->
              try
                ignore (Emo_project.run_entry ~entry_file:entry ~check:true ())
              with
              | Emo_project.Static_errors ds -> Alcotest.fail (codes_of ds)
              | e -> Alcotest.fail (Printexc.to_string e))
        in
        Alcotest.(check string) "output" "control\n" output);
    tc "another module's struct constructs, its enum answers" (fun () ->
        let entry =
          with_project
            [
              ( "geo.emo",
                {|enum Color { red, green }

struct Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }

  def show() String {
    return "(${self.x}, ${self.y})"
  }
}

struct Swatch {
  def init(c Color) {
    self.c = c
  }

  def kind() Color {
    return self.c
  }
}
|}
              );
              ( "main.emo",
                {|const p = geo.Point.new(x: 3, y: 4)
println(p.show())
println(p.is(geo.Point))
const s = geo.Swatch.new(geo.Color.green)
if s.kind() == geo.Color.green {
  println("green it is")
}|}
              );
            ]
            "main.emo"
        in
        let interpreted =
          capture_output (fun () ->
              try
                ignore (Emo_project.run_entry ~entry_file:entry ~check:true ())
              with
              | Emo_project.Static_errors ds -> Alcotest.fail (codes_of ds)
              | e -> Alcotest.fail (Printexc.to_string e))
        in
        Alcotest.(check string)
          "interpreter" "(3, 4)\ntrue\ngreen it is\n" interpreted;
        (* The same program compiles on the c target: the bare
           constructor lowers to the declaring module's mangled
           wrapper. *)
        let bin = Filename.concat (Filename.dirname entry) "xmod-c" in
        let build_out, _, status =
          Emo_test_support.run_cmd
            (Printf.sprintf
               "exec 2>&1; cd %s && %s build main.emo --target c -o %s"
               (Filename.quote (Filename.dirname entry))
               (Filename.quote (emo_exe_path ()))
               (Filename.quote bin))
        in
        (match status with
        | Unix.WEXITED 0 -> ()
        | _ -> Alcotest.fail ("c build failed: " ^ build_out));
        let compiled, _, _ = Emo_test_support.run_cmd (Filename.quote bin) in
        Alcotest.(check string) "c target" interpreted compiled);
  ]

(* The registry endpoint a project resolves against: EMO_REGISTRY wins (an
   http(s) value selects the service over HTTP, anything else a filesystem
   directory), then the manifest's `registry` field, then the bundled
   standard library. Under an HTTP registry, unscoped (stdlib-owned) names
   route to the bundled stdlib. *)
let with_env var value f =
  let old = Sys.getenv_opt var in
  Unix.putenv var value;
  Fun.protect
    ~finally:(fun () ->
      match old with Some v -> Unix.putenv var v | None -> Unix.putenv var "")
    f

let manifest_with_registry field_line =
  Emo_pkg.parse_manifest ~file:"package.emo"
    ~source:
      (Printf.sprintf
         {|package {
  name = "acme/app"
  version = "0.1.0"
  targets = ["c"]
  %s
  deps {}
}|}
         field_line)

(* Maps the request URL's suffix to the embedded program's printed output;
   any uncanned URL fails, so a misrouted request is loud. *)
let fake_runner ~(routes : (string * (int * string)) list) :
    Emo_pkg.Http_registry.runner =
 fun ~program:_ ~globals ->
  let url =
    match List.assoc_opt "__url" globals with
    | Some (Emo_eval.String u) -> u
    | _ -> ""
  in
  match
    List.find_opt
      (fun (suffix, _) ->
        let n = String.length suffix in
        String.length url >= n
        && String.sub url (String.length url - n) n = suffix)
      routes
  with
  | Some (_, (status, body)) -> Ok (Printf.sprintf "%d\n%s" status body)
  | None -> Error ("no canned response for " ^ url)

let registry_routing_tests =
  [
    tc "an endpoint string is a URL registry or a directory" (fun () ->
        (match Emo_project.endpoint_of_string "https://pkgs.example" with
        | Emo_pkg.Registry.Http url ->
            Alcotest.(check string) "url" "https://pkgs.example" url
        | _ -> Alcotest.fail "expected Http");
        (match Emo_project.endpoint_of_string "http://127.0.0.1:1905" with
        | Emo_pkg.Registry.Http _ -> ()
        | _ -> Alcotest.fail "expected Http");
        match Emo_project.endpoint_of_string "/srv/registry" with
        | Emo_pkg.Registry.Fs_dir dir ->
            Alcotest.(check string) "dir" "/srv/registry" dir
        | _ -> Alcotest.fail "expected Fs_dir");
    tc "EMO_REGISTRY wins over the manifest field" (fun () ->
        let m = manifest_with_registry {|registry = "https://pkgs.example"|} in
        with_env "EMO_REGISTRY" "/tmp/fs-registry" (fun () ->
            match Emo_project.registry ~manifest:m with
            | Emo_pkg.Registry.Fs_dir dir ->
                Alcotest.(check string) "env dir" "/tmp/fs-registry" dir
            | _ -> Alcotest.fail "expected the env registry"));
    tc "the manifest field is used when EMO_REGISTRY is unset" (fun () ->
        let m = manifest_with_registry {|registry = "https://pkgs.example"|} in
        with_env "EMO_REGISTRY" "" (fun () ->
            match Emo_project.registry ~manifest:m with
            | Emo_pkg.Registry.Http url ->
                Alcotest.(check string)
                  "manifest url" "https://pkgs.example" url
            | _ -> Alcotest.fail "expected the manifest registry"));
    tc "the bundled stdlib serves by default" (fun () ->
        with_env "EMO_REGISTRY" "" (fun () ->
            match
              Emo_project.registry ~manifest:(manifest_with_registry "")
            with
            | Emo_pkg.Registry.Embedded -> ()
            | _ -> Alcotest.fail "expected Embedded"));
    tc "under HTTP, unscoped names route to the bundled stdlib" (fun () ->
        let reg = Emo_pkg.Registry.Http "http://pkgs.test" in
        (match Emo_project.registry_for_name ~registry:reg "json" with
        | Emo_pkg.Registry.Embedded -> ()
        | _ -> Alcotest.fail "expected Embedded for the stdlib name");
        (match Emo_project.registry_for_name ~registry:reg "acme/p" with
        | Emo_pkg.Registry.Http url ->
            Alcotest.(check string) "stays HTTP" "http://pkgs.test" url
        | _ -> Alcotest.fail "expected Http for the scoped name");
        let fs = Emo_pkg.Registry.Fs_dir "/x" in
        match Emo_project.registry_for_name ~registry:fs "json" with
        | Emo_pkg.Registry.Fs_dir _ -> ()
        | _ -> Alcotest.fail "a filesystem registry keeps stdlib names");
    tc "the closure merges an HTTP package's stdlib dependency" (fun () ->
        (* acme/p@1.0.0 depends on stdlib's json: the index covers both —
           acme/p from the HTTP endpoint, json from the bundled stdlib. *)
        let runner =
          fake_runner
            ~routes:
              [
                ( "/api/v1/packages/acme/p/versions",
                  (200, "1.0.0\tsum1\tc\tfalse\n") );
                ( "/api/v1/dependencies?packages=acme/p",
                  (200, "acme/p\t1.0.0\tjson=0.1.0\tfalse\n") );
              ]
        in
        let index =
          Emo_project.index_closure_routed ~runner
            ~registry:(Emo_pkg.Registry.Http "http://pkgs.test")
            ~manifest_dir:"/tmp" [ "acme/p" ]
        in
        (match List.assoc_opt "acme/p" index with
        | Some [ pv ] ->
            Alcotest.(check string)
              "checksum" "sum1" pv.Emo_pkg.Resolve.pv_checksum
        | _ -> Alcotest.fail "expected acme/p in the index");
        match List.assoc_opt "json" index with
        | Some (_ :: _) -> ()
        | _ -> Alcotest.fail "expected json from the bundled stdlib");
    tc "an unscoped fetch under HTTP needs no request" (fun () ->
        let runner = fake_runner ~routes:[] in
        let json_version =
          match
            List.rev
              (Emo_pkg.Registry.versions Emo_pkg.Registry.Embedded ~name:"json")
          with
          | version :: _ -> version
          | [] -> Alcotest.fail "the bundled stdlib has no json"
        in
        let f =
          Emo_project.fetch_routed ~runner
            ~registry:(Emo_pkg.Registry.Http "http://pkgs.test")
            ~manifest_dir:"/tmp" ~name:"json" ~version:json_version
            ~expected_checksum:None
        in
        Alcotest.(check string) "name" "json" f.Emo_pkg.Registry.f_name);
    tc "a lockfile checksum is enforced on fetch" (fun () ->
        let runner = fake_runner ~routes:[] in
        let reg = Emo_pkg.Registry.Fs_dir registry_dir in
        let version =
          match Emo_pkg.Version.parse "2.3.1" with
          | Ok version -> version
          | Error m -> Alcotest.fail m
        in
        let good =
          match Emo_pkg.Registry.fetch reg ~name:"acme/json_tools" ~version with
          | Ok f -> f.Emo_pkg.Registry.f_checksum
          | Error m -> Alcotest.fail m
        in
        (match
           Emo_project.fetch_routed ~runner ~registry:reg ~manifest_dir:"/tmp"
             ~name:"acme/json_tools" ~version
             ~expected_checksum:(Some (String.make 64 '0'))
         with
        | _ -> Alcotest.fail "expected a checksum mismatch"
        | exception Emo_project.Static_errors ds -> (
            match ds with
            | [ d ] ->
                Alcotest.(check string)
                  "code" "E5007"
                  (match d.Emo_support.Diagnostic.code with
                  | Some c -> c
                  | None -> "?");
                Alcotest.(check bool)
                  "names the mismatch" true
                  (contains_substring d.Emo_support.Diagnostic.message
                     "checksum mismatch")
            | _ -> Alcotest.fail "expected exactly one diagnostic"));
        (* the recorded checksum passes the same gate *)
        let f =
          Emo_project.fetch_routed ~runner ~registry:reg ~manifest_dir:"/tmp"
            ~name:"acme/json_tools" ~version ~expected_checksum:(Some good)
        in
        Alcotest.(check string) "fetched" good f.Emo_pkg.Registry.f_checksum);
  ]

let command_target_tests =
  let metal_app ?(body = "println(pure_metal.answer())\n") () =
    with_project
      [
        ( "package.emo",
          {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/pure_metal" = "1.0.0"
  }
}
|}
        );
        ("main.emo", "import \"acme/pure_metal\"\n" ^ body);
      ]
      "main.emo"
  in
  let messages ds =
    String.concat " | " (List.map (fun d -> d.Diagnostic.message) ds)
  in
  [
    tc "`emo check` defaults to a riscv64-only package's declared target"
      (fun () ->
        let entry =
          metal_app
            ~body:
              "def word(a Int64) Int64 { return peek64(a) }\n\
               println(pure_metal.answer())\n"
            ()
        in
        with_registry (fun () ->
            let ds = Emo_project.check_entry ~target:None ~entry_file:entry in
            Alcotest.(check string) "clean" "" (messages ds)));
    tc "`emo check` default stays `c` when `c` is declared" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/json_tools" = "2.3.1"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/json_tools"
println(json_tools.parse("hi"))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.check_entry ~target:None ~entry_file:entry with
            | _ -> Alcotest.fail "expected default c to refuse wasm-only dep"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool) "E5007" true (has_code ds "E5007");
                Alcotest.(check bool)
                  "names the dep and `c`" true
                  (contains_substring (messages ds) "acme/json_tools"
                  && contains_substring (messages ds) "`c`")));
    tc "`emo check` explicit target resolves and checks for that target"
      (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["wasm"]

  deps {
    "acme/json_tools" = "2.3.1"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/json_tools"
println(json_tools.parse("hi"))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let ds =
              Emo_project.check_entry ~target:(Some "wasm") ~entry_file:entry
            in
            Alcotest.(check string) "wasm check clean" "" (messages ds)));
    tc "`emo check` explicit `c` still refuses a riscv64-only dependency"
      (fun () ->
        let entry = metal_app () in
        with_registry (fun () ->
            match
              Emo_project.check_entry ~target:(Some "c") ~entry_file:entry
            with
            | _ -> Alcotest.fail "expected c check to refuse"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool) "E5007" true (has_code ds "E5007");
                Alcotest.(check bool)
                  "names `c`" true
                  (contains_substring (messages ds) "`c`")));
    tc "`emo check` refuses an unknown --target by name" (fun () ->
        let entry = metal_app () in
        with_registry (fun () ->
            match
              Emo_project.check_entry ~target:(Some "nope") ~entry_file:entry
            with
            | _ -> Alcotest.fail "expected unknown target refusal"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool)
                  "names unknown target" true
                  (contains_substring (messages ds) "unknown target `nope`")));
    tc "interpreted run loads a riscv64-only pure-Emo dependency" (fun () ->
        let entry = metal_app () in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "42\n" output));
    tc "interpreted run loads a wasm-only pure-Emo dependency" (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "acme/json_tools" = "2.3.1"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/json_tools"
println(json_tools.parse("hi"))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  ignore
                    (Emo_project.run_entry ~entry_file:entry ~check:true ()))
            in
            Alcotest.(check string) "output" "hi\n" output));
    tc "`emo test` loads riscv64-only and wasm-only pure-Emo dependencies"
      (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/pure_metal" = "1.0.0"
    "acme/json_tools" = "2.3.1"
  }
}
|}
              );
              ( "main.emo",
                "import \"acme/pure_metal\"\nprintln(pure_metal.answer())\n" );
              ( "test/pure.emo",
                {|import "acme/pure_metal"
import "acme/json_tools"

def test_both() {
  expect_equal(42, pure_metal.answer())
  expect_equal("hi", json_tools.parse("hi"))
}
|}
              );
            ]
            "main.emo"
        in
        let dir = Filename.dirname entry in
        with_registry (fun () ->
            Sys.chdir dir;
            let results = Emo_project.run_tests ~on_warning:(fun _ -> ()) () in
            Alcotest.(check int) "one test" 1 (List.length results);
            match results with
            | [ r ] -> (
                match r.Emo_project.t_outcome with
                | Emo_project.Passed -> ()
                | _ -> Alcotest.fail "expected the test to pass")
            | _ -> Alcotest.fail "expected one result"));
    tc "interpreted run names the interpreter, not `c`, for metal doors"
      (fun () ->
        let entry =
          with_project
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "acme/metal_mem" = "1.0.0"
  }
}
|}
              );
              ( "main.emo",
                {|import "acme/metal_mem"
println(metal_mem.read_word(16))
|} );
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected interpreter check to refuse peek64"
            | exception Emo_project.Static_errors ds ->
                Alcotest.(check bool) "E4028" true (has_code ds "E4028");
                Alcotest.(check bool)
                  "no `c` dependency complaint" false
                  (contains_substring (messages ds)
                     "does not declare the `c` target");
                Alcotest.(check bool)
                  "names interpreter" true
                  (List.exists
                     (fun d ->
                       d.Diagnostic.code = Some "E4028"
                       && contains_substring d.Diagnostic.message
                            "`interpreter`")
                     ds)));
  ]

let syscall_signal_surface_tests =
  let with_bundled f =
    let saved = Sys.getenv_opt "EMO_REGISTRY" in
    Unix.putenv "EMO_REGISTRY" "";
    Fun.protect
      ~finally:(fun () ->
        match saved with
        | Some v -> Unix.putenv "EMO_REGISTRY" v
        | None -> Unix.putenv "EMO_REGISTRY" "")
      f
  in
  let messages ds =
    String.concat " | " (List.map (fun d -> d.Diagnostic.message) ds)
  in
  let check_diagnostics entry =
    try Emo_project.check_entry ~target:(Some "riscv64") ~entry_file:entry
    with Emo_project.Static_errors ds -> ds
  in
  let manifest =
    {|package {
  name = "local/sigapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "syscall" = "0.1.0"
  }
}
|}
  in
  [
    tc "the signal wrappers type-check for riscv64" (fun () ->
        with_bundled (fun () ->
            let entry =
              with_project
                [
                  ("package.emo", manifest);
                  ( "main.emo",
                    {|import "syscall"

def main() {
  var m = 0
  case syscall.sig_mask(0, 8192) {
    (R.ok, old) then { m = old }
    (R.error, why) then { println(why) }
  }
  const p = syscall.sig_pending()
  case syscall.sig_action(13, 1) {
    (R.ok, prev) then { m = m + prev }
    (R.error, why) then { println(why) }
  }
  case syscall.kill(0, 0) {
    (R.ok, _) then {}
    (R.error, why) then { println(why) }
  }
  case syscall.pipe_write(8, 0, 0) {
    (R.ok, _) then {}
    (R.error, why) then {
      if why == syscall.why_of(0 - 32) {
        m = m + 1
      }
    }
  }
  println(m + p)
}

main()
|}
                  );
                ]
                "main.emo"
            in
            let ds = check_diagnostics entry in
            Alcotest.(check string) "clean check" "" (messages ds)));
    tc "sig_action returns a result pair, not a bare Int64" (fun () ->
        with_bundled (fun () ->
            let entry =
              with_project
                [
                  ("package.emo", manifest);
                  ( "main.emo",
                    {|import "syscall"
def need_i64(x Int64) Int64 { return x }
println(need_i64(syscall.sig_action(13, 1)))
|}
                  );
                ]
                "main.emo"
            in
            let ds = check_diagnostics entry in
            Alcotest.(check bool) "refused" true (ds <> [])));
    tc "sig_mask refuses a non-Int64 mask" (fun () ->
        with_bundled (fun () ->
            let entry =
              with_project
                [
                  ("package.emo", manifest);
                  ( "main.emo",
                    {|import "syscall"
const m = syscall.sig_mask(0, "bad")
|}
                  );
                ]
                "main.emo"
            in
            let ds = check_diagnostics entry in
            Alcotest.(check bool) "refused" true (ds <> [])));
  ]

let macro_boundary_tests =
  let equality_source =
    {|// @macro_tools.eq
struct Point {
  def init(x Int64) {
    self.x = x
  }
}

const p1 = Point.new(x: 1)
const p2 = Point.new(x: 1)
const p3 = Point.new(x: 2)
println(p1.eq?(p2))
println(p1.eq?(p3))
|}
  in
  let manifest deps =
    Printf.sprintf
      {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {%s}
}
|}
      deps
  in
  [
    tc "a declared package dependency's macro applies" (fun () ->
        let entry =
          with_project
            [
              ("package.emo", manifest " \"acme/macro_tools\" = \"1.0.0\" ");
              ("main.emo", equality_source);
            ]
            "main.emo"
        in
        with_registry (fun () ->
            let output =
              capture_output (fun () ->
                  try
                    ignore
                      (Emo_project.run_entry ~entry_file:entry ~check:true ())
                  with Emo_project.Static_errors ds ->
                    Alcotest.fail ("codes: " ^ codes_dump ds))
            in
            Alcotest.(check string) "generated equality" "true\nfalse\n" output));
    tc "an undeclared transitive package's macro is refused with E5008"
      (fun () ->
        let entry =
          with_project
            [
              ("package.emo", manifest " \"acme/macro_host\" = \"1.0.0\" ");
              ("main.emo", equality_source);
            ]
            "main.emo"
        in
        with_registry (fun () ->
            match Emo_project.run_entry ~entry_file:entry ~check:true () with
            | _ -> Alcotest.fail "expected E5008"
            | exception Emo_project.Static_errors ds ->
                if not (has_code ds "E5008") then
                  Alcotest.fail ("codes: " ^ codes_dump ds);
                let message =
                  String.concat " "
                    (List.map
                       (fun (d : Emo_support.Diagnostic.t) -> d.message)
                       ds)
                in
                Alcotest.(check bool)
                  "names the undeclared package" true
                  (contains_substring message
                     "the project does not declare `macro_tools` in its deps")));
  ]

let () =
  let all_groups =
    [
      ("resolution", resolution_tests);
      ("load", load_tests);
      ("privacy", privacy_tests);
      ("cycle", cycle_tests);
      ("cache", cache_tests);
      ("deps", deps_tests);
      ("resolve", resolve_tests);
      ("sched", sched_tests);
      ("test_runner", test_runner_tests);
      ("shop_golden", shop_golden_tests);
      ("compiled_sched", compiled_sched_tests);
      ("stdlib_http", stdlib_http_tests);
      ("emosh_golden", emosh_golden_tests);
      ("stdlib_import", stdlib_import_tests);
      ("ffi", ffi_tests);
      ("native_dep", native_dep_tests);
      ("riscv_native", riscv_native_tests);
      ("cross_module", cross_module_tests);
      ("command_targets", command_target_tests);
      ("syscall_signal_surface", syscall_signal_surface_tests);
      ("macro_boundary", macro_boundary_tests);
    ]
  in
  (* The example-driven group compiles and runs a whole example per case,
     the suite's long pole. It is opt-in: `dune build @bootstrap` (just
     test-bootstrap) sets the env var and runs only that group; a plain
     `dune test` leaves it out. *)
  let groups =
    match Sys.getenv_opt "EMO_BOOTSTRAP" with
    | Some "1" ->
        use_workspace_registry () |> ignore;
        [ ("bootstrap", close_under_reader_tests @ bootstrap_tests) ]
    | _ -> all_groups
  in
  Alcotest.run ~bail:true "emo_project" (Emo_test_support.sharded groups)
