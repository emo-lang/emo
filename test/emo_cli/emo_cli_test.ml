let tc name f = Alcotest.test_case name `Quick f
let run_cmd = Emo_test_support.run_cmd

(* erlc is the suite's slowest target, so beam builds are opt-in:
   EMO_BEAM=1 (dune build @beam, just test-beam, just test-full)
   enables them; a plain `dune test` leaves them out. *)
let beam_enabled = Sys.getenv_opt "EMO_BEAM" = Some "1"
let skip_unless_beam () = if not beam_enabled then Alcotest.skip ()

let contains hay needle =
  let n = String.length needle in
  let rec go i =
    i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1))
  in
  go 0

(* A scratch directory for fixture programs; files persist for the run.
   Each process gets its own root: two concurrent runs of this executable
   (for example two dune aliases over the same groups) never share an
   output binary or wasm module path, so one run cannot replace or
   truncate an artifact another is executing. Stale roots left by dead
   processes are removed when a new run starts; roots of live processes
   (checked with signal 0) are left alone. Symlinks are unlinked, never
   followed. *)
let scratch =
  let prefix = "emo-cli-test-fixtures-" in
  let tmp = Filename.get_temp_dir_name () in
  let remove_tree path =
    (* A stale root's removal races every other starting process's own
       cleanup: a listed entry may disappear between the readdir and the
       recursive walk, so every step tolerates a vanished path. *)
    let rec go p =
      match try Some (Unix.lstat p) with Unix.Unix_error _ -> None with
      | Some { Unix.st_kind = Unix.S_DIR; _ } -> (
          (try Array.iter (fun n -> go (Filename.concat p n)) (Sys.readdir p)
           with Sys_error _ -> ());
          try Unix.rmdir p with Unix.Unix_error _ -> ())
      | Some _ -> ( try Sys.remove p with _ -> ())
      | None -> ()
    in
    try go path with _ -> ()
  in
  let stale_roots =
    try Array.to_list (Sys.readdir tmp) |> List.sort String.compare
    with Sys_error _ -> []
  in
  List.iter
    (fun entry ->
      if
        String.length entry > String.length prefix
        && String.sub entry 0 (String.length prefix) = prefix
      then
        let suffix =
          String.sub entry (String.length prefix)
            (String.length entry - String.length prefix)
        in
        match int_of_string_opt suffix with
        | Some pid when pid <> Unix.getpid () -> (
            match Unix.kill pid 0 with
            | () -> ()
            | exception Unix.Unix_error (Unix.ESRCH, _, _) ->
                remove_tree (Filename.concat tmp entry)
            | exception Unix.Unix_error _ -> ())
        | _ -> ())
    stale_roots;
  let root = Filename.concat tmp (prefix ^ string_of_int (Unix.getpid ())) in
  (if not (Sys.file_exists root) then try Unix.mkdir root 0o755 with _ -> ());
  root

(* The registry arrives relative to the directory dune runs the tests in,
   and a fixture resolves its dependencies from inside its own project
   directory, so pin the path before anything else runs. *)
let () =
  match Sys.getenv_opt "EMO_REGISTRY" with
  | Some dir when dir <> "" -> Unix.putenv "EMO_REGISTRY" (Unix.realpath dir)
  | _ -> ()

(* The manifest every scratch project carries: without a package.emo in
   the working directory there is no project at all (E5010). *)
let default_manifest =
  {|package {
  name = "local/scratch"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|}

let write_file path source =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
  let oc = open_out_bin path in
  output_string oc source;
  close_out oc

let in_dir dir f =
  let previous = Sys.getcwd () in
  Sys.chdir dir;
  Fun.protect ~finally:(fun () -> Sys.chdir previous) f

(* A fixture lives in a project of its own: its own directory, its own
   package.emo. Discovery reads the whole rooted tree, so fixtures sharing
   a root would let one broken file poison every sibling. The manifest is
   overridable for a snippet whose own package declares dependencies. *)
let fixture ?(manifest = default_manifest) name source =
  let dir = Filename.concat scratch (Filename.remove_extension name) in
  let path = Filename.concat dir name in
  write_file (Filename.concat dir "package.emo") manifest;
  write_file path source;
  path

(* The commands root themselves where they stand, so every call runs from
   the fixture's own project directory. *)
let run_fixture file =
  in_dir (Filename.dirname file) (fun () ->
      Emo_cli.run_file ~file ~color:false ~error_limit:20)

let run_tests =
  [
    tc "a successful program exits 0" (fun () ->
        let file = fixture "ok.emo" "const x = 1\nprintln(x + 1)\n" in
        Alcotest.(check int) "exit" 0 (run_fixture file));
    tc "a parse error exits 65" (fun () ->
        let file = fixture "parse.emo" "const x =\n1\n" in
        Alcotest.(check int) "exit" 65 (run_fixture file));
    tc "a runtime type error exits 70" (fun () ->
        (* The value's type is Unknown to the checker; the runtime hits it. *)
        let file =
          fixture "runtime.emo"
            {|const m = Map.new()
m.set("v", "a")
const v = m.get("v")
println(v + 1)|}
        in
        Alcotest.(check int) "exit" 70 (run_fixture file));
    tc "a certain type error exits 65 before running" (fun () ->
        let file = fixture "checked.emo" {|println(1 + "a")|} in
        Alcotest.(check int) "exit" 65 (run_fixture file));
    tc "an uncaught exception exits 1" (fun () ->
        let file =
          fixture "raise.emo" {|raise Exception.new(message: "boom")|}
        in
        Alcotest.(check int) "exit" 1 (run_fixture file));
    tc "an unreadable file exits 66" (fun () ->
        Alcotest.(check int)
          "exit" 66
          (Emo_cli.run_file
             ~file:(Filename.concat scratch "missing.emo")
             ~color:false ~error_limit:20));
    tc "os.argv answers the file and the run's trailing arguments" (fun () ->
        let manifest =
          {|package {
  name = "emo/argv-probe"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "os" = "0.1.0"
  }
}
|}
        in
        let file =
          fixture ~manifest "argv.emo"
            {|import "os"
const a = os.argv()
println(a.length().to_string())
println(a[0])
println(a[1])
println(a[2])|}
        in
        let capture = Filename.concat scratch "argv.out" in
        let saved_stdout = Unix.dup Unix.stdout in
        let oc =
          Unix.openfile capture
            [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ]
            0o644
        in
        Unix.dup2 oc Unix.stdout;
        let code =
          in_dir (Filename.dirname file) (fun () ->
              Emo_cli.run_file_args ~args:[ "x"; "y" ] ~file:"argv.emo"
                ~color:false ~error_limit:20)
        in
        Unix.dup2 saved_stdout Unix.stdout;
        Unix.close oc;
        Unix.close saved_stdout;
        let ic = open_in capture in
        let out = really_input_string ic (in_channel_length ic) in
        close_in ic;
        Alcotest.(check int) "exit" 0 code;
        Alcotest.(check string)
          "the file leads, the arguments follow" "3\nargv.emo\nx\ny\n" out);
  ]

(* The curfew: a run that will not end gets stopped by the clock the
   toolchain holds for it — exit 124, the number timeout(1) answers too —
   while a program that makes its curfew is untouched by it. *)
let curfew_tests =
  [
    tc "a runaway loop stops at its curfew with exit 124" (fun () ->
        let file =
          fixture "curfew.emo"
            "println(\"before\")\nvar n = 0\nwhile true {\n  n = n + 1\n}\n"
        in
        Alcotest.(check int)
          "exit" 124
          (in_dir (Filename.dirname file) (fun () ->
               Emo_eval.set_curfew ~seconds:1.0;
               let code =
                 try Emo_cli.run_file ~file ~color:false ~error_limit:20
                 with Emo_eval.Curfew_exceeded _ -> 124
               in
               Emo_eval.clear_curfew ();
               code)));
    tc "a program that makes its curfew is untouched" (fun () ->
        let file = fixture "curfew_ok.emo" "println(\"fine\")\n" in
        Alcotest.(check int)
          "exit" 0
          (in_dir (Filename.dirname file) (fun () ->
               Emo_eval.set_curfew ~seconds:5.0;
               let code =
                 try Emo_cli.run_file ~file ~color:false ~error_limit:20
                 with Emo_eval.Curfew_exceeded _ -> 124
               in
               Emo_eval.clear_curfew ();
               code)));
  ]

let contains hay needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then false
    else if String.equal (String.sub hay i n) needle then true
    else go (i + 1)
  in
  go 0

let queue_input lines =
  let q = ref lines in
  fun _ ->
    match !q with
    | [] -> Emo_cli.Eof
    | line :: rest ->
        q := rest;
        Emo_cli.Line line

let repl_tests =
  [
    tc "expression lines echo their value" (fun () ->
        let out = Buffer.create 64 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ "1 + 2"; "exit" ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string) "output" "= 3\n" (Buffer.contents out));
    tc "definitions register and the environment persists" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:
            (queue_input
               [
                 "def double(n Int64) Int64 {";
                 "  return n * 2";
                 "}";
                 "double(21)";
                 "exit";
               ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string) "output" "= 42\n" (Buffer.contents out));
    tc "runtime errors print and the environment survives" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ "println(nope)"; "40 + 2"; "exit" ])
          ~output:(Buffer.add_string out);
        let text = Buffer.contents out in
        Alcotest.(check bool) "error reported" true (contains text "E3002");
        Alcotest.(check bool) "env survives" true (contains text "= 42"));
    tc "an uncaught raise prints and the repl survives" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:
            (queue_input
               [ {|raise Exception.new(message: "boom")|}; "2 * 3"; "exit" ])
          ~output:(Buffer.add_string out);
        let text = Buffer.contents out in
        Alcotest.(check bool) "raise reported" true (contains text "E3010");
        Alcotest.(check bool) "env survives" true (contains text "= 6"));
    tc "classes register in the repl" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:
            (queue_input
               [
                 "class Greeter {";
                 "  def init() {}";
                 "";
                 "  def greet() String {";
                 "    return \"hi\"";
                 "  }";
                 "}";
                 "Greeter.new().greet()";
                 "exit";
               ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string) "output" "= \"hi\"\n" (Buffer.contents out));
    tc "string results echo quoted and escaped" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:
            (queue_input
               [
                 {|"33"|};
                 {|"a\nb"|};
                 {|(1, "hi", ["x"])|};
                 {|{ "k": "v" }|};
                 "exit";
               ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string)
          "output"
          "= \"33\"\n= \"a\\nb\"\n= (1, \"hi\", [\"x\"])\n= {\"k\": \"v\"}\n"
          (Buffer.contents out));
    tc "println in the repl prints strings bare and the echo quotes them"
      (fun () ->
        let out = Buffer.create 128 in
        let printed = Buffer.create 128 in
        Emo_eval.set_output (Buffer.add_string printed);
        Fun.protect
          ~finally:(fun () ->
            Emo_eval.set_output (fun s ->
                print_string s;
                flush stdout))
          (fun () ->
            Emo_cli.repl_loop ~prompt:false
              ~input:
                (queue_input
                   [ {|println("33")|}; {|println((R.ok, "33"))|}; "exit" ])
              ~output:(Buffer.add_string out));
        Alcotest.(check string)
          "printed" "33\n(ok, 33)\n" (Buffer.contents printed);
        Alcotest.(check string)
          "echo" "= \"33\"\n= (ok, \"33\")\n" (Buffer.contents out));
    tc "an import fetches the standard library's package" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:
            (queue_input [ "import \"math\""; "math.pow(2.0, 10.0)"; "exit" ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string) "output" "= 1024.0\n" (Buffer.contents out));
    tc "a scoped import refuses and the repl survives" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ {|import "acme/leaf"|}; "1 + 1"; "exit" ])
          ~output:(Buffer.add_string out);
        let text = Buffer.contents out in
        Alcotest.(check bool) "refusal reported" true (contains text "E5015");
        Alcotest.(check bool) "env survives" true (contains text "= 2"));
    tc "a `return` outside every function is refused and the repl survives"
      (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ {|return (1, "hi")|}; "40 + 2"; "exit" ])
          ~output:(Buffer.add_string out);
        let text = Buffer.contents out in
        Alcotest.(check bool) "refusal reported" true (contains text "E4033");
        Alcotest.(check bool) "env survives" true (contains text "= 42"));
    tc "a bare `return` ends the input silently and the repl survives"
      (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ "return"; "40 + 2"; "exit" ])
          ~output:(Buffer.add_string out);
        Alcotest.(check string)
          "no refusal, env survives" "= 42\n" (Buffer.contents out));
    tc "a `break` outside a loop is refused and the repl survives" (fun () ->
        let out = Buffer.create 128 in
        Emo_cli.repl_loop ~prompt:false
          ~input:(queue_input [ "break"; "40 + 2"; "exit" ])
          ~output:(Buffer.add_string out);
        let text = Buffer.contents out in
        Alcotest.(check bool) "refusal reported" true (contains text "E4022");
        Alcotest.(check bool) "env survives" true (contains text "= 42"));
  ]

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

(* The editor tests ride upstream's LINENOISE_ASSUME_TTY hook: the raw-mode
   setup is skipped, so the real C editor runs over a pipe — the keystrokes
   carry the bytes a terminal would send (Enter as CR; a bare LF would be
   inserted into the buffer), and the rendering falls into /dev/null. *)
let feed_keys (session : (string -> Emo_cli.answer) -> 'a)
    (keys : (string -> unit) -> unit) : 'a =
  (* Upstream's two test hooks: the raw-mode setup is skipped, and the
     width comes from the env instead of the ioctl — fd 1 is no
     terminal under dune, and the ioctl's fallback queries the cursor
     by consuming the keystrokes. *)
  Unix.putenv "LINENOISE_ASSUME_TTY" "1";
  Unix.putenv "LINENOISE_COLS" "80";
  let reads, writes = Unix.pipe () in
  let saved_stdin = Unix.dup Unix.stdin in
  let saved_stdout = Unix.dup Unix.stdout in
  let null = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
  Unix.dup2 reads Unix.stdin;
  Unix.dup2 null Unix.stdout;
  Unix.close reads;
  Unix.close null;
  Fun.protect
    (fun () ->
      keys (fun s ->
          let len = String.length s in
          if len > 0 && Unix.write writes (Bytes.of_string s) 0 len < len then
            Alcotest.fail "the keystroke write fell short");
      Unix.close writes;
      session Emo_cli.editor_answer)
    ~finally:(fun () ->
      (try Unix.close writes with _ -> ());
      Unix.dup2 saved_stdin Unix.stdin;
      Unix.close saved_stdin;
      Unix.dup2 saved_stdout Unix.stdout;
      Unix.close saved_stdout)

let linenoise_tests =
  [
    tc "the continuation prompt indents by the open-bracket depth" (fun () ->
        Alcotest.(check string)
          "one open brace" "...   "
          (Emo_cli.continuation_prompt "def double(n Int64) Int64 {");
        Alcotest.(check string)
          "two open braces" "...     "
          (Emo_cli.continuation_prompt "if x { if y {");
        Alcotest.(check string)
          "an unterminated string keeps the plain dots" "... "
          (Emo_cli.continuation_prompt {|let s = "abc|});
        Alcotest.(check string)
          "a stray close indents nothing" "... "
          (Emo_cli.continuation_prompt "1) + 2"));
    tc "the history file rides the state directory" (fun () ->
        let with_env overrides run =
          let saved =
            List.map (fun (k, _) -> (k, Sys.getenv_opt k)) overrides
          in
          List.iter (fun (k, v) -> Unix.putenv k v) overrides;
          Fun.protect run ~finally:(fun () ->
              List.iter
                (fun (k, v) ->
                  Unix.putenv k
                    (match v with Some value -> value | None -> ""))
                saved)
        in
        with_env
          [ ("EMO_STATE_DIR", "/tmp/state-here") ]
          (fun () ->
            Alcotest.(check (option string))
              "the override replaces the root"
              (Some "/tmp/state-here/repl-history") (Emo_cli.history_file ()));
        with_env
          [ ("EMO_STATE_DIR", ""); ("XDG_STATE_HOME", "/tmp/xdg-state") ]
          (fun () ->
            Alcotest.(check (option string))
              "the xdg home next" (Some "/tmp/xdg-state/emo/repl-history")
              (Emo_cli.history_file ()));
        with_env
          [
            ("EMO_STATE_DIR", ""); ("XDG_STATE_HOME", ""); ("HOME", "/home/da");
          ]
          (fun () ->
            Alcotest.(check (option string))
              "the home state last"
              (Some "/home/da/.local/state/emo/repl-history")
              (Emo_cli.history_file ()));
        with_env
          [ ("EMO_STATE_DIR", ""); ("XDG_STATE_HOME", ""); ("HOME", "") ]
          (fun () ->
            Alcotest.(check (option string))
              "no home, no file" None (Emo_cli.history_file ())));
    tc "the editor recalls, abandons, and ends" (fun () ->
        (* the line is typed first, so the preload rides the editor itself *)
        feed_keys
          (fun input ->
            (match input "emo> " with
            | Emo_cli.Line line ->
                Alcotest.(check string) "the typed line returns" "40 + 2" line
            | _ -> Alcotest.fail "expected the typed line");
            (match input "emo> " with
            | Emo_cli.Line line ->
                Alcotest.(check string)
                  "up-arrow recalls the entry" "40 + 2" line
            | _ -> Alcotest.fail "expected the recalled line");
            (match input "emo> " with
            | Emo_cli.Aborted -> ()
            | _ -> Alcotest.fail "expected the interrupted edit");
            (* the interrupt leaked no empty entry — the recall still hits *)
            (match input "emo> " with
            | Emo_cli.Line line ->
                Alcotest.(check string)
                  "the recall survives the interrupt" "40 + 2" line
            | _ -> Alcotest.fail "expected the recalled line");
            match input "emo> " with
            | Emo_cli.Eof -> ()
            | _ -> Alcotest.fail "expected the end of input")
          (fun feed -> feed "40 + 2\r\x1b[A\r\x03\x1b[A\r"));
    tc "the editor session saves the history and the next session recalls it"
      (fun () ->
        let state =
          Filename.concat scratch ("linenoise-" ^ string_of_int (Unix.getpid ()))
        in
        Unix.putenv "EMO_STATE_DIR" state;
        let out_one = Buffer.create 32 in
        feed_keys
          (fun input ->
            Emo_cli.editor_session (fun input ->
                Emo_cli.repl_loop ~prompt:false ~input
                  ~output:(Buffer.add_string out_one)))
          (fun feed -> feed "1 + 2\r");
        Alcotest.(check string)
          "the first session echoes" "= 3\n" (Buffer.contents out_one);
        let file = Filename.concat state "repl-history" in
        Alcotest.(check bool)
          "the history file exists" true (Sys.file_exists file);
        if Sys.file_exists file then
          Alcotest.(check bool)
            "the file carries the line" true
            (contains (read_file file) "1 + 2");
        let out_two = Buffer.create 32 in
        feed_keys
          (fun input ->
            Emo_cli.editor_session (fun input ->
                Emo_cli.repl_loop ~prompt:false ~input
                  ~output:(Buffer.add_string out_two)))
          (fun feed -> feed "\x1b[A\r");
        Alcotest.(check string)
          "the second session recalls" "= 3\n" (Buffer.contents out_two));
  ]

let smoke_tests =
  [
    tc "library links" (fun () ->
        let module M = Emo_cli in
        ());
    tc "version matches the VERSION file" (fun () ->
        let expected = String.trim (read_file "../../VERSION") in
        Alcotest.(check string) "version" expected Emo_cli.version);
  ]

(* Every examples/<name>/ runs end to end and prints its expected.txt. *)
let examples_dir = "../../examples"

(* A program that imports nothing needs no project resolution, so it runs
   through the bare interpreter; one that imports a package runs through
   the rooted tree in test/emo_project, not here. *)
let imports_nothing source =
  not
    (String.split_on_char '\n' source
    |> List.exists (fun line ->
        String.length (String.trim line) >= 6
        && String.sub (String.trim line) 0 6 = "import"))

(* The bare interpreter resolves no package, links no C symbol, and runs
   no scheduler, so three examples cannot go through it: `numerics` binds
   the C math library, `file_read` writes and reads a file, and
   `pipeline` runs four processes. Each runs end to end in test/emo_project
   instead, compiled and interpreted. *)
let beyond_the_interpreter =
  [
    "numerics";
    "file_read";
    "pipeline";
    "peek_poke";
    "native_image";
    "processes";
    "parity_metal";
    "arena_gone";
    "mailbox_probe";
    "outlives";
    "survivors";
    "os_fs_demo";
  ]

(* Every examples/<name>/ holding one self-contained program runs end to
   end through the bare interpreter and prints its expected.txt. A
   directory holding .emo submodules is a multi-module tree — it runs
   through project semantics in test/emo_project, not here. The two are
   told apart by what sits beside main.emo: a second .emo file (a
   sibling module — a package.emo is a manifest, not a module) or a real
   subdirectory. A dot-directory is the compiler's own scratch
   (.emo-build) and does not count. *)
let example_names () =
  Sys.readdir examples_dir |> Array.to_list |> List.sort compare
  |> List.filter (fun name ->
      let dir = Filename.concat examples_dir name in
      Sys.is_directory dir
      && Sys.file_exists (Filename.concat dir "main.emo")
      && (not (List.mem name beyond_the_interpreter))
      && imports_nothing (read_file (Filename.concat dir "main.emo"))
      &&
      let entries = Sys.readdir dir |> Array.to_list in
      let modules =
        List.filter
          (fun e -> Filename.check_suffix e ".emo" && not (e = "package.emo"))
          entries
      in
      List.length modules = 1
      && not
           (List.exists
              (fun e ->
                String.length e > 0
                && e.[0] <> '.'
                && Sys.is_directory (Filename.concat dir e))
              entries))

let examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s runs with its expected output" name) (fun () ->
          let dir = Filename.concat examples_dir name in
          let source = read_file (Filename.concat dir "main.emo") in
          let expected = read_file (Filename.concat dir "expected.txt") in
          let out = Buffer.create 256 in
          Emo_eval.set_output (Buffer.add_string out);
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () -> Emo_eval.run_program ~file:(name ^ "/main.emo") ~source);
          Alcotest.(check string) "output" expected (Buffer.contents out)))
    (example_names ())

(* The README's error-handling snippets, verbatim, through the real
   `emo run` pipeline: check first, then evaluate. The examples carry no
   main.emo, so the automatic interpreter golden skips them — matching
   and binding exit 0, and the violation's raise is the E3010 crash
   report, exit 1. Each snippet runs from a scratch copy so the project
   scan never sees the examples tree — carrying the errors package's own
   manifest, whose `file` dependency the snippets require. *)
let errors_examples_tests =
  let errors_manifest =
    read_file (Filename.concat examples_dir "errors/package.emo")
  in
  let snippet_source name =
    read_file (Filename.concat examples_dir ("errors/" ^ name ^ ".emo"))
  in
  let run_snippet name =
    let file =
      fixture ~manifest:errors_manifest (name ^ ".emo") (snippet_source name)
    in
    let out = Buffer.create 256 in
    Emo_eval.set_output (Buffer.add_string out);
    let exit_code =
      Fun.protect
        ~finally:(fun () ->
          Emo_eval.set_output (fun s ->
              print_string s;
              flush stdout))
        (fun () -> run_fixture file)
    in
    (exit_code, Buffer.contents out)
  in
  [
    tc "the matching snippet runs verbatim" (fun () ->
        let exit_code, out = run_snippet "matching" in
        Alcotest.(check int) "exit" 0 exit_code;
        Alcotest.(check string) "output" "payload line\n" out);
    tc "the assert-match binding runs verbatim" (fun () ->
        let exit_code, out = run_snippet "binding" in
        Alcotest.(check int) "exit" 0 exit_code;
        Alcotest.(check string) "output" "13\n" out);
    tc "the violation raises and the crash report carries the data" (fun () ->
        let file =
          fixture ~manifest:errors_manifest "errors-violation.emo"
            (snippet_source "violation")
        in
        match
          in_dir (Filename.dirname file) (fun () ->
              Emo_project.run_entry ~entry_file:file ~check:true
                ~sched:Emo_project.Own ())
        with
        | _ -> Alcotest.fail "expected the raise to end the program"
        | exception Emo_project.Static_errors [ diagnostic ] ->
            Alcotest.(check string)
              "code" "E3010"
              (match diagnostic.Emo_support.Diagnostic.code with
              | Some c -> c
              | None -> "");
            Alcotest.(check bool)
              "data rides along" true
              (contains diagnostic.Emo_support.Diagnostic.message
                 "(data: {\"op\": \"connect\", \"peer\": \"10.0.0.1:443\"})")
        | exception e -> raise e);
  ]

(* The WasmGC goldens: compile each subset example with --target wasm
   and run it under Node's WasmGC, byte-for-byte against expected.txt.
   Skips when Node is absent — the runtime is the only WasmGC
   validator in the toolchain (T16.1, T16.2). *)
let wasm_goldens =
  [
    "hello_world";
    "if_expr";
    "fib";
    "objects";
    "field_types";
    "length_method";
    "language_tour";
    "shop";
    "pipeline";
    "function_group";
    "showcase";
    "bit_ops";
    "fixed_width";
    "list";
    "array_builder";
    "map";
    "base64_demo";
    "hex_demo";
    "csv_demo";
    "json_demo";
    "yaml_demo";
    "toml_demo";
    "xml_demo";
    "dom_demo";
    "dom_edge";
    "dom_relaxed";
    "template_demo";
    "template_edge";
    "config_demo";
    "slog_demo";
    "sync_demo";
    "loops";
    "error_matching";
    "float_methods";
    "string_methods";
    "array_methods";
    "math_demo";
    "math_trig";
    "math_inverse_trig";
    "math_hyperbolic";
    "math_complex";
    "math_fft";
    "math_blas1";
    "math_solve";
    "math_special";
    "math_elefunt";
    "branch_var";
    "builtin_names";
    "to_string_render";
    "typed_calls";
    "typed_sigs";
    "typed_methods";
    "plot_demo";
    "png_demo";
    "sql_demo";
    "sql_edge";
    "atomic_cell";
    (* the crypto goldens: pure Emo over Int64 and Bytes, one of the
       package's four declared targets — WasmGC under Node *)
    "crypto_hash";
    "crypto_aead";
    "crypto_sign";
    "crypto_ecdh";
    (* step 56: the fd/directory half of os rides the wasm syscalls —
       file_read, the bufio surface over it, and the os_fs demo *)
    "file_read";
    "bufio_demo";
    "os_fs_demo";
    "rand_demo";
    (* step 80: the uuid package — the RFC 9562 identifier as one
       pure-Emo value; the random doors print only what the RFC
       fixes about them, so the golden rides every target *)
    "uuid_demo";
    (* the clocks rung: the time doors on every target, the WASI 0.3
       component included — derived facts only, the time_demo shape *)
    "clock_demo";
    (* M24: the macro pilots — expansion rides before codegen, so the
       generated declarations compile to wasm like hand-written ones *)
    "trace_macro_demo";
    "memoize_macro_demo";
    "derive_eq_macro_demo";
    "derive_shared_macro_demo";
  ]

let node_available = lazy (Sys.command "node --version >/dev/null 2>&1" = 0)

(* The BEAM goldens: Core Erlang text assembled by the pinned erlc,
   run under `erl -noshell`. Skips when Erlang is absent or below the
   OTP floor (beam_ready). *)
let beam_goldens =
  [
    "hello_world";
    "if_expr";
    "fib";
    "objects";
    "field_types";
    "length_method";
    "language_tour";
    "shop";
    "pipeline";
    "function_group";
    "showcase";
    "bit_ops";
    "fixed_width";
    "list";
    "array_builder";
    "map";
    "base64_demo";
    "hex_demo";
    "csv_demo";
    "json_demo";
    "yaml_demo";
    "toml_demo";
    "xml_demo";
    "dom_demo";
    "dom_edge";
    "dom_relaxed";
    "template_demo";
    "template_edge";
    "config_demo";
    "slog_demo";
    "sync_demo";
    "time_demo";
    "printf_demo";
    "loops";
    "error_matching";
    "float_methods";
    "string_methods";
    "array_methods";
    "math_demo";
    "math_trig";
    "math_inverse_trig";
    "math_hyperbolic";
    "math_complex";
    "math_fft";
    "math_blas1";
    "math_solve";
    "math_special";
    "math_elefunt";
    "branch_var";
    "builtin_names";
    "to_string_render";
    "typed_calls";
    "typed_sigs";
    "typed_methods";
    "plot_demo";
    "png_demo";
    "sql_demo";
    "sql_edge";
    "atomic_cell";
    (* rand_demo: the deterministic stream pinned, the OS source and
       intn smoke-tested — crypto:strong_rand_bytes is the beam's leg *)
    "rand_demo";
    (* uuid_demo: the RFC 9562 vectors pinned, the random doors
       structure-only — crypto:strong_rand_bytes is the beam's leg *)
    "uuid_demo";
    "crypto_hash";
    "crypto_aead";
    "crypto_sign";
    "crypto_ecdh";
    (* M24: the macro pilots — Core Erlang assembles from the expanded
       declarations, so the wrappers read like hand-written code *)
    "trace_macro_demo";
    "memoize_macro_demo";
    "derive_eq_macro_demo";
    "derive_shared_macro_demo";
    (* processes: the last two lines print a dead process's pid, so the
       golden carries the Pid render — `<pid 7>`, the emo number the
       spawner takes, counted the way the interpreter counts *)
    "processes";
  ]

let erl_available =
  lazy (Sys.command "erl -noshell -eval 'halt().' >/dev/null 2>&1" = 0)

(* The build path needs the compiler, not just the runtime: `emo build
   --target beam` assembles its Core Erlang with `erlc`, so a test that
   builds for beam has to skip where `erlc` is absent rather than fail. *)
let erlc_available = lazy (Sys.command "erlc -v >/dev/null 2>&1" = 0)

(* The OTP release the `erl` on PATH reports, major segment only ("24",
   "29"); None when erl is absent or answers anything unparseable — a
   runtime that will not name its release is not one the goldens run
   on. *)
let otp_release =
  lazy
    (let out, _, status =
       run_cmd
         "erl -noshell -eval 'io:format(\"~s\", \
          [erlang:system_info(otp_release)])' -s init stop"
     in
     match status with
     | Unix.WEXITED 0 -> (
         match String.split_on_char '.' (String.trim out) with
         | major :: _ -> int_of_string_opt major
         | _ -> None)
     | _ -> None)

(* Running Emo's beam output has an OTP floor: under Ubuntu 22.04's
   Erlang/OTP 24 the compiled programs hang — `fib:main()` never
   returns and the run_cmd deadline kills it — where the same goldens
   run green on OTP 29. The cases skip below the floor exactly where
   they skip without erl at all. 25 is the minimal floor the evidence
   supports: 24 hangs, 29 runs; the first run on 25..28 settles the
   band between. *)
let beam_ready =
  lazy
    (Lazy.force erl_available
    &&
    match Lazy.force otp_release with
    | Some release when release >= 25 -> true
    | _ -> false)

(* An example builds and runs from its own directory: that directory is
   its project root, so the entry is `main.emo` there and the manifest
   the build reads is the example's own. Its `.emo-build` is fixed-name
   local state: the shards share one sandbox tree, so each call gets a
   private copy under the per-process scratch. The golden and fixtures
   are still read from the original example directory. *)
let example_copy_counter = ref 0

let in_example name f =
  incr example_copy_counter;
  let src = Filename.concat examples_dir name in
  let dst =
    Filename.concat scratch
      (Printf.sprintf "example-%s-%d" name !example_copy_counter)
  in
  Emo_test_support.copy_tree ~src ~dst;
  in_dir dst f

let beam_examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s compiles to beam and runs on erl" name) (fun () ->
          if not (Lazy.force beam_ready) then Alcotest.skip ();
          let dir = Filename.concat examples_dir name in
          let expected = read_file (Filename.concat dir "expected.txt") in
          (* The output asks for the module, and the file stem has to be
             the module atom, so each example builds under its own name. *)
          let out = Filename.concat scratch name in
          Emo_test_support.check_build ~label:(name ^ " beam build") (fun () ->
              in_example name (fun () ->
                  Emo_cli.build_file ~entry:"main.emo" ~output:out ~cclibs:[]
                    ~native:Emo_project.no_native_inputs ~target:"beam"
                    ~profile:"kernel" ~wasi:false));
          let cmd =
            Printf.sprintf
              "erl -noshell -pa %s -eval '%s:main(), erlang:halt(0).'"
              (Filename.quote (Filename.dirname out))
              name
          in
          Emo_test_support.check_run name (run_cmd cmd) expected))
    beam_goldens

(* The host boundary: the canonical host rides the compiler as
   generated data (src/emo_codegen/wasm/wasm_host.mjs) — println
   forwards to stdout, abort exits nonzero with the message, float_str
   renders into the scratch area at 60000, and the file-system
   syscalls answer through the fetch protocol. *)
let wasm_runner_source = Emo_codegen.wasm_host_mjs

let wasm_runner_path =
  lazy
    (let path = Filename.concat scratch "emo-wasm-golden.mjs" in
     let oc = open_out_bin path in
     output_string oc wasm_runner_source;
     close_out oc;
     path)

let wasm_examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s compiles to wasm and runs on Node" name) (fun () ->
          if not (Lazy.force node_available) then Alcotest.skip ();
          let dir = Filename.concat examples_dir name in
          let expected = read_file (Filename.concat dir "expected.txt") in
          let out_wasm = Filename.concat scratch (name ^ "-wasm-main.wasm") in
          Emo_test_support.check_build ~label:(name ^ " wasm build") (fun () ->
              in_example name (fun () ->
                  Emo_cli.build_file ~entry:"main.emo" ~output:out_wasm
                    ~cclibs:[] ~native:Emo_project.no_native_inputs
                    ~target:"wasm" ~profile:"kernel" ~wasi:false));
          (* The host gates the file doors behind the grants — no grant,
             no file system — so the run hands it the same grant `emo
             run --target wasm` passes, the working directory mounted at
             the guest root (`--dir .::/`). The file demos (file_read,
             bufio_demo, os_fs_demo) write relative to the run, exactly
             where the c leg's binaries write theirs. *)
          Emo_test_support.check_run name
            (run_cmd
               (Printf.sprintf "node %s --dir .::/ %s"
                  (Filename.quote (Lazy.force wasm_runner_path))
                  (Filename.quote out_wasm)))
            expected))
    wasm_goldens

let wasmtime_available =
  lazy (Sys.command "wasmtime --version >/dev/null 2>&1" = 0)

(* The wasi goldens: the wasm goldens — string ops, floats (the
   guest-side %g renders them), and the file demos — wrapped in the
   WASI 0.3 command component and executed by wasmtime (46+, -S cli),
   byte-for-byte against the same expected.txt. Skips when wasmtime is absent; the run maps the
   example's own directory onto the guest root (--dir <dir>::/) so
   relative file paths resolve like the interpreter's — wasi 0.3 has
   no cwd concept (get-initial-cwd answers none under wasmtime), so
   the preopen root is the only anchor a relative path has. *)
let wasi_goldens =
  [
    "hello_world";
    "if_expr";
    "fib";
    "objects";
    "length_method";
    "language_tour";
    "shop";
    "pipeline";
    "function_group";
    "showcase";
    "bit_ops";
    "array_builder";
    "base64_demo";
    "hex_demo";
    "csv_demo";
    "yaml_demo";
    "xml_demo";
    "dom_demo";
    "dom_edge";
    "dom_relaxed";
    "template_demo";
    "template_edge";
    "config_demo";
    "slog_demo";
    "sync_demo";
    "loops";
    "error_matching";
    "string_methods";
    "array_methods";
    "branch_var";
    "builtin_names";
    "to_string_render";
    "typed_sigs";
    "png_demo";
    "sql_demo";
    "sql_edge";
    "atomic_cell";
    "crypto_hash";
    "crypto_aead";
    "crypto_sign";
    "crypto_ecdh";
    "trace_macro_demo";
    "memoize_macro_demo";
    "derive_eq_macro_demo";
    "derive_shared_macro_demo";
    "rand_demo";
    "uuid_demo";
    (* the clocks rung: the time doors lower onto wasi:clocks@0.3.0
       under wasmtime — derived facts only, the time_demo shape *)
    "clock_demo";
    "file_read";
    "bufio_demo";
    "os_fs_demo";
    (* the float-rendering demos: the guest-side %g covers them since
       T85.7's second round *)
    "field_types";
    "fixed_width";
    "list";
    "map";
    "json_demo";
    "toml_demo";
    "float_methods";
    "math_demo";
    "math_trig";
    "math_inverse_trig";
    "math_hyperbolic";
    "math_complex";
    "math_fft";
    "math_blas1";
    "math_solve";
    "math_special";
    "math_elefunt";
    "typed_calls";
    "typed_methods";
    "plot_demo";
  ]

let wasi_examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s compiles to wasm --wasi and runs on wasmtime" name)
        (fun () ->
          if not (Lazy.force wasmtime_available) then Alcotest.skip ();
          let dir = Filename.concat examples_dir name in
          let expected = read_file (Filename.concat dir "expected.txt") in
          let out_wasm = Filename.concat scratch (name ^ "-wasi-main.wasm") in
          Emo_test_support.check_build ~label:(name ^ " wasi build") (fun () ->
              in_example name (fun () ->
                  Emo_cli.build_file ~entry:"main.emo" ~output:out_wasm
                    ~cclibs:[] ~native:Emo_project.no_native_inputs
                    ~target:"wasm" ~profile:"kernel" ~wasi:true));
          let cmd =
            (* the guest root is a scratch directory of its own, not the
               example's tree directory: dune's sandbox links the tree's
               files read-only, so a leftover of an earlier run (file_read's
               artifact stays behind by design) rides the grant read-only and
               the demo's first write aborts the case binding. The demos
               write-then-read their own files — the bytes don't care which
               directory the grant rides, and a fresh one keeps the run
               hermetic against whatever the tree carries. *)
            let root = Filename.concat scratch ("wasi-root-" ^ name) in
            (if not (Sys.file_exists root) then
               try Unix.mkdir root 0o755 with _ -> ());
            (* The wasm stack is pinned to a mebibyte. wasmtime's default
               is 512 KiB, and `sql_edge`'s 512-deep expression needs a
               little more than that (576 KiB finishes it, 512 KiB traps
               with `call stack exhausted`) — the limit is the host's to
               set, so the run states it rather than ride a default that
               moves between releases. *)
            Printf.sprintf
              "wasmtime run -S cli -W component-model-more-async-builtins=y -W \
               max-wasm-stack=1048576 --dir %s::/ %s"
              (Filename.quote root) (Filename.quote out_wasm)
          in
          Emo_test_support.check_run name (run_cmd cmd) expected))
    wasi_goldens

(* The C goldens: build with --target c through the system cc and run
   the standalone binary, byte-for-byte against expected.txt. Skips
   when cc is absent. The list names the backend's current support
   set; it grows task by task (T23.1: hello_world, T23.3: if_expr,
   T23.5: objects, language_tour — classes, interfaces, enums, case
   with guards, closures, and array append; T23.6: shop, function_group
   — multi-file modules, the internal/ subtree, const aliases, and
   `emo` groups; T23.7: bit_ops, bytes, fixed_width — the bitwise
   operators, Bytes with little-endian accessors, and Byte with
   explicit conversions; T23.9: pipeline, showcase — processes
   (do / <- / receive) on the cooperative fiber scheduler; T23.10:
   file_read, tcp_echo, http_roundtrip — hosted file and socket IO
   with the stdlib resolving for the c target). The full fib and
   numerics examples join when foreign defs land (T23.8) — their
   c_scalar / c_integer fixtures cover the same semantics. *)
let c_goldens =
  [
    "hello_world";
    "if_expr";
    "objects";
    "field_types";
    "length_method";
    "language_tour";
    "shop";
    "function_group";
    "bit_ops";
    "bytes";
    "fixed_width";
    "map";
    "pipeline";
    "showcase";
    "file_read";
    "tcp_echo";
    "http_roundtrip";
    "https_roundtrip";
    "list";
    "array_builder";
    "os_demo";
    "dotenv_demo";
    "os_fs_demo";
    "base64_demo";
    "hex_demo";
    "fastmath_demo";
    (* fastmath_elefunt: the natives' battery — foreign calls cannot run
       under the interpreter, so this golden is c-only *)
    "fastmath_elefunt";
    "quad_demo";
    "csv_demo";
    (* httpd_parse: the httpd parser's fixture walk — heads parsed to
       fields, malformed ones refused with the 400-family reason;
       httpd_serve: middleware wrapping, one round-trip, graceful
       shutdown; httpd_wire: the wire shapes on raw connections —
       keep-alive, 100-continue, HEAD/204 stripping, the refusals,
       the 431 and 413 limits *)
    "httpd_parse";
    "httpd_serve";
    "httpd_wire";
    (* wayland_wire: the wire codec against hand-computed fixtures —
       the requests built and hexed, the decode-back, the globals'
       book walked and found; the fd's placeholder word without a
       socket (A18.5). wayland_handshake: the socket's own golden —
       a real Unix socket, the mock compositor one spawned process,
       four requests byte-exact, the pool fd over SCM_RIGHTS with
       its bytes read at the far end (A18.8). *)
    "wayland_wire";
    "wayland_handshake";
    (* wayland_input: the seat tables against a canned stream — the
       capabilities advert, pointer enter/motion/button/frame, the
       keyboard's keymap fd riding the ancillary queue with its bytes
       read back through the passage, keyboard enter and key (M19). *)
    "wayland_input";
    "json_demo";
    "yaml_demo";
    "toml_demo";
    "xml_demo";
    "dom_demo";
    "dom_edge";
    "dom_relaxed";
    "template_demo";
    "template_edge";
    "config_demo";
    "sync_demo";
    (* time_demo: the wall clock's deterministic half, the calendar
       fields, the timing family's bounded runs — the heartbeat's halt
       is the stop a tick offers *)
    "time_demo";
    "slog_demo";
    "bufio_demo";
    "printf_demo";
    "loops";
    "error_matching";
    "float_methods";
    "string_methods";
    "array_methods";
    "math_demo";
    "math_trig";
    "math_inverse_trig";
    "math_hyperbolic";
    "math_complex";
    "math_fft";
    "math_blas1";
    "math_solve";
    "math_special";
    "math_elefunt";
    "branch_var";
    "builtin_names";
    "to_string_render";
    "typed_calls";
    "typed_sigs";
    "typed_methods";
    "plot_demo";
    "png_demo";
    (* sqlite3_demo: the package's manifest `link` field and its
       package-carried C shim do the whole native link — the build here
       passes cclibs:[] on purpose *)
    "sqlite3_demo";
    (* postgres_demo: the package's `pkg_config` field resolves libpq's
       cflags and libs the same way, through the demo's own
       package.lock — and its whole point is a live round trip, so the
       probe below skips it on a machine with no server *)
    "postgres_demo";
    "sql_demo";
    "sql_edge";
    "term_demo";
    (* term_events: the decoded input events, read from a pipe — the
       test's empty stdin is the "end of input" leg, and the SGR
       mouse-decode vectors are the tui gate's probe *)
    "term_events";
    "atomic_cell";
    (* crypto_hash: FIPS 180-4 and RFC 6234 through crypto.sha2, the
       companions generated by Go's crypto/sha256 on the commit's
       machine; crypto_hash_million: RFC 6234's million-a vector
       through the streaming path — nineteen seconds on the
       interpreter, a quarter second compiled, so this golden is
       c-only; crypto_kdf: PBKDF2 at the classic 4096 iterations — a
       minute interpreted, two seconds compiled, c-only for the same
       reason *)
    "crypto_hash";
    "crypto_hash_million";
    "crypto_kdf";
    (* rand_demo: the deterministic stream pinned, the OS source and
       intn smoke-tested — getentropy is the c leg *)
    "rand_demo";
    (* uuid_demo: the RFC 9562 vectors pinned, the random doors
       structure-only — getentropy is the c leg *)
    "uuid_demo";
    "crypto_aead";
    (* crypto_sign and crypto_ecdh: the RFC 8032 and RFC 7748 vectors
       with Go's ed25519/ecdh companions; crypto_sign_sweep: thirteen
       message lengths through key derivation, signing, and
       verification — eleven seconds interpreted, a tenth of a second
       compiled, so c-only; crypto_ecdh_iterated: RFC 7748's thousand
       iterations — eighty seconds interpreted, 0.6 s compiled, c-only
       for the same reason *)
    "crypto_sign";
    "crypto_sign_sweep";
    "crypto_ecdh";
    "crypto_ecdh_iterated";
    (* websocket_demo: both halves of the wire on loopback — the
       client dials the upgrade, the server echoes through
       `websocket.accept`, the golden pins the round trip byte for
       byte; playwright_demo: the package against this repo's
       miniature driver, the run-server shapes answered over real
       websocket frames — fragmented messages, a ping answered, the
       eight-byte length form, both error shapes *)
    "websocket_demo";
    "playwright_demo";
  ]

let cc_available = lazy (Sys.command "cc --version >/dev/null 2>&1" = 0)

(* sqlite3_demo additionally needs the system sqlite3 development
   library — probe once with a tiny link. *)
let sqlite3_available =
  lazy
    (Lazy.force cc_available
    && Sys.command
         "echo 'int main(void){return 0;}' | cc -x c - -lsqlite3 -o /dev/null \
          >/dev/null 2>&1"
       = 0)

(* postgres_demo additionally needs libpq resolvable through
   pkg-config and a server answering on localhost:5432. Resolution
   probes the default path first, then the Homebrew kegs — the same
   escape the tls probe takes — and the winning path enters the
   environment, so the build's own pkg-config call resolves the same
   way. The link probe runs through that resolution, and the server
   probe is one plain TCP connect: the demo's point is a live round
   trip, so a machine without a server skips it rather than fakes
   one. *)
let postgres_available =
  lazy
    (if not (Lazy.force cc_available) then false
     else
       let resolves cmd = Sys.command (cmd ^ " >/dev/null 2>&1") = 0 in
       let kegs =
         [
           "/opt/homebrew/opt/postgresql@18/lib/postgresql/pkgconfig";
           "/opt/homebrew/opt/libpq/lib/pkgconfig";
           "/usr/local/opt/postgresql@18/lib/postgresql/pkgconfig";
           "/usr/local/opt/libpq/lib/pkgconfig";
         ]
       in
       (if
          (not (resolves "pkg-config --modversion libpq"))
          && Sys.getenv_opt "PKG_CONFIG_PATH" = None
        then
          match
            List.find_opt
              (fun dir ->
                Sys.file_exists dir
                && resolves
                     (Printf.sprintf
                        "PKG_CONFIG_PATH=%s pkg-config --modversion libpq"
                        (Filename.quote dir)))
              kegs
          with
          | Some dir -> Unix.putenv "PKG_CONFIG_PATH" dir
          | None -> ());
       let resolves_now = resolves "pkg-config --modversion libpq" in
       let links =
         resolves
           "echo 'int main(void){return 0;}' | cc -x c - $(pkg-config --libs \
            libpq) -o /dev/null"
       in
       let server_ok =
         try
           let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
           let ok =
             try
               Unix.connect s
                 (Unix.ADDR_INET (Unix.inet_addr_of_string "127.0.0.1", 5432));
               true
             with _ -> false
           in
           Unix.close s;
           ok
         with _ -> false
       in
       resolves_now && links && server_ok)

(* The goldens whose reachable code genuinely reaches the TLS builtins
   (http_roundtrip's https branch; https_roundtrip's whole wire) need
   the TLS libraries linked: the CLI's gate flips on them, and the
   build runs the pre-flight probe. This probe mirrors the fix message
   the CLI prints — bare -lssl first, the Linux dev-package shape,
   then the Homebrew kegs. None means the machine has neither, and
   those goldens skip like sqlite3_demo does. *)
let tls_goldens = [ "http_roundtrip"; "https_roundtrip"; "httpd_serve" ]

let tls_cclibs =
  lazy
    (let probe flags =
       Lazy.force cc_available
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

(* The root process is the program, on every target. Both programs
   below spawn work and let the root end without waiting for it; the
   work must never print. Which program a target runs depends on when
   it dispatches a process a send made runnable: the c runtime wakes
   it while the root still runs, so the child has to be busy work
   instead (and a child parked across a send would print before the
   root ends there), while wasm and typescript only dispatch from
   their driver, where a parked child woken by a send is the case that
   used to run past the root. Beam is genuinely concurrent — a spawned
   process may print before or after the root — so it asserts the
   language-level guarantee itself instead: after 'main'/0 returns,
   nothing it spawned is alive. That needs a child that never prints,
   so its child parks in receive and is never sent to. *)
let root_end_runnable =
  {|def work(n Int64) Int64 {
  for var i = 0; i < n; i = i + 1 { println(i) }
  return 0
}

do work(5)
println("root done")
|}

let root_end_woken =
  {|def child() {
  receive {
    "go" then { println("child ran") }
  }
}

const c = do child()
c <- "go"
println("root done")
|}

(* The root parks before it ends: one process resumes it and it wakes a
   second on its way out, the second re-parking instead of ending. *)
let root_end_resumed =
  {|def relay(boss Pid) {
  receive {
    m then { boss <- m }
  }
}

def wait_again() {
  receive {
    x then { println("again") }
  }
}

def sleeper() {
  receive {
    m then {
      println("woken")
      wait_again()
    }
  }
}

const me = self_pid()
const s = do sleeper()
const r = do relay(me)
r <- 7
receive {
  m then {
    s <- m
    println("root got")
    println("root done")
  }
}
|}

let root_end_parked =
  {|def child() {
  receive {
    "go" then { println("child ran") }
  }
}

do child()
println("root done")
|}

let root_end_spawn_at_end =
  {|def work(n Int64) {
  println("child saw " + n.to_string())
}

do work(5)
|}

(* Each program gets its own directory and its own manifest: a build
   compiles every sibling .emo, and the emitters write their artifacts
   beside the entry. The manifest makes the directory the package the
   build roots itself in (E5010). *)
let scratch_entry name source =
  let dir = Filename.concat scratch name in
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
  let entry = Filename.concat dir "main.emo" in
  write_file (Filename.concat dir "package.emo") default_manifest;
  write_file entry source;
  entry

(* Builds a scratch entry from the project directory that holds it: the
   directory is the package root, so the build has to stand there. *)
let last_build_log = ref ""

let build_entry ~target ?(cclibs = []) entry output =
  let code, out, err =
    Emo_test_support.capture_io (fun () ->
        in_dir (Filename.dirname entry) (fun () ->
            Emo_cli.build_file ~entry ~output ~cclibs
              ~native:Emo_project.no_native_inputs ~target ~profile:"kernel"
              ~wasi:false))
  in
  last_build_log :=
    Printf.sprintf "--- build stderr ---\n%s\n--- build stdout ---\n%s" err out;
  code

let check_build_result label expected code =
  if code = expected then ()
  else
    Alcotest.failf "%s: expected %d, got %d\n%s" label expected code
      !last_build_log

let check_run what result expected =
  Emo_test_support.check_run what result expected

(* The file-system syscalls, end to end: a scratch program calls the
   `emo.file_read`/`emo.file_write` doors the checker types on every
   target — the package manifests follow in the step's own task — writing a file,
   reading it back, and pinning the reason for the missing path. The
   run stands in the scratch dir so the probe's file lands there, and
   hands the host the run's own grant (`--dir .::/`, the working
   directory mounted at the guest root — the grant `emo run --target
   wasm` passes). *)
let wasm_file_probe_test =
  tc "wasm file syscalls answer and refuse" (fun () ->
      if not (Lazy.force node_available) then Alcotest.skip ();
      let source =
        {|
const (R.ok, written) = emo.file_write("emo-wasm-probe.txt", "hello from the syscalls\n")
println(written)
const (R.ok, text) = emo.file_read("emo-wasm-probe.txt")
println(text)
case emo.file_read("emo-wasm-probe-missing.txt") {
  (R.error, why) then { println(why) }
  (R.ok, _)      then { println("unexpected ok") }
}
|}
      in
      let entry = scratch_entry "wasm-file-probe" source in
      let dir = Filename.dirname entry in
      let out_wasm = Filename.concat dir "probe.wasm" in
      check_build_result "build exit" 0
        (build_entry ~target:"wasm" entry out_wasm);
      let expected =
        "24\n\
         hello from the syscalls\n\n\
         file: cannot read emo-wasm-probe-missing.txt: No such file or directory\n"
      in
      let out, err, status =
        run_cmd
          (Printf.sprintf "cd %s && node %s --dir .::/ %s" (Filename.quote dir)
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote out_wasm))
      in
      check_run "node" (out, err, status) expected)

(* The grant gate: the same probe under two runs — no `--dir` (no
   grant, no file system, every path door refusing with the twin's own
   sentence before Node is touched), and `--dir ./out` (a grant the
   relative paths and the absolute one all sit outside, the note
   spelling the grant as given). *)
let wasm_file_grant_refusal_test =
  tc "wasm file syscalls refuse outside the grants" (fun () ->
      if not (Lazy.force node_available) then Alcotest.skip ();
      let source =
        {|
case emo.file_write("emo-wasm-probe.txt", "x") {
  (R.error, why) then { println(why) }
  (R.ok, _)      then { println("unexpected ok") }
}
case emo.file_read("emo-wasm-probe.txt") {
  (R.error, why) then { println(why) }
  (R.ok, text)   then { println(text) }
}
case emo.file_read("/emo-wasm-outside.txt") {
  (R.error, why) then { println(why) }
  (R.ok, _)      then { println("unexpected ok") }
}
|}
      in
      let entry = scratch_entry "wasm-file-grants" source in
      let dir = Filename.dirname entry in
      let out_wasm = Filename.concat dir "grants.wasm" in
      check_build_result "build exit" 0
        (build_entry ~target:"wasm" entry out_wasm);
      let node flags =
        run_cmd
          (Printf.sprintf "cd %s && node %s %s %s" (Filename.quote dir)
             (Filename.quote (Lazy.force wasm_runner_path))
             flags (Filename.quote out_wasm))
      in
      let covered =
        "file: cannot write emo-wasm-probe.txt: not granted (the grants cover \
         ./out)\n\
         file: cannot read emo-wasm-probe.txt: not granted (the grants cover \
         ./out)\n\
         file: cannot read /emo-wasm-outside.txt: not granted (the grants \
         cover ./out)\n"
      in
      check_run "node" (node "--dir ./out") covered;
      let none =
        "file: cannot write emo-wasm-probe.txt: not granted (no grant was given)\n\
         file: cannot read emo-wasm-probe.txt: not granted (no grant was given)\n\
         file: cannot read /emo-wasm-outside.txt: not granted (no grant was \
         given)\n"
      in
      check_run "node" (node "") none)

(* The process half refuses at the call on wasm: the package ships, the
   capability names itself, and the interpreter's run-time refusals are
   the precedent. A raise ends the program with the message on stderr. *)
let wasm_process_refusal_test =
  tc "wasm os.fork raises naming the capability" (fun () ->
      if not (Lazy.force node_available) then Alcotest.skip ();
      let source =
        {|
import "os"

println("before")
os.fork()
println("unreachable")
|}
      in
      let entry = scratch_entry "wasm-process-refusal" source in
      let dir = Filename.dirname entry in
      let manifest = Filename.concat dir "package.emo" in
      write_file manifest
        {|package {
  name = "emo/wasm-process-refusal"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "os" = "0.1.0"
  }
}
|};
      let out_wasm = Filename.concat dir "refusal.wasm" in
      check_build_result "build exit" 0
        (build_entry ~target:"wasm" entry out_wasm);
      let expected_out = "before\n" in
      let out, err, status =
        run_cmd
          (Printf.sprintf "cd %s && node %s %s" (Filename.quote dir)
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote out_wasm))
      in
      Alcotest.(check string) "output stops at the call" expected_out out;
      (match status with
      | Unix.WEXITED 1 -> ()
      | s ->
          Alcotest.fail
            (Printf.sprintf "node exited %s: %s"
               (match s with
               | Unix.WEXITED n -> string_of_int n
               | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
               | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
               err));
      Alcotest.(check bool)
        "the refusal names os_fork" true
        (contains err
           "the runtime implementation `os_fork` is not available on the wasm \
            target"))

(* The process-group half refuses at the call on wasm like the rest of
   the process half: the package ships, the capability names itself. *)
let wasm_process_group_refusal_tests =
  [
    tc "wasm os.kill raises naming the capability" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let source =
          {|
import "os"

println("before")
os.kill(1, os.sig_term)
println("unreachable")
|}
        in
        let entry = scratch_entry "wasm-kill-refusal" source in
        let dir = Filename.dirname entry in
        let manifest = Filename.concat dir "package.emo" in
        write_file manifest
          {|package {
  name = "emo/wasm-kill-refusal"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "os" = "0.1.0"
  }
}
|};
        let out_wasm = Filename.concat dir "kill.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        let out, err, status =
          run_cmd
            (Printf.sprintf "cd %s && node %s %s" (Filename.quote dir)
               (Filename.quote (Lazy.force wasm_runner_path))
               (Filename.quote out_wasm))
        in
        Alcotest.(check string) "output stops at the call" "before\n" out;
        (match status with
        | Unix.WEXITED 1 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "node exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
        Alcotest.(check bool)
          "the refusal names os_kill" true
          (contains err
             "the runtime implementation `os_kill` is not available on the \
              wasm target"));
    tc "wasm os.waitpid_nohang raises naming the capability" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let source =
          {|
import "os"

println("before")
os.waitpid_nohang(1)
println("unreachable")
|}
        in
        let entry = scratch_entry "wasm-waitpid-nohang-refusal" source in
        let dir = Filename.dirname entry in
        let manifest = Filename.concat dir "package.emo" in
        write_file manifest
          {|package {
  name = "emo/wasm-waitpid-nohang-refusal"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "os" = "0.1.0"
  }
}
|};
        let out_wasm = Filename.concat dir "waitpid-nohang.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        let out, err, status =
          run_cmd
            (Printf.sprintf "cd %s && node %s %s" (Filename.quote dir)
               (Filename.quote (Lazy.force wasm_runner_path))
               (Filename.quote out_wasm))
        in
        Alcotest.(check string) "output stops at the call" "before\n" out;
        (match status with
        | Unix.WEXITED 1 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "node exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
        Alcotest.(check bool)
          "the refusal names os_waitpid_nohang" true
          (contains err
             "the runtime implementation `os_waitpid_nohang` is not available \
              on the wasm target"));
    tc "wasm os.setpgid raises naming the capability" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let source =
          {|
import "os"

println("before")
os.setpgid(0, 0)
println("unreachable")
|}
        in
        let entry = scratch_entry "wasm-setpgid-refusal" source in
        let dir = Filename.dirname entry in
        let manifest = Filename.concat dir "package.emo" in
        write_file manifest
          {|package {
  name = "emo/wasm-setpgid-refusal"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "os" = "0.1.0"
  }
}
|};
        let out_wasm = Filename.concat dir "setpgid.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        let out, err, status =
          run_cmd
            (Printf.sprintf "cd %s && node %s %s" (Filename.quote dir)
               (Filename.quote (Lazy.force wasm_runner_path))
               (Filename.quote out_wasm))
        in
        Alcotest.(check string) "output stops at the call" "before\n" out;
        (match status with
        | Unix.WEXITED 1 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "node exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
        Alcotest.(check bool)
          "the refusal names os_setpgid" true
          (contains err
             "the runtime implementation `os_setpgid` is not available on the \
              wasm target"));
  ]

(* `-o` names the artifact on every target, and on beam it names the
   module too: erlc loads a .beam only when the file stem equals the
   module atom, so the two are decided together. *)
let beam_naming_tests =
  [
    tc "the beam module is named after -o" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let entry = scratch_entry "beam-naming" "println(\"hello\")\n" in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        let exists name = Sys.file_exists (Filename.concat dir name) in
        Alcotest.(check bool) "app.core" true (exists "app.core");
        Alcotest.(check bool) "app.beam" true (exists "app.beam");
        Alcotest.(check bool)
          "no artifact named after the old fixed module" false
          (exists "emo_main.beam");
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "hello\n");
    tc "a module name that is not a BEAM atom is refused" (fun () ->
        let entry = scratch_entry "beam-bad-name" "println(\"hello\")\n" in
        let dir = Filename.dirname entry in
        (* The stem would be `my-app`, which erlc can never load. *)
        check_build_result "build exit" 65
          (build_entry ~target:"beam" entry (Filename.concat dir "my-app"));
        Alcotest.(check bool)
          "nothing was written" false
          (Sys.file_exists (Filename.concat dir "my-app.core")));
    tc "an OTP module name is refused as the stem" (fun () ->
        (* The atomic goldens' corpus was first named `atomics`: OTP's own
           module owns the name at run time, and which way the artifact
           dies shifts with the OTP version — the build refuses the name
           outright, asking the OTP side itself (so the pin needs erl). *)
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let entry = scratch_entry "beam-otp-name" "println(\"hello\")\n" in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 65
          (build_entry ~target:"beam" entry (Filename.concat dir "atomics"));
        Alcotest.(check bool)
          "nothing was written" false
          (Sys.file_exists (Filename.concat dir "atomics.core")));
  ]

(* A bare def is a value, and until this regression a `fun 'mod':'name'/a`
   literal named a function the module does not export, so the emitted
   module loaded with `main/0` uncallable. The fun has to be local. *)
let beam_block_tests =
  [
    tc "a bare def crosses as a Block and runs on erl" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def apply2(f Block, a Int64, b Int64) Int64 {
  return f(a, b)
}

def add(a Int64, b Int64) Int64 {
  return a + b
}

def main() {
  const r = apply2(add, 20, 22)
  println(r)
}
main()
|}
        in
        let entry = scratch_entry "beam-block" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "42\n");
  ]

(* A `var` set inside a `case` that sits inside a loop body has to
   thread back out of the loop: without it a `while` never sees the
   exit its branch sets, and a loop's accumulation is dropped. A
   `receive` branch is the same threading across its hoisted gate — the
   names it rebinds, and the break or continue it holds. *)
let beam_var_tests =
  [
    tc "a var set in a case inside a loop leaves the loop" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def stops_at_three() Int64 {
  var i = 0
  var more = true
  while more {
    i = i + 1
    case i {
      3 then { more = false }
      default then { }
    }
  }
  return i
}

def weighted(n Int64) Int64 {
  var acc = 0
  for var i = 0; i < n; i = i + 1 {
    case i {
      2 then { acc = acc + 100 }
      default then { acc = acc + i }
    }
  }
  return acc
}

def main() {
  println(stops_at_three())
  println(weighted(4))
}
main()
|}
        in
        let entry = scratch_entry "beam-var" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "3\n104\n");
    (* The receive's branches each start from the receive's own scope:
       the first branch's pattern and its `const` were once threaded
       into the second branch's loop, where nothing bound them (the
       `if` arm's twin is examples/branch_var's `arm_loops`). *)
    tc "a name one receive branch binds stays out of the next one's loop"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def drain() {
  receive {
    (tag, n) then {
      const step = n * 2
      for var i = 0; i < 2; i = i + 1 {
        println(tag + i * step)
      }
    }
    "done" then {
      for var i = 0; i < 2; i = i + 1 {
        println(i)
      }
    }
  }
}

def main() {
  const me = self_pid()
  me <- (100, 5)
  me <- "done"
  drain()
  drain()
}
main()
|}
        in
        let entry = scratch_entry "beam-receive-scope" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "100\n110\n0\n1\n");
    (* A receive's branch runs inside a hoisted gate function whose
       parameters are in-only, so a binding the branch rebinds never
       reached the site: a loop counting into a `var` inside its receive
       never saw the counter move and ran into the E3012 once the sender
       fell silent. The gate now answers the moved names' final values
       and the site rebinds from them, so the loop's test, the statements
       after the receive, and a counted value riding the thread all see
       the rebind. *)
    tc "a var a receive branch rebinds reaches its loop and what follows it"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|def sender(boss Pid) {
  boss <- 3
  boss <- 1
  boss <- 2
  boss <- 8
  boss <- 5
}

def counts(boss Pid) Int64 {
  var got = 0
  var total = 0
  while got < 3 {
    receive {
      n then {
        total = total + n
        got = got + 1
      }
    }
    println("after " + got.to_string())
  }
  return total
}

def as_int(n Any) Int64 {
  if n.is(Int64) {
    return n
  }
  return 0
}

def takes(boss Pid) Array[Int64] {
  var acc Array[Int64] = []
  receive {
    n then { acc = acc.append(as_int(n)) }
  }
  return acc
}

def main() {
  const me = self_pid()
  do sender(me)
  println(counts(me))
  println(takes(me).sort())
}

main()
|}
        in
        let entry = scratch_entry "beam-receive-rebind" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "after 1\nafter 2\nafter 3\n6\n[8]\n");
    (* A jump written in a receive branch used to call the loop's function
       from inside the gate, and the loop's exit value landed back at the
       receive's site as if the receive had answered: the branch's break
       or continue was swallowed and the loop ran on into the E3012. The
       jump now answers a marker the site turns into the call from the
       loop's own activation — a break after a rebind under a binding
       pattern, a `for` loop's continue with its post clause riding the
       marker, and a break out of a nested receive handed on through the
       outer gate. *)
    tc "a break or a continue inside a receive branch leaves its loop"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|def sender(boss Pid) {
  boss <- (1, 10)
  boss <- (2, 20)
  boss <- 4
  boss <- 3
  boss <- 6
}

def ints(boss Pid) {
  boss <- 5
  boss <- 7
  boss <- 9
}

def stops(boss Pid) Int64 {
  var got = 0
  while true {
    receive {
      (a, b) then {
        got = got + a
        if a == 2 {
          break
        }
      }
    }
  }
  return got
}

def skips(boss Pid) Int64 {
  var last = 0
  for var i = 0; i < 6; i = i + 2 {
    receive {
      n when n % 2 == 0 then {
        continue
      }
      n then {
        last = n
      }
    }
  }
  return last
}

def through(boss Pid) Int64 {
  var got = 0
  while true {
    receive {
      n then {
        receive {
          m then {
            got = got + n + m
            break
          }
        }
      }
    }
  }
  return got
}

def main() {
  const me = self_pid()
  do sender(me)
  println(stops(me))
  println(skips(me))
  do ints(me)
  println(through(me))
}

main()
|}
        in
        let entry = scratch_entry "beam-receive-jump" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "3\n3\n12\n");
    (* A self-assignment append over an unshared array reuses its rows;
       an alias (rc > 1), a claim-less case-pattern borrow or a plain
       `xs.append` keeps the copy, so the receiver stays untouched. *)
    tc "a self-append loop reuses an unshared array and an alias copies"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def build(n Int64) Array[Int64] {
  var acc = []
  var i = 0
  while i < n {
    acc = acc.append(i)
    i = i + 1
  }
  return acc
}

def alias() Int64 {
  var a = [1, 2]
  var b = a
  b = b.append(3)
  return a.length() * 10 + b.length()
}

def borrowed() Int64 {
  var x = [1, 2]
  var out = 0
  case x {
    y then {
      x = x.append(3)
      out = x.length() * 10 + y.length()
    }
  }
  return out
}

def main() {
  const xs = build(20000)
  println(xs.length())
  println(xs[0])
  println(xs[19999])
  println(alias())
  println(borrowed())
}

main()
|}
        in
        let entry = scratch_entry "beam-append-reuse" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        let started = Unix.gettimeofday () in
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "20000\n0\n19999\n23\n32\n";
        let elapsed = Unix.gettimeofday () -. started in
        if elapsed > 10.0 then
          Alcotest.failf
            "a 20,000-append self-assignment loop took %.1fs — it copied every \
             step"
            elapsed);
    (* A Bytes store on beam writes one 256-byte chunk, never the whole
       canvas; a 3.6 MB fill is linear in its area, and a word written
       across a chunk edge reads back exact. *)
    tc "a canvas fill writes chunks instead of the whole buffer" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def fill(n Int64) Int64 {
  const buf = Bytes.new(n)
  var i = 0
  while i < n {
    buf.set_u32_le(i, i & 0xFFFFFFFF)
    i = i + 8
  }
  var sum = 0
  i = 0
  while i < n {
    sum = sum + buf.get_u16_le(i)
    i = i + 8
  }
  return sum
}

def edges() {
  const b = Bytes.new(300)
  println(b.set_u32_le(255, 0x11223344))
  println(b.get_u32_le(255))
  println(b.set_u64_le(253, 0x0102030405060708))
  println(b.get_u64_le(253))
  println(b.set_u16_le(255, 0xBEEF))
  println(b.get_u16_le(255))
}

def main() {
  println(fill(3686400))
  edges()
}

main()
|}
        in
        let entry = scratch_entry "beam-bytes-chunks" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        let started = Unix.gettimeofday () in
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "15047319552\n\
           287454020\n\
           287454020\n\
           72623859790382856\n\
           72623859790382856\n\
           48879\n\
           48879\n";
        let elapsed = Unix.gettimeofday () -. started in
        if elapsed > 10.0 then
          Alcotest.failf
            "a 3.6 MB canvas fill took %.1fs — the store copied the whole \
             buffer"
            elapsed);
    (* T-37: a loop's threaded values all carry a claim into and out of
       the loop — the site takes every exit-tuple claim back — so a counted
       `for` header and a binding rebound inside the loop release at the
       frame's end. *)
    tc "a loop's threaded claims all leave with its exit tuple" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def counted_header() Int64 {
  var n = 0
  for var xs = [1]; n < 1; xs = [xs.length(), 2] {
    n = n + xs.length()
  }
  return n
}

def zero_header() Int64 {
  var n = 0
  for var xs = [1, 2]; n > 1; xs = [xs.length()] {
    n = n + xs.length()
  }
  return n
}

def rebound() Int64 {
  var data = [1, 2, 3]
  var i = 0
  while i < 3 {
    i = i + 1
    data = [data.length(), i]
  }
  return data.length()
}

def main() {
  println(counted_header())
  println(zero_header())
  println(rebound())
}

main()
|}
        in
        let entry = scratch_entry "beam-loop-claims" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), \
                 io:format(\"rows=~p~n\", [ets:info(emo_cells, size)]), \
                 erlang:halt(0).'"
                (Filename.quote dir)))
          "1\n0\n2\nrows=0\n");
    (* A last-statement `if` in a loop body wove both arms from one
       `saved_owned` snapshot, but the then arm's tail leaf emptied it,
       so the else arm started from an empty list: the value its rebind
       replaced was released on the then path and kept on the else path,
       and a threaded `receive` in the else arm saw false ownership flags.
       Each arm now starts from the snapshot, and the table is empty
       after main returns. *)
    tc "a last if in a loop releases what each arm's rebind replaced"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def alternates() Int64 {
  var turns = 0
  var acc Array[Int64] = []
  while acc.length() < 400 {
    if turns % 2 == 0 {
      acc = acc.append(1)
      turns = turns + 1
    } else {
      acc = acc.append(2)
      turns = turns + 1
    }
  }
  return acc.length()
}

def received() Int64 {
  const me = self_pid()
  var sent = 0
  while sent < 100 {
    me <- 1
    sent = sent + 1
  }
  var turns = 0
  var acc Array[Int64] = []
  while acc.length() < 200 {
    if turns % 2 == 0 {
      acc = acc.append(1)
      turns = turns + 1
    } else {
      receive {
        _ then {
          acc = acc.append(2)
          turns = turns + 1
        }
      }
    }
  }
  return acc.length()
}

def main() {
  println(alternates())
  println(received())
}

main()
|}
        in
        let entry = scratch_entry "beam-loop-if-owned" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), \
                 io:format(\"rows=~p~n\", [ets:info(emo_cells, size)]), \
                 erlang:halt(0).'"
                (Filename.quote dir)))
          "400\n200\nrows=0\n");
    (* T-37: a `return` inside a loop, a continuation, a nested loop or a
       receive gate (plain, moved, nested, or around a loop) releases every
       claim the enclosing frames held, including shadowed ones — the
       table is empty after main returns. *)
    tc "a return through a helper releases every enclosing claim" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def loop_shadow() Int64 {
  var data = [1, 2, 3]
  data = [4, 5]
  var i = 0
  while i < 3 {
    i = i + 1
    if i == 2 {
      return 7
    }
  }
  return data.length()
}

def cont_return() Int64 {
  var data = [1, 2, 3]
  data = [4, 5]
  var i = 0
  while i < 3 {
    i = i + 1
    if i > 0 {
      var q = i
    }
    var z = i
    if i == 2 {
      return 8
    }
  }
  return data.length()
}

def nested_loop() Int64 {
  var data = [1, 2, 3]
  data = [4, 5]
  var i = 0
  while i < 3 {
    i = i + 1
    var j = 0
    while j < 3 {
      j = j + 1
      if j == 2 {
        return 9
      }
    }
  }
  return data.length()
}

def recv_plain() Int64 {
  const data = [1, 2, 3, 4]
  self_pid() <- "go"
  receive {
    "go" then {
      return 10
    }
  }
  return data.length()
}

def recv_move() Int64 {
  const other = [1, 2, 3, 4, 5]
  var data = [6, 7, 8]
  self_pid() <- "go"
  receive {
    "go" then {
      data = [9, 10]
      return 11
    }
  }
  return data.length() + other.length()
}

def recv_nested() Int64 {
  const other = [1, 2, 3, 4, 5, 6]
  self_pid() <- "go"
  receive {
    "go" then {
      self_pid() <- "go2"
      receive {
        "go2" then {
          return 12
        }
      }
      println("no")
    }
  }
  return other.length()
}

def recv_loop() Int64 {
  const data = [1, 2, 3, 4, 5, 6, 7]
  self_pid() <- "go"
  receive {
    "go" then {
      var i = 0
      while i < 3 {
        i = i + 1
        return 13
      }
      return 0
    }
  }
  return data.length()
}

def loop_recv() Int64 {
  var data = [1, 2, 3]
  data = [4, 5]
  const other = [6, 7, 8, 9]
  var i = 0
  while i < 3 {
    i = i + 1
    self_pid() <- "go"
    receive {
      "go" then {
        return 14
      }
    }
  }
  return data.length() + other.length()
}

def main() {
  println(loop_shadow())
  println(cont_return())
  println(nested_loop())
  println(recv_plain())
  println(recv_move())
  println(recv_nested())
  println(recv_loop())
  println(loop_recv())
}

main()
|}
        in
        let entry = scratch_entry "beam-return-unwind" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), \
                 io:format(\"rows=~p~n\", [ets:info(emo_cells, size)]), \
                 erlang:halt(0).'"
                (Filename.quote dir)))
          "7\n8\n9\n10\n11\n12\n13\n14\nrows=0\n");
    (* An arrow block is bound by a `let`; the block's own variable was
       once put in the local map before its initializer was emitted, so
       a loop or receive inside the block threaded `_f<v>` as a live
       parameter and the Core Erlang `let` (not recursive) left it
       unbound. The initializer now sees only the enclosing scope. *)
    tc "a loop or receive in an arrow block captures an outer binding"
      (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let source =
          {|
def main() {
  var limit = 3
  var count = 0
  const writer = -> {
    while count < limit {
      count = count + 1
    }
  }
  writer()
  println(count)
  const tailer = -> {
    var i = 0
    while i < limit {
      i = i + 1
    }
  }
  tailer()
  const for_looper = -> {
    var total = 0
    for var j = 0; j < limit; j = j + 1 {
      total = total + 1
    }
    println(total)
  }
  for_looper()
  self_pid() <- limit
  const receiver = -> {
    receive {
      m then { println(m + limit) }
    }
  }
  receiver()
  const param_loop = -> (n Int64) {
    var i = 0
    while i < n {
      i = i + 1
    }
    println(i)
  }
  param_loop(4)
}
main()
|}
        in
        let entry = scratch_entry "beam-closure-loop-capture" source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "3\n3\n6\n4\n");
  ]

let typescript_deadlock_tests =
  let refuses expected sentence (out, err, status) =
    Alcotest.(check string) "output stops at the park" expected out;
    Alcotest.(check bool)
      "the scheduler's sentence in the envelope" true
      (contains err ("error[E3010]: uncaught exception: " ^ sentence));
    match status with
    | Unix.WEXITED 70 -> ()
    | Unix.WEXITED n -> Alcotest.fail (Printf.sprintf "exit %d: %s" n err)
    | Unix.WSIGNALED n -> Alcotest.fail (Printf.sprintf "died on signal %d" n)
    | Unix.WSTOPPED n -> Alcotest.fail (Printf.sprintf "stopped on signal %d" n)
  in
  let case dir name source check =
    tc (Printf.sprintf "%s on typescript" name) (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry ("deadlock-ts-" ^ dir) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        check (run_cmd ("node " ^ Filename.quote (out ^ ".ts"))))
  in
  [
    case "root" "an all-blocked program refuses with the scheduler's sentence"
      {|
println("before")
receive {
  1 then { println("got") }
}
|}
      (refuses "before\n"
         "all 1 waiting processes are blocked; no message will ever arrive");
    case "three" "the refusal counts every waiting process"
      {|
def waiter(name String) {
  receive {
    1 then { println(name + " got") }
  }
}
const a = do waiter("a")
const b = do waiter("b")
println("spawned")
receive {
  1 then { println("root got") }
}
|}
      (refuses "spawned\n"
         "all 3 waiting processes are blocked; no message will ever arrive");
  ]

let root_end_tests =
  [
    tc "the c root ending drops a runnable process" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-c" root_end_runnable in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "root done\n");
    tc "the wasm root ending drops a fresh spawn at the entry's end"
      (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry =
          scratch_entry "root-end-wasm-spawn-at-end" root_end_spawn_at_end
        in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "");
    tc "the typescript root ending drops a fresh spawn at the entry's end"
      (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry =
          scratch_entry "root-end-ts-spawn-at-end" root_end_spawn_at_end
        in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "");
    tc "the wasm root ending drops a runnable process" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-wasm-runnable" root_end_runnable in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "root done\n");
    tc "the typescript root ending drops a runnable process" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-ts-runnable" root_end_runnable in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "root done\n");
    tc "the wasm root ending drops a woken process" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-wasm" root_end_woken in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "root done\n");
    (* The root parks before it ends: the driver's root-done flag is
       set on this path by the resume, and the resume's test read pid 0
       — the root's number before the pid family round moved it to 1 —
       so it never fired and the woken process ran past the root (and,
       re-parking, met the deadlock gate below). The interpreter's own
       schedule runs the woken process before the root's turn, so the
       order pinned here is the driver's. *)
    tc "the wasm root ending after a resume drops a woken process" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-wasm-resumed" root_end_resumed in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "root got\nroot done\n");
    tc "the typescript root ending drops a woken process" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-ts" root_end_woken in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "root done\n");
    tc "the typescript root ending after a resume drops a woken process"
      (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "root-end-ts-resumed" root_end_resumed in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "root got\nroot done\n");
    tc "the beam root ending leaves nothing it spawned alive" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        skip_unless_beam ();
        let entry = scratch_entry "root-end-beam" root_end_parked in
        let out_core =
          Filename.concat (Filename.dirname entry) "emo_main.core"
        in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry out_core);
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'emo_main:main(), L = \
                 ets:tab2list(emo_procs), io:format(\"~p~n\", \
                 [[erlang:is_process_alive(element(1, X)) || X <- L]]), \
                 erlang:halt(0).'"
                (Filename.quote (Filename.dirname out_core))))
          "root done\n[false]\n");
  ]

(* A bare def named as a value is a `ref.func`, and the validator
   requires every `ref.func` target to appear in the declarative element
   segment. Only the hidden closures were declared, so a program def
   handed over as a `Block` — the shape `ui.run` takes, here across a
   module boundary — failed to compile. *)
let wasm_block_tests =
  [
    tc "a bare def crosses as a Block and runs on Node" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let source =
          {|
def apply2(f Block, a Int64, b Int64) Int64 {
  return f(a, b)
}

def main() {
  const r = apply2(lib.add, 20, 22)
  println(r)
}
main()
|}
        in
        let entry = scratch_entry "wasm-block" source in
        let dir = Filename.dirname entry in
        write_file
          (Filename.concat dir "lib.emo")
          "def add(a Int64, b Int64) Int64 {\n  return a + b\n}\n";
        let out_wasm = Filename.concat dir "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "42\n");
    (* The build's one artifact is the binary: the `.wat` sibling it
       wrote until 2026-12-07 is gone, since nothing on the run path
       reads it. *)
    tc "the wasm build writes the binary alone" (fun () ->
        let entry = scratch_entry "wasm-lone-artifact" "println(\"alone\")\n" in
        let dir = Filename.dirname entry in
        let out_wat = Filename.concat dir "main.wat" in
        (* a sibling an older build left would outlive this one *)
        (try Sys.remove out_wat with Sys_error _ -> ());
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry (Filename.concat dir "main.wasm"));
        Alcotest.(check bool) "no text sibling" false (Sys.file_exists out_wat));
  ]

(* T23.2's integer core: fib's plain recursion, the 1M-deep tail
   count_down, a mutual-tail ping/pong cluster, wrap-around Int64
   (INT64_MIN formatting, division and remainder by -1, overflow on
   plus and times), and var assignment under if/else — all run under
   a 1MB C stack, so a missing trampoline would segfault rather than
   pass. *)
let c_integer_core_source =
  {|def fib(n Int64) Int64 {
  if n < 2 {
    return n
  }
  return fib(n - 1) + fib(n - 2)
}

def count_down(n Int64) Int64 {
  if n == 0 {
    return 0
  }
  return count_down(n - 1)
}

def ping(n Int64) Int64 {
  if n == 0 {
    return 0
  }
  return pong(n - 1)
}

def pong(n Int64) Int64 {
  if n == 0 {
    return 1
  }
  return ping(n - 1)
}

def min_i64() Int64 {
  return (0 - 9223372036854775807) - 1
}

def sums(n Int64) Int64 {
  var total = 0
  total = n + 1
  if total > 10 {
    return total - 1
  }
  return total
}

println(fib(20))
println(count_down(1000000))
println(ping(1000001))
println(min_i64())
println(min_i64() / (0 - 1))
println(min_i64() % (0 - 1))
println(9223372036854775807 + 1)
println(4611686018427387904 * 2)
println(sums(20))
println(sums(5))
|}

let c_integer_core_expected =
  "6765\n\
   0\n\
   1\n\
   -9223372036854775808\n\
   -9223372036854775808\n\
   0\n\
   -9223372036854775808\n\
   -9223372036854775808\n\
   20\n\
   6\n"

let c_integer_tests =
  [
    tc "the c integer core: fib, flat 1M tails, wrap-around Int64" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "c-int-core" c_integer_core_source in
        let out_bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let cmd =
          Printf.sprintf "sh -c 'ulimit -s 1024; exec %s'"
            (Filename.quote out_bin)
        in
        let out, err, proc_status = run_cmd cmd in
        Alcotest.(check string) "output" c_integer_core_expected out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "the binary exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
  ]

(* T23.3's scalar runtime: Float64 rendering across the %g boundary
   (integral magnitudes below 1e16 keep one decimal, 1e-4 and 1e+06
   flip to exponent form), Bool/Char printing, string concatenation
   and content equality, interpolation, and to_string. The expected
   output is the interpreter's own rendering of the same program —
   the printing rules are cross-checked, not hand-copied. *)
let c_scalar_core_source =
  {|def half(x Float64) Float64 {
  return x / 2.0
}

def label(ok Bool) String {
  if ok {
    return "yes"
  }
  return "no"
}

println(2.0)
println(1000000.0)
println(999999.5)
println(0.0001)
println(0.00001)
println(1000000000000000.0)
println(10000000000000000.0)
println(0.1 + 0.2)
println(1.0 / 3.0)
println(-2.5)
println(half(7.0))
println(-0.5)
println(3.14159265358979)
println(true)
println(false)
println(label(true))
println(label(false))
println('a')
println('~')
println(1 == 1)
println('a' == 'a')
println('a' == 'b')
println("foo" == "foo")
println("foo" == "bar")
println("foo" != "bar")
const s = "ab" + "cd"
println(s)
println("n=${42}")
println("f=${2.0} b=${true} c=${'x'} s=${"in"}")
println("".to_string())
|}

let c_scalar_tests =
  [
    tc "the c scalar runtime matches the interpreter's rendering" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let expected =
          let out = Buffer.create 512 in
          Emo_eval.set_output (Buffer.add_string out);
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () ->
              Emo_eval.run_program ~file:"c-scalar/main.emo"
                ~source:c_scalar_core_source);
          Buffer.contents out
        in
        let entry = scratch_entry "c-scalar" c_scalar_core_source in
        let out_bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, err, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" expected out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "the binary exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
  ]

(* T23.4's dynamic value model: the tagged word crossing native and
   dynamic code — dynamic values read out of a bare `Map` (so each is
   Unknown to the checker), tuples, Box identity and
   replacement, structural equality, dynamic arithmetic and to_string
   over runtime kinds, and indexing with regime conversions at every
   boundary. The expected output is the interpreter's own rendering of
   the same program. *)
let c_dynamic_core_source =
  {|
const any_sink = Map.new()
const any = -> (v Any) {
  any_sink.set("v", v)
  return any_sink.get("v")
}

def first(xs Array[Int64]) Int64 {
  return xs[0]
}

def len_of(xs Array[Int64]) Int64 {
  return xs.length()
}

def picksecond(xs Array[Int64], use_first Bool) Int64 {
  if use_first {
    return xs[0]
  }
  return xs[1]
}

const v0 = any(1)
const v1 = any("a")
const v2 = any(2.5)
const v3 = any(true)
const arr = [10, 20, 30]
const b = Box.new(41)
const t = (1, "a")
const t2 = ("x", 3)
const nested = (t, t2)

println(v0)
println(v1)
println(v2)
println(v3)
println(v0 + 5)
println(v2 + 1.0)
println(first(arr))
println(len_of(arr))
println(picksecond(arr, true))
println(picksecond(arr, false))
b.replace(b.read() + 1)
println(b.read())
println(b)
println(v1.to_string())
println(v0.to_string() + "," + v1.to_string() + "," + v2.to_string() + "," + v3.to_string())
println(t[1])
println(t.length())
println(nested[0][1])
println(nested[1][0])
println(t == (1, "a"))
println(t == ("x", 3))
println(arr == [10, 20, 30])
println(arr == [10, 20, 31])
println(v0 == any(1))
println(v1 == any(1))
println(Box.new(5) == Box.new(5))
println(b == Box.new(41))
var total = 0
total = arr[1] + arr[2]
println(total)
const dyn_sum = v0 + 5
println(dyn_sum)
println("n=" + v0.to_string())
|}

(* The two cross-target invariants the interpreter already keeps and the
   `c` target used to break (M17): an uncaught raise in a spawned process
   ends only that process, and a message reaches the receiver as a
   snapshot. The programs are the scheduler suite's own fixtures, run
   here through the `c` target. *)
let c_child_raise_source =
  {|
def bomber() Int64 {
  receive {
    _ then { raise Exception.new(message: "boom") }
  }
}

const b = do bomber()
b <- "light the fuse"
println("still here")
|}

let c_send_snapshot_source =
  {|
def reader(reply_to Pid) Int64 {
  receive {
    b then {
      reply_to <- b.read()
      return halt()
    }
  }
}

const box = Box.new(1)
const r = do reader(self_pid())
r <- box
box.replace(99)
receive {
  v then { println(v) }
}
println(box.read())
|}

let c_dynamic_tests =
  [
    tc "an uncaught raise exits 1 with the interpreter's message" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-raise"
            {|raise Exception.new(message: "boom")
println("not reached")
|}
        in
        let out_bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let _, err, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check bool)
          "message" true
          (contains err "uncaught exception: boom");
        match proc_status with
        | Unix.WEXITED 1 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "the binary exited %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)));
    tc "the c dynamic world matches the interpreter" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let expected =
          let out = Buffer.create 512 in
          Emo_eval.set_output (Buffer.add_string out);
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () ->
              Emo_eval.run_program ~file:"c-dynamic/main.emo"
                ~source:c_dynamic_core_source);
          Buffer.contents out
        in
        let entry = scratch_entry "c-dynamic" c_dynamic_core_source in
        let out_bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, err, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" expected out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "the binary exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
                 | Unix.WSTOPPED n -> Printf.sprintf "stop %d" n)
                 err));
    tc "a spawned process that raises dies alone; the parent continues"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "c-child-raise" c_child_raise_source in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "still here\n");
    tc "a sent Box reaches the receiver as a snapshot" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "c-send-snapshot" c_send_snapshot_source in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "1\n99\n");
    tc "a zero-argument def spawn builds without an unused-variable warning"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-spawn-zero-arg"
            {|def waiter() {
  println("woke")
}

const p = do waiter()
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        Alcotest.(check bool)
          "no unused __args warning" false
          (contains !last_build_log "unused variable '__args'"));
    (* A binding a def never reads keeps its initialization but the C
       emitter casts it to void, so -Wall stays quiet about a legal
       program's dead locals and native case bindings. *)
    tc "an unread def binding builds without a host warning" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-unused-binding"
            {|def f(n Int64) Int64 {
  const unused = n + 2
  var also_unused = n * 3
  return n
}

def g(n Int64) Int64 {
  case n {
    x then { return n + 1 }
    default then { return 0 }
  }
}

def loop(n Int64) Int64 {
  var total = 0
  for var i = 0; i < n; i = i + 1 {
    const unused_loop = i + 2
    total = total + 1
  }
  return total
}

def main() {
  println(f(5))
  println(g(7))
  println(loop(3))
}
main()
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        Alcotest.(check bool)
          "no unused-variable warning" false
          (contains !last_build_log "unused variable");
        check_run "c" (run_cmd (Filename.quote bin)) "5\n8\n3\n");
    tc "a receive branch local with an early return builds and runs" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-recv-branch-return"
            {|def worker(boss Pid) Void {
  receive {
    msg then {
      const m = msg
      println(m)
      return
    }
  }
}

const me = self_pid()
const w = do worker(me)
w <- 7
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "7\n");
    tc "a receive branch local under a nested if builds and runs" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-recv-branch-if"
            {|def worker(boss Pid) Void {
  receive {
    msg then {
      const half = msg
      if msg == 2 {
        const inner = "b"
        println(inner)
      }
      println(half)
      boss <- "done"
      return
    }
  }
}

const me = self_pid()
const w = do worker(me)
w <- 2
receive {
  _ then { println("end") }
}
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "b\n2\nend\n");
    tc "a nested receive inside a branch builds and runs" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-recv-nested"
            {|def worker(boss Pid) Void {
  receive {
    msg then {
      const m = msg
      println(m)
      receive {
        x then {
          println(x)
          boss <- "done"
          return
        }
      }
    }
  }
}

const me = self_pid()
const w = do worker(me)
w <- "one"
w <- "two"
receive {
  _ then { println("end") }
}
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "one\ntwo\nend\n");
    tc "two receives in a loop turn build and run" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-recv-loop"
            {|def worker(boss Pid) Void {
  var i = 0
  while i < 2 {
    receive {
      a then { println(a) }
    }
    receive {
      b then { println(b) }
    }
    i = i + 1
  }
  boss <- "done"
}

const me = self_pid()
const w = do worker(me)
w <- 1
w <- 2
w <- 3
w <- 4
receive {
  _ then { println("end") }
}
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "1\n2\n3\n4\nend\n");
  ]

(* The c runtime's write path parks on would-block and retries, the
   reading side's discipline: a client writing a payload larger than the
   socket buffers must not fail with EAGAIN while the server fiber
   drains it. The server answers only after it has the whole payload, so
   the printed length proves every byte crossed. *)
let socket_kind_pin ~name ?(cclibs = []) source expected =
  if not (Lazy.force cc_available) then Alcotest.skip ();
  let entry = scratch_entry name source in
  let dir = Filename.dirname entry in
  let interp_out =
    let out = Buffer.create 512 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  Alcotest.(check string) "interpreter golden" expected interp_out;
  let bin = Filename.concat dir "main-c-bin" in
  check_build_result "build exit" 0 (build_entry ~target:"c" ~cclibs entry bin);
  check_run "c run" (run_cmd (Filename.quote bin)) expected

(* Same shape as [socket_kind_pin], but the expected text is whatever
   the interpreter itself answers: a refusal whose OS wording varies by
   platform still pins the c binary against the interpreter without a
   hand-written golden. *)
let c_matches_interpreter ~name source =
  if not (Lazy.force cc_available) then Alcotest.skip ();
  let entry = scratch_entry name source in
  let dir = Filename.dirname entry in
  let interp_out =
    let out = Buffer.create 512 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let bin = Filename.concat dir "main-c-bin" in
  check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
  let out, err, status = run_cmd (Filename.quote bin) in
  (match status with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED n -> Alcotest.failf "the c binary exited %d: %s" n err
  | Unix.WSIGNALED n -> Alcotest.failf "the c binary died on signal %d" n
  | Unix.WSTOPPED n -> Alcotest.failf "the c binary stopped on signal %d" n);
  Alcotest.(check string) "the c binary matches the interpreter" interp_out out

(* TOFIX T-17: on `c` a socket handle boxed into a dynamic position used
   to ride an EMO_INT64 cell, so reading it back out of a Map answered
   `is(Int64)` true and `is(TcpConn)` false. The boxes wear their own
   socket kinds now, the runtime's net tuples box their ok handle the
   same way, and the dynamic builtin methods unbox them by socket kind. *)
let c_net_tests =
  [
    tc "a large write parks on would-block and completes" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-net-backpressure"
            {|def serve(l TcpListener) Void {
  case l.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn) then {
      case conn.read_exactly(8388608) {
        (R.error, why) then { println("read failed: ${why}") }
        (R.ok, data) then {
          println(data.length())
          conn.write("ok\n")
        }
      }
      conn.close()
    }
  }
}

const (R.ok, listener) = emo.net_listen("127.0.0.1", 0)
do serve(listener)
case emo.net_connect("127.0.0.1", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn) then {
    var big = "x"
    for var i = 0; i < 23; i = i + 1 {
      big = big + big
    }
    case conn.write(big) {
      (R.error, why) then { println("write failed: ${why}") }
      (R.ok, _) then {
        case conn.read_line() {
          (R.error, why) then { println("read back failed: ${why}") }
          (R.ok, line) then { println(line) }
        }
        println("written")
      }
    }
    conn.close()
  }
}
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c net backpressure"
          (run_cmd (Filename.quote bin))
          "8388608\nok\nwritten\n");
    tc "a write deadline answers the timeout refusal" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-net-write-timeout"
            {|def serve(l TcpListener) Void {
  case l.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn) then {
      emo.time_sleep_ms(2000)
      conn.close()
    }
  }
}

const (R.ok, listener) = emo.net_listen("127.0.0.1", 0)
do serve(listener)
case emo.net_connect("127.0.0.1", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn) then {
    conn.set_timeout(0.1)
    var big = "x"
    for var i = 0; i < 23; i = i + 1 {
      big = big + big
    }
    case conn.write(big) {
      (R.error, why) then { println("write failed: ${why}") }
      (R.ok, _) then { println("written") }
    }
    conn.close()
  }
}
|}
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        let out, _, _ = run_cmd (Filename.quote bin) in
        Alcotest.(check bool)
          "timed out writing" true
          (contains out "timed out writing to"));
    tc "a TCP socket handle keeps its kind across gradual positions" (fun () ->
        socket_kind_pin ~name:"c-socket-kind-tcp"
          {|
const (R.ok, listener) = emo.net_listen("127.0.0.1", 0)
const lmap = { "l": listener, "n": 1 }
const lv = lmap.get("l")
println("listener kinds: ${lv.is(TcpListener)} ${lv.is(Int64)} ${lv.is(TcpConn)}")
println("static listener kinds: ${listener.is(TcpListener)} ${listener.is(Int64)}")
if lv.is(TcpListener) {
  println("narrowed listener port matches: ${lv.port() == listener.port()}")
}
println("listener render: ${lv.to_string() == listener.to_string()} ${lv.to_string().starts_with("<listener ")}")
println("listener eq: ${lv == listener} ${lv != listener} ${lv == lmap.get("n")}")
case emo.net_connect("127.0.0.1", listener.port(), 5.0) {
  (R.error, e) then { println("connect failed: ${e}") }
  (R.ok, client) then {
    case listener.accept() {
      (R.error, ae) then { println("accept failed: ${ae}") }
      (R.ok, accepted) then {
        const cmap = { "c": client, "n": 1 }
        const cv = cmap.get("c")
        println("conn kinds: ${cv.is(TcpConn)} ${cv.is(Int64)} ${cv.is(TcpListener)}")
        println("conn eq: ${cv == client} ${cv != client}")
        const stm = { "s": client.set_timeout(1.5), "n": 1 }
        println("conn set_timeout in map: ${stm.get("s").is(TcpConn)} ${stm.get("s").is(Int64)}")
        const lsm = { "s": listener.set_timeout(1.5), "n": 1 }
        println("listener set_timeout in map: ${lsm.get("s").is(TcpListener)} ${lsm.get("s").is(Int64)}")
        case cv.write("ping\n") {
          (R.ok, wc) then { println("dyn write ok kinds: ${wc.is(TcpConn)} ${wc.is(Int64)}") }
          (R.error, we) then { println("write failed: ${we}") }
        }
        case accepted.read_line() {
          (R.ok, line) then { println("server read: ${line}") }
          (R.error, re) then { println("server read failed: ${re}") }
        }
        case cv.close() {
          (R.ok, cc) then { println("conn close ok kinds: ${cc.is(TcpConn)} ${cc.is(Int64)}") }
          (R.error, ce) then { println("conn close failed: ${ce}") }
        }
        accepted.close()
      }
    }
  }
}
case lmap.get("l").close() {
  (R.ok, lc) then { println("listener close ok kinds: ${lc.is(TcpListener)} ${lc.is(Int64)}") }
  (R.error, le) then { println("listener close failed: ${le}") }
}
|}
          "listener kinds: true false false\n\
           static listener kinds: true false\n\
           narrowed listener port matches: true\n\
           listener render: true true\n\
           listener eq: true false false\n\
           conn kinds: true false false\n\
           conn eq: true false\n\
           conn set_timeout in map: true false\n\
           listener set_timeout in map: true false\n\
           dyn write ok kinds: true false\n\
           server read: ping\n\
           conn close ok kinds: true false\n\
           listener close ok kinds: true false\n");
    tc "a unix socket handle keeps its kind across gradual positions" (fun () ->
        let sock = Printf.sprintf "/tmp/emo-t17-%d.sock" (Unix.getpid ()) in
        socket_kind_pin ~name:"c-socket-kind-unix"
          (Printf.sprintf
             {|
const path = "%s"
const _ = emo.os_unlink(path)
case emo.net_listen_unix(path) {
  (R.error, why) then { println("listen failed: ${why}") }
  (R.ok, listener) then {
    const lm = { "l": listener, "n": 1 }
    const lv = lm.get("l")
    println("unix listener map: ${lv.is(TcpListener)} ${lv.is(Int64)} ${lv.is(TcpConn)}")
    case emo.net_connect_unix(path, 5.0) {
      (R.error, e) then { println("connect failed: ${e}") }
      (R.ok, client) then {
        const cm = { "c": client, "n": 1 }
        const cv = cm.get("c")
        println("unix conn map: ${cv.is(TcpConn)} ${cv.is(Int64)} ${cv.is(TcpListener)}")
        println("unix conn render shape: ${cv.to_string().starts_with("<conn ")}")
        println("unix listener render shape: ${lv.to_string().starts_with("<listener unix socket ")}")
        case cv.close() {
          (R.ok, cc) then { println("unix conn close kinds: ${cc.is(TcpConn)} ${cc.is(Int64)}") }
          (R.error, ce) then { println("unix conn close err: ${ce}") }
        }
        case lv.close() {
          (R.ok, lc) then { println("unix listener close kinds: ${lc.is(TcpListener)} ${lc.is(Int64)}") }
          (R.error, le) then { println("unix listener close err: ${le}") }
        }
      }
    }
  }
}
|}
             sock)
          "unix listener map: true false false\n\
           unix conn map: true false false\n\
           unix conn render shape: true\n\
           unix listener render shape: true\n\
           unix conn close kinds: true false\n\
           unix listener close kinds: true false\n");
    tc "a TLS socket handle keeps its kind across gradual positions" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let fixture = "../../test/emo_sched/fixtures/" in
        let cert =
          Unix.realpath (Filename.concat fixture "tls-server-cert.pem")
        in
        let key =
          Unix.realpath (Filename.concat fixture "tls-server-key.pem")
        in
        socket_kind_pin ~name:"c-socket-kind-tls" ~cclibs
          (Printf.sprintf
             {|
def serve_one(listener TcpListener, boss Pid) Void {
  case listener.accept() {
    (R.error, ae) then { boss <- "accept-failed" }
    (R.ok, sc) then {
      const sm = { "s": sc, "n": 1 }
      boss <- "accepted:${sm.get("s").is(TcpConn)}:${sm.get("s").is(Int64)}"
      sc.close()
    }
  }
}

case emo.net_listen_tls("127.0.0.1", 0, "%s", "%s") {
  (R.error, why) then { println("listen failed: ${why}") }
  (R.ok, listener) then {
    const lm = { "l": listener, "n": 1 }
    const lv = lm.get("l")
    println("tls listener map kinds: ${lv.is(TcpListener)} ${lv.is(Int64)} ${lv.is(TcpConn)}")
    const boss = self_pid()
    do serve_one(listener, boss)
    case emo.net_tls_connect_insecure("127.0.0.1", listener.port(), 5.0) {
      (R.error, e) then { println("tls connect failed: ${e}") }
      (R.ok, client) then {
        const cm = { "c": client, "x": 1 }
        const cv = cm.get("c")
        println("tls client map kinds: ${cv.is(TcpConn)} ${cv.is(Int64)} ${cv.is(TcpListener)}")
        println("tls client render: ${cv.to_string().starts_with("<conn ")}")
        cv.close()
      }
    }
    receive {
      s then { println(s) }
    }
    lv.close()
  }
}
|}
             cert key)
          "tls listener map kinds: true false false\n\
           tls client map kinds: true false false\n\
           tls client render: true\n\
           accepted:true:false\n");
    tc "a unix-domain echo round-trip matches the interpreter" (fun () ->
        let path =
          Printf.sprintf "/tmp/emo-c-uds-echo-%d.sock" (Unix.getpid ())
        in
        socket_kind_pin ~name:"c-unix-echo"
          (Printf.sprintf
             {|
def serve(l TcpListener, boss Pid) Void {
  case l.accept() {
    (R.error, why) then { boss <- "accept: ${why}" }
    (R.ok, conn) then {
      case conn.read_exactly(5) {
        (R.error, why) then { boss <- "read: ${why}" }
        (R.ok, data) then {
          conn.write(data + "!\n")
          boss <- "served"
          conn.close()
        }
      }
    }
  }
}

const path = "%s"
const _ = emo.os_unlink(path)

case emo.net_listen_unix(path) {
  (R.error, why) then { println("listen failed: ${why}") }
  (R.ok, listener) then {
    println("listener kinds: ${listener.is(TcpListener)} ${listener.is(Int64)}")
    const boss = self_pid()
    do serve(listener, boss)
    case emo.net_connect_unix(path, 5.0) {
      (R.error, why) then { println("connect failed: ${why}") }
      (R.ok, conn) then {
        println("conn kinds: ${conn.is(TcpConn)} ${conn.is(Int64)}")
        case conn.write("hello\n") {
          (R.ok, _) then { println("written") }
          (R.error, why) then { println("write failed: ${why}") }
        }
        case conn.read_line() {
          (R.ok, line) then { println("got: ${line}") }
          (R.error, why) then { println("read failed: ${why}") }
        }
        conn.close()
      }
    }
    receive {
      msg then { println("server: ${msg}") }
    }
    listener.close()
  }
}
|}
             path)
          "listener kinds: true false\n\
           conn kinds: true false\n\
           written\n\
           got: hello!\n\
           server: served\n");
    tc "unix-domain refusals answer the interpreter's reason" (fun () ->
        let path =
          Printf.sprintf "/tmp/emo-c-uds-refuse-%d.sock" (Unix.getpid ())
        in
        let long = "/tmp/" ^ String.make 160 'a' ^ ".sock" in
        c_matches_interpreter ~name:"c-unix-refusal"
          (Printf.sprintf
             {|
const path = "%s"
const _ = emo.os_unlink(path)
case emo.net_connect_unix(path, 0.5) {
  (R.error, why) then { println("absent: ${why}") }
  (R.ok, _) then { println("absent: connected") }
}
case emo.net_listen_unix(path) {
  (R.error, why) then { println("listen: ${why}") }
  (R.ok, first) then {
    first.close()
    case emo.net_listen_unix(path) {
      (R.error, why) then { println("relisten: ${why}") }
      (R.ok, again) then {
        println("relisten: ok")
        again.close()
      }
    }
  }
}
const long = "%s"
case emo.net_listen_unix(long) {
  (R.error, why) then { println("long listen: ${why}") }
  (R.ok, l) then {
    println("long listen: ok")
    l.close()
  }
}
case emo.net_connect_unix(long, 0.5) {
  (R.error, why) then { println("long connect: ${why}") }
  (R.ok, c) then {
    println("long connect: ok")
    c.close()
  }
}
|}
             path long));
    tc "a unix-domain connect against a full queue refuses or times out on c"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let path =
          Printf.sprintf "/tmp/emo-c-uds-full-%d.sock" (Unix.getpid ())
        in
        (try Unix.unlink path with Unix.Unix_error _ -> ());
        let listener = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
        let fillers = ref [] in
        Fun.protect
          ~finally:(fun () ->
            List.iter
              (fun fd -> try Unix.close fd with Unix.Unix_error _ -> ())
              !fillers;
            (try Unix.close listener with Unix.Unix_error _ -> ());
            try Unix.unlink path with Unix.Unix_error _ -> ())
          (fun () ->
            Unix.bind listener (Unix.ADDR_UNIX path);
            Unix.listen listener 1;
            let pending = ref false in
            let full = ref false in
            let attempts = ref 0 in
            while (not !full) && !attempts < 64 do
              incr attempts;
              let c = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
              Unix.set_nonblock c;
              match Unix.connect c (Unix.ADDR_UNIX path) with
              | () -> fillers := c :: !fillers
              | exception
                  Unix.Unix_error
                    ((Unix.EINPROGRESS | Unix.EWOULDBLOCK | Unix.EAGAIN), _, _)
                ->
                  pending := true;
                  fillers := c :: !fillers;
                  full := true
              | exception Unix.Unix_error _ ->
                  (try Unix.close c with Unix.Unix_error _ -> ());
                  full := true
            done;
            if not !full then
              Alcotest.fail "the unix listener's queue never filled";
            let expected =
              if !pending then
                Printf.sprintf
                  "full: timed out after 0.2s connecting to unix socket %s\n"
                  path
              else
                Printf.sprintf "full: connection refused to unix socket %s\n"
                  path
            in
            let entry =
              scratch_entry "c-unix-full-queue"
                (Printf.sprintf
                   {|case emo.net_connect_unix("%s", 0.2) {
  (R.error, why) then { println("full: ${why}") }
  (R.ok, c) then {
    println("full: connected")
    c.close()
  }
}
|}
                   path)
            in
            let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
            check_build_result "build exit" 0
              (build_entry ~target:"c" entry bin);
            check_run "c run" (run_cmd (Filename.quote bin)) expected));
    tc "a unix-domain listener has no port on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let path =
          Printf.sprintf "/tmp/emo-c-uds-port-%d.sock" (Unix.getpid ())
        in
        let entry =
          scratch_entry "c-unix-port"
            (Printf.sprintf
               {|
const path = "%s"
const _ = emo.os_unlink(path)
case emo.net_listen_unix(path) {
  (R.error, why) then { println("listen failed: ${why}") }
  (R.ok, listener) then {
    println("port: ${listener.port()}")
    listener.close()
  }
}
|}
               path)
        in
        let bin = Filename.concat (Filename.dirname entry) "main-c-bin" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        let out, err, status = run_cmd (Filename.quote bin) in
        Alcotest.(check string) "no stdout before the refusal" "" out;
        Alcotest.(check bool)
          "the listener-port sentence in the runtime envelope" true
          (contains err
             ("runtime error: a unix-domain listener (unix socket " ^ path
            ^ ") has no port"));
        match status with
        | Unix.WEXITED 70 -> ()
        | Unix.WEXITED n ->
            Alcotest.failf "the binary exited %d, expected 70: %s" n err
        | Unix.WSIGNALED n -> Alcotest.failf "the binary died on signal %d" n
        | Unix.WSTOPPED n -> Alcotest.failf "the binary stopped on signal %d" n);
  ]

let c_examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s compiles to c and runs standalone" name) (fun () ->
          if not (Lazy.force cc_available) then Alcotest.skip ();
          (* The wayland three run under @emo_os only: the socket
             golden's suite rides the explicit alias, the way the
             projects/ trees do — plain `dune runtest` skips them
             (emo-desktop M18's suite, the rebase's seat lesson). *)
          if
            List.mem name
              [ "wayland_wire"; "wayland_handshake"; "wayland_input" ]
            && Sys.getenv_opt "EMO_WAYLAND_EXAMPLES" = None
          then Alcotest.skip ();
          if name = "sqlite3_demo" && not (Lazy.force sqlite3_available) then
            Alcotest.skip ();
          if name = "postgres_demo" && not (Lazy.force postgres_available) then
            Alcotest.skip ();
          let tls_needed = List.mem name tls_goldens in
          if tls_needed && not (Option.is_some (Lazy.force tls_cclibs)) then
            Alcotest.skip ();
          let dir = Filename.concat examples_dir name in
          let expected = read_file (Filename.concat dir "expected.txt") in
          let out_bin = Filename.concat scratch (name ^ "-c-bin") in
          let cclibs =
            if tls_needed then Option.value (Lazy.force tls_cclibs) ~default:[]
            else []
          in
          Emo_test_support.check_build ~label:(name ^ " c build") (fun () ->
              in_example name (fun () ->
                  Emo_cli.build_file ~entry:"main.emo" ~output:out_bin ~cclibs
                    ~native:Emo_project.no_native_inputs ~target:"c"
                    ~profile:"kernel" ~wasi:false));
          (* A TLS golden runs from its own directory: the program
             opens its checked-in fixtures by their relative names and
             the client verifies against the CA through
             SSL_CERT_FILE. *)
          let run_it =
            if tls_needed then
              Printf.sprintf "cd %s && env SSL_CERT_FILE=fixtures/tls-ca.pem %s"
                (Filename.quote dir) (Filename.quote out_bin)
            else Filename.quote out_bin
          in
          let run_result = run_cmd run_it in
          Emo_test_support.check_run name run_result expected;
          (* The TLS gate pin (step 51): a program that never touches
             TLS links with no SSL_ symbol undefined, so the
             conditional linkage cannot silently rot into
             always-linked. A TLS golden links the libraries by
             design, so the pin is theirs to skip. *)
          if not tls_needed then begin
            let nm_result =
              run_cmd (Printf.sprintf "nm -u %s" (Filename.quote out_bin))
            in
            Emo_test_support.check_status "nm -u" nm_result;
            let nm_out, _, _ = nm_result in
            Alcotest.(check bool)
              "no SSL_ symbol undefined" false (contains nm_out "SSL_")
          end))
    c_goldens

(* T51.4: the c runtime's own TLS server and client in one binary —
   the loopback handshake parks both ends through one scheduler. The
   fixtures ride the sched suite's checked-in CA; the build skips
   where the machine has no TLS libraries, like the TLS goldens. *)
let c_tls_tests =
  [
    tc "a TLS loopback runs inside one c binary" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let dir = Filename.concat scratch "c-tls-loopback" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file
          (Filename.concat dir "package.emo")
          {|
package {
  name = "emo/scratch_c_tls"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
  }
}
|};
        let fixture = "../../test/emo_sched/fixtures/" in
        let entry = Filename.concat dir "main.emo" in
        write_file entry
          (Printf.sprintf
             {|import "net"

def echo_lines(conn TcpConn) Void {
  case conn.read_line() {
    (R.error, why) then {
      println("server read failed: ${why}")
      conn.close()
    }
    (R.ok, line)   then {
      conn.write("echo: " + line + "\n")
      echo_lines(conn)
    }
  }
}

def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then { echo_lines(conn) }
  }
}

const (R.ok, listener) = emo.net_listen_tls("127.0.0.1", 0, "%stls-server-cert.pem", "%stls-server-key.pem")
do serve(listener)
case emo.net_tls_connect("localhost", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("loopback\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }
    }
    conn.close()
    println("done")
  }
}
|}
             fixture fixture);
        let bin = Filename.concat dir "main-c-bin" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" ~cclibs entry bin);
        let ca = fixture ^ "tls-ca.pem" in
        check_run "c loopback"
          (run_cmd
             (Printf.sprintf "env SSL_CERT_FILE=%s %s" (Filename.quote ca)
                (Filename.quote bin)))
          "echo: loopback\ndone\n");
    (* The TLS gate's reachability walk must follow class and interface
       method bodies: a TLS call one method deep used to leave the flag
       false, so the binary linked without TLS and answered "not
       supported on this target" at run time. *)
    tc "a TLS call behind an interface method still links TLS on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let dir = Filename.concat scratch "c-tls-method-walk" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file
          (Filename.concat dir "package.emo")
          {|
package {
  name = "emo/scratch_c_tls_method"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
  }
}
|};
        let fixture = "../../test/emo_sched/fixtures/" in
        let entry = Filename.concat dir "main.emo" in
        write_file entry
          (Printf.sprintf
             {|import "net"

interface Dialer {
  def dial(port Int64) (R, TcpConn)
}

class TlsDialer {
  def init() {
  }

  def dial(port Int64) (R, TcpConn) {
    return net.tls_connect("localhost", port, 5.0)
  }
}

def echo_lines(conn TcpConn) Void {
  case conn.read_line() {
    (R.error, why) then {
      println("server read failed: ${why}")
      conn.close()
    }
    (R.ok, line)   then {
      conn.write("echo: " + line + "\n")
      echo_lines(conn)
    }
  }
}

def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then { echo_lines(conn) }
  }
}

def use(d Dialer, port Int64) (R, TcpConn) {
  return d.dial(port)
}

const (R.ok, listener) = emo.net_listen_tls("127.0.0.1", 0, "%stls-server-cert.pem", "%stls-server-key.pem")
do serve(listener)
case use(TlsDialer.new(), listener.port()) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("method\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }
    }
    conn.close()
    println("done")
  }
}
|}
             fixture fixture);
        let bin = Filename.concat dir "main-c-bin" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" ~cclibs entry bin);
        let ca = fixture ^ "tls-ca.pem" in
        check_run "c method walk"
          (run_cmd
             (Printf.sprintf "env SSL_CERT_FILE=%s %s" (Filename.quote ca)
                (Filename.quote bin)))
          "echo: method\ndone\n");
    (* Constructor calls name the emitter's `<Class>__new` wrapper; the
       walk must arrive at the IR's `<Class>__init` body behind it. *)
    tc "a TLS call inside a class init still links TLS on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let dir = Filename.concat scratch "c-tls-ctor-walk" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file
          (Filename.concat dir "package.emo")
          {|
package {
  name = "emo/scratch_c_tls_ctor"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
  }
}
|};
        let fixture = "../../test/emo_sched/fixtures/" in
        let entry = Filename.concat dir "main.emo" in
        write_file entry
          (Printf.sprintf
             {|import "net"

def echo_lines(conn TcpConn) Void {
  case conn.read_line() {
    (R.error, why) then {
      println("server read failed: ${why}")
      conn.close()
    }
    (R.ok, line)   then {
      conn.write("echo: " + line + "\n")
      echo_lines(conn)
    }
  }
}

def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then { echo_lines(conn) }
  }
}

class Dialer {
  def init(port Int64) {
    case net.tls_connect("localhost", port, 5.0) {
      (R.error, why) then { println("connect failed: ${why}") }
      (R.ok, conn)   then {
        conn.write("ctor\n")
        case conn.read_line() {
          (R.error, why) then { println("read failed: ${why}") }
          (R.ok, line)   then { println(line) }
        }
        conn.close()
        println("done")
      }
    }
  }
}

const (R.ok, listener) = emo.net_listen_tls("127.0.0.1", 0, "%stls-server-cert.pem", "%stls-server-key.pem")
do serve(listener)
Dialer.new(listener.port())
|}
             fixture fixture);
        let bin = Filename.concat dir "main-c-bin" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" ~cclibs entry bin);
        let ca = fixture ^ "tls-ca.pem" in
        check_run "c ctor walk"
          (run_cmd
             (Printf.sprintf "env SSL_CERT_FILE=%s %s" (Filename.quote ca)
                (Filename.quote bin)))
          "echo: ctor\ndone\n");
    tc "the verify-fail pin and the insecure roundtrip hold on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let dir = Filename.concat scratch "c-tls-pins" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file
          (Filename.concat dir "package.emo")
          {|
package {
  name = "emo/scratch_c_tls_pins"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
  }
}
|};
        let fixture = "../../test/emo_sched/fixtures/" in
        let entry = Filename.concat dir "main.emo" in
        (* One program, both pins: the verified connect to the
           self-signed listener fails closed (the interp suite's pin),
           and the insecure variant to the same listener round-trips. *)
        write_file entry
          (Printf.sprintf
             {|import "net"

def echo_lines(conn TcpConn) Void {
  case conn.read_line() {
    (R.error, why) then {
      println("server read failed: ${why}")
      conn.close()
    }
    (R.ok, line)   then {
      conn.write("echo: " + line + "\n")
      echo_lines(conn)
    }
  }
}

def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, _)  then { serve(listener) }
    (R.ok, conn)  then { echo_lines(conn) }
  }
}

const (R.ok, ca_listener) = emo.net_listen_tls("127.0.0.1", 0, "%stls-server-cert.pem", "%stls-server-key.pem")
const (R.ok, self_listener) = emo.net_listen_tls("127.0.0.1", 0, "%stls-cert.pem", "%stls-key.pem")
do serve(ca_listener)
do serve(self_listener)
case emo.net_tls_connect("127.0.0.1", self_listener.port(), 5.0) {
  (R.error, why) then { println("verify failed as expected") }
  (R.ok, conn)   then { println("handshook?!") }
}
case emo.net_tls_connect_insecure("127.0.0.1", self_listener.port(), 5.0) {
  (R.error, why) then { println("insecure failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("insecure\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }
    }
    conn.close()
  }
}
|}
             fixture fixture fixture fixture);
        let bin = Filename.concat dir "main-c-bin" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" ~cclibs entry bin);
        let ca = fixture ^ "tls-ca.pem" in
        check_run "c tls pins"
          (run_cmd
             (Printf.sprintf "env SSL_CERT_FILE=%s %s" (Filename.quote ca)
                (Filename.quote bin)))
          "verify failed as expected\necho: insecure\n");
    tc "the per-connection TLS policy holds on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let cclibs =
          match Lazy.force tls_cclibs with
          | Some libs -> libs
          | None -> Alcotest.skip ()
        in
        let dir = Filename.concat scratch "c-tls-policy" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file
          (Filename.concat dir "package.emo")
          {|
package {
  name = "emo/scratch_c_tls_policy"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "net" = "0.1.0"
  }
}
|};
        (* Mutual TLS, a private CA, and server_name pinning through the
           option objects: the client trusts the fixture CA, presents
           fixtures/tls-cert.pem as its own certificate, and verifies
           the certificate's DNS name while connecting to the IP. The
           server trusts that self-signed certificate as its client CA
           and requires one. *)
        let fixture = "../../test/emo_sched/fixtures/" in
        let entry = Filename.concat dir "main.emo" in
        write_file entry
          (Printf.sprintf
             {|import "net"

def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then {
      case conn.read_line() {
        (R.error, why) then { println("read failed: ${why}") }
        (R.ok, line)   then {
          conn.write("policy: " + line + "\n")
          conn.close()
        }
      }
    }
  }
}

const server_options = net.tls_server_options().with_client_ca("%stls-cert.pem").with_required_client_cert(true)
const (R.ok, listener) = net.listen_tls_with("127.0.0.1", 0, "%stls-server-cert.pem", "%stls-server-key.pem", server_options)
do serve(listener)
const client_options = net.tls_client_options().with_ca_file("%stls-ca.pem").with_client_certificate("%stls-cert.pem", "%stls-key.pem").with_server_name("localhost")
case net.tls_connect_with("127.0.0.1", listener.port(), 5.0, client_options) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("hello\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }
    }
    conn.close()
    println("done")
  }
}
|}
             fixture fixture fixture fixture fixture fixture);
        let bin = Filename.concat dir "main-c-bin" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" ~cclibs entry bin);
        check_run "c tls policy"
          (run_cmd (Filename.quote bin))
          "policy: hello\ndone\n");
  ]

(* T23.8: the c target's direct C ABI. A foreign def declares the C
   symbol and calls it — no wrapper generator. Strings cross with a
   NUL terminator; opaque handles ride pointer-sized Int64s behind a
   tiny library compiled into the scratch dir. Skips without cc. *)
let c_foreign_tests =
  [
    tc "the c target links foreign defs through the direct C ABI" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-ffi" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        (* A stale defs header would survive a broken build, so the
           assertion below starts from nothing. The build stands in
           [dir], so that is where its .emo-build lands. *)
        let defs_h = Filename.concat dir ".emo-build/emo_defs.h" in
        (try Sys.remove defs_h with Sys_error _ -> ());
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
foreign def sqrt(x Float64) Float64 = "sqrt"
foreign def llabs(x Int64) Int64 = "llabs"
foreign def getenv(name String) String = "getenv"
foreign def strspn(s String, accept String) Int64 = "strspn"
foreign def srand(seed Int64) Void = "srand"

def triple(x Int64) Int64 {
  return x * 3
}

println(sqrt(4.0))
println(llabs(0 - 42))
const probed = getenv("EMO_FFI_PROBE")
println(probed)
println(strspn(probed, "hello"))
srand(42)
println(triple(14))
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        (* the fixture reads this at run time; set it here so the case
           does not depend on an earlier case of the suite having set
           the process environment (sharded runs) *)
        Unix.putenv "EMO_FFI_PROBE" "hello ffi";
        let exit_code = build_entry ~target:"c" ~cclibs:[ "m" ] entry out_bin in
        check_build_result "build exit" 0 exit_code;
        (* The defs header declares the program's def and the foreign
           symbols — the contract an FFI shim compiles against. *)
        let lines =
          let ic = open_in_bin defs_h in
          let rec go acc =
            match input_line ic with
            | line -> go (line :: acc)
            | exception End_of_file ->
                close_in ic;
                List.rev acc
          in
          go []
        in
        (* `main.emo` in the package root is the module `main`, so the
           def it declares is spelled `main__triple` in the header. *)
        Alcotest.(check bool)
          "defs header has the def"
          (List.exists (String.equal "int64_t main__triple(int64_t x);") lines)
          true;
        Alcotest.(check bool)
          "defs header has the void foreign"
          (List.exists (String.equal "extern void srand(int64_t);") lines)
          true;
        let out, _, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" "2.0\n42\nhello ffi\n5\n42\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %d"
                 (match s with Unix.WEXITED n -> n | _ -> -1)));
    tc "the c target passes an opaque handle across the C ABI" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-ffi-handle" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        let c_src = Filename.concat dir "emo_handle.c" in
        let oc = open_out_bin c_src in
        output_string oc
          {|
/* A tiny C library for the opaque-handle FFI fixture: an externally
   owned counter behind a pointer, explicitly closed. */
#include <stdlib.h>
typedef struct { long long v; } emo_counter;
emo_counter *counter_new(long long start) {
  emo_counter *c = malloc(sizeof(emo_counter));
  if (c == NULL) return 0;
  c->v = start;
  return c;
}
long long counter_bump(emo_counter *c, long long by) {
  if (c == 0) return -1;
  c->v += by;
  return c->v;
}
long long counter_close(emo_counter *c) {
  if (c == 0) return -1;
  long long last = c->v;
  free(c);
  return last;
}
|};
        close_out oc;
        let lib_a = Filename.concat dir "libemo_handle.a" in
        let obj = Filename.concat dir "emo_handle.o" in
        let cc =
          Printf.sprintf "cc -O2 -std=c11 -Wall -c %s -o %s && ar rcs %s %s"
            (Filename.quote c_src) (Filename.quote obj) (Filename.quote lib_a)
            (Filename.quote obj)
        in
        if Sys.command cc <> 0 then
          Alcotest.fail "the handle library did not compile";
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
foreign def counter_new(start Int64) Int64 = "counter_new"
foreign def counter_bump(c Int64, by Int64) Int64 = "counter_bump"
foreign def counter_close(c Int64) Int64 = "counter_close"

const c = counter_new(40)
println(counter_bump(c, 2))
println(counter_close(c))
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        let exit_code =
          build_entry ~target:"c" ~cclibs:[ lib_a ] entry out_bin
        in
        check_build_result "build exit" 0 exit_code;
        let out, _, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" "42\n42\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %d"
                 (match s with Unix.WEXITED n -> n | _ -> -1)));
    tc "a non-c target still refuses Int64 foreign defs" (fun () ->
        let entry =
          scratch_entry "c-ffi-refuse"
            {|foreign def ident(x Int64) Int64 = "ident"
println(ident(1))
|}
        in
        let out_bin = Filename.concat (Filename.dirname entry) "native-bin" in
        let exit_code = build_entry ~target:"wasm" entry out_bin in
        check_build_result "refused" 65 exit_code);
  ]

(* The callback contract (CHECK.md, 2026-10-11): a foreign parameter
   whose type names a single-method interface crosses as the pair
   (trampoline, userdata). The C side stores both and invokes the
   callback later — two different objects prove the userdata carries
   the right receiver per call. Skips without cc. *)
let c_callback_tests =
  [
    tc "the c target dispatches an interface callback through userdata"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-callback" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        let c_src = Filename.concat dir "emo_greet.c" in
        let oc = open_out_bin c_src in
        output_string oc
          {|
/* The C side of the callback fixture: it stores the pair the Emo call
   passed and invokes the callback per round — the shape every
   C callback API (the user_data idiom) expects of a host. */
#include <stdio.h>
#include <stdint.h>
void emo_test_run_greet(const char *(*cb)(const char *name, int64_t n, void *userdata),
                        void *userdata, int64_t times) {
  for (int64_t i = 0; i < times; i = i + 1) {
    const char *s = cb("world", i, userdata);
    printf("greet: %s\n", s);
  }
}
|};
        close_out oc;
        let obj = Filename.concat dir "emo_greet.o" in
        let cc =
          Printf.sprintf "cc -O2 -std=c11 -Wall -c %s -o %s"
            (Filename.quote c_src) (Filename.quote obj)
        in
        if Sys.command cc <> 0 then
          Alcotest.fail "the callback shim did not compile";
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
interface Greeter {
  def greet(name String, n Int64) String
}

class Loud {
  def greet(name String, n Int64) String {
    return "LOUD " + name + " x" + n.to_string()
  }
}

class Polite {
  def greet(name String, n Int64) String {
    return "hi " + name
  }
}

foreign def run_greet(g Greeter, times Int64) Void = "emo_test_run_greet"

run_greet(Loud.new(), 2)
run_greet(Polite.new(), 1)
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        let exit_code = build_entry ~target:"c" ~cclibs:[ obj ] entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, err, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string)
          "output"
          "greet: LOUD world x0\ngreet: LOUD world x1\ngreet: hi world\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | _ -> "signal")
                 err));
  ]

(* The struct shapes (CHECK.md, 2026-10-11): a tuple or a carrier class
   crosses the C ABI as a struct by value, and a struct result returns
   as a tuple — the typedefs land in emo_defs.h, so the shim compiles
   against the real layouts, and cc owns the ABI classification. The
   fixture exercises all three directions: a tuple by value, a class
   in and a struct out, and a nested-tuple shape. Skips without cc. *)

(* The reclamation gate (CHECK.md, the T23.5 discipline): the runtime
   exposes its live-identity counter, and a loop that drops every
   object it makes must return the count to where it started —
   reclamation observed, not assumed. A second phase keeps one object
   reachable through a List and asserts it stays live. Skips without
   cc. *)
let c_recycle_tests =
  [
    tc "the c target reclaims dropped instances and keeps reachable ones"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-recycle" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
foreign def live() Int64 = "emo_identity_live_count"

class Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }
}

def churn(n Int64, acc Int64) Int64 {
  if n == 0 {
    return acc
  }
  const p = Point.new(x: n, y: n)
  return churn(n - 1, acc + p.x)
}

const keep = [Point.new(x: 7, y: 8)]

const base = live()
churn(10000, 0)
println(live() - base)
println(keep.length())
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, _, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" "0\n1\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | _ -> "signal")));
  ]

(* The flat-working-set gate (T49.4; the arena-scope spike's render
   ladder, checked in). A render-shaped loop — view() rebuilds the
   tree per event, style maps, append-built children, a layout walk —
   must leave the process where it found it: every dropped frame
   reclaims its bytes and its cells. Before step 49 both deltas rose
   per render (~1 MB and ~820 identities at 400 nodes); the gate pins
   them at exactly zero, two rungs, and so fails on any regression.
   Skips without cc. *)
let c_flat_working_set_tests =
  [
    tc "the render loop holds a flat working set" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-flat-set" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
foreign def live() Int64 = "emo_identity_live_count"
foreign def arena() Int64 = "emo_arena_bytes"

interface VNode {
  def kind() String
  def text() String
  def style() Map[String, Float64]
}

class VLeaf {
  def init(kind String, text String, style Map[String, Float64]) {
    self.kind = kind
    self.text = text
    self.style = style
  }

  def kind() String {
    return self.kind
  }

  def text() String {
    return self.text
  }

  def style() Map[String, Float64] {
    return self.style
  }
}

class VColumn {
  def init(style Map[String, Float64], children Array[VNode]) {
    self.style = style
    self.children = children
  }

  def kind() String {
    return "column"
  }

  def text() String {
    return ""
  }

  def style() Map[String, Float64] {
    return self.style
  }

  def children() Array[VNode] {
    return self.children
  }
}

def label(text String) VNode {
  return VLeaf.new(kind: "label", text: text,
    style: Map.new(("height", 24.0)))
}

def column(children Array[VNode]) VNode {
  return VColumn.new(style: Map.new(("gap", 4.0), ("padding", 8.0)),
    children: children)
}

def leaves(into Array[VNode], i Int64, per Int64) Array[VNode] {
  if i == per {
    return into
  }
  return leaves(into.append(label("row ${i}")), i + 1, per)
}

def panels(into Array[VNode], i Int64, count Int64, per Int64) Array[VNode] {
  if i == count {
    return into
  }
  return panels(into.append(column(leaves([], 0, per))), i + 1, count, per)
}

def view(nodes Int64) VNode {
  return column(panels([], 0, nodes / 20, 20))
}

class Draw {
  def init(kind String, text String, y Float64) {
    self.kind = kind
    self.text = text
    self.y = y
  }
}

class Laid {
  def init(cmds Array[Draw], cursor Float64) {
    self.cmds = cmds
    self.cursor = cursor
  }
}

def style_num(style Map[String, Float64], key String, fallback Float64) Float64 {
  if style.has(key) {
    return style.get(key)
  }
  return fallback
}

def layout_step(kids Array[VNode], i Int64, cmds Array[Draw],
                cursor Float64, gap Float64) Laid {
  if i == kids.length() {
    return Laid.new(cmds: cmds, cursor: cursor)
  }
  const r = layout_node(kids[i], cmds, cursor, gap)
  return layout_step(kids, i + 1, r.cmds, r.cursor + gap, gap)
}

def layout_node(node VNode, cmds Array[Draw], y Float64, gap Float64) Laid {
  const style = node.style()
  const pad = style_num(style, "padding", 0.0)
  if node.is(VColumn) {
    const kids = node.children()
    return layout_step(kids, 0, cmds, y + pad, style_num(style, "gap", gap))
  }
  const h = style_num(style, "height", 24.0)
  return Laid.new(
    cmds: cmds.append(Draw.new(kind: node.kind(), text: node.text(), y: y)),
    cursor: y + h)
}

def paint(root VNode, width Float64) Float64 {
  const r = layout_node(root, [], 0.0, 12.0)
  return r.cursor + width * 0.0
}

def on_event(nodes Int64, tag Int64, count Int64) Int64 {
  const cursor = paint(view(nodes), 480.0)
  if cursor < 0.0 {
    return count - 1
  }
  return count + 1
}

// One rung of the ladder: sample, render, print the two deltas. Both
// are zero — the dropped frame reclaims every byte and every cell.
def rung(nodes Int64, renders Int64) Int64 {
  const b0 = arena()
  const l0 = live()
  var count = 0
  for var i = 0; i < renders; i = i + 1 {
    count = on_event(nodes, 1, count)
  }
  println(arena() - b0)
  println(live() - l0)
  return count
}

const c1 = rung(40, 40)
const c2 = rung(80, 40)
if c1 == c2 {
  println("model stable")
}
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        let exit_code = build_entry ~target:"c" entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, _, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" "0\n0\n0\n0\nmodel stable\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | _ -> "signal")));
  ]

let c_shape_tests =
  [
    tc "the c target marshals struct shapes by value both ways" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "c-shape" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        let c_src = Filename.concat dir "emo_shape.c" in
        let oc = open_out_bin c_src in
        output_string oc
          {|
/* The C side of the shape fixture: the struct definitions mirror what
   emo_defs.h declares (a real shim includes the header instead). */
#include <math.h>
#include <stdint.h>
typedef struct { double __f0, __f1; } emo_shape1;
typedef struct { double x, y; } emo_shape2;
typedef struct { emo_shape2 __f0; double __f1; } emo_shape3;
double emo_test_dist(emo_shape1 p) {
  return sqrt((p.__f0 * p.__f0) + (p.__f1 * p.__f1));
}
typedef struct { double lo, hi; } emo_test_range;
emo_test_range emo_test_summarize(emo_shape2 p) {
  emo_test_range r = { p.x < p.y ? p.x : p.y, p.x < p.y ? p.y : p.x };
  return r;
}
emo_shape2 emo_test_stretch(emo_shape3 s) {
  emo_shape2 r = { s.__f0.x * s.__f1, s.__f0.y * s.__f1 };
  return r;
}
|};
        close_out oc;
        let obj = Filename.concat dir "emo_shape.o" in
        let cc =
          Printf.sprintf "cc -O2 -std=c11 -Wall -c %s -o %s"
            (Filename.quote c_src) (Filename.quote obj)
        in
        if Sys.command cc <> 0 then
          Alcotest.fail "the shape shim did not compile";
        let entry = Filename.concat dir "main.emo" in
        let oc = open_out_bin entry in
        output_string oc
          {|
class Point {
  def init(x Float64, y Float64) {
    self.x = x
    self.y = y
  }
}

foreign def dist(p (Float64, Float64)) Float64 = "emo_test_dist"
foreign def summarize(p Point) (Float64, Float64) = "emo_test_summarize"
foreign def stretch(r ((Float64, Float64), Float64)) (Float64, Float64) = "emo_test_stretch"

println(dist((3.0, 4.0)))
println(summarize(Point.new(x: 1.5, y: 2.5)))
println(stretch(((1.0, 2.0), 3.0)))
|};
        close_out oc;
        let out_bin = Filename.concat dir "main-c-bin" in
        let exit_code = build_entry ~target:"c" ~cclibs:[ obj ] entry out_bin in
        check_build_result "build exit" 0 exit_code;
        let out, err, proc_status = run_cmd (Filename.quote out_bin) in
        Alcotest.(check string) "output" "5.0\n(1.5, 2.5)\n(3.0, 6.0)\n" out;
        match proc_status with
        | Unix.WEXITED 0 -> ()
        | s ->
            Alcotest.fail
              (Printf.sprintf "exited %s: %s"
                 (match s with
                 | Unix.WEXITED n -> string_of_int n
                 | _ -> "signal")
                 err));
  ]

(* ---- publish: the upload is dogfooded through the stdlib http client ----

   A captive HTTP server on loopback (a raw socket in a helper thread)
   records exactly what the embedded uploader sends and answers with a
   canned response. *)

let find_sub hay needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then None
    else if String.equal (String.sub hay i n) needle then Some i
    else go (i + 1)
  in
  go 0

(* Reads one HTTP/1.1 request: the head up to the blank line, then the
   Content-Length body — the client's exact bytes, captured raw. *)
let read_request conn =
  let buf = Buffer.create 512 in
  let chunk = Bytes.create 4096 in
  let complete text =
    match find_sub text "\r\n\r\n" with
    | None -> false
    | Some header_end -> (
        match find_sub text "Content-Length: " with
        | None -> true
        | Some rel_start -> (
            let start = rel_start + String.length "Content-Length: " in
            let rest = String.sub text start (String.length text - start) in
            match find_sub rest "\r\n" with
            | None -> false
            | Some rel ->
                let len = int_of_string (String.sub rest 0 rel) in
                String.length text >= header_end + 4 + len))
  in
  let rec loop () =
    let text = Buffer.contents buf in
    if complete text then text
    else
      match Unix.select [ conn ] [] [] 10.0 with
      | [], _, _ -> failwith "captive server: timed out reading the request"
      | _ -> (
          match Unix.read conn chunk 0 (Bytes.length chunk) with
          | 0 -> text
          | n ->
              Buffer.add_subbytes buf chunk 0 n;
              loop ())
  in
  loop ()

(* Runs [f port] against a one-shot server that captures the request and
   replies with [status]/[body]; returns the raw captured request. *)
let with_captive_server ~status ~body f =
  let srv = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt srv Unix.SO_REUSEADDR true;
  Unix.bind srv (Unix.ADDR_INET (Unix.inet_addr_of_string "127.0.0.1", 0));
  Unix.listen srv 1;
  let port =
    match Unix.getsockname srv with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> assert false
  in
  let captured = ref "" in
  let serve () =
    (* A select in a multithreaded process can transiently fail on
       Linux (EAGAIN and friends); retry a bounded number of times
       rather than kill the server thread. *)
    let rec await tries =
      match Unix.select [ srv ] [] [] 10.0 with
      | [], _, _ -> () (* the client never connected; the test failed earlier *)
      | exception Unix.Unix_error _ when tries > 0 -> await (tries - 1)
      | _ ->
          let conn, _ = Unix.accept srv in
          captured := read_request conn;
          let head =
            Printf.sprintf "HTTP/1.1 %d X\r\nContent-Length: %d\r\n\r\n" status
              (String.length body)
          in
          let bytes = Bytes.of_string (head ^ body) in
          ignore (Unix.write conn bytes 0 (Bytes.length bytes));
          Unix.close conn
    in
    await 5
  in
  let th = Thread.create serve () in
  Fun.protect
    ~finally:(fun () ->
      Thread.join th;
      Unix.close srv)
    (fun () -> f port);
  !captured

let publish_tests =
  [
    tc "the upload posts the raw archive through the stdlib http client"
      (fun () ->
        let archive = "\x1f\x8b\x08\x00emo \x00\xff binary" in
        let body = {|{"version":"0.1.0"}|} in
        let captured =
          with_captive_server ~status:201 ~body (fun port ->
              match
                Emo_cli.upload
                  ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                  ~token:"emo_test_token" ~archive
              with
              | Error m -> Alcotest.fail m
              | Ok (status, response_body) ->
                  Alcotest.(check int) "status" 201 status;
                  Alcotest.(check string) "body" body response_body)
        in
        Alcotest.(check bool)
          "posts to the publish endpoint" true
          (contains captured "POST /api/v1/packages HTTP/1.1\r\n");
        Alcotest.(check bool)
          "bearer token" true
          (contains captured "Authorization: Bearer emo_test_token");
        Alcotest.(check bool)
          "octet stream" true
          (contains captured "Content-Type: application/octet-stream");
        (* the gzip body arrives byte-for-byte, NULs and all *)
        match find_sub captured "\r\n\r\n" with
        | None -> Alcotest.fail "no header terminator"
        | Some i ->
            Alcotest.(check string)
              "binary body intact" archive
              (String.sub captured (i + 4) (String.length captured - i - 4)));
    tc "a refused connection is an upload error" (fun () ->
        match
          Emo_cli.upload ~registry:"http://127.0.0.1:1" ~token:"emo_test_token"
            ~archive:"x"
        with
        | Ok _ -> Alcotest.fail "expected a transport error"
        | Error m ->
            Alcotest.(check bool)
              "the failure is named" true
              (String.length m > 0));
    tc "an error response keeps its status and body" (fun () ->
        let body =
          {|{"error":{"code":"version_exists","message":"acme/hello 0.1.0 already published"}}|}
        in
        ignore
          (with_captive_server ~status:409 ~body (fun port ->
               match
                 Emo_cli.upload
                   ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                   ~token:"emo_test_token" ~archive:"x"
               with
               | Error m -> Alcotest.fail m
               | Ok (status, response_body) ->
                   Alcotest.(check int) "status" 409 status;
                   Alcotest.(check string) "body" body response_body;
                   Alcotest.(check (option string))
                     "error code" (Some "version_exists")
                     (Emo_cli.json_string_field "code" response_body))));
    tc "publish reads the endpoint from the manifest's registry field"
      (fun () ->
        let dir = Filename.concat scratch "publish-manifest-registry" in
        let old_registry = Sys.getenv_opt "EMO_REGISTRY" in
        let old_token = Sys.getenv_opt "EMO_TOKEN" in
        let set var = function
          | Some v -> Unix.putenv var v
          | None -> Unix.putenv var ""
        in
        set "EMO_REGISTRY" None;
        set "EMO_TOKEN" (Some "emo_manifest_token");
        let captured =
          with_captive_server ~status:201 ~body:"{}" (fun port ->
              write_file
                (Filename.concat dir "package.emo")
                (Printf.sprintf
                   {|package {
  name = "acme/probe"
  version = "0.1.0"
  targets = ["c"]
  registry = "http://127.0.0.1:%d"

  deps {}
}
|}
                   port);
              write_file
                (Filename.concat dir "probe.emo")
                "def one() Int64 {\n  return 1\n}\n";
              in_dir dir (fun () ->
                  Alcotest.(check int)
                    "publish exits 0" 0
                    (Emo_cli.publish ~registry_opt:None ~token_opt:None
                       ~dry_run:false)))
        in
        set "EMO_REGISTRY" old_registry;
        set "EMO_TOKEN" old_token;
        Alcotest.(check bool)
          "posts to the manifest's endpoint" true
          (contains captured "POST /api/v1/packages HTTP/1.1\r\n");
        Alcotest.(check bool)
          "the env token rides along" true
          (contains captured "Authorization: Bearer emo_manifest_token"));
  ]

(* ---- login: the account exchange behind `emo emoji login` ----

   The same captive-server trick as publish, extended to a sequence: each
   incoming connection is answered with the next canned response, because
   the stdlib http client opens one connection per request. *)

let with_captive_server_seq ~(responses : (int * string) list) (f : int -> unit)
    : string list =
  let srv = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt srv Unix.SO_REUSEADDR true;
  Unix.bind srv (Unix.ADDR_INET (Unix.inet_addr_of_string "127.0.0.1", 0));
  Unix.listen srv 1;
  let port =
    match Unix.getsockname srv with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> assert false
  in
  let captured = ref [] in
  let serve () =
    List.iter
      (fun (status, body) ->
        match Unix.select [ srv ] [] [] 10.0 with
        | [], _, _ -> () (* the client never connected *)
        | _ ->
            let conn, _ = Unix.accept srv in
            captured := read_request conn :: !captured;
            let head =
              Printf.sprintf "HTTP/1.1 %d X\r\nContent-Length: %d\r\n\r\n"
                status (String.length body)
            in
            let bytes = Bytes.of_string (head ^ body) in
            ignore (Unix.write conn bytes 0 (Bytes.length bytes));
            Unix.close conn)
      responses
  in
  let th = Thread.create serve () in
  Fun.protect
    ~finally:(fun () ->
      Thread.join th;
      Unix.close srv)
    (fun () -> f port);
  List.rev !captured

(* A scratch filename unique to this run, so repeated test runs never
   collide and nothing ever needs deleting. *)
let unique (name : string) : string =
  Printf.sprintf "%s-%d-%d" name (Unix.getpid ())
    (int_of_float (Unix.gettimeofday () *. 1e6) land 0xFFFFFF)

let login_body = {|{"username":"alice","email":"alice@example.com"}|}

let token_body =
  {|{"id":7,"name":"emo CLI","scopes":["push","yank","read"],"expires_at":"2026-10-19T00:00:00Z","last_used_at":null,"created_at":"2026-10-09T00:00:00Z","token":"emo_secret_token"}|}

let token_body_no_expiry =
  {|{"id":8,"name":"emo CLI","scopes":["push","yank","read"],"expires_at":null,"last_used_at":null,"created_at":"2026-10-09T00:00:00Z","token":"emo_eternal_token"}|}

let unauthorized_body =
  {|{"error":{"code":"unauthorized","message":"invalid email or password"}}|}

let login_tests =
  [
    tc "base64 pads per RFC 4648" (fun () ->
        List.iter
          (fun (plain, encoded) ->
            Alcotest.(check string)
              (Printf.sprintf "%S" plain)
              encoded (Emo_cli.base64 plain))
          [
            ("", "");
            ("f", "Zg==");
            ("fo", "Zm8=");
            ("foo", "Zm9v");
            ("foob", "Zm9vYg==");
            ("fooba", "Zm9vYmE=");
            ("foobar", "Zm9vYmFy");
          ]);
    tc "the exchange posts JSON, then basic auth for the token" (fun () ->
        let captured =
          with_captive_server_seq
            ~responses:[ (200, login_body); (201, token_body) ]
            (fun port ->
              match
                Emo_cli.login
                  ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                  ~email:"alice@example.com" ~password:"pass word"
                  ~token_name:"emo CLI" ~expires_in_days:30
              with
              | Error m -> Alcotest.fail m
              | Ok (s1, b1, s2, b2) ->
                  Alcotest.(check int) "login status" 200 s1;
                  Alcotest.(check string) "login body" login_body b1;
                  Alcotest.(check int) "token status" 201 s2;
                  Alcotest.(check string) "token body" token_body b2)
        in
        (match captured with
        | [ login_req; token_req ] ->
            Alcotest.(check bool)
              "posts to the login endpoint" true
              (contains login_req "POST /api/v1/login HTTP/1.1\r\n");
            Alcotest.(check bool)
              "the login body is JSON" true
              (contains login_req "Content-Type: application/json");
            Alcotest.(check bool)
              "the login body carries the credentials" true
              (contains login_req
                 {|{"email":"alice@example.com","password":"pass word"}|});
            Alcotest.(check bool)
              "the token step posts to the tokens endpoint" true
              (contains token_req "POST /api/v1/tokens HTTP/1.1\r\n");
            Alcotest.(check bool)
              "the token step authenticates with basic auth" true
              (contains token_req
                 (Printf.sprintf "Authorization: Basic %s"
                    (Emo_cli.base64 "alice@example.com:pass word")));
            Alcotest.(check bool)
              "the token request names the scopes" true
              (contains token_req {|"scopes":["push","yank","read"]|});
            Alcotest.(check bool)
              "the token request carries the ledger name" true
              (contains token_req {|"name":"emo CLI"|});
            Alcotest.(check bool)
              "the token request carries the expiry" true
              (contains token_req {|"expires_in_days":30|})
        | _ ->
            Alcotest.fail
              (Printf.sprintf "got %d requests" (List.length captured)));
        ());
    tc "a quote in the password is escaped in the JSON body" (fun () ->
        let captured =
          with_captive_server_seq
            ~responses:[ (200, login_body); (201, token_body) ]
            (fun port ->
              ignore
                (Emo_cli.login
                   ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                   ~email:"alice@example.com" ~password:{|pa"ss\wrd|}
                   ~token_name:"emo CLI" ~expires_in_days:0))
        in
        (match captured with
        | [ login_req; _ ] ->
            Alcotest.(check bool)
              "the body stays one JSON string" true
              (contains login_req {|"password":"pa\"ss\\wrd"|})
        | _ -> Alcotest.fail "expected two captured requests");
        ());
    tc "a failed login stops before the token step" (fun () ->
        let captured =
          with_captive_server_seq
            ~responses:[ (401, unauthorized_body) ]
            (fun port ->
              match
                Emo_cli.login
                  ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                  ~email:"alice@example.com" ~password:"wrong"
                  ~token_name:"emo CLI" ~expires_in_days:0
              with
              | Error m -> Alcotest.fail m
              | Ok (s1, b1, s2, b2) ->
                  Alcotest.(check int) "login status" 401 s1;
                  Alcotest.(check string) "login body" unauthorized_body b1;
                  Alcotest.(check int) "token step skipped" 0 s2;
                  Alcotest.(check string) "no token body" "" b2)
        in
        Alcotest.(check int) "one request only" 1 (List.length captured));
    tc "a refused connection is a transport error" (fun () ->
        match
          Emo_cli.login ~registry:"http://127.0.0.1:1" ~email:"a@b.c"
            ~password:"x" ~token_name:"emo CLI" ~expires_in_days:0
        with
        | Ok _ -> Alcotest.fail "expected a transport error"
        | Error m ->
            Alcotest.(check bool)
              "the failure is named" true
              (String.length m > 0));
    tc "apply_login stores the token for its own registry" (fun () ->
        let file = Filename.concat scratch (unique "credentials") in
        let registry_ref = ref "" in
        let outcome = ref (Emo_cli.Rejected "not run") in
        ignore
          (with_captive_server_seq
             ~responses:[ (200, login_body); (201, token_body) ]
             (fun port ->
               (* a trailing slash on purpose: storage normalizes it *)
               let registry = Printf.sprintf "http://127.0.0.1:%d/" port in
               registry_ref := registry;
               outcome :=
                 Emo_cli.apply_login ~file ~registry ~email:"alice@example.com"
                   ~password:"pass word" ~expires_in_days:30;
               ()));
        (match !outcome with
        | Logged_in (username, token, expires_at) ->
            Alcotest.(check string) "username" "alice" username;
            Alcotest.(check string) "token" "emo_secret_token" token;
            Alcotest.(check string) "expiry" "2026-10-19T00:00:00Z" expires_at
        | _ -> Alcotest.fail "expected a successful login");
        Alcotest.(check bool) "the file exists" true (Sys.file_exists file);
        Alcotest.(check int)
          "the file is 0600" 0o600 (Unix.stat file).Unix.st_perm;
        match Emo_project.load_credentials ~file with
        | Error e -> Alcotest.fail e
        | Ok
            [
              {
                Emo_project.c_registry;
                Emo_project.c_token;
                Emo_project.c_username;
                Emo_project.c_expires_at;
              };
            ] ->
            Alcotest.(check string)
              "the stored registry keeps no trailing slash" c_registry
              (Emo_project.registry_base !registry_ref);
            Alcotest.(check string)
              "the stored token" "emo_secret_token" c_token;
            Alcotest.(check string) "the stored username" "alice" c_username;
            Alcotest.(check string)
              "the stored expiry" "2026-10-19T00:00:00Z" c_expires_at
        | Ok _ -> Alcotest.fail "expected exactly one stored entry");
    tc "apply_login records a never-expiring token as empty" (fun () ->
        let file = Filename.concat scratch (unique "credentials-noexpiry") in
        let outcome = ref (Emo_cli.Rejected "not run") in
        ignore
          (with_captive_server_seq
             ~responses:[ (200, login_body); (201, token_body_no_expiry) ]
             (fun port ->
               outcome :=
                 Emo_cli.apply_login ~file
                   ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                   ~email:"alice@example.com" ~password:"pass word"
                   ~expires_in_days:0;
               ()));
        (match !outcome with
        | Logged_in (_, token, expires_at) ->
            Alcotest.(check string) "token" "emo_eternal_token" token;
            Alcotest.(check string) "no expiry" "" expires_at
        | _ -> Alcotest.fail "expected a successful login");
        match Emo_project.load_credentials ~file with
        | Error e -> Alcotest.fail e
        | Ok [ { Emo_project.c_expires_at; _ } ] ->
            Alcotest.(check string)
              "the stored expiry stays empty" "" c_expires_at
        | Ok _ -> Alcotest.fail "expected exactly one stored entry");
    tc "apply_login surfaces a refusal" (fun () ->
        let file = Filename.concat scratch (unique "credentials-refused") in
        let outcome = ref (Emo_cli.Logged_in ("", "", "")) in
        ignore
          (with_captive_server_seq
             ~responses:[ (401, unauthorized_body) ]
             (fun port ->
               outcome :=
                 Emo_cli.apply_login ~file
                   ~registry:(Printf.sprintf "http://127.0.0.1:%d" port)
                   ~email:"alice@example.com" ~password:"wrong"
                   ~expires_in_days:0;
               ()));
        match !outcome with
        | Rejected m ->
            Alcotest.(check bool)
              "the refusal names the cause" true
              (contains m "invalid email or password");
            Alcotest.(check bool)
              "nothing was stored" true
              (not (Sys.file_exists file))
        | _ -> Alcotest.fail "expected a refusal");
    tc "the credentials parser is strict" (fun () ->
        match
          Emo_project.parse_credentials
            {|
registry = "http://a.example"
# a comment line
token = "emo_one"
username = "alice"
|}
        with
        | Error e -> Alcotest.fail e
        | Ok entries -> (
            (match entries with
            | [
             {
               Emo_project.c_registry;
               Emo_project.c_token;
               Emo_project.c_username;
             };
            ] ->
                Alcotest.(check string) "registry" "http://a.example" c_registry;
                Alcotest.(check string) "token" "emo_one" c_token;
                Alcotest.(check string) "username" "alice" c_username
            | _ -> Alcotest.fail "expected exactly one entry");
            match
              Emo_project.parse_credentials
                {|
registry = "http://a.example"
surprise = "x"
|}
            with
            | Ok _ -> Alcotest.fail "expected an unknown-key error"
            | Error e -> (
                Alcotest.(check bool)
                  "names the unknown key" true (contains e "surprise");
                match
                  Emo_project.parse_credentials
                    {|
registry = "http://a.example"
token = "emo_one"
|}
                with
                | Ok _ -> Alcotest.fail "expected a missing-username error"
                | Error e ->
                    Alcotest.(check bool)
                      "names the incomplete block" true (contains e "username"))
            ));
    tc "a file without a trailing newline parses completely" (fun () ->
        match
          Emo_project.parse_credentials
            {|registry = "http://n.example"
token = "emo_n"
username = "u"|}
        with
        | Error e -> Alcotest.fail e
        | Ok entries -> (
            match entries with
            | [
             {
               Emo_project.c_registry;
               Emo_project.c_token;
               Emo_project.c_username;
             };
            ] ->
                Alcotest.(check string) "registry" "http://n.example" c_registry;
                Alcotest.(check string) "token" "emo_n" c_token;
                Alcotest.(check string) "username" "u" c_username
            | _ -> Alcotest.fail "expected exactly one entry"));
    tc "store replaces a registry's block in place" (fun () ->
        let file = Filename.concat scratch (unique "credentials-order") in
        let store r t u x =
          match
            Emo_project.store_credentials ~file ~registry:r ~token:t ~username:u
              ~expires_at:x
          with
          | Error e -> Alcotest.fail e
          | Ok () -> ()
        in
        store "http://a.example" "emo_a" "alice" "2026-10-19T00:00:00Z";
        store "http://b.example" "emo_b" "bob" "";
        store "http://a.example" "emo_a2" "alice2" "";
        match Emo_project.load_credentials ~file with
        | Error e -> Alcotest.fail e
        | Ok entries -> (
            Alcotest.(check int) "two blocks" 2 (List.length entries);
            match entries with
            | [ first; second ] ->
                Alcotest.(check string)
                  "first registry" "http://a.example"
                  first.Emo_project.c_registry;
                Alcotest.(check string)
                  "first token" "emo_a2" first.Emo_project.c_token;
                Alcotest.(check string)
                  "first expiry replaced" "" first.Emo_project.c_expires_at;
                Alcotest.(check string)
                  "second registry" "http://b.example"
                  second.Emo_project.c_registry;
                Alcotest.(check string)
                  "second token" "emo_b" second.Emo_project.c_token
            | _ -> Alcotest.fail "expected two entries"));
    tc "publish resolves flags, then env, then the manifest, then logins"
      (fun () ->
        let stored =
          [
            {
              Emo_project.c_registry = "http://a.example";
              Emo_project.c_token = "emo_a";
              Emo_project.c_username = "alice";
              Emo_project.c_expires_at = "2026-10-19T00:00:00Z";
            };
            {
              Emo_project.c_registry = "http://b.example/";
              Emo_project.c_token = "emo_b";
              Emo_project.c_username = "bob";
              Emo_project.c_expires_at = "";
            };
          ]
        in
        let resolve ~registry_opt ~env_registry ~manifest_registry ~token_opt
            ~env_token =
          Emo_cli.resolve_publish_auth ~registry_opt ~env_registry
            ~manifest_registry ~token_opt ~env_token ~stored
        in
        (match
           resolve ~registry_opt:(Some "http://f.example")
             ~env_registry:(Some "http://e.example")
             ~manifest_registry:(Some "http://a.example")
             ~token_opt:(Some "emo_f") ~env_token:(Some "emo_e")
         with
        | Ok got ->
            Alcotest.(check (pair string string))
              "flags win"
              ("http://f.example", "emo_f")
              got
        | Error e -> Alcotest.fail e);
        (match
           resolve ~registry_opt:None ~env_registry:(Some "http://b.example")
             ~manifest_registry:(Some "http://a.example") ~token_opt:None
             ~env_token:None
         with
        | Ok got ->
            Alcotest.(check (pair string string))
              "the env registry outranks the manifest and picks its own token"
              ("http://b.example", "emo_b")
              got
        | Error e -> Alcotest.fail e);
        (match
           resolve ~registry_opt:None ~env_registry:None
             ~manifest_registry:(Some "http://a.example") ~token_opt:None
             ~env_token:None
         with
        | Ok got ->
            Alcotest.(check (pair string string))
              "the manifest's registry outranks the most recent login and \
               picks its own token"
              ("http://a.example", "emo_a")
              got
        | Error e -> Alcotest.fail e);
        (match
           resolve ~registry_opt:None ~env_registry:None
             ~manifest_registry:(Some "http://c.example") ~token_opt:None
             ~env_token:None
         with
        | Ok _ -> Alcotest.fail "expected a missing-token error"
        | Error e ->
            Alcotest.(check bool)
              "a manifest registry with no stored token refuses" true
              (contains e "no API token"));
        (match
           resolve ~registry_opt:None ~env_registry:None ~manifest_registry:None
             ~token_opt:None ~env_token:None
         with
        | Ok got ->
            Alcotest.(check (pair string string))
              "with nothing set, the most recent login answers"
              ("http://b.example/", "emo_b")
              got
        | Error e -> Alcotest.fail e);
        (match
           resolve ~registry_opt:None ~env_registry:(Some "http://c.example")
             ~manifest_registry:None ~token_opt:None ~env_token:None
         with
        | Ok _ -> Alcotest.fail "expected a missing-token error"
        | Error e ->
            Alcotest.(check bool)
              "a registry with no stored token refuses" true
              (contains e "no API token"));
        match
          Emo_cli.resolve_publish_auth ~registry_opt:None ~env_registry:None
            ~manifest_registry:None ~token_opt:None ~env_token:None ~stored:[]
        with
        | Ok _ -> Alcotest.fail "expected a no-registry error"
        | Error e ->
            Alcotest.(check bool)
              "nothing configured names the registry" true
              (contains e "no registry"));
    tc "login resolves the flag, then the env, then the manifest" (fun () ->
        let dir = Filename.concat scratch "login-registry-resolution" in
        let old_registry = Sys.getenv_opt "EMO_REGISTRY" in
        let restore = function
          | Some v -> Unix.putenv "EMO_REGISTRY" v
          | None -> Unix.putenv "EMO_REGISTRY" ""
        in
        Unix.putenv "EMO_REGISTRY" "";
        Fun.protect
          ~finally:(fun () -> restore old_registry)
          (fun () ->
            (* No manifest here: nothing configured is an error. *)
            write_file (Filename.concat dir "placeholder.emo") "const x = 1\n";
            in_dir dir (fun () ->
                match Emo_cli.resolve_login_registry ~registry_opt:None with
                | Ok None -> ()
                | Ok (Some _) -> Alcotest.fail "expected no registry"
                | Error e -> Alcotest.fail e);
            write_file
              (Filename.concat dir "package.emo")
              {|package {
  name = "acme/hello"
  version = "0.1.0"
  targets = ["c"]
  registry = "http://manifest.example"

  deps {}
}
|};
            in_dir dir (fun () ->
                (match
                   Emo_cli.resolve_login_registry
                     ~registry_opt:(Some "http://flag.example")
                 with
                | Ok (Some r) ->
                    Alcotest.(check string)
                      "the flag wins" "http://flag.example" r
                | _ -> Alcotest.fail "expected the flag's registry");
                Unix.putenv "EMO_REGISTRY" "http://env.example";
                (match Emo_cli.resolve_login_registry ~registry_opt:None with
                | Ok (Some r) ->
                    Alcotest.(check string)
                      "the env outranks the manifest" "http://env.example" r
                | _ -> Alcotest.fail "expected the env's registry");
                Unix.putenv "EMO_REGISTRY" "";
                (match Emo_cli.resolve_login_registry ~registry_opt:None with
                | Ok (Some r) ->
                    Alcotest.(check string)
                      "the manifest answers last" "http://manifest.example" r
                | _ -> Alcotest.fail "expected the manifest's registry");
                (* A damaged manifest is an error, not a silent skip —
                   asserted while EMO_REGISTRY is still unset, or the
                   environment would answer before the file is read. *)
                write_file
                  (Filename.concat dir "package.emo")
                  {|package { name = "acme/hello"|};
                match Emo_cli.resolve_login_registry ~registry_opt:None with
                | Ok _ -> Alcotest.fail "expected a manifest error"
                | Error e ->
                    Alcotest.(check bool)
                      "the manifest error is named" true
                      (String.length e > 0))));
  ]

(* ---- The riscv64 goldens (T19.1): the freestanding ELF boots under
   QEMU and the payload's output matches the interpreter byte for byte.
   Two transport facts belong to the harness, not the target: OpenSBI
   (QEMU's default BIOS) prints its banner on the same serial stream —
   the payload starts after the banner's last Boot HART line — and the
   SBI console renders every newline as CRLF. Skips when QEMU or the
   cross binutils are absent; the binutils answer is the build's own
   probe, so the two cannot disagree on which prefix is installed. ---- *)

let riscv64_available =
  lazy
    (Sys.command "qemu-system-riscv64 --version >/dev/null 2>&1" = 0
    && Emo_cli.riscv_binutils_prefix () <> None)

(* The payload's serial output: everything after OpenSBI's banner, with
   the console's CRLF rendered back to LF. Without a banner (a bare-metal
   boot) the stream is the payload's already. *)
let riscv64_payload (serial : string) : string =
  let strip_cr s =
    let n = String.length s in
    if n > 0 && s.[n - 1] = '\r' then String.sub s 0 (n - 1) else s
  in
  let lines = Array.of_list (String.split_on_char '\n' serial) in
  let n = Array.length lines in
  let rec last_banner i found =
    if i >= n then found
    else
      last_banner (i + 1)
        (if String.starts_with ~prefix:"Boot HART " lines.(i) then Some i
         else found)
  in
  let from = match last_banner 0 None with Some i -> i + 1 | None -> 0 in
  let out = Buffer.create 1024 in
  for j = from to n - 1 do
    Buffer.add_string out (strip_cr lines.(j));
    if j < n - 1 then Buffer.add_char out '\n'
  done;
  Buffer.contents out

let riscv64_examples_tests =
  List.map
    (fun name ->
      tc (Printf.sprintf "%s compiles to riscv64 and boots under QEMU" name)
        (fun () ->
          if not (Lazy.force riscv64_available) then Alcotest.skip ();
          let dir = Filename.concat examples_dir name in
          let expected = read_file (Filename.concat dir "expected.txt") in
          let out_elf = Filename.concat scratch (name ^ "-riscv64.elf") in
          Emo_test_support.check_build ~label:(name ^ " riscv64 build")
            (fun () ->
              in_example name (fun () ->
                  Emo_cli.build_file ~entry:"main.emo" ~output:out_elf
                    ~cclibs:[] ~native:Emo_project.no_native_inputs
                    ~target:"riscv64" ~profile:"kernel" ~wasi:false));
          let cmd =
            Printf.sprintf
              "qemu-system-riscv64 -machine virt -nographic -kernel %s"
              (Filename.quote out_elf)
          in
          let serial, err, proc_status = run_cmd cmd in
          Emo_test_support.check_run name
            (riscv64_payload serial, err, proc_status)
            expected))
    [
      "hello_world";
      "fib";
      "objects";
      "language_tour";
      "loops";
      "error_matching";
      "floats";
      "atomic_cell";
      "peek_poke";
      "typed_calls";
      "typed_sigs";
      "typed_methods";
      "bytes";
      "array_builder";
      "array_methods";
      "native_image";
      "processes";
      "arena_gone";
      "mailbox_probe";
      "outlives";
      "survivors";
      "wide_literal";
      "glyph_lookup";
      "def_values";
      (* M24: the Map-free macro pilots — expansion rides before codegen,
         so the generated wrappers lower like hand-written ones;
         memoize_macro_demo waits on Map for riscv64 (the refusal is live) *)
      "trace_macro_demo";
      "derive_eq_macro_demo";
      "derive_shared_macro_demo";
    ]

(* T19.4's honest refusals: a program the checker admits but the
   freestanding backend cannot honor yet exits 65 with a message that
   names the construct — the check itself rides the emitter's
   Lower_error, so the text is asserted directly. Processes left this
   list at T3.3: spawn/send/receive lower to the green threads. *)
let riscv64_refusal_tests =
  [
    tc "a map literal lowers to the metal's Map (step 91)" (fun () ->
        (* The positive control builds with the real cross binutils; a
           machine without them cannot honor it — the same courtesy the
           riscv64 examples extend, minus the QEMU half they also need. *)
        if Emo_cli.riscv_binutils_prefix () = None then Alcotest.skip ();
        let entry = scratch_entry "riscv-map" {|println({ "a": 1 })|} in
        check_build_result "exit" 0
          (build_entry ~target:"riscv64" entry
             (Filename.concat (Filename.dirname entry) "out")));
    tc "the refusals name the construct" (fun () ->
        let refusal src =
          let items, parse_diags =
            Emo_parser.parse_program_with_diagnostics ~file:"main.emo"
              ~source:src
          in
          (match parse_diags with
          | [] -> ()
          | _ -> Alcotest.fail "parse errors");
          let diags, _refs, _requires, types =
            Emo_check.check_module_typed ~modules:[] ~current:[]
              ~target:"riscv64" items
          in
          match diags with
          | _ :: _ -> Alcotest.fail "unexpected check errors"
          | [] -> (
              let program =
                Emo_ir.lower
                  {
                    Emo_ir.modules =
                      [ { Emo_ir.mpath = []; mitems = items; mtypes = types } ];
                    entry = [];
                    packages = [];
                  }
              in
              match
                try
                  ignore (Emo_codegen.Riscv.emit ~profile:"kernel" program);
                  None
                with Emo_ir.Lower_error message -> Some message
              with
              | None -> None
              | Some message -> Some message)
        in
        List.iter
          (fun (name, src, fragment) ->
            match refusal src with
            | None ->
                Alcotest.fail (Printf.sprintf "%s: expected a refusal" name)
            | Some message ->
                Alcotest.(check bool)
                  name true
                  (contains message "does not support"
                  && contains message fragment))
          [
            (* the raise gap closed at step 91: an exception lowers and
               answers the target's own loud tail *)
            ( "a String method the metal does not lower",
              {|println("a b".split(" ").length())|},
              "the String method `split`" );
            ( "the List deque the metal does not lower",
              {|const l = List.new([1])
println(l.length())|},
              "List" );
          ]);
  ]

(* The image profiles (EmoOS T4.1): `user` selects the second riscv64
   shape — the U-mode ELF the kernel loads — and refuses everywhere it
   does not exist; `kernel` is the default and emits what it always
   did. *)
let riscv64_profile_tests =
  let lower source =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target:"riscv64"
        items
    in
    match diags with
    | _ :: _ -> Alcotest.fail "unexpected check errors"
    | [] ->
        Emo_ir.lower
          {
            Emo_ir.modules =
              [ { Emo_ir.mpath = []; mitems = items; mtypes = types } ];
            entry = [];
            packages = [];
          }
  in
  [
    tc "the user profile refuses off the riscv64 target" (fun () ->
        let entry = scratch_entry "profile-c" {|println("ok")|} in
        Alcotest.(check int)
          "exit" 65
          (Emo_cli.build_file ~entry
             ~output:(Filename.concat (Filename.dirname entry) "out")
             ~cclibs:[] ~native:Emo_project.no_native_inputs ~target:"c"
             ~profile:"user" ~wasi:false));
    tc "an unknown profile refuses by name" (fun () ->
        let entry = scratch_entry "profile-x" {|println("ok")|} in
        Alcotest.(check int)
          "exit" 65
          (Emo_cli.build_file ~entry
             ~output:(Filename.concat (Filename.dirname entry) "out")
             ~cclibs:[] ~native:Emo_project.no_native_inputs ~target:"riscv64"
             ~profile:"turbo" ~wasi:false));
    tc "the profiles pick their own load addresses" (fun () ->
        Alcotest.(check bool)
          "the kernel profile links where OpenSBI enters" true
          (contains
             (Emo_codegen.Riscv.linker_script ~profile:"kernel")
             "0x80200000");
        Alcotest.(check bool)
          "the user profile links at the user window's base" true
          (contains
             (Emo_codegen.Riscv.linker_script ~profile:"user")
             "0x87100000"));
    tc "the user profile emits its own stub and sizing" (fun () ->
        let program = lower {|println("ok")|} in
        let user_asm = Emo_codegen.Riscv.emit ~profile:"user" program in
        Alcotest.(check bool)
          "the user stub is the entry" true
          (contains user_asm "The user profile's boot stub");
        Alcotest.(check bool)
          "the user scratch is the bump-proof mebibyte" true
          (contains user_asm "emo_scratch_base:\n    .zero 1048576");
        Alcotest.(check bool)
          "the user heap is the budget above the scratch" true
          (contains user_asm "emo_heap_start:\n    .zero 7340032");
        (* Pinned on the heap's own label: every profile's process
           stacks are a `.zero 4194304` too, so the bare number alone
           would match the user image as readily as the kernel's heap. *)
        Alcotest.(check bool)
          "the user image carries no kernel heap" true
          (not (contains user_asm "emo_heap_start:\n    .zero 4194304"));
        let kernel_asm = Emo_codegen.Riscv.emit ~profile:"kernel" program in
        Alcotest.(check bool)
          "the kernel stub is the entry" true
          (contains kernel_asm "Boot profile A");
        Alcotest.(check bool)
          "the kernel heap is the 4 MiB the terminal's round left it" true
          (contains kernel_asm "emo_heap_start:\n    .zero 4194304");
        Alcotest.(check bool)
          "the kernel keeps its single heap, no scratch carved" true
          (not (contains kernel_asm "emo_scratch_base")));
    tc "the allocator charges the current process's arena" (fun () ->
        (* T5.1: the slot holds the cursor and the end (offsets 576 and
           584, the stride 592), emo_alloc reads them off the current
           slot, and both profiles carry the exhaustion tail — the
           kernel's own confined kill, the user image's gate verb. *)
        let program = lower {|println("ok")|} in
        let kernel_asm = Emo_codegen.Riscv.emit ~profile:"kernel" program in
        Alcotest.(check bool)
          "the root's arena is the image heap" true
          (contains kernel_asm "the root's arena cursor");
        Alcotest.(check bool)
          "the spawn carves the child's arena" true
          (contains kernel_asm "the child allocates from the carve's base");
        Alcotest.(check bool)
          "a spawned process dies alone" true
          (contains kernel_asm "heap gone in process ");
        Alcotest.(check bool)
          "the user image's exhaustion is the gate's verb" true
          (contains
             (Emo_codegen.Riscv.emit ~profile:"user" program)
             "    li a7, 5\n    ecall");
        Alcotest.(check bool)
          "the kernel image's kill is its own" true
          (contains kernel_asm "emo_sched_pick"));
    tc "the user image parks its arena cells" (fun () ->
        (* T5.1: the stub parks the addresses of its root slot's arena
           words where the kernel's trap shim reads and writes them —
           the cells live in the user profile alone. *)
        let program = lower {|println("ok")|} in
        let user_asm = Emo_codegen.Riscv.emit ~profile:"user" program in
        Alcotest.(check bool)
          "the arena cells are the user profile's" true
          (contains user_asm "emo_user_arena_cell");
        Alcotest.(check bool)
          "the kernel image carries no arena cells" true
          (not
             (contains
                (Emo_codegen.Riscv.emit ~profile:"kernel" program)
                "emo_user_arena_cell")));
    tc "the block hooks let a kernel back every block" (fun () ->
        (* T5.3: the runtime asks a parked frame allocator for every
           64 KiB block — a spawn's arena (T8.9: a contiguous run of
           the length the kernel parks, the base word at 880), a user
           process's stack (the slot's word at 864, the stride 888) —
           and the reaper gives both back at the death; hookless, the
           pool and the carve stay. The words ride both profiles, zero
           unless a kernel's stub parks them. *)
        let program = lower {|println("ok")|} in
        List.iter
          (fun profile ->
            let asm = Emo_codegen.Riscv.emit ~profile program in
            Alcotest.(check bool)
              (profile ^ ": the take hook")
              true
              (contains asm "emo_block_take_hook:");
            Alcotest.(check bool)
              (profile ^ ": the give hook")
              true
              (contains asm "emo_block_give_hook:");
            Alcotest.(check bool)
              (profile ^ ": the arena hook rides beside the take")
              true
              (contains asm "emo_arena_take_hook:");
            Alcotest.(check bool)
              (profile ^ ": the run's length rides beside it")
              true
              (contains asm "emo_arena_run_len:");
            Alcotest.(check bool)
              (profile ^ ": the stack block rides the slot")
              true
              (contains asm "sd t6, 864(t3)");
            Alcotest.(check bool)
              (profile ^ ": the arena's base rides the slot")
              true
              (contains asm "sd a0, 880(t3)");
            Alcotest.(check bool)
              (profile ^ ": the slot stride grew")
              true
              (contains asm "li t3, 888");
            Alcotest.(check bool)
              (profile ^ ": the reaper gives through the hook")
              true
              (contains asm "the kernel's give: the stack block goes home");
            Alcotest.(check bool)
              (profile ^ ": the pool stays the hookless path")
              true
              (contains asm ".Lspawn_pool:"))
          [ "kernel"; "user" ]);
    tc "the space hooks stay runtime words a kernel parks" (fun () ->
        (* T6.2: the per-process address spaces ride the same pattern —
           three words in .bss, zero in every image whose stub leaves
           them (plain programs and the user image never write satp),
           the pick's switch and emo_user_spawn's build call riding
           both profiles, the space word at 872 beside the stride. *)
        let program = lower {|println("ok")|} in
        List.iter
          (fun profile ->
            let asm = Emo_codegen.Riscv.emit ~profile program in
            Alcotest.(check bool)
              (profile ^ ": the build hook")
              true
              (contains asm "emo_space_build_hook:");
            Alcotest.(check bool)
              (profile ^ ": the resolve hook")
              true
              (contains asm "emo_space_hook:");
            Alcotest.(check bool)
              (profile ^ ": the write hook")
              true
              (contains asm "emo_space_write_hook:");
            Alcotest.(check bool)
              (profile ^ ": the pick resolves the incoming slot")
              true
              (contains asm "ld a0, 872(s1)");
            Alcotest.(check bool)
              (profile ^ ": the pick carries the slot across the call")
              true (contains asm "mv s1, a1");
            Alcotest.(check bool)
              (profile ^ ": the build hook answers at the spawn")
              true
              (contains asm "la t4, emo_space_build_hook");
            Alcotest.(check bool)
              (profile ^ ": the root's space starts zero")
              true
              (contains asm "sd zero, 872(t1)");
            Alcotest.(check bool)
              (profile ^ ": the slot table grew with the word")
              true
              (contains asm ".zero 56832"))
          [ "kernel"; "user" ]);
    tc "the synthetic frame parks the initial sp at the anchor" (fun () ->
        (* T6.3: the frame the spawn builds sits at the block's bottom
           scratch — the trampoline's anchor — with the initial sp in
           the interrupted-sp slot below it, so the pass enters U-mode
           at the top of its stack and its first trap out lands on its
           own frame. Both profiles ride the runtime. *)
        let program = lower {|println("ok")|} in
        List.iter
          (fun profile ->
            let asm = Emo_codegen.Riscv.emit ~profile program in
            Alcotest.(check bool)
              (profile ^ ": the anchor is the block's bottom scratch")
              true
              (contains asm "addi t4, t6, 552");
            Alcotest.(check bool)
              (profile ^ ": the initial sp rides the slot below the frame")
              true
              (contains asm "sd t5, -8(t4)"))
          [ "kernel"; "user" ]);
    tc "the death hook is a runtime word a kernel parks" (fun () ->
        (* EmoOS T7.2: a green process's end is reported through one
           word in .bss, zero in every image whose stub leaves it — the
           entry thunk's return calls it in both profiles, the arena
           kill in the kernel profile alone (the user profile's kill is
           the gate's verb 5, no green death of its own). The reply
           helper's epilogue releases the frame its entry opened — the
           24 bytes T4.6 widened it to; the old 16 leaked eight bytes
           of the caller's stack per reply, which a service that never
           returns never saw and the filesystem's serve-and-return did. *)
        let program = lower {|println("ok")|} in
        List.iter
          (fun profile ->
            let asm = Emo_codegen.Riscv.emit ~profile program in
            Alcotest.(check bool)
              (profile ^ ": the death hook word")
              true
              (contains asm "emo_death_hook:");
            Alcotest.(check bool)
              (profile ^ ": the entry thunk's return reports the death")
              true
              (contains asm "la t3, emo_death_hook");
            Alcotest.(check bool)
              (profile
             ^ ": the arena kill reports the death in the kernel alone")
              (profile = "kernel")
              (contains asm "la t5, emo_death_hook");
            Alcotest.(check bool)
              (profile ^ ": the reply's epilogue releases the frame it opened")
              true
              (contains asm "ld ra, 0(sp)\n    addi sp, sp, 24"))
          [ "kernel"; "user" ]);
    tc
      "a typed call's Unknown Int64 argument unboxes in the user and app \
       profiles" (fun () ->
        (* TOFIX T-16: a native body's dynamic answer is a tagged cell —
           the strike's line box read from the app's own side — and the
           raw Int64 slot takes its payload in the user and app profiles;
           the kernel profile's raw-word ABI passes it through instead. *)
        let program =
          lower
            {|
def add(n Int64) Int64 { return n + 1 }
def show(m Map) Int64 { return add(m.get("n")) }
println(show({ "n": 41 }))
|}
        in
        let unbox =
          "    call emo_check_param\n    andi a0, a0, -32\n    ld a0, 8(a0)\n"
        in
        List.iter
          (fun profile ->
            let asm = Emo_codegen.Riscv.emit ~profile program in
            Alcotest.(check bool)
              (profile ^ ": the check and unbox ride the call")
              (profile <> "kernel") (contains asm unbox))
          [ "user"; "app"; "kernel" ]);
  ]

(* A `foreign def` binds a host symbol on `c`. On the other
   targets the definition is inert: the checker admits the declaration —
   its FFI types are legal on every target — the emitter skips the
   binding, and only a call to it refuses through the emitter's own
   Lower_error, which the CLI renders as exit 65 (the shape riscv64's
   refusals above take). *)
let foreign_decl_source =
  {|
foreign def host_floor(x Float64) Float64 = "floor"

println("ok")
|}

let foreign_call_source =
  {|
foreign def host_floor(x Float64) Float64 = "floor"

println(host_floor(2.5))
|}

let foreign_value_source =
  {|
foreign def host_floor(x Float64) Float64 = "floor"

const f = host_floor

println("ok")
|}

let foreign_tests =
  let build source target suffix =
    let entry = scratch_entry ("foreign-" ^ suffix ^ "-" ^ target) source in
    build_entry ~target entry (Filename.concat (Filename.dirname entry) suffix)
  in
  let refusal target source emit =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
    in
    match diags with
    | _ :: _ -> Alcotest.fail "unexpected check errors"
    | [] -> (
        let program =
          Emo_ir.lower
            {
              Emo_ir.modules =
                [ { Emo_ir.mpath = []; mitems = items; mtypes = types } ];
              entry = [];
              packages = [];
            }
        in
        try
          ignore (emit program);
          None
        with Emo_ir.Lower_error message -> Some message)
  in
  [
    (* A declaration reaches an emitter as an ordinary `func` record
       with an empty body. Emitting a real function for it would be a
       silent stub, so the target must either bind the host symbol or
       leave the name unbound — and only a call may refuse. *)
    tc "a foreign declaration alone is inert off the native targets" (fun () ->
        List.iter
          (fun (target, emit) ->
            match refusal target foreign_decl_source emit with
            | None -> ()
            | Some message ->
                Alcotest.fail (target ^ ": unexpected refusal: " ^ message))
          [
            ("wasm", fun p -> ignore (Emo_codegen.Wasm.assemble ~wasi:false p));
            ( "beam",
              fun p -> ignore (Emo_codegen.Beam.emit ~module_name:"emo_main" p)
            );
            ("typescript", fun p -> ignore (Emo_codegen.Ts.emit_ts p));
            ( "riscv64",
              fun p -> ignore (Emo_codegen.Riscv.emit ~profile:"kernel" p) );
          ]);
    tc "the c target builds a declaration-only program" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        check_build_result "c build exit" 0
          (build foreign_decl_source "c" "main-decl"));
    tc "a call to a foreign definition refuses off the native targets"
      (fun () ->
        let build_call target = build foreign_call_source target "main-call" in
        List.iter
          (fun (target, emit) ->
            check_build_result (target ^ " build exit") 65 (build_call target);
            match refusal target foreign_call_source emit with
            | None -> Alcotest.fail (target ^ ": expected a refusal")
            | Some message ->
                Alcotest.(check bool)
                  target true
                  (contains message "does not support"
                  && contains message "foreign def"
                  && contains message "host_floor"))
          [
            ("wasm", fun p -> ignore (Emo_codegen.Wasm.assemble ~wasi:false p));
            ( "beam",
              fun p -> ignore (Emo_codegen.Beam.emit ~module_name:"emo_main" p)
            );
            ("typescript", fun p -> ignore (Emo_codegen.Ts.emit_ts p));
            ( "riscv64",
              fun p -> ignore (Emo_codegen.Riscv.emit ~profile:"kernel" p) );
          ]);
    tc "taking a foreign definition's value refuses off the native targets"
      (fun () ->
        List.iter
          (fun target ->
            check_build_result (target ^ " build exit") 65
              (build foreign_value_source target "main-value"))
          [ "wasm"; "beam"; "typescript"; "riscv64" ]);
    tc "the c target really calls through" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "foreign-call-c" foreign_call_source in
        let bin = Filename.concat (Filename.dirname entry) "main-call" in
        check_build_result "c build exit" 0 (build_entry ~target:"c" entry bin);
        check_run "c" (run_cmd (Filename.quote bin)) "2.0\n");
  ]

(* ---- HTTP registry pull: `registry = "..."` in the manifest ----

   A routing captive server answers Protocol B requests by path — one
   connection per request, as the stdlib http client sends Connection:
   close. The project under test names the server in its manifest's
   `registry` field, so the whole pull path (embedded fetch programs, JSON
   parsing, archive unpack, digest pinning, the lockfile and the cache) is
   exercised over a real socket. *)

let with_registry_server ~(handler : string -> int * string) (f : int -> unit) :
    string list =
  let srv = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt srv Unix.SO_REUSEADDR true;
  Unix.bind srv (Unix.ADDR_INET (Unix.inet_addr_of_string "127.0.0.1", 0));
  Unix.listen srv 8;
  let port =
    match Unix.getsockname srv with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> assert false
  in
  let captured = ref [] in
  let stop = ref false in
  let rec serve () =
    if !stop then ()
    else
      (* A select in a multithreaded process can transiently fail on
         Linux (EAGAIN and friends); the loop itself absorbs it. *)
      match
        match Unix.select [ srv ] [] [] 0.2 with
        | r -> Some r
        | exception Unix.Unix_error _ -> None
      with
      | Some ([], _, _) | None -> serve ()
      | Some (_, _, _) ->
          let conn, _ = Unix.accept srv in
          let request = read_request conn in
          captured := request :: !captured;
          let path =
            let line =
              match find_sub request "\r\n" with
              | Some i -> String.sub request 0 i
              | None -> request
            in
            match String.split_on_char ' ' line with
            | _ :: path :: _ -> path
            | _ -> ""
          in
          let status, body = handler path in
          let head =
            Printf.sprintf "HTTP/1.1 %d X\r\nContent-Length: %d\r\n\r\n" status
              (String.length body)
          in
          let bytes = Bytes.of_string (head ^ body) in
          let written = ref 0 in
          while !written < Bytes.length bytes do
            written :=
              !written
              + Unix.write conn bytes !written (Bytes.length bytes - !written)
          done;
          Unix.close conn;
          serve ()
  in
  let th = Thread.create serve () in
  Fun.protect
    ~finally:(fun () ->
      stop := true;
      Thread.join th;
      Unix.close srv)
    (fun () -> f port);
  List.rev !captured

(* Environment plumbing for the pull tests: the suite runs with
   EMO_REGISTRY pointing at the filesystem stdlib, which would override the
   manifest field under test; the cache and credentials go to scratch so
   the user's real ~/.cache/emo and login store stay untouched. *)
let with_pull_env f =
  let old_registry = Sys.getenv_opt "EMO_REGISTRY" in
  let old_cache = Sys.getenv_opt "EMO_CACHE_DIR" in
  let old_config = Sys.getenv_opt "EMO_CONFIG_DIR" in
  let restore var = function
    | Some v -> Unix.putenv var v
    | None -> Unix.putenv var ""
  in
  Unix.putenv "EMO_REGISTRY" "";
  Unix.putenv "EMO_CACHE_DIR" (Filename.concat scratch "pull-cache");
  Unix.putenv "EMO_CONFIG_DIR" (Filename.concat scratch "pull-config");
  Fun.protect
    ~finally:(fun () ->
      restore "EMO_REGISTRY" old_registry;
      restore "EMO_CACHE_DIR" old_cache;
      restore "EMO_CONFIG_DIR" old_config)
    f

let http_pull_tests =
  let p_files =
    [
      ( "package.emo",
        "package {\n\
        \  name = \"acme/p\"\n\
        \  version = \"1.0.0\"\n\
        \  targets = [\"c\"]\n\
        \  deps {}\n\
         }\n" );
      ("p.emo", "def one() Int64 {\n  return 1\n}\n");
    ]
  in
  let p_checksum = Emo_pkg.Registry.digest p_files in
  let p_archive = Emo_pkg.Archive.build p_files in
  let handler path =
    if path = "/api/v1/packages/acme/p/versions" then
      ( 200,
        Printf.sprintf
          {|{"package":"acme/p","versions":[{"version":"1.0.0","checksum":"%s","archive_sha256":"","targets":["c"],"yanked":false,"published_at":"2026-10-16T00:00:00Z"}]}|}
          p_checksum )
    else if path = "/api/v1/dependencies?packages=acme/p" then
      (200, {|{"acme/p":[{"version":"1.0.0","deps":{},"yanked":false}]}|})
    else if path = "/downloads/acme-p-1.0.0.emoji" then (200, p_archive)
    else (404, {|{"error":{"code":"not_found","message":"not found"}}|})
  in
  let write_project dir ~registry_url =
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
    let write rel content =
      let oc = open_out_bin (Filename.concat dir rel) in
      output_string oc content;
      close_out oc
    in
    write "package.emo"
      (Printf.sprintf
         {|package {
  name = "acme/app"
  version = "0.1.0"
  targets = ["c"]
  registry = "%s"

  deps {
    "acme/p" = "1.0.0"
  }
}
|}
         registry_url);
    write "main.emo"
      {|import "acme/p"

def main() Int64 {
  return p.one()
}

main()
|}
  in
  [
    tc "a manifest registry field resolves, locks, and runs" (fun () ->
        with_pull_env (fun () ->
            ignore
              (with_registry_server ~handler (fun port ->
                   let dir = Filename.concat scratch (unique "pull-app") in
                   write_project dir
                     ~registry_url:(Printf.sprintf "http://127.0.0.1:%d" port);
                   in_dir dir (fun () ->
                       Alcotest.(check int)
                         "resolve exits 0" 0
                         (Emo_cli.deps_resolve ~name:None ~target:None);
                       let lock = read_file "package.lock" in
                       Alcotest.(check string)
                         "the lockfile pins the digest"
                         (Printf.sprintf "acme/p 1.0.0 %s\n" p_checksum)
                         lock;
                       Alcotest.(check int)
                         "the program runs against the pulled package" 0
                         (Emo_cli.run_file ~file:"main.emo" ~color:false
                            ~error_limit:20);
                       Alcotest.(check bool)
                         "the package materialized in the cache" true
                         (Sys.file_exists
                            (Filename.concat
                               (Filename.concat scratch "pull-cache")
                               (Printf.sprintf "acme/p-1.0.0-%s/p.emo"
                                  p_checksum))))))));
    tc "a missing package reports 65 with the registry's answer" (fun () ->
        with_pull_env (fun () ->
            ignore
              (with_registry_server ~handler (fun port ->
                   let dir = Filename.concat scratch (unique "pull-missing") in
                   write_project dir
                     ~registry_url:(Printf.sprintf "http://127.0.0.1:%d" port);
                   let oc = open_out_bin (Filename.concat dir "package.emo") in
                   output_string oc
                     (Printf.sprintf
                        {|package {
  name = "acme/app"
  version = "0.1.0"
  targets = ["c"]
  registry = "http://127.0.0.1:%d"

  deps {
    "acme/missing" = "9.9.9"
  }
}
|}
                        port);
                   close_out oc;
                   in_dir dir (fun () ->
                       Alcotest.(check int)
                         "resolve exits 65" 65
                         (Emo_cli.deps_resolve ~name:None ~target:None))))));
  ]

(* ---- resolve: one lock for every target the package declares ----
   (step 82, T82.4) A lock's checksum hashes package content, not a
   target, so the unflagged resolve solves the manifest once per
   declared target and refuses when any target cannot build a dep —
   the standing c-target-only gap, retired here. `--target` narrows to
   one target. The scratch projects pin the bundled standard library's
   own packages: `base64` builds on all four targets, `syscall` admits
   `riscv64` alone. *)

let resolve_targets_tests =
  let project ?(targets = [ "c" ]) ?(target_override : string option) dep =
    let dir = Filename.concat scratch (unique "resolve-targets") in
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
    let oc = open_out_bin (Filename.concat dir "package.emo") in
    output_string oc
      (Printf.sprintf
         {|package {
  name = "local/scratch"
  version = "0.1.0"
  targets = [%s]

  deps {
    "%s" = "0.1.0"
  }
}
|}
         (String.concat ", " (List.map (fun t -> "\"" ^ t ^ "\"") targets))
         dep);
    close_out oc;
    in_dir dir (fun () ->
        match target_override with
        | Some t -> Emo_cli.deps_resolve ~name:None ~target:(Some t)
        | None -> Emo_cli.deps_resolve ~name:None ~target:None)
  in
  [
    tc "a dep every declared target can build resolves" (fun () ->
        Alcotest.(check int)
          "resolve exits 0" 0
          (project ~targets:[ "c" ] "base64"));
    tc "a dep any declared target cannot build refuses, naming the target"
      (fun () ->
        Alcotest.(check int)
          "resolve exits 65" 65
          (project ~targets:[ "c" ] "syscall"));
    tc "a riscv64-only project resolves its riscv64-only dep" (fun () ->
        Alcotest.(check int)
          "resolve exits 0" 0
          (project ~targets:[ "riscv64" ] "syscall"));
    tc "the same lock a second resolve produces is the one on disk" (fun () ->
        let dir = Filename.concat scratch (unique "resolve-idempotent") in
        ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
        let oc = open_out_bin (Filename.concat dir "package.emo") in
        output_string oc
          {|package {
  name = "local/scratch"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "syscall" = "0.1.0"
  }
}
|};
        close_out oc;
        let lock = Filename.concat dir "package.lock" in
        in_dir dir (fun () ->
            ignore (Emo_cli.deps_resolve ~name:None ~target:None));
        let first = read_file lock in
        in_dir dir (fun () ->
            ignore (Emo_cli.deps_resolve ~name:None ~target:None));
        Alcotest.(check string)
          "the second resolve changed nothing" first (read_file lock));
    tc "--target resolves for the one target alone" (fun () ->
        Alcotest.(check int)
          "resolve exits 0" 0
          (project ~targets:[ "wasm" ] ~target_override:"c" "base64"));
  ]

(* ---- --locked: the recorded resolution is a prerequisite ---- *)

let locked_tests =
  let app ~deps =
    let dir = Filename.concat scratch (unique "locked-app") in
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
    let write rel content =
      let oc = open_out_bin (Filename.concat dir rel) in
      output_string oc content;
      close_out oc
    in
    write "package.emo"
      (Printf.sprintf
         {|package {
  name = "local/app"
  version = "0.1.0"
  targets = ["c"]

  deps {%s}
}
|}
         deps);
    write "main.emo" "import \"base64\"\n";
    dir
  in
  let with_deps = " \"base64\" = \"0.1.0\" " in
  [
    tc "--locked refuses a project with dependencies and no lockfile" (fun () ->
        let dir = app ~deps:with_deps in
        in_dir dir (fun () ->
            Alcotest.(check (option int))
              "refused with 66" (Some 66)
              (Emo_cli.locked_guard ~locked:true)));
    tc "--locked passes once the lockfile exists" (fun () ->
        let dir = app ~deps:with_deps in
        let oc = open_out_bin (Filename.concat dir Emo_pkg.Lockfile.filename) in
        output_string oc "";
        close_out oc;
        in_dir dir (fun () ->
            Alcotest.(check (option int))
              "passes" None
              (Emo_cli.locked_guard ~locked:true)));
    tc "a project without dependencies owes no lockfile" (fun () ->
        let dir = app ~deps:"" in
        in_dir dir (fun () ->
            Alcotest.(check (option int))
              "passes" None
              (Emo_cli.locked_guard ~locked:true)));
    tc "without --locked nothing is refused" (fun () ->
        let dir = app ~deps:with_deps in
        in_dir dir (fun () ->
            Alcotest.(check (option int))
              "passes" None
              (Emo_cli.locked_guard ~locked:false)));
  ]

(* ---- new: the project scaffold (T24.3) ---- *)

let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let contains_sub text sub =
  let n = String.length text and m = String.length sub in
  let rec go i =
    if i + m > n then false
    else if String.sub text i m = sub then true
    else go (i + 1)
  in
  m = 0 || go 0

(* ---- `emo deps add`: pin in the manifest, lock the resolution ---- *)

let deps_add_tests =
  let write dir rel content =
    let oc = open_out_bin (Filename.concat dir rel) in
    output_string oc content;
    close_out oc
  in
  let with_env var value f =
    let old = Sys.getenv_opt var in
    Unix.putenv var value;
    Fun.protect
      ~finally:(fun () ->
        match old with
        | Some v -> Unix.putenv var v
        | None -> Unix.putenv var "")
      f
  in
  let app ?(targets = [ "c" ]) ?(deps_block = "  deps {}\n") () =
    let dir = Filename.concat scratch (unique "add-app") in
    ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
    write dir "package.emo"
      (Printf.sprintf
         {|package {
  name = "local/app"
  version = "0.1.0"
  targets = [%s]

%s}
|}
         (String.concat ", " (List.map (fun t -> "\"" ^ t ^ "\"") targets))
         deps_block);
    write dir "main.emo" "println(1)\n";
    dir
  in
  let fixture_registry f =
    let dir = Filename.concat scratch (unique "add-registry") in
    let pkg = Filename.concat dir "david/hack_it/0.2.3" in
    ignore (Sys.command ("mkdir -p " ^ Filename.quote pkg));
    write pkg "package.emo"
      {|package {
  name = "david/hack_it"
  version = "0.2.3"
  targets = ["c"]

  deps {}
}
|};
    write pkg "hack_it.emo" "def boom() Int64 {\n  return 7\n}\n";
    with_env "EMO_REGISTRY" dir (fun () ->
        with_env "EMO_CACHE_DIR" (Filename.concat dir "cache") f)
  in
  [
    tc "add pins a standard-library package and locks its closure" (fun () ->
        let dir = app () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 0" 0
              (Emo_cli.deps_add ~name:"json" ~version:"0.1.0");
            let manifest = read_file "package.emo" in
            Alcotest.(check bool)
              "the manifest carries the pin" true
              (contains_sub manifest "\"json\" = \"0.1.0\"");
            Alcotest.(check bool)
              "the manifest around it is untouched" true
              (contains_sub manifest "name = \"local/app\""
              && contains_sub manifest "targets = [\"c\"]");
            let lock = read_file "package.lock" in
            Alcotest.(check bool)
              "the lockfile carries the closure" true
              (contains_sub lock "json 0.1.0 "
              && contains_sub lock "float 0.1.0 ")));
    tc "a riscv64-only project adds its riscv64-only dep" (fun () ->
        let dir = app ~targets:[ "riscv64" ] () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 0" 0
              (Emo_cli.deps_add ~name:"syscall" ~version:"0.1.0");
            Alcotest.(check bool)
              "the manifest carries the pin" true
              (contains_sub (read_file "package.emo") "\"syscall\" = \"0.1.0\"");
            Alcotest.(check bool)
              "the lockfile carries it" true
              (contains_sub (read_file "package.lock") "syscall 0.1.0 ")));
    tc "a dep any declared target cannot build is refused, manifest untouched"
      (fun () ->
        let dir = app ~targets:[ "c"; "riscv64" ] () in
        in_dir dir (fun () ->
            let before = read_file "package.emo" in
            Alcotest.(check int)
              "exits 65" 65
              (Emo_cli.deps_add ~name:"syscall" ~version:"0.1.0");
            Alcotest.(check string)
              "the manifest is unchanged" before (read_file "package.emo");
            Alcotest.(check bool)
              "no lockfile is written" false
              (Sys.file_exists "package.lock")));
    tc "add pins a scoped package from the registry" (fun () ->
        fixture_registry (fun () ->
            let dir = app () in
            in_dir dir (fun () ->
                Alcotest.(check int)
                  "exits 0" 0
                  (Emo_cli.deps_add ~name:"david/hack_it" ~version:"0.2.3");
                Alcotest.(check bool)
                  "the manifest carries the pin" true
                  (contains_sub (read_file "package.emo")
                     "\"david/hack_it\" = \"0.2.3\"");
                Alcotest.(check bool)
                  "the lockfile carries it" true
                  (contains_sub (read_file "package.lock")
                     "david/hack_it 0.2.3 "))));
    tc "a manifest with no deps block gains one" (fun () ->
        let dir = app ~deps_block:"  link = []\n" () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 0" 0
              (Emo_cli.deps_add ~name:"json" ~version:"0.1.0");
            Alcotest.(check bool)
              "a deps block is born" true
              (contains_sub (read_file "package.emo") "deps {")));
    tc "an already-pinned package is refused, manifest untouched" (fun () ->
        let dir = app () in
        in_dir dir (fun () ->
            ignore (Emo_cli.deps_add ~name:"json" ~version:"0.1.0");
            let before = read_file "package.emo" in
            Alcotest.(check int)
              "second add exits 65" 65
              (Emo_cli.deps_add ~name:"json" ~version:"0.2.0");
            Alcotest.(check string)
              "the manifest is unchanged" before (read_file "package.emo")));
    tc "a version the registry does not publish is refused" (fun () ->
        let dir = app () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 65" 65
              (Emo_cli.deps_add ~name:"json" ~version:"9.9.9");
            Alcotest.(check bool)
              "no lockfile is written" false
              (Sys.file_exists "package.lock")));
    tc "a malformed version is refused" (fun () ->
        let dir = app () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 65" 65
              (Emo_cli.deps_add ~name:"json" ~version:"latest");
            Alcotest.(check bool)
              "no lockfile is written" false
              (Sys.file_exists "package.lock")));
    tc "a one-line deps block is refused, manifest untouched" (fun () ->
        let dir = app ~deps_block:"  deps { \"json\" = \"0.1.0\" }\n" () in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 65" 65
              (Emo_cli.deps_add ~name:"base64" ~version:"0.1.0");
            Alcotest.(check bool)
              "no second deps block" false
              (contains_sub (read_file "package.emo") "deps {\n")));
    tc "no manifest in the directory exits 66" (fun () ->
        let dir = Filename.concat scratch (unique "add-empty") in
        ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
        in_dir dir (fun () ->
            Alcotest.(check int)
              "exits 66" 66
              (Emo_cli.deps_add ~name:"json" ~version:"0.1.0")));
  ]

let new_tests =
  [
    tc "the scaffold is green the moment it exists" (fun () ->
        let dir = Filename.concat scratch "scaffoldhello" in
        if Sys.file_exists dir then Emo_project.remove_tree dir
        else if Sys.file_exists scratch then ()
        else Unix.mkdir scratch 0o755;
        Alcotest.(check int) "exit" 0 (Emo_cli.scaffold ~path:dir);
        let manifest = read_file (Filename.concat dir "package.emo") in
        Alcotest.(check bool)
          "manifest names the package" true
          (contains manifest {|name = "scaffoldhello"|});
        Alcotest.(check bool)
          "manifest declares the default targets" true
          (contains manifest {|targets = ["c"]|});
        let main_src = read_file (Filename.concat dir "main.emo") in
        Alcotest.(check bool)
          "main calls the src module" true
          (contains main_src "src.lib.greet(");
        let lib_src = read_file (Filename.concat dir "src/lib.emo") in
        Alcotest.(check bool)
          "the src module greets" true
          (contains lib_src "def greet(");
        Alcotest.(check bool)
          "gitignore ignores the build dir" true
          (contains
             (read_file (Filename.concat dir ".gitignore"))
             ".emo-build/");
        (* checked, built, and run the moment it exists — from the
           scaffolded directory, which is the package root *)
        let entry = Filename.concat dir "main.emo" in
        let bin = Filename.concat dir "scaffold-bin" in
        Alcotest.(check int)
          "check exit" 0
          (in_dir dir (fun () ->
               Emo_cli.check_file ~target:None ~file:entry ~color:false
                 ~error_limit:20));
        check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
        let out, _, _ = run_cmd (Filename.quote bin) in
        let first_line = List.hd (String.split_on_char '\n' out) in
        Alcotest.(check string) "binary output" "Hello, world!" first_line);
    tc "an owner/name argument names the package fully" (fun () ->
        let old_cwd = Sys.getcwd () in
        Sys.chdir scratch;
        Fun.protect
          ~finally:(fun () -> Sys.chdir old_cwd)
          (fun () ->
            Alcotest.(check int) "exit" 0 (Emo_cli.scaffold ~path:"acme/owned");
            let manifest = read_file "acme/owned/package.emo" in
            Alcotest.(check bool)
              "owner/name manifest" true
              (contains manifest {|name = "acme/owned"|});
            Emo_project.remove_tree "acme"));
    tc "an existing directory refuses" (fun () ->
        let dir = Filename.concat scratch "scaffoldclash" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        Alcotest.(check int) "exit" 65 (Emo_cli.scaffold ~path:dir));
    tc "a dashed name refuses, creating nothing" (fun () ->
        let old_cwd = Sys.getcwd () in
        Sys.chdir scratch;
        Fun.protect
          ~finally:(fun () -> Sys.chdir old_cwd)
          (fun () ->
            Alcotest.(check int)
              "owner/name exit" 65
              (Emo_cli.scaffold ~path:"acme/bar-buzz");
            Alcotest.(check bool)
              "no directory is created" false
              (Sys.file_exists "acme/bar-buzz");
            Alcotest.(check int)
              "plain exit" 65
              (Emo_cli.scaffold ~path:"bar-buzz");
            Alcotest.(check bool)
              "no directory is created" false
              (Sys.file_exists "bar-buzz")));
    tc "the refusal names the offending character" (fun () ->
        (match Emo_pkg.Publish.name_part_problem "bar-buzz" with
        | Some problem ->
            Alcotest.(check bool)
              "the dash is named" true (contains problem "`-`")
        | None -> Alcotest.fail "a dashed part must be refused");
        Alcotest.(check (option string))
          "an identifier part passes" None
          (Emo_pkg.Publish.name_part_problem "bar_buzz2"));
  ]

(* ---- emoji: the shared-package lifecycle ---- *)

(* Each case that builds the scaffolded package scaffolds its own copy:
   the suite runs in parallel shards, so a case cannot lean on an earlier
   case having created scratch/emojihello. *)
let scaffold_emojihello () =
  let dir = Filename.concat scratch "emojihello" in
  if Sys.file_exists dir then Emo_project.remove_tree dir;
  Alcotest.(check int)
    "exit" 0
    (Emo_cli.scaffold_package ~name:"acme/emojihello" ~path:dir);
  dir

let emoji_tests =
  [
    tc "emoji new scaffolds a publishable package" (fun () ->
        let dir = scaffold_emojihello () in
        let manifest = read_file (Filename.concat dir "package.emo") in
        Alcotest.(check bool)
          "manifest names the package owner/name" true
          (contains manifest {|name = "acme/emojihello"|});
        let module_src = read_file (Filename.concat dir "emojihello.emo") in
        Alcotest.(check bool)
          "the public module greets" true
          (contains module_src "hello");
        Alcotest.(check bool)
          "a README rides along" true
          (Sys.file_exists (Filename.concat dir "README.md")));
    tc "emoji new refuses a plain name" (fun () ->
        let old_cwd = Sys.getcwd () in
        Sys.chdir scratch;
        Fun.protect
          ~finally:(fun () -> Sys.chdir old_cwd)
          (fun () ->
            let exit_code =
              try Emo_cli.scaffold_package ~name:"plainname" ~path:"plainname"
              with _ -> 65
            in
            Alcotest.(check int) "exit" 65 exit_code));
    tc "emoji new refuses an existing directory" (fun () ->
        let dir = Filename.concat scratch "emojiclash" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        Alcotest.(check int)
          "exit" 65
          (Emo_cli.scaffold_package ~name:"acme/emojiclash" ~path:dir));
    tc "emoji build passes the scaffolded package" (fun () ->
        let old_cwd = Sys.getcwd () in
        let dir = scaffold_emojihello () in
        Sys.chdir dir;
        Fun.protect
          ~finally:(fun () -> Sys.chdir old_cwd)
          (fun () ->
            Alcotest.(check int)
              "exit" 0
              (Emo_cli.emoji_build ~dir:(Sys.getcwd ()))));
    tc "emoji build fails on a broken module" (fun () ->
        let old_cwd = Sys.getcwd () in
        let dir = scaffold_emojihello () in
        let module_file = Filename.concat dir "emojihello.emo" in
        let good = read_file module_file in
        let oc = open_out_bin module_file in
        output_string oc "def broken( {\n";
        close_out oc;
        Sys.chdir dir;
        Fun.protect
          ~finally:(fun () ->
            let oc = open_out_bin module_file in
            output_string oc good;
            close_out oc;
            Sys.chdir old_cwd)
          (fun () ->
            Alcotest.(check int)
              "exit" 65
              (Emo_cli.emoji_build ~dir:(Sys.getcwd ()))));
    tc "emoji build honors every target the manifest declares" (fun () ->
        (* The engine picks the output's stem, and the stem names the BEAM
           module — so the gate has to build under a name a module can
           carry, on all four targets, not the one the scaffold declares.
           The beam half of that needs `erlc`, which the scaffold's target
           never did. *)
        if not (Lazy.force erlc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "emojitargets" in
        if Sys.file_exists dir then Emo_project.remove_tree dir;
        Unix.mkdir dir 0o755;
        let write name contents =
          let oc = open_out_bin (Filename.concat dir name) in
          output_string oc contents;
          close_out oc
        in
        write "package.emo"
          {|package {
  name = "acme/emojitargets"
  version = "0.1.0"
  targets = ["c", "typescript", "wasm", "beam"]

  deps {}
}
|};
        write "emojitargets.emo" "def greet() String {\n  return \"hi\"\n}\n";
        let old_cwd = Sys.getcwd () in
        Sys.chdir dir;
        Fun.protect
          ~finally:(fun () -> Sys.chdir old_cwd)
          (fun () ->
            Alcotest.(check int)
              "exit" 0
              (Emo_cli.emoji_build ~dir:(Sys.getcwd ()))));
  ]

(* ---- doctor: the target-aware environment check (T24.5) ---- *)

(* ---- the PATH guard: one `emo`, or the run stops ---- *)

(* A scratch directory holding a `emo`-named entry of the given shape. *)
let path_fixture name (make : string -> unit) : string =
  let dir =
    Filename.concat scratch
      (Printf.sprintf "path-guard-%s-%d" name (Unix.getpid ()))
  in
  let rec mkdir_p path =
    if not (Sys.file_exists path) then begin
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
    end
  in
  mkdir_p dir;
  make dir;
  dir

let guard_tests =
  [
    tc "path_binaries names every `emo` a PATH resolves, in order" (fun () ->
        let a = path_fixture "a" (fun _ -> ()) in
        let b = path_fixture "b" (fun _ -> ()) in
        write_file (Filename.concat a "emo") "#!/bin/sh\n";
        write_file (Filename.concat b "emo") "#!/bin/sh\n";
        Unix.chmod (Filename.concat a "emo") 0o755;
        Unix.chmod (Filename.concat b "emo") 0o755;
        let found =
          Emo_cli.path_binaries ~path:(a ^ ":" ^ b ^ ":/usr/bin:/bin")
        in
        Alcotest.(check (list string))
          "both candidates named"
          [ Filename.concat a "emo"; Filename.concat b "emo" ]
          (List.map fst found);
        (* The resolved half follows a symlink to its target. *)
        let c =
          path_fixture "c" (fun d ->
              Unix.symlink (Filename.concat a "emo") (Filename.concat d "emo"))
        in
        match Emo_cli.path_binaries ~path:c with
        | [ (_, real) ] ->
            Alcotest.(check string)
              "symlink resolved"
              (Unix.realpath (Filename.concat a "emo"))
              real
        | other ->
            Alcotest.failf "expected one candidate, got %d" (List.length other));
    tc "path_binaries dedupes two entries for one file" (fun () ->
        let a =
          path_fixture "dedupe" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        Unix.chmod (Filename.concat a "emo") 0o755;
        let b =
          path_fixture "dedupe-link" (fun d ->
              Unix.symlink (Filename.concat a "emo") (Filename.concat d "emo"))
        in
        let found = Emo_cli.path_binaries ~path:(a ^ ":" ^ b) in
        Alcotest.(check int) "one binary, two entries" 1 (List.length found));
    tc "path_binaries ignores a non-executable and a directory" (fun () ->
        let plain =
          path_fixture "plain" (fun d ->
              write_file (Filename.concat d "emo") "data\n")
        in
        Unix.chmod (Filename.concat plain "emo") 0o644;
        let dir =
          path_fixture "is-dir" (fun d ->
              Unix.mkdir (Filename.concat d "emo") 0o755)
        in
        let found =
          Emo_cli.path_binaries ~path:(plain ^ ":" ^ dir ^ ":/usr/bin:/bin")
        in
        Alcotest.(check int) "neither counts" 0 (List.length found));
    tc "a run named emo passes when PATH holds one emo" (fun () ->
        let a =
          path_fixture "one" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        Unix.chmod (Filename.concat a "emo") 0o755;
        let found =
          Emo_cli.path_conflicts ~argv0:"emo" ~path:(a ^ ":/usr/bin:/bin")
        in
        Alcotest.(check int) "no conflict" 0 (List.length found));
    tc "a run named emo conflicts on two emo" (fun () ->
        let a =
          path_fixture "stop-a" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        let b =
          path_fixture "stop-b" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        Unix.chmod (Filename.concat a "emo") 0o755;
        Unix.chmod (Filename.concat b "emo") 0o755;
        let found = Emo_cli.path_conflicts ~argv0:"emo" ~path:(a ^ ":" ^ b) in
        Alcotest.(check int) "both named" 2 (List.length found);
        let message = Emo_cli.path_guard_message found in
        Alcotest.(check bool)
          "names the count" true
          (contains message "2 binaries");
        Alcotest.(check bool)
          "names both paths" true
          (contains message (Filename.concat a "emo")
          && contains message (Filename.concat b "emo"));
        Alcotest.(check bool)
          "marks the one that would run" true
          (contains message "it would run");
        Alcotest.(check bool)
          "marks the shadowed one" true
          (contains message "shadowed");
        Alcotest.(check bool)
          "says how to fix it" true
          (contains message "order PATH so the one you mean comes first"));
    tc "the message paints the running emo red and the shadowed one yellow"
      (fun () ->
        let a =
          path_fixture "paint-a" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        let b =
          path_fixture "paint-b" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        Unix.chmod (Filename.concat a "emo") 0o755;
        Unix.chmod (Filename.concat b "emo") 0o755;
        let found = Emo_cli.path_conflicts ~argv0:"emo" ~path:(a ^ ":" ^ b) in
        let colored = Emo_cli.path_guard_message ~color:true found in
        Alcotest.(check bool)
          "the running one is red" true
          (contains colored ("\027[1;31m" ^ Filename.concat a "emo"));
        Alcotest.(check bool)
          "the shadowed one is yellow" true
          (contains colored ("\027[33m" ^ Filename.concat b "emo"));
        (* Plain when piped: the same message with no escape at all. *)
        let plain = Emo_cli.path_guard_message found in
        Alcotest.(check bool)
          "no escape without color" false (contains plain "\027["));
    tc "a run invoked by another name is never ambiguous" (fun () ->
        let a =
          path_fixture "exe-a" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        let b =
          path_fixture "exe-b" (fun d ->
              write_file (Filename.concat d "emo") "#!/bin/sh\n")
        in
        Unix.chmod (Filename.concat a "emo") 0o755;
        Unix.chmod (Filename.concat b "emo") 0o755;
        let found =
          Emo_cli.path_conflicts ~argv0:"emo.exe" ~path:(a ^ ":" ^ b)
        in
        Alcotest.(check int)
          "emo.exe by path passes despite the pair" 0 (List.length found));
  ]

let doctor_tests =
  [
    tc "doctor reports every target and exits healthy" (fun () ->
        let buf = Buffer.create 512 in
        let code = Emo_cli.doctor ~emit:(Buffer.add_string buf) in
        let text = Buffer.contents buf in
        Alcotest.(check int) "exit" 0 code;
        Alcotest.(check bool)
          "embedded stdlib" true
          (contains text "stdlib: embedded");
        List.iter
          (fun name ->
            Alcotest.(check bool) ("reports " ^ name) true (contains text name))
          [ "c:"; "typescript:"; "beam:"; "wasm:" ];
        Alcotest.(check bool)
          "the wasm line names the run path or the no-tools story" true
          (contains text "emo run --target wasm"
          || contains text "no external tools"));
  ]

(* ---- man: the manual pages the binary carries ---- *)

let man_tests =
  [
    tc "lists every bundled page" (fun () ->
        let page = Emo_cli.Man.list_page () in
        List.iter
          (fun name ->
            Alcotest.(check bool) ("lists " ^ name) true (contains page name))
          [
            "json";
            "yaml";
            "toml";
            "stdlib";
            "websocket";
            "syntax";
            "type-system";
            "concurrency";
            "tour";
            "Array";
            "ArrayBuilder";
            "Atomic";
            "Box";
            "Bytes";
            "List";
            "Map";
            "Tuple";
          ]);
    tc "the listing keeps the three shelves apart" (fun () ->
        let page = Emo_cli.Man.list_page () in
        let at needle =
          let n = String.length page and m = String.length needle in
          let rec go i =
            if i + m > n then None
            else if String.sub page i m = needle then Some i
            else go (i + 1)
          in
          match go 0 with
          | Some i -> i
          | None -> Alcotest.fail ("the listing does not carry " ^ needle)
        in
        let entry name = "       " ^ name ^ "  " in
        List.iter
          (fun (a, b) ->
            Alcotest.(check bool) (a ^ " comes before " ^ b) true (at a < at b))
          [
            ("STANDARD LIBRARY", entry "json");
            (entry "json", "INTRODUCTION");
            ("INTRODUCTION", entry "syntax");
            (entry "syntax", "CORE STRUCTURES");
            ("CORE STRUCTURES", entry "ArrayBuilder");
            (entry "ArrayBuilder", "SEE ALSO");
          ]);
    tc "renders a package's reference" (fun () ->
        match Emo_cli.Man.find "json" with
        | None -> Alcotest.fail "the json page is not in the binary"
        | Some found ->
            let page = Emo_cli.Man.page_text found in
            List.iter
              (fun text ->
                Alcotest.(check bool)
                  ("renders " ^ text) true (contains page text))
              [
                "JSON(3)";
                "NAME";
                "json — JSON decode and encode";
                "deps { \"json\" = \"0.1.0\" }";
                "import \"json\"";
                "DECODE";
                "def decode(text String) (R, Json)";
              ]);
    tc "renders a language page the same way" (fun () ->
        let renders name heading =
          match Emo_cli.Man.find name with
          | None -> Alcotest.fail ("the " ^ name ^ " page is not in the binary")
          | Some found ->
              let page = Emo_cli.Man.page_text found in
              List.iter
                (fun text ->
                  Alcotest.(check bool)
                    ("renders " ^ text) true (contains page text))
                [
                  heading;
                  "Emo Language";
                  "NAME";
                  name ^ " — ";
                  "DESCRIPTION";
                  "SEE ALSO";
                ];
              Alcotest.(check bool)
                "a language page has no synopsis" false
                (contains page "SYNOPSIS")
        in
        renders "syntax" "SYNTAX(7)";
        renders "Box" "BOX(7)");
    tc "a structure is read by its type's spelling alone" (fun () ->
        List.iter
          (fun name ->
            Alcotest.(check bool)
              (name ^ " names no page") true
              (Emo_cli.Man.find name = None))
          [
            "array";
            "array_builder";
            "atomic";
            "box";
            "list";
            "map";
            "string";
            "tuple";
          ];
        match (Emo_cli.Man.find "Bytes", Emo_cli.Man.find "bytes") with
        | Some structure, Some package ->
            Alcotest.(check bool)
              "Bytes is the structure" true
              (contains structure.markdown "# Bytes");
            Alcotest.(check bool)
              "bytes is the package" true
              (contains package.markdown "# The `bytes` Package")
        | Some _, None -> Alcotest.fail "the bytes package is not in the binary"
        | None, _ -> Alcotest.fail "the Bytes structure is not in the binary");
    tc "serves a page's markdown as written" (fun () ->
        let opens name opening =
          match Emo_cli.Man.find name with
          | None -> Alcotest.fail ("the " ^ name ^ " page is not in the binary")
          | Some found ->
              Alcotest.(check bool)
                ("the " ^ name ^ " page's opening")
                true
                (contains found.markdown opening)
        in
        opens "tour" "# A tour of Emo";
        opens "Box" "# Box\n\n`Box` is the language's one mutable cell");
    tc "the listing carries each structure's opening sentence" (fun () ->
        let page = Emo_cli.Man.list_page () in
        Alcotest.(check bool)
          "the builder, from what its sentence says about the name" true
          (contains page "ArrayBuilder  grows an Array one element at a time"));
    tc "an unknown name has no page" (fun () ->
        Alcotest.(check bool)
          "no entry" true
          (Emo_cli.Man.find "no-such-page" = None));
    tc "the pager takes MANPAGER, then PAGER, then the default" (fun () ->
        let pager_is ?(manpager = None) ?(pager = None) ?(term = Some "xterm")
            expected =
          Alcotest.(check (option string))
            (match expected with Some p -> p | None -> "no pager")
            expected
            (Emo_cli.Man.pager_of ~manpager ~pager ~term)
        in
        pager_is ~manpager:(Some "cat") ~pager:(Some "more") (Some "cat");
        pager_is ~manpager:(Some "") ~pager:(Some "more") (Some "more");
        pager_is ~pager:(Some "cat") (Some "cat");
        pager_is ~term:None None;
        pager_is ~term:(Some "dumb") None;
        (* the default is less where less is installed, as on a terminal *)
        if Emo_cli.Man.command_available "less" then begin
          pager_is (Some "less -F -X");
          (* a pager that cannot run is no setting: the default stands in *)
          pager_is ~pager:(Some "/no/such/pager") (Some "less -F -X")
        end);
  ]

(* ---- test: the `emo test` subcommand (step 46) ---- *)

(* The manifest comes first, so a caller that supplies its own still
   wins. *)
let write_fixture_project name files =
  let dir = Filename.concat scratch name in
  if Sys.file_exists dir then Emo_project.remove_tree dir;
  Unix.mkdir dir 0o755;
  List.iter
    (fun (rel, source) ->
      let path = Filename.concat dir rel in
      let parent = Filename.dirname path in
      if not (Sys.file_exists parent) then Unix.mkdir parent 0o755;
      let oc = open_out_bin path in
      output_string oc source;
      close_out oc)
    (("package.emo", default_manifest) :: files);
  dir

let add_main =
  ("main.emo", "def add(a Int64, b Int64) Int64 {\n  return a + b\n}\n")

let test_cmd_tests =
  [
    tc "a passing project exits 0" (fun () ->
        let dir =
          write_fixture_project "test-cmd-pass"
            [
              add_main;
              ( "test/arith.emo",
                "def test_add() {\n  expect_equal(3, main.add(1, 2))\n}\n" );
            ]
        in
        Alcotest.(check int)
          "exit" 0
          (in_dir dir (fun () ->
               Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                 ~fail_fast:false)));
    tc "a failing assertion exits 1" (fun () ->
        let dir =
          write_fixture_project "test-cmd-fail"
            [
              add_main;
              ( "test/arith.emo",
                "def test_add() {\n  expect_equal(4, main.add(1, 2))\n}\n" );
            ]
        in
        Alcotest.(check int)
          "exit" 1
          (in_dir dir (fun () ->
               Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                 ~fail_fast:false)));
    tc "a static error in a test module exits 65" (fun () ->
        let dir =
          write_fixture_project "test-cmd-static"
            [
              add_main;
              ("test/broken.emo", "def test_x() {\n  println(nope)\n}\n");
            ]
        in
        Alcotest.(check int)
          "exit" 65
          (in_dir dir (fun () ->
               Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                 ~fail_fast:false)));
    tc "a project without test/ exits 0" (fun () ->
        let dir = write_fixture_project "test-cmd-none" [ add_main ] in
        Alcotest.(check int)
          "exit" 0
          (in_dir dir (fun () ->
               Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                 ~fail_fast:false)));
    tc "the scaffold's own test passes" (fun () ->
        let dir = Filename.concat scratch "scaffold_test" in
        if Sys.file_exists dir then Emo_project.remove_tree dir;
        Alcotest.(check int) "scaffold" 0 (Emo_cli.scaffold ~path:dir);
        Alcotest.(check bool)
          "the scaffold ships a test" true
          (Sys.file_exists (Filename.concat dir "test/greet.emo"));
        Alcotest.(check int)
          "emo test" 0
          (in_dir dir (fun () ->
               Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                 ~fail_fast:false)));
  ]

let check_tests =
  [
    tc "a manifest is checked as a manifest, not as a module" (fun () ->
        let dir =
          write_fixture_project "check-manifest"
            [
              ( "package.emo",
                {|package {
  name = "local/demo"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "float" = "0.1.0"
  }
}|}
              );
            ]
        in
        Alcotest.(check int)
          "exit" 0
          (in_dir dir (fun () ->
               Emo_cli.check_file ~target:None ~file:"package.emo" ~color:false
                 ~error_limit:20)));
    tc "a malformed manifest reports its manifest error" (fun () ->
        let dir =
          write_fixture_project "check-manifest-bad"
            [
              ( "package.emo",
                {|package {
  name = "local/demo"
  version = "0.1.0"
  targets = ["c"]

  deps {
    float = "0.1.0"
  }
}|}
              );
            ]
        in
        Alcotest.(check int)
          "exit" 65
          (in_dir dir (fun () ->
               Emo_cli.check_file ~target:None ~file:"package.emo" ~color:false
                 ~error_limit:20)));
    tc "a module const call checks callability like a local const" (fun () ->
        let lib = "const sig = 15\nconst twice = -> (x Int64) { return x * 2 }\n" in
        let run main =
          let dir =
            write_fixture_project "check-module-const-call"
              [ ("lib.emo", lib); ("main.emo", main) ]
          in
          in_dir dir (fun () ->
              Emo_cli.check_file ~target:None ~file:"main.emo" ~color:false
                ~error_limit:20)
        in
        Alcotest.(check int) "non-callable const" 65 (run "println(lib.sig())\n");
        Alcotest.(check int)
          "callable const" 0
          (run "println(lib.twice(21))\n"));
    tc "a riscv64-only package checks clean by default and under riscv64"
      (fun () ->
        let dir =
          write_fixture_project "check-riscv64-default"
            [
              ( "package.emo",
                {|package {
  name = "local/metalapp"
  version = "0.1.0"
  targets = ["riscv64"]

  deps {
    "syscall" = "0.1.0"
  }
}
|}
              );
              ( "main.emo",
                "import \"syscall\"\ndef quit() Void {\n  syscall.exit(0)\n}\n"
              );
            ]
        in
        in_dir dir (fun () ->
            Alcotest.(check int)
              "default exit" 0
              (Emo_cli.check_file ~target:None ~file:"main.emo" ~color:false
                 ~error_limit:20);
            Alcotest.(check int)
              "riscv64 exit" 0
              (Emo_cli.check_file ~target:(Some "riscv64") ~file:"main.emo"
                 ~color:false ~error_limit:20);
            Alcotest.(check int)
              "c exit" 65
              (Emo_cli.check_file ~target:(Some "c") ~file:"main.emo"
                 ~color:false ~error_limit:20);
            Alcotest.(check int)
              "unknown target exit" 65
              (Emo_cli.check_file ~target:(Some "bogus") ~file:"main.emo"
                 ~color:false ~error_limit:20)));
  ]

(* ---- the checker's warning (W4001, 2026-12-05) ---- *)

(* What a command writes to stderr while [f] runs: the channel is turned
   onto a scratch file for the call and read back once it is flushed. *)
let capture_stderr (f : unit -> 'a) : 'a * string =
  let path = Filename.concat scratch "stderr.capture" in
  let saved = Unix.dup Unix.stderr in
  let oc =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o644
  in
  Unix.dup2 oc Unix.stderr;
  let restore () =
    flush stderr;
    Unix.dup2 saved Unix.stderr;
    Unix.close oc;
    Unix.close saved
  in
  let result = Fun.protect ~finally:restore f in
  let ic = open_in_bin path in
  let text = really_input_string ic (in_channel_length ic) in
  close_in ic;
  (result, text)

(* A result tuple bound whole to one name: the program is well-typed and
   runs, and every command reports the warning without failing. *)
let warned_source =
  {|def connect() (R, String) {
  return (R.ok, "conn")
}

const x = connect()
println(x)
|}

let warning_tests =
  [
    tc "`emo check` passes with the warning on stderr" (fun () ->
        let dir =
          write_fixture_project "warn-check" [ ("main.emo", warned_source) ]
        in
        let code, err =
          in_dir dir (fun () ->
              capture_stderr (fun () ->
                  Emo_cli.check_file ~target:None ~file:"main.emo" ~color:false
                    ~error_limit:20))
        in
        Alcotest.(check int) "exit" 0 code;
        Alcotest.(check bool)
          "names the call, the tuple, and the name" true
          (contains err
             "warning[W4001]: `connect()` returns a result tuple (R, String), \
              but only one name, `x`, is bound to it");
        Alcotest.(check bool) "no error" false (contains err "error["));
    tc "a warning beside an error still fails the check" (fun () ->
        let dir =
          write_fixture_project "warn-check-error"
            [ ("main.emo", warned_source ^ "\nprintln(1 + \"a\")\n") ]
        in
        let code, err =
          in_dir dir (fun () ->
              capture_stderr (fun () ->
                  Emo_cli.check_file ~target:None ~file:"main.emo" ~color:false
                    ~error_limit:20))
        in
        Alcotest.(check int) "exit" 65 code;
        Alcotest.(check bool) "the warning" true (contains err "warning[W4001]");
        Alcotest.(check bool) "the error" true (contains err "error[E4004]"));
    tc "a warning does not stop `emo run`" (fun () ->
        let dir =
          write_fixture_project "warn-run" [ ("main.emo", warned_source) ]
        in
        let code, err =
          in_dir dir (fun () ->
              capture_stderr (fun () ->
                  Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
        in
        Alcotest.(check int) "exit" 0 code;
        Alcotest.(check bool) "the warning" true (contains err "warning[W4001]"));
    tc "a warning does not stop `emo test`" (fun () ->
        let dir =
          write_fixture_project "warn-test"
            [
              add_main;
              ( "test/held.emo",
                {|def connect() (R, String) {
  return (R.ok, "conn")
}

def test_held() {
  const x = connect()
  expect_equal(2, x.length())
}
|}
              );
            ]
        in
        let code, err =
          in_dir dir (fun () ->
              capture_stderr (fun () ->
                  Emo_cli.run_tests_cmd ~color:false ~error_limit:20
                    ~fail_fast:false))
        in
        Alcotest.(check int) "exit" 0 code;
        Alcotest.(check bool) "the warning" true (contains err "warning[W4001]"));
  ]

(* ---- manifest as an entry: run and build refuse it (step 11) ---- *)

let manifest_entry_tests =
  let project name =
    write_fixture_project name
      [
        ( "package.emo",
          {|package {
  name = "local/demo"
  version = "0.1.0"
  targets = ["c"]
  deps {}
}|}
        );
        ("main.emo", "println(\"hello\")\n");
      ]
  in
  [
    tc "run refuses a manifest, and runs the module beside it" (fun () ->
        let dir = project "entry-manifest-run" in
        Alcotest.(check int)
          "exit" 66
          (Emo_cli.run_file
             ~file:(Filename.concat dir "package.emo")
             ~color:false ~error_limit:20);
        Alcotest.(check int)
          "exit" 0
          (in_dir dir (fun () ->
               Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20)));
    tc "build refuses a manifest, and builds the module beside it" (fun () ->
        let dir = project "entry-manifest-build" in
        Alcotest.(check int)
          "exit" 66
          (in_dir dir (fun () ->
               Emo_cli.build_file ~entry:"package.emo" ~output:"manifest-entry"
                 ~cclibs:[] ~native:Emo_project.no_native_inputs ~target:"wasm"
                 ~profile:"kernel" ~wasi:false));
        Emo_test_support.check_build ~label:"manifest-entry wasm build"
          (fun () ->
            in_dir dir (fun () ->
                Emo_cli.build_file ~entry:"main.emo" ~output:"manifest-entry"
                  ~cclibs:[] ~native:Emo_project.no_native_inputs ~target:"wasm"
                  ~profile:"kernel" ~wasi:false)));
  ]

(* A built artifact reaches the caller through one copy out of the build
   directory. When that copy fails — the output exists and is read-only —
   the build fails and names the file: it used to print `built` and answer
   0 with the old file standing, and `@ts_golden` ran a stale emission
   that way under dune's sandbox (2026-12-06). *)
let build_delivery_tests =
  [
    tc "a copy that cannot reach its output fails the build" (fun () ->
        let entry = scratch_entry "build-readonly-output" {|println("hi")|} in
        let out = Filename.concat (Filename.dirname entry) "out.ts" in
        (try Unix.chmod out 0o644 with Unix.Unix_error _ -> ());
        write_file out "stale\n";
        Unix.chmod out 0o444;
        let exit_code, err =
          Fun.protect
            ~finally:(fun () -> Unix.chmod out 0o644)
            (fun () ->
              capture_stderr (fun () ->
                  in_dir (Filename.dirname entry) (fun () ->
                      Emo_cli.build_file ~entry:"main.emo" ~output:"out.ts"
                        ~cclibs:[] ~native:Emo_project.no_native_inputs
                        ~target:"typescript" ~profile:"kernel" ~wasi:false)))
        in
        Alcotest.(check int) "exit" 70 exit_code;
        Alcotest.(check bool)
          "the message names the output" true
          (contains err "emo build: could not write `out.ts`");
        Alcotest.(check string)
          "the old file is left as it was" "stale\n" (read_file out));
    tc "concurrent delivery over a running executable stays whole" (fun () ->
        let dir = Filename.concat scratch "atomic-deliver" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        let cache_file = Filename.concat dir "cached-artifact" in
        let out = Filename.concat dir "live-artifact" in
        let put_script path text =
          write_file path text;
          Unix.chmod path 0o755
        in
        put_script cache_file "#!/bin/sh\necho v1\n";
        Emo_cli.deliver ~output:out cache_file;
        Alcotest.(check int)
          "executable mode survives" 0o755
          ((Unix.stat out).Unix.st_perm land 0o777);
        (* Readers execute the delivered file in a loop while writers
           swap the cache entry and deliver over it repeatedly: an
           in-place truncate-and-copy would either ETXTBSY or run a
           half-written script. *)
        let stop_at = Unix.gettimeofday () +. 1.5 in
        let readers =
          List.init 4 (fun _ ->
              match Unix.fork () with
              | 0 ->
                  let ok = ref true in
                  while Unix.gettimeofday () < stop_at do
                    let o, _, st = run_cmd (Filename.quote out) in
                    if st <> Unix.WEXITED 0 || (o <> "v1\n" && o <> "v2\n") then
                      ok := false
                  done;
                  Unix._exit (if !ok then 0 else 1)
              | pid -> pid)
        in
        let rec write_loop n =
          if Unix.gettimeofday () < stop_at then begin
            let tag = if n mod 2 = 0 then "v1" else "v2" in
            put_script cache_file (Printf.sprintf "#!/bin/sh\necho %s\n" tag);
            Emo_cli.store_cache ~src:cache_file
              ~cache_file:(cache_file ^ ".store");
            Emo_cli.deliver ~output:out (cache_file ^ ".store");
            write_loop (n + 1)
          end
        in
        write_loop 0;
        List.iter
          (fun pid ->
            let _, st = Unix.waitpid [] pid in
            Alcotest.(check int)
              "reader survived every swap" 0
              (match st with Unix.WEXITED n -> n | _ -> 1))
          readers;
        let entries = Array.to_list (Sys.readdir dir) in
        Alcotest.(check bool)
          "no temporary siblings left behind" false
          (List.exists (fun n -> contains n ".tmp-") entries));
    tc "concurrent builds of different entries keep their own sources"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let dir = Filename.concat scratch "concurrent-builds" in
        if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
        write_file (Filename.concat dir "package.emo") default_manifest;
        write_file (Filename.concat dir "first.emo") {|println("first")|};
        write_file (Filename.concat dir "second.emo") {|println("second")|};
        let out_first = Filename.concat dir "out-first" in
        let out_second = Filename.concat dir "out-second" in
        let write_log path text =
          let oc = open_out_bin path in
          output_string oc text;
          close_out oc
        in
        let build_child entry output =
          flush stdout;
          flush stderr;
          match Unix.fork () with
          | 0 ->
              let result, out, err =
                Emo_test_support.capture_io_result (fun () ->
                    in_dir dir (fun () ->
                        Emo_cli.build_file ~entry ~output ~cclibs:[]
                          ~native:Emo_project.no_native_inputs ~target:"c"
                          ~profile:"kernel" ~wasi:false))
              in
              let code =
                match result with
                | Ok code ->
                    if code <> 0 then
                      write_log (output ^ ".log")
                        (Printf.sprintf
                           "exit %d\n--- stdout ---\n%s\n--- stderr ---\n%s"
                           code out err);
                    code
                | Error exn ->
                    write_log (output ^ ".log")
                      (Printf.sprintf "exception: %s\n%s"
                         (Printexc.to_string exn) err);
                    70
              in
              Unix._exit code
          | pid -> pid
        in
        let pid_first = build_child "first.emo" out_first in
        let pid_second = build_child "second.emo" out_second in
        let wait_status pid =
          match snd (Unix.waitpid [] pid) with
          | Unix.WEXITED code -> code
          | _ -> 1
        in
        let codes = (wait_status pid_first, wait_status pid_second) in
        let check_build_code label output code =
          if code <> 0 then
            let log_path = output ^ ".log" in
            let log =
              if Sys.file_exists log_path then read_file log_path
              else "(no log)"
            in
            Alcotest.failf "%s: build exit %d\n%s" label code log
        in
        check_build_code "first build" out_first (fst codes);
        check_build_code "second build" out_second (snd codes);
        check_run "first binary" (run_cmd (Filename.quote out_first)) "first\n";
        check_run "second binary"
          (run_cmd (Filename.quote out_second))
          "second\n";
        let build_entries =
          Array.to_list (Sys.readdir (Filename.concat dir ".emo-build"))
        in
        Alcotest.(check bool)
          "the fixed-name main.c copy is published" true
          (contains
             (read_file (Filename.concat dir ".emo-build/main.c"))
             "#include \"emo_c_runtime.h\"");
        Alcotest.(check bool)
          "no temporary scratch files or directories left behind" false
          (List.exists (fun n -> contains n ".tmp-") build_entries));
  ]

(* The defects CHECK.md recorded and their fixes: a message sent on
   typescript arrives as a snapshot, an Int64 pattern literal compares as
   a big integer, a String on typescript is counted in UTF-8 bytes, a
   `for` loop in a class `init` keeps its value on beam, and a module-level
   `var` counts and reads on the compiled targets. *)
let cross_target_tests =
  [
    tc "a message on typescript arrives as a snapshot" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "cross-ts-send" c_send_snapshot_source in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "1\n99\n");
    tc "a message on wasm arrives as a snapshot" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        (* the wasm twin of the send above: the receive parks the entry,
           so it trails the body and the sender's side prints first *)
        let entry =
          scratch_entry "cross-wasm-send"
            {|
def reader(reply_to Pid) {
  receive {
    b then {
      reply_to <- b.read()
      halt()
    }
  }
}

const box = Box.new(1)
const r = do reader(self_pid())
r <- box
box.replace(99)
println(box.read())
receive {
  v then { println(v) }
}
|}
        in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "99\n1\n");
    tc "every mutable kind in a message on wasm arrives rebuilt" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        (* the snapshot reaches inside the Map: the sender's post-send
           writes — the replaced key in place, the new key, the list
           push, the builder push, the byte set — stay on its side, and
           the echoed copy keeps its insertion order *)
        let entry =
          scratch_entry "cross-wasm-send-kinds"
            {|
def echo(reply_to Pid) {
  receive {
    msg then {
      reply_to <- msg
      halt()
    }
  }
}

const m = { "a": 1, "b": 2, "c": 3 }
const l = List.new([10, 20])
const b = ArrayBuilder.new()
b.push(30)
const bytes = Bytes.new(3)
bytes.set(0, 65)
const msg = { "m": m, "l": l, "b": b, "bytes": bytes }
const r = do echo(self_pid())
r <- msg
m.set("a", 99)
m.set("d", 4)
l.push_front(11)
b.push(31)
bytes.set(0, 66)
println(m.get("a"))
println(m.get("d"))
println(l.pop_front())
println(b.length())
receive {
  v then { println(v) }
}
|}
        in
        let out_wasm = Filename.concat (Filename.dirname entry) "main.wasm" in
        check_build_result "build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          "99\n\
           4\n\
           11\n\
           2\n\
           {\"m\": {\"a\": 1, \"b\": 2, \"c\": 3}, \"l\": List[10, 20], \"b\": \
           ArrayBuilder[30], \"bytes\": Bytes[3]}\n");
    tc "typescript compares Int64 case patterns as big integers" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry =
          scratch_entry "cross-ts-int64-case"
            {|def bucket(n Int64) Int64 {
  var out = 0
  for var i = 0; i < n; i = i + 1 {
    case i {
      0 then { out = out + 10 }
      1 then { out = out + 20 }
      default then { out = out + 30 }
    }
  }
  return out
}

def main() {
  println(bucket(3))
}
main()
|}
        in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "60\n");
    tc "typescript counts a String in UTF-8 bytes" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        (* the interpreter's answers: é and × are two bytes each, the
           braille cell three, the emoji four — `length`, `substring`,
           and `index_of` all index the encoding, never JS code units *)
        let entry =
          scratch_entry "cross-ts-utf8-string"
            {|const s = "é×a⣿"
println(s.length())
println(s.substring(0, 2))
println(s.substring(2, 2))
println(s.substring(5, 3))
println(s.index_of("×a"))
println(s.index_of("⣿"))
println(s.index_of("z"))
println("日本語テキスト".length())
println("日本語テキスト".substring(3, 6))
println("a😀b".index_of("b"))
println("abc".substring(1, 2))
|}
        in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "8\né\n×\n⣿\n2\n5\n-1\n21\n本語\n5\nbc\n");
    tc "a direct builtin net call resolves on typescript" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry =
          scratch_entry "cross-ts-net-builtin"
            {|def serve(listener TcpListener) Void {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then {
      case conn.read_line() {
        (R.error, why) then { println("read failed: ${why}") }
        (R.ok, line)   then {
          conn.write("echo: " + line + "\n")
          conn.close()
        }
      }
    }
  }
}

const (R.ok, listener) = emo.net_listen("127.0.0.1", 0)
do serve(listener)
case emo.net_connect("127.0.0.1", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("hello\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }
    }
    conn.close()
    println("done")
  }
}
|}
        in
        let out_ts = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          "echo: hello\ndone\n");
    tc "a for loop in a class init keeps its value on beam" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        skip_unless_beam ();
        let entry =
          scratch_entry "beam-init-loop"
            {|class Grid {
  def init(n Int64) {
    self.n = n
    const out = ArrayBuilder.new()
    for var y = 0; y < n; y = y + 1 {
      out.push(y)
    }
    self.rows = Box.new(out.to_array())
  }
}

def main() {
  const g = Grid.new(3)
  println(g.rows.read())
}
main()
|}
        in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "[0, 1, 2]\n");
    tc "a compiled build leaves the test/ tree out" (fun () ->
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        skip_unless_beam ();
        let entry =
          scratch_entry "beam-excludes-tests"
            {|def main() {
  println("built")
}
main()
|}
        in
        let dir = Filename.dirname entry in
        let test_dir = Filename.concat dir "test" in
        if not (Sys.file_exists test_dir) then Unix.mkdir test_dir 0o755;
        write_file
          (Filename.concat test_dir "arithmetic.emo")
          {|def test_add() {
  expect_equal(2, 1 + 1)
}
|};
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "built\n");
    tc "a module-level var counts and reads on the compiled targets" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry =
          scratch_entry "module-var-compiled"
            {|def main() {
  println(counter.bump())
  println(counter.bump())
  println(counter.count)
}
main()
|}
        in
        let dir = Filename.dirname entry in
        write_file
          (Filename.concat dir "counter.emo")
          {|var count = 0

def bump() Int64 {
  count = count + 1
  return count
}
|};
        let expected = "1\n2\n2\n" in
        (* the interpreter *)
        let out = Buffer.create 64 in
        Emo_eval.set_output (Buffer.add_string out);
        let run_exit =
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () ->
              in_dir dir (fun () ->
                  Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
        in
        Alcotest.(check int) "interpreter exit" 0 run_exit;
        Alcotest.(check string)
          "interpreter output" expected (Buffer.contents out);
        let out_ts = Filename.concat dir "main" in
        check_build_result "typescript build exit" 0
          (build_entry ~target:"typescript" entry out_ts);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out_ts ^ ".ts")))
          expected;
        let out_wasm = Filename.concat dir "mainwasm.wasm" in
        check_build_result "wasm build exit" 0
          (build_entry ~target:"wasm" entry out_wasm);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote out_wasm)))
          expected;
        if beam_enabled && Lazy.force beam_ready then (
          let out_beam = Filename.concat dir "mainapp" in
          check_build_result "beam build exit" 0
            (build_entry ~target:"beam" entry out_beam);
          check_run "beam"
            (run_cmd
               (Printf.sprintf
                  "erl -noshell -pa %s -eval 'mainapp:main(), erlang:halt(0).'"
                  (Filename.quote dir)))
            expected));
  ]

(* The term package (T48.5): line input and key decoding need no
   terminal to be checked — a pipe carries the bytes and the program
   reads them exactly as it would read a keyboard. Raw mode itself is
   the one terminal-only path; this group pins its refusal off a tty,
   and the mode was exercised over a pty while the package was built. *)
let term_manifest =
  {|package {
  name = "local/term_probe"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "term" = "0.1.0"
  }
}
|}

let term_os_manifest =
  {|package {
  name = "local/term_os_probe"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "term" = "0.1.0"
    "os" = "0.1.0"
  }
}
|}

let term_entry ?(manifest = term_manifest) name source =
  let entry = fixture ~manifest (name ^ ".emo") source in
  let bin = Filename.concat (Filename.dirname entry) (name ^ "-c-bin") in
  (entry, bin)

let term_tests =
  let build_term ?(manifest = term_manifest) name source =
    let entry, bin = term_entry ~manifest name source in
    check_build_result "build exit" 0 (build_entry ~target:"c" entry bin);
    bin
  in
  let run_with_input bin input =
    let input_path = Filename.concat (Filename.dirname bin) "stdin" in
    write_file input_path input;
    run_cmd
      (Printf.sprintf "%s < %s" (Filename.quote bin)
         (Filename.quote input_path))
  in
  [
    tc "term keeps the line terminator, so an empty line is not end of input"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let bin =
          build_term "term-lines"
            {|import "term"

def show(r (R, String)) {
  case r {
    (R.ok, line) then { println("ok[${line}]") }
    (R.error, why) then { println("err[${why}]") }
  }
}

def main() {
  show(term.read_line())
  show(term.read_line())
  show(term.read_line())
  show(term.read_line())
}
main()
|}
        in
        check_run "term lines"
          (run_with_input bin "alpha\n\nbeta")
          "ok[alpha\n]\nok[\n]\nok[beta]\nok[]\n");
    tc "term decodes keys, escape sequences, and UTF-8 from the byte stream"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let bin =
          build_term "term-keys"
            {|import "term"

def name_of(k term.Key) String {
  if k == term.Key.char {
    return "char"
  }
  if k == term.Key.ctrl {
    return "ctrl"
  }
  if k == term.Key.enter {
    return "enter"
  }
  if k == term.Key.tab {
    return "tab"
  }
  if k == term.Key.backspace {
    return "backspace"
  }
  if k == term.Key.escape {
    return "escape"
  }
  if k == term.Key.up {
    return "up"
  }
  if k == term.Key.left {
    return "left"
  }
  if k == term.Key.delete {
    return "delete"
  }
  if k == term.Key.f1 {
    return "f1"
  }
  if k == term.Key.alt {
    return "alt"
  }
  if k == term.Key.eof {
    return "eof"
  }
  return "other"
}

def main() {
  var more = true
  while more {
    const (R.ok, key) = term.read_key()
    println("${name_of(key[0])} ${key[1]}")
    if key[0] == term.Key.eof {
      more = false
    }
  }
}
main()
|}
        in
        check_run "term keys"
          (run_with_input bin
             "a\r\t\127\001\027[A\027[1;5A\027[1;2D\027[3~\027OP\u{00e9}\027x\027")
          "char 97\n\
           enter 0\n\
           tab 0\n\
           backspace 0\n\
           ctrl 1\n\
           up 0\n\
           up 2\n\
           left 1\n\
           delete 0\n\
           f1 0\n\
           char 233\n\
           alt 120\n\
           escape 0\n\
           eof 0\n");
    tc "term reports data failures as values and refuses raw mode off a tty"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let bin =
          build_term "term-errors"
            {|import "term"

def say(label String, r (R, Int64)) {
  case r {
    (R.ok, n) then { println("${label} ok ${n}") }
    (R.error, why) then { println("${label} ${why}") }
  }
}

def main() {
  println("tty ${term.is_tty()}")
  say("raw", term.enable_raw())
  say("restore", term.restore())
  case term.size() {
    (R.ok, dims) then { println("size ${dims[0]}x${dims[1]}") }
    (R.error, why) then { println("size ${why.starts_with("term: size:")}") }
  }
  const (R.ok, key) = term.read_key()
  println("key ${key[0] == term.Key.eof}")
}
main()
|}
        in
        check_run "term errors" (run_with_input bin "")
          "tty false\n\
           raw term: enable_raw: not a terminal\n\
           restore ok 0\n\
           size true\n\
           key true\n");
    tc "term decodes X10 mouse reports, paste runs, and modified keys"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let bin =
          build_term "term-events"
            {|import "term"

def key_name(k term.Key) String {
  if k == term.Key.char {
    return "char"
  }
  if k == term.Key.up {
    return "up"
  }
  if k == term.Key.left {
    return "left"
  }
  if k == term.Key.page_up {
    return "page_up"
  }
  if k == term.Key.eof {
    return "eof"
  }
  return "other"
}

def event_line(e term.Event) String {
  if e.kind() == term.EventKind.key {
    return "key ${key_name(e.key())} ${e.code()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.mouse_down {
    return "down ${e.button()} ${e.x()} ${e.y()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.mouse_up {
    return "up ${e.button()} ${e.x()} ${e.y()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.mouse_move {
    return "move ${e.button()} ${e.x()} ${e.y()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.wheel_up {
    return "wheel-up ${e.x()} ${e.y()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.wheel_down {
    return "wheel-down ${e.x()} ${e.y()} ${e.mods()}"
  }
  if e.kind() == term.EventKind.paste {
    return "paste [${e.text()}]"
  }
  if e.kind() == term.EventKind.resize {
    return "resize ${e.x()} ${e.y()}"
  }
  return "tick"
}

def main() {
  var more = true
  while more {
    case term.read_event() {
      (R.ok, e) then { println(event_line(e)) }
      (R.error, _) then {
        more = false
        println("end")
      }
    }
  }
}
main()
|}
        in
        check_run "term events"
          (run_with_input bin
             "\027[1;5A\027[1;2D\027[5;6~\027[<0;10;5M\027[<0;10;5m\027[<35;12;7M\027[<64;3;4M\027[<4;2;3M\027[M\032\037\035\027[M\096\035\034\027[M\036\034\034\027[M\035\034\034\027[200~paste!\027[201~x")
          "key up 2 2\n\
           key left 1 1\n\
           key page_up 3 3\n\
           down 0 9 4 0\n\
           up 0 9 4 0\n\
           move 0 11 6 0\n\
           wheel-up 2 3 0\n\
           down 0 1 2 1\n\
           down 0 4 2 0\n\
           wheel-up 2 1 0\n\
           down 0 1 1 1\n\
           up 0 1 1 0\n\
           paste [paste!]\n\
           key char 120 0\n\
           end\n");
    tc "term delivers SIGWINCH as a resize event" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let bin =
          build_term ~manifest:term_os_manifest "term-winch"
            {|import "term"
import "os"

def main() {
  case term.poll_event(0) {
    (R.ok, e) then { println("first tick ${e.kind() == term.EventKind.tick}") }
    (R.error, why) then { println("first error ${why}") }
  }
  case os.kill(os.getpid(), 28) {
    (R.ok, _) then { }
    (R.error, why) then { println("kill error ${why}") }
  }
  case term.poll_event(500) {
    (R.ok, e) then {
      println("second resize ${e.kind() == term.EventKind.resize} ${e.x()} ${e.y()}")
    }
    (R.error, why) then { println("second error ${why}") }
  }
}
main()
|}
        in
        check_run "term winch" (run_with_input bin "")
          "first error term: poll_event: end of input\nsecond resize true 0 0\n");
  ]

(* T48.2 and T48.3's shared invariant: a program the interpreter runs has
   one answer on every hosted target. `check_hosted` builds the same entry
   for each of them, runs what the build produced, and holds the bytes
   against the interpreter's line; a target whose host is missing is
   skipped rather than failed. *)
let check_hosted ?(files = []) name source expected =
  let entry = scratch_entry name source in
  let dir = Filename.dirname entry in
  List.iter
    (fun (file, text) -> write_file (Filename.concat dir file) text)
    files;
  let target which output run =
    match build_entry ~target:which entry (Filename.concat dir output) with
    | 0 -> check_run which (run ()) expected
    | n -> Alcotest.failf "%s build exited %d\n%s" which n !last_build_log
  in
  if Lazy.force cc_available then
    target "c" "app-c" (fun () ->
        run_cmd (Filename.quote (Filename.concat dir "app-c")));
  if Lazy.force node_available then begin
    target "typescript" "app-ts" (fun () ->
        run_cmd ("node " ^ Filename.quote (Filename.concat dir "app-ts.ts")));
    target "wasm" "app.wasm" (fun () ->
        run_cmd
          (Printf.sprintf "node %s %s"
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote (Filename.concat dir "app.wasm"))))
  end;
  if beam_enabled && Lazy.force beam_ready then
    target "beam" "app" (fun () ->
        run_cmd
          (Printf.sprintf
             "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
             (Filename.quote dir)))

(* The mixed-kind refusal is one sentence on every target (the width
   rule's text half, closed 2026-11-25). Each kind arrives as a mailbox
   binding, so the checker cannot refuse the pair and the runtime must —
   and it answers the interpreter's own words: the operator, the rule,
   both kinds. Each target keeps its envelope: c and beam print `runtime
   error: …` and exit 70, typescript `error[E3010]: uncaught exception:
   …` and exit 70 (it printed the sentence and exited 0 before), wasm
   `ABORT: …` and exit 1, the metal `emo runtime: …` and exit 70 — the
   image used to power QEMU off with the refusal and the emulator
   reported a clean 0; the refusal is the run's outcome now. Three rows:
   the addition the ledger named; `>`, compared as a swapped `<` on c and
   the metal, which read the operator and the order backwards; and a
   unary `-`, which met a JS TypeError on typescript and answered a bare
   -1 on the metal. *)
let mixed_kind_rows =
  [
    ( "add",
      {|self_pid() <- (7, 7.5, Byte.from_int64(3), "s", true)
receive {
  (i, f, b, s, t) then {
    println(i + f)
  }
}
|},
      "operator `+` expects two numbers or two strings, got Int64 and Float64"
    );
    ( "order",
      {|self_pid() <- (7, 7.5, Byte.from_int64(3), "s", true)
receive {
  (i, f, b, s, t) then {
    println(f > b)
  }
}
|},
      "operator `>` expects two numbers, got Float64 and Byte" );
    ( "neg",
      {|self_pid() <- (7, 7.5, Byte.from_int64(3), "s", true)
receive {
  (i, f, b, s, t) then {
    println(-s)
  }
}
|},
      "operator `-` expects a number, got String" );
  ]

let mixed_kind_targets =
  [
    ( "c",
      "runtime error: ",
      70,
      fun () -> if not (Lazy.force cc_available) then Alcotest.skip () );
    ( "typescript",
      "error[E3010]: uncaught exception: ",
      70,
      fun () -> if not (Lazy.force node_available) then Alcotest.skip () );
    ( "wasm",
      "ABORT: ",
      1,
      fun () -> if not (Lazy.force node_available) then Alcotest.skip () );
    ( "beam",
      "runtime error: ",
      70,
      fun () ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip () );
    ( "riscv64",
      "emo runtime: ",
      70,
      fun () -> if not (Lazy.force riscv64_available) then Alcotest.skip () );
  ]

let cross_target_refusal_tests =
  List.concat_map
    (fun (target, prefix, code, available) ->
      List.map
        (fun (row, source, sentence) ->
          tc
            (Printf.sprintf
               "a mixed pair refuses in the interpreter's words on %s: %s"
               target row) (fun () ->
              available ();
              let entry =
                scratch_entry (Printf.sprintf "mixed-%s-%s" target row) source
              in
              let dir = Filename.dirname entry in
              let out = Filename.concat dir "app" in
              check_build_result "build exit" 0 (build_entry ~target entry out);
              let text, status =
                match target with
                | "c" ->
                    let _, err, status = run_cmd (Filename.quote out) in
                    (err, status)
                | "typescript" ->
                    let _, err, status =
                      run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
                    in
                    (err, status)
                | "wasm" ->
                    let _, err, status =
                      run_cmd
                        (Printf.sprintf "node %s %s"
                           (Filename.quote (Lazy.force wasm_runner_path))
                           (Filename.quote (out ^ ".wasm")))
                    in
                    (err, status)
                | "beam" ->
                    let _, err, status =
                      run_cmd
                        (Printf.sprintf
                           "erl -noshell -pa %s -eval 'app:main(), \
                            erlang:halt(0).'"
                           (Filename.quote dir))
                    in
                    (err, status)
                | "riscv64" ->
                    let serial, _, status =
                      run_cmd
                        (Printf.sprintf
                           "qemu-system-riscv64 -machine virt -nographic \
                            -kernel %s"
                           (Filename.quote (out ^ ".elf")))
                    in
                    (riscv64_payload serial, status)
                | _ -> assert false
              in
              Alcotest.(check bool)
                "the sentence in the target's envelope" true
                (contains text (prefix ^ sentence));
              match status with
              | Unix.WEXITED n -> Alcotest.(check int) "exit" code n
              | Unix.WSIGNALED n ->
                  Alcotest.fail (Printf.sprintf "died on signal %d" n)
              | Unix.WSTOPPED n ->
                  Alcotest.fail (Printf.sprintf "stopped on signal %d" n)))
        mixed_kind_rows)
    mixed_kind_targets

(* The gradual paths the shape tests never learned (2026-11-25): an
   instance that arrives through a mailbox binding has no static class,
   and its field read refused the build with an internal error on wasm
   and the beam; a Map arriving the same way had two doors on wasm and
   refused the other four. Both lower through the runtime now — one
   ref.test on wasm, one pattern on the beam, per class — and a read no
   class can answer refuses with the interpreter's own words: on wasm
   the target's `ABORT: …` and exit 1, on the beam `runtime error: …`
   and exit 70. The interpreter and every other target answered already. *)
let gradual_field_source =
  {|class Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }
}

def worker(boss Pid) {
  boss <- Point.new(x: 3, y: 4)
}

const me = self_pid()
const w = do worker(me)
receive {
  p then {
    println(p.x)
    println(p.y)
  }
}
|}

let gradual_map_source =
  {|def worker(boss Pid) {
  const m = { "a": 1, "b": 2 }
  boss <- m
}

const me = self_pid()
const w = do worker(me)
receive {
  m then {
    println(m.get("a"))
    println(m.length())
    println(m.has("a"))
    println(m.has("zz"))
    println(m.keys())
    println(m.values())
    m.set("c", 3)
    println(m.set("a", 10))
    println(m.remove("b"))
    println(m.remove("zz"))
    println(m)
    println(m.length())
  }
}
|}

let gradual_map_out =
  "1\n\
   2\n\
   true\n\
   false\n\
   [a, b]\n\
   [1, 2]\n\
   {\"a\": 10, \"b\": 2, \"c\": 3}\n\
   {\"a\": 10, \"c\": 3}\n\
   {\"a\": 10, \"c\": 3}\n\
   {\"a\": 10, \"c\": 3}\n\
   2\n"

let gradual_lack_source =
  {|class Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }
}

def worker(boss Pid) {
  boss <- Point.new(x: 3, y: 4)
}

const me = self_pid()
const w = do worker(me)
receive {
  p then {
    println(p.z)
  }
}
|}

(* Builds a scratch entry for [target] and runs the artifact the way the
   goldens do; the answer is (stdout, stderr, status). *)
let gradual_run ~target ~entry ~out () =
  let dir = Filename.dirname entry in
  check_build_result "build exit" 0 (build_entry ~target entry out);
  match target with
  | "wasm" ->
      run_cmd
        (Printf.sprintf "node %s %s"
           (Filename.quote (Lazy.force wasm_runner_path))
           (Filename.quote (out ^ ".wasm")))
  | "beam" ->
      run_cmd
        (Printf.sprintf
           "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
           (Filename.quote dir))
  | _ -> assert false

let cross_target_gradual_tests =
  let wasm_case name source check =
    tc (Printf.sprintf "%s on wasm" name) (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry ("gradual-wasm-" ^ name) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check (gradual_run ~target:"wasm" ~entry ~out ()))
  in
  let beam_case name source check =
    tc (Printf.sprintf "%s on the beam" name) (fun () ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let entry = scratch_entry ("gradual-beam-" ^ name) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check (gradual_run ~target:"beam" ~entry ~out ()))
  in
  let answers expected (out, err, status) =
    check_run "run" (out, err, status) expected
  in
  let refuses prefix sentence code (_out, err, status) =
    Alcotest.(check bool)
      "the interpreter's words in the envelope" true
      (contains err (prefix ^ sentence));
    match status with
    | Unix.WEXITED n -> Alcotest.(check int) "exit" code n
    | Unix.WSIGNALED n -> Alcotest.fail (Printf.sprintf "died on signal %d" n)
    | Unix.WSTOPPED n -> Alcotest.fail (Printf.sprintf "stopped on signal %d" n)
  in
  [
    wasm_case "a sent instance's field reads" gradual_field_source
      (answers "3\n4\n");
    beam_case "a sent instance's field reads" gradual_field_source
      (answers "3\n4\n");
    wasm_case "the gradual Map's whole surface answers" gradual_map_source
      (answers gradual_map_out);
    beam_case "the gradual Map's whole surface answers" gradual_map_source
      (answers gradual_map_out);
    wasm_case "a field no class carries refuses in words" gradual_lack_source
      (refuses "ABORT: " "`Point` has no field `z`" 1);
    beam_case "a field no class carries refuses in words" gradual_lack_source
      (refuses "runtime error: " "`Point` has no field `z`" 70);
  ]

(* The deadlock gate (the scheduler's E3012) on wasm. Every live process
   parked in receive with nothing left to send used to end the program
   in silence — the driver found nobody runnable and returned. It now
   counts the live processes (all of them parked receivers with no
   matching message at that point) and refuses with
   the sentence the interpreter, c, and beam answer, in the
   target's own envelope. The gate stays silent where the program moves
   on for another reason: a sender still able to wake it. *)
let wasm_deadlock_tests =
  let wasm_case dir name source check =
    tc (Printf.sprintf "%s on wasm" name) (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry ("deadlock-wasm-" ^ dir) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check (gradual_run ~target:"wasm" ~entry ~out ()))
  in
  let answers expected (out, err, status) =
    check_run "run" (out, err, status) expected
  in
  let refuses expected sentence (out, err, status) =
    Alcotest.(check string) "output stops at the park" expected out;
    Alcotest.(check bool)
      "the scheduler's sentence in the envelope" true
      (contains err ("ABORT: " ^ sentence));
    match status with
    | Unix.WEXITED 1 -> ()
    | Unix.WEXITED n -> Alcotest.fail (Printf.sprintf "exit %d: %s" n err)
    | Unix.WSIGNALED n -> Alcotest.fail (Printf.sprintf "died on signal %d" n)
    | Unix.WSTOPPED n -> Alcotest.fail (Printf.sprintf "stopped on signal %d" n)
  in
  [
    wasm_case "root"
      "an all-blocked program refuses with the scheduler's sentence"
      {|
println("before")
receive {
  1 then { println("got") }
}
|}
      (refuses "before\n"
         "all 1 waiting processes are blocked; no message will ever arrive");
    wasm_case "three" "the refusal counts every waiting process"
      {|
def waiter(name String) {
  receive {
    1 then { println(name + " got") }
  }
}
const a = do waiter("a")
const b = do waiter("b")
println("spawned")
receive {
  1 then { println("root got") }
}
|}
      (refuses "spawned\n"
         "all 3 waiting processes are blocked; no message will ever arrive");
    wasm_case "sender" "a sender still able to wake it keeps the gate silent"
      {|
def ponger(boss Pid) {
  receive {
    m then { boss <- m + 1 }
  }
}
const me = self_pid()
const p = do ponger(me)
p <- 41
receive {
  n then { println(n) }
}
|}
      (answers "42\n");
  ]

(* Selective receive on wasm (BUG-07): the matcher scans the mailbox for
   the first message any branch accepts, keeps non-matching messages
   queued, and the branch's guard is evaluated once per candidate. *)
let wasm_receive_tests =
  let wasm_case name source expected =
    tc (Printf.sprintf "%s on wasm" name) (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry ("receive-wasm-" ^ name) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_run "wasm" (gradual_run ~target:"wasm" ~entry ~out ()) expected)
  in
  [
    wasm_case "a non-matching head stays queued"
      {|
def take() {
  receive {
    1 then { println("got one") }
  }
}
self_pid() <- 2
self_pid() <- 1
take()
println("root done")
|}
      "got one\nroot done\n";
    wasm_case "a guard scans past a non-matching message"
      {|
def bump(box Box, n Int64) Bool {
  box.replace(box.read() + 1)
  return n > 3
}
def taker(box Box) {
  receive {
    n when bump(box, n) then { println(n) }
  }
}
const box = Box.new(0)
self_pid() <- 1
self_pid() <- 5
self_pid() <- 2
taker(box)
println(box.read())
|}
      "5\n2\n";
    wasm_case "a parked receiver scans the mailbox when woken"
      {|
def child(boss Pid) {
  receive {
    "go" then {
      boss <- 2
      boss <- 7
      boss <- "junk"
    }
  }
}
const c = do child(self_pid())
c <- "go"
receive {
  n when n > 5 then { println(n) }
}
|}
      "7\n";
    (* A closure body's receive handlers are hidden functions numbered
       after the closure's own hidden function; emitting them in
       reverse push order put the handler's `t_numop` function at the
       closure's `ref.func` slot and validation refused the module. *)
    wasm_case "a receive inside an arrow block prints its message"
      {|
const me = self_pid()
me <- 7
const f = -> {
  receive {
    v then { println(v) }
  }
}
f()
|}
      "7\n";
    wasm_case "a receive in an arrow block captures outer bindings"
      {|
def main() {
  const expected = 5
  const limit = 2
  const me = self_pid()
  me <- expected
  const f = -> {
    var total = 0
    for var i = 0; i < limit; i = i + 1 {
      total = total + i
    }
    receive {
      v when v == expected then { println("${v} ${limit} ${total}") }
    }
  }
  f()
}
main()
|}
      "5 2 1\n";
  ]

(* Receive-branch control flow on typescript (BUG-10): a return inside a
   branch returns from the enclosing def (or ends the top-level run), and
   a break/continue crosses the dispatch callback to the enclosing loop. *)
let typescript_receive_tests =
  let ts_case name source expected =
    tc (Printf.sprintf "%s on typescript" name) (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry ("ts-receive-" ^ name) source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        check_run "typescript"
          (run_cmd ("node " ^ Filename.quote (out ^ ".ts")))
          expected)
  in
  [
    ts_case "a bare top-level return ends the run"
      {|
def sender(boss Pid) {
  boss <- 1
}
const me = self_pid()
do sender(me)
receive {
  n then {
    println("got ${n}")
    return
  }
}
println("not reached")
|}
      "got 1\n";
    ts_case "a valued return from a branch inside a loop answers the def"
      {|
def sender(boss Pid) {
  boss <- 7
}
def ask(boss Pid) Int64 {
  var i = 0
  while i < 5 {
    receive {
      n then {
        return n + 1
      }
    }
    i = i + 1
  }
  return 0
}
def main() {
  const me = self_pid()
  do sender(me)
  println("answer " + ask(me).to_string())
}
main()
|}
      "answer 8\n";
    ts_case "a break or a continue inside a branch leaves its loop"
      {|
def sender(boss Pid) {
  boss <- (1, 10)
  boss <- (2, 20)
  boss <- 4
  boss <- 3
  boss <- 6
}

def ints(boss Pid) {
  boss <- 5
  boss <- 7
  boss <- 9
}

def stops(boss Pid) Int64 {
  var got = 0
  while true {
    receive {
      (a, b) then {
        got = got + a
        if a == 2 {
          break
        }
      }
    }
  }
  return got
}

def skips(boss Pid) Int64 {
  var last = 0
  for var i = 0; i < 6; i = i + 2 {
    receive {
      n when n % 2 == 0 then {
        continue
      }
      n then {
        last = n
      }
    }
  }
  return last
}

def through(boss Pid) Int64 {
  var got = 0
  while true {
    receive {
      n then {
        receive {
          m then {
            got = got + n + m
            break
          }
        }
      }
    }
  }
  return got
}

def main() {
  const me = self_pid()
  do sender(me)
  println(stops(me))
  println(skips(me))
  do ints(me)
  println(through(me))
}

main()
|}
      "3\n3\n12\n";
    ts_case "nested loops and continue inside branches stay in scope"
      {|
def sender(boss Pid) {
  boss <- 1
  boss <- 2
  boss <- 3
}

def nested(boss Pid) Int64 {
  var outer = 0
  var innerhits = 0
  for var i = 0; i < 3; i = i + 1 {
    outer = outer + 1
    var j = 0
    while j < 3 {
      j = j + 1
      receive {
        n then {
          innerhits = innerhits + n
          break
        }
      }
    }
  }
  return outer * 100 + innerhits
}

def concount(boss Pid) Int64 {
  var n = 0
  while n < 6 {
    n = n + 1
    receive {
      x when x % 2 == 0 then {
        continue
      }
      x then {
        n = n + x
      }
    }
    n = n + 10
  }
  return n
}

def main() {
  const me = self_pid()
  do sender(me)
  println(nested(me))
  do sender(me)
  println(concount(me))
}
main()
|}
      "306\n12\n";
    ts_case "a closure catches its own branch return"
      {|
def main() {
  const me = self_pid()
  const f = -> () {
    receive {
      n then {
        return n + 1
      }
    }
  }
  me <- 7
  println(f())
}
main()
|}
      "8\n";
  ]

(* The metal's memory model after the Bytes wall's close (2026-11-25):
   a Bytes is a counted kind, and the three shapes below are the ones
   the counting exposed. The element write's index used to ride a temp
   register across the value's evaluation — a call, a nested read, a
   box — so the bounds check read whatever the callee left behind and
   the metal answered `index out of bounds` (or wrote the wrong slot);
   a `const` bound in one block stayed on the emitter's bound list past
   its scope, so a sibling block's same-named binding took the write
   barrier over a dead slot and the block entered the freelist twice;
   and the bump arena never gave a byte back, so a loop of 2000
   64-KiB buffers exhausted the image heap. Each row answers what the
   interpreter answers. *)
let metal_element_write_source =
  {|def five() Int64 { return 5 }

def scaled(n Int64) Int64 {
  const a = [10, 20, 30]
  a[1] = n
  a[2] = n * 2 + 1
  return a[1] + a[2]
}

const a = [1, 2, 3]
a[0] = five()
a[1] = a[2] - 2
println(a)
println(scaled(9))
const nested = [[1, 2], [3, 4]]
nested[1] = nested[0]
println(nested)
const i = 1
a[i] = i + 40
println(a)
|}

let metal_element_write_out = "[5, 1, 3]\n28\n[[1, 2], [1, 2]]\n[5, 41, 3]\n"

let metal_received_array_source =
  {|def worker(boss Pid) {
  receive {
    a then {
      a[0] = 55
      boss <- a
    }
  }
}

const me = self_pid()
const w = do worker(me)
const a = [1, 2, 3]
w <- a
a[0] = 77
receive {
  got then { println(got) }
}
println(a)
|}

let metal_received_array_out = "[55, 2, 3]\n[77, 2, 3]\n"

let metal_sibling_scope_source =
  {|def two(a Bytes, b Bytes) Bytes {
  const out = Bytes.new(4)
  out.set(0, a.get(0))
  return out
}

class Digest {
  def init(is224 Bool) {
    self.box = Bytes.new(112)
  }

  def sum() Bytes {
    return two(self.box, self.box)
  }
}

var i = 0
while i < 20 {
  const d = Digest.new(false)
  i = i + 1
}

var j = 0
while j < 40 {
  const d = Digest.new(false)
  const h = d.sum()
  j = j + h.length()
}
println(j)
|}

let metal_arena_reuse_source =
  {|def churn(n Int64) Int64 {
  var i = 0
  var s = 0
  while i < n {
    const b = Bytes.new(65536)
    b.set(0, 7)
    s = s + b.get(0)
    i = i + 1
  }
  return s
}

println(churn(2000))
println("done")
|}

(* A Map literal was the metal's silence: `const m = { "a": 1 }` printed
   nothing and never returned, every door behind it hung, and a Map sent
   to another process parked its sender inside the send. The cause was
   the freelist a dead block had entered twice: its walk cycled. The
   doors answer now — length, get, has, keys, set and remove, each the
   interpreter's own answer. A Map's *rendering* has no metal arm yet
   (`to_string` refuses it), so this probe prints through the doors and
   never the Map itself. *)
let metal_map_source =
  {|const m = { "a": 1, "b": 2 }
println(m.length())
println(m.get("a"))
println(m.has("b"))
println(m.has("zz"))
println(m.keys())
const s = m.set("c", 3)
println(s.length())
const t = s.set("a", 10)
println(t.get("a"))
const u = t.remove("b")
println(u.length())
println(u.has("b"))
println(u.keys())
|}

let metal_map_out = "2\n1\ntrue\nfalse\n[a, b]\n3\n10\n2\nfalse\n[a, c]\n"

(* A typed Map's numeric value rides boxed in the map's entry; the
   static receiver's `get` must answer the payload raw in a native
   frame (and pooled), not the box's cell address. The typed value
   types are the checker's now that an annotation fixes them, so each
   of the numeric and non-numeric doors is walked. *)
let metal_typed_map_source =
  {|var m Map[Int64, Int64] = Map.new()
m.set(1, 100)
println(m.get(1))
m.set(2, m.get(1) + 7)
println(m.get(2))
println(m.has(1))
m.remove(1)
println(m.length())
var f Map[String, Float64] = Map.new()
f.set("k", 2.5)
println(f.get("k"))
var s Map[String, String] = Map.new()
s.set("x", "hi")
println(s.get("x"))
var i = 0
var w Map[Int64, Int64] = Map.new()
w.set(0, 0)
while i < 50 {
  const v = w.get(i)
  w.remove(i)
  w.set(i + 1, v + 1)
  i = i + 1
}
println(w.get(50))
println(w.length())
|}

let metal_typed_map_out = "100\n107\ntrue\n1\n2.5\nhi\n50\n1\n"

(* A typed Map's numeric read in a native frame: the runtime answers a
   counted box, the site pools that claim and unboxes the payload to the
   raw Int64 the native convention expects. *)
let metal_typed_map_native_source =
  {|def worker(boss Pid) Void {
  const m Map[Int64, Int64] = Map.new()
  m.set(3, 7)
  var sum = 0
  for var i = 0; i < 4000; i = i + 1 {
    sum = sum + m.get(3)
  }
  boss <- sum
}

const kid = do worker(self_pid())
receive {
  total then {
    println("map ${total}")
  }
}
|}

let metal_typed_map_native_out = "map 28000\n"

(* An ArrayBuilder copied across a spawn keeps its own claim, its mark
   word and independent contents: the sender's later push stays behind,
   and a raw-numbers builder comes back typed as it went. *)
let metal_builder_copy_source =
  {|def echo(boss Pid) Void {
  receive {
    (tag, b) then {
      boss <- (tag, b)
      echo(boss)
    }
  }
}

const kid = do echo(self_pid())

const ss = ArrayBuilder.new()
ss.push("a")
ss.push("b")
kid <- ("ss", ss)
ss.push("c")
receive {
  (tag, b) then {
    println(tag)
    println(b)
  }
}
println(ss)

const nums ArrayBuilder[Int64] = ArrayBuilder.new()
nums.push(7)
nums.push(8)
nums.push(9)
kid <- ("nums", nums)
nums.push(10)
receive {
  (tag, b) then {
    println(tag)
    println(b)
  }
}
println(nums)
|}

let metal_builder_copy_out =
  "ss\n\
   ArrayBuilder[a, b]\n\
   ArrayBuilder[a, b, c]\n\
   nums\n\
   ArrayBuilder[7, 8, 9]\n\
   ArrayBuilder[7, 8, 9, 10]\n"

(* Pid cells crossing the mailbox: the sender's self_pid() snapshot and
   the receiver's copy-out clone both come home; the child's 64 KiB
   arena holds four thousand replies. *)
let metal_pid_send_source =
  {|def child(boss Pid, n Int64) Void {
  for var i = 0; i < n; i = i + 1 {
    boss <- self_pid()
  }
  boss <- 0
}

const kid = do child(self_pid(), 4000)
var i = 0
while i < 4000 {
  receive {
    received then {
      if received == received {
        i = i + 1
      }
    }
  }
}
receive {
  done then {
    println("pid send done ${done}")
  }
}
|}

let metal_pid_send_out = "pid send done 0\n"

(* A shared Atomic across two processes: a payload one process stores in
   its own arena is a foreign block to the other, so the replacement
   claim stays put instead of writing a freelist the other cannot own. *)
let metal_atomic_cross_source =
  {|def worker(boss Pid, a Atomic[Int64], n Int64) Void {
  a.store(n)
  const x = a.exchange(n + 1)
  boss <- x
  receive {
    go then {
      const y = a.fetch_add(n)
      boss <- y
    }
  }
}

const a Atomic[Int64] = Atomic.new(0)
const kid = do worker(self_pid(), a, 10)
receive {
  x then {
    println("x ${x}")
    println("root read ${a.load()}")
  }
}
a.store(30)
kid <- 1
receive {
  y then {
    println("y ${y}")
    println("final ${a.load()}")
  }
}
|}

let metal_atomic_cross_out = "x 10\nroot read 11\ny 30\nfinal 40\n"

let metal_memory_tests =
  let boot name source expected =
    if not (Lazy.force riscv64_available) then Alcotest.skip ();
    let entry = scratch_entry name source in
    let elf = Filename.concat (Filename.dirname entry) "app.elf" in
    check_build_result "riscv64 build" 0
      (build_entry ~target:"riscv64" entry elf);
    let serial, err, status =
      run_cmd
        (Printf.sprintf
           "qemu-system-riscv64 -machine virt -nographic -kernel %s"
           (Filename.quote elf))
    in
    check_run "riscv64" (riscv64_payload serial, err, status) expected
  in
  [
    tc "an element write survives its value's evaluation on the metal"
      (fun () ->
        boot "metal-element-write" metal_element_write_source
          metal_element_write_out);
    tc "a received Array is the array the sender described on the metal"
      (fun () ->
        boot "metal-received-array" metal_received_array_source
          metal_received_array_out);
    tc "a sibling scope's same-named binding is a fresh one on the metal"
      (fun () -> boot "metal-sibling-scope" metal_sibling_scope_source "40\n");
    (* 2000 × 64 KiB is 128 MiB against the image's 4 MiB heap: only a
       model that gives a dead Bytes back finishes this. *)
    tc "the metal's arena gives a dead Bytes back" (fun () ->
        boot "metal-arena-reuse" metal_arena_reuse_source "14000\ndone\n");
    tc "a Map literal's doors answer on the metal" (fun () ->
        boot "metal-map" metal_map_source metal_map_out);
    tc "a typed Map's get answers the payload on the metal" (fun () ->
        boot "metal-typed-map" metal_typed_map_source metal_typed_map_out);
    tc "a typed Map's numeric read stays raw and unboxed on the metal"
      (fun () ->
        boot "metal-typed-map-native" metal_typed_map_native_source
          metal_typed_map_native_out);
    tc
      "a received ArrayBuilder copy keeps its mark and snapshot independence \
       on the metal" (fun () ->
        boot "metal-builder-copy" metal_builder_copy_source
          metal_builder_copy_out);
    tc "a Pid message loop recycles on the metal" (fun () ->
        boot "metal-pid-send" metal_pid_send_source metal_pid_send_out);
    tc "a shared Atomic across processes keeps a foreign payload claim"
      (fun () ->
        boot "metal-atomic-cross" metal_atomic_cross_source
          metal_atomic_cross_out);
  ]

let hosted_bindings_tests =
  [
    tc "a module-level callable const is callable through its module"
      (fun () ->
        check_hosted "hosted-const-call"
          ~files:
            [
              ( "lib.emo",
                {|const twice = -> (x Int64) {
  return x * 2
}
|}
              );
            ]
          {|println(lib.twice(21))
|}
          "42\n");
    tc "a module-level const keeps its identity on every hosted target"
      (fun () ->
        check_hosted "hosted-const-identity"
          ~files:
            [
              ( "lib.emo",
                {|const b = Box.new(0)

def bump() Int64 {
  b.replace(b.read() + 1)
  return b.read()
}
|}
              );
            ]
          {|const greeting = "hi"

def say() String {
  return greeting
}

println(say())
println(lib.bump())
println(lib.bump())
println(lib.bump())
|}
          "hi\n1\n2\n3\n");
    tc "a module-level var is one cell across a spawn on every hosted target"
      (fun () ->
        check_hosted "hosted-module-var-spawn"
          ~files:
            [
              ( "counter.emo",
                {|var count = 0

def bump() Int64 {
  count = count + 1
  return count
}
|}
              );
            ]
          {|
def worker(reply_to Pid) {
  counter.bump()
  counter.bump()
  reply_to <- counter.count
}

def main() {
  const w = do worker(self_pid())
  receive {
    t then { println(t) }
  }
}
main()
|}
          "2\n");
    tc "an enum interpolates as its bare tag on every hosted target" (fun () ->
        check_hosted "hosted-enum-display"
          {|enum Color { red, green }

def slot() (R, Float64) {
  return (R.ok, 12.5)
}

def main() {
  println("${Color.red} ${slot()}")
}

main()
|}
          "red (ok, 12.5)\n");
    tc "enum member shorthand matches on every hosted target" (fun () ->
        check_hosted "hosted-enum-shorthand"
          {|enum Color { red, green }

def label(c Color) String {
  case c {
    .red then { return "r" }
    .green then { return "g" }
  }
}

def main() {
  println("${label(Color.red)} ${label(Color.green)}")
}

main()
|}
          "r g\n");
    tc "an enum type bound to a const reads its members on every hosted target"
      (fun () ->
        check_hosted "hosted-enum-alias"
          ~files:
            [ ("colors.emo", {|enum Color { red, green }|}) ]
          {|const sym = colors.Color
const picked = sym.green

def main() {
  println("${picked} ${sym.red} ${picked == colors.Color.green}")
}

main()
|}
          "green red true\n");
    tc "backtick strings interpolate on every hosted target" (fun () ->
        check_hosted "hosted-backtick-string"
          {|def main() {
  const n = 2
  println(`"foo": ${n}`)
  println(`tick \` and "quote"`)
}

main()
|}
          "\"foo\": 2\ntick ` and \"quote\"\n");
  ]

(* The atomic surface (CHECK.md, the atomic memory model): the cell ops
   answer identically on the interpreter and the compiled hosted targets,
   the copy-as-handle rule shares one cell across a process boundary, and
   `==` compares the values the cells hold. The managed targets join when
   their exact no-ops land (T1.5). *)
let atomic_surface_tests =
  let source =
    {|
def reader(reply_to Pid, cell Atomic) {
  cell.fetch_add(10)
  reply_to <- cell.load()
  halt()
}

const served = Atomic.new(0)
served.store(5)
const before = served.exchange(7)
served.fetch_add(3)
const swapped = served.compare_exchange(10, 100)
served.fetch_sub(58)
served.fetch_and(126)
served.fetch_or(1)
served.fetch_xor(1)
fence()
println(before)
println(swapped[0])
println(swapped[1])
println(served.load())

const flag = Atomic.new(true)
println(flag.fetch_and(false))
println(flag.load())
println(flag.fetch_or(true))
println(flag.load())

const r = do reader(self_pid(), served)
receive {
  v then { println(v) }
}
println(served.load())

const missed = served.compare_exchange(999, 0)
println(missed[0])
println(missed[1])
served.fetch_sub(10)
println(served.load())
println(served == served)
println(served == Atomic.new(42))
println(served == Atomic.new(1))
println(served)
|}
  in
  let expected =
    "5\n\
     true\n\
     10\n\
     42\n\
     true\n\
     false\n\
     false\n\
     true\n\
     52\n\
     52\n\
     false\n\
     52\n\
     42\n\
     true\n\
     true\n\
     false\n\
     <atomic>\n"
  in
  [
    tc "the atomic surface answers identically on the interpreter and c"
      (fun () ->
        let entry = scratch_entry "atomic-surface" source in
        let dir = Filename.dirname entry in
        write_file
          (Filename.concat dir "package.emo")
          {|package {
  name = "local/scratch"
  version = "0.1.0"
  targets = ["c"]

  deps {}
}
|};
        (* the interpreter *)
        let out = Buffer.create 256 in
        Emo_eval.set_output (Buffer.add_string out);
        let run_exit =
          Fun.protect
            ~finally:(fun () ->
              Emo_eval.set_output (fun s ->
                  print_string s;
                  flush stdout))
            (fun () ->
              in_dir dir (fun () ->
                  Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
        in
        Alcotest.(check int) "interpreter exit" 0 run_exit;
        Alcotest.(check string)
          "interpreter output" expected (Buffer.contents out);
        (* Three compiled targets pin the same bytes — the availability
           gates mirror check_hosted's. The wasm leg runs program B
           below: the receive-handler lowering cannot see a module const
           yet (the pre-existing gap CHECK.md records), so program A's
           cross-process sharing pins on these three. *)
        if Lazy.force cc_available then begin
          check_build_result "c build" 0
            (build_entry ~target:"c" entry (Filename.concat dir "app-c"));
          check_run "c"
            (run_cmd (Filename.quote (Filename.concat dir "app-c")))
            expected
        end;
        if Lazy.force node_available then begin
          check_build_result "typescript build" 0
            (build_entry ~target:"typescript" entry
               (Filename.concat dir "app-ts"));
          check_run "typescript"
            (run_cmd
               ("node " ^ Filename.quote (Filename.concat dir "app-ts.ts")))
            expected
        end;
        if beam_enabled && Lazy.force beam_ready then begin
          check_build_result "beam build" 0
            (build_entry ~target:"beam" entry (Filename.concat dir "app"));
          check_run "beam"
            (run_cmd
               (Printf.sprintf
                  "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                  (Filename.quote dir)))
            expected
        end);
  ]

(* The wasm leg's program: the same assertions through a direct call —
   no receive, no module-const read inside one. The bytes match program
   A's on every target. *)
let atomic_wasm_source =
  {|
def reader(cell Atomic) Int64 {
  cell.fetch_add(10)
  println(cell.load())
  const missed = cell.compare_exchange(999, 0)
  println(missed[0])
  println(missed[1])
  cell.fetch_sub(10)
  println(cell.load())
  println(cell == cell)
  println(cell == Atomic.new(42))
  println(cell == Atomic.new(1))
  println(cell)
  return cell.load()
}

const served = Atomic.new(0)
served.store(5)
const before = served.exchange(7)
served.fetch_add(3)
const swapped = served.compare_exchange(10, 100)
served.fetch_sub(58)
served.fetch_and(126)
served.fetch_or(1)
served.fetch_xor(1)
fence()
println(before)
println(swapped[0])
println(swapped[1])
println(served.load())

const flag = Atomic.new(true)
println(flag.fetch_and(false))
println(flag.load())
println(flag.fetch_or(true))
println(flag.load())

const final = reader(served)
println(final)
|}

(* Program B's bytes — the same on every target that runs it. *)
let atomic_direct_expected =
  "5\n\
   true\n\
   10\n\
   42\n\
   true\n\
   false\n\
   false\n\
   true\n\
   52\n\
   false\n\
   52\n\
   42\n\
   true\n\
   true\n\
   false\n\
   <atomic>\n\
   42\n"

let atomic_wasm_tests =
  [
    tc "the atomic surface answers identically on wasm through a direct call"
      (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "atomic-wasm" atomic_wasm_source in
        let dir = Filename.dirname entry in
        check_build_result "wasm build" 0
          (build_entry ~target:"wasm" entry (Filename.concat dir "app.wasm"));
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote (Filename.concat dir "app.wasm"))))
          atomic_direct_expected);
  ]

(* The riscv64 leg (T1.6): the real lowering — amoswap, LR/SC, fence —
   as runtime helpers in the freestanding image, booted under QEMU and
   read back through the serial transport the riscv64 goldens use. The
   second program reaches the cells through class fields, where the
   emitter loses the static type and the runtime dispatches by name,
   and crosses Int64's upper bound under the wrap rule. *)
let atomic_riscv64_dynamic_source =
  {|
class Counter {
  def init(cell Atomic) {
    self.cell = cell
  }

  def bump() Int64 {
    return self.cell.fetch_add(1)
  }

  def flip(flag Bool) Bool {
    return self.cell.exchange(flag)
  }

  def swap(expected Int64, fresh Int64) Bool {
    const outcome = self.cell.compare_exchange(expected, fresh)
    return outcome[0]
  }

  def show() String {
    return self.cell.to_string()
  }
}

const counter = Counter.new(cell: Atomic.new(100))
println(counter.bump())
println(counter.bump())
println(counter.swap(102, 7))
println(counter.swap(102, 8))
println(counter.bump())
println(counter.show())
const wrapped = Atomic.new(9223372036854775807)
println(wrapped.fetch_add(1))
println(wrapped.load())
println(wrapped.fetch_sub(1))
println(wrapped.load())
const toggle = Counter.new(cell: Atomic.new(false))
println(toggle.flip(true))
println(toggle.flip(false))
|}

let atomic_riscv64_tests =
  let boot entry elf expected =
    check_build_result "riscv64 build" 0
      (build_entry ~target:"riscv64" entry elf);
    let serial, err, status =
      run_cmd
        (Printf.sprintf
           "qemu-system-riscv64 -machine virt -nographic -kernel %s"
           (Filename.quote elf))
    in
    check_run "riscv64" (riscv64_payload serial, err, status) expected
  in
  [
    tc "the atomic surface answers identically on riscv64 under QEMU" (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "atomic-riscv64" atomic_wasm_source in
        boot entry
          (Filename.concat (Filename.dirname entry) "app.elf")
          atomic_direct_expected);
    tc "a dynamic Atomic receiver dispatches by name on riscv64" (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry =
          scratch_entry "atomic-riscv64-dyn" atomic_riscv64_dynamic_source
        in
        boot entry
          (Filename.concat (Filename.dirname entry) "app.elf")
          "100\n\
           101\n\
           true\n\
           false\n\
           7\n\
           <atomic>\n\
           9223372036854775807\n\
           -9223372036854775808\n\
           -9223372036854775808\n\
           9223372036854775807\n\
           false\n\
           true\n");
  ]

(* The refusal goldens (T1.7): every payload outside Int64 and Bool
   refuses at check time, by name, with one diagnostic on every target —
   through both spellings, the type position and the constructor. The
   signature pass runs before the bodies and a signature refusal gates
   them, so the two spellings carry separate programs. The messages are
   pinned whole: the type the program wrote is the type the refusal
   names. *)
let atomic_refusal_type_source =
  {|
class Point {
  def init(x Int64) {
    self.x = x
  }
}

interface Shape {
  def area() Int64
}

enum Color { red, green }

def a(c Atomic[Float64]) Int64 { return 0 }
def b(c Atomic[String]) Int64 { return 0 }
def c(c Atomic[Char]) Int64 { return 0 }
def d(c Atomic[Byte]) Int64 { return 0 }
def e(c Atomic[Array[Int64]]) Int64 { return 0 }
def f(c Atomic[(Int64, Bool)]) Int64 { return 0 }
def g(c Atomic[Map[String, Int64]]) Int64 { return 0 }
def h(c Atomic[List[Int64]]) Int64 { return 0 }
def j(c Atomic[Box[Int64]]) Int64 { return 0 }
def k(c Atomic[Atomic[Int64]]) Int64 { return 0 }
def l(c Atomic[Point]) Int64 { return 0 }
def m(c Atomic[Shape]) Int64 { return 0 }
def n(c Atomic[Color]) Int64 { return 0 }
def o(c Atomic[Pid]) Int64 { return 0 }
|}

let atomic_refusal_type_expected =
  List.map
    (fun got ->
      Printf.sprintf
        "`Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `%s`" got)
    [
      "Float64";
      "String";
      "Char";
      "Byte";
      "Array[Int64]";
      "(Int64, Bool)";
      "Map[String, Int64]";
      "List[Int64]";
      "Box[Int64]";
      "Atomic[Int64]";
      "Point";
      "Shape";
      "Color";
      "Pid";
    ]

let atomic_refusal_new_source =
  {|
class Point {
  def init(x Int64) {
    self.x = x
  }
}

enum Color { red, green }

const a = Atomic.new(1.5)
const b = Atomic.new("text")
const c = Atomic.new('a')
const d = Atomic.new([1, 2])
const e = Atomic.new((1, true))
const f = Atomic.new({"a": 1})
const g = Atomic.new(List.new([1]))
const h = Atomic.new(Box.new(1))
const i = Atomic.new(Atomic.new(1))
const j = Atomic.new(Point.new(x: 1))
const k = Atomic.new(Color.red)
const l = Atomic.new(Color)
const m = Atomic.new(Exception.new("boom"))
const n = Atomic.new(-> (x Int64) { return x })
|}

(* `Atomic.new(Bytes.new(4))` is absent above on purpose: the buffer is a
   payload since T83.3 — the constructor rule types `Bytes.new` as `Bytes`
   and the payload scope carries it — so the clean form joins the
   constructor golden as the zero-diagnostics pin below, not the refusal
   list. The pin is check-time here and run-time beside it: the beam's
   Bytes cell is the holder process (CHECK.md, fixed 2026-11-16), so the
   run pin below drives the whole value-generic family on `beam` and `c`. *)
let atomic_constructor_clean_source =
  {|
const buf = Atomic.new(Bytes.new(4))
buf.store("ok".to_bytes())
println(buf.load().length())
|}

(* The Bytes cell's run pin: the whole value-generic family — new, store,
   load, exchange, compare_exchange hit and miss — plus the shared shape,
   a spawned process operating the same cell. The holder's answer rides
   the transcript byte-identically on the two runtimes the suite drives
   here. *)
let atomic_bytes_run_source =
  {|
const buf = Atomic.new(Bytes.new(4))
buf.store("ok".to_bytes())
println(buf.load().length())
const cell = Atomic.new("hello".to_bytes())
const old = cell.exchange("swap".to_bytes())
println(old.length())
const cas = cell.compare_exchange("swap".to_bytes(), "next".to_bytes())
println(cas[0])
println(cas[1].length())
const miss = cell.compare_exchange("swap".to_bytes(), "never".to_bytes())
println(miss[0])
println(miss[1].length())
println(cell.load().length())

def child_writer(cell Atomic) {
  cell.store("from-child".to_bytes())
  println(cell.load().length())
}

def main() {
  const shared = Atomic.new("seed".to_bytes())
  do child_writer(shared)
  time.sleep(0.2)
  println(shared.load().length())
}

main()
|}

let atomic_bytes_run_expected = "2\n5\ntrue\n4\nfalse\n4\n4\n10\n10\n"

let atomic_bytes_run_tests =
  List.map
    (fun target ->
      tc
        (Printf.sprintf "%s: the Bytes cell's family runs, shared cell included"
           target) (fun () ->
          if (not (Lazy.force beam_ready)) || not (Lazy.force erlc_available)
          then Alcotest.skip ();
          let dir = Filename.concat scratch "atomic-bytes-run" in
          if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
          write_file
            (Filename.concat dir "package.emo")
            {|package {
  name = "local/atomic-bytes-run"
  version = "0.1.0"
  targets = ["c", "beam"]

  deps {
    "time" = "0.1.0"
  }
}
|};
          let entry = Filename.concat dir "main.emo" in
          write_file entry atomic_bytes_run_source;
          let out = Filename.concat dir "main" in
          check_build_result "build exit" 0 (build_entry ~target entry out);
          let cmd =
            match target with
            | "beam" ->
                Printf.sprintf
                  "erl -noshell -pa %s -eval 'main:main(), erlang:halt(0).'"
                  (Filename.quote dir)
            | _ -> Filename.quote out
          in
          let out_run, err, proc_status = run_cmd cmd in
          check_run
            (Printf.sprintf "%s run" target)
            (out_run, err, proc_status)
            atomic_bytes_run_expected))
    [ "beam"; "c" ]

let atomic_bytes_render_source =
  {|const a = Atomic.new("abcd".to_bytes())
println(a.is(Atomic))
println(a.to_string())
def show(x Atomic) {
  println(x.is(Atomic))
  println(x.to_string())
}
const m = { "a": a }
show(m.get("a"))
|}

let atomic_bytes_render_expected = "true\n<atomic>\ntrue\n<atomic>\n"

let atomic_bytes_name_source =
  {|const a = Atomic.new("x".to_bytes())
self_pid() <- a
receive {
  x then { println(x + 1) }
}
|}

let atomic_bytes_render_tests =
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 256 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    (code, Buffer.contents out)
  in
  let interp_err entry =
    let dir = Filename.dirname entry in
    in_dir dir (fun () ->
        capture_stderr (fun () ->
            Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
  in
  let display_tests =
    let entry = scratch_entry "atomic-bytes-render-interp" atomic_bytes_render_source in
    let interpreter =
      tc "a Bytes Atomic renders and answers is(Atomic) on the interpreter"
        (fun () ->
          let code, out = interp_out entry in
          Alcotest.(check int) "interpreter exit" 0 code;
          Alcotest.(check string) "interpreter output"
            atomic_bytes_render_expected out)
    in
    let compiled =
      List.map
        (fun target ->
          tc
            (Printf.sprintf
               "a Bytes Atomic renders and answers is(Atomic) on %s" target)
            (fun () ->
              (match target with
              | "c" -> if not (Lazy.force cc_available) then Alcotest.skip ()
              | "typescript" | "wasm" ->
                  if not (Lazy.force node_available) then Alcotest.skip ()
              | "beam" ->
                  skip_unless_beam ();
                  if not (Lazy.force beam_ready) then Alcotest.skip ()
              | "riscv64" ->
                  if not (Lazy.force riscv64_available) then Alcotest.skip ()
              | _ -> ());
              let entry =
                scratch_entry ("atomic-bytes-render-" ^ target)
                  atomic_bytes_render_source
              in
              let dir = Filename.dirname entry in
              let out = Filename.concat dir "app" in
              check_build_result "build exit" 0
                (build_entry ~target entry out);
              let out_s, err, status =
                match target with
                | "c" -> run_cmd (Filename.quote out)
                | "typescript" ->
                    run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
                | "wasm" ->
                    run_cmd
                      (Printf.sprintf "node %s %s"
                         (Filename.quote (Lazy.force wasm_runner_path))
                         (Filename.quote (out ^ ".wasm")))
                | "beam" ->
                    run_cmd
                      (Printf.sprintf
                         "erl -noshell -pa %s -eval 'app:main(), \
                          erlang:halt(0).'"
                         (Filename.quote dir))
                | "riscv64" ->
                    let serial, err, status =
                      run_cmd
                        (Printf.sprintf
                           "qemu-system-riscv64 -machine virt -nographic \
                            -kernel %s"
                           (Filename.quote (out ^ ".elf")))
                    in
                    (riscv64_payload serial, err, status)
                | _ -> invalid_arg target
              in
              check_run target (out_s, err, status)
                atomic_bytes_render_expected))
        [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ]
    in
    interpreter :: compiled
  in
  let name_interp =
    tc "a Bytes Atomic names itself Atomic in a runtime mismatch" (fun () ->
        let entry = scratch_entry "atomic-bytes-name-interp" atomic_bytes_name_source in
        let code, err = interp_err entry in
        Alcotest.(check int) "interpreter exit" 70 code;
        Alcotest.(check bool)
          "interpreter sentence" true
          (contains err "operator `+` expects two numbers or two strings, got Atomic and Int64"))
  in
  let name_beam =
    tc "beam: a Bytes Atomic names itself Atomic in a runtime mismatch"
      (fun () ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let entry = scratch_entry "atomic-bytes-name-beam" atomic_bytes_name_source in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0 (build_entry ~target:"beam" entry out);
        let out_s, err, status =
          run_cmd
            (Printf.sprintf
               "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
               (Filename.quote dir))
        in
        Alcotest.(check bool)
          "sentence" true
          (contains (out_s ^ err)
             "operator `+` expects two numbers or two strings, got Atomic and Int64");
        match status with
        | Unix.WEXITED 70 -> ()
        | Unix.WEXITED n ->
            Alcotest.failf "beam exited %d" n
        | Unix.WSIGNALED n -> Alcotest.failf "beam died on signal %d" n
        | Unix.WSTOPPED n -> Alcotest.failf "beam stopped on signal %d" n)
  in
  display_tests @ [ name_interp; name_beam ]

let atomic_refusal_new_expected =
  List.map
    (fun got ->
      Printf.sprintf
        "`Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `%s`" got)
    [
      "Float64";
      "String";
      "Char";
      "Array[Int64]";
      "(Int64, Bool)";
      "Map[String, Int64]";
      "List[Int64]";
      "Box[Int64]";
      "Atomic[Int64]";
      "Point";
      "Color";
      "Color";
      "Exception";
      "(x: Int64) -> Int64";
    ]

(* The op-level refusals beside the payload scope: arithmetic on a Bool
   cell, a value of the wrong payload, the constructor's arity. *)
let atomic_refusal_ops_source =
  {|
const flag = Atomic.new(false)
flag.fetch_add(1)
flag.fetch_sub(1)
const served = Atomic.new(0)
served.store("text")
served.compare_exchange(0, "text")
Atomic.new(1, 2)
|}

let atomic_refusal_ops_expected =
  [
    ("E4004", "`fetch_add` expects an `Atomic[Int64]`, got `Atomic[Bool]`");
    ("E4004", "`fetch_sub` expects an `Atomic[Int64]`, got `Atomic[Bool]`");
    ("E4004", "`store` expects Int64, got String");
    ("E4004", "`compare_exchange` expects Int64 as the new value, got String");
    ("E4009", "`Atomic.new` expects 1 argument, got 2");
  ]

let atomic_refusal_tests =
  (* the five compiled targets; `emo check` and `emo run` check as `c` *)
  let every_target = [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ] in
  (* The checker's answer for one program on one target: (code, message)
     per diagnostic, in source order. *)
  let diagnostics target source =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, _types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
    in
    List.map
      (fun d ->
        ( (match d.Emo_support.Diagnostic.code with Some c -> c | None -> ""),
          d.Emo_support.Diagnostic.message ))
      diags
  in
  let pin_e4027 what source expected =
    List.iter
      (fun target ->
        let got = diagnostics target source in
        Alcotest.(check (list string))
          (Printf.sprintf "%s: the %s refusals name the payload" target what)
          expected (List.map snd got);
        Alcotest.(check (list string))
          (Printf.sprintf "%s: every %s refusal is E4027" target what)
          (List.map (fun _ -> "E4027") expected)
          (List.map fst got))
      every_target
  in
  (* the constructor's list carries one E4037 beside the payload
     refusals: the `Exception.new` argument sits outside a `raise`, the
     construction gate's own refusal (CHECK.md) *)
  let pin_constructor target =
    let got = diagnostics target atomic_refusal_new_source in
    let exception_msg =
      "`Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `Exception`"
    in
    let gate_msg =
      "`Exception.new` builds what a `raise` carries — construct it inside the \
       `raise`, as its operand"
    in
    let expected =
      List.fold_right
        (fun msg acc ->
          if String.equal msg exception_msg then
            ("E4027", exception_msg) :: ("E4037", gate_msg) :: acc
          else ("E4027", msg) :: acc)
        atomic_refusal_new_expected []
    in
    Alcotest.(check (list (pair string string)))
      (target ^ ": the constructor refusals, position gate included")
      expected got
  in
  [
    tc "every non-scalar payload refuses by name in a type position" (fun () ->
        pin_e4027 "type-position" atomic_refusal_type_source
          atomic_refusal_type_expected);
    tc "every non-scalar payload refuses by name at the constructor" (fun () ->
        List.iter pin_constructor every_target);
    tc "the op-level refusals name the operation and the payload" (fun () ->
        List.iter
          (fun target ->
            Alcotest.(check (list (pair string string)))
              (target ^ ": op refusals") atomic_refusal_ops_expected
              (diagnostics target atomic_refusal_ops_source))
          every_target);
    tc "the Bytes cell checks clean on every target" (fun () ->
        List.iter
          (fun target ->
            Alcotest.(check (list (pair string string)))
              (target ^ ": the Bytes cell checks clean")
              []
              (diagnostics target atomic_constructor_clean_source))
          every_target);
    tc "emo check answers the refusals with exit 65" (fun () ->
        List.iter
          (fun (name, source) ->
            let entry = scratch_entry name source in
            Alcotest.(check int)
              (name ^ " exit") 65
              (in_dir (Filename.dirname entry) (fun () ->
                   Emo_cli.check_file ~target:None ~file:entry ~color:false
                     ~error_limit:40)))
          [
            ("atomic-refuse-type", atomic_refusal_type_source);
            ("atomic-refuse-new", atomic_refusal_new_source);
            ("atomic-refuse-ops", atomic_refusal_ops_source);
          ]);
  ]

(* The raw-memory lanes (docs/raw-memory.md, EmoOS T1.8): riscv64
   admits them, every hosted target refuses by name — E4028 at the
   reference site, the atomics no-op precedent deliberately not
   carried. *)
let peek_refusal_source =
  {|
const page = 0x87000000
println(peek8(page))
poke8(page, 12B)
println(peek64(page))
poke64(page, 0)
println(peek32(page))
poke32(page, 0)
println(ecall(0, 0, 0, 0, 0, 0, 0))
|}

let peek_refusal_expected target =
  List.map
    (fun (name, what) ->
      Printf.sprintf
        "`%s` reaches %s: only the `riscv64` target admits it, not `%s`" name
        what target)
    [
      ("peek8", "raw memory");
      ("poke8", "raw memory");
      ("peek64", "raw memory");
      ("poke64", "raw memory");
      ("peek32", "raw memory");
      ("poke32", "raw memory");
      ("ecall", "the machine's gate");
    ]

(* The strictness refusals' negative goldens (step 83): the shapes the
   step exists for, each refused at check time with the construct and the
   spans named. The rules are target-free — the probes run on every
   compiled target's checker seat, and the legal shapes beside them stay
   clean everywhere. The chained-builtin lifetime is not a refusal; its
   golden is `examples/builtin_names`. The chain-return shapes (the
   `:chain` track's found-not-fixed) pin the no-fall-through rule: a
   tail case needs branches that all return, not a coverage proof — a
   case that matches nothing is the loud death every target ends the
   process with — so the gradual-step chain and the gradual tail case
   check clean, and the arm without its return still refuses. *)
let strictness_refusal_tests =
  let every_target = [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ] in
  let diagnostics target source =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, _types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
    in
    List.map
      (fun d ->
        ( (match d.Emo_support.Diagnostic.code with Some c -> c | None -> ""),
          d.Emo_support.Diagnostic.message ))
      diags
  in
  let shadow_source =
    {|
var r = (1, 2)
if r[0] == 1 {
  const r = (10, 20)
  println(r[0])
}
println(r[1])
|}
  in
  let shadow_message =
    "`r` shadows the outer binding at main.emo:2:1 — declare the outer once \
     and assign it in branches, or give the inner binding its own name"
  in
  let ladder_source =
    {|
const m = { "a": (R.ok, 1), "b": 2 }
case m.get("a") {
  (R.ok, 1) then { println(1) }
  (R.ok, "x") then { println(2) }
  (R.error, _) then { println(3) }
}
|}
  in
  let ladder_message =
    "`R.ok` is matched by two arms with different payload types — (Int64) \
     beside (String); one member, one payload shape"
  in
  (* The chain-return shapes: the `:chain` track's found-not-fixed,
     fixed 2026-11-16 — the rule is the header's no-fall-through note. *)
  let chain_source =
    {|
const l = List.new([])
l.push_back((R.ok, 2))
l.push_back((R.ok, 3))

def drive(ls List[(R, Int64)]) (R, Int64) {
  :chain {
    (R.ok, n) from ls.pop_front()
    (R.ok, m) from ls.pop_front()
  } then {
    return (R.ok, n + m)
  } else {
    (R.error, why) then { return (R.error, why) }
  }
}

case drive(l) {
  (R.ok, n) then { println(n) }
  (R.error, why) then { println(why) }
}
|}
  in
  let tail_case_source =
    {|
const l = List.new([])
l.push_back((R.ok, 1))

def pick(ls List[(R, Int64)]) (R, Int64) {
  case ls.pop_front() {
    (R.ok, n) then { return (R.ok, n) }
    (R.error, why) then { return (R.error, why) }
  }
}

case pick(l) {
  (R.ok, n) then { println(n) }
  (R.error, why) then { println(why) }
}
|}
  in
  let no_return_source =
    {|
const l = List.new([])
l.push_back((R.ok, 2))

def drive(ls List[(R, Int64)]) (R, Int64) {
  :chain {
    (R.ok, n) from ls.pop_front()
  } then {
    println(n)
  } else {
    (R.error, why) then { return (R.error, why) }
  }
}

drive(l)
|}
  in
  let no_return_message =
    "`drive` declares the return type (R, Int64), so every path must end in \
     `return`"
  in
  List.concat_map
    (fun target ->
      [
        tc
          (Printf.sprintf
             "%s: a block binding shadowing an outer binding refuses, both \
              spans named"
             target) (fun () ->
            let got = diagnostics target shadow_source in
            Alcotest.(check (list string))
              "codes" [ "E4029" ] (List.map fst got);
            Alcotest.(check (list string))
              "messages" [ shadow_message ] (List.map snd got));
        tc
          (Printf.sprintf
             "%s: a def's local shadowing the module's name is ordinary scoping"
             target) (fun () ->
            let got =
              diagnostics target
                {|
const name = "module"

def f() Int64 {
  const name = 5
  return name
}

f()
|}
            in
            Alcotest.(check (list string)) "codes" [] (List.map fst got));
        tc
          (Printf.sprintf
             "%s: two arms on one enum member refuse, member and both payloads \
              named"
             target) (fun () ->
            let got = diagnostics target ladder_source in
            Alcotest.(check (list string))
              "codes" [ "E4030" ] (List.map fst got);
            Alcotest.(check (list string))
              "messages" [ ladder_message ] (List.map snd got));
        tc
          (Printf.sprintf
             "%s: a binding arm beside a literal arm agrees, and arms on \
              different members never compare"
             target) (fun () ->
            let got =
              diagnostics target
                {|
const m = { "a": (R.ok, 1), "b": (R.error, "boom") }
case m.get("a") {
  (R.ok, 1) then { println(1) }
  (R.ok, n) then { println(n) }
  (R.error, "boom") then { println(2) }
  (R.error, _) then { println(3) }
}
|}
            in
            Alcotest.(check (list string)) "codes" [] (List.map fst got));
        tc
          (Printf.sprintf
             "%s: a chain over a gradual step satisfies a declared return type"
             target) (fun () ->
            let got = diagnostics target chain_source in
            Alcotest.(check (list string)) "codes" [] (List.map fst got));
        tc
          (Printf.sprintf
             "%s: a tail case over a gradual scrutinee rides the same rule"
             target) (fun () ->
            let got = diagnostics target tail_case_source in
            Alcotest.(check (list string)) "codes" [] (List.map fst got));
        tc
          (Printf.sprintf "%s: a chain arm that does not return still refuses"
             target) (fun () ->
            let got = diagnostics target no_return_source in
            Alcotest.(check (list string))
              "codes" [ "E4017" ] (List.map fst got);
            Alcotest.(check (list string))
              "messages" [ no_return_message ] (List.map snd got));
        tc
          (Printf.sprintf
             "%s: a builtin door under a do refuses, the door named" target)
          (fun () ->
            let got =
              diagnostics target
                {|
def worker(boss Pid) {
  boss <- "done"
}

do worker(self_pid())
do println("hello")
|}
            in
            Alcotest.(check (list string))
              "codes" [ "E4031" ] (List.map fst got);
            Alcotest.(check (list string))
              "messages"
              [
                "`do` spawns a process, and `println` is a builtin door, not a \
                 def of this program";
              ]
              (List.map snd got));
        tc
          (Printf.sprintf
             "%s: a def named for a memory door is refused, bound on the \
              target or not"
             target) (fun () ->
            let got =
              diagnostics target
                {|
def peek64(addr Int64) Int64 {
  return addr + 1
}
|}
            in
            Alcotest.(check (list string))
              "codes" [ "E4023" ] (List.map fst got);
            Alcotest.(check (list string))
              "messages"
              [
                "the def name `peek64` is reserved for the built-in `peek64` \
                 function; rename the def";
              ]
              (List.map snd got));
      ])
    every_target

let peek_refusal_tests =
  let diagnostics target source =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, _types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
    in
    List.map
      (fun d ->
        ( (match d.Emo_support.Diagnostic.code with Some c -> c | None -> ""),
          d.Emo_support.Diagnostic.message ))
      diags
  in
  [
    tc "every hosted target refuses the lanes by name" (fun () ->
        List.iter
          (fun target ->
            let expected = peek_refusal_expected target in
            let got = diagnostics target peek_refusal_source in
            Alcotest.(check (list string))
              (target ^ ": the refusals name the lane")
              expected (List.map snd got);
            Alcotest.(check (list string))
              (target ^ ": every refusal is E4028")
              (List.map (fun _ -> "E4028") expected)
              (List.map fst got))
          [ "c"; "typescript"; "wasm"; "beam" ]);
    tc "riscv64 admits the lanes and checks them" (fun () ->
        Alcotest.(check (list (pair string string)))
          "riscv64: the lanes check clean" []
          (diagnostics "riscv64" peek_refusal_source));
    tc "riscv64 still checks the lanes' payloads and arities" (fun () ->
        let got =
          diagnostics "riscv64"
            {|
peek8("text")
poke8(0)
poke8(0, 12)
peek64()
peek32(0, 0)
poke32(0)
|}
        in
        Alcotest.(check int) "six refusals" 6 (List.length got));
  ]

(* The GC heap's refusal goldens (docs/gc-heap.md): the negative twin of
   the raw-memory lanes — here the interpreter run is the one seat that
   admits, and every build target, `riscv64` included, refuses by name
   at the identifier. *)
let gc_refusal_source =
  {|
heap_new(1024)
heap_store(0, 1)
println(heap_load(0))
var h Int64 = heap_carve(2, 1, 1)
struct_set(h, 1, 2)
println(struct_get(h, 1))
const a = heap_carve(5, 3, 2)
println(array_len(a))
println(array_get(a, 1))
array_set(a, 1, 2)
println(block_kind(h))
println(block_size(a))
println(ref_read(ref_new(1)))
println(ref_roots().length())
println(heap_blocks().length())
println(heap_words())
heap_release(h)
heap_slide([h, 0])
heap_float_bits(1.5)
heap_bits_float(1)
float_array_set(a, 1, heap_float_bits(2.5))
println(float_array_get(a, 1))
|}

let gc_refusal_expected target =
  List.map
    (fun name ->
      Printf.sprintf
        "`%s` reaches the GC heap: only the interpreter run, the `c` target \
         and the metal admit it, not `%s`"
        name target)
    [
      "heap_new";
      "heap_store";
      "heap_load";
      "heap_carve";
      "struct_set";
      "struct_get";
      "heap_carve";
      "array_len";
      "array_get";
      "array_set";
      "block_kind";
      "block_size";
      "ref_read";
      "ref_new";
      "ref_roots";
      "heap_blocks";
      "heap_words";
      "heap_release";
      "heap_slide";
      "heap_float_bits";
      "heap_bits_float";
      "float_array_set";
      "heap_float_bits";
      "float_array_get";
    ]

let gc_refusal_tests =
  let diagnostics target source =
    let items, parse_diags =
      Emo_parser.parse_program_with_diagnostics ~file:"main.emo" ~source
    in
    (match parse_diags with [] -> () | _ -> Alcotest.fail "parse errors");
    let diags, _refs, _requires, _types =
      Emo_check.check_module_typed ~modules:[] ~current:[] ~target items
    in
    List.map
      (fun d ->
        ( (match d.Emo_support.Diagnostic.code with Some c -> c | None -> ""),
          d.Emo_support.Diagnostic.message ))
      diags
  in
  [
    tc "every build target refuses the doors by name" (fun () ->
        List.iter
          (fun target ->
            let expected = gc_refusal_expected target in
            let got = diagnostics target gc_refusal_source in
            Alcotest.(check (list string))
              (target ^ ": the refusals name the heap")
              expected (List.map snd got);
            Alcotest.(check (list string))
              (target ^ ": every refusal is E4032")
              (List.map (fun _ -> "E4032") expected)
              (List.map fst got))
          [ "typescript"; "wasm"; "beam" ]);
    tc "the admitting seats check clean" (fun () ->
        List.iter
          (fun target ->
            Alcotest.(check (list (pair string string)))
              (target ^ ": the doors check clean")
              []
              (diagnostics target gc_refusal_source))
          [ "interpreter"; "c"; "riscv64" ]);
  ]

(* The Pid render family on the seat that carries it: println,
   interpolation, to_string, and the identity eq — the root's own pid is
   what the program prints (three renders and the eq), and the interp
   and the c target both number the root 1 (the pid space's settled
   rule). The emo-db trail's record ("compares no Pids and renders no
   Pid in a string") retires with the family's lowering.

   The metal's row pins the arm its method table dropped: `to_string()`
   on a Pid passed the check and ended the image with `no such method on
   this value` there — the runtime's own `emo_to_string` knew the Pid
   all along; only the by-name dispatch had no tag for it. *)
let pid_render_source =
  {|
def show(pid Pid) {
  println(pid)
  println("${pid}")
  println(pid.to_string())
  println(pid == pid)
}

def main() {
  show(self_pid())
}

main()
|}

let pid_render_tests =
  [
    tc "c: the Pid render family answers the root's pid" (fun () ->
        let entry = scratch_entry "pid-render" pid_render_source in
        let out = Filename.concat (Filename.dirname entry) "main" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        check_run "c run"
          (run_cmd (Filename.quote out))
          "<pid 1>\n<pid 1>\n<pid 1>\ntrue\n");
    tc "riscv64: the Pid render family answers the root's pid" (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-pid-render" pid_render_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "<pid 1>\n<pid 1>\n<pid 1>\ntrue\n");
  ]

let metal_render_source =
  {|
def show(holder Map) {
  const t = holder.get("t")
  println(t.to_string())
  const m = holder.get("m")
  println(m.to_string())
  const b = holder.get("b")
  println(b.to_string())
}

println((1, 2))
println((1, 2).to_string())
println(("a", (1, 2), [3, 4]))
const b = ArrayBuilder.new()
b.push(1)
b.push(2)
show({ "t": (1, 2), "m": { "a": 1 }, "b": b })
|}

let metal_static_to_string_source =
  {|
const m = { "a": 1 }
println(m.to_string())
const b = ArrayBuilder.new()
b.push(1)
println(b.to_string())
|}

let metal_render_tests =
  [
    tc "riscv64: tuples and gradual kinds render and answer to_string"
      (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-metal-render" metal_render_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "(1, 2)\n\
           (1, 2)\n\
           (a, (1, 2), [3, 4])\n\
           (1, 2)\n\
           {\"a\": 1}\n\
           ArrayBuilder[1, 2]\n");
    tc "riscv64: a static Map and ArrayBuilder answer to_string" (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry =
          scratch_entry "riscv64-metal-static-to-string"
            metal_static_to_string_source
        in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "{\"a\": 1}\nArrayBuilder[1]\n");
  ]

(* The value kinds' churn on the metal (TOFIX T-14): a spawned process
   allocates against its own 64 KiB arena, and every turn of the loop
   used to spend it — an interpolation, a concatenation, a rendering, a
   numeric temporary, an element box and a rebinding were each a block
   no count gave back, so a few hundred turns found the carve full, the
   child died of its own heap (`heap gone in process 2`), and the root
   parked forever. The runtime counts the kinds now — a literal is a
   static cell, a built String or box is born with a claim the frame's
   pool holds to the statement's boundary — and the child answers its
   last turn's value. *)
let value_churn_source =
  {|
def churn(boss Pid, n Int64) Void {
  const a = "ab"
  var msg = ""
  var acc = 0
  const arr = [1, 2, 3, 4]
  for var i = 0; i < n; i = i + 1 {
    const _ = "v ${i}"
    const _ = a + "x"
    const _ = i.to_string()
    const _ = (i + 1) * 2
    const _ = arr[i & 3]
    acc = i + 1
    msg = "m ${i & 7}"
  }
  boss <- acc
}

const kid = do churn(self_pid(), 4000)
receive {
  total then {
    println("churn ${total}")
  }
}
|}

let builder_churn_source =
  {|
def churn(boss Pid, n Int64) Void {
  var acc = 0
  for var i = 0; i < n; i = i + 1 {
    const ss = ArrayBuilder.new()
    ss.push("s ${i & 3}")
    const sa = ss.to_array()
    acc = acc + sa.length()
    const bb = ArrayBuilder.new()
    bb.push(Box.new(i))
    const ba = bb.to_array()
    acc = acc + ba.length()
    const nums ArrayBuilder[Int64] = ArrayBuilder.new()
    nums.push(i)
    nums.push(i + 1)
    const na = nums.to_array()
    acc = acc + na.length()
  }
  boss <- acc
}

const kid = do churn(self_pid(), 4000)
receive {
  total then {
    println("builder churn ${total}")
  }
}
|}

let pid_churn_source =
  {|
def churn(boss Pid, n Int64) Void {
  var acc = 0
  for var i = 0; i < n; i = i + 1 {
    const p = self_pid()
    const q = pid_at(pid_num(p))
    const same = q == p
    const text = p.to_string()
    if same && text.length() > 0 {
      acc = acc + 1
    }
  }
  boss <- acc
}

const kid = do churn(self_pid(), 4000)
receive {
  total then {
    println("pid churn ${total}")
  }
}
|}

let atomic_churn_source =
  {|
def churn(boss Pid, n Int64) Void {
  const a Atomic[Int64] = Atomic.new(0)
  var acc = 0
  for var i = 0; i < n; i = i + 1 {
    a.store(i)
    const old = a.exchange(i + 1)
    const got = a.fetch_add(1)
    const outcome = a.compare_exchange(got + 1, i)
    const down = a.fetch_sub(1)
    if outcome[0] && old == old && down == down {
      acc = acc + 1
    }
  }
  const b Atomic[Bytes] = Atomic.new(Bytes.new(4))
  for var i = 0; i < n; i = i + 1 {
    b.store(Bytes.new(4))
    const prev = b.exchange(Bytes.new(4))
    if prev.length() == 4 && b.load().length() == 4 {
      acc = acc + 1
    }
  }
  boss <- acc
}

const kid = do churn(self_pid(), 4000)
receive {
  total then {
    println("atomic churn ${total}")
  }
}
|}

let value_churn_tests =
  [
    tc "riscv64: a child's arena holds four thousand turns of value-kind churn"
      (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-value-churn" value_churn_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64" (riscv64_payload serial, err, status) "churn 4000\n");
    tc "riscv64: a child's arena holds four thousand turns of builder churn"
      (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry =
          scratch_entry "riscv64-builder-churn" builder_churn_source
        in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "builder churn 16000\n");
    tc "riscv64: a child's arena holds four thousand turns of Pid churn"
      (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-pid-churn" pid_churn_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "pid churn 4000\n");
    tc "riscv64: a child's arena holds four thousand turns of Atomic churn"
      (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-atomic-churn" atomic_churn_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "atomic churn 8000\n");
  ]

(* The freelist walk's cap (TOFIX T-14): the Strings and the raw
   builders' arrays joined the freelist with the round, so one released
   array of six thousand boxed cells sits on the chain at once and the
   next allocation of another size class walks past every one of them.
   The cap was 4096 — sized when a carve was 64 KiB — and the walk
   named the honest chain a cycle (`freelist cycle in emo_alloc's
   serving walk`); it is 0x400000 now, four times the largest arena's
   own block count. The pin: the flood, the release, then a String the
   chain must be walked for. *)
let value_cap_source =
  {|
def flood(n Int64) Int64 {
  const bd = ArrayBuilder.new()
  for var i = 0; i < n; i = i + 1 {
    bd.push(i)
  }
  const a = bd.to_array()
  return a.length()
}

const n = 6000
const got = flood(n)
println("after ${got} of ${n}")
println("a String built past the chain: x ${n} y")
println("cap done")
|}

let value_cap_tests =
  [
    tc
      "riscv64: an allocation walks past six thousand freed blocks of another \
       class" (fun () ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-value-cap" value_cap_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          "after 6000 of 6000\n\
           a String built past the chain: x 6000 y\n\
           cap done\n");
  ]

(* The rest of the Pid family, off the beam (2026-11-25): a Pid equals by
   its number (typescript's E.self built a fresh EPid per call and the
   equality answered `a === b` — always false across calls), and
   `pid.to_string()` answers `<pid N>` (the NoMethodError the generic
   dispatch raised). The wasm's value model gains the $vpid shape — a
   lone mutable i32 is $vchar's exact shape, and the engine's canonical
   maps would let the char arm claim a Pid. The root numbers itself 1 and
   the first spawn 2, the interpreter's count. A guard naming a pattern
   binding (`who == me`) lowers on the c target — the scan peeks the
   candidate's projections before the guard — and `do blk(..)` spawns the
   closure value: the block rides the spawn's arguments as word 0 and the
   child calls it. *)
let pid_identity_source =
  {|
def child(boss Pid) {
  boss <- self_pid()
}

const me = self_pid()
const w = do child(me)
receive {
  theirs then {
    println(theirs == me)
    println(theirs == theirs)
    println(theirs)
    println(theirs.to_string())
  }
}
|}

let pid_identity_out = "false\ntrue\n<pid 2>\n<pid 2>\n"

let pid_guard_source =
  {|
const me = self_pid()
me <- (5, 7)
receive {
  (who, n) when who == me then { println("tuple match ${n}") }
  (a, b) then { println("${a} ${b}") }
}
|}

let pid_guard_out = "5 7\n"

let pid_spawn_tests =
  [
    tc "typescript: a Pid equals by its number and renders" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "ts-pid-identity" pid_identity_source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        check_run "typescript"
          (run_cmd (Printf.sprintf "node %s" (Filename.quote (out ^ ".ts"))))
          pid_identity_out);
    tc "riscv64: a Pid equals by its number and renders" (fun () ->
        (* a Pid read out of a mailbox is a dynamic receiver: the
           by-name dispatch meets the Pid's own tag *)
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let entry = scratch_entry "riscv64-pid-identity" pid_identity_source in
        let elf = Filename.concat (Filename.dirname entry) "app.elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_run "riscv64"
          (riscv64_payload serial, err, status)
          pid_identity_out);
    tc "wasm: a Pid equals by its number and renders" (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "wasm-pid-identity" pid_identity_source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0 (build_entry ~target:"wasm" entry out);
        check_run "wasm"
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote (out ^ ".wasm"))))
          pid_identity_out);
    tc "c: a guard names a pattern binding" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "c-pid-guard" pid_guard_source in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        check_run "c run" (run_cmd (Filename.quote out)) pid_guard_out);
    tc "c: a block value spawns" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-pid-spawn"
            {|
const me = self_pid()
const blk = ->(boss Pid) { boss <- 11 }
do blk(me)
receive {
  n then { println(n) }
}
|}
        in
        let out = Filename.concat (Filename.dirname entry) "app" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        check_run "c run" (run_cmd (Filename.quote out)) "11\n");
    (* A block parameter its body never reads takes no local in the
       generated C — one nobody reads is a -Wall warning, and the
       `projects/emo-wasm` runner's build carried two. *)
    tc "c: a block's unread parameter takes no local" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          scratch_entry "c-block-unread"
            {|
const ignored = ->(boss Pid) { return 7 }
const second = ->(a Int64, boss Pid) { return a + 1 }
println(ignored(self_pid()))
println(second(4, self_pid()))
|}
        in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        let main_c = read_file (Filename.concat dir ".emo-build/main.c") in
        Alcotest.(check bool)
          "no local for an unread parameter"
          (not (contains main_c "emo_value boss = __args["))
          true;
        Alcotest.(check bool)
          "a read parameter keeps its local"
          (contains main_c "emo_value a = __args[0];")
          true;
        check_run "c run" (run_cmd (Filename.quote out)) "7\n5\n");
  ]

(* The same family on the beam, where a Pid is the emo number beside the
   BEAM's own pid: the root answers `<pid 1>` through all four doors. A
   Pid there used to be the bare BEAM pid, which no arm of emo_to_str
   rendered — `examples/processes` died on its `println(gone)`. *)
let beam_pid_tests =
  [
    tc "the Pid render family answers the root's pid" (fun () ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        let entry = scratch_entry "beam-pid-render" pid_render_source in
        let dir = Filename.dirname entry in
        check_build_result "build exit" 0
          (build_entry ~target:"beam" entry (Filename.concat dir "app"));
        check_run "beam"
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          "<pid 1>\n<pid 1>\n<pid 1>\ntrue\n");
  ]

(* TOFIX T-18: `v.is(K)` for a builtin kind K compiles on every target and
   answers by the receiver's kind. A kind a target cannot hold at all
   (List on riscv64, Ref on wasm/beam/typescript, the socket handles
   on wasm/beam/riscv64) answers false after running the receiver once,
   instead of failing that target's build. *)
let is_kind_matrix_source =
  {|
const m = { "k": 1, "s": "x", "b": true }
const by = Byte.from_int64(5)
const mp = { "a": 1 }
const ab = ArrayBuilder.new()
const m2 = { "by": by, "mp": mp, "ab": ab }
def nothing() Void { }
const counter = Box.new(0)
def bump(b Box) Int64 {
  b.replace(b.read() + 1)
  return 5
}
println("k: ${m.get("k").is(Int64)} ${m.get("s").is(String)} ${m.get("b").is(Bool)} ${m2.get("by").is(Int64)} ${m2.get("by").is(Byte)} ${m2.get("ab").is(Bool)} ${m2.get("ab").is(ArrayBuilder)} ${m.get("k").is(List)} ${m.get("k").is(Ref)} ${m.get("k").is(TcpConn)} ${m.get("k").is(TcpListener)} ${m.get("k").is(UdpSocket)} ${m.get("k").is(Void)} ${m2.get("mp").is(Map)}")
println("void call: ${nothing().is(Void)} ${nothing().is(Bool)}")
const one = 1
println("void on int: ${one.is(Void)}")
println("side List: ${bump(counter).is(List)} ${counter.read()}")
println("side Ref: ${bump(counter).is(Ref)} ${counter.read()}")
println("side Tcp: ${bump(counter).is(TcpConn)} ${counter.read()}")
|}

let is_kind_matrix_out =
  "k: true true true false true false true false false false false false false \
   true\n\
   void call: true false\n\
   void on int: false\n\
   side List: false 1\n\
   side Ref: false 2\n\
   side Tcp: false 3\n"

let is_void_gradual_source =
  {|
def nothing() Void { }
const m = { "v": nothing(), "n": 1, "b": false }
const g = m.get("v")
println("g.is(Void): ${g.is(Void)}")
println("g.is(Bool): ${g.is(Bool)}")
const u = ()
println("unit.is(Void): ${u.is(Void)}")
println("eq: ${g == nothing()}")
|}

let is_void_gradual_out =
  "g.is(Void): true\ng.is(Bool): false\nunit.is(Void): false\neq: true\n"

let is_ref_metal_source =
  {|
const r = ref_new(7)
println("r.is(Ref): ${r.is(Ref)}")
const m = { "r": r }
const g = m.get("r")
println("g.is(Ref): ${g.is(Ref)}")
|}

let is_ref_metal_out = "r.is(Ref): true\ng.is(Ref): true\n"

let cross_target_is_kinds =
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 1024 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let run_built ~target name source check_golden =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    match target with
    | "c" ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        check_golden (run_cmd (Filename.quote out))
    | "typescript" ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        check_golden (run_cmd ("node " ^ Filename.quote (out ^ ".ts")))
    | "wasm" ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"wasm" entry out);
        check_golden
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote (out ^ ".wasm"))))
    | "beam" ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"beam" entry out);
        check_golden
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
    | "riscv64" ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let elf = out ^ ".elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check_golden (riscv64_payload serial, err, status)
    | _ -> invalid_arg target
  in
  let check_out what expected (out, err, status) =
    check_run what (out, err, status) expected
  in
  let matrix_target target =
    tc
      (Printf.sprintf
         "`is` on every builtin kind target answers the matrix on %s" target)
      (fun () ->
        run_built ~target ("is-matrix-" ^ target) is_kind_matrix_source
          (check_out target is_kind_matrix_out))
  in
  [
    tc "`is` on every builtin kind target answers the matrix on the interpreter"
      (fun () ->
        let entry = scratch_entry "is-matrix-interp" is_kind_matrix_source in
        Alcotest.(check string)
          "interpreter output" is_kind_matrix_out (interp_out entry));
  ]
  @ List.map matrix_target [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ]
  @ [
      tc "`is(Void)` answers on a Map-held Void and never on `()`" (fun () ->
          let entry = scratch_entry "is-void-gradual" is_void_gradual_source in
          Alcotest.(check string)
            "interpreter output" is_void_gradual_out (interp_out entry));
    ]
  @ List.map
      (fun target ->
        tc (Printf.sprintf "`is(Void)` on a Map-held Void on %s" target)
          (fun () ->
            run_built ~target
              ("is-void-gradual-" ^ target)
              is_void_gradual_source
              (check_out target is_void_gradual_out)))
      [ "typescript"; "wasm"; "beam"; "riscv64" ]
  @ [
      tc "`is(Ref)` on a Ref answers true on the interpreter" (fun () ->
          let entry = scratch_entry "is-ref-interp" is_ref_metal_source in
          Alcotest.(check string)
            "interpreter output" is_ref_metal_out (interp_out entry));
    ]
  @ List.map
      (fun target ->
        tc (Printf.sprintf "`is(Ref)` on a Ref answers true on %s" target)
          (fun () ->
            run_built ~target ("is-ref-" ^ target) is_ref_metal_source
              (check_out target is_ref_metal_out)))
      [ "c"; "riscv64" ]

let void_body_source =
  {|
class Boxed {
  def value() Int64 { return 7 }
}
def bound() Void {
  const k = 3
}
def assigned() Void {
  var n = 1
  n = n + 2
}
def stored() Void {
  var xs = [1, 2, 3]
  xs[0] = 5
}
def sent() Void {
  const me = self_pid()
  me <- 1
}
def printed() Void {
  println("x")
}
def method() Void {
  "abc".length()
}
def bare() Void {
  return
}
def empty() Void {
}
def named() Int64 { return 42 }
def tail_named() Void {
  named()
}
def tail_arrow() Void {
  const f = -> { return 9 }
  f()
}
def tail_method() Void {
  const c = Boxed.new()
  c.value()
}
def main() {
  println(bound())
  println(assigned())
  println(stored())
  println(sent())
  println(printed())
  println(method())
  println(bare())
  println(empty())
  println(tail_named())
  println(tail_arrow())
  println(tail_method())
  println(bound().is(Void))
  println(bound().to_string())
  const m = { "v": bound(), "n": 1 }
  println(m.get("v").is(Void))
  println(m.get("v") == bound())
  println([bound(), assigned()])
  println((bound(), 1))
  println(m)
}
main()
|}

let void_body_out =
  "void\n\
   void\n\
   void\n\
   void\n\
   x\n\
   void\n\
   void\n\
   void\n\
   void\n\
   42\n\
   9\n\
   7\n\
   true\n\
   void\n\
   true\n\
   true\n\
   [void, void]\n\
   (void, 1)\n\
   {\"v\": void, \"n\": 1}\n"

let void_toplevel_return_source =
  {|def main() {
  println("a")
}
println("start")
if true {
  return
}
println("after")
|}

let void_receive_tail_source =
  {|def named(tag Int64) Int64 {
  return tag + 40
}
def plain() Void {
  self_pid() <- 1
  receive {
    n then {
      println("got ${n}")
    }
  }
}
def tailed() Void {
  self_pid() <- 2
  receive {
    n then {
      named(n)
    }
  }
}
def main() {
  println(plain())
  println(tailed())
}
main()
|}

let void_receive_tail_out = "got 1\nvoid\n42\n"

let void_bare_expression_source =
  {|const twice = -> (x Int64) { x * 2 }

def cond(flag Bool) {
  if flag {
    println("then")
    41 + 1
  } else {
    println("else")
    21 * 2
  }
}

def branch(n Int64) {
  case n {
    1 then {
      println("one")
      10 + 11
    }
    default then {
      println("other")
      20 + 22
    }
  }
}

def mid(x Int64) Int64 {
  x * 2
  return x + 1
}

def loops(n Int64) {
  var k = n
  while k > 0 {
    k = k - 1
    "discard-${k}"
  }
  for var i = 0; i < 2; i = i + 1 {
    println("loop-${i}")
    i * 2
  }
}

def side(cell Box) {
  const bump = -> () {
    cell.replace(cell.read() + 1)
    return cell.read()
  }
  bump() + bump()
}

println("top")
21 * 2
println(twice(21))
println(cond(true))
println(branch(1))
println(mid(5))
loops(2)
const cell = Box.new(0)
side(cell)
println(cell.read())
println("done")
|}

let void_bare_expression_out =
  "top\n\
   void\n\
   then\n\
   void\n\
   one\n\
   void\n\
   6\n\
   loop-0\n\
   loop-1\n\
   2\n\
   done\n"

let cross_target_void_bodies =
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 1024 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let run_built ~target name source expected =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    let check (o, e, s) = check_run target (o, e, s) expected in
    match target with
    | "c" ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        check (run_cmd (Filename.quote out))
    | "typescript" ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        check (run_cmd ("node " ^ Filename.quote (out ^ ".ts")))
    | "wasm" ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"wasm" entry out);
        check
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote (out ^ ".wasm"))))
    | "beam" ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ();
        check_build_result "build exit" 0 (build_entry ~target:"beam" entry out);
        check
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
    | "riscv64" ->
        if not (Lazy.force riscv64_available) then Alcotest.skip ();
        let elf = out ^ ".elf" in
        check_build_result "build exit" 0
          (build_entry ~target:"riscv64" entry elf);
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote elf))
        in
        check (riscv64_payload serial, err, status)
    | _ -> invalid_arg target
  in
  let all_targets = [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ] in
  let hosted = [ "c"; "typescript"; "wasm"; "beam" ] in
  [
    tc "a Void body answers the interpreter's value on the interpreter"
      (fun () ->
        let entry = scratch_entry "void-body-interp" void_body_source in
        Alcotest.(check string)
          "interpreter output" void_body_out (interp_out entry));
  ]
  @ List.map
      (fun target ->
        tc
          (Printf.sprintf "a Void body answers the interpreter's value on %s"
             target)
          (fun () ->
            run_built ~target ("void-body-" ^ target) void_body_source
              void_body_out))
      all_targets
  @ [
      tc "a top-level bare return ends the run as Void" (fun () ->
          let entry =
            scratch_entry "void-toplevel-return" void_toplevel_return_source
          in
          Alcotest.(check string) "interpreter output" "start\n"
            (interp_out entry));
    ]
  @ List.map
      (fun target ->
        tc
          (Printf.sprintf "a top-level bare return ends the run on %s" target)
          (fun () ->
            run_built ~target
              ("void-toplevel-return-" ^ target)
              void_toplevel_return_source "start\n"))
      all_targets
  @ [
      tc "a tail receive branch answers Void or the closure's value" (fun () ->
          let entry =
            scratch_entry "void-receive-tail" void_receive_tail_source
          in
          Alcotest.(check string) "interpreter output" void_receive_tail_out
            (interp_out entry));
    ]
  @ List.map
      (fun target ->
        tc
          (Printf.sprintf "a tail receive branch answers on %s" target)
          (fun () ->
            run_built ~target
              ("void-receive-tail-" ^ target)
              void_receive_tail_source void_receive_tail_out))
      hosted
  @ [
      tc "a bare trailing expression evaluates for effect and answers Void" (fun () ->
          let entry =
            scratch_entry "void-bare-expression"
              void_bare_expression_source
          in
          Alcotest.(check string)
            "interpreter output" void_bare_expression_out (interp_out entry));
    ]
  @ List.map
      (fun target ->
        tc
          (Printf.sprintf
             "a bare trailing expression evaluates for effect and answers Void \
              on %s"
             target)
          (fun () ->
            run_built ~target
              ("void-bare-expression-" ^ target)
              void_bare_expression_source void_bare_expression_out))
      hosted

let arg_bind_rows =
  [
    ( "string_param",
      {|def shout(text String) Int64 { return text.length() }
const m = {"k": 1, "s": "x"}
println(shout(m.get("k")))
|},
      "argument `text` expects String, got Int64" );
    ( "int_param",
      {|def add(n Int64) Int64 { return n + 1 }
const m = {"k": "oops", "n": 99}
println(add(m.get("k")))
|},
      "argument `n` expects Int64, got String" );
    ( "tuple_arity",
      {|def take(pair (Int64, String)) String { return pair[1] }
const m = {"k": (1, "x", true), "s": "x"}
println(take(m.get("k")))
|},
      "argument `pair` expects (Int64, String), got a tuple of 3 elements" );
    ( "tuple_kind",
      {|def take(pair (Int64, String)) String { return pair[1] }
const m = {"k": "not a tuple", "s": 1}
println(take(m.get("k")))
|},
      "argument `pair` expects (Int64, String), got String" );
    ( "array_param",
      {|def first(xs Array[Int64]) Int64 { return xs[0] }
const m = {"k": "nope", "n": 5}
println(first(m.get("k")))
|},
      "argument `xs` expects Array[Int64], got String" );
    ( "method_param",
      {|class Greeter {
  def greet(name String) String { return "hi " + name }
}
const g = Greeter.new()
const m = {"k": 42, "s": "s"}
println(g.greet(m.get("k")))
|},
      "argument `name` expects String, got Int64" );
    ( "iface_param",
      {|interface Incr {
  def inc(n Int64) Int64
}
class Inc {
  def inc(n Int64) Int64 { return n + 1 }
}
const c Incr = Inc.new()
const m = {"k": "bad", "s": 1}
println(c.inc(m.get("k")))
|},
      "argument `n` expects Int64, got String" );
    ( "closure_param",
      {|const f = -> (text String) {
  return text
}
const m = {"k": 99, "s": "x"}
println(f(m.get("k")))
|},
      "argument `text` expects String, got Int64" );
    ( "tail_param",
      {|const m = {"good": "fine text", "bad": 42}
def spin(n Int64, text String) String {
  if n == 0 {
    return text
  }
  return spin(n - 1, m.get(if n == 1 { "bad" } else { "good" }))
}
println(spin(3, m.get("good")))
|},
      "argument `text` expects String, got Int64" );
  ]

let arg_bind_ok_source =
  {|class Boxy {
  def init(n Int64) {
    self.v = n
  }
}
class Greeter {
  def greet(name String) String { return "hi " + name }
}
def shout(text String) Int64 { return text.length() }
def add(n Int64) Int64 { return n + 1 }
def take(pair (Int64, String)) String { return pair[1] }
def pair_up(first Int64, second String) String { return "${first}:${second}" }
def use_atomic(a Atomic) Int64 { return a.load().length() }
const m = {"s": "hello", "n": 7, "t": (9, "ok"), "o": Greeter.new(), "ab": Atomic.new("abcd".to_bytes())}
println(shout(m.get("s")))
println(add(m.get("n")))
println(take(m.get("t")))
println(pair_up(first: m.get("n"), second: m.get("s")))
const f = -> (text String) { return text.length() }
println(f(m.get("s")))
const g = m.get("o")
println(g.greet(m.get("s")))
println(Boxy.new(m.get("n")).v)
println(use_atomic(m.get("ab")))
|}

let arg_bind_ok_out = "5\n8\nok\n7:hello\n5\nhi hello\n7\n4\n"

let cross_target_arg_bind =
  let interp_run entry =
    let dir = Filename.dirname entry in
    in_dir dir (fun () ->
        capture_stderr (fun () ->
            Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
  in
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 1024 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let build target name source =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    check_build_result "build exit" 0 (build_entry ~target entry out);
    (dir, out)
  in
  let run_positive ~target name =
    let dir, out = build target name arg_bind_ok_source in
    match target with
    | "c" -> check_run target (run_cmd (Filename.quote out)) arg_bind_ok_out
    | "typescript" ->
        check_run target
          (run_cmd ("node " ^ Filename.quote (out ^ ".ts")))
          arg_bind_ok_out
    | "wasm" ->
        check_run target
          (run_cmd
             (Printf.sprintf "node %s %s"
                (Filename.quote (Lazy.force wasm_runner_path))
                (Filename.quote (out ^ ".wasm"))))
          arg_bind_ok_out
    | "beam" ->
        check_run target
          (run_cmd
             (Printf.sprintf
                "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
                (Filename.quote dir)))
          arg_bind_ok_out
    | "riscv64" ->
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote (out ^ ".elf")))
        in
        check_run target (riscv64_payload serial, err, status) arg_bind_ok_out
    | _ -> invalid_arg target
  in
  let targets =
    [
      ( "c",
        "runtime error: ",
        70,
        fun () -> if not (Lazy.force cc_available) then Alcotest.skip () );
      ( "typescript",
        "error[E3010]: uncaught exception: ",
        70,
        fun () -> if not (Lazy.force node_available) then Alcotest.skip () );
      ( "wasm",
        "ABORT: ",
        1,
        fun () -> if not (Lazy.force node_available) then Alcotest.skip () );
      ( "beam",
        "runtime error: ",
        70,
        fun () ->
          skip_unless_beam ();
          if not (Lazy.force beam_ready) then Alcotest.skip () );
      ( "riscv64",
        "emo runtime: ",
        70,
        fun () -> if not (Lazy.force riscv64_available) then Alcotest.skip () );
    ]
  in
  let interp_tests =
    List.map
      (fun (row, source, sentence) ->
        tc
          (Printf.sprintf "interpreter refuses a dynamic argument mismatch (%s)"
             row) (fun () ->
            let entry =
              scratch_entry (Printf.sprintf "arg-bind-%s-interp" row) source
            in
            let code, err = interp_run entry in
            Alcotest.(check int) "interpreter exit" 70 code;
            Alcotest.(check bool)
              "sentence" true
              (contains err ("error[E3007]: " ^ sentence))))
      arg_bind_rows
  in
  let compiled_tests =
    List.concat_map
      (fun (target, prefix, code, available) ->
        List.map
          (fun (row, source, sentence) ->
            tc
              (Printf.sprintf
                 "a dynamic argument mismatch refuses at the call on %s: %s"
                 target row) (fun () ->
                available ();
                let dir, out =
                  build target
                    (Printf.sprintf "arg-bind-%s-%s" row target)
                    source
                in
                let text, status =
                  match target with
                  | "c" ->
                      let _, err, s = run_cmd (Filename.quote out) in
                      (err, s)
                  | "typescript" ->
                      let _, err, s =
                        run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
                      in
                      (err, s)
                  | "wasm" ->
                      let _, err, s =
                        run_cmd
                          (Printf.sprintf "node %s %s"
                             (Filename.quote (Lazy.force wasm_runner_path))
                             (Filename.quote (out ^ ".wasm")))
                      in
                      (err, s)
                  | "beam" ->
                      let _, err, s =
                        run_cmd
                          (Printf.sprintf
                             "erl -noshell -pa %s -eval 'app:main(), \
                              erlang:halt(0).'"
                             (Filename.quote dir))
                      in
                      (err, s)
                  | "riscv64" ->
                      let serial, _, s =
                        run_cmd
                          (Printf.sprintf
                             "qemu-system-riscv64 -machine virt -nographic \
                              -kernel %s"
                             (Filename.quote (out ^ ".elf")))
                      in
                      (serial, s)
                  | _ -> assert false
                in
                Alcotest.(check bool)
                  "sentence" true
                  (contains text (prefix ^ sentence));
                match status with
                | Unix.WEXITED n -> Alcotest.(check int) "exit" code n
                | Unix.WSIGNALED n ->
                    Alcotest.fail (Printf.sprintf "died on signal %d" n)
                | Unix.WSTOPPED n ->
                    Alcotest.fail (Printf.sprintf "stopped on signal %d" n)))
          arg_bind_rows)
      targets
  in
  let positive_interp =
    tc "good gradual arguments run on the interpreter" (fun () ->
        let entry = scratch_entry "arg-bind-ok-interp" arg_bind_ok_source in
        Alcotest.(check string)
          "interpreter output" arg_bind_ok_out (interp_out entry))
  in
  let positive_compiled =
    List.map
      (fun (target, _, _, available) ->
        tc (Printf.sprintf "good gradual arguments run on %s" target) (fun () ->
            available ();
            run_positive ~target ("arg-bind-ok-" ^ target)))
      targets
  in
  interp_tests @ compiled_tests @ (positive_interp :: positive_compiled)

let debug_quote_map_source =
  {|def ctrl(b Int64) String {
  const raw = Bytes.new(1)
  raw.set(0, b)
  return raw.to_string()
}

const k = "k" + ctrl(27) + ctrl(0) + ctrl(8) + ctrl(9) + ctrl(10) + ctrl(13) + "\"\\网"
const v = "v" + ctrl(7) + ctrl(11) + ctrl(12) + ctrl(31) + ctrl(127) + "\n\t\r"
const m = { k: v }
println(m)
|}

let debug_quote_map_out =
  "{\"k\\033\\000\\010\\t\\n\\r\\\"\\\\网\": \
   \"v\\007\\013\\014\\037\127\\n\\t\\r\"}\n"

let debug_quote_inst_source =
  {|class Box2 {
  def init(s String, m String) {
    self.s = s
    self.m = m
  }
}
const raw = Bytes.new(2)
raw.set(0, 27)
raw.set(1, 0)
const s = raw.to_string() + "\n\t\r\"\\网"
println(Box2.new(s, "second\nline"))
|}

let debug_quote_inst_out =
  "#Box2(s: \"\\033\\000\\n\\t\\r\\\"\\\\网\", m: \"second\\nline\")\n"

let debug_quote_miss_source =
  {|def ctrl(b Int64) String {
  const raw = Bytes.new(1)
  raw.set(0, b)
  return raw.to_string()
}
const m = { "a": 1 }
m.get("miss" + ctrl(27) + ctrl(8) + "\n")
|}

let debug_quote_miss_sentence = "no key \"miss\\033\\010\\n\" in this Map"

let debug_quote_nested_map_source =
  {|const b = ArrayBuilder.new()
b.push("q")
b.push("r")
println({ "arr": ["a", "b"], "tup": ("x", "y"), "box": b, "inner": { "in": ["deep"] } })
println(["a", "b"])
println(("x", "y"))
println(b)
|}

let debug_quote_nested_map_out =
  "{\"arr\": [\"a\", \"b\"], \"tup\": (\"x\", \"y\"), \"box\": \
   ArrayBuilder[\"q\", \"r\"], \"inner\": {\"in\": [\"deep\"]}}\n\
   [a, b]\n\
   (x, y)\n\
   ArrayBuilder[q, r]\n"

let debug_quote_nested_list_source =
  {|const xs = List.new(["l1", "l2"])
println({ "xs": xs })
println(xs)
|}

let debug_quote_nested_list_out = "{\"xs\": List[\"l1\", \"l2\"]}\nList[l1, l2]\n"

let debug_quote_nested_inst_source =
  {|class Holder {
  def init() {
    self.arr = ["a", "b"]
    self.pair = ("x", "y")
    self.tbl = { "k": ["deep"] }
  }
}
println(Holder.new())
|}

let debug_quote_nested_inst_out =
  "#Holder(arr: [\"a\", \"b\"], pair: (\"x\", \"y\"), tbl: {\"k\": \
   [\"deep\"]})\n"

let cross_target_debug_quote =
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 1024 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let interp_run entry =
    let dir = Filename.dirname entry in
    in_dir dir (fun () ->
        capture_stderr (fun () ->
            Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
  in
  let build target name source =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    check_build_result "build exit" 0 (build_entry ~target entry out);
    (dir, out)
  in
  let run_built ~target dir out =
    match target with
    | "c" -> run_cmd (Filename.quote out)
    | "typescript" -> run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
    | "wasm" ->
        run_cmd
          (Printf.sprintf "node %s %s"
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote (out ^ ".wasm")))
    | "beam" ->
        run_cmd
          (Printf.sprintf
             "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
             (Filename.quote dir))
    | "riscv64" ->
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote (out ^ ".elf")))
        in
        (riscv64_payload serial, err, status)
    | _ -> invalid_arg target
  in
  let availability target =
    match target with
    | "c" -> if not (Lazy.force cc_available) then Alcotest.skip ()
    | "typescript" | "wasm" ->
        if not (Lazy.force node_available) then Alcotest.skip ()
    | "beam" ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ()
    | "riscv64" -> if not (Lazy.force riscv64_available) then Alcotest.skip ()
    | _ -> ()
  in
  let golden_case ~row source expected targets =
    let interp_test =
      tc (Printf.sprintf "%s renders on the interpreter" row) (fun () ->
          let entry = scratch_entry (row ^ "-interp") source in
          Alcotest.(check string)
            "interpreter output" expected (interp_out entry))
    in
    let compiled_tests =
      List.map
        (fun target ->
          tc (Printf.sprintf "%s renders on %s" row target) (fun () ->
              availability target;
              let dir, out =
                build target (Printf.sprintf "%s-%s" row target) source
              in
              check_run target (run_built ~target dir out) expected))
        targets
    in
    interp_test :: compiled_tests
  in
  let map_tests =
    golden_case ~row:"debug map strings" debug_quote_map_source
      debug_quote_map_out
      [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ]
  in
  let nested_map_tests =
    golden_case ~row:"debug nested map strings"
      debug_quote_nested_map_source debug_quote_nested_map_out
      [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ]
  in
  let nested_list_tests =
    golden_case ~row:"debug nested list strings"
      debug_quote_nested_list_source debug_quote_nested_list_out
      [ "c"; "typescript"; "wasm"; "beam" ]
  in
  let inst_tests =
    golden_case ~row:"debug instance fields" debug_quote_inst_source
      debug_quote_inst_out
      [ "c"; "typescript"; "wasm"; "beam" ]
  in
  let nested_inst_tests =
    golden_case ~row:"debug nested instance fields"
      debug_quote_nested_inst_source debug_quote_nested_inst_out
      [ "c"; "typescript"; "wasm"; "beam" ]
  in
  let miss_targets =
    [
      ("c", "runtime error: " ^ debug_quote_miss_sentence, 70);
      ( "typescript",
        "error[E3010]: uncaught exception: " ^ debug_quote_miss_sentence,
        70 );
      ("wasm", "ABORT: " ^ debug_quote_miss_sentence, 1);
      ("beam", "runtime error: " ^ debug_quote_miss_sentence, 70);
    ]
  in
  let miss_interp =
    tc "a Map miss renders its key in the interpreter's debug form" (fun () ->
        let entry =
          scratch_entry "debug-quote-miss-interp" debug_quote_miss_source
        in
        let code, err = interp_run entry in
        Alcotest.(check int) "interpreter exit" 70 code;
        Alcotest.(check bool)
          "miss sentence" true
          (contains err ("error[E3004]: " ^ debug_quote_miss_sentence)))
  in
  let miss_compiled =
    List.map
      (fun (target, expected_text, expected_exit) ->
        tc
          (Printf.sprintf
             "a Map miss renders its key in the interpreter's debug form on %s"
             target) (fun () ->
            availability target;
            let dir, out =
              build target
                ("debug-quote-miss-" ^ target)
                debug_quote_miss_source
            in
            let out_s, err, status = run_built ~target dir out in
            let text = out_s ^ err in
            Alcotest.(check bool) "miss text" true (contains text expected_text);
            match status with
            | Unix.WEXITED n -> Alcotest.(check int) "exit" expected_exit n
            | Unix.WSIGNALED n ->
                Alcotest.fail (Printf.sprintf "died on signal %d" n)
            | Unix.WSTOPPED n ->
                Alcotest.fail (Printf.sprintf "stopped on signal %d" n)))
      miss_targets
  in
  map_tests @ nested_map_tests @ nested_list_tests @ inst_tests
  @ nested_inst_tests
  @ (miss_interp :: miss_compiled)

let cross_target_binding_mismatch =
  let source =
    {|def load() (R, String) {
  return (R.error, "no such file")
}
const (R.ok, body) = load()
println(body)
|}
  in
  let sentence =
    "`load` returned a value that does not match this binding pattern: the \
     value is (R.error, \"no such file\")"
  in
  let c_case =
    tc
      "c: a destructured binding mismatch names the call and the value"
      (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry = scratch_entry "binding-mismatch-c" source in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0 (build_entry ~target:"c" entry out);
        let out_s, err, status = run_cmd (Filename.quote out) in
        Alcotest.(check string) "stdout" "" out_s;
        Alcotest.(check bool)
          "sentence" true
          (contains err ("runtime error: " ^ sentence));
        match status with
        | Unix.WEXITED n -> Alcotest.(check int) "exit" 70 n
        | Unix.WSIGNALED n ->
            Alcotest.fail (Printf.sprintf "died on signal %d" n)
        | Unix.WSTOPPED n ->
            Alcotest.fail (Printf.sprintf "stopped on signal %d" n))
  in
  let ts_case =
    tc
      "typescript: a destructured binding mismatch names the call and the value"
      (fun () ->
        if not (Lazy.force node_available) then Alcotest.skip ();
        let entry = scratch_entry "binding-mismatch-ts" source in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"typescript" entry out);
        let out_s, err, status =
          run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
        in
        Alcotest.(check string) "stdout" "" out_s;
        Alcotest.(check bool)
          "sentence" true
          (contains err
             ("error[E3010]: uncaught exception: " ^ sentence));
        match status with
        | Unix.WEXITED n -> Alcotest.(check int) "exit" 70 n
        | Unix.WSIGNALED n ->
            Alcotest.fail (Printf.sprintf "died on signal %d" n)
        | Unix.WSTOPPED n ->
            Alcotest.fail (Printf.sprintf "stopped on signal %d" n))
  in
  [ c_case; ts_case ]

let cross_target_uncaught =
  let data_source =
    {|def f() {
  raise Exception.with_data("disk blew", { "op": "connect", "peer": "10.0.0.1:443" })
}
f()
|}
  in
  let empty_source = {|raise Exception.with_data("bare", {})|} in
  let data_body =
    "disk blew (data: {\"op\": \"connect\", \"peer\": \"10.0.0.1:443\"})"
  in
  let interp_run entry =
    let dir = Filename.dirname entry in
    in_dir dir (fun () ->
        capture_stderr (fun () ->
            Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
  in
  let build target name source =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    check_build_result "build exit" 0 (build_entry ~target entry out);
    (dir, out)
  in
  let run_built ~target dir out =
    match target with
    | "c" -> run_cmd (Filename.quote out)
    | "typescript" -> run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
    | "wasm" ->
        run_cmd
          (Printf.sprintf "node %s %s"
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote (out ^ ".wasm")))
    | "beam" ->
        run_cmd
          (Printf.sprintf
             "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
             (Filename.quote dir))
    | "riscv64" ->
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote (out ^ ".elf")))
        in
        (riscv64_payload serial, err, status)
    | _ -> invalid_arg target
  in
  let availability target =
    match target with
    | "c" -> if not (Lazy.force cc_available) then Alcotest.skip ()
    | "typescript" | "wasm" ->
        if not (Lazy.force node_available) then Alcotest.skip ()
    | "beam" ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ()
    | "riscv64" -> if not (Lazy.force riscv64_available) then Alcotest.skip ()
    | _ -> ()
  in
  let check_exit label expected = function
    | Unix.WEXITED n -> Alcotest.(check int) label expected n
    | Unix.WSIGNALED n -> Alcotest.failf "%s died on signal %d" label n
    | Unix.WSTOPPED n -> Alcotest.failf "%s stopped on signal %d" label n
  in
  let case ~name ~source ~rows ~interp_text ~extra =
    let interp =
      tc (Printf.sprintf "%s renders on the interpreter" name) (fun () ->
          let entry = scratch_entry (name ^ "-interp") source in
          let code, err = interp_run entry in
          Alcotest.(check int) "interpreter exit" 1 code;
          Alcotest.(check bool)
            "interpreter sentence" true
            (contains err interp_text);
          Option.iter
            (fun absent ->
              Alcotest.(check bool)
                "no extra suffix" false (contains err absent))
            extra)
    in
    let compiled =
      List.map
        (fun (target, expected_text, expected_exit) ->
          tc (Printf.sprintf "%s renders on %s" name target) (fun () ->
              availability target;
              let dir, out = build target (name ^ "-" ^ target) source in
              let out_s, err, status = run_built ~target dir out in
              let text = out_s ^ err in
              Alcotest.(check bool)
                "target sentence" true
                (contains text expected_text);
              Option.iter
                (fun absent ->
                  Alcotest.(check bool)
                    "no extra suffix" false (contains text absent))
                extra;
              check_exit "target exit" expected_exit status))
        rows
    in
    interp :: compiled
  in
  let data_tests =
    case ~name:"uncaught data raise" ~source:data_source
      ~rows:
        [
          ("c", "uncaught exception: " ^ data_body, 1);
          ("typescript", "error[E3010]: uncaught exception: " ^ data_body, 70);
          ("wasm", "ABORT: " ^ data_body, 1);
          ("beam", "uncaught exception: " ^ data_body, 1);
          ("riscv64", "emo runtime: " ^ data_body, 70);
        ]
      ~interp_text:("error[E3010]: uncaught exception: " ^ data_body)
      ~extra:None
  in
  let empty_tests =
    case ~name:"uncaught empty-data raise" ~source:empty_source
      ~rows:
        [
          ("c", "uncaught exception: bare", 1);
          ("typescript", "error[E3010]: uncaught exception: bare", 70);
          ("wasm", "ABORT: bare", 1);
          ("beam", "uncaught exception: bare", 1);
          ("riscv64", "emo runtime: bare", 70);
        ]
      ~interp_text:"error[E3010]: uncaught exception: bare"
      ~extra:(Some "(data:")
  in
  data_tests @ empty_tests

let cross_target_finite_float =
  let interp_run entry =
    let dir = Filename.dirname entry in
    in_dir dir (fun () ->
        capture_stderr (fun () ->
            Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
  in
  let interp_out entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 256 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:"main.emo" ~color:false ~error_limit:20))
    in
    Alcotest.(check int) "interpreter exit" 0 code;
    Buffer.contents out
  in
  let build target name source =
    let entry = scratch_entry name source in
    let dir = Filename.dirname entry in
    let out = Filename.concat dir "app" in
    check_build_result "build exit" 0 (build_entry ~target entry out);
    (dir, out)
  in
  let run_built ~target dir out =
    match target with
    | "c" -> run_cmd (Filename.quote out)
    | "typescript" -> run_cmd ("node " ^ Filename.quote (out ^ ".ts"))
    | "wasm" ->
        run_cmd
          (Printf.sprintf "node %s %s"
             (Filename.quote (Lazy.force wasm_runner_path))
             (Filename.quote (out ^ ".wasm")))
    | "beam" ->
        run_cmd
          (Printf.sprintf
             "erl -noshell -pa %s -eval 'app:main(), erlang:halt(0).'"
             (Filename.quote dir))
    | "riscv64" ->
        let serial, err, status =
          run_cmd
            (Printf.sprintf
               "qemu-system-riscv64 -machine virt -nographic -kernel %s"
               (Filename.quote (out ^ ".elf")))
        in
        (riscv64_payload serial, err, status)
    | _ -> invalid_arg target
  in
  let availability target =
    match target with
    | "c" -> if not (Lazy.force cc_available) then Alcotest.skip ()
    | "typescript" | "wasm" ->
        if not (Lazy.force node_available) then Alcotest.skip ()
    | "beam" ->
        skip_unless_beam ();
        if not (Lazy.force beam_ready) then Alcotest.skip ()
    | "riscv64" -> if not (Lazy.force riscv64_available) then Alcotest.skip ()
    | _ -> ()
  in
  let check_exit label expected = function
    | Unix.WEXITED n -> Alcotest.(check int) label expected n
    | Unix.WSIGNALED n -> Alcotest.failf "%s died on signal %d" label n
    | Unix.WSTOPPED n -> Alcotest.failf "%s stopped on signal %d" label n
  in
  let refusal_case ~name ~source ~interp_text ~rows =
    let interp =
      tc (Printf.sprintf "%s refuses on the interpreter" name) (fun () ->
          let entry = scratch_entry (name ^ "-interp") source in
          let code, err = interp_run entry in
          Alcotest.(check int) "interpreter exit" 70 code;
          Alcotest.(check bool)
            "interpreter sentence" true
            (contains err interp_text))
    in
    let compiled =
      List.map
        (fun (target, expected_text, expected_exit) ->
          tc (Printf.sprintf "%s refuses on %s" name target) (fun () ->
              availability target;
              let dir, out = build target (name ^ "-" ^ target) source in
              let out_s, err, status = run_built ~target dir out in
              let text = out_s ^ err in
              Alcotest.(check bool)
                "target sentence" true
                (contains text expected_text);
              check_exit "target exit" expected_exit status))
        rows
    in
    interp :: compiled
  in
  let positive_case ~name ~source ~expected =
    let interp =
      tc (Printf.sprintf "%s succeeds on the interpreter" name) (fun () ->
          let entry = scratch_entry (name ^ "-interp") source in
          Alcotest.(check string) "interpreter output" expected
            (interp_out entry))
    in
    let compiled =
      List.map
        (fun target ->
          tc (Printf.sprintf "%s succeeds on %s" name target) (fun () ->
              availability target;
              let dir, out = build target (name ^ "-" ^ target) source in
              let out_s, err, status = run_built ~target dir out in
              check_exit "target exit" 0 status;
              Alcotest.(check string) "target output" expected
                (out_s ^ err)))
        [ "c"; "typescript"; "wasm"; "beam"; "riscv64" ]
    in
    interp :: compiled
  in
  let sqrt_rows =
    [
      ("c", "runtime error: float overflow", 70);
      ("typescript", "error[E3010]: uncaught exception: float overflow", 70);
      ("wasm", "ABORT: float overflow", 1);
      ("beam", "runtime error: float overflow", 70);
      ("riscv64", "emo runtime: float overflow", 70);
    ]
  in
  let bits_rows =
    [
      ("c", "runtime error: from_bits met a NaN payload", 70);
      ( "typescript",
        "error[E3010]: uncaught exception: from_bits met a NaN payload",
        70 );
      ("wasm", "ABORT: from_bits met a NaN payload", 1);
      ("beam", "runtime error: from_bits met a NaN payload", 70);
      ("riscv64", "emo runtime: from_bits met a NaN payload", 70);
    ]
  in
  let finite_source =
    {|const m = { "x": 2.25 }
println((0.0 + 2.25).sqrt())
println(m.get("x").sqrt())
println(Float64.from_bits(4607182418800017408))
|}
  in
  let sqrt_source = {|println((0.0 - 1.0).sqrt())|} in
  let inf_source =
    {|println(Float64.from_bits(9218868437227405312))|}
  in
  let nan_source =
    {|println(Float64.from_bits(9221120237041090560))|}
  in
  let sqrt_tests =
    refusal_case ~name:"sqrt of a negative float" ~source:sqrt_source
      ~interp_text:"error[E3015]: float overflow" ~rows:sqrt_rows
  in
  let inf_tests =
    refusal_case ~name:"from_bits of infinity" ~source:inf_source
      ~interp_text:"error[E3015]: from_bits met a NaN payload"
      ~rows:bits_rows
  in
  let nan_tests =
    refusal_case ~name:"from_bits of NaN" ~source:nan_source
      ~interp_text:"error[E3015]: from_bits met a NaN payload"
      ~rows:bits_rows
  in
  let finite_tests =
    positive_case ~name:"finite sqrt and from_bits" ~source:finite_source
      ~expected:"1.5\n1.5\n1.0\n"
  in
  sqrt_tests @ inf_tests @ nan_tests @ finite_tests

let wasm_gc_corpus_manifest =
  {|package {
  name = "emo/wasm-gc-corpus"
  version = "0.1.0"
  targets = ["c"]

  deps {
    "wasm" = "0.1.0"
  }
}
|}

let wasm_gc_corpus_source =
  {wasm|import "wasm"

def nibble(b Int64) Int64 {
  if b >= 48 && b <= 57 { return b - 48 }
  if b >= 97 && b <= 102 { return b - 87 }
  if b >= 65 && b <= 70 { return b - 55 }
  return 0 - 1
}

def from_hex(text String) Bytes {
  const src = text.to_bytes()
  const out = Bytes.new(src.length() / 2)
  var i = 0
  while i < out.length() {
    out.set(i, nibble(src.get(i * 2)) * 16 + nibble(src.get(i * 2 + 1)))
    i = i + 1
  }
  return out
}

def check(name String, bytes Bytes) Void {
  const outcome = wasm.decode(bytes)
  if !outcome[0] {
    println(name + ": " + outcome[1] + " at " + outcome[2].to_string() + ": " + outcome[3])
    raise Exception.new(message: "wasm corpus module rejected")
  }
}
check("gc/array_init_data.wast:216", from_hex("0061736d01000000018880808000025e7b016000017f03828080800001010788808080000104696e697400000c8180808000010aa88080800001a280808000010164004101fb070021002000410041004101fb12000020004100fb0b00fd1b010b0b9380808000010110000102030405060708090a0b0c0d0e0f"))
check("gc/array_new_data.wast:137", from_hex("0061736d01000000018880808000025e7b016000017f038280808000010107878080800001036e657700000c8180808000010a98808080000192808080000041004101fb0900004100fb0b00fd1b030b0b9380808000010110000102030405060708090a0b0c0d0e0f"))
check("gc/i31.wast:128", from_hex("0061736d010000000186808080000160017f017f028a808080000103656e760167037f000382808080000100048d80808000014000646c0103032300fb1c0b078780808000010367657400000a8e808080000188808080000020002500fb1e0b"))
check("type-rec.wast:3", from_hex("0061736d0100000001ba8080800008600164000164004e02600164020060000164014e006000006000004e03600000600000600000600164080164084e026001640a006000016409"))
check("gc/array_copy.wast:54", from_hex("0061736d01000000019580808000055e78005e780160017f017f60000060037f7f7f000387808080000602030304030306958080800002640000410a410cfb06000b640101410cfb07010b078581808000060d61727261795f6765745f6e746800001461727261795f636f70792d6e756c6c2d6c65667400011561727261795f636f70792d6e756c6c2d726967687400020a61727261795f636f707900031961727261795f636f70795f6f7665726c61705f746573742d3100041961727261795f636f70795f6f7665726c61705f746573742d3200050c8180808000010a9a818080000689808080000023012000fb0d010b908080800000d0014100230041004100fb1101000b90808080000023014100d00041004100fb1101000b90808080000023012000230020012002fb1101000ba180808000010164014100410cfb09010021002000410120004100410bfb110101200024010ba180808000010164014100410cfb09010021002000410020004101410bfb110101200024010b0b8f8080800001010c6162636465666768696a6b6c"))
check("gc/type-subtyping.wast:37", from_hex("0061736d010000000199808080000350005f016e005001005f016401005001015f026401007f00"))
check("gc/type-subtyping.wast:43", from_hex("0061736d0100000001a0808080000250005f027f006400004e025001005f027f006402005001005f027f00640100"))
check("gc/type-subtyping.wast:68", from_hex("0061736d0100000001ac80808000044e03500060027f64020050010060027f64010050010160027f640000600164000060016401006001640200038480808000030304050aae8080800003868080800000200010000b8a808080000020001000200010010b8e80808000002000100020001001200010020b"))
check("gc/type-subtyping.wast:89", from_hex("0061736d0100000001c880808000054e0250006000027f640150006000027d64004e045001006000027f64055001016000027d64045001006000027f64035001016000027d6402600164000060016402006001640400038480808000030607080aaa8080800003868080800000200010000b8a808080000020001000200010010b8a808080000020001000200010020b"))
check("gc/type-subtyping.wast:283", from_hex("0061736d01000000019a808080000450006000017050010060000163015001016000016302600000038b808080000a00010203030303030303048580808000017001030307b780808000070372756e0003056661696c310004056661696c320005056661696c330006056661696c340007056661696c350008056661696c360009098f80808000010441000b03d2000bd2010bd2020b0a80828080000a848080800000d0700b848080800000d0010b848080800000d0020bf98080800000027041001100000b027041011100000b027041021100000b02630141011101000b02630141021101000b02630241021102000b02630041002500fb16000b02630041012500fb16000b02630041022500fb16000b02630141012500fb16010b02630141022500fb16010b02630241022500fb16020b0c000b8d808080000002630141001101000b0c000b8d808080000002630141001102000b0c000b8d808080000002630141011102000b0c000b8b808080000041002500fb16010c000b8b808080000041002500fb16020c000b8b808080000041012500fb16020c000b"))
check("gc/type-subtyping.wast:373", from_hex("0061736d01000000019580808000045000600000500100600000500101600000600000038680808000050102030303048680808000016301010202079780808000030372756e0002056661696c310003056661696c320004098f8080800001060041000b630102d2000bd2010b0ac780808000058280808000000b8280808000000b9b8080800000410011000041011100004100110100410111010041011102000b87808080000041001102000b87808080000041001103000b"))
check("gc/type-subtyping.wast:540", from_hex("0061736d01000000019780808000035000600001705001006000016301500101600001630203848080800003000102079080808000030266300000026631000102663200020a9c8080800003848080800000d0700b848080800000d0010b848080800000d0020b"))
check("gc/type-subtyping.wast:551", from_hex("0061736d01000000019780808000035000600001705001006000016301500101600001630202ab8080800006014d0266300000014d0266310000014d0266310001014d0266320000014d0266320001014d0266320002"))
check("gc/type-subtyping.wast:565", from_hex("0061736d01000000019780808000035000600001705001006000016301500101600001630202888080800001014d0266300001"))
check("gc/type-subtyping.wast:575", from_hex("0061736d01000000019780808000035000600001705001006000016301500101600001630202888080800001014d0266300002"))
check("gc/type-subtyping.wast:585", from_hex("0061736d01000000019780808000035000600001705001006000016301500101600001630202888080800001014d0266310002"))
println("ok")
|wasm}

let wasm_gc_corpus_tests =
  let run_interpreter entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 256 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:(Filename.basename entry) ~color:false
                ~error_limit:20))
    in
    (code, Buffer.contents out)
  in
  [
    tc "the pin2 GC corpus modules decode and validate on the interpreter"
      (fun () ->
        let entry =
          fixture ~manifest:wasm_gc_corpus_manifest "wasm-gc-corpus.emo"
            wasm_gc_corpus_source
        in
        let code, out = run_interpreter entry in
        Alcotest.(check int) "interpreter exit" 0 code;
        Alcotest.(check string) "interpreter output" "ok\n" out);
    tc "the pin2 GC corpus modules decode and validate on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          fixture ~manifest:wasm_gc_corpus_manifest "wasm-gc-corpus-c.emo"
            wasm_gc_corpus_source
        in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" entry out);
        check_run "c" (run_cmd (Filename.quote out)) "ok\n");
  ]

let wasm_gc_registry_source =
  {wasm|import "wasm"

def nibble(b Int64) Int64 {
  if b >= 48 && b <= 57 { return b - 48 }
  if b >= 97 && b <= 102 { return b - 87 }
  if b >= 65 && b <= 70 { return b - 55 }
  return 0 - 1
}

def from_hex(text String) Bytes {
  const src = text.to_bytes()
  const out = Bytes.new(src.length() / 2)
  var i = 0
  while i < out.length() {
    out.set(i, nibble(src.get(i * 2)) * 16 + nibble(src.get(i * 2 + 1)))
    i = i + 1
  }
  return out
}

def show(label String, hex String) Void {
  const outcome = wasm.decode(from_hex(hex))
  if outcome[0] {
    println(label + " ok")
  } else {
    println(label + " " + outcome[1])
  }
}
show("prime", "0061736d0100000001fc0bff015f027f007f005f027f007e005f027f007d005f027f007c005f027f0073005f027f0072005f027f0071005f027f0070005f027f006f005f027f006e005f027f006d005f027f006c005f027f006b005f027f006a005f027f0078005f027f0077005f027e007f005f027e007e005f027e007d005f027e007c005f027e0073005f027e0072005f027e0071005f027e0070005f027e006f005f027e006e005f027e006d005f027e006c005f027e006b005f027e006a005f027e0078005f027e0077005f027d007f005f027d007e005f027d007d005f027d007c005f027d0073005f027d0072005f027d0071005f027d0070005f027d006f005f027d006e005f027d006d005f027d006c005f027d006b005f027d006a005f027d0078005f027d0077005f027c007f005f027c007e005f027c007d005f027c007c005f027c0073005f027c0072005f027c0071005f027c0070005f027c006f005f027c006e005f027c006d005f027c006c005f027c006b005f027c006a005f027c0078005f027c0077005f0273007f005f0273007e005f0273007d005f0273007c005f02730073005f02730072005f02730071005f02730070005f0273006f005f0273006e005f0273006d005f0273006c005f0273006b005f0273006a005f02730078005f02730077005f0272007f005f0272007e005f0272007d005f0272007c005f02720073005f02720072005f02720071005f02720070005f0272006f005f0272006e005f0272006d005f0272006c005f0272006b005f0272006a005f02720078005f02720077005f0271007f005f0271007e005f0271007d005f0271007c005f02710073005f02710072005f02710071005f02710070005f0271006f005f0271006e005f0271006d005f0271006c005f0271006b005f0271006a005f02710078005f02710077005f0270007f005f0270007e005f0270007d005f0270007c005f02700073005f02700072005f02700071005f02700070005f0270006f005f0270006e005f0270006d005f0270006c005f0270006b005f0270006a005f02700078005f02700077005f026f007f005f026f007e005f026f007d005f026f007c005f026f0073005f026f0072005f026f0071005f026f0070005f026f006f005f026f006e005f026f006d005f026f006c005f026f006b005f026f006a005f026f0078005f026f0077005f026e007f005f026e007e005f026e007d005f026e007c005f026e0073005f026e0072005f026e0071005f026e0070005f026e006f005f026e006e005f026e006d005f026e006c005f026e006b005f026e006a005f026e0078005f026e0077005f026d007f005f026d007e005f026d007d005f026d007c005f026d0073005f026d0072005f026d0071005f026d0070005f026d006f005f026d006e005f026d006d005f026d006c005f026d006b005f026d006a005f026d0078005f026d0077005f026c007f005f026c007e005f026c007d005f026c007c005f026c0073005f026c0072005f026c0071005f026c0070005f026c006f005f026c006e005f026c006d005f026c006c005f026c006b005f026c006a005f026c0078005f026c0077005f026b007f005f026b007e005f026b007d005f026b007c005f026b0073005f026b0072005f026b0071005f026b0070005f026b006f005f026b006e005f026b006d005f026b006c005f026b006b005f026b006a005f026b0078005f026b0077005f026a007f005f026a007e005f026a007d005f026a007c005f026a0073005f026a0072005f026a0071005f026a0070005f026a006f005f026a006e005f026a006d005f026a006c005f026a006b005f026a006a005f026a0078005f026a0077005f0278007f005f0278007e005f0278007d005f0278007c005f02780073005f02780072005f02780071005f02780070005f0278006f005f0278006e005f0278006d005f0278006c005f0278006b005f0278006a005f02780078005f02780077005f0277007f005f0277007e005f0277007d005f0277007c005f02770073005f02770072005f02770071005f02770070005f0277006f005f0277006e005f0277006d005f0277006c005f0277006b005f0277006a005f0277007800")
show("recursive", "0061736d0100000001ac80808000044e03500060027f64020050010060027f64010050010160027f640000600164000060016401006001640200038480808000030304050aae8080800003868080800000200010000b8a808080000020001000200010010b8e80808000002000100020001001200010020b")
show("rollback", "0061736d0100000001ad80808000044e0250006000005f016400004e0250006000005f016400004e025001006000005f004e025001026000005f00038280808000010606878080800001640400d2000b0a8880808000018280808000000b")
show("after-rollback", "0061736d0100000001bb80808000024e0250005f027f0064010050005f027e006400004e035001015f037e006400007f005001005f037f006401007f005001015f037e006403007f00")
|wasm}

let wasm_gc_registry_tests =
  let run_interpreter entry =
    let dir = Filename.dirname entry in
    let out = Buffer.create 256 in
    Emo_eval.set_output (Buffer.add_string out);
    let code =
      Fun.protect
        ~finally:(fun () -> Emo_eval.reset_output ())
        (fun () ->
          in_dir dir (fun () ->
              Emo_cli.run_file ~file:(Filename.basename entry) ~color:false
                ~error_limit:20))
    in
    (code, Buffer.contents out)
  in
  let expected =
    "prime ok\nrecursive ok\nrollback invalid\nafter-rollback ok\n"
  in
  [
    tc "the canonical registry crosses its arena boundary and rolls back"
      (fun () ->
        let entry =
          fixture ~manifest:wasm_gc_corpus_manifest "wasm-gc-registry.emo"
            wasm_gc_registry_source
        in
        let code, out = run_interpreter entry in
        Alcotest.(check int) "interpreter exit" 0 code;
        Alcotest.(check string) "interpreter output" expected out);
    tc "the canonical registry crosses its arena boundary on c" (fun () ->
        if not (Lazy.force cc_available) then Alcotest.skip ();
        let entry =
          fixture ~manifest:wasm_gc_corpus_manifest "wasm-gc-registry-c.emo"
            wasm_gc_registry_source
        in
        let dir = Filename.dirname entry in
        let out = Filename.concat dir "app" in
        check_build_result "build exit" 0
          (build_entry ~target:"c" entry out);
        check_run "c" (run_cmd (Filename.quote out)) expected);
  ]

let () =
  let suite =
    [
      ("smoke", smoke_tests);
      ("run", run_tests);
      ("build_delivery", build_delivery_tests);
      ("curfew", curfew_tests);
      ("repl", repl_tests);
      ("repl_edit", linenoise_tests);
      ("examples", examples_tests);
      ("errors_examples", errors_examples_tests);
      ( "wasm_examples",
        wasm_examples_tests
        @ [
            wasm_file_probe_test;
            wasm_file_grant_refusal_test;
            wasm_process_refusal_test;
          ]
        @ wasm_process_group_refusal_tests @ wasm_deadlock_tests );
      ("wasi_examples", wasi_examples_tests);
      ("beam_examples", beam_examples_tests);
      ("beam_naming", beam_naming_tests);
      ("beam_block", beam_block_tests);
      ("beam_var", beam_var_tests);
      ("beam_pid", beam_pid_tests);
      ("pid_render", pid_render_tests);
      ("metal_render", metal_render_tests);
      ("pid_spawn", pid_spawn_tests);
      ("value_churn", value_churn_tests);
      ("value_cap", value_cap_tests);
      ("c_examples", c_examples_tests);
      ("c_tls", c_tls_tests);
      ("root_end", root_end_tests);
      ("typescript_deadlock", typescript_deadlock_tests);
      ("typescript_receive", typescript_receive_tests);
      ("wasm_block", wasm_block_tests);
      ("wasm_receive", wasm_receive_tests);
      ("wasm_gc_corpus", wasm_gc_corpus_tests);
      ("wasm_gc_registry", wasm_gc_registry_tests);
      ("cross_target", cross_target_tests);
      ("cross_target_is_kinds", cross_target_is_kinds);
      ("cross_target_void_bodies", cross_target_void_bodies);
      ("cross_target_arg_bind", cross_target_arg_bind);
      ("cross_target_debug_quote", cross_target_debug_quote);
      ("cross_target_binding_mismatch", cross_target_binding_mismatch);
      ("cross_target_uncaught", cross_target_uncaught);
      ("cross_target_finite_float", cross_target_finite_float);
      ("cross_target_refusal", cross_target_refusal_tests);
      ("cross_target_gradual", cross_target_gradual_tests);
      ("metal_memory", metal_memory_tests);
      ("hosted_bindings", hosted_bindings_tests);
      ("atomic_surface", atomic_surface_tests);
      ("atomic_wasm", atomic_wasm_tests);
      ("atomic_riscv64", atomic_riscv64_tests);
      ("atomic_refusal", atomic_refusal_tests);
      ("atomic_bytes_run", atomic_bytes_run_tests);
      ("atomic_bytes_render", atomic_bytes_render_tests);
      ("strictness_refusal", strictness_refusal_tests);
      ("peek_refusal", peek_refusal_tests);
      ("gc_refusal", gc_refusal_tests);
      ("c_integer", c_integer_tests);
      ("c_scalar", c_scalar_tests);
      ("c_dynamic", c_dynamic_tests);
      ("c_net", c_net_tests);
      ("c_foreign", c_foreign_tests);
      ("term", term_tests);
      ("c_callback", c_callback_tests);
      ("c_shape", c_shape_tests);
      ("c_recycle", c_recycle_tests);
      ("c_flat_working_set", c_flat_working_set_tests);
      ("riscv64_examples", riscv64_examples_tests);
      ("riscv64_refusal", riscv64_refusal_tests);
      ("riscv64_profile", riscv64_profile_tests);
      ("foreign", foreign_tests);
      ("publish", publish_tests);
      ("login", login_tests);
      ("http_pull", http_pull_tests);
      ("resolve_targets", resolve_targets_tests);
      ("locked", locked_tests);
      ("deps_add", deps_add_tests);
      ("new", new_tests);
      ("test_cmd", test_cmd_tests);
      ("check", check_tests);
      ("warning", warning_tests);
      ("manifest_entry", manifest_entry_tests);
      ("emoji", emoji_tests);
      ("doctor", doctor_tests);
      ("path_guard", guard_tests);
      ("man", man_tests);
    ]
  in
  let beam_groups =
    [ "beam_examples"; "beam_naming"; "beam_block"; "beam_var"; "beam_pid" ]
  in
  let suite =
    if beam_enabled then suite
    else List.filter (fun (name, _) -> not (List.mem name beam_groups)) suite
  in
  Alcotest.run ~bail:true "emo_cli" (Emo_test_support.sharded suite)
